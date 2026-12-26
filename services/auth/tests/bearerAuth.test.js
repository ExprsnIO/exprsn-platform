/** The bearer is checked against the route it is used on, not only for validity. */
const caTokenService = require('../../ca/services/token');
const { resolveBearerIdentity } = require('../src/middleware/bearerAuth');

test('passes the full request path to the CA and ignores a refused token', async () => {
  const validate = jest.spyOn(caTokenService, 'validateToken')
    .mockResolvedValue({ valid: false, error: 'RESOURCE_MISMATCH' });
  const req = { headers: { authorization: 'Bearer tok' }, baseUrl: '/auth', path: '/api/users/me' };
  const next = jest.fn();

  await resolveBearerIdentity(req, {}, next);

  expect(validate).toHaveBeenCalledWith('tok', { resourceValue: '/auth/api/users/me' });
  expect(req.user).toBeUndefined();
  expect(next).toHaveBeenCalledTimes(1);
});
