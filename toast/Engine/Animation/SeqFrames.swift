//
//  SeqFrames.swift
//  Ports of SeqSkeleton.java and SeqTransform.java.
//
//  Frame ids are global (SeqType.transformIDs). versionlist/anim_index maps each
//  frame id to the idx2 file containing it; one idx2 file holds every frame
//  that shares a skeleton. OnDemand.getSeqFrameCount() == anim_index entries.
//

import Foundation

nonisolated final class SeqSkeleton {
    enum Op: Int { case base = 0, translate = 1, rotate = 2, scale = 3, alpha = 5 }

    let baseTypes: [Int]
    let baseLabels: [[Int]]

    init(_ b: Buffer) {
        let n = b.readU8()
        baseTypes = (0..<n).map { _ in b.readU8() }
        baseLabels = (0..<n).map { _ in (0..<b.readU8()).map { _ in b.readU8() } }
    }
}

nonisolated final class SeqTransform {
    let skeleton: SeqSkeleton
    /// Delay in client cycles (as decoded; SeqType.frameDuration normally takes precedence).
    let delay: Int
    let bases: [Int]
    let x: [Int], y: [Int], z: [Int]

    init(skeleton: SeqSkeleton, delay: Int, bases: [Int], x: [Int], y: [Int], z: [Int]) {
        self.skeleton = skeleton; self.delay = delay; self.bases = bases; self.x = x; self.y = y; self.z = z
    }

    var length: Int { bases.count }

    /// SeqTransform.unpack: decodes every frame in one idx2 file. Returns [frameID: transform].
    static func unpack(_ src: [UInt8]) -> [Int: SeqTransform] {
        let offsets = Buffer(src); offsets.position = src.count - 8
        let header = Buffer(src), tran1 = Buffer(src), tran2 = Buffer(src), del = Buffer(src), skel = Buffer(src)
        var offset = 0
        header.position = offset; offset += offsets.readU16() + 2
        tran1.position = offset;  offset += offsets.readU16()
        tran2.position = offset;  offset += offsets.readU16()
        del.position = offset;    offset += offsets.readU16()
        skel.position = offset
        let skeleton = SeqSkeleton(skel)

        var out = [Int: SeqTransform]()
        let frameCount = header.readU16()
        for _ in 0..<frameCount {
            let id = header.readU16()
            let delay = del.readU8()
            let baseCount = header.readU8()
            var bases = [Int](), xs = [Int](), ys = [Int](), zs = [Int]()
            var lastBase = -1
            for base in 0..<baseCount {
                let flags = tran1.readU8()
                if flags <= 0 { continue }
                if skeleton.baseTypes[base] != SeqSkeleton.Op.base.rawValue {
                    // Insert the nearest skipped origin base so rotations/scales pivot correctly.
                    var cur = base - 1
                    while cur > lastBase {
                        if skeleton.baseTypes[cur] == SeqSkeleton.Op.base.rawValue {
                            bases.append(cur); xs.append(0); ys.append(0); zs.append(0)
                            break
                        }
                        cur -= 1
                    }
                }
                bases.append(base)
                let def = skeleton.baseTypes[base] == SeqSkeleton.Op.scale.rawValue ? 128 : 0
                xs.append(flags & 1 != 0 ? tran2.readSmart() : def)
                ys.append(flags & 2 != 0 ? tran2.readSmart() : def)
                zs.append(flags & 4 != 0 ? tran2.readSmart() : def)
                lastBase = base
            }
            out[id] = SeqTransform(skeleton: skeleton, delay: delay, bases: bases, x: xs, y: ys, z: zs)
        }
        return out
    }
}

/// Loads idx2 animation files on demand and caches decoded frames.
/// Thread-safe: decoding may run off the main actor.
///
/// The Java client prefetches every idx2 file whose versionlist "anim_index"
/// entry is non-zero (Game.java: `if (animIndex[i] != 0) request(1, i)`) and
/// unpacks them all into one global frame table; anim_index is NOT a
/// frame → file map. To stay lazy (iOS memory), we instead scan each file's
/// frame-id header once at startup to build frame → file, then decode whole
/// files on first use. DEVIATION: files whose anim_index entry is 0 are still
/// indexed, so no animation the cache contains is skipped.
nonisolated final class FrameStore {
    private let cache: Cache
    /// Size of the global frame table (OnDemand.getSeqFrameCount).
    let frameCount: Int
    private var frameToFile: [Int: Int] = [:]
    private var frames: [Int: SeqTransform] = [:]
    private var loadedFiles = Set<Int>()
    private let lock = NSLock()
    /// Files the original client would not prefetch (anim_index entry == 0).
    private(set) var filesNotPrefetchedByOriginal = 0

    init(cache: Cache) throws {
        self.cache = cache
        guard let index = try cache.archive(.versionlist).read("anim_index") else { throw ConfigError.missing("anim_index") }
        frameCount = index.count / 2
        let flags = Buffer(index)
        let flagValues = (0..<frameCount).map { _ in flags.readU16() }

        for file in 0..<cache.count(.anims) {
            guard let data = try? cache.file(.anims, file), data.count >= 8 else { continue }
            if file < flagValues.count, flagValues[file] == 0 { filesNotPrefetchedByOriginal += 1 }
            // Header section starts at 0: u16 frameCount, then per frame (u16 id, u8 baseCount).
            let header = Buffer(data)
            let n = header.readU16()
            for _ in 0..<n {
                let id = header.readU16()
                _ = header.readU8()
                frameToFile[id] = file
            }
        }
    }

    var indexedFrames: Int { frameToFile.count }

    /// SeqTransform.get(id), loading its file if needed. nil when the cache has no such frame
    /// (the original would leave it null until OnDemand delivered it).
    func transform(_ id: Int) -> SeqTransform? {
        guard id >= 0 else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let t = frames[id] { return t }
        guard let file = frameToFile[id], !loadedFiles.contains(file) else { return nil }
        loadedFiles.insert(file)
        guard let data = try? cache.file(.anims, file) else { return nil }
        frames.merge(SeqTransform.unpack(data)) { _, new in new }
        return frames[id]
    }
}
