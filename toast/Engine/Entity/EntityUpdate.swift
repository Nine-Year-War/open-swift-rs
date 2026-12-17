//
//  EntityUpdate.swift
//  Per-client-cycle entity logic from Game.java: updateEntity, updateForceMovement,
//  startForceMovement, updateMovement, updateFacingDirection, updateSequences,
//  plus SeqType.getFrameDuration. Integer math and constants are unchanged.
//

import Foundation

nonisolated extension WorldState {

    /// SeqType.getFrameDuration: 0 → the frame's transform delay, minimum 1.
    func frameDuration(_ seq: SeqType, _ frame: Int, frames: FrameStore) -> Int {
        guard frame >= 0, frame < seq.frameDuration.count else { return 1 }
        var d = seq.frameDuration[frame]
        if d == 0, let t = frames.transform(seq.transformIDs[frame]) { d = t.delay }
        return max(d, 1)
    }

    /// Runs one client cycle for every visible player and NPC (Game.updatePlayers / updateNPCs).
    func updateEntities(frames: FrameStore, sceneBaseTileX: Int, sceneBaseTileZ: Int) {
        for i in -1..<playerCount {
            let id = i == -1 ? Self.localPlayerIndex : playerIDs[i]
            if let p = players[id], p.visible || id == Self.localPlayerIndex {
                updateEntity(p, isLocal: id == Self.localPlayerIndex, frames: frames, baseX: sceneBaseTileX, baseZ: sceneBaseTileZ)
            }
        }
        for i in 0..<npcCount {
            if let n = npcs[npcIDs[i]], n.typeID >= 0 {
                updateEntity(n, isLocal: false, frames: frames, baseX: sceneBaseTileX, baseZ: sceneBaseTileZ)
            }
        }
    }

    func updateEntity(_ e: PathingEntity, isLocal: Bool, frames: FrameStore, baseX: Int, baseZ: Int) {
        func snap() {
            e.primarySeqID = -1; e.spotanimID = -1
            e.forceMoveEndCycle = 0; e.forceMoveStartCycle = 0
            e.x = e.pathTileX[0] * 128 + e.size * 64
            e.z = e.pathTileZ[0] * 128 + e.size * 64
            e.resetPath()
        }
        if e.x < 128 || e.z < 128 || e.x >= 13184 || e.z >= 13184 { snap() }
        if isLocal && (e.x < 1536 || e.z < 1536 || e.x >= 11776 || e.z >= 11776) { snap() }

        if e.forceMoveEndCycle > loopCycle { updateForceMovement(e) }
        else if e.forceMoveStartCycle >= loopCycle { startForceMovement(e, frames: frames) }
        else { updateMovement(e) }
        updateFacing(e, baseX: baseX, baseZ: baseZ)
        updateSequences(e, frames: frames)
    }

    private static let faceYaw = [1024, 1536, 0, 512]

    private func updateForceMovement(_ e: PathingEntity) {
        let delta = e.forceMoveEndCycle - loopCycle
        let dx = e.forceMoveStartSceneTileX * 128 + e.size * 64
        let dz = e.forceMoveStartSceneTileZ * 128 + e.size * 64
        e.x += (dx - e.x) / delta
        e.z += (dz - e.z) / delta
        e.seqTrigger = 0
        if (0...3).contains(e.forceMoveFaceDirection) { e.dstYaw = Self.faceYaw[e.forceMoveFaceDirection] }
    }

    private func startForceMovement(_ e: PathingEntity, frames: FrameStore) {
        let seqs = config.seqs
        let primaryDone = e.primarySeqID == -1 || e.primarySeqID >= seqs.count || e.primarySeqDelay != 0
            || e.primarySeqCycle + 1 > frameDuration(seqs[e.primarySeqID], e.primarySeqFrame, frames: frames)
        if e.forceMoveStartCycle == loopCycle || primaryDone {
            let duration = e.forceMoveStartCycle - e.forceMoveEndCycle
            let delta = loopCycle - e.forceMoveEndCycle
            let x0 = e.forceMoveStartSceneTileX * 128 + e.size * 64, z0 = e.forceMoveStartSceneTileZ * 128 + e.size * 64
            let x1 = e.forceMoveEndSceneTileX * 128 + e.size * 64, z1 = e.forceMoveEndSceneTileZ * 128 + e.size * 64
            if duration != 0 {
                e.x = (x0 * (duration - delta) + x1 * delta) / duration
                e.z = (z0 * (duration - delta) + z1 * delta) / duration
            }
        }
        e.seqTrigger = 0
        if (0...3).contains(e.forceMoveFaceDirection) { e.dstYaw = Self.faceYaw[e.forceMoveFaceDirection] }
        e.yaw = e.dstYaw
    }

    private func updateMovement(_ e: PathingEntity) {
        e.secondarySeqID = e.seqStandID
        if e.pathLength == 0 { e.seqTrigger = 0; return }

        let seqs = config.seqs
        if e.primarySeqID != -1, e.primarySeqDelay == 0, e.primarySeqID < seqs.count {
            let seq = seqs[e.primarySeqID]
            if e.seqPathLength > 0 && seq.moveStyle == 0 { e.seqTrigger += 1; return }
            if e.seqPathLength <= 0 && seq.idleStyle == 0 { e.seqTrigger += 1; return }
        }

        let x = e.x, z = e.z
        let dstX = e.pathTileX[e.pathLength - 1] * 128 + e.size * 64
        let dstZ = e.pathTileZ[e.pathLength - 1] * 128 + e.size * 64
        if dstX - x > 256 || dstX - x < -256 || dstZ - z > 256 || dstZ - z < -256 {
            e.x = dstX; e.z = dstZ
            return
        }

        if x < dstX { e.dstYaw = z < dstZ ? 1280 : z > dstZ ? 1792 : 1536 }
        else if x > dstX { e.dstYaw = z < dstZ ? 768 : z > dstZ ? 256 : 512 }
        else { e.dstYaw = z < dstZ ? 1024 : 0 }

        var remaining = (e.dstYaw - e.yaw) & 0x7FF
        if remaining > 1024 { remaining -= 2048 }
        var seqID = e.seqTurnAroundID
        if remaining >= -256 && remaining <= 256 { seqID = e.seqWalkID }
        else if remaining >= 256 && remaining < 768 { seqID = e.seqTurnRightID }
        else if remaining >= -768 && remaining <= -256 { seqID = e.seqTurnLeftID }
        if seqID == -1 { seqID = e.seqWalkID }
        e.secondarySeqID = seqID

        var speed = 4
        if e.yaw != e.dstYaw && e.targetID == -1 && e.turnSpeed != 0 { speed = 2 }
        if e.pathLength > 2 { speed = 6 }
        if e.pathLength > 3 { speed = 8 }
        if e.seqTrigger > 0 && e.pathLength > 1 { speed = 8; e.seqTrigger -= 1 }
        if e.pathRunning[e.pathLength - 1] { speed <<= 1 }
        if speed >= 8 && e.secondarySeqID == e.seqWalkID && e.seqRunID != -1 { e.secondarySeqID = e.seqRunID }

        if x < dstX { e.x = min(e.x + speed, dstX) } else if x > dstX { e.x = max(e.x - speed, dstX) }
        if z < dstZ { e.z = min(e.z + speed, dstZ) } else if z > dstZ { e.z = max(e.z - speed, dstZ) }
        if e.x == dstX && e.z == dstZ {
            e.pathLength -= 1
            if e.seqPathLength > 0 { e.seqPathLength -= 1 }
        }
    }

    /// Game.updateFacingDirection. atan2 scale 325.949 = 2048 / (2π).
    private func updateFacing(_ e: PathingEntity, baseX: Int, baseZ: Int) {
        guard e.turnSpeed != 0 else { return }
        func yawTo(_ dx: Int, _ dz: Int) -> Int { Int(atan2(Double(dx), Double(dz)) * 325.94900000000001) & 0x7FF }

        if e.targetID != -1 && e.targetID < 32768, let n = npcs[e.targetID] {
            let dx = e.x - n.x, dz = e.z - n.z
            if dx != 0 || dz != 0 { e.dstYaw = yawTo(dx, dz) }
        }
        if e.targetID >= 32768 {
            var id = e.targetID - 32768
            if id == localPID { id = Self.localPlayerIndex }
            if id < players.count, let p = players[id] {
                let dx = e.x - p.x, dz = e.z - p.z
                if dx != 0 || dz != 0 { e.dstYaw = yawTo(dx, dz) }
            }
        }
        if (e.targetTileX != 0 || e.targetTileZ != 0) && (e.pathLength == 0 || e.seqTrigger > 0) {
            let dx = e.x - (e.targetTileX - baseX - baseX) * 64
            let dz = e.z - (e.targetTileZ - baseZ - baseZ) * 64
            if dx != 0 || dz != 0 { e.dstYaw = yawTo(dx, dz) }
            e.targetTileX = 0; e.targetTileZ = 0
        }

        let remaining = (e.dstYaw - e.yaw) & 0x7FF
        guard remaining != 0 else { return }
        if remaining < e.turnSpeed || remaining > 2048 - e.turnSpeed { e.yaw = e.dstYaw }
        else if remaining > 1024 { e.yaw -= e.turnSpeed }
        else { e.yaw += e.turnSpeed }
        e.yaw &= 0x7FF
        if e.secondarySeqID == e.seqStandID && e.yaw != e.dstYaw {
            e.secondarySeqID = e.seqTurnID != -1 ? e.seqTurnID : e.seqWalkID
        }
    }

    private func updateSequences(_ e: PathingEntity, frames: FrameStore) {
        let seqs = config.seqs
        e.needsForwardDrawPadding = false

        if e.secondarySeqID != -1, e.secondarySeqID < seqs.count {
            let seq = seqs[e.secondarySeqID]
            e.secondarySeqCycle += 1
            if e.secondarySeqFrame < seq.frameCount && e.secondarySeqCycle > frameDuration(seq, e.secondarySeqFrame, frames: frames) {
                e.secondarySeqCycle = 0; e.secondarySeqFrame += 1
            }
            if e.secondarySeqFrame >= seq.frameCount { e.secondarySeqCycle = 0; e.secondarySeqFrame = 0 }
        }

        if e.spotanimID != -1, loopCycle >= e.spotanimLastCycle, e.spotanimID < config.spotAnims.count {
            if e.spotanimFrame < 0 { e.spotanimFrame = 0 }
            let seqID = config.spotAnims[e.spotanimID].seqID
            if seqID >= 0, seqID < seqs.count {
                let seq = seqs[seqID]
                e.spotanimCycle += 1
                while e.spotanimFrame < seq.frameCount && e.spotanimCycle > frameDuration(seq, e.spotanimFrame, frames: frames) {
                    e.spotanimCycle -= frameDuration(seq, e.spotanimFrame, frames: frames)
                    e.spotanimFrame += 1
                }
                if e.spotanimFrame >= seq.frameCount { e.spotanimID = -1 }
            } else {
                e.spotanimID = -1
            }
        }

        if e.primarySeqID != -1, e.primarySeqDelay <= 1, e.primarySeqID < seqs.count {
            let seq = seqs[e.primarySeqID]
            if seq.moveStyle == 1 && e.seqPathLength > 0 && e.forceMoveEndCycle <= loopCycle && e.forceMoveStartCycle < loopCycle {
                e.primarySeqDelay = 1
                return
            }
        }

        if e.primarySeqID != -1, e.primarySeqDelay == 0, e.primarySeqID < seqs.count {
            let seq = seqs[e.primarySeqID]
            e.primarySeqCycle += 1
            while e.primarySeqFrame < seq.frameCount && e.primarySeqCycle > frameDuration(seq, e.primarySeqFrame, frames: frames) {
                e.primarySeqCycle -= frameDuration(seq, e.primarySeqFrame, frames: frames)
                e.primarySeqFrame += 1
            }
            if e.primarySeqFrame >= seq.frameCount {
                // Java: primarySeqFrame -= loopFrameCount. The default (-1) pushes the frame past the end,
                // which the range check below turns into "sequence finished".
                e.primarySeqFrame -= seq.loopFrameCount
                e.primarySeqLoop += 1
                if e.primarySeqLoop >= seq.loopCount { e.primarySeqID = -1 }
                if e.primarySeqFrame < 0 || e.primarySeqFrame >= seq.frameCount { e.primarySeqID = -1 }
            }
            e.needsForwardDrawPadding = seq.forwardRenderPadding
        }

        if e.primarySeqDelay > 0 { e.primarySeqDelay -= 1 }
    }
}
