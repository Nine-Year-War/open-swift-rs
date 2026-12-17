//
//  SceneObjects.swift
//  Port of SceneBuilder.readLocs + addLoc (all loc kinds) and the matching
//  Scene placement/draw offsets, producing posed models in scene space.
//
//  Kinds (LocType shapes):
//    0 straight wall, 1 diagonal-corner wall, 2 L-shaped wall (two models),
//    3 square-corner wall, 4–8 wall decorations, 9 diagonal wall,
//    10/11 centrepiece (11 = yawed 45°), 12–21 roofs, 22 ground decoration.
//
//  Positions follow Scene.java: walls/decor/ground decor at the tile centre
//  (x*128+64), centrepieces at x*128 + 64*width. Wall-decoration draw offsets
//  (inset/outset diagonals, forward offset by the wall's decorOffset) and draw
//  yaws are baked into each copy with the same integer rotation as Model.draw.
//
//  Collision, shademap and occluders are not built here; collision is ported
//  with the game loop, and RealityKit shadows replace the shademap.
//

nonisolated struct PlacedLoc {
    let locID: Int, kind: Int, rotation: Int, level: Int, tileX: Int, tileZ: Int
    /// Posed copy in scene space (client units, y down).
    let model: Model
}

nonisolated enum SceneObjects {
    static let forwardX = [1, 0, -1, 0], forwardZ = [0, -1, 0, 1]
    static let insetX = [53, -53, -53, 53], insetZ = [-53, -53, 53, 53]
    static let outsetX = [-45, 45, 45, -45], outsetZ = [45, 45, -45, -45]

    /// Reads every loc file of the scene in the same order as Game.buildSceneStandard.
    static func place(_ land: Landscape, locFiles: [(data: [UInt8], originX: Int, originZ: Int)], models: LocModels) -> [PlacedLoc] {
        var out = [PlacedLoc]()
        // Wall loc per tile (Scene.getWallBitset), needed by kind-5 decorations.
        var wallAt = [Int: Int]()
        for file in locFiles {
            let b = Buffer(file.data)
            var locID = -1
            while true {
                let deltaID = b.readUSmart()
                if deltaID == 0 { break }
                locID += deltaID
                var packed = 0
                while true {
                    let deltaPos = b.readUSmart()
                    if deltaPos == 0 { break }
                    packed += deltaPos - 1
                    let z = (packed & 0x3F) + file.originZ
                    let x = ((packed >> 6) & 0x3F) + file.originX
                    let level = packed >> 12
                    let info = b.readU8()
                    let kind = info >> 2, rotation = info & 3
                    guard x > 0, z > 0, x < Landscape.size - 1, z < Landscape.size - 1 else { continue }
                    add(&out, &wallAt, land: land, models: models, locID: locID, kind: kind, rotation: rotation, level: level, x: x, z: z)
                }
            }
        }
        return out
    }

    private static func add(_ out: inout [PlacedLoc], _ wallAt: inout [Int: Int], land: Landscape, models: LocModels,
                            locID: Int, kind: Int, rotation: Int, level: Int, x: Int, z: Int) {
        guard locID < models.locs.count else { return }
        let type = models.locs[locID]
        var sw = land.height(level, x, z), se = land.height(level, x + 1, z)
        var ne = land.height(level, x + 1, z + 1), nw = land.height(level, x, z + 1)
        let avg = (sw + se + ne + nw) >> 2
        let cx = x * 128 + 64, cz = z * 128 + 64

        func emit(_ m: Model?, atX px: Int, z pz: Int, yaw: Int = 0, kindOverride: Int? = nil) {
            guard let m else { return }
            let c = m.posable()
            c.vertexNormal = m.vertexNormal
            if yaw & 0x7FF != 0 { c.rotateYaw(yaw); rotateNormals(c, yaw) }
            c.translate(px, avg, pz)
            out.append(PlacedLoc(locID: locID, kind: kindOverride ?? kind, rotation: rotation, level: level, tileX: x, tileZ: z, model: c))
        }
        let heights = (sw: sw, se: se, ne: ne, nw: nw)

        switch kind {
        case 22:
            emit(models.model(locID, kind: 22, rotation: rotation, heights: heights), atX: cx, z: cz)
        case 10, 11:
            let (w, l) = rotation == 1 || rotation == 3 ? (type.sizeZ, type.sizeX) : (type.sizeX, type.sizeZ)
            emit(models.model(locID, kind: 10, rotation: rotation, heights: heights),
                 atX: x * 128 + 64 * w, z: z * 128 + 64 * l, yaw: kind == 11 ? 256 : 0)
        case 12...:
            emit(models.model(locID, kind: kind, rotation: rotation, heights: heights), atX: cx, z: cz)
        case 0, 1, 3:
            emit(models.model(locID, kind: kind, rotation: rotation, heights: heights), atX: cx, z: cz)
            wallAt[(level * Landscape.size + x) * Landscape.size + z] = locID
        case 2:
            let next = (rotation + 1) & 3
            emit(models.model(locID, kind: 2, rotation: 4 + rotation, heights: heights), atX: cx, z: cz)
            emit(models.model(locID, kind: 2, rotation: next, heights: heights), atX: cx, z: cz)
            wallAt[(level * Landscape.size + x) * Landscape.size + z] = locID
        case 9:
            emit(models.model(locID, kind: 9, rotation: rotation, heights: heights), atX: cx, z: cz)
        case 4...8:
            if type.adjustToTerrain {
                // SceneBuilder.addLoc: rotate the corner heights to the decoration's frame.
                switch rotation {
                case 1: (sw, se, ne, nw) = (nw, sw, se, ne)
                case 2: (sw, se, ne, nw) = (ne, nw, sw, se)
                case 3: (sw, se, ne, nw) = (se, ne, nw, sw)
                default: break
                }
            }
            let m = models.model(locID, kind: 4, rotation: 0, heights: (sw, se, ne, nw))
            switch kind {
            case 4:
                emit(m, atX: cx, z: cz, yaw: rotation * 512)
            case 5:
                var offset = 16
                if let wall = wallAt[(level * Landscape.size + x) * Landscape.size + z], wall < models.locs.count {
                    offset = models.locs[wall].decorOffset
                }
                emit(m, atX: cx + forwardX[rotation] * offset, z: cz + forwardZ[rotation] * offset, yaw: rotation * 512)
            default:
                // 6 = inset diagonal (0x100), 7 = outset diagonal (0x200), 8 = both (0x300).
                if kind == 6 || kind == 8 {
                    emit(m, atX: cx + insetX[rotation], z: cz + insetZ[rotation], yaw: rotation * 512 + 256)
                }
                if kind == 7 || kind == 8 {
                    emit(m, atX: cx + outsetX[rotation], z: cz + outsetZ[rotation], yaw: (rotation * 512 + 1280) & 0x7FF)
                }
            }
        default:
            break
        }
    }

    /// Collision half of SceneBuilder.readLocs/addLoc. Independent of rendering, so pathfinding
    /// works even when objects are not drawn.
    static func applyCollision(_ land: Landscape, locFiles: [(data: [UInt8], originX: Int, originZ: Int)], locs: [LocType]) {
        for file in locFiles {
            let b = Buffer(file.data)
            var locID = -1
            while true {
                let deltaID = b.readUSmart()
                if deltaID == 0 { break }
                locID += deltaID
                var packed = 0
                while true {
                    let deltaPos = b.readUSmart()
                    if deltaPos == 0 { break }
                    packed += deltaPos - 1
                    let z = (packed & 0x3F) + file.originZ, x = ((packed >> 6) & 0x3F) + file.originX
                    let level = packed >> 12
                    let info = b.readU8()
                    let kind = info >> 2, rotation = info & 3
                    guard x > 0, z > 0, x < Landscape.size - 1, z < Landscape.size - 1, locID < locs.count else { continue }
                    land.locRegistry[Landscape.slot(level: level, classID: Landscape.classID(kind: kind), x: x, z: z)] =
                        .init(id: locID, kind: kind, rotation: rotation)
                    var collisionLevel = level
                    if land.flag(1, x, z) & 2 == 2 { collisionLevel -= 1 }      // bridge
                    guard collisionLevel >= 0 else { continue }
                    addCollision(land.collision[collisionLevel], type: locs[locID], kind: kind, rotation: rotation, x: x, z: z)
                }
            }
        }
    }

    /// Collision for one loc, per SceneBuilder.addLoc's rules by kind.
    static func addCollision(_ map: CollisionMap, type: LocType, kind: Int, rotation: Int, x: Int, z: Int) {
        guard type.solid else { return }
        switch kind {
        case 22: if type.interactable { map.addSolid(x, z) }
        case 0...3: map.addWall(x: x, z: z, type: kind, rotation: rotation, projectiles: type.blocksProjectiles)
        case 9...21: map.addLoc(blocksProjectiles: type.blocksProjectiles, sizeX: type.sizeX, sizeZ: type.sizeZ, x: x, z: z, rotation: rotation)
        default: break    // wall decorations (4–8) don't block
        }
    }

    /// Collision removal from Game.addLoc (when a loc is replaced or deleted at runtime).
    static func removeCollision(_ map: CollisionMap, type: LocType, kind: Int, rotation: Int, x: Int, z: Int) {
        guard type.solid else { return }
        switch Landscape.classID(kind: kind) {
        case 0: map.removeWall(x: x, z: z, type: kind, rotation: rotation, projectiles: type.blocksProjectiles)
        case 2:
            if x + type.sizeX > 103 || z + type.sizeX > 103 || x + type.sizeZ > 103 || z + type.sizeZ > 103 { return }
            map.removeLoc(blocksProjectiles: type.blocksProjectiles, sizeX: type.sizeX, sizeZ: type.sizeZ, x: x, z: z, rotation: rotation)
        case 3: if type.interactable { map.removeSolid(x, z) }
        default: break
        }
    }

    /// Rotates summed vertex normals by the same yaw (float; normals are directions).
    private static func rotateNormals(_ m: Model, _ yaw: Int) {
        guard var normals = m.vertexNormal else { return }
        let s = Double(Trig.sin[yaw & 0x7FF]) / 65536, c = Double(Trig.cos[yaw & 0x7FF]) / 65536
        for i in normals.indices {
            let x = Double(normals[i].x), z = Double(normals[i].z)
            normals[i].x = Int((z * s + x * c).rounded())
            normals[i].z = Int((z * c - x * s).rounded())
        }
        m.vertexNormal = normals
    }
}
