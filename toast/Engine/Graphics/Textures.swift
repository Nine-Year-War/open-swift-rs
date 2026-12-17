//
//  Textures.swift
//  Port of Draw3D.unpackTextures / texturePalette / getTexels for the GPU.
//
//  - Up to 50 textures, named "0".."49" in the "textures" archive.
//  - Palette gets the same brightness gamma as the HSL palette (Draw3D.setBrightness).
//  - Texels are masked with 0xF8F8FF like the original; a masked value of 0 is
//    transparent (Draw3D.textureTranslucent).
//  - 64×64 textures are upscaled 2× nearest-neighbour to 128×128 (highmem path);
//    lowmem shrinks 128×128 to 64×64 instead.
//

import CoreGraphics
import Foundation

nonisolated struct TextureSet {
    static let maxTextures = 50

    struct Texture {
        let size: Int
        /// RGBA8, row-major, top row first.
        let rgba: [UInt8]
        let translucent: Bool
        /// Draw3D.getAverageTextureRGB (used by lowmem and minimap).
        let averageRGB: Int
    }

    let textures: [Texture?]

    init(archive: FileArchive, brightness: Double, lowmem: Bool = false) {
        var list = [Texture?](repeating: nil, count: Self.maxTextures)
        for id in 0..<Self.maxTextures {
            guard let image = try? Image8(archive: archive, name: String(id), index: 0) else { continue }
            if lowmem && image.cropW == 128 { image.shrink() } else { image.crop() }

            var palette = image.palette.map { Palette.gamma($0, brightness) }
            for i in 1..<palette.count where palette[i] & 0xF8F8FF == 0 { palette[i] = 1 }

            let size = lowmem ? 64 : 128
            let scale = image.width == 64 && size == 128 ? 2 : 1
            var rgba = [UInt8](repeating: 0, count: size * size * 4)
            var translucent = false
            for y in 0..<size {
                for x in 0..<size {
                    let src = (x / scale) + (y / scale) * image.width
                    let c = src < image.pixels.count ? palette[Int(image.pixels[src])] & 0xF8F8FF : 0
                    let o = (x + y * size) * 4
                    if c == 0 { translucent = true; continue }
                    rgba[o] = UInt8((c >> 16) & 0xFF); rgba[o + 1] = UInt8((c >> 8) & 0xFF); rgba[o + 2] = UInt8(c & 0xFF); rgba[o + 3] = 255
                }
            }

            var r = 0, g = 0, b = 0
            for c in palette { r += (c >> 16) & 0xFF; g += (c >> 8) & 0xFF; b += c & 0xFF }
            let n = max(palette.count, 1)
            var avg = Palette.gamma(((r / n) << 16) + ((g / n) << 8) + (b / n), 1.4)
            if avg == 0 { avg = 1 }

            list[id] = Texture(size: size, rgba: rgba, translucent: translucent, averageRGB: avg)
        }
        textures = list
    }

    subscript(id: Int) -> Texture? { id >= 0 && id < textures.count ? textures[id] : nil }

    func makeImage(_ id: Int) -> CGImage? {
        guard let t = self[id], let provider = CGDataProvider(data: Data(t.rgba) as CFData) else { return nil }
        return CGImage(width: t.size, height: t.size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: t.size * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
