//
//  Model+Animation.swift
//  Ports from Model.java: createLabelReferences, applyTransform(s), the
//  Model(int, Model[]) merge constructor, addVertex, set/copy, recolor, scale,
//  rotateY90/180 — everything needed to pose NPCs, players, objs and locs.
//
//  Integer arithmetic matches the Java exactly (Draw3D sin/cos tables, >> 16).
//

import Foundation

nonisolated enum Trig {
    /// Draw3D.sin / Draw3D.cos: 2048 steps per revolution, 16.16 fixed point.
    static let sin: [Int] = (0..<2048).map { Int(65536.0 * Foundation.sin(Double($0) * 0.0030679614999999999)) }
    static let cos: [Int] = (0..<2048).map { Int(65536.0 * Foundation.cos(Double($0) * 0.0030679614999999999)) }
}

nonisolated extension Model {

    // MARK: Merge (Model(int count, Model[] models))

    /// Merges models that will be animated together (labels preserved).
    convenience init(merging models: [Model]) {
        self.init(empty: ())
        var copyInfo = false, copyPriority = false, copyAlpha = false, copyLabels = false
        var vCap = 0, fCap = 0, tCap = 0
        priority = -1
        for m in models {
            vCap += m.vertexCount; fCap += m.faceCount; tCap += m.texturedFaceCount
            copyInfo = copyInfo || m.faceInfo != nil
            if m.facePriority != nil { copyPriority = true } else {
                if priority == -1 { priority = m.priority }
                if priority != m.priority { copyPriority = true }
            }
            copyAlpha = copyAlpha || m.faceAlpha != nil
            copyLabels = copyLabels || m.faceLabel != nil
        }
        vertexX = .init(repeating: 0, count: vCap); vertexY = vertexX; vertexZ = vertexX
        vertexLabel = .init(repeating: 0, count: vCap)
        faceVertexA = .init(repeating: 0, count: fCap); faceVertexB = faceVertexA; faceVertexC = faceVertexA
        texturedVertexA = .init(repeating: 0, count: tCap); texturedVertexB = texturedVertexA; texturedVertexC = texturedVertexA
        if copyInfo { faceInfo = .init(repeating: 0, count: fCap) }
        if copyPriority { facePriority = .init(repeating: 0, count: fCap) }
        if copyAlpha { faceAlpha = .init(repeating: 0, count: fCap) }
        if copyLabels { faceLabel = .init(repeating: 0, count: fCap) }
        var colors = [Int](repeating: 0, count: fCap)

        // Vertex dedup (addVertex) is O(n²) in the original; a hash map gives identical results.
        var lookup = [SIMD3<Int>: Int]()
        func add(_ src: Model, _ v: Int) -> Int {
            let key = SIMD3(src.vertexX[v], src.vertexY[v], src.vertexZ[v])
            if let i = lookup[key] { return i }
            let i = vertexCount
            vertexX[i] = key.x; vertexY[i] = key.y; vertexZ[i] = key.z
            if let l = src.vertexLabel { vertexLabel![i] = l[v] }
            lookup[key] = i
            vertexCount += 1
            return i
        }

        var tface = 0
        for m in models {
            for f in 0..<m.faceCount {
                if copyInfo {
                    var info = m.faceInfo?[f] ?? 0
                    if info & 2 == 2 { info += tface << 2 }
                    faceInfo![faceCount] = info
                }
                if copyPriority { facePriority![faceCount] = m.facePriority?[f] ?? m.priority }
                if copyAlpha { faceAlpha![faceCount] = m.faceAlpha?[f] ?? 0 }
                if copyLabels, let l = m.faceLabel { faceLabel![faceCount] = l[f] }
                colors[faceCount] = m.faceColor?[f] ?? 0
                faceVertexA[faceCount] = add(m, m.faceVertexA[f])
                faceVertexB[faceCount] = add(m, m.faceVertexB[f])
                faceVertexC[faceCount] = add(m, m.faceVertexC[f])
                faceCount += 1
            }
            for f in 0..<m.texturedFaceCount {
                texturedVertexA[texturedFaceCount] = add(m, m.texturedVertexA[f])
                texturedVertexB[texturedFaceCount] = add(m, m.texturedVertexB[f])
                texturedVertexC[texturedFaceCount] = add(m, m.texturedVertexC[f])
                texturedFaceCount += 1
            }
            tface += m.texturedFaceCount
        }
        faceColor = colors
        vertexX.removeLast(vCap - vertexCount); vertexY.removeLast(vCap - vertexCount); vertexZ.removeLast(vCap - vertexCount)
        vertexLabel!.removeLast(vCap - vertexCount)
    }

    // MARK: Copy for posing (Model.set)

    /// A copy whose vertex positions (and alpha) can be transformed without touching `self`.
    /// Topology, colours and label groups are shared by value (Swift CoW), matching Model.set.
    func posable() -> Model {
        let m = Model(empty: ())
        m.vertexCount = vertexCount; m.faceCount = faceCount; m.texturedFaceCount = texturedFaceCount
        m.vertexX = vertexX; m.vertexY = vertexY; m.vertexZ = vertexZ
        m.faceVertexA = faceVertexA; m.faceVertexB = faceVertexB; m.faceVertexC = faceVertexC
        m.texturedVertexA = texturedVertexA; m.texturedVertexB = texturedVertexB; m.texturedVertexC = texturedVertexC
        m.faceColor = faceColor; m.faceInfo = faceInfo; m.facePriority = facePriority; m.priority = priority
        m.faceAlpha = faceAlpha
        m.faceColorA = faceColorA; m.faceColorB = faceColorB; m.faceColorC = faceColorC
        m.labelVertices = labelVertices; m.labelFaces = labelFaces
        return m
    }

    // MARK: Labels

    func createLabelReferences() {
        if let labels = vertexLabel {
            let count = (labels.max() ?? 0) + 1
            var groups = [[Int]](repeating: [], count: count)
            for (v, l) in labels.enumerated() { groups[l].append(v) }
            labelVertices = groups
            vertexLabel = nil
        }
        if let labels = faceLabel {
            let count = (labels.max() ?? 0) + 1
            var groups = [[Int]](repeating: [], count: count)
            for (f, l) in labels.enumerated() { groups[l].append(f) }
            labelFaces = groups
            faceLabel = nil
        }
    }

    // MARK: Transforms

    func applyTransform(_ frame: SeqTransform?) {
        guard labelVertices != nil, let t = frame else { return }
        var base = SIMD3<Int>.zero
        for i in 0..<t.length {
            let b = t.bases[i]
            apply(type: t.skeleton.baseTypes[b], labels: t.skeleton.baseLabels[b], t.x[i], t.y[i], t.z[i], base: &base)
        }
    }

    /// Two-layer animation (e.g. walking legs + attacking arms). `mask` = SeqType.mask of the primary.
    func applyTransforms(primary: SeqTransform?, secondary: SeqTransform?, mask: [Int]?) {
        guard let primary else { return }
        guard let mask, let secondary else { applyTransform(primary); return }
        let skeleton = primary.skeleton
        for (frame, keepMasked) in [(primary, false), (secondary, true)] {
            var base = SIMD3<Int>.zero
            var counter = 0
            var maskBase = mask[counter]; counter += 1
            for i in 0..<frame.length {
                let b = frame.bases[i]
                while b > maskBase { maskBase = mask[counter]; counter += 1 }
                let isBase = skeleton.baseTypes[b] == 0
                if (keepMasked ? b == maskBase : b != maskBase) || isBase {
                    apply(type: skeleton.baseTypes[b], labels: skeleton.baseLabels[b], frame.x[i], frame.y[i], frame.z[i], base: &base)
                }
            }
        }
    }

    private func apply(type: Int, labels: [Int], _ x: Int, _ y: Int, _ z: Int, base: inout SIMD3<Int>) {
        guard let groups = labelVertices else { return }
        switch SeqSkeleton.Op(rawValue: type) {
        case .base:
            var sum = SIMD3<Int>.zero, count = 0
            for l in labels where l < groups.count {
                for v in groups[l] { sum &+= SIMD3(vertexX[v], vertexY[v], vertexZ[v]); count += 1 }
            }
            base = count > 0 ? SIMD3(sum.x / count + x, sum.y / count + y, sum.z / count + z) : SIMD3(x, y, z)
        case .translate:
            for l in labels where l < groups.count {
                for v in groups[l] { vertexX[v] += x; vertexY[v] += y; vertexZ[v] += z }
            }
        case .rotate:
            let pitch = (x & 0xFF) * 8, yaw = (y & 0xFF) * 8, roll = (z & 0xFF) * 8
            for l in labels where l < groups.count {
                for v in groups[l] {
                    var vx = vertexX[v] - base.x, vy = vertexY[v] - base.y, vz = vertexZ[v] - base.z
                    if roll != 0 {
                        let s = Trig.sin[roll], c = Trig.cos[roll]
                        let nx = (vy * s + vx * c) >> 16
                        vy = (vy * c - vx * s) >> 16
                        vx = nx
                    }
                    if pitch != 0 {
                        let s = Trig.sin[pitch], c = Trig.cos[pitch]
                        let ny = (vy * c - vz * s) >> 16
                        vz = (vy * s + vz * c) >> 16
                        vy = ny
                    }
                    if yaw != 0 {
                        let s = Trig.sin[yaw], c = Trig.cos[yaw]
                        let nx = (vz * s + vx * c) >> 16
                        vz = (vz * c - vx * s) >> 16
                        vx = nx
                    }
                    vertexX[v] = vx + base.x; vertexY[v] = vy + base.y; vertexZ[v] = vz + base.z
                }
            }
        case .scale:
            for l in labels where l < groups.count {
                for v in groups[l] {
                    vertexX[v] = (vertexX[v] - base.x) * x / 128 + base.x
                    vertexY[v] = (vertexY[v] - base.y) * y / 128 + base.y
                    vertexZ[v] = (vertexZ[v] - base.z) * z / 128 + base.z
                }
            }
        case .alpha:
            guard let faceGroups = labelFaces, faceAlpha != nil else { return }
            for l in labels where l < faceGroups.count {
                for f in faceGroups[l] { faceAlpha![f] = min(max(faceAlpha![f] + x * 8, 0), 255) }
            }
        case .none:
            break
        }
    }

    // MARK: Simple edits

    func recolor(_ src: Int, _ dst: Int) {
        guard faceColor != nil else { return }
        for f in 0..<faceCount where faceColor![f] == src { faceColor![f] = dst }
    }

    /// Model.scale — note the Java's argument order: y-scale uses `z`, z-scale uses `y`.
    func scale(_ x: Int, _ y: Int, _ z: Int) {
        for v in 0..<vertexCount {
            vertexX[v] = vertexX[v] * x / 128
            vertexY[v] = vertexY[v] * z / 128
            vertexZ[v] = vertexZ[v] * y / 128
        }
    }

    func translate(_ x: Int, _ y: Int, _ z: Int) {
        for v in 0..<vertexCount { vertexX[v] += x; vertexY[v] += y; vertexZ[v] += z }
    }

    /// Bakes the yaw that Model.draw applies at render time (2048 units per turn), same integer math.
    func rotateYaw(_ yaw: Int) {
        let yaw = yaw & 0x7FF
        guard yaw != 0 else { return }
        let s = Trig.sin[yaw], c = Trig.cos[yaw]
        for v in 0..<vertexCount {
            let x = vertexX[v], z = vertexZ[v]
            vertexX[v] = (z * s + x * c) >> 16
            vertexZ[v] = (z * c - x * s) >> 16
        }
    }

    func rotateY90() {
        for v in 0..<vertexCount { let t = vertexX[v]; vertexX[v] = vertexZ[v]; vertexZ[v] = -t }
    }

    func rotateY180() {
        for v in 0..<vertexCount { vertexZ[v] = -vertexZ[v] }
        for f in 0..<faceCount { swap(&faceVertexA[f], &faceVertexC[f]) }
    }

    // MARK: Normals for posed models

    /// Smooth vertex normals from the current pose, in client space (unnormalised sums
    /// of normalised face normals — the same accumulation as calculateNormals).
    func computeVertexNormals() {
        calculateNormals(ambient: 64, attenuation: 768, lightX: -50, lightY: -10, lightZ: -50, applyLighting: false, resetNormals: true)
    }
}
