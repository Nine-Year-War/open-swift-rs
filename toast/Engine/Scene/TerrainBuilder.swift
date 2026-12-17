//
//  TerrainBuilder.swift
//  Terrain half of SceneBuilder.buildTiles + SceneTileOverlay/SceneTileUnderlay,
//  producing triangles for RealityKit instead of Scene tiles.
//
//  Colours follow the original:
//   - Underlay colour = 11×11 box blend of FloType chroma/saturation/lightness
//     (decimateHSL), per tile. The original then multiplies it by a baked
//     per-corner lightmap; under the modern renderer RealityKit lighting and
//     shadows take that role, so the base colour is used directly.
//   - Overlay colour = FloType hue/sat/lightness, or a texture (FloType.textureID).
//   - FloType rgb 0xFF00FF is an invisible overlay; a missing underlay under an
//     overlay shape's "primary" triangles is invisible too (mulHSL(-1) → 12345678).
//   - The minimap-only tint (randomHueOffset/randomLightnessOffset) is not used here.
//
//  Output is in client space (x east, y down, z north, 128 per tile).
//

import simd

nonisolated struct TerrainTriangle {
    var a: SIMD3<Int>, b: SIMD3<Int>, c: SIMD3<Int>
    /// HSL16 colour (palette), ignored when `texture` >= 0.
    var color: Int
    var texture: Int
    /// Smooth normals in client space (y down), per corner.
    var na: SIMD3<Float>, nb: SIMD3<Float>, nc: SIMD3<Float>
    /// Tile SW/SE/NW corners for texture mapping (PMN), client space.
    var tileP: SIMD3<Int>, tileM: SIMD3<Int>, tileN: SIMD3<Int>
}

nonisolated enum TerrainBuilder {

    /// SceneTileOverlay.SHAPE_POINTS / SHAPE_PATHS, verbatim.
    static let shapePoints: [[Int]] = [
        [1, 3, 5, 7], [1, 3, 5, 7], [1, 3, 5, 7],
        [1, 3, 5, 7, 6], [1, 3, 5, 7, 6], [1, 3, 5, 7, 6], [1, 3, 5, 7, 6],
        [1, 3, 5, 7, 2, 6], [1, 3, 5, 7, 2, 8], [1, 3, 5, 7, 2, 8],
        [1, 3, 5, 7, 11, 12], [1, 3, 5, 7, 11, 12], [1, 3, 5, 7, 13, 14],
    ]
    static let shapePaths: [[Int]] = [
        [0, 1, 2, 3, 0, 0, 1, 3],
        [1, 1, 2, 3, 1, 0, 1, 3],
        [0, 1, 2, 3, 1, 0, 1, 3],
        [0, 0, 1, 2, 0, 0, 2, 4, 1, 0, 4, 3],
        [0, 0, 1, 4, 0, 0, 4, 3, 1, 1, 2, 4],
        [0, 0, 4, 3, 1, 0, 1, 2, 1, 0, 2, 4],
        [0, 1, 2, 4, 1, 0, 1, 4, 1, 0, 4, 3],
        [0, 4, 1, 2, 0, 4, 2, 5, 1, 0, 4, 5, 1, 0, 5, 3],
        [0, 4, 1, 2, 0, 4, 2, 3, 0, 4, 3, 5, 1, 0, 4, 5],
        [0, 0, 4, 5, 1, 4, 1, 2, 1, 4, 2, 3, 1, 4, 3, 5],
        [0, 0, 1, 5, 0, 1, 4, 5, 0, 1, 2, 4, 1, 0, 5, 3, 1, 5, 4, 3, 1, 4, 2, 3],
        [1, 0, 1, 5, 1, 1, 4, 5, 1, 1, 2, 4, 0, 0, 5, 3, 0, 5, 4, 3, 0, 4, 2, 3],
        [1, 0, 5, 4, 1, 0, 1, 5, 0, 0, 4, 3, 0, 4, 5, 3, 0, 5, 2, 3, 0, 1, 2, 5],
    ]

    static let invisible = -1

    static func decimateHSL(_ hue: Int, _ saturation: Int, _ lightness: Int) -> Int {
        FloType.decimateHSL(hue, saturation, lightness)
    }

    /// Builds all visible triangles for one level.
    static func build(_ land: Landscape, level: Int, floors: [FloType]) -> [TerrainTriangle] {
        let size = Landscape.size
        let underlayColors = blendUnderlays(land, level: level, floors: floors)
        let normals = vertexNormals(land, level: level)
        var out = [TerrainTriangle]()
        out.reserveCapacity(size * size * 2)

        for x in 1..<(size - 1) {
            for z in 1..<(size - 1) {
                let underlayID = land.underlayID(level, x, z)
                let overlayID = land.overlayID(level, x, z)
                if underlayID == 0 && overlayID == 0 { continue }

                let hSW = land.height(level, x, z), hSE = land.height(level, x + 1, z)
                let hNE = land.height(level, x + 1, z + 1), hNW = land.height(level, x, z + 1)
                let base = underlayID > 0 ? underlayColors[x * size + z] : invisible
                let sx = x * 128, sz = z * 128
                let sw = SIMD3(sx, hSW, sz), se = SIMD3(sx + 128, hSE, sz), ne = SIMD3(sx + 128, hNE, sz + 128), nw = SIMD3(sx, hNW, sz + 128)
                func n(_ dx: Int, _ dz: Int) -> SIMD3<Float> { normals[(x + dx) * (size + 1) + (z + dz)] }

                if overlayID == 0 {
                    guard base != invisible else { continue }
                    // SceneTileUnderlay: two triangles, NE-NW-SE and SW-SE-NW (Scene.drawTileUnderlay order).
                    out.append(TerrainTriangle(a: ne, b: nw, c: se, color: base, texture: -1, na: n(1, 1), nb: n(0, 1), nc: n(1, 0), tileP: sw, tileM: se, tileN: nw))
                    out.append(TerrainTriangle(a: sw, b: se, c: nw, color: base, texture: -1, na: n(0, 0), nb: n(1, 0), nc: n(0, 1), tileP: sw, tileM: se, tileN: nw))
                    continue
                }

                let flo = floors[overlayID - 1]
                var overlayColor = invisible, texture = -1
                if flo.textureID >= 0 { texture = flo.textureID; overlayColor = 0 }
                else if flo.rgb == 0xFF00FF { overlayColor = invisible }
                else { overlayColor = decimateHSL(flo.hue, flo.saturation, flo.lightness) }

                let shape = land.shape(level, x, z) + 1      // setTile(shape = levelTileOverlayShape + 1)
                let rotation = land.rotation(level, x, z)

                if shape == 1 {
                    // Full overlay tile drawn as an underlay with the overlay colour/texture.
                    guard overlayColor != invisible else { continue }
                    out.append(TerrainTriangle(a: ne, b: nw, c: se, color: overlayColor, texture: texture, na: n(1, 1), nb: n(0, 1), nc: n(1, 0), tileP: sw, tileM: se, tileN: nw))
                    out.append(TerrainTriangle(a: sw, b: se, c: nw, color: overlayColor, texture: texture, na: n(0, 0), nb: n(1, 0), nc: n(0, 1), tileP: sw, tileM: se, tileN: nw))
                    continue
                }

                // SceneTileOverlay vertex construction.
                let pointsDef = shapePoints[shape]
                var pts = [SIMD3<Int>](), pn = [SIMD3<Float>]()
                for var type in pointsDef {
                    if type & 1 == 0 && type <= 8 { type = ((type - rotation - rotation - 1) & 7) + 1 }
                    if type > 8 && type <= 12 { type = ((type - 9 - rotation) & 3) + 9 }
                    if type > 12 && type <= 16 { type = ((type - 13 - rotation) & 3) + 13 }
                    let (p, nn) = overlayPoint(type, sx: sx, sz: sz, hSW: hSW, hSE: hSE, hNE: hNE, hNW: hNW,
                                               nSW: n(0, 0), nSE: n(1, 0), nNE: n(1, 1), nNW: n(0, 1))
                    pts.append(p); pn.append(nn)
                }
                let path = shapePaths[shape]
                for i in stride(from: 0, to: path.count, by: 4) {
                    let usesOverlay = path[i] != 0
                    var a = path[i + 1], b = path[i + 2], c = path[i + 3]
                    if a < 4 { a = (a - rotation) & 3 }
                    if b < 4 { b = (b - rotation) & 3 }
                    if c < 4 { c = (c - rotation) & 3 }
                    let color = usesOverlay ? overlayColor : base
                    guard color != invisible else { continue }
                    out.append(TerrainTriangle(a: pts[a], b: pts[b], c: pts[c], color: color,
                                               texture: usesOverlay ? texture : -1,
                                               na: pn[a], nb: pn[b], nc: pn[c],
                                               tileP: pts[0], tileM: pts[1], tileN: pts[3]))
                }
            }
        }
        return out
    }

    // MARK: Underlay colour blend (SceneBuilder.buildTiles, first half)

    static func blendUnderlays(_ land: Landscape, level: Int, floors: [FloType]) -> [Int] {
        let size = Landscape.size
        var result = [Int](repeating: invisible, count: size * size)
        var chroma = [Int](repeating: 0, count: size), sat = chroma, light = chroma, lum = chroma, mag = chroma

        for x0 in -5..<(size + 5) {
            for z0 in 0..<size {
                let x1 = x0 + 5
                if x1 >= 0 && x1 < size {
                    let id = land.underlayID(level, x1, z0)
                    if id > 0 { let f = floors[id - 1]; chroma[z0] += f.chroma; sat[z0] += f.saturation; light[z0] += f.lightness; lum[z0] += f.luminance; mag[z0] += 1 }
                }
                let x2 = x0 - 5
                if x2 >= 0 && x2 < size {
                    let id = land.underlayID(level, x2, z0)
                    if id > 0 { let f = floors[id - 1]; chroma[z0] -= f.chroma; sat[z0] -= f.saturation; light[z0] -= f.lightness; lum[z0] -= f.luminance; mag[z0] -= 1 }
                }
            }
            guard x0 >= 1 && x0 < size - 1 else { continue }
            var hA = 0, sA = 0, lA = 0, luA = 0, mA = 0
            for z0 in -5..<(size + 5) {
                let d1 = z0 + 5
                if d1 >= 0 && d1 < size { hA += chroma[d1]; sA += sat[d1]; lA += light[d1]; luA += lum[d1]; mA += mag[d1] }
                let d2 = z0 - 5
                if d2 >= 0 && d2 < size { hA -= chroma[d2]; sA -= sat[d2]; lA -= light[d2]; luA -= lum[d2]; mA -= mag[d2] }
                guard z0 >= 1 && z0 < size - 1, land.underlayID(level, x0, z0) > 0, luA != 0, mA != 0 else { continue }
                result[x0 * size + z0] = decimateHSL(hA * 256 / luA, sA / mA, lA / mA)
            }
        }
        return result
    }

    // MARK: Normals from the heightmap (central differences, as buildLandscapeLighting)

    static func vertexNormals(_ land: Landscape, level: Int) -> [SIMD3<Float>] {
        let n = Landscape.size + 1
        var out = [SIMD3<Float>](repeating: SIMD3(0, -1, 0), count: n * n)
        for x in 1..<(n - 1) {
            for z in 1..<(n - 1) {
                let dx = Float(land.height(level, x + 1, z) - land.height(level, x - 1, z))
                let dz = Float(land.height(level, x, z + 1) - land.height(level, x, z - 1))
                out[x * n + z] = simd_normalize(SIMD3(dx, -256, dz))   // up = -y in client space
            }
        }
        return out
    }

    // MARK: SceneTileOverlay point types 1...16

    private static func overlayPoint(_ type: Int, sx: Int, sz: Int, hSW: Int, hSE: Int, hNE: Int, hNW: Int,
                                     nSW: SIMD3<Float>, nSE: SIMD3<Float>, nNE: SIMD3<Float>, nNW: SIMD3<Float>) -> (SIMD3<Int>, SIMD3<Float>) {
        let one = 128, half = 64, quarter = 32, threeQuarter = 96
        func mid(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { simd_normalize(a + b) }
        switch type {
        case 1:  return (SIMD3(sx, hSW, sz), nSW)
        case 2:  return (SIMD3(sx + half, (hSW + hSE) >> 1, sz), mid(nSW, nSE))
        case 3:  return (SIMD3(sx + one, hSE, sz), nSE)
        case 4:  return (SIMD3(sx + one, (hSE + hNE) >> 1, sz + half), mid(nSE, nNE))
        case 5:  return (SIMD3(sx + one, hNE, sz + one), nNE)
        case 6:  return (SIMD3(sx + half, (hNE + hNW) >> 1, sz + one), mid(nNE, nNW))
        case 7:  return (SIMD3(sx, hNW, sz + one), nNW)
        case 8:  return (SIMD3(sx, (hNW + hSW) >> 1, sz + half), mid(nNW, nSW))
        case 9:  return (SIMD3(sx + half, (hSW + hSE) >> 1, sz + quarter), mid(nSW, nSE))
        case 10: return (SIMD3(sx + threeQuarter, (hSE + hNE) >> 1, sz + half), mid(nSE, nNE))
        case 11: return (SIMD3(sx + half, (hNE + hNW) >> 1, sz + threeQuarter), mid(nNE, nNW))
        case 12: return (SIMD3(sx + quarter, (hNW + hSW) >> 1, sz + half), mid(nNW, nSW))
        case 13: return (SIMD3(sx + quarter, hSW, sz + quarter), nSW)
        case 14: return (SIMD3(sx + threeQuarter, hSE, sz + quarter), nSE)
        case 15: return (SIMD3(sx + threeQuarter, hNE, sz + threeQuarter), nNE)
        default: return (SIMD3(sx + quarter, hNW, sz + threeQuarter), nNW)
        }
    }
}
