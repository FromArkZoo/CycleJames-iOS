import Metal
import SceneKit

/// Interleaved vertices: position, normal and up to four texture channels, 32-bit floats, handed to SceneKit in one Metal
/// buffer. Built on background threads; hot loops write through `put`, which stays usable in Debug builds.
struct AlpsMesh {
    /// Texture channels after the position and normal, two floats each.
    let channels: Int
    let stride: Int
    private(set) var v: [Float] = []
    private(set) var i: [UInt32] = []
    private(set) var count = 0
    private var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)

    init(channels: Int) {
        self.channels = channels
        stride = 6 + 2 * channels
    }

    var isEmpty: Bool { i.isEmpty }
    var triangles: Int { i.count / 3 }

    mutating func reserve(_ vertices: Int, _ triangles: Int) {
        v.reserveCapacity(v.count + vertices * stride)
        i.reserveCapacity(i.count + triangles * 3)
    }

    @discardableResult
    mutating func put(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ a: SIMD2<Float> = .zero, _ b: SIMD2<Float> = .zero,
                      _ c: SIMD2<Float> = .zero, _ d: SIMD2<Float> = .zero) -> UInt32 {
        v.append(p.x); v.append(p.y); v.append(p.z)
        v.append(n.x); v.append(n.y); v.append(n.z)
        if channels > 0 { v.append(a.x); v.append(a.y) }
        if channels > 1 { v.append(b.x); v.append(b.y) }
        if channels > 2 { v.append(c.x); v.append(c.y) }
        if channels > 3 { v.append(d.x); v.append(d.y) }
        lo = simd_min(lo, p); hi = simd_max(hi, p)
        count += 1
        return UInt32(count - 1)
    }

    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) { i.append(a); i.append(b); i.append(c) }
    /// a-b-c-d counter-clockwise from the front.
    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) { tri(a, b, c); tri(a, c, d) }

    /// The mesh as a node; `grow` widens its bounds for vertices the shaders move.
    func node(_ material: SCNMaterial, device: MTLDevice, casts: Bool, grow: Float = 0) -> SCNNode? {
        guard count > 0, !i.isEmpty,
              let vb = v.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }) else { return nil }
        let step = stride * 4
        var sources = [
            SCNGeometrySource(buffer: vb, vertexFormat: .float3, semantic: .vertex, vertexCount: count, dataOffset: 0, dataStride: step),
            SCNGeometrySource(buffer: vb, vertexFormat: .float3, semantic: .normal, vertexCount: count, dataOffset: 12, dataStride: step),
        ]
        for c in 0..<channels {
            sources.append(SCNGeometrySource(buffer: vb, vertexFormat: .float2, semantic: .texcoord, vertexCount: count,
                                             dataOffset: 24 + 8 * c, dataStride: step))
        }
        let element: SCNGeometryElement
        if count < 65_535 {
            let small = i.map { UInt16(truncatingIfNeeded: $0) }
            element = SCNGeometryElement(data: small.withUnsafeBufferPointer { Data(buffer: $0) }, primitiveType: .triangles,
                                         primitiveCount: i.count / 3, bytesPerIndex: 2)
        } else {
            element = SCNGeometryElement(data: i.withUnsafeBufferPointer { Data(buffer: $0) }, primitiveType: .triangles,
                                         primitiveCount: i.count / 3, bytesPerIndex: 4)
        }
        let g = SCNGeometry(sources: sources, elements: [element])
        g.materials = [material]
        let a = lo - SIMD3(repeating: grow), b = hi + SIMD3(repeating: grow)
        g.boundingBox = (SCNVector3(a.x, a.y, a.z), SCNVector3(b.x, b.y, b.z))
        let node = SCNNode(geometry: g)
        node.castsShadow = casts
        return node
    }
}

/// What walls, houses and roadside things are made of (`AlpsShaders.builtSurface`).
enum AlpsStuff: Float {
    case plaster = 0, timber, tiles, stone, steel, glass, concrete, paint, rock
}

/// Boxes and faces for things built: channel 0 the face in metres, 1 (material, red), 2 (green, blue).
extension AlpsMesh {
    static func built() -> AlpsMesh { AlpsMesh(channels: 3) }

    mutating func face(_ p: [SIMD3<Float>], _ stuff: AlpsStuff, _ colour: SIMD3<Float>, uv0: SIMD2<Float> = .zero) {
        let e = p[1] - p[0]
        var n = simd_cross(e, p[2] - p[0])
        if simd_length_squared(n) < 1e-12, p.count > 3 { n = simd_cross(p[2] - p[0], p[3] - p[0]) }
        n = simd_length_squared(n) > 1e-14 ? simd_normalize(n) : SIMD3(0, 1, 0)
        let t = simd_length_squared(e) > 1e-12 ? simd_normalize(e) : SIMD3(1, 0, 0), b = simd_cross(n, t)
        var ids: [UInt32] = []
        for q in p {
            let d = q - p[0]
            ids.append(put(q, n, uv0 + SIMD2(simd_dot(d, t), simd_dot(d, b)), SIMD2(stuff.rawValue, colour.x), SIMD2(colour.y, colour.z)))
        }
        for k in 1..<(ids.count - 1) { tri(ids[0], ids[k], ids[k + 1]) }
    }

    /// The same, turned to face away from a point inside the thing it belongs to.
    mutating func face(_ p: [SIMD3<Float>], from inside: SIMD3<Float>, _ stuff: AlpsStuff, _ colour: SIMD3<Float>, uv0: SIMD2<Float> = .zero) {
        let mid = p.reduce(.zero, +) / Float(p.count)
        var n = SIMD3<Float>.zero
        for k in 1..<(p.count - 1) { n += simd_cross(p[k] - p[0], p[k + 1] - p[0]) }
        // Turned over, it still starts along the same edge, so its courses run the same way.
        face(simd_dot(n, mid - inside) >= 0 ? p : [p[1], p[0]] + p[2...].reversed(), stuff, colour, uv0: uv0)
    }

    /// A box from its centre and half axes (right-handed: ax x ay = az).
    mutating func box(_ c: SIMD3<Float>, _ ax: SIMD3<Float>, _ ay: SIMD3<Float>, _ az: SIMD3<Float>, _ stuff: AlpsStuff,
                      _ colour: SIMD3<Float>, uv0: SIMD2<Float> = .zero, bottom: Bool = false) {
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [(az, ax, ay), (-az, -ax, ay), (ax, -az, ay), (-ax, az, ay), (ay, ax, -az), (-ay, ax, az)]
        for (k, f) in faces.enumerated() {
            if k == 5, !bottom { continue }
            face([c + f.0 - f.1 - f.2, c + f.0 + f.1 - f.2, c + f.0 + f.1 + f.2, c + f.0 - f.1 + f.2], stuff, colour, uv0: uv0)
        }
    }

    /// An upright post of `sides` faces.
    mutating func post(_ foot: SIMD3<Float>, height: Float, radius: Float, top: Float? = nil, sides: Int = 6, _ stuff: AlpsStuff, _ colour: SIMD3<Float>) {
        let r1 = top ?? radius
        for k in 0..<sides {
            let a = Float(k) / Float(sides) * 2 * .pi, b = Float(k + 1) / Float(sides) * 2 * .pi
            let p = SIMD3(cos(a), 0, sin(a)), q = SIMD3(cos(b), 0, sin(b)), h = SIMD3<Float>(0, height, 0)
            face([foot + q * radius, foot + p * radius, foot + p * r1 + h, foot + q * r1 + h], stuff, colour)
        }
    }
}

/// The alpine world's materials: one of each, shared by everything that uses it, but for the ground's photo tiles.
final class AlpsMaterials {
    let device: MTLDevice
    let textures: WorldTextures
    private let ground: SCNMaterial
    /// The wide pictures' ground (beyond the road's own photo tiles), and the verges', which carry their colour.
    let wideGround: SCNMaterial
    let verge: SCNMaterial
    let road: SCNMaterial
    let built: SCNMaterial
    let sky: SCNMaterial
    let flakes: SCNMaterial
    let treesNear, treesMid, treesFar, grass: SCNMaterial
    let signs: SCNMaterial

    private static func property(_ t: Any?) -> SCNMaterialProperty {
        let p = SCNMaterialProperty(contents: t as Any)
        p.wrapS = .repeat; p.wrapT = .repeat; p.mipFilter = .linear
        return p
    }

    private static func pbr() -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = UIColor(white: 0.5, alpha: 1)
        m.roughness.contents = 0.9
        m.metalness.contents = 0.0
        return m
    }

    /// Fails when a texture won't load (the app went to the background, or a file is missing).
    init?(bundle: CourseBundle, alps: AlpsFile, config: WorldConfig, textures: WorldTextures, signs signImage: UIImage) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.device = device
        self.textures = textures
        let skip = config.quality == .battery ? 1 : 0
        let cap = config.quality == .battery ? 512 : 1024
        guard let grass = textures.metal("cj_alps_grass", srgb: false, cap: cap), let rock = textures.metal("cj_alps_rock", srgb: false, cap: cap),
              let gravel = textures.metal("cj_alps_gravel", srgb: false, cap: cap), let snow = textures.metal("cj_alps_snow", srgb: false),
              let tar = textures.metal("cj_asphalt_fine_albedo", srgb: true), let tarDetail = textures.metal("cj_asphalt_fine_detail", srgb: false),
              let foliage = textures.metal("cj_alps_foliage", srgb: true, cap: 2048), let far = textures.metal("cj_alps_impostor", srgb: true, cap: 2048),
              let cube = textures.hdrCube("cj_sky_alp"),
              let midPhoto = AlpsPhotos.wide(bundle.directory.appendingPathComponent(alps.photoMid.file), device: device, skip: skip),
              let farPhoto = AlpsPhotos.wide(bundle.directory.appendingPathComponent(alps.photoFar.file), device: device, skip: skip) else { return nil }
        guard let noise = Self.noise(device) else { return nil }
        let P = Self.property

        func uv(_ p: AlpsFile.Photo) -> NSValue {
            let w = Float(p.widthM), h = Float(p.heightM)
            return NSValue(scnVector4: SCNVector4(1 / w, 1 / h, -Float(p.originEast) / w, Float(p.originNorth) / h))
        }
        func makeGround(_ mode: Double) -> SCNMaterial {
            let m = Self.pbr()
            m.shaderModifiers = [.geometry: AlpsShaders.groundGeometry, .surface: AlpsShaders.groundSurface, .fragment: AlpsShaders.fragment]
            for (k, t) in [("noiseTex", noise), ("photoTex", midPhoto), ("midTex", midPhoto), ("farTex", farPhoto), ("grassTex", grass), ("rockTex", rock),
                           ("gravelTex", gravel), ("snowTex", snow)] { m.setValue(P(t), forKey: k) }
            m.setValue(uv(alps.photoMid), forKey: "midUV")
            m.setValue(uv(alps.photoFar), forKey: "farUV")
            m.setValue(uv(alps.photoMid), forKey: "photoUV")
            m.setValue(NSNumber(value: mode), forKey: "photoMode")
            m.setValue(NSNumber(value: config.quality == .battery ? 45.0 : config.quality == .balanced ? 90.0 : 150.0), forKey: "detailReach")
            return m
        }
        ground = makeGround(1); wideGround = makeGround(0); verge = makeGround(-1)
        // Inside a hairpin the strips run past the bend's centre and turn over.
        verge.isDoubleSided = true

        road = Self.pbr()
        road.shaderModifiers = [.geometry: AlpsShaders.roadGeometry, .surface: AlpsShaders.roadSurface, .fragment: AlpsShaders.fragment]
        for (k, t) in [("noiseTex", noise), ("tarTex", tar), ("tarDetail", tarDetail), ("snowTex", snow)] { road.setValue(P(t), forKey: k) }

        built = Self.pbr()
        built.isDoubleSided = false
        built.shaderModifiers = [.geometry: AlpsShaders.builtGeometry, .surface: AlpsShaders.builtSurface, .fragment: AlpsShaders.fragment]
        for (k, t) in [("noiseTex", noise), ("rockTex", rock), ("gravelTex", gravel)] { built.setValue(P(t), forKey: k) }

        sky = SCNMaterial()
        sky.lightingModel = .constant
        sky.isDoubleSided = true
        sky.writesToDepthBuffer = false
        sky.shaderModifiers = [.geometry: AlpsShaders.skyGeometry, .fragment: AlpsShaders.skyFragment]
        sky.setValue(P(cube), forKey: "skyCube")
        sky.setValue(P(noise), forKey: "noiseTex")

        flakes = SCNMaterial()
        flakes.lightingModel = .constant
        flakes.isDoubleSided = true
        flakes.writesToDepthBuffer = false
        flakes.blendMode = .alpha
        flakes.shaderModifiers = [.geometry: AlpsShaders.flakeGeometry, .fragment: AlpsShaders.flakeFragment]
        flakes.setValue(NSValue(scnVector4: SCNVector4(-1.9, -2.3, 1.2, 0)), forKey: "fall")
        flakes.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "moved")
        flakes.setValue(NSNumber(value: 17.0), forKey: "boxM")

        func plant(_ t: MTLTexture, near: Double, far: Double, sway: Double, gain: Double, glow: Double) -> SCNMaterial {
            let m = Self.pbr()
            m.isDoubleSided = true
            m.shaderModifiers = [.geometry: AlpsShaders.plantGeometry, .surface: AlpsShaders.plantSurface, .fragment: AlpsShaders.fragment]
            m.setValue(P(t), forKey: "leafTex")
            for (k, v) in [("leafPx", Double(t.width)), ("reachNear", near), ("reachFar", far), ("swayBy", sway), ("alphaGain", gain), ("glow", glow),
                           ("sunNow", 1)] { m.setValue(NSNumber(value: v), forKey: k) }
            return m
        }
        let r = AlpsReach(config)
        treesNear = plant(foliage, near: -1, far: Double(r.near), sway: 0.05, gain: 0.16, glow: 1.6)
        treesMid = plant(foliage, near: Double(r.near), far: Double(r.mid), sway: 0.05, gain: 0.20, glow: 1.6)
        treesFar = plant(far, near: Double(r.mid), far: Double(r.trees), sway: 0, gain: 0.16, glow: 1.0)
        self.grass = plant(foliage, near: -1, far: Double(r.grass), sway: 0.05, gain: 0.14, glow: 1.2)

        signs = Self.pbr()
        signs.diffuse.contents = signImage
        signs.diffuse.mipFilter = .linear
        signs.diffuse.maxAnisotropy = 8
        signs.roughness.contents = 0.45
        signs.shaderModifiers = [.fragment: AlpsShaders.fragment]
    }

    /// Value noise for `AlpsShaders.texLib`, 32 units a side and tiling: three octaves in red, the first alone in green.
    private static func noise(_ device: MTLDevice) -> MTLTexture? {
        let n = 512, units = 32
        var r = WorldRandom(seed: 48)
        func layer(_ cells: Int) -> [Float] {
            let grid = (0..<cells * cells).map { _ in r.unit() }
            var out = [Float](repeating: 0, count: n * n)
            for y in 0..<n {
                let fy = (Float(y) + 0.5) / Float(n) * Float(cells), iy = Int(fy), ty = smoothstepF(0, 1, fy - Float(iy)), ny = (iy + 1) % cells
                for x in 0..<n {
                    let fx = (Float(x) + 0.5) / Float(n) * Float(cells), ix = Int(fx), tx = smoothstepF(0, 1, fx - Float(ix)), nx = (ix + 1) % cells
                    let a = grid[iy * cells + ix], b = grid[iy * cells + nx], c = grid[ny * cells + ix], d = grid[ny * cells + nx]
                    out[y * n + x] = (a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty
                }
            }
            return out
        }
        let one = layer(units), two = layer(units * 2), four = layer(units * 4)
        var px = [UInt16](repeating: 0, count: n * n * 2)
        for k in 0..<n * n {
            px[k * 2] = UInt16((one[k] * 0.53 + two[k] * 0.29 + four[k] * 0.18) * 65_535)
            px[k * 2 + 1] = UInt16(one[k] * 65_535)
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg16Unorm, width: n, height: n, mipmapped: true)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d), let cmd = device.makeCommandQueue()?.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return nil }
        px.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: n * 4) }
        blit.generateMipmaps(for: tex)
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return cmd.status == .completed ? tex : nil
    }

    /// The ground under one of the road's photo tiles.
    func photoGround(_ t: AlpsTile, _ photo: (texture: MTLTexture, inset: Float)) -> SCNMaterial {
        let m = ground.copy() as! SCNMaterial
        m.setValue(Self.property(photo.texture), forKey: "photoTex")
        let k = (1 - 2 * photo.inset) / AlpsTile.size
        m.setValue(NSValue(scnVector4: SCNVector4(k, k, photo.inset - t.x0 * k, photo.inset - t.z0 * k)), forKey: "photoUV")
        return m
    }

    var plants: [SCNMaterial] { [treesNear, treesMid, treesFar, grass] }
    var all: [SCNMaterial] { [ground, wideGround, verge, road, built, sky, flakes, signs] + plants }
}

/// How far from the rider each kind of thing is drawn, metres.
struct AlpsReach {
    let near, mid, trees, grass: Float
    /// Road, walls and terrain in full detail; houses.
    let fine, built: Float
    /// Grass tufts a square metre at the road's edge, and the most flakes.
    let tufts: Float
    let flakes: Int
    /// The terrain's nodes split when nearer than this many of their widths.
    let split: Float

    init(_ c: WorldConfig) {
        switch c.quality {
        case .high: (near, mid, trees, grass, fine, built, tufts, flakes, split) = (36, 120, 1500, 46, 420, 1600, 7, 16_000, 1.2)
        case .balanced: (near, mid, trees, grass, fine, built, tufts, flakes, split) = (22, 85, 1100, 32, 300, 1200, 4, 9000, 1.0)
        case .battery: (near, mid, trees, grass, fine, built, tufts, flakes, split) = (10, 48, 700, 16, 200, 800, 2, 4000, 0.75)
        }
    }
}
