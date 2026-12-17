//
//  Entities.swift
//  State ports of PathingEntity.java, PlayerEntity.java (fields + appearance
//  decoding) and NPCEntity.java. Behaviour per client cycle is in
//  EntityUpdate.swift; model assembly in PlayerModels.swift.
//
//  Units: x/z in scene units (128 per tile, scene-relative), yaw 0...2047.
//

nonisolated class PathingEntity {
    var pathTileX = [Int](repeating: 0, count: 10)
    var pathTileZ = [Int](repeating: 0, count: 10)
    var pathRunning = [Bool](repeating: false, count: 10)
    var pathLength = 0
    var seqPathLength = 0
    var seqTrigger = 0

    var damage = [Int](repeating: 0, count: 4)
    var damageType = [Int](repeating: 0, count: 4)
    var damageCycle = [Int](repeating: 0, count: 4)

    var targetID = -1
    var targetTileX = 0, targetTileZ = 0
    var turnSpeed = 32
    var size = 1
    var x = 0, z = 0
    var yaw = 0, dstYaw = 0
    var height = 200

    var seqStandID = -1, seqTurnID = -1, seqWalkID = -1, seqRunID = -1
    var seqTurnAroundID = -1, seqTurnLeftID = -1, seqTurnRightID = -1

    var primarySeqID = -1, primarySeqFrame = 0, primarySeqCycle = 0, primarySeqDelay = 0, primarySeqLoop = 0
    var secondarySeqID = -1, secondarySeqFrame = 0, secondarySeqCycle = 0
    var spotanimID = -1, spotanimFrame = 0, spotanimCycle = 0, spotanimLastCycle = 0, spotanimOffset = 0
    var needsForwardDrawPadding = false

    var forceMoveStartSceneTileX = 0, forceMoveStartSceneTileZ = 0
    var forceMoveEndSceneTileX = 0, forceMoveEndSceneTileZ = 0
    var forceMoveStartCycle = 0, forceMoveEndCycle = 0, forceMoveFaceDirection = 0

    var chat: String?
    var chatColor = 0, chatStyle = 0, chatTimer = 100
    var combatCycle = -1000
    var health = 0, totalHealth = 0
    /// Last client cycle this entity was seen in a sync packet (removal check).
    var cycle = 0

    /// PathingEntity.move
    func move(x tx: Int, z tz: Int, teleport: Bool, seqs: [SeqType]) {
        if primarySeqID != -1, primarySeqID < seqs.count, seqs[primarySeqID].idleStyle == 1 { primarySeqID = -1 }
        if !teleport {
            let dx = tx - pathTileX[0], dz = tz - pathTileZ[0]
            if (-8...8).contains(dx) && (-8...8).contains(dz) {
                if pathLength < 9 { pathLength += 1 }
                var i = pathLength
                while i > 0 { pathTileX[i] = pathTileX[i - 1]; pathTileZ[i] = pathTileZ[i - 1]; pathRunning[i] = pathRunning[i - 1]; i -= 1 }
                pathTileX[0] = tx; pathTileZ[0] = tz; pathRunning[0] = false
                return
            }
        }
        pathLength = 0; seqPathLength = 0; seqTrigger = 0
        pathTileX[0] = tx; pathTileZ[0] = tz
        x = pathTileX[0] * 128 + size * 64
        z = pathTileZ[0] * 128 + size * 64
    }

    func resetPath() { pathLength = 0; seqPathLength = 0 }

    /// PathingEntity.hit
    func hit(type: Int, damage amount: Int, loopCycle: Int) {
        for i in 0..<4 where damageCycle[i] <= loopCycle {
            damage[i] = amount; damageType[i] = type; damageCycle[i] = loopCycle + 70
            return
        }
    }

    /// PathingEntity.step — direction 0...7 (NW, N, NE, W, E, SW, S, SE).
    func step(running: Bool, direction: Int, seqs: [SeqType]) {
        var nx = pathTileX[0], nz = pathTileZ[0]
        switch direction {
        case 0: nx -= 1; nz += 1
        case 1: nz += 1
        case 2: nx += 1; nz += 1
        case 3: nx -= 1
        case 4: nx += 1
        case 5: nx -= 1; nz -= 1
        case 6: nz -= 1
        case 7: nx += 1; nz -= 1
        default: break
        }
        if primarySeqID != -1, primarySeqID < seqs.count, seqs[primarySeqID].idleStyle == 1 { primarySeqID = -1 }
        if pathLength < 9 { pathLength += 1 }
        var i = pathLength
        while i > 0 { pathTileX[i] = pathTileX[i - 1]; pathTileZ[i] = pathTileZ[i - 1]; pathRunning[i] = pathRunning[i - 1]; i -= 1 }
        pathTileX[0] = nx; pathTileZ[0] = nz; pathRunning[0] = running
    }
}

nonisolated final class NPCEntity: PathingEntity {
    var typeID = -1
}

nonisolated final class PlayerEntity: PathingEntity {
    var visible = false
    var name: String?
    var gender = 0
    var headicons = 0
    var team = 0
    var combatLevel = 0
    var skillLevel = 0
    var appearances = [Int](repeating: 0, count: 12)
    var colors = [Int](repeating: 0, count: 5)
    /// NPC id when the player is transmogrified (appearances[0] == 65535).
    var transmogrify: Int?
    var appearanceHashcode: Int64 = 0

    /// LOC_PLAYER: a loc model temporarily drawn as part of this player (PlayerEntity.locModel & co).
    struct AttachedLoc {
        let locID: Int, kind: Int, rotation: Int, tileX: Int, tileZ: Int
        let startCycle: Int, stopCycle: Int
        let offsetX: Int, offsetZ: Int, offsetY: Int
        let minTileX: Int, maxTileX: Int, minTileZ: Int, maxTileZ: Int
    }
    var attachedLoc: AttachedLoc?

    /// PlayerEntity.read
    func readAppearance(_ b: Buffer, objs: [ObjType]) {
        b.position = 0
        gender = b.readU8()
        headicons = b.readU8()
        transmogrify = nil
        team = 0
        for part in 0..<12 {
            let msb = b.readU8()
            if msb == 0 { appearances[part] = 0; continue }
            appearances[part] = (msb << 8) + b.readU8()
            if part == 0 && appearances[0] == 65535 { transmogrify = b.readU16(); break }
            let obj = appearances[part] - 512
            if obj >= 0, obj < objs.count, objs[obj].team != 0 { team = objs[obj].team }
        }
        for part in 0..<5 {
            let c = b.readU8()
            colors[part] = c < PlayerDesign.partColors[part].count ? c : 0
        }
        func seq() -> Int { let v = b.readU16(); return v == 65535 ? -1 : v }
        seqStandID = seq(); seqTurnID = seq(); seqWalkID = seq()
        seqTurnAroundID = seq(); seqTurnLeftID = seq(); seqTurnRightID = seq(); seqRunID = seq()
        name = Base37.formatName(Base37.decode(b.read64()))
        combatLevel = b.readU8()
        skillLevel = b.readU16()
        visible = true

        var h: Int64 = 0
        for part in 0..<12 {
            h <<= 4
            if appearances[part] >= 256 { h += Int64(appearances[part] - 256) }
        }
        if appearances[0] >= 256 { h += Int64(appearances[0] - 256) >> 4 }
        if appearances[1] >= 256 { h += Int64(appearances[1] - 256) >> 8 }
        for part in 0..<5 { h <<= 3; h += Int64(colors[part]) }
        h <<= 1
        h += Int64(gender)
        appearanceHashcode = h
    }
}

/// Character design colour tables (Game.designPartColor / designHairColor), verbatim.
nonisolated enum PlayerDesign {
    static let partColors: [[Int]] = [
        [6798, 107, 10283, 16, 4797, 7744, 5799, 4634, 33697, 22433, 2983, 54193],
        [8741, 12, 64030, 43162, 7735, 8404, 1701, 38430, 24094, 10153, 56621, 4783, 1341, 16578, 35003, 25239],
        [25238, 8742, 12, 64030, 43162, 7735, 8404, 1701, 38430, 24094, 10153, 56621, 4783, 1341, 16578, 35003],
        [4626, 11146, 6439, 12, 4758, 10270],
        [4550, 4537, 5681, 5673, 5790, 6806, 8076, 4574],
    ]
    static let hairColors = [9104, 10275, 7595, 3610, 7975, 8526, 918, 38802, 24466, 10145, 58654, 5027, 1457, 16565, 34991, 25486]
}
