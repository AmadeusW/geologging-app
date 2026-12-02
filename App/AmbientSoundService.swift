import AVFoundation
import SoundAnalysis
import Observation
import GeoLogCore

/// Listens to the microphone while recording and keeps the max level and best sound class
/// since the last log row. One `AVAudioEngine` tap feeds both the level meter
/// (`LevelMeter`, dBFS like `averagePower`/`peakPower`) and `SoundAnalysis`.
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

    /// Latest buffer level and latest classification, for the live display. Empty when stopped.
    private(set) var live = SoundSummary()
    /// What the next log row will get: max level / best class since the last row.
    private(set) var pending: SoundSummary?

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

    /// Max level / best class since the previous call (nil if nothing was captured).
    func drain() -> SoundSummary? {
        defer { pending = nil }
        return accumulator.drain()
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
        accumulator.reset()        // first row after (re)start covers only time since now
        pending = nil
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
            let observer = ClassificationObserver { [weak self] name, confidence in
                Task { @MainActor in self?.addClassification(name, confidence: confidence) }
            }
            try analyzer.add(try SNClassifySoundRequest(classifierIdentifier: .version1), withObserver: observer)

            Self.installTap(on: engine.inputNode, format: format, analyzer: analyzer, queue: analysisQueue) {
                [weak self] average, peak in
                Task { @MainActor in self?.addLevel(average: average, peak: peak) }
            }
            try engine.start()
            self.engine = engine
            self.analyzer = analyzer
            self.observer = observer
            isRunning = true
        } catch {
            print("Microphone start failed: \(error)")
            stopEngine()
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
        isRunning = false
        live = SoundSummary()
        if wasRunning { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    /// Built outside the main actor on purpose: the block runs on the audio thread.
    private nonisolated static func installTap(on node: AVAudioInputNode, format: AVAudioFormat,
                                               analyzer: SNAudioStreamAnalyzer, queue: DispatchQueue,
                                               onLevel: @escaping @Sendable (Double, Double) -> Void) {
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, when in
            if let channel = buffer.floatChannelData?[0] {
                let m = LevelMeter.measure(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
                onLevel(m.average, m.peak)
            }
            queue.async { analyzer.analyze(buffer, atAudioFramePosition: when.sampleTime) }
        }
    }

    private func addLevel(average: Double, peak: Double) {
        guard isRunning else { return }
        accumulator.addLevel(average: average, peak: peak)
        live.averagePower = average
        live.peakPower = peak
        pending = accumulator.current
    }

    private func addClassification(_ name: String, confidence: Double) {
        guard isRunning else { return }
        accumulator.addClassification(name, confidence: confidence)
        live.soundClass = name
        live.classConfidence = confidence
        pending = accumulator.current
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
