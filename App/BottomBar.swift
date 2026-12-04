import SwiftUI

/// What the bottom half of the screen shows. Only `.map` has content so far; the bar already
/// switches between modes.
enum DisplayMode: CaseIterable, Identifiable {
    case map, log, microphone, accelerometer

    var id: Self { self }

    var title: String {
        switch self {
        case .map: "Map"
        case .log: "Log"
        case .microphone: "Microphone"
        case .accelerometer: "Accelerometer"
        }
    }

    var symbol: String {
        switch self {
        case .map: "map"
        case .log: "list.bullet"
        case .microphone: "waveform"
        case .accelerometer: "move.3d"
        }
    }
}

/// Bottom bar: timer/record button, one button per display mode, then a control for the
/// selected mode on the right.
struct BottomBar: View {
    let session: Session
    @Binding var mode: DisplayMode

    var body: some View {
        HStack(spacing: 6) {
            timerButton
            ForEach(DisplayMode.allCases) { item in
                modeButton(item)
            }
            Spacer(minLength: 4)
            modeControl
        }
    }

    /// Shows READY, then the elapsed time; tapping starts/pauses recording. Flashes when a key
    /// is pressed while not recording.
    private var timerButton: some View {
        Button { session.toggleRecording() } label: {
            HStack(spacing: 6) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(session.recording.display(at: context.date))
                        .font(.callout.monospacedDigit().bold())
                        .lineLimit(1)
                        .fixedSize()
                }
                recordingDot
            }
        }
        .buttonStyle(.bordered)
        .tint(.white)
        .phaseAnimator([false, true, false, true, false],
                       trigger: session.recording.promptCount) { button, lit in
            button.brightness(lit ? 0.5 : 0).scaleEffect(lit ? 1.15 : 1)
        } animation: { _ in .easeInOut(duration: 0.15) }
        .accessibilityLabel(session.recording.buttonTitle)
    }

    /// Blinking red while recording, steady green otherwise.
    private var recordingDot: some View {
        let recording = session.recording.isRecording
        return Circle()
            .fill(recording ? .red : .green)
            .frame(width: 10, height: 10)
            // No trigger: cycles continuously; opacity is pinned to 1 when not recording.
            .phaseAnimator([1.0, 0.15]) { dot, opacity in
                dot.opacity(recording ? opacity : 1)
            } animation: { _ in .easeInOut(duration: 0.6) }
    }

    private func modeButton(_ item: DisplayMode) -> some View {
        Button { mode = item } label: {
            Image(systemName: item.symbol)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.bordered)
        .tint(item == mode ? .orange : .gray)
        .accessibilityLabel(item.title)
        .accessibilityAddTraits(item == mode ? .isSelected : [])
    }

    /// Mode-specific control on the right edge.
    @ViewBuilder private var modeControl: some View {
        switch mode {
        case .map:
            Text(gpsStatus)
                .font(.footnote.monospaced())
                .foregroundStyle(.gray)
        case .log:
            Text("\(session.log.entries.count)")
                .font(.footnote.monospaced())
                .foregroundStyle(.gray)
        case .microphone:
            micMenu
        case .accelerometer:
            EmptyView()
        }
    }

    private var gpsStatus: String {
        if session.location.isDenied { return "DENIED" }
        return session.location.latest.map { "±\(Int($0.horizontalAccuracy))m" } ?? "no fix"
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
}
