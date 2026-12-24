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

    /// A point it has already, once more and so far off.
    @discardableResult
    mutating func again(_ k: UInt32, by d: SIMD3<Float>) -> UInt32 {
        let o = Int(k) * stride, p = SIMD3(v[o], v[o + 1], v[o + 2]) + d
        v.append(p.x); v.append(p.y); v.append(p.z)
        for q in 3..<stride { v.append(v[o + q]) }
        lo = simd_min(lo, p); hi = simd_max(hi, p)
        count += 1
        return UInt32(count - 1)
    }

    mutating func tri(_ a: UInt32, _ b: UInt32, _ c: UInt32) { i.append(a); i.append(b); i.append(c) }
    /// a-b-c-d counter-clockwise from the front.
    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) { tri(a, b, c); tri(a, c, d) }

    /// The mesh as a node; `casts` how it shades the world (`AlpsSunMap`), if it does. `grow` widens its bounds for vertices
    /// the shaders move.
    func node(_ material: SCNMaterial, device: MTLDevice, casts: AlpsCaster.Kind?, grow: Float = 0) -> AlpsNode? {
        let wide = count >= 65_535
        guard count > 0, !i.isEmpty,
              let vb = v.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }),
              let ib = wide ? i.withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
                : i.map({ UInt16(truncatingIfNeeded: $0) }).withUnsafeBytes({ device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) })
        else { return nil }
        let step = stride * 4
        var sources = [
            SCNGeometrySource(buffer: vb, vertexFormat: .float3, semantic: .vertex, vertexCount: count, dataOffset: 0, dataStride: step),
            SCNGeometrySource(buffer: vb, vertexFormat: .float3, semantic: .normal, vertexCount: count, dataOffset: 12, dataStride: step),
        ]
        for c in 0..<channels {
            sources.append(SCNGeometrySource(buffer: vb, vertexFormat: .float2, semantic: .texcoord, vertexCount: count,
                                             dataOffset: 24 + 8 * c, dataStride: step))
        }
        let element = SCNGeometryElement(buffer: ib, primitiveType: .triangles, primitiveCount: i.count / 3, bytesPerIndex: wide ? 4 : 2)
        let g = SCNGeometry(sources: sources, elements: [element])
        g.materials = [material]
        let a = lo - SIMD3(repeating: grow), b = hi + SIMD3(repeating: grow)
        g.boundingBox = (SCNVector3(a.x, a.y, a.z), SCNVector3(b.x, b.y, b.z))
        let node = AlpsNode()
        node.geometry = g
        // (SceneKit's shadow map is the rider's alone.)
        node.castsShadow = false
        if let casts {
            node.casters = [AlpsCaster(kind: casts, vertices: vb, indices: ib, count: i.count, wide: wide, stride: stride,
                                       middle: (lo + hi) / 2, radius: simd_length(hi - lo) / 2 + grow)]
        }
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
        if simd_dot(n, mid - inside) >= 0 { return face(p, stuff, colour, uv0: uv0) }
        // Turned over, it still starts along the same edge, so its courses run the same way. A place along a wall or rail is counted
        // backwards then, so that each piece goes on where the one beside it stops.
        let start = uv0 == .zero ? uv0 : SIMD2(-uv0.x - simd_distance(p[0], p[1]), uv0.y)
        face([p[1], p[0]] + p[2...].reversed(), stuff, colour, uv0: start)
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
    /// Copied on the streamer's threads, so never touched once made: the photo tiles' ground, and the twins that come and go.
    private let ground: SCNMaterial
    private let faders: [Stuff: SCNMaterial]
    enum Stuff: CaseIterable { case photo, wide, range, verge, road, built, house }
    /// The mountains the road sees, beyond its own photo tiles; the wide picture's ground, for the rest; and the verges', which
    /// carry their colour.
    let range: SCNMaterial
    let wideGround: SCNMaterial
    let verge: SCNMaterial
    let road: SCNMaterial
    let built: SCNMaterial
    let houses: AlpsHouseLooks
    let sky: SCNMaterial
    let flakes: SCNMaterial
    let treesNear, treesMid, treesFar, grass: SCNMaterial
    let signs: SCNMaterial
    /// The sun's shadows, which every lit material here reads.
    let sun: AlpsSunMap
    /// The photo tiles' materials now in the world. Render thread, or before it is shown.
    private var live: [ObjectIdentifier: SCNMaterial] = [:]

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
    init?(bundle: CourseBundle, alps: AlpsFile, config: WorldConfig, textures: WorldTextures, signs signImage: UIImage, inns: [String]) {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        self.device = device
        self.textures = textures
        let skip = config.quality == .battery ? 1 : 0
        let cap = config.quality == .battery ? 512 : 1024
        guard let rock = textures.metal("cj_alps_rock", srgb: false, cap: cap),
              let gravel = textures.metal("cj_alps_gravel", srgb: false, cap: cap), let wall = textures.metal("cj_alps_wall", srgb: false, cap: cap * 2), let snow = textures.metal("cj_alps_snow", srgb: false),
              let wallColour = textures.metal("cj_alps_wall_colour", srgb: true), let coats = Self.layers(["grass", "meadow", "rock", "gravel", "outcrop", "floor"].map { "cj_alps_\($0)_colour" }, srgb: true, textures, device: device, skip: skip),
              let grains = Self.layers(["cj_alps_grass", "cj_alps_gravel", "cj_alps_cliff"], srgb: false, textures, device: device, skip: skip),
              let fields = Self.layers(["cj_alps_snow", "cj_alps_outcrop", "cj_alps_wood"], srgb: false, textures, device: device, skip: 0),
              let stones = Self.stack(AlpsTarmac.stones.map { Self.packed($0, srgb: false, device: device, skip: skip) }, device: device),
              let strips = Self.stack(AlpsTarmac.strips.map { Self.packed($0, srgb: false, device: device, skip: skip) }, device: device),
              let leaves = Self.packed("cj_alps_plants", srgb: true, device: device, skip: skip), let leafData = Self.packed("cj_alps_plants_data", srgb: false, device: device, skip: skip),
              let far = Self.packed("cj_alps_far", srgb: true, device: device, skip: skip), let farData = Self.packed("cj_alps_far_data", srgb: false, device: device, skip: skip),
              let cube = textures.hdrCube("cj_sky_alp"),
              let look = AlpsRange.texture(bundle.directory.appendingPathComponent(alps.range.look), device: device, skip: skip),
              let lie = AlpsRange.texture(bundle.directory.appendingPathComponent(alps.range.lie), device: device, skip: skip),
              let light = AlpsRange.texture(bundle.directory.appendingPathComponent(alps.range.light), device: device, skip: skip),
              let farPhoto = AlpsPhotos.wide(bundle.directory.appendingPathComponent(alps.photoFar.file), device: device, skip: skip) else { return nil }
        guard let noise = Self.noise(device), let high = bundle.terrainFar, let relief = AlpsRelief.map(high, device: device) else { return nil }
        let r = AlpsReach(config)
        guard let sun = AlpsSunMap(device: device, size: config.quality == .high ? 2048 : config.quality == .balanced ? 1536 : 1024, leaves: leaves, far: far,
                                   handOver: (r.near, r.mid, r.grass)) else { return nil }
        self.sun = sun
        let P = Self.property

        func uv(_ p: AlpsFile.Photo) -> NSValue {
            let w = Float(p.widthM), h = Float(p.heightM)
            return NSValue(scnVector4: SCNVector4(1 / w, 1 / h, -Float(p.originEast) / w, Float(p.originNorth) / h))
        }
        func makeGround(_ mode: Double) -> SCNMaterial {
            let m = Self.pbr()
            m.shaderModifiers = AlpsShaders.lit([.geometry: AlpsShaders.groundGeometry, .surface: AlpsShaders.groundSurface(wide: mode == 0), .fragment: AlpsShaders.fragment])
            // (The wide ground is never near enough for blades and pebbles: it has the land's relief instead.)
            for (k, t) in [("noiseTex", noise), ("photoTex", farPhoto), ("rockTex", rock)]
                + (mode == 0 ? [("reliefTex", relief), ("snowTex", snow)] : [("coatTex", coats), ("grainTex", grains), ("fieldTex", fields)]) { m.setValue(P(t), forKey: k) }
            m.setValue(uv(alps.photoFar), forKey: "photoUV")
            m.setValue(NSNumber(value: mode), forKey: "photoMode")
            m.setValue(NSNumber(value: config.quality == .battery ? 45.0 : config.quality == .balanced ? 90.0 : 150.0), forKey: "detailReach")
            return m
        }
        ground = makeGround(1); wideGround = makeGround(0); verge = makeGround(-1)
        range = Self.pbr()
        range.shaderModifiers = AlpsShaders.lit([.geometry: AlpsShaders.rangeGeometry, .surface: AlpsShaders.rangeSurface, .fragment: AlpsShaders.fragment])
        for (k, t) in [("noiseTex", noise), ("lookTex", look), ("lieTex", lie), ("lightTex", light), ("grainTex", grains), ("coatTex", coats), ("fieldTex", fields)] { range.setValue(P(t), forKey: k) }
        // Inside a hairpin the strips run past the bend's centre and turn over.
        verge.isDoubleSided = true

        road = Self.pbr()
        road.shaderModifiers = AlpsShaders.lit([.geometry: AlpsShaders.roadGeometry, .surface: AlpsShaders.roadSurface, .fragment: AlpsShaders.fragment])
        for (k, t) in [("noiseTex", noise), ("tarTex", stones), ("stripTex", strips), ("grainTex", grains), ("coatTex", coats), ("fieldTex", fields)] { road.setValue(P(t), forKey: k) }

        built = Self.pbr()
        built.isDoubleSided = false
        built.shaderModifiers = AlpsShaders.lit([.geometry: AlpsShaders.builtGeometry, .surface: AlpsShaders.builtSurface, .fragment: AlpsShaders.fragment])
        for (k, t) in [("noiseTex", noise), ("rockTex", rock), ("gravelTex", gravel), ("wallTex", wall), ("wallColour", wallColour), ("coatTex", coats)] { built.setValue(P(t), forKey: k) }

        guard let houses = AlpsHouseLooks(names: inns, textures: textures, device: device, make: Self.pbr, shared: [("noiseTex", noise), ("wallTex", wall), ("wallColour", wallColour), ("skyCube", cube)],
                                          reach: (r.joinery, r.trim), skip: skip) else { return nil }
        self.houses = houses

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

        /// `kind`: 0 whole trees, 1 their pictures, 2 grass. `band`: half the metres over which one version gives way to the next.
        func plant(_ t: (MTLTexture, MTLTexture), kind: Double, near: Double, far: Double, bands: (near: Double, far: Double), sway: Double, glow: Double, relief: Double) -> SCNMaterial {
            let m = Self.pbr()
            m.isDoubleSided = true
            m.shaderModifiers = AlpsShaders.lit([.geometry: AlpsShaders.plantGeometry, .surface: AlpsShaders.plantSurface(far: kind == 1), .fragment: AlpsShaders.fragment], light: AlpsShaders.leafLight)
            m.setValue(P(t.0), forKey: "leafTex")
            m.setValue(P(t.1), forKey: "leafData")
            for (k, v) in [("reachNear", near), ("reachFar", far), ("swayBy", sway), ("glow", glow), ("relief", relief),
                           ("kind", kind), ("bandNear", bands.near), ("bandFar", bands.far)] { m.setValue(NSNumber(value: v), forKey: k) }
            return m
        }
        let near = Double(r.near), mid = Double(r.mid)
        treesNear = plant((leaves, leafData), kind: 0, near: -1, far: near, bands: (0, near * 0.07), sway: 0.05, glow: 0.9, relief: 0.9)
        treesMid = plant((leaves, leafData), kind: 0, near: near, far: mid, bands: (near * 0.07, mid * 0.06), sway: 0.05, glow: 0.9, relief: 0.9)
        treesFar = plant((far, farData), kind: 1, near: mid, far: Double(r.trees), bands: (mid * 0.06, 0), sway: 0, glow: 0.6, relief: 0)
        self.grass = plant((leaves, leafData), kind: 2, near: -1, far: Double(r.grass), bands: (0, 0), sway: 0.05, glow: 0.5, relief: 0.6)

        signs = Self.pbr()
        signs.diffuse.contents = signImage
        signs.diffuse.mipFilter = .linear
        signs.diffuse.maxAnisotropy = 8
        signs.roughness.contents = 0.45
        signs.shaderModifiers = AlpsShaders.lit([.surface: AlpsShaders.plainSurface, .fragment: AlpsShaders.fragment])
        for m in [ground, wideGround, verge, road, built, signs, treesNear, treesMid, treesFar, self.grass] + houses.all { sun.bind(m) }
        road.setValue(NSValue(scnVector4: SCNVector4(0, -1e5, 0, 0)), forKey: "riderAt")
        // (A material that may drop a point costs the hidden-surface work of the whole mesh: only while parts change over.)
        func twin(_ m: SCNMaterial) -> SCNMaterial {
            let c = m.copy() as! SCNMaterial
            c.shaderModifiers?[.surface] = AlpsShaders.fading(m.shaderModifiers![.surface]!)
            c.setValue(NSNumber(value: Float(0)), forKey: "fadeFrom")
            c.setValue(NSNumber(value: Float(1)), forKey: "fadeTo")
            return c
        }
        faders = [.photo: twin(ground), .wide: twin(wideGround), .range: twin(range), .verge: twin(verge), .road: twin(road), .built: twin(built), .house: twin(houses.shell)]
    }

    /// A twin of its own for a part that will come and go. Any thread.
    func fader(_ s: Stuff, like m: SCNMaterial? = nil) -> SCNMaterial {
        let c = faders[s]!.copy() as! SCNMaterial
        if s == .photo, let m { for k in ["photoTex", "photoUV"] { c.setValue(m.value(forKey: k), forKey: k) } }
        return c
    }

    /// `*.astcz`: "CJAZ", u32 width, height, levels, then ASTC 4 x 4 blocks level after level, raw deflate (cards.py, `sheet`).
    static func packed(_ name: String, srgb: Bool, device: MTLDevice, skip: Int) -> MTLTexture? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "astcz") ?? Bundle.main.url(forResource: name, withExtension: "astcz", subdirectory: "CourseTextures"),
              var r = try? AlpsReader(url, magic: "CJAZ") else { return nil }
        let w = Int(r.read(UInt32.self)), h = Int(r.read(UInt32.self)), levels = Int(r.read(UInt32.self))
        guard levels > skip, min(w, h) >> (levels - 1) >= 4 else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: srgb ? .astc_4x4_srgb : .astc_4x4_ldr, width: w >> skip, height: h >> skip, mipmapped: false)
        d.mipmapLevelCount = levels - skip
        d.usage = .shaderRead
        d.storageMode = .shared
        let blocks = AlpsReader.inflate(r.data.subdata(in: r.at..<r.data.count))
        guard blocks.count == (0..<levels).reduce(0, { $0 + (w >> $1) * (h >> $1) }), let tex = device.makeTexture(descriptor: d) else { return nil }
        blocks.withUnsafeBytes { p in
            var at = 0
            for l in 0..<levels {
                let lw = w >> l, lh = h >> l
                if l >= skip { tex.replace(region: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: l - skip, withBytes: p.baseAddress! + at, bytesPerRow: lw * 4) }
                at += lw * lh
            }
        }
        return tex
    }

    /// Textures of one size as the layers of one: a material takes no more than eight. (`AlpsShaders.coatLib` has their order.)
    private static func layers(_ names: [String], srgb: Bool, _ textures: WorldTextures, device: MTLDevice, skip: Int) -> MTLTexture? {
        stack(names.map { name in srgb ? textures.image(name).flatMap { textures.metal(image: $0, srgb: true) } : textures.metal(name, srgb: false) }, device: device, skip: skip)
    }

    static func stack(_ ones: [MTLTexture?], device: MTLDevice, skip: Int = 0) -> MTLTexture? {
        guard let one = ones.first ?? nil, one.mipmapLevelCount > skip,
              ones.allSatisfy({ $0.map { ($0.width, $0.height, $0.mipmapLevelCount) == (one.width, one.height, one.mipmapLevelCount) && $0.pixelFormat == one.pixelFormat } ?? false }),
              let queue = device.makeCommandQueue(), let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() else { return nil }
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = one.pixelFormat
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (one.width >> skip, one.height >> skip, ones.count, one.mipmapLevelCount - skip)
        d.usage = .shaderRead
        d.storageMode = .private
        let out = device.makeTexture(descriptor: d)
        if let out {
            for (k, t) in ones.enumerated() { blit.copy(from: t!, sourceSlice: 0, sourceLevel: skip, to: out, destinationSlice: k, destinationLevel: 0, sliceCount: 1, levelCount: out.mipmapLevelCount) }
        }
        blit.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        return cmd.status == .completed ? out : nil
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

    /// A material that not everything shares comes into the world, or leaves it.
    func shown(_ m: SCNMaterial) {
        live[ObjectIdentifier(m)] = m
        sun.place(m)
    }
    func gone(_ m: SCNMaterial) { live[ObjectIdentifier(m)] = nil }
    /// Whether only one part wears it.
    func isOwn(_ m: SCNMaterial) -> Bool { !shared.contains(ObjectIdentifier(m)) }
    private lazy var shared = Set(all.map(ObjectIdentifier.init))

    /// The sun's maps have moved. (Not `ground`: it is being copied on other threads, and its copies are told when shown.)
    func placeSun() {
        for m in [wideGround, verge, road, built, signs] + houses.all + plants + riders { sun.place(m) }
        for m in live.values { sun.place(m) }
    }

    /// One of everything SceneKit has to compile for this world, with the channels its meshes have, to be drawn before the ride
    /// begins. They must be just as they are used later: a material that is double-sided, say, is another program.
    var samples: [(material: SCNMaterial, channels: Int)] {
        func channels(_ s: Stuff) -> Int {
            switch s { case .range: 2; case .photo, .wide, .verge, .built: 3; case .house: 4; case .road: AlpsTarmac.channels }
        }
        let twins = Stuff.allCases.map { s in
            let f = fader(s)
            // (Lets no point through.)
            f.setValue(NSNumber(value: Float(2)), forKey: "fadeFrom")
            return (f, channels(s))
        }
        return twins + [(wideGround, 3), (range, 2), (verge, 3), (road, AlpsTarmac.channels), (built, 3), (signs, 1), (flakes, 2)] + (houses.all + plants).map { ($0, 4) }
    }

    private var riders: [SCNMaterial] = []

    /// The rider, too, rides through the shade of trees and walls.
    func dress(_ materials: [SCNMaterial]) {
        riders = materials
        for m in materials {
            let own = m.shaderModifiers?[.surface]
            m.shaderModifiers?[.surface] = AlpsShaders.riderSurface
            if AlpsShaders.hasLightHook { m.shaderModifiers?[.lightingModel] = AlpsShaders.riderLight(coat: (m.clearCoat.contents as? NSNumber)?.doubleValue ?? 0,
                                                                       coatRough: (m.clearCoatRoughness.contents as? NSNumber)?.doubleValue ?? 0.05) }
            assert(own == RiderMaterials.skySurface, "the rider's surface has changed: riderSurface must follow it")
            sun.bind(m)
        }
    }

    var plants: [SCNMaterial] { [treesNear, treesMid, treesFar, grass] }
    var all: [SCNMaterial] { [ground, wideGround, range, verge, road, built, sky, flakes, signs] + houses.all + plants }
}

/// How far from the rider each kind of thing is drawn, metres.
struct AlpsReach {
    let near, mid, trees, grass: Float
    /// Road, walls and terrain in full detail; houses.
    let fine, built: Float
    /// What hangs on the houses: as real joinery, and at all.
    let joinery, trim: Float
    /// Grass tufts a square metre at the road's edge, and the most flakes.
    let tufts: Float
    let flakes: Int
    /// The terrain's nodes split when nearer than this many of their widths.
    let split: Float

    init(_ c: WorldConfig) {
        switch c.quality {
        case .high: (near, mid, trees, grass, fine, built, tufts, flakes, split) = (26, 78, 1500, 46, 420, 1600, 7, 16_000, 1.2)
        case .balanced: (near, mid, trees, grass, fine, built, tufts, flakes, split) = (18, 58, 1100, 32, 300, 1200, 4, 9000, 1.0)
        case .battery: (near, mid, trees, grass, fine, built, tufts, flakes, split) = (9, 34, 700, 16, 200, 800, 2, 4000, 0.75)
        }
        (joinery, trim) = c.quality == .high ? (120, 600) : c.quality == .balanced ? (80, 450) : (45, 300)
    }
}
