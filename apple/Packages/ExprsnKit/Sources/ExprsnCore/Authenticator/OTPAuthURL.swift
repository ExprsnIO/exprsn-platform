import Foundation

/// The `otpauth://` URL a QR code carries (Google Authenticator "Key URI Format").
///
///     otpauth://totp/Exprsn:rick@example.com?secret=JBSWY3DP&issuer=Exprsn
public enum OTPAuthURL {
    public enum ParseError: Error, Sendable, Equatable, LocalizedError {
        case notAnOTPAuthURL
        case unsupportedType(String)
        case missingSecret
        case invalidSecret
        case invalidParameter(String)

        public var errorDescription: String? {
            switch self {
            case .notAnOTPAuthURL:
                "That isn't an authenticator code. Look for a QR code or link starting with otpauth://"
            case let .unsupportedType(type):
                "\"\(type)\" codes aren't supported. Only time-based (TOTP) codes are."
            case .missingSecret:
                "That code is missing its secret key."
            case .invalidSecret:
                "The secret key isn't valid. Check it for typos."
            case let .invalidParameter(name):
                "That code has an invalid \(name) setting."
            }
        }
    }

    public static func parse(_ string: String) throws -> OTPAccount {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "otpauth"
        else { throw ParseError.notAnOTPAuthURL }

        let type = components.host?.lowercased() ?? ""
        guard type == "totp" else { throw ParseError.unsupportedType(type) }

        var parameters: [String: String] = [:]
        for item in components.queryItems ?? [] {
            parameters[item.name.lowercased()] = item.value
        }

        guard let encoded = parameters["secret"], !encoded.isEmpty else {
            throw ParseError.missingSecret
        }
        guard let secret = Base32.decode(encoded), !secret.isEmpty else {
            throw ParseError.invalidSecret
        }

        // The label is "Issuer:account" or just "account". `path` is already
        // percent-decoded by URLComponents.
        let label = String(components.path.drop { $0 == "/" })
        var labelIssuer: String?
        var accountName = label
        if let colon = label.firstIndex(of: ":") {
            labelIssuer = String(label[..<colon]).trimmingCharacters(in: .whitespaces)
            accountName = String(label[label.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }

        let algorithm: TOTP.Algorithm
        if let raw = parameters["algorithm"] {
            let normalized = raw.uppercased().replacingOccurrences(of: "-", with: "")
            guard let parsed = TOTP.Algorithm(rawValue: normalized) else {
                throw ParseError.invalidParameter("algorithm")
            }
            algorithm = parsed
        } else {
            algorithm = .sha1
        }

        let digits = try integer(parameters["digits"], default: 6, in: 6...8, name: "digits")
        let period = try integer(parameters["period"], default: 30, in: 1...300, name: "period")

        // The `issuer` parameter wins over the label prefix when both are present.
        let issuer = parameters["issuer"].flatMap { $0.isEmpty ? nil : $0 } ?? labelIssuer ?? ""

        return OTPAccount(
            issuer: issuer,
            accountName: accountName,
            secret: secret,
            algorithm: algorithm,
            digits: digits,
            period: period
        )
    }

    private static func integer(
        _ raw: String?,
        default fallback: Int,
        in range: ClosedRange<Int>,
        name: String
    ) throws -> Int {
        guard let raw else { return fallback }
        guard let value = Int(raw), range.contains(value) else {
            throw ParseError.invalidParameter(name)
        }
        return value
    }
}
