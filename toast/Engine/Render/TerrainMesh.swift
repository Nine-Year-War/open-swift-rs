//
//  TerrainMesh.swift
//  Converts TerrainBuilder triangles into RealityKit meshes (modern shading).
//
//  The 104×104 scene is split into 8×8 chunks of 13×13 tiles so RealityKit can
//  frustum-cull and the game can rebuild a chunk when the server changes tiles.
//  Faces are bucketed by texture (palette atlas = -1) per chunk.
//

import RealityKit

@MainActor
enum TerrainMesh {
    static let chunkTiles = 13

    /// One entity per non-empty chunk, positioned in scene space (tile (0,0) SW corner = origin).
    static func entities(for triangles: [TerrainTriangle], library: MaterialLibrary) throws -> [Entity] {
        let tileUnits = 128
        var chunks: [Int: [TerrainTriangle]] = [:]
        for t in triangles {
            let cx = min(t.tileP.x / tileUnits / chunkTiles, 7), cz = min(t.tileP.z / tileUnits / chunkTiles, 7)
            chunks[cx * 8 + cz, default: []].append(t)
        }

        var out = [Entity]()
        for key in chunks.keys.sorted() {
            let tris = chunks[key]!
            var byTexture: [Int: [TerrainTriangle]] = [:]
            for t in tris { byTexture[t.texture >= 0 && library.hasTexture(t.texture) ? t.texture : -1, default: []].append(t) }
            let textures = byTexture.keys.sorted()

            var positions = [SIMD3<Float>](), normals = [SIMD3<Float>](), uvs = [SIMD2<Float>]()
            var indices = [UInt32](), faceMaterials = [UInt32]()
            positions.reserveCapacity(tris.count * 3)

            func p(_ v: SIMD3<Int>) -> SIMD3<Float> { ModelMesh.convert(v.x, v.y, v.z) / ModelMesh.unitsPerMeter }
            func n(_ v: SIMD3<Float>) -> SIMD3<Float> { SIMD3(v.x, -v.y, -v.z) }

            for (mi, texture) in textures.enumerated() {
                for t in byTexture[texture]! {
                    let base = UInt32(positions.count)
                    positions += [p(t.a), p(t.b), p(t.c)]
                    normals += [n(t.na), n(t.nb), n(t.nc)]
                    if texture >= 0 {
                        uvs += ModelMesh.textureUVs(p: ModelMesh.convert(t.tileP.x, t.tileP.y, t.tileP.z),
                                                    m: ModelMesh.convert(t.tileM.x, t.tileM.y, t.tileM.z),
                                                    n: ModelMesh.convert(t.tileN.x, t.tileN.y, t.tileN.z),
                                                    vertices: [t.a, t.b, t.c].map { ModelMesh.convert($0.x, $0.y, $0.z) })
                    } else {
                        let q = Palette.uv(t.color)
                        let uv = SIMD2<Float>(q.x, 1 - q.y)
                        uvs += [uv, uv, uv]
                    }
                    indices += [base, base + 1, base + 2]
                    faceMaterials.append(UInt32(mi))
                }
            }

            var desc = MeshDescriptor(name: "terrain-\(key)")
            desc.positions = MeshBuffer(positions)
            desc.normals = MeshBuffer(normals)
            desc.textureCoordinates = MeshBuffer(uvs)
            desc.primitives = .triangles(indices)
            desc.materials = .perFace(faceMaterials)
            let mesh = try MeshResource.generate(from: [desc])
            let materials = textures.map { library.material(alpha: 0, texture: $0 >= 0 ? $0 : nil, mode: .modern) }
            let entity = Entity()
            entity.name = "terrain-\(key)"
            entity.components.set(ModelComponent(mesh: mesh, materials: materials))
            out.append(entity)
        }
        return out
    }
}
