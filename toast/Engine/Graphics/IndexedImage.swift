//
//  Image8.swift
//  Port of old_scape/.../Image8.java: palettised (indexed) sprite decoding from
//  a FileArchive ("<name>.dat" pixels + shared "index.dat" headers).
//  Used for textures, map scenes, runes, title graphics, etc.
//
//  Drawing (blit/flip/translate) is ported with the 2D layer.
//

nonisolated final class Image8 {
    /// 0x00RRGGBB; index 0 is transparent.
    var palette: [Int]
    var pixels: [UInt8]
    var width: Int, height: Int
    var cropX: Int, cropY: Int
    var cropW: Int, cropH: Int

    init(archive: FileArchive, name: String, index: Int) throws {
        guard let datBytes = try archive.read(name + ".dat"), let idxBytes = try archive.read("index.dat") else {
            throw Cache.Error.unreadable("\(name).dat")
        }
        let dat = Buffer(datBytes), idx = Buffer(idxBytes)
        idx.position = dat.readU16()
        cropW = idx.readU16()
        cropH = idx.readU16()
        let paletteSize = idx.readU8()
        var pal = [Int](repeating: 0, count: paletteSize)
        if paletteSize > 1 { for i in 0..<(paletteSize - 1) { pal[i + 1] = idx.read24() } }
        palette = pal
        for _ in 0..<index {
            idx.position += 2
            dat.position += idx.readU16() * idx.readU16()
            idx.position += 1
        }
        cropX = idx.readU8()
        cropY = idx.readU8()
        width = idx.readU16()
        height = idx.readU16()
        let order = idx.readU8()
        let count = width * height
        var px = [UInt8](repeating: 0, count: count)
        if order == 0 {
            for i in 0..<count { px[i] = UInt8(dat.readU8()) }
        } else if order == 1 {
            for x in 0..<width { for y in 0..<height { px[x + y * width] = UInt8(dat.readU8()) } }
        }
        pixels = px
    }

    /// Expands the image to its full crop canvas (cropW × cropH).
    func crop() {
        guard width != cropW || height != cropH else { return }
        var out = [UInt8](repeating: 0, count: cropW * cropH)
        var off = 0
        for y in 0..<height { for x in 0..<width { out[x + cropX + (y + cropY) * cropW] = pixels[off]; off += 1 } }
        pixels = out; width = cropW; height = cropH; cropX = 0; cropY = 0
    }

    /// Halves the canvas (lowmem textures).
    func shrink() {
        cropW /= 2; cropH /= 2
        var out = [UInt8](repeating: 0, count: cropW * cropH)
        var off = 0
        for y in 0..<height { for x in 0..<width { out[((x + cropX) >> 1) + ((y + cropY) >> 1) * cropW] = pixels[off]; off += 1 } }
        pixels = out; width = cropW; height = cropH; cropX = 0; cropY = 0
    }
}
