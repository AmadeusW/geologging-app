import Foundation
import Observation

/// Record / pause / resume state and the elapsed recording time. Only time spent in
/// `.recording` counts.
@Observable @MainActor
final class RecordingState {
    enum Phase { case ready, recording, paused }

    private(set) var phase: Phase = .ready
    @ObservationIgnored private var accumulated: TimeInterval = 0
    @ObservationIgnored private var resumedAt: Date?

    /// Bumped when a key is pressed while not recording; the button flashes on each change.
    private(set) var promptCount = 0

    func promptToRecord() { promptCount += 1 }

    var isRecording: Bool { phase == .recording }

    /// Title of the toolbar button for the current phase.
    var buttonTitle: String {
        switch phase {
        case .ready: "Record"
        case .recording: "Pause"
        case .paused: "Resume"
        }
    }

    func elapsed(at now: Date = Date()) -> TimeInterval {
        accumulated + (resumedAt.map { now.timeIntervalSince($0) } ?? 0)
    }

    /// "READY" before the first start, otherwise hh:mm:ss.
    func display(at now: Date = Date()) -> String {
        guard phase != .ready else { return "READY" }
        let s = Int(elapsed(at: now))
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    func toggle() {
        switch phase {
        case .ready, .paused:
            resumedAt = Date()
            phase = .recording
        case .recording:
            accumulated = elapsed()
            resumedAt = nil
            phase = .paused
        }
    }
}
