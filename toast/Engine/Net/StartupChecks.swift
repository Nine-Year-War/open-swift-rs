//
//  StartupChecks.swift
//  Game.loadArchiveChecksums and Signlink.getuid.
//
//  Archive checksums: the Java GETs http://<host>:<80 + portOffset>/crc<random>-317
//  (9 × i32 + expected i32, verified with h = h*2 + crc starting at 1234) and retries
//  forever. DEVIATION: we try once and fall back to CRC32 of the local idx0 archives,
//  so servers without a web server don't hang startup. Plain HTTP is sent over a raw
//  TCP connection (URLSession would be blocked by App Transport Security).
//
//  UID: Signlink.getuid stores a random int in <cachedir>/uid.dat and returns it + 1;
//  we keep the random int in UserDefaults (the cache folder is read-only).
//

import Foundation

nonisolated enum StartupChecks {

    static func archiveChecksums(host: String, portOffset: Int, cache: Cache) async -> (values: [Int], fromServer: Bool) {
        if let remote = try? await fetchRemote(host: host, port: 80 + portOffset) { return (remote, true) }
        let local = (0..<9).map { i in cache.stores[0].read(i).map { CRC32.javaInt($0) } ?? 0 }
        return (local, false)
    }

    private static func fetchRemote(host: String, port: Int) async throws -> [Int]? {
        let c = try await Connection.open(host: host, port: port)
        defer { c.close() }
        let path = "/crc\(Int.random(in: 0..<99_999_999))-317"
        c.write(Array("GET \(path) HTTP/1.0\r\nHost: \(host)\r\n\r\n".utf8))
        // Read until the header terminator, then the 40-byte body.
        var data = [UInt8]()
        while true {
            data += try await c.readExact(1, timeout: .seconds(5))
            if data.count >= 4, data.suffix(4) == [13, 10, 13, 10] { break }
            if data.count > 8192 { return nil }
        }
        guard String(decoding: data.prefix(16), as: UTF8.self).contains(" 200") else { return nil }
        let body = Buffer(try await c.readExact(40, timeout: .seconds(5)))
        let values = (0..<9).map { _ in body.read32() }
        let expected = body.read32()
        var h: Int32 = 1234
        for v in values { h = (h << 1) &+ Int32(truncatingIfNeeded: v) }
        return Int(h) == expected ? values : nil
    }

    static func uid() -> Int {
        let key = "signlink.uid"
        var stored = UserDefaults.standard.object(forKey: key) as? Int
        if stored == nil {
            stored = Int.random(in: 0..<99_999_999)
            UserDefaults.standard.set(stored, forKey: key)
        }
        return stored! + 1
    }
}
