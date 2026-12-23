import XCTest
@testable import CycleJames

/// "Hide ride data": when the numbers go, and when a touch brings them back.
@MainActor
final class RideDataFadeTests: XCTestCase {
    func test_onlyFadesWhileRidingWithNothingToActOn() {
        func fades(_ setting: Bool = true, _ phase: CourseRideController.Phase = .riding, dropped: Bool = false, assisted: Bool = false) -> Bool {
            RideDataFade.fades(setting: setting, phase: phase, trainerDropped: dropped, assisted: assisted)
        }
        XCTAssertTrue(fades())
        XCTAssertFalse(fades(false), "the setting is off")
        for phase in [CourseRideController.Phase.idle, .loading, .ready, .countdown, .recovering, .paused, .finished] {
            XCTAssertFalse(fades(true, phase), "\(phase)")
        }
        XCTAssertFalse(fades(dropped: true), "the reconnect banner has to be seen")
        XCTAssertFalse(fades(assisted: true), "VoiceOver has to find the buttons")
        XCTAssertEqual(RideDataFade.showSeconds, 5)
    }

    func test_fadesThenComesBackForATouch() async throws {
        let fade = RideDataFade(seconds: 0.3)
        fade.update(fades: true)
        XCTAssertTrue(fade.shown, "the ride starts with the data up")
        try await wait { !fade.shown }
        fade.touched()
        XCTAssertTrue(fade.shown)
        try await wait { !fade.shown }
    }

    func test_eachTouchStartsTheTimeAgain() async throws {
        let fade = RideDataFade(seconds: 1.5)
        fade.update(fades: true)
        for _ in 0..<5 {                                        // 2.5 s in all, never 1.5 s without a touch
            try await Task.sleep(for: .seconds(0.5))
            XCTAssertTrue(fade.shown)
            fade.touched()
        }
        try await wait { !fade.shown }
    }

    func test_aPauseBringsItBackToStay() async throws {
        let fade = RideDataFade(seconds: 0.2)
        fade.update(fades: true)
        try await wait { !fade.shown }
        fade.update(fades: false)
        XCTAssertTrue(fade.shown)
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertTrue(fade.shown, "stays while paused")
        fade.touched()
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertTrue(fade.shown, "a touch while paused starts no timer")
    }

    private func wait(_ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !done(), ContinuousClock.now < end { try await Task.sleep(for: .seconds(0.05)) }
        XCTAssertTrue(done(), "timed out")
    }
}
