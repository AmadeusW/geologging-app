import SwiftUI
import GeoLogCore

/// Composition root: creates the components and wires them together. No logic of its own.
///
///   keyboard / touch -> press -> sequence machine -> entry log (+ GPS fix) -> CSV
///   location -> track recorder -> track file          location -> map
///   microphone -> sound auto-logger -> entry log (rows without keys)
///   accelerometer -> roughness since the last row / track point (rows and track carry it)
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
    let motion = MotionService()
    private let autoLogger = SoundAutoLogger()

    private let logStore = EntryLogStore()
    private let trackStore = TrackStore()
    private let trackSettings: TrackSettings

    init() {
        trackSettings = ConfigFile<TrackSettings>(name: "track-settings.json").load()
        track = TrackRecorder(settings: trackSettings, store: trackStore)

        sequence.onCommit = { [log, location, recording, sound, motion, autoLogger] label, keys in
            guard recording.isRecording else { return }
            log.add(LogEntry(timestamp: Date(), label: label,
                             csvLabel: SequenceMap.default.csvLabel(for: keys),
                             keys: keys, fix: location.latest, sound: sound.drain(),
                             motion: motion.drain()))
            autoLogger.rowWritten()
        }
        // Automatic rows only while the mic is actually capturing: without sound data an
        // interval row would only repeat the GPS track, which is recorded anyway.
        autoLogger.isActive = { [recording, sound] in recording.isRecording && sound.isRunning }
        sound.onClassification = { [autoLogger] name, confidence, time in
            autoLogger.classification(name, confidence: confidence, at: time)
        }
        // Mic stopping (recording off, app inactive, interruption, restart): save what it heard
        // like an interval row, then start the auto-logger over.
        sound.onStop = { [log, location, sound, motion, autoLogger] in
            if let summary = sound.drain() {
                log.add(.ambient(timestamp: Date(), fix: location.latest, sound: summary,
                                 motion: motion.drain()))
            }
            autoLogger.reset()
        }
        autoLogger.onRow = { [log, location, sound, motion] reason in
            let now = Date(), fix = location.latest
            switch reason {
            case .interval:
                log.add(.ambient(timestamp: now, fix: fix, sound: sound.drain(), motion: motion.drain()))
            case .soundChanged(_, let detected):
                // Split at `preRoll` before detection: what came before, then the new sound.
                // Each row is stamped when its audio ends, so the ambient row gets the cutoff.
                let cutoff = detected - SoundAutoLogger.preRoll
                if let before = sound.drain(before: cutoff) {
                    log.add(.ambient(timestamp: Date(timeIntervalSinceNow: cutoff - AmbientSoundService.now),
                                     fix: fix, sound: before, motion: motion.drain(before: cutoff)))
                }
                log.add(.soundChanged(timestamp: now, fix: fix, sound: sound.drain(), motion: motion.drain()))
                sound.restartPeriod()      // the new sound starts a fresh "recent" window
            }
        }
        location.onFix = { [track, recording, motion] fix in
            if recording.isRecording { track.offer(fix, roughness: motion.drainTrackRoughness) }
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

    /// The microphone and motion sensor run only while recording and the app is active. Sound
    /// goes first: its stop row still takes the motion data.
    private func updateSound() {
        let run = recording.isRecording && UIApplication.shared.applicationState == .active
        sound.update(shouldRun: run)
        motion.update(shouldRun: run)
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
        sound.update(shouldRun: false)     // first: its last row goes into the flush
        motion.update(shouldRun: false)
        flush()
        location.stop()
    }

    func sceneChanged(to phase: ScenePhase) {
        dimmer.sceneChanged(to: phase)
        switch phase {
        case .active: start()
        case .inactive:
            sound.update(shouldRun: false)     // first: its last row goes into the flush
            motion.update(shouldRun: false)
            flush()
        case .background:
            sound.update(shouldRun: false)
            motion.update(shouldRun: false)
            flush()
            location.stop()
        @unknown default: break
        }
    }
}
