//
//  LocModels.swift
//  Port of LocType.getModel(kind, transformID, rotation) and the terrain-
//  conforming overload getModel(kind, rotation, heightSW, SE, NE, NW, transformID).
//
//  Caches mirror the Java: base models by id (+0x10000 when mirrored), built
//  models by (loc, kind index, rotation). Normals are computed for the modern
//  renderer instead of baking lighting.
//
//  Not yet handled (rendered as their base model): animated locs (seqID) and
//  varbit/varp overrides (overrideTypeIDs), which need the game loop and the
//  server's variable state.
//

nonisolated final class LocModels {
    private let cache: Cache
    let locs: [LocType]
    private var base: [Int: Model] = [:]
    private var built: [Int: Model] = [:]
    private let lock = NSLock()

    init(cache: Cache, locs: [LocType]) {
        self.cache = cache
        self.locs = locs
    }

    private func baseModel(_ id: Int, flip: Bool) -> Model? {
        let key = flip ? id + 0x10000 : id
        if let m = base[key] { return m }
        guard let data = try? cache.file(.models, id) else { return nil }
        let m = Model(data: data)
        if flip { m.rotateY180() }
        base[key] = m
        return m
    }

    /// LocType.getModel(kind, -1, rotation). `rotation` 0...3, or 4...7 for mirrored halves of kind-2 walls.
    func model(_ locID: Int, kind: Int, rotation: Int) -> Model? {
        guard locID >= 0, locID < locs.count else { return nil }
        let type = locs[locID]
        lock.lock(); defer { lock.unlock() }

        var source: Model?
        var key: Int
        if type.modelKinds == nil {
            guard kind == 10, let ids = type.modelIDs else { return nil }
            key = (locID << 6) + rotation
            if let m = built[key] { return m }
            let flip = type.invert != (rotation > 3)
            var parts = [Model]()
            for id in ids {
                guard let m = baseModel(id, flip: flip) else { return nil }
                parts.append(m)
            }
            source = parts.count == 1 ? parts[0] : Model(merging: parts)
        } else {
            guard let kinds = type.modelKinds, let ids = type.modelIDs, let kindIndex = kinds.firstIndex(of: kind) else { return nil }
            key = (locID << 6) + (kindIndex << 3) + rotation
            if let m = built[key] { return m }
            source = baseModel(ids[kindIndex], flip: type.invert != (rotation > 3))
        }
        guard let src = source else { return nil }

        let m = src.posable()
        // Java: while (rotation-- > 0) rotateY90(); — values 4...7 (mirrored kind-2 halves) also turn 4+ times.
        for _ in 0..<rotation { m.rotateY90() }
        if let s = type.srcColor, let d = type.dstColor { for i in 0..<min(s.count, d.count) { m.recolor(s[i], d[i]) } }
        if type.scaleX != 128 || type.scaleZ != 128 || type.scaleY != 128 { m.scale(type.scaleX, type.scaleY, type.scaleZ) }
        if type.translateX != 0 || type.translateY != 0 || type.translateZ != 0 { m.translate(type.translateX, type.translateY, type.translateZ) }
        m.calculateNormals(ambient: 64 + type.lightAmbient, attenuation: 768 + type.lightAttenuation * 5,
                           lightX: -50, lightY: -10, lightZ: -50, applyLighting: false, resetNormals: true)
        built[key] = m
        return m
    }

    /// Terrain-conforming variant: returns a fresh copy when `adjustToTerrain` is set.
    func model(_ locID: Int, kind: Int, rotation: Int, heights h: (sw: Int, se: Int, ne: Int, nw: Int)) -> Model? {
        guard let m = model(locID, kind: kind, rotation: rotation) else { return nil }
        guard locs[locID].adjustToTerrain else { return m }
        let c = m.posable()
        let ground = (h.sw + h.se + h.ne + h.nw) / 4
        for v in 0..<c.vertexCount {
            let x = c.vertexX[v], z = c.vertexZ[v]
            let hs = h.sw + (h.se - h.sw) * (x + 64) / 128
            let hn = h.nw + (h.ne - h.nw) * (x + 64) / 128
            c.vertexY[v] += hs + (hn - hs) * (z + 64) / 128 - ground
        }
        c.computeVertexNormals()
        return c
    }
}

import Foundation
