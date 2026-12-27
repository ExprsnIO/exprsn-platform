import Foundation

/// RFC 4648 Base32, the encoding authenticator secrets are shared in.
public enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    private static let values: [Character: UInt8] = {
        var table: [Character: UInt8] = [:]
        for (index, character) in alphabet.enumerated() {
            table[character] = UInt8(index)
        }
        return table
    }()

    /// Decodes a secret as people actually type it: any case, with or without
    /// padding, spaces, or dashes. Returns nil for anything else.
    public static func decode(_ string: String) -> Data? {
        let cleaned = string.uppercased().filter { $0 != " " && $0 != "-" && $0 != "=" }
        guard !cleaned.isEmpty else { return nil }

        var output = Data()
        output.reserveCapacity(cleaned.count * 5 / 8)
        var buffer: UInt32 = 0
        var bits = 0

        for character in cleaned {
            guard let value = values[character] else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xff))
                // Keep only the bits not yet emitted so the buffer cannot overflow.
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        return output
    }

    /// Encodes without padding.
    public static func encode(_ data: Data) -> String {
        var output = ""
        output.reserveCapacity((data.count * 8 + 4) / 5)
        var buffer: UInt32 = 0
        var bits = 0

        for byte in data {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 0x1f)])
                buffer &= (1 << UInt32(bits)) - 1
            }
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bits)) & 0x1f)])
        }
        return output
    }
}
