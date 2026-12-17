//
//  PlayView.swift
//  Login (317 protocol) → GameSession → scene follows REBUILD_REGION.
//  Temporary shell until the 2D title screen / interfaces are ported.
//  Host, port offset and username persist; the password is never stored.
//

import SwiftUI

struct PlayView: View {
    let cache: Cache
    let palette: Palette

    @AppStorage("play.host") private var host = "127.0.0.1"
    @AppStorage("play.portOffset") private var portOffset = 0
    @AppStorage("play.username") private var username = ""
    @AppStorage("play.lowmem") private var lowmem = false
    @AppStorage("play.verifyFiles") private var verifyFiles = false
    @State private var password = ""
    @State private var status = ""
    @State private var busy = false
    @State private var session: GameSession?
    @State private var centre: SIMD2<Int>?
    @State private var renderer: EntityRenderer?
    @State private var land: Landscape?

    var body: some View {
        if let session {
            VStack(spacing: 0) {
                if let centre {
                    MapViewer(cache: cache, palette: palette, follow: centre, overlay: renderer?.root,
                              onLandscape: { land = $0; session.land = $0 },
                              onTileTap: { x, z in walk(to: x, z, session: session) })
                } else {
                    ProgressView("Waiting for the server to send a region…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                HStack {
                    Text(describe(session.state)).font(.caption.monospaced())
                    Text("packets \(session.packetsIn) · unported \(session.unhandled.values.reduce(0, +))").font(.caption.monospaced())
                    if let z = session.sceneCenterZone { Text("zone \(z.x),\(z.z)").font(.caption.monospaced()) }
                    Spacer()
                    if let w = session.world { Text("players \(w.playerCount + 1) · npcs \(w.npcCount)").font(.caption.monospaced()) }
                    Button("Disconnect") { session.stop(); self.session = nil; centre = nil; renderer = nil; land = nil }
                }
                .padding(8)
            }
        } else {
            Form {
                Section("Server") {
                    TextField("Host", text: $host)
                    TextField("Port offset (game & update server: 43594 + offset)", value: $portOffset, format: .number.grouping(.never))
                    Toggle("Low memory mode", isOn: $lowmem)
                    Toggle("Verify cached files against the version list", isOn: $verifyFiles)
                }
                Section("Account") {
                    TextField("Username", text: $username)
                    SecureField("Password", text: $password)
                }
                Section {
                    Button(busy ? "Connecting…" : "Log in") { Task { await login() } }
                        .disabled(busy || username.isEmpty || password.isEmpty || host.isEmpty)
                    if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: 520)
        }
    }

    /// Ground click → Game.tryMove(0, …, tryNearest: true) → walk packet 164.
    private func walk(to x: Int, _ z: Int, session: GameSession) {
        guard let world = session.world, let land else { return }
        let me = world.localPlayer
        let map = land.collision[min(max(world.currentLevel, 0), 3)]
        guard let path = Pathfinder.find(map: map, srcX: me.pathTileX[0], srcZ: me.pathTileZ[0], dstX: x, dstZ: z) else {
            status = "Can't reach that tile."
            return
        }
        Pathfinder.writeWalk(path, kind: .ground, out: session.out,
                             sceneBaseX: session.sceneBase.x, sceneBaseZ: session.sceneBase.z, running: false)
    }

    private func describe(_ s: GameSession.State) -> String {
        switch s {
        case .loggedIn: "Logged in"
        case .lost(let why): why
        case .loggedOut: "Logged out"
        }
    }

    private func login() async {
        busy = true
        defer { busy = false }
        var settings = LoginSettings(host: host)
        settings.portOffset = portOffset
        settings.lowmem = lowmem
        status = "Loading definitions…"
        let cache = self.cache
        guard let (config, frames, interfaces) = try? await Task.detached(operation: {
            (try ConfigStore(archive: try cache.archive(.config)), try FrameStore(cache: cache), try? InterfaceSet(archive: try cache.archive(.interface)))
        }).value else {
            status = "Could not load definitions from the cache."
            return
        }
        let brightness = palette.brightness
        guard let textures = try? await Task.detached(operation: { TextureSet(archive: try cache.archive(.textures), brightness: brightness) }).value,
              let library = try? MaterialLibrary(palette: palette, textures: textures) else {
            status = "Could not load textures from the cache."
            return
        }
        status = "Connecting to web server…"
        let (crcs, fromServer) = await StartupChecks.archiveChecksums(host: host, portOffset: portOffset, cache: cache)
        status = "Connecting to server…" + (fromServer ? "" : " (archive checksums from local cache)")
        for attempt in 0..<3 {
            do {
                let result = try await LoginClient.login(username: username, password: password, reconnect: false,
                                                         uid: StartupChecks.uid(), archiveChecksums: crcs, settings: settings)
                let od = OnDemandClient(cache: cache, settings: settings)
                od.verifyFiles = verifyFiles
                let world = WorldState(config: config)
                let entityRenderer = EntityRenderer(cache: cache, config: config, frames: frames, library: library)
                let game = GameState(config: config, interfaces: interfaces)
                game.lowmem = lowmem
                let s = GameSession(login: result, onDemand: od, world: world, frames: frames, game: game)
                s.onRebuildRegion = { baseX, baseZ in centre = SIMD2(baseX + 52, baseZ + 52); land = nil }
                s.onCycle = { entityRenderer.update(world: world, land: land) }
                renderer = entityRenderer
                s.start()
                session = s
                password = ""
                status = ""
                return
            } catch LoginError.retry where attempt < 2 {
                status = "Server busy, retrying…"
                try? await Task.sleep(for: .seconds(2))           // Game.login: sleep 2000 ms and retry
            } catch {
                status = error.localizedDescription
                return
            }
        }
    }
}
