//
//  Model.swift
//  Port of the data half of old_scape/.../Model.java: header parsing (unpack),
//  decoding (Model(int id)), normals and lighting (calculateNormals / applyLighting).
//
//  Deliberately NOT ported: the software projection/raster path (draw, drawFace,
//  drawNearClippedFace, the depth/priority bucket sort). RealityKit takes over
//  projection, clipping and depth; see ModelMesh.swift.
//
//  Coordinate system is left as the client's: +x east, +y DOWN, +z north,
//  128 units per tile. Conversion to RealityKit space happens in ModelMesh.
//

nonisolated final class Model {

    // MARK: Header (Model.Header / Model.unpack)

    struct Header {
        let data: [UInt8]
        let vertexCount: Int, faceCount: Int, texturedFaceCount: Int
        let vertexFlagsOffset: Int, vertexXOffset: Int, vertexYOffset: Int, vertexZOffset: Int, vertexLabelsOffset: Int
        let faceVerticesOffset: Int, faceOrientationsOffset: Int, faceColorsOffset: Int, faceInfosOffset: Int
        let facePrioritiesOffset: Int, faceAlphasOffset: Int, faceLabelsOffset: Int, faceTextureAxisOffset: Int

        init(_ src: [UInt8]) {
            let b = Buffer(src)
            b.position = src.count - 18
            vertexCount = b.readU16()
            faceCount = b.readU16()
            texturedFaceCount = b.readU8()
            let hasInfo = b.readU8(), priority = b.readU8(), hasAlpha = b.readU8()
            let hasFaceLabels = b.readU8(), hasVertexLabels = b.readU8()
            let lenX = b.readU16(), lenY = b.readU16(), lenZ = b.readU16(), lenFaceVertices = b.readU16()

            var o = 0
            vertexFlagsOffset = o;       o += vertexCount
            faceOrientationsOffset = o;  o += faceCount
            if priority == 255 { facePrioritiesOffset = o; o += faceCount } else { facePrioritiesOffset = -priority - 1 }
            if hasFaceLabels == 1 { faceLabelsOffset = o; o += faceCount } else { faceLabelsOffset = -1 }
            if hasInfo == 1 { faceInfosOffset = o; o += faceCount } else { faceInfosOffset = -1 }
            if hasVertexLabels == 1 { vertexLabelsOffset = o; o += vertexCount } else { vertexLabelsOffset = -1 }
            if hasAlpha == 1 { faceAlphasOffset = o; o += faceCount } else { faceAlphasOffset = -1 }
            faceVerticesOffset = o;      o += lenFaceVertices
            faceColorsOffset = o;        o += faceCount * 2
            faceTextureAxisOffset = o;   o += texturedFaceCount * 6
            vertexXOffset = o;           o += lenX
            vertexYOffset = o;           o += lenY
            vertexZOffset = o
            data = src
        }
    }

    // MARK: Geometry

    var vertexCount: Int
    var vertexX: [Int], vertexY: [Int], vertexZ: [Int]
    var vertexLabel: [Int]?

    var faceCount: Int
    var faceVertexA: [Int], faceVertexB: [Int], faceVertexC: [Int]
    /// HSL16 base colour, or texture id for textured faces.
    var faceColor: [Int]?
    /// Per-face info: bit0 = flat shaded, bit1 = textured, bits 2+ = textured-face (PMN) index.
    var faceInfo: [Int]?
    var facePriority: [Int]?
    var priority = 0
    /// 0 opaque … 255 invisible.
    var faceAlpha: [Int]?
    var faceLabel: [Int]?

    var texturedFaceCount: Int
    var texturedVertexA: [Int], texturedVertexB: [Int], texturedVertexC: [Int]

    /// Lit per-vertex HSL16 (or shade 0...127 for textured faces). Filled by `calculateNormals`.
    var faceColorA: [Int]?, faceColorB: [Int]?, faceColorC: [Int]?

    // Normals (VertexNormal: summed x,y,z and contributing face count w)
    struct VertexNormal { var x = 0, y = 0, z = 0, w = 0 }
    var vertexNormal: [VertexNormal]?

    /// Label groups built by createLabelReferences (vertex/face ids per skeleton label).
    var labelVertices: [[Int]]?
    var labelFaces: [[Int]]?

    /// Empty model, filled in by the merge/copy initialisers.
    init(empty: Void) {
        vertexCount = 0; faceCount = 0; texturedFaceCount = 0
        vertexX = []; vertexY = []; vertexZ = []
        faceVertexA = []; faceVertexB = []; faceVertexC = []
        texturedVertexA = []; texturedVertexB = []; texturedVertexC = []
    }

    // MARK: Decode (Model(int id))

    init(header h: Header) {
        vertexCount = h.vertexCount
        faceCount = h.faceCount
        texturedFaceCount = h.texturedFaceCount
        vertexX = .init(repeating: 0, count: vertexCount)
        vertexY = vertexX; vertexZ = vertexX
        faceVertexA = .init(repeating: 0, count: faceCount)
        faceVertexB = faceVertexA; faceVertexC = faceVertexA
        texturedVertexA = .init(repeating: 0, count: texturedFaceCount)
        texturedVertexB = texturedVertexA; texturedVertexC = texturedVertexA

        let zeroV = [Int](repeating: 0, count: vertexCount), zeroF = [Int](repeating: 0, count: faceCount)
        if h.vertexLabelsOffset >= 0 { vertexLabel = zeroV }
        if h.faceInfosOffset >= 0 { faceInfo = zeroF }
        if h.facePrioritiesOffset >= 0 { facePriority = zeroF } else { priority = -h.facePrioritiesOffset - 1 }
        if h.faceAlphasOffset >= 0 { faceAlpha = zeroF }
        if h.faceLabelsOffset >= 0 { faceLabel = zeroF }
        var colors = zeroF

        let b0 = Buffer(h.data), b1 = Buffer(h.data), b2 = Buffer(h.data), b3 = Buffer(h.data), b4 = Buffer(h.data)

        // Vertices: delta-coded smarts gated by per-vertex flags.
        b0.position = h.vertexFlagsOffset
        b1.position = h.vertexXOffset
        b2.position = h.vertexYOffset
        b3.position = h.vertexZOffset
        b4.position = h.vertexLabelsOffset
        var x = 0, y = 0, z = 0
        for v in 0..<vertexCount {
            let flags = b0.readU8()
            if flags & 1 != 0 { x += b1.readSmart() }
            if flags & 2 != 0 { y += b2.readSmart() }
            if flags & 4 != 0 { z += b3.readSmart() }
            vertexX[v] = x; vertexY[v] = y; vertexZ[v] = z
            if vertexLabel != nil { vertexLabel![v] = b4.readU8() }
        }

        // Face attributes
        b0.position = h.faceColorsOffset
        b1.position = h.faceInfosOffset
        b2.position = h.facePrioritiesOffset
        b3.position = h.faceAlphasOffset
        b4.position = h.faceLabelsOffset
        for f in 0..<faceCount {
            colors[f] = b0.readU16()
            if faceInfo != nil { faceInfo![f] = b1.readU8() }
            if facePriority != nil { facePriority![f] = b2.readU8() }
            if faceAlpha != nil { faceAlpha![f] = b3.readU8() }
            if faceLabel != nil { faceLabel![f] = b4.readU8() }
        }
        faceColor = colors

        // Face indices: strip-like compression keyed by orientation 1...4.
        b0.position = h.faceVerticesOffset
        b1.position = h.faceOrientationsOffset
        var a = 0, b = 0, c = 0, last = 0
        for f in 0..<faceCount {
            switch b1.readU8() {
            case 1:
                a = b0.readSmart() + last; last = a
                b = b0.readSmart() + last; last = b
                c = b0.readSmart() + last; last = c
            case 2:
                b = c; c = b0.readSmart() + last; last = c
            case 3:
                a = c; c = b0.readSmart() + last; last = c
            case 4:
                swap(&a, &b); c = b0.readSmart() + last; last = c
            default:
                break
            }
            faceVertexA[f] = a; faceVertexB[f] = b; faceVertexC[f] = c
        }

        b0.position = h.faceTextureAxisOffset
        for f in 0..<texturedFaceCount {
            texturedVertexA[f] = b0.readU16()
            texturedVertexB[f] = b0.readU16()
            texturedVertexC[f] = b0.readU16()
        }
    }

    convenience init(data: [UInt8]) { self.init(header: Header(data)) }

    // MARK: Lighting

    /// Model.mulColorLightness
    static func mulColorLightness(_ hsl: Int, _ scalar: Int, _ info: Int) -> Int {
        if info & 2 == 2 {
            return 127 - min(max(scalar, 0), 127)
        }
        let l = min(max((scalar * (hsl & 0x7F)) >> 7, 2), 126)
        return (hsl & 0xFF80) + l
    }

    /// Model.calculateNormals. Standard presets used by the client:
    ///  - objects/locs/interfaces: (64, 768, -50, -10, -50)
    ///  - npcs/players/spotanims:  (64, 850, -30, -50, -30)
    func calculateNormals(ambient: Int, attenuation lightAttenuation: Int, lightX: Int, lightY: Int, lightZ: Int, applyLighting apply: Bool, resetNormals: Bool = false) {
        let magnitude = Int(Double(lightX * lightX + lightY * lightY + lightZ * lightZ).squareRoot())
        let attenuation = (lightAttenuation * magnitude) >> 8

        var ca = faceColorA ?? .init(repeating: 0, count: faceCount)
        var normals = (resetNormals ? nil : vertexNormal) ?? .init(repeating: VertexNormal(), count: vertexCount)

        for f in 0..<faceCount {
            let a = faceVertexA[f], b = faceVertexB[f], c = faceVertexC[f]
            let dxAB = vertexX[b] - vertexX[a], dyAB = vertexY[b] - vertexY[a], dzAB = vertexZ[b] - vertexZ[a]
            let dxAC = vertexX[c] - vertexX[a], dyAC = vertexY[c] - vertexY[a], dzAC = vertexZ[c] - vertexZ[a]
            var nx = dyAB * dzAC - dyAC * dzAB
            var ny = dzAB * dxAC - dzAC * dxAB
            var nz = dxAB * dyAC - dxAC * dyAB
            while nx > 8192 || ny > 8192 || nz > 8192 || nx < -8192 || ny < -8192 || nz < -8192 {
                nx >>= 1; ny >>= 1; nz >>= 1
            }
            var length = Int(Double(nx * nx + ny * ny + nz * nz).squareRoot())
            if length <= 0 { length = 1 }
            nx = nx * 256 / length; ny = ny * 256 / length; nz = nz * 256 / length

            if faceInfo == nil || faceInfo![f] & 1 == 0 {
                for v in [a, b, c] {
                    normals[v].x += nx; normals[v].y += ny; normals[v].z += nz; normals[v].w += 1
                }
            } else {
                let lightness = ambient + (lightX * nx + lightY * ny + lightZ * nz) / (attenuation + attenuation / 2)
                ca[f] = Self.mulColorLightness(faceColor![f], lightness, faceInfo![f])
            }
        }
        faceColorA = ca
        vertexNormal = normals
        if apply { applyLighting(ambient: ambient, attenuation: attenuation, lightX: lightX, lightY: lightY, lightZ: lightZ) }
    }

    /// Model.applyLighting — bakes per-vertex lightness into faceColorA/B/C.
    func applyLighting(ambient: Int, attenuation: Int, lightX: Int, lightY: Int, lightZ: Int) {
        guard let normals = vertexNormal, let colors = faceColor else { return }
        // NOTE: labels are dropped below exactly as in the Java; animate before lighting (classic) or
        // use the modern path, which never calls applyLighting on animated models.
        var ca = faceColorA ?? .init(repeating: 0, count: faceCount)
        var cb = faceColorB ?? .init(repeating: 0, count: faceCount)
        var cc = faceColorC ?? .init(repeating: 0, count: faceCount)

        func lit(_ v: Int, _ color: Int, _ info: Int) -> Int {
            let n = normals[v]
            let w = attenuation * n.w
            let l = ambient + (w == 0 ? 0 : (lightX * n.x + lightY * n.y + lightZ * n.z) / w)
            return Self.mulColorLightness(color, l, info)
        }

        for f in 0..<faceCount {
            let info = faceInfo?[f] ?? 0
            if faceInfo != nil && info & 1 != 0 { continue }        // flat faces were lit in calculateNormals
            ca[f] = lit(faceVertexA[f], colors[f], info)
            cb[f] = lit(faceVertexB[f], colors[f], info)
            cc[f] = lit(faceVertexC[f], colors[f], info)
        }
        faceColorA = ca; faceColorB = cb; faceColorC = cc
        vertexNormal = nil
        vertexLabel = nil
        faceLabel = nil
        // The original drops faceColor unless a textured face still needs its texture id; we keep it (it is tiny).
    }

    // MARK: Bounds

    var bounds: (min: SIMD3<Int>, max: SIMD3<Int>) {
        guard vertexCount > 0 else { return (.zero, .zero) }
        var lo = SIMD3(Int.max, Int.max, Int.max), hi = SIMD3(Int.min, Int.min, Int.min)
        for v in 0..<vertexCount {
            let p = SIMD3(vertexX[v], vertexY[v], vertexZ[v])
            lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p)
        }
        return (lo, hi)
    }
}
