//
//  Cache.swift
//  Replaces the cache half of Signlink.java (findcachedir / cache_dat / cache_idx[5]).
//
//  The original client scans hard-coded Windows paths for ".file_store_32".
//  On Apple platforms we are sandboxed, so the user picks a cache folder once and
//  we persist a security-scoped bookmark. Game content is never bundled with the
//  app: it is read from the user's own cache at runtime.
//

import Foundation

nonisolated final class Cache {

    /// idx0 archive ids, as used by Game.java (`loadArchive(1, "title screen", "title", ...)` etc).
    enum Archive: Int, CaseIterable {
        case title = 1, config, interface, media, versionlist, textures, wordenc, sounds
    }

    /// On-demand stores (idx1...idx4). Contents are gzip-compressed.
    enum Store: Int { case models = 1, anims, midi, maps }

    enum Error: Swift.Error, LocalizedError {
        case missing(String), unreadable(String)
        var errorDescription: String? {
            switch self {
            case .missing(let f): "Cache file missing: \(f)"
            case .unreadable(let f): "Cache entry unreadable: \(f)"
            }
        }
    }

    let directory: URL
    let stores: [FileStore]          // index 0...4
    private let handles: [FileHandle]

    init(directory: URL, writable: Bool = false) throws {
        self.directory = directory
        func open(_ name: String) throws -> FileHandle {
            let url = directory.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: url.path) else { throw Error.missing(name) }
            return writable ? try FileHandle(forUpdating: url) : try FileHandle(forReadingFrom: url)
        }
        let dat = try open("main_file_cache.dat")
        var hs = [dat]
        var ss = [FileStore]()
        for i in 0..<5 {
            let idx = try open("main_file_cache.idx\(i)")
            hs.append(idx)
            // Game.java uses new FileStore(500000, ...). DEVIATION: idx0 archives may exceed
            // that in caches packed by newer tools (this cache's config is 534,000 bytes), and
            // the original would then re-download from the server. Allow the format's u24 limit.
            ss.append(FileStore(dat: dat, idx: idx, store: i + 1, maxFileSize: i == 0 ? 0xFF_FFFF : 500_000))
        }
        stores = ss
        handles = hs
    }

    deinit { handles.forEach { try? $0.close() } }

    func archive(_ a: Archive) throws -> FileArchive {
        guard let raw = stores[0].read(a.rawValue) else { throw Error.unreadable("idx0/\(a)") }
        return try FileArchive(raw)
    }

    // MARK: Download overlay
    //
    // The Java writes OnDemand downloads back into main_file_cache.dat. The user-selected
    // cache folder is read-only under the sandbox, so downloads go to an overlay folder in
    // the app's own storage (<overlay>/<store>/<file>, raw: gzip + 2-byte version), which
    // takes precedence over the cache, like a rewritten cache entry would.

    /// Overlay folder for downloaded files; nil disables writes (read-only use, tests).
    var overlay: URL?

    static func defaultOverlay() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let url = base.appendingPathComponent("OnDemand", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func overlayURL(_ store: Store, _ id: Int) -> URL? {
        overlay?.appendingPathComponent("\(store.rawValue)/\(id)")
    }

    /// Raw stored bytes (gzip + version trailer), overlay first.
    func rawFile(_ store: Store, _ id: Int) -> [UInt8]? {
        if let url = overlayURL(store, id), let d = FileManager.default.contents(atPath: url.path), !d.isEmpty { return [UInt8](d) }
        guard let raw = stores[store.rawValue].read(id), !raw.isEmpty else { return nil }
        return raw
    }

    /// Persists a downloaded file (OnDemand: filestores[store + 1].write).
    func storeDownloaded(_ store: Store, _ id: Int, _ raw: [UInt8]) {
        guard let url = overlayURL(store, id) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(raw).write(to: url, options: .atomic)
    }

    /// Reads and gunzips an on-demand file. `nil` if absent (the original would then request it from the update server).
    func file(_ store: Store, _ id: Int) throws -> [UInt8]? {
        guard let raw = rawFile(store, id) else { return nil }
        return try GZip.decompress(raw)
    }

    func count(_ store: Store) -> Int { stores[store.rawValue].fileCount }
}

// MARK: - Bookmark persistence

@MainActor
enum CacheLocation {
    private static let key = "cache.bookmark"

    static func remember(_ url: URL) {
        #if os(macOS)
        let options: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
        #else
        let options: URL.BookmarkCreationOptions = []
        #endif
        if let data = try? url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func restore() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        #if os(macOS)
        let options: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #else
        let options: URL.BookmarkResolutionOptions = []
        #endif
        guard let url = try? URL(resolvingBookmarkData: data, options: options, relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        if stale { remember(url) }
        return url
    }
}
