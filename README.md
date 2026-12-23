# MiniMix

A tiny personal-use macOS menu-bar app that adds what macOS still doesn't have:

1. **Per-app volume and mute** — a slider and mute button for every app that is playing audio.
2. **Microphone / karaoke** — pick an input device, control its level, and monitor your voice
   through wired speakers or headphones while music plays.

Built on public Core Audio APIs (process taps, `CATapDescription` / `AudioHardwareCreateProcessTap`,
macOS 14.2+) so there is **no audio driver, kernel extension, or system extension** to install.
Originally scaffolded as "MiniMix" for a personal Mac; bundle ID `dev.nugra.minimix`.

## Requirements

- macOS 26.0 or later (tested on macOS 27.3.1) — uses Liquid Glass (`glassEffect`, `GlassEffectContainer`) and targets macOS 26+
- Command Line Tools (`xcode-select --install`) — full Xcode is optional
- Two permissions, requested only when you use the related feature:
  - **Screen & System Audio Recording** — needed for per-app volume taps. MiniMix taps
    individual apps' output to re-render it at your chosen gain; audio never leaves the Mac.
  - **Microphone** — needed only for karaoke monitoring.

## Download (GitHub Releases)

Prebuilt arm64 DMGs are published on the [Releases](../../releases) page. Pushing a `v*` tag runs
the GitHub Actions workflow (`.github/workflows/release.yml`), which tests, builds
`MiniMix-<version>.dmg`, uploads it as a workflow artifact, and creates the GitHub Release.

The app is **ad-hoc signed** (no paid Apple Developer ID / notarization), so macOS blocks the
first launch of a downloaded copy. Either right-click `MiniMix.app` → **Open** (or System Settings
→ Privacy & Security → **Open Anyway**), or clear the quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/MiniMix.app
```

Each release changes the signature, so macOS may ask for the audio capture / microphone
permissions again after updating.

## Build and run

```sh
cd /Users/nugra/Development/per-app-volume
./scripts/build-app.sh release       # compiles, assembles build/MiniMix.app, ad-hoc signs
./scripts/build-dmg.sh 0.1.0         # optional: packages build/MiniMix-0.1.0.dmg
open build/MiniMix.app
```

`build-app.sh` also accepts `VERSION` and `BUILD_NUMBER` env vars to stamp the built bundle's
version (the workflow passes the tag and run number; the Info.plist template stays `0.1.0`).

`build/MiniMix.app` is ad-hoc signed, so macOS may ask for the permissions again after a
rebuild. The app has no Dock icon; look for the slider icon in the menu bar.

With full Xcode installed, `xcodegen generate` produces an Xcode project from `project.yml`
(`brew install xcodegen`).

Run the unit tests (Swift Testing, no audio hardware touched):

```sh
swift test
```

## Using it

1. Click the menu-bar icon → **App volume**.
2. Press **Continue** on the permission card and allow *Screen & System Audio Recording*.
   (The permission is never requested without this explicit action.)
3. Start audio in an app. It appears in the list with a slider and mute button — **only apps currently
   outputting sound** are listed. Regular Dock-visible apps (including Apple apps such as Music
   or Safari) are shown; system daemons, accessory agents (e.g. Logi Options+), and helper
   processes are hidden, with helpers folded under their parent app (e.g. Teams helpers →
   Microsoft Teams).
   - Sliders run 0–100%; there is no boost above 100% and no clipping.
   - Apps return to their original sound when the tap is removed by setting them to 100% + unmuted,
     quitting MiniMix, or from **Reset all**.
4. **Microphone / Karaoke**:
   - Pick the input device, optionally set hardware input level (when the mic exposes one) and
     software mic gain, and mute with the mic button.
   - Turn on **Monitor mic to output** to hear yourself through the chosen output. The system
     asks for microphone permission at this point.
   - Use **headphones** while monitoring. Monitoring raw mic audio through speakers can
     feedback/howling. Bluetooth/AirPlay outputs are allowed but show a warning: the delay is
     large, so wired speakers or headphones are recommended for live singing.

## How it works

- `Sources/MiniMixKit/Audio/AudioProcessMonitor.swift` — enumerates Core Audio process objects,
  groups helpers by bundle ID, reports apps currently producing output.
- `Sources/MiniMixKit/Audio/PerAppAudioController.swift` — for each managed, playing app:
  private `CATapDescription(stereoMixdownOfProcesses:)` with `.mutedWhenTapped`, a private
  aggregate device named `MiniMix-<uuid>` on the current default output, and a real-time IOProc
  that copies the tapped stereo audio through a 30 ms smoothed gain ramp.
- `Sources/MiniMixKit/Audio/GainRamp.swift` — allocation-free exponential gain smoothing.
- `Sources/MiniMixKit/Audio/OrphanCleanup.swift` — destroys leftover `MiniMix-*` aggregate
  devices at launch after a crash or `kill -9`.
- `Sources/MiniMixKit/Audio/AudioCapturePermission.swift` — TCC preflight/request for
  `kTCCServiceAudioCapture` (no public API exists) so a muting tap is never created before
  access is granted.
- `Sources/MiniMixKit/Audio/MicDeviceMonitor.swift` — input device list and hardware input
  volume get/set.
- `Sources/MiniMixKit/Audio/MicMonitorController.swift` — `AVAudioEngine` passthrough
  (input → software gain → player node → output device), input level meter, estimated latency.
- `Sources/MiniMixKit/State/AppState.swift` — glues monitors, controllers, permissions,
  persistence and device-route changes to the UI.
- `Sources/MiniMixKit/State/VolumeStore.swift` — per-bundle volume/mute persisted in
  `UserDefaults`; default settings are never stored, so untouched apps are never tapped.
- `Sources/MiniMixKit/Audio/AppVisibility.swift` — resolves audio processes to Dock-visible
  (`.regular`) apps only, merges helpers into the longest matching parent bundle ID, and drops
  daemons/agents so only apps currently playing sound get a row.
- `Sources/MiniMixKit/Views/` — SwiftUI panel (`MenuBarExtra(.window)`) styled with Liquid Glass
  (`GlassEffectContainer`, `glassEffectID`, `.glassEffectTransition(.materialize)`); rows
  animate in/out as apps start/stop playing.

## Releasing

```sh
git tag -a v0.1.0 -m "MiniMix 0.1.0"
git push origin v0.1.0
```

The tag-triggered workflow runs on a `macos-26` (arm64) GitHub-hosted runner: it validates the
tag (`vMAJOR.MINOR.PATCH[-prerelease]`), runs `swift test`, builds `MiniMix.app`, builds
`MiniMix-<version>.dmg` (drag-to-Applications), uploads the DMG as a workflow artifact, and
publishes a GitHub Release with the DMG attached (via the preinstalled `gh` CLI using the default
`GITHUB_TOKEN`, no repository secrets). DMGs are arm64-only and require macOS 26+.

## License

[MIT](LICENSE)


- Taps are **stereo** only; multichannel devices get a stereo downmix/replay. Output devices
  with more than two channels get the stereo tap repeated across channels.
- The first sound of a tapped app can play at full volume for ~50 ms before the tap takes over.
- The microphone/recording indicator appears in the menu bar while any tap or the mic monitor is active.
- Apps that use echo cancellation (FaceTime, Zoom, WhatsApp calls) may misbehave when tapped;
  raise them to 100% + unmuted and avoid pinning them. A per-app ignore list is not implemented.
- Bluetooth output adds noticeable latency while tapped (hundreds of ms) and for mic
  monitoring (shown as a warning, not blocked). Wired output is recommended when controlling
  timing-sensitive apps or singing.
- Monitoring latency could not be verified on hardware here; `AVAudioEngine` requests a
  smaller buffer for explicitly selected output devices, so wired/headphones is the target.
- Mic monitoring applies gain per buffer without a cross-fade ramp; large jumps may produce a
  small click.
- If the app crashes or is `kill -9`'d while a tap is active, the OS normally releases the tap
  (restoring audio). Orphaned `MiniMix-*` aggregate devices are cleaned on next launch if the
  HAL reports them.
- Idle apps are never listed; saved volume/mute settings are still kept and re-applied when the
  app plays again (`Reset all` remains available while any saved settings exist).
- Apple system daemons and background agents are hidden; regular Apple apps stay controllable.
- Liquid Glass requires macOS 26 or later.
- Ad-hoc signing means TCC permissions can reset after rebuilding the app bundle.
