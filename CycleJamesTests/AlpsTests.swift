import Metal
import simd
import XCTest
@testable import CycleJames

/// The Stelvio: its gradients against the survey and at the trainer, its weather, and the files its world is streamed from.
final class AlpsTests: XCTestCase {
    private struct World {
        let bundle: CourseBundle, alps: AlpsFile, dir: URL, land: AlpsLand
    }

    private static let world: World? = {
        guard let b = try? CourseBundle.load(id: "stelvio"), let a = b.course.alps,
              let land = try? AlpsLand(url: b.directory.appendingPathComponent(a.tiles)) else { return nil }
        return World(bundle: b, alps: a, dir: b.directory, land: land)
    }()

    private func world() throws -> World { try XCTUnwrap(Self.world, "the Stelvio's files don't load") }

    // MARK: Gradient

    /// The gradient the rider is shown and the trainer is sent is the slope of the road drawn: summed, it climbs what the
    /// road climbs, over every 100 m and in all.
    func test_gradeSumsToTheClimb() throws {
        let r = try world().bundle.route
        var worst = 0.0, total = 0.0, s = 0.0
        while s + 100 <= r.length {
            let rise = (0..<100).reduce(0.0) { $0 + r.grade(at: s + Double($1) + 0.5) / 100 }
            worst = max(worst, abs(rise - (r.elevation(at: s + 100) - r.elevation(at: s))))
            total += rise
            s += 100
        }
        XCTAssertLessThan(worst, 0.25, "metres over 100 m of road")
        XCTAssertEqual(total, r.elevation(at: s) - r.elevation(at: 0), accuracy: 1.0)
    }

    /// Against the survey itself: the province's LiDAR ground under the road, away from bridges and galleries, where it
    /// sees the valley floor or a roof instead.
    func test_roadFollowsTheSurvey() throws {
        let w = try world(), r = w.bundle.route
        let corridor = try AlpsCorridor(url: w.dir.appendingPathComponent(w.alps.corridor))
        XCTAssertEqual(corridor.count, r.count)
        func ground(_ s: Double) -> Double? {
            let p = r.planar(at: s)
            return w.land.height(Float(p.x), Float(-p.y)).map(Double.init)
        }
        var off: [Double] = [], slope: [Double] = []
        for s in stride(from: 200.0, to: r.length - 300, by: 25) {
            guard !corridor.structure[max(Int(s) - 40, 0)..<min(Int(s) + 240, corridor.count)].contains(where: { $0 != 0 }) else { continue }
            guard let a = ground(s), let b = ground(s + 200) else { return XCTFail("no land under the road at \(s)") }
            off.append(abs(a - r.elevation(at: s)))
            slope.append(abs((b - a) / 2 - (r.elevation(at: s + 200) - r.elevation(at: s)) / 2))
        }
        XCTAssertGreaterThan(off.count, 700)
        off.sort(); slope.sort()
        XCTAssertLessThan(off[off.count / 2], 0.25, "median metres off the survey")
        XCTAssertLessThan(off[off.count * 95 / 100], 0.9)
        XCTAssertLessThan(slope[slope.count / 2], 0.15, "median gradient error over 200 m, in points")
        XCTAssertLessThan(slope[slope.count * 95 / 100], 0.6)
    }

    /// Ridden from bottom to top, the trainer is told the road's own gradient (difficulty 100 %), within the BLE rate limit's lag.
    @MainActor
    func test_trainerFeelsTheRoad() throws {
        final class Fake: TrainerSimControl {
            var autoReconnectEnabled = false
            func setSimulation(grade: Double, crr: Double, cw: Double) -> Bool { true }
            func startTraining() {}
            func stopTraining() {}
            func requestControlIfNeeded() {}
        }
        let w = try world(), r = w.bundle.route, fake = Fake(), bridge = TrainerSimBridge(target: fake)
        bridge.begin()
        var worst = 0.0, sum = 0.0, n = 0.0, t = 0.0, s = w.bundle.climb.startS, top = 0.0
        while s < w.bundle.climb.endS {                                      // 12 km/h, ten times a second
            bridge.update(courseGradePct: r.grade(at: s + 3), crr: 0.004, now: t)
            let here = r.grade(at: s)
            worst = max(worst, abs(bridge.lastSentGradePct - here)); sum += bridge.lastSentGradePct; n += 1
            top = max(top, bridge.lastSentGradePct)
            s += 12 / 3.6 / 10; t += 0.1
        }
        XCTAssertEqual(sum / n, 7.58, accuracy: 0.05, "average gradient sent")
        XCTAssertLessThan(worst, 3.0, "never far from the road under the wheel")
        XCTAssertGreaterThan(top, 13); XCTAssertLessThan(top, 16)
    }

    func test_hairpinsCountDownToThePass() throws {
        let w = try world(), bends = w.alps.hairpins
        XCTAssertEqual(bends.map(\.number), Array((1...48).reversed()))
        XCTAssertEqual(bends.map(\.s), bends.map(\.s).sorted())
        for b in bends { XCTAssertEqual(b.elevM, w.bundle.route.elevation(at: b.s), accuracy: 0.5) }
    }

    func test_longClimbOffersStarts() throws {
        let stelvio = try XCTUnwrap(CourseCatalog.summary(id: "stelvio")), poggio = try XCTUnwrap(CourseCatalog.summary(id: "poggio"))
        let points = CourseStartPoint.points(for: stelvio)
        XCTAssertEqual(points.map(\.name), ["Prato allo Stelvio", "Trafoi", "Franzenshöhe"])
        XCTAssertEqual(points[0].s, 0)
        XCTAssertEqual(points[0].distanceM, 24_300, accuracy: 1)
        XCTAssertEqual(points[0].gainM, 1841, accuracy: 2)
        XCTAssertEqual(points[2].distanceM, 6572, accuracy: 1)
        XCTAssertEqual(points[2].gainM, 569, accuracy: 10)
        XCTAssertTrue(CourseStartPoint.points(for: poggio).isEmpty)
        XCTAssertLessThan(stelvio.profile.count, 520, "points in the profile chart")
    }

    // MARK: Weather

    /// Sun at the bottom, snowfall at the top, and nothing jumps on the way.
    func test_weatherFollowsTheHeight() {
        for low: Float in [916, 1200, 1500, 1700] {
            XCTAssertEqual(AlpsWeather.sun(low), 1); XCTAssertEqual(AlpsWeather.storm(low), 0)
            XCTAssertEqual(AlpsWeather.snowfall(low), 0); XCTAssertEqual(AlpsWeather.bankDepth(low), 0)
        }
        XCTAssertEqual(AlpsWeather.snowfall(2757), 1); XCTAssertEqual(AlpsWeather.storm(2757), 1)
        XCTAssertLessThan(AlpsWeather.sun(2757), 0.15)
        XCTAssertGreaterThan(AlpsWeather.snowfall(2280), 0.2)
        for f in [AlpsWeather.sun, AlpsWeather.storm, AlpsWeather.snowfall, AlpsWeather.skyLight] {
            for h in stride(from: Float(900), to: 2760, by: 5) { XCTAssertLessThan(abs(f(h + 5) - f(h)), 0.02) }
        }
    }

    /// The shaders repeat the weather's numbers; these are the ones they must share.
    func test_shadersShareTheWeather() {
        let lib = AlpsShaders.lib
        XCTAssertTrue(lib.contains("alS(1780.0, 2460.0, alt)"))
        XCTAssertEqual(AlpsWeather.storm(1780), 0); XCTAssertEqual(AlpsWeather.storm(2460), 1)
        XCTAssertTrue(lib.contains("mix(10.08581, 6.80239, alS(1720.0, 2560.0, alt))"))
        XCTAssertEqual(log(AlpsWeather.airLength(1720)), 10.08581, accuracy: 1e-3)
        XCTAssertEqual(log(AlpsWeather.airLength(2560)), 6.80239, accuracy: 1e-3)
        let s = AlpsWeather.toSun
        XCTAssertTrue(lib.contains("float3(\(s.x), \(s.y), \(s.z))"))
        XCTAssertEqual(simd_length(s), 1, accuracy: 1e-5)
    }

    // MARK: Shadows

    /// However the rider moves, a map's texels stay where they are on the ground: its middle goes by whole ones.
    func test_shadowMapsKeepToTheGround() {
        var r = WorldRandom(seed: 12)
        for size in [1024, 1536, 2048] {
            for k in AlpsSunMap.halves.indices {
                let texel = 2 * AlpsSunMap.halves[k] / Float(size)
                for _ in 0..<40 {
                    let eye = SIMD3<Float>(r.range(-6000, 6000), r.range(900, 2800), r.range(-6000, 6000)), m = AlpsSunMap.middle(eye, level: k, size: size)
                    for v in [m.x, m.y] { XCTAssertEqual((v / texel).rounded() * texel, v, accuracy: 2e-3) }
                    XCTAssertLessThan(abs(m.x - simd_dot(eye, AlpsWeather.sunRight)), texel); XCTAssertLessThan(abs(m.y - simd_dot(eye, AlpsWeather.sunUp)), texel)
                }
            }
        }
        // Each map hands over to the next before it ends, and the next is there by then.
        for k in 1..<5 { XCTAssertLessThan(AlpsSunMap.halves[k - 1] * AlpsSunMap.fades.to, AlpsSunMap.halves[k] * AlpsSunMap.fades.from) }
    }

    func test_shadersShareTheShadowMaps() {
        for list in [AlpsSunMap.halves, AlpsSunMap.depths] {
            XCTAssertTrue(AlpsShaders.sunLib.contains("{ " + list.map { "\($0)" }.joined(separator: ", ") + " }"))
        }
        XCTAssertTrue(AlpsShaders.sunLib.contains("H[k] * \(AlpsSunMap.fades.from), H[k] * \(AlpsSunMap.fades.to)"))
        XCTAssertTrue(AlpsShaders.hasLightHook, "SceneKit's light stage no longer works as sunLight needs: the shade falls back to the surface's colour")
    }

    /// A slab ten metres over the ground shades the ground where the sunlight through it lands, in every map, and nothing beside it.
    func test_shadeFallsAwayFromTheSun() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), size = 1024
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 4, height: 4, mipmapped: false)
        let blank = try XCTUnwrap(device.makeTexture(descriptor: d))
        let sun = try XCTUnwrap(AlpsSunMap(device: device, size: size, foliage: blank, impostor: blank, alpha: (0.2, 0.2), handOver: (36, 120, 46)))
        let at = SIMD3<Float>(500, 1400, -300)
        var mesh = AlpsMesh.built()
        mesh.box(SIMD3(0, 10, 0), SIMD3(9, 0, 0), SIMD3(0, 0.5, 0), SIMD3(0, 0, 9), .stone, .one, bottom: true)
        let v = try XCTUnwrap(mesh.v.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        let i = try XCTUnwrap(mesh.i.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
        var slab = AlpsCaster(kind: .solid, vertices: v, indices: i, count: mesh.i.count, wide: true, stride: mesh.stride, middle: SIMD3(0, 10, 0), radius: 14)
        slab.origin = at
        sun.fill(eye: at + SIMD3(3, 2, 5), casters: [slab])

        let w = size * AlpsSunMap.columns, h = size * AlpsSunMap.rows
        let out = try XCTUnwrap(device.makeBuffer(length: w * h * 2, options: .storageModeShared)), b = try XCTUnwrap(device.makeCommandQueue()?.makeCommandBuffer())
        let blit = try XCTUnwrap(b.makeBlitCommandEncoder())
        blit.copy(from: sun.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: w * 2, destinationBytesPerImage: w * h * 2)
        blit.endEncoding(); b.commit(); b.waitUntilCompleted()
        let px = out.contents().bindMemory(to: UInt16.self, capacity: w * h)
        /// As `alSunAt` looks it up: whether something stands between a place and the sun.
        func shaded(_ p: SIMD3<Float>, _ k: Int) -> Bool {
            let l = sun.levels[k], texel = 2 * AlpsSunMap.halves[k] / Float(size), place = Int(l.w)
            let x = Int((simd_dot(p, AlpsWeather.sunRight) - l.x) / texel + Float(size) / 2), y = Int((l.y - simd_dot(p, AlpsWeather.sunUp)) / texel + Float(size) / 2)
            let stored = Float(px[(place / 3 * size + y) * w + place % 3 * size + x]) / 65_535
            return stored > (simd_dot(p, AlpsWeather.toSun) - l.z) / AlpsSunMap.depths[k] * 0.5 + 0.5 + 1 / AlpsSunMap.depths[k]
        }
        let s = AlpsWeather.toSun, foot = at - SIMD3(s.x, 0, s.z) / s.y * 10
        for k in 0..<5 {
            XCTAssertTrue(shaded(foot, k), "map \(k): under the slab, along the sunlight")
            for off in [SIMD3<Float>(16, 0, 0), SIMD3(-16, 0, 0), SIMD3(0, 0, 16), SIMD3(0, 0, -16)] { XCTAssertFalse(shaded(foot + off, k), "map \(k): beside it") }
            XCTAssertFalse(shaded(at + SIMD3(0, 11, 0), k), "map \(k): on top of it")
        }
    }

    // MARK: Files

    func test_landTilesMeet() throws {
        let w = try world()
        XCTAssertGreaterThan(w.land.tiles.count, 200)
        // Neighbours of one resolution share their edge exactly, or the ground would show cracks.
        var checked = 0
        for t in w.land.tiles.sorted(by: { ($0.i, $0.j) < ($1.i, $1.j) }) where checked < 25 {
            let e = AlpsTile(i: t.i + 1, j: t.j)
            guard let a = w.land.grid(t), let b = w.land.grid(e), a.side == b.side else { continue }
            for r in 1..<(a.side - 1) { XCTAssertEqual(a.true_[r * a.side + a.side - 2], b.true_[r * b.side + 1], accuracy: 0.03, "\(t) row \(r)") }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 10)
    }

    /// Every stretch of road, at both levels, with its verges and walls: finite, whole, and no steeper joint than the ground's.
    func test_roadMeshesEverywhere() throws {
        let w = try world()
        let photos = try XCTUnwrap(AlpsPhotos(dir: w.dir.appendingPathComponent(w.alps.photoDir), gutter: w.alps.photoGutterPx))
        let sky = try AlpsSkyView(url: w.dir.appendingPathComponent(w.alps.sky), header: w.bundle.course.terrain.near)
        let road = AlpsRoad(bundle: w.bundle, corridor: try AlpsCorridor(url: w.dir.appendingPathComponent(w.alps.corridor)), land: w.land, photos: photos, sky: sky)
        for s in stride(from: 0, to: road.count - 1, by: 1024) {
            for step in [1, 4] {
                let m = road.stretch(s, min(s + 256, road.count - 1), step: step)
                for (name, mesh) in [("road", m.road), ("verge", m.verge), ("built", m.built)] {
                    XCTAssertTrue(mesh.v.allSatisfy(\.isFinite), "\(name) at \(s)")
                    XCTAssertTrue(mesh.i.allSatisfy { Int($0) < mesh.count }, "\(name) at \(s)")
                }
                // The carriageway faces up.
                for q in stride(from: 0, to: m.road.count, by: 7) { XCTAssertGreaterThan(m.road.v[q * m.road.stride + 4], 0.9) }
            }
        }
    }

    /// The land stops where the road's verges begin, hairpins and all: nowhere does it lie across the tarmac or stand in
    /// front of a wall, and where the two meet they meet at one height.
    func test_landKeepsOffTheRoad() throws {
        let w = try world()
        let photos = try XCTUnwrap(AlpsPhotos(dir: w.dir.appendingPathComponent(w.alps.photoDir), gutter: w.alps.photoGutterPx))
        let sky = try AlpsSkyView(url: w.dir.appendingPathComponent(w.alps.sky), header: w.bundle.course.terrain.near)
        let road = AlpsRoad(bundle: w.bundle, corridor: try AlpsCorridor(url: w.dir.appendingPathComponent(w.alps.corridor)), land: w.land, photos: photos, sky: sky)
        let ground = try AlpsGround(bundle: w.bundle, land: w.land, sky: sky, road: road)
        var joined = 0
        // The first hairpins above Trafoi, the one at Franzenshöhe and the last ones below the pass.
        for n in [42, 22, 3] {
            let s = try XCTUnwrap(w.alps.hairpins.first { $0.number == n }).s
            let p = road.station(Float(s)).p, t = AlpsTile(x: p.x, z: p.z)
            let (m, base) = ground.mesh(.init(level: 0, i: t.i, j: t.j), skip: 1)
            XCTAssertTrue(m.v.allSatisfy(\.isFinite))
            func at(_ i: Int) -> SIMD3<Float> { let o = Int(m.i[i]) * m.stride; return SIMD3(m.v[o] + t.x0, m.v[o + 1] + base, m.v[o + 2] + t.z0) }
            var worst: Float = 0, step: Float = 0
            for k in stride(from: 0, to: m.i.count, by: 3) {
                let c = (at(k) + at(k + 1) + at(k + 2)) / 3
                if let e = road.rim(c.x, c.z) { worst = min(worst, e.gap) }
                if let e = road.rim(at(k).x, at(k).z), abs(e.gap) < 0.02 { step = max(step, abs(at(k).y - e.y)); joined += 1 }
            }
            XCTAssertGreaterThan(worst, -0.35, "metres the land reaches over the verge near \(s)")
            XCTAssertLessThan(step, 0.25, "metres between the land and the verge near \(s)")
        }
        XCTAssertGreaterThan(joined, 300)
    }

    /// The camera keeps clear of the ground as surveyed. The near raster has the forest on it: read there, the roadside, moto
    /// and orbit shots would be lifted over trees that are only looked through.
    func test_cameraKnowsTheGroundFromTheForest() throws {
        let w = try world(), r = w.bundle.route, clearance = CameraClearance(bundle: w.bundle)
        var lifted = 0
        for s in stride(from: 50.0, to: r.length - 50, by: 50) {
            let p = r.planar(at: s), d = r.direction(at: s), off = r.width(at: s) / 2 + 3
            for side in [-1.0, 1.0] {
                let e = p.x + d.y * side * off, n = p.y - d.x * side * off
                guard let h = w.land.height(Float(e), Float(-n)) else { XCTFail("no land beside the road at \(s)"); continue }
                XCTAssertEqual(clearance.terrain(east: e, north: n), h, accuracy: 0.01, "at \(s)")
                if w.bundle.terrainNear.sample(east: e, north: n) > h + 2 { lifted += 1 }
            }
        }
        XCTAssertGreaterThan(lifted, 50, "places where the forest's height would have lifted the camera")
    }

    func test_treesAndHousesLoad() throws {
        let w = try world()
        let map = try AlpsForestMap(url: w.dir.appendingPathComponent(w.alps.trees)), houses = try AlpsHouses(url: w.dir.appendingPathComponent(w.alps.buildings))
        let kinds = try XCTUnwrap(AlpsTrees(textures: WorldTextures(limit: 512)))
        XCTAssertEqual(kinds.kinds.count, 13)
        var trees = 0
        for t in w.land.tiles {
            for tree in map.trees(t) {
                trees += 1
                if trees % 97 == 0 {
                    XCTAssertNotNil(kinds.kind(tree))
                    XCTAssertTrue((0...AlpsTile.size + 1).contains(tree.x) && (0...AlpsTile.size + 1).contains(tree.z))
                    if let h = w.land.height(t.x0 + tree.x, t.z0 + tree.z) { XCTAssertEqual(tree.y, h, accuracy: 3, "\(t)") }
                }
            }
        }
        XCTAssertGreaterThan(trees, 390_000)
        XCTAssertGreaterThan(houses.tiles.count, 80)
        for t in houses.tiles {
            let m = try XCTUnwrap(houses.mesh(t), "\(t)").mesh
            XCTAssertTrue(m.v.allSatisfy(\.isFinite)); XCTAssertTrue(m.i.allSatisfy { Int($0) < m.count })
        }
    }

    /// The catalogue decodes every course file on the first look at the list; the longest climb mustn't make that felt.
    func test_courseFileDecodesQuickly() throws {
        let start = CFAbsoluteTimeGetCurrent()
        let c = CourseSummary(course: try CourseBundle.loadCourseFile(id: "stelvio"))
        XCTAssertEqual(c.name, "Passo dello Stelvio")
        let t = CFAbsoluteTimeGetCurrent() - start
        print(String(format: "stelvio summary in %.0f ms", t * 1000))
        XCTAssertLessThan(t, 1.0)
    }
}
