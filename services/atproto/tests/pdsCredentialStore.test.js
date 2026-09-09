/**
 * FEAT-069 — the external-PDS credential MUST live in Vault, never in an
 * atproto table, and never appear in logs. This pins pdsCredentialStore's
 * contract against a mocked vault/src/services/{secretService,keyService}
 * (the exact in-process seam moderationBridge.js uses for moderator).
 */

const mockSecretService = {
  getSecret: jest.fn(),
  createSecret: jest.fn(),
  updateSecret: jest.fn(),
  deleteSecret: jest.fn(),
};
const mockKeyService = {
  getKeyByName: jest.fn(),
  createKey: jest.fn(),
};

jest.mock('../../vault/src/services/secretService', () => mockSecretService);
jest.mock('../../vault/src/services/keyService', () => mockKeyService);

const pdsCredentialStore = require('../src/identity/pdsCredentialStore');

const USER_ID = 'user-1';
const PATH = `/atproto/pds-credential/${USER_ID}`;

beforeEach(() => {
  jest.clearAllMocks();
});

describe('pdsCredentialStore.store', () => {
  test('creates a new secret at /atproto/pds-credential/<userId> when none exists', async () => {
    mockKeyService.getKeyByName.mockResolvedValue({ id: 'key-1' });
    mockSecretService.getSecret.mockRejectedValue(new Error('Secret not found at path: ' + PATH));
    mockSecretService.createSecret.mockResolvedValue({ path: PATH });

    await pdsCredentialStore.store(USER_ID, {
      pdsUrl: 'https://bsky.social',
      identifier: 'user.bsky.social',
      appPassword: 'xxxx-xxxx-xxxx-xxxx',
    });

    expect(mockSecretService.createSecret).toHaveBeenCalledTimes(1);
    const call = mockSecretService.createSecret.mock.calls[0][0];
    expect(call.path).toBe(PATH);
    expect(call.metadata).toEqual({ pdsUrl: 'https://bsky.social', identifier: 'user.bsky.social' });
    // The secret VALUE carries the password (that's the point of Vault), but
    // metadata — the only field surfaced by status() — never does.
    expect(JSON.parse(call.value).appPassword).toBe('xxxx-xxxx-xxxx-xxxx');
    expect(mockSecretService.updateSecret).not.toHaveBeenCalled();
  });

  test('upserts via updateSecret when a credential is already linked', async () => {
    mockKeyService.getKeyByName.mockResolvedValue({ id: 'key-1' });
    mockSecretService.getSecret.mockResolvedValue({ path: PATH, metadata: {} });
    mockSecretService.updateSecret.mockResolvedValue({ path: PATH });

    await pdsCredentialStore.store(USER_ID, {
      pdsUrl: 'https://bsky.social',
      identifier: 'user.bsky.social',
      appPassword: 'new-password',
    });

    expect(mockSecretService.updateSecret).toHaveBeenCalledTimes(1);
    expect(mockSecretService.createSecret).not.toHaveBeenCalled();
  });

  test('self-heals a missing default encryption key (init-vault.js is not run automatically)', async () => {
    mockKeyService.getKeyByName.mockRejectedValue(new Error("Encryption key 'default' not found"));
    mockKeyService.createKey.mockResolvedValue({ id: 'key-1' });
    mockSecretService.getSecret.mockRejectedValue(new Error('not found'));
    mockSecretService.createSecret.mockResolvedValue({ path: PATH });

    await pdsCredentialStore.store(USER_ID, {
      pdsUrl: 'https://bsky.social',
      identifier: 'user.bsky.social',
      appPassword: 'pw',
    });

    expect(mockKeyService.createKey).toHaveBeenCalledWith(
      expect.objectContaining({ name: 'default' }),
      expect.any(String)
    );
  });
});

describe('pdsCredentialStore.get', () => {
  test('returns the decrypted credential when linked', async () => {
    mockSecretService.getSecret.mockResolvedValue({
      value: JSON.stringify({ pdsUrl: 'https://bsky.social', identifier: 'u.bsky.social', appPassword: 'pw' }),
    });
    const creds = await pdsCredentialStore.get(USER_ID);
    expect(creds).toEqual({ pdsUrl: 'https://bsky.social', identifier: 'u.bsky.social', appPassword: 'pw' });
  });

  test('returns null when not linked', async () => {
    mockSecretService.getSecret.mockRejectedValue(new Error('Secret not found at path: ' + PATH));
    expect(await pdsCredentialStore.get(USER_ID)).toBeNull();
  });
});

describe('pdsCredentialStore.status', () => {
  test('reports linked with pdsUrl/identifier but never decrypts the value', async () => {
    mockSecretService.getSecret.mockResolvedValue({
      metadata: { pdsUrl: 'https://bsky.social', identifier: 'u.bsky.social' },
    });
    const result = await pdsCredentialStore.status(USER_ID);
    expect(result).toEqual({ linked: true, pdsUrl: 'https://bsky.social', identifier: 'u.bsky.social' });
    // includeValue must be false — status() is a metadata-only read.
    expect(mockSecretService.getSecret).toHaveBeenCalledWith(PATH, expect.any(String), false, null);
  });

  test('reports not linked when no secret exists', async () => {
    mockSecretService.getSecret.mockRejectedValue(new Error('not found'));
    expect(await pdsCredentialStore.status(USER_ID)).toEqual({ linked: false, pdsUrl: null, identifier: null });
  });
});

describe('pdsCredentialStore.revoke', () => {
  test('deletes the vault secret', async () => {
    mockSecretService.deleteSecret.mockResolvedValue();
    expect(await pdsCredentialStore.revoke(USER_ID)).toBe(true);
    expect(mockSecretService.deleteSecret).toHaveBeenCalledWith(PATH, expect.any(String));
  });

  test('is idempotent when nothing is linked', async () => {
    mockSecretService.deleteSecret.mockRejectedValue(new Error('Secret not found at path: ' + PATH));
    expect(await pdsCredentialStore.revoke(USER_ID)).toBe(false);
  });
});
