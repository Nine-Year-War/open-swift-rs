//
//  InterfaceTypes.swift
//  Data half of old_scape/.../IfType.java: decodes the "data" file of the
//  interface archive into a tree of components. Packets (IF_*) mutate these
//  at runtime; the 2D layer will draw them.
//
//  Images are kept as (sprite archive name, index) references and fonts as ids;
//  the 2D layer resolves them against the media archive / BitmapFont set.
//

nonisolated final class InterfaceComponent {
    enum Kind: Int { case parent = 0, unused = 1, inventory = 2, rect = 3, text = 4, image = 5, model = 6, inventoryText = 7, spellAction = 8 }
    enum OptionType: Int { case none = 0, standard = 1, spell = 2, close = 3, toggle = 4, select = 5, `continue` = 6 }
    enum ModelType: Int { case none = 0, normal = 1, npc = 2, player = 3, obj = 4, playerDesign = 5 }
    struct ImageRef: Equatable { let name: String; let index: Int }

    let id: Int
    let parentID: Int
    var type = 0
    var optionType = 0
    var contentType = 0
    var width = 0, height = 0
    var transparency = 0
    var delegateHover = -1
    var scriptComparator: [Int]?, scriptOperand: [Int]?
    var scripts: [[Int]]?

    // Parent
    var scrollableHeight = 0
    var scrollPosition = 0
    var hide = false
    var childID: [Int] = [], childX: [Int] = [], childY: [Int] = []
    /// Runtime position override (IF_SETPOSITION).
    var x = 0, y = 0

    // Inventory
    var inventorySlotObjID: [Int] = [], inventorySlotObjCount: [Int] = []
    var inventoryDraggable = false, inventoryInteractable = false, inventoryUsable = false, inventoryMoveReplaces = false
    var inventoryMarginX = 0, inventoryMarginY = 0
    var inventorySlotOffsetX: [Int] = [], inventorySlotOffsetY: [Int] = []
    var inventorySlotImage: [ImageRef?] = []
    var inventoryOptions: [String?] = []

    // Rect / text
    var fill = false
    var center = false
    var fontID = 0
    var shadow = false
    var text = "", activeText = ""
    var color = 0, activeColor = 0, hoverColor = 0, activeHoverColor = 0

    // Image
    var image: ImageRef?, activeImage: ImageRef?

    // Model
    var modelType = 0, modelID = 0
    var activeModelType = 0, activeModelID = 0
    var seqID = -1, activeSeqID = -1
    var seqFrame = 0, seqCycle = 0
    var modelZoom = 0, modelPitch = 0, modelYaw = 0

    // Options / spells
    var spellAction = "", spellName = ""
    var spellFlags = 0
    var option = ""

    init(id: Int, parentID: Int) { self.id = id; self.parentID = parentID }
}

nonisolated enum InterfaceError: Error { case missingData }

nonisolated final class InterfaceSet {
    private(set) var components: [InterfaceComponent?]

    subscript(id: Int) -> InterfaceComponent? { id >= 0 && id < components.count ? components[id] : nil }
    var count: Int { components.count }

    /// IfType.unpack (data file of the "interface" archive).
    init(archive: FileArchive) throws {
        guard let data = try archive.read("data") else { throw InterfaceError.missingData }
        let b = Buffer(data)
        var parentID = -1
        let count = b.readU16()
        var list = [InterfaceComponent?](repeating: nil, count: count)

        func imageRef(_ s: String) -> InterfaceComponent.ImageRef? {
            guard !s.isEmpty, let comma = s.lastIndex(of: ","), let index = Int(s[s.index(after: comma)...]) else { return nil }
            return .init(name: String(s[..<comma]), index: index)
        }

        while b.position < b.data.count {
            var id = b.readU16()
            if id == 65535 { parentID = b.readU16(); id = b.readU16() }
            let c = InterfaceComponent(id: id, parentID: parentID)
            if id < list.count { list[id] = c }
            c.type = b.readU8()
            c.optionType = b.readU8()
            c.contentType = b.readU16()
            c.width = b.readU16()
            c.height = b.readU16()
            c.transparency = b.readU8()
            let hover = b.readU8()
            c.delegateHover = hover != 0 ? ((hover - 1) << 8) + b.readU8() : -1

            let comparators = b.readU8()
            if comparators > 0 {
                var cmp = [Int](), ops = [Int]()
                for _ in 0..<comparators { cmp.append(b.readU8()); ops.append(b.readU16()) }
                c.scriptComparator = cmp; c.scriptOperand = ops
            }
            let scriptCount = b.readU8()
            if scriptCount > 0 { c.scripts = (0..<scriptCount).map { _ in (0..<b.readU16()).map { _ in b.readU16() } } }

            let kind = c.type
            if kind == 0 {
                c.scrollableHeight = b.readU16()
                c.hide = b.readU8() == 1
                let n = b.readU16()
                for _ in 0..<n { c.childID.append(b.readU16()); c.childX.append(b.read16()); c.childY.append(b.read16()) }
            }
            if kind == 1 { _ = b.readU16(); _ = b.readU8() }
            if kind == 2 {
                c.inventorySlotObjID = .init(repeating: 0, count: c.width * c.height)
                c.inventorySlotObjCount = c.inventorySlotObjID
                c.inventoryDraggable = b.readU8() == 1
                c.inventoryInteractable = b.readU8() == 1
                c.inventoryUsable = b.readU8() == 1
                c.inventoryMoveReplaces = b.readU8() == 1
                c.inventoryMarginX = b.readU8()
                c.inventoryMarginY = b.readU8()
                c.inventorySlotOffsetX = .init(repeating: 0, count: 20)
                c.inventorySlotOffsetY = .init(repeating: 0, count: 20)
                c.inventorySlotImage = .init(repeating: nil, count: 20)
                for slot in 0..<20 where b.readU8() == 1 {
                    c.inventorySlotOffsetX[slot] = b.read16()
                    c.inventorySlotOffsetY[slot] = b.read16()
                    c.inventorySlotImage[slot] = imageRef(b.readString())
                }
                c.inventoryOptions = (0..<5).map { _ in let s = b.readString(); return s.isEmpty ? nil : s }
            }
            if kind == 3 { c.fill = b.readU8() == 1 }
            if kind == 4 || kind == 1 {
                c.center = b.readU8() == 1
                c.fontID = b.readU8()
                c.shadow = b.readU8() == 1
            }
            if kind == 4 { c.text = b.readString(); c.activeText = b.readString() }
            if kind == 1 || kind == 3 || kind == 4 { c.color = b.read32() }
            if kind == 3 || kind == 4 { c.activeColor = b.read32(); c.hoverColor = b.read32(); c.activeHoverColor = b.read32() }
            if kind == 5 { c.image = imageRef(b.readString()); c.activeImage = imageRef(b.readString()) }
            if kind == 6 {
                var t = b.readU8()
                if t != 0 { c.modelType = 1; c.modelID = ((t - 1) << 8) + b.readU8() }
                t = b.readU8()
                if t != 0 { c.activeModelType = 1; c.activeModelID = ((t - 1) << 8) + b.readU8() }
                t = b.readU8()
                c.seqID = t != 0 ? ((t - 1) << 8) + b.readU8() : -1
                t = b.readU8()
                c.activeSeqID = t != 0 ? ((t - 1) << 8) + b.readU8() : -1
                c.modelZoom = b.readU16(); c.modelPitch = b.readU16(); c.modelYaw = b.readU16()
            }
            if kind == 7 {
                c.inventorySlotObjID = .init(repeating: 0, count: c.width * c.height)
                c.inventorySlotObjCount = c.inventorySlotObjID
                c.center = b.readU8() == 1
                c.fontID = b.readU8()
                c.shadow = b.readU8() == 1
                c.color = b.read32()
                c.inventoryMarginX = b.read16()
                c.inventoryMarginY = b.read16()
                c.inventoryInteractable = b.readU8() == 1
                c.inventoryOptions = (0..<5).map { _ in let s = b.readString(); return s.isEmpty ? nil : s }
            }
            if kind == 8 { c.spellAction = b.readString() }
            if c.optionType == 2 || kind == 2 {
                c.spellAction = b.readString(); c.spellName = b.readString(); c.spellFlags = b.readU16()
            }
            if [1, 4, 5, 6].contains(c.optionType) {
                c.option = b.readString()
                if c.option.isEmpty {
                    switch c.optionType {
                    case 1: c.option = "Ok"
                    case 4, 5: c.option = "Select"
                    case 6: c.option = "Continue"
                    default: break
                    }
                }
            }
        }
        components = list
    }

    /// Game.resetInterfaceAnimation
    func resetAnimation(_ id: Int) {
        guard let c = self[id] else { return }
        for child in c.childID {
            if child == -1 { break }
            guard let cc = self[child] else { continue }
            if cc.type == 1 { resetAnimation(cc.id) }
            cc.seqFrame = 0; cc.seqCycle = 0
        }
    }
}
