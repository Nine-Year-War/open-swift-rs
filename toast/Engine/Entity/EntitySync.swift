//
//  EntitySync.swift
//  World entity state and the two big sync packets from Game.java:
//    SYNC_PLAYERS (81): readLocalPlayer, readPlayers, readNewPlayers, readPlayerUpdates
//    SYNC_NPCS    (65): readNPCs, readNewNPCs, readNPCUpdates
//  Bit layouts, update-mask order and value transforms (A/C/S/LE) are exact.
//
//  Chat text goes through ChatCompression; the word censor (Censor.java) is
//  applied by `chatFilter`, which passes text through until Censor is ported.
//

nonisolated final class WorldState {
    static let maxPlayers = 2048
    static let localPlayerIndex = 2047

    let config: ConfigStore
    var loopCycle = 0
    var currentLevel = 0
    /// Index the server uses for us in other entities' target IDs (Game.localPID).
    var localPID = -1

    var players = [PlayerEntity?](repeating: nil, count: maxPlayers)
    var playerIDs = [Int](repeating: 0, count: maxPlayers)
    var playerCount = 0
    var appearanceBuffers = [Buffer?](repeating: nil, count: maxPlayers)
    var npcs = [NPCEntity?](repeating: nil, count: 16384)
    var npcIDs = [Int](repeating: 0, count: 16384)
    var npcCount = 0

    private var updateIDs = [Int](repeating: 0, count: maxPlayers)
    private var updateCount = 0
    private var removalIDs = [Int](repeating: 0, count: 1000)
    private var removalCount = 0

    /// Game.addMessage(type, sender, text): 1/2 = public chat.
    var onMessage: ((_ type: Int, _ sender: String, _ text: String) -> Void)?
    var chatFilter: (String) -> String = { $0 }

    var localPlayer: PlayerEntity { players[Self.localPlayerIndex]! }

    init(config: ConfigStore) {
        self.config = config
        players[Self.localPlayerIndex] = PlayerEntity()
    }

    enum SyncError: Error { case sizeMismatch(String), tooMany(String), nullEntry(String) }

    /// Game.shiftScene (entity part): re-base every NPC and player by the scene delta.
    func shift(dtx: Int, dtz: Int) {
        func move(_ e: PathingEntity) {
            for j in 0..<10 { e.pathTileX[j] -= dtx; e.pathTileZ[j] -= dtz }
            e.x -= dtx * 128; e.z -= dtz * 128
        }
        for n in npcs { if let n { move(n) } }
        for p in players { if let p { move(p) } }
    }

    // MARK: SYNC_PLAYERS

    func readSyncPlayers(_ b: Buffer, size: Int) throws {
        removalCount = 0; updateCount = 0
        readLocalPlayer(b)
        try readPlayers(b)
        readNewPlayers(b, size: size)
        readPlayerUpdates(b)
        for i in 0..<removalCount {
            let id = removalIDs[i]
            if let p = players[id], p.cycle != loopCycle { players[id] = nil }
        }
        guard b.position == size else { throw SyncError.sizeMismatch("players pos \(b.position) size \(size)") }
        for i in 0..<playerCount where players[playerIDs[i]] == nil { throw SyncError.nullEntry("player list \(i)") }
    }

    private func readLocalPlayer(_ b: Buffer) {
        b.accessBits()
        guard b.readBits(1) == 1 else { return }
        let me = localPlayer, seqs = config.seqs
        switch b.readBits(2) {
        case 0:
            updateIDs[updateCount] = Self.localPlayerIndex; updateCount += 1
        case 1:
            me.step(running: false, direction: b.readBits(3), seqs: seqs)
            if b.readBits(1) == 1 { updateIDs[updateCount] = Self.localPlayerIndex; updateCount += 1 }
        case 2:
            me.step(running: true, direction: b.readBits(3), seqs: seqs)
            me.step(running: true, direction: b.readBits(3), seqs: seqs)
            if b.readBits(1) == 1 { updateIDs[updateCount] = Self.localPlayerIndex; updateCount += 1 }
        default:
            currentLevel = b.readBits(2)
            let teleport = b.readBits(1)
            if b.readBits(1) == 1 { updateIDs[updateCount] = Self.localPlayerIndex; updateCount += 1 }
            let z = b.readBits(7), x = b.readBits(7)
            me.move(x: x, z: z, teleport: teleport == 1, seqs: seqs)
        }
    }

    private func readPlayers(_ b: Buffer) throws {
        let count = b.readBits(8)
        if count < playerCount { for i in count..<playerCount { removalIDs[removalCount] = playerIDs[i]; removalCount += 1 } }
        guard count <= playerCount else { throw SyncError.tooMany("players \(count) > \(playerCount)") }
        playerCount = 0
        for i in 0..<count {
            let id = playerIDs[i]
            guard let p = players[id] else { throw SyncError.nullEntry("player \(id)") }
            if b.readBits(1) == 0 {
                playerIDs[playerCount] = id; playerCount += 1; p.cycle = loopCycle
                continue
            }
            switch b.readBits(2) {
            case 0:
                playerIDs[playerCount] = id; playerCount += 1; p.cycle = loopCycle
                updateIDs[updateCount] = id; updateCount += 1
            case 1:
                playerIDs[playerCount] = id; playerCount += 1; p.cycle = loopCycle
                p.step(running: false, direction: b.readBits(3), seqs: config.seqs)
                if b.readBits(1) == 1 { updateIDs[updateCount] = id; updateCount += 1 }
            case 2:
                playerIDs[playerCount] = id; playerCount += 1; p.cycle = loopCycle
                p.step(running: true, direction: b.readBits(3), seqs: config.seqs)
                p.step(running: true, direction: b.readBits(3), seqs: config.seqs)
                if b.readBits(1) == 1 { updateIDs[updateCount] = id; updateCount += 1 }
            default:
                removalIDs[removalCount] = id; removalCount += 1
            }
        }
    }

    private func readNewPlayers(_ b: Buffer, size: Int) {
        while b.bitPosition + 10 < size * 8 {
            let id = b.readBits(11)
            if id == 2047 { break }
            if players[id] == nil {
                let p = PlayerEntity()
                if let ab = appearanceBuffers[id] { p.readAppearance(ab, objs: config.objs) }
                players[id] = p
            }
            playerIDs[playerCount] = id; playerCount += 1
            let p = players[id]!
            p.cycle = loopCycle
            if b.readBits(1) == 1 { updateIDs[updateCount] = id; updateCount += 1 }
            let teleport = b.readBits(1)
            var z = b.readBits(5), x = b.readBits(5)
            if z > 15 { z -= 32 }
            if x > 15 { x -= 32 }
            p.move(x: localPlayer.pathTileX[0] + x, z: localPlayer.pathTileZ[0] + z, teleport: teleport == 1, seqs: config.seqs)
        }
        b.accessBytes()
    }

    private func readPlayerUpdates(_ b: Buffer) {
        for i in 0..<updateCount {
            let id = updateIDs[i]
            guard let p = players[id] else { continue }
            var mask = b.readU8()
            if mask & 0x40 != 0 { mask += b.readU8() << 8 }
            if mask & 0x400 != 0 {                                   // force movement
                p.forceMoveStartSceneTileX = b.readU8S(); p.forceMoveStartSceneTileZ = b.readU8S()
                p.forceMoveEndSceneTileX = b.readU8S(); p.forceMoveEndSceneTileZ = b.readU8S()
                p.forceMoveEndCycle = b.readU16LEA() + loopCycle
                p.forceMoveStartCycle = b.readU16A() + loopCycle
                p.forceMoveFaceDirection = b.readU8S()
                p.resetPath()
            }
            if mask & 0x100 != 0 {                                   // graphic
                readGraphic(p, id: b.readU16LE(), b)
            }
            if mask & 8 != 0 {                                       // animation
                let seq = b.readU16LE()
                applyAnimation(p, seqID: seq == 65535 ? -1 : seq, delay: b.readU8C())
            }
            if mask & 4 != 0 {                                       // forced chat
                var text = b.readString()
                if text.hasPrefix("~") { text.removeFirst(); onMessage?(2, p.name ?? "", text) }
                else if p === localPlayer { onMessage?(2, p.name ?? "", text) }
                p.chat = text; p.chatColor = 0; p.chatStyle = 0; p.chatTimer = 150
            }
            if mask & 0x80 != 0 {                                    // public chat
                let colorStyle = b.readU16LE(), role = b.readU8(), length = b.readU8C()
                let start = b.position
                if p.name != nil && p.visible {
                    let reversed = Buffer(size: max(length, 1))
                    var tmp = [UInt8](repeating: 0, count: length)
                    b.readReversed(into: &tmp, offset: 0, length: length)
                    reversed.data = tmp
                    let text = chatFilter(ChatCompression.unpack(reversed, length: length))
                    p.chat = text; p.chatColor = colorStyle >> 8; p.chatStyle = colorStyle & 0xFF; p.chatTimer = 150
                    let name = p.name ?? ""
                    switch role {
                    case 2, 3: onMessage?(1, "@cr2@" + name, text)
                    case 1: onMessage?(1, "@cr1@" + name, text)
                    default: onMessage?(2, name, text)
                    }
                }
                b.position = start + length
            }
            if mask & 1 != 0 {                                       // face entity
                let t = b.readU16LE(); p.targetID = t == 65535 ? -1 : t
            }
            if mask & 0x10 != 0 {                                    // appearance
                let length = b.readU8C()
                let ab = Buffer(b.readBytes(length))
                appearanceBuffers[id] = ab
                p.readAppearance(ab, objs: config.objs)
            }
            if mask & 2 != 0 {                                       // face tile
                p.targetTileX = b.readU16LEA(); p.targetTileZ = b.readU16LE()
            }
            if mask & 0x20 != 0 {                                    // hit 1
                let dmg = b.readU8(), type = b.readU8A()
                p.hit(type: type, damage: dmg, loopCycle: loopCycle); p.combatCycle = loopCycle + 300
                p.health = b.readU8C(); p.totalHealth = b.readU8()
            }
            if mask & 0x200 != 0 {                                   // hit 2
                let dmg = b.readU8(), type = b.readU8S()
                p.hit(type: type, damage: dmg, loopCycle: loopCycle); p.combatCycle = loopCycle + 300
                p.health = b.readU8(); p.totalHealth = b.readU8C()
            }
        }
    }

    // MARK: SYNC_NPCS

    func readSyncNPCs(_ b: Buffer, size: Int) throws {
        removalCount = 0; updateCount = 0
        try readNPCs(b)
        readNewNPCs(b, size: size)
        readNPCUpdates(b)
        for i in 0..<removalCount {
            let id = removalIDs[i]
            if let n = npcs[id], n.cycle != loopCycle { npcs[id] = nil }
        }
        guard b.position == size else { throw SyncError.sizeMismatch("npcs pos \(b.position) size \(size)") }
        for i in 0..<npcCount where npcs[npcIDs[i]] == nil { throw SyncError.nullEntry("npc list \(i)") }
    }

    private func readNPCs(_ b: Buffer) throws {
        b.accessBits()
        let count = b.readBits(8)
        if count < npcCount { for i in count..<npcCount { removalIDs[removalCount] = npcIDs[i]; removalCount += 1 } }
        guard count <= npcCount else { throw SyncError.tooMany("npcs \(count) > \(npcCount)") }
        npcCount = 0
        for i in 0..<count {
            let id = npcIDs[i]
            guard let n = npcs[id] else { throw SyncError.nullEntry("npc \(id)") }
            if b.readBits(1) == 0 { npcIDs[npcCount] = id; npcCount += 1; n.cycle = loopCycle; continue }
            switch b.readBits(2) {
            case 0:
                npcIDs[npcCount] = id; npcCount += 1; n.cycle = loopCycle
                updateIDs[updateCount] = id; updateCount += 1
            case 1:
                npcIDs[npcCount] = id; npcCount += 1; n.cycle = loopCycle
                n.step(running: false, direction: b.readBits(3), seqs: config.seqs)
                if b.readBits(1) == 1 { updateIDs[updateCount] = id; updateCount += 1 }
            case 2:
                npcIDs[npcCount] = id; npcCount += 1; n.cycle = loopCycle
                n.step(running: true, direction: b.readBits(3), seqs: config.seqs)
                n.step(running: true, direction: b.readBits(3), seqs: config.seqs)
                if b.readBits(1) == 1 { updateIDs[updateCount] = id; updateCount += 1 }
            default:
                removalIDs[removalCount] = id; removalCount += 1
            }
        }
    }

    private func readNewNPCs(_ b: Buffer, size: Int) {
        while b.bitPosition + 21 < size * 8 {
            let id = b.readBits(14)
            if id == 16383 { break }
            if npcs[id] == nil { npcs[id] = NPCEntity() }
            let n = npcs[id]!
            npcIDs[npcCount] = id; npcCount += 1
            n.cycle = loopCycle
            var z = b.readBits(5), x = b.readBits(5)
            if z > 15 { z -= 32 }
            if x > 15 { x -= 32 }
            let teleport = b.readBits(1)
            setNPCType(n, b.readBits(12))
            if b.readBits(1) == 1 { updateIDs[updateCount] = id; updateCount += 1 }
            n.move(x: localPlayer.pathTileX[0] + x, z: localPlayer.pathTileZ[0] + z, teleport: teleport == 1, seqs: config.seqs)
        }
    }

    private func setNPCType(_ n: NPCEntity, _ typeID: Int) {
        n.typeID = typeID
        guard typeID >= 0, typeID < config.npcs.count else { return }
        let t = config.npcs[typeID]
        n.size = t.size; n.turnSpeed = t.turnSpeed
        n.seqWalkID = t.seqWalkID; n.seqTurnAroundID = t.seqTurnAroundID
        n.seqTurnLeftID = t.seqTurnLeftID; n.seqTurnRightID = t.seqTurnRightID; n.seqStandID = t.seqStandID
    }

    private func readNPCUpdates(_ b: Buffer) {
        b.accessBytes()
        for i in 0..<updateCount {
            guard let n = npcs[updateIDs[i]] else { continue }
            let mask = b.readU8()
            if mask & 0x10 != 0 {                                    // animation
                let seq = b.readU16LE()
                applyAnimation(n, seqID: seq == 65535 ? -1 : seq, delay: b.readU8())
            }
            if mask & 0x8 != 0 {                                     // hit 1
                let dmg = b.readU8A(), type = b.readU8C()
                n.hit(type: type, damage: dmg, loopCycle: loopCycle); n.combatCycle = loopCycle + 300
                n.health = b.readU8A(); n.totalHealth = b.readU8()
            }
            if mask & 0x80 != 0 { readGraphic(n, id: b.readU16(), b) }
            if mask & 0x20 != 0 { let t = b.readU16(); n.targetID = t == 65535 ? -1 : t }
            if mask & 0x1 != 0 { n.chat = b.readString(); n.chatTimer = 100 }
            if mask & 0x40 != 0 {                                    // hit 2
                let dmg = b.readU8C(), type = b.readU8S()
                n.hit(type: type, damage: dmg, loopCycle: loopCycle); n.combatCycle = loopCycle + 300
                n.health = b.readU8S(); n.totalHealth = b.readU8C()
            }
            if mask & 0x2 != 0 { setNPCType(n, b.readU16LEA()) }    // transform
            if mask & 0x4 != 0 { n.targetTileX = b.readU16LE(); n.targetTileZ = b.readU16LE() }
        }
    }

    // MARK: Shared update blocks

    private func readGraphic(_ e: PathingEntity, id: Int, _ b: Buffer) {
        e.spotanimID = id
        e.spotanimOffset = b.readU16()
        e.spotanimLastCycle = loopCycle + b.readU16()
        e.spotanimFrame = 0; e.spotanimCycle = 0
        if e.spotanimLastCycle > loopCycle { e.spotanimFrame = -1 }
        if e.spotanimID == 65535 { e.spotanimID = -1 }
    }

    /// Game.readPlayerAnimation / readNPCAnimation (identical logic).
    private func applyAnimation(_ e: PathingEntity, seqID: Int, delay: Int) {
        let seqs = config.seqs
        func valid(_ i: Int) -> Bool { i >= 0 && i < seqs.count }
        if seqID == e.primarySeqID && seqID != -1 {
            guard valid(seqID) else { return }
            switch seqs[seqID].replayStyle {
            case 1: e.primarySeqFrame = 0; e.primarySeqCycle = 0; e.primarySeqDelay = delay; e.primarySeqLoop = 0
            case 2: e.primarySeqLoop = 0
            default: break
            }
        } else if seqID == -1 || e.primarySeqID == -1 || (valid(seqID) && valid(e.primarySeqID) && seqs[seqID].priority >= seqs[e.primarySeqID].priority) {
            e.primarySeqID = seqID; e.primarySeqFrame = 0; e.primarySeqCycle = 0
            e.primarySeqDelay = delay; e.primarySeqLoop = 0; e.seqPathLength = e.pathLength
        }
    }
}
