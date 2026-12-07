import CoreMotion
import Observation
import GeoLogCore

/// Reads the accelerometer while recording and keeps road roughness (RMS of band-passed user
/// acceleration, m/s^2) since the last log row and since the last track point. Design and
/// reasoning: `road-surface.md`. The signal chain itself lives in Core (`MotionMeter`).
///
/// Needs no permission and, like the mic, runs only while recording and the app is active.
@Observable @MainActor
final class MotionService {
    private(set) var isRunning = false
    /// RMS over the last ~0.5 s (m/s^2); nil when stopped.
    private(set) var currentRMS: Double?
    /// Readings of the last `windowDuration` seconds for the live graph. Cleared when stopped.
    private(set) var history = MotionHistory(duration: 10)
    /// "Recent" RMS and peak; restarts every `windowDuration` seconds.
    private(set) var period = MotionPeriod(duration: 10)

    static let sampleRate = 100.0
    private static let g = 9.80665

    /// iOS Settings > GeoLog > Road surface (`motionEnabled`); on if never set.
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: "motionEnabled") as? Bool ?? true }
    static var isAvailable: Bool { probe.isDeviceMotionAvailable }
    /// Apple advises one `CMMotionManager` per app; this one is only asked, never started.
    private static let probe = CMMotionManager()

    /// `motionWindow` (s): graph width and "recent" stats period. Default 10.
    static var windowDuration: TimeInterval {
        SettingValue.number(UserDefaults.standard.object(forKey: "motionWindow"), default: 10)
    }

    /// `motionBandLow` / `motionBandHigh` (Hz). Read when capture starts. Default 2-40.
    static var band: MotionBand {
        let d = UserDefaults.standard
        return MotionBand(low: SettingValue.number(d.object(forKey: "motionBandLow"), default: MotionBand.default.low),
                          high: SettingValue.number(d.object(forKey: "motionBandHigh"), default: MotionBand.default.high))
    }

    /// Same clock as `CMDeviceMotion.timestamp` and the sound service.
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    @ObservationIgnored private let manager = CMMotionManager()
    @ObservationIgnored private var meter = MotionMeter()
    @ObservationIgnored private var rows = MotionAccumulator()
    @ObservationIgnored private var trackPoints = MotionAccumulator()

    /// Roughness since the previous log row (nil if the sensor delivered nothing).
    func drain() -> MotionSummary? { rows.drain() }

    /// Roughness from the previous row until `cutoff` (`now` clock); the rest stays for the next row.
    func drain(before cutoff: TimeInterval) -> MotionSummary? { rows.drain(before: cutoff) }

    /// RMS since the previous track point, for the map line (nil if the sensor delivered nothing).
    func drainTrackRoughness() -> Double? { trackPoints.drain()?.rms }

    /// Starts or stops capture to match what should be happening now. Cheap to call often.
    func update(shouldRun: Bool) {
        if shouldRun && Self.isEnabled {
            start()
        } else {
            stop()
        }
    }

    private func start() {
        guard !isRunning, manager.isDeviceMotionAvailable else { return }
        meter = MotionMeter(band: Self.band, sampleRate: Self.sampleRate)
        manager.deviceMotionUpdateInterval = 1 / Self.sampleRate
        isRunning = true
        // userAcceleration: gravity already removed by sensor fusion, in g, device axes.
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let motion else { return }
            MainActor.assumeIsolated { self?.handle(motion) }
        }
    }

    private func stop() {
        guard isRunning else { return }
        manager.stopDeviceMotionUpdates()
        isRunning = false
        rows.reset()
        trackPoints.reset()
        currentRMS = nil
        history.clear()
        period.restart(at: nil)
    }

    private func handle(_ motion: CMDeviceMotion) {
        guard isRunning else { return }
        let a = motion.userAcceleration
        guard let out = meter.process(x: a.x * Self.g, y: a.y * Self.g, z: a.z * Self.g) else { return }
        let time = motion.timestamp
        rows.add(out.magnitude, at: time)
        trackPoints.add(out.magnitude, at: time)
        let window = Self.windowDuration
        period.duration = window
        period.add(out.magnitude, at: time)
        guard out.readingDue else { return }
        history.duration = window
        currentRMS = out.smoothedRMS
        history.add(MotionReading(time: time, rms: out.smoothedRMS, recentRMS: period.rms))
    }
}
