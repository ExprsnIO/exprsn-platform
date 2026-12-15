/**
 * ═══════════════════════════════════════════════════════════
 * Minimal PDS XRPC client (for did:plc labeler provisioning)
 *
 * A thin fetch wrapper over the AT-Protocol XRPC endpoints we need to stand up a
 * did:plc labeler: create a session, publish the app.bsky.labeler.service
 * record, and drive the PLC operation that adds our #atproto_label signing key +
 * #atproto_labeler service to the account's DID document.
 *
 * Kept dependency-free (no @atproto/api) — just JSON over HTTPS with the session
 * bearer token. The PLC update requires an email-delivered token
 * (requestPlcOperationSignature → signPlcOperation), so it's a guided 2-step.
 *
 * `untrusted: true` is REQUIRED whenever the PDS URL comes from a user (FEAT-069
 * account linking / cross-posting). The server would otherwise make requests to
 * any address the caller names (SSRF), including internal services and cloud
 * metadata. In that mode every request must be https, the host must resolve
 * only to public addresses (checked per request, as safeFetch.js does),
 * redirects are never followed, and each request has a hard timeout. The
 * labeler's own operator-configured PDS keeps the default (trusted) mode.
 * ═══════════════════════════════════════════════════════════
 */

const config = require('../../config');
const { readCapped, assertPublicHost } = require('../util/safeFetch');

const UNTRUSTED_TIMEOUT_MS = 10000;

class PdsClient {
  constructor({
    url,
    fetchImpl = fetch,
    maxBodyBytes = config.limits.pdsMaxBodyBytes,
    untrusted = false,
    timeoutMs = UNTRUSTED_TIMEOUT_MS,
  }) {
    if (!url) throw new Error('PDS url is required');
    this.untrusted = untrusted;
    this.timeoutMs = timeoutMs;
    this.url = url.replace(/\/+$/, '');
    this.fetch = fetchImpl;
    this.maxBodyBytes = maxBodyBytes;
    this.session = null;
  }

  async _xrpc(method, nsid, { body, query } = {}) {
    let path = `${this.url}/xrpc/${nsid}`;
    if (query) {
      const qs = new URLSearchParams(query).toString();
      if (qs) path += `?${qs}`;
    }
    const headers = { 'content-type': 'application/json' };
    if (this.session?.accessJwt) headers.authorization = `Bearer ${this.session.accessJwt}`;
    const init = { method, headers, body: body ? JSON.stringify(body) : undefined };
    let timer = null;
    if (this.untrusted) {
      let parsed;
      try {
        parsed = new URL(path);
      } catch (_) {
        throw new Error('invalid_pds_url');
      }
      if (parsed.protocol !== 'https:') throw new Error(`blocked_scheme:${parsed.protocol}`);
      // Re-checked on every request, not just at link time: DNS can change
      // between linking a credential and a later cross-post.
      // URL keeps IPv6 literals bracketed ([::1]); strip so the address check sees an IP.
      await assertPublicHost(parsed.hostname.replace(/^\[|\]$/g, ''));
      init.redirect = 'manual';
      const controller = new AbortController();
      timer = setTimeout(() => controller.abort(), this.timeoutMs);
      init.signal = controller.signal;
    }
    let res;
    try {
      res = await this.fetch(path, init);
    } finally {
      if (timer) clearTimeout(timer);
    }
    // Bounded read: never buffer an oversized upstream response (DoS guard).
    let text;
    try {
      text = await readCapped(res, this.maxBodyBytes);
    } catch (err) {
      if (err.message === 'response_too_large') {
        throw new Error(`XRPC ${nsid} response exceeded ${this.maxBodyBytes} bytes`);
      }
      throw err;
    }
    const json = text ? JSON.parse(text) : {};
    if (!res.ok) {
      const err = new Error(json.message || json.error || `XRPC ${nsid} ${res.status}`);
      err.status = res.status;
      err.body = json;
      throw err;
    }
    return json;
  }

  /** com.atproto.server.createSession — log in, returns { did, handle, accessJwt }. */
  async login(identifier, password) {
    this.session = await this._xrpc('POST', 'com.atproto.server.createSession', {
      body: { identifier, password },
    });
    return this.session;
  }

  /** com.atproto.repo.putRecord — write a record (e.g. app.bsky.labeler.service / self). */
  async putRecord({ repo, collection, rkey, record }) {
    return this._xrpc('POST', 'com.atproto.repo.putRecord', {
      body: { repo, collection, rkey, record },
    });
  }

  /** com.atproto.identity.getRecommendedDidCredentials — current creds to merge into. */
  async getRecommendedDidCredentials() {
    return this._xrpc('GET', 'com.atproto.identity.getRecommendedDidCredentials');
  }

  /** Ask the PDS to email a token authorizing a PLC operation. */
  async requestPlcOperationSignature() {
    return this._xrpc('POST', 'com.atproto.identity.requestPlcOperationSignature');
  }

  /** com.atproto.identity.signPlcOperation — PDS signs the op (needs email token). */
  async signPlcOperation(operation) {
    return this._xrpc('POST', 'com.atproto.identity.signPlcOperation', { body: operation });
  }

  /** com.atproto.identity.submitPlcOperation — publish the signed op to the directory. */
  async submitPlcOperation(operation) {
    return this._xrpc('POST', 'com.atproto.identity.submitPlcOperation', { body: { operation } });
  }
}

module.exports = { PdsClient };
