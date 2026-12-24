import SceneKit
import simd

/// Meshes the road, its verges and everything that stands along them, a stretch at a time, from `AlpsCorridor`.
/// Stateless once made; called from the streamer's background threads.
final class AlpsRoad: @unchecked Sendable {
    struct Station {
        var p: SIMD3<Float>
        /// To the right of someone riding up, level; and the way up, along the road.
        var right, ahead: SIMD3<Float>
        var half: Float
    }

    let route: CourseRoute
    let corridor: AlpsCorridor
    let land: AlpsLand
    let photos: AlpsPhotos
    let sky: AlpsSkyView
    /// The road drawn, in metres from the ride's start: a little of it before (`first`, 0 or less), and some more down the far side.
    let first, count: Int
    /// Tiles with road the baked land doesn't make way for.
    let unriddenTiles: Set<AlpsTile>
    private let stations: [Station]
    /// A station as `rim` needs it: where it is, which way is right, how far from its middle the land begins on each side; and of the
    /// stations behind and ahead, how much nearer it begins there (without end where the strips stop, at a bridge or for good) and
    /// how sharply the road turns right on the way.
    private struct Post { var x, z, rx, rz, left, right: Float; var k: Int32; var back, on: (left: Float, right: Float, turn: Float) }
    /// By 16 m squares of the map, every station within a square's reach.
    private let posts: [SIMD2<Int32>: [Post]]
    /// The same for the bridges' stations, with how far under the deck the land has to stay there: hardly at the ends, where it
    /// meets the road's own strips.
    private let decks: [SIMD2<Int32>: [(k: Int, under: Float)]]

    static let stone = SIMD3<Float>(0.172, 0.167, 0.156)
    static let concrete = SIMD3<Float>(0.36, 0.35, 0.33)
    static let steel = SIMD3<Float>(0.42, 0.44, 0.45)
    static let timber = SIMD3<Float>(0.13, 0.08, 0.05)

    init(bundle: CourseBundle, corridor: AlpsCorridor, land: AlpsLand, photos: AlpsPhotos, sky: AlpsSkyView) {
        route = bundle.route
        self.land = land; self.photos = photos; self.sky = sky
        let r = bundle.course.route, early = bundle.course.alps?.before, more = bundle.course.alps?.onward
        let lead = early?.east.count ?? 0, ridden = min(r.east.count, corridor.count), n = lead + ridden + (more?.east.count ?? 0)
        func joined(_ a: [Double]?, _ b: [Double], _ c: [Double]?) -> [Double] { (a ?? []) + b.prefix(ridden) + (c ?? []) }
        let east = joined(early?.east, r.east, more?.east), north = joined(early?.north, r.north, more?.north)
        let elev = joined(early?.elev, r.elev, more?.elev), wide = joined(early?.widthM, r.widthM, more?.widthM)
        first = -lead
        count = n - lead
        let stations = (0..<n).map { k in
            let a = max(k - 2, 0), b = min(k + 2, n - 1)
            let de = Float(east[b] - east[a]), dn = Float(north[b] - north[a]), dh = Float(elev[b] - elev[a])
            let l = max(sqrtf(de * de + dn * dn), 1e-4)
            return Station(p: SIMD3(Float(east[k]), Float(elev[k]), -Float(north[k])), right: SIMD3(dn / l, 0, de / l),
                           ahead: simd_normalize(SIMD3(de / l, dh / l, -dn / l)), half: Float(wide[k]) / 2)
        }
        self.stations = stations
        // Beside the road before and past the ride: the land as it lies.
        func open(_ some: Range<Int>) -> [AlpsCorridor.Side] { some.flatMap { k in
            [Float(-1), 1].map { sg in
                var e = AlpsCorridor.Side(verge: 2)
                let c = stations[k], h = AlpsCorridor.shares.map { q in
                    let p = c.p + c.right * (sg * (c.half + e.verge * q))
                    return min(max((land.height(p.x, p.z) ?? c.p.y) - c.p.y, -3), 3)
                }
                e.h = (h[0], h[1], h[2], h[3], h[4])
                return e
            }
        } }
        let corridor = corridor.adding(before: open(0..<lead), onward: open((lead + ridden)..<n))
        self.corridor = corridor
        var tiles = Set<AlpsTile>()
        for c in stations[..<lead] + stations[(lead + ridden)...] { for d in [Float(-14), 0, 14] { let p = c.p + c.right * d; tiles.insert(AlpsTile(x: p.x, z: p.z)) } }
        unriddenTiles = tiles
        let lines = (0..<n).map { k in
            func line(_ right: Bool) -> Float { stations[k].half + Self.line(Self.side(corridor, k - lead, right: right), inside: Self.inside(stations, k, right: right)) }
            return corridor.structure[k] == 1 ? SIMD2<Float>.zero : SIMD2(line(false), line(true))
        }
        var near: [SIMD2<Int32>: [Post]] = [:]
        for k in 0..<n where corridor.structure[k] != 1 {
            let c = stations[k]
            func next(_ q: Int) -> (left: Float, right: Float, turn: Float) {
                guard stations.indices.contains(q), corridor.structure[q] != 1 else { return (.infinity, .infinity, 0) }
                let r = stations[q].right
                return (lines[k].x - lines[q].x, lines[k].y - lines[q].y, (c.right.x * r.z - c.right.z * r.x) * Float(q - k))
            }
            let post = Post(x: c.p.x, z: c.p.z, rx: c.right.x, rz: c.right.z, left: lines[k].x, right: lines[k].y, k: Int32(k - lead), back: next(k - 1), on: next(k + 1))
            let far = max(post.left, post.right) + 3, a = Self.cell(c.p.x - far, c.p.z - far), b = Self.cell(c.p.x + far, c.p.z + far)
            for i in a.x...b.x { for j in a.y...b.y { near[SIMD2(i, j), default: []].append(post) } }
        }
        posts = near
        var over: [SIMD2<Int32>: [(k: Int, under: Float)]] = [:]
        for k in 0..<n where corridor.structure[k] == 1 {
            let c = stations[k], far = c.half + Self.deckReach, a = Self.cell(c.p.x - far, c.p.z - far), b = Self.cell(c.p.x + far, c.p.z + far)
            let end = Float((1...3).first { q in [k - q, k + q].contains { !corridor.structure.indices.contains($0) || corridor.structure[$0] != 1 } } ?? 3)
            for i in a.x...b.x { for j in a.y...b.y { over[SIMD2(i, j), default: []].append((k - lead, 0.08 + 0.56 * (end - 1))) } }
        }
        decks = over
    }

    private static func cell(_ x: Float, _ z: Float) -> SIMD2<Int32> { SIMD2(Int32((x / 16).rounded(.down)), Int32((z / 16).rounded(.down))) }

    /// Where the land takes over from the road's own strips: how far outside that line a point lies (inside it, negative) and
    /// the strip's height there. Nil 3 m or more away from that line, and under bridges.
    func rim(_ x: Float, _ z: Float) -> (gap: Float, y: Float)? {
        guard let list = posts[Self.cell(x, z)] else { return nil }
        var best = Float.greatestFiniteMagnitude, at: (k: Int, right: Bool, out: Float, along: Float, apart: Float)?
        list.withUnsafeBufferPointer { p in
            var q = 0
            while q < p.count {
                let s = p[q], dx = x - s.x, dz = z - s.z, side = dx * s.rx + dz * s.rz, right = side > 0, line = right ? s.right : s.left
                let d2 = dx * dx + dz * dz, most = best + line
                q += 1
                if at != nil, most <= 0 || d2 >= most * most { continue }
                // Each station answers for its own slice of the strip only, half-way to the next (more on the outside of a bend, less
                // on its inside and where the strip gets narrower): the land takes over at once where the strips end, however wide they are there.
                // (It even runs in a little under their ends.)
                let along = dx * s.rz - dz * s.rx, out = abs(side)
                func slice(_ next: (left: Float, right: Float, turn: Float)) -> Float {
                    let less = right ? next.right : next.left, wide = out * (right ? -next.turn : next.turn)
                    let w = max(0.55 + (wide > 0 ? 0.6 : 0.5) * wide, 0.05)
                    return less > 0 ? min(w, max(line + 0.2 - out, 0) / less - 0.2) : w
                }
                let gap = max(d2.squareRoot() - line, along - slice(s.on), -along - slice(s.back))
                if gap >= best { continue }
                // (On the outside of a bend the rows fan out: so far apart are they here.)
                let turn = along > 0 ? s.on.turn : s.back.turn
                best = gap; at = (Int(s.k), right, out, along, max(1 + out * (right ? -turn : turn), 0.3))
            }
        }
        guard let at else { return nil }
        func top(_ k: Int) -> Float {
            let e = side(k, right: at.right)
            return height(k, right: at.right, min(max(at.out - stations[k - first].half, 0), Self.line(e, inside: Self.inside(stations, k - first, right: at.right))))
        }
        // As the strip itself runs, from one station to the next.
        let y = top(at.k), on = at.k + (at.along > 0 ? 1 : -1)
        guard on >= first, on < count, corridor.structure(on) != 1 else { return (best, y - 0.03) }
        return (best, y + (top(on) - y) * min(abs(at.along) / at.apart, 1) - 0.03)
    }

    /// How high the land may stand where a bridge runs over it, and in a slope up from there to `deckReach` beside it; nil elsewhere.
    func underBridge(_ x: Float, _ z: Float) -> Float? {
        guard let list = decks[Self.cell(x, z)] else { return nil }
        var least: Float?
        for (k, under) in list {
            let c = stations[k - first], dx = x - c.p.x, dz = z - c.p.z, side = abs(dx * c.right.x + dz * c.right.z), d = side - c.half
            let flat = max(simd_length(SIMD2(c.ahead.x, c.ahead.z)), 0.1), along = (dx * c.ahead.x + dz * c.ahead.z) / flat
            // (Within its own metre of the bridge only, and as far before it as the land runs in under the road's end.)
            guard d < Self.deckReach, abs(along) < 1.3 else { continue }
            // The deck climbs with the road, and falls to its sides.
            let top = c.p.y + along * c.ahead.y / flat - 0.012 * min(side, c.half)
            least = min(least ?? .greatestFiniteMagnitude, top - under + max(d - 0.7, 0) * 1.5)
        }
        return least
    }
    private static let deckReach: Float = 6

    /// How far out that line runs: just inside the verge's edge, or the middle of a tight bend, but never in front of a wall.
    private static func line(_ e: AlpsCorridor.Side, inside: Float) -> Float {
        min(max(e.verge - 0.25, e.bank > 0.4 ? 0.95 : e.foot < -0.3 ? 0.7 : 0.1), max(inside - 0.25, 0.4))
    }

    /// How far out the strip can run on the inside of a bend: no further than its centre, where the strips of all its rows meet.
    private static func inside(_ stations: [Station], _ k: Int, right: Bool) -> Float {
        let a = stations[max(k - 4, 0)].ahead, b = stations[min(k + 4, stations.count - 1)].ahead
        let turn = (a.x * b.z - a.z * b.x) / 8 * (right ? 1 : -1)
        return turn > 0.02 ? max(1 / turn - stations[k].half - 0.1, 0.7) : .greatestFiniteMagnitude
    }

    /// The strip's height `d` out from the carriageway, as `verge` draws it between its columns.
    private func height(_ k: Int, right: Bool, _ d: Float) -> Float {
        let e = side(k, right: right), c = stations[k - first]
        func y(_ d: Float) -> Float {
            let sn = d >= e.verge - 0.01 || corridor.structure(k) == 2 ? 0 : Self.banked(c.p.y, Float(k), d, walled: e.edge != .none)
            return Self.ground(e, d) + sn
        }
        var h = y(d)
        let o = offsets(e.verge)
        if let b = o.firstIndex(where: { $0 >= d }), b > 0, o[b] > o[b - 1] {
            let t = (d - o[b - 1]) / (o[b] - o[b - 1])
            h = y(o[b - 1]) * (1 - t) + y(o[b]) * t
        }
        return c.p.y + h - 0.012 * c.half
    }

    func station(_ s: Float) -> Station {
        let x = min(max(s, Float(first)), Float(count) - 1.001) - Float(first), k = Int(x), t = x - Float(k)
        let a = stations[k], b = stations[k + 1]
        return Station(p: a.p + (b.p - a.p) * t, right: simd_normalize(a.right + (b.right - a.right) * t),
                       ahead: simd_normalize(a.ahead + (b.ahead - a.ahead) * t), half: a.half + (b.half - a.half) * t)
    }

    /// A side's description where the baked one needs help: bridges, galleries and between two legs of the road.
    func side(_ k: Int, right: Bool) -> AlpsCorridor.Side { Self.side(corridor, min(max(k, first), count - 1), right: right) }

    private static func side(_ corridor: AlpsCorridor, _ q: Int, right: Bool) -> AlpsCorridor.Side {
        var d = corridor.side(q, right: right)
        switch corridor.structure(q) {
        case 1:
            d.verge = 0.6; d.edge = .wall; d.bank = 0; d.foot = 0; d.h = (-0.05, -0.05, -0.05, -0.05, -0.05)
        case 2:
            let other = corridor.side(q, right: !right)
            d.edge = .none; d.foot = 0
            if d.h.4 > other.h.4 { d.bank = 5.3 }
        default: break
        }
        // Close beside another leg of the road: the ground reaches in behind the wall all the same, just under that leg.
        if d.verge < 1.15, corridor.structure(q) != 1, d.bank > 0.4 || d.foot < -0.3 {
            d.verge = 1.15; d.h.3 = d.h.4 - 0.06; d.h.4 = d.h.3
        }
        return d
    }

    /// How high a bank's stone wall stands: to the ground a little way behind it, as far as they built them.
    static func head(_ e: AlpsCorridor.Side) -> Float {
        guard e.bank > 0.4 else { return e.bank }
        let hs = [e.h.0, e.h.1, e.h.2, e.h.3, e.h.4]
        var x0: Float = 0.66, y0 = e.bank, y = hs[4]
        for q in 0..<5 {
            let x = e.verge * AlpsCorridor.shares[q]
            if x <= 0.8 { continue }
            if x >= 1.5 { y = y0 + (hs[q] - y0) * max(1.5 - x0, 0) / max(x - x0, 0.01); break }
            x0 = x; y0 = hs[q]
        }
        // (Right under another leg of the road, all the way to it.)
        return min(max(e.bank, y), max(e.bank, e.verge < 1.2 ? 8 : 3.9))
    }

    /// The ground's height above the road `d` metres out from the carriageway's edge, without snow.
    static func ground(_ e: AlpsCorridor.Side, _ d: Float) -> Float {
        if d <= 0.62 { return -0.05 * min(d / 0.4, 1) }
        let wall = head(e)
        let step: Float = e.foot < 0 ? e.foot : (e.bank > 0 ? wall : -0.06)
        var x0: Float = 0.66, y0 = step
        var hs = [e.h.0, e.h.1, e.h.2, e.h.3, e.h.4]
        // Behind a bank's wall the ground starts at its head.
        if e.bank > 0.4 { for q in 0..<5 where e.verge * AlpsCorridor.shares[q] < 1.5 { hs[q] = max(hs[q], wall) } }
        for q in 0..<5 {
            let x = e.verge * AlpsCorridor.shares[q]
            if x <= 0.8 { if q == 4 { return hs[4] }; continue }
            if d <= x { return y0 + (hs[q] - y0) * (d - x0) / max(x - x0, 0.01) }
            x0 = x; y0 = hs[q]
        }
        return hs[4]
    }

    /// Ploughed snow at the road's edge.
    static func banked(_ alt: Float, _ s: Float, _ d: Float, walled: Bool) -> Float {
        let depth = AlpsWeather.bankDepth(alt)
        guard depth > 0.01 else { return 0 }
        let rough = 0.72 + 0.30 * sinf(s * 0.21) * sinf(s * 0.083 + 1) + 0.16 * sinf(s * 0.93 + d * 3) + 0.08 * sinf(s * 2.3)
        let shape = smoothstepF(0.0, 0.75, d) * (1 - 0.72 * smoothstepF(1.1, 3.4, d))
        return depth * rough * shape * (walled ? 0.55 : 1)
    }

    private static let outs: [Float] = [0, 0.15, 0.4, 0.62, 0.66, 1.0, 1.5, 2.3]
    private static let shares: [Float] = [0.45, 0.72, 1]

    private func offsets(_ verge: Float) -> [Float] {
        Self.outs.map { min($0, verge) } + Self.shares.map { max(verge * $0, min(2.3, verge)) }
    }

    /// A point beside the road and its colour: world position without snow, linear colour.
    func colour(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let t = AlpsTile(x: p.x, z: p.z)
        return photos.colour(t)?.at(p.x - t.x0, p.z - t.z0) ?? SIMD3(0.12, 0.13, 0.08)
    }

    struct Meshes {
        var road = AlpsMesh(channels: AlpsTarmac.channels)
        var verge = AlpsMesh(channels: 3)
        var built = AlpsMesh.built()
        var origin = SIMD3<Float>.zero
    }

    /// The road from `s0` to `s1`: whole at `step` 1, plainer for the distance at 4.
    func stretch(_ s0: Int, _ s1: Int, step: Int) -> Meshes {
        var m = Meshes()
        let from = max(s0, first), to = min(s1, count - 1)
        guard to > from else { return m }
        m.origin = stations[(from + to) / 2 - first].p
        let near = step == 1
        var rows: [Int] = Array(stride(from: from, to: to, by: step)); rows.append(to)
        m.road.reserve(rows.count * 9, rows.count * 16)
        m.verge.reserve(rows.count * 24, rows.count * 44)
        // The carriageway.
        AlpsTarmac.mesh(rows.map(tarmac), near: near, origin: m.origin, into: &m.road)
        Self.lip(&m.road, (near ? AlpsTarmac.across : AlpsTarmac.plain).count, onward(to, near), right: true)
        for right in [false, true] { verge(&m, rows, right: right, near: near) }
        for right in [false, true] { edge(&m, from, to, right: right, near: near) }
        gallery(&m, from, to)
        return m
    }

    /// The carriageway at `k`, as its surface needs to know it.
    private func tarmac(_ k: Int) -> AlpsTarmac.Row {
        let c = stations[k - first], a = stations[max(k - 2 - first, 0)].ahead, b = stations[min(k + 2 - first, stations.count - 1)].ahead
        /// The walls that hold the bank up, the parapets, and the banks of snow before them.
        func high(_ right: Bool) -> Float {
            let e = side(k, right: right)
            return max(Self.head(e), e.edge == .wall ? 0.9 : e.edge == .merlon ? 0.4 : 0, AlpsWeather.bankDepth(c.p.y) * 0.5)
        }
        return AlpsTarmac.Row(p: c.p, right: c.right, ahead: c.ahead, half: c.half, s: k, bend: (a.x * b.z - a.z * b.x) / 4,
                              open: corridor.structure(k) == 2 ? 0.45 : 1, walls: SIMD2(high(false), high(true)))
    }

    /// From a stretch's last row to its lip's: on under the next stretch, which may be the lower one of the two.
    private func onward(_ k: Int, _ near: Bool) -> SIMD3<Float> { stations[k - first].ahead * 0.5 - SIMD3(0, near ? 0.03 : 0.2, 0) }

    /// Runs a stretch on a little from the last `n` points put, its last row. Two stretches are two meshes, and here and there a
    /// point of the picture falls between them: it was the sky's, a line of sparks across the tarmac.
    private static func lip(_ m: inout AlpsMesh, _ n: Int, _ by: SIMD3<Float>, right: Bool) {
        let row = UInt32(m.count - n), on = UInt32(m.count)
        for k in 0..<UInt32(n) { m.again(row + k, by: by) }
        for a in 0..<UInt32(n - 1) {
            if right { m.quad(row + a, row + a + 1, on + a + 1, on + a) } else { m.quad(row + a, on + a, on + a + 1, row + a + 1) }
        }
    }

    private func verge(_ m: inout Meshes, _ rows: [Int], right: Bool, near: Bool) {
        let sg: Float = right ? 1 : -1
        // One row more each way, so normals run on from one stretch to the next.
        let step = max(rows.count > 1 ? rows[1] - rows[0] : 1, 1)
        let all = [rows[0] - step] + rows + [rows[rows.count - 1] + step]
        let cols = Self.outs.count + Self.shares.count
        var pos = [SIMD3<Float>](), snow = [Float]()
        let walls = all.map { side($0, right: right).bank > 0.4 }
        pos.reserveCapacity(all.count * cols); snow.reserveCapacity(all.count * cols)
        for k in all {
            let q = min(max(k, first), count - 1), c = stations[q - first], e = side(q, right: right)
            let walled = e.edge != .none
            let far = Self.inside(stations, q - first, right: right)
            for d0 in offsets(e.verge) {
                let d = min(d0, far)
                let y = Self.ground(e, d)
                let sn = Self.banked(c.p.y, Float(q), d, walled: walled) * (corridor.structure(q) == 2 ? 0 : 1) * (d >= e.verge - 0.01 ? 0 : 1)
                var p = c.p + c.right * (sg * (c.half + d)) + SIMD3(0, y - 0.012 * c.half + sn, 0)
                if k != q { p -= c.ahead * Float(q - k) }
                if !near { p.y += 0.1 }
                pos.append(p); snow.append(sn)
            }
        }
        let base = UInt32(m.verge.count)
        for r in 1...rows.count {
            for c in 0..<cols {
                let k = r * cols + c, p = pos[k]
                let a = pos[r * cols + min(c + 1, cols - 1)] - pos[r * cols + max(c - 1, 0)], b = pos[k + cols] - pos[k - cols]
                var n = simd_cross(a, b) * sg
                n = simd_length_squared(n) > 1e-9 ? simd_normalize(n) : SIMD3(0, 1, 0)
                // (Folded over, inside a tight bend.)
                if n.y < 0 { n = -n }
                if n.y < 0.05 { n.y = 0.05; n = simd_normalize(n) }
                // A small bank without a wall is turf, not rock.
                if !walls[r], n.y < 0.8 { n = simd_normalize(n + SIMD3(0, 0.9, 0)) }
                let d = c < Self.outs.count ? Self.outs[c] : 3
                // The shoulder: gravel and dust from the road.
                let dust = walls[r] && d < 0.8 ? 0.85 : 1 - smoothstepF(0.35, 1.3, d)
                let col = colour(p) * (1 - dust) + SIMD3(0.185, 0.170, 0.140) * dust
                m.verge.put(p - m.origin, n, SIMD2(sky.at(p.x, p.z), sky.snow(p.x, p.z)), SIMD2(col.x, col.y), SIMD2(col.z, snow[k]))
            }
        }
        func join(_ a: UInt32, _ a1: UInt32, _ b: UInt32, _ b1: UInt32) { if right { m.verge.quad(a, a1, b1, b) } else { m.verge.quad(a, b, b1, a1) } }
        for r in 0..<(rows.count - 1) {
            for c in 0..<(cols - 1) {
                let a = base + UInt32(r * cols + c), b = a + UInt32(cols)
                join(a, a + 1, b, b + 1)
            }
        }
        Self.lip(&m.verge, cols, onward(rows[rows.count - 1], near), right: right)
        // Its outer edge hangs down like the land's own (`AlpsGround.stitch`): on the slope between two legs of the road their strips
        // meet with little or no land between, and seldom at quite one height.
        let foot = UInt32(m.verge.count)
        for (r, k) in rows.enumerated() { m.verge.again(base + UInt32((r + 1) * cols - 1), by: stations[k - first].right * (sg * 0.25) - SIMD3(0, 2.5, 0)) }
        for r in 0..<UInt32(rows.count - 1) {
            let a = base + (r + 1) * UInt32(cols) - 1
            join(a, foot + r, a + UInt32(cols), foot + r + 1)
        }
    }

    /// Parapets, rails, retaining and bank walls, and snow poles.
    private func edge(_ m: inout Meshes, _ from: Int, _ to: Int, right: Bool, near: Bool) {
        let sg: Float = right ? 1 : -1, o = m.origin
        // A point d out from the carriageway's edge, y over the road, at metres along.
        func at(_ s: Float, _ d: Float, _ y: Float) -> SIMD3<Float> {
            let c = station(s)
            return c.p + c.right * (sg * (c.half + d)) + SIMD3(0, y, 0) - o
        }
        // A wall's length: back and front faces and its top between two distances along.
        func run(_ a: Float, _ b: Float, _ d0: Float, _ d1: Float, _ y0: Float, _ y1: Float, _ stuff: AlpsStuff, _ c: SIMD3<Float>, ends: Bool = true) {
            let q = [at(a, d0, y0), at(b, d0, y0), at(b, d1, y0), at(a, d1, y0)], h = SIMD3<Float>(0, y1 - y0, 0)
            let uv = SIMD2<Float>(a, y0)
            let inside = (q[0] + q[1] + q[2] + q[3]) / 4 + h / 2
            func f(_ p: [SIMD3<Float>]) { m.built.face(p, from: inside, stuff, c, uv0: uv) }
            f([q[0], q[1], q[1] + h, q[0] + h])
            f([q[2], q[3], q[3] + h, q[2] + h])
            f([q[0] + h, q[1] + h, q[2] + h, q[3] + h])
            if ends { f([q[3], q[0], q[0] + h, q[3] + h]); f([q[1], q[2], q[2] + h, q[1] + h]) }
        }
        let piece: Float = near ? 2 : 8
        var s = Float(from)
        while s < Float(to) - 0.01 {
            let t = min(s + piece, Float(to)), k = Int((s + t) / 2), e = side(k, right: right)
            if e.foot < -0.3 {
                // The face of the road's own wall, a little battered, and well into the ground: another wall's head may be below.
                let y0 = side(Int(s), right: right).foot, y1 = side(Int(t), right: right).foot
                let a = at(s, 0.64, 0.02), b = at(t, 0.64, 0.02), c = at(t, 0.64 - y1 * 0.06, min(y1, -0.3) - 2.5), d = at(s, 0.64 - y0 * 0.06, min(y0, -0.3) - 2.5)
                m.built.face([d, c, b, a], from: at((s + t) / 2, 0, -2), .stone, Self.stone, uv0: SIMD2(s, 0))
            }
            if e.bank > 0.4, corridor.structure(k) != 2 {
                let y0 = max(Self.head(side(Int(s), right: right)), 0.4), y1 = max(Self.head(side(Int(t), right: right)), 0.4)
                // It stands in front of the ground's own step (0.62-0.66 m out), leaning on it.
                let a = at(s, 0.46, -0.15), b = at(t, 0.46, -0.15), c = at(t, 0.46 + y1 * 0.035, y1 + 0.06), d = at(s, 0.46 + y0 * 0.035, y0 + 0.06)
                let g = [at(s, 1.0, y0 + 0.08), at(t, 1.0, y1 + 0.08)]
                m.built.face([a, b, c, d], from: at((s + t) / 2, 3, 0.5), .stone, Self.stone * 1.04, uv0: SIMD2(s, 0))
                m.built.face([d, c, g[1], g[0]], from: at((s + t) / 2, 0.8, -3), .stone, Self.stone * 1.1, uv0: SIMD2(s, 0))
            }
            switch e.edge {
            case .wall:
                let bridge = corridor.structure(k) == 1
                run(s, t, 0.18, 0.55, bridge ? -1.1 : -0.3, bridge ? 0.95 : 0.72, .stone, Self.stone * 1.12, ends: false)
            case .merlon:
                run(s, t, 0.17, 0.62, -0.35, 0.20, .stone, Self.stone, ends: false)
                if !near { run(s, s + piece * 0.68, 0.2, 0.6, 0.20, 0.78, .stone, Self.stone) }
            case .rail:
                if near {
                    run(s, t, 0.33, 0.38, 0.45, 0.76, .steel, Self.steel, ends: false)
                } else {
                    run(s, t, 0.33, 0.40, 0.40, 0.76, .steel, Self.steel, ends: false)
                }
            case .none: break
            }
            s = t
        }
        guard near else { return }
        // Merlons 2.05 m long, 0.95 m apart; rail posts every 4 m; snow poles every 24 m.
        var b = (Float(from) / 3).rounded(.up) * 3
        while b < Float(to) {
            if side(Int(b + 1), right: right).edge == .merlon, side(Int(b), right: right).edge == .merlon, side(Int(b + 2), right: right).edge == .merlon {
                let j = sinf(b * 12.9) * 0.03
                run(b, b + 2.05 + j, 0.20, 0.60, 0.18, 0.79 + j, .stone, Self.stone * (1.02 + 2 * j))
            }
            b += 3
        }
        var p = (Float(from) / 4).rounded(.up) * 4
        while p < Float(to) {
            if side(Int(p), right: right).edge == .rail {
                let c = station(p)
                m.built.box(at(p, 0.43, 0.18), c.right * 0.03, SIMD3(0, 0.60, 0), -simd_normalize(SIMD3(c.ahead.x, 0, c.ahead.z)) * 0.05, .steel, Self.steel * 0.9)
            }
            p += 4
        }
        p = (Float(from) / 24).rounded(.up) * 24
        while p < Float(to) {
            let c = station(p)
            if c.p.y > 1980, corridor.structure(Int(p)) == 0 {
                let e = side(Int(p), right: right), d: Float = e.bank > 0 ? 0.30 : 0.80
                let y = max(Self.ground(e, d), -0.4) - 0.3
                for q in 0..<5 {
                    m.built.post(at(p, d, y + Float(q) * 0.56), height: 0.56, radius: 0.034, sides: 6, .paint,
                                 q % 2 == 0 ? SIMD3(0.70, 0.13, 0.02) : SIMD3(0.02, 0.02, 0.02))
                }
            }
            p += 24
        }
    }

    /// Avalanche galleries: a slab on columns, open to the valley.
    private func gallery(_ m: inout Meshes, _ from: Int, _ to: Int) {
        let o = m.origin
        var k = from
        while k < to {
            defer { k += 2 }
            guard corridor.structure(k) == 2 else { continue }
            let a = station(Float(k)), b = station(Float(min(k + 2, count - 1)))
            let y0: Float = 4.7, y1: Float = 5.5
            let p = [a.p - a.right * (a.half + 1.2), a.p + a.right * (a.half + 1.2), b.p + b.right * (b.half + 1.2), b.p - b.right * (b.half + 1.2)].map { $0 - o }
            let l = SIMD3<Float>(0, y0, 0), h = SIMD3<Float>(0, y1, 0), c = Self.concrete, uv = SIMD2<Float>(Float(k), 0)
            let mid = (a.p + b.p) / 2 - o, inside = mid + (l + h) / 2
            m.built.face([p[0] + h, p[1] + h, p[2] + h, p[3] + h], from: inside, .concrete, c, uv0: uv)
            m.built.face([p[0] + l, p[1] + l, p[2] + l, p[3] + l], from: inside, .concrete, c * 0.8, uv0: uv)
            m.built.face([p[1] + l, p[2] + l, p[2] + h, p[1] + h], from: inside, .concrete, c, uv0: uv)
            m.built.face([p[0] + l, p[3] + l, p[3] + h, p[0] + h], from: inside, .concrete, c, uv0: uv)
            for right in [false, true] {
                let e = side(k, right: right), sg: Float = right ? 1 : -1
                if e.bank > 1 {
                    let q0 = a.p + a.right * (sg * (a.half + 0.62)) - o, q1 = b.p + b.right * (sg * (b.half + 0.62)) - o
                    let f = [q0 - SIMD3(0, 0.2, 0), q1 - SIMD3(0, 0.2, 0), q1 + l, q0 + l]
                    m.built.face(f, from: mid + a.right * (sg * 30), .concrete, c * 0.9, uv0: uv)
                } else if k % 6 < 2 {
                    let f = simd_normalize(SIMD3(a.ahead.x, 0, a.ahead.z))
                    m.built.box(a.p + a.right * (sg * (a.half + 0.75)) + SIMD3(0, y0 / 2 - 0.2, 0) - o, a.right * 0.24, SIMD3(0, y0 / 2 + 0.2, 0), -f * 0.3, .concrete, c)
                }
            }
            // The ends of the slab.
            if k == first || corridor.structure(k - 2) != 2 { m.built.face([p[0] + l, p[1] + l, p[1] + h, p[0] + h], from: inside, .concrete, c) }
            if corridor.structure(k + 2) != 2 { m.built.face([p[2] + l, p[3] + l, p[3] + h, p[2] + h], from: inside, .concrete, c) }
        }
    }
}

/// How much of the sky each spot sees (`sky.u8`), how readily it holds snow and how much of it is under trees (`cover.bin`), on
/// the near raster's grid.
struct AlpsSkyView: Sendable {
    let header: CourseFile.RasterHeader
    let bytes: Data
    /// Two planes: snow, 128 its edge, then trees.
    private let cover: [UInt8]

    init(url: URL, cover: URL? = nil, header: CourseFile.RasterHeader) throws {
        if let cover {
            let r = try AlpsReader(cover, magic: "CJAV")
            self.cover = Array(AlpsReader.inflate(r.data.subdata(in: 8..<r.data.count)))
            guard self.cover.count == 2 * header.cols * header.rows else { throw CourseDataError.badRaster(cover.lastPathComponent) }
        } else {
            self.cover = []
        }
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe), d.count == header.cols * header.rows else {
            throw CourseDataError.badRaster(url.lastPathComponent)
        }
        self.header = header
        bytes = d
    }

    func at(_ x: Float, _ z: Float) -> Float {
        let c = Int((Double(x) - header.originEast) / header.cellM), r = Int((header.originNorth + Double(z)) / header.cellM)
        guard c >= 0, r >= 0, c < header.cols, r < header.rows else { return 1 }
        return Float(bytes[bytes.startIndex + r * header.cols + c]) / 255
    }

    /// `AlpsRange`'s snow (0.5 its edge), and the share of the ground that trees stand over; 0 where nothing is known.
    func snow(_ x: Float, _ z: Float) -> Float { plane(0, x, z) }
    func trees(_ x: Float, _ z: Float) -> Float { plane(1, x, z) }

    private func plane(_ k: Int, _ x: Float, _ z: Float) -> Float {
        let fc = Float((Double(x) - header.originEast) / header.cellM) - 0.5, fr = Float((header.originNorth + Double(z)) / header.cellM) - 0.5
        guard !cover.isEmpty, fc >= 0, fr >= 0, fc < Float(header.cols - 1), fr < Float(header.rows - 1) else { return 0 }
        let c = Int(fc), r = Int(fr), tx = fc - Float(c), tz = fr - Float(r), o = (k * header.rows + r) * header.cols + c, w = header.cols
        let a = Float(cover[o]) * (1 - tx) + Float(cover[o + 1]) * tx, b = Float(cover[o + w]) * (1 - tx) + Float(cover[o + w + 1]) * tx
        return (a + (b - a) * tz) / 255
    }
}
