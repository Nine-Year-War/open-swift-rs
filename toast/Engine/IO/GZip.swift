//
//  GZip.swift
//  Replaces java.util.zip.GZIPInputStream for on-demand files (idx1..idx4:
//  models, animations, midi, maps).
//
//  On-disk layout of an on-demand file:
//    [gzip member: header | deflate | crc32 | isize] [version: u16 BE]
//  The 2-byte version trailer (OnDemand.validate) means we cannot trust the
//  last 4 bytes as ISIZE, so we stream-inflate until the deflate stream ends.
//

import Compression
import Foundation

nonisolated enum GZip {
    enum Error: Swift.Error { case notGzip, badHeader, inflateFailed }

    /// Offset of the raw deflate data inside a gzip member.
    private static func deflateStart(_ src: [UInt8]) throws -> Int {
        guard src.count >= 18, src[0] == 0x1F, src[1] == 0x8B, src[2] == 8 else { throw Error.notGzip }
        let flags = src[3]
        var p = 10
        if flags & 0x04 != 0 { guard p + 2 <= src.count else { throw Error.badHeader }; p += 2 + (Int(src[p]) | (Int(src[p + 1]) << 8)) }
        if flags & 0x08 != 0 { while p < src.count && src[p] != 0 { p += 1 }; p += 1 }
        if flags & 0x10 != 0 { while p < src.count && src[p] != 0 { p += 1 }; p += 1 }
        if flags & 0x02 != 0 { p += 2 }
        guard p < src.count else { throw Error.badHeader }
        return p
    }

    static func decompress(_ src: [UInt8]) throws -> [UInt8] {
        let start = try deflateStart(src)
        var out = [UInt8]()
        out.reserveCapacity(src.count * 3)

        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { throw Error.inflateFailed }
        defer { compression_stream_destroy(stream) }

        let chunk = 64 * 1024
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { dst.deallocate() }

        return try src.withUnsafeBufferPointer { input in
            stream.pointee.src_ptr = input.baseAddress! + start
            stream.pointee.src_size = src.count - start
            while true {
                stream.pointee.dst_ptr = dst
                stream.pointee.dst_size = chunk
                // FINALIZE: all input is present; the decoder stops at the end of the
                // deflate stream and leaves the gzip trailer + version bytes unread.
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(contentsOf: UnsafeBufferPointer(start: dst, count: chunk - stream.pointee.dst_size))
                switch status {
                case COMPRESSION_STATUS_END: return out
                case COMPRESSION_STATUS_OK: continue
                default: throw Error.inflateFailed
                }
            }
        }
    }

    /// The u16 version trailer appended to on-demand files, if present.
    static func onDemandVersion(_ src: [UInt8]) -> Int? {
        guard src.count >= 2 else { return nil }
        return Int(src[src.count - 2]) << 8 | Int(src[src.count - 1])
    }
}
