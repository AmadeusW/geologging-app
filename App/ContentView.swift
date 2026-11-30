import SwiftUI
import GeoLogCore

/// Layout only: status line, key grid, map, and the black overlay shown while dimmed.
struct ContentView: View {
    let session: Session

    var body: some View {
        ZStack {
            VStack(spacing: 12) {
                topBar

                KeyGrid(legend: session.sequence.legend,
                        pending: session.sequence.pending,
                        flashes: session.sequence.flashes,
                        onPress: session.press)

                TrackMapView(pastSegments: session.history.segments,
                             sessionSegments: session.track.segments,
                             markers: LogMarker.markers(from: session.log.entries))
                    .clipShape(.rect(cornerRadius: 16))
                    .frame(maxHeight: .infinity)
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
        .sensoryFeedback(.impact, trigger: session.log.entries.count)
    }

    private var topBar: some View {
        HStack {
            Circle()
                .fill(.red)
                .frame(width: 10, height: 10)
                .phaseAnimator([1.0, 0.15], trigger: session.recording.isRecording) { dot, opacity in
                    dot.opacity(session.recording.isRecording ? opacity : 0)
                } animation: { _ in .easeInOut(duration: 0.6) }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text(session.recording.display(at: context.date))
                    .font(.title3.monospacedDigit().bold())
                    .foregroundStyle(.white)
            }
            Spacer()
            Text(statusLine)
                .font(.footnote.monospaced())
                .foregroundStyle(.gray)
            micMenu
            Button(session.recording.buttonTitle) { session.toggleRecording() }
                .buttonStyle(.borderedProminent)
                .tint(session.recording.isRecording ? .orange : .red)
                .phaseAnimator([false, true, false, true, false],
                               trigger: session.recording.promptCount) { button, lit in
                    button.brightness(lit ? 0.5 : 0).scaleEffect(lit ? 1.15 : 1)
                } animation: { _ in .easeInOut(duration: 0.15) }
        }
    }

    /// Microphone picker (iOS Settings can't list devices, so it lives here).
    private var micMenu: some View {
        Menu {
            Picker("Microphone", selection: Binding(get: { session.sound.selectedInputUID },
                                                    set: { session.sound.selectedInputUID = $0 })) {
                Text("Automatic").tag(String?.none)
                ForEach(session.sound.inputs) { input in
                    Text(input.name).tag(String?.some(input.id))
                }
            }
        } label: {
            Image(systemName: AmbientSoundService.isEnabled ? "mic" : "mic.slash")
        }
    }

    private var statusLine: String {
        let gps = session.location.isDenied ? "DENIED"
            : session.location.latest.map { "±\(Int($0.horizontalAccuracy))m" } ?? "no fix"
        return "gps \(gps)"
    }
}
