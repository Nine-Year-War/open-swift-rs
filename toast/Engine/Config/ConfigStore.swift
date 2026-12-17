//
//  ConfigStore.swift
//  Replaces the static `unpack(FileArchive)` + `get(id)` pattern of the Java
//  *Type classes with one value that owns every decoded definition.
//
//  Two storage layouts in the config archive:
//   - stream: "<name>.dat" = u16 count, then records back to back
//             (varp, varbit, flo, idk, spotanim, seq)
//   - indexed: "<name>.dat" + "<name>.idx" (u16 count, u16 size per record),
//             records start at offset 2 (loc, obj, npc)
//
//  The Java client decodes loc/obj/npc lazily through small LRU caches
//  (20/10/20 entries). Decoding them all up front costs a few MB and lets us
//  validate every record against its idx boundary at load time. Lazy access
//  remains possible later if memory on iOS calls for it.
//

nonisolated final class ConfigStore {
    let varps: [VarpType]
    let varbits: [VarbitType]
    let floors: [FloType]
    let idks: [IdkType]
    let spotAnims: [SpotAnimType]
    let seqs: [SeqType]
    let locs: [LocType]
    let objs: [ObjType]
    let npcs: [NPCType]

    /// Non-fatal findings from validation (e.g. trailing bytes), for diagnostics.
    private(set) var warnings: [String] = []

    init(archive: FileArchive, lowmem: Bool = false) throws {
        var warnings = [String]()

        func file(_ name: String) throws -> Buffer {
            guard let bytes = try archive.read(name) else { throw ConfigError.missing(name) }
            return Buffer(bytes)
        }

        func stream<T>(_ name: String, _ decode: (Buffer, Int) throws -> T) throws -> [T] {
            let b = try file("\(name).dat")
            let count = b.readU16()
            var out = [T]()
            out.reserveCapacity(count)
            for id in 0..<count { out.append(try decode(b, id)) }
            if b.position != b.data.count {
                warnings.append("\(name).dat: \(b.data.count - b.position) trailing bytes after \(count) records")
            }
            return out
        }

        func indexed<T>(_ name: String, _ decode: (Buffer, Int) throws -> T) throws -> [T] {
            let dat = try file("\(name).dat"), idx = try file("\(name).idx")
            let count = idx.readU16()
            var out = [T]()
            out.reserveCapacity(count)
            var offset = 2
            for id in 0..<count {
                let size = idx.readU16()
                dat.position = offset
                out.append(try decode(dat, id))
                if dat.position != offset + size {
                    throw ConfigError.boundary(type: name, id: id, expected: offset + size, actual: dat.position)
                }
                offset += size
            }
            return out
        }

        varps = try stream("varp") { try VarpType($0, id: $1) }
        varbits = try stream("varbit") { try VarbitType($0, id: $1) }
        floors = try stream("flo") { try FloType($0, id: $1) }
        idks = try stream("idk") { try IdkType($0, id: $1) }
        spotAnims = try stream("spotanim") { try SpotAnimType($0, id: $1) }
        seqs = try stream("seq") { try SeqType($0, id: $1) }
        locs = try indexed("loc") { try LocType($0, id: $1, lowmem: lowmem) }
        objs = try indexed("obj") { try ObjType($0, id: $1) }
        npcs = try indexed("npc") { try NPCType($0, id: $1) }
        self.warnings = warnings
    }
}
