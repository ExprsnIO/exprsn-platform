# ADR-0006 — Device-bound key sign-in (Face ID / Touch ID) for native clients

- **Status:** proposed — implemented on branch `feat-103-apple-authenticator`; needs
  systems-architect sign-off before merge (changes the auth module's security surface)
- **Date:** 2026-09-28
- **Tickets:** FEAT-103 (Apple apps), FEAT-104 (auth device credentials)

## Context

The native Exprsn apps (`apple/`) must sign in with Face ID / Touch ID. Biometrics
are a *local* gate: the OS never gives an app the face or fingerprint, only a yes/no
that can unlock a secret. So "sign in with Face ID" needs a secret the server will
accept, and the auth module has none suitable today:

- CA bearer tokens and passport sessions both live **1 hour**
  (`tokenDefaults.expirySeconds`, `SESSION_LIFETIME`). A cached token behind Face ID
  would degrade to a password prompt every hour.
- Caching the **password** behind Face ID works with no server change but keeps a
  replayable, phishable, server-wide secret on the device, and cannot be revoked
  per device.
- **Passkeys / WebAuthn** need an associated domain (`apple-app-site-association`
  served from a real host with the app's team id), so they cannot work against a
  loopback dev gateway. `webauthn` exists only as MFA-policy scaffolding
  (`mfaPolicyService.js`).

## Decision

Add **device credentials** to the auth module: each device holds a P-256 private key
that never leaves it (Secure Enclave where available), gated by biometrics. The server
stores only the public key and authenticates the device by challenge-response. A
successful response mints the same `{ user, token }` a password login does.

This is deliberately the same shape as WebAuthn (per-device key pair, server
challenge, signature) without the browser/RP-ID machinery, so a later move to real
passkeys can reuse the `device_credentials` table.

### Wire contract (v1)

All routes are under `/auth/api/devices`. Binary values are **standard base64**
unless noted.

| Method | Path | Auth | Body | Success |
|---|---|---|---|---|
| POST | `/` | session or bearer (`requireAuth` + MFA-verified) + strict limiter | `name`, `platform`, `publicKey`, `proof`, optional `protection`, `hardwareBacked`, `model`, `osVersion`, `appVersion` | 201 `{ device }` |
| GET | `/` | session or bearer | — | 200 `{ devices: [device] }` (caller's own, active only) |
| DELETE | `/:id` | session or bearer | — | 200 `{ message }` |
| POST | `/challenge` | public + standard limiter | `deviceId` | 200 `{ challenge, expiresAt, expiresIn }` |
| POST | `/authenticate` | public + strict limiter | `deviceId`, `challenge`, `signature` | 200 `{ message, user, token, device: { id } }` |

Fields:

- `publicKey` — the P-256 public key in **X9.63 uncompressed** form: 65 bytes,
  `0x04 ‖ X ‖ Y`. (CryptoKit `x963Representation`.) It must be the canonical,
  padded standard-base64 encoding (88 characters), because the enrollment
  message signs that exact string.
- `deviceId` — a UUID. Accepted in any case in a request body, but the signed
  message uses it **lowercase**, exactly as the server returns it. A client must
  keep the id as the string it was given: round-tripping it through a UUID type
  that prints uppercase (Swift's `UUID.uuidString`) breaks every signature.
- `platform` — `ios` | `ipados` | `macos` | `watchos` | `visionos`.
- `protection` — `biometry` | `userPresence`: which local gate guards the key.
  Informational; the server cannot verify it.
- `hardwareBacked` — `true` when the key lives in the Secure Enclave. Informational.
- `challenge` — 32 random bytes, **base64url** (no padding).
- `signature` / `proof` — ECDSA over SHA-256, **ASN.1 DER** encoded.
  (CryptoKit `signature.derRepresentation`.)
- `device` — `{ id, name, platform, protection, hardwareBacked, keyFingerprint,
  model, osVersion, appVersion, createdAt, lastUsedAt }`. `keyFingerprint` is the
  lowercase hex SHA-256 of the X9.63 public key. The public key itself is never
  returned.

Signed messages (UTF-8, domain-separated so a signature for one purpose can never be
replayed for the other):

```
enroll:        exprsn-device-enroll:v1:<userId>:<publicKey base64>
authenticate:  exprsn-device-auth:v1:<deviceId>:<challenge>
```

### Server rules

1. **Enrollment requires a fully authenticated caller.** A user with MFA enabled must
   have completed it (a bearer implies this; a cookie session must have
   `mfaVerified === true`, else `403 MFA_REQUIRED`). A session held at the org
   MFA-enrollment hard gate cannot enroll either (`403 MFA_ENROLLMENT_REQUIRED`):
   "fully authenticated" means "could be issued a bearer". Enrollment verifies
   `proof` (proof of possession).
2. **Challenges are single-use, 60 s, bound to the `deviceId`** they were issued for.
   Consumed (deleted) before any validity check, as `exchangeCodes.js` does.
3. **`/challenge` is non-enumerating** — an unknown or revoked `deviceId` still gets a
   well-formed challenge.
4. **`/authenticate` fails uniformly** — unknown device, revoked device, bad/expired
   challenge, bad signature, inactive or locked user all return
   `401 DEVICE_AUTH_FAILED` with one message. The handler also does the same
   work on every path (one lookup, one key import, one signature check, against
   a decoy key when the device is unknown), so timing does not say why either.
   This is same-work, not constant-time. A request that is malformed, as opposed
   to refused, gets `400 VALIDATION_ERROR`, which reveals nothing about state.
5. **A device sign-in satisfies MFA** (`session.mfaVerified = true`): possession of the
   device key plus the biometric/passcode that unlocks it is two factors. The org
   MFA-*enrollment* hard gate still applies exactly as in `POST /api/auth/token`
   (`403 MFA_ENROLLMENT_REQUIRED`).
6. **Same session bookkeeping as password login** — `req.login`,
   `tokenService.generateToken`, `sessionService.recordSession`, so device sign-ins
   appear in `/api/sessions` and are revocable there.
7. **Revocation is immediate** — a revoked credential can never authenticate again.
   At most 10 active credentials per user (`403 DEVICE_LIMIT_REACHED`).
8. Re-enrolling a public key that is already active is `409 DEVICE_ALREADY_ENROLLED`.

Error codes: `VALIDATION_ERROR` (400), `INVALID_PUBLIC_KEY` (400),
`INVALID_PROOF` (400), `DEVICE_AUTH_FAILED` (401), `MFA_REQUIRED` (403),
`MFA_ENROLLMENT_REQUIRED` (403), `DEVICE_LIMIT_REACHED` (403),
`DEVICE_NOT_FOUND` (404), `DEVICE_ALREADY_ENROLLED` (409).

### Client rules

- The private key is created with a biometric access control
  (`.biometryCurrentSet`), so re-enrolling a face or fingerprint invalidates it and
  forces a password sign-in + re-enrollment. Where biometrics are unavailable the
  client may fall back to `.userPresence` and must report `protection: userPresence`.
- The bearer token is held **in memory only**, as the SPA does. Nothing replayable
  against the server is written to disk.
- TLS trust is the system default. The only exception is compiled into `DEBUG`
  builds and applies only to loopback hosts, for the dev self-signed certificate.

## Consequences

- New table `auth.device_credentials`. `db:migrate` (sync) creates new tables, so no
  hand-written migration is needed for a fresh table.
- The challenge store is per-process memory, like `exchangeCodes.js`. That is correct
  for the single-gateway MVP and must move to Redis with it (STATUS #3).
- `protection` and `hardwareBacked` are self-reported. Enforcing hardware-backed keys
  needs App Attest — deliberately out of scope here.
- Password + MFA remains the only way to enroll, and the recovery path when a device
  key is invalidated or lost.

- Revoking a credential stops future sign-ins. It does not end sessions that
  credential already opened; those are ended from `/api/sessions`.
- `/authenticate` and enrollment share the strict limiter (10 per 15 minutes per
  address) with password login. A client that locks often will meet it, so the
  Apple apps treat a rate-limited sign-in as "offline", not as a failure.

## Verification

Verified on 2026-09-29:

- `services/auth/tests/deviceKeys.test.js` and `devices.handlers.test.js`: 118 pass.
- Signatures made by CryptoKit verify in `utils/deviceKeys.js`, and the
  domain-separation and case-sensitivity rules reject what they should.
- The iOS app, in the Simulator, enrolled and then signed in with Face ID over
  TLS against a stand-in server that used `utils/deviceKeys.js` for every check.

Not yet verified:

- `services/auth/tests/devices.test.js` (66 tests) has never run: it needs
  Postgres, which was unavailable. The route handlers have therefore only run
  with their models stubbed.
- `npm run db:check`, the partial unique index, and the user-delete cascade
  against a real database.
- The Secure Enclave path, which the Simulator cannot exercise.

## Open questions for sign-off

1. Rule 5 — should a `userPresence` (passcode-fallback) credential also satisfy MFA,
   or only `biometry`?
2. Should org policy be able to disable device sign-in, alongside `allowedMethods`?
3. Should device sign-in have its own rate-limit budget, separate from password login?
4. The enrollment proof has no server nonce. It can only be replayed by someone
   already authenticated as that user (to re-enroll a key they revoked). Accept,
   or add an enrollment challenge?
5. Should revoking a credential also end the sessions it opened?
