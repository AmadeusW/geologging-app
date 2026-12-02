import SwiftUI
import GeoLogCore

/// Composition root: creates the components and wires them together. No logic of its own.
///
///   keyboard / touch -> press -> sequence machine -> entry log (+ GPS fix) -> CSV
///   location -> track recorder -> track file          location -> map
///   microphone -> sound auto-logger -> entry log (rows without keys)
@MainActor
final class Session {
    let keyboard = KeyboardInput()
    let sequence = SequenceRunner()
    let log = EntryLog()
    let location = LocationService()
    let dimmer = ScreenDimmer()
    let track: TrackRecorder
    let history = TrackHistory()
    let recording = RecordingState()
    let sound = AmbientSoundService()
    private let autoLogger = SoundAutoLogger()

    private let logStore = EntryLogStore()
    private let trackStore = TrackStore()
    private let trackSettings: TrackSettings

    init() {
        trackSettings = ConfigFile<TrackSettings>(name: "track-settings.json").load()
        track = TrackRecorder(settings: trackSettings, store: trackStore)

        sequence.onCommit = { [log, location, recording, sound, autoLogger] label, keys in
            guard recording.isRecording else { return }
            log.add(LogEntry(timestamp: Date(), label: label,
                             csvLabel: SequenceMap.default.csvLabel(for: keys),
                             keys: keys, fix: location.latest, sound: sound.drain()))
            autoLogger.rowWritten()
        }
        // Automatic rows only while the mic is actually capturing: without sound data an
        // interval row would only repeat the GPS track, which is recorded anyway.
        autoLogger.isActive = { [recording, sound] in recording.isRecording && sound.isRunning }
        sound.onClassification = { [autoLogger] name, confidence in
            autoLogger.classification(name, confidence: confidence)
        }
        autoLogger.onRow = { [log, location, sound] reason in
            let now = Date(), fix = location.latest
            switch reason {
            case .interval:
                log.add(.ambient(timestamp: now, fix: fix, sound: sound.drain()))
            case .soundChanged(_, let detected):
                // Split at `preRoll` before detection: what came before, then the new sound.
                if let before = sound.drain(before: detected - SoundAutoLogger.preRoll) {
                    log.add(.ambient(timestamp: now, fix: fix, sound: before))
                }
                log.add(.soundChanged(timestamp: now, fix: fix, sound: sound.drain()))
                sound.restartPeriod()      // the new sound starts a fresh "recent" window
            }
        }
        location.onFix = { [track, recording] fix in
            if recording.isRecording { track.offer(fix) }
        }
    }

    private var started = false

    /// Called whenever the app becomes active. Location only runs while the app is active, so
    /// no background session exists that could keep or relaunch the app.
    func start() {
        guard UIApplication.shared.applicationState == .active else { return }
        location.start()
        updateSound()
        guard !started else { return }
        started = true
        sequence.start()
        autoLogger.start()
        Task { for await key in keyboard.keys { press(key) } }
        Task { await history.load(from: trackStore, maxGap: trackSettings.sanitized.maxGap) }
        Task {
            while true {
                try? await Task.sleep(for: .seconds(60))
                flush()
            }
        }
    }

    func toggleRecording() {
        recording.toggle()
        autoLogger.reset()
        updateSound()
    }

    /// The microphone runs only while recording and the app is active.
    private func updateSound() {
        sound.update(shouldRun: recording.isRecording && UIApplication.shared.applicationState == .active)
    }

    /// Touch and keyboard both come through here.
    func press(_ key: Key) {
        dimmer.wake()
        guard recording.isRecording else {
            recording.promptToRecord()
            return
        }
        sequence.press(key)
    }

    func flush() {
        logStore.save(log.entries)
        track.flush()
    }

    /// App is being terminated: stop location so no background session outlives it.
    func terminate() {
        flush()
        location.stop()
        sound.update(shouldRun: false)
    }

    func sceneChanged(to phase: ScenePhase) {
        dimmer.sceneChanged(to: phase)
        switch phase {
        case .active: start()
        case .inactive: flush()
        case .background:
            flush()
            location.stop()
            sound.update(shouldRun: false)
        @unknown default: break
        }
    }
}
