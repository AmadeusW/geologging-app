import SwiftUI
import GeoLogCore

/// Layout only: key grid, map (or the selected mode's view), bottom status bar, and the black overlay shown while dimmed.
struct ContentView: View {
    let session: Session
    /// Selected in the bottom bar. Modes without their own view yet show the map.
    @State private var mode: DisplayMode = .map

    var body: some View {
        ZStack {
            VStack(spacing: 12) {
                KeyGrid(legend: session.sequence.legend,
                        pending: session.sequence.pending,
                        flashes: session.sequence.flashes,
                        onPress: session.press)

                modeView
                    .clipShape(.rect(cornerRadius: 16))
                    .frame(maxHeight: .infinity)

                BottomBar(session: session, mode: $mode)
            }
            .padding()
            // Any touch (map pan/pinch/rotate included) restarts the dim countdown without
            // interfering with the views underneath.
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in session.dimmer.wake() })

            // While dimmed, this swallows the first tap and only wakes the screen, so a tap in a
            // pocket can't log an entry by accident.
            if session.dimmer.isDimmed {
                Color.black
                    .ignoresSafeArea()
                    .onTapGesture { session.dimmer.wake() }
            }
        }
        .background(.black)
        .statusBarHidden(session.dimmer.isDimmed)
        .persistentSystemOverlays(session.dimmer.isDimmed ? .hidden : .automatic)
        // Key-press rows only: automatic sound rows must not buzz.
        .sensoryFeedback(.impact, trigger: session.log.entries.lazy.filter(\.isKeyPress).count)
    }

    /// The area between the key grid and the bottom bar, picked by `mode`.
    @ViewBuilder private var modeView: some View {
        switch mode {
        case .microphone:
            SoundPanel(sound: session.sound, isRecording: session.recording.isRecording)
        case .accelerometer:
            MotionPanel(motion: session.motion, isRecording: session.recording.isRecording)
        case .map, .log:
            TrackMapView(pastSegments: session.history.segments,
                         sessionSegments: session.track.segments,
                         markers: LogMarker.markers(from: session.log.entries))
        }
    }
}
