//
//  ContentView.swift
//  Thirsty_Ones_And_Stoner_Thinkers
//
//  Phase 1 harness: pick a 317 cache folder, then browse idx1 models rendered
//  through the RealityKit pipeline (Model → baked lighting → palette mesh).
//  This is a development tool; the GameShell/Game port replaces it later.
//

import SwiftUI
import RealityKit
import UniformTypeIdentifiers

@MainActor
@Observable
final class ClientState {
    var cache: Cache?
    var status = "No cache selected."
    var palette = Palette()

    func open(_ url: URL, remember: Bool) {
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            cache = try Cache(directory: url)
            status = "Cache: \(url.lastPathComponent) — \(cache!.count(.models)) models"
            if remember { CacheLocation.remember(url) }
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            cache = nil
            status = error.localizedDescription
        }
    }

    func restore() {
        if cache == nil, let url = CacheLocation.restore() { open(url, remember: false) }
    }
}

enum ViewerMode: String, CaseIterable, Identifiable {
    case play = "Play", models = "Models", npcs = "NPCs", map = "Map"
    var id: Self { self }
}

struct ContentView: View {
    @State private var state = ClientState()
    @State private var importing = false
    @State private var mode: ViewerMode = .models

    var body: some View {
        Group {
            if let cache = state.cache {
                VStack(spacing: 0) {
                    Picker("Viewer", selection: $mode) {
                        ForEach(ViewerMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 400)
                    .padding(8)
                    switch mode {
                    case .models: ModelViewer(cache: cache, palette: state.palette)
                    case .npcs: NPCViewer(cache: cache, palette: state.palette)
                    case .map: MapViewer(cache: cache, palette: state.palette)
                    case .play: PlayView(cache: cache, palette: state.palette)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    Text("Select your 317 cache folder")
                        .font(.headline)
                    Text("The folder containing main_file_cache.dat and main_file_cache.idx0…idx4.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Choose Folder…") { importing = true }
                    Text(state.status).font(.caption).foregroundStyle(.secondary)
                }
                .padding()
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { state.open(url, remember: true) }
        }
        .task { state.restore() }
    }
}

struct ModelViewer: View {
    let cache: Cache
    let palette: Palette

    @State private var modelID = 0
    @State private var mode: ShadingMode = .modern
    @State private var info = ""
    @State private var materials: MaterialLibrary?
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
                Button("◀︎") { modelID = max(0, modelID - 1) }
                TextField("Model", value: $modelID, format: .number)
                    .frame(width: 80)
                    .textFieldStyle(.roundedBorder)
                Button("▶︎") { modelID += 1 }
                Picker("Shading", selection: $mode) {
                    ForEach(ShadingMode.allCases) { Text($0.rawValue.capitalized).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 180)
                Text(info).font(.caption.monospaced())
            }
            .padding(8)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
            .padding()
        }
        .task(id: "\(modelID)/\(mode.rawValue)") { await show(modelID, mode: mode) }
    }

    private func show(_ id: Int, mode: ShadingMode) async {
        do {
            let cache = self.cache
            if materials == nil {
                let brightness = palette.brightness
                let textures = try await Task.detached { TextureSet(archive: try cache.archive(.textures), brightness: brightness) }.value
                materials = try MaterialLibrary(palette: palette, textures: textures)
            }
            // Decode + normals off the main actor; mesh upload on it.
            // Lighting preset = ObjType/LocType (64, 768, -50, -10, -50).
            let model: Model? = try await Task.detached {
                guard let data = try cache.file(.models, id) else { return nil }
                let m = Model(data: data)
                m.calculateNormals(ambient: 64, attenuation: 768, lightX: -50, lightY: -10, lightZ: -50, applyLighting: mode == .classic)
                return m
            }.value

            SceneLighting.clearModels(in: root)
            guard let model, let materials,
                  let component = try ModelMesh.component(for: model, materials: materials, mode: mode) else {
                info = "#\(id): empty / missing"
                return
            }
            let entity = Entity()
            entity.components.set(component)
            SceneLighting.receive(entity, from: root, castsShadow: mode == .modern)

            // Frame: centre on x/z, rest on the floor, normalise size to ~1.5 m.
            let b = model.bounds
            let extent = Float(max(b.max.x - b.min.x, b.max.y - b.min.y, b.max.z - b.min.z)) / ModelMesh.unitsPerMeter
            let scale = extent > 0 ? 1.5 / extent : 1
            entity.scale = .init(repeating: scale)
            let centre = ModelMesh.convert((b.min.x + b.max.x) / 2, b.max.y, (b.min.z + b.max.z) / 2) / ModelMesh.unitsPerMeter
            entity.position = -centre * scale
            root.addChild(entity)
            info = "#\(id): \(model.vertexCount) v, \(model.faceCount) f, \(model.texturedFaceCount) tex"
        } catch {
            SceneLighting.clearModels(in: root)
            info = "#\(id): \(error)"
        }
    }
}

#Preview {
    ContentView()
}
