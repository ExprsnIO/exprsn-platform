import CryptoKit
import Foundation

/// Time-based one-time passwords (RFC 6238, over RFC 4226 HOTP).
public enum TOTP {
    public enum Algorithm: String, Codable, Sendable, CaseIterable {
        case sha1 = "SHA1"
        case sha256 = "SHA256"
        case sha512 = "SHA512"
    }

    /// The code for the time step containing `date`.
    public static func code(
        secret: Data,
        at date: Date,
        period: Int = 30,
        digits: Int = 6,
        algorithm: Algorithm = .sha1
    ) -> String {
        let counter = UInt64(max(0, date.timeIntervalSince1970)) / UInt64(max(1, period))
        return hotp(secret: secret, counter: counter, digits: digits, algorithm: algorithm)
    }

    /// RFC 4226 HOTP.
    public static func hotp(
        secret: Data,
        counter: UInt64,
        digits: Int = 6,
        algorithm: Algorithm = .sha1
    ) -> String {
        let message = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        let key = SymmetricKey(data: secret)

        let mac: [UInt8] = switch algorithm {
        case .sha1: Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }

        // Dynamic truncation: the low nibble of the last byte picks a 4-byte window.
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let truncated = (UInt32(mac[offset] & 0x7f) << 24)
            | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8)
            | UInt32(mac[offset + 3])

        let width = min(max(digits, 6), 8)
        let modulus = (0..<width).reduce(UInt32(1)) { value, _ in value * 10 }
        let code = String(truncated % modulus)
        return String(repeating: "0", count: width - code.count) + code
    }

    /// Seconds until the code showing at `date` rolls over.
    public static func secondsRemaining(at date: Date, period: Int = 30) -> TimeInterval {
        let period = TimeInterval(max(1, period))
        let elapsed = date.timeIntervalSince1970.truncatingRemainder(dividingBy: period)
        return period - elapsed
    }
}

/// One account in the authenticator.
public struct OTPAccount: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    /// The service, e.g. "Exprsn".
    public var issuer: String
    /// The account at that service, usually an email address.
    public var accountName: String
    public var secret: Data
    public var algorithm: TOTP.Algorithm
    public var digits: Int
    public var period: Int

    public init(
        id: UUID = UUID(),
        issuer: String,
        accountName: String,
        secret: Data,
        algorithm: TOTP.Algorithm = .sha1,
        digits: Int = 6,
        period: Int = 30
    ) {
        self.id = id
        self.issuer = issuer
        self.accountName = accountName
        self.secret = secret
        self.algorithm = algorithm
        self.digits = digits
        self.period = period
    }

    public func code(at date: Date) -> String {
        TOTP.code(secret: secret, at: date, period: period, digits: digits, algorithm: algorithm)
    }

    public func secondsRemaining(at date: Date) -> TimeInterval {
        TOTP.secondsRemaining(at: date, period: period)
    }

    /// Whether this is the second factor for the given Exprsn account.
    public func isExprsnAccount(email: String) -> Bool {
        issuer.caseInsensitiveCompare("Exprsn") == .orderedSame
            && accountName.localizedCaseInsensitiveContains(email)
    }
}

public extension String {
    /// "123456" → "123 456", for reading a code aloud or across a room.
    var groupedForDisplay: String {
        guard count > 4 else { return self }
        let middle = index(startIndex, offsetBy: count / 2)
        return "\(self[..<middle]) \(self[middle...])"
    }
}
