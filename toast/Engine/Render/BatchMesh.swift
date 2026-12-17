//
//  BatchMesh.swift
//  Merges many already-placed static models (scene space, client units) into a
//  single RealityKit mesh: one entity per scene chunk instead of one per loc.
//  Modern shading only. Faces are bucketed by (alpha, texture) like ModelMesh.
//

import RealityKit

@MainActor
enum BatchMesh {

    private struct Key: Hashable, Comparable {
        let alpha: Int, texture: Int
        static func < (a: Self, b: Self) -> Bool { (a.alpha, a.texture) < (b.alpha, b.texture) }
    }

    private struct Bucket {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = []
    }

    static func component(for models: [Model], library: MaterialLibrary) throws -> ModelComponent? {
        var buckets: [Key: Bucket] = [:]

        for m in models {
            guard let colors = m.faceColor else { continue }
            func p(_ v: Int) -> SIMD3<Float> { ModelMesh.convert(m.vertexX[v], m.vertexY[v], m.vertexZ[v]) }
            func vn(_ v: Int) -> SIMD3<Float> {
                guard let s = m.vertexNormal?[v] else { return SIMD3(0, 1, 0) }
                let r = ModelMesh.convert(s.x, s.y, s.z)
                let l = simd_length(r)
                return l > 0 ? r / l : SIMD3(0, 1, 0)
            }
            for f in 0..<m.faceCount {
                let alpha = m.faceAlpha?[f] ?? 0
                if alpha >= 255 { continue }
                let a = m.faceVertexA[f], b = m.faceVertexB[f], c = m.faceVertexC[f]
                guard a < m.vertexCount, b < m.vertexCount, c < m.vertexCount else { continue }
                let info = m.faceInfo?[f] ?? 0
                let pa = p(a), pb = p(b), pc = p(c)

                var texture = -1
                var uv: [SIMD2<Float>]
                let t = info >> 2
                if info & 2 == 2, t < m.texturedFaceCount, library.hasTexture(colors[f]),
                   m.texturedVertexA[t] < m.vertexCount, m.texturedVertexB[t] < m.vertexCount, m.texturedVertexC[t] < m.vertexCount {
                    texture = colors[f]
                    uv = ModelMesh.textureUVs(p: p(m.texturedVertexA[t]), m: p(m.texturedVertexB[t]), n: p(m.texturedVertexC[t]), vertices: [pa, pb, pc])
                } else {
                    let q = Palette.uv(info & 2 == 2 ? 64 : colors[f])
                    let u = SIMD2<Float>(q.x, 1 - q.y)
                    uv = [u, u, u]
                }

                var n: [SIMD3<Float>]
                if info & 1 == 1 || m.vertexNormal == nil {
                    let fnv = simd_cross(pb - pa, pc - pa)
                    let l = simd_length(fnv)
                    let fn = l > 0 ? fnv / l : SIMD3<Float>(0, 1, 0)
                    n = [fn, fn, fn]
                } else {
                    n = [vn(a), vn(b), vn(c)]
                }

                // Mutate in place: copying a bucket out and back in copies its arrays on every face (quadratic).
                let key = Key(alpha: alpha, texture: texture)
                let unit = ModelMesh.unitsPerMeter
                buckets[key, default: Bucket()].positions.append(contentsOf: [pa / unit, pb / unit, pc / unit])
                buckets[key, default: Bucket()].normals.append(contentsOf: n)
                buckets[key, default: Bucket()].uvs.append(contentsOf: uv)
            }
        }
        guard !buckets.isEmpty else { return nil }

        let keys = buckets.keys.sorted()
        var positions = [SIMD3<Float>](), normals = [SIMD3<Float>](), uvs = [SIMD2<Float>]()
        var faceMaterials = [UInt32]()
        for (i, k) in keys.enumerated() {
            let b = buckets[k]!
            positions += b.positions; normals += b.normals; uvs += b.uvs
            faceMaterials += Array(repeating: UInt32(i), count: b.positions.count / 3)
        }
        var desc = MeshDescriptor(name: "batch")
        desc.positions = MeshBuffer(positions)
        desc.normals = MeshBuffer(normals)
        desc.textureCoordinates = MeshBuffer(uvs)
        desc.primitives = .triangles((0..<UInt32(positions.count)).map { $0 })
        desc.materials = .perFace(faceMaterials)
        let mesh = try MeshResource.generate(from: [desc])
        return ModelComponent(mesh: mesh, materials: keys.map {
            library.material(alpha: $0.alpha, texture: $0.texture >= 0 ? $0.texture : nil, mode: .modern)
        })
    }
}
