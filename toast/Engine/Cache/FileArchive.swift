//
//  FileArchive.swift
//  Port of old_scape/.../FileArchive.java — the ".jag" archive container used by
//  idx0 (title, config, interface, media, versionlist, textures, wordenc, sounds).
//

nonisolated final class FileArchive {

    struct Entry { let hash: Int32; let inflatedSize: Int; let deflatedSize: Int; let offset: Int }

    private let data: [UInt8]
    /// `true` when the whole archive was compressed as one bzip2 stream (entries stored raw).
    private let unpacked: Bool
    let entries: [Entry]

    init(_ src: [UInt8]) throws {
        var buffer = Buffer(src)
        let unpackedSize = buffer.read24()
        let packedSize = buffer.read24()

        if packedSize != unpackedSize {
            data = try BZip2.decompress(src, offset: 6, length: packedSize, expectedSize: unpackedSize)
            buffer = Buffer(data)
            unpacked = true
        } else {
            data = src
            unpacked = false
        }

        let count = buffer.readU16()
        var offset = buffer.position + count * 10
        var list = [Entry]()
        list.reserveCapacity(count)
        for _ in 0..<count {
            let hash = Int32(truncatingIfNeeded: buffer.read32())
            let inflated = buffer.read24()
            let deflated = buffer.read24()
            list.append(Entry(hash: hash, inflatedSize: inflated, deflatedSize: deflated, offset: offset))
            offset += deflated
        }
        entries = list
    }

    /// Jagex name hash: uppercase, `h = h * 61 + c - 32` with 32-bit wrap.
    static func hash(_ name: String) -> Int32 {
        var h: Int32 = 0
        for scalar in name.uppercased().unicodeScalars { h = h &* 61 &+ Int32(scalar.value) &- 32 }
        return h
    }

    func read(_ name: String) throws -> [UInt8]? {
        let h = Self.hash(name)
        guard let e = entries.first(where: { $0.hash == h }) else { return nil }
        if unpacked {
            return Array(data[e.offset..<(e.offset + e.inflatedSize)])
        }
        return try BZip2.decompress(data, offset: e.offset, length: e.deflatedSize, expectedSize: e.inflatedSize)
    }
}
