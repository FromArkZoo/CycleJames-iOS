import SceneKit
import simd

/// The baked tree meshes (`cj_alps_trees.bin`, bake_alps.py `bake_trees`), of unit height, near and middle detail.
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
        /// Half the width of its picture, in heights.
        let half: Float
        let near, mid: Shape
        /// Its cell in cj_alps_impostor.
        let cell: Int
    }

    let kinds: [Kind]
    private let of: [Int: [Int]]

    init?(textures: WorldTextures) {
        guard let url = Bundle.main.url(forResource: "cj_alps_trees", withExtension: "bin")
                ?? Bundle.main.url(forResource: "cj_alps_trees", withExtension: "bin", subdirectory: "CourseTextures"),
              var r = try? AlpsReader(url, magic: "CJAT") else { return nil }
        let n = Int(r.read(UInt32.self)), head = Int(r.read(UInt32.self))
        let raw = AlpsReader.inflate(r.data.subdata(in: r.at..<r.data.count))
        guard raw.count > head, head == n * 24 else { return nil }
        var out: [Kind] = [], at = head
        raw.withUnsafeBytes { p in
            func shape(_ o: Int) -> Shape {
                let nv = Int(p.loadUnaligned(fromByteOffset: o, as: UInt32.self)), nt = Int(p.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self))
                let v = (0..<nv * 10).map { p.loadUnaligned(fromByteOffset: at + $0 * 4, as: Float.self) }
                at += nv * 40
                let i = (0..<nt * 3).map { p.loadUnaligned(fromByteOffset: at + $0 * 2, as: UInt16.self) }
                at += nt * 6
                return Shape(v: v, i: i)
            }
            for k in 0..<n {
                let o = k * 24
                let near = shape(o + 8), mid = shape(o + 16)
                out.append(Kind(species: Int(p.loadUnaligned(fromByteOffset: o, as: UInt32.self)), half: p.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                                near: near, mid: mid, cell: k))
            }
        }
        kinds = out
        of = Dictionary(grouping: out.indices, by: { out[$0].species })
    }

    func kind(_ t: AlpsForestMap.Tree) -> Kind? {
        let list = of[t.species == 3 && t.height < 2.5 ? 103 : t.species] ?? []
        return list.isEmpty ? nil : kinds[list[t.seed % list.count]]
    }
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
        let list = map.trees(t)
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
            let a = Float(tree.seed) * 0.619 + tree.x, c = cos(a), s = sin(a)
            let h = tree.height, w = h * (0.88 + 0.24 * Float((tree.seed * 7) % 32) / 32)
            let y0 = tree.y - base - 0.12, tone = 0.80 + 0.40 * Float((tree.seed * 13) % 32) / 32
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
    /// turn to the eye (`AlpsShaders.plantGeometry`) and to the sun (`AlpsSunMap`).
    func pictures(_ t: AlpsTile, base: Float) -> AlpsMesh {
        var m = AlpsMesh(channels: 4)
        let list = stand(t)
        m.reserve(list.count * 4, list.count * 2)
        for tree in list {
            // Low scrub reads as ground from afar.
            guard tree.height > 1.6 || tree.seed % 3 == 0, let k = trees.kind(tree) else { continue }
            let h = tree.height * 1.03, w = tree.height * k.half * (0.88 + 0.24 * Float((tree.seed * 7) % 32) / 32)
            let y0 = tree.y - base - tree.height * 0.01 - 0.1, tone = 0.80 + 0.40 * Float((tree.seed * 13) % 32) / 32
            var u0 = (Float(k.cell % 8) + 0.004) / 8, u1 = (Float(k.cell % 8) + 0.996) / 8
            let v0 = (Float(k.cell / 8) + 0.002) / 2, v1 = (Float(k.cell / 8) + 0.998) / 2
            // Every other one the other way round.
            if tree.seed % 2 == 0 { swap(&u0, &u1) }
            let foot = SIMD3<Float>(tree.x, y0, tree.z), id = SIMD2<Float>(tree.x, tree.z), look = SIMD2<Float>(tone, 0.72)
            func put(_ side: Float, _ up: Float, _ u: Float, _ v: Float) -> UInt32 {
                m.put(foot + SIMD3(side * w, up * h, 0), SIMD3(side, up, w), SIMD2(u, v), SIMD2(0.62 + 0.38 * up, 0), id, look)
            }
            m.quad(put(-1, 0, u0, v1), put(1, 0, u1, v1), put(1, 1, u1, v0), put(-1, 1, u0, v0))
        }
        return m
    }

    // MARK: The roadside

    private static let sprite: [String: Int] = ["grass": 6, "flowers": 7, "sedge": 8, "fern": 11, "heath": 13, "leaves": 5]

    /// Tufts, flowers and boulders beside one stretch of road; positions from `origin`.
    func roadside(_ s0: Int, _ s1: Int, origin: SIMD3<Float>) -> (plants: AlpsMesh, rocks: AlpsMesh) {
        var m = AlpsMesh(channels: 4), rocks = AlpsMesh.built()
        var r = WorldRandom(seed: UInt64(s0 + 7) &* 2_654_435_761)
        let length = Float(s1 - s0), deep: Float = 16
        let alt = road.station(Float(s0)).p.y
        let grown = 1 - smoothstepF(2150, 2440, alt)
        let tries = Int(reach.tufts * length * deep)
        for right in [false, true] {
            let sg: Float = right ? 1 : -1
            // A place beside the road, its ground and colour; nil where it isn't open ground.
            func place(_ s: Float, _ d: Float) -> (p: SIMD3<Float>, colour: SIMD3<Float>)? {
                let c = road.station(s), e = road.side(Int(s), right: right)
                guard road.corridor.structure[min(max(Int(s), 0), road.count - 1)] == 0 else { return nil }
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
                    let s = Float(s0) + r.unit() * length, d = 0.45 + powf(r.unit(), 1.5) * deep
                    let u = r.unit(), v = r.unit(), w = r.unit(), turn = r.unit() * .pi
                    guard u < grown, let q = place(s, d) else { continue }
                    let lum = simd_dot(q.colour, SIMD3(0.2126, 0.7152, 0.0722))
                    let green = (q.colour.y - max(q.colour.x * 0.92, q.colour.z)) / max(lum, 0.02)
                    guard green > 0.02 + 0.10 * v || d < 1.1 && v < 0.5 else { continue }
                    let name: String
                    if alt > 1750, w < smoothstepF(1750, 2300, alt) * 0.8 { name = w < 0.12 ? "heath" : "sedge" }
                    else if w > 0.99 - 0.34 * patch(q.p), d > 0.7 { name = "flowers" }
                    else if w > 0.80, alt < 1600, lum < 0.08 { name = "fern" }
                    else { name = "grass" }
                    let tall = (0.30 + 0.34 * r.unit()) * (1 - 0.5 * smoothstepF(1400, 2300, alt)) * (0.55 + 0.45 * smoothstepF(0.4, 2.2, d))
                    let wide = tall * (0.75 + 0.5 * r.unit()), k = Self.sprite[name]!
                    let tone = min(max(0.70 + lum * 4.2, 0.72), 1.55)
                    let u0 = (Float(k % 4) + 0.008) / 4, u1 = (Float(k % 4) + 0.992) / 4, v0 = (Float(k / 4) + 0.008) / 4, v1 = (Float(k / 4) + 0.992) / 4
                    let foot = q.p - origin - SIMD3(0, 0.03, 0), id = SIMD2(foot.x, foot.z), n = SIMD3<Float>(0, 1, 0)
                    for e in 0..<2 {
                        let a = turn + Float(e) * .pi / 2, x = SIMD3<Float>(cos(a), 0, sin(a)) * wide, y = SIMD3<Float>(0, tall, 0)
                        let flat = name == "fern"
                        let p0 = m.put(foot - x, n, flat ? SIMD2(u0, v1) : SIMD2(u0, v1), SIMD2(0.55, 0), id, SIMD2(tone, tall))
                        let p1 = m.put(foot + x, n, SIMD2(u1, v1), SIMD2(0.55, 0), id, SIMD2(tone, tall))
                        let p2 = m.put(foot + x + y, n, SIMD2(u1, v0), SIMD2(1, 1), id, SIMD2(tone, tall))
                        let p3 = m.put(foot - x + y, n, SIMD2(u0, v0), SIMD2(1, 1), id, SIMD2(tone, tall))
                        m.quad(p0, p1, p2, p3)
                    }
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
