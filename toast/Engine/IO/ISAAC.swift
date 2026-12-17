//
//  ISAAC.swift
//  Replaces org.apache.commons.math3.random.ISAACRandom as used by Game.java.
//
//  The Java client passes a 256-int seed array (4 meaningful ints, zero-padded),
//  which makes commons-math behave identically to Jagex's original ISAAC:
//  results[] = seed (zero-filled), one isaac() round after init, values consumed
//  from index 255 downward.
//

nonisolated final class ISAAC {
    private static let size = 256
    private var rsl = [Int32](repeating: 0, count: 256)
    private var mem = [Int32](repeating: 0, count: 256)
    private var count = 0
    private var a: Int32 = 0, b: Int32 = 0, c: Int32 = 0

    /// - Parameter seed: up to 256 ints; missing entries are zero (Jagex/317 semantics).
    init(seed: [Int32]) {
        for (i, v) in seed.prefix(Self.size).enumerated() { rsl[i] = v }
        initState()
    }

    convenience init(seed: [Int]) { self.init(seed: seed.map { Int32(truncatingIfNeeded: $0) }) }

    /// Equivalent to ISAACRandom.nextInt().
    func next() -> Int32 {
        if count < 0 {
            isaac()
            count = Self.size - 1
        }
        defer { count -= 1 }
        return rsl[count]
    }

    private func initState() {
        let golden = Int32(bitPattern: 0x9E37_79B9)
        var arr = [Int32](repeating: golden, count: 8)
        for _ in 0..<4 { Self.shuffle(&arr) }
        for pass in 0..<2 {
            for j in stride(from: 0, to: Self.size, by: 8) {
                for k in 0..<8 { arr[k] &+= (pass == 0 ? rsl[j + k] : mem[j + k]) }
                Self.shuffle(&arr)
                for k in 0..<8 { mem[j + k] = arr[k] }
            }
        }
        isaac()
        count = Self.size - 1
    }

    private static func shuffle(_ x: inout [Int32]) {
        func lsr(_ v: Int32, _ s: Int32) -> Int32 { Int32(bitPattern: UInt32(bitPattern: v) >> UInt32(s)) }
        x[0] ^= x[1] << 11;     x[3] &+= x[0]; x[1] &+= x[2]
        x[1] ^= lsr(x[2], 2);   x[4] &+= x[1]; x[2] &+= x[3]
        x[2] ^= x[3] << 8;      x[5] &+= x[2]; x[3] &+= x[4]
        x[3] ^= lsr(x[4], 16);  x[6] &+= x[3]; x[4] &+= x[5]
        x[4] ^= x[5] << 10;     x[7] &+= x[4]; x[5] &+= x[6]
        x[5] ^= lsr(x[6], 4);   x[0] &+= x[5]; x[6] &+= x[7]
        x[6] ^= x[7] << 8;      x[1] &+= x[6]; x[7] &+= x[0]
        x[7] ^= lsr(x[0], 9);   x[2] &+= x[7]; x[0] &+= x[1]
    }

    private func isaac() {
        c &+= 1
        b &+= c
        let half = Self.size / 2
        var i = 0
        var j = half
        func step(_ mix: Int32) {
            let x = mem[i]
            a = mix &+ mem[j]; j += 1
            let y = mem[Int((UInt32(bitPattern: x) >> 2) & 0xFF)] &+ a &+ b
            mem[i] = y
            b = mem[Int((UInt32(bitPattern: y) >> 10) & 0xFF)] &+ x
            rsl[i] = b
            i += 1
        }
        func lsr(_ v: Int32, _ s: Int32) -> Int32 { Int32(bitPattern: UInt32(bitPattern: v) >> UInt32(s)) }
        for pass in 0..<2 {
            if pass == 1 { j = 0 }
            while (pass == 0 ? i < half : j < half) {
                step(a ^ (a << 13))
                step(a ^ lsr(a, 6))
                step(a ^ (a << 2))
                step(a ^ lsr(a, 16))
            }
        }
    }
}
