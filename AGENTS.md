# GeoLog - iPhone key-press geo logger

Native iOS app (SwiftUI) used while walking around a city. A 9-key USB keypad (or the on-screen
3x3 grid) drives a state machine; each completed key sequence becomes a log row:
`timestamp, label, keys, latitude, longitude, accuracy_m, fix_age_s, recent_max_loudness_db,
median_loudness_db, recent_sound, recent_sound_confidence` (sound columns named after the panel rows,
all from the "recent" period: since the last GPS track point. A "sound" row instead covers
`soundPreRoll` s before the sound was detected until the row).
Rows live in memory and are flushed to a CSV in the app's Documents folder every 60 s
(visible in the Files app: file sharing is enabled).

## Principles
- Keep the app lean. Not recording means nothing accumulates: no sound, location or track data is
  collected or buffered. Buffers are bounded by their own clock (e.g. sound-row audio is trimmed on
  every reading), never by an external event such as a GPS fix that may not arrive.
- Stopping the recording clears all caches (mic buffers, "recent" period, graph history, auto-logger).

## Layout
- `Sources/GeoLogCore/` - pure Swift, Foundation only. `Key`, `SequenceMap` (sequence -> label),
  `SequenceMachine` (state machine, time injected), `LogEntry`/`CSV`. **All logic goes here.**
  `Track.swift`: `TrackPoint` (with the `SoundSummary` since the previous point), `TrackSettings`,
  `TrackSampler` (thins ~1 Hz fixes to the sample interval), `TrackCSV` (append-only format:
  time, lat, lon, accuracy, max/median loudness, sound, confidence; old 4-column files still load),
  `Track.segments` (split on gaps), `Track.loudnessRuns` + `LoudnessBand` (map colours).
  `Markers.swift`: `LogMarker` (entry placed on the map, emoji from `SequenceMap`).
  `SequenceMap.default` is the one table of sequence -> label -> emoji, shared by keypad and map.
  `AmbientSound.swift` / `SoundWindow.swift`: `LevelMeter`, `SoundAccumulator` ("sound" rows; trimmed at each GPS track point to the last
  `soundMinGap` + `soundPreRoll` s),
  `SoundHistory` (graph), `SoundPeriod` ("recent" stats, restarted at each GPS track point, or by itself after
  `soundMaxStretch` s (default 20) without one; stored with the point; key rows store it
  without restarting), `SoundAutoLog` (when the mic logs a row).
- `Tests/GeoLogCoreTests/` - XCTest. Runs on Linux and macOS with `swift test`.
- `App/` - thin iOS 27 shell (SwiftUI, `@Observable`, async/await, no Combine). One file per
  responsibility; `Session` only wires them together:
  - Input: `KeyboardInput` (GCKeyboard -> `AsyncStream<Key>`), `KeyGrid` (touch)
  - `SequenceRunner`: keys -> `SequenceMachine` (+ timeout tick) -> `onCommit`
  - `EntryLog` (in memory) / `EntryLogStore` (CSV in Documents, flushed every 60 s)
  - `LocationService`: `CLLocationUpdate.liveUpdates` + `CLBackgroundActivitySession`
  - `TrackRecorder` (this session, thinned by `TrackSampler`) / `TrackHistory` (past sessions)
    / `TrackStore` (append-only files, `Documents/tracks/`)
  - `TrackMapView`: SwiftUI `Map`; MapKit provides user dot, heading, camera follow
  - `AmbientSoundService`: one `AVAudioEngine` tap -> `LevelMeter` (dBFS avg/peak) + `SoundAnalysis`;
    "recent" period (`SoundPeriod`) for track points and key rows; `SoundAccumulator` (Core) for "sound" rows. Runs only
    while recording and active. `micEnabled` toggle in Settings.bundle; device picked with the mic
    menu in the bottom bar's Microphone mode (`micInputUID`), since Settings.bundle can't list devices.
  - `BottomBar`: timer/record button, display-mode buttons (Map, Log, Microphone,
    Accelerometer), mode-specific control on the right. Map and Microphone have views; the others
    show the map for now
  - `SoundPanel` + `SoundGraph`: Microphone mode's view in the map's place: scrolling level graph
    over the last `soundWindow` s (default 10), current loudness, recent max / median (since the
    last GPS track point, at most `soundMaxStretch` s), sound now, recent top sound. Values are dBFS (negative, 0 = full scale), not dB SPL.
  - `SoundAutoLogger`: while recording with the mic running, writes "sound" rows (no keys, 🔊 on
    the map) only for detected sounds. A new class with confidence > 50 % is reported at once, or
    once `soundMinGap` s (default 5) since the previous row have passed (a more confident new class
    meanwhile replaces it). The row covers `soundPreRoll` s (default 2) before detection until
    now; audio before that is discarded. No periodic or background rows. Mic stop/restart clears all sound state.
  - `ScreenDimmer`, `ContentView` (layout), `Storage`, `ConfigFile`
- Map layers: past sessions (faint blue), this session coloured by max loudness heard while
  walking each piece (`TrackPoint.sound`; `LoudnessBand`: < -60 green,
  -60..-50 yellow-green, -50..-40 yellow, -40..-30 orange, >= -30 red, no mic data blue), logged-entry emoji markers
  (same emoji as the keypad, from `SequenceMap.default`). User-editable JSON in Documents,
  written with defaults on first run: `track-settings.json` (`sampleInterval` default 5 s,
  `maxAccuracy`, `maxGap`). No in-app editor yet.
- iOS Settings (Settings.bundle): numeric values are text fields with no upper bounds, parsed by
  `SettingValue` (Core); invalid/negative falls back to the default.
- `project.yml` - XcodeGen spec. The `.xcodeproj` is generated and git-ignored.

## Dev environment
- Dev machine is Linux (Fedora): can edit and `swift test` the Core package
  (`sudo dnf install swift-lang`), but cannot build the iOS app. Building needs macOS + Xcode:
  `brew install xcodegen && xcodegen generate && open GeoLog.xcodeproj`, set the signing team,
  run on a real iPhone (GPS/keyboard/brightness don't work in the simulator).
- App code has NOT been compiled yet (Swift 5 language mode, iOS 27 deployment target). Expect small compile fixes on the first Xcode build.
- Free Apple ID signing expires after 7 days; fine for testing.

## Behaviour requirements
- Screen-off alternative: after 10 s without touch, UI goes pure black and
  `UIScreen.main.brightness = 0` (OLED = almost no power); `isIdleTimerDisabled = true`.
  Any input restores brightness and shows the current state-machine legend on the grid. A touch
  while dimmed only wakes (does not press a key); a keyboard press wakes AND registers.
  Every key press restarts the 10 s dim countdown. (Locked phone delivers no keyboard input: verified.)
- Location: background mode `location`, `allowsBackgroundLocationUpdates`, best accuracy,
  no auto-pause. The latest fix is attached to each entry at commit time; `fix_age_s` shows staleness.
- Touch and keyboard feed the same `SessionModel.press(_:)`.

## State machine rules (see `SequenceMachine.swift`, covered by tests)
- State = key prefix pressed so far. Valid path -> advance; complete entry with no longer
  extension -> commit immediately; entry that is also a prefix of a longer one -> commit on
  timeout (5 s default, configurable, since last key) or when the next key doesn't extend it.
- Invalid key: pending prefix is committed (if an entry) or abandoned, then the key is retried
  as a fresh start.
- `SequenceMap.default` implements `statemachine.md`. `cancelKey` (7): mid-sequence it drops the
  pending prefix silently; alone it logs "reset". 6 and 9 are entries too (commit on timeout).
  Keys 2 and 3 are unassigned: shown greyed/disabled. `SequenceMap.legend(after:)` drives the grid labels.

## Open items / unverified
1. **Keyboard while phone is locked/backgrounded**: unknown whether `GCKeyboard` delivers
   events; USB Restricted Mode may also cut the accessory after ~1 h locked. Test on device.
2. Keypad mapping assumes numeric-keypad key codes (7 8 9 / 4 5 6 / 1 2 3). A macropad that
   sends top-row digits would need an extra mapping in `KeyboardMonitor`.
3. Timeout value (default 5 s, configurable in iOS Settings).

## Agent skills

### Issue tracker

Issues live in GitHub Issues for AmadeusW/geologging-app (via `gh`). See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context: one `GLOSSARY.md` + `docs/adr/` at the repo root. See `docs/agents/domain.md`.
