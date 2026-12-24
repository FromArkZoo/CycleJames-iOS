import Foundation
import ImageIO
import Metal
import simd

/// The `alps` section of `course.json`: the extra files of a long mountain road, whose world is streamed round the
/// rider (`AlpsWorld`). Baked by scripts/courses/stelvio_build.py; described in FORMAT.md, "The alpine world".
struct AlpsFile: Codable, Sendable {
    struct Photo: Codable, Sendable {
        let file: String
        let originEast, originNorth, widthM, heightM: Double
        let pixelsWide, pixelsHigh: Int
    }

    /// A numbered hairpin (tornante) and the height on its sign.
    struct Hairpin: Codable, Sendable, Hashable {
        let number: Int
        let s: Double
        /// 1: the road turns to the right there.
        let side: Int
        let elevM: Double
    }

    /// The road past the end of the ride, or before its start, a point a metre, the way it is ridden: drawn, never ridden.
    struct Onward: Codable, Sendable { let east, north, elev, widthM: [Double] }

    /// The mountains as the road sees them (`AlpsRange`): their mesh, and pictures of their colour and snow, of the way they
    /// face, and of the light that reaches them.
    struct Range: Codable, Sendable { let file, look, lie, light: String }

    let tileM: Double
    let corridor, tiles, trees, buildings, photoDir, sky, cover: String
    let photoGutterPx: Int
    let photoFar: Photo
    let range: Range
    let hairpins: [Hairpin]
    var before: Onward? = nil, onward: Onward? = nil
}

/// A 320 m terrain tile, counted from the course's origin: `i` east, `j` north (its south edge).
struct AlpsTile: Hashable, Sendable {
    static let size: Float = 320
    let i, j: Int

    init(i: Int, j: Int) { self.i = i; self.j = j }
    init(x: Float, z: Float) { self.init(i: Int(floor(x / Self.size)), j: Int(floor(-z / Self.size))) }

    /// World position of the north-west corner.
    var x0: Float { Float(i) * Self.size }
    var z0: Float { -Float(j + 1) * Self.size }
    var centre: SIMD2<Float> { SIMD2(x0 + Self.size / 2, z0 + Self.size / 2) }

    func distance(_ x: Float, _ z: Float) -> Float {
        let dx = max(x0 - x, x - x0 - Self.size, 0), dz = max(z0 - z, z - z0 - Self.size, 0)
        return sqrtf(dx * dx + dz * dz)
    }
}

/// Little-endian reads from a mapped file.
struct AlpsReader {
    let data: Data
    var at = 0

    init(_ url: URL, magic: String) throws {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            throw CourseDataError.missingFile(url.lastPathComponent)
        }
        guard d.count > 8, d.prefix(4) == Data(magic.utf8) else { throw CourseDataError.badRaster(url.lastPathComponent) }
        data = d
        at = 4
    }

    mutating func read<T>(_ type: T.Type) -> T {
        defer { at += MemoryLayout<T>.size }
        return data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) }
    }

    static func inflate(_ d: Data) -> Data { ((try? (d as NSData).decompressed(using: .zlib)) as Data?) ?? Data() }
}

/// The road's sides, metre by metre (`corridor.bin`).
struct AlpsCorridor: Sendable {
    enum Edge: UInt8 { case none, merlon, rail, wall }

    struct Side {
        /// How far the verge reaches from the carriageway's edge, metres.
        var verge: Float = 3
        var edge: Edge = .none
        /// Height of a wall holding the bank above the road; 0 none.
        var bank: Float = 0
        /// The road's own retaining wall: how far its foot lies below the road (negative); 0 none.
        var foot: Float = 0
        /// The ground above the road at 0.15, 0.35, 0.6, 0.8 and 1 of the verge.
        var h: (Float, Float, Float, Float, Float) = (0, 0, 0, 0, 0)
    }

    static let shares: [Float] = [0.15, 0.35, 0.6, 0.8, 1]
    /// Metres from the ride's start: the first, 0 or less, and the one after the last.
    let first, count: Int
    /// 0 ground, 1 bridge, 2 gallery or tunnel, from `first` on.
    let structure: [UInt8]
    private let sides: [Side]

    /// With more road before its start and past its end, open ground on both sides: left and right of each metre.
    func adding(before: [Side], onward: [Side]) -> AlpsCorridor {
        func open(_ more: [Side]) -> [UInt8] { [UInt8](repeating: 0, count: more.count / 2) }
        return AlpsCorridor(first: first - before.count / 2, count: count + onward.count / 2, structure: open(before) + structure + open(onward), sides: before + sides + onward)
    }

    private init(first: Int, count: Int, structure: [UInt8], sides: [Side]) { self.first = first; self.count = count; self.structure = structure; self.sides = sides }

    func structure(_ k: Int) -> UInt8 { structure[min(max(k, first), count - 1) - first] }

    /// `right`: the side to the right of someone riding up.
    func side(_ k: Int, right: Bool) -> Side { sides[2 * (min(max(k, first), count - 1) - first) + (right ? 1 : 0)] }

    init(url: URL) throws {
        var r = try AlpsReader(url, magic: "CJAC")
        _ = r.read(UInt32.self)
        let raw = AlpsReader.inflate(r.data.subdata(in: 8..<r.data.count))
        guard raw.count > 12 else { throw CourseDataError.badRaster("corridor.bin") }
        let n = Int(raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) })
        guard raw.count == 12 + n + n * 32 else { throw CourseDataError.badRaster("corridor.bin") }
        first = 0
        count = n
        structure = Array(raw[12..<(12 + n)])
        var out = [Side](repeating: Side(), count: 2 * n)
        raw.withUnsafeBytes { p in
            func i16(_ o: Int) -> Float { Float(p.loadUnaligned(fromByteOffset: o, as: Int16.self)) / 100 }
            for q in 0..<(2 * n) {
                let o = 12 + n + q * 16
                out[q] = Side(verge: Float(p[o]) / 10, edge: Edge(rawValue: p[o + 1]) ?? .none, bank: Float(p[o + 2]) / 10,
                              foot: i16(o + 4), h: (i16(o + 6), i16(o + 8), i16(o + 10), i16(o + 12), i16(o + 14)))
            }
        }
        sides = out
    }
}

/// Ground heights along the road (`tiles.bin`), decoded a tile at a time.
final class AlpsLand: @unchecked Sendable {
    /// A tile's grid with a one-cell border: row 0 a cell north of the tile, column 0 a cell west.
    struct Grid {
        let side: Int
        let cell: Float
        /// The land, and the same as drawn: sunk under the road and its verges.
        let true_, drawn: [Float]
        /// 0-255: how far under the road's own meshes a vertex is.
        let cover: [UInt8]

        /// Bilinear height at metres from the tile's north-west corner.
        func height(_ x: Float, _ z: Float) -> Float {
            let fc = min(max(x / cell + 1, 0), Float(side) - 1.001), fr = min(max(z / cell + 1, 0), Float(side) - 1.001)
            let c = Int(fc), r = Int(fr), tx = fc - Float(c), tz = fr - Float(r), k = r * side + c
            return (true_[k] * (1 - tx) + true_[k + 1] * tx) * (1 - tz) + (true_[k + side] * (1 - tx) + true_[k + side + 1] * tx) * tz
        }
    }

    private struct Entry { let side: Int, cell: Float, base: Float, at: Int, count: Int }
    private let data: Data
    private var entries: [AlpsTile: Entry] = [:]
    private let lock = NSLock()
    private var cache: [AlpsTile: Grid] = [:]
    private var order: [AlpsTile] = []

    init(url: URL) throws {
        var r = try AlpsReader(url, magic: "CJAT")
        _ = r.read(UInt32.self)
        let n = Int(r.read(UInt32.self))
        let body = r.at + n * 20
        for _ in 0..<n {
            let t = AlpsTile(i: Int(r.read(Int16.self)), j: Int(r.read(Int16.self)))
            let side = Int(r.read(UInt16.self)), cell = Float(r.read(UInt16.self)) / 10
            let base = r.read(Float.self), off = Int(r.read(UInt32.self)), len = Int(r.read(UInt32.self))
            entries[t] = Entry(side: side, cell: cell, base: base, at: body + off, count: len)
        }
        data = r.data
    }

    func has(_ t: AlpsTile) -> Bool { entries[t] != nil }
    var tiles: [AlpsTile] { Array(entries.keys) }

    func grid(_ t: AlpsTile) -> Grid? {
        lock.lock()
        if let g = cache[t] { lock.unlock(); return g }
        lock.unlock()
        guard let e = entries[t] else { return nil }
        let raw = AlpsReader.inflate(data.subdata(in: e.at..<(e.at + e.count)))
        let m = e.side, n = m * m
        guard raw.count == n * 5 else { return nil }
        var h = [Int32](repeating: 0, count: n)
        var top = [Float](repeating: 0, count: n), low = top
        raw.withUnsafeBytes { p in
            h.withUnsafeMutableBufferPointer { h in
                for k in 0..<n {
                    let z = UInt32(p[k]) | UInt32(p[n + k]) << 8 | UInt32(p[2 * n + k]) << 16
                    h[k] = Int32(bitPattern: z >> 1) ^ -Int32(bitPattern: z & 1)
                }
                for k in m..<n { h[k] &+= h[k - m] }
                for r in 0..<m { for c in 1..<m { h[r * m + c] &+= h[r * m + c - 1] } }
                for k in 0..<n {
                    top[k] = e.base + Float(h[k]) / 100
                    low[k] = top[k] - Float(p[3 * n + k]) / 10
                }
            }
        }
        let g = Grid(side: m, cell: e.cell, true_: top, drawn: low, cover: Array(raw[(4 * n)...]))
        lock.lock()
        if cache[t] == nil { cache[t] = g; order.append(t) }
        while order.count > 40 { cache[order.removeFirst()] = nil }
        lock.unlock()
        return g
    }

    /// The land's height at a world point, where a tile has it.
    func height(_ x: Float, _ z: Float) -> Float? {
        let t = AlpsTile(x: x, z: z)
        return grid(t)?.height(x - t.x0, z - t.z0)
    }
}

/// Every tree along the road (`trees.bin`).
final class AlpsForestMap: @unchecked Sendable {
    struct Tree {
        var x, y, z, height: Float
        /// 0 spruce, 1 larch, 2 Arolla pine, 3 broadleaf, 4 dwarf pine.
        var species: Int
        /// 0-31, for its variant, tint and turn.
        var seed: Int
    }

    private struct Entry { let base: Float, n: Int, at: Int, count: Int }
    private let data: Data
    private var entries: [AlpsTile: Entry] = [:]

    init(url: URL) throws {
        var r = try AlpsReader(url, magic: "CJAF")
        _ = r.read(UInt32.self)
        let n = Int(r.read(UInt32.self))
        let body = r.at + n * 20
        for _ in 0..<n {
            let t = AlpsTile(i: Int(r.read(Int16.self)), j: Int(r.read(Int16.self)))
            let base = r.read(Float.self), count = Int(r.read(UInt32.self)), off = Int(r.read(UInt32.self)), len = Int(r.read(UInt32.self))
            entries[t] = Entry(base: base, n: count, at: body + off, count: len)
        }
        data = r.data
    }

    /// The tile's trees, positions from its north-west corner (y absolute), in order of their 40 m cells.
    func trees(_ t: AlpsTile) -> [Tree] {
        guard let e = entries[t], e.n > 0 else { return [] }
        let raw = AlpsReader.inflate(data.subdata(in: e.at..<(e.at + e.count)))
        guard raw.count == e.n * 8 else { return [] }
        return raw.withUnsafeBytes { p in
            (0..<e.n).map { k in
                func u(_ o: Int) -> Float { Float(p.loadUnaligned(fromByteOffset: k * 8 + o, as: UInt16.self)) }
                let b = Int(p[k * 8 + 7])
                return Tree(x: u(0) / 200, y: e.base + u(4) / 100, z: u(2) / 200, height: Float(p[k * 8 + 6]) / 6, species: b & 7, seed: b >> 3)
            }
        }
    }
}

/// The aerial photo: road-side tiles decoded as they are needed, and the wide picture.
final class AlpsPhotos: @unchecked Sendable {
    /// A tile's colours at a metre a pixel, linear, for the meshes that carry their own (the verges, the grass).
    struct Colours: Sendable {
        static let side = 160
        let rgb: [UInt8]

        /// Linear colour at metres from the tile's north-west corner.
        func at(_ x: Float, _ z: Float) -> SIMD3<Float> {
            let n = Self.side, k = Float(n) / AlpsTile.size
            let fx = min(max(x * k - 0.5, 0), Float(n) - 1.001), fz = min(max(z * k - 0.5, 0), Float(n) - 1.001)
            let c = Int(fx), r = Int(fz), tx = fx - Float(c), tz = fz - Float(r)
            func px(_ r: Int, _ c: Int) -> SIMD3<Float> {
                let o = (r * n + c) * 4
                return SIMD3(Float(rgb[o]), Float(rgb[o + 1]), Float(rgb[o + 2])) / 255
            }
            let a = px(r, c) * (1 - tx) + px(r, c + 1) * tx, b = px(r + 1, c) * (1 - tx) + px(r + 1, c + 1) * tx
            let v = a * (1 - tz) + b * tz
            return AlpsPhotos.clean(v * v * (v * 0.305306 + 0.682171) + v * 0.012523)     // sRGB to linear
        }
    }

    /// The photo without its haze and with its shadows lifted, as `alClean` in the shaders.
    static func clean(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let l = simd_dot(p, SIMD3(0.2126, 0.7152, 0.0722))
        let cool = max(p.z - p.x * 0.78, 0) * (1 - 0.8 * smoothstepF(0.22, 0.45, l))
        let q = p + SIMD3(0.38, -0.04, -0.92) * cool
        let grass = smoothstepF(1.25, 1.85, q.y / max(q.z, 0.004)) * smoothstepF(0.09, 0.24, l)
        return q * (1 + 0.7 * (1 - smoothstepF(0, 0.11, l))) * (SIMD3(1, 1, 1) + (SIMD3(0.45, 0.455, 0.34) - 1) * grass)
    }

    private let dir: URL
    private let gutter: Int
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let lock = NSLock()
    private var colours: [AlpsTile: Colours] = [:]
    private var order: [AlpsTile] = []

    init?(dir: URL, gutter: Int) {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { return nil }
        self.dir = dir; self.gutter = gutter; device = d; queue = q
    }

    /// The tile's picture, no wider than `maxPixels`, and the share of its width that the gutter takes each side.
    private func image(_ t: AlpsTile, maxPixels: Int) -> (cg: CGImage, inset: CGFloat)? {
        guard let src = CGImageSourceCreateWithURL(dir.appendingPathComponent("\(t.i)_\(t.j).heic") as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0 else { return nil }
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                  kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary) else { return nil }
        return (cg, CGFloat(gutter) / CGFloat(width))
    }

    /// The picture without `inset` of its width all round, drawn into 8-bit sRGB rows, top first.
    private func pixels(_ cg: CGImage, side: Int, inset: CGFloat) -> UnsafeMutableRawPointer? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let buf = malloc(side * side * 4) else { return nil }
        guard let ctx = CGContext(data: buf, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { free(buf); return nil }
        ctx.interpolationQuality = .high
        let k = CGFloat(side) / (1 - 2 * inset)
        ctx.draw(cg, in: CGRect(x: -inset * k, y: -inset * k, width: k, height: k))
        return buf
    }

    func colour(_ t: AlpsTile) -> Colours? {
        lock.lock()
        if let c = colours[t] { lock.unlock(); return c }
        lock.unlock()
        guard let img = image(t, maxPixels: 256), let p = pixels(img.cg, side: Colours.side, inset: img.inset) else { return nil }
        defer { free(p) }
        let c = Colours(rgb: Array(UnsafeRawBufferPointer(start: p, count: Colours.side * Colours.side * 4)))
        lock.lock()
        if colours[t] == nil { colours[t] = c; order.append(t) }
        while order.count > 48 { colours[order.removeFirst()] = nil }
        lock.unlock()
        return c
    }

    /// The tile's photo with its mips; `scale` 1 whole, 2 half its pixels a side.
    func texture(_ t: AlpsTile, scale: Int) -> (texture: MTLTexture, inset: Float)? {
        guard let img = image(t, maxPixels: 816 / scale) else { return nil }
        let n = img.cg.width
        guard let p = pixels(img.cg, side: n, inset: 0) else { return nil }
        defer { free(p) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: n, height: n, mipmapped: true)
        d.usage = .shaderRead
        d.storageMode = .private
        guard let tex = device.makeTexture(descriptor: d),
              let staging = device.makeBuffer(bytes: p, length: n * n * 4, options: .storageModeShared),
              let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return nil }
        blit.copy(from: staging, sourceOffset: 0, sourceBytesPerRow: n * 4, sourceBytesPerImage: n * n * 4,
                  sourceSize: MTLSize(width: n, height: n, depth: 1), to: tex, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.generateMipmaps(for: tex)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { return nil }
        return (tex, Float(img.inset))
    }

    /// `photo_far.astcm`: "CJAM", u32 width, height, levels, then ASTC 4 x 4 blocks level after level.
    static func wide(_ url: URL, device: MTLDevice, skip: Int = 0) -> MTLTexture? {
        guard var r = try? AlpsReader(url, magic: "CJAM") else { return nil }
        let w = Int(r.read(UInt32.self)), h = Int(r.read(UInt32.self)), levels = Int(r.read(UInt32.self))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .astc_4x4_srgb, width: w >> skip, height: h >> skip, mipmapped: false)
        d.mipmapLevelCount = levels - skip
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        var at = r.at
        r.data.withUnsafeBytes { p in
            for l in 0..<levels {
                let lw = max(w >> l, 1), lh = max(h >> l, 1), row = (lw + 3) / 4 * 16, size = row * ((lh + 3) / 4)
                if l >= skip, at + size <= p.count {
                    tex.replace(region: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: l - skip, withBytes: p.baseAddress! + at, bytesPerRow: row)
                }
                at += size
            }
        }
        return tex
    }
}
