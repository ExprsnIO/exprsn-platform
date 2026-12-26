/**
 * Who may connect to the /ca namespace. Runs a real Socket.IO server and
 * client; only the CA token-validation call is replaced.
 */
process.env.PLATFORM_ADMIN_EMAILS = 'admin@example.test';

jest.mock('axios');

const http = require('http');
const axios = require('axios');
const { Server } = require('socket.io');
const { io: connectClient } = require('socket.io-client');
const socketService = require('../services/socket');

const TOKENS = {
  'admin-token': { userId: 'admin-1', email: 'admin@example.test' },
  'role-token': { userId: 'admin-2', email: 'other@example.test', roles: ['admin'] },
  'user-token': { userId: 'user-1', email: 'user@example.test', roles: ['org-admin'] }
};

describe('/ca socket namespace access', () => {
  let server;
  let io;
  let url;
  const clients = [];

  const connect = (options = {}) => new Promise((resolve) => {
    const client = connectClient(url, { reconnection: false, forceNew: true, ...options });
    clients.push(client);
    client.on('connect', () => resolve({ client }));
    client.on('connect_error', (error) => resolve({ client, error: error.message }));
  });

  beforeAll((done) => {
    axios.post.mockImplementation(async (_url, { token }) => {
      const tokenData = TOKENS[token];
      if (!tokenData) throw new Error('Request failed with status code 401');
      return { data: { valid: true, userId: tokenData.userId, tokenData, permissions: { read: true } } };
    });
    server = http.createServer();
    io = new Server(server);
    socketService.attach(io.of('/ca'));
    server.listen(0, '127.0.0.1', () => {
      url = `http://127.0.0.1:${server.address().port}/ca`;
      done();
    });
  });

  afterEach(() => clients.splice(0).forEach((c) => c.close()));
  afterAll((done) => { io.close(() => done()); });

  test.each([
    ['no token', {}, 'MISSING_TOKEN'],
    ['an invalid token', { auth: { token: 'nope' } }, 'AUTHENTICATION_ERROR'],
    ['a signed-in user who is not a platform admin', { auth: { token: 'user-token' } }, 'FORBIDDEN']
  ])('refuses %s', async (_who, options, expected) => {
    const { error } = await connect(options);
    expect(error).toBe(expected);
    expect(io.of('/ca').sockets.size).toBe(0);
  });

  test.each([
    ['an allowlisted email in auth.token', { auth: { token: 'admin-token' } }, 'admin-1'],
    ['an allowlisted email in the Authorization header', { extraHeaders: { Authorization: 'Bearer admin-token' } }, 'admin-1'],
    ['the admin role', { auth: { token: 'role-token' } }, 'admin-2']
  ])('admits a platform admin with %s', async (_how, options, userId) => {
    const { error } = await connect(options);
    expect(error).toBeUndefined();
    expect(socketService.isUserConnected(userId)).toBe(true);
  });

  test('broadcasts and room events reach the admin and not a refused socket', async () => {
    const admin = (await connect({ auth: { token: 'admin-token' } })).client;
    const refused = (await connect()).client;
    expect(io.of('/ca').sockets.size).toBe(1);
    const leaked = jest.fn();
    refused.onAny(leaked);
    refused.emit('certificate:subscribe', 'c1');

    admin.emit('certificate:subscribe', 'c1');
    // ping/pong: the subscribe above has been handled once pong arrives.
    await new Promise((resolve) => { admin.once('pong', resolve); admin.emit('ping'); });

    // certificate:revoked goes to the room, certificates:updated to everyone.
    const seen = [];
    const both = new Promise((resolve) => {
      admin.onAny((event) => { seen.push(event); if (seen.length === 2) resolve(); });
    });
    socketService.certificateRevoked('c1', 'someone-else', 'test');
    await both;

    expect(seen).toEqual(['certificate:revoked', 'certificates:updated']);
    expect(leaked).not.toHaveBeenCalled();
  });
});
