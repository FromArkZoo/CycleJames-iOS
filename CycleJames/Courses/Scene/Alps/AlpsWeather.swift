import Foundation
import simd

/// The Stelvio's day: a clear June morning in the Vinschgau, cloud on the pass. The weather hangs on height alone, so it
/// closes in as the road climbs: sun to about 1,750 m, thinning light and a dusting of snow by the tree line, cloud and the
/// first flakes at Franzenshöhe (2,190 m), and a snowstorm at the top. The shaders have the same functions (`AlpsShaders.lib`).
enum AlpsWeather {
    static let sunAzimuthDeg: Double = 125, sunElevationDeg: Double = 47

    /// Unit vector to the sun, world axes (x east, y up, z south). The sky bake (bake_sky_alps.py) has the same.
    static let toSun: SIMD3<Float> = {
        let a = sunAzimuthDeg * .pi / 180, e = sunElevationDeg * .pi / 180
        return SIMD3(Float(sin(a) * cos(e)), Float(sin(e)), Float(-cos(a) * cos(e)))
    }()
    static let sunRight = simd_normalize(simd_cross(SIMD3<Float>(0, 1, 0), toSun))
    static let sunUp = simd_cross(toSun, sunRight)

    /// 0 the fine day, 1 inside the storm.
    static func storm(_ alt: Float) -> Float { smoothstepF(1780, 2460, alt) }
    /// The distance over which the air takes all but 1 / e of what is seen, metres.
    static func airLength(_ alt: Float) -> Float {
        exp(mix(log(24_000), log(900), smoothstepF(1720, 2560, alt)))
    }
    /// The sun's share of its fine-day strength.
    static func sun(_ alt: Float) -> Float { mix(1, 0.10, smoothstepF(1850, 2400, alt)) }
    /// The blue sky's light, and the white light of cloud and snow that takes over from it.
    static func skyLight(_ alt: Float) -> Float { mix(1, 0.30, storm(alt)) }
    static func cloudLight(_ alt: Float) -> Float { storm(alt) }
    /// Where the rider puts his jacket on, metres along the route: just past
    /// Franzenshöhe (2,223 m), in the first flakes, on 140 m of straight road
    /// (he has both hands off the bars for it).
    static let jacketAt = 18_365.0
    /// Falling snow, 0-1.
    static func snowfall(_ alt: Float) -> Float { smoothstepF(2080, 2520, alt) }
    /// Depth of the ploughed banks beside the road, metres.
    static func bankDepth(_ alt: Float) -> Float { 0.95 * smoothstepF(2330, 2700, alt) }

    private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
}
