//
//  Landscape.swift
//  Tile data half of old_scape/.../SceneBuilder.java: map index lookup,
//  readTiles, procedural heights (perlin), stitchHeightmap.
//
//  A scene is 104×104 tiles × 4 levels, positioned so the player's zone sits
//  in the middle (Game.java: sceneBaseTileX = (sceneCenterZoneX - 6) * 8).
//  Heightmap is 105×105 per level (corners). Heights are client units, y down.
//

nonisolated struct MapIndex {
    struct Entry { let region: Int; let landFile: Int; let locFile: Int; let prefetch: Bool }
    let entries: [Entry]

    /// versionlist "map_index": per region u16 id ((x << 8) | z), u16 land file, u16 loc file, u8 prefetch.
    init(cache: Cache) throws {
        guard let data = try cache.archive(.versionlist).read("map_index") else { throw ConfigError.missing("map_index") }
        let b = Buffer(data)
        entries = (0..<(data.count / 7)).map { _ in
            Entry(region: b.readU16(), landFile: b.readU16(), locFile: b.readU16(), prefetch: b.readU8() == 1)
        }
    }

    /// OnDemand.getMapFile(type, x, z): type 0 = land, 1 = locs. -1 when absent.
    func file(_ type: Int, regionX: Int, regionZ: Int) -> Int {
        let id = (regionX << 8) + regionZ
        guard let e = entries.first(where: { $0.region == id }) else { return -1 }
        return type == 0 ? e.landFile : e.locFile
    }
}

nonisolated final class Landscape {
    static let size = 104
    static let levels = 4

    let baseTileX: Int, baseTileZ: Int
    /// [level][x][z] flattened; heights are (size+1)².
    private(set) var heights: [Int]
    private(set) var flags: [UInt8]
    private(set) var underlay: [UInt8]
    private(set) var overlay: [UInt8]
    private(set) var overlayShape: [UInt8]
    private(set) var overlayRotation: [UInt8]
    /// One collision map per level (Game.levelCollisionMap).
    let collision: [CollisionMap] = (0..<4).map { _ in CollisionMap() }

    /// What occupies each scene slot (Scene wall / wall decoration / loc / ground decoration),
    /// keyed by (level, classID, x, z). classID: 0 wall, 1 wall decoration, 2 loc, 3 ground decoration.
    struct PlacedLocInfo: Equatable { var id: Int; var kind: Int; var rotation: Int }
    var locRegistry: [Int: PlacedLocInfo] = [:]
    static func slot(level: Int, classID: Int, x: Int, z: Int) -> Int { ((level * 4 + classID) * size + x) * size + z }
    /// Game.LOC_KIND_TO_CLASS_ID
    static func classID(kind: Int) -> Int { kind <= 3 ? 0 : kind <= 8 ? 1 : kind <= 21 ? 2 : 3 }

    init(baseTileX: Int, baseTileZ: Int) {
        self.baseTileX = baseTileX
        self.baseTileZ = baseTileZ
        let tiles = Self.levels * Self.size * Self.size
        heights = .init(repeating: 0, count: Self.levels * (Self.size + 1) * (Self.size + 1))
        flags = .init(repeating: 0, count: tiles)
        underlay = flags; overlay = flags; overlayShape = flags; overlayRotation = flags
    }

    @inline(__always) static func t(_ l: Int, _ x: Int, _ z: Int) -> Int { (l * size + x) * size + z }
    @inline(__always) static func h(_ l: Int, _ x: Int, _ z: Int) -> Int { (l * (size + 1) + x) * (size + 1) + z }

    func height(_ l: Int, _ x: Int, _ z: Int) -> Int { heights[Self.h(l, x, z)] }
    func flag(_ l: Int, _ x: Int, _ z: Int) -> Int { Int(flags[Self.t(l, x, z)]) }
    func underlayID(_ l: Int, _ x: Int, _ z: Int) -> Int { Int(underlay[Self.t(l, x, z)]) }
    func overlayID(_ l: Int, _ x: Int, _ z: Int) -> Int { Int(overlay[Self.t(l, x, z)]) }
    func shape(_ l: Int, _ x: Int, _ z: Int) -> Int { Int(overlayShape[Self.t(l, x, z)]) }
    func rotation(_ l: Int, _ x: Int, _ z: Int) -> Int { Int(overlayRotation[Self.t(l, x, z)]) }

    /// Game.getHeightmapY: bilinear ground height under a scene-unit position (bridges use the level above).
    func heightAt(level: Int, sceneX: Int, sceneZ: Int) -> Int {
        let tx = sceneX >> 7, tz = sceneZ >> 7
        guard tx >= 0, tz >= 0, tx <= 103, tz <= 103 else { return 0 }
        var l = level
        if l < 3 && flag(1, tx, tz) & 2 == 2 { l += 1 }
        let lx = sceneX & 0x7F, lz = sceneZ & 0x7F
        let y00 = (height(l, tx, tz) * (128 - lx) + height(l, tx + 1, tz) * lx) >> 7
        let y11 = (height(l, tx, tz + 1) * (128 - lx) + height(l, tx + 1, tz + 1) * lx) >> 7
        return (y00 * (128 - lz) + y11 * lz) >> 7
    }

    // MARK: Loading (Game.buildSceneStandard)

    /// Loads every region overlapping the 104×104 scene: land data, then stitch heights where land is missing.
    /// Returns the loc files to read afterwards: (data, originX, originZ).
    @discardableResult
    func load(cache: Cache, index: MapIndex) -> [(data: [UInt8], originX: Int, originZ: Int)] {
        var locData = [(data: [UInt8], originX: Int, originZ: Int)]()
        var missing = [(Int, Int)]()
        let firstRX = baseTileX >> 6, lastRX = (baseTileX + Self.size - 1) >> 6
        let firstRZ = baseTileZ >> 6, lastRZ = (baseTileZ + Self.size - 1) >> 6
        for rx in firstRX...lastRX {
            for rz in firstRZ...lastRZ {
                let originX = rx * 64 - baseTileX, originZ = rz * 64 - baseTileZ
                let land = index.file(0, regionX: rx, regionZ: rz)
                if land >= 0, let data = try? cache.file(.maps, land) {
                    readTiles(data, offsetX: originX, offsetZ: originZ)
                } else {
                    missing.append((originX, originZ))
                }
                let locs = index.file(1, regionX: rx, regionZ: rz)
                if locs >= 0, let data = try? cache.file(.maps, locs) { locData.append((data, originX, originZ)) }
            }
        }
        for (ox, oz) in missing { stitchHeightmap(tileX: ox, tileZ: oz, sizeX: 64, sizeZ: 64) }
        applyBlockFlags()
        return locData
    }

    // MARK: SceneBuilder.readTiles

    func readTiles(_ data: [UInt8], offsetX: Int, offsetZ: Int) {
        // Tiles covered by map data stop being "uninitialized" (closed) for pathing.
        for level in 0..<Self.levels {
            for x in 0..<64 {
                for z in 0..<64 {
                    let tx = offsetX + x, tz = offsetZ + z
                    if tx > 0 && tx < 103 && tz > 0 && tz < 103 { collision[level].markLoaded(tx, tz) }
                }
            }
        }
        let b = Buffer(data)
        for level in 0..<Self.levels {
            for x in 0..<64 {
                for z in 0..<64 { readTile(b, level: level, x: x + offsetX, z: z + offsetZ, mapRotation: 0) }
            }
        }
    }

    private func readTile(_ b: Buffer, level: Int, x: Int, z: Int, mapRotation: Int) {
        guard x >= 0, x < Self.size, z >= 0, z < Self.size else {
            // Outside the scene: consume the tile's opcodes.
            while true {
                let type = b.readU8()
                if type == 0 { return }
                if type == 1 { _ = b.readU8(); return }
                if type <= 49 { _ = b.readU8() }
            }
        }
        let ti = Self.t(level, x, z)
        flags[ti] = 0
        while true {
            let type = b.readU8()
            if type == 0 {
                heights[Self.h(level, x, z)] = level == 0
                    ? -Self.perlin(932_731 + x + baseTileX, 556_238 + z + baseTileZ) * 8
                    : heights[Self.h(level - 1, x, z)] - 240
                return
            }
            if type == 1 {
                var height = b.readU8()
                if height == 1 { height = 0 }
                heights[Self.h(level, x, z)] = level == 0 ? -height * 8 : heights[Self.h(level - 1, x, z)] - height * 8
                return
            }
            if type <= 49 {
                overlay[ti] = UInt8(truncatingIfNeeded: b.read8())
                overlayShape[ti] = UInt8((type - 2) / 4)
                overlayRotation[ti] = UInt8((type - 2 + mapRotation) & 3)
            } else if type <= 81 {
                flags[ti] = UInt8(type - 49)
            } else {
                underlay[ti] = UInt8(type - 81)
            }
        }
    }

    /// SceneBuilder.applyBlockFlags: tile flag 1 = solid; on bridges (level-1 flag 2) it applies one level down.
    func applyBlockFlags() {
        for level in 0..<Self.levels {
            for x in 0..<Self.size {
                for z in 0..<Self.size where flag(level, x, z) & 1 == 1 {
                    var trueLevel = level
                    if flag(1, x, z) & 2 == 2 { trueLevel -= 1 }
                    if trueLevel >= 0 { collision[trueLevel].addSolid(x, z) }
                }
            }
        }
    }

    // MARK: SceneBuilder.stitchHeightmap

    func stitchHeightmap(tileX: Int, tileZ: Int, sizeX: Int, sizeZ: Int) {
        for z in tileZ...(tileZ + sizeZ) {
            for x in tileX...(tileX + sizeX) {
                guard x >= 0, x < Self.size, z >= 0, z < Self.size else { continue }
                if x == tileX && x > 0 { heights[Self.h(0, x, z)] = heights[Self.h(0, x - 1, z)] }
                if x == tileX + sizeX && x < Self.size - 1 { heights[Self.h(0, x, z)] = heights[Self.h(0, x + 1, z)] }
                if z == tileZ && z > 0 { heights[Self.h(0, x, z)] = heights[Self.h(0, x, z - 1)] }
                if z == tileZ + sizeZ && z < Self.size - 1 { heights[Self.h(0, x, z)] = heights[Self.h(0, x, z + 1)] }
            }
        }
    }

    // MARK: Procedural height (SceneBuilder.perlin & friends), exact 32-bit integer math

    static func noise(_ x: Int, _ y: Int) -> Int {
        var n = Int32(truncatingIfNeeded: x &+ y &* 57)
        n = (n << 13) ^ n
        let v = n &* (n &* n &* 15731 &+ 789_221) &+ 1_376_312_589
        return Int((v & 0x7FFF_FFFF) >> 19) & 0xFF
    }

    static func smoothNoise(_ x: Int, _ y: Int) -> Int {
        let corners = noise(x - 1, y - 1) + noise(x + 1, y - 1) + noise(x - 1, y + 1) + noise(x + 1, y + 1)
        let sides = noise(x - 1, y) + noise(x + 1, y) + noise(x, y - 1) + noise(x, y + 1)
        return corners / 16 + sides / 8 + noise(x, y) / 4
    }

    static func interpolate(_ a: Int, _ b: Int, _ x: Int, _ scale: Int) -> Int {
        let f = (65536 - Trig.cos[x * 1024 / scale]) >> 1
        return (a * (65536 - f)) >> 16 + (b * f) >> 16
    }

    static func perlin(_ x: Int, _ z: Int, _ scale: Int) -> Int {
        let ix = x / scale, iz = z / scale
        let fx = x & (scale - 1), fz = z & (scale - 1)
        let i1 = interpolate(smoothNoise(ix, iz), smoothNoise(ix + 1, iz), fx, scale)
        let i2 = interpolate(smoothNoise(ix, iz + 1), smoothNoise(ix + 1, iz + 1), fx, scale)
        return interpolate(i1, i2, fz, scale)
    }

    static func perlin(_ x: Int, _ z: Int) -> Int {
        var v = (perlin(x + 45365, z + 91923, 4) - 128) + ((perlin(x + 10294, z + 37821, 2) - 128) >> 1) + ((perlin(x, z, 1) - 128) >> 2)
        v = Int(Double(v) * 0.3) + 35
        return min(max(v, 10), 60)
    }
}
