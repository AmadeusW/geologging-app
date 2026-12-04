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
                             keys: keys, fix: location.latest, sound: sound.period.summary))
            autoLogger.rowWritten()
        }
        // Automatic rows only while the mic is actually capturing.
        autoLogger.isActive = { [recording, sound] in recording.isRecording && sound.isRunning }
        sound.onClassification = { [autoLogger] name, confidence, time in
            autoLogger.classification(name, confidence: confidence, at: time)
        }
        // Mic stopping (recording off, app inactive, interruption, restart): start the
        // auto-logger over. What was heard is discarded.
        sound.onStop = { [autoLogger] in autoLogger.reset() }
        autoLogger.onRow = { [log, location, sound] reason in
            switch reason {
            case .soundChanged(_, let detected):
                // The row covers the new sound only: from `preRoll` before detection until now.
                // What was heard before that is discarded (the map track carries loudness).
                _ = sound.drain(before: detected - SoundAutoLogger.preRoll)
                log.add(.soundChanged(timestamp: Date(), fix: location.latest, sound: sound.drain()))
            }
        }
        location.onFix = { [track, recording, sound] fix in
            // A sound row can start up to minGap + preRoll before it is written.
            let keep = SoundAutoLogger.minGap + SoundAutoLogger.preRoll
            if recording.isRecording { track.offer(fix) { sound.takeTrackSound(keepRowAudio: keep) } }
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
        sound.update(shouldRun: false)
        flush()
        location.stop()
    }

    func sceneChanged(to phase: ScenePhase) {
        dimmer.sceneChanged(to: phase)
        switch phase {
        case .active: start()
        case .inactive:
            sound.update(shouldRun: false)
            flush()
        case .background:
            sound.update(shouldRun: false)
            flush()
            location.stop()
        @unknown default: break
        }
    }
}
