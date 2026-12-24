import SceneKit
import CoreGraphics
import simd

/// Kit and bike colours, sRGB 0–1. The brand values mirror `CJColors`
/// (DesignSystem/Colors.swift); they are restated here as plain components
/// because the render thread can't touch SwiftUI colours.
enum RiderPalette {
    static let brandWarm1 = SIMD3<Float>(1.000, 0.784, 0.341) // CJColors.brandWarm1 #FFC857
    static let brandWarm2 = SIMD3<Float>(1.000, 0.549, 0.180) // CJColors.brandWarm2 #FF8C2E
    static let brandWarm3 = SIMD3<Float>(0.914, 0.294, 0.235) // CJColors.brandWarm3 #E94B3C
    static let accent     = SIMD3<Float>(0.000, 0.706, 0.847) // CJColors.accent #00b4d8
    static let navy       = SIMD3<Float>(0.059, 0.204, 0.376) // CJColors.card #0f3460
    static let midnight   = SIMD3<Float>(0.086, 0.129, 0.243) // CJColors.bgSecondary #16213e
    static let ink        = SIMD3<Float>(0.102, 0.102, 0.180) // CJColors.bgPrimary #1a1a2e

    static let skin       = SIMD3<Float>(0.80, 0.57, 0.44)
    static let hair       = SIMD3<Float>(0.17, 0.12, 0.09)
    static let lycraBlack = SIMD3<Float>(0.035, 0.037, 0.045)
    static let white      = SIMD3<Float>(0.93, 0.93, 0.92)
    static let tan        = SIMD3<Float>(0.62, 0.44, 0.26)

    /// Brand gradient (amber → orange → red) at `t ∈ [0, 1]`.
    static func warm(_ t: Float) -> SIMD3<Float> {
        let t = min(max(t, 0), 1)
        return t < 0.5
            ? simd_mix(brandWarm1, brandWarm2, SIMD3(repeating: t * 2))
            : simd_mix(brandWarm2, brandWarm3, SIMD3(repeating: t * 2 - 1))
    }

    static func cg(_ c: SIMD3<Float>, _ a: Float = 1) -> CGColor {
        CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: CGFloat(a))
    }
}

/// Small textures painted pixel by pixel at init (no image assets).
enum RiderTexture {
    /// `f(u, v)` returns sRGB colour + alpha. Row 0 is v = 0 (SceneKit's top).
    static func image(_ w: Int, _ h: Int, _ f: (Float, Float) -> SIMD4<Float>) -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for r in 0..<h {
            let v = (Float(r) + 0.5) / Float(h)
            for c in 0..<w {
                let u = (Float(c) + 0.5) / Float(w)
                let px = simd_clamp(f(u, v), SIMD4(repeating: 0), SIMD4(repeating: 1))
                let k = (r * w + c) * 4
                bytes[k] = UInt8(px.x * px.w * 255 + 0.5)
                bytes[k + 1] = UInt8(px.y * px.w * 255 + 0.5)
                bytes[k + 2] = UInt8(px.z * px.w * 255 + 0.5)
                bytes[k + 3] = UInt8(px.w * 255 + 0.5)
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func rgb(_ c: SIMD3<Float>, _ a: Float = 1) -> SIMD4<Float> { SIMD4(c, a) }

    /// Distance to a rounded box centred at `c` with half size `h`.
    static func roundBox(_ p: SIMD2<Float>, _ c: SIMD2<Float>, _ h: SIMD2<Float>, _ r: Float) -> Float {
        let q = abs(p - c) - h + SIMD2(repeating: r)
        return length(simd_max(q, .zero)) + min(max(q.x, q.y), 0) - r
    }
}

/// Every material the rider and bike use, created once and shared.
final class RiderMaterials {
    /// The frame's lacquer, and what is soft or printed (tape, hoods, saddle,
    /// bottle): both from one sheet (bike.py).
    let paint, soft: SCNMaterial
    let carbon: SCNMaterial
    let alloy: SCNMaterial
    let steel: SCNMaterial
    let chain: SCNMaterial
    let rotor: SCNMaterial
    let tyre: SCNMaterial
    let rim: SCNMaterial
    let spokes: SCNMaterial
    let spokeBlur: SCNMaterial

    /// His kit, skin and hard gear (one printed sheet each), what is black on
    /// him (straps, soles, the helmet's inside) and the lens.
    let kit, skin, gear, trim, lens: SCNMaterial
    /// His jacket and its inside, on the courses where he puts one on.
    let jacket, lining: SCNMaterial?

    /// Every material above, each carrying `skySurface`.
    var all: [SCNMaterial] {
        [paint, soft, carbon, alloy, steel, chain, rotor, tyre, rim, spokes, spokeBlur, kit, skin, gear, trim, lens] + [jacket, lining].compactMap { $0 }
    }

    /// The rider's share of the sky light (`RiderRig.setSkyVisibility`):
    /// the image-based light only, so the sun and its shadows are kept.
    /// `riderSky` is 1 in the open; an unset float would read 0 and black
    /// out the ambient. `riderSheen`: cloth and skin catch light at a
    /// glancing angle, on the fine hairs a smooth surface hasn't got (0 for
    /// everything hard).
    static let skySurface = """
    #pragma arguments
    float riderSky;
    float riderSheen;
    #pragma body
    \(skyBody)
    """
    /// The same lines for the worlds' own version of it (`AlpsShaders.riderSurface`).
    static let skyBody = """
    _surface.ambientOcclusion *= riderSky;
    float rG = 1.0 - saturate(dot(_surface.normal, _surface.view));
    _surface.diffuse.rgb += riderSheen * rG * rG * rG * (0.10 + _surface.diffuse.rgb);
    """

    init(quality: GraphicsQuality, jacket wantsJacket: Bool = false) {
        let texScale = quality == .battery ? 1 : 2

        func pbr(_ color: Any, metal: Float, rough: Float, name: String) -> SCNMaterial {
            let m = SCNMaterial()
            m.name = name
            m.lightingModel = .physicallyBased
            m.diffuse.contents = color
            m.metalness.contents = NSNumber(value: metal)
            m.roughness.contents = NSNumber(value: rough)
            m.diffuse.mipFilter = .linear
            m.diffuse.wrapS = .repeat
            m.diffuse.wrapT = .clamp
            return m
        }

        let P = RiderPalette.self

        carbon = pbr(P.cg(SIMD3(0.045, 0.047, 0.052)), metal: 0.1, rough: 0.32, name: "rider.carbon")
        carbon.clearCoat.contents = NSNumber(value: 0.6)
        carbon.clearCoatRoughness.contents = NSNumber(value: 0.15)
        alloy = pbr(P.cg(SIMD3(0.20, 0.21, 0.23)), metal: 0.85, rough: 0.33, name: "rider.alloy")
        steel = pbr(P.cg(SIMD3(0.62, 0.63, 0.65)), metal: 1.0, rough: 0.28, name: "rider.steel")

        let chainImg = RiderTexture.image(16, 32) { u, v in
            // One 25.4 mm pitch: outer plate, roller, inner plate, roller.
            let side = abs(sin(u * 2 * .pi)) > 0.5
            let roller = abs(v - 0.0) < 0.08 || abs(v - 1.0) < 0.08 || abs(v - 0.5) < 0.08
            var c: SIMD3<Float> = v < 0.5 ? SIMD3(0.30, 0.30, 0.31) : SIMD3(0.20, 0.20, 0.21)
            if roller { c = SIMD3(0.36, 0.36, 0.37) }
            return RiderTexture.rgb(side ? c : c * 0.75)
        }
        chain = pbr(chainImg as Any, metal: 0.85, rough: 0.45, name: "rider.chain")
        chain.diffuse.wrapT = .repeat

        // A brake disc: a brushed steel ring full of slots on six arms (the rest is as dark as a gap).
        let rotorImg = RiderTexture.image(128 * texScale, 128 * texScale) { u, v in
            let q = SIMD2(u - 0.5, v - 0.5) * 2, r = length(q), a = atan2(q.y, q.x)
            let gap = SIMD3<Float>(repeating: 0.03)
            if r > 0.79 {
                let turn = a * 18 / (2 * .pi) + (r - 0.89) * 5, f = abs(turn - floor(turn) - 0.5)
                if f < 0.17, abs(r - 0.89) < 0.055 { return RiderTexture.rgb(gap) }
                return RiderTexture.rgb(SIMD3(repeating: 0.66 + 0.05 * sin(r * 420)))
            }
            let arm = a * 6 / (2 * .pi) + (r - 0.5) * 0.55, f = abs(arm - floor(arm) - 0.5) * 2 * .pi / 6 * r
            if f < 0.055 || r < 0.36 { return RiderTexture.rgb(SIMD3(0.17, 0.17, 0.18)) }
            return RiderTexture.rgb(gap)
        }
        rotor = pbr(rotorImg as Any, metal: 0.9, rough: 0.34, name: "rider.rotor")
        rotor.diffuse.maxAnisotropy = 4

        // Tyre and rim: one sheet, a quarter of the way round.
        let hoops: Any = RiderModel.sheet("tyre_color", limit: quality == .battery ? 512 : 1024) as Any? ?? P.cg(SIMD3(0.05, 0.05, 0.05))
        tyre = pbr(hoops, metal: 0, rough: 0.72, name: "rider.tyre")
        tyre.diffuse.maxAnisotropy = 4

        rim = pbr(hoops, metal: 0.1, rough: 0.38, name: "rider.rim")
        rim.clearCoat.contents = NSNumber(value: 0.5)
        rim.clearCoatRoughness.contents = NSNumber(value: 0.18)
        spokes = pbr(P.cg(SIMD3(0.05, 0.05, 0.055)), metal: 0.7, rough: 0.35, name: "rider.spokes")

        // Spinning-spoke haze: denser toward the hub, where spokes converge.
        let blurImg = RiderTexture.image(4, 64) { _, v in
            let a = 0.10 + 0.22 * (1 - v) * (1 - v)
            return SIMD4(0.10, 0.10, 0.11, a)
        }
        spokeBlur = SCNMaterial()
        spokeBlur.name = "rider.spokeBlur"
        spokeBlur.lightingModel = .physicallyBased
        spokeBlur.diffuse.contents = blurImg
        spokeBlur.metalness.contents = NSNumber(value: 0.3)
        spokeBlur.roughness.contents = NSNumber(value: 0.5)
        spokeBlur.transparencyMode = .aOne
        spokeBlur.blendMode = .alpha
        spokeBlur.isDoubleSided = true
        spokeBlur.writesToDepthBuffer = false

        // MARK: The rider

        let limit = quality == .high ? 2048 : quality == .balanced ? 1536 : 1024
        func sheet(_ name: String, rough: Float, sheen: Float, shade: Bool = true) -> SCNMaterial {
            let m = pbr(RiderModel.sheet(name + "_color", limit: limit) as Any? ?? P.cg(P.navy), metal: 0, rough: rough, name: "rider." + name)
            func map(_ slot: SCNMaterialProperty, _ image: CGImage?) {
                guard let image else { return }
                slot.contents = image; slot.mipFilter = .linear; slot.wrapS = .clamp; slot.wrapT = .clamp
            }
            map(m.normal, RiderModel.sheet(name + "_normal", limit: limit))
            map(m.roughness, RiderModel.sheet(name + "_rough", limit: limit / 2))
            if shade { map(m.ambientOcclusion, RiderModel.sheet(name + "_ao", limit: limit / 2)) }
            m.diffuse.wrapS = .clamp
            for slot in [m.diffuse, m.normal, m.roughness] { slot.maxAnisotropy = quality == .battery ? 2 : 8 }
            m.setValue(NSNumber(value: sheen), forKey: "riderSheen")
            return m
        }
        kit = sheet("kit", rough: 0.62, sheen: 0.55)
        kit.isDoubleSided = false                                 // the hems are closed, and the inside costs a fifth more GPU time close up
        skin = sheet("skin", rough: 0.5, sheen: 0.25)
        gear = sheet("gear", rough: 0.32, sheen: 0, shade: false)
        gear.clearCoat.contents = NSNumber(value: 0.8)
        gear.clearCoatRoughness.contents = NSNumber(value: 0.08)
        trim = pbr(P.cg(SIMD3(0.045, 0.046, 0.05)), metal: 0, rough: 0.6, name: "rider.trim")
        lens = pbr(RiderModel.sheet("gear_color", limit: limit) as Any? ?? P.cg(P.brandWarm2), metal: 1, rough: 0.05, name: "rider.lens")

        paint = sheet("bike", rough: 0.3, sheen: 0, shade: false)
        paint.name = "rider.paint"
        paint.metalness.contents = NSNumber(value: 0.12)
        paint.clearCoat.contents = NSNumber(value: 1.0)
        paint.clearCoatRoughness.contents = NSNumber(value: 0.05)
        soft = pbr(paint.diffuse.contents as Any, metal: 0, rough: 0.6, name: "rider.soft")
        for (a, b) in [(soft.diffuse, paint.diffuse), (soft.normal, paint.normal), (soft.roughness, paint.roughness)] {
            (a.contents, a.mipFilter, a.wrapS, a.wrapT, a.maxAnisotropy) = (b.contents, .linear, .clamp, .clamp, b.maxAnisotropy)
        }

        jacket = wantsJacket ? sheet("jacket", rough: 0.45, sheen: 0.30) : nil
        lining = wantsJacket ? pbr(P.cg(SIMD3(0.23, 0.25, 0.30)), metal: 0, rough: 0.55, name: "rider.lining") : nil

        // Open sky until the ride says otherwise.
        for m in all {
            m.setValue(NSNumber(value: Float(1)), forKey: "riderSky")
            m.shaderModifiers = [.surface: Self.skySurface]
        }
    }
}
