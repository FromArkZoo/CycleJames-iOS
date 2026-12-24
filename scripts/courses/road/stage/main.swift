// The Stelvio's tarmac on its own, on this Mac: the app's own mesh and shaders, lit by its sky and sun and shown through its film
// curve. Built and run by ../stage.zsh; no Simulator, no land, no shade: those are for the app itself.
//
//   stage shoot outdir W H name=s,x,height,turn,down,lens[,key:value...] ...
//        s: metres along the ride; x: metres right of the road's middle; height over it; turn: degrees right of the way ahead;
//        down: degrees below level; lens: the picture's height in degrees. Keys: wall (metres of wall on the left; negative right)
import AppKit
import SceneKit
import simd

let args = Array(CommandLine.arguments.dropFirst())
let root = ProcessInfo.processInfo.environment["CJ_ROOT"] ?? FileManager.default.currentDirectoryPath
let pictures = root + "/CycleJames/Resources/CourseTextures/"
let device = MTLCreateSystemDefaultDevice()!, queue = device.makeCommandQueue()!

func inflate(_ d: Data) -> Data { try! (d as NSData).decompressed(using: .zlib) as Data }

func blit(_ work: (MTLBlitCommandEncoder) -> Void) {
    let cmd = queue.makeCommandBuffer()!, b = cmd.makeBlitCommandEncoder()!
    work(b); b.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
}

/// `*.astcz`, `*.rgbz` or a photograph.
func texture(_ name: String, srgb: Bool) -> MTLTexture {
    if let d = try? Data(contentsOf: URL(fileURLWithPath: pictures + name + ".astcz")) {
        let q = d.withUnsafeBytes { p in (0..<3).map { Int(p.loadUnaligned(fromByteOffset: 4 + 4 * $0, as: UInt32.self)) } }
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: srgb ? .astc_4x4_srgb : .astc_4x4_ldr, width: q[0], height: q[1], mipmapped: false)
        t.mipmapLevelCount = q[2]
        let tex = device.makeTexture(descriptor: t)!, raw = inflate(d.subdata(in: 16..<d.count))
        raw.withUnsafeBytes { p in
            var at = 0
            for l in 0..<q[2] {
                let w = q[0] >> l, h = q[1] >> l
                tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: l, withBytes: p.baseAddress! + at, bytesPerRow: w * 4)
                at += w * h
            }
        }
        return tex
    }
    var w = 0, h = 0, px = Data()
    if let d = try? Data(contentsOf: URL(fileURLWithPath: pictures + name + ".rgbz")) {
        (w, h) = d.withUnsafeBytes { (Int($0.loadUnaligned(as: UInt32.self)), Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))) }
        px = inflate(d.subdata(in: 8..<d.count))
    } else {
        let i = NSImage(contentsOfFile: pictures + name + ".jpg")!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        (w, h) = (i.width, i.height)
        px = Data(count: w * h * 4)
        px.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: i.colorSpace!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                .draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }
    let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: srgb ? .rgba8Unorm_srgb : .rgba8Unorm, width: w, height: h, mipmapped: true)
    let tex = device.makeTexture(descriptor: t)!
    px.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 4) }
    blit { $0.generateMipmaps(for: tex) }
    return tex
}

/// The layers a material reads; the rest stay empty.
func layers(_ names: [Int: String], srgb: Bool = false) -> MTLTexture {
    var out: MTLTexture?
    for (k, name) in names.sorted(by: { $0.key < $1.key }) {
        let one = texture(name, srgb: srgb)
        if out == nil {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DArray; d.pixelFormat = one.pixelFormat; d.storageMode = .private
            (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (one.width, one.height, names.keys.max()! + 1, one.mipmapLevelCount)
            out = device.makeTexture(descriptor: d)
        }
        blit { $0.copy(from: one, sourceSlice: 0, sourceLevel: 0, to: out!, destinationSlice: k, destinationLevel: 0, sliceCount: 1, levelCount: one.mipmapLevelCount) }
    }
    return out!
}

func all(_ names: [String]) -> [Int: String] { var d: [Int: String] = [:]; for (k, n) in names.enumerated() { d[k] = n }; return d }

func property(_ t: Any) -> SCNMaterialProperty {
    let p = SCNMaterialProperty(contents: t)
    p.wrapS = .repeat; p.wrapT = .repeat; p.mipFilter = .linear
    return p
}

func made(_ geometry: String, _ surface: String, _ textures: [(String, MTLTexture)]) -> SCNMaterial {
    let m = SCNMaterial()
    m.lightingModel = .physicallyBased
    m.diffuse.contents = NSColor(white: 0.5, alpha: 1); m.roughness.contents = 0.9; m.metalness.contents = 0.0
    m.shaderModifiers = AlpsShaders.lit([.geometry: geometry, .surface: surface, .fragment: AlpsShaders.fragment])
    for (k, t) in textures { m.setValue(property(t), forKey: k) }
    // Nothing here casts a shade.
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Unorm, width: 4, height: 4, mipmapped: false)
    m.setValue(property(device.makeTexture(descriptor: d)!), forKey: "sunTex")
    let off = SCNVector4(0, 0, 0, -1)
    m.setValue(NSValue(scnMatrix4: SCNMatrix4(m11: 0, m12: 0, m13: 0, m14: -1, m21: 0, m22: 0, m23: 0, m24: -1, m31: 0, m32: 0, m33: 0, m34: -1, m41: 0, m42: 0, m43: 0, m44: -1)), forKey: "sunMaps")
    m.setValue(NSValue(scnVector4: off), forKey: "sunWide"); m.setValue(NSValue(scnVector4: off), forKey: "sunOld")
    m.setValue(NSNumber(value: Float(1024)), forKey: "sunSize")
    return m
}

guard args.first == "shoot", args.count > 4 else { print("stage shoot outdir W H name=s,x,height,turn,down,lens ..."); exit(1) }

let noise = Noise.noise(device)!
let grains = layers([0: "cj_alps_grass", 1: "cj_alps_gravel"]), coats = layers([0: "cj_alps_grass_colour", 1: "cj_alps_meadow_colour", 2: "cj_alps_rock_colour", 3: "cj_alps_gravel_colour"], srgb: true)
let fields = layers([0: "cj_alps_snow", 1: "cj_alps_outcrop"])
let tarmac = made(AlpsShaders.roadGeometry, AlpsShaders.roadSurface, [
    ("noiseTex", noise), ("tarTex", layers(all(AlpsTarmac.stones))),
    ("stripTex", layers(all(AlpsTarmac.strips))), ("grainTex", grains), ("coatTex", coats), ("fieldTex", fields)])
let verge = made(AlpsShaders.groundGeometry, AlpsShaders.groundSurface(wide: false), [
    ("noiseTex", noise), ("photoTex", texture("cj_alps_gravel_colour", srgb: true)), ("rockTex", texture("cj_alps_rock", srgb: false)), ("coatTex", coats), ("grainTex", grains), ("fieldTex", fields)])
verge.isDoubleSided = true
verge.setValue(NSValue(scnVector4: SCNVector4(0, 0, 0, 0)), forKey: "photoUV")
verge.setValue(NSNumber(value: -1.0), forKey: "photoMode"); verge.setValue(NSNumber(value: 150.0), forKey: "detailReach")

// The road, as `AlpsRoad` has it.
struct Route: Decodable { struct R: Decodable { let east, north, elev, widthM: [Double] }; let route: R }
let r = try JSONDecoder().decode(Route.self, from: Data(contentsOf: URL(fileURLWithPath: root + "/CycleJames/Resources/Courses/stelvio/course.json"))).route
func row(_ k: Int) -> AlpsTarmac.Row {
    let n = r.east.count, a = max(k - 2, 0), b = min(k + 2, n - 1)
    let de = Float(r.east[b] - r.east[a]), dn = Float(r.north[b] - r.north[a]), dh = Float(r.elev[b] - r.elev[a]), l = max(sqrtf(de * de + dn * dn), 1e-4)
    return AlpsTarmac.Row(p: SIMD3(Float(r.east[k]), Float(r.elev[k]), -Float(r.north[k])), right: SIMD3(dn / l, 0, de / l), ahead: simd_normalize(SIMD3(de / l, dh / l, -dn / l)),
                          half: Float(r.widthM[k]) / 2, s: k, bend: 0, open: 1, walls: .zero)
}
func turn(_ k: Int) -> Float {
    let a = row(max(k - 2, 0)).ahead, b = row(min(k + 2, r.east.count - 1)).ahead
    return (a.x * b.z - a.z * b.x) / 4
}

let scene = SCNScene()
let sky = ["px", "nx", "py", "ny", "pz", "nz"].map { NSImage(contentsOfFile: pictures + "cj_skyenv_alp_\($0).jpg")! }
scene.background.contents = sky; scene.lightingEnvironment.contents = sky
let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.temperature = 5400
sun.simdLook(at: -AlpsWeather.toSun, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1)); scene.rootNode.addChildNode(sun)
let cloud = SCNNode(); cloud.light = SCNLight(); cloud.light!.type = .ambient; cloud.light!.color = NSColor(red: 0.93, green: 0.965, blue: 1, alpha: 1)
scene.rootNode.addChildNode(cloud)
let cam = SCNNode(); cam.camera = SCNCamera(); let c = cam.camera!
c.zNear = 0.05; c.zFar = 2000; c.wantsHDR = true; c.wantsExposureAdaptation = false; c.whitePoint = CGFloat(CoursePost.whitePoint)
c.bloomIntensity = 0.22; c.bloomThreshold = 2.4; c.bloomBlurRadius = 9
c.screenSpaceAmbientOcclusionIntensity = 0.75; c.screenSpaceAmbientOcclusionRadius = 0.3
c.projectionDirection = .vertical
scene.rootNode.addChildNode(cam)
let renderer = SCNRenderer(device: device, options: nil)
renderer.scene = scene; renderer.pointOfView = cam; renderer.autoenablesDefaultLighting = false
var post = CoursePost.Settings(); post.vignette = 0; post.grain = 0
renderer.technique = CoursePost.technique(post)

let dir = args[1], size = CGSize(width: Int(args[2])!, height: Int(args[3])!)
for a in args[4...] {
    let kv = a.split(separator: "=", maxSplits: 1).map(String.init), f = kv[1].split(separator: ",").map(String.init), n = f.prefix(6).map { Float($0)! }
    var o: [String: Float] = [:]
    for x in f.dropFirst(6) { let q = x.split(separator: ":"); o[String(q[0])] = Float(q[1])! }
    let s = Int(n[0]), wall = o["wall"] ?? 0
    let rows = (max(s - 40, 0)...min(s + 260, r.east.count - 1)).map { k in var q = row(k); q.bend = turn(k); q.walls = SIMD2(max(wall, 0), max(-wall, 0)); return q }
    let here = row(s), origin = here.p, holder = SCNNode()
    var road = AlpsMesh(channels: AlpsTarmac.channels), side = AlpsMesh(channels: 3), stone = AlpsMesh(channels: 0)
    AlpsTarmac.mesh(rows, near: true, origin: origin, into: &road)
    for sg in [Float(-1), 1] {
        for (q, e) in rows.enumerated() {
            let dust = SIMD3<Float>(0.185, 0.170, 0.140), turf = SIMD3<Float>(0.055, 0.072, 0.024)
            for (d, h, k) in [(Float(0), Float(0), Float(1)), (0.4, -0.05, 1), (1.0, -0.05, 0.4), (1.5, -0.03, 0), (9, 0.2, 0)] {
                let p = e.p + e.right * (sg * (e.half + d)) + SIMD3(0, h - 0.012 * e.half, 0) - origin, col = turf + (dust - turf) * k
                side.put(p, SIMD3(0, 1, 0), SIMD2(1, 0), SIMD2(col.x, col.y), SIMD2(col.z, AlpsWeather.bankDepth(e.p.y) * min(d / 0.75, 1)))
            }
            let high = sg < 0 ? max(wall, 0) : max(-wall, 0)
            for h in [Float(-0.1), high] { stone.put(e.p + e.right * (sg * (e.half + 0.66)) + SIMD3(0, h, 0) - origin, e.right * -sg) }
            guard q > 0 else { continue }
            for w in 0..<4 { let b = UInt32(side.count - 10 + w); side.quad(b, b + 1, b + 6, b + 5) }
            let b = UInt32(stone.count - 4); if high > 0 { stone.quad(b, b + 2, b + 3, b + 1) }
        }
        // (No faces from one side to the other.)
    }
    let grey = SCNMaterial(); grey.lightingModel = .physicallyBased; grey.isDoubleSided = true; grey.roughness.contents = 0.9
    grey.diffuse.contents = NSColor(srgbRed: 0.45, green: 0.445, blue: 0.43, alpha: 1); grey.shaderModifiers = [.fragment: AlpsShaders.fragment]
    for (m, w) in [(road, tarmac), (side, verge), (stone, grey)] { if let g = m.node(w, device: device, casts: nil) { g.simdPosition = origin; holder.addChildNode(g) } }
    scene.rootNode.addChildNode(holder)
    let alt = origin.y
    sun.light!.intensity = 1970 /* SkyLighting.sunIntensity */ * CGFloat(AlpsWeather.sun(alt)); cloud.light!.intensity = 620 * CGFloat(AlpsWeather.cloudLight(alt))
    scene.lightingEnvironment.intensity = CGFloat(AlpsWeather.skyLight(alt))
    let b = n[3] * .pi / 180, down = n[4] * .pi / 180, flat = simd_normalize(SIMD3(here.ahead.x, 0, here.ahead.z)), look = flat * cos(b) + here.right * sin(b)
    cam.simdPosition = here.p + here.right * n[1] + SIMD3(0, n[2], 0)
    cam.simdLook(at: cam.simdPosition + look * cos(down) - SIMD3(0, sin(down), 0) + SIMD3(0, tan(asin(here.ahead.y)) * dot(look, flat) * cos(down), 0), up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
    c.fieldOfView = CGFloat(n[5])
    SCNTransaction.flush()
    _ = renderer.snapshot(atTime: 0, with: CGSize(width: 64, height: 64), antialiasingMode: .none)
    let img = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X), rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.93])!.write(to: URL(fileURLWithPath: "\(dir)/\(kv[0]).jpg"))
    holder.removeFromParentNode()
}
