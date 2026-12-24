import Metal
import SceneKit
import UIKit
import simd

/// The houses (`buildings.bin`, baked by stelvio_houses.py), by tile. A house's shell is drawn wherever the house is. What hangs on
/// it comes twice: as single faces from afar, and as real joinery close by, most of it kept in the file as pieces (a beam, a row
/// of balusters, a gutter) that are cut here.
final class AlpsHouses: @unchecked Sendable {
    /// What a face is (`AlpsShaders.houseSurface`; stelvio_houses.py counts them alike).
    enum Kind: Int {
        case wall = 0, window, silled, roof, soffit, beam, shutter, metal, stone, mass, leaf, panel, snow, gravel, rail, door, logs, clock, cloth, garage, sign
    }
    enum Detail { case shell, afar, close }

    private struct Entry { let houses, faces, pieces, at, count: Int }
    private struct House { let at: SIMD3<Float>, cell: Int, faces: [Range<Int>], pieces: Range<Int> }
    /// A tile as it lies in the file, unpacked: `face` and `piece` bytes a record.
    private final class Sheet { let houses: [House], faces, pieces: [UInt8]
        init(houses: [House], faces: [UInt8], pieces: [UInt8]) { self.houses = houses; self.faces = faces; self.pieces = pieces }
    }
    private static let face = 56, piece = 34, unit: Float = 0.0025
    /// The close joinery comes and goes by squares of this many metres, `across` of them a tile.
    static let cell: Float = 80, across = 4

    private let data: Data
    private var entries: [AlpsTile: Entry] = [:]
    /// The squares of each tile that have a house in them.
    private(set) var cells: [AlpsTile: [Int]] = [:]
    /// The inns' names, painted on their walls (`AlpsHouseLooks.names`).
    private(set) var names: [String] = []
    private let lock = NSLock()
    private var open: [(tile: AlpsTile, sheet: Sheet)] = []

    init(url: URL) throws {
        var r = try AlpsReader(url, magic: "CJAB")
        guard r.read(UInt32.self) == 2 else { throw CourseDataError.badRaster(url.lastPathComponent) }
        let n = Int(r.read(UInt32.self)), named = Int(r.read(UInt32.self))
        for _ in 0..<named {
            let k = Int(r.read(UInt8.self))
            names.append(String(decoding: r.data[r.at..<(r.at + k)], as: UTF8.self))
            r.at += k
        }
        let body = r.at + n * 26
        for _ in 0..<n {
            let t = AlpsTile(i: Int(r.read(Int16.self)), j: Int(r.read(Int16.self))), squares = r.read(UInt16.self)
            let c = (0..<5).map { _ in Int(r.read(UInt32.self)) }
            entries[t] = Entry(houses: c[0], faces: c[1], pieces: c[2], at: body + c[3], count: c[4])
            cells[t] = (0..<16).filter { squares >> $0 & 1 == 1 }
        }
        data = r.data
    }

    var tiles: [AlpsTile] { Array(entries.keys) }

    /// How far a place lies from a tile's square, counted by rows from its north-west corner.
    static func distance(_ t: AlpsTile, _ c: Int, _ x: Float, _ z: Float) -> Float {
        let x0 = t.x0 + Float(c % across) * cell, z0 = t.z0 + Float(c / across) * cell
        return simd_length(SIMD2(max(x0 - x, x - x0 - cell, 0), max(z0 - z, z - z0 - cell, 0)))
    }

    private func sheet(_ t: AlpsTile) -> Sheet? {
        guard let e = entries[t] else { return nil }
        lock.lock()
        let hit = open.first { $0.tile == t }?.sheet
        lock.unlock()
        if let hit { return hit }
        let raw = AlpsReader.inflate(data.subdata(in: e.at..<(e.at + e.count))), headed = e.houses * 22
        guard raw.count == headed + e.faces * Self.face + e.pieces * Self.piece else { return nil }
        var houses: [House] = [], f = 0, p = 0
        raw.withUnsafeBytes { b in
            for k in 0..<e.houses {
                func float(_ o: Int) -> Float { b.loadUnaligned(fromByteOffset: k * 22 + o, as: Float.self) }
                func count(_ o: Int) -> Int { Int(b.loadUnaligned(fromByteOffset: k * 22 + o, as: UInt16.self)) }
                var faces: [Range<Int>] = []
                for q in 0..<3 { faces.append(f..<(f + count(14 + 2 * q))); f = faces[q].upperBound }
                houses.append(House(at: SIMD3(float(0), float(4), float(8)), cell: Int(b[k * 22 + 12]), faces: faces, pieces: p..<(p + count(20))))
                p += count(20)
            }
        }
        guard f == e.faces, p == e.pieces else { return nil }
        let new = Sheet(houses: houses, faces: Self.records(raw, headed, e.faces, Self.face), pieces: Self.records(raw, headed + e.faces * Self.face, e.pieces, Self.piece))
        lock.lock()
        open.append((t, new))
        if open.count > 6 { open.removeFirst() }
        lock.unlock()
        return new
    }

    /// Records stand byte plane by byte plane, each the difference from the one before.
    private static func records(_ raw: Data, _ start: Int, _ n: Int, _ size: Int) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: n * size) { out, count in
            raw.withUnsafeBytes { p in
                for b in 0..<size {
                    var v: UInt8 = 0
                    for k in 0..<n { v &+= p[start + b * n + k]; out[k * size + b] = v }
                }
            }
            count = n * size
        }
    }

    /// A tile's houses, or those of one of its squares, from its north-west corner and `base`.
    func mesh(_ t: AlpsTile, _ detail: Detail, cell: Int? = nil) -> (mesh: AlpsMesh, base: Float)? {
        guard let sheet = sheet(t), let base = sheet.houses.map(\.at.y).min() else { return nil }
        var m = AlpsMesh(channels: 4)
        let some = sheet.houses.filter { cell == nil || $0.cell == cell }, q = detail == .shell ? 0 : detail == .afar ? 1 : 2
        let n = some.reduce(0) { $0 + $1.faces[q].count }
        m.reserve(n * 4, n * 2)
        for h in some {
            let at = h.at - SIMD3(0, base, 0)
            sheet.faces.withUnsafeBytes { for k in h.faces[q] { Self.put($0, k * Self.face, at, into: &m) } }
            if detail == .close { sheet.pieces.withUnsafeBytes { for k in h.pieces { AlpsJoiner(at: at, $0, k * Self.piece).cut(into: &m) } } }
        }
        return m.isEmpty ? nil : (m, base)
    }

    /// (Corners, and what their uv differs by from plain metres along and up the face, stand as steps from corner to corner.)
    private static func put(_ b: UnsafeRawBufferPointer, _ o: Int, _ at: SIMD3<Float>, into m: inout AlpsMesh) {
        func i16(_ q: Int) -> Int16 { b.loadUnaligned(fromByteOffset: o + q, as: Int16.self) }
        func u16(_ q: Int) -> Float { Float(b.loadUnaligned(fromByteOffset: o + q, as: UInt16.self)) }
        func three(_ c: Int) -> SIMD3<Int16> { SIMD3(i16(c * 6), i16(c * 6 + 2), i16(c * 6 + 4)) }
        func byte(_ q: Int) -> (UInt8, UInt8, UInt8, UInt8) {
            let one = b[o + q], two = one &+ b[o + q + 1], three = two &+ b[o + q + 2]
            return (one, two, three, one &+ three &- two &+ b[o + q + 3])
        }
        let c0 = three(0), c1 = c0 &+ three(1), c2 = c1 &+ three(2), c3 = c0 &+ c2 &- c1 &+ three(3)
        let p = (SIMD3<Float>(c0) * unit, SIMD3<Float>(c1) * unit, SIMD3<Float>(c2) * unit, SIMD3<Float>(c3) * unit)
        var n = simd_cross(p.1 - p.0, p.2 - p.0)
        let other = simd_cross(p.2 - p.0, p.3 - p.0)
        if simd_length_squared(other) > simd_length_squared(n) { n = other }
        n = simd_length_squared(n) > 1e-12 ? simd_normalize(n) : SIMD3(0, 1, 0)
        let t = abs(n.y) < 0.97 ? simd_normalize(SIMD3(n.z, 0, -n.x)) : SIMD3(1, 0, 0), up = simd_cross(n, t)
        let look = SIMD2(u16(48), u16(50)), more = SIMD2(u16(52), u16(54)), ground = byte(40), shelter = byte(44), rest = SIMD2(i16(24), i16(26))
        func put(_ c: Int, _ p: SIMD3<Float>, _ g: UInt8, _ s: UInt8) -> UInt32 {
            let r = c == 0 ? rest : rest &+ SIMD2(i16(24 + c * 4), i16(26 + c * 4))
            return m.put(at + p, n, SIMD2(simd_dot(p, t), simd_dot(p, up)) + SIMD2<Float>(r) * 0.005, look, more, SIMD2(Float(g) * 0.05 - 1, Float(s) * 0.05))
        }
        let i = (put(0, p.0, ground.0, shelter.0), put(1, p.1, ground.1, shelter.1), put(2, p.2, ground.2, shelter.2), put(3, p.3, ground.3, shelter.3))
        m.tri(i.0, i.1, i.2)
        if c2 != c3 { m.tri(i.0, i.2, i.3) }
    }
}

/// Cuts one of the file's pieces, as often as it is wanted.
private struct AlpsJoiner {
    enum Form: Int { case box = 0, bar, gutter, sawn, turned, trough, slab }

    let form: Form, ends: Bool, count: Int
    let a, d, step, side: SIMD3<Float>, w, h, shade: Float
    let kind: Int, seed: Int, colour: SIMD2<Float>, blue: Float, aux: Int
    let layer: Int

    init(at: SIMD3<Float>, _ b: UnsafeRawBufferPointer, _ o: Int) {
        func i16(_ q: Int) -> Float { Float(b.loadUnaligned(fromByteOffset: o + q, as: Int16.self)) * 0.0025 }
        func u16(_ q: Int) -> Int { Int(b.loadUnaligned(fromByteOffset: o + q, as: UInt16.self)) }
        func i8(_ q: Int) -> Float { Float(b.loadUnaligned(fromByteOffset: o + q, as: Int8.self)) / 127 }
        a = at + SIMD3(i16(0), i16(2), i16(4)); d = SIMD3(i16(6), i16(8), i16(10)); step = SIMD3(i16(12), i16(14), i16(16))
        side = SIMD3(i8(18), i8(19), i8(20)); shade = Float(b[o + 21]) / 255
        w = Float(u16(22)) / 1000; h = Float(u16(24)) / 1000
        count = Int(b[o + 26]); form = Form(rawValue: Int(b[o + 27] & 15)) ?? .box; ends = b[o + 27] & 16 == 0
        let k = u16(28)
        kind = k & 31; layer = k >> 5 & 15; seed = k >> 9
        colour = SIMD2(Float(u16(30)), 0); blue = Float(u16(32) & 255); aux = u16(32) >> 8
    }

    func cut(into m: inout AlpsMesh) {
        let length = simd_length(d)
        guard length > 0.001, count > 0 else { return }
        // Along the piece, across it, and the third way: x × y = z.
        let y = d / length, x = simd_normalize(side - y * simd_dot(side, y)), z = simd_cross(x, y)
        for k in 0..<count {
            let o = a + (count > 1 ? step * (Float(k) / Float(count - 1)) : .zero), s = (seed + k * 37) & 127
            switch form {
            case .box: prism(&m, o, x, y, z, length, [(w / 2, h / 2)], seed: s)
            case .bar: round(&m, o, x, y, z, length, sides: w < 0.03 ? 5 : w < 0.2 ? 8 : 14)
            case .gutter: gutter(&m, o, x, y, length)
            case .sawn: sawn(&m, o, x, y, z, length, seed: s)
            case .turned: turned(&m, o, x, y, z, length, seed: s)
            case .trough: trough(&m, o, x, y, z, length)
            case .slab: slab(&m, o, x, y, z, length)
            }
        }
    }

    /// Kind, scan and number; red and green; blue and the kind's own figure; how much of the weather reaches it.
    @discardableResult
    private func quad(_ m: inout AlpsMesh, _ p: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), _ n: SIMD3<Float>, _ uv: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>),
                      kind k: Int? = nil, layer l: Int? = nil, seed s: Int, pack: Float = 0, sheltered: Float? = nil) -> UInt32 {
        let look = SIMD2(Float((k ?? kind) + 32 * (l ?? layer) + 512 * s), colour.x), more = SIMD2(blue + 256 * Float(aux), pack)
        // (`shade` 1: out in the open.)
        let lie = SIMD2<Float>(3, sheltered ?? (shade >= 0.99 ? 12 : 1.7 * shade))
        let i = (m.put(p.0, n, uv.0, look, more, lie), m.put(p.1, n, uv.1, look, more, lie), m.put(p.2, n, uv.2, look, more, lie), m.put(p.3, n, uv.3, look, more, lie))
        m.quad(i.0, i.1, i.2, i.3)
        return i.0
    }

    /// A four-sided bar; `at` its half widths, from one end to the other.
    private func prism(_ m: inout AlpsMesh, _ o: SIMD3<Float>, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, _ l: Float, _ at: [(Float, Float)], seed s: Int) {
        let (hw, hh) = at[0]
        for (n, r, out, half) in [(z, x, hh, hw), (-z, -x, hh, hw), (x, -z, hw, hh), (-x, z, hw, hh)] {
            let c = o + n * out
            quad(&m, (c - r * half, c + r * half, c + r * half + y * l, c - r * half + y * l), n,
                 (SIMD2(-half, 0), SIMD2(half, 0), SIMD2(half, l), SIMD2(-half, l)), seed: s)
        }
        guard ends else { return }
        for (n, c) in [(y, o + y * l), (-y, o)] {
            let r = n == y ? x : -x
            quad(&m, (c - r * hw + z * hh, c + r * hw + z * hh, c + r * hw - z * hh, c - r * hw - z * hh), n, (SIMD2(-hw, -hh), SIMD2(hw, -hh), SIMD2(hw, hh), SIMD2(-hw, hh)), seed: s)
        }
    }

    private func round(_ m: inout AlpsMesh, _ o: SIMD3<Float>, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, _ l: Float, sides: Int) {
        let look = SIMD2(Float(kind + 32 * layer + 512 * seed), colour.x), more = SIMD2(blue + 256 * Float(aux), 0), lie = SIMD2<Float>(3, 12)
        for k in 0..<sides {
            let a = Float(k) / Float(sides) * 2 * .pi, b = Float(k + 1) / Float(sides) * 2 * .pi
            let p = x * cosf(a) + z * sinf(a), q = x * cosf(b) + z * sinf(b), u0 = a * w, u1 = b * w
            let i = (m.put(o + q * w, q, SIMD2(u1, 0), look, more, lie), m.put(o + p * w, p, SIMD2(u0, 0), look, more, lie),
                     m.put(o + p * w + y * l, p, SIMD2(u0, l), look, more, lie), m.put(o + q * w + y * l, q, SIMD2(u1, l), look, more, lie))
            m.quad(i.0, i.1, i.2, i.3)
            guard ends else { continue }
            let t = (m.put(o + y * l, y, .zero, look, more, lie), m.put(o + y * l + q * w, y, q2(b), look, more, lie), m.put(o + y * l + p * w, y, q2(a), look, more, lie))
            m.tri(t.0, t.1, t.2)
        }
        func q2(_ a: Float) -> SIMD2<Float> { SIMD2(cosf(a), sinf(a)) * w }
    }

    /// Half a pipe, open above: `side` points away from the house.
    private func gutter(_ m: inout AlpsMesh, _ o: SIMD3<Float>, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ l: Float) {
        let up = SIMD3<Float>(0, 1, 0), look = SIMD2(Float(kind + 32 * layer + 512 * seed), colour.x), more = SIMD2(blue + 256 * Float(aux), 0), n = 5
        for k in 0..<n {
            let a = Float(k) / Float(n) * .pi, b = Float(k + 1) / Float(n) * .pi
            let p = x * cosf(a) - up * sinf(a), q = x * cosf(b) - up * sinf(b)
            for (s, r) in [(Float(1), w), (-1, w - 0.004)] {
                let i = (m.put(o + p * r, p * s, SIMD2(0, a * r), look, more, SIMD2(3, s > 0 ? 12 : 0.6)), m.put(o + q * r, q * s, SIMD2(0, b * r), look, more, SIMD2(3, s > 0 ? 12 : 0.6)),
                         m.put(o + q * r + y * l, q * s, SIMD2(l, b * r), look, more, SIMD2(3, s > 0 ? 12 : 0.6)), m.put(o + p * r + y * l, p * s, SIMD2(l, a * r), look, more, SIMD2(3, s > 0 ? 12 : 0.6)))
                if (simd_dot(simd_cross(q - p, y), p) > 0) == (s > 0) { m.quad(i.0, i.1, i.2, i.3) } else { m.quad(i.3, i.2, i.1, i.0) }
            }
        }
    }

    /// A baluster sawn from a board: full at head and foot, cut away in curves between.
    private func sawn(_ m: inout AlpsMesh, _ o: SIMD3<Float>, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, _ l: Float, seed s: Int) {
        let at: [(Float, Float)] = [(0, 1), (0.14, 1), (0.24, 0.56), (0.36, 0.86), (0.50, 0.50), (0.64, 0.86), (0.76, 0.56), (0.86, 1), (1, 1)], half = w / 2, t = h / 2
        for (p, q) in zip(at, at.dropFirst()) {
            let r0 = half * p.1, r1 = half * q.1, y0 = o + y * (l * p.0), y1 = o + y * (l * q.0)
            for (n, r) in [(z, x), (-z, -x)] {
                quad(&m, (y0 - r * r0 + n * t, y0 + r * r0 + n * t, y1 + r * r1 + n * t, y1 - r * r1 + n * t), n, (SIMD2(-r0, l * p.0), SIMD2(r0, l * p.0), SIMD2(r1, l * q.0), SIMD2(-r1, l * q.0)), seed: s)
            }
            for f in [x, -x] {
                let r = f == x ? -z : z, lean = simd_normalize(f - y * ((r1 - r0) / max(l * (q.0 - p.0), 1e-3)))
                quad(&m, (y0 + f * r0 - r * t, y0 + f * r0 + r * t, y1 + f * r1 + r * t, y1 + f * r1 - r * t), lean, (SIMD2(-t, l * p.0), SIMD2(t, l * p.0), SIMD2(t, l * q.0), SIMD2(-t, l * q.0)), seed: s)
            }
        }
    }

    /// One turned on the lathe, six-sided.
    private func turned(_ m: inout AlpsMesh, _ o: SIMD3<Float>, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, _ l: Float, seed s: Int) {
        let at: [(Float, Float)] = [(0, 0.9), (0.10, 0.9), (0.13, 0.5), (0.34, 1), (0.48, 0.55), (0.52, 0.8), (0.56, 0.55), (0.88, 0.62), (0.90, 0.9), (1, 0.9)], half = w / 2, sides = 6
        let look = SIMD2(Float(kind + 32 * layer + 512 * s), colour.x), more = SIMD2(blue + 256 * Float(aux), 0), lie = SIMD2<Float>(3, 12)
        var ring: [UInt32] = []
        for (j, p) in at.enumerated() {
            let before = at[max(j - 1, 0)], after = at[min(j + 1, at.count - 1)], lean = (after.1 - before.1) * half / max((after.0 - before.0) * l, 1e-3)
            var next: [UInt32] = []
            for k in 0...sides {
                let a = Float(k) / Float(sides) * 2 * .pi, r = x * cosf(a) + z * sinf(a)
                next.append(m.put(o + y * (l * p.0) + r * (half * p.1), simd_normalize(r - y * lean), SIMD2(a * half, l * p.0), look, more, lie))
            }
            if j > 0 { for k in 0..<sides { m.quad(ring[k + 1], ring[k], next[k], next[k + 1]) } }
            ring = next
        }
    }

    /// A trough and the geraniums in it: leaves that overflow it, and heads of flowers over them. `side` points off the wall.
    private func trough(_ m: inout AlpsMesh, _ o: SIMD3<Float>, _ out: SIMD3<Float>, _ along: SIMD3<Float>, _ z: SIMD3<Float>, _ l: Float) {
        let up = SIMD3<Float>(0, 1, 0), box = AlpsJoiner(self, kind: AlpsHouses.Kind.mass.rawValue)
        box.prism(&m, o + up * (h * 0.32), out, along, z, l, [(w / 2, h * 0.32)], seed: seed)
        var r = WorldRandom(seed: UInt64(seed * 7919 + Int(abs(o.x) * 40) + 1))
        /// A leaf or a head of flowers (`layer` 0, 2), its outline cut by the shader; seen from both sides.
        func leaf(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ size: Float, _ layer: Int) {
            let t = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? up : out)), b = simd_cross(n, t), a = r.range(0, 6.28), u = (t * cosf(a) + b * sinf(a)) * size, v = simd_cross(n, u)
            // Lit as the round mass it belongs to, more than as itself.
            let round = simd_normalize(n * 0.7 + simd_normalize(p - (o + along * simd_dot(p - o, along)) + up * 0.05))
            quad(&m, (p - u - v, p + u - v, p + u + v, p - u + v), round, (SIMD2(-1, -1), SIMD2(1, -1), SIMD2(1, 1), SIMD2(-1, 1)), layer: layer, seed: Int(r.unit() * 128),
                 sheltered: layer == 0 ? 0.4 + 5 * simd_clamp(simd_dot(p - o, up) / 0.35, 0, 1) : 12)
        }
        // In clumps, a plant every hand or so, more of them here than there.
        let n = Int(l * 280)
        for k in 0..<n {
            let bloom = k % 3 == 0, a = r.range(-0.7, 1.9), full = 0.72 + 0.28 * sinf(Float(k) / Float(n) * l * 21 + Float(seed)), reach = r.range(0.45, 1) * (bloom ? 0.20 : 0.17) * full
            let dir = out * sinf(a) + up * cosf(a), p = o + along * (Float(k) / Float(n) * l * 0.98 + r.range(-0.02, 0.02)) + up * (h * 0.60) + dir * reach + up * (a > 1.2 ? -0.07 : 0.03)
            leaf(p, simd_normalize(dir + SIMD3(r.range(-0.7, 0.7), r.range(-0.3, 0.7), r.range(-0.7, 0.7))), bloom ? r.range(0.024, 0.044) : r.range(0.026, 0.046), bloom ? 2 : 0)
        }
    }

    /// A shutter's leaf, hung flat on the wall: from its lower left corner, `side` along the wall to the right.
    private func slab(_ m: inout AlpsMesh, _ o: SIMD3<Float>, _ x: SIMD3<Float>, _ y: SIMD3<Float>, _ z: SIMD3<Float>, _ l: Float) {
        let pack = Float(Int((w / 0.02).rounded()) + 128 * Int((l / 0.02).rounded())), r = x * w, u = y * l, t = z * h
        quad(&m, (o + t, o + r + t, o + r + u + t, o + u + t), z, (.zero, SIMD2(w, 0), SIMD2(w, l), SIMD2(0, l)), seed: seed, pack: pack)
        let edge = AlpsJoiner(self, kind: AlpsHouses.Kind.beam.rawValue)
        edge.quad(&m, (o, o + t, o + t + u, o + u), -x, (.zero, SIMD2(h, 0), SIMD2(h, l), SIMD2(0, l)), seed: seed)
        edge.quad(&m, (o + r + t, o + r, o + r + u, o + r + u + t), x, (.zero, SIMD2(h, 0), SIMD2(h, l), SIMD2(0, l)), seed: seed)
        edge.quad(&m, (o + u + t, o + u + r + t, o + u + r, o + u), y, (.zero, SIMD2(0, w), SIMD2(h, w), SIMD2(h, 0)), seed: seed)
        edge.quad(&m, (o, o + r, o + r + t, o + t), -y, (.zero, SIMD2(0, w), SIMD2(h, w), SIMD2(h, 0)), seed: seed)
    }

    /// The same piece in another stuff.
    private init(_ q: AlpsJoiner, kind: Int) {
        (form, ends, count, a, d, step, side) = (q.form, q.ends, q.count, q.a, q.d, q.step, q.side)
        (w, h, shade, self.kind, seed, colour, blue, aux, layer) = (q.w, q.h, q.shade, kind, q.seed, q.colour, q.blue, 0, q.layer)
    }
}

/// The houses' materials: the shell's, and those of what hangs on it, which give way to one another by the distance.
struct AlpsHouseLooks {
    let shell, afar, close: SCNMaterial

    /// Fails when a texture won't load.
    init?(names: [String], textures: WorldTextures, device: MTLDevice, make: () -> SCNMaterial, shared: [(String, MTLTexture)], reach: (close: Float, trim: Float), skip: Int) {
        guard let queue = device.makeCommandQueue(),
              let walls = Self.stack(["plaster", "stucco", "render", "boards", "planks", "joinery"].map { "cj_house_\($0)" }, 1024 >> skip, textures, queue, last: Self.letters(names)),
              let roofs = Self.stack(["slate", "shingle", "flat", "roman"].map { "cj_house_\($0)" }, 512 >> skip, textures, queue),
              let colours = Self.sheet("cj_house_colour", columns: 4, layers: 10, textures, queue) else { return nil }
        func one(_ surface: String) -> SCNMaterial {
            let m = make()
            m.isDoubleSided = false
            // (Without a colour of its own SceneKit would leave the glow, the windows' mirroring, out of the sum.)
            m.emission.contents = UIColor(white: 0.01, alpha: 1)
            m.shaderModifiers = AlpsShaders.lit([.geometry: AlpsShaders.houseGeometry, .surface: surface, .fragment: AlpsShaders.fragment])
            for (k, t) in shared + [("houseTex", walls), ("roofTex", roofs), ("houseColour", colours)] {
                let p = SCNMaterialProperty(contents: t)
                p.wrapS = .repeat; p.wrapT = .repeat; p.mipFilter = .linear
                m.setValue(p, forKey: k)
            }
            return m
        }
        func trim(_ from: Float, _ to: Float) -> SCNMaterial {
            let m = one(AlpsShaders.houseTrim)
            m.setValue(NSNumber(value: from), forKey: "reachNear")
            m.setValue(NSNumber(value: to), forKey: "reachFar")
            return m
        }
        shell = one(AlpsShaders.houseSurface)
        afar = trim(reach.close, reach.trim)
        close = trim(-1, reach.close)
        // (Leaves and flowers have but one face each.)
        close.isDoubleSided = true
    }

    var all: [SCNMaterial] { [shell, afar, close] }

    /// Pictures of one size as the layers of one texture, which SceneKit counts as one of the eight a material may have.
    private static func stack(_ names: [String], _ side: Int, _ textures: WorldTextures, _ queue: MTLCommandQueue, last: UIImage? = nil) -> MTLTexture? {
        array(side, names.count + (last == nil ? 0 : 1), srgb: false, queue) { k in
            guard let image = (k < names.count ? textures.image(names[k]) : last)?.cgImage else { return nil }
            return (image, CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    /// The inns' names, white on black, two to a row and sixteen rows: a layer of its own after the walls' scans.
    private static func letters(_ names: [String]) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: CGSize(width: 1024, height: 1024), format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
            for (k, name) in names.enumerated() where k < 32 {
                let font = UIFont(name: ["Copperplate-Bold", "Georgia-Bold", "Futura-Medium"][k % 3], size: 60) ?? .systemFont(ofSize: 60, weight: .semibold)
                let text = NSAttributedString(string: k % 3 == 1 ? name : name.uppercased(), attributes: [.font: font, .foregroundColor: UIColor.white]), size = text.size()
                // (Drawn to fill its strip: the wall's face has the length the words need.)
                ctx.cgContext.saveGState()
                ctx.cgContext.translateBy(x: CGFloat(k % 2) * 512 + 6, y: CGFloat(k / 2) * 64 + 2)
                ctx.cgContext.scaleBy(x: 500 / max(size.width, 1), y: 60 / max(size.height, 1))
                text.draw(at: .zero)
                ctx.cgContext.restoreGState()
            }
        }
    }

    /// One picture of square fields, a layer each, row by row.
    private static func sheet(_ name: String, columns: Int, layers: Int, _ textures: WorldTextures, _ queue: MTLCommandQueue) -> MTLTexture? {
        guard let image = textures.image(name)?.cgImage else { return nil }
        let side = image.width / columns, rows = image.height / side
        return array(side, layers, srgb: true, queue) { k in
            // (Core Graphics counts from the bottom.)
            (image, CGRect(x: -(k % columns) * side, y: -(rows - 1 - k / columns) * side, width: image.width, height: image.height))
        }
    }

    private static func array(_ side: Int, _ layers: Int, srgb: Bool, _ queue: MTLCommandQueue, _ picture: (Int) -> (CGImage, CGRect)?) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: srgb ? .rgba8Unorm_srgb : .rgba8Unorm, width: side, height: side, mipmapped: true)
        d.textureType = .type2DArray
        d.arrayLength = layers
        d.usage = .shaderRead
        guard let out = queue.device.makeTexture(descriptor: d) else { return nil }
        for k in 0..<layers {
            guard let (image, frame) = picture(k),
                  // (In the picture's own colour space, so that nothing converts the figures in it.)
                  let c = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            c.interpolationQuality = .high
            c.draw(image, in: frame)
            guard let px = c.data else { return nil }
            out.replace(region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0, slice: k, withBytes: px, bytesPerRow: side * 4, bytesPerImage: side * side * 4)
        }
        guard let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: out)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return cmd.status == .completed ? out : nil
    }
}
