//
//  MapViewer.swift
//  Development harness: builds the 104×104 scene around an absolute tile
//  position exactly as Game.java positions it (sceneBaseTile = (zone - 6) * 8),
//  then renders all four levels of terrain through TerrainMesh.
//

import SwiftUI
import RealityKit

struct MapViewer: View {
    let cache: Cache
    let palette: Palette
    /// When set (Play tab), the scene follows this absolute tile instead of the text fields.
    var follow: SIMD2<Int>? = nil
    /// Extra content placed in scene space (players/NPCs), attached under the terrain node.
    var overlay: Entity? = nil
    /// Receives each built landscape (ground heights for entities).
    var onLandscape: ((Landscape) -> Void)? = nil
    /// Tap on the ground → scene tile (0...103). Enables tap targets on terrain.
    var onTileTap: ((_ tileX: Int, _ tileZ: Int) -> Void)? = nil

    @State private var tileX = 3222
    @State private var tileZ = 3218
    @State private var info = "Loading…"
    @State private var library: MaterialLibrary?
    @State private var config: ConfigStore?
    @State private var locModels: LocModels?
    @State private var showObjects = true
    @State private var index: MapIndex?
    @State private var root = Entity()
    @State private var terrain = Entity()

    var body: some View {
        ZStack(alignment: .bottom) {
            RealityView { content in
                content.add(root)
                await SceneLighting.install(in: root, previewFloor: false, shadowDistance: 120)
                root.addChild(terrain)
                let camera = Entity(components: PerspectiveCameraComponent(near: 0.1, far: 500, fieldOfViewInDegrees: 60))
                camera.look(at: [0, 0, 0], from: [-30, 45, 60], relativeTo: nil)
                content.add(camera)
            }
            .realityViewCameraControls(.orbit)
            .gesture(SpatialTapGesture().targetedToAnyEntity().onEnded { value in
                guard let onTileTap else { return }
                // Cast against the terrain chunks' collision shapes (macOS/iOS: 2D tap location).
                let hits = value.hitTest(point: value.location, in: .local)
                guard let hit = hits.first(where: { $0.entity.name.hasPrefix("terrain-") }) else { return }
                // Terrain-local coordinates are client scene units / 128 with z flipped.
                let local = terrain.convert(position: hit.position, from: nil)
                let tx = Int(local.x.rounded(.down)), tz = Int((-local.z).rounded(.down))
                if (0..<Landscape.size).contains(tx), (0..<Landscape.size).contains(tz) { onTileTap(tx, tz) }
            })

            HStack {
                if follow == nil {
                    Text("Tile")
                    TextField("X", value: $tileX, format: .number.grouping(.never)).frame(width: 70).textFieldStyle(.roundedBorder)
                    TextField("Z", value: $tileZ, format: .number.grouping(.never)).frame(width: 70).textFieldStyle(.roundedBorder)
                }
                Toggle("Objects", isOn: $showObjects)
                Text(info).font(.caption.monospaced())
            }
            .padding(8)
            .background(.regularMaterial, in: .rect(cornerRadius: 8))
            .padding()
        }
        .task(id: "\(follow?.x ?? tileX),\(follow?.y ?? tileZ),\(showObjects)") { await build() }
    }

    private func build() async {
        do {
            let cache = self.cache
            if library == nil {
                let brightness = palette.brightness
                let textures = try await Task.detached { TextureSet(archive: try cache.archive(.textures), brightness: brightness) }.value
                library = try MaterialLibrary(palette: palette, textures: textures)
            }
            if config == nil || index == nil {
                let (c, i) = try await Task.detached { (try ConfigStore(archive: try cache.archive(.config)), try MapIndex(cache: cache)) }.value
                config = c; index = i
                locModels = LocModels(cache: cache, locs: c.locs)
            }
            guard let library, let config, let index, let locModels else { return }
            let floors = config.floors
            let withObjects = showObjects

            // Game.java: sceneCenterZone = tile >> 3; sceneBaseTile = (sceneCenterZone - 6) * 8.
            let tx = follow?.x ?? tileX, tz = follow?.y ?? tileZ
            let baseX = ((tx >> 3) - 6) * 8, baseZ = ((tz >> 3) - 6) * 8
            let t0 = Date()
            let (levels, objects, land) = await Task.detached { () -> ([[TerrainTriangle]], [PlacedLoc], Landscape) in
                let land = Landscape(baseTileX: baseX, baseTileZ: baseZ)
                let locFiles = land.load(cache: cache, index: index)
                let terrain = (0..<Landscape.levels).map { TerrainBuilder.build(land, level: $0, floors: floors) }
                let objects = withObjects ? SceneObjects.place(land, locFiles: locFiles, models: locModels) : []
                SceneObjects.applyCollision(land, locFiles: locFiles, locs: locModels.locs)
                return (terrain, objects, land)
            }.value
            onLandscape?(land)

            terrain.children.removeAll()
            var total = 0
            for (level, tris) in levels.enumerated() where !tris.isEmpty {
                let levelEntity = Entity()
                levelEntity.name = "level-\(level)"
                for chunk in try TerrainMesh.entities(for: tris, library: library) {
                    SceneLighting.receive(chunk, from: root, castsShadow: true)
                    levelEntity.addChild(chunk)
                    if onTileTap != nil, let mesh = chunk.components[ModelComponent.self]?.mesh {
                        // Tap targets: static collision shapes generated from the chunk mesh.
                        Task {
                            if let shape = try? await ShapeResource.generateStaticMesh(from: mesh) {
                                chunk.components.set(CollisionComponent(shapes: [shape], isStatic: true))
                                chunk.components.set(InputTargetComponent())
                            }
                        }
                    }
                }
                terrain.addChild(levelEntity)
                total += tris.count
            }
            // Objects: one batched mesh per (level, 13×13-tile chunk).
            var groups: [Int: [Model]] = [:]
            for o in objects {
                let key = (o.level * 8 + min(o.tileX / TerrainMesh.chunkTiles, 7)) * 8 + min(o.tileZ / TerrainMesh.chunkTiles, 7)
                groups[key, default: []].append(o.model)
            }
            for (key, group) in groups {
                guard let component = try BatchMesh.component(for: group, library: library) else { continue }
                let e = Entity()
                e.name = "objects-\(key)"
                e.components.set(component)
                SceneLighting.receive(e, from: root, castsShadow: true)
                terrain.addChild(e)
            }

            if let overlay { terrain.addChild(overlay) }

            // Centre the scene on the origin (tile 52,52 of the 104×104 scene).
            terrain.position = [-52, 0, 52]
            info = "base \(baseX),\(baseZ): \(total) terrain tris, \(objects.count) objects, \(Int(Date().timeIntervalSince(t0) * 1000)) ms"
        } catch {
            info = "\(error)"
        }
    }
}
