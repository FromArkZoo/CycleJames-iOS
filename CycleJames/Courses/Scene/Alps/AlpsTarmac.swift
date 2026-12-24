import simd

/// The carriageway: its mesh, and what lies on it. The stones are photo scans, the cracks, patches and slush strips of road seen
/// from above (scripts/courses/textures/bake_road.py); where each lies, how old the tarmac is and how wet or white, is worked out
/// here from the place on the road and the height above the sea. scripts/courses/road/stage.zsh draws it alone, on a Mac.
enum AlpsTarmac {
    /// The layers of `tarTex` and `stripTex`, in the shader's order.
    static let stones = ["cj_road_worn", "cj_road_new"], strips = ["cj_road_cracks", "cj_road_marks", "cj_road_snow"]
    static let channels = 4
    /// Metres along the road after which the strips and the noise laid over them begin again: a multiple of 32, small enough that
    /// a millimetre still counts.
    static let round = 512

    /// One row across the road.
    struct Row {
        var p, right, ahead: SIMD3<Float>
        var half: Float
        /// Metres along the ride, whole ones.
        var s: Int
        /// How sharply the road turns to the right here, 1 / metres.
        var bend: Float
        /// Daylight's share: less in a gallery.
        var open: Float
        /// How high what stands beside the road reaches, left and right: a wet road mirrors it.
        var walls: SIMD2<Float>
    }

    static let across: [Float] = [-1, -0.86, -0.5, 0, 0.5, 0.86, 1], plain: [Float] = [-1, 0, 1]

    /// Texture channel 0: metres right of the middle, and along the ride; 1: half the width, daylight; 2: metres along again, from
    /// the last `round`, and the bend; 3: the walls.
    static func mesh(_ rows: [Row], near: Bool, origin: SIMD3<Float>, into m: inout AlpsMesh) {
        let across = near ? Self.across : plain, w = across.count
        // (Counted from the first row's round on, so that it only grows within a mesh.)
        let base = rows.first.map { Int((Double($0.s) / Double(round)).rounded(.down)) * round } ?? 0
        for (q, c) in rows.enumerated() {
            let up = simd_normalize(simd_cross(c.right, c.ahead))
            for a in across {
                let x = a * c.half
                let p = c.p + c.right * x - SIMD3(0, 0.012 * abs(x), 0) + (near ? .zero : SIMD3(0, 0.12, 0))
                m.put(p - origin, up, SIMD2(x, Float(c.s)), SIMD2(c.half, c.open), SIMD2(Float(c.s - base), c.bend), c.walls)
            }
            guard q > 0 else { continue }
            for a in 0..<(w - 1) {
                let b = UInt32((q - 1) * w + a), t = UInt32(q * w + a)
                m.quad(b, b + 1, t + 1, t)
            }
        }
    }
}

extension AlpsShaders {
    static let roadGeometry = """
    #pragma varyings
    float3 wpos;
    float3 wnrm;
    float2 lane;
    float2 info;
    float2 along;
    float2 walls;
    float2 spot;
    #pragma body
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.wnrm = _geometry.normal;
    out.lane = _geometry.texcoords[0];
    out.info = _geometry.texcoords[1];
    out.along = _geometry.texcoords[2];
    out.walls = _geometry.texcoords[3];
    // East and south to a tenth of a millimetre: a place kilometres from the origin is known to one only, and stones would smear.
    // (Counted from the last twelve metres, so that pictures 3, 2 and 1.5 m wide go on from one mesh to the next.)
    float2 far = scn_node.modelTransform[3].xz;
    out.spot = _geometry.position.xz + (far - 12.0 * floor(far / 12.0));
    """

    private static let roadLib = """

    #ifndef AL_ROAD
    #define AL_ROAD
    // How much of a pixel `aa` metres wide a stripe covers whose edge lies `inside` metres further out, and that is `wide` across.
    static inline float arStripe(float inside, float wide, float aa) { return saturate(inside / aa + 0.5) * min(1.0, wide / aa); }
    // A wet road's mirror under cloud: the grey above, or the wall beside it. `r` where the eye's ray goes on to; `right` the road's.
    static inline float3 arMirror(float3 r, float3 right, float x, float hw, float2 walls) {
        float side = dot(r, right), to = (side > 0.0 ? hw - x : hw + x) + 0.6;
        float high = to * max(r.y, 0.0) / max(abs(side), 0.02), wall = side > 0.0 ? walls.y : walls.x;
        return mix(alAir(float3(r.x, max(r.y, 0.0), r.z), 1.0), float3(0.095, 0.098, 0.100), alS(wall + 0.12, wall - 0.12, high) * step(0.1, wall) * 0.92);
    }
    // How much of what the ray `r` meets is the rider on his bicycle: `rd` lies the road's point from under him, `fw` is his way.
    static inline float arRider(float3 rd, float2 fw, float3 r, float soft) {
        float flat_ = max(dot(r.xz, r.xz), 1e-4), t = -dot(rd.xz, r.xz) / flat_;
        if (t < 0.0) { return 0.0; }
        float high = rd.y + r.y * t, miss = length(rd.xz + r.xz * t), broad = abs(r.x * fw.y - r.z * fw.x) / sqrt(flat_);
        float body = alS(0.55, 0.95, high), wide = mix(mix(0.07, 0.75, broad), mix(0.19, 0.38, broad), body), b = 0.03 + soft * t;
        return alS(wide + b, wide - b, miss) * mix(0.62, 0.92, body) * alS(1.72, 1.45, high);
    }
    #endif

    """

    static let roadSurface = texLib + sunLib + coatLib + roadLib + """

    #pragma arguments
    \(sunArgs)
    texture2d<float> noiseTex;
    texture2d_array<float> tarTex;
    texture2d_array<float> stripTex;
    texture2d_array<float> grainTex;
    texture2d_array<float> coatTex;
    texture2d_array<float> fieldTex;
    float4 riderAt;
    #pragma body
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    // (A strip is 6.4 m wide: where the road is wider it is seen again in a mirror.)
    constexpr sampler mr(filter::linear, mip_filter::linear, s_address::mirrored_repeat, t_address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float hw = in.info.x, sl = in.along.x, bend = in.along.y;
    // The rows lie a metre apart, and between them a bend is round: so its lines are drawn.
    float lx = in.lane.x, ft = fract(sl), x = lx + bend * max(1.0 - bend * lx, 0.0) * ft * (1.0 - ft) * 0.5, ax = abs(x);
    float2 spot = in.spot, gx = dfdx(spot), gy = dfdy(spot), ux = dfdx(float2(lx, sl)), uy = dfdy(float2(lx, sl));
    // Metres of road a pixel spans, the way it spans fewer, and across the road.
    float px = max(min(length(gx), length(gy)), max(length(gx), length(gy)) / 8.0), pw = max(abs(ux.x) + abs(uy.x), 0.002);
    float close = 1.0 - alS(0.0025, 0.010, px), near = 1.0 - alS(0.008, 0.045, px);
    // Which way right and ahead lie.
    float det = ux.x * uy.y - ux.y * uy.x;
    float2 r2 = (gx * uy.y - gy * ux.y) * (det < 0.0 ? -1.0 : 1.0);
    float3 right = normalize(float3(r2.x, 0.0, r2.y) + float3(1e-9, 0.0, 0.0)), ahead = float3(right.z, 0.0, -right.x);
    // (Of steps of a sixteenth, so that the noise meets itself where `sl` begins again.)
    float2 lane = float2(x, sl);
    float n1 = alFbm(lane * float2(0.25, 0.1875)), n2 = alFbm(lane * float2(0.9, 0.0625) + 3.0), n3 = alFbm(lane * 1.5 + 11.0), n4 = alFbm(lane * 9.0 + 23.0);

    // Snow first: where it lies thick nothing of the road is seen, so nothing of the road is looked up.
    // (`thick`: how far it stands over what the ploughs left bare; stones that show through take a little of it, below.)
    bool snowy = wp.y > 2060.0;
    float4 sw = float4(0.0), fd = float4(0.5);
    float2 sq = float2(0.0), sx = float2(0.0), sy = float2(0.0);
    float thick = -1.0;
    if (snowy) {
        float drift = alS(2100.0, 2700.0, wp.y + (n1 - 0.5) * 150.0);
        float xs = x + 0.35 * (alFbm(float2(sl * 0.0625, 41.0)) - 0.5);
        sq = float2(0.5 + 0.5 * xs / hw, sl / 32.0); sx = float2(0.5 * ux.x / hw, ux.y / 32.0); sy = float2(0.5 * uy.x / hw, uy.y / 32.0);
        sw = stripTex.sample(mr, sq, 2, gradient2d(sx, sy));
        fd = fieldTex.sample(rp, spot / 1.5, 0, gradient2d(gx / 1.5, gy / 1.5));
        thick = sw.b + (n1 - 0.5) * 0.40 + (n3 - 0.5) * 0.22 + (fd.b - 0.5) * 0.24 * near + (n4 - 0.5) * 0.10 - mix(1.10, 0.20, drift);
    }
    bool buried = thick > 0.34 + 0.08 * close;

    // The rider: where he is there is less sky over the road, least of all under the tyres.
    float3 rd = wp - riderAt.xyz;
    bool beside = dot(rd.xz, rd.xz) < 25.0 && abs(rd.y) < 1.2;
    float2 fw = beside ? float2(cos(riderAt.w), sin(riderAt.w)) : float2(1.0, 0.0);
    float below = 1.0;
    if (beside) {
        float a = dot(rd.xz, fw), b = rd.z * fw.x - rd.x * fw.y, b2 = b * b, ra = a + 0.495, rf = a - 0.495;
        below = 1.0 - min(0.62 * (exp(-b2 / 0.0022 - ra * ra / 0.012) + exp(-b2 / 0.0022 - rf * rf / 0.012)) + 0.30 * exp(-b2 / 0.075 - a * a / 0.40), 0.8);
    }
    float3 c = float3(0.1), n = wn, glow = float3(0.0);
    float h = 0.5, rough = 0.78, occ = 1.0, crack = 0.0, dry = 1.0, wet = 1.0 - 0.45 * alS(1920.0, 2140.0, wp.y + (n1 - 0.5) * 120.0);
    if (!buried) {
        // The road was laid a stretch at a time, one lane at a time here and there: so old is this one.
        float cell = floor(in.lane.y / 190.0), f = in.lane.y / 190.0 - cell, cut = 0.25 + 0.5 * alHash(float2(cell, 11.0));
        float id = cell + step(cut, f);
        float4 own = float4(alHash(float2(id, 1.0)), alHash(float2(id, 2.0)), alHash(float2(id, 3.0)), alHash(float2(id, 4.0)));
        float joint = abs(f - cut) * 190.0 + (n4 - 0.5) * 0.02;
        float middle = x - 0.05 + (n3 - 0.5) * 0.05;
        bool halved = own.x < 0.22 && hw > 2.6;
        bool fresh = own.x > 0.82 || (halved && (own.y > 0.5) == (middle > 0.0));
        float age = fresh ? 0.12 + 0.2 * own.y : 0.62 + 0.38 * own.y;

        // Cracks and patches: the same 32 m again and again, but turned over from one stretch to the next, and here and there shut.
        float flip = own.z > 0.5 ? 1.0 : -1.0;
        float2 c0 = float2(0.5 + flip * x / 6.4, (sl + 32.0 * own.w) / 32.0), c1 = float2(0.5 - flip * x / 6.4, (sl + 19.0 * own.w) * 13.0 / 512.0);
        float2 cx = float2(flip * ux.x / 6.4, ux.y / 32.0), cy = float2(flip * uy.x / 6.4, uy.y / 32.0);
        float4 k0 = stripTex.sample(mr, c0, 0, gradient2d(cx, cy)), k1 = stripTex.sample(mr, c1, 1, gradient2d(cx * float2(-1.0, 0.8125), cy * float2(-1.0, 0.8125)));
        // (Here a hair, there a finger wide.)
        k0.a = 1.0 - k0.a; k1.a = 1.0 - k1.a;
        float worn = fresh ? 0.0 : 0.10 + 0.90 * own.w;
        float shut0 = max(1.10 - worn * 0.95 - (n1 - 0.5) * 2.0 - (n4 - 0.5) * 0.15, 0.06), shut1 = max(1.12 - worn * 0.85 - (alNoise(lane * float2(0.125, 0.125) + 31.0) - 0.5) * 1.3, 0.06);
        float open = max(alS(shut0, shut0 + 0.9, k0.r), 0.85 * alS(shut1, shut1 + 0.9, k1.r)) * step(0.01, worn);
        float turn = floor((in.lane.y + 19.0 * own.w) * 13.0 / 512.0), row = fract(c1.y) * 32.0;
        float which = step(7.0, row) + step(12.5, row) + step(20.0, row) + step(26.0, row);
        float deepIn = (k1.b - 0.5) * 0.24, laid = step(0.52 + 0.4 * (1.0 - worn), alHash(float2(turn * 5.0 + which, id)));
        float patched = laid * saturate(deepIn / max(px, 0.004) + 0.5);
        bool isNew = fresh || (laid > 0.5 && deepIn > 0.0 && own.y > 0.35);

        // The stones: every few metres another part of the scan, turned another way, so that its own three metres do not show.
        int v = int(clamp(alNoise(lane * 0.4375 + 7.0) * 1.5 - 0.25 + (n4 - 0.5) * 0.06, 0.0, 0.999) * 4.0);
        float2 e = v == 0 ? float2(1.0, 0.0) : v == 1 ? float2(0.0, 1.0) : v == 2 ? float2(-1.0, 0.0) : float2(0.0, -1.0);
        float2 q = spot / 3.0, tx = gx / 3.0, ty = gy / 3.0;
        #define AR_TURN(a) float2(e.x * (a).x - e.y * (a).y, e.y * (a).x + e.x * (a).y)
        float4 d = tarTex.sample(rp, AR_TURN(q) + float(v) * 0.37, isNew ? 1 : 0, gradient2d(AR_TURN(tx), AR_TURN(ty)));
        float2 g = float2(d.r - 0.5, 0.5 - d.g), lean = float2(e.x * g.x + e.y * g.y, e.x * g.y - e.y * g.x);
        h = max(2.0 * d.a - 1.0, 0.0);
        float l = 4.0 * d.b * d.b, stone = alS(1.1, 2.4, l);
        n = normalize(wn + float3(lean.x, 0.0, lean.y) * mix(0.5, 1.5, close));

        // Grey with age, blue-black when new.
        c = mix(float3(0.047, 0.050, 0.050), float3(0.100, 0.106, 0.104), isNew ? min(age, 0.35) : age);
        float tone = 1.0 + (k0.g - 0.5) * 0.55 + (k1.g - 0.5) * 0.30 + (n1 - 0.5) * 0.16;
        c *= mix(l, 1.0 + (l - 1.0) * 1.12, age) * tone * mix(float3(1.02, 1.0, 0.97), float3(0.97, 1.0, 1.03), stone);
        // Wheels keep two tracks a lane swept and polished, and leave their rubber where they brake and turn.
        float track = exp(-pow((abs(ax - hw * 0.5) - 0.74) / 0.34, 2.0)) * alS(2.2, 2.9, hw);
        c *= 1.0 + 0.05 * track * age - 0.05 * exp(-pow((ax - hw * 0.5) / 0.35, 2.0));
        c *= 1.0 - k1.a * (0.16 + 0.34 * saturate(abs(bend) * 14.0));
        rough = mix(0.90, 0.62, stone * close) - 0.07 * track;
        occ = mix(1.0, 0.55 + 0.45 * alS(0.10, 0.52, h), close);

        // What has opened: crisp where stones are seen, its share of the pixel beyond.
        crack = alS(mix(0.10, 0.52, close), mix(1.0, 0.84, close), open + (0.5 - h) * 0.55 * close) * (1.0 - patched);
        float lost = alS(0.35, 0.65, k0.b + (0.5 - h) * 0.4 * close) * worn * alS(0.40, 0.60, n1) * (1.0 - patched);
        c *= 1.0 - 0.26 * lost;
        // Its lips are broken: stones gone, their beds dark, the odd fresh face.
        float lips = alS(0.0, 0.55, open) * (1.0 - patched);
        c *= 1.0 - lips * (0.34 + 0.40 * alS(0.62, 0.30, h) * close);
        c = mix(c, float3(0.020, 0.0195, 0.0185) * (0.6 + 2.0 * alS(0.42, 0.85, h)), crack * 0.88);
        occ *= 1.0 - 0.8 * crack;
        // Where they were sealed, bitumen: black, smooth, worn through by the highest stones.
        float sealed = step(0.60, own.z * 0.5 + own.w * 0.5) * (fresh ? 0.0 : 1.0);
        float tar = sealed * alS(0.5 - 0.3 * (1.0 - close) - 0.08, 0.5 + 0.3 * (1.0 - close) + 0.08, k0.a + (0.42 - h) * 0.24 * close);
        // Round a patch and along every joint too.
        float rim = laid * arStripe(0.016 + 0.010 * (n4 - 0.5) - abs(deepIn), 0.03, max(px, 0.004)) * 0.8;
        rim = max(rim, arStripe(0.016 - joint, 0.032, max(length(float2(ux.y, uy.y)), 0.004)) * 0.75);
        if (halved) { rim = max(rim, arStripe(0.011 - abs(middle), 0.022, pw) * 0.6); }
        tar = max(tar, rim * mix(1.0, alS(0.75, 0.45, h), close * 0.7));
        c = mix(c, float3(0.021, 0.0205, 0.020) * (0.8 + 0.4 * l), tar * 0.92);
        rough = mix(rough, 0.74, tar);
        n = normalize(mix(n, wn, tar * 0.45));

        // Paint: the edge lines, and down in the valley a broken one in the middle. It goes from the tops of the stones first, and in flakes.
        float off = hw - 0.40, wide = 0.115;
        float edge = arStripe(wide * 0.5 - abs(ax - off - (n2 - 0.5) * 0.05) + ((h - 0.5) * 0.012 + (n4 - 0.5) * 0.008) * near, wide, pw) * alS(2.35, 2.5, hw);
        float dash = arStripe(0.055 - ax + ((h - 0.5) * 0.012 + (n4 - 0.5) * 0.008) * near, 0.11, pw) * step(fract(sl * 0.125), 0.40) * alS(2.75, 2.9, hw)
            * alS(1590.0, 1540.0, wp.y) * alS(0.055, 0.035, abs(bend));
        float left = (fresh ? 0.88 : 0.53 + 0.32 * own.y) + (n3 - 0.5) * 0.62 + (n4 - 0.5) * 0.85 - 0.05 * step(ax, 1.0);
        float level = mix(-0.15, 1.20, saturate(left));
        float paint = max(edge, dash) * alS(level + 0.13, level - 0.13, mix(0.5, h, close)) * (1.0 - patched * step(0.3, own.y)) * (1.0 - tar) * (1.0 - 0.95 * crack);
        c = mix(c, float3(0.52, 0.525, 0.51) * (0.66 + 0.30 * h + 0.35 * (n3 - 0.3)) * mix(1.0, 0.88 + 0.12 * l, close), paint * 0.93);
        rough = mix(rough, 0.62, paint);
        n = normalize(mix(n, wn, paint * 0.30));

        // Outside the line nothing polishes it: darker, dusty, then the tarmac breaks off among the verge's gravel.
        float in_ = hw - ax, outer = alS(0.62, 0.28, in_);
        c *= 1.0 - 0.10 * outer * (1.0 - paint);
        float dust = outer * alS(0.30, 0.75, n3 * 0.6 + n1 * 0.4 + 0.25 * outer) * (1.0 - 0.7 * paint);
        c = mix(c, float3(0.185, 0.172, 0.146) * mix(1.0, 0.65 + 0.35 * l, close), dust * 0.42);
        if (in_ < 0.75) {
            float4 s1 = grainTex.sample(rp, spot / 2.0, 1, gradient2d(gx / 2.0, gy / 2.0));
            float3 c2 = coatTex.sample(rp, spot / 2.0, 3, gradient2d(gx / 2.0, gy / 2.0)).rgb * 4.0;
            c2 = float3(0.185, 0.170, 0.140) * mix(c2, float3(dot(c2, float3(0.2126, 0.7152, 0.0722))), 0.7);
            float torn = 0.03 + 0.20 * alS(0.30, 0.75, alFbm(float2(sl * 0.625, sign(x) * 5.0))) + 0.10 * (n3 - 0.5) + 0.05 * (n4 - 0.5);
            // The broken edge, and grit the wheels have thrown in from there: single stones, fewer and fewer.
            float grit = alS(0.0, mix(0.5, 0.10, close), s1.a - mix(0.40, 1.02, saturate((in_ - torn) / (0.14 + 0.55 * n1))) + 0.04 * (n4 - 0.5));
            float gone = max(alS(torn + 0.02, torn - 0.02, in_ + (h - 0.5) * 0.05 * near), grit);
            c = mix(c * (1.0 - 0.35 * alS(0.05, 0.0, abs(in_ - torn)) * near), c2, gone);
            n = normalize(mix(n, normalize(wn + float3(s1.r - 0.5, 0.0, 0.5 - s1.g) * 2.0 * near), gone));
            h = mix(h, s1.a, gone);
            rough = mix(rough, 0.92, gone);
            occ = mix(occ, mix(1.0, 0.55 + 0.45 * alS(0.05, 0.5, s1.a), near), gone);
        }

        // Damp from the melting line up: first along the foot of the walls and out of the cracks, then all of it, and water stands in
        // the hollows between the stones, in the tracks and at the edges.
        if (wp.y > 1800.0) {
            float seep = alS(0.20, 0.75, (wp.y - 1850.0) / 130.0 + 0.45 * alS(1.6, 0.1, in_) + 1.3 * (n1 - 0.5) + 1.1 * (n2 - 0.5) + 0.35 * alS(0.10, 0.5, k0.a) * worn
                - 0.16 * track + (0.5 - h) * 0.35 * near + 0.20 * (n4 - 0.5));
            float film = alS(1920.0, 2140.0, wp.y + (n1 - 0.5) * 120.0);
            float pool = alS(0.44, 0.70, 0.62 * n2 + 0.38 * n3 + 0.10 * track + 0.12 * alS(0.9, 0.2, in_) - 0.10 * (1.0 - film)) * alS(0.02, 0.5, film);
            float water = seep * alS(-0.26, 0.24, mix(-0.35, 0.42, film) + 0.85 * pool - mix(0.5, h, close) + 0.10 * (n4 - 0.5));
            // (Where it rains or snows nothing dries out: the highest stones keep a skin of water.)
            water = max(water, 0.45 * seep * film);
            c *= mix(1.0, mix(0.46, 0.38, water), seep);
            c = mix(c, c * float3(0.97, 0.99, 1.01), seep);
            n = normalize(mix(n, normalize(wn + float3(lean.x, 0.0, lean.y) * 0.06), water * 0.97));
            rough = mix(rough, mix(0.62, 0.09, water), seep);
            // The cloud's light has no direction of its own here, so its mirror is worked out: the flatter one looks along it the brighter.
            float3 eye = normalize(scn_frame.inverseViewTransform[3].xyz - wp), m = normalize(mix(wn, n, mix(0.5, 1.0, water))), r = reflect(-eye, m);
            float up = saturate(dot(m, eye)), sheen = 0.02 + (mix(0.50, 0.93, water) - 0.02) * pow(1.0 - up, 5.0);
            glow = arMirror(r, right, x, hw, in.walls) * (sheen * seep * mix(0.35, 1.0, water) * alStorm(wp.y));
            if (beside) { glow *= 1.0 - arRider(rd, fw, r, mix(0.30, 0.05, water)); }
            occ = mix(occ, 1.0, water * 0.7);
            wet = 1.0 - 0.45 * seep * film;
        }
    }
    // Then slush, and snow: what the ploughs leave, worn through by the wheels.
    if (snowy) {
        float w = thick + (0.5 - h) * 0.16 * close;
        float slush = alS(-0.30, 0.0, w + (fd.b - 0.5) * 0.3 * near + (n3 - 0.5) * 0.5 + (n4 - 0.5) * 0.2), cover = alS(-0.03, 0.13, w);
        if (max(cover, slush) > 0.0) {
            // Its slopes, as if 9 cm stood between bare road and the ploughed edge, from what lies a step to the right and ahead.
            float2 t = float2(0.0);
            float slopes = 1.0 - alS(0.03, 0.06, px);
            if (slopes > 0.0) {
                float step1 = max(0.012, px);
                float2 over = float2(stripTex.sample(mr, sq + float2(0.5 * step1 / hw, 0.0), 2, gradient2d(sx, sy)).b, stripTex.sample(mr, sq + float2(0.0, step1 / 32.0), 2, gradient2d(sx, sy)).b);
                t = clamp(sw.b - over, -0.12, 0.12) * (0.09 / step1) * slopes;
            }
            float3 bed = right * t.x + ahead * t.y + float3(fd.r - 0.5, 0.0, 0.5 - fd.g) * 0.5 * near;
            // Slush is water with ice in it: grey, and the road shows through.
            c = mix(c, float3(0.235, 0.250, 0.268) * (0.75 + 0.5 * fd.b), slush * 0.72);
            float3 white = float3(0.76, 0.80, 0.85) * (1.08 - 0.68 * (1.0 - sw.a)) * (1.0 + (fd.b - 0.5) * 0.34 * near);
            white *= mix(float3(0.70, 0.70, 0.69), float3(1.0), alS(0.02, 0.34, w));
            c = mix(c, white, cover);
            n = normalize(mix(n, normalize(wn + bed * 1.15), max(cover, slush * 0.6)));
            rough = mix(rough, 0.40, slush);
            rough = mix(rough, 0.78, cover);
            glow *= 1.0 - max(cover, slush * 0.55);
            dry = 1.0 - max(cover, slush);
            occ = mix(occ, 1.0, max(cover, slush * 0.7));
        }
    }
    // (Under thick cloud he throws no shadow with an edge: near him the little sun there is is taken for cloud's light.)
    float veil = beside ? alS(2180.0, 2400.0, wp.y) * alS(25.0, 9.0, dot(rd.xz, rd.xz)) : 0.0;
    c *= 1.0 + 0.18 * veil;
    _surface.diffuse = float4(c, 1.0);
    _surface.roughness = rough;
    _surface.metalness = 0.0;
    _surface.emission = float4(glow * in.info.y, 1.0);
    _surface.ambientOcclusion = occ * below * in.info.y * alSoft(n, wp.y);
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
    \(sunSurface())
    // (Little of it reaches the bottom of a crack.)
    _surface.shininess *= (1.0 - 0.7 * crack * dry) * (1.0 - veil) * wet;
    """
}
