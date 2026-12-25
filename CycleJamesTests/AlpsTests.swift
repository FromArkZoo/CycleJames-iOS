import Metal
import os
import SceneKit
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
        let sun = try XCTUnwrap(AlpsSunMap(device: device, size: size, leaves: blank, far: blank, handOver: (26, 78, 46)))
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
        for s in [road.first] + stride(from: 0, to: road.count - 1, by: 1024) {
            for step in [1, 4] {
                let m = road.stretch(s, min(s + 256, road.count - 1), step: step)
                for (name, mesh) in [("road", m.road), ("verge", m.verge), ("built", m.built)] {
                    XCTAssertTrue(mesh.v.allSatisfy(\.isFinite), "\(name) at \(s)")
                    XCTAssertTrue(mesh.i.allSatisfy { Int($0) < mesh.count }, "\(name) at \(s)")
                }
                // It runs on a little under the next: between two meshes that only met, points of sky came through.
                let end = road.station(Float(min(s + 256, road.count - 1)))
                let past = stride(from: 0, to: m.road.v.count, by: m.road.stride).map { simd_dot(SIMD3(m.road.v[$0], m.road.v[$0 + 1], m.road.v[$0 + 2]) + m.origin - end.p, end.ahead) }.max()
                XCTAssertGreaterThan(try XCTUnwrap(past), 0.3, "at \(s)")
                // What the tarmac's pictures run by goes on from one mesh to the next: whole rounds less than the way along the ride,
                // and few enough of them that a millimetre still counts.
                for q in stride(from: 0, to: m.road.count, by: 11) {
                    let o = q * m.road.stride + 6, along = m.road.v[o + 1], here = m.road.v[o + 4]
                    XCTAssertEqual((along - here).remainder(dividingBy: Float(AlpsTarmac.round)), 0, "at \(s)")
                    XCTAssertTrue(here >= 0 && here < Float(2 * AlpsTarmac.round), "at \(s)")
                    XCTAssertLessThan(abs(m.road.v[o + 5]), 0.3, "the sharpest hairpin turns within four metres or so")
                    XCTAssertTrue(m.road.v[o + 6] >= 0 && m.road.v[o + 7] >= 0)
                }
                // The carriageway faces up.
                for q in stride(from: 0, to: m.road.count, by: 7) { XCTAssertGreaterThan(m.road.v[q * m.road.stride + 4], 0.9) }
            }
        }
    }

    /// The tarmac's scans load as the layers its shader counts on, whole and at half size, and noise and strips begin again together.
    func test_tarmacLoads() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertEqual(AlpsTarmac.stones.count, 2); XCTAssertEqual(AlpsTarmac.strips.count, 3)
        for (names, wide, high) in [(AlpsTarmac.stones, 2048, 2048), (AlpsTarmac.strips, 1024, 4096)] {
            for skip in [0, 1] {
                let t = try XCTUnwrap(AlpsMaterials.stack(names.map { AlpsMaterials.packed($0, srgb: false, device: device, skip: skip) }, device: device), "\(names)")
                XCTAssertEqual([t.width, t.height, t.arrayLength], [wide >> skip, high >> skip, names.count])
                XCTAssertGreaterThan(t.mipmapLevelCount, 7, "without its smaller copies it would glitter in the distance")
            }
        }
        // Every step the shader takes along the road, in noise (32 to a round) or strips, fits a whole number of times into a round.
        let steps = try NSRegularExpression(pattern: #"lane \* (?:float2\([\d.]+, ([\d.]+)\)|([\d.]+))|sl \* ([\d.]+)"#), code = AlpsShaders.roadSurface as NSString
        var met = 0
        for m in steps.matches(in: code as String, range: NSRange(location: 0, length: code.length)) {
            let k = try XCTUnwrap((1...3).map { m.range(at: $0) }.first { $0.location != NSNotFound }), step = try XCTUnwrap(Double(code.substring(with: k)))
            XCTAssertEqual((step * Double(AlpsTarmac.round) / 32).truncatingRemainder(dividingBy: 1), 0, code.substring(with: m.range))
            met += 1
        }
        XCTAssertGreaterThan(met, 6)
    }

    /// SceneKit binds eight textures of ours to a material. A ninth is dropped without a word, and the shader reads nothing.
    func test_materialsKeepToEightTextures() {
        for (name, code) in [("road", AlpsShaders.roadSurface), ("ground", AlpsShaders.groundSurface(wide: false)), ("wide ground", AlpsShaders.groundSurface(wide: true)),
                             ("range", AlpsShaders.rangeSurface), ("built", AlpsShaders.builtSurface), ("houses", AlpsShaders.houseSurface)] {
            let own = code.components(separatedBy: "#pragma arguments").last?.components(separatedBy: "#pragma body").first ?? ""
            let count = own.split(separator: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("texture") }.count
            XCTAssertTrue((1...8).contains(count), "\(name) has \(count)")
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

    /// No sky shows through the ground, or where the ground meets the road: the land has no seams there, wherever it stops the
    /// road's own strips lie over its edge, and it stays under the bridges. (The Stelvio's start showed blue behind the rider.)
    func test_groundHasNoHoles() throws {
        let w = try world()
        let photos = try XCTUnwrap(AlpsPhotos(dir: w.dir.appendingPathComponent(w.alps.photoDir), gutter: w.alps.photoGutterPx))
        let sky = try AlpsSkyView(url: w.dir.appendingPathComponent(w.alps.sky), header: w.bundle.course.terrain.near)
        let road = AlpsRoad(bundle: w.bundle, corridor: try AlpsCorridor(url: w.dir.appendingPathComponent(w.alps.corridor)), land: w.land, photos: photos, sky: sky)
        let ground = try AlpsGround(bundle: w.bundle, land: w.land, sky: sky, road: road)
        XCTAssertLessThan(road.first, -50, "metres of road before the start")
        var at = [road.first + 1, 3_480, 3_840, 12_290, 13_460, 18_840, 20_600, 21_440, 23_420, w.bundle.course.route.east.count, road.count - 2]
        at += (1..<road.count - 1).filter { road.corridor.structure($0) == 1 && road.corridor.structure($0 - 1) != 1 }
        let places = Set(at.map { AlpsTile(x: road.station(Float($0)).p.x, z: road.station(Float($0)).p.z) })
        struct Cell: Hashable { var x, z: Int32 }
        func cell(_ x: Float, _ z: Float) -> Cell { Cell(x: Int32((x / 2).rounded(.down)), z: Int32((z / 2).rounded(.down))) }
        for t in places {
            let near = (road.first..<road.count).filter { let p = road.station(Float($0)).p; return t.distance(p.x, p.z) < 20 }
            // The strips over this tile, by where they lie, and the tarmac alone.
            typealias Strips = [Cell: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)]]
            var strips: Strips = [:], tarmac: Strips = [:]
            var k = 0
            while k < near.count {
                var e = k
                while e + 1 < near.count, near[e + 1] == near[e] + 1, e - k < 128 { e += 1 }
                let m = road.stretch(near[k], near[e], step: 1)
                for (mesh, paved) in [(m.road, true), (m.verge, false)] {
                    func p(_ i: Int) -> SIMD3<Float> { let o = Int(mesh.i[i]) * mesh.stride; return SIMD3(mesh.v[o], mesh.v[o + 1], mesh.v[o + 2]) + m.origin }
                    for q in stride(from: 0, to: mesh.i.count, by: 3) {
                        let a = p(q), b = p(q + 1), c = p(q + 2), lo = cell(min(a.x, b.x, c.x), min(a.z, b.z, c.z)), hi = cell(max(a.x, b.x, c.x), max(a.z, b.z, c.z))
                        for x in lo.x...hi.x { for z in lo.z...hi.z { strips[Cell(x: x, z: z), default: []].append((a, b, c)); if paved { tarmac[Cell(x: x, z: z), default: []].append((a, b, c)) } } }
                    }
                }
                k = e == k ? e + 1 : e
            }
            /// How high the strips lie at a place, the highest of them; within a hand's breadth beside them too.
            func strip(_ x: Float, _ z: Float, of some: Strips? = nil) -> Float? {
                var top: Float?
                for (a, b, c) in (some ?? strips)[cell(x, z)] ?? [] {
                    let d = (b.x - a.x) * (c.z - a.z) - (c.x - a.x) * (b.z - a.z)
                    guard abs(d) > 1e-6 else { continue }
                    let u = ((x - a.x) * (c.z - a.z) - (c.x - a.x) * (z - a.z)) / d, v = ((b.x - a.x) * (z - a.z) - (x - a.x) * (b.z - a.z)) / d
                    if u >= -0.02, v >= -0.02, u + v <= 1.02 { top = max(top ?? -.greatestFiniteMagnitude, a.y + (b.y - a.y) * u + (c.y - a.y) * v) }
                }
                return top
            }
            let (m, base) = ground.mesh(.init(level: 0, i: t.i, j: t.j), skip: 1)
            func v(_ i: UInt32) -> SIMD3<Float> { let o = Int(i) * m.stride; return SIMD3(m.v[o] + t.x0, m.v[o + 1] + base, m.v[o + 2] + t.z0) }
            // Every edge of the land's triangles by the road.
            var edges: [(a: SIMD3<Float>, b: SIMD3<Float>, face: Int)] = [], by: [Cell: [Int]] = [:]
            for q in stride(from: 0, to: m.i.count, by: 3) {
                for e in 0..<3 {
                    let a = v(m.i[q + e]), b = v(m.i[q + (e + 1) % 3])
                    guard road.rim(a.x, a.z) != nil || road.rim(b.x, b.z) != nil else { continue }
                    let lo = cell(min(a.x, b.x) - 0.1, min(a.z, b.z) - 0.1), hi = cell(max(a.x, b.x) + 0.1, max(a.z, b.z) + 0.1)
                    for x in lo.x...hi.x { for z in lo.z...hi.z { by[Cell(x: x, z: z), default: []].append(edges.count) } }
                    edges.append((a, b, q))
                }
            }
            // (In the middle of two hairpins there are shorter ones, which nobody on the road can see.)
            var open = 0, holes: [String] = []
            for e in edges {
                let c = (e.a + e.b) / 2
                guard (road.rim(c.x, c.z)?.gap ?? 9) < 2, simd_length(e.a - e.b) > 0.5, c.x - t.x0 > 0.1, t.x0 + AlpsTile.size - c.x > 0.1, c.z - t.z0 > 0.1, t.z0 + AlpsTile.size - c.z > 0.1 else { continue }
                let met = (by[cell(c.x, c.z)] ?? []).contains { i in
                    let o = edges[i]
                    guard o.face != e.face else { return false }
                    let d = o.b - o.a, u = min(max(simd_dot(c - o.a, d) / max(simd_length_squared(d), 1e-9), 0), 1)
                    return simd_length(o.a + d * u - c) < 0.02
                }
                if met { continue }
                // The land's own edge: there it hangs down under a strip.
                open += 1
                if let y = strip(c.x, c.z), y > c.y { continue }
                holes.append(String(format: "%.1f %.1f %.1f, %.2f m long", c.x, c.y, c.z, simd_length(e.a - e.b)))
            }
            XCTAssertGreaterThan(open, 20, "\(t)")
            XCTAssertTrue(holes.isEmpty, "\(t), s \(near.first ?? 0)-\(near.last ?? 0): \(holes.prefix(8))")
            // Nowhere does it come up through the tarmac, not even between its points.
            // (But over the lip that the last stretch ends in, with no road after it.)
            let end = road.station(Float(road.count - 1)).p
            var through: [String] = []
            for q in stride(from: 0, to: m.i.count, by: 3) {
                let a = v(m.i[q]), b = v(m.i[q + 1]), c = v(m.i[q + 2])
                guard [a, b, c].contains(where: { road.rim($0.x, $0.z) != nil || road.underBridge($0.x, $0.z) != nil }) else { continue }
                for i in 0...6 { for j in 0...(6 - i) {
                    let p = a + (b - a) * (Float(i) / 6) + (c - a) * (Float(j) / 6)
                    if let y = strip(p.x, p.z, of: tarmac), p.y > y - 0.005, p.y < y + 2, simd_distance(p, end) > 5 { through.append(String(format: "%.1f %.1f %.1f, %.2f m", p.x, p.y, p.z, p.y - y)) }
                } }
            }
            XCTAssertTrue(through.isEmpty, "\(t), s \(near.first ?? 0)-\(near.last ?? 0): \(through.count) points of land through the tarmac: \(through.prefix(6))")
            let drawn = Set(m.i)
            // Past the strips' edge the land lies as it is, not in a trench.
            let sunk = drawn.map(v).filter { p in
                let x = (p.x - t.x0) / 2.5, z = (p.z - t.z0) / 2.5
                guard abs(x - x.rounded()) < 0.001, abs(z - z.rounded()) < 0.001, (road.rim(p.x, p.z)?.gap ?? 9) > 1, road.underBridge(p.x, p.z) == nil else { return false }
                return abs(p.y - (w.land.height(p.x, p.z) ?? p.y)) > 0.3
            }
            // (A skirt's lower edge is that far down on purpose; it lies on the tile's rim.)
            let trench = sunk.filter { $0.x - t.x0 > 0.1 && t.x0 + AlpsTile.size - $0.x > 0.1 && $0.z - t.z0 > 0.1 && t.z0 + AlpsTile.size - $0.z > 0.1 }
            XCTAssertTrue(trench.isEmpty, "\(t): \(trench.count) points sunk beside the road, \(trench.prefix(4))")
            for k in near where road.corridor.structure(k) == 1 {
                let c = road.station(Float(k))
                for i in drawn {
                    let p = v(i), d = p - c.p
                    if abs(d.x) < 8, abs(d.z) < 8, abs(simd_dot(d, c.right)) < c.half, abs(d.x * c.right.z - d.z * c.right.x) < 0.5 { XCTAssertLessThan(p.y, c.p.y - 0.03, "land through the bridge at \(k)") }
                }
            }
        }
    }

    /// The mountains the road sees: each square's triangles cover it once and all face up, from afar and near by; wherever the
    /// road's own tiles give way to them there are some; and nothing larger is drawn in their place.
    func test_mountainsAreWhole() throws {
        let w = try world()
        let range = try AlpsRange(url: w.dir.appendingPathComponent(w.alps.range.file))
        XCTAssertGreaterThan(range.squares.count, 120)
        for t in w.land.tiles { XCTAssertTrue(range.has(.init(level: 0, i: t.i, j: t.j)), "\(t)") }
        func check(_ q: AlpsGround.Square, fine: Bool) throws {
            let m = try XCTUnwrap(range.mesh(q, fine: fine), "\(q)").mesh
            func at(_ i: Int) -> SIMD3<Float> { let o = Int(m.i[i]) * m.stride; return SIMD3(m.v[o], m.v[o + 1], m.v[o + 2]) }
            XCTAssertTrue(m.v.allSatisfy(\.isFinite))
            var area = 0.0, least = Float.greatestFiniteMagnitude
            for k in stride(from: 0, to: m.i.count, by: 3) {
                let a = at(k), up = simd_cross(at(k + 1) - a, at(k + 2) - a).y / 2
                area += Double(up); least = min(least, up)
            }
            // (A skirt's triangles stand upright: they have none.)
            XCTAssertGreaterThan(least, -0.01, "\(q)")
            XCTAssertEqual(area, Double(q.size) * Double(q.size), accuracy: 1, "\(q)")
            for o in stride(from: 0, to: m.v.count, by: m.stride) where !(0...1).contains(m.v[o + 6]) || !(0...1).contains(m.v[o + 7]) {
                return XCTFail("\(q): a point outside its picture")
            }
        }
        for q in range.squares.sorted(by: { ($0.i, $0.j) < ($1.i, $1.j) }) { try check(q, fine: true) }
        for q in range.squares.prefix(5).flatMap(\.children) { try check(q, fine: true); try check(q, fine: false) }
        let sky = try AlpsSkyView(url: w.dir.appendingPathComponent(w.alps.sky), cover: w.dir.appendingPathComponent(w.alps.cover), header: w.bundle.course.terrain.near)
        let ground = try AlpsGround(bundle: w.bundle, land: w.land, sky: sky, range: range)
        for s in stride(from: 0.0, to: w.bundle.route.length, by: 2500) {
            let p = w.bundle.route.planar(at: s)
            XCTAssertFalse(ground.select(Float(p.x), Float(-p.y), split: 0.75).contains { $0.level == 2 && range.has($0) }, "at \(s)")
        }
        // Snow by the pass and none by the river; trees below Trafoi and none at the top.
        let top = w.bundle.route.planar(at: w.bundle.climb.endS - 300), low = w.bundle.route.planar(at: w.bundle.climb.startS + 8000)
        func most(_ p: SIMD2<Double>, _ f: (Float, Float) -> Float) -> Float {
            var m: Float = 0
            for dx in stride(from: Float(-150), to: 150, by: 30) {
                for dz in stride(from: Float(-150), to: 150, by: 30) { m = max(m, f(Float(p.x) + dx, dz - Float(p.y))) }
            }
            return m
        }
        XCTAssertGreaterThan(most(top, sky.snow), 0.7); XCTAssertLessThan(most(low, sky.snow), 0.5)
        XCTAssertGreaterThan(most(low, sky.trees), 0.8); XCTAssertEqual(most(top, sky.trees), 0)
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
        XCTAssertEqual(kinds.kinds.count, 17)
        // (Every tree: a sample in the tiles' order, which changes from run to run, met the two worst only now and then.)
        var trees = 0, strangers = 0, outside = 0, off = 0, worst: Float = 0
        for t in w.land.tiles {
            for tree in map.trees(t) {
                trees += 1
                if kinds.kind(tree) == nil { strangers += 1 }
                if !(0...AlpsTile.size + 1).contains(tree.x) || !(0...AlpsTile.size + 1).contains(tree.z) { outside += 1 }
                if let h = w.land.height(t.x0 + tree.x, t.z0 + tree.z) {
                    worst = max(worst, abs(tree.y - h))
                    if abs(tree.y - h) > 1 { off += 1 }
                }
            }
        }
        XCTAssertEqual(strangers, 0)
        XCTAssertEqual(outside, 0)
        // The land drawn is smoother than the survey the trees stand on: on the steepest ground a few are off by more than a metre.
        XCTAssertLessThan(off, trees / 1000)
        XCTAssertLessThan(worst, 5)
        XCTAssertGreaterThan(trees, 390_000)
        XCTAssertGreaterThan(houses.tiles.count, 80)
        for t in houses.tiles { XCTAssertNotNil(houses.mesh(t, .shell), "\(t)") }
    }

    /// What stelvio_houses.py writes is what `AlpsHouses` reads: every part of every house is whole, of a kind the shader knows and
    /// no larger than a house; the joinery is all in the squares it is asked for by; and nothing of it stands in the road.
    func test_housesAreWholeAndClearOfTheRoad() throws {
        let w = try world(), houses = try AlpsHouses(url: w.dir.appendingPathComponent(w.alps.buildings))
        let photos = try XCTUnwrap(AlpsPhotos(dir: w.dir.appendingPathComponent(w.alps.photoDir), gutter: w.alps.photoGutterPx))
        let road = AlpsRoad(bundle: w.bundle, corridor: try AlpsCorridor(url: w.dir.appendingPathComponent(w.alps.corridor)), land: w.land, photos: photos,
                            sky: try AlpsSkyView(url: w.dir.appendingPathComponent(w.alps.sky), header: w.bundle.course.terrain.near))
        // Which metres of the road are near, by squares of two metres.
        var beside: [SIMD2<Int32>: [Int]] = [:]
        for s in 0..<road.count {
            let p = road.station(Float(s)).p, x = Int32(floor(p.x / 2)), z = Int32(floor(p.z / 2))
            for dx in -1...1 as ClosedRange<Int32> { for dz in -1...1 as ClosedRange<Int32> { beside[SIMD2(x + dx, z + dz), default: []].append(s) } }
        }
        var close = 0, inRoad: [String] = []
        for t in houses.tiles {
            let cells = try XCTUnwrap(houses.cells[t])
            XCTAssertFalse(cells.isEmpty)
            let joinery = cells.compactMap { houses.mesh(t, .close, cell: $0) }
            close += joinery.count
            for (k, part) in ([houses.mesh(t, .shell), houses.mesh(t, .afar)].compactMap { $0 } + joinery).enumerated() {
                let m = part.mesh
                XCTAssertTrue(m.i.allSatisfy { Int($0) < m.count })
                for v in 0..<m.count {
                    let o = v * m.stride, n = SIMD3(m.v[o + 3], m.v[o + 4], m.v[o + 5]), p = SIMD3(m.v[o] + t.x0, m.v[o + 1] + part.base, m.v[o + 2] + t.z0)
                    let kind = AlpsHouses.Kind(rawValue: Int(m.v[o + 8]) & 31)
                    guard abs(simd_length(n) - 1) < 0.01, kind != nil, m.v[o] > -90, m.v[o] < AlpsTile.size + 90, m.v[o + 2] > -90, m.v[o + 2] < AlpsTile.size + 90 else {
                        return XCTFail("tile \(t), part \(k), point \(v): \(p), facing \(n), \(String(describing: kind))")
                    }
                    for s in beside[SIMD2(Int32(floor(p.x / 2)), Int32(floor(p.z / 2)))] ?? [] {
                        let c = road.station(Float(s)), d = p - c.p
                        if abs(simd_dot(d, c.right)) < c.half - 0.1, abs(simd_dot(d, c.ahead)) < 0.6, d.y > -1, d.y < 4.2 { inRoad.append("s \(s): \(d)") }
                    }
                }
            }
        }
        XCTAssertGreaterThan(close, 60)
        XCTAssertTrue(inRoad.isEmpty, "\(inRoad.count): \(inRoad.prefix(5))")
    }

    /// From the road no house shows its inside: whatever a look towards one meets first is the front of something. (Walls left
    /// out where another building stood close by made shells of some: one could see straight through them.)
    func test_housesAreNotShells() throws {
        let w = try world(), route = w.bundle.route
        let houses = try AlpsHouses(url: w.dir.appendingPathComponent(w.alps.buildings))
        typealias Face = (a: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>, middle: SIMD3<Float>)
        var looks = 0, met = 0, through: [String] = []
        for t in houses.tiles {
            let stations = stride(from: 0, to: route.length, by: 12).filter { let p = route.planar(at: $0); return t.distance(Float(p.x), Float(-p.y)) < 40 }
            guard !stations.isEmpty, let part = houses.mesh(t, .shell) else { continue }
            let m = part.mesh
            let faces: [Face] = stride(from: 0, to: m.i.count, by: 3).map { q in
                func p(_ k: Int) -> SIMD3<Float> { let o = Int(m.i[q + k]) * m.stride; return SIMD3(m.v[o] + t.x0, m.v[o + 1] + part.base, m.v[o + 2] + t.z0) }
                let a = p(0), b = p(1), c = p(2)
                return (a, b - a, c - a, (a + b + c) / 3)
            }
            for s in stations {
                let p = route.planar(at: s), eye = SIMD3(Float(p.x), Float(route.elevation(at: s)) + 2, Float(-p.y))
                let near = faces.filter { abs($0.middle.x - eye.x) < 50 && abs($0.middle.z - eye.z) < 50 }
                guard !near.isEmpty else { continue }
                for k in 0..<36 {
                    let turn = (Float(k) + 0.37) * .pi / 18, d = SIMD3(cosf(turn), 0.03, sinf(turn))
                    var least = Float(40), front = true
                    for f in near {
                        let h = simd_cross(d, f.v), det = simd_dot(f.u, h)
                        guard abs(det) > 1e-7 else { continue }
                        let o = eye - f.a, x = simd_dot(o, h) / det, q = simd_cross(o, f.u), y = simd_dot(d, q) / det, far = simd_dot(f.v, q) / det
                        // (A triangle's front is where its corners run counter-clockwise.)
                        if x >= 0, y >= 0, x + y <= 1, far > 0.2, far < least { least = far; front = det > 0 }
                    }
                    looks += 1
                    guard least < 40 else { continue }
                    met += 1
                    // (Behind a bank or under the ground nobody sees it.)
                    let hidden = stride(from: Float(2), to: least, by: 1).contains { let q = eye + d * $0; return (w.land.height(q.x, q.z) ?? -.greatestFiniteMagnitude) > q.y }
                    if !front, !hidden { through.append("s \(Int(s)), \(Int(least)) m off towards \(eye + d * least)") }
                }
            }
        }
        print("note \(looks) looks, \(met) met a house, \(through.count) its inside: \(through.prefix(12))")
        XCTAssertGreaterThan(met, 2000)
        XCTAssertLessThan(through.count, 4, "\(through)")
    }

    /// A part built on another thread keeps the material the render thread puts on it (a fader, for as long as it comes in).
    /// Without `delivered` its first one arrives afterwards and takes its place, and nothing fades.
    func test_partsKeepTheMaterialPutOnThem() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        func plain(_ white: CGFloat) -> SCNMaterial {
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = UIColor(white: white, alpha: 1)
            return m
        }
        let scene = SCNScene(), eye = SCNNode(), renderer = SCNRenderer(device: device, options: nil)
        eye.camera = SCNCamera()
        eye.camera?.usesOrthographicProjection = true
        eye.position.z = 3
        scene.rootNode.addChildNode(eye)
        renderer.scene = scene; renderer.pointOfView = eye
        for _ in 0..<3 {
            let built = expectation(description: "built")
            nonisolated(unsafe) var part = SCNNode()
            DispatchQueue.global().async {
                part = AlpsStreamer.delivered {
                    let g = SCNPlane(width: 4, height: 4)
                    g.materials = [plain(1)]
                    return SCNNode(geometry: g)
                }
                built.fulfill()
            }
            wait(for: [built], timeout: 5)
            scene.rootNode.addChildNode(part)
            part.geometry?.firstMaterial = plain(0)
            _ = renderer.snapshot(atTime: 0, with: CGSize(width: 8, height: 8), antialiasingMode: .none)
            let image = try XCTUnwrap(renderer.snapshot(atTime: 0, with: CGSize(width: 8, height: 8), antialiasingMode: .none).cgImage)
            var px = [UInt8](repeating: 9, count: 4)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let g = try XCTUnwrap(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            g.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertLessThan(px[0], 20, "the material it was built with is back")
            part.removeFromParentNode()
        }
    }

    /// A rider who comes back to the app is further up the road than the last picture (with a trainer the ride goes on in the
    /// background). The world must catch up between frames: a frame that waits for the threads that build it never ends, since
    /// SceneKit holds the scene while it draws, and they need it to hand over what they made.
    func test_comingBackFurtherUpDoesNotStopThePicture() async throws {
        final class Ride: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
            let world: CourseWorld, eye = SCNNode()
            private let lock = NSLock()
            private var _s = 1000.0, _frames = 0
            var s: Double { get { lock.withLock { _s } } set { lock.withLock { _s = newValue } } }
            var frames: Int { lock.withLock { _frames } }
            init(_ world: CourseWorld) { self.world = world; super.init(); place() }
            static func spot(_ world: CourseWorld, _ s: Double) -> SIMD3<Float> {
                let c = world.route.pose(at: s, lateral: 0).transform.columns.3
                return SIMD3(c.x, c.y, c.z)
            }
            func place() { eye.simdPosition = Self.spot(world, s) + SIMD3(0, 2, 0) }
            func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
                place()
                world.onFrame(eye.simdWorldPosition, eye.simdWorldFront, time)
                lock.withLock { _frames += 1 }
            }
        }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let world = try await CourseWorldBuilder.build(bundle: try CourseBundle.load(id: "stelvio"), quality: .battery, startS: 1000) { _, _ in }
        let ride = Ride(world), renderer = SCNRenderer(device: device, options: nil)
        ride.eye.camera = SCNCamera()
        world.scene.rootNode.addChildNode(ride.eye)
        renderer.scene = world.scene; renderer.pointOfView = ride.eye; renderer.delegate = ride
        nonisolated(unsafe) let drawing = renderer
        let riding = OSAllocatedUnfairLock(initialState: true)
        defer { riding.withLock { $0 = false } }
        Thread.detachNewThread {
            var t = 0.0
            while riding.withLock({ $0 }) {
                autoreleasepool { _ = drawing.snapshot(atTime: t, with: CGSize(width: 48, height: 96), antialiasingMode: .none) }
                t += 1.0 / 60
            }
        }
        func waitFor(_ seconds: Double, _ done: () -> Bool) async throws -> Bool {
            let end = CACurrentMediaTime() + seconds
            while CACurrentMediaTime() < end { if done() { return true }; try await Task.sleep(for: .milliseconds(50)) }
            return done()
        }
        let streamed = try XCTUnwrap(world.scene.rootNode.childNode(withName: "alps", recursively: false))
        /// Grass, stones and walls beside the road within a few steps of `p`: built only where the rider is.
        func dressed(_ p: SIMD3<Float>) -> Bool {
            streamed.childNodes.contains { n in
                guard n.name == "roadside" else { return false }
                let b = n.boundingBox, c = n.simdPosition + SIMD3(Float(b.min.x + b.max.x), 0, Float(b.min.z + b.max.z)) / 2
                return simd_distance(SIMD2(c.x, c.z), SIMD2(p.x, p.z)) < 25
            }
        }
        let began = try await waitFor(10) { ride.frames > 5 }
        XCTAssertTrue(began, "nothing is drawn at all")
        for s in [1700.0, 12_100, 1000] {
            let there = Ride.spot(world, s)
            XCTAssertFalse(dressed(there))
            let before = ride.frames, left = CACurrentMediaTime()
            ride.s = s
            let goesOn = try await waitFor(10) { ride.frames > before + 10 }
            guard goesOn else { return XCTFail("the picture stands still after a jump to \(Int(s)) m") }
            let built = try await waitFor(40) { dressed(there) }
            XCTAssertTrue(built, "no roadside at \(Int(s)) m")
            print(String(format: "note at %.0f m again after %.1f s, %d frames", s, CACurrentMediaTime() - left, ride.frames - before))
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
