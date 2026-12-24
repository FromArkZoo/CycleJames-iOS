import XCTest
import SceneKit
import simd
@testable import CycleJames

/// The sculpted rider, his bike and his jacket (scripts/courses/rider): the
/// files are whole, and on the Stelvio he puts the jacket on where he should.
final class RiderTests: XCTestCase {
    // MARK: The files

    func test_riderBikeAndJacketLoad() throws {
        let rider = try XCTUnwrap(RiderModel.load())
        XCTAssertEqual(rider.bind.count, RiderModel.Bone.allCases.count)
        for name in ["jersey", "kit", "limbs", "face", "helmet", "headtrim", "lens", "shoes", "shoetrim"] {
            XCTAssertTrue(rider.parts.contains { $0.name == name }, name)
        }
        XCTAssertEqual(Set(RiderModel.bike().map(\.name)), ["paint", "soft", "carbon"])
        let jacket = try XCTUnwrap(RiderJacket())
        XCTAssertGreaterThan(jacket.first, 0)
        XCTAssertLessThan(jacket.first, jacket.zipped)
        XCTAssertLessThan(jacket.zipped, jacket.done)
        XCTAssertLessThan(jacket.done, jacket.end)
        for name in ["kit", "skin", "gear", "bike", "jacket"] {
            for kind in ["color", "normal", "rough"] { XCTAssertNotNil(RiderModel.sheet("\(name)_\(kind)", limit: 64), "\(name)_\(kind)") }
        }
        XCTAssertNotNil(RiderModel.sheet("tyre_color", limit: 64))
    }

    func test_damagedFilesAreRefused() {
        XCTAssertNil(RiderModel(Data()))
        XCTAssertNil(RiderModel(Data("CJR1".utf8) + Data([255, 255, 255, 127])))
    }

    /// A ring's inside and outside are easily mistaken for each other: the
    /// tyres and rims were long drawn inside out.
    func test_tyresAndRimsFaceOutwards() {
        for rear in [false, true] {
            let m = RiderBikeMeshes.wheel(rear: rear, .init(.balanced))
            for (slot, middle) in [(RiderBikeMeshes.WheelSlot.tyre, Float(0.3215)), (.rim, 0.290)] {
                var out = 0, wound = 0, all = 0
                let t = m.triangles[slot.rawValue]
                for k in stride(from: 0, to: t.count, by: 3) {
                    let (a, b, c) = (Int(t[k]), Int(t[k + 1]), Int(t[k + 2]))
                    let p = (m.positions[a] + m.positions[b] + m.positions[c]) / 3
                    let away = p - normalize(SIMD3(0, p.y, p.z)) * middle, face = cross(m.positions[b] - m.positions[a], m.positions[c] - m.positions[a])
                    all += 1
                    if dot(m.normals[a], away) > 0 { out += 1 }
                    if dot(face, away) > 0 { wound += 1 }
                }
                XCTAssertGreaterThan(Double(out) / Double(all), 0.95, "\(slot) normals")
                XCTAssertGreaterThan(Double(wound) / Double(all), 0.95, "\(slot) faces")
            }
        }
    }

    // MARK: The jacket

    private func ride(_ rig: RiderRig, from s: Double, seconds: Double, speed: Double = 4, _ each: (Double) -> Void = { _ in }) -> Double {
        var at = s
        let dt = 1.0 / 30
        for k in 0..<Int(seconds / dt) {
            at += speed * dt
            var snap = RideSnapshot(s: at, speedMps: speed, cadenceRpm: 75, powerW: 220)
            snap.isRunning = speed > 0
            rig.update(pose: Self.flat, snapshot: snap, deltaTime: dt)
            each(Double(k + 1) * dt)
        }
        return at
    }
    private static let flat = RoutePose(position: .zero, forward: SIMD3(0, 0, -1), right: SIMD3(1, 0, 0), up: SIMD3(0, 1, 0),
                                        headingRadians: 0, gradePct: 0, widthM: 6, surfaceIndex: 0)
    private func shown(_ rig: RiderRig, _ part: String) -> Bool {
        rig.node.childNode(withName: "rider." + part, recursively: true).map { !$0.isHidden } ?? false
    }

    func test_heDressesOnceWhereHeShould() throws {
        let rig = RiderRig(quality: .battery, jacketAt: 100), jacket = try XCTUnwrap(RiderJacket())
        var s = ride(rig, from: 60, seconds: 9)
        XCTAssertFalse(rig.isDressing)
        XCTAssertTrue(shown(rig, "jersey"))
        XCTAssertFalse(shown(rig, "shell") || shown(rig, "lining") || shown(rig, "worn"))

        var seen = Set<String>(), both = false
        s = ride(rig, from: s, seconds: Double(jacket.end) + 3) { _ in
            for p in ["shell", "worn"] where self.shown(rig, p) { seen.insert(p) }
            both = both || (self.shown(rig, "shell") && self.shown(rig, "worn"))
            XCTAssertTrue(self.shown(rig, "jersey") || self.shown(rig, "shell") || self.shown(rig, "worn"), "never bare")
        }
        XCTAssertEqual(seen, ["shell", "worn"])
        XCTAssertFalse(both, "the two jackets are never drawn together")
        XCTAssertFalse(rig.isDressing)
        XCTAssertTrue(shown(rig, "worn"))
        XCTAssertFalse(shown(rig, "jersey"))

        // It stays on, and a new ride from the bottom finds it back in his pocket.
        s = ride(rig, from: s, seconds: 5)
        XCTAssertTrue(shown(rig, "worn"))
        _ = ride(rig, from: 0, seconds: 1)
        XCTAssertFalse(shown(rig, "worn"))
        XCTAssertTrue(shown(rig, "jersey"))
    }

    func test_aRideThatStartsAboveHasItOn() {
        let rig = RiderRig(quality: .battery, jacketAt: 100)
        _ = ride(rig, from: 5000, seconds: 1)
        XCTAssertFalse(rig.isDressing)
        XCTAssertTrue(shown(rig, "worn"))
    }

    func test_elsewhereHeHasNoJacket() {
        let rig = RiderRig(quality: .battery)
        XCTAssertNil(rig.node.childNode(withName: "rider.worn", recursively: true))
        _ = ride(rig, from: 0, seconds: 1)
        XCTAssertFalse(rig.isDressing)
        XCTAssertTrue(shown(rig, "jersey"))
    }

    /// Nothing about him jumps from one frame to the next while he dresses.
    func test_dressingIsSmooth() throws {
        let rig = RiderRig(quality: .battery, jacketAt: 10), jacket = try XCTUnwrap(RiderJacket())
        let hands = ["bone.handR", "bone.handL", "bone.head"].compactMap { rig.node.childNode(withName: $0, recursively: true) }
        XCTAssertEqual(hands.count, 3)
        var last: [SIMD3<Float>] = [], worst: Float = 0
        _ = ride(rig, from: 5, seconds: Double(jacket.end) + 4) { _ in
            let now = hands.map { rig.node.simdConvertPosition(.zero, from: $0) }
            if !last.isEmpty { for (a, b) in zip(now, last) { worst = max(worst, simd_distance(a, b)) } }
            last = now
        }
        // At 30 frames a second: 3 m/s, a quick but human hand.
        XCTAssertLessThan(worst, 0.10)
    }

    /// Both hands are off the bars for a quarter of a minute: it has to be on a straight, and in falling snow.
    func test_theStelvioJacketGoesOnOnAStraightInTheSnow() throws {
        let file = try CourseBundle.loadCourseFile(id: "stelvio")
        let route = try CourseRoute(file.route, surfaceNames: file.surfaces)
        let s = AlpsWeather.jacketAt, start = route.pose(at: s).headingRadians
        for d in stride(from: 0.0, through: 120, by: 5) {
            let turn = remainder(route.pose(at: s + d).headingRadians - start, 2 * .pi)
            XCTAssertLessThan(abs(turn) * 180 / .pi, 8, "\(d) m on")
        }
        XCTAssertGreaterThan(AlpsWeather.snowfall(Float(route.elevation(at: s))), 0.15)
        XCTAssertLessThan(s, route.length * 0.8, "with most of the snow still to come")
    }
}
