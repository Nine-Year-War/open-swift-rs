//
//  OnDemandClient.swift
//  Port of the networking half of OnDemand.java (the update server).
//
//  Protocol (317):
//    handshake  C→S [15]                     S→C 8 bytes (ignored)
//    request    C→S [store, file>>8, file, priority]   priority 2 = important (blocking),
//               1 = not in game, 0 = background, 10 = keep-alive (with store/file 0)
//    response   S→C [store, file u16, size u16, part u8] + min(500, size - part*500) bytes
//               size 0 = rejected
//  Stores here are on-demand stores: 0 models, 1 anims, 2 midi, 3 maps (cache idx = store + 1).
//
//  Driven by the game loop: call `tick()` every 20 ms client cycle (the Java runs
//  its own thread at 20–50 ms; polling from the loop gives the same cadence).
//
//  File check (project decision: setting, default off). Off: any cached file is
//  trusted, as this client's OnDemand.validate does. On: a cached file must match
//  the versionlist version + CRC, otherwise it is re-requested.
//

import Foundation

nonisolated final class OnDemandClient: @unchecked Sendable {

    struct Request: Hashable { let store: Int; let file: Int }

    var verifyFiles = false
    /// Called on the main actor when a file is ready (cached or downloaded): (store, file, gunzipped data or nil if rejected).
    var onComplete: (@MainActor (Int, Int, [UInt8]?) -> Void)?

    private let cache: Cache
    private let settings: LoginSettings
    private var connection: Connection?
    private var connecting = false
    private var lastConnectAttempt = Date.distantPast
    private var pending: [Request: (important: Bool, cycle: Int)] = [:]
    private var current: (request: Request?, data: [UInt8]?, size: Int)?
    private var partRemaining = 0
    private var partOffset = 0
    private var waitCycles = 0
    private var heartbeatCycle = 0
    private var versions: [[Int]] = [[], [], [], []]
    private var crcs: [[Int]] = [[], [], [], []]
    var inGame = false

    init(cache: Cache, settings: LoginSettings) {
        self.cache = cache
        self.settings = settings
        // versionlist: *_version (u16 each) and *_crc (u32 each), per store.
        if let list = try? cache.archive(.versionlist) {
            for (i, name) in ["model", "anim", "midi", "map"].enumerated() {
                if let v = try? list.read("\(name)_version") { let b = Buffer(v); versions[i] = (0..<(v.count / 2)).map { _ in b.readU16() } }
                if let c = try? list.read("\(name)_crc") { let b = Buffer(c); crcs[i] = (0..<(c.count / 4)).map { _ in b.read32() } }
            }
        }
    }

    var remaining: Int { pending.count }

    private static func cacheStore(_ store: Int) -> Cache.Store? { Cache.Store(rawValue: store + 1) }

    /// OnDemand.validate — the real 317 check (used only when `verifyFiles` is on).
    func validate(store: Int, file: Int, raw: [UInt8]) -> Bool {
        guard raw.count >= 2 else { return false }
        guard store < versions.count, file < versions[store].count, file < crcs[store].count else { return true }
        let end = raw.count - 2
        let version = Int(raw[end]) << 8 | Int(raw[end + 1])
        return version == versions[store][file] && CRC32.javaInt(Array(raw[0..<end])) == crcs[store][file]
    }

    /// OnDemand.request / requestModel etc. Serves from cache when possible, otherwise queues a download.
    @MainActor
    func request(store: Int, file: Int, important: Bool = true) {
        guard let cs = Self.cacheStore(store) else { return }
        if let raw = cache.rawFile(cs, file), !verifyFiles || validate(store: store, file: file, raw: raw) {
            onComplete?(store, file, try? GZip.decompress(raw))
            return
        }
        let r = Request(store: store, file: file)
        if pending[r] == nil { pending[r] = (important, 0); send(r, important: important) }
    }

    // MARK: Loop

    @MainActor
    func tick() {
        guard !pending.isEmpty || connection != nil else { return }
        if connection == nil || connection!.isClosed { connect(); return }
        readAvailable()

        // Resend stalled requests (important first), as OnDemand.run.
        var loading = false
        let anyImportant = pending.values.contains { $0.important }
        for (r, state) in pending where !anyImportant || state.important {
            loading = true
            var s = state
            s.cycle += 1
            if s.cycle > 50 { s.cycle = 0; send(r, important: s.important) }
            pending[r] = s
        }
        if loading {
            waitCycles += 1
            if waitCycles > 750 { drop() }
        } else {
            waitCycles = 0
        }
        if inGame, let c = connection {
            heartbeatCycle += 1
            if heartbeatCycle > 500 { heartbeatCycle = 0; c.write([0, 0, 0, 10]) }
        }
    }

    private func connect() {
        guard !connecting, Date().timeIntervalSince(lastConnectAttempt) >= 4 else { return }   // Java: 4000 ms backoff
        connecting = true
        lastConnectAttempt = Date()
        let settings = self.settings
        Task { @MainActor in
            defer { connecting = false }
            guard let c = try? await Connection.open(host: settings.host, port: 43594 + settings.portOffset) else { return }
            c.write([15])
            guard (try? await c.readExact(8)) != nil else { c.close(); return }
            connection = c
            waitCycles = 0
            partRemaining = 0
            for (r, s) in pending { send(r, important: s.important) }
        }
    }

    private func drop() {
        connection?.close()
        connection = nil
        partRemaining = 0
        current = nil
        waitCycles = 0
    }

    private func send(_ r: Request, important: Bool) {
        guard let c = connection else { return }
        let priority: UInt8 = important ? 2 : (inGame ? 0 : 1)
        c.write([UInt8(r.store), UInt8((r.file >> 8) & 0xFF), UInt8(r.file & 0xFF), priority])
        heartbeatCycle = 0
    }

    @MainActor
    private func readAvailable() {
        guard let c = connection else { return }
        for _ in 0..<100 {
            if partRemaining == 0 {
                guard c.available >= 6 else { return }
                let h = c.read(6)
                let store = Int(h[0]), file = Int(h[1]) << 8 | Int(h[2])
                let size = Int(h[3]) << 8 | Int(h[4]), part = Int(h[5])
                let r = Request(store: store, file: file)
                if pending[r] != nil {
                    waitCycles = 0
                    if size == 0 {
                        pending[r] = nil
                        onComplete?(store, file, nil)       // rejected ("Rej:")
                        current = nil
                    } else {
                        if current?.request != r || part == 0 { current = (r, [UInt8](repeating: 0, count: size), size) }
                    }
                } else {
                    current = (nil, nil, size)             // unsolicited: read and discard
                }
                partOffset = part * 500
                partRemaining = max(0, min(500, size - part * 500))
                if size == 0 { partRemaining = 0 }
            }
            guard partRemaining > 0, c.available >= partRemaining else { return }
            let chunk = c.read(partRemaining)
            if var cur = current, cur.data != nil {
                cur.data!.replaceSubrange(partOffset..<(partOffset + chunk.count), with: chunk)
                current = cur
                if partOffset + chunk.count >= cur.size, let r = cur.request {
                    let raw = cur.data!
                    pending[r] = nil
                    current = nil
                    if let cs = Self.cacheStore(r.store) { cache.storeDownloaded(cs, r.file, raw) }
                    onComplete?(r.store, r.file, try? GZip.decompress(raw))
                }
            }
            partRemaining = 0
        }
    }
}
