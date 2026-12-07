import AVFoundation
import SoundAnalysis
import Observation
import GeoLogCore

/// Listens to the microphone while recording and keeps the max / median loudness and best sound class
/// since the last log row. One `AVAudioEngine` tap feeds both the level meter
/// (`LevelMeter`, RMS dBFS) and `SoundAnalysis`.
///
/// The app only runs while active (see `Session`), so no `audio` background mode is needed.
@Observable @MainActor
final class AmbientSoundService {
    struct Input: Identifiable, Equatable {
        let id: String      // AVAudioSessionPortDescription.uid
        let name: String
    }

    /// Microphones iOS currently offers (built-in, USB, ...).
    private(set) var inputs: [Input] = []
    private(set) var isDenied = false
    private(set) var isRunning = false

    /// Latest buffer level ("current loudness", dBFS) and latest classification ("sound now").
    /// nil when stopped.
    private(set) var currentLoudness: Double?
    private(set) var soundNow: String?
    private(set) var soundNowConfidence: Double?
    /// Readings of the last `windowDuration` seconds, for the live graph. Cleared when stopped.
    private(set) var history = SoundHistory(duration: 10)
    /// "Recent" stats (max level, median, top class) since the last GPS track point: restarted
    /// by `takeTrackSound()`, or by itself after `maxStretch`. Key rows store `period.summary`.
    private(set) var period = SoundPeriod(maxDuration: 20)

    /// Every classification result (top class of each analysis window), on the main actor.
    /// Called after the result is in the row accumulator (so rows written from here include it).
    /// `time` is when the result was added (`now` clock).
    @ObservationIgnored var onClassification: ((_ name: String, _ confidence: Double, _ time: TimeInterval) -> Void)?

    /// Capture is stopping (any reason). What was captured is discarded right after, so a
    /// (re)start begins empty.
    @ObservationIgnored var onStop: (() -> Void)?

    /// iOS Settings > GeoLog > Microphone (`soundWindow`): seconds covered by the graph.
    /// 10 s if never set. Re-read on every reading.
    static var windowDuration: TimeInterval {
        SettingValue.seconds(UserDefaults.standard.object(forKey: "soundWindow"), default: 10)
    }

    /// iOS Settings > GeoLog > Microphone (`soundMaxStretch`): longest the "recent" stats run
    /// without a GPS track point. 20 s if never set. Re-read on every reading.
    static var maxStretch: TimeInterval {
        SettingValue.seconds(UserDefaults.standard.object(forKey: "soundMaxStretch"), default: 20)
    }

    /// Clock used for readings and periods (same as `SoundReading.time`).
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Chosen microphone's uid; nil = let iOS pick. Persisted. Applied when capture (re)starts
    /// and immediately if running.
    var selectedInputUID: String? {
        didSet {
            UserDefaults.standard.set(selectedInputUID, forKey: Self.inputKey)
            if isRunning { applyPreferredInput() }
        }
    }

    /// iOS Settings > GeoLog > Microphone (`micEnabled`); on if never set. Re-read on every use.
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: "micEnabled") as? Bool ?? true }
    private static let inputKey = "micInputUID"

    /// Audio since the last "sound" row, kept with times so the row can start at the pre-roll.
    @ObservationIgnored private var accumulator = SoundAccumulator()
    @ObservationIgnored private var engine: AVAudioEngine?
    @ObservationIgnored private var analyzer: SNAudioStreamAnalyzer?
    @ObservationIgnored private var observer: ClassificationObserver?
    @ObservationIgnored private let analysisQueue = DispatchQueue(label: "geolog.sound-analysis")
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    @ObservationIgnored private var routeWatcher: Task<Void, Never>?
    @ObservationIgnored private var wanted = false

    init() {
        selectedInputUID = UserDefaults.standard.string(forKey: Self.inputKey)
        configureSession()
        refreshInputs()
        routeWatcher = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification) {
                self?.refreshInputs()
            }
        }
    }

    /// Max / median loudness and best class since the previous call (nil if nothing was captured).
    /// For "sound" rows.
    func drain() -> SoundSummary? { accumulator.drain() }

    /// Max / median loudness and best class from the previous drain until `cutoff` (`now`
    /// clock); the rest stays for the next drain.
    func drain(before cutoff: TimeInterval) -> SoundSummary? { accumulator.drain(before: cutoff) }

    /// The "recent" period's stats, for the GPS track point being recorded (nil if nothing was
    /// captured); a new period starts now.
    func takeTrackSound() -> SoundSummary? {
        let now = Self.now
        defer { period.restart(at: now) }
        return period.summary
    }

    /// Starts or stops capture to match what should be happening now. Cheap to call often.
    func update(shouldRun: Bool) {
        wanted = shouldRun && Self.isEnabled
        if wanted {
            guard !isRunning, startTask == nil else { return }
            startTask = Task { [weak self] in
                await self?.begin()
                self?.startTask = nil
            }
        } else {
            teardown()
        }
    }

    // MARK: - Lifecycle

    private func begin() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            isDenied = true
            return
        }
        isDenied = false
        guard !Task.isCancelled, wanted else { return }
        startEngine()
        watchers = [
            Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange) {
                    self?.restart()
                }
            },
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification) {
                    let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    switch raw.flatMap(AVAudioSession.InterruptionType.init) {
                    case .began: self?.stopEngine()
                    case .ended: self?.restart()
                    default: break
                    }
                }
            },
        ]
    }

    private func restart() {
        guard wanted else { return }
        stopEngine()
        startEngine()
    }

    private func teardown() {
        startTask?.cancel()
        startTask = nil
        watchers.forEach { $0.cancel() }
        watchers = []
        stopEngine()
    }

    // MARK: - Engine

    private func configureSession() {
        // .measurement: no AGC / noise suppression, so levels are comparable over time.
        // No Bluetooth option, so AirPods can't hijack the input. Mix, so music keeps playing.
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .measurement,
                                                         options: [.mixWithOthers])
    }

    private func startEngine() {
        guard engine == nil else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            configureSession()
            try session.setActive(true)
            applyPreferredInput()
            refreshInputs()

            let engine = AVAudioEngine()
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { throw CocoaError(.featureUnsupported) }

            let analyzer = SNAudioStreamAnalyzer(format: format)
            let source = ObjectIdentifier(analyzer)
            let observer = ClassificationObserver { [weak self] name, confidence in
                Task { @MainActor in self?.addClassification(name, confidence: confidence, from: source) }
            }
            try analyzer.add(try SNClassifySoundRequest(classifierIdentifier: .version1), withObserver: observer)

            Self.installTap(on: engine.inputNode, format: format, analyzer: analyzer, queue: analysisQueue) {
                [weak self] loudness in
                Task { @MainActor in self?.addLevel(loudness, from: source) }
            }
            try engine.start()
            self.engine = engine
            self.analyzer = analyzer
            self.observer = observer
            isRunning = true
        } catch {
            print("Microphone start failed: \(error)")
            stopEngine()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func stopEngine() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        if let analyzer { analysisQueue.async { analyzer.removeAllRequests() } }
        analyzer = nil
        observer = nil
        let wasRunning = isRunning
        if wasRunning { onStop?() }
        accumulator.reset()
        isRunning = false
        currentLoudness = nil
        soundNow = nil
        soundNowConfidence = nil
        history.clear()
        period.restart(at: nil)
        if wasRunning { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// Built outside the main actor on purpose: the block runs on the audio thread.
    private nonisolated static func installTap(on node: AVAudioInputNode, format: AVAudioFormat,
                                               analyzer: SNAudioStreamAnalyzer, queue: DispatchQueue,
                                               onLevel: @escaping @Sendable (Double) -> Void) {
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, when in
            if let channel = buffer.floatChannelData?[0] {
                let m = LevelMeter.measure(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                onLevel(m.average)
            }
            queue.async { analyzer.analyze(buffer, atAudioFramePosition: when.sampleTime) }
        }
    }

    /// Results still queued from an earlier capture (`source` no longer current) are dropped.
    private func isCurrent(_ source: ObjectIdentifier) -> Bool {
        analyzer.map(ObjectIdentifier.init) == source
    }

    private func addLevel(_ loudness: Double, from source: ObjectIdentifier) {
        guard isCurrent(source) else { return }
        let now = Self.now, window = Self.windowDuration
        accumulator.addLevel(loudness, at: now)
        trimRowAudio(at: now)
        currentLoudness = loudness
        history.duration = window
        period.maxDuration = Self.maxStretch
        period.addLevel(average: loudness, at: now)
        history.add(SoundReading(time: now, average: loudness,
                                 median: period.median, max: period.maxAverage))
    }

    /// A pending sound row needs at most `minGap` + `preRoll` s of audio; keep no more, whether
    /// or not GPS fixes arrive.
    private func trimRowAudio(at now: TimeInterval) {
        accumulator.trim(before: now - (SoundAutoLogger.minGap + SoundAutoLogger.preRoll))
    }

    private func addClassification(_ name: String, confidence: Double, from source: ObjectIdentifier) {
        guard isCurrent(source) else { return }
        let now = Self.now
        accumulator.addClassification(name, confidence: confidence, at: now)
        trimRowAudio(at: now)
        onClassification?(name, confidence, now)
        soundNow = name
        soundNowConfidence = confidence
        period.addClassification(name, confidence: confidence, at: now)
    }

    // MARK: - Devices

    private func applyPreferredInput() {
        let session = AVAudioSession.sharedInstance()
        let port = session.availableInputs?.first { $0.uid == selectedInputUID }
        try? session.setPreferredInput(port)    // nil = automatic
    }

    private func refreshInputs() {
        let found = (AVAudioSession.sharedInstance().availableInputs ?? [])
            .map { Input(id: $0.uid, name: $0.portName) }
        if found != inputs { inputs = found }
    }
}

/// Bridges `SNResultsObserving` (delivered on the analysis queue) to a closure that receives the
/// most confident class of each result window.
private final class ClassificationObserver: NSObject, SNResultsObserving {
    private let onResult: @Sendable (String, Double) -> Void

    init(onResult: @escaping @Sendable (String, Double) -> Void) { self.onResult = onResult }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult,
              let top = result.classifications.max(by: { $0.confidence < $1.confidence }) else { return }
        onResult(top.identifier, top.confidence)
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        print("Sound classification failed: \(error)")
    }
}
