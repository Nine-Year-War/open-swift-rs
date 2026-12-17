//
//  NetUtil.swift
//  StringUtil.toBase37 (usernames on the wire) and CRC32 (java.util.zip.CRC32).
//

nonisolated enum Base37 {
    /// StringUtil.toBase37: up to 12 chars; a–z/A–Z → 1–26, 0–9 → 27–36, anything else → 0.
    static func encode(_ s: String) -> Int64 {
        var l: Int64 = 0
        for (i, c) in s.unicodeScalars.enumerated() where i < 12 {
            l = l &* 37
            switch c.value {
            case 65...90:  l += Int64(c.value) - 65 + 1
            case 97...122: l += Int64(c.value) - 97 + 1
            case 48...57:  l += Int64(c.value) - 48 + 27
            default: break
            }
        }
        while l % 37 == 0 && l != 0 { l /= 37 }   // StringUtil strips trailing spaces (zero digits)
        return l
    }

    private static let table = Array("_abcdefghijklmnopqrstuvwxyz0123456789")

    /// StringUtil.fromBase37
    static func decode(_ value: Int64) -> String {
        guard value > 0, value < 0x5B5B_57F8_A98A_5DD1, value % 37 != 0 else { return "invalid_name" }
        var v = value
        var out = [Character]()
        while v != 0 { let last = v; v /= 37; out.append(table[Int(last - v * 37)]) }
        return String(out.reversed())
    }

    /// StringUtil.formatName: '_' → ' ', capitalise the first letter and letters after spaces.
    static func formatName(_ s: String) -> String {
        var chars = Array(s)
        guard !chars.isEmpty else { return s }
        for j in chars.indices where chars[j] == "_" {
            chars[j] = " "
            if j + 1 < chars.count, chars[j + 1].isLowercase, chars[j + 1].isASCII { chars[j + 1] = Character(chars[j + 1].uppercased()) }
        }
        if chars[0].isLowercase, chars[0].isASCII { chars[0] = Character(chars[0].uppercased()) }
        return String(chars)
    }
}

/// ChatCompression.unpack: nibble-coded chat with a 13-entry fast table, then sentence casing.
nonisolated enum ChatCompression {
    private static let table: [Character] = Array(" etaoihnsrdlumwcyfgpbvkxjqz0123456789 !?.,:;()-&*\\'@#+=£$%\"[]")
    private static let range = 32 + 163   // ' ' + '£'

    static func unpack(_ b: Buffer, length: Int) -> String {
        var out = [Character]()
        var carry = -1
        for _ in 0..<length {
            let value = b.readU8()
            for nibble in [(value >> 4) & 0xF, value & 0xF] {
                if carry == -1 {
                    if nibble < 13 { out.append(table[nibble]) } else { carry = nibble }
                } else {
                    let i = (carry << 4) + nibble - range
                    if i >= 0 && i < table.count { out.append(table[i]) }
                    carry = -1
                }
            }
        }
        var upper = true
        for i in out.indices {
            let c = out[i]
            if upper, c >= "a", c <= "z" { out[i] = Character(c.uppercased()); upper = false }
            if c == "." || c == "!" || c == "?" { upper = true }
        }
        return String(out)
    }
}

nonisolated enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    /// As Java's `(int) crc32.getValue()`.
    static func javaInt(_ bytes: [UInt8]) -> Int { Int(Int32(bitPattern: checksum(bytes))) }
}
