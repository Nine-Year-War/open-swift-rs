//
//  EntityRenderer.swift
//  Draws players and NPCs from WorldState in RealityKit.
//
//  - One entity per visible player/NPC, keyed by slot.
//  - Mesh topology is fixed per "rest key" (player appearance hash incl. hand
//    overrides; NPC type id). A key change rebuilds the DynamicModelMesh; a new
//    animation frame only rewrites its vertex buffer.
//  - Position: scene units → RealityKit (x, -groundY, -z) / 128; ground height is
//    Landscape.heightAt (Game.getHeightmapY), so models stand on the terrain.
//  - Facing: client yaw θ (2048/turn) rotates x' = x·cosθ + z·sinθ, z' = z·cosθ − x·sinθ.
//    After the (x, -y, -z) axis flip that is a RealityKit Y rotation of −θ.
//

import RealityKit

@MainActor
final class EntityRenderer {
    let root = Entity()
    private let library: MaterialLibrary
    private let config: ConfigStore
    private let frames: FrameStore
    private let playerModels: PlayerModels
    private let cache: Cache
    private var npcRest: [Int: Model] = [:]

    private struct Slot {
        let entity: Entity
        let mesh: DynamicModelMesh
        let restKey: Int64
        var frameKey: Int64
    }
    private var slots: [Int: Slot] = [:]   // key: players = id, npcs = 0x10000 + id

    init(cache: Cache, config: ConfigStore, frames: FrameStore, library: MaterialLibrary) {
        self.cache = cache; self.config = config; self.frames = frames; self.library = library
        playerModels = PlayerModels(cache: cache, config: config, frames: frames)
        root.name = "entities"
    }

    /// Call once per client cycle (or per rendered frame) after the world has been updated.
    func update(world: WorldState, land: Landscape?) {
        var seen = Set<Int>()

        // Players (local first).
        for i in -1..<world.playerCount {
            let id = i == -1 ? WorldState.localPlayerIndex : world.playerIDs[i]
            guard let p = world.players[id], p.visible else { continue }
            let key = id
            seen.insert(key)
            let frameKey = Self.frameKey(p) ^ (p.appearanceHashcode &* 31)
            // Topology only changes with appearance or a hand-override item (same key as PlayerModels' cache).
            var restKey = p.appearanceHashcode
            if p.primarySeqID >= 0, p.primarySeqID < config.seqs.count, p.primarySeqDelay == 0 {
                let s = config.seqs[p.primarySeqID]
                if s.rightHandOverride >= 0 { restKey += Int64(s.rightHandOverride - p.appearances[5]) << 8 }
                if s.leftHandOverride >= 0 { restKey += Int64(s.leftHandOverride - p.appearances[3]) << 16 }
            }
            place(key: key, entity: p, level: world.currentLevel, land: land, restKey: restKey, frameKey: frameKey) {
                self.playerModels.model(for: p)
            }
        }

        // NPCs.
        for i in 0..<world.npcCount {
            let id = world.npcIDs[i]
            guard let n = world.npcs[id], n.typeID >= 0, n.typeID < config.npcs.count else { continue }
            let key = 0x10000 + id
            seen.insert(key)
            place(key: key, entity: n, level: world.currentLevel, land: land, restKey: Int64(n.typeID), frameKey: Self.frameKey(n)) {
                self.npcModel(n)
            }
        }

        for (key, slot) in slots where !seen.contains(key) {
            slot.entity.removeFromParent()
            slots[key] = nil
        }
    }

    private static func frameKey(_ e: PathingEntity) -> Int64 {
        Int64(e.primarySeqID & 0xFFFF) << 40 | Int64(e.primarySeqFrame & 0xFF) << 32 | Int64(e.primarySeqDelay == 0 ? 1 : 0) << 31
            | Int64(e.secondarySeqID & 0xFFFF) << 8 | Int64(e.secondarySeqFrame & 0xFF)
    }

    private func place(key: Int, entity e: PathingEntity, level: Int, land: Landscape?, restKey: Int64, frameKey: Int64, build: () -> Model?) {
        var slot = slots[key]
        if slot == nil || slot!.restKey != restKey {
            slot?.entity.removeFromParent()
            guard let posed = build(), let mesh = try? DynamicModelMesh(rest: posed, library: library) else { slots[key] = nil; return }
            let entity = Entity()
            entity.components.set(ModelComponent(mesh: mesh.resource, materials: mesh.materials))
            entity.components.set(DynamicLightShadowComponent(castsShadow: true))
            root.addChild(entity)
            slot = Slot(entity: entity, mesh: mesh, restKey: restKey, frameKey: frameKey)
        } else if slot!.frameKey != frameKey, let posed = build() {
            slot!.mesh.update(posed)
            slot!.frameKey = frameKey
        }
        guard let s = slot else { return }
        slots[key] = s

        let ground = land?.heightAt(level: level, sceneX: e.x, sceneZ: e.z) ?? 0
        s.entity.position = ModelMesh.convert(e.x, ground, e.z) / ModelMesh.unitsPerMeter
        s.entity.orientation = simd_quatf(angle: -Float(e.yaw) * 2 * .pi / 2048, axis: [0, 1, 0])
    }

    /// NPCEntity.getModel → NPCType.getSequencedModel(secondary, primary, mask).
    private func npcModel(_ n: NPCEntity) -> Model? {
        let type = config.npcs[n.typeID]
        if npcRest[n.typeID] == nil { npcRest[n.typeID] = makeRestModel(type, cache: cache) }
        guard let rest = npcRest[n.typeID] else { return nil }
        let seqs = config.seqs
        var primary: SeqTransform?, secondary: SeqTransform?, mask: [Int]?
        if n.primarySeqID >= 0, n.primarySeqID < seqs.count, n.primarySeqDelay == 0 {
            let s = seqs[n.primarySeqID]
            primary = frames.transform(s.transformIDs[min(n.primarySeqFrame, s.transformIDs.count - 1)])
            mask = s.mask
            if n.secondarySeqID >= 0, n.secondarySeqID < seqs.count, n.secondarySeqID != n.seqStandID {
                let s2 = seqs[n.secondarySeqID]
                secondary = frames.transform(s2.transformIDs[min(n.secondarySeqFrame, s2.transformIDs.count - 1)])
            }
        } else if n.secondarySeqID >= 0, n.secondarySeqID < seqs.count {
            let s = seqs[n.secondarySeqID]
            primary = frames.transform(s.transformIDs[min(n.secondarySeqFrame, s.transformIDs.count - 1)])
        }
        let m = rest.posable()
        if primary != nil && secondary != nil { m.applyTransforms(primary: primary, secondary: secondary, mask: mask) }
        else { m.applyTransform(primary) }
        if type.scaleXY != 128 || type.scaleZ != 128 { m.scale(type.scaleXY, type.scaleXY, type.scaleZ) }
        m.computeVertexNormals()
        return m
    }
}
