# GeoLog - iPhone key-press geo logger

Native iOS app (SwiftUI) used while walking around a city. A 9-key USB keypad (or the on-screen
3x3 grid) drives a state machine; each completed key sequence becomes a log row:
`timestamp, label, keys, latitude, longitude, accuracy_m, fix_age_s, recent_max_loudness_db,
median_loudness_db, recent_sound, recent_sound_confidence, road_rms_ms2, road_mean_abs_ms2, road_peak_ms2` (sound columns named after the panel rows,
covering the time since the previous row: each row is stamped when its audio ends, so its audio
runs from the previous row's timestamp to its own; road columns likewise, see `road-surface.md`).
Rows live in memory and are flushed to a CSV in the app's Documents folder every 60 s
(visible in the Files app: file sharing is enabled).

## Layout
- `Sources/GeoLogCore/` - pure Swift, Foundation only. `Key`, `SequenceMap` (sequence -> label),
  `SequenceMachine` (state machine, time injected), `LogEntry`/`CSV`. **All logic goes here.**
  `Track.swift`: `TrackPoint`, `TrackSettings`, `TrackSampler` (thins ~1 Hz fixes to the sample
  interval), `TrackCSV` (append-only format), `Track.segments` (split on gaps).
  `Markers.swift`: `LogMarker` (entry placed on the map, emoji from `SequenceMap`).
  `SequenceMap.default` is the one table of sequence -> label -> emoji, shared by keypad and map.
  `Motion.swift`: road roughness (`MotionMeter` band-pass + magnitude, `MotionAccumulator` per row,
  `MotionHistory`, `MotionPeriod`). Design and reasons: `road-surface.md`.
  `AmbientSound.swift` / `SoundWindow.swift`: `LevelMeter`, `SoundAccumulator` (per log row),
  `SoundHistory` (graph), `SoundPeriod` ("recent" stats), `SoundAutoLog` (when the mic logs a row).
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
    max / median loudness and most confident class since the last row via `SoundAccumulator` (Core). Runs only
    while recording and active. `micEnabled` toggle in Settings.bundle; device picked with the mic
    menu in the bottom bar's Microphone mode (`micInputUID`), since Settings.bundle can't list devices.
  - `MotionService`: `CMMotionManager` device motion at 100 Hz -> `MotionMeter`; roughness (RMS, m/s²)
    since the last row and since the last track point. Runs while recording and active.
    `MotionPanel` + `MotionGraph` are the Accelerometer mode's view. Settings: `motionEnabled`,
    `motionBandLow/High`, `motionWindow`. Track points carry `roughness` (map colouring not drawn yet).
  - `BottomBar`: timer/record button, display-mode buttons (Map, Log, Microphone,
    Accelerometer), mode-specific control on the right. Map, Microphone and Accelerometer have views; the others
    show the map for now
  - `SoundPanel` + `SoundGraph`: Microphone mode's view in the map's place: scrolling level graph
    over the last `soundWindow` s (default 10), current loudness, recent max / median (restart every
    window), sound now, recent top sound. Values are dBFS (negative, 0 = full scale), not dB SPL.
  - `SoundAutoLogger`: while recording with the mic running, writes rows without keys. A new
    class with confidence > 50 % is reported at once, or once `soundMinGap` s (default 5) since the
    previous row have passed (a more confident new class meanwhile replaces it). Then two rows:
    "ambient" = since the previous row until `soundPreRoll` s (default 2) before detection, and
    "sound" = since then (🔊 on the map); the recent window restarts. Also "ambient" when no row
    was written for `soundLogInterval` s (default 20), and when the mic stops for any reason
    (recording off, app inactive/background, interruption, restart; written before the flush).
    Stop/restart then clears all sound state. The split "ambient" row is stamped at its cutoff.
    "ambient" rows aren't on the map.
  - `ScreenDimmer`, `ContentView` (layout), `Storage`, `ConfigFile`
- Map layers: past sessions (faint blue), this session (orange), logged-entry emoji markers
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
