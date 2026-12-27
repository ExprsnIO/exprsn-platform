/**
 * ═══════════════════════════════════════════════════════════════════════
 * Device Credential Validation Schemas (FEAT-104 / ADR-0006)
 *
 * These check SHAPE only. Whether a public key is a real P-256 point, or a
 * signature verifies, is decided by utils/deviceKeys — so those failures
 * surface as INVALID_PUBLIC_KEY / INVALID_PROOF / DEVICE_AUTH_FAILED rather
 * than a generic VALIDATION_ERROR.
 * ═══════════════════════════════════════════════════════════════════════
 */

const Joi = require('joi');

const PLATFORMS = ['ios', 'ipados', 'macos', 'watchos', 'visionos'];
const PROTECTIONS = ['biometry', 'userPresence'];

// Canonical 8-4-4-4-12 only. Joi's guid() also accepts brace-wrapped forms,
// which must never reach a Postgres uuid comparison or a signed message.
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Normalised to lowercase: the server's canonical id form, and the form used
// inside the signed authenticate message.
const deviceId = Joi.string()
  .trim()
  .lowercase()
  .pattern(UUID_PATTERN)
  .required()
  .messages({
    'string.pattern.base': 'deviceId must be a UUID',
    'any.required': 'deviceId is required'
  });

const optionalLabel = Joi.string()
  .trim()
  .max(100)
  .optional()
  .allow('', null);

/**
 * Enroll a device credential
 */
const deviceEnrollSchema = Joi.object({
  name: Joi.string()
    .trim()
    .min(1)
    .max(100)
    .required()
    .messages({
      'string.empty': 'Device name is required',
      'string.max': 'Device name must not exceed 100 characters',
      'any.required': 'Device name is required'
    }),
  platform: Joi.string()
    .valid(...PLATFORMS)
    .required()
    .messages({
      'any.only': `platform must be one of: ${PLATFORMS.join(', ')}`,
      'any.required': 'platform is required'
    }),
  // 65 bytes of X9.63 is 88 base64 characters; the ceiling just bounds input.
  publicKey: Joi.string()
    .max(256)
    .required()
    .messages({
      'any.required': 'publicKey is required'
    }),
  // An ECDSA P-256 DER signature is at most 72 bytes (96 base64 characters).
  proof: Joi.string()
    .max(256)
    .required()
    .messages({
      'any.required': 'proof is required'
    }),
  // Self-reported; defaults to the weaker claim so an omitted field can never
  // overstate how the key is protected.
  protection: Joi.string()
    .valid(...PROTECTIONS)
    .default('userPresence')
    .messages({
      'any.only': `protection must be one of: ${PROTECTIONS.join(', ')}`
    }),
  hardwareBacked: Joi.boolean()
    .strict()
    .default(false),
  model: optionalLabel,
  osVersion: optionalLabel,
  appVersion: optionalLabel
});

/**
 * Request a sign-in challenge
 */
const deviceChallengeSchema = Joi.object({
  deviceId
});

/**
 * Answer a sign-in challenge
 */
const deviceAuthenticateSchema = Joi.object({
  deviceId,
  challenge: Joi.string()
    .max(256)
    .required()
    .messages({
      'any.required': 'challenge is required'
    }),
  signature: Joi.string()
    .max(256)
    .required()
    .messages({
      'any.required': 'signature is required'
    })
});

module.exports = {
  UUID_PATTERN,
  deviceEnrollSchema,
  deviceChallengeSchema,
  deviceAuthenticateSchema
};
