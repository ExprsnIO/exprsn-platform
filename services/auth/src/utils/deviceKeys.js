/**
 * ═══════════════════════════════════════════════════════════
 * Device-bound keys (FEAT-104 / ADR-0006)
 *
 * Pure helpers for device-credential sign-in: no database, no Express, no
 * @exprsn/shared — everything here is unit-testable without infrastructure.
 *
 *   - parse/validate a P-256 public key in X9.63 uncompressed form
 *   - fingerprint it (lowercase hex SHA-256 of the raw 65 bytes)
 *   - build the two domain-separated signed messages
 *   - verify an ECDSA-SHA256 (ASN.1 DER) signature without ever throwing
 *   - the single-use, device-bound challenge store
 *
 * Challenge store: in-memory Map with TTL cleanup, modelled directly on
 * exchangeCodes.js. Challenges are keyed by sha256(challenge) so the raw value
 * never sits in memory as a lookup key. NOTE: per-process only — correct for
 * the single-gateway MVP; must move to Redis with it (STATUS #3).
 *
 * Nothing in this file logs. Key material, challenges and signatures must
 * never reach a log line.
 * ═══════════════════════════════════════════════════════════
 */

const crypto = require('crypto');

// X9.63 uncompressed P-256 point: 0x04 ‖ X (32) ‖ Y (32)
const X963_LENGTH = 65;
const X963_UNCOMPRESSED_PREFIX = 0x04;

// SubjectPublicKeyInfo DER header for an uncompressed P-256 key. Prepending it
// to the 65 raw bytes yields a complete SPKI document Node can import.
const P256_SPKI_PREFIX = Buffer.from(
  '3059301306072a8648ce3d020106082a8648ce3d030107034200',
  'hex'
);

// Signed-message domains. Distinct prefixes mean a signature produced for one
// purpose can never verify for the other.
const ENROLL_DOMAIN = 'exprsn-device-enroll:v1';
const AUTH_DOMAIN = 'exprsn-device-auth:v1';

// An ECDSA P-256 DER signature is at most 72 bytes; the smallest well-formed
// one (two 1-byte integers) is 8.
const MIN_SIGNATURE_BYTES = 8;
const MAX_SIGNATURE_BYTES = 72;

const CHALLENGE_BYTES = 32;
const CHALLENGE_TTL_MS = 60 * 1000; // 60 seconds
const CLEANUP_INTERVAL_MS = 30 * 1000;
// Hard ceiling on outstanding challenges. /challenge is a public route, so the
// store must not be able to grow without bound between cleanup passes.
const MAX_CHALLENGES = 50000;

const STANDARD_BASE64 = /^[A-Za-z0-9+/]+={0,2}$/;

/**
 * Strictly decode standard base64. Buffer.from() is lenient (it silently skips
 * illegal characters and accepts base64url), so the alphabet and padding are
 * checked first.
 * @param {string} value
 * @returns {Buffer|null} decoded bytes, or null when not standard base64
 */
function decodeBase64(value) {
  if (typeof value !== 'string' || value.length === 0 || value.length % 4 !== 0) {
    return null;
  }
  if (!STANDARD_BASE64.test(value)) {
    return null;
  }
  return Buffer.from(value, 'base64');
}

/**
 * Lowercase hex SHA-256 of the raw X9.63 public key.
 * @param {Buffer} rawPublicKey - the 65 raw bytes
 * @returns {string}
 */
function fingerprint(rawPublicKey) {
  return crypto.createHash('sha256').update(rawPublicKey).digest('hex');
}

/**
 * Parse and validate a base64 X9.63 uncompressed P-256 public key.
 *
 * Rejects anything that is not exactly 65 bytes with a leading 0x04, that is
 * not canonically encoded (so the base64 string in the enroll message is
 * unambiguous), or that is not a point on the curve (Node/OpenSSL refuses to
 * import an off-curve point).
 *
 * @param {string} publicKeyBase64
 * @returns {{ raw: Buffer, base64: string, keyObject: crypto.KeyObject, fingerprint: string }|null}
 */
function parsePublicKey(publicKeyBase64) {
  const raw = decodeBase64(publicKeyBase64);
  if (!raw || raw.length !== X963_LENGTH || raw[0] !== X963_UNCOMPRESSED_PREFIX) {
    return null;
  }

  // Canonical encoding only: one key, one string.
  if (raw.toString('base64') !== publicKeyBase64) {
    return null;
  }

  let keyObject;
  try {
    keyObject = crypto.createPublicKey({
      key: Buffer.concat([P256_SPKI_PREFIX, raw]),
      format: 'der',
      type: 'spki'
    });
  } catch (error) {
    return null; // not a valid point on P-256
  }

  if (keyObject.asymmetricKeyType !== 'ec') {
    return null;
  }

  return {
    raw,
    base64: publicKeyBase64,
    keyObject,
    fingerprint: fingerprint(raw)
  };
}

/**
 * Message a device signs to prove possession of its key at enrollment.
 * @param {string} userId
 * @param {string} publicKeyBase64 - exactly the string sent as `publicKey`
 * @returns {Buffer} UTF-8 bytes
 */
function buildEnrollMessage(userId, publicKeyBase64) {
  return Buffer.from(`${ENROLL_DOMAIN}:${userId}:${publicKeyBase64}`, 'utf8');
}

/**
 * Message a device signs to answer a sign-in challenge.
 * @param {string} deviceId
 * @param {string} challenge - the base64url challenge exactly as issued
 * @returns {Buffer} UTF-8 bytes
 */
function buildAuthMessage(deviceId, challenge) {
  return Buffer.from(`${AUTH_DOMAIN}:${deviceId}:${challenge}`, 'utf8');
}

/**
 * Verify an ECDSA-SHA256 signature (ASN.1 DER, standard base64).
 * Never throws: any malformed input is simply "not verified".
 *
 * @param {crypto.KeyObject} keyObject - from parsePublicKey()
 * @param {Buffer|string} message
 * @param {string} signatureBase64
 * @returns {boolean}
 */
function verifySignature(keyObject, message, signatureBase64) {
  try {
    if (!keyObject || typeof keyObject !== 'object' || keyObject.type !== 'public') {
      return false;
    }
    if (!Buffer.isBuffer(message) && typeof message !== 'string') {
      return false;
    }

    const signature = decodeBase64(signatureBase64);
    if (
      !signature ||
      signature.length < MIN_SIGNATURE_BYTES ||
      signature.length > MAX_SIGNATURE_BYTES
    ) {
      return false;
    }

    const data = Buffer.isBuffer(message) ? message : Buffer.from(message, 'utf8');
    return crypto.verify('sha256', data, keyObject, signature) === true;
  } catch (error) {
    return false;
  }
}

/**
 * ═══════════════════════════════════════════════════════════
 * Challenge store
 * ═══════════════════════════════════════════════════════════
 */

// sha256(challenge) hex -> { deviceId, expiresAt }
const store = new Map();

function hashChallenge(challenge) {
  return crypto.createHash('sha256').update(String(challenge)).digest('hex');
}

function normalizeDeviceId(deviceId) {
  return typeof deviceId === 'string' ? deviceId.trim().toLowerCase() : '';
}

function purgeExpired() {
  const now = Date.now();
  for (const [key, entry] of store) {
    if (entry.expiresAt < now) {
      store.delete(key);
    }
  }
}

/**
 * Issue a challenge bound to a device id.
 *
 * Deliberately does NOT know whether the device exists: the caller issues one
 * for any well-formed id so the route cannot be used to enumerate devices.
 *
 * @param {string} deviceId
 * @returns {{ challenge: string, expiresAt: Date, expiresIn: number }}
 *   challenge is base64url (no padding); expiresIn is whole seconds
 */
function issueChallenge(deviceId) {
  const boundTo = normalizeDeviceId(deviceId);
  if (!boundTo) {
    throw new TypeError('deviceId is required to issue a challenge');
  }

  if (store.size >= MAX_CHALLENGES) {
    purgeExpired();
    // Still full: drop the oldest entries. A Map iterates in insertion order
    // and the TTL is constant, so the first keys are the earliest to expire.
    while (store.size >= MAX_CHALLENGES) {
      store.delete(store.keys().next().value);
    }
  }

  const challenge = crypto.randomBytes(CHALLENGE_BYTES).toString('base64url');
  const expiresAt = Date.now() + CHALLENGE_TTL_MS;

  store.set(hashChallenge(challenge), { deviceId: boundTo, expiresAt });

  return {
    challenge,
    expiresAt: new Date(expiresAt),
    expiresIn: Math.floor(CHALLENGE_TTL_MS / 1000)
  };
}

/**
 * Consume a challenge (single use — always deleted, whatever the outcome).
 *
 * @param {string} challenge
 * @param {string} deviceId - the device presenting it
 * @returns {boolean} true only when the challenge was outstanding, unexpired,
 *   and issued for this device
 */
function consumeChallenge(challenge, deviceId) {
  if (!challenge || typeof challenge !== 'string') {
    return false;
  }

  const key = hashChallenge(challenge);
  const entry = store.get(key);

  // Single use: delete unconditionally before validity checks
  store.delete(key);

  if (!entry || entry.expiresAt < Date.now()) {
    return false;
  }

  const presentedBy = normalizeDeviceId(deviceId);
  return presentedBy !== '' && presentedBy === entry.deviceId;
}

// Periodic TTL cleanup; unref so it never holds the process open
const cleanupTimer = setInterval(purgeExpired, CLEANUP_INTERVAL_MS);

if (typeof cleanupTimer.unref === 'function') {
  cleanupTimer.unref();
}

module.exports = {
  X963_LENGTH,
  P256_SPKI_PREFIX,
  ENROLL_DOMAIN,
  AUTH_DOMAIN,
  CHALLENGE_TTL_MS,
  MAX_CHALLENGES,
  parsePublicKey,
  fingerprint,
  buildEnrollMessage,
  buildAuthMessage,
  verifySignature,
  issueChallenge,
  consumeChallenge,
  // Test hooks — not part of the route-facing surface.
  _internals: {
    store,
    purgeExpired,
    decodeBase64
  }
};
