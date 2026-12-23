import SwiftUI

/// "Hide ride data": on a 3D ride the numbers and buttons fade away, and a touch anywhere brings them back for a few
/// seconds.
@MainActor
final class RideDataFade: ObservableObject {
    /// How long the data stays after the last touch.
    nonisolated static let showSeconds = 5.0

    @Published private(set) var shown = true

    private let seconds: Double
    private var fades = false
    private var timer: Task<Void, Never>?

    init(seconds: Double = RideDataFade.showSeconds) {
        self.seconds = seconds
    }

    deinit { timer?.cancel() }

    /// Whether the data may go at all: only while riding, and never when there is something to act on (a pause, the easy
    /// spin's buttons, a trainer that dropped out) or for a rider who finds the buttons by VoiceOver or Switch Control.
    nonisolated static func fades(setting: Bool, phase: CourseRideController.Phase, trainerDropped: Bool, assisted: Bool) -> Bool {
        setting && phase == .riding && !trainerDropped && !assisted
    }

    /// From the start of the ride (and after every pause) the data stays its few seconds, then goes.
    func update(fades: Bool) {
        self.fades = fades
        show()
    }

    /// A finger on the screen: shows the data, or keeps it a few seconds more.
    func touched() {
        if fades { show() }
    }

    private func show() {
        timer?.cancel()
        timer = nil
        if !shown { withAnimation(.easeOut(duration: 0.2)) { shown = true } }
        guard fades else { return }
        timer = Task { [weak self, seconds] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeInOut(duration: 0.8)) { self.shown = false }
        }
    }
}
