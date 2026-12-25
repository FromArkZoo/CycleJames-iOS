import QuartzCore
import SceneKit
import simd

/// The Stelvio's world. Twenty-four kilometres of road and the mountains out to forty are too much to build whole, so the
/// parts near the rider are built on background threads as they come up and dropped behind (`AlpsStreamer`). Light, sky and
/// snow follow the height (`AlpsWeather`).
enum AlpsWorld {
    static func build(bundle: CourseBundle, alps: AlpsFile, quality: GraphicsQuality, startS: Double,
                      progress: @escaping @Sendable (Double, String) -> Void) async throws -> CourseWorld {
        let started = CACurrentMediaTime()
        let config = WorldConfig.make(quality).riviera()
        progress(0.03, "Reading the map")
        let textures = WorldTextures(limit: config.textureLimit)
        let dir = bundle.directory
        guard let photos = AlpsPhotos(dir: dir.appendingPathComponent(alps.photoDir), gutter: alps.photoGutterPx) else {
            throw CourseDataError.missingFile(alps.photoDir)
        }
        let land = try AlpsLand(url: dir.appendingPathComponent(alps.tiles))
        let sky = try AlpsSkyView(url: dir.appendingPathComponent(alps.sky), cover: dir.appendingPathComponent(alps.cover), header: bundle.course.terrain.near)
        let road = AlpsRoad(bundle: bundle, corridor: try AlpsCorridor(url: dir.appendingPathComponent(alps.corridor)), land: land, photos: photos, sky: sky)
        let ground = try AlpsGround(bundle: bundle, land: land, sky: sky, road: road, range: AlpsRange(url: dir.appendingPathComponent(alps.range.file)))
        try Task.checkCancellation()
        progress(0.15, "Waiting for the light")
        try await CourseWorldBuilder.waitForForeground()
        let summit = bundle.route.elevation(at: bundle.climb.endS)
        let signs = AlpsSigns.atlas(alps, summitM: summit, lengthKm: bundle.climb.lengthM / 1000)
        let houses = try AlpsHouses(url: dir.appendingPathComponent(alps.buildings))
        guard let materials = AlpsMaterials(bundle: bundle, alps: alps, config: config, textures: textures, signs: signs, inns: houses.names),
              let trees = AlpsTrees(textures: textures) else {
            #if DEBUG
            print("alps failed: a material, a texture or the trees")
            #endif
            throw CourseDataError.missingFile("cj_alps textures")
        }
        let reach = AlpsReach(config)
        let planter = AlpsPlanter(trees: trees, map: try AlpsForestMap(url: dir.appendingPathComponent(alps.trees)), road: road, reach: reach)
        try Task.checkCancellation()
        progress(0.35, "Raising the mountains")

        let scene = SCNScene()
        let light = AlpsLight(scene: scene, config: config, textures: textures, materials: materials)
        let streamer = AlpsStreamer(road: road, ground: ground, planter: planter, houses: houses, photos: photos, materials: materials, reach: reach)
        scene.rootNode.addChildNode(streamer.root)
        streamer.fix(AlpsSigns.node(road: road, alps: alps, climb: bundle.climb, materials: materials))
        let snowfall = AlpsSnowfall(materials: materials, count: reach.flakes)
        if let n = snowfall.node { scene.rootNode.addChildNode(n) }
        let dynamicRoot = SCNNode()
        dynamicRoot.name = "dynamic"
        scene.rootNode.addChildNode(dynamicRoot)

        let start = road.station(Float(startS)).p
        try streamer.fill(around: start) { p in progress(0.4 + 0.55 * p, "Raising the mountains") }
        light.update(camera: start + SIMD3(0, 2, 0), rider: nil)
        #if DEBUG
        print(String(format: "alps %@: built in %.2f s, %d parts", quality.rawValue, CACurrentMediaTime() - started, streamer.partCount))
        #endif
        let look = WorldLook.alps
        #if DEBUG
        AlpsDebugShots.run(scene: scene, road: road, post: CoursePost.technique(),
                           configure: { SkyLighting.configure($0, config: config, look: look) }) { camera, _, _ in
            streamer.update(camera: camera, waits: true)
            light.update(camera: camera, rider: nil)
        }
        #endif
        return CourseWorld(
            scene: scene, bundle: bundle, quality: quality, dynamicRoot: dynamicRoot, sun: light.sun, preferredFramesPerSecond: config.fps,
            configureCamera: { SkyLighting.configure($0, config: config, look: look) },
            onFrame: { [weak dynamicRoot] camera, _, time in
                streamer.update(camera: camera)
                light.update(camera: camera, rider: dynamicRoot?.childNodes.first { $0.name == "rider" })
                snowfall.update(camera: camera, time: time)
            },
            applyLiveConfig: { live in light.apply(live.riviera()) },
            post: CoursePost.technique(), look: look, holdsShadowMap: true, dressRider: { materials.dress($0) })
    }
}

/// Sun, sky and the storm's light, by the eye's height. Render thread once the world is shown.
final class AlpsLight: @unchecked Sendable {
    let sun = SCNNode()
    private let light = SCNLight(), cloud = SCNLight()
    private let scene: SCNScene
    private let dome: SCNNode
    private let materials: AlpsMaterials
    private let skyLevel: CGFloat
    /// SceneKit's shadow map holds the rider and nothing else (the world's shadows are `AlpsSunMap`'s): half its width, and how
    /// far up the sunlight it is drawn from, metres.
    private static let riderHalf: Float = 1.5, riderLift: Float = 30
    private var lastAlt: Float = -1e6
    /// White light from all round under full cloud, against the sun's `SkyLighting.sunIntensity`.
    static let cloudIntensity: CGFloat = 620

    init(scene: SCNScene, config: WorldConfig, textures: WorldTextures, materials: AlpsMaterials) {
        self.scene = scene
        self.materials = materials
        scene.background.contents = UIColor.black
        let names = ["px", "nx", "py", "ny", "pz", "nz"].compactMap { textures.image("cj_skyenv_alp_\($0)") }
        let env = names.count == 6 ? (names, 1.0) : SkyLighting.skyFaces(textures: textures, prefix: "cj_skyenv", look: .flanders)
        scene.lightingEnvironment.contents = env.0
        skyLevel = CGFloat(1 / env.1)
        scene.lightingEnvironment.intensity = skyLevel

        light.type = .directional
        light.temperature = 5400
        light.castsShadow = true
        light.shadowMode = .forward
        light.shadowColor = UIColor(white: 0, alpha: 1)
        light.shadowBias = 0.6
        sun.light = light
        sun.name = "sun"
        sun.simdLook(at: -AlpsWeather.toSun, up: SIMD3(0, 1, 0), localFront: SIMD3(0, 0, -1))
        scene.rootNode.addChildNode(sun)
        cloud.type = .ambient
        cloud.color = UIColor(red: 0.93, green: 0.965, blue: 1, alpha: 1)
        cloud.intensity = 0
        let cloudNode = SCNNode()
        cloudNode.light = cloud
        scene.rootNode.addChildNode(cloudNode)

        let ball = SCNSphere(radius: 1)
        ball.segmentCount = 48
        ball.materials = [materials.sky]
        dome = SCNNode(geometry: ball)
        dome.name = "sky"
        dome.simdScale = SIMD3(repeating: 52_000)
        dome.castsShadow = false
        dome.renderingOrder = 50
        scene.rootNode.addChildNode(dome)
        apply(config)
    }

    func apply(_ config: WorldConfig) {
        let side = config.quality == .high ? 1536 : 1024
        if light.shadowMapSize.width != CGFloat(side) { light.shadowMapSize = CGSize(width: side, height: side) }
        light.shadowCascadeCount = 1
        light.maximumShadowDistance = 80
        light.shadowSampleCount = config.shadowSamples
        light.shadowRadius = 3
        light.automaticallyAdjustsShadowProjection = false
        light.orthographicScale = CGFloat(Self.riderHalf)
        light.zNear = 1
        light.zFar = CGFloat(2 * Self.riderLift)
    }

    func update(camera: SIMD3<Float>, rider: SCNNode?) {
        dome.simdPosition = camera
        for m in materials.plants { m.setValue(NSValue(scnVector3: SCNVector3(camera.x, camera.y, camera.z)), forKey: "walker") }
        // (The road darkens under him, and mirrors him where it is wet.)
        if let rider {
            let p = rider.simdWorldPosition, f = rider.simdWorldFront
            materials.road.setValue(NSValue(scnVector4: SCNVector4(p.x, p.y, p.z, atan2f(f.z, f.x))), forKey: "riderAt")
        }
        let c = rider.map { $0.simdWorldPosition + SIMD3(0, 0.8, 0) } ?? camera, r = AlpsWeather.sunRight, u = AlpsWeather.sunUp, s = AlpsWeather.toSun
        let texel = 2 * Self.riderHalf / Float(light.shadowMapSize.width)
        let x = (simd_dot(c, r) / texel).rounded() * texel, y = (simd_dot(c, u) / texel).rounded() * texel
        sun.simdPosition = r * x + u * y + s * (simd_dot(c, s) + Self.riderLift)
        guard abs(camera.y - lastAlt) > 0.5 else { return }
        lastAlt = camera.y
        let k = AlpsWeather.sun(camera.y)
        light.intensity = SkyLighting.sunIntensity * CGFloat(k)
        cloud.intensity = Self.cloudIntensity * CGFloat(AlpsWeather.cloudLight(camera.y))
        scene.lightingEnvironment.intensity = skyLevel * CGFloat(AlpsWeather.skyLight(camera.y))
    }
}

/// Falling snow: flakes in a box that moves with the eye, drifting on their own in the shader.
final class AlpsSnowfall: @unchecked Sendable {
    let node: SCNNode?
    private let material: SCNMaterial
    private var lastTime: TimeInterval = 0
    private var moved = SIMD4<Float>.zero

    init(materials: AlpsMaterials, count: Int) {
        material = materials.flakes
        var m = AlpsMesh(channels: 2), r = WorldRandom(seed: 2757)
        m.reserve(count * 4, count * 2)
        for _ in 0..<count {
            let p = SIMD3(r.unit(), r.unit(), r.unit()), z = SIMD2(0.0045 + 0.0085 * powf(r.unit(), 2), r.unit())
            let a = m.put(p, SIMD3(0, 1, 0), SIMD2(-1, -1), z), b = m.put(p, SIMD3(0, 1, 0), SIMD2(1, -1), z)
            let c = m.put(p, SIMD3(0, 1, 0), SIMD2(1, 1), z), d = m.put(p, SIMD3(0, 1, 0), SIMD2(-1, 1), z)
            m.quad(a, b, c, d)
        }
        node = m.node(materials.flakes, device: materials.device, casts: nil, grow: 30)
        node?.name = "snowfall"
        node?.renderingOrder = 200
        node?.isHidden = true
    }

    func update(camera: SIMD3<Float>, time: TimeInterval) {
        let k = AlpsWeather.snowfall(camera.y)
        // (The shader places the flakes round the eye; the node only keeps its bounds in view.)
        node?.simdPosition = camera
        let dt = Float(min(max(time - lastTime, 0), 0.1))
        lastTime = time
        guard k > 0.01 else { if node?.isHidden == false { node?.isHidden = true }; return }
        if node?.isHidden == true { node?.isHidden = false }
        let wind = 1 + 1.2 * AlpsWeather.storm(camera.y), gust = 1 + 0.35 * sinf(moved.w * 0.37) * sinf(moved.w * 0.13 + 1)
        let v = SIMD3<Float>(-1.5 * wind * gust, -1.6, 0.9 * wind * gust)
        moved += SIMD4(v * dt, dt)
        material.setValue(NSValue(scnVector4: SCNVector4(moved.x, moved.y, moved.z, moved.w)), forKey: "moved")
        material.setValue(NSValue(scnVector4: SCNVector4(v.x, v.y, v.z, k)), forKey: "fall")
    }
}

/// Builds the parts of the world round the camera on background threads and hangs them in the scene from the render thread.
final class AlpsStreamer: @unchecked Sendable {
    enum Part: Hashable {
        /// Terrain; `look` 3 its own photo whole and every point of the land, 2 every other point, 1 its photo at half size and every
        /// fourth, 0 the mountains' own mesh and pictures (`AlpsRange`), or the wide one where the road sees nothing of them.
        case ground(AlpsGround.Square, look: Int)
        case road(Int, near: Bool)
        case treesNear(AlpsTile, Int), treesMid(AlpsTile, Int), treesFar(AlpsTile)
        case roadside(Int), rocks(Int)
        case houses(AlpsTile), houseTrim(AlpsTile), joinery(AlpsTile, Int)

        /// Ground and road change over together, once all the new parts are ready: no holes, no doubles.
        var isBase: Bool {
            switch self { case .ground, .road: true; default: false }
        }
        /// Whether it has to be faded in as it arrives. (Trees and grass come up by their distance, in their shader.)
        var comes: Bool {
            switch self { case .rocks, .houses: true; default: false }
        }
    }

    let root = SCNNode()
    private let road: AlpsRoad, ground: AlpsGround, planter: AlpsPlanter, houses: AlpsHouses, photos: AlpsPhotos
    private let materials: AlpsMaterials, reach: AlpsReach
    private static let stretchM = 256, sideM = 16

    /// Render thread, or before the world is shown.
    private var present: [Part: AlpsNode] = [:]
    /// Parts that come and go by shares of the picture's points: together where one stands in for another, since `from`.
    private struct Change { let come: [AlpsNode], go: [AlpsNode], from: Double }
    private var changes: [Change] = []
    private static let changeS = 0.7
    /// What shades the world, by part; `list` them all, kind by kind.
    private var casting: [Part: [AlpsCaster]] = [:], fixed: [AlpsCaster] = [], list: [AlpsCaster]?
    /// One of each kind of drawing, too small to be seen, in the first frames: compiled when first needed, each would hold up
    /// the ride for a third of a second and more (`AlpsMaterials.samples`).
    private var warm: [SCNNode] = [], warmFrames = 0
    private var want: [Part: Float] = [:]
    /// What may stay a while after it is no longer wanted.
    private var keep: [Part: Float] = [:]
    private var lastPick = SIMD3<Float>(repeating: 1e9)

    /// Behind the lock: what to build next, what is being built, and what is done.
    private let lock = NSLock()
    private var todo: [Part: Float] = [:]
    private var busy: Set<Part> = []
    private var ready: [Part: AlpsNode] = [:]
    private var workers = 0
    private var picked: (want: [Part: Float], keep: [Part: Float])?
    private var picking = false
    private let queue = DispatchQueue(label: "alps.streamer", qos: .utility, attributes: .concurrent)
    /// Threads that build: few on a ride, or it stutters; more after a jump, until all that is wanted is there.
    private static let workerCount = 2, hurriedCount = max(2, min(ProcessInfo.processInfo.activeProcessorCount - 2, 6))
    /// Render thread: the rider is far from where the world was built for, and it is catching up.
    private var hurried = false

    private let marks: [[SIMD2<Float>]]
    private let houseTiles: [AlpsTile]

    var partCount: Int { present.count }

    init(road: AlpsRoad, ground: AlpsGround, planter: AlpsPlanter, houses: AlpsHouses, photos: AlpsPhotos, materials: AlpsMaterials, reach: AlpsReach) {
        self.road = road; self.ground = ground; self.planter = planter; self.houses = houses; self.photos = photos
        self.materials = materials; self.reach = reach
        root.name = "alps"
        houseTiles = houses.tiles
        marks = stride(from: road.first, to: road.count - 1, by: Self.stretchM).map { s in
            stride(from: s, through: min(s + Self.stretchM, road.count - 1), by: 16).map { let p = road.station(Float($0)).p; return SIMD2(p.x, p.z) }
        }
    }

    /// Every part wanted round a point, with its distance: the nearest are built first.
    private func pick(_ p: SIMD3<Float>, slack: Float) -> [Part: Float] {
        var out: [Part: Float] = [:]
        let at = SIMD2(p.x, p.z), clear = AlpsWeather.airLength(p.y) * 3.2
        for q in ground.select(p.x, p.z, split: reach.split) {
            let d = q.distance(p.x, p.z)
            guard d < clear * slack + 400 else { continue }
            var look = 0
            if q.level == 0, ground.land.has(q.tile) { look = d < reach.fine * 0.35 ? 3 : d < reach.fine ? 2 : d < reach.fine * 2.6 ? 1 : 0 }
            out[.ground(q, look: look)] = d
        }
        for (k, m) in marks.enumerated() {
            let d = m.reduce(Float.greatestFiniteMagnitude) { min($0, simd_distance($1, at)) }
            if d < min(7000, clear) * slack { out[.road(k, near: d < reach.fine)] = d * 0.8 }
        }
        let t0 = AlpsTile(x: p.x, z: p.z)
        let span = Int(reach.trees * slack / AlpsTile.size) + 1
        for i in (t0.i - span)...(t0.i + span) {
            for j in (t0.j - span)...(t0.j + span) {
                let t = AlpsTile(i: i, j: j), d = t.distance(p.x, p.z)
                guard ground.land.has(t), d < min(reach.trees + 40, clear) * slack else { continue }
                out[.treesFar(t)] = d + 30
                guard d < (reach.mid + 18) * slack else { continue }
                for c in 0..<64 {
                    let x = t.x0 + Float(c % 8) * AlpsPlanter.cell, z = t.z0 + Float(c / 8) * AlpsPlanter.cell
                    let dx = max(x - p.x, p.x - x - AlpsPlanter.cell, 0), dz = max(z - p.z, p.z - z - AlpsPlanter.cell, 0), e = sqrtf(dx * dx + dz * dz)
                    if e < (reach.near + 12) * slack { out[.treesNear(t, c)] = e }
                    if e < (reach.mid + 18) * slack { out[.treesMid(t, c)] = e + 10 }
                }
            }
        }
        for t in houseTiles {
            let d = t.distance(p.x, p.z)
            if d < min(reach.built, clear) * slack { out[.houses(t)] = d + 20 }
            if d < min(reach.trim + 20, clear) * slack { out[.houseTrim(t)] = d + 25 }
            for c in houses.cells[t] ?? [] where d < reach.joinery + 40 {
                let e = AlpsHouses.distance(t, c, p.x, p.z)
                if e < (reach.joinery + 30) * slack { out[.joinery(t, c)] = e + 6 }
            }
        }
        // Roadside cells: every leg of the road that passes near, not only the one ridden.
        for (k, m) in marks.enumerated() where m.contains(where: { simd_distance($0, at) < 190 }) {
            let from = road.first + k * Self.stretchM
            for s in stride(from: from, to: min(from + Self.stretchM, road.count - 1), by: Self.sideM) {
                let c = road.station(Float(s + Self.sideM / 2)).p, d = simd_distance(SIMD2(c.x, c.z), at)
                if d < (reach.grass + 24) * slack { out[.roadside(s / Self.sideM)] = d }
                if d < 110 * slack { out[.rocks(s / Self.sideM)] = d + 5 }
            }
        }
        return out
    }

    /// Builds everything round a point before the world is shown.
    func fill(around p: SIMD3<Float>, progress: (Double) -> Void) throws {
        want = pick(p, slack: 1)
        lastPick = p
        let parts = want.sorted { $0.value < $1.value }.map(\.key).filter { present[$0] == nil }
        let batch = 24
        var at = 0
        while at < parts.count {
            try Task.checkCancellation()
            let some = Array(parts[at..<min(at + batch, parts.count)])
            nonisolated(unsafe) var nodes = [AlpsNode?](repeating: nil, count: some.count)
            let guardLock = NSLock()
            DispatchQueue.concurrentPerform(iterations: some.count) { k in
                let n = autoreleasepool { Self.delivered { make(some[k]) } }
                guardLock.lock(); nodes[k] = n; guardLock.unlock()
            }
            for (k, n) in nodes.enumerated() { hang(some[k], n) }
            at += batch
            progress(Double(min(at, parts.count)) / Double(parts.count))
        }
        finishChanges()
        drop()
        materials.sun.fill(eye: p, casters: allCasters())
        materials.placeSun()
        if warm.isEmpty, warmFrames == 0 {
            for m in materials.samples {
                var mesh = AlpsMesh(channels: m.channels)
                for k in 0..<3 { mesh.put(SIMD3(0, 0, Float(k) * 1e-4), SIMD3(0, 1, 0)) }
                mesh.tri(0, 1, 2)
                if let n = mesh.node(m.material, device: materials.device, casts: nil, grow: 50) { n.simdPosition = p; root.addChildNode(n); warm.append(n) }
            }
        }
    }

    /// Something that stays for good, with what it casts.
    func fix(_ n: AlpsNode) {
        root.addChildNode(n)
        fixed += n.allCasters
        list = nil
    }

    private func hang(_ part: Part, _ node: AlpsNode?) {
        let n = node ?? AlpsNode()
        root.addChildNode(n)
        present[part] = n
        #if DEBUG
        n.name = String("\(part)".prefix { $0 != "(" })
        if stats { labels[ObjectIdentifier(n)] = "\(part)"; hung.append((frameNo, n.name! + (seen.insert(n.name!).inserted ? " (FIRST)" : ""))) }
        #endif
        n.each { if materials.isOwn($0) { materials.shown($0) } }
        cast(part, n.allCasters)
    }

    private func take(_ node: AlpsNode) {
        node.removeFromParentNode()
        node.each { if materials.isOwn($0) { materials.gone($0) } }
    }

    private func cast(_ part: Part, _ new: [AlpsCaster]) {
        let old = casting[part] ?? []
        guard !new.isEmpty || !old.isEmpty else { return }
        casting[part] = new.isEmpty ? nil : new
        list = nil
        // (What goes was at the edge of being seen: no need to draw anything again for it alone.)
        if !new.isEmpty { materials.sun.changed(new, eye: lastEye) }
    }

    private func allCasters() -> [AlpsCaster] {
        if let list { return list }
        let all = (fixed + casting.values.flatMap { $0 }).sorted { $0.kind.rawValue < $1.kind.rawValue }
        list = all
        return all
    }
    private var lastEye = SIMD3<Float>.zero

    /// Starts a change-over; without `fades` it is done at once.
    private func change(come: [AlpsNode], go: [AlpsNode]) {
        guard !come.isEmpty || !go.isEmpty else { return }
        changes.append(Change(come: come, go: go, from: AlpsClock.now))
        #if DEBUG
        if stats { print(String(format: "alps change at %.2f: come ", AlpsClock.now), come.map(told).joined(separator: " "), "| go", go.map(told).joined(separator: " ")) }
        #endif
        for n in come { n.show(0, 0.001, materials) }
        for n in go { n.show(0.001, 1, materials) }
    }

    private func advanceChanges() {
        guard !changes.isEmpty else { return }
        let now = AlpsClock.now
        for c in changes {
            let f = Float(min((now - c.from) / Self.changeS, 1))
            for n in c.come { n.show(0, max(f, 0.001), materials) }
            for n in c.go { if f >= 1 { n.show(0, 1, materials); take(n) } else { n.show(max(f, 0.001), 1, materials) } }
        }
        changes.removeAll { now - $0.from >= Self.changeS }
    }

    private func finishChanges() {
        for c in changes {
            for n in c.come { n.show(0, 1, materials) }
            for n in c.go { n.show(0, 1, materials); take(n) }
        }
        changes = []
    }

    #if DEBUG
    /// -alpsStats: every five seconds, the longest hand-over on the render thread, the parts still missing, and the triangles
    /// hung in the scene by kind.
    private let stats = ProcessInfo.processInfo.arguments.contains("-alpsStats")
    private var drawnBefore = 0
    private var statsAt = CACurrentMediaTime(), worst = 0.0, spent = 0.0, frames = 0
    private var lastFrame = 0.0, lastWork = 0.0, hung: [(frame: Int, what: String)] = [], seen: Set<String> = [], frameNo = 0

    private var labels: [ObjectIdentifier: String] = [:]
    /// A part of the world by its name, with the metres from the rider to its middle.
    private func told(_ n: AlpsNode) -> String {
        let b = n.boundingBox, m = n.simdPosition + (SIMD3(Float(b.min.x), 0, Float(b.min.z)) + SIMD3(Float(b.max.x), 0, Float(b.max.z))) / 2
        return "\((labels[ObjectIdentifier(n)] ?? "?").replacingOccurrences(of: "CycleJames.AlpsGround.", with: ""))@\(Int(simd_distance(SIMD2(m.x, m.z), SIMD2(lastEye.x, lastEye.z))))"
    }

    /// A frame that took its time, with what had just been hung in the world.
    private func pause(_ now: Double, _ p: SIMD3<Float>) {
        frameNo += 1
        defer { lastFrame = now; hung.removeAll { $0.frame < frameNo - 3 } }
        guard lastFrame > 0, now - lastFrame > 0.09 else { return }
        print(String(format: "alps pause: %.0f ms (our own share %.1f ms) at %.0f %.0f, frame %d; new: ", (now - lastFrame) * 1000, lastWork * 1000, p.x, p.z, frameNo) + hung.map(\.what).joined(separator: ", "))
    }

    private func report() {
        let now = CACurrentMediaTime()
        guard now - statsAt > 5 else { return }
        var tris: [String: Int] = [:]
        for (part, node) in present {
            var n = 0
            node.enumerateHierarchy { c, _ in n += c.geometry?.elements.reduce(0) { $0 + $1.primitiveCount } ?? 0 }
            tris[String("\(part)".prefix { $0 != "(" }), default: 0] += n
        }
        let missing = want.keys.filter { present[$0] == nil }.count
        print(String(format: "alps stats: %.0f fps, worst hand-over %.1f ms, mean %.2f ms, %d shadow maps drawn, %d parts, %d missing, k tris ", Double(frames) / (now - statsAt),
                     worst * 1000, spent / Double(max(frames, 1)) * 1000, materials.sun.drawn - drawnBefore, present.count, missing)
              + tris.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value / 1000)" }.joined(separator: ", "))
        drawnBefore = materials.sun.drawn
        statsAt = CACurrentMediaTime(); worst = 0; spent = 0; frames = 0
    }
    #endif

    /// Once a frame, on the render thread. After a jump (the app comes back from the background, where a ride with a trainer goes
    /// on) the world is built like any other stretch, only by more hands. A frame must never wait for them: SceneKit holds the
    /// scene while it draws, and what they make can't be handed over before it lets go (`delivered`), so neither ever ended and
    /// the picture stood still for the rest of the ride. `waits`: only for debug pictures, which are drawn outside of a frame.
    func update(camera p: SIMD3<Float>, waits: Bool = false) {
        #if DEBUG
        let began = CACurrentMediaTime()
        if stats { pause(began, p) }
        defer {
            if stats {
                let t = CACurrentMediaTime() - began
                lastWork = t
                worst = max(worst, t); spent += t; frames += 1
                report()
            }
        }
        #endif
        lastEye = p
        if !warm.isEmpty {
            warmFrames += 1
            if warmFrames > 12 { warm.forEach { $0.removeFromParentNode() }; warm = [] } else { warm.forEach { $0.simdPosition = p } }
        }
        advanceChanges()
        defer { if materials.sun.update(eye: p, casters: allCasters) { materials.placeSun() } }
        if simd_distance(p, lastPick) > 260 {
            if waits {
                lock.lock(); todo = [:]; ready = [:]; picked = nil; lock.unlock()
                keep = pick(p, slack: 1.2)
                try? fill(around: p) { _ in }
                return
            }
            hurried = true
        }
        lock.lock()
        let fresh = picked
        picked = nil
        if let fresh {
            want = fresh.want; keep = fresh.keep
            todo = want.filter { present[$0.key] == nil && ready[$0.key] == nil && !busy.contains($0.key) }
            // Finished parts that the rider has already left behind.
            ready = ready.filter { want[$0.key] != nil }
            let start = min((hurried ? Self.hurriedCount : Self.workerCount) - workers, todo.count)
            workers += max(start, 0)
            // (A hurried one stops when nothing is left to do, like the others.)
            for _ in 0..<max(start, 0) { queue.async(qos: hurried ? .userInitiated : .utility, flags: .enforceQoS) { [weak self] in self?.work() } }
        } else if hurried, simd_distance(p, lastPick) <= 260, !picking, todo.isEmpty, busy.isEmpty, ready.isEmpty {
            hurried = false
        }
        // (Choosing what to build is a few milliseconds' work: not here.)
        if simd_distance(p, lastPick) > 7, !picking {
            picking = true
            lastPick = p
            queue.async { [weak self] in
                guard let self else { return }
                let w = pick(p, slack: 1), k = pick(p, slack: 1.2)
                lock.lock(); picked = (w, k); picking = false; lock.unlock()
            }
        }
        let done = ready
        lock.unlock()
        guard !done.isEmpty || fresh != nil else { return }
        var used: [Part] = []
        for (part, node) in done where !part.isBase {
            hang(part, node); used.append(part)
            if part.comes { change(come: [node], go: []) }
            if used.count == (hurried ? 12 : 3) { break }
        }
        // (One change-over of the ground at a time.)
        if !changes.contains(where: { !$0.go.isEmpty }) {
            let missing = want.keys.filter { $0.isBase && present[$0] == nil }
            if !missing.isEmpty, missing.allSatisfy({ done[$0] != nil }) {
                var come: [AlpsNode] = [], go: [AlpsNode] = []
                for part in missing { hang(part, done[part]); used.append(part); come.append(present[part]!) }
                for (part, node) in present where part.isBase && want[part] == nil { go.append(node); present[part] = nil; cast(part, []) }
                change(come: come, go: go)
            }
        }
        if !used.isEmpty { lock.lock(); for part in used { ready[part] = nil }; lock.unlock() }
        if fresh != nil { drop() }
    }

    /// Lets go of what lies well behind.
    private func drop() {
        let whole = want.keys.allSatisfy { !$0.isBase || present[$0] != nil }
        for (part, node) in present where want[part] == nil && (part.isBase ? whole : keep[part] == nil) {
            take(node)
            present[part] = nil
            cast(part, [])
        }
    }

    private func work() {
        while true {
            lock.lock()
            guard let next = todo.min(by: { $0.value < $1.value })?.key else { workers -= 1; lock.unlock(); return }
            todo[next] = nil
            busy.insert(next)
            lock.unlock()
            let node = autoreleasepool { Self.delivered { make(next) } } ?? AlpsNode()
            lock.lock()
            busy.remove(next)
            ready[next] = node
            lock.unlock()
        }
    }

    /// Builds something for the scene on a thread of its own, with all it told SceneKit delivered before it is handed on.
    /// SceneKit keeps what a thread tells it until that thread's transaction ends, and on a queue nothing ends it: a part's own
    /// material arrived after the render thread had put its fader on, and took its place. Whatever should have faded in during
    /// a ride was there at once.
    static func delivered<T>(_ build: () -> T) -> T {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 0
        defer { SCNTransaction.commit() }
        return build()
    }

    // MARK: Parts

    #if DEBUG
    private static let hidden: [String] = {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-alpsHide"), i + 1 < args.count else { return [] }
        return args[i + 1].split(separator: ",").map(String.init)
    }()
    #endif

    private func make(_ part: Part) -> AlpsNode? {
        let device = materials.device
        #if DEBUG
        // -alpsHide ground,trees: builds the world without those parts, to see what a stray surface belongs to.
        if !Self.hidden.isEmpty, Self.hidden.contains(where: { "\(part)".hasPrefix($0) }) { return nil }
        #endif
        switch part {
        case .ground(let q, let look):
            if look == 0, let range = ground.range?.mesh(q, fine: reach.split >= 1) {
                let n = range.mesh.node(materials.range, device: device, casts: .solid)
                n?.fader = materials.fader(.range)
                n?.simdPosition = SIMD3(q.x0, range.base, q.z0)
                return n
            }
            let built = ground.mesh(q, skip: look == 3 ? 1 : look == 2 ? 2 : 4)
            var material = materials.wideGround, fader: SCNMaterial?
            if look > 0, let photo = photos.texture(q.tile, scale: look >= 2 ? 1 : 2) {
                material = materials.photoGround(q.tile, photo)
                fader = materials.fader(.photo, like: material)
            }
            let n = built.mesh.node(material, device: device, casts: .solid)
            n?.fader = fader ?? materials.fader(.wide)
            n?.simdPosition = SIMD3(q.x0, built.base, q.z0)
            return n
        case .road(let k, let near):
            let from = road.first + k * Self.stretchM, m = road.stretch(from, min(from + Self.stretchM, road.count - 1), step: near ? 1 : 4)
            let n = AlpsNode()
            for (mesh, mat, stuff) in [(m.road, materials.road, AlpsMaterials.Stuff.road), (m.verge, materials.verge, .verge), (m.built, materials.built, .built)] {
                if let c = mesh.node(mat, device: device, casts: .solid) { c.fader = materials.fader(stuff); n.addChildNode(c) }
            }
            n.simdPosition = m.origin
            return n
        case .treesNear(let t, let c), .treesMid(let t, let c):
            var near = false
            if case .treesNear = part { near = true }
            guard let base = planter.stand(t).first?.y else { return nil }
            let n = planter.cell(t, c % 8, c / 8, near: near, base: base).node(near ? materials.treesNear : materials.treesMid, device: device, casts: near ? .near : .mid, grow: 0.5)
            n?.simdPosition = SIMD3(t.x0, base, t.z0)
            return n
        case .treesFar(let t):
            guard let base = planter.stand(t).first?.y else { return nil }
            let n = planter.pictures(t, base: base).node(materials.treesFar, device: device, casts: .picture, grow: 6)
            n?.simdPosition = SIMD3(t.x0, base, t.z0)
            return n
        case .roadside(let k), .rocks(let k):
            let s = k * Self.sideM, o = road.station(Float(s + Self.sideM / 2)).p
            let m = planter.roadside(s, min(s + Self.sideM, road.count - 1), origin: o)
            var n: AlpsNode?
            if case .roadside = part { n = m.plants.node(materials.grass, device: device, casts: .tuft, grow: 0.3) }
            else { n = m.rocks.node(materials.built, device: device, casts: .solid); n?.fader = materials.fader(.built) }
            n?.simdPosition = o
            return n
        case .houses(let t):
            guard let m = houses.mesh(t, .shell) else { return nil }
            let n = m.mesh.node(materials.houses.shell, device: device, casts: .solid)
            n?.fader = materials.fader(.house)
            n?.simdPosition = SIMD3(t.x0, m.base, t.z0)
            return n
        case .houseTrim(let t):
            // (These cast nothing: close by the joinery does, and where only they are left the walls' and roofs' shadows are all one sees.)
            guard let m = houses.mesh(t, .afar) else { return nil }
            let n = m.mesh.node(materials.houses.afar, device: device, casts: nil)
            n?.simdPosition = SIMD3(t.x0, m.base, t.z0)
            return n
        case .joinery(let t, let c):
            guard let m = houses.mesh(t, .close, cell: c) else { return nil }
            let n = m.mesh.node(materials.houses.close, device: device, casts: .solid)
            n?.simdPosition = SIMD3(t.x0, m.base, t.z0)
            return n
        }
    }
}
