import Foundation

/// The houses' own surfaces: plaster, timber and roofs from photo scans, weathered where rain and sun reach them, and windows that
/// are flat faces in the mesh but have depth to the eye: the glass set back in its reveal, frame, curtains and a dark room behind.
extension AlpsShaders {
    /// Channel 0: metres right and up the face (a window's from the middle of its sill); 1: kind, layer and seed, red and green;
    /// 2: blue and `aux`, the kind's own figure; 3: metres above the ground, and under whatever keeps the rain off.
    static let houseGeometry = """
    #pragma varyings
    float3 wpos;
    float3 wnrm;
    float2 face;
    float4 code;
    float2 lie;
    #pragma body
    out.wpos = (scn_node.modelTransform * float4(_geometry.position.xyz, 1.0)).xyz;
    out.wnrm = _geometry.normal;
    out.face = _geometry.texcoords[0];
    out.code = float4(_geometry.texcoords[1], _geometry.texcoords[2]);
    out.lie = _geometry.texcoords[3];
    """

    private static let houseLib = """

    #ifndef AL_HOUSE
    #define AL_HOUSE
    static inline float ahSq(float x) { return x * x; }
    // Metres a scan spans (bake_houses.py's layers): plaster, stucco, render, boards, planks, joinery | slate, shingle, flat, roman.
    static inline float ahSpan(int k) { const float s[10] = { 2.0, 1.8, 1.0, 1.8, 2.0, 1.0, 8.0, 3.0, 2.6, 4.0 }; return s[k]; }
    // Red, green: which way it leans; blue: fine light and dark, 1 the mean. (The gradients are the unbroken surface's own.)
    static inline float3 ahFine(texture2d_array<float> walls, texture2d_array<float> roofs, int k, float2 uv, float2 dx, float2 dy) {
        constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
        float2 f = float2(1.0, -1.0) / ahSpan(k);
        float3 t = k < 6 ? walls.sample(rp, uv * f, uint(k), gradient2d(dx * f, dy * f)).rgb : roofs.sample(rp, uv * f, uint(k - 6), gradient2d(dx * f, dy * f)).rgb;
        return float3(t.rg - 0.5, t.b * 2.0);
    }
    static inline float3 ahHue(texture2d_array<float> hues, int k, float2 uv, float2 dx, float2 dy) {
        constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
        float2 f = float2(1.0, -1.0) / ahSpan(k);
        return hues.sample(rp, uv * f, uint(k), gradient2d(dx * f, dy * f)).rgb * 4.0;
    }
    // How far a point lies outside an opening `s` metres wide and high, its sill at 0; `rise` an arch's.
    static inline float ahOut(float2 p, float2 s, float rise) {
        float k = 2.0 * p.x / s.x;
        return max(abs(p.x) - 0.5 * s.x, max(-p.y, p.y - s.y + rise * k * k));
    }
    // What a window has before it: the sky of the day or the storm, a wooded ridge under it, meadow and street below.
    static inline float3 ahWorld(float3 r, texturecube<float> sky, texture2d<float> noise, float alt) {
        constexpr sampler s(filter::linear, address::repeat);
        float storm = alStorm(alt), up = r.y / max(length(r.xz), 0.05);
        float2 a = r.xz / max(length(r.xz), 1e-3);
        float n = noise.sample(s, a * 0.11 + 0.3).r, m = noise.sample(s, float2(a.x * 0.31 + a.y * 0.17, up * 0.5)).r;
        float3 open = mix(min(sky.sample(s, float3(r.x, max(r.y, 0.02), -r.z), level(1.0)).rgb, 3.0), alAir(r, 1.0), storm);
        float3 hill = mix(float3(0.030, 0.045, 0.026) * (0.5 + m * 1.1), alAir(r, 0.0), 0.16) * mix(1.0, 0.55, storm);
        float3 near = float3(0.090, 0.088, 0.072) * (0.6 + 0.8 * m) * mix(1.0, 0.6, storm);
        hill = mix(hill, alAir(r, 1.0) * 0.8, storm * 0.85);
        float3 c = mix(hill, open, alS(-0.035, 0.035, up - 0.10 - 0.62 * n * n * 1.6));
        return mix(near, c, alS(-0.06, 0.03, up));
    }
    #endif

    """

    /// The kinds are `AlpsHouses.Kind`'s.
    static let houseSurface = texLib + sunLib + houseLib + """

    #pragma arguments
    \(sunArgs)
    texture2d<float> noiseTex;
    texture2d_array<float> houseTex;
    texture2d_array<float> roofTex;
    texture2d_array<float> houseColour;
    texture2d<float> wallTex;
    texture2d<float> wallColour;
    texturecube<float> skyCube;
    #pragma body
    constexpr sampler rp(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));
    float3 wp = in.wpos;
    float3 wn = normalize(in.wnrm);
    float3 eye = scn_frame.inverseViewTransform[3].xyz;
    float dist = length(wp - eye);
    float near = 1.0 - alS(25.0, 140.0, dist);
    float2 uv = in.face, dX = dfdx(uv), dY = dfdy(uv), aw = max(abs(dX) + abs(dY), 1e-4);
    float px = max(aw.x, aw.y);
    int k1 = int(in.code.x + 0.5), k2 = int(in.code.y + 0.5), k3 = int(in.code.z + 0.5);
    int kind = k1 & 31, layer = (k1 >> 5) & 15, aux = k3 >> 8;
    float seed = float(k1 >> 9);
    float3 tint = float3(float(k2 & 255), float(k2 >> 8), float(k3 & 255)) / 255.0;
    tint *= tint;
    float ground = in.lie.x, under = in.lie.y;
    // Along the wall to the right, and up it.
    float3 T = normalize(abs(wn.y) < 0.97 ? float3(wn.z, 0.0, -wn.x) : float3(1.0, 0.0, 0.0)), Bt = cross(wn, T);
    float3 c = tint, n = wn, glow = float3(0.0);
    float rough = 0.9, metal = 0.0, relief = 1.0;
    float occ = mix(0.40, 1.0, alS(-0.1, 1.7, under)) * mix(0.72, 1.0, alS(0.0, 0.9, ground));
    float open = alS(0.3, 3.2, under);
    float hold = 0.35;

    if (kind == 0 || kind == 2) {
        float2 q = uv;
        float big = alFbm(uv * 0.33 + seed * 1.7);
        if (layer < 3) {
            // Plaster. Broad patches where it was mended or holds the damp; runs under the sills; mud thrown up from the ground.
            float3 f = ahFine(houseTex, roofTex, layer, q, dX, dY);
            float worn = kind == 2 ? (20.0 + fmod(seed * 73.0, 128.0) * 1.84) / 255.0 : float(aux) / 255.0;
            c *= mix(float3(1.0), ahHue(houseColour, layer, q, dX, dY), 0.30) * (1.0 + (f.z - 1.0) * (layer == 2 ? 0.55 : 0.8));
            n = normalize(wn + (T * f.x + Bt * f.y) * (layer == 1 ? 0.9 : 1.8) * near);
            // (Runs start where the wall is bare under the eaves, here and there, and thin out downwards.)
            float run = alFbm(float2(uv.x * 3.1 + seed + 0.25 * alNoise(uv * float2(1.0, 0.8)), uv.y * 0.22)) * 0.75 + 0.25 * big, mid = alFbm(uv * 1.3 + 7.0 + seed);
            if (kind == 0 && aux == 255 && layer == 2 && in.code.w > 0.5) {
                // The foot of the wall in rough render: painted a shade darker once, stained since, and nowhere quite level.
                float top = in.code.w * 0.01 - 12.0 - uv.y, wild = (mid - 0.5) * 0.34 + (alFbm(uv * 6.1 + seed) - 0.5) * 0.16;
                float3 grey = mix(tint * float3(0.70, 0.68, 0.65), float3(0.36, 0.335, 0.295), 0.15 + 0.55 * alHash(float2(seed, 47.0))) * (0.90 + 0.25 * big);
                c = mix(c, c / max(tint, 0.02) * grey, alS(0.02, 0.12, top - 0.10 + wild) * (0.86 + 0.14 * alS(0.2, 0.9, top)));
                worn = 0.7;
            }
            c *= 1.0 + (big - 0.5) * (0.22 + 0.32 * worn) + (mid - 0.5) * 0.11 + (alFbm(uv * 4.3 + seed) - 0.5) * 0.07 * near;
            c *= 1.0 - (0.02 + 0.24 * worn) * alS(0.55, 0.78, run) * open * (0.35 + 0.65 * alS(9.0, 1.0, under));
            c *= 1.0 - (0.05 + 0.10 * worn) * alS(0.9, 0.0, under);
            float mud = alS(0.75, 0.0, ground + (mid - 0.5) * 0.7);
            c = mix(c, float3(0.135, 0.118, 0.088) * (0.7 + 0.6 * mid), mud * (0.30 + 0.35 * worn));
            c = mix(c, float3(0.070, 0.085, 0.045), alS(0.55, 0.0, ground + (big - 0.5) * 0.8) * alS(0.52, 0.70, mid) * 0.45 * worn);
            if (kind == 2) {
                // Rain leaves a sill at its two ends.
                float w = floor(in.code.w + 0.5), half0 = max(floor(w / 4096.0) * 0.1, 0.2);
                float x = (uv.x - fmod(w, 4096.0) * 0.025) / half0, d = float(aux) * 0.1 - 2.0 - uv.y;
                float ends = exp(-ahSq((abs(x) - 0.93) / 0.10)) + 0.35 * alS(0.45, 0.72, alFbm(float2(uv.x * 9.0, uv.y * 0.3 + seed)));
                c *= 1.0 - (0.10 + 0.34 * worn) * saturate(ends) * alS(0.0, 0.10, d) * alS(1.4, 0.0, d) * alS(1.0, 0.95, abs(x));
            }
            // Hair cracks, near by and on old walls only.
            float hair = near * near * alS(0.55, 0.9, worn);
            if (hair > 0.01 && dist < 30.0) {
                float2 w = uv + (float2(alNoise(uv * 2.6), alNoise(uv * 2.6 + 40.0)) - 0.5) * 0.45 + (float2(alFbm(uv * 13.0), alFbm(uv * 13.0 + 40.0)) - 0.5) * 0.13;
                float e = abs(alNoise(w * 0.8 + seed * 3.0) - 0.5), gone = alS(0.58, 0.72, alNoise(uv * 0.55 + 80.0 + seed));
                c *= 1.0 - 0.30 * hair * gone * alS(0.0022 + px * 0.5, 0.0, e) * saturate(0.004 / max(px, 1e-4));
            }
            // Stones painted on the corners, long and short by turns.
            if (kind == 0 && aux != 255 && in.code.w > 0.5) {
                float x = abs(uv.x - (floor(in.code.w + 0.5) - 1.0) * 0.025), y = uv.y / 0.36, long0 = fract(floor(y) * 0.5) > 0.25 ? 0.44 : 0.27;
                float e = min(long0 - x, (0.5 - abs(fract(y) - 0.5)) * 0.36);
                float3 stone = mix(float3(0.50, 0.47, 0.41), float3(0.33, 0.31, 0.28), step(0.5, alHash(float2(seed, 31.0)))) * (0.92 + 0.12 * f.z) * (0.90 + 0.20 * alHash(float2(floor(y), seed)));
                c = mix(c, mix(stone * 0.55, stone, alS(0.010, 0.016 + px, e)), alS(-0.5 * px, 0.5 * px, e));
            }
            rough = 0.93;
        } else {
            // Boards: the sun and rain silver them, and under the eaves they stay as dark as they were painted.
            float row = floor(uv.y / 1.8);
            if (layer == 3) { q.x += alHash(float2(row, seed)) * 1.8; } else { q.y += alHash(float2(floor(uv.x / 2.0), seed)) * 2.0; }
            float3 f = ahFine(houseTex, roofTex, layer, q, dX, dY), h = ahHue(houseColour, layer, q, dX, dY);
            c *= h * mix(1.0, f.z, 1.15) * (0.80 + 0.40 * big);
            float lit = saturate(dot(normalize(wn.xz + 1e-4), normalize(AL_SUN.xz)) * 0.6 + 0.4);
            float silver = open * lit * float(aux) / 255.0 * alS(0.30, 0.65, big * 0.6 + 0.4 * alFbm(uv * float2(0.7, 2.2) + 3.0));
            c = mix(c, float3(0.225, 0.205, 0.180) * f.z * h, silver * 0.75);
            c *= mix(0.62, 1.0, alS(0.0, 1.6, under));
            c = mix(c, float3(0.10, 0.09, 0.07), alS(0.5, 0.0, ground) * 0.5);
            n = normalize(wn + (T * f.x + Bt * f.y) * 1.5 * near);
            rough = 0.80;
        }
    } else if (kind == 1 || kind == 15 || kind == 19) {
        // An opening in the wall, set back into it.
        int w = int(in.code.w + 0.5);
        float2 s = float2(float(w & 63), float((w >> 6) & 63)) * 0.05;
        int deep = (w >> 12) & 3, bars = (w >> 14) & 3, trim = aux & 3, leaves = ((aux >> 5) & 3) + 1, shade = (aux >> 3) & 3;
        const float set[4] = { 0.05, 0.11, 0.17, 0.25 };
        float D = set[deep], rise = (aux & 4) != 0 ? (s.y > 1.45 * s.x ? 0.46 : 0.13) * s.x : 0.0;
        float h1 = alHash(float2(seed, 3.0)), h2 = alHash(float2(seed, 11.0)), h3 = alHash(float2(seed, 23.0));
        float3 v = (wp - eye) / max(dist, 1e-3);
        float3 d = float3(dot(v, T), v.y, max(-dot(v, wn), 0.04)), l = float3(dot(AL_SUN, T), AL_SUN.y, dot(AL_SUN, wn));
        float2 k = d.xy / d.z;
        float rim = ahOut(uv, s, rise);
        float3 fn = ahFine(houseTex, roofTex, trim == 2 ? 5 : 2, trim == 2 && rim < 0.09 && abs(uv.x) < s.x * 0.5 ? uv.yx : uv, dX, dY);
        c = tint * (1.0 + (fn.z - 1.0) * 0.7) * (0.92 + 0.16 * alFbm(uv * 1.1 + seed));
        n = normalize(wn + (T * fn.x + Bt * fn.y) * near);
        float in0 = saturate(0.5 - rim / px);
        if (in0 > 0.0) {
            float3 ic = float3(0.0), inn = wn, ig = float3(0.0);
            float io = 1.0, isun = 1.0, ir = 0.6;
            float2 q = uv + k * D;
            float past = ahOut(q, s, rise);
            // The way out along the sunlight from a point `t` deep: is the wall in it?
            #define AH_LIT(P, t) (l.z > 0.02 ? alS(0.014 + px, -0.014 - px, ahOut((P) + l.xy / l.z * (t), s, rise)) : 0.0)
            float face = saturate(0.5 - past / px);
            if (face < 1.0) {
                // The reveal: its side, its sill or its head.
                float tx = abs((k.x > 0.0 ? 0.5 : -0.5) * s.x - uv.x) / max(abs(k.x), 1e-4), ty = abs((k.y > 0.0 ? s.y - rise * 0.5 : 0.0) - uv.y) / max(abs(k.y), 1e-4);
                bool side = tx < ty;
                float t = clamp(min(tx, ty), 0.0, D);
                float2 p = uv + k * t;
                float3 r = (trim == 0 && aux < 128) ? tint : mix(tint, float3(0.62, 0.60, 0.55), 0.35);
                ic = r * (0.92 + 0.10 * fn.z);
                inn = side ? -sign(k.x) * T : float3(0.0, -sign(k.y), 0.0);
                io = (side ? 0.72 : k.y > 0.0 ? 0.50 : 0.85) * mix(1.0, 0.70, t / D);
                isun = AH_LIT(p, t);
                ir = 0.9;
            }
            if (face > 0.0) {
                float3 paint = shade == 0 ? float3(0.60, 0.59, 0.56) : shade == 1 ? float3(0.085, 0.050, 0.030) : shade == 2 ? float3(0.060, 0.062, 0.066) : float3(0.185, 0.120, 0.066);
                float3 fc; float3 fnn = wn; float fo = 1.0, fr = 0.5; float3 fg = float3(0.0);
                float shut = AH_LIT(q, D);
                if (kind == 19) {
                    // A garage or barn door: boards, or panels one over another.
                    float3 b = ahFine(houseTex, roofTex, 5, q, dX, dY);
                    fc = tint * mix(1.0, b.z, bars == 0 ? 1.0 : 0.35);
                    float e = bars == 0 ? 1.0 : bars == 1 ? abs(fract(q.y / 0.54) - 0.5) * 0.54 : abs(fract(q.x / 0.145) - 0.5) * 0.145;
                    e = bars == 0 ? 1.0 : (bars == 1 ? 0.27 : 0.0725) - e;
                    fc *= 1.0 - 0.6 * alS(0.010 + px, 0.004, e) * saturate(0.03 / px);
                    fc *= mix(0.72, 1.0, alS(0.0, 0.5, q.y));
                    if (bars == 0) { fc *= 1.0 - 0.8 * alS(0.012 + px, 0.0, abs(q.x)); }
                    fo = 0.75;
                } else if (kind == 15) {
                    // A house door: rails and stiles round sunk panels, perhaps a pane.
                    float W = s.x / float(leaves), x = fract((q.x / s.x + 0.5) * float(leaves)) * W;
                    float2 m = float2(min(x, W - x), 0.0);
                    float3 b = ahFine(houseTex, roofTex, 5, q, dX, dY);
                    fc = tint * mix(1.0, b.z, 0.6);
                    float top = s.y - rise * 0.6;
                    float y1 = 0.42 * top, inX = m.x - 0.13;
                    float lowP = min(inX, min(q.y - 0.20, y1 - 0.07 - q.y)), hiP = min(inX, min(q.y - y1 - 0.07, top - 0.16 - q.y));
                    float e = max(lowP, hiP);
                    fc *= mix(0.62, 1.0, alS(0.0, 0.018 + px, abs(e - 0.012)) );
                    fc *= 1.0 - 0.75 * alS(0.007 + px, 0.0, m.x) * step(1.5, float(leaves));
                    if (hiP > 0.03 && bars > 0) {
                        float3 R = reflect(v, wn);
                        float F = 0.05 + 0.95 * pow(1.0 - saturate(-dot(v, wn)), 5.0);
                        float pane = alS(0.03, 0.035 + px, hiP);
                        fc = mix(fc, float3(0.035, 0.034, 0.032), pane);
                        fg = ahWorld(R, skyCube, noiseTex, eye.y) * F * pane;
                    }
                    fr = 0.45;
                    // Its handle.
                    float2 hd = q - float2(leaves > 1 ? 0.10 : 0.5 * s.x - 0.10, 1.03);
                    if (max(abs(hd.x) - 0.02, abs(hd.y) - 0.10) < 0.0) { fc = float3(0.30, 0.27, 0.22); fr = 0.35; }
                } else {
                    // The frame: jambs, the leaves' own stiles, and glazing bars a finger wide; the glass three centimetres behind.
                    float n0 = float(leaves), W = s.x / n0;
                    float cross0 = bars == 1 ? 0.56 : bars == 2 ? 0.36 : bars == 3 ? 0.72 : -1.0, cross1 = bars == 2 ? 0.68 : -1.0, thick = bars == 3 ? 0.040 : 0.014;
                    #define AH_BARS(P, out0) { \\
                        float x_ = abs(fract(((P).x / s.x + 0.5) * n0 + 0.5) - 0.5) * W; \\
                        float e_ = -ahOut(P, s, rise); \\
                        out0 = min(e_ - 0.085, (n0 > 1.5 && abs((P).x) < s.x * 0.5 - W * 0.5) ? x_ - 0.062 : 1.0); \\
                        if (cross0 > 0.0) { out0 = min(out0, abs((P).y - s.y * cross0) - thick); } \\
                        if (cross1 > 0.0) { out0 = min(out0, abs((P).y - s.y * cross1) - thick); } }
                    float a0, a1;
                    AH_BARS(q, a0)
                    float2 gl = q + k * 0.032;
                    AH_BARS(gl, a1)
                    float wood = saturate(0.5 - a0 / px), edge = saturate(0.5 - a1 / px) * (1.0 - wood);
                    // Where the frame's own grooves run: between jamb and leaf.
                    float e = -ahOut(q, s, rise);
                    fc = paint * (0.90 + 0.12 * fn.z) * (1.0 - 0.55 * exp(-ahSq((e - 0.040) / (0.004 + px * 0.7))) * saturate(0.012 / px));
                    fo = mix(0.70, 1.0, alS(0.0, 0.08, e));
                    fr = 0.42;
                    if (wood < 1.0) {
                        // Behind it: curtains, a blind, or just the room.
                        float2 rm = gl + k * 0.07;
                        float x = abs(rm.x) / (0.5 * s.x), y = rm.y / s.y;
                        float fold = 0.72 + 0.28 * sin(rm.x * (70.0 + 30.0 * h2) + 3.0 * sin(rm.x * 11.0 + seed) + rm.y * 1.5);
                        fold = mix(fold, 0.72, saturate(px * 40.0));
                        float drape = 0.0; float3 cloth = mix(float3(0.62, 0.60, 0.55), float3(0.55, 0.47, 0.36), step(0.75, h2));
                        if (h1 < 0.40) {
                            float edgeX = 0.50 + 0.26 * h3 + 0.10 * alS(0.2, 1.0, y) + 0.02 * sin(rm.y * 9.0 + seed);
                            drape = alS(edgeX - 0.02, edgeX + 0.02 + px, x) * 0.94;
                            drape = max(drape, 0.9 * alS(0.86, 0.88 + px, y));
                        } else if (h1 < 0.62) {
                            drape = 0.80 * alS(0.52 + 0.1 * h3 + 0.012 * sin(rm.x * 60.0) + px, 0.50 + 0.1 * h3, y);
                            drape = max(drape, 0.85 * alS(0.88, 0.90, y + 0.012 * sin(rm.x * 45.0)));
                        } else if (h1 < 0.76) {
                            drape = alS(1.0 - 0.85 * h3, 1.0 - 0.85 * h3 + 0.004 + px, y);
                            cloth = mix(float3(0.50, 0.47, 0.40), float3(0.36, 0.34, 0.30), h2); fold = 0.9 - 0.12 * alS(0.42, 0.5, abs(fract(rm.y / 0.045) - 0.5)) * saturate(0.02 / px);
                        } else if (h1 < 0.90) {
                            drape = 0.62;
                        }
                        // A room of four metres: its back wall, floor, ceiling and sides, by the light of the window.
                        float2 a = gl + float2(0.8 * (h2 - 0.5), 0.0);
                        float2 kk = k + float2(1e-4, 1e-4);
                        float3 tt = float3(((kk.x > 0.0 ? 1.9 : -1.9) - a.x) / kk.x, ((kk.y > 0.0 ? 1.5 + s.y * 0.5 : -1.0) - a.y) / kk.y, 4.0);
                        float t = min(tt.x, min(tt.y, tt.z));
                        float3 at = float3(a + kk * t, t);
                        float3 room = mix(float3(0.085, 0.074, 0.058), float3(0.052, 0.056, 0.060), h3);
                        room *= t == tt.z ? 0.55 : t == tt.y ? (kk.y > 0.0 ? 1.0 : 0.8) : 0.8;
                        room *= 1.25 * exp(-t * 0.42);
                        // Something stands in it.
                        float2 box = abs(at.xy - float2(1.3 * (h1 * 3.0 - fract(h1 * 3.0) - 1.0), 0.1)) - float2(0.55, 0.85 * h2 + 0.25);
                        if (t == tt.z && max(box.x, box.y) < 0.0) { room *= 0.45; }
                        float3 gc = mix(room, cloth * fold * 0.42, drape);
                        // Each pane hangs a little differently, and so mirrors a different place.
                        float2 pane = floor(float2((gl.x / s.x + 0.5) * n0, gl.y / s.y * 2.0)) + seed;
                        float2 tilt = (float2(alHash(pane), alHash(pane + 5.0)) - 0.5) * 0.030 + (float2(alNoise(gl * 2.3 + seed), alNoise(gl * 2.3 + 50.0 + seed)) - 0.5) * 0.016;
                        float3 gn = normalize(wn + T * tilt.x + Bt * tilt.y), R = reflect(v, gn);
                        float F1 = 0.043 + 0.957 * pow(1.0 - saturate(-dot(v, gn)), 5.0), F = 2.0 * F1 / (1.0 + F1);
                        float3 mir = ahWorld(R, skyCube, noiseTex, eye.y);
                        float3 side = paint * 0.55;
                        float sash = 1.0 - 0.35 * alS(0.03, 0.0, a1);
                        float3 all = mix(gc * (1.0 - F) * sash, side, edge);
                        fc = mix(all, fc, wood);
                        fg = mir * F * (1.0 - wood) * (1.0 - edge);
                        fo = mix(0.9, fo, wood); fr = mix(0.6, fr, wood);
                        shut = mix(shut * 0.8, shut, wood);
                    }
                }
                ic = mix(ic, fc, face); ig = fg * face; io = mix(io, fo * (0.86 - 0.8 * D), face); isun = mix(isun, shut, face); ir = mix(ir, fr, face);
                if (face > 0.5) { inn = fnn; }
            }
            c = mix(c, ic, in0); glow = ig * in0; occ *= mix(1.0, io, in0); relief = mix(1.0, isun, in0); rough = mix(rough, ir, in0);
            if (in0 > 0.5) { n = inn; }
            hold = 0.0;
        } else if (trim == 1 || trim == 3) {
            // A painted or cut-stone surround ends in a crisp line.
            c *= 1.0 - 0.10 * alS(0.03, 0.0, rim);
        }
    } else if (kind == 3) {
        float2 q = uv;
        float big = alFbm(uv * 0.21 + seed), run = alFbm(float2(uv.x * 1.1 + seed, uv.y * 0.10));
        float3 f = ahFine(houseTex, roofTex, layer, q, dX, dY), h = ahHue(houseColour, layer, q, dX, dY);
        c *= h * mix(1.0, f.z, 1.1) * (0.80 + 0.40 * big) * (1.0 - 0.22 * alS(0.45, 0.75, run));
        // Moss and lichen, thickest where the snow lies longest.
        float cold = saturate(0.5 - 0.6 * dot(normalize(wn.xz + 1e-4), normalize(AL_SUN.xz)));
        float moss = alS(0.52, 0.80, alFbm(uv * 0.9 + 13.0 + seed) * 0.6 + big * 0.4 + 0.12 * cold);
        c = mix(c, float3(0.085, 0.088, 0.042) * f.z, moss * (0.22 + 0.42 * cold) * float(aux) / 255.0);
        c = mix(c, float3(0.30, 0.30, 0.26), alS(0.66, 0.80, alFbm(uv * 3.7 + 3.0)) * 0.28 * float(aux) / 255.0);
        n = normalize(wn + (T * f.x + Bt * f.y) * 1.8 * (1.0 - alS(60.0, 400.0, dist)));
        rough = 0.84; hold = 0.55; occ = 1.0;
    } else if (kind == 4) {
        float3 f = ahFine(houseTex, roofTex, layer, uv, dX, dY);
        c *= ahHue(houseColour, layer, uv, dX, dY) * mix(1.0, f.z, 1.2);
        occ = 0.60;
    } else if (kind == 5) {
        // Beams, boards and rails: the grain runs along them.
        float2 g = uv.yx + float2(alHash(float2(seed, 2.0)), alHash(float2(seed, 9.0))) * 3.0;
        float3 f = ahFine(houseTex, roofTex, 5, g, dX.yx, dY.yx);
        c *= mix(1.0, f.z, 0.85) * (0.80 + 0.40 * alHash(float2(seed, 5.0))) * (0.85 + 0.30 * alFbm(uv * float2(0.8, 5.0) + seed));
        rough = 0.72;
    } else if (kind == 6) {
        // A shutter's leaf: a frame round louvres, or boards on two ledges.
        int w = int(in.code.w + 0.5);
        float2 s = float2(float(w & 127), float(w >> 7)) * 0.02;
        float3 f = ahFine(houseTex, roofTex, 5, uv + float2(seed * 0.37, seed * 0.61), dX, dY);
        float2 e2 = min(uv, s - uv);
        float e = min(e2.x, e2.y);
        c *= mix(1.0, f.z, 0.55);
        n = normalize(wn + (T * f.x + Bt * f.y) * 0.8 * near);
        float fade = saturate(0.020 / max(aw.y, 1e-4));
        if ((aux & 1) != 0) {
            float mid = abs(uv.y - s.y * 0.48) - 0.035;
            float inside = min(e - 0.062, mid);
            float a = saturate(0.5 + inside / px);
            float u = fract(uv.y / 0.046);
            float3 slat = c * mix(0.62, mix(0.20, 1.05, alS(0.02, 0.45, u)) * (1.0 - 0.45 * alS(0.86, 1.0, u)), fade);
            c = mix(c, slat, a);
            occ *= 1.0 - 0.45 * a * alS(0.03, 0.0, inside);
            n = normalize(mix(n, normalize(wn + float3(0.0, 0.75, 0.0)), a * 0.7 * near * step(0.2, u)));
        } else {
            float b = abs(fract(uv.x / 0.115) - 0.5) * 0.115;
            c *= 1.0 - 0.62 * alS(0.0535 - aw.x, 0.0565, b) * saturate(0.03 / max(aw.x, 1e-4));
            c *= 0.90 + 0.22 * alHash(float2(floor(uv.x / 0.115), seed));
            float led = min(abs(uv.y - s.y * 0.17), abs(uv.y - s.y * 0.83)) - 0.045;
            float a = saturate(0.5 - led / px) * saturate(0.5 + (e2.x - 0.02) / px);
            c = mix(c * (1.0 - 0.45 * alS(0.030, 0.0, led) * step(0.0, led)), tint * mix(1.0, f.z, 0.5) * 1.06, a);
        }
        c *= 1.0 - 0.35 * alS(0.010 + px, 0.0, e);
        c = mix(c, c * 1.25 + 0.02, open * 0.35 * alFbm(uv * 2.0 + seed));
        rough = 0.62;
    } else if (kind == 7) {
        c *= 0.78 + 0.40 * alFbm(wp.xy * 1.7 + wp.z);
        if (aux == 0 && abs(wn.y) > 0.3) {
            // Sheet roofs: standing seams half a metre apart.
            float b = abs(fract(uv.x / 0.52) - 0.5) * 0.52;
            c *= 1.0 - 0.35 * alS(0.235 - aw.x, 0.255, b) * saturate(0.10 / max(aw.x, 1e-4));
        }
        rough = 0.50; metal = 0.55; hold = 0.6;
    } else if (kind == 8) {
        // Rubble masonry, the road walls' own scan.
        float2 q = float2(uv.x, -uv.y) / float2(6.4, 3.2);
        float4 r = wallTex.sample(rp, q);
        c *= wallColour.sample(rp, q).rgb * 4.0 * (0.80 + 0.40 * alFbm(uv * 0.45));
        c = mix(c, float3(0.060, 0.075, 0.030), alS(0.55, 0.85, alFbm(uv * 0.8 + 17.0) + 0.2 * alS(0.8, 0.0, ground)) * 0.35);
        n = normalize(wn + (T * (r.r - 0.5) + Bt * (r.g - 0.5)) * 2.2 * near);
        occ *= mix(1.0, saturate(0.40 + 1.15 * r.b), near);
        if (dist < 50.0 && dot(AL_SUN, wn) > 0.0) {
            float2 go = float2(dot(AL_SUN, T), -dot(AL_SUN, Bt)) / float2(6.4, 3.2) * (0.030 / max(dot(AL_SUN, wn), 0.05));
            float a = wallTex.sample(rp, q + go * 0.35).a - r.a - 0.35, b = wallTex.sample(rp, q + go * 0.8).a - r.a - 0.8;
            relief = 1.0 - saturate(max(a, b) * 6.0 + 0.9) * 0.85 * (1.0 - alS(14.0, 50.0, dist));
        }
    } else if (kind == 9) {
        float2 q = abs(wn.y) > 0.7 ? wp.xz : float2(dot(wp.xz, T.xz), wp.y);
        c *= 0.76 + 0.48 * alFbm(q * 1.9) * (0.85 + 0.30 * alFbm(q * 9.0));
        c *= 1.0 - 0.22 * alS(0.5, 0.75, alFbm(float2(q.x * 4.0, q.y * 0.4)));
        rough = 0.88; hold = 0.6;
    } else if (kind == 10) {
        // Geraniums: leaves, heads of flowers, and what they look like from afar.
        const float3 bloom[4] = { float3(0.52, 0.020, 0.022), float3(0.50, 0.030, 0.085), float3(0.58, 0.16, 0.26), float3(0.55, 0.035, 0.030) };
        float3 f = bloom[aux & 3];
        if (layer == 1) {
            float2 q = uv / 0.085;
            float m = alHash(floor(q) + seed), r = length(fract(q) - 0.5);
            c = mix(float3(0.042, 0.080, 0.022) * (0.5 + m), f * (0.7 + 0.5 * m), alS(0.50, 0.38, r) * step(0.60, m) * alS(0.03, 0.12, uv.y));
            c = mix(c, mix(float3(0.035, 0.065, 0.020), f, 0.30), saturate(px * 9.0 - 0.3));
            occ *= 0.8;
        } else {
            float r = length(uv), m = alHash(float2(seed, 7.0)), spot = alHash(floor(uv * 3.5) + seed);
            c = layer == 0 ? mix(float3(0.050, 0.100, 0.024), float3(0.085, 0.130, 0.035), m) * (0.70 + 0.35 * r) * (1.0 - 0.35 * exp(-ahSq((r - 0.55) / 0.12)))
                           : f * (0.55 + 0.55 * m) * (0.70 + 0.55 * spot);
        }
        rough = 0.75; hold = 0.7;
    } else if (kind == 11) {
        // Solar panels, roof lights, lamps.
        float3 v = (wp - eye) / max(dist, 1e-3), R = reflect(v, wn);
        float F = 0.045 + 0.955 * pow(1.0 - saturate(-dot(v, wn)), 5.0);
        if (aux == 0) {
            float2 a = abs(fract(uv / float2(1.02, 1.68)) - 0.5) * float2(1.02, 1.68), b = abs(fract(uv / 0.168) - 0.5) * 0.168;
            c = mix(c, float3(0.045, 0.05, 0.065), alS(0.078, 0.084, max(b.x, b.y)) * saturate(0.03 / px));
            c = mix(c, float3(0.42, 0.42, 0.43), max(alS(0.485, 0.495, a.x), alS(0.815, 0.825, a.y)));
        }
        glow = ahWorld(R, skyCube, noiseTex, eye.y) * F * (aux == 2 ? 0.4 : 1.0);
        rough = 0.5; hold = 0.6;
    } else if (kind == 12) {
        c = float3(0.80, 0.84, 0.89) * (0.90 + 0.16 * alFbm(wp.xz * 0.9 + wp.y));
        n = normalize(wn + float3(alFbm(wp.xz * 1.3) - 0.5, 0.0, alFbm(wp.xz * 1.3 + 9.0) - 0.5) * 0.5);
        rough = 0.75; hold = 0.0; occ = 1.0;
    } else if (kind == 13) {
        c *= (0.75 + 0.5 * alFbm(uv * 0.4)) * (0.8 + 0.4 * alFbm(uv * 7.0));
        occ = 1.0; hold = 0.8;
    } else if (kind == 14) {
        // A railing from too far off to have its gaps cut: they are dark in it.
        float H = 0.98, w = aux == 0 ? 0.125 : aux == 1 ? 0.105 : aux == 2 ? 0.135 : 1.0;
        float a = abs(fract(uv.x / w) - 0.5) * 2.0;
        float solid = aux == 0 ? mix(0.82, 0.55, alS(0.25, 0.0, abs(uv.y / H - 0.5))) : aux == 1 ? 0.36 : aux == 2 ? 0.40 : 0.70;
        float gap = aux == 3 ? step(0.72, fract((uv.y - 0.12) / 0.2)) : step(solid, a);
        gap = mix(gap, 1.0 - solid, saturate(max(aw.x / w, aux == 3 ? aw.y / 0.2 : 0.0) * 1.4 - 0.2));
        gap *= step(uv.y, H - 0.06) * step(0.10, uv.y);
        c *= mix(0.95, 0.20, gap);
        rough = 0.8;
    } else if (kind == 16) {
        // Split logs, end on.
        float2 q = uv / 0.115;
        q.x += 0.5 * fract(floor(q.y) * 0.5) * 2.0;
        float2 i = floor(q), g = fract(q) - 0.5;
        float m = alHash(i + seed), r = length(g + (float2(m, fract(m * 7.0)) - 0.5) * 0.25) / (0.34 + 0.16 * fract(m * 13.0));
        float3 cut = tint * (0.65 + 0.8 * fract(m * 31.0)) * (0.86 + 0.14 * sin(r * 17.0));
        c = mix(cut, float3(0.05, 0.038, 0.028), alS(0.86, 1.0, r));
        occ *= mix(1.0, 0.45, alS(0.9, 1.25, r));
        c = mix(c, tint * 0.42, saturate(px * 12.0 - 0.4));
    } else if (kind == 17) {
        // The church clock: hours round a pale dial, twenty past ten.
        float r = length(uv), an = atan2(uv.x, uv.y), e = fwidth(r);
        float hour = abs(fract(an / 0.5235988 + 0.5) - 0.5) * 0.5235988 * r;
        c = mix(tint, float3(0.62, 0.60, 0.54), alS(1.0 + e, 1.0 - e, r));
        float ink = alS(0.030, 0.020, hour) * step(0.72, r) * step(r, 0.92) + alS(0.025 + e, 0.02, abs(r - 0.97));
        float2 a1 = float2(sin(2.094), cos(2.094)), a2 = float2(sin(-0.873), cos(-0.873));
        ink += (abs(dot(uv, float2(a1.y, -a1.x))) < 0.022 && dot(uv, a1) > 0.0 && r < 0.80) ? 1.0 : 0.0;
        ink += (abs(dot(uv, float2(a2.y, -a2.x))) < 0.034 && dot(uv, a2) > 0.0 && r < 0.55) ? 1.0 : 0.0;
        c = mix(c, float3(0.035, 0.030, 0.026), saturate(ink) * step(r, 1.0));
        rough = 0.6;
    } else if (kind == 18) {
        c *= (0.80 + 0.35 * alFbm(uv * 0.8)) * (aux == 1 ? 0.9 : 1.0);
        rough = 0.85;
    }

    else if (kind == 20) { rough = 0.55; }

    // Snow that lies on what faces up, thin on walls and boards near the pass (`builtSurface` has the same).
    if (wp.y > 1750.0 && kind != 12) {
        float up = wn.y, cover = 0.0;
        if (hold > 0.0) { cover = alSnow(wp.y, up, alFbm(wp.xz * 0.05), hold) * step(0.35, up); }
        float gale = saturate(-wn.x * 0.7 - wn.z * 0.7);
        if (kind == 0 || kind == 2 || kind == 8 || kind == 6) {
            // Blown against the windward walls it catches on the plaster's roughness, most of all at their foot.
            float grain = alFbm(uv * float2(3.1, 2.3) + seed) * 0.6 + alFbm(uv * 11.0) * 0.4;
            cover = max(cover, alS(2350.0, 2750.0, wp.y) * alS(0.62, 0.86, grain + 0.10 * gale + 0.30 * alS(0.9, 0.0, ground)) * alS(1.6, 0.1, ground) * (0.15 + 0.55 * gale));
        }
        c = mix(c, float3(0.80, 0.84, 0.89), cover);
        rough = mix(rough, 0.75, cover); metal *= 1.0 - cover;
    }
    _surface.diffuse = float4(max(c, 0.0), 1.0);
    _surface.emission = float4(glow, 1.0);
    _surface.roughness = rough;
    _surface.metalness = metal;
    _surface.ambientOcclusion = occ * alSoft(n, wp.y);
    _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
    \(sunSurface())
    _surface.shininess *= relief;
    // In the shade a wall has the light of grass and road before it as well as the sky's blue.
    _surface.diffuse.rgb *= mix(float3(1.0), float3(1.13, 1.03, 0.85), (1.0 - _surface.shininess) * (1.0 - abs(wn.y)) * (1.0 - alStorm(wp.y)));
    """

    /// What hangs on the houses, twice over: where the single faces of afar leave a point of the picture, the joinery has it.
    static let houseTrim = houseSurface.replacingOccurrences(of: "#pragma arguments", with: "#pragma arguments\nfloat reachNear;\nfloat reachFar;")
        .replacingOccurrences(of: "#pragma body", with: """
        #pragma body
        float dots = fract(52.9829189 * fract(dot(floor(in.fragmentPosition.xy), float2(0.06711056, 0.00583715))));
        float away = length(in.wpos - scn_frame.inverseViewTransform[3].xyz);
        if (dots >= 1.0 - alS(reachFar * 0.86, reachFar, away) || (reachNear > 0.0 && dots < 1.0 - alS(reachNear * 0.86, reachNear, away))) { discard_fragment(); }
        // Leaves and heads of flowers are cut from squares; from afar a trough's flowers have a ragged top.
        int leafy = int(in.code.x + 0.5) & 511;
        if (leafy == 10 || leafy == 74) {
            float at = atan2(in.face.y, in.face.x), own = floor(in.code.x / 512.0);
            if (length(in.face) > (leafy == 10 ? 0.86 + 0.10 * cos(at * 7.0 + own) : 0.80 + 0.14 * cos(at * 9.0 + own))) { discard_fragment(); }
        } else if ((leafy & 31) == 20) {
            constexpr sampler ls(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
            float n = floor(in.code.z / 256.0);
            float2 at = float2((fract(n * 0.5) * 2.0 + saturate(in.face.x)) * 0.5, (floor(n * 0.5) + 1.0 - saturate(in.face.y)) / 16.0);
            if (houseTex.sample(ls, at, 6).r < 0.45) { discard_fragment(); }
        } else if (leafy == 42 && in.face.y > 0.30 + 0.07 * sin(in.face.x * 19.0 + in.code.x) + 0.05 * sin(in.face.x * 47.0)) { discard_fragment(); }
        """)
}
