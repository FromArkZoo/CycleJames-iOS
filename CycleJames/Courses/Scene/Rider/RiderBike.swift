import SceneKit
import simd

/// Frame geometry of a 56 cm endurance-race road bike (stack 565, reach 390,
/// head 73°, seat 73.5°, chainstays 405, BB drop 72, wheelbase 990) on 700c
/// wheels. Points are in the rig frame: x right, y up from the road, −z
/// forward, with the wheelbase centred on the origin. `f` is metres forward
/// of the bottom bracket, `u` metres above the road.
enum BikeGeometry {
    static let wheelRadius: Float = 0.335
    static let crankLength: Float = 0.1725
    static let bbHeight: Float = 0.263
    static let rearAxleF: Float = -0.3985
    static let frontAxleF: Float = 0.5915
    /// The bottom bracket sits this far behind the rig origin.
    static let zBB: Float = 0.0965

    @inline(__always)
    static func p(_ f: Float, _ u: Float, _ x: Float = 0) -> SIMD3<Float> { SIMD3(x, u, zBB - f) }

    static var bb: SIMD3<Float> { p(0, bbHeight) }
    static var rearAxle: SIMD3<Float> { p(rearAxleF, wheelRadius) }
    static var frontAxle: SIMD3<Float> { p(frontAxleF, wheelRadius) }

    /// Along the seat tube from the BB centre, metres.
    static func seatTube(_ l: Float, _ x: Float = 0) -> SIMD3<Float> {
        p(-0.2840 * l, bbHeight + 0.9588 * l, x)
    }
    /// Along the steering axis from the top of the head tube (positive up).
    static func steerer(_ l: Float) -> SIMD3<Float> { p(0.390 - 0.2924 * l, 0.828 + 0.9563 * l) }

    /// Centre of the cleat / foot over each pedal, laterally.
    static let pedalLateral: Float = 0.105
    static let crankFace: Float = 0.060
    /// Saddle: top of the shell where the seat tube line meets it.
    static let saddleTop = seatTube(0.750)
    static let bigRingPitchRadius: Float = 0.1011
}

/// Meshes for what is turned or cut: brakes, gears, axles, wheels. (Frame,
/// bar, saddle and bottle are sculpted: scripts/courses/rider/bike.py.)
/// Static parts are merged into one geometry; parts that move (wheels,
/// crankset, pedals, chain) are built in their own frames.
enum RiderBikeMeshes {
    enum Slot: Int, CaseIterable { case carbon, alloy, steel }

    struct Detail {
        let around: Int
        let wheelAround: Int
        let spokes: Int
        let cogs: Int
        let teethSamples: Int

        init(_ q: GraphicsQuality) {
            switch q {
            case .high: around = 18; wheelAround = 96; spokes = 24; cogs = 12; teethSamples = 6
            case .balanced: around = 14; wheelAround = 72; spokes = 24; cogs = 12; teethSamples = 4
            case .battery: around = 10; wheelAround = 48; spokes = 16; cogs = 6; teethSamples = 3
            }
        }
    }

    private typealias B = BikeGeometry

    // MARK: Frame and everything bolted to it

    static func frame(_ d: Detail) -> RiderMesh {
        var m = RiderMesh(slots: Slot.allCases.count)
        let carbon = Slot.carbon.rawValue
        let alloy = Slot.alloy.rawValue, steel = Slot.steel.rawValue
        let n = d.around
        func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
        let side = SIMD3<Float>(1, 0, 0)

        // Thru-axles (fixed; the hubs turn on them).
        m.tube(slot: alloy, path: RiderPath([B.p(B.rearAxleF, 0.335, -0.080), B.p(B.rearAxleF, 0.335, 0.079)]), along: 1, around: 10,
               side: SIMD3(0, 1, 0), caps: true) { _ in SIMD2(0.0075, 0.0075) }
        m.tube(slot: alloy, path: RiderPath([B.p(B.frontAxleF, 0.335, -0.066), B.p(B.frontAxleF, 0.335, 0.064)]), along: 1, around: 10,
               side: SIMD3(0, 1, 0), caps: true) { _ in SIMD2(0.0075, 0.0075) }

        // Seatpost, clamp and rails.
        m.tube(slot: carbon, path: RiderPath([B.seatTube(0.48), B.seatTube(0.705)]), along: 3, around: n, side: side, caps: true) { _ in
            SIMD2(0.0136, 0.0136)
        }
        m.tube(slot: alloy, path: RiderPath([B.seatTube(0.712, -0.022), B.seatTube(0.712, 0.022)]), along: 1, around: 10,
               side: SIMD3(0, 1, 0), caps: true) { _ in SIMD2(0.010, 0.016) }
        for sx: Float in [-1, 1] {
            m.tube(slot: steel, path: RiderPath([B.p(-0.095, 0.956, sx * 0.010), B.p(-0.150, 0.942, sx * 0.022),
                                                 B.p(-0.270, 0.946, sx * 0.030), B.p(-0.300, 0.962, sx * 0.036)]),
                   along: 10, around: 6, side: side) { _ in SIMD2(0.0035, 0.0035) }
        }

        // Steerer spacers.
        m.tube(slot: carbon, path: RiderPath([B.steerer(-0.004), B.steerer(0.022)]), along: 1, around: n, side: side, caps: true) { _ in
            SIMD2(0.0195, 0.0195)
        }

        // Disc calipers.
        let rearCal = B.rearAxle + SIMD3(0, 0.072 * sin(0.42), -0.072 * cos(0.42))
        let rearTan = SIMD3<Float>(0, cos(0.42), sin(0.42))
        m.tube(slot: alloy, path: RiderPath([rearCal - rearTan * 0.026 + SIMD3(-0.053, 0, 0), rearCal + rearTan * 0.026 + SIMD3(-0.053, 0, 0)]),
               along: 2, around: 10, side: side, exponent: 3, caps: true) { _ in SIMD2(0.013, 0.016) }
        let frontAng: Float = 2.45
        let frontCal = B.frontAxle + SIMD3(0, 0.072 * sin(frontAng), -0.072 * cos(frontAng))
        let frontTan = SIMD3<Float>(0, cos(frontAng), sin(frontAng))
        m.tube(slot: alloy, path: RiderPath([frontCal - frontTan * 0.026 + SIMD3(-0.047, 0, 0), frontCal + frontTan * 0.026 + SIMD3(-0.047, 0, 0)]),
               along: 2, around: 10, side: side, exponent: 3, caps: true) { _ in SIMD2(0.013, 0.016) }

        // Front derailleur cage over the big ring, and its mount.
        for (x, h) in [(Float(0.061), Float(0.013)), (Float(0.041), Float(0.009))] {
            var pts = [SIMD3<Float>]()
            for k in 0...6 {
                let f = -0.050 + 0.090 * Float(k) / 6
                pts.append(B.p(f, B.bbHeight + sqrt(max(0.118 * 0.118 - f * f, 0)), x))
            }
            m.tube(slot: alloy, path: RiderPath(pts), along: 10, around: 6, side: side, exponent: 3, caps: true) { _ in SIMD2(0.0018, h) }
        }
        m.tube(slot: alloy, path: RiderPath([B.seatTube(0.135, 0.022), B.p(-0.046, 0.385, 0.050)]), along: 2, around: 8, side: SIMD3(0, 1, 0),
               exponent: 3, caps: true) { _ in SIMD2(0.010, 0.012) }

        // Rear derailleur: hanger, parallelogram body, cage plates and pulleys.
        let upperPulley = B.p(-0.366, 0.272, 0.040), lowerPulley = B.p(-0.402, 0.199, 0.040)
        m.tube(slot: alloy, path: RiderPath([B.p(-0.402, 0.322, 0.074), B.p(-0.414, 0.292, 0.084), B.p(-0.392, 0.276, 0.066), upperPulley + SIMD3(0.018, 0, 0)]),
               along: 10, around: 10, side: side, exponent: 2.6, caps: true) { t in SIMD2(lerp(0.010, 0.007, t), lerp(0.014, 0.011, t)) }
        for (x, w) in [(Float(0.052), Float(0.024)), (Float(0.029), Float(0.020))] {
            let a = SIMD3<Float>(x, upperPulley.y, upperPulley.z), b = SIMD3<Float>(x, lowerPulley.y, lowerPulley.z)
            m.tube(slot: alloy, path: RiderPath([a, b]), along: 4, around: 10, side: side, exponent: 2.2, caps: true) { t in
                SIMD2(0.0015, w * (0.92 + 0.16 * t))
            }
        }
        for c in [upperPulley, lowerPulley] {
            var pulley = RiderMesh()
            pulley.latheX(along: 8, around: 20, orientation: .flipped) { t in
                let a = t * 2 * .pi
                return SIMD2(0.0035 * cos(a), 0.0185 + 0.0025 * sin(a))
            }
            pulley.annulusX(x: 0.0036, inner: 0.004, outer: 0.0186, around: 20, facing: 1)
            pulley.annulusX(x: -0.0036, inner: 0.004, outer: 0.0186, around: 20, facing: -1)
            m.append(pulley, transform: RiderMath.translation(c), slotMap: [Slot.carbon.rawValue])
        }

        // The bottle's cage on the down tube.
        let dtDir = normalize(B.p(0.437, 0.690) - B.p(0.010, 0.282))
        let dtUp = normalize(cross(dtDir, SIMD3(1, 0, 0)))
        let normal = dtUp.y > 0 ? dtUp : -dtUp
        let bottleMid = B.p(0.010, 0.282) + dtDir * 0.255 + normal * 0.066
        for sx: Float in [-1, 1] {
            let off = SIMD3<Float>(sx * 0.0352, 0, 0) - normal * 0.006
            m.tube(slot: carbon, path: RiderPath([bottleMid - dtDir * 0.105 + off, bottleMid - dtDir * 0.045 + off, bottleMid + dtDir * 0.005 + off]),
                   along: 6, around: 6, side: side, caps: true) { _ in SIMD2(0.0032, 0.0032) }
        }
        m.tube(slot: carbon, path: RiderPath([bottleMid - dtDir * 0.112 + SIMD3(-0.03, 0, 0), bottleMid - dtDir * 0.112 + normal * 0.02,
                                              bottleMid - dtDir * 0.112 + SIMD3(0.03, 0, 0)]),
               along: 8, around: 6, side: dtDir, caps: true) { _ in SIMD2(0.0026, 0.0026) }
        return m
    }

    // MARK: Wheels (axle at the origin, turning about x)

    enum WheelSlot: Int, CaseIterable { case tyre, rim, alloy, steel, rotor }

    static func wheel(rear: Bool, _ d: Detail) -> RiderMesh {
        var m = RiderMesh(slots: WheelSlot.allCases.count)
        let tyre = WheelSlot.tyre.rawValue, rim = WheelSlot.rim.rawValue, alloy = WheelSlot.alloy.rawValue, steel = WheelSlot.steel.rawValue
        let rotor = WheelSlot.rotor.rawValue, n = d.wheelAround
        // 28 mm tyre with tan sidewalls; outer radius 0.335.
        // (Tyre and rim share a sheet, a quarter of the way round: bike.py `hoops`. Which way a ring like these faces has to be said:
        // `.auto` looks from the axle, where its inside and outside weigh the same.)
        m.latheX(slot: tyre, along: 20, around: n, orientation: .flipped, uv: { t, th in SIMD2(th * 2 / .pi, t * 0.5) }) { t in
            let a = t * 2 * .pi
            return SIMD2(0.0142 * cos(a), 0.3215 + 0.0135 * sin(a))
        }
        // 45 mm deep carbon rim.
        let rimProfile = RiderPath([
            SIMD3(0.0110, 0.3120, 0), SIMD3(0.0128, 0.3030, 0), SIMD3(0.0136, 0.2900, 0), SIMD3(0.0128, 0.2780, 0),
            SIMD3(0.0098, 0.2700, 0), SIMD3(0.0050, 0.2665, 0), SIMD3(0.0, 0.2660, 0), SIMD3(-0.0050, 0.2665, 0),
            SIMD3(-0.0098, 0.2700, 0), SIMD3(-0.0128, 0.2780, 0), SIMD3(-0.0136, 0.2900, 0), SIMD3(-0.0128, 0.3030, 0),
            SIMD3(-0.0110, 0.3120, 0), SIMD3(-0.0060, 0.3100, 0), SIMD3(0.0, 0.3090, 0), SIMD3(0.0060, 0.3100, 0),
        ], closed: true)
        m.latheX(slot: rim, along: 28, around: n, orientation: .natural, uv: { t, th in SIMD2(th * 2 / .pi, 0.5 + t * 0.5) }) { t in
            let p = rimProfile.point(t)
            return SIMD2(p.x, p.y)
        }
        // Hub shell with flanges.
        let right: Float = rear ? 0.071 : 0.050
        let hub = RiderPath([
            SIMD3(-0.052, 0.0090, 0), SIMD3(-0.044, 0.0160, 0), SIMD3(-0.034, 0.0160, 0), SIMD3(-0.031, 0.0300, 0),
            SIMD3(-0.027, 0.0300, 0), SIMD3(-0.022, 0.0170, 0), SIMD3(0.022, 0.0165, 0), SIMD3(0.027, 0.0300, 0),
            SIMD3(0.031, 0.0300, 0), SIMD3(0.034, 0.0160, 0), SIMD3(right, 0.0140, 0), SIMD3(right + 0.002, 0.0090, 0),
        ])
        m.latheX(slot: alloy, along: 22, around: 24) { t in
            let p = hub.point(t)
            return SIMD2(p.x, p.y)
        }
        // Disc rotor on the left (its holes and arms are painted: `RiderMaterials.rotor`).
        let rotorX: Float = rear ? -0.050 : -0.046
        let rOut: Float = rear ? 0.070 : 0.080
        for (x, f) in [(rotorX - 0.0009, Float(-1)), (rotorX + 0.0009, Float(1))] {
            m.discX(slot: rotor, x: x, inner: 0.016, outer: rOut, around: 48, facing: f)
        }
        // Lockring, and the valve.
        m.latheX(slot: alloy, along: 3, around: 20) { t in SIMD2(rotorX - 0.0050 + 0.0050 * t, 0.0195 - 0.0025 * abs(t * 2 - 1)) }
        m.tube(slot: alloy, path: RiderPath([SIMD3(0, 0.267 * cos(0.13), 0.267 * sin(0.13)), SIMD3(0, 0.226 * cos(0.13), 0.226 * sin(0.13))]), along: 2,
               around: 8, caps: true) { t in SIMD2(repeating: t > 0.75 ? 0.0020 : 0.0030) }
        m.latheX(slot: steel, along: 1, around: 48, orientation: .auto) { t in SIMD2(rotorX - 0.0009 + 0.0018 * t, rOut) }
        if rear {
            // Cassette, 11–34, largest cog inboard.
            let teeth: [Float] = [34, 30, 27, 24, 21, 19, 17, 15, 14, 13, 12, 11]
            let step = max(1, teeth.count / d.cogs)
            for i in stride(from: 0, to: teeth.count, by: step) {
                let r = teeth[i] * 0.0127 / (2 * .pi) + 0.0030
                let x = 0.0190 + Float(i) * 0.0037, count = teeth[i]
                // Each a toothed ring no deeper than the next one leaves in sight.
                let next = i + step < teeth.count ? teeth[i + step] * 0.0127 / (2 * .pi) - 0.006 : 0.0165
                m.ringX(slot: steel, inner: max(next - 0.004, 0.0165), outer: { th in
                    let ph = th * count / (2 * .pi), f = abs(ph - floor(ph) - 0.5) * 2
                    return r - 0.0050 + 0.0050 * (1 - RiderMath.smoothstep(0.25, 0.9, f))
                }, samples: Int(count) * max(d.teethSamples - 1, 2), x0: x - 0.0008, x1: x + 0.0008)
            }
            // The carrier behind the big cogs.
            m.annulusX(slot: alloy, x: 0.0176, inner: 0.0165, outer: 0.052, around: 24, facing: -1)
            m.latheX(slot: alloy, along: 1, around: 24) { t in SIMD2(0.017 + 0.050 * t, 0.0168) }
        }
        return m
    }

    /// Bladed spokes between the hub flanges and the rim, crossing in pairs.
    static func spokes(rear: Bool, _ d: Detail) -> RiderMesh {
        var m = RiderMesh()
        let count = d.spokes
        for k in 0..<count {
            let sx: Float = k % 2 == 0 ? 1 : -1
            let th = 2 * Float.pi * Float(k) / Float(count)
            let lead: Float = (k / 2) % 2 == 0 ? 0.32 : -0.32
            let hubTh = th + (rear || sx < 0 ? lead : 0)
            let hub = SIMD3<Float>(sx * 0.029, 0.028 * cos(hubTh), 0.028 * sin(hubTh))
            let rimP = SIMD3<Float>(sx * 0.0035, 0.2675 * cos(th), 0.2675 * sin(th))
            m.tube(path: RiderPath([hub, rimP]), along: 1, around: 4, side: SIMD3(1, 0, 0)) { _ in SIMD2(0.0009, 0.0017) }
        }
        return m
    }

    /// The translucent haze a spinning wheel's spokes make.
    static func spokeBlur(_ d: Detail) -> RiderMesh {
        var m = RiderMesh()
        m.surface(along: 1, around: d.wheelAround / 2, orientation: .natural, uv: { t, th in SIMD2(th / (2 * .pi), t) }) { t, th in
            let r = 0.030 + (0.266 - 0.030) * t
            return SIMD3(0, r * cos(th), r * sin(th))
        }
        return m
    }

    // MARK: Crankset (BB at the origin, right arm pointing up at zero angle)

    enum CrankSlot: Int, CaseIterable { case arms, rings }

    static func crankset(_ d: Detail) -> RiderMesh {
        var m = RiderMesh(slots: CrankSlot.allCases.count)
        let arms = CrankSlot.arms.rawValue, rings = CrankSlot.rings.rawValue
        let L = BikeGeometry.crankLength
        func hull(length: Float, r0: Float, r1: Float, angle: Float, samples: Int = 10) -> [SIMD2<Float>] {
            let a = acos(min(max((r0 - r1) / length, -1), 1))
            var pts = [SIMD2<Float>]()
            for k in 0...samples {
                let th = -a + 2 * a * Float(k) / Float(samples)
                pts.append(SIMD2(length + r1 * cos(th), r1 * sin(th)))
            }
            for k in 0...samples * 2 {
                let th = a + (2 * .pi - 2 * a) * Float(k) / Float(samples * 2)
                pts.append(SIMD2(r0 * cos(th), r0 * sin(th)))
            }
            let c = cos(angle), s = sin(angle)
            return pts.map { SIMD2($0.x * c - $0.y * s, $0.x * s + $0.y * c) }
        }
        // Arms, hollow-forged: rounded in section and at both ends; right along +y, left along −y.
        for sx: Float in [1, -1] {
            let end0: Float = 0.0205, end1: Float = 0.0135, span = L + end0 + end1
            func y(_ t: Float) -> Float { -end0 + span * t }
            m.tube(slot: arms, path: RiderPath([SIMD3(sx * 0.0665, -sx * end0, 0), SIMD3(sx * 0.0670, sx * L * 0.35, 0), SIMD3(sx * 0.0745, sx * (L + end1), 0)]),
                   along: 34, around: d.around + 4, side: SIMD3(0, 0, 1), exponent: 2.8, caps: true) { t in
                let v = y(t), r = RiderMath.mix(0.0205, 0.0130, RiderMath.smoothstep(0, 0.75, v / L)) * (1 - 0.10 * sin(min(max(v / L, 0), 1) * .pi))
                let e = v < 0 ? sqrt(max(1 - v * v / (end0 * end0), 0.004)) : v > L ? sqrt(max(1 - (v - L) * (v - L) / (end1 * end1), 0.004)) : 1
                return SIMD2(r * e, RiderMath.mix(0.0085, 0.0066, t) * (0.45 + 0.55 * e))
            }
            m.tube(slot: rings, path: RiderPath([SIMD3(sx * 0.0735, 0, 0), SIMD3(sx * 0.0762, 0, 0)]), along: 1, around: 16, side: SIMD3(0, 1, 0), caps: true) { _ in SIMD2(0.0095, 0.0095) }
        }
        // Spindle and the four-arm spider.
        m.tube(slot: arms, path: RiderPath([SIMD3(-0.072, 0, 0), SIMD3(0.072, 0, 0)]), along: 1, around: 14, side: SIMD3(0, 1, 0), caps: true) { _ in
            SIMD2(0.0125, 0.0125)
        }
        for k in 0..<4 {
            let ang = Float.pi / 4 + Float(k) * .pi / 2
            m.extrudeX(slot: arms, outline: hull(length: 0.090, r0: 0.017, r1: 0.008, angle: ang, samples: 6), x0: 0.0510, x1: 0.0560)
            let c = SIMD3<Float>(0, 0.0905 * cos(ang), 0.0905 * sin(ang))
            m.tube(slot: rings, path: RiderPath([c + SIMD3(0.0555, 0, 0), c + SIMD3(0.0576, 0, 0)]), along: 1, around: 12, side: SIMD3(0, 1, 0), caps: true) { _ in SIMD2(0.0050, 0.0050) }
        }
        // Chainrings, 50/34.
        func teeth(_ count: Float, root: Float, tip: Float) -> (Float) -> Float {
            { th in
                let ph = th * count / (2 * .pi)
                let f = ph - floor(ph)
                let dd = abs(f - 0.5) * 2
                return root + (tip - root) * (1 - RiderMath.smoothstep(0.30, 0.85, dd))
            }
        }
        m.ringX(slot: rings, inner: 0.086, outer: teeth(50, root: 0.0985, tip: 0.1045), samples: 50 * d.teethSamples, x0: 0.0465, x1: 0.0505)
        m.ringX(slot: rings, inner: 0.058, outer: teeth(34, root: 0.0665, tip: 0.0725), samples: 34 * d.teethSamples, x0: 0.0395, x1: 0.0435)
        return m
    }

    // MARK: Pedal (spindle centre under the cleat at the origin; right side)

    enum PedalSlot: Int, CaseIterable { case body, spindle }

    static func pedal(_ d: Detail) -> RiderMesh {
        var m = RiderMesh(slots: PedalSlot.allCases.count)
        m.tube(slot: PedalSlot.spindle.rawValue, path: RiderPath([SIMD3(-0.040, 0, 0), SIMD3(0.014, 0, 0)]), along: 1, around: 10,
               side: SIMD3(0, 1, 0), caps: true) { _ in SIMD2(0.0075, 0.0075) }
        let prof = RiderProfile([[-0.032, 0.029, 0.002, -0.012], [0.0, 0.031, 0.002, -0.011], [0.030, 0.025, 0.001, -0.008], [0.044, 0.016, 0.000, -0.006]])
        RiderLoft.domedLoft(&m, slot: PedalSlot.body.rawValue, span: -0.032...0.044, domeStart: 0.006, domeEnd: 0.006, rings: 10,
                                  around: d.around, exponent: 3,
                                  section: { w in
                                      let top = prof(w, 1), bottom = prof(w, 2)
                                      return RiderLoft.Section(a: prof(w, 0), bNeg: (top - bottom) / 2, bPos: (top - bottom) / 2,
                                                                     cx: 0.002, cy: (top + bottom) / 2)
                                  },
                                  place: { w, x, y in SIMD3(x, y, -w) })
        return m
    }

    // MARK: Chain

    /// The chain loop on the 50 T ring and a 19 T cog, through the rear
    /// derailleur's S-bend. `v` counts 25.4 mm pitches along the loop.
    static func chain(_ d: Detail) -> RiderMesh {
        var pts = [SIMD3<Float>]()
        func arc(_ cf: Float, _ cu: Float, _ r: Float, _ x: Float, from a0: Float, to a1: Float, _ steps: Int) {
            for k in 0..<steps {
                let a = (a0 + (a1 - a0) * Float(k) / Float(steps)) * .pi / 180
                pts.append(B.p(cf + r * cos(a), cu + r * sin(a), x))
            }
        }
        let rc = B.bigRingPitchRadius, rCog: Float = 0.0384, rp: Float = 0.0185
        let xFront: Float = 0.0485, xRear: Float = 0.038
        arc(B.rearAxleF, B.wheelRadius, rCog, xRear, from: -90, to: -270, 16)        // cog, around the back
        arc(0, B.bbHeight, rc, xFront, from: 90, to: -90, 30)                         // chainring, around the front
        arc(-0.402, 0.199, rp, xRear + 0.002, from: -90, to: -270, 10)                // lower pulley, around the back
        arc(-0.366, 0.272, rp, xRear + 0.002, from: -90, to: 90, 10)                  // upper pulley, around the front
        let path = RiderPath(pts, closed: true)
        let pitches = path.length / 0.0254
        var m = RiderMesh()
        m.tube(path: path, along: pts.count * 2, around: 6, side: SIMD3(1, 0, 0), exponent: 3,
               uv: { t, th in SIMD2(th / (2 * .pi), t * pitches) }) { _ in SIMD2(0.0036, 0.0042) }
        return m
    }
}
