//
//  Palette.swift
//  Port of Draw3D.setBrightness / setGamma: the 65536-entry 16-bit HSL → RGB table.
//
//  HSL16 layout: hue(6) | saturation(3) | lightness(7)  →  index = (hs << 7) | l
//
//  RealityKit mapping: the table is uploaded as a 128 × 512 texture
//  (x = lightness, y = hue/sat). A face's three vertex colours always share
//  hue/sat (Model.mulColorLightness only alters the low 7 bits), so GPU
//  interpolation of U across a triangle reproduces the software rasterizer's
//  Gouraud interpolation of the palette index exactly. That lets us keep the
//  original look with a plain unlit material and no custom shaders.
//

import CoreGraphics
import Foundation

nonisolated struct Palette {
    static let width = 128
    static let height = 512

    /// 0x00RRGGBB, never 0 (0 is the software renderer's "transparent").
    let rgb: [UInt32]
    let brightness: Double

    /// - Parameters:
    ///   - brightness: Game.java uses 0.8 / 0.7 / 0.6 / 0.5 (brightest → darkest settings), default 0.8.
    ///   - jitter: the original adds ±0.015 random noise each call. Off by default here.
    init(brightness: Double = 0.8, jitter: Bool = false) {
        let b = brightness + (jitter ? Double.random(in: -0.015..<0.015) : 0)
        self.brightness = b
        var table = [UInt32](repeating: 0, count: 65536)
        var offset = 0
        for y in 0..<512 {
            let hue = Double(y / 8) / 64.0 + 0.0078125
            let saturation = Double(y & 7) / 8.0 + 0.0625
            for x in 0..<128 {
                let lightness = Double(x) / 128.0
                var r = lightness, g = lightness, bl = lightness
                if saturation != 0 {
                    let q = lightness < 0.5 ? lightness * (1 + saturation) : (lightness + saturation) - lightness * saturation
                    let p = 2 * lightness - q
                    var tr = hue + 1.0 / 3.0; if tr > 1 { tr -= 1 }
                    var tb = hue - 1.0 / 3.0; if tb < 0 { tb += 1 }
                    func channel(_ t: Double) -> Double {
                        if 6 * t < 1 { return p + (q - p) * 6 * t }
                        if 2 * t < 1 { return q }
                        if 3 * t < 2 { return p + (q - p) * (2.0 / 3.0 - t) * 6 }
                        return p
                    }
                    r = channel(tr); g = channel(hue); bl = channel(tb)
                }
                var c = Self.gamma((Int(r * 256) << 16) + (Int(g * 256) << 8) + Int(bl * 256), b)
                if c == 0 { c = 1 }
                table[offset] = UInt32(truncatingIfNeeded: c)
                offset += 1
            }
        }
        rgb = table
    }

    /// Draw3D.setGamma — note r is not masked, matching the original (r*256 can reach 256 → overflow into bit 24).
    static func gamma(_ rgb: Int, _ gamma: Double) -> Int {
        let r = pow(Double(rgb >> 16) / 256, gamma)
        let g = pow(Double((rgb >> 8) & 0xFF) / 256, gamma)
        let b = pow(Double(rgb & 0xFF) / 256, gamma)
        return (Int(r * 256) << 16) + (Int(g * 256) << 8) + Int(b * 256)
    }

    /// Texture-space coordinate (texel centre) for an HSL16 value.
    @inline(__always)
    static func uv(_ hsl: Int) -> SIMD2<Float> {
        SIMD2(Float(hsl & 0x7F) + 0.5, Float((hsl >> 7) & 0x1FF) + 0.5) / SIMD2(Float(width), Float(height))
    }

    /// 128×512 RGBA8 image of the palette.
    func makeImage() -> CGImage? {
        var pixels = [UInt8](repeating: 255, count: 65536 * 4)
        for i in 0..<65536 {
            let c = rgb[i]
            pixels[i * 4] = UInt8((c >> 16) & 0xFF)
            pixels[i * 4 + 1] = UInt8((c >> 8) & 0xFF)
            pixels[i * 4 + 2] = UInt8(c & 0xFF)
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: Self.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
