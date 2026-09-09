/**
 * ═══════════════════════════════════════════════════════════
 * Cross-post route (mounted under /atproto) — FEAT-069
 *
 *   POST /atproto/users/:userId/crosspost   { postId }
 *
 * Publishes an Exprsn timeline post to the caller's linked external PDS.
 * See src/identity/crosspostService.js for the full gate (verified
 * did:plc, linked PDS credential, ownership + visibility, moderateContent,
 * then pdsClient.putRecord) — this route is a thin HTTP adapter over it.
 *
 * Same owner-or-admin gate as the other per-user atproto routes
 * (routes/authGuard.js): a fresh CA bearer is validated against the CA on
 * every call, so a REVOKED CA token 401s before crosspostService ever runs
 * (FEAT-069 AC3).
 * ═══════════════════════════════════════════════════════════
 */

const express = require('express');
const { ownerOrAdmin } = require('./authGuard');
const crosspostService = require('../identity/crosspostService');

function createCrosspostRouter(models) {
  const router = express.Router();

  router.post('/users/:userId/crosspost', ownerOrAdmin, async (req, res) => {
    const { postId } = req.body || {};
    if (!postId) {
      return res.status(400).json({ error: 'invalid_body', message: 'postId is required' });
    }
    try {
      const result = await crosspostService.crosspost(models, req.params.userId, postId);
      res.status(201).json(result);
    } catch (err) {
      const status = err.status || 500;
      res.status(status).json({ error: err.code || 'crosspost_failed', message: err.message });
    }
  });

  return router;
}

module.exports = { createCrosspostRouter };
