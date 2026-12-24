// The rider on his own, on this Mac: the app's own rider code, lit by the Stelvio's sky and sun and shown through its film curve.
// Built and run by ../stage.zsh; no Simulator, a few seconds a picture.
//
//   stage bike out.obj                     the bike's parts in rig space, cranks at zero, for the modelling scripts
//   stage shoot outdir W H name=... ...    pictures: name=yaw,pitch,distance,height,lens[,key:value...]
//        yaw 0 looks at his back, 90 from his right, 180 at his face; keys: crank (radians), v (km/h), rpm, grade, watts,
//        t (seconds the ride has run), jacket (seconds into putting it on; 99 worn), storm (0-1), x, sun (degrees)
import SceneKit
import simd

let args = Array(CommandLine.arguments.dropFirst())
let root = ProcessInfo.processInfo.environment["CJ_ROOT"] ?? FileManager.default.currentDirectoryPath

func pose(grade: Double) -> RoutePose {
    let a = Float(atan(grade / 100))
    return RoutePose(position: .zero, forward: SIMD3(0, sin(a), -cos(a)), right: SIMD3(1, 0, 0), up: SIMD3(0, cos(a), sin(a)),
                     headingRadians: 0, gradePct: grade, widthM: 6, surfaceIndex: 0)
}

func dumpOBJ(_ node: SCNNode, to path: String) throws {
    var out = "", base = 1
    node.enumerateHierarchy { n, _ in
        guard let g = n.geometry, !n.isHidden, let src = g.sources(for: .vertex).first else { return }
        let m = n.simdWorldTransform
        var i = 0
        src.data.withUnsafeBytes { raw in
            for k in 0..<src.vectorCount {
                let o = src.dataOffset + k * src.dataStride
                let p = SIMD4(raw.loadUnaligned(fromByteOffset: o, as: Float.self), raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                              raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self), 1)
                let q = m * p
                out += "v \(q.x) \(q.y) \(q.z)\n"
            }
        }
        for e in g.elements {
            out += "g \(n.name ?? "part").\(g.materials.indices.contains(i) ? g.materials[i].name ?? "" : "")\n"; i += 1
            e.data.withUnsafeBytes { raw in
                func ix(_ k: Int) -> Int { e.bytesPerIndex == 2 ? Int(raw.loadUnaligned(fromByteOffset: k * 2, as: UInt16.self)) : Int(raw.loadUnaligned(fromByteOffset: k * 4, as: UInt32.self)) }
                for t in 0..<e.primitiveCount { out += "f \(base + ix(t * 3)) \(base + ix(t * 3 + 1)) \(base + ix(t * 3 + 2))\n" }
            }
        }
        base += src.vectorCount
    }
    try out.write(toFile: path, atomically: true, encoding: .utf8)
}

#if !NO_MODEL
RiderModel.folder = URL(fileURLWithPath: root + "/CycleJames/Resources/CourseTextures")
#endif

switch args.first {
case "bike":
    let rig = RiderRig(quality: .high)
    var s = RideSnapshot(); s.isRunning = false
    rig.update(pose: pose(grade: 0), snapshot: s, deltaTime: 0)
    if let b = rig.node.childNode(withName: "bike", recursively: true) {
        b.simdTransform = matrix_identity_float4x4
        try dumpOBJ(b, to: args[1])
    }
case "shoot":
    let dir = args[1], w = Int(args[2])!, h = Int(args[3])!
    let scene = SCNScene()
    func face(_ n: String) -> NSImage { NSImage(contentsOfFile: "\(root)/CycleJames/Resources/CourseTextures/cj_skyenv_alp_\(n).jpg")! }
    let sky = ["px", "nx", "py", "ny", "pz", "nz"].map(face)
    scene.background.contents = sky
    scene.lightingEnvironment.contents = sky
    let sun = SCNNode(); sun.light = SCNLight()
    let l = sun.light!
    l.type = .directional; l.temperature = 5400; l.castsShadow = true; l.shadowMode = .forward
    l.shadowColor = NSColor(white: 0, alpha: 1); l.shadowBias = 0.6
    l.shadowMapSize = CGSize(width: 2048, height: 2048); l.shadowSampleCount = 16; l.shadowRadius = 3
    l.automaticallyAdjustsShadowProjection = false; l.orthographicScale = 1.6; l.zNear = 1; l.zFar = 60; l.maximumShadowDistance = 80
    scene.rootNode.addChildNode(sun)
    let cloud = SCNNode(); cloud.light = SCNLight(); cloud.light!.type = .ambient
    cloud.light!.color = NSColor(red: 0.93, green: 0.965, blue: 1, alpha: 1)
    scene.rootNode.addChildNode(cloud)
    let road = SCNNode(geometry: SCNPlane(width: 60, height: 60)); road.eulerAngles.x = -.pi / 2
    let rm = road.geometry!.firstMaterial!
    rm.lightingModel = .physicallyBased; rm.diffuse.contents = NSColor(white: 0.32, alpha: 1); rm.roughness.contents = 0.9
    let rig = RiderRig(quality: .high, jacketAt: 1e9)
    let holder = SCNNode(); holder.addChildNode(rig.node); holder.addChildNode(road)
    scene.rootNode.addChildNode(holder)
    let cam = SCNNode(); cam.camera = SCNCamera(); let c = cam.camera!
    c.zNear = 0.05; c.zFar = 500; c.wantsHDR = true; c.wantsExposureAdaptation = false; c.whitePoint = CGFloat(CoursePost.whitePoint)
    c.bloomIntensity = 0.22; c.bloomThreshold = 2.4; c.bloomBlurRadius = 9
    c.screenSpaceAmbientOcclusionIntensity = 0.75; c.screenSpaceAmbientOcclusionRadius = 0.3
    scene.rootNode.addChildNode(cam)
    let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
    r.scene = scene; r.pointOfView = cam
    var post = CoursePost.Settings(); post.vignette = 0; post.grain = 0
    r.technique = CoursePost.technique(post)
    for a in args[4...] {
        let kv = a.split(separator: "=", maxSplits: 1).map(String.init), f = kv[1].split(separator: ",").map(String.init)
        let n = f.prefix(5).map { Float($0)! }
        var o: [String: Double] = [:]
        for x in f.dropFirst(5) { let q = x.split(separator: ":"); o[String(q[0])] = Double(q[1])! }
        let storm = Float(o["storm"] ?? 0)
        l.intensity = 1970 /* SkyLighting.sunIntensity */ * CGFloat(1 - 0.9 * storm)
        cloud.light!.intensity = 620 * CGFloat(storm)
        scene.lightingEnvironment.intensity = CGFloat(1 - 0.7 * storm)
        let az = Float((o["sun"] ?? 125) * .pi / 180), el = Float(47 * Double.pi / 180)
        let to = SIMD3<Float>(sin(az) * cos(el), sin(el), -cos(az) * cos(el))
        sun.simdLook(at: -to, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1)); sun.simdPosition = to * 30 + SIMD3(0, 0.8, 0)
        var s = RideSnapshot(); s.isRunning = true
        s.speedMps = (o["v"] ?? 12) / 3.6; s.cadenceRpm = o["rpm"] ?? 78; s.powerW = o["watts"] ?? 230; s.gradePct = o["grade"] ?? 0
        let p = pose(grade: s.gradePct)
        rig.stage(crank: Float(o["crank"] ?? 1.2), jacket: o["jacket"], pose: p, snapshot: s, seconds: o["t"] ?? 2)
        let yaw = n[0] * .pi / 180, pitch = n[1] * .pi / 180, d = n[2]
        let at = SIMD3<Float>(Float(o["x"] ?? 0), n[3], Float(o["z"] ?? 0))
        let eye = at + d * SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        cam.simdPosition = eye; cam.simdLook(at: at, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
        c.fieldOfView = CGFloat(n[4]); c.projectionDirection = .vertical
        SCNTransaction.flush()
        _ = r.snapshot(atTime: 0, with: CGSize(width: 64, height: 64), antialiasingMode: .none)
        let img = r.snapshot(atTime: 0, with: CGSize(width: w, height: h), antialiasingMode: .multisampling4X)
        let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
        try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])!.write(to: URL(fileURLWithPath: "\(dir)/\(kv[0]).jpg"))
    }
case "view":
    // view outdir W H name=yaw,pitch,distance,height,lens[,x:..,z:..] ... -- mesh.obj:RRGGBB ...
    let dir = args[1], w = Int(args[2])!, h = Int(args[3])!, cut = args.firstIndex(of: "--")!
    let scene = SCNScene()
    let sky = ["px", "nx", "py", "ny", "pz", "nz"].map { NSImage(contentsOfFile: "\(root)/CycleJames/Resources/CourseTextures/cj_skyenv_alp_\($0).jpg")! }
    scene.lightingEnvironment.contents = sky; scene.background.contents = NSColor(white: 0.55, alpha: 1)
    let sun = SCNNode(); sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 1500; sun.light!.castsShadow = true
    sun.light!.shadowMapSize = CGSize(width: 2048, height: 2048); sun.light!.shadowSampleCount = 16; sun.light!.automaticallyAdjustsShadowProjection = false
    sun.light!.orthographicScale = 1.6; sun.light!.zNear = 1; sun.light!.zFar = 60; sun.light!.shadowBias = 0.6
    scene.rootNode.addChildNode(sun)
    for f in args[(cut + 1)...] {
        let q = f.split(separator: ":").map(String.init), hex = UInt32(q.count > 1 ? q[1] : "bbbbbb", radix: 16)!
        var P: [SIMD3<Float>] = [], I: [UInt32] = []
        for line in try String(contentsOfFile: q[0], encoding: .utf8).split(separator: "\n") {
            let k = line.split(separator: " ")
            if k[0] == "v" { P.append(SIMD3(Float(k[1])!, Float(k[2])!, Float(k[3])!)) }
            if k[0] == "f" { for x in k[1...3] { I.append(UInt32(x.split(separator: "/")[0])! - 1) } }
        }
        var N = [SIMD3<Float>](repeating: .zero, count: P.count)
        for t in stride(from: 0, to: I.count, by: 3) {
            let a = Int(I[t]), b = Int(I[t + 1]), c = Int(I[t + 2]), n = cross(P[b] - P[a], P[c] - P[a])
            N[a] += n; N[b] += n; N[c] += n
        }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: P.map { SCNVector3($0) }), SCNGeometrySource(normals: N.map { SCNVector3(simd_normalize($0)) })],
                            elements: [SCNGeometryElement(indices: I, primitiveType: .triangles)])
        let m = SCNMaterial(); m.lightingModel = .physicallyBased; m.isDoubleSided = true; m.roughness.contents = 0.6
        m.diffuse.contents = NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        g.materials = [m]; scene.rootNode.addChildNode(SCNNode(geometry: g))
    }
    let cam = SCNNode(); cam.camera = SCNCamera(); cam.camera!.zNear = 0.02; cam.camera!.zFar = 100; cam.camera!.wantsHDR = true; cam.camera!.wantsExposureAdaptation = false
    cam.camera!.screenSpaceAmbientOcclusionIntensity = 1; cam.camera!.screenSpaceAmbientOcclusionRadius = 0.05
    scene.rootNode.addChildNode(cam)
    let r = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil); r.scene = scene; r.pointOfView = cam
    for a in args[4..<cut] {
        let kv = a.split(separator: "=", maxSplits: 1).map(String.init), f = kv[1].split(separator: ",").map(String.init), n = f.prefix(5).map { Float($0)! }
        var o: [String: Float] = [:]; for x in f.dropFirst(5) { let q = x.split(separator: ":"); o[String(q[0])] = Float(q[1])! }
        let yaw = n[0] * .pi / 180, pitch = n[1] * .pi / 180, at = SIMD3<Float>(o["x"] ?? 0, n[3], o["z"] ?? 0)
        cam.simdPosition = at + n[2] * SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch))
        cam.simdLook(at: at, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1)); cam.camera!.fieldOfView = CGFloat(n[4])
        let sy = yaw + 0.7, to = SIMD3<Float>(sin(sy) * 0.7, 0.7, cos(sy) * 0.7)
        sun.simdPosition = to * 30 + SIMD3(0, 0.8, 0); sun.simdLook(at: SIMD3(0, 0.8, 0), up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
        SCNTransaction.flush()
        _ = r.snapshot(atTime: 0, with: CGSize(width: 64, height: 64), antialiasingMode: .none)
        let rep = NSBitmapImageRep(data: r.snapshot(atTime: 0, with: CGSize(width: w, height: h), antialiasingMode: .multisampling4X).tiffRepresentation!)!
        try rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])!.write(to: URL(fileURLWithPath: "\(dir)/\(kv[0]).jpg"))
    }
default: print("stage bike|shoot|view")
}
