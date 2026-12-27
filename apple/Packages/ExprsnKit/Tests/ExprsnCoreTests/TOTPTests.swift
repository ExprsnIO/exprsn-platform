import Foundation
import Testing
@testable import ExprsnCore

@Suite("TOTP")
struct TOTPTests {
    // RFC 6238 Appendix B. Each algorithm uses its own seed length.
    static let sha1Seed = Data("12345678901234567890".utf8)
    static let sha256Seed = Data("12345678901234567890123456789012".utf8)
    static let sha512Seed = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8)

    @Test("RFC 6238 vectors", arguments: [
        (59, "94287082", "46119246", "90693936"),
        (1_111_111_109, "07081804", "68084774", "25091201"),
        (1_111_111_111, "14050471", "67062674", "99943326"),
        (1_234_567_890, "89005924", "91819424", "93441116"),
        (2_000_000_000, "69279037", "90698825", "38618901"),
        (20_000_000_000, "65353130", "77737706", "47863826"),
    ])
    func rfc6238(time: Int, sha1: String, sha256: String, sha512: String) {
        let date = Date(timeIntervalSince1970: TimeInterval(time))
        #expect(TOTP.code(secret: Self.sha1Seed, at: date, digits: 8, algorithm: .sha1) == sha1)
        #expect(TOTP.code(secret: Self.sha256Seed, at: date, digits: 8, algorithm: .sha256) == sha256)
        #expect(TOTP.code(secret: Self.sha512Seed, at: date, digits: 8, algorithm: .sha512) == sha512)
    }

    @Test("RFC 4226 HOTP vectors")
    func rfc4226() {
        let expected = [
            "755224", "287082", "359152", "969429", "338314",
            "254676", "287922", "162583", "399871", "520489",
        ]
        for (counter, code) in expected.enumerated() {
            #expect(TOTP.hotp(secret: Self.sha1Seed, counter: UInt64(counter)) == code)
        }
    }

    @Test("Codes keep their leading zeros")
    func leadingZeros() {
        let date = Date(timeIntervalSince1970: 1_111_111_109)
        let code = TOTP.code(secret: Self.sha1Seed, at: date, digits: 8)
        #expect(code == "07081804")
        #expect(code.count == 8)
    }

    @Test("Countdown runs from the period down to zero")
    func secondsRemaining() {
        #expect(TOTP.secondsRemaining(at: Date(timeIntervalSince1970: 60)) == 30)
        #expect(TOTP.secondsRemaining(at: Date(timeIntervalSince1970: 75)) == 15)
        #expect(TOTP.secondsRemaining(at: Date(timeIntervalSince1970: 89)) == 1)
    }

    @Test("Codes group for display")
    func grouping() {
        #expect("123456".groupedForDisplay == "123 456")
        #expect("12345678".groupedForDisplay == "1234 5678")
    }
}

@Suite("Base32")
struct Base32Tests {
    // RFC 4648 section 10.
    @Test("RFC 4648 vectors", arguments: [
        ("f", "MY"),
        ("fo", "MZXQ"),
        ("foo", "MZXW6"),
        ("foob", "MZXW6YQ"),
        ("fooba", "MZXW6YTB"),
        ("foobar", "MZXW6YTBOI"),
    ])
    func vectors(plain: String, encoded: String) {
        #expect(Base32.encode(Data(plain.utf8)) == encoded)
        #expect(Base32.decode(encoded) == Data(plain.utf8))
    }

    @Test("Accepts secrets the way people type them")
    func lenientInput() {
        let expected = Data("foobar".utf8)
        #expect(Base32.decode("mzxw6ytboi") == expected)
        #expect(Base32.decode("MZXW 6YTB OI") == expected)
        #expect(Base32.decode("MZXW-6YTB-OI") == expected)
        #expect(Base32.decode("MZXW6YTBOI======") == expected)
    }

    @Test("Rejects anything that isn't Base32")
    func invalidInput() {
        #expect(Base32.decode("") == nil)
        #expect(Base32.decode("   ") == nil)
        #expect(Base32.decode("MZXW1") == nil) // 1 is not in the alphabet
        #expect(Base32.decode("not base32!") == nil)
    }

    @Test("Long secrets survive a round trip")
    func longRoundTrip() {
        let data = Data((0..<64).map { UInt8(truncatingIfNeeded: $0 * 37 + 11) })
        #expect(Base32.decode(Base32.encode(data)) == data)
    }
}

@Suite("otpauth URLs")
struct OTPAuthURLTests {
    @Test("Parses what the Exprsn auth module issues")
    func exprsnURL() throws {
        // speakeasy: name "Exprsn (rick@example.com)", issuer "Exprsn".
        let url = "otpauth://totp/Exprsn%20(rick%40example.com)?secret=JBSWY3DPEHPK3PXP&issuer=Exprsn"
        let account = try OTPAuthURL.parse(url)
        #expect(account.issuer == "Exprsn")
        #expect(account.accountName == "Exprsn (rick@example.com)")
        #expect(account.secret == Base32.decode("JBSWY3DPEHPK3PXP"))
        #expect(account.algorithm == .sha1)
        #expect(account.digits == 6)
        #expect(account.period == 30)
        #expect(account.isExprsnAccount(email: "rick@example.com"))
        #expect(!account.isExprsnAccount(email: "someone@else.com"))
    }

    @Test("Splits an Issuer:account label")
    func labelWithIssuer() throws {
        let account = try OTPAuthURL.parse("otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP")
        #expect(account.issuer == "GitHub")
        #expect(account.accountName == "octocat")
    }

    @Test("The issuer parameter wins over the label")
    func issuerParameterWins() throws {
        let account = try OTPAuthURL.parse("otpauth://totp/Old:me?secret=JBSWY3DPEHPK3PXP&issuer=New")
        #expect(account.issuer == "New")
        #expect(account.accountName == "me")
    }

    @Test("Honors non-default parameters")
    func customParameters() throws {
        let account = try OTPAuthURL.parse(
            "otpauth://totp/Svc:me?secret=JBSWY3DPEHPK3PXP&algorithm=SHA256&digits=8&period=60"
        )
        #expect(account.algorithm == .sha256)
        #expect(account.digits == 8)
        #expect(account.period == 60)
    }

    @Test("Rejects malformed input")
    func rejections() {
        #expect(throws: OTPAuthURL.ParseError.notAnOTPAuthURL) {
            try OTPAuthURL.parse("https://example.com")
        }
        #expect(throws: OTPAuthURL.ParseError.unsupportedType("hotp")) {
            try OTPAuthURL.parse("otpauth://hotp/me?secret=JBSWY3DPEHPK3PXP&counter=1")
        }
        #expect(throws: OTPAuthURL.ParseError.missingSecret) {
            try OTPAuthURL.parse("otpauth://totp/me?issuer=X")
        }
        #expect(throws: OTPAuthURL.ParseError.invalidSecret) {
            try OTPAuthURL.parse("otpauth://totp/me?secret=!!!!")
        }
        #expect(throws: OTPAuthURL.ParseError.invalidParameter("digits")) {
            try OTPAuthURL.parse("otpauth://totp/me?secret=JBSWY3DPEHPK3PXP&digits=12")
        }
        #expect(throws: OTPAuthURL.ParseError.invalidParameter("period")) {
            try OTPAuthURL.parse("otpauth://totp/me?secret=JBSWY3DPEHPK3PXP&period=0")
        }
    }
}

@Suite("Vault")
struct OTPVaultTests {
    @Test("Adds, lists, and removes accounts")
    func lifecycle() throws {
        let vault = OTPVault(secrets: InMemorySecretStore())
        #expect(try vault.accounts().isEmpty)

        let first = try vault.add(OTPAccount(issuer: "Exprsn", accountName: "a@x.io", secret: Data([1, 2, 3])))
        let second = try vault.add(OTPAccount(issuer: "GitHub", accountName: "a", secret: Data([4, 5, 6])))
        #expect(try vault.accounts().map(\.id) == [first.id, second.id])

        try vault.remove(id: first.id)
        #expect(try vault.accounts().map(\.id) == [second.id])
    }

    @Test("Adding the same account twice keeps one entry")
    func deduplicates() throws {
        let vault = OTPVault(secrets: InMemorySecretStore())
        let original = try vault.add(OTPAccount(issuer: "Exprsn", accountName: "a@x.io", secret: Data([1, 2, 3])))
        let again = try vault.add(OTPAccount(issuer: "exprsn", accountName: "A@X.IO", secret: Data([1, 2, 3])))
        #expect(again.id == original.id)
        #expect(try vault.accounts().count == 1)
    }
}
