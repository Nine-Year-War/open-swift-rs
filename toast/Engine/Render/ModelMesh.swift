//
//  ModelMesh.swift
//  Replaces Model.draw / Draw3D triangle fillers with a RealityKit mesh.
//
//  Shading modes:
//
//  .modern (default, per project decision)
//    - PhysicallyBasedMaterial lit by RealityKit (directional light, IBL, shadows).
//    - Normals come from Model.calculateNormals(applyLighting: false): smooth
//      (summed vertex normals) for Gouraud faces, face normal for flat faces
//      (faceInfo bit 0), so the original's smooth/flat intent is preserved.
//    - Untextured faces: base colour = unlit HSL16 colour sampled from the
//      palette texture (used as a colour atlas).
//    - Textured faces (faceInfo & 2): texture id in faceColor, UVs from the
//      face's PMN texture triangle (texturedVertexA/B/C), same mapping as
//      Draw3D.fillTexturedTriangle.
//
//  .classic (debug comparison only)
//    - Lighting baked on the CPU by Model.applyLighting, rendered UNLIT.
//
//  Faces are bucketed by (alpha, texture) → one submesh/material per bucket.
//
//  Coordinates: client (x east, y down, z north, 128/tile) → RealityKit
//  (x, -y, -z) / 128. That's a proper rotation, so winding and cross-product
//  normals carry over unchanged.
//

import Metal
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import RealityKit

enum ShadingMode: String, CaseIterable, Identifiable {
    case modern, classic
    var id: Self { self }
}

#if canImport(AppKit)
typealias PlatformColor = NSColor
#else
typealias PlatformColor = UIColor
#endif

/// Owns GPU resources shared by every model: the HSL palette atlas and the 50 world textures.
@MainActor
final class MaterialLibrary {
    private let paletteResource: TextureResource
    private var textureResources: [Int: (color: TextureResource, mask: TextureResource?)] = [:]
    private var cache: [String: any RealityKit.Material] = [:]
    let textures: TextureSet?

    init(palette: Palette, textures: TextureSet?) throws {
        guard let image = palette.makeImage() else { throw CocoaError(.featureUnsupported) }
        paletteResource = try TextureResource(image: image, options: .init(semantic: .color))
        self.textures = textures
    }

    private static func sampler(wrapU: Bool, wrapV: Bool) -> MaterialParameters.Texture.Sampler {
        let s = MTLSamplerDescriptor()
        s.minFilter = .nearest
        s.magFilter = .nearest
        s.mipFilter = .notMipmapped
        s.sAddressMode = wrapU ? .repeat : .clampToEdge
        s.tAddressMode = wrapV ? .repeat : .clampToEdge
        return .init(s)
    }

    func hasTexture(_ id: Int) -> Bool { textures?[id] != nil }

    private func resources(for id: Int) -> (color: TextureResource, mask: TextureResource?)? {
        if let r = textureResources[id] { return r }
        guard let textures, let t = textures[id], let image = textures.makeImage(id),
              let color = try? TextureResource(image: image, options: .init(semantic: .color)) else { return nil }
        var mask: TextureResource?
        if t.translucent {
            // Opacity mask: alpha replicated into RGB so it reads the same whichever channel RealityKit samples.
            var px = [UInt8](repeating: 255, count: t.size * t.size * 4)
            for i in 0..<(t.size * t.size) { let a = t.rgba[i * 4 + 3]; px[i * 4] = a; px[i * 4 + 1] = a; px[i * 4 + 2] = a }
            if let provider = CGDataProvider(data: Data(px) as CFData),
               let img = CGImage(width: t.size, height: t.size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: t.size * 4,
                                 space: CGColorSpace(name: CGColorSpace.linearGray) ?? CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                 provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                ?? CGImage(width: t.size, height: t.size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: t.size * 4,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) {
                mask = try? TextureResource(image: img, options: .init(semantic: .raw))
            }
        }
        textureResources[id] = (color, mask)
        return (color, mask)
    }

    /// - Parameters:
    ///   - alpha: client alpha, 0 = opaque … 255 = invisible.
    ///   - texture: world texture id, or nil for the palette atlas.
    func material(alpha: Int, texture: Int?, mode: ShadingMode) -> any RealityKit.Material {
        let key = "\(mode.rawValue)/\(alpha)/\(texture ?? -1)"
        if let m = cache[key] { return m }
        let opacity = Float(255 - alpha) / 255
        let white = PlatformColor(white: 1, alpha: 1)

        let base: MaterialParameters.Texture
        var mask: MaterialParameters.Texture?
        if let texture, let r = resources(for: texture) {
            // Draw3D clamps U (curU 0...16256) and wraps V (curV & 0x3F80).
            base = .init(r.color, sampler: Self.sampler(wrapU: false, wrapV: true))
            mask = r.mask.map { .init($0, sampler: Self.sampler(wrapU: false, wrapV: true)) }
        } else {
            base = .init(paletteResource, sampler: Self.sampler(wrapU: false, wrapV: false))
        }

        let result: any RealityKit.Material
        switch mode {
        case .modern:
            var m = PhysicallyBasedMaterial()
            m.baseColor = .init(tint: white, texture: base)
            m.roughness = 0.9
            m.metallic = 0.0
            m.specular = 0.1
            m.faceCulling = .none   // winding not yet verified per entity type
            if let mask {
                m.blending = .transparent(opacity: .init(scale: opacity, texture: mask))
                m.opacityThreshold = 0.5
            } else if alpha > 0 {
                m.blending = .transparent(opacity: .init(floatLiteral: opacity))
            }
            result = m
        case .classic:
            var m = UnlitMaterial()
            m.color = .init(tint: white, texture: base)
            m.faceCulling = .none
            if let mask {
                m.blending = .transparent(opacity: .init(scale: opacity, texture: mask))
                m.opacityThreshold = 0.5
            } else if alpha > 0 {
                m.blending = .transparent(opacity: .init(floatLiteral: opacity))
            }
            result = m
        }
        cache[key] = result
        return result
    }
}

@MainActor
enum ModelMesh {

    static let unitsPerMeter: Float = 128

    /// Client → RealityKit axis conversion (no scale).
    @inline(__always)
    static func convert(_ x: Int, _ y: Int, _ z: Int) -> SIMD3<Float> { SIMD3(Float(x), -Float(y), -Float(z)) }

    private struct BucketKey: Hashable, Comparable {
        let alpha: Int, texture: Int   // texture -1 = palette
        static func < (a: Self, b: Self) -> Bool { (a.alpha, a.texture) < (b.alpha, b.texture) }
    }

    /// Builds a ModelComponent.
    /// - `.modern`: call `calculateNormals(..., applyLighting: false)` first (normals required).
    /// - `.classic`: call `calculateNormals(..., applyLighting: true)` first (baked colours required).
    static func component(for model: Model, materials: MaterialLibrary, mode: ShadingMode) throws -> ModelComponent? {
        guard let baseColors = model.faceColor else { return nil }
        if mode == .modern && model.vertexNormal == nil { return nil }
        if mode == .classic && model.faceColorA == nil { return nil }

        var buckets: [BucketKey: [Int]] = [:]
        for f in 0..<model.faceCount {
            let alpha = model.faceAlpha?[f] ?? 0
            if alpha >= 255 { continue }
            if model.faceColorC?[f] == -2 { continue }        // hidden-face sentinel (later revisions)
            let info = model.faceInfo?[f] ?? 0
            var texture = -1
            if info & 2 == 2, textureAxis(model, info) != nil, materials.hasTexture(baseColors[f]) { texture = baseColors[f] }
            buckets[BucketKey(alpha: alpha, texture: texture), default: []].append(f)
        }
        guard !buckets.isEmpty else { return nil }

        let keys = buckets.keys.sorted()
        var positions = [SIMD3<Float>](), normals = [SIMD3<Float>](), uvs = [SIMD2<Float>]()
        var indices = [UInt32](), faceMaterials = [UInt32]()
        positions.reserveCapacity(model.faceCount * 3)

        func point(_ v: Int) -> SIMD3<Float> { convert(model.vertexX[v], model.vertexY[v], model.vertexZ[v]) }
        func paletteUV(_ hsl: Int) -> SIMD2<Float> { let p = Palette.uv(hsl); return SIMD2(p.x, 1 - p.y) }

        for (materialIndex, key) in keys.enumerated() {
            for f in buckets[key]! {
                let a = model.faceVertexA[f], b = model.faceVertexB[f], c = model.faceVertexC[f]
                let info = model.faceInfo?[f] ?? 0
                let type = info & 3
                let base = UInt32(positions.count)
                positions += [point(a) / unitsPerMeter, point(b) / unitsPerMeter, point(c) / unitsPerMeter]
                indices += [base, base + 1, base + 2]
                faceMaterials.append(UInt32(materialIndex))

                if key.texture >= 0, let (p, m, n) = textureAxis(model, info) {
                    uvs += textureUVs(p: point(p), m: point(m), n: point(n), vertices: [point(a), point(b), point(c)])
                } else {
                    switch mode {
                    case .modern:
                        let color = type >= 2 ? fallbackColor(materials, baseColors[f]) : baseColors[f]
                        uvs += [paletteUV(color), paletteUV(color), paletteUV(color)]
                    case .classic:
                        let ca = model.faceColorA!, cb = model.faceColorB ?? ca, cc = model.faceColorC ?? ca
                        let colors: (Int, Int, Int)
                        switch type {
                        case 1:  colors = (ca[f], ca[f], ca[f])
                        case 2:  colors = (greyShade(ca[f]), greyShade(cb[f]), greyShade(cc[f]))
                        case 3:  colors = (greyShade(ca[f]), greyShade(ca[f]), greyShade(ca[f]))
                        default: colors = (ca[f], cb[f], cc[f])
                        }
                        uvs += [paletteUV(colors.0), paletteUV(colors.1), paletteUV(colors.2)]
                    }
                }

                if mode == .modern {
                    if type & 1 == 1 {
                        let nrm = faceNormal(model, a, b, c)
                        normals += [nrm, nrm, nrm]
                    } else {
                        normals += [vertexNormal(model, a), vertexNormal(model, b), vertexNormal(model, c)]
                    }
                }
            }
        }

        var desc = MeshDescriptor(name: "model")
        desc.positions = MeshBuffer(positions)
        desc.textureCoordinates = MeshBuffer(uvs)
        if mode == .modern { desc.normals = MeshBuffer(normals) }
        desc.primitives = .triangles(indices)
        desc.materials = .perFace(faceMaterials)
        let mesh = try MeshResource.generate(from: [desc])
        let mats = keys.map { materials.material(alpha: $0.alpha, texture: $0.texture >= 0 ? $0.texture : nil, mode: mode) }
        return ModelComponent(mesh: mesh, materials: mats)
    }

    /// PMN vertex indices for a textured face, validated.
    private static func textureAxis(_ m: Model, _ info: Int) -> (Int, Int, Int)? {
        let t = info >> 2
        guard t < m.texturedFaceCount else { return nil }
        let p = m.texturedVertexA[t], q = m.texturedVertexB[t], r = m.texturedVertexC[t]
        guard p < m.vertexCount, q < m.vertexCount, r < m.vertexCount else { return nil }
        return (p, q, r)
    }

    /// Texture coordinates from the PMN triangle: decompose (X - P) into
    /// u·(M - P) + v·(N - P) + w·normal. U spans P→M, V spans P→N, one texture per unit.
    /// RealityKit's V axis points up and the texture's row 0 is at the top, hence 1 - v.
    static func textureUVs(p: SIMD3<Float>, m: SIMD3<Float>, n: SIMD3<Float>, vertices: [SIMD3<Float>]) -> [SIMD2<Float>] {
        let e1 = m - p, e2 = n - p
        let normal = simd_cross(e1, e2)
        let uAxis = simd_cross(e2, normal), vAxis = simd_cross(normal, e1)
        let uDen = simd_dot(uAxis, e1), vDen = simd_dot(vAxis, e2)
        guard abs(uDen) > 1e-6, abs(vDen) > 1e-6 else { return vertices.map { _ in .zero } }
        return vertices.map { x in
            let d = x - p
            return SIMD2(simd_dot(uAxis, d) / uDen, 1 - simd_dot(vAxis, d) / vDen)
        }
    }

    private static func vertexNormal(_ m: Model, _ v: Int) -> SIMD3<Float> {
        let n = m.vertexNormal![v]
        let r = convert(n.x, n.y, n.z)
        let len = simd_length(r)
        return len > 0 ? r / len : SIMD3(0, 1, 0)
    }

    private static func faceNormal(_ m: Model, _ a: Int, _ b: Int, _ c: Int) -> SIMD3<Float> {
        let pa = convert(m.vertexX[a], m.vertexY[a], m.vertexZ[a])
        let pb = convert(m.vertexX[b], m.vertexY[b], m.vertexZ[b])
        let pc = convert(m.vertexX[c], m.vertexY[c], m.vertexZ[c])
        let n = simd_cross(pb - pa, pc - pa)
        let len = simd_length(n)
        return len > 0 ? n / len : SIMD3(0, 1, 0)
    }

    /// Textured face whose texture or PMN data is missing: neutral grey.
    private static func fallbackColor(_ materials: MaterialLibrary, _ textureID: Int) -> Int { 64 }
    private static func greyShade(_ s: Int) -> Int { min(max(127 - s, 2), 126) }
}
