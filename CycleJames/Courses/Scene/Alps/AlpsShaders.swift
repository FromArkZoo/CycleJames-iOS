import Foundation

/// Metal shader modifiers of the alpine world. Heights are metres above the sea throughout (the scene's y).
enum AlpsShaders {
    private static func f(_ v: Double) -> String { String(format: "%.6f", v) }
    private static func f3(_ v: SIMD3<Float>) -> String { "float3(\(v.x), \(v.y), \(v.z))" }

    /// Shared functions. The numbers of `AlpsWeather` are repeated here; AlpsWeatherTests holds the two together.
    /// (One program holds every stage's copy, so it is guarded.)
    static let lib = """
    #pragma declaration
    #ifndef AL_LIB
    #define AL_LIB
    #define AL_SUN \(f3(AlpsWeather.toSun))
    static inline float alS(float a, float b, float x) { float t = saturate((x - a) / (b - a)); return t * t * (3.0 - 2.0 * t); }
    static inline float alStorm(float alt) { return alS(1780.0, 2460.0, alt); }
    static inline float alHash(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
    static inline float alNoise(float2 p) {
        float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
        return mix(mix(alHash(i), alHash(i + float2(1, 0)), f.x), mix(alHash(i + float2(0, 1)), alHash(i + float2(1, 1)), f.x), f.y);
    }
    static inline float alFbm(float2 p) { return alNoise(p) * 0.53 + alNoise(p * 2.07 + 17.3) * 0.29 + alNoise(p * 4.31 + 5.1) * 0.18; }
    // The light the air sends to the eye from direction v (world) in the weather at the eye.
    static inline float3 alAir(float3 v, float storm) {
        float2 h = v.xz / max(length(v.xz), 1e-4);
        float g = pow(saturate(0.5 + 0.5 * dot(h, \(sunH))), 4.25);
        float3 fine = float3(0.272, 0.396, 0.563) + float3(0.207, 0.296, 0.415) * g;
        float up = saturate(v.y * 0.5 + 0.5);
        float3 grey = mix(float3(0.47, 0.515, 0.58), float3(0.66, 0.71, 0.78), up) * (0.90 + 0.28 * g);
        return mix(fine, grey, storm);
    }
    static inline float alAirLength(float alt) { return exp(mix(10.08581, 6.80239, alS(1720.0, 2560.0, alt))); }
    // The survey photo without its blue haze, and with its own shadows lifted (the scene casts its own). `AlpsPhotos.clean` too.
    static inline float3 alClean(float3 p) {
        float l = dot(p, float3(0.2126, 0.7152, 0.0722));
        float cool = max(p.b - p.r * 0.78, 0.0) * (1.0 - 0.8 * alS(0.22, 0.45, l));
        p += float3(0.38, -0.04, -0.92) * cool;
        // The picture was brightened for print: sunlit grass reflects a good deal less.
        float grass = alS(1.25, 1.85, p.g / max(p.b, 0.004)) * alS(0.09, 0.24, l);
        return p * (1.0 + 0.7 * (1.0 - alS(0.0, 0.11, l))) * mix(float3(1.0), float3(0.45, 0.455, 0.34), grass);
    }
    // Under cloud light still comes more from above and from where the sun stands: relief that a flat white light would lose.
    static inline float alSoft(float3 n, float alt) {
        float k = saturate(0.30 + 0.36 * n.y + 0.46 * dot(n, AL_SUN));
        return mix(1.0, 0.50 + 0.50 * k, alStorm(alt));
    }
    // Snow lying on ground at height h that faces up by `up`: n is noise about 0.5, lay how readily the spot holds snow (0-1).
    static inline float alSnow(float h, float up, float n, float lay) {
        float amount = alS(1930.0, 2560.0, h + (n - 0.5) * 340.0);
        float hold = alS(0.30, 0.80, up) * 0.75 + lay * 0.55;
        return alS(1.02 - 1.15 * amount, 1.22 - 1.05 * amount, hold) * alS(0.0, 0.10, amount);
    }
    #endif
    """

    /// `lib` for the surfaces that fill the screen: the same noise looked up in `noiseTex` (`AlpsMaterials.noise`) rather than
    /// worked out at every pixel, a third of the frame's time.
    static let texLib = lib + """

    #ifndef AL_TEX
    #define AL_TEX
    constexpr sampler alNz(filter::linear, mip_filter::linear, address::repeat);
    #define alFbm(p) (noiseTex.sample(alNz, (p) / 32.0).r)
    #define alNoise(p) (noiseTex.sample(alNz, (p) / 32.0).g)
    #endif
    """

    private static let sunH: String = {
        let s = AlpsWeather.toSun, h = (s.x * s.x + s.z * s.z).squareRoot()
        return "float2(\(s.x / h), \(s.z / h))"
    }()

    /// Appended to every fragment stage: the air between the eye and the surface.
    static let air = """
    float alD = length(_surface.position);
    float3 alV = (scn_frame.inverseViewTransform * float4(_surface.position / max(alD, 1e-3), 0.0)).xyz;
    float alEye = scn_frame.inverseViewTransform[3].y;
    float alStormy = alStorm(alEye);
    // On the fine day the air thins upwards; in cloud it is one thickness all round.
    float alT = exp(-pow(alD / alAirLength(alEye), mix(1.0, 1.15, alStormy)) * mix(exp(-max(alV.y * alD, 0.0) / 2600.0), 1.0, alStormy));
    _output.color.rgb = mix(alAir(alV, alStormy), _output.color.rgb, alT);
    """

    static let fragment = lib + "\n#pragma body\n" + air + "\n_output.color.a = 1.0;\n"

    /// A surface that shows only the picture's points between `fadeFrom` and `fadeTo` of the pattern (`dots` in the plants' too).
    static func fading(_ surface: String) -> String {
        surface.replacingOccurrences(of: "#pragma arguments", with: "#pragma arguments\nfloat fadeFrom;\nfloat fadeTo;")
            .replacingOccurrences(of: "#pragma body", with: """
            #pragma body
            float dots = fract(52.9829189 * fract(dot(floor(in.fragmentPosition.xy), float2(0.06711056, 0.00583715))));
            if (dots < fadeFrom || dots >= fadeTo) { discard_fragment(); }
            """)
    }

    // MARK: Ground

    /// Texture channel 1: sky seen, and how readily snow lies there; 2: the verges' own colour, red and green, or the share of the
    /// ground under trees; 3: the verges' blue, and the metres of ploughed snow on them.
    static let groundGeometry = """
    #pragma varyings
    float3 wpos;
    float3 wnrm;
    float2 info;
    float4 own;
    #pragma body
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.wnrm = _geometry.normal;
    out.info = _geometry.texcoords[0];
    out.own = float4(_geometry.texcoords[1], _geometry.texcoords[2]);
    """

    /// The wide ground alone: the lie of the land in its picture, and its colours.
    private static let groundRelief = """
    float2 pq = wp.xz * photoUV.xy + photoUV.zw, pe = min(pq, 1.0 - pq);
    float inside = alS(0.0, 0.03, min(pe.x, pe.y));
    {
        float3 k = reliefTex.sample(cl, pq).rgb;
        float2 h = k.rg * 2.0 - 1.0;
        wn = normalize(mix(wn, float3(h.x, sqrt(max(1.0 - dot(h, h), 0.02)), h.y), inside));
        stands = mix(0.5, k.b, inside);
    }
    """
    private static let groundPictures = """
    {
        float n0 = alFbm(wp.xz * 0.0013), n1 = alFbm(wp.xz * 0.011);
        float hz = wp.y + (n0 - 0.5) * 380.0;
        float3 made = mix(float3(0.085, 0.120, 0.045), float3(0.020, 0.036, 0.016), alS(0.96, 0.90, up + (n1 - 0.5) * 0.10) * (1.0 - alS(1950.0, 2250.0, hz)));
        made = mix(made, float3(0.20, 0.185, 0.155), max(alS(2200.0, 2650.0, hz), alS(0.80, 0.62, up))) * (0.75 + 0.5 * n1);
        ph = mix(made, photoTex.sample(cl, pq).rgb, inside);
    }
    """

    /// The near ground alone: what kind of ground lies where, before any of it is drawn. The photo says how green a place is as a
    /// whole; close by that is turf here and stones there, not something in between.
    private static let groundKinds = """
    float fine = 1.0 - alS(500.0, 1100.0, dist);
    float trees = photoMode > 0.5 ? in.own.r : 0.0;
    trees = alS(0.18, 0.62, trees + (alFbm(wp.xz * 0.23) - 0.5) * 0.5);
    float4 crop = fieldTex.sample(rp, float2(wp.x * 0.94 + wp.z * 0.34, wp.z * 0.94 - wp.x * 0.34) / 50.0, 1);
    float patchy = (alFbm(wp.xz * 0.31 + 47.0) - 0.5) * 1.5 + (alNoise(wp.xz * 2.3) - 0.5) * 0.35 * (1.0 - alS(60.0, 200.0, dist)) + (crop.b - 0.5) * 0.5;
    green = mix(green, alS(0.34, 0.50, green + patchy * 0.75 * (1.0 - green * green)), fine * 0.85);
    // Rocks come through the turf where it is steep or thin.
    float crops = fine * max(alS(0.95, 0.82, up), 0.7 * (1.0 - green)) * alS(0.40, 0.60, alFbm(wp.xz * 0.017 + 3.0) + 0.12) * (1.0 - 0.6 * trees);
    float bare = crops * alS(0.52, 0.66, crop.a);
    green *= 1.0 - bare;
    float3 stone = float3(1.09, 0.99, 0.82) * min(lum, 0.13 + 0.25 * max(lum - 0.13, 0.0));
    ph = mix(ph, mix(stone, float3(0.80, 1.0, 0.36) * (min(lum, 0.10) / 0.911), green), 0.75 * fine);
    lum = dot(ph, float3(0.2126, 0.7152, 0.0722));
    """

    /// The near ground alone, from there to a few hundred metres.
    private static let groundMiddle = """
    float past = (wGrass + 0.7 * wGravel) * fine;
    if (past > 0.02) {
        float3 thin = mix(float3(1.0), alCoat(coatTex, wp.zx / 15.0 + 0.37, 1), 0.85);
        thin *= mix(float3(1.0), alCoat(coatTex, float2(wp.x + wp.z, wp.z - wp.x) / 97.0, 1), 0.6);
        thin *= 1.0 + (alFbm(wp.xz * 1.1 + 7.0) - 0.5) * 1.3 * (1.0 - alS(90.0, 330.0, dist));
        // (Against a meadow's green its bare spots are violet: on gravel only how light it is counts.)
        thin = mix(float3(dot(thin, float3(0.2126, 0.7152, 0.0722))), thin, wGrass);
        ph *= mix(float3(1.0), thin, past);
        // Generations of cows have trodden the steeper pastures into steps along the slope.
        float cows = wGrass * alS(0.955, 0.90, up) * alS(0.66, 0.76, up) * (1.0 - alS(220.0, 520.0, dist)) * alS(0.42, 0.60, alFbm(wp.xz * 0.021 + 13.0)) * (1.0 - trees);
        if (cows > 0.02) {
            float t = fract(wp.y / 1.15 + (alFbm(wp.xz * 0.06) - 0.5) * 7.0 + (alFbm(wp.xz * 0.35) - 0.5) * 1.1);
            float tread = alS(0.0, 0.22, t) * alS(0.60, 0.34, t) * alS(0.35, 0.6, alFbm(wp.xz * 0.27 + 61.0) + 0.1);
            ph = mix(ph, float3(0.105, 0.088, 0.055), tread * cows * 0.55);
            n = normalize(n + float3(wn.x, 0.0, wn.z) * (alS(0.55, 0.8, t) - tread) * cows * 0.9);
        }
    }
    if (crops > 0.02) {
        n = normalize(n + float3(crop.r - 0.5, 0.0, 0.5 - crop.g) * 1.9 * crops);
        ph = mix(ph, ph * clamp(alCoat(coatTex, float2(wp.x * 0.94 + wp.z * 0.34, wp.z * 0.94 - wp.x * 0.34) / 50.0, 4), 0.2, 2.4), crops * 0.65);
        ph = mix(ph, float3(0.150, 0.142, 0.126) * (0.45 + 1.1 * crop.b), bare * 0.7);
    }
    // Under trees: needles, moss and bilberry, in half the light.
    if (trees > 0.01) {
        float m = alFbm(wp.xz * 0.19 + 5.0), f = alFbm(wp.xz * 0.61 + 29.0);
        float3 litter = mix(float3(0.050, 0.040, 0.023), float3(0.031, 0.042, 0.014), alS(0.36, 0.52, 0.6 * m + 0.4 * f));
        litter *= mix(float3(1.0), alCoat(coatTex, wp.xz / 2.1, 5), 1.0 - alS(30.0, 160.0, dist)) * (0.45 + 1.1 * f);
        // (Mossy stones and hummocks among it: the hillside from the air again, a third the size.)
        litter *= mix(float3(1.0), clamp(alCoat(coatTex, float2(wp.x * 0.5 - wp.z * 0.87, wp.z * 0.5 + wp.x * 0.87) / 19.0, 4), 0.25, 2.2), 0.8 * fine);
        ph = mix(ph, litter, trees * (1.0 - 0.8 * wRock) * 0.88);
        occ *= 1.0 - 0.45 * trees;
    }
    if (steep > 0.01 && fine > 0.01) {
        // Walls of rock keep their beds and joints as far as one sees them.
        bool east = abs(wn.x) > abs(wn.z);
        float2 side = float2(east ? wp.z : wp.x, -wp.y + dot(wp.xz, float2(0.10, -0.06)));
        float4 r0 = grainTex.sample(rp, side / 57.0, 2);
        ph *= mix(1.0, 0.42 + 1.16 * r0.b, steep * fine);
        n = normalize(n + float3(east ? 0.0 : r0.r - 0.5, r0.g - 0.5, east ? r0.r - 0.5 : 0.0) * steep * fine * 1.5);
    }
    """

    /// The near ground alone: turf, rock and broken stone by eye's length.
    private static let groundDetail = """
    if (near > 0.01) {
        float4 g1 = float4(0.5), s1 = g1, r1 = g1, r2 = g1;
        float3 coat = float3(0.0), lean = float3(0.0);
        if (wGrass > 0.02) {
            float2 q = wp.xz / 2.4;
            g1 = grainTex.sample(rp, q, 0);
            coat += wGrass * alCoat(coatTex, q, 0);
            lean += float3(g1.r - 0.5, 0.0, 0.5 - g1.g) * (2.6 * wGrass);
        }
        if (wGravel > 0.02) {
            float2 q = wp.xz / 2.0;
            s1 = grainTex.sample(rp, q, 1);
            // (The scan's stones are pink and blue: these are grey.)
            float3 c = alCoat(coatTex, q, 3);
            coat += wGravel * mix(c, float3(dot(c, float3(0.2126, 0.7152, 0.0722))), 0.7) * (0.75 + 0.5 * grainTex.sample(rp, wp.zx / 11.0 + 0.61, 1).b);
            lean += float3(s1.r - 0.5, 0.0, 0.5 - s1.g) * (2.0 * wGravel);
        }
        if (wRock > 0.02) {
            // The picture stands upright on a face and lies flat on a floor. (8 m of cliff, and its own chips again up close.)
            bool east = abs(wn.x) > abs(wn.z);
            float2 side = float2(east ? wp.z : wp.x, -wp.y);
            side += (float2(alNoise(side * 0.55), alNoise(side * 0.55 + 31.0)) - 0.5) * 0.7;
            float3 along = east ? float3(0.0, 0.0, 1.0) : float3(1.0, 0.0, 0.0);
            float k = alS(0.86, 0.70, up);
            float3 cr = float3(0.0), nr = float3(0.0);
            r1 = float4(0.0);
            if (k < 0.98) {
                float4 t = rockTex.sample(rp, wp.xz / 8.1);
                r1 += t * (1.0 - k); cr += alCoat(coatTex, wp.xz / 8.1, 2) * (1.0 - k);
                nr += float3(t.r - 0.5, 0.0, 0.5 - t.g) * (1.0 - k);
            }
            if (k > 0.02) {
                float4 t = rockTex.sample(rp, side / 8.1);
                r1 += t * k; cr += alCoat(coatTex, side / 8.1, 2) * k;
                nr += (along * (t.r - 0.5) + float3(0.0, t.g - 0.5, 0.0)) * k;
            }
            r2 = rockTex.sample(rp, side / 1.9 + 0.2);
            nr += (along * (r2.r - 0.5) + float3(0.0, r2.g - 0.5, 0.0)) * 0.6;
            // Beds, tilted, in light and dark.
            float bed = alFbm(float2(side.x * 0.16 - side.y * 0.34, side.y * 2.1 + side.x * 0.55));
            coat += wRock * cr * (0.70 + 0.60 * r2.b) * (0.80 + 0.40 * bed);
            lean += nr * (2.4 * wRock);
        }
        float3 tint = mix(float3(1.0), mix(float3(1.13, 1.05, 0.72), float3(0.86, 1.06, 0.80), macro), wGrass * 0.6);
        ph = mix(ph, ph * clamp(coat, 0.10, 3.2) * tint, near);
        n = normalize(n + lean * near);
        hgt = mix(0.5, g1.a * wGrass + s1.a * wGravel + r1.a * wRock, near);
        occ = mix(1.0, 0.55 + 0.45 * alS(0.05, 0.5, hgt), near);
    }
    """

    private static let groundLedges = """
    float mid = 1.0 - alS(200.0, 1500.0, dist);
    float ledge = mid * max(steep, max(wRock * 0.9, wGravel * 0.55));
    if (ledge > 0.01) {
        // Rock keeps its detail far out: ledges tens of metres across.
        bool east = abs(wn.x) > abs(wn.z);
        float2 side = float2(east ? wp.z : wp.x, -wp.y);
        float4 r0 = rockTex.sample(rp, side / 31.0);
        ph *= 1.0 + (r0.b - 0.5) * 2.1 * ledge;
        n = normalize(n + (float3(east ? 0.0 : r0.r - 0.5, r0.g - 0.5, east ? r0.r - 0.5 : 0.0)) * ledge * 1.1);
    }
    """

    /// Snow on the wide ground, by its height and slope alone.
    private static let groundFarSnow = """
    float sn = alFbm(wp.xz * 0.021);
    // The far terrain's facets are smoother than its cliffs: broken ground sheds snow by streaks and ribs.
    float crag = 0.0;
    float far = alS(250.0, 900.0, dist) * step(1700.0, wp.y);
    if (far > 0.01) {
        float2 q = float2(dot(wp.xz, normalize(float2(wn.z, -wn.x) + 1e-4)), wp.y * 0.55);
        float4 rk = rockTex.sample(rp, q / 210.0), rl = rockTex.sample(rp, q.yx / 640.0 + 0.3);
        float rib = alFbm(q * float2(0.021, 0.006)) * 0.45 + alFbm(wp.xz * 0.009) * 0.25 + alFbm(q * float2(0.11, 0.045) + 9.0) * 0.30;
        float tilt = alS(0.94, 0.70, up);
        // Faces steeper than snow will lie on, and the ribs the wind sweeps bare; the gullies between stay full.
        // Its edge is torn by gullies that run down the slope, and its ledges hold snow in lines across it; both fade out where
        // they would be finer than the picture.
        float close = alS(7000.0, 2500.0, dist);
        // (Along x and z, not along the slope: that turns with it, and this far from the origin fine detail would swirl.)
        float face = alS(0.25, 0.75, wn.x * wn.x / max(wn.x * wn.x + wn.z * wn.z, 1e-4));
        float gully = clamp((mix(alFbm(float2(wp.x * 0.050, wp.y * 0.016) + 5.0), alFbm(float2(wp.z * 0.050, wp.y * 0.016) + 5.0), face) - 0.5) * 3.2, -1.0, 1.0);
        float chip = clamp((alFbm(wp.xz * 0.13 + 71.0) - 0.5) * 3.2, -1.0, 1.0) * close;
        float ledge = alS(0.50, 0.64, alFbm(float2((wp.x + wp.z) * 0.020, wp.y * 0.13) + 33.0) + chip * 0.05) * mix(0.55, 1.0, close);
        float bare = alS(0.83, 0.67, up + (rib - 0.5) * 0.30 + gully * 0.15 + chip * 0.08 - (stands - 0.5) * 0.6 + (rk.b - 0.5) * 0.25);
        crag = far * max(bare, tilt * saturate((rib - 0.42) * 2.0 + (0.5 - rk.b) * 1.3 + (stands - 0.5) * 1.6 + (0.10 - lum) * 0.8));
        crag *= 1.0 - 0.75 * ledge * alS(0.45, 0.75, up);
        n = normalize(n + float3(wn.x, 0.0, wn.z) * ((rk.b - 0.5) * 1.6 + (rl.b - 0.5) * 1.4) * far * tilt + float3(rk.r - 0.5, 0.0, rk.g - 0.5) * 0.7 * far * tilt);
        ph *= mix(1.0, 0.72 + 0.9 * rk.b * rib, far * tilt);
        // Bare rock up here is dark gneiss and grey dolomite, streaked with wet.
        ph = mix(ph, float3(0.120, 0.114, 0.106) * (0.45 + 1.2 * rk.b) * (0.75 + 0.5 * rib) * (1.0 + 0.30 * gully + 0.35 * chip), crag * 0.80);
    }
    float cover = (1.0 - 0.92 * alS(0.35, 0.75, crag)) * (wp.y < 1750.0 ? 0.0 : alSnow(wp.y, up, sn, saturate(0.75 - hgt * 0.8 + (macro - 0.5) * 0.7)));
    cover = max(cover, alS(0.03, 0.22, in.own.a));
    if (cover > 0.003) {
        float4 w1 = snowTex.sample(rp, wp.xz / 2.5), w2 = snowTex.sample(rp, wp.zx / 21.0);
        float3 white = float3(0.80, 0.84, 0.89) * (0.90 + 0.20 * w2.b + (w1.b - 0.5) * 0.5 * near);
        float glint = step(0.9925, w1.a) * near * (1.0 - alStorm(wp.y));
        ph = mix(ph, white + glint, cover);
        float2 d = ((w1.rg - 0.5) * 0.55 * near + (w2.rg - 0.5) * 0.8 * mid) * cover;
        n = normalize(mix(n, wn, cover * mix(0.75, 0.30, far)) + float3(d.x, 0.0, -d.y));
        rough = mix(rough, 0.72, cover);
        occ = mix(occ, 1.0, cover * 0.8);
    }
    """

    /// Snow on the near ground, where the mountains' own has it too (`AlpsRange`): `in.info.y`, 0.5 its edge. Stones, tufts and
    /// rocks come through it where it is thin; the wind has cut it into waves that run with it, from the north-west.
    private static let groundSnow = """
    float s = in.info.y;
    // (The ploughs and the salt keep the verges clear until the storm.)
    if (photoMode < 0.0) { s -= 0.55 * (1.0 - alS(2020.0, 2400.0, wp.y)); }
    if (wp.y > 1650.0 && s > 0.02) {
        s += (alFbm(wp.xz * 0.060 + 19.0) - 0.5) * 0.26 + (alFbm(wp.xz * 0.37) - 0.5) * 0.30 + (0.5 - hgt) * 0.40 * near;
        s -= crops * (alS(0.50, 0.95, crop.a) * 0.60) + 0.10 * trees + 0.25 * steep;
    }
    float soft = clamp(dist * 1.6e-4, 0.035, 0.11);
    // Along its edge the ground is dark with melt.
    ph *= 1.0 - 0.38 * alS(0.30, 0.5 - soft, s) * step(1650.0, wp.y);
    float cover = max(alS(0.5 - soft, 0.5 + soft, s), alS(0.03, 0.22, photoMode < 0.0 ? in.own.a : 0.0));
    if (cover > 0.003) {
        float2 wind = float2(wp.x + wp.z, wp.z - wp.x) * 0.7071;
        float4 w1 = fieldTex.sample(rp, wp.xz / 2.5, 0), w2 = fieldTex.sample(rp, wind / float2(17.0, 5.5), 0), w3 = fieldTex.sample(rp, wind.yx / float2(38.0, 90.0) + 0.3, 0);
        float waves = 1.0 - alS(350.0, 1100.0, dist);
        float3 white = float3(0.80, 0.84, 0.89) * (1.0 + (w1.b - 0.5) * 0.5 * near + (w2.b - 0.5) * 0.36 * waves + (w3.b - 0.5) * 0.30);
        // Thin, it is glazed and grey.
        white *= mix(0.84, 1.0, saturate((s - 0.5) * 4.0));
        float glint = step(0.9925, w1.a) * near * (1.0 - alStorm(wp.y));
        ph = mix(ph, white + glint, cover);
        float2 a = (w2.rg - 0.5) * float2(0.45, 1.25) * waves, b = (w3.rg - 0.5) * float2(1.0, 0.5);
        float2 d = float2(a.x + a.y + b.y - b.x, a.x - a.y + b.x + b.y) * 0.7071 + (w1.rg - 0.5) * float2(0.55, -0.55) * near;
        // (Under cloud nothing else would show the waves.)
        ph *= 1.0 + 0.5 * cover * alStorm(wp.y) * dot(d, AL_SUN.xz);
        n = normalize(mix(n, normalize(wn + float3(d.x, 0.0, d.y) * 0.85), cover));
        rough = mix(rough, 0.72, cover);
        occ = mix(occ, 1.0, cover * 0.8);
    }
    """

    /// The colours of the scanned surfaces (bake_scans.py): turf, thin turf with stones, rock, broken stone, a slope with rocks in
    /// it, a wood's floor, each as a share of its own mean, to be laid over the colour the ground has there.
    static let coatLib = """

    #ifndef AL_COAT
    #define AL_COAT
    static inline float3 alCoat(texture2d_array<float> t, float2 uv, uint k) {
        constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
        return t.sample(rp, uv, k).rgb * 4.0;
    }
    #endif

    """

    /// `photoMode`: 1 its own tile in `photoTex`, 0 the wide picture, -1 the colour in its vertices. (SceneKit takes eight
    /// textures of ours a material, and no more: the near ground has eight.)
    static func groundSurface(wide: Bool) -> String { texLib + sunLib + coatLib + """

    #pragma arguments
    \(sunArgs)
    texture2d<float> noiseTex;
    texture2d<float> photoTex;
    \(wide ? "texture2d<float> reliefTex;" : "texture2d_array<float> coatTex;\ntexture2d_array<float> grainTex;\ntexture2d_array<float> fieldTex;")
    \(wide ? "texture2d<float> snowTex;" : "")
    texture2d<float> rockTex;
    float4 photoUV;
    float photoMode;
    float detailReach;
    #pragma body
    constexpr sampler cl(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float dist = length(_surface.position);
    float stands = 0.5;
    \(wide ? groundRelief : "")
    float up = wn.y;
    float3 ph;
    if (photoMode < -0.5) {
        ph = in.own.rgb;
    } else if (photoMode > 0.5) {
        ph = photoTex.sample(cl, wp.xz * photoUV.xy + photoUV.zw).rgb;
    }
    \(wide ? groundPictures : "")
    if (photoMode > -0.5) { ph = alClean(ph); }
    float lum = dot(ph, float3(0.2126, 0.7152, 0.0722));
    float green = alS(0.02, 0.16, (ph.g - max(ph.r * 0.94, ph.b)) / max(lum, 0.02));
    // Nothing on the ground is as light as the brightened picture has it: turf sends back a tenth of the sun, limestone a third.
    float lim = mix(0.20, 0.060, green);
    if (lum > lim) { float l = lim + (lum - lim) * mix(0.36, 0.19, green); ph *= l / lum; lum = l; }
    float steep = alS(0.80, 0.62, up);
    // Turf's own hue: the picture's is the camera's.
    ph = mix(ph, float3(0.80, 1.0, 0.36) * (lum / 0.911), green * 0.6);
    \(wide ? "" : groundKinds)
    // How much of each ground lies here.
    float wRock = max(steep, alS(0.90, 0.72, up) * (1.0 - green));
    float wGrass = green * (1.0 - wRock);
    float wGravel = saturate(1.0 - wRock - wGrass);
    float near = \(wide ? "0.0" : "1.0 - alS(detailReach * 0.35, detailReach, dist)");
    // A cut bank shows earth and rock; the photo, taken from above, only its lip.
    if (steep > 0.01) {
        float3 bare = mix(float3(0.135, 0.118, 0.090), float3(0.205, 0.198, 0.180), alS(0.35, 0.65, alFbm(wp.xz * 0.21 + wp.y * 0.3)));
        ph = mix(ph, bare * (0.75 + 0.8 * min(lum, 0.4)), steep * 0.72);
    }
    float3 n = wn;
    float occ = 1.0, hgt = 0.5, rough = 0.95;
    float macro = alFbm(wp.xz * 0.045);
    if (wGrass > 0.02) {
        // Meadow and pasture are never one green: rich where it's wet, straw where it's thin, dark with dwarf shrubs higher up.
        float far = 1.0 - alS(500.0, 1800.0, dist);
        float m1 = alFbm(wp.xz * 0.37 + 11.0), m2 = alFbm(wp.xz * 0.12 + 3.0), m3 = alFbm(wp.xz * 0.017 + 7.0);
        float3 g = ph * (1.0 + far * ((m1 - 0.5) * 0.95 + (m2 - 0.5) * 0.85));
        g = mix(g, g * float3(1.42, 1.10, 0.74), alS(0.48, 0.74, 0.55 * m2 + 0.45 * m3) * 0.75);
        g = mix(g, float3(0.028, 0.040, 0.017), alS(0.60, 0.70, 0.62 * m1 + 0.38 * m2) * far * (0.18 + 0.55 * alS(1500.0, 1950.0, wp.y)));
        ph = mix(ph, g, wGrass);
    }
    if (wGravel > 0.02) {
        // Scree and thin turf: tongues of coarser and finer stone, pebbled with plants.
        float far = 1.0 - alS(700.0, 2500.0, dist);
        float m1 = alFbm(wp.xz * 0.31 + 23.0), m2 = alFbm(wp.xz * 0.075 + 31.0);
        ph *= 1.0 + wGravel * far * ((m1 - 0.5) * 0.9 + (m2 - 0.5) * 0.9);
        ph = mix(ph, float3(0.060, 0.068, 0.034), wGravel * far * alS(0.56, 0.68, 0.55 * m1 + 0.45 * m2) * 0.60);
    }
    \(wide ? groundLedges : "")
    \(wide ? "" : groundMiddle)
    \(wide ? "" : groundDetail)
    \(wide ? groundFarSnow : groundSnow)
    _surface.diffuse = float4(ph, 1.0);
    _surface.roughness = rough;
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = occ * mix(0.20, 1.0, in.info.x) * alSoft(n, wp.y);
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
    \(sunSurface())
    """
    }

    // MARK: The mountains

    /// `AlpsRange.mesh`. Channel 0: the place in its picture; 1: which picture, and metres to one of its points.
    static let rangeGeometry = """
    #pragma varyings
    float3 wpos;
    float4 place;
    #pragma body
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.place = float4(_geometry.texcoords[0], _geometry.texcoords[1]);
    """

    /// The mountains from half a kilometre to ten. What is larger than a few metres is measured: colour and snow (`lookTex`), the
    /// way the ground faces (`lieTex`), sun and sky (`lightTex`), all baked by stelvio_range.py. What is smaller is laid over it:
    /// on faces a scanned cliff, seen from the side; on slopes thin turf; and the snow's edge follows both.
    static let rangeSurface = texLib + coatLib + """

    #pragma arguments
    texture2d<float> noiseTex;
    texture2d_array<float> lookTex;
    texture2d_array<float> lieTex;
    texture2d_array<float> lightTex;
    texture2d_array<float> grainTex;
    texture2d_array<float> coatTex;
    texture2d_array<float> fieldTex;
    #pragma body
    constexpr sampler cl(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float dist = length(_surface.position);
    uint layer = uint(in.place.z + 0.5);
    float chip = alFbm(wp.xz * 0.12 + 71.0) - 0.5;
    // The picture has a point every few metres, and what grows there no straight or rounded edge: it is looked up a point or two
    // off, this way and that, as far as scrub and turf go.
    float2 stray = float2(chip, alNoise(wp.zx * 0.21 + 13.0) - 0.5) * (3.6 / 272.0) * alS(1100.0, 1500.0, wp.y);
    float4 look = lookTex.sample(cl, in.place.xy + stray, layer, gradient2d(dfdx(in.place.xy), dfdy(in.place.xy)));
    float2 lie = lieTex.sample(cl, in.place.xy, layer).rg * 2.0 - 1.0;
    float2 light = lightTex.sample(cl, in.place.xy, layer).rg;
    float3 wn = normalize(float3(lie.x, sqrt(max(1.0 - dot(lie, lie), 0.02)), lie.y));
    float up = wn.y;
    float3 ph = look.rgb;
    float lum = dot(ph, float3(0.2126, 0.7152, 0.0722));
    float green = alS(0.16, 0.42, 1.0 - ph.b / max((ph.r + ph.g) * 0.5, 0.004));
    float snow = (1.0 - look.a) / 0.8;
    float3 n = wn;
    float crack = 1.0;
    // Faces: beds a few metres thick, near level, and the joints across them; again at four times the size for the great walls.
    float2 w = wn.xz * wn.xz;
    float face = alS(0.30, 0.70, w.x / max(w.x + w.y, 1e-4));
    float wood = alS(0.070, 0.036, lum) * green;
    float rock = alS(0.88, 0.64, up) * (1.0 - 0.55 * green) * (1.0 - wood);
    if (rock > 0.01) {
        float bend = (alNoise(wp.xz * 0.006) - 0.5) * 26.0 + dot(wp.xz, float2(0.10, -0.06));
        float2 a = float2(wp.z, -wp.y - bend), b = float2(wp.x, -wp.y - bend);
        float4 e1 = grainTex.sample(rp, a / 120.0, 2), s1 = grainTex.sample(rp, b / 120.0, 2);
        float4 e2 = grainTex.sample(rp, a / 470.0 + 0.31, 2), s2 = grainTex.sample(rp, b / 470.0 + 0.31, 2);
        float4 t = mix(s1, e1, face), u = mix(s2, e2, face);
        n += rock * (float3(mix(s1.r - 0.5, 0.0, face), t.g - 0.5, mix(0.0, e1.r - 0.5, face)) * 2.0
                     + float3(mix(s2.r - 0.5, 0.0, face), u.g - 0.5, mix(0.0, e2.r - 0.5, face)) * 1.1);
        n = normalize(n);
        ph *= mix(1.0, (0.15 + 1.70 * t.b) * (0.50 + 1.00 * u.b), rock);
        crack = mix(1.0, alS(0.10, 0.42, t.b), rock * 0.6);
        snow += ((t.a - 0.5) * 0.34 + (u.a - 0.5) * 0.30) * rock;
    }
    // Slopes: rocks and turf.
    if (rock < 0.99) {
        float3 thin = clamp(alCoat(coatTex, float2(wp.x * 0.94 + wp.z * 0.34, wp.z * 0.94 - wp.x * 0.34) / 61.0, 4), 0.2, 2.4) * mix(float3(1.0), alCoat(coatTex, float2(wp.x + wp.z, wp.z - wp.x) / 197.0, 1), 0.5);
        // (Not from so far that the picture's own length would show, and little of it on the heath above the trees.)
        ph *= mix(float3(1.0), thin, 0.75 * (1.0 - 0.8 * wood) * (1.0 - rock) * (1.0 - alS(700.0, 2400.0, dist)) * (1.0 - 0.6 * alS(1900.0, 2150.0, wp.y)));
    }
    // Woods: tree above tree up the slope, as one sees them from across the valley.
    if (wood > 0.01) {
        float tall = wood * alS(0.975, 0.93, up) * (1.0 - alS(1980.0, 2140.0, wp.y + chip * 260.0));
        if (tall > 0.01) {
            // Trunks stand up the slope whichever way it faces: drawn from eight sides, the two nearest its own mixed. (Not from its
            // very own: a coordinate that turns with the slope tears. Even and odd sides each change while the other hides them.)
            float2 q = lieTex.sample(cl, in.place.xy, layer, bias(2.5)).rg * 2.0 - 1.0;
            float k = atan2(q.y, q.x) * 2.546479, even = 2.0 * round(k * 0.5), odd = 2.0 * floor(k * 0.5) + 1.0, m = alS(0.3, 0.7, 1.0 - abs(k - odd));
            float2 da = float2(-sin(even * 0.3926991), cos(even * 0.3926991)), db = float2(-sin(odd * 0.3926991), cos(odd * 0.3926991));
            float4 a = fieldTex.sample(rp, float2(dot(wp.xz, da), -wp.y) / 110.0, 2), b = fieldTex.sample(rp, float2(dot(wp.xz, db), -wp.y) / 110.0 + 0.37, 2), t = mix(a, b, m);
            float2 lean = mix((a.r - 0.5) * da, (b.r - 0.5) * db, m);
            n = normalize(mix(n, normalize(wn + float3(lean.x, t.g - 0.5, lean.y) * 2.2), tall));
            // (Older and younger stands, so that the picture's own length does not show.)
            ph *= mix(1.0, (0.15 + 1.75 * t.b) * (0.70 + 0.60 * alNoise(wp.xz * 0.013 + 37.0)), tall);
            crack = mix(crack, 0.25 + 0.75 * alS(0.12, 0.45, t.a), tall);
        }
    }
    snow += chip * 0.26;
    float soft = clamp(dist * 2.0e-5, 0.03, 0.10);
    float cover = alS(0.5 - soft, 0.5 + soft, snow);
    float rough = 0.95;
    if (cover > 0.003) {
        // Snow lies smoother than the ground under it, and the wind has worked it into waves.
        float2 q = lieTex.sample(cl, in.place.xy, layer, bias(1.0)).rg * 2.0 - 1.0;
        float3 bed = normalize(float3(q.x, sqrt(max(1.0 - dot(q, q), 0.02)), q.y));
        float4 w1 = fieldTex.sample(rp, wp.zx / 24.0, 0), w2 = fieldTex.sample(rp, float2(wp.x + wp.z, wp.z - wp.x) / 170.0, 0);
        float3 white = float3(0.80, 0.84, 0.89) * (0.90 + 0.12 * w1.b + 0.10 * w2.b) * mix(0.88, 1.0, saturate((snow - 0.5) * 3.0));
        ph = mix(ph, white, cover);
        float2 d = ((w1.rg - 0.5) * 0.45 + (w2.rg - 0.5) * 0.55) * float2(1.0, -1.0);
        ph *= 1.0 + 0.5 * cover * alStorm(wp.y) * dot(d, AL_SUN.xz);
        n = normalize(mix(n, normalize(bed + float3(d.x, 0.0, d.y)), cover));
        rough = mix(rough, 0.72, cover);
        crack = mix(crack, 1.0, cover);
    }
    _surface.diffuse = float4(ph, 1.0);
    _surface.roughness = rough;
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = light.y * light.y * mix(0.6, 1.0, crack) * alSoft(n, wp.y);
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
    \(sunShare("light.x * crack"))
    """

    // MARK: Road

    /// Channel 0: metres right of the centre line and along it; 1: half the width, and the snow's share by its bends.
    static let roadGeometry = """
    #pragma varyings
    float3 wpos;
    float3 wnrm;
    float2 lane;
    float2 info;
    #pragma body
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.wnrm = _geometry.normal;
    out.lane = _geometry.texcoords[0];
    out.info = _geometry.texcoords[1];
    """

    static let roadSurface = texLib + sunLib + """

    #pragma arguments
    \(sunArgs)
    texture2d<float> noiseTex;
    texture2d<float> tarTex;
    texture2d<float> tarWear;
    texture2d<float> snowTex;
    #pragma body
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float dist = length(_surface.position);
    float x = in.lane.x, s = in.lane.y, hw = in.info.x;
    float near = 1.0 - alS(18.0, 70.0, dist);
    // Scans of worn tarmac (bake_scans.py `bake_road`): its grain, its stains and patches, its tyre marks and cracks.
    float4 d = tarTex.sample(rp, wp.xz / 2.0);
    float stain = tarWear.sample(rp, wp.zx / 4.0 + 0.3).r * 2.0, marks = tarWear.sample(rp, wp.xz / 30.0).g * 2.0;
    float n1 = alFbm(wp.xz * 0.35), n2 = alFbm(float2(x * 0.9, s * 0.035) + 3.0), n3 = alNoise(wp.xz * 2.7);
    float3 c = float3(0.0796, 0.0802, 0.0753) * max(1.0 + (d.b - 0.5) * 1.5, 0.2) * mix(1.0, stain, 0.62) * mix(1.0, marks, 0.7) * (0.88 + 0.24 * n1) * (0.90 + 0.20 * n2);
    // Two worn tracks each way, darker with rubber and polish; the edges greyer with dust.
    float ax = abs(x);
    float lane = hw * 0.5;
    float track = exp(-pow((abs(ax - lane) - 0.72) / 0.30, 2.0)) * alS(2.2, 2.9, hw);
    c *= 1.0 - 0.10 * track;
    c = mix(c, float3(0.21, 0.195, 0.17), alS(hw - 0.55, hw + 0.05, ax + (n3 - 0.5) * 0.35) * 0.55);
    // Repairs: laid patches with a sealed seam, and tar-filled cracks.
    float cell = floor(s / 23.0);
    float hp = alHash(float2(cell, 7.0));
    if (hp > 0.66) {
        float c0 = (cell + 0.2 + 0.4 * alHash(float2(cell, 3.0))) * 23.0, l0 = 1.4 + 4.0 * alHash(float2(cell, 5.0));
        float xc = (alHash(float2(cell, 9.0)) - 0.5) * hw;
        float2 q = abs(float2(x - xc, s - c0)) - float2(0.8 + hp, l0);
        float e = max(q.x, q.y);
        c *= mix(1.0, 0.82 + 0.08 * n3, alS(0.03, -0.03, e));
        c *= 1.0 - 0.28 * exp(-pow(e / 0.028, 2.0)) * near;
    }
    // Cracks run straight, along the joint of the lanes or across them, and only wander a hand's breadth.
    if (near > 0.02) {
        float seg = floor(s / 19.0), hs = alHash(float2(seg, 21.0));
        float run = alS(0.0, 0.12, fract(s / 19.0)) * alS(1.0, 0.8, fract(s / 19.0));
        float xj = (hs - 0.5) * hw * 1.3 + (alNoise(float2(s * 0.55, seg)) - 0.5) * 0.30 + (alNoise(float2(s * 5.0, seg)) - 0.5) * 0.06;
        float cr = abs(x - xj) + (1.0 - run) * 0.05 + step(hs, 0.62) * 9.0;
        float bar = floor(s / 8.0), hb = alHash(float2(bar, 33.0));
        float sj = (bar + 0.2 + 0.6 * hb) * 8.0 + (alNoise(float2(x * 0.8, bar)) - 0.5) * 0.7 + (alNoise(float2(x * 6.0, bar)) - 0.5) * 0.08;
        cr = min(cr, abs(s - sj) + step(hb, 0.70) * 9.0 + 0.05 * alS(0.0, hw, abs(x - (hb - 0.85) * 5.0 * hw)));
        c *= 1.0 - 0.30 * alS(0.020, 0.005, cr + (n3 - 0.5) * 0.016) * near;
    }
    // Markings: solid edge lines, a dashed centre line where two lanes fit; worn.
    float aa = max(fwidth(x), 0.004);
    float wear = alS(0.22, 0.52, 0.72 * n3 + 0.45 * n1 + 0.12);
    float edge = saturate((0.06 - abs(ax - (hw - 0.28))) / aa + 0.5) * alS(2.35, 2.5, hw);
    float dash = saturate((0.055 - ax) / aa + 0.5) * step(fract(s / 7.5), 0.4) * alS(2.75, 2.9, hw);
    float paint = max(edge, dash) * wear;
    c = mix(c, float3(0.62, 0.62, 0.59) * (0.85 + 0.2 * d.a), paint * 0.92);
    float3 n = wn;
    float2 nx = (d.rg - 0.5) * 1.1 * near;
    n = normalize(n + float3(nx.x, 0.0, -nx.y) * 0.8);
    float rough = 0.86 - 0.08 * track;
    // Wet from the melting line up, with standing water in the tracks; then snow blown in from the sides.
    if (wp.y > 1850.0) {
        float wet = alS(1960.0, 2280.0, wp.y + (n1 - 0.5) * 160.0);
        float pool = wet * alS(0.52, 0.72, 0.6 * n2 + 0.4 * n1 + 0.18 * track);
        c *= mix(1.0, 0.52, wet);
        rough = mix(rough, mix(0.42, 0.10, pool), wet);
        n = normalize(mix(n, wn, pool * 0.9));
    }
    if (wp.y > 2100.0) {
        float drift = alS(2180.0, 2720.0, wp.y + (n1 - 0.5) * 120.0);
        float side = alS(hw * 0.52, hw * 1.02, ax);
        float ridge = exp(-pow(x / (0.32 * max(hw - 1.6, 0.6)), 2.0)) * 0.55;
        float4 sw = snowTex.sample(rp, wp.xz / 3.1);
        // Wind lays it in long tongues from the sides; wheels keep two tracks a lane open. Broken at its edges by the tarmac's grain.
        float tongue = alFbm(float2(x * 0.55 + s * 0.10, s * 0.16)) - 0.5;
        float grain = (alFbm(wp.xz * 2.3) - 0.5) * 0.50 + (alFbm(wp.xz * 11.0) - 0.5) * 0.34 * near + (d.a - 0.5) * 0.30 * near + (sw.b - 0.5) * 0.35;
        float w = drift * (0.36 + 1.05 * side + 0.62 * ridge - 0.62 * track + 0.75 * tongue) + grain * alS(0.0, 0.25, drift);
        // Thin at the edge, where the tarmac shows through, and pressed grey by the tyres before it is white.
        float thin = saturate((w - 0.50) / 0.34);
        float cover = thin * thin * (3.0 - 2.0 * thin) * alS(0.02, 0.2, drift) * 0.96;
        float4 crust = snowTex.sample(rp, wp.zx / 0.83 + 0.4);
        cover *= 1.0 - (1.0 - thin) * 0.7 * alS(0.42, 0.66, crust.b) * near;
        float slush = alS(0.30, 0.56, w) * alS(0.02, 0.2, drift);
        c = mix(c, float3(0.34, 0.36, 0.39) * (0.8 + 0.5 * sw.b), slush * 0.7);
        c = mix(c, mix(float3(0.56, 0.59, 0.63), float3(0.80, 0.84, 0.88), alS(0.35, 1.0, thin)) * (0.80 + 0.26 * sw.b + 0.16 * mix(0.5, crust.b, near)), cover);
        n = normalize(n + (float3(sw.r - 0.5, 0.0, 0.5 - sw.g) * 1.1 + float3(crust.g - 0.5, 0.0, 0.5 - crust.r) * 0.6) * cover * near);
        rough = mix(rough, 0.70, max(cover, slush * 0.6));
    }
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = rough;
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = mix(1.0, 0.75 + 0.25 * d.b, near) * in.info.y;
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
    \(sunSurface())
    """

    // MARK: Things built

    /// Walls, houses, rails, poles, boulders. Channel 0: metres along and up the face; 1: material and red; 2: green, blue.
    static let builtGeometry = """
    #pragma varyings
    float3 wpos;
    float3 wnrm;
    float2 face;
    float4 look;
    #pragma body
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.wnrm = _geometry.normal;
    out.face = _geometry.texcoords[0];
    out.look = float4(_geometry.texcoords[1], _geometry.texcoords[2]);
    """

    /// Materials: 0 plaster, 1 timber, 2 roof tiles, 3 rubble stone, 4 steel, 5 glass, 6 concrete, 7 paint, 8 bare rock.
    static let builtSurface = texLib + sunLib + coatLib + """

    #pragma arguments
    \(sunArgs)
    texture2d<float> noiseTex;
    texture2d<float> rockTex;
    texture2d<float> gravelTex;
    texture2d<float> wallTex;
    texture2d<float> wallColour;
    texture2d_array<float> coatTex;
    #pragma body
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float dist = length(_surface.position);
    float near = 1.0 - alS(30.0, 160.0, dist);
    float2 uv = in.face;
    // The face's own axes, along and up it as `uv` runs.
    float3 pX = dfdx(wp), pY = dfdy(wp);
    float2 uX = dfdx(uv), uY = dfdy(uv);
    float turn = uX.x * uY.y - uX.y * uY.x < 0.0 ? -1.0 : 1.0;
    float3 fT = (pX * uY.y - pY * uX.y) * turn, fB = (pY * uX.x - pX * uY.x) * turn;
    fT /= max(length(fT), 1e-9); fB /= max(length(fB), 1e-9);
    float relief = 1.0;
    int m = int(in.look.x + 0.5);
    float3 c = in.look.yzw;
    float2 side = abs(wn.y) > 0.7 ? wp.xz : (abs(wn.x) > abs(wn.z) ? wp.zy : wp.xy);
    float grime = alFbm(side * 0.45);
    float3 n = wn;
    float rough = 0.9, metal = 0.0, occ = 1.0, hgt = 0.5;
    float2 aw = max(fwidth(uv), 1e-4);
    if (m == 0) {
        float4 g = gravelTex.sample(rp, side / 1.1);
        c *= (0.88 + 0.20 * grime) * (1.0 + (g.b - 0.5) * 0.16 * near);
        n = normalize(n + float3(g.r - 0.5, 0.0, g.g - 0.5) * 0.18 * near);
    } else if (m == 1) {
        float v = uv.y / 0.16, row = floor(v), e = abs(fract(v) - 0.5);
        c *= 0.72 + 0.5 * alHash(float2(row, 3.0)) * (0.6 + 0.8 * alNoise(float2(uv.x * 1.3, row * 7.0 + uv.y * 26.0)));
        c *= 1.0 - 0.6 * alS(0.42, 0.49, e) * (1.0 - saturate(aw.y / 0.10));
    } else if (m == 2) {
        float2 t = float2(uv.x / 0.24, uv.y / 0.34);
        float row = floor(t.y); t.x += 0.5 * fract(row * 0.5) * 2.0;
        float fade = 1.0 - saturate(max(aw.x / 0.20, aw.y / 0.26));
        c *= 0.78 + 0.44 * alHash(float2(floor(t.x), row));
        c *= 1.0 - 0.55 * alS(0.80, 1.0, 1.0 - fract(t.y)) * fade - 0.25 * alS(0.42, 0.5, abs(fract(t.x) - 0.5)) * fade;
        c = mix(c, float3(0.16, 0.17, 0.10), alS(0.58, 0.8, grime) * 0.4);
        rough = 0.82;
    } else if (m == 3) {
        // Masonry in courses, from a scan (bake_scans.py `bake_wall`). The rows stand level however the road climbs.
        float2 q = float2(uv.x, -uv.y) / float2(6.4, 3.2);
        float4 r = wallTex.sample(rp, q);
        float deep = 1.0 - alS(14.0, 60.0, dist);
        hgt = r.a;
        grime = alFbm(uv * 0.45);
        c *= wallColour.sample(rp, q).rgb * 4.0 * (0.90 + 0.20 * alNoise(uv * float2(0.23, 0.6) + 40.0));
        // Rain has washed soot and lime down it; moss sits low down and in the damp.
        float run = alFbm(float2(uv.x * 1.9, uv.y * 0.16));
        c *= (0.80 + 0.40 * grime) * (1.0 - 0.18 * alS(0.54, 0.78, run));
        c = mix(c, float3(0.060, 0.075, 0.030), alS(0.60, 0.84, alFbm(uv * 0.8 + 17.0) + 0.16 * (0.5 - r.a)) * 0.45 * (1.0 - alS(2000.0, 2400.0, wp.y)));
        n = normalize(n + (fT * (r.r - 0.5) + fB * (r.g - 0.5)) * 2.2 * near);
        occ = mix(1.0, saturate(0.40 + 1.15 * r.b), near);
        // The stones' own shadows in the joints: is anything higher a little way towards the sun?
        if (deep > 0.02) {
            float3 l = float3(dot(AL_SUN, fT), dot(AL_SUN, fB), max(dot(AL_SUN, wn), 0.05));
            float2 go = float2(l.x, -l.y) / float2(6.4, 3.2) * (0.030 / l.z);
            float a = wallTex.sample(rp, q + go * 0.35).a - r.a - 0.35, b = wallTex.sample(rp, q + go * 0.8).a - r.a - 0.8;
            relief = 1.0 - saturate(max(a, b) * 6.0 + 0.9) * deep * 0.85;
        }
    } else if (m == 4) {
        c *= 0.86 + 0.24 * grime; rough = 0.42; metal = 0.75;
        if (abs(uv.x) > 0.2) {
            // The crash rail's rolled section: two ridges and the hollow between; a lapped joint with its bolts at every other post.
            float v = saturate((uv.y - 0.45) / 0.31), k = 1.0 - saturate(aw.y / 0.10);
            n = normalize(n - fB * sin(v * 12.566) * 1.15 * k);
            occ = 1.0 - 0.45 * (exp(-pow((v - 0.5) / 0.13, 2.0)) + exp(-pow(v / 0.06, 2.0)) + exp(-pow((1.0 - v) / 0.06, 2.0)));
            float lap = abs(fract(uv.x / 4.0 + 0.5) - 0.5) * 4.0;
            c *= 1.0 - 0.5 * exp(-pow((lap - 0.16) / (0.005 + aw.x), 2.0));
            c = mix(c, float3(0.16, 0.085, 0.045), alS(0.62, 0.86, alFbm(float2(uv.x * 2.2, uv.y * 1.2)) + 0.12 * exp(-lap * 5.0)) * 0.6);
            c *= 0.80 + 0.34 * alFbm(float2(uv.x * 0.7, uv.y * 9.0));
            rough = 0.46 + 0.22 * grime;
        }
    } else if (m == 5) {
        rough = 0.08;
    } else if (m == 6) {
        float4 g = gravelTex.sample(rp, side / 1.6);
        c *= (0.72 + 0.46 * grime) * (1.0 + (g.b - 0.5) * 0.3 * near);
        c *= 1.0 - 0.30 * alS(0.5, 0.75, alFbm(float2(side.x * 1.6, side.y * 0.22)));
    } else if (m == 8) {
        float4 r = mix(rockTex.sample(rp, side / 3.2), rockTex.sample(rp, side.yx / 1.1), 0.35);
        c *= clamp(alCoat(coatTex, side / 3.2, 2), 0.25, 1.8) * (0.70 + 0.60 * r.b) * (0.75 + 0.5 * grime);
        c = mix(c, float3(0.24, 0.25, 0.15), alS(0.55, 0.75, alFbm(side * 2.3)) * 0.35);
        n = normalize(n + float3(r.r - 0.5, 0.2 * (r.g - 0.5), r.g - 0.5) * 1.7 * near);
        hgt = r.a;
    } else {
        rough = 0.55;
    }
    float cover = 0.0;
    if (wp.y > 1750.0) {
    cover = alSnow(wp.y, wn.y, alFbm(wp.xz * 0.05), 0.35 + 0.3 * grime) * step(0.35, wn.y);
    // Driven snow in the joints and on the windward faces near the pass.
    float gale = saturate(-wn.x * 0.7 - wn.z * 0.7);
    cover = max(cover, alS(2350.0, 2750.0, wp.y) * alS(0.62, 0.80, alFbm(side * 3.1) * 0.8 + 0.20 * gale + 0.22 * (1.0 - hgt)) * (0.25 + 0.4 * gale) * (m == 3 || m == 6 || m == 8 ? 1.0 : 0.0));
    }
    c = mix(c, float3(0.80, 0.84, 0.89), cover);
    rough = mix(rough, 0.75, cover); metal *= 1.0 - cover;
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = rough;
    _surface.metalness = metal;
    _surface.ambientOcclusion = occ * alSoft(n, wp.y);
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
    \(sunSurface())
    _surface.shininess *= relief;
    """

    /// Things with a plain material of their own (the signs).
    static let plainSurface = lib + sunLib + """

    #pragma arguments
    \(sunArgs)
    #pragma body
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
    \(sunSurface())
    """

    /// `RiderMaterials.skySurface`, and the world's shade.
    static let riderSurface = lib + sunLib + """

    #pragma arguments
    float riderSky;
    \(sunArgs)
    #pragma body
    _surface.ambientOcclusion *= riderSky;
    float3 wp = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    float3 wn = normalize((scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz);
    \(sunSurface(push: "0.03"))
    """

    /// `sunLight`, and the glint of a clear coat where the rider's kit has one.
    static func riderLight(coat: Double, coatRough: Double) -> String {
        guard coat > 0 else { return sunLight }
        return sunLight + """

        if (aS * aNL > 0.0) {
            float3 cH = normalize(aL + aV);
            float cNH = saturate(dot(aN, cH)), cA = \(f(max(coatRough * coatRough, 0.004))), cA2 = cA * cA;
            float cD = cNH * cNH * (cA2 - 1.0) + 1.0;
            float cF = 0.04 + 0.96 * pow(1.0 - saturate(dot(aL, cH)), 5.0);
            _lightingContribution.specular += _light.intensity.rgb * (aNL * aS * \(f(coat)) * cF * cA2 / (3.14159265 * cD * cD) * 0.25 / max(saturate(dot(aL, cH)), 0.1));
        }
        """
    }

    // MARK: Plants

    /// Channel 0: atlas place; 1: occlusion and sway; 2: the stem's foot, in the node's axes; 3: brightness, and the snow it can carry.
    ///
    /// A tree has three versions, each drawn between `reachNear` and `reachFar` metres of `walker` (the eye), by the tree's own
    /// distance. About each of those distances the two versions share the picture's points between them, more and more
    /// going to the next: a stand changes over tree by tree and none of them at a stroke. The far pictures and the grass thin
    /// out to nothing the same way, each at a distance of its own.
    /// Pictures (`kind` 1) turn to face the eye: along x they stand to the side of their foot; the normal holds the side, the
    /// height (0-1) and half the width, channel 1 the width of one view, channel 3 how the tree is turned in place of the snow.
    /// The views were taken from six sides, and the one shown is the side the eye is on: a tree is the same one near by and far
    /// off, and turns as it is passed. Halfway between two views they share the picture's points between them.
    /// Grass (2) grows out of the ground: its normal holds its hue, channel 3 its height in place of the snow.
    static let plantGeometry = lib + """

    #pragma arguments
    float reachNear;
    float reachFar;
    float bandNear;
    float bandFar;
    float swayBy;
    float kind;
    float3 walker;
    #pragma varyings
    float3 wpos;
    float2 occ;
    float3 hue;
    float2 puv;
    float3 wnrm;
    float4 part;
    float2 view;
    #pragma body
    float2 foot = _geometry.texcoords[2];
    float3 eye = scn_frame.inverseViewTransform[3].xyz;
    float3 fw = (scn_node.modelTransform * float4(foot.x, _geometry.position.y, foot.y, 1.0)).xyz;
    float d = length(fw.xz - walker.xz);
    float own = alHash(foot * 7.31 + 1.7);
    float2 sw = _geometry.texcoords[1];
    float2 tn = _geometry.texcoords[3];
    float3 nn = _geometry.normal;
    float from = reachNear < 0.0 ? 1.0 : alS(reachNear - bandNear, reachNear + bandNear, d);
    float to = 1.0;
    float push = 0.22;
    // No two trees are the same green.
    float3 hue = tn.x * mix(float3(0.92, 0.98, 1.08), float3(1.10, 1.02, 0.88), own);
    float2 view = float2(0.0);
    if (kind > 1.5) {
        float end = reachFar * (0.42 + 0.58 * own);
        float k = 1.0 - alS(end * 0.70, end, d);
        _geometry.position.y -= sw.y * tn.y * (1.0 - k);
        _geometry.position.xz = mix(foot, _geometry.position.xz, 0.35 + 0.65 * k);
        to = k > 0.01 ? 1.0 : 0.0;
        tn.y = 0.6;
        push = 0.02;
        hue = nn;
        nn = float3(0.0, 1.0, 0.0);
    } else if (kind > 0.5) {
        float end = reachFar * (0.70 + 0.30 * own);
        to = 1.0 - alS(end * 0.90, end, d);
        float2 v = normalize(eye.xz - fw.xz + 1e-3);
        float2 r = float2(v.y, -v.x);
        _geometry.position.xz = foot + r * (_geometry.position.x - foot.x);
        push = nn.z * 0.9;
        nn = float3(v.x, 0.0, v.y);
        view = float2(fract((atan2(v.y, v.x) + tn.y) * 0.15915494 + 1.0) * 6.0, sw.x);
        tn.y = 1.0;
        sw.x = 1.0;
    } else {
        to = 1.0 - alS(reachFar - bandFar, reachFar + bandFar, d);
    }
    float t = scn_frame.time;
    float gust = 0.6 + 0.4 * sin(t * 0.5 + fw.x * 0.05) + 0.9 * alStorm(fw.y);
    _geometry.position.xz += float2(sin(t * 1.3 + fw.x + sw.y * 3.0), cos(t * 1.1 + fw.z)) * (sw.y * swayBy * gust);
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    if (from <= 0.0 || to <= 0.0) { _geometry.position.xyz = float3(foot.x, -9999.0, foot.y); }
    out.occ = float2(sw.x, tn.y);
    out.hue = hue;
    out.view = view;
    out.puv = _geometry.texcoords[0];
    out.wnrm = nn;
    out.part = float4(from, to, push, kind);
    """

    /// `far`: the pictures' (`kind` 1), or the meshes' and the grass'.
    static func plantSurface(far: Bool) -> String { lib + sunLib + """

    #pragma arguments
    texture2d<float> leafTex;
    texture2d<float> leafData;
    float glow;
    float relief;
    \(sunArgs)
    #pragma body
    // One pattern for every version of a tree: where one leaves a point, the next has it.
    float dots = fract(52.9829189 * fract(dot(floor(in.fragmentPosition.xy), float2(0.06711056, 0.00583715))));
    if (dots >= in.part.y || dots < 1.0 - in.part.x) { discard_fragment(); }
    constexpr sampler cl(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(2));
    constexpr sampler plain(filter::linear, mip_filter::nearest, address::clamp_to_edge);
    float2 uv = in.puv, ux = dfdx(uv), uy = dfdy(uv);
    float3 wp = in.wpos, wn = in.wnrm;
    \(far ? """
    float other = fract(52.9829189 * fract(dot(floor(in.fragmentPosition.xy) + float2(37.0, 17.0), float2(0.06711056, 0.00583715))));
    float k = floor(in.view.x);
    k += other < alS(0.32, 0.68, in.view.x - k) ? 1.0 : 0.0;
    uv.x += (k > 5.5 ? 0.0 : k) * in.view.y;
    ux *= 0.75; uy *= 0.75;
    float4 t = leafTex.sample(cl, uv, gradient2d(ux, uy));
    if (t.a < 0.44) { discard_fragment(); }
    // How the needles lie in the picture: to its right, up in it, and towards the eye.
    float3 d = leafData.sample(plain, uv, gradient2d(ux, uy)).rgb;
    float2 lean = d.xy * 2.0 - 1.0;
    float3 v = wn;
    wn = wn * sqrt(max(1.0 - dot(lean, lean), 0.05)) + float3(wn.z, 0.0, -wn.x) * lean.x + float3(0.0, lean.y + 0.18, 0.0);
    wn = normalize(wn);
    float deep = mix(0.22, 1.10, d.z), snowy = 0.40;
    """ : """
    float3 px = dfdx(wp), py = dfdy(wp);
    float3 g = normalize(cross(px, py)), v = normalize(scn_frame.inverseViewTransform[3].xyz - wp);
    float4 t = leafTex.sample(cl, uv, gradient2d(ux, uy));
    // A card seen along its edge is a smear: it goes, and those that face the eye stay.
    float al = t.a * alS(0.04, 0.26, abs(dot(g, v)));
    // Grass begins at no straight line: its foot is ragged, or a bank would look tiled with it. (`occ` runs from 0.42 there to 1.)
    if (in.part.w > 1.5) { al *= alS(0.12, 0.34, (in.occ.x - 0.42) * 1.724 + 0.46 * alNoise(wp.xz * 7.0)); }
    if (al < 0.44) { discard_fragment(); }
    // How the needles and leaves lie in the picture: to its right, up in it, and towards the eye.
    float3 d = leafData.sample(plain, uv, gradient2d(ux, uy)).rgb;
    float2 lean = d.xy * 2.0 - 1.0;
    float3 a = cross(py, g), b = cross(g, px);
    float3 right = normalize(a * ux.x + b * uy.x), up = -normalize(a * ux.y + b * uy.y);
    wn = normalize(normalize(wn) + (right * lean.x + up * lean.y + (dot(g, v) < 0.0 ? -g : g) * 0.25) * relief);
    float deep = mix(0.42, 1.12, d.z) * mix(0.80, 1.0, in.occ.x), snowy = 0.02;
    """)
    float ao = in.occ.x * d.z;
    float3 c = t.rgb * in.hue;
    if (wp.y > 1800.0) {
        float snow = alS(1820.0, 2280.0, wp.y + (alNoise(wp.xz * 0.02) - 0.5) * 90.0) * in.occ.y;
        float n = alNoise(wp.xz * 9.0 + wp.y * 7.0);
        // It lies on what faces up, and leaves the undersides green.
        float lies = 0.55 * saturate(wn.y * 0.9 + snowy) + 0.20 * d.z + 0.36 * n;
        c = mix(c, float3(0.78, 0.82, 0.88), alS(1.10 - 0.82 * snow, 1.42 - 0.82 * snow, lies) * alS(0.0, 0.08, snow) * 0.94);
    }
    // Cards bend their light to the crown, both faces alike.
    if (dot(wn, v) < -0.35) { wn = normalize(wn + v * 0.6); }
    // Between the needles it is dark, in the sun as well.
    _surface.diffuse = float4(c * deep, 1.0);
    // (Light from the lit boughs around finds its way in: the shaded side is dim and never black.)
    _surface.ambientOcclusion = mix(0.42, 1.25, ao) * alSoft(wn, wp.y);
    _surface.roughness = 0.95;
    _surface.metalness = 0.0;
    _surface.normal = normalize((scn_frame.viewTransform * float4(wn, 0.0)).xyz);
    _surface.fresnel = glow * ao;
    \(sunSurface(push: "in.part.z"))
    """ }

    // MARK: Sky and snow

    /// A dome round the eye: the baked sky, and the storm's cloud drawn over it as the road climbs. (The cube's faces are
    /// stored for SceneKit's background, which reads them with z turned round.)
    static let skyGeometry = """
    #pragma varyings
    float3 dir;
    #pragma body
    out.dir = _geometry.position.xyz;
    """

    static let skyFragment = texLib + """

    #pragma arguments
    texture2d<float> noiseTex;
    texturecube<float> skyCube;
    #pragma body
    constexpr sampler cs(filter::linear);
    float3 d = normalize(in.dir);
    float alt = scn_frame.inverseViewTransform[3].y;
    float storm = alStorm(alt);
    float3 sky = min(skyCube.sample(cs, float3(d.x, d.y, -d.z)).rgb, 900.0);
    float air = exp(-pow(1500.0 / alAirLength(alt), 1.0));
    // Cloud thickens from the ridges up, in billows drifting over.
    if (storm > 0.002) {
        float2 q = d.xz / max(d.y + 0.16, 0.05);
        float tm = scn_frame.time * 0.006;
        float b = alFbm(q * 1.3 + tm) * 0.65 + alFbm(q * 3.4 - tm * 1.7) * 0.35;
        float thick = alS(0.95 - 1.5 * storm, 1.25 - 1.0 * storm, b + 0.30 * (1.0 - saturate(d.y * 1.6))) * alS(0.0, 0.03, storm);
        thick = max(thick, alS(0.55, 0.95, storm));
        float3 base = alAir(d, 1.0) * mix(0.78 + 0.5 * b, 0.80 + 0.42 * b, alS(0.6, 1.0, storm));
        sky = mix(sky, base, thick);
    }
    float low = exp(-max(d.y, 0.0) * mix(26.0, 5.0, storm)) * (1.0 - air);
    sky = mix(sky, alAir(d, storm), saturate(max(low, 1.0 - alS(-0.02, 0.006, d.y))));
    _output.color = float4(sky, 1.0);
    """

    /// Flakes in a box that travels with the eye: each vertex has its flake's place in the box (0-1), its corner and its size.
    static let flakeGeometry = """
    #pragma arguments
    float4 fall;
    float4 moved;
    float boxM;
    #pragma varyings
    float2 corner;
    float fade;
    #pragma body
    float3 eye = scn_frame.inverseViewTransform[3].xyz;
    float2 k = _geometry.texcoords[0];
    float2 z = _geometry.texcoords[1];
    float3 seed = _geometry.position.xyz;
    float t = moved.w;
    float v = 0.75 + 0.5 * z.y;
    // (`moved` is how far the wind has carried them, summed in `AlpsSnowfall`: the wind changes as the road climbs.)
    float3 p = seed * boxM + moved.xyz * v;
    p += float3(sin(t * 1.1 + seed.y * 40.0), 0.0, cos(t * 0.9 + seed.x * 50.0)) * 0.22;
    float3 r = fract((p - eye) / boxM + 0.5) - 0.5;
    float3 c = eye + r * boxM;
    float3 vp = (scn_frame.viewTransform * float4(c, 1.0)).xyz;
    // A streak along its motion on the picture, a tenth of a second at the wind's speed.
    float3 mv = (scn_frame.viewTransform * float4(float3(fall.x, fall.y, fall.z) * v, 0.0)).xyz;
    float2 along = normalize(mv.xy + float2(1e-4, -1e-3));
    float2 acr = float2(-along.y, along.x);
    float d = length(vp);
    // (Never under a pixel or so: far flakes would flicker.)
    float size = max(z.x, d * 0.0011) * step(z.y, fall.w);
    size *= smoothstep(0.55, 1.3, d);
    vp.xy += acr * k.x * size + along * k.y * (size + 0.010 * length(mv.xy));
    out.corner = k;
    out.fade = (1.0 - smoothstep(boxM * 0.32, boxM * 0.5, d)) * clamp(1.0 - (0.9 - d) * 1.5, 0.0, 1.0);
    _geometry.position = float4((scn_node.inverseModelTransform * (scn_frame.inverseViewTransform * float4(vp, 1.0))).xyz, 1.0);
    """

    static let flakeFragment = lib + """

    #pragma transparent
    #pragma body
    float r = dot(in.corner, in.corner);
    float a = pow(saturate(1.0 - r), 1.4) * in.fade * 0.95;
    float3 c = float3(1.25, 1.31, 1.40);
    _output.color = float4(c * a, a);
    """
}
