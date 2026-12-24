import Metal
import simd

/// The mountains seen from the road (`alps.range`, stelvio_range.py): a mesh with its points where the land bends, in squares
/// of 1280 m, and pictures of its colour, the way it faces, its snow, and the sun and sky that reach it.
///
/// Every point of the mesh stands on a grid of 5 m. A square is two right-angled triangles to each 320 m, halved wherever the
/// file has a point at the middle of their long side, and halved again: so the points alone say what the triangles are, and
/// squares meet without a crack.
final class AlpsRange: @unchecked Sendable {
    /// A picture's own ground, metres from its north-west corner, without the rim it has of its neighbours'.
    private struct Picture { let x0, z0, size: Float }
    private struct Entry { let base: Float, count: Int, at: Int, bytes: Int, pictures: [Int] }
    /// `rank` 0 no point, 1 only near by, 2 from afar as well.
    private struct Points { let rank: [UInt8], height: [Float] }

    /// Points along a square's side, less one, and metres between them.
    private static let side = 256, step: Float = 5
    static let edge: Float = 1280
    /// Points across a picture's own ground, and across its rim (`PX` and `RIM` in stelvio_range.py).
    private static let across: Float = 256, rim: Float = 8

    private let data: Data
    private var entries: [AlpsGround.Square: Entry] = [:]
    private let pictures: [Picture]
    /// The squares of 5120 m that have some of it.
    private var parents: Set<AlpsGround.Square> = []
    private let lock = NSLock()
    private var cache: [AlpsGround.Square: Points] = [:]
    private var order: [AlpsGround.Square] = []

    init(url: URL) throws {
        var r = try AlpsReader(url, magic: "CJAR")
        guard r.read(UInt32.self) == 1 else { throw CourseDataError.badRaster(url.lastPathComponent) }
        let n = Int(r.read(UInt32.self)), m = Int(r.read(UInt32.self))
        let body = r.at + n * 28 + m * 6
        for _ in 0..<n {
            let q = AlpsGround.Square(level: 1, i: Int(r.read(Int16.self)), j: Int(r.read(Int16.self)))
            let base = r.read(Float.self), count = Int(r.read(UInt32.self)), at = Int(r.read(UInt32.self)), bytes = Int(r.read(UInt32.self))
            entries[q] = Entry(base: base, count: count, at: body + at, bytes: bytes, pictures: (0..<4).map { _ in Int(r.read(UInt16.self)) })
            parents.insert(AlpsGround.Square(level: 2, i: q.i >> 2, j: q.j >> 2))
        }
        pictures = (0..<m).map { _ in
            let i = Float(r.read(Int16.self)), j = Float(r.read(Int16.self)), size = Float(r.read(UInt16.self))
            return Picture(x0: i * 640, z0: -(j + size) * 640, size: size * 640)
        }
        data = r.data
    }

    var squares: [AlpsGround.Square] { Array(entries.keys) }

    private static func whole(_ q: AlpsGround.Square) -> AlpsGround.Square {
        q.level == 1 ? q : AlpsGround.Square(level: 1, i: q.i >> 2, j: q.j >> 2)
    }

    /// Whether a square is drawn from here, or, one of 5120 m, has smaller ones within it that are.
    func has(_ q: AlpsGround.Square) -> Bool { q.level < 2 ? entries[Self.whole(q)] != nil : parents.contains(q) }

    private func points(_ q: AlpsGround.Square) -> Points? {
        lock.lock()
        if let p = cache[q] { lock.unlock(); return p }
        lock.unlock()
        guard let e = entries[q] else { return nil }
        let raw = AlpsReader.inflate(data.subdata(in: e.at..<(e.at + e.bytes)))
        let w = Self.side + 1, n = w * w
        guard raw.count == n + 3 * e.count else { return nil }
        var height = [Float](repeating: 0, count: n)
        raw.withUnsafeBytes { p in
            var k = 0, v: Int32 = 0
            for o in 0..<n where p[o] > 0 {
                let z = UInt32(p[n + k]) | UInt32(p[n + e.count + k]) << 8 | UInt32(p[n + 2 * e.count + k]) << 16
                v += Int32(bitPattern: z >> 1) ^ -Int32(bitPattern: z & 1)
                height[o] = e.base + Float(v) / 20
                k += 1
            }
        }
        let out = Points(rank: Array(raw[0..<n]), height: height)
        lock.lock()
        if cache[q] == nil { cache[q] = out; order.append(q) }
        while order.count > 24 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return out
    }

    /// The mesh of a square of 1280 m, as it serves from afar, or of one of 320 m within it, finer if `fine`. Channel 0: the
    /// place in its picture; 1: which picture, and metres to one of its points.
    func mesh(_ q: AlpsGround.Square, fine: Bool) -> (mesh: AlpsMesh, base: Float)? {
        let whole = Self.whole(q)
        guard let e = entries[whole], let p = points(whole) else { return nil }
        let w = Self.side + 1, least: UInt8 = q.level == 1 || !fine ? 2 : 1
        let span = q.level == 1 ? Self.side : Self.side / 4
        let r0 = q.level == 1 ? 0 : (3 - (q.j - whole.j * 4)) * span, c0 = q.level == 1 ? 0 : (q.i - whole.i * 4) * span
        let block = q.level == 1 ? span / 2 : span
        var m = AlpsMesh(channels: 2), base = Float.greatestFiniteMagnitude
        for r in r0...(r0 + span) { for c in c0...(c0 + span) where p.rank[r * w + c] >= least { base = min(base, p.height[r * w + c]) } }
        // (The woods' roof stands well over the ground where the road's own tiles take over.)
        let drop: Float = 42
        var ids = [Int32](repeating: -1, count: w * w)

        // (Which way it faces is in the pictures; SceneKit wants something here.)
        let up = SIMD3<Float>(0, 1, 0)
        for br in stride(from: r0, to: r0 + span, by: block) {
            for bc in stride(from: c0, to: c0 + span, by: block) {
                // Each part has one picture, and its own points along the edges it shares.
                let k = e.pictures[(br >= Self.side / 2 ? 2 : 0) + (bc >= Self.side / 2 ? 1 : 0)], a = pictures[k]
                let look = SIMD2(Float(k), a.size / Self.across)
                for r in br...(br + block) { for c in bc...(bc + block) { ids[r * w + c] = -1 } }
                func place(_ r: Int, _ c: Int) -> (p: SIMD3<Float>, uv: SIMD2<Float>) {
                    let x = Float(c) * Self.step, z = Float(r) * Self.step
                    let u = SIMD2(whole.x0 + x - a.x0, whole.z0 + z - a.z0) / a.size
                    return (SIMD3(x - Float(c0) * Self.step, p.height[r * w + c] - base, z - Float(r0) * Self.step), (u * Self.across + Self.rim) / (Self.across + 2 * Self.rim))
                }
                func id(_ r: Int, _ c: Int) -> UInt32 {
                    let o = r * w + c
                    if ids[o] >= 0 { return UInt32(ids[o]) }
                    let v = place(r, c), i = m.put(v.p, up, v.uv, look)
                    ids[o] = Int32(i)
                    return i
                }
                /// A skirt under an edge on the square's rim, against coarser and finer neighbours.
                func skirt(_ a: SIMD2<Int>, _ b: SIMD2<Int>) {
                    guard (a.x == b.x && (a.x == r0 || a.x == r0 + span)) || (a.y == b.y && (a.y == c0 || a.y == c0 + span)) else { return }
                    let u = place(a.x, a.y), v = place(b.x, b.y), down = SIMD3<Float>(0, drop, 0)
                    let i = m.put(u.p - down, up, u.uv, look), j = m.put(v.p - down, up, v.uv, look)
                    m.quad(id(a.x, a.y), i, j, id(b.x, b.y))
                }
                /// The triangle with its right angle at `t`, front side up in the order given, and its long side from `a` to `b`.
                func halve(_ t: SIMD2<Int>, _ a: SIMD2<Int>, _ b: SIMD2<Int>) {
                    let mid = SIMD2((a.x + b.x) / 2, (a.y + b.y) / 2)
                    if max(abs(a.x - b.x), abs(a.y - b.y)) > 1, p.rank[mid.x * w + mid.y] >= least {
                        halve(mid, t, a); halve(mid, b, t)
                        return
                    }
                    m.tri(id(t.x, t.y), id(a.x, a.y), id(b.x, b.y))
                    skirt(t, a); skirt(a, b); skirt(b, t)
                }
                // The long side runs from the corner where four such parts meet at the middle of a larger square to the one across.
                let nw = SIMD2(br, bc), ne = SIMD2(br, bc + block), sw = SIMD2(br + block, bc), se = SIMD2(br + block, bc + block)
                if (br / block + bc / block) % 2 == 0 {
                    halve(sw, se, nw); halve(ne, nw, se)
                } else {
                    halve(nw, sw, ne); halve(se, ne, sw)
                }
            }
        }
        return (m, base)
    }

    /// `range_*.tex`: "CJAY", u32 kind (0 ASTC 4 x 4 sRGB, 1 EAC RG11), points a side, layers, levels, then the layers of each
    /// level in turn. `skip`: levels left out, the finest first.
    static func texture(_ url: URL, device: MTLDevice, skip: Int = 0) -> MTLTexture? {
        guard var r = try? AlpsReader(url, magic: "CJAY") else { return nil }
        let kind = r.read(UInt32.self), side = Int(r.read(UInt32.self)), layers = Int(r.read(UInt32.self)), levels = Int(r.read(UInt32.self))
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = kind == 0 ? .astc_4x4_srgb : .eac_rg11Unorm
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (side >> skip, side >> skip, layers, levels - skip)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard levels > skip, let out = device.makeTexture(descriptor: d) else { return nil }
        var at = r.at
        let ok = r.data.withUnsafeBytes { p -> Bool in
            for l in 0..<levels {
                let n = max(side >> l, 1), row = (n + 3) / 4 * 16, size = row * ((n + 3) / 4)
                guard at + size * layers <= p.count else { return false }
                for k in 0..<layers {
                    if l >= skip {
                        out.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: l - skip, slice: k, withBytes: p.baseAddress! + at, bytesPerRow: row, bytesPerImage: size)
                    }
                    at += size
                }
            }
            return true
        }
        return ok ? out : nil
    }
}
