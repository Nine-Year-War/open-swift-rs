//
//  FileStore.swift
//  Port of old_scape/.../FileStore.java — the main_file_cache.dat / .idxN
//  sector store. idx entries are 6 bytes (size:u24, sector:u24); dat sectors
//  are 520 bytes (8-byte header + 512 payload).
//
//  Read path is a faithful port. The write path (used by OnDemand to persist
//  downloaded files) is implemented too, but only used when the cache folder
//  is writable.
//

import Foundation

nonisolated final class FileStore {
    static let sectorSize = 520
    static let payloadSize = 512

    let store: Int
    let maxFileSize: Int
    private let dat: FileHandle
    private let idx: FileHandle
    private let lock = NSLock()

    init(dat: FileHandle, idx: FileHandle, store: Int, maxFileSize: Int) {
        self.dat = dat; self.idx = idx; self.store = store; self.maxFileSize = maxFileSize
    }

    private func length(_ h: FileHandle) -> UInt64 { (try? h.seekToEnd()) ?? 0 }

    private func readAt(_ h: FileHandle, _ offset: UInt64, _ count: Int) -> [UInt8]? {
        do {
            try h.seek(toOffset: offset)
            guard let d = try h.read(upToCount: count), d.count == count else { return nil }
            return [UInt8](d)
        } catch { return nil }
    }

    var fileCount: Int { lock.withLock { Int(length(idx) / 6) } }

    func read(_ file: Int) -> [UInt8]? {
        lock.withLock {
            guard let h = readAt(idx, UInt64(file) * 6, 6) else { return nil }
            let size = Int(h[0]) << 16 | Int(h[1]) << 8 | Int(h[2])
            var sector = Int(h[3]) << 16 | Int(h[4]) << 8 | Int(h[5])
            let sectorCount = Int(length(dat) / UInt64(Self.sectorSize))

            guard size <= maxFileSize, sector > 0, sector <= sectorCount else { return nil }

            var out = [UInt8](); out.reserveCapacity(size)
            var part = 0
            while out.count < size {
                guard sector != 0 else { return nil }
                let available = min(size - out.count, Self.payloadSize)
                guard let s = readAt(dat, UInt64(sector) * UInt64(Self.sectorSize), available + 8) else { return nil }
                let sectorFile = Int(s[0]) << 8 | Int(s[1])
                let sectorPart = Int(s[2]) << 8 | Int(s[3])
                let next = Int(s[4]) << 16 | Int(s[5]) << 8 | Int(s[6])
                let sectorStore = Int(s[7])
                guard sectorFile == file, sectorPart == part, sectorStore == store, next >= 0, next <= sectorCount else { return nil }
                out.append(contentsOf: s[8..<(8 + available)])
                sector = next
                part += 1
            }
            return out
        }
    }

    @discardableResult
    func write(_ data: [UInt8], file: Int) -> Bool {
        lock.withLock { write(data, file: file, overwrite: true) || write(data, file: file, overwrite: false) }
    }

    private func write(_ data: [UInt8], file: Int, overwrite: Bool) -> Bool {
        do {
            var overwrite = overwrite
            var sector: Int
            if overwrite {
                guard let h = readAt(idx, UInt64(file) * 6, 6) else { return false }
                sector = Int(h[3]) << 16 | Int(h[4]) << 8 | Int(h[5])
                guard sector > 0, sector <= Int(length(dat) / 520) else { return false }
            } else {
                sector = max(1, Int((length(dat) + 519) / 520))
            }
            let size = data.count
            try idx.seek(toOffset: UInt64(file) * 6)
            try idx.write(contentsOf: [UInt8(truncatingIfNeeded: size >> 16), UInt8(truncatingIfNeeded: size >> 8), UInt8(truncatingIfNeeded: size),
                                       UInt8(truncatingIfNeeded: sector >> 16), UInt8(truncatingIfNeeded: sector >> 8), UInt8(truncatingIfNeeded: sector)])
            var written = 0, part = 0
            while written < size {
                var next = 0
                if overwrite, let s = readAt(dat, UInt64(sector) * 520, 8) {
                    let sf = Int(s[0]) << 8 | Int(s[1]), sp = Int(s[2]) << 8 | Int(s[3])
                    next = Int(s[4]) << 16 | Int(s[5]) << 8 | Int(s[6])
                    guard sf == file, sp == part, Int(s[7]) == store, next <= Int(length(dat) / 520) else { return false }
                }
                if next == 0 {
                    overwrite = false
                    next = max(1, Int((length(dat) + 519) / 520))
                    if next == sector { next += 1 }
                }
                if size - written <= Self.payloadSize { next = 0 }
                let chunk = min(size - written, Self.payloadSize)
                let header: [UInt8] = [UInt8(truncatingIfNeeded: file >> 8), UInt8(truncatingIfNeeded: file),
                                       UInt8(truncatingIfNeeded: part >> 8), UInt8(truncatingIfNeeded: part),
                                       UInt8(truncatingIfNeeded: next >> 16), UInt8(truncatingIfNeeded: next >> 8), UInt8(truncatingIfNeeded: next),
                                       UInt8(truncatingIfNeeded: store)]
                try dat.seek(toOffset: UInt64(sector) * 520)
                try dat.write(contentsOf: header + data[written..<(written + chunk)])
                written += chunk
                sector = next
                part += 1
            }
            return true
        } catch { return false }
    }
}
