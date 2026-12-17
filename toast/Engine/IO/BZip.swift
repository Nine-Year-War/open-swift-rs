//
//  BZip2.swift
//  Replaces old_scape/.../BZip2.java (which wrapped commons-compress).
//
//  Jagex archives store bzip2 streams with the 4-byte "BZh1" header stripped,
//  so decoding starts directly at the first block magic. Block size is 100k.
//  Pure Swift so it builds on every Apple platform the target supports.
//

import Foundation

nonisolated enum BZip2 {

    enum Error: Swift.Error { case badBlockMagic, randomizedBlock, corrupt(String), truncated }

    /// Decompresses a headerless bzip2 stream from `src[offset..<offset+length]`.
    /// - Parameter expectedSize: when known (it always is for Jagex archives), output is pre-sized and decoding
    ///   stops once full, mirroring `IOUtils.readFully` in the Java client.
    static func decompress(_ src: [UInt8], offset: Int = 0, length: Int? = nil, expectedSize: Int? = nil) throws -> [UInt8] {
        let end = offset + (length ?? src.count - offset)
        var bits = BitReader(src: src, position: offset, end: end)
        var out = [UInt8]()
        out.reserveCapacity(expectedSize ?? (end - offset) * 4)
        let cap = expectedSize ?? Int.max

        while out.count < cap {
            let magic = try bits.read(48)
            if magic == 0x1772_4538_5090 { break }                 // end of stream (sqrt(pi))
            guard magic == 0x3141_5926_5359 else { throw Error.badBlockMagic } // block (pi)
            _ = try bits.read(32)                                  // block CRC (Jagex client never checks)
            if try bits.read(1) != 0 { throw Error.randomizedBlock }
            let origPtr = Int(try bits.read(24))
            try decodeBlock(&bits, origPtr: origPtr, into: &out, cap: cap)
        }
        if let expectedSize, out.count < expectedSize { throw Error.truncated }
        return out
    }

    // MARK: - Bit reader (MSB first)

    struct BitReader {
        let src: [UInt8]
        var position: Int
        let end: Int
        var buffer: UInt64 = 0
        var live = 0

        mutating func read(_ n: Int) throws -> UInt64 {
            while live < n {
                guard position < end else { throw Error.truncated }
                buffer = (buffer << 8) | UInt64(src[position]); position += 1; live += 8
            }
            live -= n
            return (buffer >> UInt64(live)) & ((1 << UInt64(n)) - 1)
        }
        @inline(__always) mutating func bit() throws -> Int { Int(try read(1)) }
    }

    // MARK: - Huffman tables

    private struct Huffman {
        var limit = [Int](repeating: 0, count: 25)
        var base = [Int](repeating: 0, count: 25)
        var perm = [Int](repeating: 0, count: 258)
        var minLen = 32, maxLen = 0

        init(lengths: [Int]) {
            for l in lengths { minLen = min(minLen, l); maxLen = max(maxLen, l) }
            var pp = 0
            for i in minLen...maxLen { for (sym, l) in lengths.enumerated() where l == i { perm[pp] = sym; pp += 1 } }
            var counts = [Int](repeating: 0, count: 25)
            for l in lengths { counts[l + 1] += 1 }
            for i in 1..<25 { counts[i] += counts[i - 1] }
            var vec = 0
            for i in minLen...maxLen {
                vec += counts[i + 1] - counts[i]
                limit[i] = vec - 1
                vec <<= 1
            }
            base = counts
            if minLen < maxLen { for i in (minLen + 1)...maxLen { base[i] = ((limit[i - 1] + 1) << 1) - counts[i] } }
        }

        func decode(_ bits: inout BitReader) throws -> Int {
            var n = minLen
            var v = Int(try bits.read(n))
            while n <= maxLen && v > limit[n] { n += 1; v = (v << 1) | (try bits.bit()) }
            guard n <= maxLen, v - base[n] >= 0, v - base[n] < perm.count else { throw Error.corrupt("huffman") }
            return perm[v - base[n]]
        }
    }

    // MARK: - Block

    private static func decodeBlock(_ bits: inout BitReader, origPtr: Int, into out: inout [UInt8], cap: Int) throws {
        // Symbol map
        let used16 = try bits.read(16)
        var seqToUnseq = [UInt8]()
        for i in 0..<16 where used16 & (0x8000 >> UInt64(i)) != 0 {
            let used = try bits.read(16)
            for j in 0..<16 where used & (0x8000 >> UInt64(j)) != 0 { seqToUnseq.append(UInt8(i * 16 + j)) }
        }
        guard !seqToUnseq.isEmpty else { throw Error.corrupt("no symbols") }
        let alphaSize = seqToUnseq.count + 2

        // Selectors
        let nGroups = Int(try bits.read(3))
        let nSelectors = Int(try bits.read(15))
        guard (2...6).contains(nGroups), nSelectors > 0 else { throw Error.corrupt("groups") }
        var mtfGroups = Array(0..<nGroups)
        var selectors = [Int](repeating: 0, count: nSelectors)
        for i in 0..<nSelectors {
            var j = 0
            while try bits.bit() == 1 { j += 1; guard j < nGroups else { throw Error.corrupt("selector") } }
            let v = mtfGroups.remove(at: j); mtfGroups.insert(v, at: 0)
            selectors[i] = v
        }

        // Code lengths (delta coded)
        var tables = [Huffman]()
        for _ in 0..<nGroups {
            var curr = Int(try bits.read(5))
            var lengths = [Int](repeating: 0, count: alphaSize)
            for s in 0..<alphaSize {
                while true {
                    guard (1...20).contains(curr) else { throw Error.corrupt("code length") }
                    if try bits.bit() == 0 { break }
                    curr += (try bits.bit() == 0) ? 1 : -1
                }
                lengths[s] = curr
            }
            tables.append(Huffman(lengths: lengths))
        }

        // MTF + RUNA/RUNB decode → tt (low byte = symbol)
        let eob = alphaSize - 1
        var mtf = (0..<seqToUnseq.count).map { UInt8($0) }
        var tt = [UInt32](); tt.reserveCapacity(100_000)
        var counts = [Int](repeating: 0, count: 256)
        var groupIndex = -1, groupLeft = 0
        var run = 0, runWeight = 1

        func flushRun() {
            guard run > 0 else { return }
            let b = seqToUnseq[Int(mtf[0])]
            counts[Int(b)] += run
            tt.append(contentsOf: repeatElement(UInt32(b), count: run))
            run = 0; runWeight = 1
        }

        while true {
            if groupLeft == 0 {
                groupIndex += 1
                guard groupIndex < nSelectors else { throw Error.corrupt("selectors exhausted") }
                groupLeft = 50
            }
            groupLeft -= 1
            let sym = try tables[selectors[groupIndex]].decode(&bits)
            if sym <= 1 {                                  // RUNA / RUNB
                run += (sym + 1) * runWeight
                runWeight <<= 1
                guard run <= 900_000 else { throw Error.corrupt("run") }
                continue
            }
            flushRun()
            if sym == eob { break }
            let idx = sym - 1
            let v = mtf[idx]
            mtf.remove(at: idx); mtf.insert(v, at: 0)
            let b = seqToUnseq[Int(v)]
            counts[Int(b)] += 1
            tt.append(UInt32(b))
        }

        let n = tt.count
        guard origPtr < n else { throw Error.corrupt("origPtr") }

        // Inverse BWT
        var cftab = [Int](repeating: 0, count: 257)
        for i in 0..<256 { cftab[i + 1] = cftab[i] + counts[i] }
        for i in 0..<n {
            let b = Int(tt[i] & 0xFF)
            tt[cftab[b]] |= UInt32(i) << 8
            cftab[b] += 1
        }

        // Walk + undo initial RLE (4 equal bytes followed by a repeat count)
        var pos = Int(tt[origPtr] >> 8)
        var last = -1, same = 0
        for _ in 0..<n {
            guard out.count < cap else { return }
            let entry = tt[pos]
            let b = Int(entry & 0xFF)
            pos = Int(entry >> 8)
            if same == 4 {
                let extra = min(b, cap - out.count)
                if let l = UInt8(exactly: last) { out.append(contentsOf: repeatElement(l, count: extra)) }
                same = 0; last = -1
                continue
            }
            if b == last { same += 1 } else { same = 1; last = b }
            out.append(UInt8(b))
        }
    }
}
