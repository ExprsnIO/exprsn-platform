/**
 * FEAT-069 acceptance criteria, pinned against crosspostService directly:
 *   AC2 — a public, owned, non-deleted post can be cross-posted via
 *         pdsClient.js once a verified did:plc + linked PDS credential exist.
 *   AC4 — moderateContent() gates the crosspost, FAIL-CLOSED on error.
 *
 * (AC1 is exercised by the pre-existing proofOfControl/userDidService tests;
 * AC3's CA-revocation cutoff lives in routes/authGuard.js, one HTTP layer up
 * — see the pattern already used by every other owner-or-admin route.)
 *
 * timeline's models, moderator's moderationService, pdsCredentialStore and
 * PdsClient are all mocked — the same "mock the sibling module, exercise the
 * real seam" style services/live/tests/roomFileCapability.test.js uses for
 * its filevault model doubles.
 */

const mockPost = {
  findByPk: jest.fn(),
};
jest.mock('../../timeline/src/models', () => ({ Post: mockPost }));

const mockModerationService = {
  moderateContent: jest.fn(),
};
jest.mock('../../moderator/services/moderationService', () => mockModerationService);

jest.mock('../src/identity/pdsCredentialStore');
const pdsCredentialStore = require('../src/identity/pdsCredentialStore');

const mockLogin = jest.fn();
const mockPutRecord = jest.fn();
jest.mock('../src/identity/pdsClient', () => ({
  PdsClient: jest.fn().mockImplementation(() => ({
    login: mockLogin,
    putRecord: mockPutRecord,
  })),
}));

const crosspostService = require('../src/identity/crosspostService');

const USER_ID = 'user-1';
const POST_ID = 'post-1';
const DID = 'did:plc:abc123';

function makeModels({ didPlcVerified = true, didPlc = DID } = {}) {
  return {
    UserDid: {
      findByPk: jest.fn().mockResolvedValue(
        didPlcVerified === null ? null : { didPlcVerified, didPlc }
      ),
    },
  };
}

function makePost(overrides = {}) {
  return {
    id: POST_ID,
    userId: USER_ID,
    deleted: false,
    groupId: null,
    visibility: 'public',
    content: 'hello from Exprsn',
    ...overrides,
  };
}

const APPROVED_VERDICT = { rejected: false, action: 'auto_approve', status: 'approved', pending: false };

beforeEach(() => {
  jest.clearAllMocks();
  pdsCredentialStore.get.mockResolvedValue({
    pdsUrl: 'https://bsky.social',
    identifier: 'user.bsky.social',
    appPassword: 'app-password',
  });
  mockModerationService.moderateContent.mockResolvedValue(APPROVED_VERDICT);
  mockLogin.mockResolvedValue({ did: DID });
  mockPutRecord.mockResolvedValue({ uri: `at://${DID}/app.bsky.feed.post/abc`, cid: 'bafyabc' });
});

describe('crosspost gating', () => {
  test('rejects when the did:plc is not linked/verified', async () => {
    const models = makeModels({ didPlcVerified: false });
    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'did_not_verified',
    });
    expect(mockPost.findByPk).not.toHaveBeenCalled();
  });

  test('rejects when no PDS credential is linked', async () => {
    pdsCredentialStore.get.mockResolvedValue(null);
    const models = makeModels();
    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'pds_not_linked',
    });
  });

  test('rejects a post owned by a different user (as not_found, no ownership leak)', async () => {
    mockPost.findByPk.mockResolvedValue(makePost({ userId: 'someone-else' }));
    const models = makeModels();
    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'post_not_found',
      status: 404,
    });
  });

  test('rejects a deleted post', async () => {
    mockPost.findByPk.mockResolvedValue(makePost({ deleted: true }));
    const models = makeModels();
    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'post_not_found',
    });
  });

  test('rejects a group-scoped post', async () => {
    mockPost.findByPk.mockResolvedValue(makePost({ groupId: 'group-1' }));
    const models = makeModels();
    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'not_crosspostable',
    });
  });

  test('rejects a non-public post (never leak followers-only/private content externally)', async () => {
    mockPost.findByPk.mockResolvedValue(makePost({ visibility: 'followers' }));
    const models = makeModels();
    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'not_public',
    });
  });

  test('rejects when the PDS session DID does not match the verified did:plc', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    mockLogin.mockResolvedValue({ did: 'did:plc:someone-else' });
    const models = makeModels({ didPlc: DID });
    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'did_mismatch',
    });
    expect(mockPutRecord).not.toHaveBeenCalled();
  });
});

describe('AC4 — moderateContent gate', () => {
  test('blocks the crosspost when moderateContent rejects the content', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    mockModerationService.moderateContent.mockResolvedValue({ rejected: true, action: 'reject', status: 'rejected' });
    const models = makeModels();

    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'moderation_blocked',
      status: 422,
    });
    expect(mockLogin).not.toHaveBeenCalled();
    expect(mockPutRecord).not.toHaveBeenCalled();
  });

  test('blocks the crosspost when the action requires manual review', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    mockModerationService.moderateContent.mockResolvedValue({
      rejected: false, action: 'require_review', status: 'reviewing', pending: true, requiresReview: true,
    });
    const models = makeModels();

    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'moderation_blocked',
    });
  });

  test('FAILS CLOSED — blocks the crosspost when moderateContent throws (e.g. no AI provider)', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    mockModerationService.moderateContent.mockRejectedValue(new Error('no AI provider configured'));
    const models = makeModels();

    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'moderation_unavailable',
      status: 503,
    });
    expect(mockLogin).not.toHaveBeenCalled();
  });

  test('calls moderateContent with a dedupe key distinct from timeline\'s own post moderation', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    const models = makeModels();

    await crosspostService.crosspost(models, USER_ID, POST_ID);

    expect(mockModerationService.moderateContent).toHaveBeenCalledWith(
      expect.objectContaining({
        sourceService: 'atproto',
        contentType: 'crosspost',
        contentId: POST_ID,
        contentText: 'hello from Exprsn',
      })
    );
  });
});

describe('AC2 — publishing to the linked external PDS via pdsClient.js', () => {
  test('logs in and publishes an app.bsky.feed.post record, returning uri/cid', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    const models = makeModels();

    const result = await crosspostService.crosspost(models, USER_ID, POST_ID);

    expect(mockLogin).toHaveBeenCalledWith('user.bsky.social', 'app-password');
    // The stored PDS URL is user-supplied: the client must run in SSRF-guarded mode.
    const { PdsClient } = require('../src/identity/pdsClient');
    expect(PdsClient).toHaveBeenCalledWith(expect.objectContaining({ untrusted: true }));
    expect(mockPutRecord).toHaveBeenCalledWith(
      expect.objectContaining({
        repo: DID,
        collection: 'app.bsky.feed.post',
        record: expect.objectContaining({ $type: 'app.bsky.feed.post', text: 'hello from Exprsn' }),
      })
    );
    expect(result).toEqual({
      uri: `at://${DID}/app.bsky.feed.post/abc`,
      cid: 'bafyabc',
      did: DID,
      rkey: expect.any(String),
    });
  });

  test('truncates content over the post length cap', async () => {
    mockPost.findByPk.mockResolvedValue(makePost({ content: 'x'.repeat(400) }));
    const models = makeModels();

    await crosspostService.crosspost(models, USER_ID, POST_ID);

    const record = mockPutRecord.mock.calls[0][0].record;
    expect(record.text.length).toBe(300);
    expect(record.text.endsWith('…')).toBe(true);
  });

  test('surfaces a distinct error when the PDS login fails', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    mockLogin.mockRejectedValue(new Error('bad creds'));
    const models = makeModels();

    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'pds_login_failed',
      status: 502,
    });
  });

  test('surfaces a distinct error when putRecord fails', async () => {
    mockPost.findByPk.mockResolvedValue(makePost());
    mockPutRecord.mockRejectedValue(new Error('upstream 500'));
    const models = makeModels();

    await expect(crosspostService.crosspost(models, USER_ID, POST_ID)).rejects.toMatchObject({
      code: 'pds_publish_failed',
      status: 502,
    });
  });
});

describe('generateRkey', () => {
  test('produces a 13-char base32-ish, non-empty rkey each call', () => {
    const a = crosspostService.generateRkey();
    const b = crosspostService.generateRkey();
    expect(a).toHaveLength(13);
    expect(a).toMatch(/^[234567abcdefghijklmnopqrstuvwxyz]{13}$/);
    expect(a).not.toBe(b);
  });
});
