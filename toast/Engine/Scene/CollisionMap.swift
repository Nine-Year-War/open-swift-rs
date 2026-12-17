//
//  CollisionMap.swift
//  Port of old_scape/.../CollisionMap.java (104×104 tile flags per level).
//
//  Wall rules are table-driven: for each (wall type, rotation) the Java sets one
//  flag on the wall's own tile and the mirrored flag on each neighbour. The
//  projectile flags are the entity flags shifted left by 9 (0x1→0x200 … 0x80→0x10000),
//  exactly matching the Java constants, so one table covers both.
//

nonisolated final class CollisionMap {
    static let blockNW = 0x1, blockN = 0x2, blockNE = 0x4, blockE = 0x8
    static let blockSE = 0x10, blockS = 0x20, blockSW = 0x40, blockW = 0x80
    static let blockEntity = 0x100
    static let blockProjectile = 0x20000
    static let uninitialized = 0x100_0000
    static let closed = 0xFF_FFFF

    let sizeX: Int, sizeZ: Int
    private(set) var flags: [Int]

    init(sizeX: Int = 104, sizeZ: Int = 104) {
        self.sizeX = sizeX; self.sizeZ = sizeZ
        flags = .init(repeating: 0, count: sizeX * sizeZ)
        reset()
    }

    @inline(__always) func flag(_ x: Int, _ z: Int) -> Int { flags[x * sizeZ + z] }

    func reset() {
        for x in 0..<sizeX {
            for z in 0..<sizeZ {
                flags[x * sizeZ + z] = (x == 0 || z == 0 || x == sizeX - 1 || z == sizeZ - 1) ? Self.closed : Self.uninitialized
            }
        }
    }

    // (dx, dz, flag) entries per [type 0 | 1&3 | 2][rotation].
    private typealias Entry = (dx: Int, dz: Int, flag: Int)
    private static let wallTable: [[[Entry]]] = [
        // type 0: straight
        [[(0, 0, blockW), (-1, 0, blockE)],
         [(0, 0, blockN), (0, 1, blockS)],
         [(0, 0, blockE), (1, 0, blockW)],
         [(0, 0, blockS), (0, -1, blockN)]],
        // types 1 and 3: diagonal / square corner
        [[(0, 0, blockNW), (-1, 1, blockSE)],
         [(0, 0, blockNE), (1, 1, blockSW)],
         [(0, 0, blockSE), (1, -1, blockNW)],
         [(0, 0, blockSW), (-1, -1, blockNE)]],
        // type 2: L-shaped
        [[(0, 0, blockW | blockN), (-1, 0, blockE), (0, 1, blockS)],
         [(0, 0, blockE | blockN), (0, 1, blockS), (1, 0, blockW)],
         [(0, 0, blockE | blockS), (1, 0, blockW), (0, -1, blockN)],
         [(0, 0, blockW | blockS), (0, -1, blockN), (-1, 0, blockE)]],
    ]

    private static func wallEntries(type: Int, rotation: Int) -> [Entry] {
        let t: Int
        switch type {
        case 0: t = 0
        case 1, 3: t = 1
        case 2: t = 2
        default: return []
        }
        return wallTable[t][rotation & 3]
    }

    func addWall(x: Int, z: Int, type: Int, rotation: Int, projectiles: Bool) {
        for e in Self.wallEntries(type: type, rotation: rotation) {
            add(x + e.dx, z + e.dz, e.flag)
            if projectiles { add(x + e.dx, z + e.dz, e.flag << 9) }
        }
    }

    func removeWall(x: Int, z: Int, type: Int, rotation: Int, projectiles: Bool) {
        for e in Self.wallEntries(type: type, rotation: rotation) {
            remove(x + e.dx, z + e.dz, e.flag)
            if projectiles { remove(x + e.dx, z + e.dz, e.flag << 9) }
        }
    }

    /// Footprint of a centrepiece/roof (CollisionMap.add(boolean, sizeX, sizeZ, x, z, rotation)).
    func addLoc(blocksProjectiles: Bool, sizeX sx: Int, sizeZ sz: Int, x: Int, z: Int, rotation: Int) {
        footprint(blocksProjectiles: blocksProjectiles, sizeX: sx, sizeZ: sz, x: x, z: z, rotation: rotation) { add($0, $1, $2) }
    }

    func removeLoc(blocksProjectiles: Bool, sizeX sx: Int, sizeZ sz: Int, x: Int, z: Int, rotation: Int) {
        footprint(blocksProjectiles: blocksProjectiles, sizeX: sx, sizeZ: sz, x: x, z: z, rotation: rotation) { remove($0, $1, $2) }
    }

    private func footprint(blocksProjectiles: Bool, sizeX sx: Int, sizeZ sz: Int, x: Int, z: Int, rotation: Int, _ apply: (Int, Int, Int) -> Void) {
        let f = Self.blockEntity + (blocksProjectiles ? Self.blockProjectile : 0)
        let (w, l) = rotation == 1 || rotation == 3 ? (sz, sx) : (sx, sz)
        for tx in x..<(x + w) where tx >= 0 && tx < sizeX {
            for tz in z..<(z + l) where tz >= 0 && tz < sizeZ { apply(tx, tz, f) }
        }
    }

    /// Java: flags |= FLAG_UNINITIALIZED (0x1000000) — blocks the tile for pathing.
    func addSolid(_ x: Int, _ z: Int) { flags[x * sizeZ + z] |= Self.uninitialized }
    /// Java: flags &= 0xDFFFFF.
    func removeSolid(_ x: Int, _ z: Int) { flags[x * sizeZ + z] &= 0xDF_FFFF }
    /// Clears the "not yet loaded" bit for tiles covered by map data (SceneBuilder.readTiles).
    func markLoaded(_ x: Int, _ z: Int) { flags[x * sizeZ + z] &= ~Self.uninitialized }

    func add(_ x: Int, _ z: Int, _ f: Int) {
        guard x >= 0, z >= 0, x < sizeX, z < sizeZ else { return }
        flags[x * sizeZ + z] |= f
    }
    func remove(_ x: Int, _ z: Int, _ f: Int) {
        guard x >= 0, z >= 0, x < sizeX, z < sizeZ else { return }
        flags[x * sizeZ + z] &= 0xFF_FFFF - f
    }

    // MARK: Reach tests (used by the pathfinder when interacting with locs)

    /// CollisionMap.reachedDestination (wall types 0, 2 and 9).
    func reachedDestination(sx: Int, sz: Int, dx: Int, dz: Int, rotation: Int, type: Int) -> Bool {
        if sx == dx && sz == dz { return true }
        let f = flag(sx, sz)
        func free(_ mask: Int) -> Bool { f & mask == 0 }
        let w = 0x128_0108, e = 0x128_0180, s = 0x128_0102, n = 0x128_0120
        switch (type, rotation) {
        case (0, 0): return (sx == dx - 1 && sz == dz) || (sx == dx && sz == dz + 1 && free(n)) || (sx == dx && sz == dz - 1 && free(s))
        case (0, 1): return (sx == dx && sz == dz + 1) || (sx == dx - 1 && sz == dz && free(w)) || (sx == dx + 1 && sz == dz && free(e))
        case (0, 2): return (sx == dx + 1 && sz == dz) || (sx == dx && sz == dz + 1 && free(n)) || (sx == dx && sz == dz - 1 && free(s))
        case (0, 3): return (sx == dx && sz == dz - 1) || (sx == dx - 1 && sz == dz && free(w)) || (sx == dx + 1 && sz == dz && free(e))
        case (2, 0): return (sx == dx - 1 && sz == dz) || (sx == dx && sz == dz + 1) || (sx == dx + 1 && sz == dz && free(e)) || (sx == dx && sz == dz - 1 && free(s))
        case (2, 1): return (sx == dx - 1 && sz == dz && free(w)) || (sx == dx && sz == dz + 1) || (sx == dx + 1 && sz == dz) || (sx == dx && sz == dz - 1 && free(s))
        case (2, 2): return (sx == dx - 1 && sz == dz && free(w)) || (sx == dx && sz == dz + 1 && free(n)) || (sx == dx + 1 && sz == dz) || (sx == dx && sz == dz - 1)
        case (2, 3): return (sx == dx - 1 && sz == dz) || (sx == dx && sz == dz + 1 && free(n)) || (sx == dx + 1 && sz == dz && free(e)) || (sx == dx && sz == dz - 1)
        case (9, _):
            return (sx == dx && sz == dz + 1 && free(Self.blockS)) || (sx == dx && sz == dz - 1 && free(Self.blockN))
                || (sx == dx - 1 && sz == dz && free(Self.blockE)) || (sx == dx + 1 && sz == dz && free(Self.blockW))
        default: return false
        }
    }

    /// CollisionMap.reachedWall (wall decoration types 6, 7, 8).
    func reachedWall(sx: Int, sz: Int, dx: Int, dz: Int, type: Int, rotation: Int) -> Bool {
        if sx == dx && sz == dz { return true }
        let f = flag(sx, sz)
        func free(_ mask: Int) -> Bool { f & mask == 0 }
        if type == 6 || type == 7 {
            let r = type == 7 ? (rotation + 2) & 3 : rotation
            switch r {
            case 0: return (sx == dx + 1 && sz == dz && free(Self.blockW)) || (sx == dx && sz == dz - 1 && free(Self.blockN))
            case 1: return (sx == dx - 1 && sz == dz && free(Self.blockE)) || (sx == dx && sz == dz - 1 && free(Self.blockN))
            case 2: return (sx == dx - 1 && sz == dz && free(Self.blockE)) || (sx == dx && sz == dz + 1 && free(Self.blockS))
            default: return (sx == dx + 1 && sz == dz && free(Self.blockW)) || (sx == dx && sz == dz + 1 && free(Self.blockS))
            }
        }
        if type == 8 {
            return (sx == dx && sz == dz + 1 && free(Self.blockS)) || (sx == dx && sz == dz - 1 && free(Self.blockN))
                || (sx == dx - 1 && sz == dz && free(Self.blockE)) || (sx == dx + 1 && sz == dz && free(Self.blockW))
        }
        return false
    }

    /// CollisionMap.reachedLoc (centrepieces; interactionSides from LocType.interactionSideFlags).
    func reachedLoc(srcX: Int, srcZ: Int, dstX: Int, dstZ: Int, sizeX: Int, sizeZ: Int, interactionSides: Int) -> Bool {
        let maxX = dstX + sizeX - 1, maxZ = dstZ + sizeZ - 1
        if srcX >= dstX && srcX <= maxX && srcZ >= dstZ && srcZ <= maxZ { return true }
        let f = flag(srcX, srcZ)
        if srcX == dstX - 1 && srcZ >= dstZ && srcZ <= maxZ && f & Self.blockE == 0 && interactionSides & 8 == 0 { return true }
        if srcX == maxX + 1 && srcZ >= dstZ && srcZ <= maxZ && f & Self.blockW == 0 && interactionSides & 2 == 0 { return true }
        if srcZ == dstZ - 1 && srcX >= dstX && srcX <= maxX && f & Self.blockN == 0 && interactionSides & 4 == 0 { return true }
        return srcZ == maxZ + 1 && srcX >= dstX && srcX <= maxX && f & Self.blockS == 0 && interactionSides & 1 == 0
    }
}
