//
//  BigUInt.swift
//  Minimal arbitrary-precision unsigned integer: just enough to replace
//  java.math.BigInteger for the 317 login block (one modPow per login).
//  Not constant-time; this is a game login, not a TLS stack.
//

nonisolated struct BigUInt: Equatable, CustomStringConvertible {
    /// Little-endian 32-bit limbs, no trailing zero limbs (zero == []).
    private(set) var limbs: [UInt32]

    init(limbs: [UInt32]) { self.limbs = limbs; normalize() }
    init(_ v: UInt64) { self.init(limbs: [UInt32(truncatingIfNeeded: v), UInt32(truncatingIfNeeded: v >> 32)]) }

    /// Big-endian unsigned magnitude.
    init(bytes: [UInt8]) {
        var l = [UInt32](repeating: 0, count: (bytes.count + 3) / 4)
        for (i, byte) in bytes.reversed().enumerated() { l[i / 4] |= UInt32(byte) << UInt32((i % 4) * 8) }
        self.init(limbs: l)
    }

    init?(decimal: String) {
        var r = BigUInt(limbs: [])
        for ch in decimal {
            guard let d = ch.wholeNumberValue else { return nil }
            r = r.multiplied(bySmall: 10).adding(small: UInt32(d))
        }
        self = r
    }

    var isZero: Bool { limbs.isEmpty }
    var bitWidth: Int { limbs.isEmpty ? 0 : limbs.count * 32 - limbs.last!.leadingZeroBitCount }

    private mutating func normalize() { while limbs.last == 0 { limbs.removeLast() } }

    func bit(_ i: Int) -> Bool { i / 32 < limbs.count && (limbs[i / 32] >> UInt32(i % 32)) & 1 == 1 }

    static func < (a: BigUInt, b: BigUInt) -> Bool {
        if a.limbs.count != b.limbs.count { return a.limbs.count < b.limbs.count }
        for i in stride(from: a.limbs.count - 1, through: 0, by: -1) where a.limbs[i] != b.limbs[i] {
            return a.limbs[i] < b.limbs[i]
        }
        return false
    }

    func multiplied(bySmall m: UInt32) -> BigUInt {
        var out = [UInt32](); out.reserveCapacity(limbs.count + 1)
        var carry: UInt64 = 0
        for l in limbs { let p = UInt64(l) * UInt64(m) + carry; out.append(UInt32(truncatingIfNeeded: p)); carry = p >> 32 }
        out.append(UInt32(carry))
        return BigUInt(limbs: out)
    }

    func adding(small s: UInt32) -> BigUInt {
        var out = limbs; var carry = UInt64(s); var i = 0
        while carry != 0 {
            if i == out.count { out.append(0) }
            let t = UInt64(out[i]) + carry; out[i] = UInt32(truncatingIfNeeded: t); carry = t >> 32; i += 1
        }
        return BigUInt(limbs: out)
    }

    static func * (a: BigUInt, b: BigUInt) -> BigUInt {
        if a.isZero || b.isZero { return BigUInt(limbs: []) }
        var out = [UInt32](repeating: 0, count: a.limbs.count + b.limbs.count)
        for i in 0..<a.limbs.count {
            var carry: UInt64 = 0
            let ai = UInt64(a.limbs[i])
            for j in 0..<b.limbs.count {
                let t = ai * UInt64(b.limbs[j]) + UInt64(out[i + j]) + carry
                out[i + j] = UInt32(truncatingIfNeeded: t); carry = t >> 32
            }
            out[i + b.limbs.count] = UInt32(carry)
        }
        return BigUInt(limbs: out)
    }

    /// In-place a -= b, requires a >= b.
    private static func subtract(_ a: inout [UInt32], _ b: [UInt32]) {
        var borrow: Int64 = 0
        for i in 0..<a.count {
            var t = Int64(a[i]) - borrow - (i < b.count ? Int64(b[i]) : 0)
            if t < 0 { t += 1 << 32; borrow = 1 } else { borrow = 0 }
            a[i] = UInt32(t)
        }
    }

    /// Binary long-division remainder.
    static func % (a: BigUInt, m: BigUInt) -> BigUInt {
        precondition(!m.isZero, "modulus is zero")
        if a < m { return a }
        var r = BigUInt(limbs: [])
        for i in stride(from: a.bitWidth - 1, through: 0, by: -1) {
            // r = (r << 1) | bit
            var carry: UInt32 = a.bit(i) ? 1 : 0
            for k in 0..<r.limbs.count { let nc = r.limbs[k] >> 31; r.limbs[k] = (r.limbs[k] << 1) | carry; carry = nc }
            if carry != 0 { r.limbs.append(carry) }
            if !(r < m) { subtract(&r.limbs, m.limbs); r.normalize() }
        }
        return r
    }

    func power(_ exponent: BigUInt, modulus m: BigUInt) -> BigUInt {
        var result = BigUInt(1) % m
        var base = self % m
        for i in 0..<exponent.bitWidth {
            if exponent.bit(i) { result = (result * base) % m }
            base = (base * base) % m
        }
        return result
    }

    /// Big-endian unsigned bytes, minimal.
    var bytes: [UInt8] {
        var out = [UInt8]()
        for l in limbs.reversed() { for s in stride(from: 24, through: 0, by: -8) { out.append(UInt8(truncatingIfNeeded: l >> UInt32(s))) } }
        while out.first == 0 { out.removeFirst() }
        return out
    }

    /// Equivalent of BigInteger.toByteArray() for a non-negative value.
    func javaSignedBytes() -> [UInt8] {
        let b = bytes
        if b.isEmpty { return [0] }
        return b[0] & 0x80 != 0 ? [0] + b : b
    }

    var description: String {
        if isZero { return "0" }
        var digits = [Character](); var cur = limbs
        while !cur.isEmpty {
            var rem: UInt64 = 0
            for i in stride(from: cur.count - 1, through: 0, by: -1) {
                let t = (rem << 32) | UInt64(cur[i]); cur[i] = UInt32(t / 10); rem = t % 10
            }
            while cur.last == 0 { cur.removeLast() }
            digits.append(Character(String(rem)))
        }
        return String(digits.reversed())
    }
}
