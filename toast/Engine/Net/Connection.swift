//
//  Connection.swift
//  Replaces Connection.java (socket + writer thread) with Network.framework.
//
//  The Java client polls `available()` and reads synchronously from its main
//  loop. NWConnection is callback-based, so received bytes are appended to a
//  locked buffer and the game loop polls it the same way (`available`,
//  `read(count)`). Writes are queued by NWConnection (no writer thread needed).
//  Login uses the async `readExact`.
//

import Foundation
import Network

nonisolated final class Connection: @unchecked Sendable {
    enum Error: Swift.Error, LocalizedError {
        case closed, timeout, failed(String)
        var errorDescription: String? {
            switch self {
            case .closed: "Connection closed"
            case .timeout: "Connection timed out"
            case .failed(let s): s
            }
        }
    }

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "net.connection")
    private let lock = NSLock()
    private var inbox: [UInt8] = []
    private var inboxStart = 0
    private var closedError: Swift.Error?
    private var waiters: [(count: Int, resume: (Result<[UInt8], Swift.Error>) -> Void)] = []

    /// Opens a TCP connection (TCP_NODELAY, 30 s connect timeout — Connection.java's socket options).
    static func open(host: String, port: Int) async throws -> Connection {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 30
        let params = NWParameters(tls: nil, tcp: tcp)
        guard let p = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw Error.failed("Bad port \(port)") }
        let c = Connection(NWConnection(host: NWEndpoint.Host(host), port: p, using: params))
        try await c.start()
        return c
    }

    private init(_ connection: NWConnection) { self.connection = connection }

    private func start() async throws {
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Swift.Error>) in
            let once = OnceFlag()
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.fire() { k.resume() }
                    self?.receive()
                case .failed(let e), .waiting(let e):
                    if once.fire() { k.resume(throwing: Error.failed(e.localizedDescription)) }
                    self?.fail(e)
                case .cancelled:
                    if once.fire() { k.resume(throwing: Error.closed) }
                    self?.fail(Error.closed)
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, complete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                lock.lock()
                inbox.append(contentsOf: data)
                lock.unlock()
                serviceWaiters()
            }
            if let error { fail(error); return }
            if complete { fail(Error.closed); return }
            receive()
        }
    }

    private func fail(_ e: Swift.Error) {
        lock.lock()
        if closedError == nil { closedError = e }
        let pending = waiters; waiters.removeAll()
        lock.unlock()
        pending.forEach { $0.resume(.failure(e)) }
    }

    private func serviceWaiters() {
        while true {
            lock.lock()
            guard let w = waiters.first, inbox.count - inboxStart >= w.count else { lock.unlock(); return }
            waiters.removeFirst()
            let bytes = takeLocked(w.count)
            lock.unlock()
            w.resume(.success(bytes))
        }
    }

    private func takeLocked(_ n: Int) -> [UInt8] {
        let out = Array(inbox[inboxStart..<(inboxStart + n)])
        inboxStart += n
        if inboxStart > 64 * 1024 && inboxStart * 2 > inbox.count {
            inbox.removeFirst(inboxStart); inboxStart = 0
        }
        return out
    }

    // MARK: Polling API (game loop, Connection.available / read)

    var isClosed: Bool { lock.withLock { closedError != nil } }

    var available: Int { lock.withLock { inbox.count - inboxStart } }

    /// Takes exactly `count` buffered bytes. Precondition: `available >= count`.
    func read(_ count: Int) -> [UInt8] { lock.withLock { takeLocked(count) } }

    // MARK: Async API (login handshake)

    func readExact(_ count: Int, timeout: Duration = .seconds(30)) async throws -> [UInt8] {
        try await withThrowingTaskGroup(of: [UInt8].self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (k: CheckedContinuation<[UInt8], Swift.Error>) in
                    self.lock.lock()
                    if let e = self.closedError, self.inbox.count - self.inboxStart < count { self.lock.unlock(); k.resume(throwing: e); return }
                    if self.waiters.isEmpty && self.inbox.count - self.inboxStart >= count {
                        let b = self.takeLocked(count); self.lock.unlock(); k.resume(returning: b); return
                    }
                    self.waiters.append((count, { k.resume(with: $0) }))
                    self.lock.unlock()
                }
            }
            group.addTask { try await Task.sleep(for: timeout); throw Error.timeout }
            let first = try await group.next()!
            group.cancelAll()
            return first
        }
    }

    func readByte() async throws -> Int { Int(try await readExact(1)[0]) }

    // MARK: Writes

    func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        connection.send(content: Data(bytes), completion: .contentProcessed { [weak self] error in
            if let error { self?.fail(error) }
        })
    }

    func close() {
        connection.cancel()
        fail(Error.closed)
    }
}

/// Thread-safe one-shot flag.
nonisolated final class OnceFlag: @unchecked Sendable {
    private var fired = false
    private let lock = NSLock()
    func fire() -> Bool { lock.withLock { if fired { return false }; fired = true; return true } }
}
