/**
 * Who may put claims in a token, which certificate may sign it, and where a
 * scoped token is accepted as a sign-in. Models, Redis and storage are mocked.
 */
jest.mock('../models', () => ({
  Token: { create: jest.fn(), findByPk: jest.fn() },
  Certificate: { findByPk: jest.fn(), findOne: jest.fn() },
  AuditLog: { log: jest.fn().mockResolvedValue(undefined) }
}));
jest.mock('../utils/redis', () => ({ del: jest.fn(), get: jest.fn(), set: jest.fn() }));
jest.mock('../storage', () => ({
  getStorage: () => ({ getPrivateKey: async () => mockKeys.privateKey })
}));

const mockKeys = require('crypto').generateKeyPairSync('rsa', {
  modulusLength: 2048,
  publicKeyEncoding: { type: 'spki', format: 'pem' },
  privateKeyEncoding: { type: 'pkcs8', format: 'pem' }
});

const express = require('express');
const request = require('supertest');
const { Token, Certificate } = require('../models');
const redis = require('../utils/redis');
const tokenService = require('../services/token');
const { requireSession } = require('../middleware/auth');

const certificate = (userId) => ({
  id: 'cert', type: 'client', serialNumber: '1', userId, isValid: () => true
});
const params = (extra = {}) => ({
  certificateId: 'cert',
  permissions: { read: true },
  resourceType: 'url',
  resourceValue: '/',
  expiryType: 'persistent',
  ...extra
});

beforeEach(() => {
  jest.clearAllMocks();
  redis.get.mockResolvedValue(null);
  Token.create.mockImplementation(async (values) => ({
    id: 'tok', ...values, getPermissions: () => ({ read: true }), save: jest.fn()
  }));
});

describe('issuing a token', () => {
  test.each([
    ['another user\'s id', { userId: 'victim' }],
    ['an email', { email: 'admin@example.test' }],
    ['roles', { roles: ['admin'] }],
    ['a file grant', { fileId: 'file-1' }]
  ])('a user cannot set %s in the token data', async (_what, data) => {
    Certificate.findByPk.mockResolvedValue(certificate('user-1'));
    await expect(tokenService.generateToken(params({ data }), 'user-1'))
      .rejects.toMatchObject({ code: 'TOKEN_DATA_NOT_ALLOWED', status: 403 });
    expect(Token.create).not.toHaveBeenCalled();
  });

  test.each([['another user', 'user-2'], ['the platform', null]])(
    'a user cannot sign with a certificate owned by %s', async (_who, owner) => {
      Certificate.findByPk.mockResolvedValue(certificate(owner));
      await expect(tokenService.generateToken(params(), 'user-1'))
        .rejects.toMatchObject({ code: 'CERTIFICATE_OWNERSHIP', status: 403 });
      expect(Token.create).not.toHaveBeenCalled();
    });

  test('a user can issue a plain token with their own certificate', async () => {
    Certificate.findByPk.mockResolvedValue(certificate('user-1'));
    const token = await tokenService.generateToken(params(), 'user-1');
    expect(token.data).toBeNull();
    expect(Token.create.mock.calls[0][0].userId).toBe('user-1');
  });

  test('the platform can still set claims with its own certificate', async () => {
    Certificate.findByPk.mockResolvedValue(certificate(null));
    const data = { userId: 'user-1', email: 'user@example.test', roles: [] };
    const token = await tokenService.generateToken(params({ data }), 'user-1', { isAdmin: true });
    expect(token.data).toEqual(data);
  });

  test('the platform signing certificate must be system-owned', async () => {
    Certificate.findOne.mockResolvedValue(certificate(null));
    await require('../services/platformSigning').getSigningCertificateId();
    expect(Certificate.findOne.mock.calls[0][0].where).toMatchObject({ userId: null });
  });
});

describe('signing in with a token', () => {
  const app = express();
  app.use('/ca', express.Router().get('/api/tokens', requireSession, (req, res) => {
    res.json({ id: req.session.user.id });
  }));

  // A cached validity, as left behind by an earlier use of the same token.
  const cached = (url) => ({
    valid: true,
    userId: 'user-1',
    expiryType: 'persistent',
    permissions: { read: true },
    token: { id: 'tok', permissions: { read: true }, resource: { url } }
  });
  const signIn = () => request(app).get('/ca/api/tokens').set('Authorization', 'Bearer tok');

  test('a login token signs its user in', async () => {
    redis.get.mockResolvedValue(cached('/'));
    expect((await signIn()).body).toEqual({ id: 'user-1' });
  });

  test('a file share token does not, even when already cached', async () => {
    redis.get.mockResolvedValue(cached('/filevault/api/share'));
    expect((await signIn()).status).toBe(401);
  });

  test('a cached token still needs the permission a request asks for', async () => {
    redis.get.mockResolvedValue(cached('/'));
    expect(await tokenService.validateToken('tok', { requiredPermissions: { write: true } }))
      .toMatchObject({ valid: false, error: 'INSUFFICIENT_PERMISSIONS' });
  });
});
