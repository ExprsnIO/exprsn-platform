/**
 * ═══════════════════════════════════════════════════════════
 * External PDS credential store (FEAT-069)
 *
 * The session credential a user supplies to reach THEIR OWN external PDS
 * (identifier + app password, plus the PDS base URL) is a third-party
 * secret and MUST live in Vault (services/vault) — never in an atproto
 * table, never logged. This wraps Vault's secretService IN-PROCESS, the
 * same seam services/atproto/src/ingest/moderationBridge.js already uses to
 * reuse moderator's verdict engine (no HTTP hop, no ad hoc secret storage,
 * no reinvented crypto). No other module in the tree calls Vault yet
 * (VAULT_SERVICE_URL is declared in .env.example but unused) — this is the
 * first consumer, so it follows the platform's one established in-process
 * cross-module pattern rather than inventing an HTTP client.
 *
 * One secret per user at /atproto/pds-credential/<userId>. The decrypted
 * value is read back ONLY inside crosspostService, immediately before a PDS
 * XRPC call, and is never logged — every log line in this file and in
 * crosspostService carries userId/pdsUrl/identifier (all non-secret) but
 * never the app password.
 * ═══════════════════════════════════════════════════════════
 */

const logger = require('../../utils/logger');

const SECRET_KEY = 'pds-credential';
const DEFAULT_KEY_NAME = 'default';

function secretPath(userId) {
  return `/atproto/pds-credential/${userId}`;
}

// Lazy requires: vault is a sibling in-process module (registry.js), already
// loaded into the same gateway process by the time any HTTP request reaches
// this code. Lazy (function-scoped, not top-level) so a require-time issue in
// vault's model layer can never block atproto's own module load, and so unit
// tests can jest.mock these module paths.
function secretService() {
  // eslint-disable-next-line global-require
  return require('../../../vault/src/services/secretService');
}
function keyService() {
  // eslint-disable-next-line global-require
  return require('../../../vault/src/services/keyService');
}

/**
 * Ensure the 'default' encryption key vault's secretService relies on
 * exists. Vault ships `scripts/init-vault.js` to create it, but nothing in
 * the platform boot path (src/index.js) runs that script automatically —
 * self-heal here so linking a PDS credential doesn't 500 in an environment
 * where that script was never run.
 */
async function ensureDefaultKey(actor) {
  try {
    await keyService().getKeyByName(DEFAULT_KEY_NAME, actor);
  } catch (_) {
    await keyService().createKey(
      {
        name: DEFAULT_KEY_NAME,
        purpose: 'general',
        metadata: { createdBy: 'atproto:pdsCredentialStore' },
      },
      actor
    );
  }
}

/**
 * Store (or replace) a user's external-PDS session credential. Upserts —
 * unlike Vault's own write-once /api/credentials route, a re-link must be
 * able to overwrite a stale app password.
 * @param {string} userId
 * @param {{ pdsUrl: string, identifier: string, appPassword: string }} creds
 */
async function store(userId, { pdsUrl, identifier, appPassword }) {
  const actor = `atproto:${userId}`;
  const path = secretPath(userId);
  const value = JSON.stringify({ pdsUrl, identifier, appPassword });
  const metadata = { pdsUrl, identifier }; // no secret material

  await ensureDefaultKey(actor);

  const svc = secretService();
  const existing = await svc.getSecret(path, actor, false, null).catch(() => null);
  const result = existing
    ? await svc.updateSecret(path, { value, metadata }, actor)
    : await svc.createSecret({ path, key: SECRET_KEY, value, metadata }, actor);

  logger.info('external PDS credential linked', { userId, pdsUrl, identifier });
  return result;
}

/**
 * Read back the decrypted credential. Returns null when not linked.
 * @returns {Promise<{ pdsUrl: string, identifier: string, appPassword: string }|null>}
 */
async function get(userId) {
  const actor = `atproto:${userId}`;
  try {
    const secret = await secretService().getSecret(secretPath(userId), actor, true, null);
    return JSON.parse(secret.value);
  } catch (_) {
    return null;
  }
}

/** Non-secret status — never decrypts the value. */
async function status(userId) {
  const actor = `atproto:${userId}`;
  try {
    const secret = await secretService().getSecret(secretPath(userId), actor, false, null);
    return {
      linked: true,
      pdsUrl: (secret.metadata && secret.metadata.pdsUrl) || null,
      identifier: (secret.metadata && secret.metadata.identifier) || null,
    };
  } catch (_) {
    return { linked: false, pdsUrl: null, identifier: null };
  }
}

/** Revoke (delete) the stored credential. Idempotent — no-op if absent. */
async function revoke(userId) {
  const actor = `atproto:${userId}`;
  try {
    await secretService().deleteSecret(secretPath(userId), actor);
    logger.info('external PDS credential revoked', { userId });
    return true;
  } catch (_) {
    return false;
  }
}

module.exports = { store, get, status, revoke, secretPath };
