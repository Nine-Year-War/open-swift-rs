//
//  GameSession.swift
//  The in-game half of Game.java's network loop:
//   - 20 ms client cycle (GameShell runs update() at 50 Hz)
//   - Game.read(): opcode ^ ISAAC, PacketIn.SIZE framing (fixed / u8 / u16), max 5 packets per cycle
//   - heartbeat: opcode 0 once heartbeatTimer > 50 (Game.updateNetwork)
//   - idleNetCycles > 750 → connection considered lost (Game.tryReconnect)
//
//  Handlers are being ported incrementally. Unported opcodes are still framed
//  and skipped exactly by size, so the ISAAC stream and packet boundaries stay
//  in sync; they are counted in `unhandled` for diagnostics.
//

import Foundation

@MainActor
@Observable
final class GameSession {

    enum State: Equatable { case loggedIn, lost(String), loggedOut }

    // Public state for the UI / scene.
    private(set) var state: State = .loggedIn
    private(set) var rights = 0
    /// Game.sceneCenterZoneX/Z (8-tile zones) from REBUILD_REGION; nil until the first rebuild.
    private(set) var sceneCenterZone: (x: Int, z: Int)?
    private(set) var sceneInstanced = false
    private(set) var unhandled: [Int: Int] = [:]
    private(set) var packetsIn = 0

    /// Fired after every client cycle (renderers update from here).
    var onCycle: (() -> Void)?

    /// Fired when the server asks for a new scene (sceneBaseTileX/Z).
    var onRebuildRegion: ((_ baseTileX: Int, _ baseTileZ: Int) -> Void)?

    /// Players and NPCs (SYNC_PLAYERS / SYNC_NPCS) and their per-cycle movement/animation.
    let world: WorldState?
    private let frames: FrameStore?
    /// Varps, skills, messages, interfaces, inventories, camera, audio queues.
    let game: GameState?
    /// Ground items, temporary locs, projectiles, map animations.
    let zone = ZoneState()
    /// The current scene's landscape (heights, collision, loc registry); set when the scene is built.
    var land: Landscape?
    private(set) var isMember = false
    /// Client cycle counter (Game.loopCycle).
    private(set) var loopCycle = 0
    private(set) var sceneBase: (x: Int, z: Int) = (0, 0)
    private var previousBase: (x: Int, z: Int) = (0, 0)
    /// Local player's absolute tile, from the latest sync.
    var localTile: SIMD2<Int>? {
        guard let w = world else { return nil }
        let p = w.localPlayer
        return SIMD2(sceneBase.x + (p.x >> 7), sceneBase.z + (p.z >> 7))
    }

    private let connection: Connection
    private let isaacIn: ISAAC
    let out = Buffer(size: 5000)
    let inBuf = Buffer(size: 5000)
    private var packetType = -1
    private var packetSize = 0
    private var idleNetCycles = 0
    private var heartbeatTimer = 0
    private var loop: Task<Void, Never>?
    let onDemand: OnDemandClient?

    init(login: LoginResult, onDemand: OnDemandClient?, world: WorldState? = nil, frames: FrameStore? = nil, game: GameState? = nil) {
        self.world = world
        self.frames = frames
        self.game = game
        game?.requestMidi = { [weak onDemand] id in onDemand?.request(store: 2, file: id, important: false) }
        zone.onSound = { [weak game] id, loops in
            guard let game, game.soundEnabled, !game.lowmem, game.waves.count < 50 else { return }
            game.waves.append(.init(id: id, loops: loops, delay: 0))
        }
        connection = login.connection
        isaacIn = login.isaacIn
        out.isaac = login.isaacOut
        rights = login.rights
        self.onDemand = onDemand
        onDemand?.inGame = true
    }

    func start() {
        loop = Task { [weak self] in
            let clock = ContinuousClock()
            var next = clock.now
            while !Task.isCancelled {
                next += .milliseconds(20)
                self?.cycle()
                guard let self, self.state == .loggedIn else { return }
                try? await clock.sleep(until: next)
                if clock.now - next > .milliseconds(200) { next = clock.now }   // don't spiral after a stall
            }
        }
    }

    func stop() {
        loop?.cancel()
        connection.close()
        onDemand?.inGame = false
    }

    // MARK: Cycle (subset of Game.update for the network)

    private func cycle() {
        onDemand?.tick()
        for _ in 0..<5 { if !read() { break } }
        if let world, let frames, state == .loggedIn {
            world.updateEntities(frames: frames, sceneBaseTileX: sceneBase.x, sceneBaseTileZ: sceneBase.z)
        }
        if let world, let frames, state == .loggedIn {
            zone.update(world: world, land: land, frames: frames, loopCycle: loopCycle)
        }
        loopCycle += 1
        world?.loopCycle = loopCycle
        onCycle?()
        if connection.isClosed && state == .loggedIn { state = .lost("Connection lost") }
        idleNetCycles += 1
        if idleNetCycles > 750 && state == .loggedIn { state = .lost("Connection lost (no data for 15 s)") }
        flush()
    }

    /// Game.updateNetwork: heartbeat + flush of the outgoing buffer.
    private func flush() {
        heartbeatTimer += 1
        if heartbeatTimer > 50 { out.writeOp(0) }
        if out.position > 0 {
            connection.write(Array(out.data[0..<out.position]))
            out.position = 0
            heartbeatTimer = 0
        }
    }

    // MARK: Game.read

    private func read() -> Bool {
        var available = connection.available
        guard available > 0 else { return false }
        if packetType == -1 {
            packetType = (Int(connection.read(1)[0]) - Int(isaacIn.next())) & 0xFF
            packetSize = PacketTable.sizes[packetType]
            available -= 1
        }
        if packetSize == -1 {
            guard available > 0 else { return false }
            packetSize = Int(connection.read(1)[0])
            available -= 1
        }
        if packetSize == -2 {
            guard available > 1 else { return false }
            let b = connection.read(2)
            packetSize = Int(b[0]) << 8 | Int(b[1])
            available -= 2
        }
        guard available >= packetSize else { return false }

        inBuf.position = 0
        let payload = connection.read(packetSize)
        inBuf.data.replaceSubrange(0..<packetSize, with: payload)
        idleNetCycles = 0
        packetsIn += 1
        handle(packetType, size: packetSize)
        packetType = -1
        return true
    }

    private func handle(_ opcode: Int, size: Int) {
        switch ServerPacket(rawValue: opcode) {
        case .rebuildRegion:
            let zoneX = inBuf.readU16A()
            let zoneZ = inBuf.readU16()
            rebuild(zoneX: zoneX, zoneZ: zoneZ, instanced: false)
        case .logout:
            state = .loggedOut
            connection.close()
        case .localPlayer:
            isMember = inBuf.readU8A() == 1
            world?.localPID = inBuf.readU16LEA()
            game?.isMember = isMember
        case .syncPlayers where world != nil:
            do { try world!.readSyncPlayers(inBuf, size: size) }
            catch { state = .lost("Player sync error: \(error)"); connection.close() }   // Game.java throws "eek"
        case .syncNpcs where world != nil:
            do { try world!.readSyncNPCs(inBuf, size: size) }
            catch { state = .lost("NPC sync error: \(error)"); connection.close() }
        case .localPlayer where world == nil:
            break
        default:
            guard let op = ServerPacket(rawValue: opcode) else { unknownPacket(opcode, size: size); return }
            if let world, zone.handle(op, inBuf, size: size, world: world, land: land, loopCycle: loopCycle) { return }
            if let game, game.handle(op, inBuf, size: size, world: world, heightAt: { [land] x, z in
                land?.heightAt(level: world?.currentLevel ?? 0, sceneX: x, sceneZ: z) ?? 0 }) { return }
            unhandled[opcode, default: 0] += 1
        }
    }

    /// Game.read default case: "T1 (Unhandled Packet Type)" → logout. The stream cannot be
    /// resynchronised once an unknown opcode arrives, so the session ends the same way.
    private func unknownPacket(_ opcode: Int, size: Int) {
        state = .lost("Unhandled packet type \(opcode) (size \(size))")
        connection.close()
    }

    private func rebuild(zoneX: Int, zoneZ: Int, instanced: Bool) {
        if let z = sceneCenterZone, z.x == zoneX, z.z == zoneZ { return }
        sceneCenterZone = (zoneX, zoneZ)
        sceneInstanced = instanced
        sceneBase = ((zoneX - 6) * 8, (zoneZ - 6) * 8)
        // Game.shiftScene: the previous base starts at (0, 0), so the first rebuild shifts everything out.
        let dtx = sceneBase.x - previousBase.x, dtz = sceneBase.z - previousBase.z
        previousBase = sceneBase
        world?.shift(dtx: dtx, dtz: dtz)
        zone.shift(dtx: dtx, dtz: dtz)
        if let game, game.flagSceneTileX != 0 { game.flagSceneTileX -= dtx; game.flagSceneTileZ -= dtz }
        game?.cutscene = false
        land = nil
        onRebuildRegion?((zoneX - 6) * 8, (zoneZ - 6) * 8)
    }
}
