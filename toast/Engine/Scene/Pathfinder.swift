//
//  Pathfinder.swift
//  Port of Game.tryMove: breadth-first search over one level's CollisionMap
//  (104×104), the "nearest reachable tile" fallback, turning-point path
//  reconstruction, and the walk packet.
//
//  Direction bits stored per visited tile (as the Java): 1 = came from south (z-1),
//  2 = from west (x-1), 4 = from north, 8 = from east; diagonals combine them.
//

nonisolated struct WalkPath {
    /// Turning points, destination first (Java's bfsStepX/Z[0...]), source last.
    let steps: [(x: Int, z: Int)]
    /// True when the target itself was unreachable and the nearest tile was used.
    let nearest: Bool
    var destination: (x: Int, z: Int) { steps[0] }
}

/// What the click targets (Game.tryMove's locType/locWidth/locLength/locAngle/locInteractionFlags).
nonisolated struct WalkTarget {
    var locType = 0          // 0 = plain tile; else LocType kind + 1
    var locWidth = 0, locLength = 0
    var locAngle = 0
    var interactionFlags = 0
    static let tile = WalkTarget()
}

nonisolated enum Pathfinder {
    static let size = 104

    static func find(map: CollisionMap, srcX: Int, srcZ: Int, dstX: Int, dstZ: Int,
                     target: WalkTarget = .tile, tryNearest: Bool = true) -> WalkPath? {
        let n = size
        var direction = [Int](repeating: 0, count: n * n)
        var cost = [Int](repeating: 99_999_999, count: n * n)
        let bufferSize = 4000
        var qx = [Int](repeating: 0, count: bufferSize), qz = qx
        @inline(__always) func i(_ x: Int, _ z: Int) -> Int { x * n + z }
        @inline(__always) func f(_ x: Int, _ z: Int) -> Int { map.flag(x, z) }

        direction[i(srcX, srcZ)] = 99
        cost[i(srcX, srcZ)] = 0
        var head = 0, tail = 0
        qx[tail] = srcX; qz[tail] = srcZ; tail += 1
        var x = srcX, z = srcZ
        var arrived = false

        func push(_ nx: Int, _ nz: Int, _ dir: Int, _ c: Int) {
            qx[tail] = nx; qz[tail] = nz; tail = (tail + 1) % bufferSize
            direction[i(nx, nz)] = dir; cost[i(nx, nz)] = c
        }

        while head != tail {
            x = qx[head]; z = qz[head]
            head = (head + 1) % bufferSize
            if x == dstX && z == dstZ { arrived = true; break }
            if target.locType != 0 {
                if (target.locType < 5 || target.locType == 10),
                   map.reachedDestination(sx: x, sz: z, dx: dstX, dz: dstZ, rotation: target.locAngle, type: target.locType - 1) { arrived = true; break }
                if target.locType < 10,
                   map.reachedWall(sx: x, sz: z, dx: dstX, dz: dstZ, type: target.locType - 1, rotation: target.locAngle) { arrived = true; break }
            }
            if target.locWidth != 0, target.locLength != 0,
               map.reachedLoc(srcX: x, srcZ: z, dstX: dstX, dstZ: dstZ, sizeX: target.locWidth, sizeZ: target.locLength, interactionSides: target.interactionFlags) {
                arrived = true; break
            }

            let c = cost[i(x, z)] + 1
            if x > 0, direction[i(x - 1, z)] == 0, f(x - 1, z) & 0x128_0108 == 0 { push(x - 1, z, 2, c) }
            if x < n - 1, direction[i(x + 1, z)] == 0, f(x + 1, z) & 0x128_0180 == 0 { push(x + 1, z, 8, c) }
            if z > 0, direction[i(x, z - 1)] == 0, f(x, z - 1) & 0x128_0102 == 0 { push(x, z - 1, 1, c) }
            if z < n - 1, direction[i(x, z + 1)] == 0, f(x, z + 1) & 0x128_0120 == 0 { push(x, z + 1, 4, c) }
            if x > 0, z > 0, direction[i(x - 1, z - 1)] == 0, f(x - 1, z - 1) & 0x128_010E == 0,
               f(x - 1, z) & 0x128_0108 == 0, f(x, z - 1) & 0x128_0102 == 0 { push(x - 1, z - 1, 3, c) }
            if x < n - 1, z > 0, direction[i(x + 1, z - 1)] == 0, f(x + 1, z - 1) & 0x128_0183 == 0,
               f(x + 1, z) & 0x128_0180 == 0, f(x, z - 1) & 0x128_0102 == 0 { push(x + 1, z - 1, 9, c) }
            if x > 0, z < n - 1, direction[i(x - 1, z + 1)] == 0, f(x - 1, z + 1) & 0x128_0138 == 0,
               f(x - 1, z) & 0x128_0108 == 0, f(x, z + 1) & 0x128_0120 == 0 { push(x - 1, z + 1, 6, c) }
            if x < n - 1, z < n - 1, direction[i(x + 1, z + 1)] == 0, f(x + 1, z + 1) & 0x128_01E0 == 0,
               f(x + 1, z) & 0x128_0180 == 0, f(x, z + 1) & 0x128_0120 == 0 { push(x + 1, z + 1, 12, c) }
        }

        var nearest = false
        if !arrived {
            guard tryNearest else { return nil }
            var best = 100
            for px in (dstX - 1)...(dstX + 1) {
                for pz in (dstZ - 1)...(dstZ + 1) where px >= 0 && pz >= 0 && px < n && pz < n && cost[i(px, pz)] < best {
                    best = cost[i(px, pz)]; x = px; z = pz; nearest = true; arrived = true
                }
            }
            guard arrived else { return nil }
        }

        // Walk back to the source, keeping only the tiles where the direction changes.
        var steps = [(x: Int, z: Int)]()
        steps.append((x, z))
        var dir = direction[i(x, z)]
        var next = dir
        while x != srcX || z != srcZ {
            if next != dir { dir = next; steps.append((x, z)) }
            if next & 2 != 0 { x += 1 } else if next & 8 != 0 { x -= 1 }
            if next & 1 != 0 { z += 1 } else if next & 4 != 0 { z -= 1 }
            next = direction[i(x, z)]
        }
        steps.append((x, z))   // the Java leaves the source at the end of the buffer via `length`
        return WalkPath(steps: steps, nearest: nearest)
    }

    enum WalkKind: Int { case ground = 0, minimap = 1, interaction = 2 }

    /// Writes the walk packet exactly as Game.tryMove: steps are sent source-first,
    /// at most 25 waypoints, deltas relative to the first one.
    /// `minimapExtra` must hold the 14 trailing bytes for minimap clicks (written by the caller).
    static func writeWalk(_ path: WalkPath, kind: WalkKind, out: Buffer, sceneBaseX: Int, sceneBaseZ: Int, running: Bool) {
        // Java: steps[0..length-1] are dst→(last turn); the source tile itself is excluded.
        let turns = Array(path.steps.dropLast())
        guard !turns.isEmpty else { return }
        let count = min(turns.count, 25)
        var idx = turns.count - 1
        let start = turns[idx]
        switch kind {
        case .ground: out.writeOp(164); out.write8(count + count + 3)
        case .minimap: out.writeOp(248); out.write8(count + count + 3 + 14)
        case .interaction: out.writeOp(98); out.write8(count + count + 3)
        }
        out.write16LEA(start.x + sceneBaseX)
        for _ in 1..<max(count, 1) {
            idx -= 1
            out.write8(turns[idx].x - start.x)
            out.write8(turns[idx].z - start.z)
        }
        out.write16LE(start.z + sceneBaseZ)
        out.write8C(running ? 1 : 0)
    }
}
