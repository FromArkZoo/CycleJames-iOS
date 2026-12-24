import SceneKit
import simd

/// The loft the saddle and the brake hoods are made with.
enum RiderLoft {
    /// Cross-section of a loft: half-width `a` along the section's x, front
    /// and back half-depths, and the section centre.
    struct Section {
        var a: Float
        var bNeg: Float
        var bPos: Float
        var cx: Float = 0
        var cy: Float = 0
    }

    /// Loft over axial coordinate `w ∈ span`, each section placed in 3D by
    /// `place(w, x, y)`. Both ends close with elliptical domes of the given
    /// lengths, so nothing is left open.
    static func domedLoft(
        _ mesh: inout RiderMesh,
        slot: Int = 0,
        span: ClosedRange<Float>,
        domeStart: Float,
        domeEnd: Float,
        rings: Int,
        around: Int,
        exponent: Float = 2,
        uv: ((Float, Float) -> SIMD2<Float>)? = nil,
        section: (Float) -> Section,
        place: @escaping (Float, Float, Float) -> SIMD3<Float>
    ) {
        let w0 = span.lowerBound, w1 = span.upperBound
        let lStart = domeStart * 1.4, lEnd = domeEnd * 1.4
        let total = lStart + (w1 - w0) + lEnd
        // Texture v is the axial fraction (domes clamp to 0 / 1), so kit
        // details land at fixed heights whatever the tessellation.
        let axial: (Float) -> Float = { t in min(max((t * total - lStart) / (w1 - w0), 0), 1) }
        let texture: (Float, Float) -> SIMD2<Float> = { t, th in
            uv?(axial(t), th) ?? SIMD2(th / (2 * .pi), axial(t))
        }
        mesh.surface(slot: slot, along: rings, around: around, uv: texture) { t, th in
            let s = t * total
            var w: Float, k: Float = 1, sec: Section
            if s < lStart {
                let phi = s / lStart * .pi / 2
                w = w0 - domeStart * cos(phi); k = sin(phi); sec = section(w0)
            } else if s > lStart + (w1 - w0) {
                let phi = (total - s) / lEnd * .pi / 2
                w = w1 + domeEnd * cos(phi); k = sin(phi); sec = section(w1)
            } else {
                w = w0 + (s - lStart); sec = section(w)
            }
            let e = RiderMath.superellipse(th, exponent)
            let bAvg = (sec.bNeg + sec.bPos) / 2, bDiff = (sec.bPos - sec.bNeg) / 2
            let x = sec.cx + k * sec.a * e.x
            let y = sec.cy + k * e.y * (bAvg + bDiff * e.y)
            return place(w, x, y)
        }
    }
}
