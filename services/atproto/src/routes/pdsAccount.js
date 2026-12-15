/**
 * ═══════════════════════════════════════════════════════════
 * External PDS session-credential routes (mounted under /atproto) — FEAT-069
 *
 *   GET    /atproto/users/:userId/pds-account   → status (no secret material)
 *   PUT    /atproto/users/:userId/pds-account   → link: verify by logging
 *                                                  into the PDS, cross-check
 *                                                  against the verified
 *                                                  did:plc, then store the
 *                                                  credential in Vault
 *   DELETE /atproto/users/:userId/pds-account   → unlink: revoke the Vault
 *                                                  secret
 *
 * Requires an already-VERIFIED did:plc (routes/userDids.js +
 * src/identity/proofOfControl.js — FEAT-069 AC1). This router only stores
 * the session credential needed to actually POST as that already-proven
 * identity; it does not itself prove DID ownership.
 *
 * Same owner-or-admin gate as routes/userDids.js (routes/authGuard.js): a
 * fresh CA bearer is required on every request, so a REVOKED CA token 401s
 * here exactly like everywhere else in the module — this is the mechanism
 * FEAT-069 AC3 hooks into rather than inventing a new revocation channel.
 * ═══════════════════════════════════════════════════════════
 */

const express = require('express');
const { ownerOrAdmin } = require('./authGuard');
const pdsCredentialStore = require('../identity/pdsCredentialStore');
const { PdsClient } = require('../identity/pdsClient');

function createPdsAccountRouter(models) {
  const router = express.Router();

  router.get('/users/:userId/pds-account', ownerOrAdmin, async (req, res) => {
    try {
      const result = await pdsCredentialStore.status(req.params.userId);
      res.json(result);
    } catch (err) {
      res.status(500).json({ error: 'pds_account_status_failed', message: err.message });
    }
  });

  router.put('/users/:userId/pds-account', ownerOrAdmin, async (req, res) => {
    const { pdsUrl, identifier, appPassword } = req.body || {};
    const { userId } = req.params;

    if (!pdsUrl || !identifier || !appPassword) {
      return res.status(400).json({
        error: 'invalid_body',
        message: 'pdsUrl, identifier and appPassword are required',
      });
    }

    try {
      const row = await models.UserDid.findByPk(userId);
      if (!row || !row.didPlcVerified) {
        return res.status(428).json({
          error: 'did_not_verified',
          message: 'Link and verify an external did:plc first (PUT/POST /atproto/users/:userId/dids…)',
        });
      }

      let session;
      try {
        const pds = new PdsClient({ url: pdsUrl, untrusted: true });
        session = await pds.login(identifier, appPassword);
      } catch (_err) {
        // Never echo the upstream PDS error verbatim — it could embed the
        // identifier/password the caller sent. Never log appPassword either.
        return res.status(400).json({
          error: 'pds_login_failed',
          message: 'Could not authenticate with the supplied PDS credentials',
        });
      }

      if (session.did !== row.didPlc) {
        return res.status(409).json({
          error: 'did_mismatch',
          message: 'These credentials do not belong to your verified did:plc',
        });
      }

      await pdsCredentialStore.store(userId, { pdsUrl, identifier, appPassword });
      res.json({ linked: true, pdsUrl, identifier });
    } catch (err) {
      res.status(500).json({ error: 'pds_account_link_failed', message: err.message });
    }
  });

  router.delete('/users/:userId/pds-account', ownerOrAdmin, async (req, res) => {
    try {
      await pdsCredentialStore.revoke(req.params.userId);
      res.json({ revoked: true });
    } catch (err) {
      res.status(500).json({ error: 'pds_account_unlink_failed', message: err.message });
    }
  });

  return router;
}

module.exports = { createPdsAccountRouter };
