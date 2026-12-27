/**
 * Device Credential Tests (FEAT-104 / ADR-0006)
 * Route tests for enroll → challenge → authenticate, against the real auth app
 * and the live test Postgres (mirrors session.test.js).
 *
 * Every key pair is a real P-256 pair and every signature a real ECDSA-SHA256
 * DER signature — the same bytes a CryptoKit client sends.
 */

const request = require('supertest');
const bcrypt = require('bcrypt');
const crypto = require('crypto');
const app = require('../src/app');
const deviceKeys = require('../src/utils/deviceKeys');
const {
  setupTestDatabase,
  teardownTestDatabase,
  clearDatabase,
  createTestUser,
  createTestOrganization
} = require('./helpers/testDatabase');

const PW = 'Test123!@#';

const DEVICE_FIELDS = [
  'appVersion',
  'createdAt',
  'hardwareBacked',
  'id',
  'keyFingerprint',
  'lastUsedAt',
  'model',
  'name',
  'osVersion',
  'platform',
  'protection'
];

/**
 * A fresh device: private key + the public key exactly as a client sends it
 * (X9.63 uncompressed, standard base64).
 */
function makeDevice() {
  const { publicKey, privateKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const jwk = publicKey.export({ format: 'jwk' });
  const raw = Buffer.concat([
    Buffer.from([0x04]),
    Buffer.from(jwk.x, 'base64url'),
    Buffer.from(jwk.y, 'base64url')
  ]);
  return {
    privateKey,
    publicKey: raw.toString('base64'),
    fingerprint: crypto.createHash('sha256').update(raw).digest('hex')
  };
}

/** ECDSA-SHA256, DER encoded, standard base64. */
function sign(privateKey, message) {
  return crypto.sign('sha256', Buffer.from(message, 'utf8'), privateKey).toString('base64');
}

function enrollProof(device, userId) {
  return sign(device.privateKey, `exprsn-device-enroll:v1:${userId}:${device.publicKey}`);
}

function authSignature(device, deviceId, challenge) {
  return sign(device.privateKey, `exprsn-device-auth:v1:${deviceId}:${challenge}`);
}

function enrollBody(device, userId, overrides = {}) {
  return {
    name: 'Test iPhone',
    platform: 'ios',
    publicKey: device.publicKey,
    proof: enrollProof(device, userId),
    protection: 'biometry',
    hardwareBacked: true,
    model: 'iPhone17,1',
    osVersion: '26.0',
    appVersion: '1.0.0',
    ...overrides
  };
}

describe('Device credentials', () => {
  let models;

  beforeAll(async () => {
    const db = await setupTestDatabase();
    models = db.models;
  });

  afterAll(async () => {
    await teardownTestDatabase();
  });

  beforeEach(async () => {
    await clearDatabase();
    jest.clearAllMocks();
  });

  /** Create a user and log in with the password; returns cookie agent + bearer. */
  async function createAndLogin(email, overrides = {}) {
    const user = await createTestUser({
      email,
      password: await bcrypt.hash(PW, 12),
      ...overrides
    });
    const agent = request.agent(app);
    const res = await agent.post('/api/auth/login').send({ email, password: PW }).expect(200);
    return { user, agent, token: res.body.token };
  }

  /** Enroll `device` for the bearer's user; returns the supertest response. */
  function enroll(token, device, userId, overrides = {}) {
    return request(app)
      .post('/api/devices')
      .set('Authorization', `Bearer ${token}`)
      .send(enrollBody(device, userId, overrides));
  }

  async function requestChallenge(deviceId) {
    const res = await request(app)
      .post('/api/devices/challenge')
      .send({ deviceId })
      .expect(200);
    return res.body.challenge;
  }

  /** Full challenge → authenticate round trip with a fresh (cookie-less) client. */
  async function signIn(device, deviceId, client = request(app)) {
    const challenge = await requestChallenge(deviceId);
    return client
      .post('/api/devices/authenticate')
      .send({
        deviceId,
        challenge,
        signature: authSignature(device, deviceId, challenge)
      });
  }

  /** Assert the one uniform failure response (rule 4). */
  function expectUniformFailure(res) {
    expect(res.status).toBe(401);
    const { correlationId, ...body } = res.body;
    expect(body).toEqual({
      error: 'DEVICE_AUTH_FAILED',
      message: 'Device authentication failed'
    });
    expect(res.body.token).toBeUndefined();
    expect(res.body.user).toBeUndefined();
  }

  describe('Happy path', () => {
    test('enroll → challenge → authenticate returns a usable bearer', async () => {
      const { user, token } = await createAndLogin('happy@example.com');
      const device = makeDevice();

      // Enroll
      const enrolled = await enroll(token, device, user.id).expect(201);
      const deviceId = enrolled.body.device.id;
      expect(deviceId).toBeTruthy();

      // Challenge
      const challengeRes = await request(app)
        .post('/api/devices/challenge')
        .send({ deviceId })
        .expect(200);

      expect(Object.keys(challengeRes.body).sort()).toEqual(['challenge', 'expiresAt', 'expiresIn']);
      expect(challengeRes.body.challenge).toMatch(/^[A-Za-z0-9_-]{43}$/);
      expect(challengeRes.body.expiresIn).toBe(60);
      expect(new Date(challengeRes.body.expiresAt).getTime()).toBeGreaterThan(Date.now());
      expect(new Date(challengeRes.body.expiresAt).getTime()).toBeLessThanOrEqual(Date.now() + 60000);

      // Authenticate
      const { challenge } = challengeRes.body;
      const authRes = await request(app)
        .post('/api/devices/authenticate')
        .send({
          deviceId,
          challenge,
          signature: authSignature(device, deviceId, challenge)
        })
        .expect(200);

      expect(Object.keys(authRes.body).sort()).toEqual(['device', 'message', 'token', 'user']);
      expect(authRes.body.message).toBe('Login successful');
      expect(authRes.body.device).toEqual({ id: deviceId });
      expect(authRes.body.user.id).toBe(user.id);
      expect(authRes.body.user.email).toBe('happy@example.com');
      expect(Array.isArray(authRes.body.user.roles)).toBe(true);
      expect(authRes.body.token).toBeTruthy();
      expect(authRes.body.token).not.toBe(token); // a NEW bearer, not the enrolling one

      // The bearer is real: it authenticates a fresh, cookie-less client.
      const sessions = await request(app)
        .get('/api/sessions')
        .set('Authorization', `Bearer ${authRes.body.token}`)
        .expect(200);
      expect(sessions.body.sessions.find(s => s.isCurrent)).toBeTruthy();

      const me = await request(app)
        .get('/api/auth/me')
        .set('Authorization', `Bearer ${authRes.body.token}`)
        .expect(200);
      expect(me.body.user.id).toBe(user.id);
    });

    test('enroll returns exactly the contract device shape', async () => {
      const { user, token } = await createAndLogin('shape@example.com');
      const device = makeDevice();

      const res = await enroll(token, device, user.id).expect(201);

      expect(Object.keys(res.body)).toEqual(['device']);
      expect(Object.keys(res.body.device).sort()).toEqual(DEVICE_FIELDS);
      expect(res.body.device).toMatchObject({
        name: 'Test iPhone',
        platform: 'ios',
        protection: 'biometry',
        hardwareBacked: true,
        keyFingerprint: device.fingerprint,
        model: 'iPhone17,1',
        osVersion: '26.0',
        appVersion: '1.0.0',
        lastUsedAt: null
      });
      expect(res.body.device.keyFingerprint).toMatch(/^[0-9a-f]{64}$/);
      expect(new Date(res.body.device.createdAt).getTime()).not.toBeNaN();
    });

    test('optional fields may be omitted', async () => {
      const { user, token } = await createAndLogin('minimal@example.com');
      const device = makeDevice();

      const res = await request(app)
        .post('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .send({
          name: 'Minimal Mac',
          platform: 'macos',
          publicKey: device.publicKey,
          proof: enrollProof(device, user.id)
        })
        .expect(201);

      expect(Object.keys(res.body.device).sort()).toEqual(DEVICE_FIELDS);
      expect(res.body.device).toMatchObject({
        name: 'Minimal Mac',
        platform: 'macos',
        protection: 'userPresence', // never over-claims when unreported
        hardwareBacked: false,
        model: null,
        osVersion: null,
        appVersion: null
      });
    });

    test('a cookie session can enroll too', async () => {
      const { user, agent } = await createAndLogin('cookie@example.com');
      const device = makeDevice();

      const res = await agent
        .post('/api/devices')
        .send(enrollBody(device, user.id))
        .expect(201);

      expect(res.body.device.keyFingerprint).toBe(device.fingerprint);
    });

    test('the public key is never returned', async () => {
      const { user, token } = await createAndLogin('nokey@example.com');
      const device = makeDevice();

      const enrolled = await enroll(token, device, user.id).expect(201);
      const listed = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .expect(200);
      const authed = await signIn(device, enrolled.body.device.id);
      expect(authed.status).toBe(200);

      for (const res of [enrolled, listed, authed]) {
        const text = JSON.stringify(res.body);
        expect(text).not.toContain(device.publicKey);
        expect(text).not.toContain('publicKey');
      }
    });

    test('authenticate stamps lastUsedAt and lastLoginAt', async () => {
      const { user, token } = await createAndLogin('stamps@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);
      expect(enrolled.body.device.lastUsedAt).toBeNull();

      const before = Date.now();
      const authed = await signIn(device, enrolled.body.device.id);
      expect(authed.status).toBe(200);

      const row = await models.DeviceCredential.findByPk(enrolled.body.device.id);
      expect(row.lastUsedAt).toBeInstanceOf(Date);
      expect(row.lastUsedAt.getTime()).toBeGreaterThanOrEqual(before - 1000);

      await user.reload();
      expect(Number(user.lastLoginAt)).toBeGreaterThanOrEqual(before - 1000);

      const listed = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${authed.body.token}`)
        .expect(200);
      expect(listed.body.devices[0].lastUsedAt).toBeTruthy();
    });

    test('the same device can sign in repeatedly, each time with a fresh challenge', async () => {
      const { user, token } = await createAndLogin('repeat@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      const first = await signIn(device, enrolled.body.device.id);
      const second = await signIn(device, enrolled.body.device.id);

      expect(first.status).toBe(200);
      expect(second.status).toBe(200);
      expect(first.body.token).not.toBe(second.body.token);
    });

    test('deviceId is accepted in upper case (Swift UUID.uuidString)', async () => {
      const { user, token } = await createAndLogin('uppercase@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);
      const deviceId = enrolled.body.device.id;

      const challenge = await requestChallenge(deviceId.toUpperCase());
      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({
          deviceId: deviceId.toUpperCase(),
          challenge,
          // The signed message always carries the canonical lowercase id.
          signature: authSignature(device, deviceId, challenge)
        });

      expect(res.status).toBe(200);
      expect(res.body.device).toEqual({ id: deviceId });
    });
  });

  describe('Session bookkeeping (rule 6)', () => {
    test('a device sign-in persists a session row carrying the CA token id', async () => {
      const { user, token } = await createAndLogin('bookkeeping@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      const authed = await signIn(device, enrolled.body.device.id);
      expect(authed.status).toBe(200);

      const session = await models.Session.findOne({ where: { caTokenId: authed.body.token } });
      expect(session).toBeTruthy();
      expect(session.userId).toBe(user.id);
      expect(session.active).toBe(true);
    });

    test('a device sign-in appears in /api/sessions and is revocable there', async () => {
      const { user, agent, token } = await createAndLogin('revocable@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      const authed = await signIn(device, enrolled.body.device.id);
      expect(authed.status).toBe(200);
      const deviceToken = authed.body.token;

      const session = await models.Session.findOne({ where: { caTokenId: deviceToken } });
      const listed = await agent.get('/api/sessions').expect(200);
      expect(listed.body.sessions.map(s => s.id)).toContain(session.id);

      // The password session revokes the device session...
      await agent.delete(`/api/sessions/${session.id}`).expect(200);

      // ...and the device's bearer stops working.
      const res = await request(app)
        .get('/api/sessions')
        .set('Authorization', `Bearer ${deviceToken}`)
        .expect(401);
      expect(res.body.error).toBe('NOT_AUTHENTICATED');
    });

    test('a device sign-in establishes a passport session', async () => {
      const { user, token } = await createAndLogin('passport@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      const client = request.agent(app);
      const authed = await signIn(device, enrolled.body.device.id, client);
      expect(authed.status).toBe(200);

      // Cookie only — no Authorization header.
      const me = await client.get('/api/auth/me').expect(200);
      expect(me.body.user.id).toBe(user.id);
    });
  });

  describe('MFA (rules 1 and 5)', () => {
    test('a device sign-in satisfies MFA: an MFA user gets the bearer directly', async () => {
      const { user, token } = await createAndLogin('mfa-direct@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      await user.update({ mfaEnabled: true, mfaSecret: 'JBSWY3DPEHPK3PXP' });

      const client = request.agent(app);
      const authed = await signIn(device, enrolled.body.device.id, client);

      expect(authed.status).toBe(200);
      expect(authed.body.token).toBeTruthy();
      expect(authed.body.mfaRequired).toBeUndefined();
      expect(authed.body.mfaToken).toBeUndefined();

      // The session is MFA-verified: a re-mint is allowed.
      const remint = await client.post('/api/auth/token').expect(200);
      expect(remint.body.token).toBeTruthy();
    });

    test('a cookie session that has not completed MFA cannot enroll', async () => {
      const { user, agent } = await createAndLogin('mfa-cookie@example.com');
      // MFA switched on behind this session's back: it never passed the MFA step.
      await user.update({ mfaEnabled: true, mfaSecret: 'JBSWY3DPEHPK3PXP' });
      const device = makeDevice();

      const res = await agent
        .post('/api/devices')
        .send(enrollBody(device, user.id))
        .expect(403);

      expect(res.body.error).toBe('MFA_REQUIRED');
      expect(await models.DeviceCredential.count()).toBe(0);
    });

    test('a bearer implies MFA was satisfied, so an MFA user can enroll with one', async () => {
      const { user, token } = await createAndLogin('mfa-bearer@example.com');
      await user.update({ mfaEnabled: true, mfaSecret: 'JBSWY3DPEHPK3PXP' });
      const device = makeDevice();

      await enroll(token, device, user.id).expect(201);
    });

    test('the org MFA-enrollment hard gate still applies to device sign-in', async () => {
      const { user, token } = await createAndLogin('gate-auth@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      // The user's org now requires MFA, with no grace left.
      const org = await createTestOrganization({
        status: 'active',
        settings: {
          requireMfa: true,
          mfa: { allowedMethods: ['totp', 'backup_codes'], enrollmentGracePeriodDays: 0, rememberDeviceDays: 0 }
        }
      });
      await models.OrganizationMember.create({
        organizationId: org.id, userId: user.id, role: 'member', status: 'active'
      });

      const res = await signIn(device, enrolled.body.device.id);

      expect(res.status).toBe(403);
      expect(res.body.error).toBe('MFA_ENROLLMENT_REQUIRED');
      expect(res.body.token).toBeUndefined();
    });

    test('a hard-gated session cannot enroll a device', async () => {
      const org = await createTestOrganization({
        status: 'active',
        settings: {
          requireMfa: true,
          mfa: { allowedMethods: ['totp', 'backup_codes'], enrollmentGracePeriodDays: 0, rememberDeviceDays: 0 }
        }
      });
      const user = await createTestUser({
        email: 'gate-enroll@example.com',
        password: await bcrypt.hash(PW, 12)
      });
      await models.OrganizationMember.create({
        organizationId: org.id, userId: user.id, role: 'member', status: 'active'
      });

      // Hard-gated login: session cookie, but no bearer.
      const agent = request.agent(app);
      const login = await agent
        .post('/api/auth/login')
        .send({ email: 'gate-enroll@example.com', password: PW })
        .expect(200);
      expect(login.body.token).toBeUndefined();

      const device = makeDevice();
      const res = await agent
        .post('/api/devices')
        .send(enrollBody(device, user.id))
        .expect(403);

      expect(res.body.error).toBe('MFA_ENROLLMENT_REQUIRED');
      expect(await models.DeviceCredential.count()).toBe(0);
    });
  });

  describe('Enrollment', () => {
    test('requires authentication', async () => {
      const device = makeDevice();

      const res = await request(app)
        .post('/api/devices')
        .send(enrollBody(device, '3f2504e0-4f89-41d3-9a0c-0305e82c3301'))
        .expect(401);

      expect(res.body.error).toBe('NOT_AUTHENTICATED');
      expect(await models.DeviceCredential.count()).toBe(0);
    });

    test('rejects an invalid bearer', async () => {
      const device = makeDevice();

      const res = await request(app)
        .post('/api/devices')
        .set('Authorization', 'Bearer not-a-real-token')
        .send(enrollBody(device, '3f2504e0-4f89-41d3-9a0c-0305e82c3301'))
        .expect(401);

      expect(res.body.error).toBe('NOT_AUTHENTICATED');
    });

    test('rejects a proof signed by a different key', async () => {
      const { user, token } = await createAndLogin('badproof@example.com');
      const device = makeDevice();
      const impostor = makeDevice();

      const res = await enroll(token, device, user.id, {
        proof: enrollProof({ ...impostor, publicKey: device.publicKey }, user.id)
      }).expect(400);

      expect(res.body.error).toBe('INVALID_PROOF');
      expect(await models.DeviceCredential.count()).toBe(0);
    });

    test('rejects a proof made for a different user', async () => {
      const { token } = await createAndLogin('proof-a@example.com');
      const other = await createTestUser({ email: 'proof-b@example.com' });
      const device = makeDevice();

      const res = await request(app)
        .post('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .send(enrollBody(device, other.id))
        .expect(400);

      expect(res.body.error).toBe('INVALID_PROOF');
    });

    test('rejects a challenge-response signature presented as a proof (domain separation)', async () => {
      const { user, token } = await createAndLogin('domain@example.com');
      const device = makeDevice();

      const res = await enroll(token, device, user.id, {
        proof: authSignature(device, user.id, device.publicKey)
      }).expect(400);

      expect(res.body.error).toBe('INVALID_PROOF');
    });

    test('rejects a garbage proof', async () => {
      const { user, token } = await createAndLogin('garbage@example.com');
      const device = makeDevice();

      const res = await enroll(token, device, user.id, { proof: 'not-a-signature' }).expect(400);

      expect(res.body.error).toBe('INVALID_PROOF');
    });

    test('rejects a malformed public key', async () => {
      const { user, token } = await createAndLogin('badkey@example.com');
      const device = makeDevice();

      const offCurve = Buffer.from(device.publicKey, 'base64');
      offCurve[64] ^= 0x01;

      const candidates = [
        'not-a-key',
        Buffer.from(device.publicKey, 'base64').subarray(0, 64).toString('base64'), // short
        Buffer.from(device.publicKey, 'base64').subarray(1).toString('base64'),     // no 0x04
        offCurve.toString('base64')                                                 // not a point
      ];

      for (const publicKey of candidates) {
        const res = await enroll(token, device, user.id, { publicKey }).expect(400);
        expect(res.body.error).toBe('INVALID_PUBLIC_KEY');
      }
      expect(await models.DeviceCredential.count()).toBe(0);
    });

    test('validates the request body', async () => {
      const { user, token } = await createAndLogin('validation@example.com');
      const device = makeDevice();

      const bodies = [
        enrollBody(device, user.id, { name: undefined }),
        enrollBody(device, user.id, { name: '' }),
        enrollBody(device, user.id, { name: 'x'.repeat(101) }),
        enrollBody(device, user.id, { platform: 'android' }),
        enrollBody(device, user.id, { platform: undefined }),
        enrollBody(device, user.id, { protection: 'none' }),
        enrollBody(device, user.id, { hardwareBacked: 'yes' }),
        enrollBody(device, user.id, { publicKey: undefined }),
        enrollBody(device, user.id, { proof: undefined })
      ];

      for (const body of bodies) {
        const res = await request(app)
          .post('/api/devices')
          .set('Authorization', `Bearer ${token}`)
          .send(body)
          .expect(400);
        expect(res.body.error).toBe('VALIDATION_ERROR');
      }
      expect(await models.DeviceCredential.count()).toBe(0);
    });

    test('accepts every contract platform', async () => {
      const { user, token } = await createAndLogin('platforms@example.com');

      for (const platform of ['ios', 'ipados', 'macos', 'watchos', 'visionos']) {
        const res = await enroll(token, makeDevice(), user.id, { platform }).expect(201);
        expect(res.body.device.platform).toBe(platform);
      }
    });

    test('re-enrolling an active key is a 409', async () => {
      const { user, token } = await createAndLogin('dup@example.com');
      const device = makeDevice();

      await enroll(token, device, user.id).expect(201);
      const res = await enroll(token, device, user.id, { name: 'Same key again' }).expect(409);

      expect(res.body.error).toBe('DEVICE_ALREADY_ENROLLED');
      expect(await models.DeviceCredential.count()).toBe(1);
    });

    test('a key active for one user cannot be enrolled by another', async () => {
      const a = await createAndLogin('dup-a@example.com');
      const b = await createAndLogin('dup-b@example.com');
      const device = makeDevice();

      await enroll(a.token, device, a.user.id).expect(201);
      const res = await enroll(b.token, device, b.user.id).expect(409);

      expect(res.body.error).toBe('DEVICE_ALREADY_ENROLLED');
    });

    test('a revoked key can be enrolled again', async () => {
      const { user, token } = await createAndLogin('reenroll@example.com');
      const device = makeDevice();

      const first = await enroll(token, device, user.id).expect(201);
      await request(app)
        .delete(`/api/devices/${first.body.device.id}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      const second = await enroll(token, device, user.id).expect(201);

      expect(second.body.device.id).not.toBe(first.body.device.id);
      expect(second.body.device.keyFingerprint).toBe(first.body.device.keyFingerprint);
    });

    test('enforces the limit of 10 active devices per user', async () => {
      const { user, token } = await createAndLogin('limit@example.com');

      for (let i = 0; i < 10; i++) {
        await enroll(token, makeDevice(), user.id, { name: `Device ${i + 1}` }).expect(201);
      }

      const res = await enroll(token, makeDevice(), user.id, { name: 'Device 11' }).expect(403);

      expect(res.body.error).toBe('DEVICE_LIMIT_REACHED');
      expect(await models.DeviceCredential.count({ where: { userId: user.id } })).toBe(10);
    });

    test('revoked devices do not count toward the limit', async () => {
      const { user, token } = await createAndLogin('limit-revoked@example.com');

      const ids = [];
      for (let i = 0; i < 10; i++) {
        const res = await enroll(token, makeDevice(), user.id, { name: `Device ${i + 1}` }).expect(201);
        ids.push(res.body.device.id);
      }

      await request(app)
        .delete(`/api/devices/${ids[0]}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      await enroll(token, makeDevice(), user.id, { name: 'Replacement' }).expect(201);
    });

    test('the limit is per user', async () => {
      const a = await createAndLogin('limit-a@example.com');
      const b = await createAndLogin('limit-b@example.com');

      for (let i = 0; i < 10; i++) {
        await enroll(a.token, makeDevice(), a.user.id).expect(201);
      }

      await enroll(b.token, makeDevice(), b.user.id).expect(201);
    });
  });

  describe('Challenge (rule 3: non-enumerating)', () => {
    test('an unknown device still gets a well-formed challenge', async () => {
      const res = await request(app)
        .post('/api/devices/challenge')
        .send({ deviceId: '3f2504e0-4f89-41d3-9a0c-0305e82c3301' })
        .expect(200);

      expect(Object.keys(res.body).sort()).toEqual(['challenge', 'expiresAt', 'expiresIn']);
      expect(res.body.challenge).toMatch(/^[A-Za-z0-9_-]{43}$/);
      expect(res.body.expiresIn).toBe(60);
    });

    test('a revoked device still gets a well-formed challenge', async () => {
      const { user, token } = await createAndLogin('challenge-revoked@example.com');
      const enrolled = await enroll(token, makeDevice(), user.id).expect(201);
      await request(app)
        .delete(`/api/devices/${enrolled.body.device.id}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      const res = await request(app)
        .post('/api/devices/challenge')
        .send({ deviceId: enrolled.body.device.id })
        .expect(200);

      expect(res.body.challenge).toMatch(/^[A-Za-z0-9_-]{43}$/);
    });

    test('known and unknown devices get the same response shape', async () => {
      const { user, token } = await createAndLogin('challenge-same@example.com');
      const enrolled = await enroll(token, makeDevice(), user.id).expect(201);

      const known = await request(app)
        .post('/api/devices/challenge')
        .send({ deviceId: enrolled.body.device.id })
        .expect(200);
      const unknown = await request(app)
        .post('/api/devices/challenge')
        .send({ deviceId: '9c858901-8a57-4791-81fe-4c455b099bc9' })
        .expect(200);

      expect(Object.keys(known.body).sort()).toEqual(Object.keys(unknown.body).sort());
      expect(known.body.expiresIn).toBe(unknown.body.expiresIn);
      expect(known.body.challenge).toHaveLength(unknown.body.challenge.length);
    });

    test('needs no authentication', async () => {
      await request(app)
        .post('/api/devices/challenge')
        .send({ deviceId: '3f2504e0-4f89-41d3-9a0c-0305e82c3301' })
        .expect(200);
    });

    test('rejects a missing or malformed deviceId', async () => {
      for (const body of [{}, { deviceId: '' }, { deviceId: 'not-a-uuid' }, { deviceId: 12345 }]) {
        const res = await request(app)
          .post('/api/devices/challenge')
          .send(body)
          .expect(400);
        expect(res.body.error).toBe('VALIDATION_ERROR');
      }
    });
  });

  describe('Authenticate (rule 4: uniform failure)', () => {
    async function enrolledDevice(email, overrides = {}) {
      const login = await createAndLogin(email, overrides);
      const device = makeDevice();
      const res = await enroll(login.token, device, login.user.id).expect(201);
      return { ...login, device, deviceId: res.body.device.id };
    }

    test('wrong signature', async () => {
      const { deviceId } = await enrolledDevice('wrong-sig@example.com');
      const impostor = makeDevice();

      const res = await signIn(impostor, deviceId);

      expectUniformFailure(res);
    });

    test('garbage signature', async () => {
      const { deviceId } = await enrolledDevice('garbage-sig@example.com');
      const challenge = await requestChallenge(deviceId);

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: 'not-a-signature' });

      expectUniformFailure(res);
    });

    test('an enrollment proof replayed as a signature', async () => {
      const { user, device, deviceId } = await enrolledDevice('replay-proof@example.com');
      const challenge = await requestChallenge(deviceId);

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: enrollProof(device, user.id) });

      expectUniformFailure(res);
    });

    test('replayed challenge', async () => {
      const { device, deviceId } = await enrolledDevice('replay@example.com');
      const challenge = await requestChallenge(deviceId);
      const body = { deviceId, challenge, signature: authSignature(device, deviceId, challenge) };

      await request(app).post('/api/devices/authenticate').send(body).expect(200);
      const res = await request(app).post('/api/devices/authenticate').send(body);

      expectUniformFailure(res);
    });

    test('a failed attempt burns the challenge', async () => {
      const { device, deviceId } = await enrolledDevice('burn@example.com');
      const impostor = makeDevice();
      const challenge = await requestChallenge(deviceId);

      const bad = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(impostor, deviceId, challenge) });
      expectUniformFailure(bad);

      // Even the rightful device cannot reuse it.
      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) });
      expectUniformFailure(res);
    });

    test('challenge issued for a different device', async () => {
      const a = await enrolledDevice('cross-a@example.com');
      const b = await enrolledDevice('cross-b@example.com');

      // Device A presents a challenge that was issued to device B.
      const challenge = await requestChallenge(b.deviceId);
      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({
          deviceId: a.deviceId,
          challenge,
          signature: authSignature(a.device, a.deviceId, challenge)
        });

      expectUniformFailure(res);
    });

    test('a challenge that was never issued', async () => {
      const { device, deviceId } = await enrolledDevice('forged@example.com');
      const challenge = crypto.randomBytes(32).toString('base64url');

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) });

      expectUniformFailure(res);
    });

    test('expired challenge', async () => {
      const { device, deviceId } = await enrolledDevice('expired@example.com');
      const challenge = await requestChallenge(deviceId);

      // Age every outstanding challenge past its 60s lifetime.
      for (const entry of deviceKeys._internals.store.values()) {
        entry.expiresAt = Date.now() - 1;
      }

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) });

      expectUniformFailure(res);
    });

    test('unknown device', async () => {
      const device = makeDevice();

      const res = await signIn(device, '3f2504e0-4f89-41d3-9a0c-0305e82c3301');

      expectUniformFailure(res);
    });

    test('revoked device', async () => {
      const { token, device, deviceId } = await enrolledDevice('revoked@example.com');
      await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      const res = await signIn(device, deviceId);

      expectUniformFailure(res);
    });

    test('inactive user', async () => {
      for (const status of ['inactive', 'suspended']) {
        const { user, device, deviceId } = await enrolledDevice(`${status}@example.com`);
        await user.update({ status });

        const res = await signIn(device, deviceId);

        expectUniformFailure(res);
      }
    });

    test('locked user', async () => {
      const { user, device, deviceId } = await enrolledDevice('locked@example.com');
      await user.update({ lockedUntil: Date.now() + 15 * 60 * 1000 });

      const res = await signIn(device, deviceId);

      expectUniformFailure(res);
    });

    test('a lock that has expired no longer blocks sign-in', async () => {
      const { user, device, deviceId } = await enrolledDevice('unlocked@example.com');
      await user.update({ lockedUntil: Date.now() - 1000 });

      const res = await signIn(device, deviceId);

      expect(res.status).toBe(200);
      expect(res.body.token).toBeTruthy();
    });

    test('a failure creates no session and mints no token', async () => {
      const { user, deviceId } = await enrolledDevice('nosession@example.com');
      const before = await models.Session.count({ where: { userId: user.id } });

      const client = request.agent(app);
      const res = await signIn(makeDevice(), deviceId, client);
      expectUniformFailure(res);

      expect(await models.Session.count({ where: { userId: user.id } })).toBe(before);
      // ...and the client was not logged in by the attempt.
      await client.get('/api/auth/me').expect(401);
    });

    test('a failure does not stamp lastUsedAt', async () => {
      const { deviceId } = await enrolledDevice('nostamp@example.com');

      const res = await signIn(makeDevice(), deviceId);
      expectUniformFailure(res);

      const row = await models.DeviceCredential.findByPk(deviceId);
      expect(row.lastUsedAt).toBeNull();
    });

    test('validates the request body', async () => {
      const { device, deviceId } = await enrolledDevice('auth-validation@example.com');
      const challenge = await requestChallenge(deviceId);
      const signature = authSignature(device, deviceId, challenge);

      const bodies = [
        {},
        { challenge, signature },
        { deviceId, signature },
        { deviceId, challenge },
        { deviceId: 'not-a-uuid', challenge, signature }
      ];

      for (const body of bodies) {
        const res = await request(app)
          .post('/api/devices/authenticate')
          .send(body)
          .expect(400);
        expect(res.body.error).toBe('VALIDATION_ERROR');
      }
    });
  });

  describe('Listing', () => {
    test('requires authentication', async () => {
      const res = await request(app)
        .get('/api/devices')
        .expect(401);

      expect(res.body.error).toBe('NOT_AUTHENTICATED');
    });

    test('lists the caller\'s own active devices, newest first', async () => {
      const { user, token } = await createAndLogin('list@example.com');

      await enroll(token, makeDevice(), user.id, { name: 'First' }).expect(201);
      await new Promise(resolve => setTimeout(resolve, 20));
      await enroll(token, makeDevice(), user.id, { name: 'Second' }).expect(201);

      const res = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      expect(Object.keys(res.body)).toEqual(['devices']);
      expect(res.body.devices.map(d => d.name)).toEqual(['Second', 'First']);
      for (const device of res.body.devices) {
        expect(Object.keys(device).sort()).toEqual(DEVICE_FIELDS);
      }
    });

    test('returns an empty list when nothing is enrolled', async () => {
      const { token } = await createAndLogin('empty@example.com');

      const res = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      expect(res.body).toEqual({ devices: [] });
    });

    test('omits revoked devices', async () => {
      const { user, token } = await createAndLogin('list-revoked@example.com');
      const kept = await enroll(token, makeDevice(), user.id, { name: 'Kept' }).expect(201);
      const gone = await enroll(token, makeDevice(), user.id, { name: 'Gone' }).expect(201);

      await request(app)
        .delete(`/api/devices/${gone.body.device.id}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      const res = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      expect(res.body.devices.map(d => d.id)).toEqual([kept.body.device.id]);
    });

    test('a user cannot list another user\'s devices', async () => {
      const a = await createAndLogin('list-a@example.com');
      const b = await createAndLogin('list-b@example.com');
      const mine = await enroll(a.token, makeDevice(), a.user.id, { name: 'A phone' }).expect(201);
      await enroll(b.token, makeDevice(), b.user.id, { name: 'B phone' }).expect(201);

      const res = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${a.token}`)
        .expect(200);

      expect(res.body.devices.map(d => d.id)).toEqual([mine.body.device.id]);
      expect(res.body.devices.map(d => d.name)).not.toContain('B phone');
    });
  });

  describe('Revocation (rule 7)', () => {
    test('requires authentication', async () => {
      const res = await request(app)
        .delete('/api/devices/3f2504e0-4f89-41d3-9a0c-0305e82c3301')
        .expect(401);

      expect(res.body.error).toBe('NOT_AUTHENTICATED');
    });

    test('revoke then authenticate fails', async () => {
      const { user, token } = await createAndLogin('revoke@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);
      const deviceId = enrolled.body.device.id;

      // Works before revocation...
      const before = await signIn(device, deviceId);
      expect(before.status).toBe(200);

      const revoked = await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);
      expect(Object.keys(revoked.body)).toEqual(['message']);
      expect(revoked.body.message).toContain('revoked');

      // ...and never again after it.
      const after = await signIn(device, deviceId);
      expectUniformFailure(after);

      const row = await models.DeviceCredential.findByPk(deviceId);
      expect(row.revokedAt).toBeInstanceOf(Date);
    });

    test('revocation is immediate, even for a challenge already outstanding', async () => {
      const { user, token } = await createAndLogin('immediate@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);
      const deviceId = enrolled.body.device.id;

      const challenge = await requestChallenge(deviceId);

      await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) });

      expectUniformFailure(res);
    });

    test('a device can revoke itself using the bearer it signed in with', async () => {
      const { user, token } = await createAndLogin('self-revoke@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      const authed = await signIn(device, enrolled.body.device.id);
      expect(authed.status).toBe(200);

      await request(app)
        .delete(`/api/devices/${enrolled.body.device.id}`)
        .set('Authorization', `Bearer ${authed.body.token}`)
        .expect(200);
    });

    test('a user cannot delete another user\'s device', async () => {
      const a = await createAndLogin('delete-a@example.com');
      const b = await createAndLogin('delete-b@example.com');
      const device = makeDevice();
      const theirs = await enroll(b.token, device, b.user.id).expect(201);

      const res = await request(app)
        .delete(`/api/devices/${theirs.body.device.id}`)
        .set('Authorization', `Bearer ${a.token}`)
        .expect(404);

      expect(res.body.error).toBe('DEVICE_NOT_FOUND');

      // Untouched: still active, still signs in.
      const row = await models.DeviceCredential.findByPk(theirs.body.device.id);
      expect(row.revokedAt).toBeNull();
      const authed = await signIn(device, theirs.body.device.id);
      expect(authed.status).toBe(200);
    });

    test('unknown, malformed and already-revoked ids are all 404', async () => {
      const { user, token } = await createAndLogin('delete-404@example.com');
      const enrolled = await enroll(token, makeDevice(), user.id).expect(201);

      await request(app)
        .delete(`/api/devices/${enrolled.body.device.id}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      const ids = [
        '3f2504e0-4f89-41d3-9a0c-0305e82c3301', // unknown
        'not-a-uuid',                            // malformed
        enrolled.body.device.id                  // already revoked
      ];

      for (const id of ids) {
        const res = await request(app)
          .delete(`/api/devices/${id}`)
          .set('Authorization', `Bearer ${token}`)
          .expect(404);
        expect(res.body.error).toBe('DEVICE_NOT_FOUND');
      }
    });
  });

  describe('Data model', () => {
    test('stores the public key and its fingerprint, never a private key', async () => {
      const { user, token } = await createAndLogin('stored@example.com');
      const device = makeDevice();
      const enrolled = await enroll(token, device, user.id).expect(201);

      const row = await models.DeviceCredential.findByPk(enrolled.body.device.id);

      expect(row.userId).toBe(user.id);
      expect(row.publicKey).toBe(device.publicKey);
      expect(row.keyFingerprint).toBe(device.fingerprint);
      expect(row.revokedAt).toBeNull();
      expect(row.toSafeObject()).not.toHaveProperty('publicKey');
      expect(row.toSafeObject()).not.toHaveProperty('userId');
    });

    test('the fingerprint is unique among active credentials only', async () => {
      const user = await createTestUser({ email: 'unique@example.com' });
      const device = makeDevice();
      const values = {
        userId: user.id,
        name: 'Row',
        platform: 'ios',
        publicKey: device.publicKey,
        keyFingerprint: device.fingerprint
      };

      await models.DeviceCredential.create({ ...values, revokedAt: new Date() });
      await models.DeviceCredential.create({ ...values, revokedAt: new Date() });
      await models.DeviceCredential.create(values);

      await expect(models.DeviceCredential.create(values)).rejects.toThrow();
    });

    test('device credentials are deleted with their user', async () => {
      const { user, token } = await createAndLogin('cascade@example.com');
      await enroll(token, makeDevice(), user.id).expect(201);
      expect(await models.DeviceCredential.count({ where: { userId: user.id } })).toBe(1);

      await models.Session.destroy({ where: { userId: user.id } });
      await models.User.destroy({ where: { id: user.id } });

      expect(await models.DeviceCredential.count({ where: { userId: user.id } })).toBe(0);
    });
  });
});
