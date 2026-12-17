//
//  PacketTable.swift
//  Generated from old_scape/src/main/java/PacketIn.java (opcode names and SIZE table).
//  Size: >= 0 fixed, -1 = u8 length prefix, -2 = u16 length prefix.
//

nonisolated enum ServerPacket: Int, CaseIterable {
    case resetAnims = 1
    case mapAnim = 4
    case ifSetmodel = 8
    case tabHint = 24
    case inputAmount = 27
    case updateInvPartial = 34
    case camShake = 35
    case varpSmall = 36
    case objAdd = 44
    case friendStatus = 50
    case updateInvFull = 53
    case zoneUpdate = 60
    case multizone = 61
    case zoneClear = 64
    case syncNpcs = 65
    case resetClientVarcache = 68
    case ifSetposition = 70
    case ifTab = 71
    case invClear = 72
    case rebuildRegion = 73
    case midiSong = 74
    case ifSetnpchead = 75
    case clearMapFlag = 78
    case ifSetscrollpos = 79
    case syncPlayers = 81
    case objCount = 84
    case zoneBase = 85
    case varpLarge = 87
    case ifViewport = 97
    case minimapToggle = 99
    case locDel = 101
    case setPlayerOp = 104
    case mapSound = 105
    case tabSelected = 106
    case camReset = 107
    case logout = 109
    case updateRunenergy = 110
    case updateRebootTimer = 114
    case mapProjectile = 117
    case midiJingle = 121
    case ifSetcolor = 122
    case ifSettext = 126
    case updateStat = 134
    case ifStopanim = 142
    case locPlayer = 147
    case locAdd = 151
    case objDel = 156
    case locChange = 160
    case ifChat = 164
    case camSetpos = 166
    case ifSethide = 171
    case synthSound = 174
    case lastLoginInfo = 176
    case camLookat = 177
    case ifSetplayerhead = 185
    case inputName = 187
    case messagePublic = 196
    case ifSetanim = 200
    case chatFilterSettings = 206
    case ifViewportOverlay = 208
    case ignoreList = 214
    case objReveal = 215
    case ifChatSticky = 218
    case ifClose = 219
    case friendlistLoaded = 221
    case ifSetangle = 230
    case updateRunweight = 240
    case rebuildRegionInstance = 241
    case ifSetobject = 246
    case ifViewportAndSidebar = 248
    case localPlayer = 249
    case messageGame = 253
    case hintArrow = 254
}

nonisolated enum PacketTable {
    /// PacketIn.SIZE, indexed by opcode.
    static let sizes: [Int] = [
        0, 0, 0, 0, 6, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
        0, 0, -2, 4, 3, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 6,
        0, 0, 9, 0, 0, -2, 0, 0, 0, 0, 0, 0, -2, 1, 0, 0,
        2, -2, 0, 0, 0, 0, 6, 3, 2, 4, 2, 4, 0, 0, 0, 4,
        0, -2, 0, 0, 7, 2, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 2, 0, 1, 0, 2, 0, 0, -1, 4, 1, 0, 0, 0, 1, 0,
        0, 0, 2, 0, 0, 15, 0, 0, 0, 4, 4, 0, 0, 0, -2, 0,
        0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0, 2, 0,
        0, 0, 0, 14, 0, 0, 0, 4, 0, 0, 0, 0, 3, 0, 0, 0,
        4, 0, 0, 0, 2, 0, 6, 0, 0, 0, 0, 3, 0, 0, 5, 0,
        10, 6, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, -1, 0, 0, 0, 4, 0, 0, 0, 0, 0, 3, 0,
        2, 0, 0, 0, 0, 0, -2, 7, 0, 0, 2, 0, 0, 1, 0, 0,
        0, 0, 0, 0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        2, -2, 0, 0, 0, 0, 6, 0, 4, 3, 0, 0, 0, -1, 6, 0,
    ]
}
