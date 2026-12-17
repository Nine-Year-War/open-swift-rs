//
//  PlayerModels.swift
//  Port of PlayerEntity.getSequencedModel + IdkType.getModel + ObjType.getWornModel.
//
//  Appearance slots (PlayerEntity.appearances[12]):
//    0           → nothing
//    256...511   → identity kit (IdkType id + 256): body parts
//    512...      → worn item (ObjType id + 512)
//    slot 0 == 65535 → transmogrified into an NPC (handled by the NPC path)
//
//  The merged, recoloured, labelled rest model is cached by appearance hash
//  (LRU of 260 in the Java). Posing returns a fresh copy with normals for the
//  modern renderer. Hand overrides (SeqType.rightHandOverride/leftHandOverride)
//  swap slot 5/3 and alter the cache key exactly as the Java does.
//

import Foundation

nonisolated final class PlayerModels {
    private let cache: Cache
    private let config: ConfigStore
    private let frames: FrameStore
    private var rest: [Int64: Model] = [:]
    private var order: [Int64] = []
    private let capacity = 260
    private let lock = NSLock()

    init(cache: Cache, config: ConfigStore, frames: FrameStore) {
        self.cache = cache; self.config = config; self.frames = frames
    }

    private func load(_ id: Int) -> Model? {
        guard id >= 0, let data = try? cache.file(.models, id) else { return nil }
        return Model(data: data)
    }

    /// IdkType.getModel
    private func kitModel(_ kit: IdkType) -> Model? {
        guard let ids = kit.modelIDs, !ids.isEmpty else { return nil }
        let parts = ids.compactMap(load)
        guard parts.count == ids.count else { return nil }
        let m = parts.count == 1 ? parts[0] : Model(merging: parts)
        for i in 0..<min(6, kit.colorSrc.count) where kit.colorSrc[i] != 0 { m.recolor(kit.colorSrc[i], kit.colorDst[i]) }
        return m
    }

    /// ObjType.getWornModel
    private func wornModel(_ obj: ObjType, gender: Int) -> Model? {
        let (m0, m1, m2) = gender == 1 ? (obj.femaleModelID0, obj.femaleModelID1, obj.femaleModelID2)
                                       : (obj.maleModelID0, obj.maleModelID1, obj.maleModelID2)
        guard m0 != -1, var model = load(m0) else { return nil }
        if m1 != -1 {
            let extra = (m2 != -1 ? [m1, m2] : [m1]).compactMap(load)
            model = Model(merging: [model] + extra)
        }
        let offset = gender == 1 ? obj.femaleOffsetY : obj.maleOffsetY
        if offset != 0 { model.translate(0, offset, 0) }
        if let s = obj.srcColor, let d = obj.dstColor { for i in 0..<min(s.count, d.count) { model.recolor(s[i], d[i]) } }
        return model
    }

    /// The posed model for this cycle, or nil while parts are missing (the original waits for OnDemand).
    func model(for p: PlayerEntity) -> Model? {
        guard p.visible else { return nil }
        let seqs = config.seqs
        var hash = p.appearanceHashcode
        var primary: SeqTransform?, secondary: SeqTransform?
        var mask: [Int]?
        var rightHand = -1, leftHand = -1

        if p.primarySeqID >= 0, p.primarySeqID < seqs.count, p.primarySeqDelay == 0 {
            let seq = seqs[p.primarySeqID]
            primary = frames.transform(seq.transformIDs[min(p.primarySeqFrame, seq.transformIDs.count - 1)])
            mask = seq.mask
            if p.secondarySeqID >= 0, p.secondarySeqID < seqs.count, p.secondarySeqID != p.seqStandID {
                let s = seqs[p.secondarySeqID]
                secondary = frames.transform(s.transformIDs[min(p.secondarySeqFrame, s.transformIDs.count - 1)])
            }
            if seq.rightHandOverride >= 0 { rightHand = seq.rightHandOverride; hash += Int64(rightHand - p.appearances[5]) << 8 }
            if seq.leftHandOverride >= 0 { leftHand = seq.leftHandOverride; hash += Int64(leftHand - p.appearances[3]) << 16 }
        } else if p.secondarySeqID >= 0, p.secondarySeqID < seqs.count {
            let s = seqs[p.secondarySeqID]
            primary = frames.transform(s.transformIDs[min(p.secondarySeqFrame, s.transformIDs.count - 1)])
        }

        guard let base = restModel(p, hash: hash, leftHand: leftHand, rightHand: rightHand) else { return nil }
        let posed = base.posable()
        if primary != nil && secondary != nil { posed.applyTransforms(primary: primary, secondary: secondary, mask: mask) }
        else { posed.applyTransform(primary) }
        posed.computeVertexNormals()
        return posed
    }

    private func restModel(_ p: PlayerEntity, hash: Int64, leftHand: Int, rightHand: Int) -> Model? {
        lock.lock(); defer { lock.unlock() }
        if let m = rest[hash] { return m }

        var parts = [Model]()
        for part in 0..<12 {
            var value = p.appearances[part]
            if leftHand >= 0 && part == 3 { value = leftHand }
            if rightHand >= 0 && part == 5 { value = rightHand }
            if value >= 256 && value < 512 {
                let kit = value - 256
                guard kit < config.idks.count else { continue }
                if let m = kitModel(config.idks[kit]) { parts.append(m) } else if config.idks[kit].modelIDs != nil { return nil }
            } else if value >= 512 {
                let obj = value - 512
                guard obj < config.objs.count else { continue }
                if let m = wornModel(config.objs[obj], gender: p.gender) { parts.append(m) }
            }
        }
        guard !parts.isEmpty else { return nil }
        let model = Model(merging: parts)
        for part in 0..<5 where p.colors[part] != 0 {
            let table = PlayerDesign.partColors[part]
            model.recolor(table[0], table[p.colors[part]])
            if part == 1 { model.recolor(PlayerDesign.hairColors[0], PlayerDesign.hairColors[p.colors[part]]) }
        }
        model.createLabelReferences()

        rest[hash] = model
        order.append(hash)
        if order.count > capacity { rest[order.removeFirst()] = nil }
        return model
    }
}
