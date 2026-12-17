//
//  NPCViewer.swift
//  Development harness: builds an NPC the way NPCType.getSequencedModel does
//  (merge models, recolour, label groups, pose, scale) and plays its stand
//  animation through DynamicModelMesh at the original 20 ms client cycle.
//

import SwiftUI
import RealityKit

/// Everything the NPC viewer needs from the cache, loaded once off the main actor.
nonisolated final class NPCAssets: Sendable {
    let config: ConfigStore
    let frames: FrameStore
    init(cache: Cache) throws {
        config = try ConfigStore(archive: try cache.archive(.config))
        frames = try FrameStore(cache: cache)
    }
}

/// Builds the unposed NPC model (NPCType.getSequencedModel before the transform step).
nonisolated func makeRestModel(_ npc: NPCType, cache: Cache) -> Model? {
    guard let ids = npc.modelIDs, !ids.isEmpty else { return nil }
    var parts = [Model]()
    for id in ids {
        guard let data = try? cache.file(.models, id) else { return nil }   // original: wait for OnDemand
        parts.append(Model(data: data))
    }
    let model = parts.count == 1 ? parts[0] : Model(merging: parts)
    if let src = npc.colorSrc, let dst = npc.colorDst {
        for i in 0..<min(src.count, dst.count) { model.recolor(src[i], dst[i]) }
    }
    model.createLabelReferences()
    return model
}

nonisolated func pose(_ rest: Model, _ npc: NPCType, frame: SeqTransform?) -> Model {
    let m = rest.posable()
    m.applyTransform(frame)
    if npc.scaleXY != 128 || npc.scaleZ != 128 { m.scale(npc.scaleXY, npc.scaleXY, npc.scaleZ) }
    m.computeVertexNormals()
    return m
}

struct NPCViewer: View {
    let cache: Cache
    let palette: Palette

    @State private var npcID = 1
    @State private var info = "Loading definitions…"
    @State private var assets: NPCAssets?
    @State private var library: MaterialLibrary?
    @State private var root = Entity()

    var body: some View {
        ZStack(alignment: .bottom) {
            RealityView { content in
                content.add(root)
                await SceneLighting.install(in: root)
                let camera = Entity(components: PerspectiveCameraComponent())
                camera.look(at: [0, 0.75, 0], from: [0, 1.4, 3], relativeTo: nil)
                content.add(camera)
            }
            .realityViewCameraControls(.orbit)

            HStack {
                Button("◀︎") { npcID = max(0, npcID - 1) }
                TextField("NPC", value: $npcID, format: .number)
                    .frame(width: 80)
                    .textFieldStyle(.roundedBorder)
                Button("▶︎") { npcID += 1 }
                Text(info).font(.caption.monospaced())
            }
            .padding(8)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
            .padding()
        }
        .task(id: npcID) { await play(npcID) }
    }

    private func play(_ id: Int) async {
        do {
            let cache = self.cache
            if assets == nil {
                assets = try await Task.detached { try NPCAssets(cache: cache) }.value
            }
            if library == nil {
                let brightness = palette.brightness
                let textures = try await Task.detached { TextureSet(archive: try cache.archive(.textures), brightness: brightness) }.value
                library = try MaterialLibrary(palette: palette, textures: textures)
            }
            guard let assets, let library else { return }
            SceneLighting.clearModels(in: root)
            guard id >= 0, id < assets.config.npcs.count else { info = "#\(id): out of range"; return }
            let npc = assets.config.npcs[id]
            let seq = npc.seqStandID >= 0 && npc.seqStandID < assets.config.seqs.count ? assets.config.seqs[npc.seqStandID] : nil

            let firstFrame = seq.flatMap { assets.frames.transform($0.transformIDs[0]) }
            guard let (rest, firstPose) = await Task.detached(operation: { () -> (Model, Model)? in
                guard let rest = makeRestModel(npc, cache: cache) else { return nil }
                return (rest, pose(rest, npc, frame: firstFrame))
            }).value else {
                info = "#\(id) \(npc.name ?? "-"): no models"
                return
            }

            guard let dynamic = try DynamicModelMesh(rest: firstPose, library: library) else { info = "#\(id): empty"; return }
            let entity = Entity()
            entity.components.set(ModelComponent(mesh: dynamic.resource, materials: dynamic.materials))
            SceneLighting.receive(entity, from: root, castsShadow: true)

            // Frame on the rest pose so the camera doesn't jump while animating.
            let b = firstPose.bounds
            let extent = Float(max(b.max.x - b.min.x, b.max.y - b.min.y, b.max.z - b.min.z)) / ModelMesh.unitsPerMeter
            let scale = extent > 0 ? 1.5 / extent : 1
            entity.scale = .init(repeating: scale)
            let centre = ModelMesh.convert((b.min.x + b.max.x) / 2, b.max.y, (b.min.z + b.max.z) / 2) / ModelMesh.unitsPerMeter
            entity.position = -centre * scale
            root.addChild(entity)

            let frameCount = seq?.frameCount ?? 1
            info = "#\(id) \(npc.name ?? "-"): stand seq \(npc.seqStandID), \(frameCount) frames"
            guard let seq, frameCount > 1 else { return }

            // Playback: each frame lasts frameDuration client cycles of 20 ms (SeqType.frameDuration).
            var frame = 0
            while !Task.isCancelled {
                let transform = assets.frames.transform(seq.transformIDs[frame])
                let cycles = max(seq.frameDuration[frame], transform?.delay ?? 1, 1)
                let posed = await Task.detached { pose(rest, npc, frame: transform) }.value
                dynamic.update(posed)
                try await Task.sleep(for: .milliseconds(cycles * 20))
                frame += 1
                if frame >= frameCount {
                    frame = seq.loopFrameCount >= 0 && seq.loopFrameCount < frameCount ? seq.loopFrameCount : 0
                }
            }
        } catch is CancellationError {
        } catch {
            info = "#\(id): \(error)"
        }
    }
}
