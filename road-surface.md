# Road surface roughness (Accelerometer mode)

Goal: rate the quality of a road surface while **riding a bicycle**, from the iPhone's
accelerometer, and put the result on the map next to the GPS track.

The signal chain and all maths are in `Sources/GeoLogCore/Motion.swift` (tests:
`MotionTests.swift`). `App/MotionService.swift` only feeds it `CMMotionManager` samples.

## What is measured

```
CMDeviceMotion.userAcceleration (gravity removed, g, 100 Hz)
  x 9.80665            -> m/s^2
  band-pass per axis   -> 2-40 Hz by default (2nd-order Butterworth high-pass + low-pass)
  magnitude sqrt(x^2+y^2+z^2)
  -> accumulate per log row / per track point:  RMS, mean |a|, peak
```

Output per row (`CSV`): `road_rms_ms2, road_mean_abs_ms2, road_peak_ms2`.
Output per track point (`TrackCSV`): `roughness_rms_ms2`, the RMS since the previous point,
ending at that GPS fix, so each stretch of line has its own value. Old 4-column track files
still load (roughness nil). The map does not draw it yet; colour each segment by its end
point's `roughness`.

## Decisions and why

**Gravity removed by the OS (`userAcceleration`), not by us.** Raw accelerometer data holds
about 1 g split over the axes by phone orientation; without removing it "roughness" would
mostly measure tilt. Sensor fusion separates it better than a filter could.

**Accumulate absolute/squared values, not average or max.** Signed acceleration oscillates
around zero, so its average says nothing. The max reports one jolt (a curb) and nothing about
texture. Rectified accumulation measures the energy delivered to the phone, so a long cobbled
stretch scores above one bump.

**RMS is the headline number.** `sqrt(mean(a^2))` is the quantity ISO 2631-1 uses for
whole-body vibration, so numbers are comparable with that literature, and it weights large
jolts more than mean |a| does (rough road should score disproportionately high). Mean |a|
is stored too: it is the robust version, less sensitive to a single shock. Both are
**normalised by sample count**, not summed, so a 2 s row and a 20 s row compare.

**Peak is stored but not shown.** A 0.1 s pothole inside a 10 s row barely moves RMS; the
peak is the only column that shows it. Cheap, CSV-only.

**One value, not per axis.** How the phone sits (pocket, handlebar mount, bag) changes which
axis carries the vibration; the vector length does not depend on it. Filtering is done per
axis *before* taking the magnitude. Filtering the magnitude would rectify it first and smear
the spectrum.

**Units: m/s^2 everywhere** (RMS, mean |a|, peak), as in ISO 2631. CoreMotion's g is converted.

**Which ISO, and what we do not claim.** ISO 2631-1 (mechanical vibration, evaluation of
human exposure to whole-body vibration) supplies the *unit and the RMS metric*. We do **not**
apply its frequency weighting (Wk/Wd) or claim compliance: the target is relative road
quality, not human comfort exposure. ISO 8608 (road profile PSD classes) needs a calibrated
profile and constant speed and is not used. A plain band-pass is a coarse stand-in for the
weighting: Wk peaks around 4-12.5 Hz, which sits inside our band.

## Filter choice

Default pass band **2-40 Hz**, configurable in iOS Settings (Band low / Band high):

- **Low edge 2 Hz** rejects pedalling (cadence 60-90 rpm = 1-1.5 Hz), body sway, steering and
  braking/acceleration, which are riding style and not surface, plus residual gravity drift.
- **High edge 40 Hz** keeps surface texture and wheel/frame resonances but stays under the
  50 Hz Nyquist limit of 100 Hz sampling (the app caps it at 45 Hz). Phone mounts and
  ADC noise add little above this.
- **2nd-order Butterworth** sections (Q = 1/sqrt 2): flat pass band, no ringing, cheap enough
  for 100 Hz. 12 dB/octave on each side is gentle; raise the order if pedalling still leaks
  through in tests.
- The first 1 s after start is dropped (filters start from rest and ring).

**These defaults are reasoned, not yet validated on real rides.** Tune them after riding the
same road on smooth asphalt and cobbles; compare RMS and look at the graph.

## Caveats

- **Speed.** Vibration amplitude grows with speed; the same road scores higher when ridden
  faster. Per-time RMS is logged; speed can be derived from the track points. Normalise
  later if needed.
- **Mounting and tyres.** Phone mount, tyre pressure and bike all change the absolute values.
  Compare rides with the same setup.
- The screen-off pocket case and bags damp vibration more than a handlebar mount.

## UI and settings

Graph and panel: `MotionPanel` / `MotionGraph`. The line is RMS over a sliding 0.5 s (raw
100 Hz would just be noise); the red step line and rows below show the recent period's RMS and
peak. Settings.bundle: `motionEnabled`, `motionBandLow`, `motionBandHigh`, `motionWindow`.

Rows: every log row (key presses and the microphone's automatic rows) carries the roughness
since the previous row, and the sound rows' time split also splits the motion data. With the
microphone off there are no automatic rows; the track points still carry roughness.
