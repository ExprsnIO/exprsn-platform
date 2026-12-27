/**
 * ═══════════════════════════════════════════════════════════
 * DeviceCredential Model — device-bound sign-in keys (FEAT-104 / ADR-0006)
 * ═══════════════════════════════════════════════════════════
 * One row per enrolled device. The device holds a P-256 private key that never
 * leaves it (Secure Enclave where available); only the PUBLIC key lives here,
 * and the server authenticates the device by challenge-response.
 *
 * Revocation is a soft delete (`revokedAt`): a revoked row is kept for audit
 * but can never authenticate again. `keyFingerprint` is unique among ACTIVE
 * credentials only, so a key may be re-enrolled after it has been revoked.
 *
 * `platform` / `protection` are STRING + isIn rather than ENUM on purpose: the
 * sync-based `db:migrate` cannot ALTER an existing enum type, so growing the
 * platform list later would otherwise need a hand-run migration.
 *
 * `protection` and `hardwareBacked` are self-reported by the client and are
 * informational only — the server cannot verify them.
 *
 * NEW table → safe under the sync-based `db:migrate` (it creates new tables).
 * Lands in the `auth` schema automatically via the instance-level
 * `define.schema:'auth'` — do NOT set a per-model schema.
 */

const { DataTypes } = require('sequelize');

const PLATFORMS = ['ios', 'ipados', 'macos', 'watchos', 'visionos'];
const PROTECTIONS = ['biometry', 'userPresence'];

module.exports = (sequelize) => {
  const DeviceCredential = sequelize.define('DeviceCredential', {
    id: {
      type: DataTypes.UUID,
      defaultValue: DataTypes.UUIDV4,
      primaryKey: true
    },

    userId: {
      type: DataTypes.UUID,
      allowNull: false,
      references: {
        model: 'users',
        key: 'id'
      },
      onDelete: 'CASCADE',
      onUpdate: 'CASCADE'
    },

    // User-facing label, e.g. "Rick's iPhone".
    name: {
      type: DataTypes.STRING(100),
      allowNull: false
    },

    platform: {
      type: DataTypes.STRING(16),
      allowNull: false,
      validate: {
        isIn: [PLATFORMS]
      }
    },

    // Which local gate guards the private key. Self-reported.
    protection: {
      type: DataTypes.STRING(16),
      allowNull: false,
      defaultValue: 'userPresence',
      validate: {
        isIn: [PROTECTIONS]
      }
    },

    // True when the key lives in the Secure Enclave. Self-reported.
    hardwareBacked: {
      type: DataTypes.BOOLEAN,
      allowNull: false,
      defaultValue: false
    },

    // P-256 public key, X9.63 uncompressed (65 bytes), standard base64.
    // Never returned by any route.
    publicKey: {
      type: DataTypes.STRING(128),
      allowNull: false
    },

    // Lowercase hex SHA-256 of the raw X9.63 public key.
    keyFingerprint: {
      type: DataTypes.STRING(64),
      allowNull: false
    },

    model: {
      type: DataTypes.STRING(100),
      allowNull: true
    },

    osVersion: {
      type: DataTypes.STRING(100),
      allowNull: true
    },

    appVersion: {
      type: DataTypes.STRING(100),
      allowNull: true
    },

    lastUsedAt: {
      type: DataTypes.DATE,
      allowNull: true
    },

    // Null = active. Set once, never cleared.
    revokedAt: {
      type: DataTypes.DATE,
      allowNull: true
    }
  }, {
    tableName: 'device_credentials',
    timestamps: true,
    indexes: [
      // Unique among ACTIVE credentials only (partial index).
      {
        name: 'device_credentials_active_fingerprint_uidx',
        unique: true,
        fields: ['keyFingerprint'],
        where: { revokedAt: null }
      },
      // Serves "this user's active devices" (list + the per-user limit count);
      // its leading column also covers plain userId lookups and the FK.
      { name: 'device_credentials_user_active_idx', fields: ['userId', 'revokedAt'] }
    ]
  });

  /**
   * The public `device` shape (ADR-0006). Deliberately omits `publicKey`,
   * `userId` and `revokedAt`.
   */
  DeviceCredential.prototype.toSafeObject = function() {
    return {
      id: this.id,
      name: this.name,
      platform: this.platform,
      protection: this.protection,
      hardwareBacked: this.hardwareBacked,
      keyFingerprint: this.keyFingerprint,
      model: this.model || null,
      osVersion: this.osVersion || null,
      appVersion: this.appVersion || null,
      createdAt: this.createdAt,
      lastUsedAt: this.lastUsedAt || null
    };
  };

  DeviceCredential.PLATFORMS = PLATFORMS;
  DeviceCredential.PROTECTIONS = PROTECTIONS;

  return DeviceCredential;
};
