//
//  Buffer.swift
//  Port of old_scape/src/main/java/Buffer.java
//
//  Naming convention preserved from the Java client:
//    (read[U]|write)[size][endianness][modifier]
//    LE = little endian, ME = middle endian (CDAB), RME = reversed middle endian (BADC)
//    A = v + 128, C = -v, S = 128 - v
//
//  All arithmetic deliberately mirrors Java's 32-bit two's-complement semantics
//  (wrapping, sign extension of `byte`) so packets are bit-identical on the wire.
//

import Foundation

nonisolated final class Buffer {

    private static let bitmask: [Int32] = (0...32).map { $0 == 32 ? -1 : Int32(truncatingIfNeeded: (Int64(1) << $0) - 1) }

    var data: [UInt8]
    var position: Int = 0
    var bitPosition: Int = 0
    /// Outbound opcode cipher. Only set on the client's outgoing packet buffer.
    var isaac: ISAAC?

    init(size: Int) { data = [UInt8](repeating: 0, count: size) }
    init(_ src: [UInt8]) { data = src }
    init(_ src: Data) { data = [UInt8](src) }

    // MARK: - Writes

    func writeOp(_ op: Int) {
        guard let isaac else { preconditionFailure("writeOp without ISAAC") }
        data[position] = UInt8(truncatingIfNeeded: op &+ Int(isaac.next()))
        position += 1
    }

    /// Back-patches a var-size packet's length byte.
    func writeSize(_ value: Int) { data[position - value - 1] = UInt8(truncatingIfNeeded: value) }

    func write8(_ v: Int)  { data[position] = UInt8(truncatingIfNeeded: v); position += 1 }
    func write8C(_ v: Int) { write8(-v) }
    func write8S(_ v: Int) { write8(128 - v) }

    func write16(_ v: Int)    { write8(v >> 8); write8(v) }
    func write16A(_ v: Int)   { write8(v >> 8); write8(v + 128) }
    func write16LE(_ v: Int)  { write8(v); write8(v >> 8) }
    func write16LEA(_ v: Int) { write8(v + 128); write8(v >> 8) }
    func write24(_ v: Int)    { write8(v >> 16); write8(v >> 8); write8(v) }
    func write32(_ v: Int)    { write8(v >> 24); write8(v >> 16); write8(v >> 8); write8(v) }
    func write32LE(_ v: Int)  { write8(v); write8(v >> 8); write8(v >> 16); write8(v >> 24) }
    func write64(_ v: Int64)  { for s in stride(from: 56, through: 0, by: -8) { write8(Int(truncatingIfNeeded: v >> Int64(s))) } }

    /// ISO-8859-1, '\n' terminated.
    func writeString(_ s: String) {
        for scalar in s.unicodeScalars { write8(scalar.value <= 0xFF ? Int(scalar.value) : Int(UInt8(ascii: "?"))) }
        write8(10)
    }

    func write(_ src: [UInt8], offset: Int = 0, length: Int? = nil) {
        let len = length ?? src.count - offset
        data.replaceSubrange(position..<(position + len), with: src[offset..<(offset + len)])
        position += len
    }

    /// Writes `src[off..<off+len]` reversed, each byte +128.
    func writeA(_ src: [UInt8], offset: Int, length: Int) {
        var i = offset + length - 1
        while i >= offset { write8(Int(src[i]) + 128); i -= 1 }
    }

    // MARK: - Reads (signed results follow Java `byte` semantics)

    @inline(__always) private func next() -> UInt8 { defer { position += 1 }; return data[position] }
    @inline(__always) private func at(_ i: Int) -> Int { Int(data[i]) }

    func read8() -> Int  { Int(Int8(bitPattern: next())) }
    func read8C() -> Int { Int(Int8(truncatingIfNeeded: -Int(Int8(bitPattern: next())))) }
    func read8S() -> Int { Int(Int8(truncatingIfNeeded: 128 - Int(Int8(bitPattern: next())))) }

    func readU8() -> Int  { Int(next()) }
    func readU8A() -> Int { (Int(Int8(bitPattern: next())) - 128) & 0xFF }
    func readU8C() -> Int { (-Int(Int8(bitPattern: next()))) & 0xFF }
    func readU8S() -> Int { (128 - Int(Int8(bitPattern: next()))) & 0xFF }

    /// 1–2 byte varint, range -16384...16383.
    func readSmart() -> Int { data[position] < 128 ? readU8() - 64 : readU16() - 49152 }
    /// 1–2 byte varint, range 0...32767.
    func readUSmart() -> Int { data[position] < 128 ? readU8() : readU16() - 32768 }

    func readU16() -> Int    { position += 2; return (at(position - 2) << 8) + at(position - 1) }
    func readU16A() -> Int   { position += 2; return (at(position - 2) << 8) + ((at(position - 1) - 128) & 0xFF) }
    func readU16LE() -> Int  { position += 2; return (at(position - 1) << 8) + at(position - 2) }
    func readU16LEA() -> Int { position += 2; return (at(position - 1) << 8) + ((at(position - 2) - 128) & 0xFF) }

    private static func signed16(_ v: Int) -> Int { v > 32767 ? v - 65536 : v }
    func read16() -> Int    { Self.signed16(readU16()) }
    func read16LE() -> Int  { Self.signed16(readU16LE()) }
    func read16LEA() -> Int { Self.signed16(readU16LEA()) }

    func read24() -> Int { position += 3; return (at(position - 3) << 16) + (at(position - 2) << 8) + at(position - 1) }

    /// Signed 32-bit result, as Java `int`.
    func read32() -> Int {
        position += 4
        return Int(Int32(bitPattern: UInt32(at(position - 4)) << 24 | UInt32(at(position - 3)) << 16 | UInt32(at(position - 2)) << 8 | UInt32(at(position - 1))))
    }
    func read32ME() -> Int {
        position += 4
        return Int(Int32(bitPattern: UInt32(at(position - 3)) << 24 | UInt32(at(position - 4)) << 16 | UInt32(at(position - 1)) << 8 | UInt32(at(position - 2))))
    }
    func read32RME() -> Int {
        position += 4
        return Int(Int32(bitPattern: UInt32(at(position - 2)) << 24 | UInt32(at(position - 1)) << 16 | UInt32(at(position - 4)) << 8 | UInt32(at(position - 3))))
    }

    func read64() -> Int64 {
        let hi = Int64(UInt32(truncatingIfNeeded: read32()))
        let lo = Int64(UInt32(truncatingIfNeeded: read32()))
        return (hi << 32) &+ lo
    }

    /// ISO-8859-1, '\n' terminated.
    func readString() -> String {
        let start = position
        while data[position] != 10 { position += 1 }
        let s = String(bytes: data[start..<position], encoding: .isoLatin1) ?? ""
        position += 1
        return s
    }

    func read(into dst: inout [UInt8], offset: Int = 0, length: Int) {
        dst.replaceSubrange(offset..<(offset + length), with: data[position..<(position + length)])
        position += length
    }

    func readBytes(_ length: Int) -> [UInt8] {
        defer { position += length }
        return Array(data[position..<(position + length)])
    }

    func readReversed(into dst: inout [UInt8], offset: Int, length: Int) {
        var i = offset + length - 1
        while i >= offset { dst[i] = next(); i -= 1 }
    }

    // MARK: - Bit access

    func accessBits() { bitPosition = position * 8 }
    func accessBytes() { position = (bitPosition + 7) / 8 }

    func readBits(_ count: Int) -> Int {
        var n = count
        var bytePos = bitPosition >> 3
        var remaining = 8 - (bitPosition & 7)
        var value: Int32 = 0
        bitPosition += n
        while n > remaining {
            value &+= (Int32(data[bytePos]) & Self.bitmask[remaining]) << Int32(n - remaining)
            bytePos += 1
            n -= remaining
            remaining = 8
        }
        if n == remaining {
            value &+= Int32(data[bytePos]) & Self.bitmask[remaining]
        } else {
            value &+= (Int32(data[bytePos]) >> Int32(remaining - n)) & Self.bitmask[n]
        }
        return Int(value)
    }

    // MARK: - RSA

    /// Replaces the buffer's contents [0, position) with `len:u8, modPow(contents)`.
    /// Matches Java's `new BigInteger(raw).modPow(e, m).toByteArray()` (signed, minimal two's complement).
    func rsaEncrypt(exponent: BigUInt, modulus: BigUInt) {
        let raw = Array(data[0..<position])
        let encrypted = BigUInt(bytes: raw).power(exponent, modulus: modulus).javaSignedBytes()
        position = 0
        write8(encrypted.count)
        write(encrypted)
    }
}
