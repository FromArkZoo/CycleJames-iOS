import SceneKit
import ImageIO
import simd

/// The rider himself, as modelled by scripts/courses/rider (export.py): a
/// skinned body in his kit, helmet, glasses and shoes, with the skeleton he
/// is bound to and his measurements. One file, `cj_rider.bin`, and the
/// `cj_rider_*.jpg` sheets, all in Resources/CourseTextures.
struct RiderModel {
    /// Every bone, in the file's order. All sit straight in the rig but the
    /// fingers, which hang from their hand.
    enum Bone: Int, CaseIterable {
        case pelvis, chest, neck, head, thighR, thighL, shankR, shankL, footR, footL, clavR, clavL, upperR, upperL
        case foreR, foreL, twistR, twistL, handR, handL
        case f11R, f12R, f13R, f21R, f22R, f23R, f31R, f32R, f33R, f41R, f42R, f43R, f51R, f52R, f53R
        case f11L, f12L, f13L, f21L, f22L, f23L, f31L, f32L, f33L, f41L, f42L, f43L, f51L, f52L, f53L

        /// Right (0) or left (1) hand's finger bones, thumb first, three each.
        static func fingers(_ side: Int) -> Range<Int> { let a = f11R.rawValue + side * 15; return a..<(a + 15) }
    }

    /// Lengths and joints, metres and radians (export.py `skeleton`).
    struct Measures: Decodable {
        let hipHalf, pelvisTilt, thigh, shank, upperArm, forearm, shoulderMid, lean, neckLength, neckExt: Float
        /// Hip joints' middle when seated: forward of the bottom bracket and above the road.
        let hip: [Float]
        /// Waist in the pelvis, collarbone and neck in the chest, shoulder from the collarbone, eyes in the head (right side).
        let waist, clavicle, neckBase, shoulder, eyes: [Float]
        /// Which way the right elbow points on the hoods.
        let elbow: [Float]
    }

    struct Part {
        let name, material: String
        /// "head": hidden with the head.
        let group: String
        let geometry: SCNGeometry
        let weights, indices: SCNGeometrySource
    }

    let bind: [simd_float4x4]
    let measures: Measures
    let parts: [Part]

    /// Where the files are: the app's bundle (the Mac stage sets its own).
    static var folder: URL?

    static func url(_ name: String, _ ext: String) -> URL? {
        if let folder { return folder.appendingPathComponent(name + "." + ext) }
        return Bundle.main.url(forResource: name, withExtension: ext)
            ?? Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "CourseTextures")
    }

    /// One of his sheets, no more than `limit` points a side.
    static func sheet(_ name: String, limit: Int) -> CGImage? {
        guard let url = url("cj_rider_" + name, "jpg"), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: limit,
                                        kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: The file

    struct PackedPart: Decodable {
        let name, material, group: String
        let vertices, triangles: Int
        let low, size: [Float]
        let wide: Bool
        let at: [Int]
    }
    private struct Header: Decodable {
        struct Bone: Decodable { let name: String; let bind: [Float] }
        let bones: [Bone]
        let measures: Measures
        let parts: [PackedPart]
    }

    /// A file's JSON header, and where its streams start.
    static func header<H: Decodable>(_ data: Data, as type: H.Type) -> (H, Int)? {
        guard data.count > 8, data.prefix(4) == Data("CJR1".utf8) else { return nil }
        let length = data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard data.count >= 8 + length, let h = try? JSONDecoder().decode(H.self, from: data.subdata(in: 8..<(8 + length))) else { return nil }
        return (h, 8 + length)
    }

    static func load(_ name: String = "cj_rider") -> RiderModel? {
        guard let url = url(name, "bin"), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return RiderModel(data)
    }

    /// The moulded, wrapped and printed parts of his bike (bike.py), by material, in the bike's frame.
    static func bike() -> [Part] {
        struct Parts: Decodable { let parts: [PackedPart] }
        guard let url = url("cj_rider_bike", "bin"), let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let (h, base) = header(data, as: Parts.self) else { return [] }
        return data.withUnsafeBytes { raw in h.parts.compactMap { part($0, raw, base) } }
    }

    init?(_ data: Data) {
        guard let (h, base) = Self.header(data, as: Header.self), h.bones.count == Bone.allCases.count, zip(h.bones, Bone.allCases).allSatisfy({ $0.name == "\($1)" && $0.bind.count == 16 }) else { return nil }
        measures = h.measures
        bind = h.bones.map { b in
            func c(_ k: Int) -> SIMD4<Float> { SIMD4(b.bind[k * 4], b.bind[k * 4 + 1], b.bind[k * 4 + 2], b.bind[k * 4 + 3]) }
            return simd_float4x4(columns: (c(0), c(1), c(2), c(3)))
        }
        parts = data.withUnsafeBytes { raw in h.parts.compactMap { Self.part($0, raw, base) } }
        guard parts.count == h.parts.count else { return nil }
    }

    static func part(_ p: PackedPart, _ raw: UnsafeRawBufferPointer, _ base: Int) -> Part? {
        let n = p.vertices, m = p.triangles
        guard p.at.count == 5, p.low.count == 3, p.size.count == 3, base + p.at[4] + m * 3 * (p.wide ? 4 : 2) <= raw.count else { return nil }
        func short(_ stream: Int, _ k: Int) -> Int16 { raw.loadUnaligned(fromByteOffset: base + p.at[stream] + k * 2, as: Int16.self) }
        func octahedral(_ k: Int) -> SIMD3<Float> {
            let x = Float(short(1, k)) / 32767, y = Float(short(1, k + 1)) / 32767
            var v = SIMD3(x, y, 1 - abs(x) - abs(y))
            if v.z < 0 { (v.x, v.y) = ((1 - abs(y)) * (x >= 0 ? 1 : -1), (1 - abs(x)) * (y >= 0 ? 1 : -1)) }
            return normalize(v)
        }
        // 12 floats a point: place, normal, tangent, place on the sheet.
        var f = [Float](repeating: 0, count: n * 12), w = [Float](repeating: 0, count: n * 4), b = [UInt16](repeating: 0, count: n * 4)
        let low = SIMD3(p.low[0], p.low[1], p.low[2]), size = SIMD3(p.size[0], p.size[1], p.size[2]) / 65535
        for i in 0..<n {
            let q = SIMD3<Float>(Float(UInt16(bitPattern: short(0, i * 4))), Float(UInt16(bitPattern: short(0, i * 4 + 1))), Float(UInt16(bitPattern: short(0, i * 4 + 2))))
            let v = low + q * size, normal = octahedral(i * 4), tangent = octahedral(i * 4 + 2), o = i * 12
            (f[o], f[o + 1], f[o + 2], f[o + 3], f[o + 4], f[o + 5]) = (v.x, v.y, v.z, normal.x, normal.y, normal.z)
            (f[o + 6], f[o + 7], f[o + 8], f[o + 9]) = (tangent.x, tangent.y, tangent.z, Float(short(0, i * 4 + 3)))
            f[o + 10] = Float(UInt16(bitPattern: short(2, i * 2))) / 65535
            f[o + 11] = Float(UInt16(bitPattern: short(2, i * 2 + 1))) / 65535
            for k in 0..<4 {
                b[i * 4 + k] = UInt16(raw[base + p.at[3] + i * 8 + k])
                w[i * 4 + k] = Float(raw[base + p.at[3] + i * 8 + 4 + k]) / 255
            }
        }
        let points = f.withUnsafeBufferPointer { Data(buffer: $0) }
        func source(_ semantic: SCNGeometrySource.Semantic, _ count: Int, _ offset: Int) -> SCNGeometrySource {
            SCNGeometrySource(data: points, semantic: semantic, vectorCount: n, usesFloatComponents: true, componentsPerVector: count,
                              bytesPerComponent: 4, dataOffset: offset * 4, dataStride: 48)
        }
        let start = base + p.at[4], bytes = m * 3 * (p.wide ? 4 : 2)
        let element = SCNGeometryElement(data: Data(raw[start..<(start + bytes)]), primitiveType: .triangles, primitiveCount: m, bytesPerIndex: p.wide ? 4 : 2)
        let g = SCNGeometry(sources: [source(.vertex, 3, 0), source(.normal, 3, 3), source(.tangent, 4, 6), source(.texcoord, 2, 10)], elements: [element])
        g.name = "rider." + p.name
        return Part(name: p.name, material: p.material, group: p.group, geometry: g,
                    weights: SCNGeometrySource(data: w.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneWeights, vectorCount: n, usesFloatComponents: true,
                                               componentsPerVector: 4, bytesPerComponent: 4, dataOffset: 0, dataStride: 16),
                    indices: SCNGeometrySource(data: b.withUnsafeBufferPointer { Data(buffer: $0) }, semantic: .boneIndices, vectorCount: n, usesFloatComponents: false,
                                               componentsPerVector: 4, bytesPerComponent: 2, dataOffset: 0, dataStride: 8))
    }

    /// `part` on the skeleton `bones` (nodes under `root`, in `Bone`'s order).
    func skinned(_ part: Part, material: SCNMaterial, bones: [SCNNode], root: SCNNode) -> SCNNode {
        Self.skinned(part, material: material, bones: bones, unbind: bind.map(\.inverse), root: root)
    }

    static func skinned(_ part: Part, material: SCNMaterial, bones: [SCNNode], unbind: [simd_float4x4], root: SCNNode) -> SCNNode {
        part.geometry.materials = [material]
        let node = SCNNode(geometry: part.geometry)
        let skinner = SCNSkinner(baseGeometry: part.geometry, bones: bones, boneInverseBindTransforms: unbind.map { NSValue(scnMatrix4: SCNMatrix4($0)) },
                                 boneWeights: part.weights, boneIndices: part.indices)
        skinner.skeleton = root
        node.skinner = skinner
        node.name = part.geometry.name
        return node
    }
}

/// The rider's measurements as the rig uses them.
struct RiderBodyLayout {
    let thighLength, shankLength, upperArmLength, forearmLength, neckLength, hipHalfWidth: Float
    /// Waist (base of the torso) in the pelvis frame, whose origin is midway between the hip joints.
    let waist: SIMD3<Float>
    /// Right shoulder and collarbone joint, and the base of the neck, in the torso frame.
    let shoulder, clavicle, neckBase: SIMD3<Float>
    let eyes: SIMD3<Float>
    /// Hip joints' middle on the saddle, forward of the bottom bracket and above the road.
    let seat: SIMD2<Float>
    let pelvisTilt, lean, neckExtension: Float
    let elbow: SIMD3<Float>
    /// Hands on the hoods, in the bike's space: right, left.
    let hoods: [simd_float4x4]
    /// The hand's turn from the forearm there.
    let gripTurn: [simd_quatf]

    /// Ankle relative to the pedal spindle, in the foot frame (−z = toes):
    /// cleat under the ball of the foot, 11 mm pedal stack.
    let ankleFromSpindle = SIMD3<Float>(0, 0.093, 0.140)

    /// Something to stand the bike's sums on when the file is missing.
    static let none = RiderBodyLayout()
    private init() {
        (thighLength, shankLength, upperArmLength, forearmLength) = (0.444, 0.453, 0.289, 0.264)
        (neckLength, hipHalfWidth, pelvisTilt, lean, neckExtension) = (0.101, 0.095, 0.436, 0.554, 0.284)
        waist = SIMD3(0, 0.169, 0.001); clavicle = SIMD3(0.023, 0.329, 0.029); neckBase = SIMD3(0, 0.404, 0.051); eyes = SIMD3(0, 0.056, -0.098)
        elbow = SIMD3(0.638, -0.638, 0.432); shoulder = SIMD3(0.175, 0.331, 0); seat = SIMD2(-0.206, 1.012)
        hoods = [1, -1].map { RiderMath.translation(SIMD3($0 * 0.21, 0.95, -0.40)) }
        gripTurn = [simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)]
    }

    init(_ model: RiderModel) {
        let m = model.measures
        func v(_ a: [Float]) -> SIMD3<Float> { SIMD3(a[0], a[1], a[2]) }
        (thighLength, shankLength, upperArmLength, forearmLength) = (m.thigh, m.shank, m.upperArm, m.forearm)
        (neckLength, hipHalfWidth, pelvisTilt, lean, neckExtension) = (m.neckLength, m.hipHalf, m.pelvisTilt, m.lean, m.neckExt)
        waist = v(m.waist); clavicle = v(m.clavicle); neckBase = v(m.neckBase); eyes = v(m.eyes); elbow = v(m.elbow)
        shoulder = SIMD3(clavicle.x + m.shoulder[0], m.shoulderMid, 0)
        seat = SIMD2(m.hip[0], m.hip[1])
        func at(_ b: RiderModel.Bone) -> simd_float4x4 { model.bind[b.rawValue] }
        hoods = [at(.handR), at(.handL)]
        gripTurn = [simd_quatf(at(.foreR).inverse * at(.handR)), simd_quatf(at(.foreL).inverse * at(.handL))]
    }
}
