//
//  SceneLighting.swift
//  Modern lighting rig (project decision: RealityKit lighting replaces the
//  317's baked palette lighting).
//
//  - Sun: shadow-casting directional light aimed along the original client's
//    object light vector (-50, -10, -50). Converted to RealityKit space that
//    points toward the light from (-50, 10, 50), i.e. from above, west and south.
//  - Ambient: image-based light from a small procedurally generated sky/ground
//    gradient. No bundled assets.
//

import CoreGraphics
import Foundation
import RealityKit
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

@MainActor
enum SceneLighting {
    private static let rigName = "lighting-rig"

    /// - Parameters:
    ///   - previewFloor: adds the small shadow-catcher plane used by the model/NPC viewers.
    ///   - shadowDistance: metres covered by the sun's shadow map (1 tile = 1 m).
    static func install(in root: Entity, previewFloor: Bool = true, shadowDistance: Float = 8) async {
        guard root.findEntity(named: rigName) == nil else { return }
        let rig = Entity()
        rig.name = rigName

        let sun = DirectionalLight()
        sun.light.intensity = 3000
        sun.shadow = DirectionalLightComponent.Shadow(maximumDistance: shadowDistance, depthBias: 2)
        let towardLight = simd_normalize(SIMD3<Float>(-50, 10, 50))
        sun.look(at: .zero, from: towardLight * 5, relativeTo: nil)
        rig.addChild(sun)

        // Floor to receive shadows (1 tile = 1 m after normalisation in the viewer).
        var floorMaterial = PhysicallyBasedMaterial()
        floorMaterial.baseColor = .init(tint: PlatformColor(red: 0.32, green: 0.30, blue: 0.24, alpha: 1))
        floorMaterial.roughness = 1.0
        let floor = ModelEntity(mesh: .generatePlane(width: 6, depth: 6), materials: [floorMaterial])
        if previewFloor { rig.addChild(floor) }

        if let image = gradientEnvironmentImage(),
           let env = try? await EnvironmentResource(equirectangular: image, withName: "sky") {
            root.components.set(ImageBasedLightComponent(source: .single(env), intensityExponent: 0.5))
            floor.components.set(ImageBasedLightReceiverComponent(imageBasedLight: root))
        }
        root.addChild(rig)
    }

    static func receive(_ entity: Entity, from root: Entity, castsShadow: Bool) {
        if root.components.has(ImageBasedLightComponent.self) {
            entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: root))
        }
        entity.components.set(DynamicLightShadowComponent(castsShadow: castsShadow))
    }

    static func clearModels(in root: Entity) {
        for child in root.children where child.name != rigName { child.removeFromParent() }
    }

    /// 64×32 equirectangular gradient: pale sky above, warm earth below.
    private static func gradientEnvironmentImage() -> CGImage? {
        let w = 64, h = 32
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            let t = Float(y) / Float(h - 1)          // 0 = zenith, 1 = nadir
            let sky = SIMD3<Float>(0.62, 0.74, 0.92), horizon = SIMD3<Float>(0.85, 0.85, 0.80), ground = SIMD3<Float>(0.30, 0.26, 0.20)
            let c = t < 0.5 ? simd_mix(sky, horizon, SIMD3(repeating: t * 2)) : simd_mix(horizon, ground, SIMD3(repeating: (t - 0.5) * 2))
            for x in 0..<w {
                let i = (y * w + x) * 4
                px[i] = UInt8(c.x * 255); px[i + 1] = UInt8(c.y * 255); px[i + 2] = UInt8(c.z * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
