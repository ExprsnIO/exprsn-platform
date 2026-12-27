import Foundation

/// The authenticator's accounts, persisted as one Keychain item so every change
/// is atomic.
public struct OTPVault: Sendable {
    private static let storageKey = "otp-accounts.v1"
    private let secrets: any SecretStore

    public init(secrets: any SecretStore) {
        self.secrets = secrets
    }

    public func accounts() throws -> [OTPAccount] {
        try secrets.value([OTPAccount].self, for: Self.storageKey) ?? []
    }

    /// Adds an account. Adding one that is already present (same issuer,
    /// account, and secret) returns the existing entry instead of a duplicate.
    @discardableResult
    public func add(_ account: OTPAccount) throws -> OTPAccount {
        var all = try accounts()
        if let existing = all.first(where: {
            $0.secret == account.secret
                && $0.issuer.caseInsensitiveCompare(account.issuer) == .orderedSame
                && $0.accountName.caseInsensitiveCompare(account.accountName) == .orderedSame
        }) {
            return existing
        }
        all.append(account)
        try secrets.set(all, for: Self.storageKey)
        return account
    }

    public func remove(id: OTPAccount.ID) throws {
        var all = try accounts()
        all.removeAll { $0.id == id }
        try secrets.set(all, for: Self.storageKey)
    }

    /// Replaces the whole vault. Used by the watch, which mirrors the phone.
    public func replaceAll(with accounts: [OTPAccount]) throws {
        try secrets.set(accounts, for: Self.storageKey)
    }
}
