import SceneKit
import UIKit
import simd

/// The houses (`buildings.bin`), finished meshes by tile.
final class AlpsHouses: @unchecked Sendable {
    private struct Entry { let y0: Float, vertices: Int, triangles: Int, at: Int, count: Int }
    private let data: Data
    private var entries: [AlpsTile: Entry] = [:]

    init(url: URL) throws {
        var r = try AlpsReader(url, magic: "CJAB")
        _ = r.read(UInt32.self)
        let n = Int(r.read(UInt32.self))
        let body = r.at + n * 24
        for _ in 0..<n {
            let t = AlpsTile(i: Int(r.read(Int16.self)), j: Int(r.read(Int16.self)))
            let y = r.read(Float.self), nv = Int(r.read(UInt32.self)), nt = Int(r.read(UInt32.self)), off = Int(r.read(UInt32.self)), len = Int(r.read(UInt32.self))
            entries[t] = Entry(y0: y, vertices: nv, triangles: nt, at: body + off, count: len)
        }
        data = r.data
    }

    var tiles: [AlpsTile] { Array(entries.keys) }

    /// A tile's houses, positions from its north-west corner and `base`.
    func mesh(_ t: AlpsTile) -> (mesh: AlpsMesh, base: Float)? {
        guard let e = entries[t] else { return nil }
        let raw = AlpsReader.inflate(data.subdata(in: e.at..<(e.at + e.count)))
        let n = e.vertices
        guard raw.count == n * 36 + e.triangles * 12 else { return nil }
        var m = AlpsMesh.built()
        m.reserve(n, e.triangles)
        raw.withUnsafeBytes { p in
            // The vertices' bytes stand plane by plane: byte 0 of every vertex, then byte 1, ...
            func f(_ v: Int, _ o: Int) -> Float {
                Float(bitPattern: UInt32(p[o * n + v]) | UInt32(p[(o + 1) * n + v]) << 8 | UInt32(p[(o + 2) * n + v]) << 16 | UInt32(p[(o + 3) * n + v]) << 24)
            }
            func c(_ v: Int, _ o: Int) -> Float { let q = Float(p[o * n + v]) / 255; return q * q }
            for v in 0..<n {
                m.put(SIMD3(f(v, 0), f(v, 4), f(v, 8)), SIMD3(f(v, 12), f(v, 16), f(v, 20)), SIMD2(f(v, 24), f(v, 28)),
                      SIMD2(Float(p[35 * n + v]), c(v, 32)), SIMD2(c(v, 33), c(v, 34)))
            }
            for k in 0..<e.triangles {
                let o = n * 36 + k * 12
                m.tri(p.loadUnaligned(fromByteOffset: o, as: UInt32.self), p.loadUnaligned(fromByteOffset: o + 4, as: UInt32.self),
                      p.loadUnaligned(fromByteOffset: o + 8, as: UInt32.self))
            }
        }
        return (m, e.y0)
    }
}

/// The numbered boards at the hairpins, the boards at the foot and on the pass, and the line across the road there.
enum AlpsSigns {
    static let columns = 8, rows = 8

    /// One picture for every board: 48 hairpins, then two boards of four cells.
    static func atlas(_ alps: AlpsFile, summitM: Double, lengthKm: Double) -> UIImage {
        let w: CGFloat = 256, h: CGFloat = 160
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: w * CGFloat(columns), height: h * CGFloat(rows)), format: format).image { ctx in
            UIColor(white: 0.5, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: w * CGFloat(columns), height: h * CGFloat(rows)))
            func text(_ s: String, _ size: CGFloat, _ weight: UIFont.Weight, _ colour: UIColor, in r: CGRect) {
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: colour, .paragraphStyle: style]
                let b = (s as NSString).boundingRect(with: r.size, options: .usesLineFragmentOrigin, attributes: a, context: nil)
                (s as NSString).draw(in: CGRect(x: r.minX, y: r.midY - b.height / 2, width: r.width, height: b.height + 2), withAttributes: a)
            }
            let ink = UIColor(white: 0.06, alpha: 1), paper = UIColor(red: 0.95, green: 0.95, blue: 0.92, alpha: 1)
            for (k, b) in alps.hairpins.enumerated() where k < 48 {
                let r = CGRect(x: CGFloat(k % columns) * w, y: CGFloat(k / columns) * h, width: w, height: h)
                paper.setFill(); ctx.fill(r)
                ink.setStroke(); let e = UIBezierPath(rect: r.insetBy(dx: 8, dy: 8)); e.lineWidth = 5; e.stroke()
                text("\(b.number)", 88, .heavy, ink, in: CGRect(x: r.minX, y: r.minY + 14, width: w, height: 88))
                text("m \(Int(b.elevM.rounded()))", 34, .semibold, ink, in: CGRect(x: r.minX, y: r.minY + 104, width: w, height: 40))
            }
            let brown = UIColor(red: 0.33, green: 0.17, blue: 0.08, alpha: 1)
            for (k, lines) in [["PASSO DELLO STELVIO", "STILFSER JOCH", "\(Int(summitM.rounded())) m"],
                               ["PRATO ALLO STELVIO", "PRAD AM STILFSER JOCH", String(format: "Passo dello Stelvio  %.1f km", lengthKm)]].enumerated() {
                let r = CGRect(x: CGFloat(k) * w * 4, y: h * 6, width: w * 4, height: h * 2)
                brown.setFill(); ctx.fill(r)
                UIColor.white.setStroke(); let e = UIBezierPath(roundedRect: r.insetBy(dx: 12, dy: 12), cornerRadius: 14); e.lineWidth = 7; e.stroke()
                text(lines[0], 80, .bold, .white, in: CGRect(x: r.minX, y: r.minY + 26, width: r.width, height: 92))
                text(lines[1], 62, .semibold, .white, in: CGRect(x: r.minX, y: r.minY + 118, width: r.width, height: 76))
                text(lines[2], 76, .bold, .white, in: CGRect(x: r.minX, y: r.minY + 202, width: r.width, height: 92))
            }
        }
    }

    private struct Board { let s: Float, right: Bool, cell: (x: Int, y: Int, w: Int, h: Int), width: Float, height: Float, foot: Float, out: Float }

    /// Every board as nodes under one parent; they never leave the scene.
    static func node(road: AlpsRoad, alps: AlpsFile, climb: CourseFile.ClimbRange, materials: AlpsMaterials) -> AlpsNode {
        let parent = AlpsNode()
        parent.name = "alps signs"
        var boards: [Board] = []
        for (k, b) in alps.hairpins.enumerated() where k < 48 {
            // On the outside of the bend's exit, facing whoever climbs towards it.
            boards.append(Board(s: Float(b.s) + 5, right: b.side < 0, cell: (k % columns, k / columns, 1, 1), width: 0.92, height: 0.575, foot: 1.25, out: 1.5))
        }
        // The pass's board on whichever side has no wall in the way.
        let open = road.side(Int(climb.endS) + 1, right: true).bank < 0.4
        boards.append(Board(s: Float(climb.endS) + 1, right: open, cell: (0, 6, 4, 2), width: 4.2, height: 1.31, foot: 2.1, out: 1.6))
        boards.append(Board(s: Float(climb.startS) + 14, right: true, cell: (4, 6, 4, 2), width: 3.0, height: 0.94, foot: 1.6, out: 1.2))
        for b in boards {
            let c = road.station(b.s), sg: Float = b.right ? 1 : -1, e = road.side(Int(b.s), right: b.right)
            let d = b.out + b.width * 0.5
            let p = c.p + c.right * (sg * (c.half + d)) + SIMD3(0, max(AlpsRoad.ground(e, min(d, e.verge)), -0.6), 0)
            // Turned to the rider some way back down the road.
            let from = road.station(b.s - 26).p
            var f = SIMD3(from.x - p.x, 0, from.z - p.z)
            f = simd_length(f) > 0.1 ? simd_normalize(f) : -c.ahead
            let x = simd_cross(SIMD3<Float>(0, 1, 0), f), up = SIMD3<Float>(0, 1, 0), o = p
            var posts = AlpsMesh.built(), face = AlpsMesh(channels: 1)
            let top = b.foot + b.height
            for q in [-1, 1] as [Float] {
                posts.post(x * (q * b.width * 0.36) - f * 0.05 - up * 0.5, height: top + 0.45, radius: b.width > 2 ? 0.06 : 0.035, sides: 8, .steel, AlpsRoad.steel)
            }
            posts.box(up * (b.foot + b.height / 2) - f * 0.012, x * (b.width / 2 + 0.02), up * (b.height / 2 + 0.02), f * 0.012, .steel, AlpsRoad.steel * 0.8, bottom: true)
            let u0 = Float(b.cell.x) / Float(columns), u1 = Float(b.cell.x + b.cell.w) / Float(columns)
            let v0 = Float(b.cell.y) / Float(rows), v1 = Float(b.cell.y + b.cell.h) / Float(rows)
            let l = -x * (b.width / 2) + f * 0.004, r = x * (b.width / 2) + f * 0.004
            let i0 = face.put(l + up * b.foot, f, SIMD2(u0, v1)), i1 = face.put(r + up * b.foot, f, SIMD2(u1, v1))
            let i2 = face.put(r + up * top, f, SIMD2(u1, v0)), i3 = face.put(l + up * top, f, SIMD2(u0, v0))
            face.quad(i0, i1, i2, i3)
            for (m, mat) in [(posts, materials.built), (face, materials.signs)] {
                if let n = m.node(mat, device: materials.device, casts: .solid) { n.simdPosition = o; parent.addChildNode(n) }
            }
        }
        // The line at the top of the climb.
        var line = AlpsMesh.built()
        let a = road.station(Float(climb.endS)), f = a.ahead, up = SIMD3<Float>(0, 0.012, 0)
        for q in 0..<2 {
            let w = f * (Float(q) * 0.5)
            line.face([a.p - a.right * (a.half - 0.3) + w + up, a.p + a.right * (a.half - 0.3) + w + up, a.p + a.right * (a.half - 0.3) + w + f * 0.25 + up,
                       a.p - a.right * (a.half - 0.3) + w + f * 0.25 + up].map { $0 - a.p }, .paint, SIMD3(0.7, 0.7, 0.68))
        }
        if let n = line.node(materials.built, device: materials.device, casts: nil) { n.simdPosition = a.p; parent.addChildNode(n) }
        return parent
    }
}
