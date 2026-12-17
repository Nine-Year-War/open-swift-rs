//
//  LoginClient.swift
//  Port of Game.login (317 protocol):
//
//   1. C→S  [14, (base37(user) >> 16) & 31]
//   2. S→C  8 ignored bytes, response u8 (0 = continue), server seed u64
//   3. RSA block: [10, seed0..3 (u32), uid (u32), user\n, pass\n] → modPow(e, n)
//   4. C→S  [16 | 18 (reconnect), size, 255, u16 317, lowmem, 9 × archive CRC, RSA block]
//   5. S→C  response u8; 2 = success → rights u8, flagged u8
//   ISAAC: out = seed, in = seed + 50 (per int).
//

import Foundation

nonisolated struct RSAKey: Sendable {
    let exponent: BigUInt
    let modulus: BigUInt

    /// Game.RSA_EXPONENT / Game.RSA_MODULUS (kept hard-coded, per project decision).
    static let gameDefault = RSAKey(
        exponent: BigUInt(decimal: "65537")!,
        modulus: BigUInt(decimal: "155289416226645911569321156355015440315335385911346442319562661851788921872772609811330857093521742595832571073297273231884530976157112413361976766700769393835874524897478737335818439266877425806158192016627368745505551394822647535560343890363117245373099611804091561804400370227086509680392236901916581983877")!)
}

// OLD EXPONENT 58778699976184461502525193738213253649000149147835990136706041084440742975821
// OLD MODULUS
// 7162900525229798032761816791230527296329313291232324290237849263501208207972894053929065636522363163621000728841182238772712427862772219676577293600221789

nonisolated struct LoginSettings: Sendable {
    var host: String
    /// Game.portOffset; the game and update server listen on 43594 + portOffset.
    var portOffset = 0
    var lowmem = false
    var rsa = RSAKey.gameDefault
    var revision = 317
}

nonisolated struct LoginResult {
    let connection: Connection
    let isaacOut: ISAAC
    let isaacIn: ISAAC
    let rights: Int
    let flagged: Bool
    let serverSeed: Int64
}

nonisolated enum LoginError: Error, LocalizedError {
    /// Server rejected the login; `code` and the two message lines from Game.login.
    case rejected(code: Int, line0: String, line1: String)
    /// Code 1: the original sleeps 2 s and retries.
    case retry
    case unexpected(Int)

    var errorDescription: String? {
        switch self {
        case let .rejected(_, a, b): [a, b].filter { !$0.isEmpty }.joined(separator: " ")
        case .retry: "Server busy, retrying…"
        case .unexpected(let c): "Unexpected server response: \(c)"
        }
    }

    /// Game.login switch, messages verbatim.
    static func message(for code: Int) -> (String, String) {
        switch code {
        case 3:  ("", "Invalid username or password.")
        case 4:  ("Your account has been disabled.", "Please check your message-centre for details.")
        case 5:  ("Your account is already logged in.", "Try again in 60 secs...")
        case 6:  ("RuneScape has been updated!", "Please reload this page.")
        case 7:  ("This world is full.", "Please use a different world.")
        case 8:  ("Unable to connect.", "Login server offline.")
        case 9:  ("Login limit exceeded.", "Too many connections from your address.")
        case 10: ("Unable to connect.", "Bad session id.")
        case 11: ("Login server rejected session.", "Please try again.")
        case 12: ("You need a members account to login to this world.", "Please subscribe, or use a different world.")
        case 13: ("Could not complete login.", "Please try using a different world.")
        case 14: ("The server is being updated.", "Please wait 1 minute and try again.")
        default: ("Unexpected server response", "Please try using a different world.")
        }
    }
}

nonisolated enum LoginClient {

    static func login(username: String, password: String, reconnect: Bool, uid: Int,
                      archiveChecksums: [Int], settings: LoginSettings) async throws -> LoginResult {
        let connection = try await Connection.open(host: settings.host, port: 43594 + settings.portOffset)
        do {
            let namePart = Int((Base37.encode(username) >> 16) & 31)
            connection.write([14, UInt8(namePart)])
            _ = try await connection.readExact(8)

            var response = try await connection.readByte()
            var seeds = [Int32](repeating: 0, count: 256)
            var serverSeed: Int64 = 0

            if response == 0 {
                let seedBytes = Buffer(try await connection.readExact(8))
                serverSeed = seedBytes.read64()
                seeds[0] = Int32(truncatingIfNeeded: Int.random(in: 0..<99_999_999))
                seeds[1] = Int32(truncatingIfNeeded: Int.random(in: 0..<99_999_999))
                seeds[2] = Int32(truncatingIfNeeded: serverSeed >> 32)
                seeds[3] = Int32(truncatingIfNeeded: serverSeed)

                let rsaBlock = Buffer(size: 5000)
                rsaBlock.write8(10)
                for i in 0..<4 { rsaBlock.write32(Int(seeds[i])) }
                rsaBlock.write32(uid)
                rsaBlock.writeString(username)
                rsaBlock.writeString(password)
                rsaBlock.rsaEncrypt(exponent: settings.rsa.exponent, modulus: settings.rsa.modulus)

                let login = Buffer(size: 5000)
                login.write8(reconnect ? 18 : 16)
                login.write8(rsaBlock.position + 36 + 1 + 1 + 2)
                login.write8(255)
                login.write16(settings.revision)
                login.write8(settings.lowmem ? 1 : 0)
                for i in 0..<9 { login.write32(i < archiveChecksums.count ? archiveChecksums[i] : 0) }
                login.write(Array(rsaBlock.data[0..<rsaBlock.position]))
                connection.write(Array(login.data[0..<login.position]))

                response = try await connection.readByte()
            }

            switch response {
            case 2:
                let rights = try await connection.readByte()
                let flagged = try await connection.readByte() == 1
                let isaacOut = ISAAC(seed: seeds)
                for i in 0..<4 { seeds[i] &+= 50 }
                let isaacIn = ISAAC(seed: seeds)
                return LoginResult(connection: connection, isaacOut: isaacOut, isaacIn: isaacIn,
                                   rights: rights, flagged: flagged, serverSeed: serverSeed)
            case 1:
                connection.close()
                throw LoginError.retry
            case 15:
                // Reconnect accepted: the session continues on this connection; the caller keeps its ISAAC state.
                let isaacOut = ISAAC(seed: seeds)
                for i in 0..<4 { seeds[i] &+= 50 }
                return LoginResult(connection: connection, isaacOut: isaacOut, isaacIn: ISAAC(seed: seeds),
                                   rights: -1, flagged: false, serverSeed: serverSeed)
            case 3...14:
                connection.close()
                let (a, b) = LoginError.message(for: response)
                throw LoginError.rejected(code: response, line0: a, line1: b)
            default:
                connection.close()
                throw LoginError.unexpected(response)
            }
        } catch {
            connection.close()
            throw error
        }
    }
}
