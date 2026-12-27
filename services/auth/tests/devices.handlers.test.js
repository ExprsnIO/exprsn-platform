/**
 * Device Credential Handler Tests (FEAT-104 / ADR-0006)
 *
 * Runs the REAL router, middleware stack, passport session handling, Joi
 * validation and crypto from src/routes/devices.js — but with the persistence
 * layer replaced by an in-memory stand-in, so this suite needs NO Postgres.
 *
 * It is the infrastructure-free companion to devices.test.js (which exercises
 * the same routes against the live test database). What is stubbed here:
 *   - User / DeviceCredential model statics and sequelize.transaction
 *   - tokenService.generateToken / resolveUserRoles (both query RBAC tables)
 *   - sessionService.recordSession and mfaPolicyService.evaluateForLogin
 * The CA token service is the stateful fake from tests/setup.js, so a minted
 * bearer really does authenticate the next request.
 *
 * jest.config has resetMocks:true, so every stub is (re)installed in beforeEach.
 */

const request = require('supertest');
const passport = require('passport');
const crypto = require('crypto');
const { v4: uuidv4 } = require('uuid');
const app = require('../src/app');
const models = require('../src/models');
const tokenService = require('../src/services/tokenService');
const sessionService = require('../src/services/sessionService');
const mfaPolicyService = require('../src/services/mfaPolicyService');
const deviceKeys = require('../src/utils/deviceKeys');
const caTokens = require('../../ca/services/token');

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

const UNKNOWN_ID = '3f2504e0-4f89-41d3-9a0c-0305e82c3301';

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

describe('Device credential handlers (no database)', () => {
  let users;       // id -> user stand-in
  let devices;     // DeviceCredential instances (built, never persisted)
  let recorded;    // recordSession calls
  let hardGated;   // user ids the org MFA-enrollment gate applies to

  beforeAll(() => {
    // Normally done in the module's init(); serializeUser is needed by req.login.
    require('../src/config/passport')(passport);
  });

  function matches(row, where = {}) {
    return Object.entries(where).every(([field, expected]) => {
      const actual = row[field] === undefined ? null : row[field];
      return actual === expected;
    });
  }

  function createUser(overrides = {}) {
    const user = {
      id: uuidv4(),
      email: `user-${users.size + 1}@example.com`,
      displayName: 'Test User',
      status: 'active',
      mfaEnabled: false,
      lockedUntil: null,
      lastLoginAt: null,
      passwordHash: 'never-returned',
      createdAt: new Date(),
      saves: 0,
      ...overrides
    };
    user.save = async () => { user.saves += 1; return user; };
    user.getGroups = async () => [];
    user.toSafeObject = () => {
      const { passwordHash, save, getGroups, toSafeObject, saves, ...safe } = user;
      return safe;
    };
    users.set(user.id, user);
    return user;
  }

  /** Persistence stand-in for a built DeviceCredential instance. */
  function persist(instance) {
    instance.save = async () => instance;
    if (!instance.createdAt) {
      instance.set('createdAt', new Date(Date.now() + devices.length));
    }
    devices.push(instance);
    return instance;
  }

  async function bearerFor(user) {
    const token = await caTokens.generateToken({ data: { userId: user.id } }, user.id);
    return token.id;
  }

  function enroll(token, device, userId, overrides = {}) {
    return request(app)
      .post('/api/devices')
      .set('Authorization', `Bearer ${token}`)
      .send(enrollBody(device, userId, overrides));
  }

  async function requestChallenge(deviceId) {
    const res = await request(app).post('/api/devices/challenge').send({ deviceId }).expect(200);
    return res.body.challenge;
  }

  async function signIn(device, deviceId, client = request(app)) {
    const challenge = await requestChallenge(deviceId);
    return client
      .post('/api/devices/authenticate')
      .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) });
  }

  async function enrolledDevice(overrides = {}) {
    const user = createUser(overrides);
    const token = await bearerFor(user);
    const device = makeDevice();
    const res = await enroll(token, device, user.id).expect(201);
    return { user, token, device, deviceId: res.body.device.id };
  }

  function expectUniformFailure(res) {
    expect(res.status).toBe(401);
    const { correlationId, ...body } = res.body;
    expect(body).toEqual({
      error: 'DEVICE_AUTH_FAILED',
      message: 'Device authentication failed'
    });
  }

  beforeEach(() => {
    users = new Map();
    devices = [];
    recorded = [];
    hardGated = new Set();
    deviceKeys._internals.store.clear();

    jest.spyOn(models.User, 'findByPk').mockImplementation(async (id) => users.get(id) || null);

    jest.spyOn(models.sequelize, 'transaction').mockImplementation(async (work) =>
      work({ LOCK: { NO_KEY_UPDATE: 'NO KEY UPDATE', UPDATE: 'UPDATE' } })
    );

    jest.spyOn(models.DeviceCredential, 'findByPk').mockImplementation(async (id) => {
      const row = devices.find(d => d.id === id) || null;
      if (row) row.user = users.get(row.userId) || null;
      return row;
    });
    jest.spyOn(models.DeviceCredential, 'findOne').mockImplementation(async ({ where }) =>
      devices.find(d => matches(d, where)) || null
    );
    jest.spyOn(models.DeviceCredential, 'findAll').mockImplementation(async ({ where }) =>
      devices
        .filter(d => matches(d, where))
        .sort((a, b) => b.createdAt.getTime() - a.createdAt.getTime())
    );
    jest.spyOn(models.DeviceCredential, 'count').mockImplementation(async ({ where }) =>
      devices.filter(d => matches(d, where)).length
    );
    jest.spyOn(models.DeviceCredential, 'create').mockImplementation(async (values) =>
      persist(models.DeviceCredential.build(values))
    );

    jest.spyOn(tokenService, 'generateToken').mockImplementation(bearerFor);
    jest.spyOn(tokenService, 'resolveUserRoles').mockImplementation(async () => ['user']);
    jest.spyOn(sessionService, 'recordSession').mockImplementation(async (req, user, token) => {
      recorded.push({ userId: user.id, token, mfaVerified: req.session && req.session.mfaVerified });
      return {};
    });
    jest.spyOn(mfaPolicyService, 'evaluateForLogin').mockImplementation(async (user) => (
      hardGated.has(user.id)
        ? { required: true, enrollmentRequired: true, graceExpired: true, allowedMethods: ['totp'] }
        : { required: false, enrollmentRequired: false, graceExpired: false }
    ));
  });

  describe('enroll → challenge → authenticate', () => {
    test('returns a usable bearer', async () => {
      const user = createUser();
      const token = await bearerFor(user);
      const device = makeDevice();

      const enrolled = await enroll(token, device, user.id).expect(201);
      const deviceId = enrolled.body.device.id;

      expect(Object.keys(enrolled.body)).toEqual(['device']);
      expect(Object.keys(enrolled.body.device).sort()).toEqual(DEVICE_FIELDS);
      expect(enrolled.body.device).toMatchObject({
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

      const challengeRes = await request(app)
        .post('/api/devices/challenge')
        .send({ deviceId })
        .expect(200);
      expect(Object.keys(challengeRes.body).sort()).toEqual(['challenge', 'expiresAt', 'expiresIn']);
      expect(challengeRes.body.challenge).toMatch(/^[A-Za-z0-9_-]{43}$/);
      expect(challengeRes.body.expiresIn).toBe(60);
      expect(challengeRes.body.expiresAt).toMatch(/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$/);

      const { challenge } = challengeRes.body;
      const authed = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) })
        .expect(200);

      expect(Object.keys(authed.body).sort()).toEqual(['device', 'message', 'token', 'user']);
      expect(authed.body.message).toBe('Login successful');
      expect(authed.body.device).toEqual({ id: deviceId });
      expect(authed.body.user.id).toBe(user.id);
      expect(authed.body.user.roles).toEqual(['user']);
      expect(authed.body.user.passwordHash).toBeUndefined();
      expect(authed.body.token).toBeTruthy();
      expect(authed.body.token).not.toBe(token);

      // The new bearer authenticates a fresh, cookie-less client.
      const listed = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${authed.body.token}`)
        .expect(200);
      expect(listed.body.devices.map(d => d.id)).toEqual([deviceId]);
      expect(listed.body.devices[0].lastUsedAt).toBeTruthy();
    });

    test('mirrors the login-completion sequence', async () => {
      const { user, device, deviceId } = await enrolledDevice();
      const client = request.agent(app);

      const authed = await signIn(device, deviceId, client);
      expect(authed.status).toBe(200);

      // tokenService.generateToken → sessionService.recordSession, MFA-verified.
      expect(tokenService.generateToken).toHaveBeenCalledTimes(1);
      expect(recorded).toEqual([{ userId: user.id, token: authed.body.token, mfaVerified: true }]);
      expect(tokenService.resolveUserRoles).toHaveBeenCalledTimes(1);
      expect(user.lastLoginAt).toBeGreaterThan(0);

      // req.login established a passport session: cookie only, no bearer.
      expect(authed.headers['set-cookie']).toBeTruthy();
      const viaCookie = await client.get('/api/devices').expect(200);
      expect(viaCookie.body.devices.map(d => d.id)).toEqual([deviceId]);
    });

    test('a device sign-in satisfies MFA for an MFA-enabled user', async () => {
      const { user, device, deviceId } = await enrolledDevice();
      user.mfaEnabled = true;
      const client = request.agent(app);

      const authed = await signIn(device, deviceId, client);

      expect(authed.status).toBe(200);
      expect(authed.body.token).toBeTruthy();
      expect(authed.body.mfaRequired).toBeUndefined();

      // The session is MFA-verified, so a re-mint from the cookie is allowed.
      const remint = await client.post('/api/auth/token').expect(200);
      expect(remint.body.token).toBeTruthy();
    });

    test('a recordSession failure does not fail the sign-in', async () => {
      const { device, deviceId } = await enrolledDevice();
      sessionService.recordSession.mockImplementation(async () => {
        throw new Error('session table unavailable');
      });

      const authed = await signIn(device, deviceId);

      expect(authed.status).toBe(200);
      expect(authed.body.token).toBeTruthy();
    });

    test('a token-mint failure inside req.login is routed to the error handler', async () => {
      const { device, deviceId } = await enrolledDevice();
      tokenService.generateToken.mockImplementation(async () => {
        throw new Error('Failed to generate authentication token');
      });

      const res = await signIn(device, deviceId);

      // A handled 500 — not an unhandledRejection — and nothing internal leaks.
      expect(res.status).toBe(500);
      expect(res.body.error).toBe('INTERNAL_ERROR');
      expect(res.body.message).toBe('Internal server error');
      expect(res.body.token).toBeUndefined();

      // The process is still serving.
      await request(app).post('/api/devices/challenge').send({ deviceId }).expect(200);
    });

    test('deviceId may arrive in upper case; the signed message uses lower case', async () => {
      const { device, deviceId } = await enrolledDevice();

      const challenge = await requestChallenge(deviceId.toUpperCase());
      const ok = await request(app)
        .post('/api/devices/authenticate')
        .send({
          deviceId: deviceId.toUpperCase(),
          challenge,
          signature: authSignature(device, deviceId, challenge)
        });
      expect(ok.status).toBe(200);

      // Signing over the upper-case form does not verify.
      const second = await requestChallenge(deviceId.toUpperCase());
      const bad = await request(app)
        .post('/api/devices/authenticate')
        .send({
          deviceId: deviceId.toUpperCase(),
          challenge: second,
          signature: authSignature(device, deviceId.toUpperCase(), second)
        });
      expectUniformFailure(bad);
    });

    test('the public key is never returned', async () => {
      const { token, device, deviceId } = await enrolledDevice();

      const listed = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .expect(200);
      const authed = await signIn(device, deviceId);
      expect(authed.status).toBe(200);

      for (const res of [listed, authed]) {
        const text = JSON.stringify(res.body);
        expect(text).not.toContain(device.publicKey);
        expect(text).not.toContain('publicKey');
      }
    });
  });

  describe('enrollment', () => {
    test('requires authentication', async () => {
      const res = await request(app)
        .post('/api/devices')
        .send(enrollBody(makeDevice(), UNKNOWN_ID))
        .expect(401);

      expect(res.body.error).toBe('NOT_AUTHENTICATED');
      expect(devices).toHaveLength(0);
    });

    test('rejects an inactive account', async () => {
      const user = createUser({ status: 'suspended' });
      const token = await bearerFor(user);

      const res = await enroll(token, makeDevice(), user.id).expect(403);

      expect(res.body.error).toBe('ACCOUNT_INACTIVE');
      expect(devices).toHaveLength(0);
    });

    test('rejects a bad proof', async () => {
      const user = createUser();
      const other = createUser();
      const token = await bearerFor(user);
      const device = makeDevice();
      const impostor = makeDevice();

      const proofs = [
        sign(impostor.privateKey, `exprsn-device-enroll:v1:${user.id}:${device.publicKey}`), // wrong key
        enrollProof(device, other.id),                          // another user's id
        authSignature(device, user.id, device.publicKey),       // wrong domain
        enrollProof(device, user.id.toUpperCase()),             // upper-case user id
        'not-a-signature'
      ];

      for (const proof of proofs) {
        const res = await enroll(token, device, user.id, { proof }).expect(400);
        expect(res.body.error).toBe('INVALID_PROOF');
      }
      expect(devices).toHaveLength(0);
    });

    test('rejects a malformed public key', async () => {
      const user = createUser();
      const token = await bearerFor(user);
      const device = makeDevice();
      const raw = Buffer.from(device.publicKey, 'base64');
      const offCurve = Buffer.from(raw);
      offCurve[64] ^= 0x01;

      const keys = [
        'not-a-key',
        raw.subarray(0, 64).toString('base64'),
        raw.subarray(1).toString('base64'),
        offCurve.toString('base64'),
        raw.toString('base64').replace(/=+$/, '')
      ];

      for (const publicKey of keys) {
        const res = await enroll(token, device, user.id, { publicKey }).expect(400);
        expect(res.body.error).toBe('INVALID_PUBLIC_KEY');
      }
      expect(devices).toHaveLength(0);
    });

    test('validates the request body', async () => {
      const user = createUser();
      const token = await bearerFor(user);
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
      expect(devices).toHaveLength(0);
    });

    test('optional fields default conservatively', async () => {
      const user = createUser();
      const token = await bearerFor(user);
      const device = makeDevice();

      const res = await request(app)
        .post('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .send({
          name: '  Minimal Mac  ',
          platform: 'macos',
          publicKey: device.publicKey,
          proof: enrollProof(device, user.id)
        })
        .expect(201);

      expect(Object.keys(res.body.device).sort()).toEqual(DEVICE_FIELDS);
      expect(res.body.device).toMatchObject({
        name: 'Minimal Mac',
        platform: 'macos',
        protection: 'userPresence',
        hardwareBacked: false,
        model: null,
        osVersion: null,
        appVersion: null,
        lastUsedAt: null
      });
    });

    test('re-enrolling an active key is a 409, for the same or another user', async () => {
      const a = createUser();
      const b = createUser();
      const device = makeDevice();

      await enroll(await bearerFor(a), device, a.id).expect(201);

      const same = await enroll(await bearerFor(a), device, a.id).expect(409);
      const other = await enroll(await bearerFor(b), device, b.id).expect(409);

      expect(same.body.error).toBe('DEVICE_ALREADY_ENROLLED');
      expect(other.body.error).toBe('DEVICE_ALREADY_ENROLLED');
      expect(devices).toHaveLength(1);
    });

    test('a unique-index violation at insert is also a 409', async () => {
      const user = createUser();
      const token = await bearerFor(user);
      models.DeviceCredential.create.mockImplementation(async () => {
        const error = new Error('Validation error');
        error.name = 'SequelizeUniqueConstraintError';
        throw error;
      });

      const res = await enroll(token, makeDevice(), user.id).expect(409);

      expect(res.body.error).toBe('DEVICE_ALREADY_ENROLLED');
    });

    test('a revoked key can be enrolled again', async () => {
      const { user, token, device, deviceId } = await enrolledDevice();

      await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      const again = await enroll(token, device, user.id).expect(201);
      expect(again.body.device.id).not.toBe(deviceId);
    });

    test('enforces the limit of 10 active devices, ignoring revoked ones', async () => {
      const user = createUser();
      const token = await bearerFor(user);

      const ids = [];
      for (let i = 0; i < 10; i++) {
        const res = await enroll(token, makeDevice(), user.id, { name: `Device ${i + 1}` }).expect(201);
        ids.push(res.body.device.id);
      }

      const over = await enroll(token, makeDevice(), user.id, { name: 'Device 11' }).expect(403);
      expect(over.body.error).toBe('DEVICE_LIMIT_REACHED');
      expect(devices).toHaveLength(10);

      await request(app)
        .delete(`/api/devices/${ids[0]}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      await enroll(token, makeDevice(), user.id, { name: 'Replacement' }).expect(201);
    });

    test('a caller under the org MFA-enrollment hard gate cannot enroll', async () => {
      const user = createUser();
      const token = await bearerFor(user);
      hardGated.add(user.id);

      const res = await enroll(token, makeDevice(), user.id).expect(403);

      expect(res.body.error).toBe('MFA_ENROLLMENT_REQUIRED');
      expect(devices).toHaveLength(0);
    });
  });

  describe('challenge', () => {
    test('is issued for unknown and revoked devices alike, without a lookup', async () => {
      const { token, deviceId } = await enrolledDevice();
      await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);
      models.DeviceCredential.findByPk.mockClear();
      models.DeviceCredential.findOne.mockClear();

      for (const id of [UNKNOWN_ID, deviceId]) {
        const res = await request(app).post('/api/devices/challenge').send({ deviceId: id }).expect(200);
        expect(Object.keys(res.body).sort()).toEqual(['challenge', 'expiresAt', 'expiresIn']);
        expect(res.body.challenge).toMatch(/^[A-Za-z0-9_-]{43}$/);
      }

      expect(models.DeviceCredential.findByPk).not.toHaveBeenCalled();
      expect(models.DeviceCredential.findOne).not.toHaveBeenCalled();
    });

    test('rejects a missing or malformed deviceId', async () => {
      const bodies = [
        {},
        { deviceId: '' },
        { deviceId: 'not-a-uuid' },
        { deviceId: 12345 },
        { deviceId: `{${UNKNOWN_ID}}` }
      ];

      for (const body of bodies) {
        const res = await request(app).post('/api/devices/challenge').send(body).expect(400);
        expect(res.body.error).toBe('VALIDATION_ERROR');
      }
    });
  });

  describe('authenticate fails uniformly', () => {
    test('wrong signature', async () => {
      const { deviceId } = await enrolledDevice();
      expectUniformFailure(await signIn(makeDevice(), deviceId));
    });

    test('garbage signature', async () => {
      const { deviceId } = await enrolledDevice();
      const challenge = await requestChallenge(deviceId);

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: 'not-a-signature' });

      expectUniformFailure(res);
    });

    test('an enrollment proof replayed as a signature', async () => {
      const { user, device, deviceId } = await enrolledDevice();
      const challenge = await requestChallenge(deviceId);

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: enrollProof(device, user.id) });

      expectUniformFailure(res);
    });

    test('replayed challenge', async () => {
      const { device, deviceId } = await enrolledDevice();
      const challenge = await requestChallenge(deviceId);
      const body = { deviceId, challenge, signature: authSignature(device, deviceId, challenge) };

      await request(app).post('/api/devices/authenticate').send(body).expect(200);

      expectUniformFailure(await request(app).post('/api/devices/authenticate').send(body));
    });

    test('a failed attempt burns the challenge', async () => {
      const { device, deviceId } = await enrolledDevice();
      const impostor = makeDevice();
      const challenge = await requestChallenge(deviceId);

      expectUniformFailure(await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(impostor, deviceId, challenge) }));

      expectUniformFailure(await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) }));
    });

    test('challenge issued for a different device', async () => {
      const a = await enrolledDevice();
      const b = await enrolledDevice();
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
      const { device, deviceId } = await enrolledDevice();
      const challenge = crypto.randomBytes(32).toString('base64url');

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) });

      expectUniformFailure(res);
    });

    test('expired challenge', async () => {
      const { device, deviceId } = await enrolledDevice();
      const challenge = await requestChallenge(deviceId);
      for (const entry of deviceKeys._internals.store.values()) {
        entry.expiresAt = Date.now() - 1;
      }

      const res = await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge, signature: authSignature(device, deviceId, challenge) });

      expectUniformFailure(res);
    });

    test('unknown device', async () => {
      expectUniformFailure(await signIn(makeDevice(), UNKNOWN_ID));
    });

    test('revoked device', async () => {
      const { token, device, deviceId } = await enrolledDevice();
      await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      expectUniformFailure(await signIn(device, deviceId));
    });

    test('inactive or suspended user', async () => {
      for (const status of ['inactive', 'suspended']) {
        const { user, device, deviceId } = await enrolledDevice();
        user.status = status;

        expectUniformFailure(await signIn(device, deviceId));
      }
    });

    test('locked user (lockedUntil arrives from pg as a string)', async () => {
      const { user, device, deviceId } = await enrolledDevice();

      user.lockedUntil = String(Date.now() + 15 * 60 * 1000);
      expectUniformFailure(await signIn(device, deviceId));

      user.lockedUntil = Date.now() + 15 * 60 * 1000;
      expectUniformFailure(await signIn(device, deviceId));

      // An expired lock no longer blocks.
      user.lockedUntil = String(Date.now() - 1000);
      expect((await signIn(device, deviceId)).status).toBe(200);
    });

    test('a device whose user no longer exists', async () => {
      const { user, device, deviceId } = await enrolledDevice();
      users.delete(user.id);

      expectUniformFailure(await signIn(device, deviceId));
    });

    test('every failure does the same work: one lookup, no session, no token', async () => {
      const { user, device, deviceId } = await enrolledDevice();
      const client = request.agent(app);
      tokenService.generateToken.mockClear();

      const attempts = [
        () => signIn(makeDevice(), deviceId, client),   // bad signature
        () => signIn(device, UNKNOWN_ID, client),       // unknown device
        async () => {                                   // bad challenge
          const challenge = crypto.randomBytes(32).toString('base64url');
          return client.post('/api/devices/authenticate').send({
            deviceId, challenge, signature: authSignature(device, deviceId, challenge)
          });
        }
      ];

      for (const attempt of attempts) {
        models.DeviceCredential.findByPk.mockClear();
        const res = await attempt();
        expectUniformFailure(res);
        expect(models.DeviceCredential.findByPk).toHaveBeenCalledTimes(1);
      }

      expect(tokenService.generateToken).not.toHaveBeenCalled();
      expect(recorded).toHaveLength(0);
      expect(user.lastLoginAt).toBeNull();
      expect(devices[0].lastUsedAt).toBeFalsy();
      // The client was not logged in by any of it.
      await client.get('/api/devices').expect(401);
    });

    test('validates the request body', async () => {
      const { device, deviceId } = await enrolledDevice();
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
        const res = await request(app).post('/api/devices/authenticate').send(body).expect(400);
        expect(res.body.error).toBe('VALIDATION_ERROR');
      }
    });
  });

  describe('org MFA-enrollment hard gate', () => {
    test('applies to device sign-in and mints nothing', async () => {
      const { user, device, deviceId } = await enrolledDevice();
      hardGated.add(user.id);
      tokenService.generateToken.mockClear();
      const client = request.agent(app);

      const res = await signIn(device, deviceId, client);

      expect(res.status).toBe(403);
      expect(res.body.error).toBe('MFA_ENROLLMENT_REQUIRED');
      expect(res.body.token).toBeUndefined();
      expect(tokenService.generateToken).not.toHaveBeenCalled();
      await client.get('/api/devices').expect(401);
    });

    test('does not apply once the user has MFA enabled', async () => {
      const { user, device, deviceId } = await enrolledDevice();
      hardGated.add(user.id);
      user.mfaEnabled = true;

      expect((await signIn(device, deviceId)).status).toBe(200);
    });
  });

  describe('listing and revocation', () => {
    test('both require authentication', async () => {
      const list = await request(app).get('/api/devices').expect(401);
      const remove = await request(app).delete(`/api/devices/${UNKNOWN_ID}`).expect(401);

      expect(list.body.error).toBe('NOT_AUTHENTICATED');
      expect(remove.body.error).toBe('NOT_AUTHENTICATED');
    });

    test('a user sees only their own active devices, newest first', async () => {
      const a = createUser();
      const b = createUser();
      const tokenA = await bearerFor(a);
      const first = await enroll(tokenA, makeDevice(), a.id, { name: 'First' }).expect(201);
      const second = await enroll(tokenA, makeDevice(), a.id, { name: 'Second' }).expect(201);
      await enroll(await bearerFor(b), makeDevice(), b.id, { name: 'B phone' }).expect(201);

      const res = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${tokenA}`)
        .expect(200);

      expect(Object.keys(res.body)).toEqual(['devices']);
      expect(res.body.devices.map(d => d.id)).toEqual([second.body.device.id, first.body.device.id]);
      for (const device of res.body.devices) {
        expect(Object.keys(device).sort()).toEqual(DEVICE_FIELDS);
      }
    });

    test('an empty list is an empty array', async () => {
      const res = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${await bearerFor(createUser())}`)
        .expect(200);

      expect(res.body).toEqual({ devices: [] });
    });

    test('a user cannot delete another user\'s device', async () => {
      const a = createUser();
      const theirs = await enrolledDevice();

      const res = await request(app)
        .delete(`/api/devices/${theirs.deviceId}`)
        .set('Authorization', `Bearer ${await bearerFor(a)}`)
        .expect(404);

      expect(res.body.error).toBe('DEVICE_NOT_FOUND');
      expect(devices[0].revokedAt).toBeFalsy();
      expect((await signIn(theirs.device, theirs.deviceId)).status).toBe(200);
    });

    test('revoke then authenticate fails, even with a challenge already outstanding', async () => {
      const { token, device, deviceId } = await enrolledDevice();
      expect((await signIn(device, deviceId)).status).toBe(200);

      const outstanding = await requestChallenge(deviceId);
      const revoked = await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);

      expect(revoked.body).toEqual({ message: 'Device revoked successfully' });
      expect(devices[0].revokedAt).toBeInstanceOf(Date);

      expectUniformFailure(await request(app)
        .post('/api/devices/authenticate')
        .send({ deviceId, challenge: outstanding, signature: authSignature(device, deviceId, outstanding) }));
      expectUniformFailure(await signIn(device, deviceId));

      const listed = await request(app)
        .get('/api/devices')
        .set('Authorization', `Bearer ${token}`)
        .expect(200);
      expect(listed.body.devices).toEqual([]);
    });

    test('unknown, malformed and already-revoked ids are all 404', async () => {
      const { token, deviceId } = await enrolledDevice();
      await request(app)
        .delete(`/api/devices/${deviceId}`)
        .set('Authorization', `Bearer ${token}`)
        .expect(200);
      models.DeviceCredential.findOne.mockClear();

      for (const id of [UNKNOWN_ID, deviceId]) {
        const res = await request(app)
          .delete(`/api/devices/${id}`)
          .set('Authorization', `Bearer ${token}`)
          .expect(404);
        expect(res.body.error).toBe('DEVICE_NOT_FOUND');
      }

      // A malformed id never reaches the database.
      models.DeviceCredential.findOne.mockClear();
      const malformed = await request(app)
        .delete('/api/devices/not-a-uuid')
        .set('Authorization', `Bearer ${token}`)
        .expect(404);
      expect(malformed.body.error).toBe('DEVICE_NOT_FOUND');
      expect(models.DeviceCredential.findOne).not.toHaveBeenCalled();
    });
  });
});
