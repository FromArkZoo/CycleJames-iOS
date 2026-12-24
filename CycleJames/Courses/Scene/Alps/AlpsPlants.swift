import SceneKit
import simd

/// The baked plants (`cj_alps_trees.bin`, scripts/courses/textures/plants/cards.py `write`): tree meshes of unit height, near and
/// middle detail, and where everything lies in the plants' pictures.
struct AlpsTrees: Sendable {
    struct Shape: Sendable {
        /// 10 floats a vertex: position, normal, atlas place, occlusion, sway.
        let v: [Float]
        let i: [UInt16]
        var count: Int { v.count / 10 }
    }

    struct Kind: Sendable {
        /// 0-4 as `AlpsForestMap.Tree.species`; 103 a leafy bush.
        let species: Int
        /// The heights of the trees it stands for, metres.
        let heights: Range<Float>
        /// Half the width of its pictures, in heights.
        let half: Float
        /// Its first view in cj_alps_far: left, top, one view's width, bottom. The others follow to the right (`views` of them).
        let view: SIMD4<Float>
        /// The crown's outline: how much of a view's half width it takes at the foot and at the top, and how high up it takes all.
        let crown: SIMD3<Float>
        let near, mid: Shape
        /// Scrub lies on the ground all round, its stems buried: how deep, in heights.
        var sunk: Float { species == 4 || species == 103 ? 0.17 : 0 }
        /// How wide a tree is for its kind; scrub grows into cushions of any size.
        func spread(_ t: AlpsForestMap.Tree) -> Float { (0.88 + (sunk > 0 ? 0.75 : 0.24) * Float((t.seed * 7) % 32) / 32) }
    }

    /// A strip of meadow in cj_alps_plants: left, top, right, bottom; its size in metres; and its mean colour (linear).
    struct Tuft: Sendable {
        let place: SIMD4<Float>, size: SIMD2<Float>, colour: SIMD3<Float>
    }

    /// Sides a tree is seen from in its pictures (`AlpsShaders.plantLib` has the same).
    static let views = 6
    let kinds: [Kind]
    let tufts: [Tuft]
    private let of: [Int: [Int]]

    init?(textures: WorldTextures) {
        guard let url = Bundle.main.url(forResource: "cj_alps_trees", withExtension: "bin")
                ?? Bundle.main.url(forResource: "cj_alps_trees", withExtension: "bin", subdirectory: "CourseTextures"),
              var r = try? AlpsReader(url, magic: "CJTR") else { return nil }
        let n = Int(r.read(UInt32.self)), strips = Int(r.read(UInt32.self)), head = n * 60 + strips * 36
        let raw = AlpsReader.inflate(r.data.subdata(in: r.at..<r.data.count))
        guard raw.count > head else { return nil }
        var out: [Kind] = [], grown: [Tuft] = [], at = head
        raw.withUnsafeBytes { p in
            func f(_ o: Int) -> Float { p.loadUnaligned(fromByteOffset: o, as: Float.self) }
            func shape(_ o: Int) -> Shape {
                let nv = Int(p.loadUnaligned(fromByteOffset: o, as: UInt32.self)), nt = Int(p.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self))
                var v = [Float](); v.reserveCapacity(nv * 10)
                for k in 0..<nv {
                    let q = at + k * 18
                    for j in 0..<3 { v.append(Float(p.loadUnaligned(fromByteOffset: q + j * 2, as: Int16.self)) / 16_000) }
                    for j in 0..<3 { v.append(Float(p.loadUnaligned(fromByteOffset: q + 6 + j, as: Int8.self)) / 127) }
                    for j in 0..<2 { v.append(Float(p.loadUnaligned(fromByteOffset: q + 10 + j * 2, as: UInt16.self)) / 65_535) }
                    v.append(Float(p[q + 9]) / 255); v.append(Float(p[q + 14]) / 255)
                }
                at += nv * 18
                let i = (0..<nt * 3).map { p.loadUnaligned(fromByteOffset: at + $0 * 2, as: UInt16.self) }
                at += nt * 6
                return Shape(v: v, i: i)
            }
            for k in 0..<n {
                let o = k * 60, near = shape(o + 44), mid = shape(o + 52)
                out.append(Kind(species: Int(p.loadUnaligned(fromByteOffset: o, as: UInt32.self)), heights: f(o + 4)..<f(o + 8), half: f(o + 12),
                                view: SIMD4(f(o + 16), f(o + 20), f(o + 24), f(o + 28)), crown: SIMD3(f(o + 32), f(o + 36), f(o + 40)), near: near, mid: mid))
            }
            for k in 0..<strips {
                let o = n * 60 + k * 36
                grown.append(Tuft(place: SIMD4(f(o), f(o + 4), f(o + 8), f(o + 12)), size: SIMD2(f(o + 16), f(o + 20)), colour: SIMD3(f(o + 24), f(o + 28), f(o + 32))))
            }
        }
        guard grown.count == Strip.allCases.count else { return nil }
        kinds = out; tufts = grown
        of = Dictionary(grouping: out.indices, by: { out[$0].species })
    }

    /// The strips of meadow, in the file's order (grow.py `TUFTS`).
    enum Strip: Int, CaseIterable { case grass, grass2, flowers, flowers2, sedge, herbs, fern, heath }

    func kind(_ t: AlpsForestMap.Tree) -> Kind? {
        guard let list = of[t.species == 3 && t.height < 2.5 ? 103 : t.species] else { return nil }
        var n = 0
        for k in list where kinds[k].heights.contains(t.height) { n += 1 }
        guard n > 0 else { return nil }
        var pick = t.seed % n
        for k in list where kinds[k].heights.contains(t.height) { if pick == 0 { return kinds[k] }; pick -= 1 }
        return nil
    }

    /// How a tree is turned, radians: its mesh, and which of its pictures faces the eye.
    static func turn(_ t: AlpsForestMap.Tree) -> Float { (Float(t.seed) * 0.619 + t.x).truncatingRemainder(dividingBy: 2 * .pi) }
}

/// Meshes trees, grass and boulders for the streamer.
final class AlpsPlanter: @unchecked Sendable {
    let trees: AlpsTrees
    let map: AlpsForestMap
    let road: AlpsRoad
    let reach: AlpsReach
    static let cell: Float = 40
    private let lock = NSLock()
    private var cache: [AlpsTile: [AlpsForestMap.Tree]] = [:]
    private var order: [AlpsTile] = []

    init(trees: AlpsTrees, map: AlpsForestMap, road: AlpsRoad, reach: AlpsReach) {
        self.trees = trees; self.map = map; self.road = road; self.reach = reach
    }

    func stand(_ t: AlpsTile) -> [AlpsForestMap.Tree] {
        lock.lock()
        if let c = cache[t] { lock.unlock(); return c }
        lock.unlock()
        var list = map.trees(t)
        // (The woods were planted with only the ridden road in mind.)
        if road.unriddenTiles.contains(t) { list.removeAll { (road.rim(t.x0 + $0.x, t.z0 + $0.z)?.gap ?? 2) < 1 } }
        lock.lock()
        if cache[t] == nil { cache[t] = list; order.append(t) }
        while order.count > 30 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return list
    }

    /// One 40 m cell's trees (`cx`, `cz` 0-7 in the tile) as whole meshes; positions from the tile's corner, y from `base`.
    func cell(_ t: AlpsTile, _ cx: Int, _ cz: Int, near: Bool, base: Float) -> AlpsMesh {
        var m = AlpsMesh(channels: 4)
        for tree in stand(t) where Int(tree.x / Self.cell) == cx && Int(tree.z / Self.cell) == cz {
            guard let k = trees.kind(tree) else { continue }
            let shape = near ? k.near : k.mid
            let a = AlpsTrees.turn(tree), c = cos(a), s = sin(a)
            let h = tree.height, w = h * k.spread(tree)
            let y0 = tree.y - base - 0.12 - k.sunk * h, tone = 0.80 + 0.40 * Float((tree.seed * 13) % 32) / 32
            let first = UInt32(m.count)
            m.reserve(shape.count, shape.i.count / 3)
            shape.v.withUnsafeBufferPointer { v in
                var o = 0
                while o < v.count {
                    let x = v[o] * w, z = v[o + 2] * w, nx = v[o + 3], nz = v[o + 5]
                    m.put(SIMD3(tree.x + x * c + z * s, y0 + v[o + 1] * h, tree.z - x * s + z * c), SIMD3(nx * c + nz * s, v[o + 4], -nx * s + nz * c),
                          SIMD2(v[o + 6], v[o + 7]), SIMD2(v[o + 8], v[o + 9] * min(h * 0.12, 1)), SIMD2(tree.x, tree.z), SIMD2(tone, 1))
                    o += 10
                }
            }
            for q in Swift.stride(from: 0, to: shape.i.count, by: 3) {
                m.tri(first + UInt32(shape.i[q]), first + UInt32(shape.i[q + 1]), first + UInt32(shape.i[q + 2]))
            }
        }
        return m
    }

    /// The whole tile's trees as a picture each, for the distance: its corners to the side of the foot along x, for the shader to
    /// turn to the eye (`AlpsShaders.plantGeometry`) and to the sun (`AlpsSunMap`), and to choose the view that is seen from there:
    /// channel 1 holds a view's width, channel 3 how the tree is turned.
    func pictures(_ t: AlpsTile, base: Float) -> AlpsMesh {
        var m = AlpsMesh(channels: 4)
        let list = stand(t)
        m.reserve(list.count * 6, list.count * 4)
        for tree in list {
            // Low scrub reads as ground from afar.
            guard tree.height > 1.6 || tree.seed % 3 == 0, let k = trees.kind(tree) else { continue }
            let h = tree.height * 1.03, w = tree.height * k.half * k.spread(tree)
            let y0 = tree.y - base - tree.height * (0.01 + k.sunk) - 0.1, tone = 0.80 + 0.40 * Float((tree.seed * 13) % 32) / 32
            let foot = SIMD3<Float>(tree.x, y0, tree.z), id = SIMD2<Float>(tree.x, tree.z), look = SIMD2<Float>(tone, AlpsTrees.turn(tree)), e = k.view
            func put(_ side: Float, _ up: Float) -> UInt32 {
                m.put(foot + SIMD3(side * w, up * h, 0), SIMD3(side, up, w), SIMD2(e.x + e.z * (0.5 + 0.5 * side), e.w + (e.y - e.w) * up), SIMD2(e.z, 0), id, look)
            }
            let left = put(-1, k.crown.z), right = put(1, k.crown.z)
            m.quad(put(-k.crown.x, 0), put(k.crown.x, 0), right, left)
            m.quad(left, right, put(k.crown.y, 1), put(-k.crown.y, 1))
        }
        return m
    }

    // MARK: The roadside

    /// Tufts, flowers and boulders beside one stretch of road; positions from `origin`.
    func roadside(_ s0: Int, _ s1: Int, origin: SIMD3<Float>) -> (plants: AlpsMesh, rocks: AlpsMesh) {
        var m = AlpsMesh(channels: 4), rocks = AlpsMesh.built()
        var r = WorldRandom(seed: UInt64(bitPattern: Int64(s0 + 7)) &* 2_654_435_761)
        let length = Float(s1 - s0), deep: Float = 16
        let alt = road.station(Float(s0)).p.y
        let grown = 1 - smoothstepF(2150, 2440, alt)
        let tries = Int(reach.tufts * 2.1 * length * deep)
        for right in [false, true] {
            let sg: Float = right ? 1 : -1
            // A place beside the road, its ground and colour; nil where it isn't open ground.
            func place(_ s: Float, _ d: Float) -> (p: SIMD3<Float>, colour: SIMD3<Float>)? {
                let c = road.station(s), e = road.side(Int(s), right: right)
                guard road.corridor.structure(Int(s)) == 0 else { return nil }
                if d < 1.2, e.foot < -0.3 || e.bank > 0.4 { return nil }
                var p = c.p + c.right * (sg * (c.half + d))
                if d <= e.verge {
                    p.y += AlpsRoad.ground(e, d)
                } else {
                    // Past the verge another leg of the road may be there: the drawn land says so.
                    let t = AlpsTile(x: p.x, z: p.z)
                    guard let g = road.land.grid(t) else { return nil }
                    let q = min(max(Int((p.z - t.z0) / g.cell + 1.5), 0), g.side - 1) * g.side + min(max(Int((p.x - t.x0) / g.cell + 1.5), 0), g.side - 1)
                    if g.cover[q] > 8 || (road.rim(p.x, p.z)?.gap ?? 1) < 0.4 { return nil }
                    p.y = g.height(p.x - t.x0, p.z - t.z0)
                }
                return (p, road.colour(p))
            }
            // Flowers grow in company: patches a few metres across, and long stretches with hardly any.
            func patch(_ p: SIMD3<Float>) -> Float {
                smoothstepF(0.25, 1.5, sinf(p.x * 0.23 + 1.3 * sinf(p.z * 0.11)) + sinf(p.z * 0.29 + 1.7 * sinf(p.x * 0.07 + 2)))
            }
            if grown > 0.02 {
                for _ in 0..<tries {
                    let s = Float(s0) + r.unit() * length, d = 0.45 + powf(r.unit(), 1.15) * deep
                    let u = r.unit(), v = r.unit(), w = r.unit(), turn = r.unit() * .pi
                    guard u < grown, let q = place(s, d) else { continue }
                    let lum = simd_dot(q.colour, SIMD3(0.2126, 0.7152, 0.0722))
                    let green = (q.colour.y - max(q.colour.x * 0.92, q.colour.z)) / max(lum, 0.02)
                    guard green > 0.02 + 0.10 * v || d < 1.1 && v < 0.5 else { continue }
                    let strip: AlpsTrees.Strip
                    if alt > 1700, w < smoothstepF(1700, 2250, alt) * 0.85 { strip = w < 0.22 ? .heath : .sedge }
                    else if w > 0.99 - 0.40 * patch(q.p), d > 0.6 { strip = v < 0.5 ? .flowers : .flowers2 }
                    else if lum < 0.075, alt < 1700, w > 0.45 { strip = w > 0.80 ? .fern : w > 0.68 ? .herbs : .heath }
                    else if w > 0.93, alt < 1500 { strip = .herbs }
                    else { strip = w < 0.68 ? .grass : .grass2 }
                    let t = trees.tufts[strip.rawValue]
                    let size = (0.60 + 0.44 * r.unit()) * (1 - 0.38 * smoothstepF(1400, 2300, alt)) * (0.55 + 0.45 * smoothstepF(0.4, 2.4, d))
                    let wide = t.size.x * size * 0.5, tall = t.size.y * size * (0.85 + 0.3 * r.unit())
                    // Of the ground's own green where it grows, or it would stand out from the meadow behind; green over gravel as well.
                    let mean = simd_dot(t.colour, SIMD3(0.2126, 0.7152, 0.0722)), light = min(max(min(lum * 1.10, 0.115) / mean, 0.50), 1.10)
                    let own = simd_clamp(q.colour / max(lum, 0.02) / (t.colour / mean), SIMD3(0.7, 0.9, 0.7), SIMD3(1.08, 1.12, 1.5)), share: Float = strip == .grass || strip == .grass2 ? 0.88 : 0.45
                    let hue = (SIMD3(repeating: 1) + (own - 1) * share) * (1 + (light - 1) * share) * (0.86 + 0.28 * r.unit())
                    // Its foot follows the slope; on a bank it grows in tiers, level, and leans out from it.
                    let c = road.station(s), h = 0.45 as Float
                    func rise(_ along: Float, _ out: Float) -> Float { place(s + along, d + out).map { min(max($0.p.y - q.p.y, -0.7), 0.7) } ?? 0 }
                    let g = c.ahead * ((rise(h, 0) - rise(-h, 0)) / (2 * h)) + c.right * (sg * (rise(0, h) - rise(0, -h)) / (2 * h)), steep = smoothstepF(0.2, 0.7, simd_length(g))
                    let a = steep > 0 ? atan2f(g.x, -g.z) + (turn - .pi / 2) * (1 - 0.8 * steep) : turn, x = SIMD3<Float>(cos(a), 0, sin(a)) * wide
                    let foot = q.p - origin - SIMD3(0, 0.03 + 0.10 * tall, 0), id = SIMD2(foot.x, foot.z), look = SIMD2<Float>(1, tall)
                    let y = simd_normalize(SIMD3(-g.x * 0.5 * steep, 1, -g.z * 0.5 * steep)) * tall
                    let left = foot - x - SIMD3(0, simd_dot(g, x), 0), right = foot + x + SIMD3(0, simd_dot(g, x), 0)
                    let flip = r.unit() < 0.5, u0 = flip ? t.place.z : t.place.x, u1 = flip ? t.place.x : t.place.z
                    m.quad(m.put(left, hue, SIMD2(u0, t.place.w), SIMD2(0.42, 0), id, look), m.put(right, hue, SIMD2(u1, t.place.w), SIMD2(0.42, 0), id, look),
                           m.put(right + y, hue, SIMD2(u1, t.place.y), SIMD2(1, 1), id, look), m.put(left + y, hue, SIMD2(u0, t.place.y), SIMD2(1, 1), id, look))
                }
            }
            // Boulders, more and larger where the ground is bare.
            for _ in 0..<Int(length * (1.0 + 2.2 * smoothstepF(1300, 2300, alt))) {
                let s = Float(s0) + r.unit() * length, d = 1.0 + r.unit() * (deep - 1)
                let size = 0.09 + 0.95 * powf(r.unit(), 5), v = r.unit()
                guard d > 1 + size * 1.5, let q = place(s, d) else { continue }
                let lum = simd_dot(q.colour, SIMD3(0.2126, 0.7152, 0.0722))
                let green = (q.colour.y - max(q.colour.x * 0.92, q.colour.z)) / max(lum, 0.02)
                guard v > green * 3 else { continue }
                boulder(&rocks, at: q.p - origin, size: size, seed: r.next())
            }
        }
        return (m, rocks)
    }

    private func boulder(_ m: inout AlpsMesh, at p: SIMD3<Float>, size: Float, seed: UInt64) {
        var r = WorldRandom(seed: seed | 1)
        let sx = size * r.range(0.8, 1.35), sy = size * r.range(0.5, 0.95), sz = size * r.range(0.8, 1.3), yaw = r.unit() * 6.28
        let tone = SIMD3<Float>(0.165, 0.158, 0.145) * r.range(0.75, 1.2)
        // Cut from a ball by a few planes, so it has broken faces; the big ones have more points and a rougher skin.
        let ball = size > 0.42 ? Self.fine : Self.ico
        var pts = ball.points
        for _ in 0..<(size > 0.42 ? 9 : 5) {
            let n = simd_normalize(SIMD3(r.gauss(), r.gauss() * 0.8, r.gauss())), c = r.range(0.58, 0.86)
            for k in pts.indices { let e = simd_dot(pts[k], n) - c; if e > 0 { pts[k] -= n * e } }
        }
        if size > 0.42 { for k in pts.indices { pts[k] *= 1 + 0.045 * r.gauss() } }
        let cy = cos(yaw), sy2 = sin(yaw)
        let w = pts.map { q -> SIMD3<Float> in
            let x = q.x * sx, z = q.z * sz
            return p + SIMD3(x * cy + z * sy2, q.y * sy + sy * 0.25, -x * sy2 + z * cy)
        }
        for t in ball.faces { m.face([w[t.0], w[t.1], w[t.2]], .rock, tone) }
    }

    private typealias Ball = (points: [SIMD3<Float>], faces: [(Int, Int, Int)])
    /// A sphere of 80 faces, and one of 320.
    private static let ico = split(whole), fine = split(ico)

    private static let whole: Ball = {
        let g: Float = 1.618034
        let p = [SIMD3<Float>(-1, g, 0), SIMD3(1, g, 0), SIMD3(-1, -g, 0), SIMD3(1, -g, 0), SIMD3(0, -1, g), SIMD3(0, 1, g), SIMD3(0, -1, -g), SIMD3(0, 1, -g),
                 SIMD3(g, 0, -1), SIMD3(g, 0, 1), SIMD3(-g, 0, -1), SIMD3(-g, 0, 1)].map { simd_normalize($0) }
        return (p, [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8), (3, 9, 4), (3, 4, 2),
                    (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)])
    }()

    private static func split(_ ball: Ball) -> Ball {
        var p = ball.points, mids: [Int: Int] = [:], out: [(Int, Int, Int)] = []
        func mid(_ a: Int, _ b: Int) -> Int {
            let key = min(a, b) * 1000 + max(a, b)
            if let k = mids[key] { return k }
            p.append(simd_normalize(p[a] + p[b])); mids[key] = p.count - 1
            return p.count - 1
        }
        for (a, b, c) in ball.faces {
            let x = mid(a, b), y = mid(b, c), z = mid(c, a)
            out += [(a, x, z), (b, y, x), (c, z, y), (x, y, z)]
        }
        return (p, out)
    }
}
