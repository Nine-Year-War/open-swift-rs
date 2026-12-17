//
//  Raster.swift
//  Port of Draw2D.java + DrawArea.java: a 0x00RRGGBB pixel buffer with a clip
//  rectangle and the client's 2D primitives (lines, rects, alpha blends).
//
//  The Java binds a global "current target"; here each Raster carries its own
//  bounds, and drawing calls take the raster explicitly.
//

import CoreGraphics
import Foundation

nonisolated final class Raster {
    let width: Int, height: Int
    var pixels: [UInt32]
    private(set) var left = 0, top = 0, right: Int, bottom: Int

    init(width: Int, height: Int) {
        self.width = width; self.height = height
        pixels = .init(repeating: 0, count: width * height)
        right = width; bottom = height
    }

    var boundX: Int { right - 1 }
    var centerX: Int { right / 2 }
    var centerY: Int { bottom / 2 }

    func resetBounds() { left = 0; top = 0; right = width; bottom = height }

    func setBounds(left l: Int, top t: Int, right r: Int, bottom b: Int) {
        left = max(l, 0); top = max(t, 0); right = min(r, width); bottom = min(b, height)
    }

    func clear(_ rgb: UInt32 = 0) { for i in pixels.indices { pixels[i] = rgb } }

    // MARK: Alpha helper (Draw2D's per-channel form)

    @inline(__always) private static func blend(_ src: Int, _ dst: Int, _ alpha: Int) -> UInt32 {
        let inv = 256 - alpha
        let r = (((src >> 16) & 0xFF) * alpha + ((dst >> 16) & 0xFF) * inv) >> 8
        let g = (((src >> 8) & 0xFF) * alpha + ((dst >> 8) & 0xFF) * inv) >> 8
        let b = ((src & 0xFF) * alpha + (dst & 0xFF) * inv) >> 8
        return UInt32((r << 16) + (g << 8) + b)
    }

    // MARK: Draw2D primitives

    func drawLine(_ x1: Int, _ y1: Int, _ x2: Int, _ y2: Int, _ rgb: Int) {
        var x = x1, y = y1
        let dx = abs(x2 - x1), dy = abs(y2 - y1), sx = x1 < x2 ? 1 : -1, sy = y1 < y2 ? 1 : -1
        var err = dx - dy
        while true {
            if x >= left && x < right && y >= top && y < bottom { pixels[x + y * width] = UInt32(truncatingIfNeeded: rgb) }
            if x == x2 && y == y2 { break }
            let e2 = 2 * err
            if e2 > -dy { err -= dy; x += sx }
            if e2 < dx { err += dx; y += sy }
        }
    }

    private func clip(_ x: inout Int, _ y: inout Int, _ w: inout Int, _ h: inout Int) {
        if x < left { w -= left - x; x = left }
        if y < top { h -= top - y; y = top }
        if x + w > right { w = right - x }
        if y + h > bottom { h = bottom - y }
    }

    func fillRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: Int) {
        var x = x, y = y, w = w, h = h
        clip(&x, &y, &w, &h)
        guard w > 0, h > 0 else { return }
        let c = UInt32(truncatingIfNeeded: rgb)
        for row in y..<(y + h) { let o = row * width; for col in x..<(x + w) { pixels[o + col] = c } }
    }

    func fillRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: Int, alpha: Int) {
        var x = x, y = y, w = w, h = h
        clip(&x, &y, &w, &h)
        guard w > 0, h > 0 else { return }
        for row in y..<(y + h) {
            let o = row * width
            for col in x..<(x + w) { pixels[o + col] = Self.blend(rgb, Int(pixels[o + col]), alpha) }
        }
    }

    func drawRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: Int) {
        drawLineX(x, y, w, rgb); drawLineX(x, y + h - 1, w, rgb)
        drawLineY(x, y, h, rgb); drawLineY(x + w - 1, y, h, rgb)
    }

    func drawRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ rgb: Int, alpha: Int) {
        drawLineX(x, y, w, rgb, alpha: alpha); drawLineX(x, y + h - 1, w, rgb, alpha: alpha)
        if h >= 3 { drawLineY(x, y + 1, h - 2, rgb, alpha: alpha); drawLineY(x + w - 1, y + 1, h - 2, rgb, alpha: alpha) }
    }

    func drawLineX(_ x: Int, _ y: Int, _ length: Int, _ rgb: Int) {
        guard y >= top, y < bottom else { return }
        var x = x, len = length
        if x < left { len -= left - x; x = left }
        if x + len > right { len = right - x }
        guard len > 0 else { return }
        let c = UInt32(truncatingIfNeeded: rgb)
        for i in 0..<len { pixels[x + i + y * width] = c }
    }

    func drawLineX(_ x: Int, _ y: Int, _ length: Int, _ rgb: Int, alpha: Int) {
        guard y >= top, y < bottom else { return }
        var x = x, len = length
        if x < left { len -= left - x; x = left }
        if x + len > right { len = right - x }
        guard len > 0 else { return }
        for i in 0..<len { let o = x + i + y * width; pixels[o] = Self.blend(rgb, Int(pixels[o]), alpha) }
    }

    func drawLineY(_ x: Int, _ y: Int, _ length: Int, _ rgb: Int) {
        guard x >= left, x < right else { return }
        var y = y, len = length
        if y < top { len -= top - y; y = top }
        if y + len > bottom { len = bottom - y }
        guard len > 0 else { return }
        let c = UInt32(truncatingIfNeeded: rgb)
        for i in 0..<len { pixels[x + (y + i) * width] = c }
    }

    func drawLineY(_ x: Int, _ y: Int, _ length: Int, _ rgb: Int, alpha: Int) {
        guard x >= left, x < right else { return }
        var y = y, len = length
        if y < top { len -= top - y; y = top }
        if y + len > bottom { len = bottom - y }
        guard len > 0 else { return }
        for i in 0..<len { let o = x + (y + i) * width; pixels[o] = Self.blend(rgb, Int(pixels[o]), alpha) }
    }

    // MARK: Presentation

    /// Opaque RGB image of the raster (for SwiftUI/RealityKit). `transparentBlack` turns 0 into alpha 0
    /// for overlay layers that sit on top of the 3D view.
    func makeImage(transparentBlack: Bool = false) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for i in 0..<(width * height) {
            let c = pixels[i]
            bytes[i * 4] = UInt8((c >> 16) & 0xFF)
            bytes[i * 4 + 1] = UInt8((c >> 8) & 0xFF)
            bytes[i * 4 + 2] = UInt8(c & 0xFF)
            bytes[i * 4 + 3] = transparentBlack && c == 0 ? 0 : 255
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: (transparentBlack ? CGImageAlphaInfo.last : CGImageAlphaInfo.noneSkipLast).rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
