//
//  DynamicModelMesh.swift
//  Animated models on RealityKit's LowLevelMesh (modern shading).
//
//  The face layout (bucket order, materials, indices) is fixed when the mesh is
//  created from a rest-pose model. Each new pose, a Model produced by
//  `posable()` + applyTransform(s) + computeVertexNormals(), rewrites only the
//  vertex buffer in place, so playing an animation never rebuilds a MeshResource.
//
//  Textured-face UVs are recomputed from the posed PMN vertices every update,
//  as Draw3D does in view space each frame.
//
//  Known limitation: faces are bucketed by their rest-pose alpha. Animations that
//  change alpha (SeqSkeleton.Op.alpha) do not yet change opacity on screen.
//

import Metal
import RealityKit

@MainActor
final class DynamicModelMesh {

    private struct Vertex {
        var px: Float, py: Float, pz: Float
        var nx: Float, ny: Float, nz: Float
        var u: Float, v: Float
    }

    private struct BucketKey: Hashable, Comparable {
        let alpha: Int, texture: Int
        static func < (a: Self, b: Self) -> Bool { (a.alpha, a.texture) < (b.alpha, b.texture) }
    }

    let mesh: LowLevelMesh
    let resource: MeshResource
    let materials: [any RealityKit.Material]
    /// Face ids in GPU order; corners are 3 consecutive vertices.
    private let faceOrder: [Int]
    /// For each GPU face: textured (true) or palette colour.
    private let faceTextured: [Bool]
    private let partRanges: [(indexOffset: Int, count: Int, material: Int)]

    init?(rest model: Model, library: MaterialLibrary) throws {
        guard let colors = model.faceColor, model.faceCount > 0 else { return nil }

        var buckets: [BucketKey: [Int]] = [:]
        for f in 0..<model.faceCount {
            let alpha = model.faceAlpha?[f] ?? 0
            if alpha >= 255 { continue }
            let info = model.faceInfo?[f] ?? 0
            var texture = -1
            if info & 2 == 2, Self.textureAxis(model, info) != nil, library.hasTexture(colors[f]) { texture = colors[f] }
            buckets[BucketKey(alpha: alpha, texture: texture), default: []].append(f)
        }
        guard !buckets.isEmpty else { return nil }

        let keys = buckets.keys.sorted()
        var order = [Int](), textured = [Bool](), parts = [(indexOffset: Int, count: Int, material: Int)]()
        for (i, k) in keys.enumerated() {
            let faces = buckets[k]!
            parts.append((order.count * 3 * MemoryLayout<UInt32>.stride, faces.count * 3, i))
            order += faces
            textured += Array(repeating: k.texture >= 0, count: faces.count)
        }
        faceOrder = order
        faceTextured = textured
        partRanges = parts
        materials = keys.map { library.material(alpha: $0.alpha, texture: $0.texture >= 0 ? $0.texture : nil, mode: .modern) }

        let vertexCount = order.count * 3
        var desc = LowLevelMesh.Descriptor()
        desc.vertexCapacity = vertexCount
        desc.indexCapacity = vertexCount
        desc.indexType = .uint32
        desc.vertexAttributes = [
            .init(semantic: .position, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.px)!),
            .init(semantic: .normal, format: .float3, offset: MemoryLayout<Vertex>.offset(of: \.nx)!),
            .init(semantic: .uv0, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.u)!),
        ]
        desc.vertexLayouts = [.init(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)]
        mesh = try LowLevelMesh(descriptor: desc)

        mesh.withUnsafeMutableIndices { raw in
            let idx = raw.bindMemory(to: UInt32.self)
            for i in 0..<vertexCount { idx[i] = UInt32(i) }
        }
        Self.write(model, into: mesh, faceOrder: order, faceTextured: textured, parts: parts)
        resource = try MeshResource(from: mesh)
    }

    /// Uploads a posed model. Must share topology with the rest model (same faces/vertex ids).
    func update(_ posed: Model) {
        Self.write(posed, into: mesh, faceOrder: faceOrder, faceTextured: faceTextured, parts: partRanges)
    }

    private static func write(_ m: Model, into mesh: LowLevelMesh, faceOrder: [Int], faceTextured: [Bool],
                              parts partRanges: [(indexOffset: Int, count: Int, material: Int)]) {
        let unit = ModelMesh.unitsPerMeter
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo

        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let out = raw.bindMemory(to: Vertex.self)
            for (gi, f) in faceOrder.enumerated() {
                let a = m.faceVertexA[f], b = m.faceVertexB[f], c = m.faceVertexC[f]
                let p = [a, b, c].map { ModelMesh.convert(m.vertexX[$0], m.vertexY[$0], m.vertexZ[$0]) }
                let info = m.faceInfo?[f] ?? 0

                var normals: [SIMD3<Float>]
                if info & 1 == 1 || m.vertexNormal == nil {
                    let n = simd_cross(p[1] - p[0], p[2] - p[0])
                    let l = simd_length(n)
                    let fn = l > 0 ? n / l : SIMD3<Float>(0, 1, 0)
                    normals = [fn, fn, fn]
                } else {
                    normals = [a, b, c].map { v in
                        let s = m.vertexNormal![v]
                        let r = ModelMesh.convert(s.x, s.y, s.z)
                        let l = simd_length(r)
                        return l > 0 ? r / l : SIMD3<Float>(0, 1, 0)
                    }
                }

                var uvs: [SIMD2<Float>]
                if faceTextured[gi], let (tp, tm, tn) = textureAxis(m, info) {
                    uvs = ModelMesh.textureUVs(p: ModelMesh.convert(m.vertexX[tp], m.vertexY[tp], m.vertexZ[tp]),
                                               m: ModelMesh.convert(m.vertexX[tm], m.vertexY[tm], m.vertexZ[tm]),
                                               n: ModelMesh.convert(m.vertexX[tn], m.vertexY[tn], m.vertexZ[tn]),
                                               vertices: p)
                } else {
                    let color = info & 2 == 2 ? 64 : (m.faceColor?[f] ?? 64)   // missing texture → grey
                    let q = Palette.uv(color)
                    let uv = SIMD2<Float>(q.x, 1 - q.y)
                    uvs = [uv, uv, uv]
                }

                for k in 0..<3 {
                    let pos = p[k] / unit
                    lo = pointwiseMin(lo, pos); hi = pointwiseMax(hi, pos)
                    out[gi * 3 + k] = Vertex(px: pos.x, py: pos.y, pz: pos.z,
                                             nx: normals[k].x, ny: normals[k].y, nz: normals[k].z,
                                             u: uvs[k].x, v: uvs[k].y)
                }
            }
        }

        let bounds = BoundingBox(min: lo, max: hi)
        mesh.parts.replaceAll(partRanges.map {
            LowLevelMesh.Part(indexOffset: $0.indexOffset, indexCount: $0.count, topology: .triangle, materialIndex: $0.material, bounds: bounds)
        })
    }

    private static func textureAxis(_ m: Model, _ info: Int) -> (Int, Int, Int)? {
        let t = info >> 2
        guard t < m.texturedFaceCount else { return nil }
        let p = m.texturedVertexA[t], q = m.texturedVertexB[t], r = m.texturedVertexC[t]
        guard p < m.vertexCount, q < m.vertexCount, r < m.vertexCount else { return nil }
        return (p, q, r)
    }
}
