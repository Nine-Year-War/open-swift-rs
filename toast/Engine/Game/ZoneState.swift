//
//  ZoneState.swift
//  Zone packets from Game.java (ZONE_BASE, ZONE_CLEAR, ZONE_UPDATE and the 11
//  sub-packets) plus the per-cycle systems they feed:
//    - ground item stacks (OBJ_ADD / REVEAL / COUNT / DEL)
//    - temporary locs: appendLoc / storeLoc / updateTemporaryLocs / addLoc,
//      including collision removal/addition (LOC_ADD / LOC_DEL / LOC_PLAYER)
//    - animated locs (LOC_CHANGE)
//    - map spot animations (MAP_ANIM), projectiles (MAP_PROJECTILE), positional sounds (MAP_SOUND)
//
//  Coordinates are scene tiles (0...103) / scene units (128 per tile).
//

import Foundation

nonisolated final class ZoneState {

    var baseX = 0, baseZ = 0

    // MARK: Ground items

    struct ObjStack { var id: Int; var count: Int }
    /// key: (level * 104 + x) * 104 + z
    private(set) var objStacks: [Int: [ObjStack]] = [:]
    static func tileKey(_ level: Int, _ x: Int, _ z: Int) -> Int { (level * 104 + x) * 104 + z }

    // MARK: Temporary locs (SceneLocTemporary)

    final class TempLoc {
        let level: Int, classID: Int
        var x: Int, z: Int
        var id = -1, kind = 0, rotation = 0
        var delay = 0, duration = -1
        var previousID = -1, previousKind = 0, previousRotation = 0
        init(level: Int, classID: Int, x: Int, z: Int) { self.level = level; self.classID = classID; self.x = x; self.z = z }
    }
    private(set) var tempLocs: [TempLoc] = []
    /// LOC_CHANGE: (slot key) → animation sequence id played by the loc in that slot.
    private(set) var animatedLocs: [Int: Int] = [:]
    /// Fired when a loc in the scene is added/removed/replaced, so the renderer can rebuild that tile's chunk.
    var onLocChanged: ((_ level: Int, _ x: Int, _ z: Int) -> Void)?

    // MARK: Effects

    struct SpotAnim {
        let level: Int, x: Int, z: Int, y: Int, startCycle: Int, id: Int
        var seqFrame = 0, seqCycle = 0, seqComplete = false
    }
    private(set) var spotAnims: [SpotAnim] = []

    final class Projectile {
        let startCycle: Int, lastCycle: Int
        let srcX: Int, srcZ: Int, srcY: Int, offsetY: Int
        let peakPitch: Int, arc: Int, target: Int, spotAnim: Int, level: Int
        var velocityX = 0.0, velocityZ = 0.0, velocity = 0.0, velocityY = 0.0, accelerationY = 0.0
        var mobile = false
        var x = 0.0, z = 0.0, y = 0.0
        var seqFrame = 0, seqCycle = 0
        var yaw = 0, pitch = 0

        init(peakPitch: Int, offsetY: Int, startCycle: Int, lastCycle: Int, arc: Int, level: Int,
             srcY: Int, srcZ: Int, srcX: Int, target: Int, spotAnim: Int) {
            self.peakPitch = peakPitch; self.offsetY = offsetY; self.startCycle = startCycle; self.lastCycle = lastCycle
            self.arc = arc; self.level = level; self.srcY = srcY; self.srcZ = srcZ; self.srcX = srcX
            self.target = target; self.spotAnim = spotAnim
        }

        /// ProjectileEntity.updateVelocity
        func updateVelocity(cycle: Int, dstZ: Int, dstY: Int, dstX: Int) {
            if !mobile {
                let dx = Double(dstX - srcX), dz = Double(dstZ - srcZ)
                let d = (dx * dx + dz * dz).squareRoot()
                x = Double(srcX) + dx * Double(arc) / d
                z = Double(srcZ) + dz * Double(arc) / d
                y = Double(srcY)
            }
            let dt = Double(lastCycle + 1 - cycle)
            velocityX = (Double(dstX) - x) / dt
            velocityZ = (Double(dstZ) - z) / dt
            velocity = (velocityX * velocityX + velocityZ * velocityZ).squareRoot()
            if !mobile { velocityY = -velocity * tan(Double(peakPitch) * 0.02454369) }
            accelerationY = 2 * (Double(dstY) - y - velocityY * dt) / (dt * dt)
        }

        /// ProjectileEntity.update (motion part; animation stepped by ZoneState).
        func move(_ delta: Int) {
            mobile = true
            let d = Double(delta)
            x += velocityX * d
            z += velocityZ * d
            y += velocityY * d + 0.5 * accelerationY * d * d
            velocityY += accelerationY * d
            yaw = (Int(atan2(velocityX, velocityZ) * 325.949) + 1024) & 0x7FF
            pitch = Int(atan2(velocityY, velocity) * 325.949) & 0x7FF
        }
    }
    private(set) var projectiles: [Projectile] = []

    /// Positional sounds within range, appended to GameState's wave queue.
    var onSound: ((_ id: Int, _ loops: Int) -> Void)?

    // MARK: Dispatch

    /// Handles ZONE_* and the zone sub-packets. Returns false for other opcodes.
    func handle(_ op: ServerPacket, _ b: Buffer, size: Int, world: WorldState, land: Landscape?, loopCycle: Int) -> Bool {
        switch op {
        case .zoneBase:
            baseZ = b.readU8C(); baseX = b.readU8C()
        case .zoneClear:
            baseX = b.readU8C(); baseZ = b.readU8S()
            for x in baseX..<(baseX + 8) {
                for z in baseZ..<(baseZ + 8) { objStacks[Self.tileKey(world.currentLevel, x, z)] = nil }
            }
            for loc in tempLocs where loc.x >= baseX && loc.x < baseX + 8 && loc.z >= baseZ && loc.z < baseZ + 8 && loc.level == world.currentLevel {
                loc.duration = 0
            }
        case .zoneUpdate:
            baseZ = b.readU8(); baseX = b.readU8C()
            while b.position < size {
                guard let sub = ServerPacket(rawValue: b.readU8()) else { break }
                _ = handleSub(sub, b, world: world, land: land, loopCycle: loopCycle)
            }
        default:
            return handleSub(op, b, world: world, land: land, loopCycle: loopCycle)
        }
        return true
    }

    private func tile(_ pos: Int) -> (x: Int, z: Int) { (baseX + ((pos >> 4) & 7), baseZ + (pos & 7)) }
    private func inScene(_ x: Int, _ z: Int) -> Bool { x >= 0 && z >= 0 && x < 104 && z < 104 }

    private func handleSub(_ op: ServerPacket, _ b: Buffer, world: WorldState, land: Landscape?, loopCycle: Int) -> Bool {
        let level = world.currentLevel
        switch op {
        case .objAdd:
            let id = b.readU16LEA(), count = b.readU16()
            let (x, z) = tile(b.readU8())
            if inScene(x, z) { objStacks[Self.tileKey(level, x, z), default: []].append(ObjStack(id: id, count: count)) }
        case .objReveal:
            let id = b.readU16A()
            let (x, z) = tile(b.readU8S())
            let owner = b.readU16A(), count = b.readU16()
            if inScene(x, z) && owner != world.localPID { objStacks[Self.tileKey(level, x, z), default: []].append(ObjStack(id: id, count: count)) }
        case .objCount:
            let (x, z) = tile(b.readU8())
            let id = b.readU16(), old = b.readU16(), new = b.readU16()
            if inScene(x, z), var list = objStacks[Self.tileKey(level, x, z)],
               let i = list.firstIndex(where: { $0.id == id & 0x7FFF && $0.count == old }) {
                list[i].count = new
                objStacks[Self.tileKey(level, x, z)] = list
            }
        case .objDel:
            let (x, z) = tile(b.readU8A())
            let id = b.readU16()
            let key = Self.tileKey(level, x, z)
            if inScene(x, z), var list = objStacks[key], let i = list.firstIndex(where: { $0.id == id & 0x7FFF }) {
                list.remove(at: i)
                objStacks[key] = list.isEmpty ? nil : list
            }
        case .locAdd:
            let (x, z) = tile(b.readU8A())
            let id = b.readU16LE(), info = b.readU8S()
            let kind = info >> 2, rotation = info & 3
            if inScene(x, z) {
                appendLoc(duration: -1, id: id, rotation: rotation, classID: Landscape.classID(kind: kind), z: z, kind: kind, level: level, x: x, delay: 0, land: land)
            }
        case .locDel:
            let info = b.readU8C()
            let kind = info >> 2, rotation = info & 3
            let (x, z) = tile(b.readU8())
            if inScene(x, z) {
                appendLoc(duration: -1, id: -1, rotation: rotation, classID: Landscape.classID(kind: kind), z: z, kind: kind, level: level, x: x, delay: 0, land: land)
            }
        case .locChange:
            let (x, z) = tile(b.readU8S())
            let info = b.readU8S()
            let kind = info >> 2
            let seq = b.readU16A()
            guard x >= 0, z >= 0, x < 103, z < 103 else { return true }
            animatedLocs[Landscape.slot(level: level, classID: Landscape.classID(kind: kind), x: x, z: z)] = seq
            onLocChanged?(level, x, z)
        case .locPlayer:
            let (x, z) = tile(b.readU8S())
            let pid = b.readU16()
            var maxX = b.read8S()
            let delay = b.readU16LE()
            var maxZ = b.read8C()
            let duration = b.readU16()
            let info = b.readU8S()
            let kind = info >> 2, rotation = info & 3
            var minX = b.read8()
            let locID = b.readU16()
            var minZ = b.read8C()
            let player = pid == world.localPID ? world.localPlayer : (pid < world.players.count ? world.players[pid] : nil)
            guard let player, inScene(x, z), x < 103, z < 103, locID < world.config.locs.count else { return true }
            appendLoc(duration: duration + 1, id: -1, rotation: 0, classID: Landscape.classID(kind: kind), z: z, kind: 0, level: level, x: x, delay: delay + 1, land: land)
            let type = world.config.locs[locID]
            let (sx, sz) = rotation == 1 || rotation == 3 ? (type.sizeZ, type.sizeX) : (type.sizeX, type.sizeZ)
            if minX > maxX { swap(&minX, &maxX) }
            if minZ > maxZ { swap(&minZ, &maxZ) }
            let offX = x * 128 + sx * 64, offZ = z * 128 + sz * 64
            player.attachedLoc = .init(locID: locID, kind: kind, rotation: rotation, tileX: x, tileZ: z,
                                       startCycle: delay + loopCycle, stopCycle: duration + loopCycle,
                                       offsetX: offX, offsetZ: offZ,
                                       offsetY: land?.heightAt(level: level, sceneX: offX, sceneZ: offZ) ?? 0,
                                       minTileX: x + minX, maxTileX: x + maxX, minTileZ: z + minZ, maxTileZ: z + maxZ)
        case .mapAnim:
            let (x, z) = tile(b.readU8())
            let id = b.readU16(), y = b.readU8(), delay = b.readU16()
            if inScene(x, z), id < world.config.spotAnims.count {
                let sx = x * 128 + 64, sz = z * 128 + 64
                spotAnims.append(SpotAnim(level: level, x: sx, z: sz, y: (land?.heightAt(level: level, sceneX: sx, sceneZ: sz) ?? 0) - y,
                                          startCycle: loopCycle + delay, id: id))
            }
        case .mapSound:
            let (x, z) = tile(b.readU8())
            let id = b.readU16(), info = b.readU8()
            let maxDist = (info >> 4) & 0xF, loops = info & 7
            let me = world.localPlayer
            if me.pathTileX[0] >= x - maxDist && me.pathTileX[0] <= x + maxDist && me.pathTileZ[0] >= z - maxDist && me.pathTileZ[0] <= z + maxDist {
                onSound?(id, loops)
            }
        case .mapProjectile:
            let (srcTX, srcTZ) = tile(b.readU8())
            let dstTX = srcTX + b.read8(), dstTZ = srcTZ + b.read8()
            let target = b.read16(), spot = b.readU16()
            let srcY = b.readU8() * 4, dstY = b.readU8() * 4
            let delay = b.readU16(), duration = b.readU16()
            let peak = b.readU8(), arc = b.readU8()
            guard inScene(srcTX, srcTZ), inScene(dstTX, dstTZ), spot != 65535, spot < world.config.spotAnims.count else { return true }
            let sx = srcTX * 128 + 64, sz = srcTZ * 128 + 64, dx = dstTX * 128 + 64, dz = dstTZ * 128 + 64
            func h(_ x: Int, _ z: Int) -> Int { land?.heightAt(level: level, sceneX: x, sceneZ: z) ?? 0 }
            let p = Projectile(peakPitch: peak, offsetY: dstY, startCycle: delay + loopCycle, lastCycle: duration + loopCycle,
                               arc: arc, level: level, srcY: h(sx, sz) - srcY, srcZ: sz, srcX: sx, target: target, spotAnim: spot)
            p.updateVelocity(cycle: delay + loopCycle, dstZ: dz, dstY: h(dx, dz) - dstY, dstX: dx)
            projectiles.append(p)
        default:
            return false
        }
        return true
    }

    // MARK: Temporary locs

    /// Game.appendLoc
    private func appendLoc(duration: Int, id: Int, rotation: Int, classID: Int, z: Int, kind: Int, level: Int, x: Int, delay: Int, land: Landscape?) {
        var loc = tempLocs.first { $0.level == level && $0.x == x && $0.z == z && $0.classID == classID }
        if loc == nil {
            let l = TempLoc(level: level, classID: classID, x: x, z: z)
            // Game.storeLoc: remember what was there so it can be restored.
            if let prev = land?.locRegistry[Landscape.slot(level: level, classID: classID, x: x, z: z)] {
                l.previousID = prev.id; l.previousKind = prev.kind; l.previousRotation = prev.rotation
            }
            tempLocs.append(l)
            loc = l
        }
        loc!.id = id; loc!.kind = kind; loc!.rotation = rotation; loc!.delay = delay; loc!.duration = duration
    }

    /// Game.updateTemporaryLocs (models are always "ready": they come from the local cache/overlay).
    private func updateTemporaryLocs(land: Landscape, locs: [LocType]) {
        tempLocs.removeAll { loc in
            if loc.duration > 0 { loc.duration -= 1 }
            if loc.duration == 0 {
                addLoc(land: land, locs: locs, z: loc.z, level: loc.level, rotation: loc.previousRotation, kind: loc.previousKind, x: loc.x, classID: loc.classID, id: loc.previousID)
                return true
            }
            if loc.delay > 0 { loc.delay -= 1 }
            if loc.delay == 0 && loc.x >= 1 && loc.z >= 1 && loc.x <= 102 && loc.z <= 102 {
                addLoc(land: land, locs: locs, z: loc.z, level: loc.level, rotation: loc.rotation, kind: loc.kind, x: loc.x, classID: loc.classID, id: loc.id)
                loc.delay = -1
                if loc.id == loc.previousID && loc.previousID == -1 { return true }
                if loc.id == loc.previousID && loc.rotation == loc.previousRotation && loc.kind == loc.previousKind { return true }
            }
            return false
        }
    }

    /// Game.addLoc: remove whatever occupies the slot (and its collision), then add the new loc.
    private func addLoc(land: Landscape, locs: [LocType], z: Int, level: Int, rotation: Int, kind: Int, x: Int, classID: Int, id: Int) {
        guard x >= 1, z >= 1, x <= 102, z <= 102 else { return }
        let key = Landscape.slot(level: level, classID: classID, x: x, z: z)
        if let old = land.locRegistry[key], old.id < locs.count {
            SceneObjects.removeCollision(land.collision[level], type: locs[old.id], kind: old.kind, rotation: old.rotation, x: x, z: z)
            land.locRegistry[key] = nil
            animatedLocs[key] = nil
        }
        if id >= 0, id < locs.count {
            land.locRegistry[key] = .init(id: id, kind: kind, rotation: rotation)
            SceneObjects.addCollision(land.collision[level], type: locs[id], kind: kind, rotation: rotation, x: x, z: z)
        }
        onLocChanged?(level, x, z)
    }

    // MARK: Per-cycle update

    /// Runs one client cycle: temporary locs, projectiles (Game.pushProjectiles), spot anims (pushSpotanims).
    func update(world: WorldState, land: Landscape?, frames: FrameStore, loopCycle: Int) {
        if let land { updateTemporaryLocs(land: land, locs: world.config.locs) }
        let level = world.currentLevel
        func h(_ x: Int, _ z: Int, _ l: Int) -> Int { land?.heightAt(level: l, sceneX: x, sceneZ: z) ?? 0 }

        projectiles.removeAll { p in
            if p.level != level || loopCycle > p.lastCycle { return true }
            guard loopCycle >= p.startCycle else { return false }
            if p.target > 0, p.target - 1 < world.npcs.count, let n = world.npcs[p.target - 1],
               n.x >= 0, n.x < 13312, n.z >= 0, n.z < 13312 {
                p.updateVelocity(cycle: loopCycle, dstZ: n.z, dstY: h(n.x, n.z, p.level) - p.offsetY, dstX: n.x)
            }
            if p.target < 0 {
                let pid = -p.target - 1
                let pl = pid == world.localPID ? world.localPlayer : (pid < world.players.count ? world.players[pid] : nil)
                if let pl, pl.x >= 0, pl.x < 13312, pl.z >= 0, pl.z < 13312 {
                    p.updateVelocity(cycle: loopCycle, dstZ: pl.z, dstY: h(pl.x, pl.z, p.level) - p.offsetY, dstX: pl.x)
                }
            }
            p.move(1)
            let seqID = world.config.spotAnims[p.spotAnim].seqID
            if seqID >= 0, seqID < world.config.seqs.count {
                let seq = world.config.seqs[seqID]
                p.seqCycle += 1
                while p.seqCycle > world.frameDuration(seq, p.seqFrame, frames: frames) {
                    p.seqCycle -= world.frameDuration(seq, p.seqFrame, frames: frames) + 1
                    p.seqFrame += 1
                    if p.seqFrame >= seq.frameCount { p.seqFrame = 0 }
                }
            }
            return false
        }

        for i in spotAnims.indices.reversed() {
            var a = spotAnims[i]
            if a.level != level || a.seqComplete { spotAnims.remove(at: i); continue }
            guard loopCycle >= a.startCycle else { continue }
            let seqID = world.config.spotAnims[a.id].seqID
            guard seqID >= 0, seqID < world.config.seqs.count else { spotAnims.remove(at: i); continue }
            let seq = world.config.seqs[seqID]
            a.seqCycle += 1
            while a.seqCycle > world.frameDuration(seq, a.seqFrame, frames: frames) {
                a.seqCycle -= world.frameDuration(seq, a.seqFrame, frames: frames) + 1
                a.seqFrame += 1
                if a.seqFrame >= seq.frameCount { a.seqFrame = 0; a.seqComplete = true }
            }
            if a.seqComplete { spotAnims.remove(at: i) } else { spotAnims[i] = a }
        }
    }

    /// Game.shiftScene (zone part): ground item stacks and temporary locs move with the scene
    /// base; anything that leaves the 104×104 area is dropped. Projectiles/spot anims are not moved
    /// (the Java leaves them alone). Loc animations belong to the old scene's slots and are cleared.
    func shift(dtx: Int, dtz: Int) {
        var shifted: [Int: [ObjStack]] = [:]
        for (key, stacks) in objStacks {
            let level = key / (104 * 104), x = key / 104 % 104 - dtx, z = key % 104 - dtz
            if x >= 0, z >= 0, x < 104, z < 104 { shifted[Self.tileKey(level, x, z)] = stacks }
        }
        objStacks = shifted
        tempLocs.removeAll { loc in
            loc.x -= dtx; loc.z -= dtz
            return loc.x < 0 || loc.z < 0 || loc.x >= 104 || loc.z >= 104
        }
        animatedLocs.removeAll()
    }
}
