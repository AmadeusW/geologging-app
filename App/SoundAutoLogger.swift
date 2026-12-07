import Foundation
import GeoLogCore

/// Lets the microphone write log rows on its own (decisions in `SoundAutoLog`): a new sound
/// (confidence > 50 %) is reported at once, or when `minGap` since the previous row is over (a
/// more confident sound in the meantime replaces it). Session then writes a "sound" row
/// starting `preRoll` s before the sound was detected.
/// Reports rows through `onRow` (and counts them as written); call `rowWritten()` after every
/// other row, i.e. key-press rows.
///
/// Only active while `isActive()` is true (Session: recording and the mic actually running).
/// While inactive it forgets its state.
///
/// Both durations come from iOS Settings > GeoLog > Microphone, are re-read on every use,
/// and have no upper limit.
@MainActor
final class SoundAutoLogger {
    var onRow: ((SoundAutoLog.Reason) -> Void)?
    var isActive: () -> Bool = { false }

    private var auto = SoundAutoLog(threshold: 0.5)
    private var started = false

    /// `soundMinGap`: seconds after any row before a new sound is logged. Default 5.
    static var minGap: TimeInterval { setting("soundMinGap", default: 5, allowZero: true) }

    /// `soundPreRoll`: seconds before detection that count as part of the new sound (the
    /// classifier notices a sound a little after it starts). Default 2.
    static var preRoll: TimeInterval { setting("soundPreRoll", default: 2, allowZero: true) }

    private static func setting(_ key: String, default value: Double, allowZero: Bool = false) -> Double {
        SettingValue.seconds(UserDefaults.standard.object(forKey: key), default: value, allowZero: allowZero)
    }

    func start() {
        guard !started else { return }
        started = true
        Task {
            while true {
                try? await Task.sleep(for: .milliseconds(250))   // a deferred sound fires close to its gap mark
                tick()
            }
        }
    }

    /// Every classifier result; `time` is when it entered the row accumulator.
    func classification(_ name: String, confidence: Double, at time: TimeInterval) {
        guard isActive() else { return }
        applySettings()
        if let reason = auto.classification(name, confidence: confidence, at: time) {
            emit(reason)
        }
    }

    func rowWritten() { auto.rowWritten(at: AmbientSoundService.now) }

    func reset() { auto.reset() }

    private func tick() {
        guard isActive() else {
            reset()
            return
        }
        applySettings()
        if let reason = auto.tick(at: AmbientSoundService.now) { emit(reason) }
    }

    private func applySettings() {
        auto.minGap = Self.minGap
    }

    private func emit(_ reason: SoundAutoLog.Reason) {
        onRow?(reason)
        rowWritten()
    }
}
