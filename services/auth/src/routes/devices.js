/**
 * ═══════════════════════════════════════════════════════════
 * Device Credential Routes (FEAT-104 / ADR-0006)
 * Device-bound key sign-in (Face ID / Touch ID) for native clients
 *
 *   POST   /api/devices               enroll a device key   (authenticated)
 *   GET    /api/devices               list own devices      (authenticated)
 *   DELETE /api/devices/:id           revoke a device       (authenticated)
 *   POST   /api/devices/challenge     request a challenge   (public)
 *   POST   /api/devices/authenticate  answer a challenge    (public)
 *
 * The stored public key is never returned by any route, and key material,
 * challenges and signatures are never logged.
 * ═══════════════════════════════════════════════════════════
 */

const express = require('express');
const crypto = require('crypto');
const { asyncHandler, AppError, logger } = require('@exprsn/shared');
const { strictLimiter, standardLimiter } = require('@exprsn/shared');
const { requireAuth } = require('../middleware/requireAuth');
const { sequelize, User, DeviceCredential } = require('../models');
const tokenService = require('../services/tokenService');
const sessionService = require('../services/sessionService');
const mfaPolicyService = require('../services/mfaPolicyService');
const {
  parsePublicKey,
  buildEnrollMessage,
  buildAuthMessage,
  verifySignature,
  issueChallenge,
  consumeChallenge
} = require('../utils/deviceKeys');
const {
  UUID_PATTERN,
  deviceEnrollSchema,
  deviceChallengeSchema,
  deviceAuthenticateSchema,
  validate
} = require('../validators');

const router = express.Router();

// Rule 7: at most this many ACTIVE credentials per user.
const MAX_ACTIVE_DEVICES = 10;

const MFA_ENROLLMENT_MESSAGE =
  'Your organization requires two-factor authentication. Set it up to continue.';

// Rule 4: every authenticate failure is this exact response.
const DEVICE_AUTH_FAILED_MESSAGE = 'Device authentication failed';

// A throwaway key, generated per process, that stands in for the stored key
// when the device is unknown. It lets /authenticate do the same work (key
// import + one ECDSA verify) whether or not the device exists, so response
// time does not reveal which. Its private half is discarded immediately.
const DECOY_PUBLIC_KEY = (() => {
  const { publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const jwk = publicKey.export({ format: 'jwk' });
  return Buffer.concat([
    Buffer.from([0x04]),
    Buffer.from(jwk.x, 'base64url'),
    Buffer.from(jwk.y, 'base64url')
  ]).toString('base64');
})();

function deviceAuthFailed() {
  return new AppError(DEVICE_AUTH_FAILED_MESSAGE, 401, 'DEVICE_AUTH_FAILED');
}

function isLocked(user) {
  // lockedUntil is epoch-ms in a BIGINT column, which pg returns as a string.
  return Boolean(user.lockedUntil) && Number(user.lockedUntil) > Date.now();
}

/**
 * Org MFA-enrollment hard gate — the same check POST /api/auth/token applies
 * before it will mint a bearer (STATUS.md #12). Deliberately not wrapped in a
 * try/catch: like /token, a policy-resolution failure must not mint.
 */
async function assertMfaEnrollmentSatisfied(user) {
  if (user.mfaEnabled) {
    return;
  }
  const decision = await mfaPolicyService.evaluateForLogin(user);
  if (decision.required && decision.enrollmentRequired && decision.graceExpired) {
    throw new AppError(MFA_ENROLLMENT_MESSAGE, 403, 'MFA_ENROLLMENT_REQUIRED');
  }
}

/**
 * Rule 1: enrollment requires a FULLY authenticated caller.
 *
 * A bearer is only ever minted after MFA has been satisfied, so presenting one
 * implies it. A cookie session must carry `mfaVerified === true` when the user
 * has MFA enabled — stricter than "not explicitly false", so a session that
 * never went through the MFA step cannot enroll a key that would afterwards
 * stand in for that step.
 */
function requireMfaVerified(req, res, next) {
  if (req.authVia === 'bearer') {
    return next();
  }

  if (req.user.mfaEnabled && !(req.session && req.session.mfaVerified === true)) {
    throw new AppError('MFA verification required', 403, 'MFA_REQUIRED');
  }

  next();
}

/**
 * POST /api/devices
 * Enroll a device credential for the authenticated user
 */
router.post('/',
  strictLimiter,
  requireAuth,
  requireMfaVerified,
  validate(deviceEnrollSchema),
  asyncHandler(async (req, res) => {
  const {
    name, platform, publicKey, proof,
    protection, hardwareBacked, model, osVersion, appVersion
  } = req.body;

  const user = await User.findByPk(req.user.id);
  if (!user) {
    throw new AppError('User not found', 404, 'USER_NOT_FOUND');
  }

  // A caller who could not be issued a bearer is not fully authenticated:
  // a hard-gated session exists only so the MFA setup wizard can run.
  await assertMfaEnrollmentSatisfied(user);

  const key = parsePublicKey(publicKey);
  if (!key) {
    throw new AppError('Public key must be a P-256 key in X9.63 uncompressed form', 400, 'INVALID_PUBLIC_KEY');
  }

  // Proof of possession: the device signs over the user id and its own key.
  const proven = verifySignature(key.keyObject, buildEnrollMessage(user.id, publicKey), proof);
  if (!proven) {
    throw new AppError('Proof of possession is not valid for this key', 400, 'INVALID_PROOF');
  }

  let device;
  try {
    device = await sequelize.transaction(async (transaction) => {
      // Serialize enrollments per user so the count-then-insert below cannot
      // race past the limit. NO KEY UPDATE does not block FK inserts elsewhere.
      await User.findByPk(user.id, {
        attributes: ['id'],
        transaction,
        lock: transaction.LOCK.NO_KEY_UPDATE
      });

      const existing = await DeviceCredential.findOne({
        where: { keyFingerprint: key.fingerprint, revokedAt: null },
        attributes: ['id'],
        transaction
      });
      if (existing) {
        throw new AppError('This device key is already enrolled', 409, 'DEVICE_ALREADY_ENROLLED');
      }

      const activeCount = await DeviceCredential.count({
        where: { userId: user.id, revokedAt: null },
        transaction
      });
      if (activeCount >= MAX_ACTIVE_DEVICES) {
        throw new AppError(
          `Device limit reached (${MAX_ACTIVE_DEVICES}). Remove a device before adding another.`,
          403,
          'DEVICE_LIMIT_REACHED'
        );
      }

      return DeviceCredential.create({
        userId: user.id,
        name,
        platform,
        protection,
        hardwareBacked,
        publicKey: key.base64,
        keyFingerprint: key.fingerprint,
        model: model || null,
        osVersion: osVersion || null,
        appVersion: appVersion || null
      }, { transaction });
    });
  } catch (error) {
    // Two concurrent enrollments of one key: the partial unique index decides.
    if (error && error.name === 'SequelizeUniqueConstraintError') {
      throw new AppError('This device key is already enrolled', 409, 'DEVICE_ALREADY_ENROLLED');
    }
    throw error;
  }

  logger.info('Device credential enrolled', {
    userId: user.id,
    deviceId: device.id,
    platform: device.platform,
    protection: device.protection,
    hardwareBacked: device.hardwareBacked
  });

  res.status(201).json({ device: device.toSafeObject() });
}));

/**
 * GET /api/devices
 * List the caller's own active device credentials
 */
router.get('/', requireAuth, asyncHandler(async (req, res) => {
  const devices = await DeviceCredential.findAll({
    where: {
      userId: req.user.id,
      revokedAt: null
    },
    order: [['createdAt', 'DESC']]
  });

  res.json({
    devices: devices.map(device => device.toSafeObject())
  });
}));

/**
 * POST /api/devices/challenge
 * Issue a sign-in challenge for a device.
 *
 * Non-enumerating (rule 3): this never looks the device up, so an unknown or
 * revoked id gets exactly the same response, in the same time, as a live one.
 */
router.post('/challenge',
  standardLimiter,
  validate(deviceChallengeSchema),
  asyncHandler(async (req, res) => {
  const { challenge, expiresAt, expiresIn } = issueChallenge(req.body.deviceId);

  res.json({
    challenge,
    expiresAt: expiresAt.toISOString(),
    expiresIn
  });
}));

/**
 * POST /api/devices/authenticate
 * Exchange a signed challenge for a session and the real auth token.
 *
 * Fails uniformly (rule 4): every rejection is the same 401, and the handler
 * does the same work — one lookup, one key import, one signature verify —
 * before it decides, so neither the body nor the timing says why.
 */
router.post('/authenticate',
  strictLimiter,
  validate(deviceAuthenticateSchema),
  asyncHandler(async (req, res, next) => {
  const { deviceId, challenge, signature } = req.body;

  // Rule 2: single use — consumed before anything else is known about it.
  const challengeValid = consumeChallenge(challenge, deviceId);

  const device = await DeviceCredential.findByPk(deviceId, {
    include: [{ model: User, as: 'user' }]
  });

  const key = parsePublicKey(device ? device.publicKey : DECOY_PUBLIC_KEY);
  const signatureValid = Boolean(key) &&
    verifySignature(key.keyObject, buildAuthMessage(deviceId, challenge), signature);

  const user = device ? device.user : null;

  let failure = null;
  if (!challengeValid) failure = 'challenge';
  else if (!device) failure = 'unknown_device';
  else if (device.revokedAt) failure = 'revoked_device';
  else if (!signatureValid) failure = 'signature';
  else if (!user) failure = 'unknown_user';
  else if (user.status !== 'active') failure = 'inactive_user';
  else if (isLocked(user)) failure = 'locked_user';

  if (failure) {
    // The reason stays server-side; the caller only ever sees the uniform 401.
    logger.warn('Device authentication failed', {
      deviceId,
      userId: user ? user.id : undefined,
      reason: failure
    });
    throw deviceAuthFailed();
  }

  // Rule 5: the device sign-in itself satisfies MFA, but the org's
  // MFA-ENROLLMENT hard gate still applies, exactly as in POST /api/auth/token.
  await assertMfaEnrollmentSatisfied(user);

  device.lastUsedAt = new Date();
  await device.save();

  user.lastLoginAt = Date.now();
  await user.save();

  req.login(user, async (err) => {
    // Async req.login callback — NOT awaited by passport, so a throw here would
    // be an unhandledRejection that crashes the process. Route every failure
    // through next() instead.
    try {
      if (err) {
        return next(err);
      }

      // Possession of the device key plus the biometric/passcode that unlocks
      // it is two factors.
      if (req.session) req.session.mfaVerified = true;

      logger.info('User logged in (device credential)', {
        userId: user.id,
        email: user.email,
        deviceId: device.id
      });

      const token = await tokenService.generateToken(user);

      // Persist a session row (best-effort — never fail a valid login on it).
      try {
        await sessionService.recordSession(req, user, token);
      } catch (sessionErr) {
        logger.error('Failed to record session on device login', { userId: user.id, error: sessionErr.message });
      }

      const safeUser = user.toSafeObject();
      safeUser.roles = await tokenService.resolveUserRoles(user);

      res.json({
        message: 'Login successful',
        user: safeUser,
        token,
        device: { id: device.id }
      });
    } catch (loginCbErr) {
      next(loginCbErr);
    }
  });
}));

/**
 * DELETE /api/devices/:id
 * Revoke one of the caller's own device credentials
 */
router.delete('/:id', requireAuth, asyncHandler(async (req, res) => {
  const id = String(req.params.id || '').toLowerCase();

  // A malformed id can only ever be "not found" — and must not reach the
  // uuid comparison in Postgres, which would raise instead of matching nothing.
  if (!UUID_PATTERN.test(id)) {
    throw new AppError('Device not found', 404, 'DEVICE_NOT_FOUND');
  }

  const device = await DeviceCredential.findOne({
    where: {
      id,
      userId: req.user.id,
      revokedAt: null
    }
  });

  if (!device) {
    throw new AppError('Device not found', 404, 'DEVICE_NOT_FOUND');
  }

  device.revokedAt = new Date();
  await device.save();

  logger.info('Device credential revoked', {
    userId: req.user.id,
    deviceId: device.id
  });

  res.json({ message: 'Device revoked successfully' });
}));

module.exports = router;
