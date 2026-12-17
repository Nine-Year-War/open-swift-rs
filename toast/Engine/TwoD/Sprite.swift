//
//  Sprite.swift
//  Port of Image24.java (24-bit sprites decoded from a palette) and the blit of
//  Image8.java. Pixel value 0 is transparent; palette entries that decode to 0
//  are bumped to 1, exactly as the Java does, so black stays visible.
//

nonisolated final class Sprite {
    var pixels: [UInt32]
    var width: Int, height: Int
    var cropX: Int, cropY: Int
    var cropW: Int, cropH: Int

    init(width: Int, height: Int) {
        self.width = width; self.height = height
        cropW = width; cropH = height; cropX = 0; cropY = 0
        pixels = .init(repeating: 0, count: width * height)
    }

    /// Image24(FileArchive, name, index)
    init(archive: FileArchive, name: String, index: Int) throws {
        guard let datBytes = try archive.read(name + ".dat"), let idxBytes = try archive.read("index.dat") else {
            throw Cache.Error.unreadable("\(name).dat")
        }
        let dat = Buffer(datBytes), idx = Buffer(idxBytes)
        idx.position = dat.readU16()
        cropW = idx.readU16()
        cropH = idx.readU16()
        let paletteSize = idx.readU8()
        var palette = [UInt32](repeating: 0, count: max(paletteSize, 1))
        if paletteSize > 1 {
            for k in 0..<(paletteSize - 1) {
                let c = idx.read24()
                palette[k + 1] = c == 0 ? 1 : UInt32(c)
            }
        }
        for _ in 0..<index {
            idx.position += 2
            dat.position += idx.readU16() * idx.readU16()
            idx.position += 1
        }
        cropX = idx.readU8()
        cropY = idx.readU8()
        width = idx.readU16()
        height = idx.readU16()
        let layout = idx.readU8()
        let count = width * height
        var px = [UInt32](repeating: 0, count: count)
        if layout == 0 {
            for i in 0..<count { px[i] = palette[min(dat.readU8(), palette.count - 1)] }
        } else if layout == 1 {
            for x in 0..<width { for y in 0..<height { px[x + y * width] = palette[min(dat.readU8(), palette.count - 1)] } }
        }
        pixels = px
    }

    /// Image24.crop: expand to the full crop canvas.
    func crop() {
        var out = [UInt32](repeating: 0, count: cropW * cropH)
        for y in 0..<height { for x in 0..<width { out[(y + cropY) * cropW + x + cropX] = pixels[y * width + x] } }
        pixels = out; width = cropW; height = cropH; cropX = 0; cropY = 0
    }

    /// Clips the sprite rectangle at (x, y) against the raster bounds (Image24.draw's preamble).
    private func clipped(_ r: Raster, _ x: Int, _ y: Int) -> (srcOff: Int, dstOff: Int, w: Int, h: Int, srcStep: Int, dstStep: Int)? {
        var x = x + cropX, y = y + cropY
        var srcOff = 0, dstOff = x + y * r.width
        var w = width, h = height
        var srcStep = 0, dstStep = r.width - w
        if y < r.top { let t = r.top - y; h -= t; y = r.top; srcOff += t * w; dstOff += t * r.width }
        if y + h > r.bottom { h -= y + h - r.bottom }
        if x < r.left { let t = r.left - x; w -= t; x = r.left; srcOff += t; dstOff += t; srcStep += t; dstStep += t }
        if x + w > r.right { let t = x + w - r.right; w -= t; srcStep += t; dstStep += t }
        return w > 0 && h > 0 ? (srcOff, dstOff, w, h, srcStep, dstStep) : nil
    }

    /// Image24.draw: transparent where the source pixel is 0.
    func draw(_ r: Raster, _ x: Int, _ y: Int) {
        guard var c = clipped(r, x, y) else { return }
        for _ in 0..<c.h {
            for _ in 0..<c.w {
                let p = pixels[c.srcOff]
                if p != 0 { r.pixels[c.dstOff] = p }
                c.srcOff += 1; c.dstOff += 1
            }
            c.srcOff += c.srcStep; c.dstOff += c.dstStep
        }
    }

    /// Image24.draw(x, y, alpha): packed red/blue + green blend, bit-exact with the Java.
    func draw(_ r: Raster, _ x: Int, _ y: Int, alpha: Int) {
        guard var c = clipped(r, x, y) else { return }
        let a = UInt32(alpha), inv = UInt32(256 - alpha)
        for _ in 0..<c.h {
            for _ in 0..<c.w {
                let s = pixels[c.srcOff]
                if s != 0 {
                    let d = r.pixels[c.dstOff]
                    let rb = ((s & 0xFF00FF) &* a &+ (d & 0xFF00FF) &* inv) & 0xFF00FF00
                    let g = ((s & 0xFF00) &* a &+ (d & 0xFF00) &* inv) & 0xFF0000
                    r.pixels[c.dstOff] = (rb &+ g) >> 8
                }
                c.srcOff += 1; c.dstOff += 1
            }
            c.srcOff += c.srcStep; c.dstOff += c.dstStep
        }
    }

    /// Image24.blitOpaque: copies every pixel, including 0.
    func blitOpaque(_ r: Raster, _ x: Int, _ y: Int) {
        guard var c = clipped(r, x, y) else { return }
        for _ in 0..<c.h {
            for _ in 0..<c.w { r.pixels[c.dstOff] = pixels[c.srcOff]; c.srcOff += 1; c.dstOff += 1 }
            c.srcOff += c.srcStep; c.dstOff += c.dstStep
        }
    }
}

nonisolated extension Image8 {
    /// Image8.blit: palette index 0 is transparent.
    func blit(_ r: Raster, _ x: Int, _ y: Int) {
        var x = x + cropX, y = y + cropY
        var srcOff = 0, dstOff = x + y * r.width
        var w = width, h = height
        var srcStep = 0, dstStep = r.width - w
        if y < r.top { let t = r.top - y; h -= t; y = r.top; srcOff += t * w; dstOff += t * r.width }
        if y + h > r.bottom { h -= y + h - r.bottom }
        if x < r.left { let t = r.left - x; w -= t; x = r.left; srcOff += t; dstOff += t; srcStep += t; dstStep += t }
        if x + w > r.right { let t = x + w - r.right; w -= t; srcStep += t; dstStep += t }
        guard w > 0, h > 0 else { return }
        for _ in 0..<h {
            for _ in 0..<w {
                let i = Int(pixels[srcOff])
                if i != 0, i < palette.count { r.pixels[dstOff] = UInt32(truncatingIfNeeded: palette[i]) }
                srcOff += 1; dstOff += 1
            }
            srcOff += srcStep; dstOff += dstStep
        }
    }
}
