'use strict';

process.env.PLATFORM_ADMIN_EMAILS = 'admin@example.test';

const { isAdminToken } = require('../middleware/platformAdminGuard');

// Token payloads as the CA validate response returns them (`tokenData`).
describe('isAdminToken', () => {
  test.each([
    ['an allowlisted email', { email: 'admin@example.test', roles: [] }],
    ['the admin role', { email: 'a@example.test', roles: ['admin'] }],
    ['the super-admin role', { email: 'a@example.test', roles: ['super-admin'] }],
  ])('accepts %s', (_who, tokenData) => expect(isAdminToken(tokenData)).toBe(true));

  test.each([
    ['no token data', undefined],
    ['no roles', { email: 'a@example.test' }],
    ['organization roles', { email: 'a@example.test', roles: ['org-owner', 'org-admin'] }],
    ['a roles value that is not a list', { email: 'a@example.test', roles: 'admin' }],
  ])('refuses %s', (_who, tokenData) => expect(isAdminToken(tokenData)).toBe(false));
});
