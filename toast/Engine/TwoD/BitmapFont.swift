//
//  BitmapFont.swift
//  Port of BitmapFont.java: 256 glyph masks from the title archive
//  (p11_full, p12_full, b12_full, q8_full), the client's edge-based spacing
//  tweak, plain/tagged/centred/right-aligned text, shadows, strikethrough and
//  the tooltip variant with java.util.Random spacing jitter.
//
//  Tags: @red@ @gre@ @blu@ @yel@ @cya@ @mag@ @whi@ @bla@ @lre@ @dre@ @dbl@
//        @or1@ @or2@ @or3@ @gr1@ @gr2@ @gr3@ (colours), @str@ / @end@ (strikethrough).
//

nonisolated final class BitmapFont {
    private(set) var charMask = [[UInt8]](repeating: [], count: 256)
    private(set) var charMaskWidth = [Int](repeating: 0, count: 256)
    private(set) var charMaskHeight = [Int](repeating: 0, count: 256)
    private(set) var charOffsetX = [Int](repeating: 0, count: 256)
    private(set) var charOffsetY = [Int](repeating: 0, count: 256)
    private(set) var charAdvance = [Int](repeating: 0, count: 256)
    private(set) var height = 0
    private var strikethrough = false

    init(archive: FileArchive, name: String, quill: Bool) throws {
        guard let datBytes = try archive.read(name + ".dat"), let idxBytes = try archive.read("index.dat") else {
            throw Cache.Error.unreadable("\(name).dat")
        }
        let dat = Buffer(datBytes), idx = Buffer(idxBytes)
        idx.position = dat.readU16() + 4
        let k = idx.readU8()
        if k > 0 { idx.position += 3 * (k - 1) }

        for c in 0..<256 {
            charOffsetX[c] = idx.readU8()
            charOffsetY[c] = idx.readU8()
            let w = idx.readU16(), h = idx.readU16()
            charMaskWidth[c] = w; charMaskHeight[c] = h
            let order = idx.readU8()
            var mask = [UInt8](repeating: 0, count: w * h)
            if order == 0 {
                for i in 0..<(w * h) { mask[i] = UInt8(truncatingIfNeeded: dat.read8()) }
            } else if order == 1 {
                for x in 0..<w { for y in 0..<h { mask[x + y * w] = UInt8(truncatingIfNeeded: dat.read8()) } }
            }
            charMask[c] = mask
            if h > height && c < 128 { height = h }

            // Spacing tweak: trim the left/right gap when the edge column is (almost) empty.
            charOffsetX[c] = 1
            charAdvance[c] = w + 2
            guard w > 0, h > 0 else { continue }
            var acc = 0
            for y in (h / 7)..<h { acc += Int(Int8(bitPattern: mask[y * w])) }
            if acc <= h / 7 { charAdvance[c] -= 1; charOffsetX[c] = 0 }
            acc = 0
            for y in (h / 7)..<h { acc += Int(Int8(bitPattern: mask[(w - 1) + y * w])) }
            if acc <= h / 7 { charAdvance[c] -= 1 }
        }
        charAdvance[32] = quill ? charAdvance[Int(UInt8(ascii: "I"))] : charAdvance[Int(UInt8(ascii: "i"))]
    }

    // MARK: Text helpers

    /// Latin-1 code units (the client's char set); anything wider maps to '?'.
    @inline(__always) private static func codes(_ s: String) -> [Int] {
        s.unicodeScalars.map { $0.value < 256 ? Int($0.value) : 63 }
    }

    /// `@xyz@` tag at i? (needs i+4 < count and a closing @).
    @inline(__always) private static func isTag(_ c: [Int], _ i: Int) -> Bool {
        c[i] == 64 && i + 4 < c.count && c[i + 4] == 64
    }

    func stringWidth(_ s: String?) -> Int {
        guard let s else { return 0 }
        return Self.codes(s).reduce(0) { $0 + charAdvance[$1] }
    }

    func stringWidthTaggable(_ s: String?) -> Int {
        guard let s else { return 0 }
        let c = Self.codes(s)
        var w = 0, i = 0
        while i < c.count {
            if Self.isTag(c, i) { i += 5; continue }
            w += charAdvance[c[i]]; i += 1
        }
        return w
    }

    /// BitmapFont.evaluateTag
    func evaluateTag(_ tag: String) -> Int {
        switch tag {
        case "red": return 0xFF0000
        case "gre": return 0xFF00
        case "blu": return 0xFF
        case "yel": return 0xFFFF00
        case "cya": return 0xFFFF
        case "mag": return 0xFF00FF
        case "whi": return 0xFFFFFF
        case "bla": return 0
        case "lre": return 0xFF9040
        case "dre": return 0x800000
        case "dbl": return 0x80
        case "or1": return 0xFFB000
        case "or2": return 0xFF7000
        case "or3": return 0xFF3000
        case "gr1": return 0xC0FF00
        case "gr2": return 0x80FF00
        case "gr3": return 0x40FF00
        case "str": strikethrough = true
        case "end": strikethrough = false
        default: break
        }
        return -1
    }

    // MARK: Drawing

    func drawString(_ r: Raster, _ s: String?, _ x: Int, _ y: Int, _ rgb: Int) {
        guard let s else { return }
        var x = x
        let y = y - height
        for ch in Self.codes(s) {
            if ch != 32 { fillMask(r, ch, x + charOffsetX[ch], y + charOffsetY[ch], rgb) }
            x += charAdvance[ch]
        }
    }

    func drawStringRight(_ r: Raster, _ s: String?, _ x: Int, _ y: Int, _ rgb: Int) { drawString(r, s, x - stringWidth(s), y, rgb) }
    func drawStringCenter(_ r: Raster, _ s: String?, _ x: Int, _ y: Int, _ rgb: Int) { drawString(r, s, x - stringWidth(s) / 2, y, rgb) }

    func drawStringTaggableCenter(_ r: Raster, _ s: String?, _ x: Int, _ y: Int, _ rgb: Int, shadow: Bool) {
        drawStringTaggable(r, s, x - stringWidthTaggable(s) / 2, y, rgb, shadow: shadow)
    }

    func drawStringTaggable(_ r: Raster, _ s: String?, _ x: Int, _ y: Int, _ rgb: Int, shadow: Bool) {
        strikethrough = false
        guard let s else { return }
        let leftX = x
        var x = x, rgb = rgb
        let y = y - height
        let c = Self.codes(s)
        var i = 0
        while i < c.count {
            if Self.isTag(c, i) {
                let tag = String(String.UnicodeScalarView(c[(i + 1)...(i + 3)].compactMap { Unicode.Scalar($0) }))
                let v = evaluateTag(tag)
                if v != -1 { rgb = v }
                i += 5
                continue
            }
            let ch = c[i]
            if ch != 32 {
                if shadow { fillMask(r, ch, x + charOffsetX[ch] + 1, y + charOffsetY[ch] + 1, 0) }
                fillMask(r, ch, x + charOffsetX[ch], y + charOffsetY[ch], rgb)
            }
            x += charAdvance[ch]
            i += 1
        }
        if strikethrough { r.drawLineX(leftX, y + Int(Double(height) * 0.7), x - leftX, 0x800000) }
    }

    /// BitmapFont.drawStringTooltip: translucent text whose spacing is jittered by java.util.Random(seed).
    func drawStringTooltip(_ r: Raster, _ s: String?, _ x: Int, _ y: Int, _ rgb: Int, shadow: Bool, seed: Int64) {
        guard let s else { return }
        var random = JavaRandom(seed: seed)
        let alpha = 192 + Int(random.nextInt() & 0x1F)
        var x = x, rgb = rgb
        let y = y - height
        let c = Self.codes(s)
        var i = 0
        while i < c.count {
            if Self.isTag(c, i) {
                let tag = String(String.UnicodeScalarView(c[(i + 1)...(i + 3)].compactMap { Unicode.Scalar($0) }))
                let v = evaluateTag(tag)
                if v != -1 { rgb = v }
                i += 5
                continue
            }
            let ch = c[i]
            if ch != 32 {
                if shadow { fillMask(r, ch, x + charOffsetX[ch] + 1, y + charOffsetY[ch] + 1, 0, alpha: 192) }
                fillMask(r, ch, x + charOffsetX[ch], y + charOffsetY[ch], rgb, alpha: alpha)
            }
            x += charAdvance[ch]
            if random.nextInt() & 3 == 0 { x += 1 }
            i += 1
        }
    }

    // MARK: Mask fill (BitmapFont.fillMaskedRect, including its one-pixel-early bottom/right clip)

    private func fillMask(_ r: Raster, _ ch: Int, _ x: Int, _ y: Int, _ rgb: Int, alpha: Int? = nil) {
        let mask = charMask[ch]
        var x = x, y = y, w = charMaskWidth[ch], h = charMaskHeight[ch]
        var dstOff = x + y * r.width, dstStep = r.width - w, maskOff = 0, maskStep = 0
        if y < r.top { let t = r.top - y; h -= t; y = r.top; maskOff += t * w; dstOff += t * r.width }
        if y + h >= r.bottom { h -= y + h - r.bottom + 1 }
        if x < r.left { let t = r.left - x; w -= t; x = r.left; maskOff += t; dstOff += t; maskStep += t; dstStep += t }
        if x + w >= r.right { let t = x + w - r.right + 1; w -= t; maskStep += t; dstStep += t }
        guard w > 0, h > 0 else { return }

        if let alpha {
            let c = UInt32(truncatingIfNeeded: rgb)
            let src = (((c & 0xFF00FF) &* UInt32(alpha)) & 0xFF00FF00 &+ ((c & 0xFF00) &* UInt32(alpha)) & 0xFF0000) >> 8
            let inv = UInt32(256 - alpha)
            for _ in 0..<h {
                for _ in 0..<w {
                    if mask[maskOff] != 0 {
                        let d = r.pixels[dstOff]
                        r.pixels[dstOff] = ((((d & 0xFF00FF) &* inv) & 0xFF00FF00 &+ ((d & 0xFF00) &* inv) & 0xFF0000) >> 8) &+ src
                    }
                    maskOff += 1; dstOff += 1
                }
                dstOff += dstStep; maskOff += maskStep
            }
        } else {
            let c = UInt32(truncatingIfNeeded: rgb)
            for _ in 0..<h {
                for _ in 0..<w {
                    if mask[maskOff] != 0 { r.pixels[dstOff] = c }
                    maskOff += 1; dstOff += 1
                }
                dstOff += dstStep; maskOff += maskStep
            }
        }
    }
}

/// java.util.Random (48-bit LCG), for bit-exact tooltip jitter.
nonisolated struct JavaRandom {
    private var seed: Int64
    init(seed: Int64) { self.seed = (seed ^ 0x5_DEEC_E66D) & ((1 << 48) - 1) }
    mutating func next(_ bits: Int) -> Int32 {
        seed = (seed &* 0x5_DEEC_E66D &+ 0xB) & ((1 << 48) - 1)
        return Int32(truncatingIfNeeded: seed >> (48 - Int64(bits)))
    }
    mutating func nextInt() -> Int32 { next(32) }
}

/// The client's four fonts (Game: fontPlain11, fontPlain12, fontBold12, fontQuill8), indexed by
/// IfType font id 0...3.
nonisolated struct FontSet {
    let plain11: BitmapFont, plain12: BitmapFont, bold12: BitmapFont, quill8: BitmapFont
    init(title: FileArchive) throws {
        plain11 = try BitmapFont(archive: title, name: "p11_full", quill: false)
        plain12 = try BitmapFont(archive: title, name: "p12_full", quill: false)
        bold12 = try BitmapFont(archive: title, name: "b12_full", quill: false)
        quill8 = try BitmapFont(archive: title, name: "q8_full", quill: true)
    }
    subscript(id: Int) -> BitmapFont { [plain11, plain12, bold12, quill8][min(max(id, 0), 3)] }
}
