/**
 * ═══════════════════════════════════════════════════════════
 * Cross-post service (FEAT-069)
 *
 * Cross-posts a user's OWN Exprsn timeline post to THEIR linked external
 * PDS via pdsClient.js. Exprsn never hosts a repo or a firehose for this
 * content — the record is written straight to the user's own PDS with
 * their own stored session credential (Vault-backed, see
 * pdsCredentialStore.js). This is the deliberately cheap alternative to
 * FEAT-036 (Exprsn-as-a-PDS) — no MST, no blockstore, no outbound firehose.
 *
 * Gates, enforced in this order:
 *   1. userId must own a VERIFIED did:plc (userDidService.js +
 *      proofOfControl.js — FEAT-069 AC1, already built; this service only
 *      consumes that state, it does not re-implement DID proof).
 *   2. userId must have a linked external-PDS session credential
 *      (pdsCredentialStore, Vault-backed).
 *   3. The post must belong to userId, not be deleted, not be group-scoped,
 *      and must be `public` — a followers-only/private/group post must
 *      never leak onto the public federated network. Read-only, in-process
 *      require of timeline's OWN models — the same seam
 *      services/live/src/services/roomFileCapabilityAdapter.js uses to read
 *      filevault's File model. atproto never WRITES timeline's tables
 *      (per-schema isolation — see services/timeline/src/services/
 *      moderationSink.js's ADR 0004 §Consequences 2 note: only the owning
 *      module writes its own tables).
 *   4. moderateContent() — the SAME in-process verdict engine every other
 *      UGC surface runs through (services/moderator/services/
 *      moderationService.js; atproto's own firehose bridge already calls it
 *      this way, see src/ingest/moderationBridge.js) — must not
 *      reject/hide/require-review the content. FAIL-CLOSED: unlike
 *      timeline's own text moderation (fail-open by design, ADR 0004 §5b —
 *      that content never leaves the platform), this content is about to
 *      leave the platform, so a moderation ENGINE ERROR blocks the
 *      crosspost instead of letting it through.
 *
 * AC3 (revoked CA token stops cross-posting) is enforced one layer up, in
 * routes/crosspost.js's `ownerOrAdmin` guard (routes/authGuard.js) — every
 * call validates a FRESH CA bearer against the CA with no local caching, so
 * a revoked token 401s before this service ever runs.
 * ═══════════════════════════════════════════════════════════
 */

const crypto = require('crypto');
const logger = require('../../utils/logger');
const pdsCredentialStore = require('./pdsCredentialStore');
const { PdsClient } = require('./pdsClient');

// Lazy, read-only cross-module requires — the same seam moderationBridge.js
// uses for moderator. Function-scoped so unit tests can jest.mock the exact
// module paths without touching require-time side effects in either module.
function timelineModels() {
  // eslint-disable-next-line global-require
  return require('../../../timeline/src/models');
}
function moderationService() {
  // eslint-disable-next-line global-require
  return require('../../../moderator/services/moderationService');
}

// Moderator actions/status that must block outbound publication. Mirrors
// timeline's moderationSink.js REMOVE_ACTIONS plus 'require_review' — a post
// still pending human review must not leave the platform while we wait.
const BLOCKING_ACTIONS = new Set(['reject', 'remove', 'hide', 'require_review']);

// Bluesky's real post cap is 300 GRAPHEMES; this is a conservative code-unit
// proxy (no grapheme-splitting dependency pulled in for a cheap M-scope slice).
const MAX_POST_CHARS = 300;

class CrosspostError extends Error {
  constructor(code, message, status = 400) {
    super(message);
    this.name = 'CrosspostError';
    this.code = code;
    this.status = status;
  }
}

/**
 * AT-Proto TID-ish record key: base32-sortable, time-ordered, unique enough
 * for our need (we mint one rkey per crosspost call; pdsClient.js only
 * exposes putRecord, which requires an explicit rkey).
 */
function generateRkey() {
  const TID_CHARS = '234567abcdefghijklmnopqrstuvwxyz';
  let t = BigInt(Date.now()) * 1000n + BigInt(crypto.randomInt(0, 1000));
  let s = '';
  for (let i = 0; i < 13; i++) {
    s = TID_CHARS[Number(t % 32n)] + s;
    t /= 32n;
  }
  return s;
}

function toRecordText(content) {
  const text = String(content || '');
  return text.length > MAX_POST_CHARS ? `${text.slice(0, MAX_POST_CHARS - 1)}…` : text;
}

/**
 * Look up the post and enforce ownership/visibility. Read-only — never
 * mutates timeline's `posts` row (per-schema isolation).
 */
async function loadCrosspostablePost(userId, postId) {
  const { Post } = timelineModels();
  const post = await Post.findByPk(postId);
  if (!post || post.deleted) throw new CrosspostError('post_not_found', 'Post not found', 404);
  if (String(post.userId) !== String(userId)) {
    // Same 404 as "doesn't exist" — never confirm another user's post id.
    throw new CrosspostError('post_not_found', 'Post not found', 404);
  }
  if (post.groupId) {
    throw new CrosspostError('not_crosspostable', 'Group posts cannot be cross-posted', 400);
  }
  if (post.visibility !== 'public') {
    throw new CrosspostError('not_public', 'Only public posts can be cross-posted', 400);
  }
  return post;
}

/**
 * Run the platform's shared moderation check before content leaves the
 * platform. Fail-CLOSED on any engine/provider error.
 */
async function assertModerationClears(userId, post) {
  let result;
  try {
    result = await moderationService().moderateContent({
      contentType: 'crosspost',
      contentId: post.id,
      sourceService: 'atproto',
      userId,
      contentText: post.content,
      contentMetadata: { postId: post.id, target: 'external-pds' },
    });
  } catch (err) {
    logger.error('crosspost moderation check failed (blocking, fail-closed)', {
      postId: post.id,
      error: err.message,
    });
    throw new CrosspostError('moderation_unavailable', 'Unable to verify moderation status', 503);
  }

  const blocked =
    result.rejected ||
    BLOCKING_ACTIONS.has(result.action) ||
    (result.pending && result.requiresReview);

  if (blocked) {
    logger.warn('crosspost blocked by moderation', {
      postId: post.id,
      action: result.action,
      status: result.status,
    });
    throw new CrosspostError('moderation_blocked', 'Content did not pass moderation', 422);
  }
  return result;
}

/**
 * Cross-post `postId` (owned by `userId`) to the user's linked external PDS.
 * @param {object} models - atproto's own models object (for UserDid)
 * @param {string} userId
 * @param {string} postId
 * @returns {Promise<{ uri: string, cid: string, did: string, rkey: string }>}
 */
async function crosspost(models, userId, postId) {
  const didRow = await models.UserDid.findByPk(userId);
  if (!didRow || !didRow.didPlcVerified) {
    throw new CrosspostError('did_not_verified', 'Link and verify an external did:plc first', 428);
  }

  const credential = await pdsCredentialStore.get(userId);
  if (!credential) {
    throw new CrosspostError('pds_not_linked', 'No external PDS session credential linked', 428);
  }

  const post = await loadCrosspostablePost(userId, postId);
  await assertModerationClears(userId, post);

  const pds = new PdsClient({ url: credential.pdsUrl, untrusted: true });
  let session;
  try {
    session = await pds.login(credential.identifier, credential.appPassword);
  } catch (err) {
    logger.error('crosspost PDS login failed', { userId, error: err.message });
    throw new CrosspostError('pds_login_failed', 'Could not authenticate to the linked PDS', 502);
  }

  if (session.did !== didRow.didPlc) {
    // The stored credential no longer matches the verified DID (e.g. the
    // user relinked a different account) — refuse rather than post under
    // the wrong federated identity.
    throw new CrosspostError('did_mismatch', 'The linked PDS session does not match the verified did:plc', 409);
  }

  const rkey = generateRkey();
  const record = {
    $type: 'app.bsky.feed.post',
    text: toRecordText(post.content),
    createdAt: new Date().toISOString(),
  };

  let published;
  try {
    published = await pds.putRecord({ repo: session.did, collection: 'app.bsky.feed.post', rkey, record });
  } catch (err) {
    logger.error('crosspost putRecord failed', { userId, postId, error: err.message });
    throw new CrosspostError('pds_publish_failed', 'Could not publish to the linked PDS', 502);
  }

  logger.info('post cross-posted to external PDS', {
    userId,
    postId,
    did: session.did,
    uri: published.uri,
  });

  return { uri: published.uri, cid: published.cid, did: session.did, rkey };
}

module.exports = {
  crosspost,
  loadCrosspostablePost,
  assertModerationClears,
  generateRkey,
  toRecordText,
  CrosspostError,
  BLOCKING_ACTIONS,
};
