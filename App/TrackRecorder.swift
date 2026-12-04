import Observation
import GeoLogCore

/// Records this session's breadcrumb trail: thins the GPS stream, keeps the points for the map,
/// and hands unsaved ones to the store on `flush()`.
@Observable @MainActor
final class TrackRecorder {
    /// This session's line, split where GPS went quiet and where the loudness band changes.
    private(set) var runs: [TrackRun] = []

    @ObservationIgnored private var sampler: TrackSampler
    @ObservationIgnored private let maxGap: Double
    @ObservationIgnored private let store: TrackStore
    @ObservationIgnored private var points: [TrackPoint] = []
    @ObservationIgnored private var unsaved: [TrackPoint] = []

    init(settings: TrackSettings, store: TrackStore) {
        sampler = TrackSampler(settings: settings)
        maxGap = settings.sanitized.maxGap
        self.store = store
    }

    /// `sound` is asked only when the fix is kept: it returns what was heard since the previous
    /// kept point and starts over.
    func offer(_ fix: LocationFix, sound: () -> SoundSummary?) {
        guard var point = sampler.offer(fix) else { return }
        point.sound = sound()
        points.append(point)
        unsaved.append(point)
        runs = Track.segments(points, maxGap: maxGap).flatMap(Track.loudnessRuns)
    }

    func flush() {
        do {
            try store.append(unsaved)
            unsaved.removeAll()
        } catch {
            print("Track save failed: \(error)")   // kept in `unsaved`: retried next flush
        }
    }
}
