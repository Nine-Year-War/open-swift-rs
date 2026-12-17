//
//  ConfigTypes.swift
//  Ports of the 317 config decoders in old_scape/: VarpType, VarbitType,
//  FloType, IdkType, SpotAnimType, SeqType, LocType, ObjType, NPCType.
//
//  The cache in use is a 377 revision. The Java decoders print-and-continue on
//  unknown opcodes (or, for ObjType, silently ignore them), which desyncs the
//  stream. Here every decoder throws `ConfigError.unknownOpcode` instead, and
//  ConfigStore validates that each record ends exactly on its boundary, so any
//  317/377 format difference is caught rather than producing garbage.
//
//  Defaults mirror each Java class's field initialisers / reset().
//

nonisolated enum ConfigError: Error, CustomStringConvertible {
    case unknownOpcode(type: String, id: Int, opcode: Int, position: Int)
    case boundary(type: String, id: Int, expected: Int, actual: Int)
    case missing(String)

    var description: String {
        switch self {
        case let .unknownOpcode(t, id, op, pos): "\(t) #\(id): unknown opcode \(op) at \(pos)"
        case let .boundary(t, id, e, a): "\(t) #\(id): ended at \(a), expected \(e)"
        case let .missing(f): "config file missing: \(f)"
        }
    }
}

/// Shared helper: options with the text "hidden" are removed (null), as in the Java.
nonisolated private func option(_ s: String) -> String? { s.lowercased() == "hidden" ? nil : s }
nonisolated private func u16OrNil(_ v: Int) -> Int { v == 65535 ? -1 : v }

// MARK: - VarpType

nonisolated struct VarpType {
    var type = 0
    init(_ b: Buffer, id: Int) throws {
        while true {
            let op = b.readU8()
            switch op {
            case 0: return
            case 1, 2: _ = b.readU8()
            case 5: type = b.readU16()
            case 7, 12: _ = b.read32()
            case 10: _ = b.readString()
            default: throw ConfigError.unknownOpcode(type: "varp", id: id, opcode: op, position: b.position - 1)
            }
        }
    }
}

// MARK: - VarbitType

nonisolated struct VarbitType {
    var varp = 0, lsb = 0, msb = 0
    init(_ b: Buffer, id: Int) throws {
        while true {
            let op = b.readU8()
            switch op {
            case 0: return
            case 1: varp = b.readU16(); lsb = b.readU8(); msb = b.readU8()
            case 10: _ = b.readString()
            case 3, 4: _ = b.read32()
            default: throw ConfigError.unknownOpcode(type: "varbit", id: id, opcode: op, position: b.position - 1)
            }
        }
    }
}

// MARK: - FloType (floor overlays/underlays)

nonisolated struct FloType {
    var rgb = 0
    var textureID = -1
    var occludes = true
    var hue = 0, saturation = 0, lightness = 0, chroma = 0, luminance = 0
    /// Randomised HSL16 (minimap / flat colour), as in the original.
    var hsl = 0

    init(_ b: Buffer, id: Int) throws {
        while true {
            let op = b.readU8()
            switch op {
            case 0: return
            case 1: rgb = b.read24(); setColor(rgb)
            case 2: textureID = b.readU8()
            case 3: break
            case 5: occludes = false
            case 6: _ = b.readString()
            case 7:
                let (h, s, l, c) = (hue, saturation, lightness, chroma)
                setColor(b.read24())
                hue = h; saturation = s; lightness = l; chroma = c
                luminance = c
            default: throw ConfigError.unknownOpcode(type: "flo", id: id, opcode: op, position: b.position - 1)
            }
        }
    }

    mutating func setColor(_ rgb: Int) {
        let r = Double((rgb >> 16) & 0xFF) / 256, g = Double((rgb >> 8) & 0xFF) / 256, bl = Double(rgb & 0xFF) / 256
        let mn = min(r, g, bl), mx = max(r, g, bl)
        var h = 0.0, s = 0.0
        let l = (mn + mx) / 2
        if mn != mx {
            if l < 0.5 { s = (mx - mn) / (mx + mn) }
            if l >= 0.5 { s = (mx - mn) / (2 - mx - mn) }
            if r == mx { h = (g - bl) / (mx - mn) }
            else if g == mx { h = 2 + (bl - r) / (mx - mn) }
            else if bl == mx { h = 4 + (r - g) / (mx - mn) }
        }
        h /= 6
        hue = Int(h * 256)
        saturation = min(max(Int(s * 256), 0), 255)
        lightness = min(max(Int(l * 256), 0), 255)
        luminance = max(Int((l > 0.5 ? (1 - l) * s : l * s) * 512), 1)
        chroma = Int(h * Double(luminance))
        let rh = min(max(hue + Int(Double.random(in: 0..<1) * 16) - 8, 0), 255)
        let rs = min(max(saturation + Int(Double.random(in: 0..<1) * 48) - 24, 0), 255)
        let rl = min(max(lightness + Int(Double.random(in: 0..<1) * 48) - 24, 0), 255)
        hsl = Self.decimateHSL(rh, rs, rl)
    }

    static func decimateHSL(_ hue: Int, _ saturation: Int, _ lightness: Int) -> Int {
        var s = saturation
        if lightness > 179 { s /= 2 }
        if lightness > 192 { s /= 2 }
        if lightness > 217 { s /= 2 }
        if lightness > 243 { s /= 2 }
        return ((hue / 4) << 10) + ((s / 32) << 7) + lightness / 2
    }
}

// MARK: - IdkType (identity kit / player body parts)

nonisolated struct IdkType {
    var type = -1
    var modelIDs: [Int]?
    var colorSrc = [Int](repeating: 0, count: 6), colorDst = [Int](repeating: 0, count: 6)
    var headModelIDs = [Int](repeating: -1, count: 5)
    var selectable = false

    init(_ b: Buffer, id: Int) throws {
        while true {
            let op = b.readU8()
            switch op {
            case 0: return
            case 1: type = b.readU8()
            case 2: modelIDs = (0..<b.readU8()).map { _ in b.readU16() }
            case 3: selectable = true
            case 40..<50: let i = op - 40; if i >= colorSrc.count { colorSrc += .init(repeating: 0, count: i - colorSrc.count + 1) }; colorSrc[i] = b.readU16()
            case 50..<60: let i = op - 50; if i >= colorDst.count { colorDst += .init(repeating: 0, count: i - colorDst.count + 1) }; colorDst[i] = b.readU16()
            case 60..<70: let i = op - 60; if i >= headModelIDs.count { headModelIDs += .init(repeating: -1, count: i - headModelIDs.count + 1) }; headModelIDs[i] = b.readU16()
            default: throw ConfigError.unknownOpcode(type: "idk", id: id, opcode: op, position: b.position - 1)
            }
        }
    }
}

// MARK: - SpotAnimType (graphics / "gfx")

nonisolated struct SpotAnimType {
    var modelID = 0, seqID = -1
    var scaleXY = 128, scaleZ = 128, rotation = 0
    var lightAmbient = 0, lightAttenuation = 0
    var colorSrc = [Int](repeating: 0, count: 6), colorDst = [Int](repeating: 0, count: 6)

    init(_ b: Buffer, id: Int) throws {
        while true {
            let op = b.readU8()
            switch op {
            case 0: return
            case 1: modelID = b.readU16()
            case 2: seqID = b.readU16()
            case 4: scaleXY = b.readU16()
            case 5: scaleZ = b.readU16()
            case 6: rotation = b.readU16()
            case 7: lightAmbient = b.readU8()
            case 8: lightAttenuation = b.readU8()
            case 40..<50: let i = op - 40; if i >= colorSrc.count { colorSrc += .init(repeating: 0, count: i - colorSrc.count + 1) }; colorSrc[i] = b.readU16()
            case 50..<60: let i = op - 50; if i >= colorDst.count { colorDst += .init(repeating: 0, count: i - colorDst.count + 1) }; colorDst[i] = b.readU16()
            default: throw ConfigError.unknownOpcode(type: "spotanim", id: id, opcode: op, position: b.position - 1)
            }
        }
    }
}

// MARK: - SeqType (animation sequences)

nonisolated struct SeqType {
    var frameCount = 0
    var transformIDs: [Int] = [], auxiliaryTransformIDs: [Int] = [], frameDuration: [Int] = []
    var loopFrameCount = -1
    var mask: [Int]?
    var forwardRenderPadding = false
    var priority = 5
    var rightHandOverride = -1, leftHandOverride = -1
    var loopCount = 99
    var moveStyle = -1, idleStyle = -1, replayStyle = 2

    init(_ b: Buffer, id: Int) throws {
        loop: while true {
            let op = b.readU8()
            switch op {
            case 0: break loop
            case 1:
                frameCount = b.readU8()
                transformIDs = []; auxiliaryTransformIDs = []; frameDuration = []
                for _ in 0..<frameCount {
                    transformIDs.append(b.readU16())
                    auxiliaryTransformIDs.append(u16OrNil(b.readU16()))
                    frameDuration.append(b.readU16())
                }
            case 2: loopFrameCount = b.readU16()
            case 3:
                let n = b.readU8()
                mask = (0..<n).map { _ in b.readU8() } + [9_999_999]
            case 4: forwardRenderPadding = true
            case 5: priority = b.readU8()
            case 6: rightHandOverride = b.readU16()
            case 7: leftHandOverride = b.readU16()
            case 8: loopCount = b.readU8()
            case 9: moveStyle = b.readU8()
            case 10: idleStyle = b.readU8()
            case 11: replayStyle = b.readU8()
            case 12: _ = b.read32()
            default: throw ConfigError.unknownOpcode(type: "seq", id: id, opcode: op, position: b.position - 1)
            }
        }
        if frameCount == 0 {
            frameCount = 1; transformIDs = [-1]; auxiliaryTransformIDs = [-1]; frameDuration = [-1]
        }
        if moveStyle == -1 { moveStyle = mask != nil ? 2 : 0 }
        if idleStyle == -1 { idleStyle = mask != nil ? 2 : 0 }
    }
}

// MARK: - LocType (scenery / "objects")

nonisolated struct LocType {
    var modelIDs: [Int]?
    var modelKinds: [Int]?
    var name: String?, examine: String?
    var srcColor: [Int]?, dstColor: [Int]?
    var sizeX = 1, sizeZ = 1
    var solid = true, blocksProjectiles = true, interactable = false
    var adjustToTerrain = false, dynamic = false, occludes = false
    var seqID = -1
    var decorOffset = 16
    var lightAmbient = 0, lightAttenuation = 0
    var options: [String?]?
    var mapfunctionIcon = -1, mapsceneIcon = -1
    var invert = false, castShadow = true
    var scaleX = 128, scaleZ = 128, scaleY = 128
    var interactionSideFlags = 0
    var translateX = 0, translateY = 0, translateZ = 0
    var important = false, decorative = false
    var supportsObj = -1
    var varbit = -1, varp = -1
    var overrideTypeIDs: [Int]?

    /// - Parameter lowmem: LocType.lowmem — in highmem, a second model list (op 1/5) is skipped, keeping the first.
    init(_ b: Buffer, id: Int, lowmem: Bool = false) throws {
        var interactableCode = -1
        loop: while true {
            let op = b.readU8()
            switch op {
            case 0: break loop
            case 1:
                let k = b.readU8()
                if k > 0 {
                    if modelIDs == nil || lowmem {
                        var ids = [Int](), kinds = [Int]()
                        for _ in 0..<k { ids.append(b.readU16()); kinds.append(b.readU8()) }
                        modelIDs = ids; modelKinds = kinds
                    } else { b.position += k * 3 }
                }
            case 2: name = b.readString()
            case 3: examine = b.readString()
            case 5:
                let k = b.readU8()
                if k > 0 {
                    if modelIDs == nil || lowmem {
                        modelKinds = nil
                        modelIDs = (0..<k).map { _ in b.readU16() }
                    } else { b.position += k * 2 }
                }
            case 14: sizeX = b.readU8()
            case 15: sizeZ = b.readU8()
            case 17: solid = false
            case 18: blocksProjectiles = false
            case 19: interactableCode = b.readU8(); if interactableCode == 1 { interactable = true }
            case 21: adjustToTerrain = true
            case 22: dynamic = true
            case 23: occludes = true
            case 24: seqID = u16OrNil(b.readU16())
            case 28: decorOffset = b.readU8()
            case 29: lightAmbient = b.read8()
            case 39: lightAttenuation = b.read8()
            case 30..<39:
                if options == nil { options = .init(repeating: nil, count: 5) }
                let i = op - 30
                if i >= options!.count { options! += .init(repeating: nil, count: i - options!.count + 1) }
                options![i] = option(b.readString())
            case 40:
                let n = b.readU8()
                var s = [Int](), d = [Int]()
                for _ in 0..<n { s.append(b.readU16()); d.append(b.readU16()) }
                srcColor = s; dstColor = d
            case 60: mapfunctionIcon = b.readU16()
            case 62: invert = true
            case 64: castShadow = false
            case 65: scaleX = b.readU16()
            case 66: scaleZ = b.readU16()
            case 67: scaleY = b.readU16()
            case 68: mapsceneIcon = b.readU16()
            case 69: interactionSideFlags = b.readU8()
            case 70: translateX = b.read16()
            case 71: translateY = b.read16()
            case 72: translateZ = b.read16()
            case 73: important = true
            case 74: decorative = true
            case 75: supportsObj = b.readU8()
            case 77:
                varbit = u16OrNil(b.readU16())
                varp = u16OrNil(b.readU16())
                let n = b.readU8()
                overrideTypeIDs = (0...n).map { _ in u16OrNil(b.readU16()) }
            default: throw ConfigError.unknownOpcode(type: "loc", id: id, opcode: op, position: b.position - 1)
            }
        }
        if interactableCode == -1 {
            interactable = modelIDs != nil && (modelKinds == nil || modelKinds![0] == 10)
            if options != nil { interactable = true }
        }
        if decorative { solid = false; blocksProjectiles = false }
        if supportsObj == -1 { supportsObj = solid ? 1 : 0 }
    }
}

// MARK: - ObjType (items)

nonisolated struct ObjType {
    var modelID = 0
    var name: String?, examine: String?
    var srcColor: [Int]?, dstColor: [Int]?
    var iconZoom = 2000, iconPitch = 0, iconYaw = 0, iconRoll = 0, iconOffsetX = 0, iconOffsetY = 0
    var stackable = false
    var cost = 1
    var members = false
    var options: [String?]?, inventoryOptions: [String?]?
    var maleModelID0 = -1, maleModelID1 = -1, maleModelID2 = -1, maleOffsetY = 0
    var femaleModelID0 = -1, femaleModelID1 = -1, femaleModelID2 = -1, femaleOffsetY = 0
    var maleHeadModelID0 = -1, maleHeadModelID1 = -1, femaleHeadModelID0 = -1, femaleHeadModelID1 = -1
    var stackID: [Int]?, stackCount: [Int]?
    var linkedID = -1, certificateID = -1
    var scaleX = 128, scaleZ = 128, scaleY = 128
    var lightAmbient = 0, lightAttenuation = 0
    var team = 0

    init(_ b: Buffer, id: Int) throws {
        while true {
            let op = b.readU8()
            switch op {
            case 0: return
            case 1: modelID = b.readU16()
            case 2: name = b.readString()
            case 3: examine = b.readString()
            case 4: iconZoom = b.readU16()
            case 5: iconPitch = b.readU16()
            case 6: iconYaw = b.readU16()
            case 7: iconOffsetX = b.readU16(); if iconOffsetX > 32767 { iconOffsetX -= 0x10000 }
            case 8: iconOffsetY = b.readU16(); if iconOffsetY > 32767 { iconOffsetY -= 0x10000 }
            case 10: _ = b.readU16()
            case 11: stackable = true
            case 12: cost = b.read32()
            case 16: members = true
            case 23: maleModelID0 = b.readU16(); maleOffsetY = b.read8()
            case 24: maleModelID1 = b.readU16()
            case 25: femaleModelID0 = b.readU16(); femaleOffsetY = b.read8()
            case 26: femaleModelID1 = b.readU16()
            case 30..<35:
                if options == nil { options = .init(repeating: nil, count: 5) }
                options![op - 30] = option(b.readString())
            case 35..<40:
                if inventoryOptions == nil { inventoryOptions = .init(repeating: nil, count: 5) }
                inventoryOptions![op - 35] = b.readString()
            case 40:
                let n = b.readU8()
                var s = [Int](), d = [Int]()
                for _ in 0..<n { s.append(b.readU16()); d.append(b.readU16()) }
                srcColor = s; dstColor = d
            case 78: maleModelID2 = b.readU16()
            case 79: femaleModelID2 = b.readU16()
            case 90: maleHeadModelID0 = b.readU16()
            case 91: femaleHeadModelID0 = b.readU16()
            case 92: maleHeadModelID1 = b.readU16()
            case 93: femaleHeadModelID1 = b.readU16()
            case 95: iconRoll = b.readU16()
            case 97: linkedID = b.readU16()
            case 98: certificateID = b.readU16()
            case 100..<110:
                if stackID == nil { stackID = .init(repeating: 0, count: 10); stackCount = .init(repeating: 0, count: 10) }
                stackID![op - 100] = b.readU16(); stackCount![op - 100] = b.readU16()
            case 110: scaleX = b.readU16()
            case 111: scaleZ = b.readU16()
            case 112: scaleY = b.readU16()
            case 113: lightAmbient = b.read8()
            case 114: lightAttenuation = b.read8() * 5
            case 115: team = b.readU8()
            default: throw ConfigError.unknownOpcode(type: "obj", id: id, opcode: op, position: b.position - 1)
            }
        }
    }
}

// MARK: - NPCType

nonisolated struct NPCType {
    var modelIDs: [Int]?
    var name: String?, examine: String?
    var size = 1
    var seqStandID = -1, seqWalkID = -1, seqTurnAroundID = -1, seqTurnLeftID = -1, seqTurnRightID = -1
    var options: [String?]?
    var colorSrc: [Int]?, colorDst: [Int]?
    var headModelIDs: [Int]?
    var showOnMinimap = true
    var level = -1
    var scaleXY = 128, scaleZ = 128
    var important = false
    var lightAmbient = 0, lightAttenuation = 0
    var headicon = -1
    var turnSpeed = 32
    var varbitID = -1, varpID = -1
    var overrides: [Int]?
    var interactable = true

    init(_ b: Buffer, id: Int) throws {
        while true {
            let op = b.readU8()
            switch op {
            case 0: return
            case 1: modelIDs = (0..<b.readU8()).map { _ in b.readU16() }
            case 2: name = b.readString()
            case 3: examine = b.readString()
            case 12: size = b.read8()
            case 13: seqStandID = b.readU16()
            case 14: seqWalkID = b.readU16()
            case 17: seqWalkID = b.readU16(); seqTurnAroundID = b.readU16(); seqTurnLeftID = b.readU16(); seqTurnRightID = b.readU16()
            case 30..<40:
                if options == nil { options = .init(repeating: nil, count: 5) }
                let i = op - 30
                if i >= options!.count { options! += .init(repeating: nil, count: i - options!.count + 1) }
                options![i] = option(b.readString())
            case 40:
                let n = b.readU8()
                var s = [Int](), d = [Int]()
                for _ in 0..<n { s.append(b.readU16()); d.append(b.readU16()) }
                colorSrc = s; colorDst = d
            case 60: headModelIDs = (0..<b.readU8()).map { _ in b.readU16() }
            case 90, 91, 92: _ = b.readU16()
            case 93: showOnMinimap = false
            case 95: level = b.readU16()
            case 97: scaleXY = b.readU16()
            case 98: scaleZ = b.readU16()
            case 99: important = true
            case 100: lightAmbient = b.read8()
            case 101: lightAttenuation = b.read8() * 5
            case 102: headicon = b.readU16()
            case 103: turnSpeed = b.readU16()
            case 106:
                varbitID = u16OrNil(b.readU16())
                varpID = u16OrNil(b.readU16())
                let n = b.readU8()
                overrides = (0...n).map { _ in u16OrNil(b.readU16()) }
            case 107: interactable = false
            default: throw ConfigError.unknownOpcode(type: "npc", id: id, opcode: op, position: b.position - 1)
            }
        }
    }
}
