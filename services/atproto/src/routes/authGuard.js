/**
 * ═══════════════════════════════════════════════════════════
 * Shared owner-or-admin guard for per-user atproto routes.
 *
 * Allows the admin service token (server-to-server, X-Service-Token) OR a
 * FRESH, valid CA bearer whose user id matches :userId. `validateCAToken`
 * (from @exprsn/shared) calls the CA's /api/tokens/validate on every single
 * request — there is no local caching in this middleware — so a REVOKED CA
 * token 401s here immediately, on the very next request. That is the
 * existing mechanism FEAT-069 AC3 ("a revoked CA token also stops
 * cross-posting") hooks into: the crosspost route below reuses this exact
 * guard rather than inventing a separate revocation channel.
 *
 * Extracted from routes/userDids.js (FEAT-069) so every per-user atproto
 * route — dids, pds-account, crosspost — shares one copy of this
 * security-critical check instead of three copies that could drift.
 * ═══════════════════════════════════════════════════════════
 */

const crypto = require('crypto');

let _validateCA = null;
function validateCA() {
  // Lazy-load @exprsn/shared (CA token middleware sets req.userId).
  if (!_validateCA) _validateCA = require('@exprsn/shared').validateCAToken({});
  return _validateCA;
}

function timingSafeEqual(a, b) {
  const ba = Buffer.from(String(a || ''));
  const bb = Buffer.from(String(b || ''));
  return ba.length === bb.length && crypto.timingSafeEqual(ba, bb);
}

/**
 * Allow the admin service token (server-to-server) OR a valid CA bearer whose
 * user id matches :userId. validateCAToken responds 401 itself on a bad token.
 */
function ownerOrAdmin(req, res, next) {
  const adminSecret = process.env.SERVICE_TOKEN_SECRET;
  if (adminSecret && timingSafeEqual(req.get('x-service-token'), adminSecret)) return next();
  return validateCA()(req, res, () => {
    if (req.userId && req.userId === req.params.userId) return next();
    return res.status(403).json({ error: 'forbidden', message: 'owner or admin token required' });
  });
}

module.exports = { ownerOrAdmin, timingSafeEqual };
