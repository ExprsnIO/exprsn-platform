/**
 * Read access to groups by viewer: anonymous, signed-in non-member, member and
 * platform admin. Uses the real token, group-auth and service code; only the
 * CA call, the models and Redis are replaced.
 */
const request = require('supertest');
const express = require('express');
const axios = require('axios');
const { Op } = require('sequelize');

jest.mock('axios');
jest.mock('../../../src/models');
jest.mock('../../../src/config/redis', () => ({
  get: jest.fn().mockResolvedValue(null),
  setex: jest.fn().mockResolvedValue('OK'),
  del: jest.fn().mockResolvedValue(1),
  zincrby: jest.fn().mockResolvedValue(1)
}));

const { Group, GroupMembership } = require('../../../src/models');
const groupService = require('../../../src/services/groupService');
const errorHandler = require('../../../src/middleware/errorHandler');

const GROUPS = {
  pub: { id: 'pub', name: 'Public', visibility: 'public', isActive: true, tags: [] },
  unl: { id: 'unl', name: 'Unlisted', visibility: 'unlisted', isActive: true, tags: [] },
  priv: { id: 'priv', name: 'Private', visibility: 'private', isActive: true, tags: [] }
};

// Bearer -> CA token data. 'bad' is refused by the CA.
const USERS = {
  member: { userId: 'member', roles: [] },
  outsider: { userId: 'outsider', roles: [] },
  admin: { userId: 'admin', roles: ['admin'] }
};

const NOT_PRIVATE = { visibility: { [Op.in]: ['public', 'unlisted'] } };

describe('Group read access', () => {
  let app;

  const call = (method, path, bearer) => {
    const req = request(app)[method](`/api/groups${path}`);
    return bearer ? req.set('Authorization', `Bearer ${bearer}`) : req;
  };

  beforeAll(() => {
    app = express();
    app.use(express.json());
    app.use('/api/groups', require('../../../src/routes/groups'));
    app.use(errorHandler);
  });

  beforeEach(() => {
    jest.clearAllMocks();
    axios.post.mockImplementation(async (url, { token }) => {
      if (!USERS[token]) {
        throw Object.assign(new Error('401'), { response: { status: 401, data: {} } });
      }
      return { data: { valid: true, token: { data: USERS[token], permissions: { read: true } } } };
    });
    Group.findByPk = jest.fn(async (id) => GROUPS[id] || null);
    Group.findAll = jest.fn().mockResolvedValue([]);
    Group.count = jest.fn().mockResolvedValue(0);
    Group.findAndCountAll = jest.fn().mockResolvedValue({ count: 0, rows: [] });
    GroupMembership.findOne = jest.fn(async ({ where }) =>
      (where.userId === 'member' && where.groupId === 'priv' && where.status === 'active'
        ? { userId: 'member', groupId: 'priv', role: 'member' }
        : null));
    GroupMembership.findAll = jest.fn(async ({ where }) =>
      (where.userId === 'member' ? [{ groupId: 'priv' }] : []));
  });

  describe.each(['', '/related'])('GET /:id%s', (suffix) => {
    it.each([
      ['anonymous', undefined, 401],
      ['an invalid token', 'bad', 401],
      ['a non-member', 'outsider', 403],
      ['a member', 'member', 200],
      ['a platform admin', 'admin', 200]
    ])('private group, %s', async (_who, bearer, status) => {
      const res = await call('get', `/priv${suffix}`, bearer);
      expect(res.status).toBe(status);
      if (status !== 200) expect(JSON.stringify(res.body)).not.toContain(GROUPS.priv.name);
    });

    it.each(['pub', 'unl'])('%s group stays readable without a token', async (id) => {
      expect((await call('get', `/${id}${suffix}`)).status).toBe(200);
    });
  });

  describe.each([
    ['GET /', (bearer) => call('get', '/?visibility=private', bearer)],
    ['POST /search', (bearer) => call('post', '/search', bearer).send({ visibility: 'private' })]
  ])('%s asking for private groups', (_name, send) => {
    const whereOf = () => Group.findAndCountAll.mock.calls[0][0].where;

    it.each([['anonymous', undefined], ['a non-member', 'outsider']])(
      '%s is limited to non-private groups', async (_who, bearer) => {
        expect((await send(bearer)).status).toBe(200);
        expect(whereOf()[Op.and]).toEqual([NOT_PRIVATE]);
      });

    it('a member also gets the private groups they belong to', async () => {
      expect((await send('member')).status).toBe(200);
      expect(whereOf()[Op.and]).toEqual([
        { [Op.or]: [NOT_PRIVATE, { id: { [Op.in]: ['priv'] } }] }
      ]);
    });

    it('a platform admin is not limited', async () => {
      expect((await send('admin')).status).toBe(200);
      expect(whereOf()[Op.and]).toBeUndefined();
    });
  });

  it('the list is limited even when no visibility filter is sent', async () => {
    expect((await call('get', '/')).status).toBe(200);
    expect(Group.findAndCountAll.mock.calls[0][0].where[Op.and]).toEqual([NOT_PRIVATE]);
  });

  it('getGroup itself refuses a private group without a user', async () => {
    await expect(groupService.getGroup('priv')).rejects.toThrow('ACCESS_DENIED');
  });
});
