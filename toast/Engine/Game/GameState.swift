//
//  GameState.swift
//  Client-side game state and the non-entity, non-zone packet handlers from
//  Game.java: varps, skills, run energy/weight, messages, friends/ignores,
//  chat settings, player options, hint arrow, tabs, interfaces & inventories,
//  camera (cutscene + shake), music/jingles/sounds, timers, misc flags.
//
//  "redraw*" flags from the software renderer are not needed: SwiftUI/RealityKit
//  observe state directly. Audio playback is queued here and played by the
//  audio layer (MIDI/soundfont decision pending).
//

import Foundation

nonisolated final class GameState {

    // MARK: Data from the cache

    let config: ConfigStore
    let interfaces: InterfaceSet?

    init(config: ConfigStore, interfaces: InterfaceSet?) {
        self.config = config
        self.interfaces = interfaces
    }

    /// Game.levelExperience: XP needed for levels 2...100.
    static let levelExperience: [Int] = {
        var acc = 0
        return (0..<99).map { i in
            let level = i + 1
            acc += Int(Double(level) + 300 * pow(2, Double(level) / 7))
            return acc / 4
        }
    }()

    // MARK: Variables

    var varps = [Int](repeating: 0, count: 2000)
    var varCache = [Int](repeating: 0, count: 2000)

    // Settings driven by varp types (Game.updateVarp)
    var brightness = 0.8
    var musicEnabled = true, musicVolume = 0
    var soundEnabled = true, soundVolume = 0
    var mouseButtonsOption = 0, chatEffects = 0, splitPrivateChat = 0, bankArrangeMode = 0
    /// Fired when a setting changes that the renderer/audio must react to (brightness, volumes).
    var onSettingsChanged: (() -> Void)?

    // MARK: Skills / status

    var skillLevel = [Int](repeating: 0, count: 25)
    var skillBaseLevel = [Int](repeating: 0, count: 25)
    var skillExperience = [Int](repeating: 0, count: 25)
    var energy = 0
    var weightCarried = 0
    var systemUpdateTimer = 0
    var multizone = 0
    var minimapState = 0
    var isMember = false

    // MARK: Messages / social

    struct Message { var type: Int; var sender: String; var text: String }
    private(set) var messages: [Message] = []         // newest first, max 100
    var modalMessage: String?
    private var messageIDs = [Int](repeating: 0, count: 100)
    private var messageCounter = 0
    var friends: [(name37: Int64, name: String, world: Int)] = []
    var friendlistStatus = 0
    var ignores: [Int64] = []
    var publicChatSetting = 0, privateChatSetting = 0, tradeChatSetting = 0
    var overrideChat = 0
    /// Game.nodeID (world number), used to sort friends on this world first.
    var nodeID = 10
    var chatFilter: (String) -> String = { $0 }

    // Last login info
    var daysSinceRecoveriesChanged = 0, unreadMessages = 0, warnMembersInNonMembers = 0
    var lastAddress = 0, daysSinceLastLogin = 0

    // MARK: Interaction

    var playerOptions = [String?](repeating: nil, count: 5)
    var playerOptionPushDown = [Bool](repeating: false, count: 5)
    var hintType = 0, hintNPC = 0, hintPlayer = 0
    var hintTileX = 0, hintTileZ = 0, hintHeight = 0, hintOffsetX = 0, hintOffsetZ = 0
    var flagSceneTileX = 0, flagSceneTileZ = 0

    // MARK: Interfaces

    var tabInterfaceID = [Int](repeating: -1, count: 14)
    var selectedTab = 3
    var flashingTab = -1
    var viewportInterfaceID = -1, sidebarInterfaceID = -1, chatInterfaceID = -1
    var viewportOverlayInterfaceID = -1, stickyChatInterfaceID = -1
    var chatbackInputType = 0
    var chatbackInput = ""
    var showSocialInput = false
    var pressedContinueOption = false

    // MARK: Camera

    var cutscene = false
    var cutsceneSrc = (tileX: 0, tileZ: 0, height: 0, speed: 0, accel: 0)
    var cutsceneDst = (tileX: 0, tileZ: 0, height: 0, speed: 0, accel: 0)
    var camera = (x: 0, y: 0, z: 0, pitch: 0, yaw: 0)
    var cameraModifierEnabled = [Bool](repeating: false, count: 5)
    var cameraModifierJitter = [Int](repeating: 0, count: 5)
    var cameraModifierWobbleScale = [Int](repeating: 0, count: 5)
    var cameraModifierWobbleSpeed = [Int](repeating: 0, count: 5)
    var cameraModifierCycle = [Int](repeating: 0, count: 5)

    // MARK: Audio queues (played by the audio layer)

    var song = -1, nextSong = -1, nextSongDelay = 0, songFading = false
    struct Wave { let id: Int; let loops: Int; var delay: Int }
    var waves: [Wave] = []
    /// Asks the update server for a music file (store 2), as Game does via ondemand.request(2, song).
    var requestMidi: ((Int) -> Void)?
    var lowmem = false

    // MARK: Messages

    /// Game.addMessage
    func addMessage(_ type: Int, _ sender: String, _ text: String) {
        if type == 0 && stickyChatInterfaceID != -1 { modalMessage = text }
        messages.insert(Message(type: type, sender: sender, text: text), at: 0)
        if messages.count > 100 { messages.removeLast() }
    }

    private func isIgnored(_ name37: Int64) -> Bool { ignores.contains(name37) }

    // MARK: Dispatch

    /// Handles one packet. Returns false if the opcode is not a GameState packet.
    func handle(_ op: ServerPacket, _ b: Buffer, size: Int, world: WorldState?, heightAt: (Int, Int) -> Int) -> Bool {
        switch op {
        case .lastLoginInfo:
            daysSinceRecoveriesChanged = b.readU8C()
            unreadMessages = b.readU16A()
            warnMembersInNonMembers = b.readU8()
            lastAddress = b.read32ME()
            daysSinceLastLogin = b.readU16()
            if lastAddress != 0 && viewportInterfaceID == -1, let ifs = interfaces {
                // Opens the welcome/report screen by content type (650 / 655), as Game.readLastLoginInfo.
                let content = (daysSinceRecoveriesChanged != 201 || warnMembersInNonMembers == 1) ? 655 : 650
                closeInterfaces()
                for i in 0..<ifs.count where ifs[i]?.contentType == content { viewportInterfaceID = ifs[i]!.parentID; break }
            }
        case .camReset:
            cutscene = false
            for i in 0..<5 { cameraModifierEnabled[i] = false }
        case .camSetpos:
            cutscene = true
            cutsceneSrc = (b.readU8(), b.readU8(), b.readU16(), b.readU8(), b.readU8())
            if cutsceneSrc.accel >= 100 {
                camera.x = cutsceneSrc.tileX * 128 + 64
                camera.z = cutsceneSrc.tileZ * 128 + 64
                camera.y = heightAt(camera.x, camera.z) - cutsceneSrc.height
            }
        case .camLookat:
            cutscene = true
            cutsceneDst = (b.readU8(), b.readU8(), b.readU16(), b.readU8(), b.readU8())
            if cutsceneDst.accel >= 100 {
                let sx = cutsceneDst.tileX * 128 + 64, sz = cutsceneDst.tileZ * 128 + 64
                let sy = heightAt(sx, sz) - cutsceneDst.height
                let dx = sx - camera.x, dy = sy - camera.y, dz = sz - camera.z
                let dist = Int(Double(dx * dx + dz * dz).squareRoot())
                camera.pitch = min(max(Int(atan2(Double(dy), Double(dist)) * 325.949) & 0x7FF, 128), 383)
                camera.yaw = Int(atan2(Double(dx), Double(dz)) * -325.949) & 0x7FF
            }
        case .camShake:
            let type = b.readU8(), jitter = b.readU8(), wobble = b.readU8(), speed = b.readU8()
            guard type < 5 else { return true }
            cameraModifierEnabled[type] = true
            cameraModifierJitter[type] = jitter
            cameraModifierWobbleScale[type] = wobble
            cameraModifierWobbleSpeed[type] = speed
            cameraModifierCycle[type] = 0
        case .updateStat:
            let skill = b.readU8(), xp = b.read32RME(), level = b.readU8()
            guard skill < skillLevel.count else { return true }
            skillExperience[skill] = xp
            skillLevel[skill] = level
            skillBaseLevel[skill] = 1
            for i in 0..<98 where xp >= Self.levelExperience[i] { skillBaseLevel[skill] = i + 2 }
        case .midiSong:
            var next = b.readU16LE()
            if next == 65535 { next = -1 }
            if next != nextSong && musicEnabled && !lowmem && nextSongDelay == 0 {
                song = next; songFading = true
                if next >= 0 { requestMidi?(next) }
            }
            nextSong = next
        case .midiJingle:
            let next = b.readU16LEA(), delay = b.readU16A()
            if musicEnabled && !lowmem {
                song = next; songFading = false
                requestMidi?(next)
                nextSongDelay = delay
            }
        case .synthSound:
            let id = b.readU16(), loops = b.readU8(), delay = b.readU16()
            // + SoundTrack.delays[id], added once the sound archive is ported.
            if soundEnabled && !lowmem && waves.count < 50 { waves.append(Wave(id: id, loops: loops, delay: delay)) }
        case .setPlayerOp:
            let option = b.readU8C(), priority = b.readU8A()
            var text: String? = b.readString()
            if (1...5).contains(option) {
                if text?.lowercased() == "null" { text = nil }
                playerOptions[option - 1] = text
                playerOptionPushDown[option - 1] = priority == 0
            }
        case .messageGame:
            readMessageGame(b.readString())
        case .friendStatus:
            readFriendStatus(name37: b.read64(), world: b.readU8())
        case .updateRunenergy:
            energy = b.readU8()
        case .updateRunweight:
            weightCarried = b.read16()
        case .hintArrow:
            readHintArrow(b)
        case .messagePublic:
            let name37 = b.read64(), id = b.read32(), role = b.readU8()
            var ignore = messageIDs.contains(id)
            if role <= 1 && isIgnored(name37) { ignore = true }
            if !ignore && overrideChat == 0 {
                messageIDs[messageCounter] = id
                messageCounter = (messageCounter + 1) % 100
                var text = ChatCompression.unpack(b, length: size - 13)
                if role != 3 { text = chatFilter(text) }
                let name = Base37.formatName(Base37.decode(name37))
                switch role {
                case 2, 3: addMessage(7, "@cr2@" + name, text)
                case 1: addMessage(7, "@cr1@" + name, text)
                default: addMessage(3, name, text)
                }
            }
        case .ignoreList:
            ignores = (0..<(size / 8)).map { _ in b.read64() }
        case .chatFilterSettings:
            publicChatSetting = b.readU8(); privateChatSetting = b.readU8(); tradeChatSetting = b.readU8()
        case .varpLarge:
            setVarp(b.readU16LE(), b.read32RME())
        case .varpSmall:
            setVarp(b.readU16LE(), b.read8())
        case .resetClientVarcache:
            for id in 0..<varps.count where varps[id] != varCache[id] { varps[id] = varCache[id]; updateVarp(id) }
        case .tabHint:
            flashingTab = b.readU8S()
            if flashingTab == selectedTab { selectedTab = flashingTab == 3 ? 1 : 3 }
        case .tabSelected:
            selectedTab = b.readU8C()
        case .ifTab:
            var id = b.readU16()
            let tab = b.readU8A()
            if id == 65535 { id = -1 }
            if tab < tabInterfaceID.count { tabInterfaceID[tab] = id }
        case .friendlistLoaded:
            friendlistStatus = b.readU8()
        case .multizone:
            multizone = b.readU8()
        case .minimapToggle:
            minimapState = b.readU8()
        case .updateRebootTimer:
            systemUpdateTimer = b.readU16LE() * 30
        case .clearMapFlag:
            flagSceneTileX = 0
        case .resetAnims:
            if let world {
                for p in world.players { p?.primarySeqID = -1 }
                for n in world.npcs { n?.primarySeqID = -1 }
            }
        case .inputAmount: openChatInput(1)
        case .inputName: openChatInput(2)

        // Interfaces
        case .ifChatSticky:
            stickyChatInterfaceID = b.read16LEA()
        case .ifClose:
            openViewport(-1)
        case .ifViewport:
            let id = b.readU16(); interfaces?.resetAnimation(id); openViewport(id)
        case .ifViewportOverlay:
            let id = b.read16LE()
            if id >= 0 { interfaces?.resetAnimation(id) }
            viewportOverlayInterfaceID = id
        case .ifViewportAndSidebar:
            let viewport = b.readU16A(), sidebar = b.readU16()
            chatInterfaceID = -1; chatbackInputType = 0
            viewportInterfaceID = viewport; sidebarInterfaceID = sidebar
            pressedContinueOption = false
        case .ifStopanim:
            // Game.readIfStopAnim (despite the name, this opens a sidebar interface).
            let id = b.readU16LE()
            interfaces?.resetAnimation(id)
            chatInterfaceID = -1; chatbackInputType = 0
            sidebarInterfaceID = id; viewportInterfaceID = -1; pressedContinueOption = false
        case .ifChat:
            let id = b.readU16LE()
            interfaces?.resetAnimation(id)
            sidebarInterfaceID = -1
            chatInterfaceID = id; viewportInterfaceID = -1; pressedContinueOption = false
        case .ifSetplayerhead:
            let id = b.readU16LEA()
            if let c = interfaces?[id], let me = world?.localPlayer {
                c.modelType = InterfaceComponent.ModelType.player.rawValue
                if let npc = me.transmogrify { c.modelID = Int(Int32(truncatingIfNeeded: 0x1234_5678 + npc)) }
                else {
                    c.modelID = (me.colors[0] << 25) + (me.colors[4] << 20) + (me.appearances[0] << 15)
                        + (me.appearances[8] << 10) + (me.appearances[11] << 5) + me.appearances[1]
                }
            }
        case .ifSetnpchead:
            let npc = b.readU16LEA(), id = b.readU16LEA()
            if let c = interfaces?[id] { c.modelType = InterfaceComponent.ModelType.npc.rawValue; c.modelID = npc }
        case .ifSetposition:
            let x = b.read16(), y = b.read16LE(), id = b.readU16LE()
            if let c = interfaces?[id] { c.x = x; c.y = y }
        case .ifSetscrollpos:
            let id = b.readU16LE()
            var pos = b.readU16A()
            if let c = interfaces?[id], c.type == 0 {
                pos = max(0, min(pos, c.scrollableHeight - c.height))
                c.scrollPosition = pos
            }
        case .ifSetobject:
            let id = b.readU16LE(), zoom = b.readU16(), obj = b.readU16()
            if let c = interfaces?[id] {
                if obj != 65535, obj < config.objs.count {
                    let t = config.objs[obj]
                    c.modelType = InterfaceComponent.ModelType.obj.rawValue
                    c.modelID = obj
                    c.modelPitch = t.iconPitch; c.modelYaw = t.iconYaw
                    c.modelZoom = zoom != 0 ? t.iconZoom * 100 / zoom : t.iconZoom
                } else {
                    c.modelType = InterfaceComponent.ModelType.none.rawValue
                }
            }
        case .ifSethide:
            let hide = b.readU8() == 1, id = b.readU16()
            interfaces?[id]?.hide = hide
        case .ifSettext:
            let text = b.readString(), id = b.readU16A()
            interfaces?[id]?.text = text
        case .ifSetmodel:
            let id = b.readU16LEA(), model = b.readU16()
            if let c = interfaces?[id] { c.modelType = InterfaceComponent.ModelType.normal.rawValue; c.modelID = model }
        case .ifSetcolor:
            let id = b.readU16LEA(), rgb555 = b.readU16LEA()
            let r = (rgb555 >> 10) & 0x1F, g = (rgb555 >> 5) & 0x1F, bl = rgb555 & 0x1F
            interfaces?[id]?.color = (r << 19) + (g << 11) + (bl << 3)
        case .ifSetangle:
            let zoom = b.readU16A(), id = b.readU16(), pitch = b.readU16(), yaw = b.readU16LEA()
            if let c = interfaces?[id] { c.modelPitch = pitch; c.modelYaw = yaw; c.modelZoom = zoom }
        case .ifSetanim:
            let id = b.readU16(), seq = b.read16()
            if let c = interfaces?[id] { c.seqID = seq; if seq == -1 { c.seqFrame = 0; c.seqCycle = 0 } }

        // Inventories (stored in interface components, as in the Java)
        case .invClear:
            if let c = interfaces?[b.readU16LE()] {
                // Java sets the id to -1 then 0 and leaves the count untouched; kept as-is.
                for s in c.inventorySlotObjID.indices { c.inventorySlotObjID[s] = 0 }
            }
        case .updateInvFull:
            let id = b.readU16()
            let c = interfaces?[id]
            let lastSlot = b.readU16()
            for slot in 0..<lastSlot {
                var count = b.readU8()
                if count == 255 { count = b.read32ME() }
                let obj = b.readU16LEA()
                if let c, slot < c.inventorySlotObjID.count { c.inventorySlotObjID[slot] = obj; c.inventorySlotObjCount[slot] = count }
            }
            if let c { for slot in lastSlot..<max(lastSlot, c.inventorySlotObjID.count) { c.inventorySlotObjID[slot] = 0; c.inventorySlotObjCount[slot] = 0 } }
        case .updateInvPartial:
            let c = interfaces?[b.readU16()]
            while b.position < size {
                let slot = b.readUSmart(), obj = b.readU16()
                var count = b.readU8()
                if count == 255 { count = b.read32() }
                if let c, slot >= 0, slot < c.inventorySlotObjID.count { c.inventorySlotObjID[slot] = obj; c.inventorySlotObjCount[slot] = count }
            }
        default:
            return false
        }
        return true
    }

    // MARK: Helpers

    private func setVarp(_ id: Int, _ value: Int) {
        guard id >= 0, id < varps.count else { return }
        varCache[id] = value
        if varps[id] != value { varps[id] = value; updateVarp(id) }
    }

    /// Game.updateVarp — client settings keyed by VarpType.type.
    func updateVarp(_ id: Int) {
        guard id < config.varps.count else { return }
        let v = varps[id]
        switch config.varps[id].type {
        case 1:
            let table = [1: 0.9, 2: 0.8, 3: 0.7, 4: 0.6]
            if let b = table[v] { brightness = b; onSettingsChanged?() }
        case 3:
            let wasEnabled = musicEnabled
            if (0...3).contains(v) { musicVolume = -400 * v; musicEnabled = true }
            if v == 4 { musicEnabled = false }
            if musicEnabled != wasEnabled && !lowmem {
                if musicEnabled { song = nextSong; songFading = true; if song >= 0 { requestMidi?(song) } }
                nextSongDelay = 0
            }
            onSettingsChanged?()
        case 4:
            if (0...3).contains(v) { soundVolume = -400 * v; soundEnabled = true }
            if v == 4 { soundEnabled = false }
            onSettingsChanged?()
        case 5: mouseButtonsOption = v
        case 6: chatEffects = v
        case 8: splitPrivateChat = v
        case 9: bankArrangeMode = v
        default: break
        }
    }

    private func readMessageGame(_ s: String) {
        func request(_ suffix: String, type: Int, text: (String) -> String) -> Bool {
            guard s.hasSuffix(suffix), let colon = s.firstIndex(of: ":") else { return false }
            let name = String(s[..<colon])
            if !isIgnored(Base37.encode(name)) && overrideChat == 0 { addMessage(type, name, text(name)) }
            return true
        }
        if request(":tradereq:", type: 4, text: { _ in "wishes to trade with you." }) { return }
        if request(":duelreq:", type: 8, text: { _ in "wishes to duel with you." }) { return }
        if request(":chalreq:", type: 8, text: { _ in
            let start = s.index(after: s.firstIndex(of: ":")!)
            let end = s.index(s.endIndex, offsetBy: -9)
            return start < end ? String(s[start..<end]) : ""
        }) { return }
        addMessage(0, "", s)
    }

    private func readFriendStatus(name37: Int64, world: Int) {
        let name = Base37.formatName(Base37.decode(name37))
        if let i = friends.firstIndex(where: { $0.name37 == name37 }) {
            if friends[i].world != world {
                friends[i].world = world
                if world > 0 { addMessage(5, "", name + " has logged in.") }
                if world == 0 { addMessage(5, "", name + " has logged out.") }
            }
        } else if friends.count < 200 {
            friends.append((name37, name, world))
        }
        // Game.readFriendStatus bubble sort: this world first, then online, then offline.
        var sorted = false
        while !sorted {
            sorted = true
            for i in 0..<max(friends.count - 1, 0) {
                let a = friends[i].world, b = friends[i + 1].world
                if (a != nodeID && b == nodeID) || (a == 0 && b != 0) { friends.swapAt(i, i + 1); sorted = false }
            }
        }
    }

    private func readHintArrow(_ b: Buffer) {
        hintType = b.readU8()
        if hintType == 1 { hintNPC = b.readU16() }
        if (2...6).contains(hintType) {
            switch hintType {
            case 2: (hintOffsetX, hintOffsetZ) = (64, 64)
            case 3: (hintOffsetX, hintOffsetZ) = (0, 64)
            case 4: (hintOffsetX, hintOffsetZ) = (128, 64)
            case 5: (hintOffsetX, hintOffsetZ) = (64, 0)
            default: (hintOffsetX, hintOffsetZ) = (64, 128)
            }
            hintType = 2
            hintTileX = b.readU16(); hintTileZ = b.readU16(); hintHeight = b.readU8()
        }
        if hintType == 10 { hintPlayer = b.readU16() }
    }

    private func openChatInput(_ type: Int) {
        showSocialInput = false
        chatbackInputType = type
        chatbackInput = ""
    }

    /// Game.openViewportInterface
    func openViewport(_ id: Int) {
        sidebarInterfaceID = -1
        chatInterfaceID = -1
        chatbackInputType = 0
        viewportInterfaceID = id
        pressedContinueOption = false
    }

    func closeInterfaces() { openViewport(-1) }
}
