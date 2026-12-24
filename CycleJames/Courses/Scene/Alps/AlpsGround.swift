import SceneKit
import simd

/// Terrain meshes: the road's own tiles from the 2.5 m land, the rest from the course's rasters in squares that grow with
/// distance (320, 1280 and 5120 m, 32 cells a side) or, wherever the road sees them, from `AlpsRange`.
final class AlpsGround: @unchecked Sendable {
    struct Square: Hashable, Sendable {
        /// 0: 320 m, 1: 1280 m, 2: 5120 m.
        let level: Int
        let i, j: Int
        var size: Float { AlpsTile.size * Float(1 << (2 * level)) }
        var x0: Float { Float(i) * size }
        var z0: Float { -Float(j + 1) * size }
        var tile: AlpsTile { AlpsTile(i: i, j: j) }
        var children: [Square] {
            guard level > 0 else { return [] }
            return (0..<16).map { Square(level: level - 1, i: i * 4 + $0 % 4, j: j * 4 + $0 / 4) }
        }
        func distance(_ x: Float, _ z: Float) -> Float {
            let dx = max(x0 - x, x - x0 - size, 0), dz = max(z0 - z, z - z0 - size, 0)
            return sqrtf(dx * dx + dz * dz)
        }
    }

    let land: AlpsLand
    let sky: AlpsSkyView
    private let near, far, horizon: HeightRaster
    let roots: [Square]
    private let road: AlpsRoad?
    let range: AlpsRange?

    /// `road`: the land stops where its verges begin.
    init(bundle: CourseBundle, land: AlpsLand, sky: AlpsSkyView, road: AlpsRoad? = nil, range: AlpsRange? = nil) throws {
        guard let far = bundle.terrainFar, let h = bundle.course.terrain.horizon else { throw CourseDataError.missingFile("terrain_horizon.u16") }
        self.land = land; self.sky = sky; self.road = road; self.range = range
        near = bundle.terrainNear; self.far = far
        horizon = try HeightRaster.load(from: bundle.directory.appendingPathComponent(h.file), header: h)
        let s = Double(AlpsTile.size) * 16
        var out: [Square] = []
        for i in Int(floor(horizon.minEast / s))...Int(floor(horizon.maxEast / s)) {
            for j in Int(floor(horizon.minNorth / s))...Int(floor(horizon.maxNorth / s)) { out.append(Square(level: 2, i: i, j: j)) }
        }
        roots = out
    }

    private static func inside(_ r: HeightRaster, _ x: Double, _ n: Double, _ rim: Double) -> Double {
        min(max(min(x - r.minEast, r.maxEast - x, n - r.minNorth, r.maxNorth - n) / rim, 0), 1)
    }

    /// The land's height anywhere, from the finest raster there, blended over their rims.
    func height(_ x: Float, _ z: Float) -> Float {
        let e = Double(x), n = -Double(z)
        let a = Self.inside(near, e, n, 200)
        if a >= 1 { return near.sample(east: e, north: n) }
        let b = Self.inside(far, e, n, 800)
        var h = b >= 1 ? 0 : horizon.sample(east: e, north: n)
        if b > 0 { h += (far.sample(east: e, north: n) - h) * Float(b) }
        if a > 0 { h += (near.sample(east: e, north: n) - h) * Float(a) }
        return h
    }

    /// The squares to draw from a point: each split while nearer than `split` of its widths (the largest, a quarter more: they
    /// draw the skyline). None that large where the mountains have their own meshes.
    func select(_ x: Float, _ z: Float, split: Float) -> [Square] {
        var out: [Square] = []
        func visit(_ q: Square) {
            let far = q.level == 2 && range?.has(q) == true
            if q.level > 0, far || q.distance(x, z) < q.size * split * (q.level == 2 ? 1.25 : 1) { q.children.forEach(visit) } else { out.append(q) }
        }
        roots.forEach(visit)
        return out
    }

    /// A square's mesh, positions from its north-west corner and `base`; over the 2.5 m land every `skip`th point (1, 2 or 4).
    func mesh(_ q: Square, skip: Int) -> (mesh: AlpsMesh, base: Float) {
        if q.level == 0, let g = land.grid(q.tile) { return tile(q, g, skip: open(q) ? 1 : skip) }
        let n = 32, cell = q.size / Float(n), w = n + 3
        var h = [Float](repeating: 0, count: w * w)
        for r in 0..<w { for c in 0..<w { h[r * w + c] = height(q.x0 + Float(c - 1) * cell, q.z0 + Float(r - 1) * cell) } }
        return build(q, n: n, cell: cell, w: w, true_: h, drawn: h, cover: nil)
    }

    /// Whether road runs there that the baked land knows nothing of: it is cut out of every point's mesh.
    private func open(_ q: Square) -> Bool { road?.onwardTiles.contains(q.tile) ?? false }

    private func tile(_ q: Square, _ g: AlpsLand.Grid, skip: Int) -> (mesh: AlpsMesh, base: Float) {
        // (Tiles further from the road have 5 m land.)
        let k = max(1, Int((Float(skip) * 2.5 / g.cell).rounded()))
        if k == 1 { return build(q, n: g.side - 3, cell: g.cell, w: g.side, true_: g.true_, drawn: g.drawn, cover: g.cover) }
        let n = (g.side - 3) / k, w = n + 3, m = g.side
        var t = [Float](repeating: 0, count: w * w), d = t
        for r in 0..<w {
            for c in 0..<w {
                let y = min(max(1 + (r - 1) * k, 0), m - 1), x = min(max(1 + (c - 1) * k, 0), m - 1)
                t[r * w + c] = g.true_[y * m + x]
                // Under the road nowhere above its lowest neighbour, or a coarse facet would cut through the tarmac.
                var low = g.drawn[y * m + x], sunk = g.cover[y * m + x] > 0
                for yy in max(y - k, 0)...min(y + k, m - 1) {
                    for xx in max(x - k, 0)...min(x + k, m - 1) where g.cover[yy * m + xx] > 0 { low = min(low, g.drawn[yy * m + xx]); sunk = true }
                }
                d[r * w + c] = sunk ? low : t[r * w + c]
            }
        }
        return build(q, n: n, cell: g.cell * Float(k), w: w, true_: t, drawn: d, cover: nil)
    }

    private func build(_ q: Square, n: Int, cell: Float, w: Int, true_ t: [Float], drawn d: [Float], cover: [UInt8]?) -> (mesh: AlpsMesh, base: Float) {
        var m = AlpsMesh(channels: 3)
        let base = d.min() ?? 0
        m.reserve((n + 1) * (n + 1) + 4 * (n + 1), 2 * n * n + 8 * n)
        for r in 0...n {
            for c in 0...n {
                let k = (r + 1) * w + c + 1
                let nx = t[k - 1] - t[k + 1], nz = t[k - w] - t[k + w]
                let x = Float(c) * cell, z = Float(r) * cell
                m.put(SIMD3(x, d[k] - base, z), simd_normalize(SIMD3(nx, 2 * cell, nz)), SIMD2(sky.at(q.x0 + x, q.z0 + z), sky.snow(q.x0 + x, q.z0 + z)),
                      SIMD2(sky.trees(q.x0 + x, q.z0 + z), 0))
            }
        }
        let s = UInt32(n + 1)
        // How far each point near the road lies outside its verges.
        var gaps = [Float](repeating: 1, count: cover == nil || road == nil ? 0 : w * w)
        if let cover, let road {
            let anywhere = open(q)
            for r in 1..<(w - 1) {
                for c in 1..<(w - 1) {
                    let k = r * w + c
                    guard anywhere || (-1...1).contains(where: { cover[k + $0] > 0 || cover[k + $0 - w] > 0 || cover[k + $0 + w] > 0 }) else { continue }
                    gaps[k] = road.rim(q.x0 + Float(c - 1) * cell, q.z0 + Float(r - 1) * cell)?.gap ?? 1
                }
            }
        }
        for r in 0..<n {
            for c in 0..<n {
                let k = (r + 1) * w + c + 1
                func put(_ i: UInt32, _ j: UInt32, _ l: UInt32, _ x: Int, _ y: Int, _ z: Int) {
                    if let road, !gaps.isEmpty, min(gaps[x], gaps[y], gaps[z]) < 1 {
                        if max(gaps[x], gaps[y], gaps[z]) > -1.8 { stitch(&m, q, base, road, [i, j, l], [t[x], t[y], t[z]]) }
                    } else {
                        m.tri(i, j, l)
                    }
                }
                let a = UInt32(r) * s + UInt32(c)
                // Split along the flatter diagonal.
                if abs(d[k] - d[k + w + 1]) <= abs(d[k + 1] - d[k + w]) {
                    put(a, a + s, a + s + 1, k, k + w, k + w + 1); put(a, a + s + 1, a + 1, k, k + w + 1, k + 1)
                } else {
                    put(a, a + s, a + 1, k, k + w, k + 1); put(a + 1, a + s, a + s + 1, k + 1, k + w, k + w + 1)
                }
            }
        }
        // Skirts, for the cracks against coarser neighbours. None where the road runs over the edge: its own strips are there,
        // and beside a wall a skirt would stand in the open.
        let drop = cell * 1.6
        let rim: [[(r: Int, c: Int)]] = [(0...n).map { (0, $0) }, (0...n).map { ($0, n) }, (0...n).map { (n, n - $0) }, (0...n).map { (n - $0, 0) }]
        for edge in rim {
            var top: UInt32 = 0, low: UInt32 = 0, open = false
            for (k, at) in edge.enumerated() {
                let id = UInt32(at.r) * s + UInt32(at.c), clear = gaps.isEmpty || gaps[(at.r + 1) * w + at.c + 1] >= 1
                let o = Int(id) * m.stride
                let p = SIMD3(m.v[o], m.v[o + 1] - drop, m.v[o + 2]), nn = SIMD3(m.v[o + 3], m.v[o + 4], m.v[o + 5]), a = SIMD2(m.v[o + 6], m.v[o + 7])
                let b = m.put(p, nn, a, SIMD2(m.v[o + 8], 0))
                if k > 0, clear, open { m.quad(id, b, low, top) }
                top = id; low = b; open = clear
            }
        }
        return (m, base)
    }

    /// A triangle beside the road: in nine, cut along the verges' edges and joined to them. (Whole, it would stand in front of
    /// the road's wall on a steep cut, and miss the narrow slots between two legs of the road.) `top`: its corners' true heights.
    private func stitch(_ m: inout AlpsMesh, _ q: Square, _ base: Float, _ road: AlpsRoad, _ ids: [UInt32], _ top: [Float]) {
        let n = 3
        /// `lies`: sky, snow and trees.
        struct Point { var p: SIMD3<Float>, n: SIMD3<Float>, lies: SIMD3<Float>, gap: Float }
        let corners = (0..<3).map { k in
            let o = Int(ids[k]) * m.stride
            return Point(p: SIMD3(m.v[o], top[k], m.v[o + 2]), n: SIMD3(m.v[o + 3], m.v[o + 4], m.v[o + 5]), lies: SIMD3(m.v[o + 6], m.v[o + 7], m.v[o + 8]), gap: 1)
        }
        func between(_ a: Point, _ b: Point, _ t: Float) -> Point {
            Point(p: a.p + (b.p - a.p) * t, n: a.n + (b.n - a.n) * t, lies: a.lies + (b.lies - a.lies) * t, gap: 1)
        }
        /// The point on the land there, or nearer the verge at the verge's own height.
        func settled(_ a: Point) -> Point {
            var a = a
            if let e = road.rim(q.x0 + a.p.x, q.z0 + a.p.z) {
                a.gap = e.gap
                a.p.y = e.y + (a.p.y - e.y) * smoothstepF(0, 0.95, e.gap)
            }
            return a
        }
        var grid: [[Point]] = []
        for r in 0...n {
            let t = Float(r) / Float(n), a = between(corners[0], corners[1], t), b = between(corners[0], corners[2], t)
            grid.append((0...r).map { settled(r == 0 ? corners[0] : between(a, b, Float($0) / Float(r))) })
        }
        func put(_ a: Point) -> UInt32 { m.put(a.p - SIMD3(0, base, 0), simd_normalize(a.n), SIMD2(a.lies.x, a.lies.y), SIMD2(a.lies.z, 0)) }
        func cut(_ c: [Point]) {
            if c.allSatisfy({ $0.gap < 0 }) { return }
            var ring: [UInt32] = []
            for e in 0..<3 {
                let u = c[e], v = c[(e + 1) % 3]
                if u.gap >= 0 { ring.append(put(u)) }
                guard (u.gap >= 0) != (v.gap >= 0) else { continue }
                var on = u.gap >= 0 ? u : v, off = u.gap >= 0 ? v : u
                for _ in 0..<5 {
                    let mid = settled(between(on, off, 0.5))
                    if mid.gap >= 0 { on = mid } else { off = mid }
                }
                ring.append(put(on))
            }
            if ring.count > 2 { for e in 2..<ring.count { m.tri(ring[0], ring[e - 1], ring[e]) } }
        }
        for r in 0..<n {
            for c in 0...r {
                cut([grid[r][c], grid[r + 1][c], grid[r + 1][c + 1]])
                if c < r { cut([grid[r][c], grid[r + 1][c + 1], grid[r][c + 1]]) }
            }
        }
    }
}
