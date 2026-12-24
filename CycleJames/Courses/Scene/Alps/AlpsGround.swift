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

    /// The points round one, two steps out.
    private static let around: [SIMD2<Int>] = (-2...2).flatMap { x in (-2...2).map { SIMD2(x, $0) } }

    /// Whether road runs there that the baked land knows nothing of: it is cut out of every point's mesh.
    private func open(_ q: Square) -> Bool { road?.unriddenTiles.contains(q.tile) ?? false }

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
        // How far each point near the road lies outside its verges, and which lie under a bridge.
        var gaps = [Float](repeating: 4, count: cover == nil || road == nil ? 0 : w * w), under = [Bool](repeating: false, count: gaps.count)
        if let cover, let road {
            let anywhere = open(q)
            for r in 1..<(w - 1) {
                for c in 1..<(w - 1) {
                    let k = r * w + c
                    under[k] = road.underBridge(q.x0 + Float(c - 1) * cell, q.z0 + Float(r - 1) * cell) != nil
                    guard anywhere || under[k] || Self.around.contains(where: { a in
                        let x = c + a.x, z = r + a.y
                        return x >= 0 && z >= 0 && x < w && z < w && cover[z * w + x] > 0
                    }) else { continue }
                    gaps[k] = road.rim(q.x0 + Float(c - 1) * cell, q.z0 + Float(r - 1) * cell)?.gap ?? 4
                }
            }
        }
        // The land is sunk under the road's strips, as the bake drew them. Past where they really end it lies as it is: sunk there
        // too, it left a trench along their edge, and from the road one saw the sky through its near side.
        var y = d
        for k in gaps.indices where gaps[k] >= 0 && !under[k] { y[k] = t[k] }
        let base = y.min() ?? 0
        m.reserve((n + 1) * (n + 1) + 4 * (n + 1), 2 * n * n + 8 * n)
        for r in 0...n {
            for c in 0...n {
                let k = (r + 1) * w + c + 1
                let nx = t[k - 1] - t[k + 1], nz = t[k - w] - t[k + w]
                let x = Float(c) * cell, z = Float(r) * cell
                m.put(SIMD3(x, y[k] - base, z), simd_normalize(SIMD3(nx, 2 * cell, nz)), SIMD2(sky.at(q.x0 + x, q.z0 + z), sky.snow(q.x0 + x, q.z0 + z)),
                      SIMD2(sky.trees(q.x0 + x, q.z0 + z), 0))
            }
        }
        let s = UInt32(n + 1)
        for r in 0..<n {
            for c in 0..<n {
                let k = (r + 1) * w + c + 1
                func put(_ i: UInt32, _ j: UInt32, _ l: UInt32, _ a: Int, _ b: Int, _ c: Int) {
                    // (The land gives way within a metre of the verges, and that may be half-way between two points.)
                    guard let road, !gaps.isEmpty, min(gaps[a], gaps[b], gaps[c]) < 1 + 0.71 * cell || under[a] || under[b] || under[c] else { return m.tri(i, j, l) }
                    if max(gaps[a], gaps[b], gaps[c]) > -1.8, !stitch(&m, q, base, road, [i, j, l], [a, b, c].map { gaps[$0] < 1 ? t[$0] : y[$0] }) { m.tri(i, j, l) }
                }
                let a = UInt32(r) * s + UInt32(c)
                // Split along the flatter diagonal.
                if abs(y[k] - y[k + w + 1]) <= abs(y[k + 1] - y[k + w]) {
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
    /// the road's wall on a steep cut, and miss the narrow slots between two legs of the road.) `top`: its corners' heights, by the road the true ones.
    /// False, and nothing done, where the road is nowhere near enough to matter.
    private func stitch(_ m: inout AlpsMesh, _ q: Square, _ base: Float, _ road: AlpsRoad, _ ids: [UInt32], _ top: [Float]) -> Bool {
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
        var moved = false
        /// The point on the land there, or nearer the verge at the verge's own height.
        func settled(_ a: Point) -> Point {
            var a = a
            if let e = road.rim(q.x0 + a.p.x, q.z0 + a.p.z) {
                a.gap = e.gap
                // (At first it keeps to the strip's height: there it still lies under it.)
                if e.gap < 0.95 { a.p.y = e.y + (a.p.y - e.y) * smoothstepF(0.2, 0.95, e.gap); moved = true }
            }
            if let most = road.underBridge(q.x0 + a.p.x, q.z0 + a.p.z), a.p.y > most { a.p.y = most; moved = true }
            return a
        }
        var grid: [[Point]] = []
        for r in 0...n {
            let t = Float(r) / Float(n), a = between(corners[0], corners[1], t), b = between(corners[0], corners[2], t)
            grid.append((0...r).map { settled(r == 0 ? corners[0] : between(a, b, Float($0) / Float(r))) })
        }
        guard moved else { return false }
        func put(_ a: Point) -> UInt32 { m.put(a.p - SIMD3(0, base, 0), simd_normalize(a.n), SIMD2(a.lies.x, a.lies.y), SIMD2(a.lies.z, 0)) }
        /// Between a point on the land and one that isn't: the last that is.
        func last(_ a: Point, _ b: Point) -> Point {
            var on = a, off = b
            for _ in 0..<5 {
                let mid = settled(between(on, off, 0.5))
                if mid.gap >= 0 { on = mid } else { off = mid }
            }
            return on
        }
        func cut(_ all: [Point]) {
            guard let s = all.firstIndex(where: { $0.gap >= 0 }) else { return }
            // (From a corner on the land: out of it over one side, and back in over another.)
            let c = [all[s], all[(s + 1) % 3], all[(s + 2) % 3]]
            guard let out = (0..<3).first(where: { c[$0].gap >= 0 && c[($0 + 1) % 3].gap < 0 }) else { return m.tri(put(c[0]), put(c[1]), put(c[2])) }
            let off = c.filter { $0.gap < 0 }, a = last(c[out], off[0]), b = last(c[(out + 1 + off.count) % 3], off[off.count - 1])
            var edge = [a, b]
            // A corner of the land between the two, as in the middle of a hairpin.
            let mid = settled(between(a, b, 0.5))
            if mid.gap > 0.1 { edge.insert(last(mid, off.count == 1 ? off[0] : between(off[0], off[1], 0.5)), at: 1) }
            let rim = edge.map(put), ring = c[...out].map(put) + rim + c[(out + 1)...].filter { $0.gap >= 0 }.map(put)
            for e in 2..<ring.count { m.tri(ring[0], ring[e - 1], ring[e]) }
            // Where the strip's own edge lies lower, on steep banks and beside bridges, the ground shows instead of the sky.
            let foot = edge.map { e in var e = e; e.p.y -= 2.5; return put(e) }
            for e in 1..<edge.count { m.quad(rim[e - 1], foot[e - 1], foot[e], rim[e]) }
        }
        for r in 0..<n {
            for c in 0...r {
                cut([grid[r][c], grid[r + 1][c], grid[r + 1][c + 1]])
                if c < r { cut([grid[r][c], grid[r + 1][c + 1], grid[r][c + 1]]) }
            }
        }
        return true
    }
}
