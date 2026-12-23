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
        return p * (1.0 + 0.7 * (1.0 - alS(0.0, 0.11, l))) * mix(float3(1.0), float3(0.44, 0.47, 0.50), grass);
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

    // MARK: Ground

    /// Texture channel 1: (sky seen, carries its own colour), 2: that colour's red and green, 3: its blue and the metres of
    /// ploughed snow on it. Only the verges carry them all.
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

    /// `photoMode`: 1 its own tile in `photoTex`, 0 the wide pictures, -1 the colour in its vertices.
    static let groundSurface = texLib + """

    #pragma arguments
    texture2d<float> noiseTex;
    texture2d<float> photoTex;
    texture2d<float> midTex;
    texture2d<float> farTex;
    texture2d<float> grassTex;
    texture2d<float> rockTex;
    texture2d<float> gravelTex;
    texture2d<float> snowTex;
    float4 photoUV;
    float4 midUV;
    float4 farUV;
    float photoMode;
    float detailReach;
    #pragma body
    constexpr sampler cl(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float dist = length(_surface.position);
    float up = wn.y;
    float3 ph;
    if (photoMode < -0.5) {
        ph = in.own.rgb;
    } else if (photoMode > 0.5) {
        ph = photoTex.sample(cl, wp.xz * photoUV.xy + photoUV.zw).rgb;
    } else {
        float2 a = wp.xz * midUV.xy + midUV.zw, b = wp.xz * farUV.xy + farUV.zw;
        float2 ea = min(a, 1.0 - a), eb = min(b, 1.0 - b);
        float n0 = alFbm(wp.xz * 0.0013), n1 = alFbm(wp.xz * 0.011);
        float hz = wp.y + (n0 - 0.5) * 380.0;
        float3 made = mix(float3(0.085, 0.120, 0.045), float3(0.020, 0.036, 0.016), alS(0.96, 0.90, up + (n1 - 0.5) * 0.10) * (1.0 - alS(1950.0, 2250.0, hz)));
        made = mix(made, float3(0.20, 0.185, 0.155), max(alS(2200.0, 2650.0, hz), alS(0.80, 0.62, up))) * (0.75 + 0.5 * n1);
        float3 fr = mix(made, farTex.sample(cl, b).rgb, alS(0.0, 0.03, min(eb.x, eb.y)));
        ph = mix(fr, midTex.sample(cl, a).rgb, alS(0.0, 0.015, min(ea.x, ea.y)));
    }
    if (photoMode > -0.5) { ph = alClean(ph); }
    float lum = dot(ph, float3(0.2126, 0.7152, 0.0722));
    float green = alS(0.02, 0.16, (ph.g - max(ph.r * 0.94, ph.b)) / max(lum, 0.02));
    float steep = alS(0.80, 0.62, up);
    // How much of each ground lies here.
    float wRock = max(steep, alS(0.90, 0.72, up) * (1.0 - green));
    float wGrass = green * (1.0 - wRock);
    float wGravel = saturate(1.0 - wRock - wGrass);
    float near = 1.0 - alS(detailReach * 0.35, detailReach, dist);
    // A cut bank shows earth and rock; the photo, taken from above, only its lip.
    if (steep > 0.01) {
        float3 bare = mix(float3(0.135, 0.118, 0.090), float3(0.205, 0.198, 0.180), alS(0.35, 0.65, alFbm(wp.xz * 0.21 + wp.y * 0.3)));
        ph = mix(ph, bare * (0.75 + 0.8 * min(lum, 0.4)), steep * 0.72);
    }
    float3 n = wn;
    float occ = 1.0, hgt = 0.5, rough = 0.95;
    float mid = 1.0 - alS(200.0, 1500.0, dist);
    float macro = alFbm(wp.xz * 0.045);
    if (mid * steep > 0.01) {
        // Rock keeps its detail far out: ledges tens of metres across.
        float2 side = abs(wn.x) > abs(wn.z) ? wp.zy : wp.xy;
        float4 r0 = rockTex.sample(rp, side / 31.0);
        float k = (r0.b - 0.5) * 1.5 * steep * mid;
        ph *= 1.0 + k;
        n = normalize(n + (float3(r0.r - 0.5, 0.0, r0.g - 0.5)) * steep * mid * 0.9);
    }
    if (near > 0.01) {
        float4 g1 = float4(0.5), g2 = g1, s1 = g1, s2 = g1, r1 = g1, r2 = g1;
        float bed = 0.5;
        if (wGrass > 0.02) { g1 = grassTex.sample(rp, wp.xz / 2.4); g2 = grassTex.sample(rp, wp.zx / 7.3 + 0.37); }
        if (wGravel > 0.02) { s1 = gravelTex.sample(rp, wp.xz / 3.0); s2 = gravelTex.sample(rp, wp.zx / 11.0 + 0.61); }
        if (wRock > 0.02) {
            float2 side = abs(wn.x) > abs(wn.z) ? wp.zy : wp.xy;
            side += (float2(alNoise(side * 0.9), alNoise(side * 0.9 + 31.0)) - 0.5) * 0.9;
            r1 = mix(rockTex.sample(rp, wp.xz / 6.0), rockTex.sample(rp, side / float2(7.5, 4.6)), alS(0.82, 0.6, up));
            r2 = rockTex.sample(rp, side.yx / 1.7 + 0.2);
            // Beds, tilted, in light and dark.
            bed = alFbm(float2(side.x * 0.16 + side.y * 0.34, side.y * 2.1 - side.x * 0.55));
        }
        float bG = 1.0 + (g1.b - 0.5) * 1.35 + (g2.b - 0.5) * 0.9;
        float bS = 1.0 + (s1.b - 0.5) * 1.5 + (s2.b - 0.5) * 0.8;
        float bR = (1.0 + (r1.b - 0.5) * 1.5 + (r2.b - 0.5) * 1.2) * (0.62 + 0.76 * bed);
        float b = wGrass * bG + wGravel * bS + wRock * bR;
        float3 tint = mix(float3(1.0), mix(float3(1.13, 1.05, 0.72), float3(0.86, 1.06, 0.80), macro), wGrass * 0.6);
        ph = mix(ph, ph * max(b, 0.12) * tint, near);
        float2 nx = (g1.rg - 0.5) * (1.5 * wGrass) + (s1.rg - 0.5) * (1.7 * wGravel) + ((r1.rg - 0.5) * 1.8 + (r2.rg - 0.5) * 0.8) * wRock;
        n = normalize(n + float3(nx.x, 0.0, -nx.y) * near);
        hgt = mix(0.5, g1.a * wGrass + s1.a * wGravel + r1.a * wRock, near);
        occ = mix(1.0, 0.55 + 0.45 * alS(0.05, 0.5, hgt), near);
    }
    // Snow.
    float sn = alFbm(wp.xz * 0.021);
    // The far terrain's facets are smoother than its cliffs: broken ground sheds snow by streaks and ribs.
    float crag = 0.0;
    float wide = alS(250.0, 900.0, dist) * step(1700.0, wp.y);
    if (wide > 0.01) {
        float2 q = float2(dot(wp.xz, normalize(float2(wn.z, -wn.x) + 1e-4)), wp.y * 0.55);
        float4 rk = rockTex.sample(rp, q / 210.0), rl = rockTex.sample(rp, q.yx / 640.0 + 0.3);
        float rib = alFbm(q * float2(0.021, 0.006)) * 0.6 + alFbm(wp.xz * 0.009) * 0.4;
        float tilt = alS(0.94, 0.70, up);
        crag = wide * tilt * saturate((rib - 0.36) * 2.0 + (0.5 - rk.b) * 1.3 + (0.12 - lum) * 0.8);
        n = normalize(n + float3(wn.x, 0.0, wn.z) * ((rk.b - 0.5) * 1.6 + (rl.b - 0.5) * 1.4) * wide * tilt + float3(rk.r - 0.5, 0.0, rk.g - 0.5) * 0.7 * wide * tilt);
        ph *= mix(1.0, 0.72 + 0.9 * rk.b * rib, wide * tilt);
    }
    float cover = (1.0 - 0.92 * alS(0.35, 0.75, crag)) * (wp.y < 1750.0 ? 0.0 : alSnow(wp.y, up, sn, saturate(0.75 - hgt * 0.8 + (macro - 0.5) * 0.7)));
    cover = max(cover, alS(0.03, 0.22, in.own.a));
    if (cover > 0.003) {
        float4 w1 = snowTex.sample(rp, wp.xz / 5.0), w2 = snowTex.sample(rp, wp.zx / 21.0);
        float3 white = float3(0.80, 0.84, 0.89) * (0.90 + 0.20 * w2.b + (w1.b - 0.5) * 0.5 * near);
        float glint = step(0.9925, w1.a) * near * (1.0 - alStorm(wp.y));
        ph = mix(ph, white + glint, cover);
        float2 d = ((w1.rg - 0.5) * 0.55 * near + (w2.rg - 0.5) * 0.8 * mid) * cover;
        n = normalize(mix(n, wn, cover * mix(0.75, 0.30, wide)) + float3(d.x, 0.0, -d.y));
        rough = mix(rough, 0.72, cover);
        occ = mix(occ, 1.0, cover * 0.8);
    }
    _surface.diffuse = float4(ph, 1.0);
    _surface.roughness = rough;
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = occ * mix(0.55, 1.0, in.info.x) * alSoft(n, wp.y);
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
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

    static let roadSurface = texLib + """

    #pragma arguments
    texture2d<float> noiseTex;
    texture2d<float> tarTex;
    texture2d<float> tarDetail;
    texture2d<float> snowTex;
    #pragma body
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float dist = length(_surface.position);
    float x = in.lane.x, s = in.lane.y, hw = in.info.x;
    float near = 1.0 - alS(18.0, 70.0, dist);
    float3 a = tarTex.sample(rp, wp.xz / 1.1).rgb;
    float4 d = tarDetail.sample(rp, wp.xz / 1.1);
    float n1 = alFbm(wp.xz * 0.35), n2 = alFbm(float2(x * 0.9, s * 0.035) + 3.0), n3 = alNoise(wp.xz * 2.7);
    float3 c = a * float3(1.12, 1.10, 1.06) * (0.80 + 0.42 * n1) * (0.86 + 0.28 * n2);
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
        c *= 1.0 - 0.42 * alS(0.030, 0.012, cr) * near;
    }
    // Markings: solid edge lines, a dashed centre line where two lanes fit; worn.
    float aa = max(fwidth(x), 0.004);
    float wear = alS(0.22, 0.52, 0.72 * n3 + 0.45 * n1 + 0.12);
    float edge = saturate((0.06 - abs(ax - (hw - 0.28))) / aa + 0.5) * alS(2.35, 2.5, hw);
    float dash = saturate((0.055 - ax) / aa + 0.5) * step(fract(s / 7.5), 0.4) * alS(2.75, 2.9, hw);
    float paint = max(edge, dash) * wear;
    c = mix(c, float3(0.62, 0.62, 0.59) * (0.85 + 0.2 * d.a), paint * 0.92);
    float3 n = wn;
    float2 nx = (d.rg - 0.5) * 2.0 * near;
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
        float cover = alS(0.57, 0.65, w) * alS(0.02, 0.2, drift) * 0.96;
        float slush = alS(0.30, 0.56, w) * alS(0.02, 0.2, drift);
        c = mix(c, float3(0.34, 0.36, 0.39) * (0.8 + 0.5 * sw.b), slush * 0.7);
        c = mix(c, float3(0.78, 0.82, 0.87) * (0.86 + 0.28 * sw.b), cover);
        n = normalize(n + float3(sw.r - 0.5, 0.0, 0.5 - sw.g) * 0.7 * cover * near);
        rough = mix(rough, 0.70, max(cover, slush * 0.6));
    }
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = rough;
    _surface.metalness = 0.0;
    _surface.ambientOcclusion = mix(1.0, 0.75 + 0.25 * d.b, near) * in.info.y;
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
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
    static let builtSurface = texLib + """

    #pragma arguments
    texture2d<float> noiseTex;
    texture2d<float> rockTex;
    texture2d<float> gravelTex;
    #pragma body
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float dist = length(_surface.position);
    float near = 1.0 - alS(30.0, 160.0, dist);
    float2 uv = in.face;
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
        // Coursed rubble: rows of stones of uneven length, mortar drawn back.
        float v = uv.y / 0.27, row = floor(v);
        float len = 0.36 + 0.26 * alHash(float2(row, 1.0));
        float u = uv.x / len + 7.13 * alHash(float2(row, 2.0));
        u += 0.22 * sin(u * 2.1 + row);
        float2 f = float2(fract(u), fract(v));
        float2 e = min(f, 1.0 - f) * float2(len, 0.27);
        float joint = alS(0.028, 0.006, min(e.x, e.y) + (alNoise(side * 19.0) - 0.5) * 0.016) * (1.0 - saturate(max(aw.x, aw.y) / 0.06));
        float id = alHash(float2(floor(u), row));
        float4 r = rockTex.sample(rp, side / 2.3 + id);
        c *= (0.62 + 0.62 * id) * mix(float3(1.0), mix(float3(1.10, 1.0, 0.86), float3(0.92, 0.98, 1.06), alHash(float2(row, floor(u)))), 0.8);
        c *= 1.0 + (r.b - 0.5) * 2.0 * near;
        c = mix(c, float3(0.30, 0.285, 0.26), joint * 0.65);
        c *= 0.80 + 0.36 * grime;
        c = mix(c, float3(0.20, 0.215, 0.13), alS(0.60, 0.78, alFbm(side * 1.7 + 4.0)) * 0.45);     // lichen
        n = normalize(n + (float3(r.r - 0.5, r.g - 0.5, r.r - 0.5)) * 1.1 * near);
        occ = 1.0 - 0.55 * joint; hgt = 1.0 - joint;
    } else if (m == 4) {
        c *= 0.86 + 0.24 * grime; rough = 0.42; metal = 0.75;
    } else if (m == 5) {
        rough = 0.08;
    } else if (m == 6) {
        float4 g = gravelTex.sample(rp, side / 1.6);
        c *= (0.72 + 0.46 * grime) * (1.0 + (g.b - 0.5) * 0.3 * near);
        c *= 1.0 - 0.30 * alS(0.5, 0.75, alFbm(float2(side.x * 1.6, side.y * 0.22)));
    } else if (m == 8) {
        float4 r = mix(rockTex.sample(rp, side / 2.6), rockTex.sample(rp, side.yx / 0.9), 0.35);
        c *= (1.0 + (r.b - 0.5) * 2.6) * (0.75 + 0.5 * grime);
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
    """

    // MARK: Plants

    /// Channel 0: atlas place; 1: occlusion and sway; 2: the stem's foot, in the node's axes; 3: brightness, and the snow it can carry.
    /// Each tree is drawn between `reachNear` and `reachFar` metres of the eye, by its own distance, so that a stand's
    /// near, middle and far versions hand over tree by tree.
    static let plantGeometry = lib + """

    #pragma arguments
    float reachNear;
    float reachFar;
    float swayBy;
    #pragma varyings
    float3 wpos;
    float2 occ;
    float2 tone;
    float2 puv;
    float3 wnrm;
    #pragma body
    float2 foot = _geometry.texcoords[2];
    float3 eye = scn_frame.inverseViewTransform[3].xyz;
    float3 fw = (scn_node.modelTransform * float4(foot.x, _geometry.position.y, foot.y, 1.0)).xyz;
    float t = scn_frame.time;
    float2 sw = _geometry.texcoords[1];
    float gust = 0.6 + 0.4 * sin(t * 0.5 + fw.x * 0.05) + 0.9 * alStorm(fw.y);
    _geometry.position.xz += float2(sin(t * 1.3 + fw.x + sw.y * 3.0), cos(t * 1.1 + fw.z)) * (sw.y * swayBy * gust);
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    // (The shadow pass is orthographic, and its eye is the sun: everything near casts.)
    if (scn_frame.projectionTransform[3][3] < 0.5) {
        float d = length(fw.xz - eye.xz);
        if (d < reachNear || d >= reachFar) { _geometry.position.xyz = float3(foot.x, -9999.0, foot.y); }
    }
    out.occ = sw;
    out.tone = _geometry.texcoords[3];
    out.puv = _geometry.texcoords[0];
    out.wnrm = _geometry.normal;
    """

    static let plantSurface = lib + """

    #pragma arguments
    texture2d<float> leafTex;
    float leafPx;
    float alphaGain;
    float glow;
    float sunNow;
    #pragma body
    constexpr sampler cl(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
    float2 uv = in.puv;
    float4 t = leafTex.sample(cl, uv);
    float2 px = uv * leafPx;
    float lod = max(0.5 * log2(max(dot(dfdx(px), dfdx(px)), dot(dfdy(px), dfdy(px)))), 0.0);
    float al = t.a * (1.0 + lod * alphaGain);
    if (al < 0.44) { discard_fragment(); }
    float3 wn = normalize(in.wnrm);
    float3 c = t.rgb * in.tone.x;
    float ao = in.occ.x;
    if (in.wpos.y > 1800.0) {
        float snow = alS(1860.0, 2380.0, in.wpos.y + (alNoise(in.wpos.xz * 0.02) - 0.5) * 90.0) * in.tone.y;
        float n = alNoise(in.wpos.xz * 9.0 + in.wpos.y * 7.0);
        c = mix(c, float3(0.78, 0.82, 0.88), alS(1.02 - 0.95 * snow, 1.42 - 0.95 * snow, 0.42 * saturate(wn.y + 0.25) + 0.33 * ao + 0.42 * n) * alS(0.0, 0.08, snow) * 0.94);
    }
    float3 L = \(f3(AlpsWeather.toSun));
    float3 V = -(scn_frame.inverseViewTransform * float4(normalize(_surface.position), 0.0)).xyz;
    // Cards bend their light to the crown, both faces alike.
    if (dot(wn, V) < -0.35) { wn = normalize(wn + V * 0.6); }
    float back = pow(saturate(dot(-V, L)), 2.0) * saturate(0.35 - dot(wn, L) * 0.65);
    _surface.diffuse = float4(c * mix(0.62, 1.0, ao), 1.0);
    _surface.emission = float4(c * float3(1.25, 1.35, 0.5) * back * glow * ao * sunNow, 1.0);
    _surface.ambientOcclusion = ao * alSoft(wn, in.wpos.y);
    _surface.roughness = 0.95;
    _surface.metalness = 0.0;
    _surface.normal = normalize((scn_frame.viewTransform * float4(wn, 0.0)).xyz);
    """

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
