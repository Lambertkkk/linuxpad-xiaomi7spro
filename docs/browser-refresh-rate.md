# Browser frame rate = display refresh rate (144 Hz on Pad 7S Pro)

The Chromium in LinuxPad runs with `--disable-gpu` (software rasterizer;
ANGLE/EGL still cannot create a context here), but its compositor
`requestAnimationFrame` pacing follows the XRandR refresh rate that the
Lorie X server reports. That rate is snapshotted from
`Display.getRefreshRate()` when the Lorie surface is created
(`LorieView.java`), so it only changes on a session restart.

Measured on device (local RAF-count page, windowed Chromium):

| XRandR rate | Browser RAF |
|---:|---:|
| 119.95 Hz (was the cap) | ~118 FPS |
| 143.99 Hz | ~142 FPS |

## Raising the cap from 120 Hz to 144 Hz

The app already requests the maximum supported mode via
`preferredDisplayModeId` on its window (drawer high-refresh toggle ON =
max mode, OFF = 60 Hz). What actually capped it at 120 Hz was MIUI's
highest-priority refresh-rate vote, driven by the secure setting
`miui_refresh_rate`. Setting only the AOSP `peak_refresh_rate` is not
enough. From adb:

```bash
adb shell settings put system peak_refresh_rate 144
adb shell settings put system user_refresh_rate 144
adb shell settings put secure miui_refresh_rate 144
adb shell settings put secure user_refresh_rate 144
```

Verify the vote flipped (`mMaxRefreshRate=144.0` under
`PRIORITY_MIUI_REFRESH_RATE`, `mActiveRenderFrameRate=144.00002` in
`adb shell dumpsys display`), then restart the LinuxPad session
(force-stop + relaunch) so the new surface picks up 144 Hz, and confirm
inside the container:

```bash
xrandr   # builtin 3200x2136   143.99*
```

Notes:

- This allows up to 144 Hz system-wide while apps vote for it; power
  draw is slightly higher than at 120 Hz.
- To go back: put the same keys to `120`, restart the session.
- To cap the browser at 60 FPS instead, use the drawer refresh toggle
  (low) — no Chromium flags needed. `--disable-frame-rate-limit` /
  `--disable-gpu-vsync` would decouple RAF from vsync, but the panel
  still presents at its mode rate, so it only burns CPU.
