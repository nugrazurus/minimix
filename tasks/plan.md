# Implementation Plan: MiniMix — Per-App Volume + Mic Monitor for macOS

Source spec: none (requirements agreed in conversation, 2026-12-23)

## Overview

A personal-use menu bar app for this Mac (macOS 27.3.1) with two feature areas:

1. **Per-app volume** — list applications currently playing audio and give each its own
   volume slider (0–100%) and mute button. Built on Apple's **Core Audio process taps**
   (public API since macOS 14.2): tap one app's audio, mute its original path, re-render it
   through our own gain stage into the current output device. No driver or system extension.
2. **Microphone / karaoke** — pick an input device, control its level (hardware input volume
   where supported + software gain fallback), and monitor the mic through a chosen output
   device so you hear your voice alongside music.

"Extension" here means a menu-bar utility, not a `.appex`. Non-goals (backlog): per-app
output routing, boost above 100%, EQ, per-app input level (needs a virtual input driver),
echo cancellation/noise suppression, signed distribution.

## Architecture Decisions

- **Process taps, not a virtual driver.** Nothing in the signal path for apps the user never
  touches. Trade-offs accepted: macOS 15+ target, ~50 ms first-sound blip for a tapped app,
  purple audio-recording indicator while a tap is active.
- **SwiftUI `MenuBarExtra` app** (`LSUIElement`, no Dock icon), deployment target macOS 15.0,
  App Sandbox off, ad-hoc local signing. Personal use only; TCC may re-prompt after rebuilds.
- **Build without full Xcode.** Only Command Line Tools are installed here, so the project is
  a SwiftPM executable (`Package.swift`, Swift 5 language mode) plus `scripts/build-app.sh`,
  which assembles `MiniMix.app` with `Info.plist` and ad-hoc signs it. A `project.yml` for
  XcodeGen is included for later use with full Xcode.
- **Identity key = bundle identifier.** Process objects are grouped by bundle ID so helpers
  appear as one app with one slider. Name/icon come from `NSRunningApplication`.
- **Per-app pipeline** (created lazily, only for *managed* apps):
  1. `CATapDescription(stereoMixdownOfProcesses:)`, `isPrivate = true`,
     `muteBehavior = .mutedWhenTapped`, fresh UUID.
  2. `AudioHardwareCreateProcessTap`.
  3. Private aggregate device named `MiniMix-<bundleID>-<uuid>` with the current default
     output as main sub-device and the tap in its tap list (drift compensation on,
     auto-start on). `AudioHardwareCreateAggregateDevice`.
  4. `AudioDeviceCreateIOProcIDWithBlock`: read the tap's input buffer(s), multiply Float32
     samples by the current gain, write to the output buffer(s); ramp gain over ~30 ms.
     Real-time safe: no allocation, no locks, no Swift runtime calls; target gain lives in
     an atomic/preallocated slot.
  5. Reverse order on teardown.
- **Managed apps only.** An app at 100% and unmuted is never tapped (no blip, no purple dot,
  no permission needed). Returning to 100% + unmuted tears the tap down.
- **Permission is never requested implicitly.** `NSAudioCaptureUsageDescription` in
  Info.plist. First slider interaction shows an explainer card; only its button creates the
  first muting tap. On creation failure/denial the slider reverts and points to System
  Settings → Privacy & Security → Screen & System Audio Recording.
- **Crash safety.** Ordered teardown on quit/app exit/reset. Orphaned `MiniMix-*` aggregate
  devices from `kill -9` are destroyed on next launch by scanning `kAudioHardwarePropertyDevices`.
  Signal-handler fast path is a stretch goal.
- **Mic monitoring is a separate `MicMonitorController` on `AVAudioEngine`**
  (`inputNode → gain mixer → outputNode`), which handles rate conversion (mic 48 kHz vs
  output 44.1 kHz) and device selection through the output unit. Coexists with process-tap
  aggregates on the same output device.
- **Mic permission**: `NSMicrophoneUsageDescription`; requested via
  `AVCaptureDevice.requestAccess(for: .audio)` only when monitoring is first enabled.
- **Karaoke safety**: monitoring defaults off; mic gain capped at 100% in MVP; persistent
  "use headphones" hint while monitoring; monitoring is disabled with a warning when the
  chosen output is Bluetooth (latency unusable); route changes auto-mute the monitor.
- **Latency**: request a small IO buffer (target under ~20 ms total monitoring latency) and
  surface the measured value.
- **Stereo only for MVP** for taps. FineTune is GPL-3.0: never copy its code; use only to
  confirm API names.

## Task List

### Phase 0: Environment and skeleton

- [ ] **Task 1: Toolchain fallback and MiniMix app shell** (S) — no full Xcode available, so
  use SwiftPM + bundle script; `MenuBarExtra` placeholder panel + Quit; Info.plist with
  `LSUIElement`, `NSAudioCaptureUsageDescription`, `NSMicrophoneUsageDescription`.
  - Acceptance: `swift build` succeeds; `scripts/build-app.sh` produces signed
    `MiniMix.app`; Info.plist keys present; Quit wired.
- **Task 1b: Save plan + todo** (XS).

### Checkpoint: Skeleton
- [ ] Builds clean, bundle exists, Info.plist correct.

### Phase 1: See who is playing (no audio modified)

- [ ] **Task 2: Process discovery service** (M) — `AudioProcessMonitor` + `AudioApp`;
  enumerate `kAudioHardwarePropertyProcessObjectList`, group by bundle ID, watch
  `IsRunningOutput` + process-list listeners with 1 s refresh fallback; unit-test grouping.
  - Acceptance: tests pass; play/pause → app appears/disappears in ~1 s; helpers merge.
- [ ] **Task 3: Menu bar panel with live app rows** (M) — icon, name, 0–100% slider, mute
  button, scroll, empty state, idle managed apps dimmed; state in memory only.
  - Acceptance: live rows; moving controls changes no audio and triggers no permission/purple
    dot; light/dark and VoiceOver labels.

### Checkpoint: Phase 1
- [ ] Builds, tests pass, live list updates, audio untouched, no permission prompt or purple dot.

### Phase 2: Control audio for one app

- [ ] **Task 4: Tap + aggregate pipeline for one app** (M) — `PerAppAudioController`: tap
  (private, `mutedWhenTapped`, stereo mixdown), aggregate on default output, IOProc constant
  gain; permission card on first slider use, revert + guidance on denial.
  - Acceptance: 50% quieter, 0% silent, 100% normal, other apps unaffected; untouched apps
    have no tap; prompt only after explicit action; denial leaves audio unchanged.
- [ ] **Task 5: Gain smoothing and mute** (S) — real-time-safe target gain, ~30 ms ramp
  scaled by actual sample rate, mute = 0, clamp 0…1.
  - Acceptance: ramp tests converge monotonically; no clicks; 0% is digital silence.
- [ ] **Task 6: Safe teardown and crash recovery** (M) — ordered teardown on quit/app
  exit/reset; launch-time orphan cleanup of `MiniMix-*` aggregates.
  - Acceptance: quit restores audio; reset removes tap + device; `kill -9` recovery verified;
    no orphan devices after relaunch.

### Checkpoint: Phase 2
- [ ] Volume + mute work end-to-end on a real app; quit and `kill -9` recovery verified.

### Phase 3: Robustness and polish

- [ ] **Task 7: Persistence and managed set** (S) — `VolumeStore` in `UserDefaults` keyed by
  bundle ID; restore on launch; taps only when managed app plays; Reset all.
- [ ] **Task 8: Output device changes and multi-process apps** (M) — follow default output
  changes (move/rebuild aggregate), recreate tap when a bundle's process set changes, use
  tap's actual format.
- [ ] **Task 9: Error and empty states polish** (S) — inline error row, permission-denied
  card with Settings button, starting state, keyboard/scroll slider support.
- [ ] **Task 10: QA runbook and README** (S) — `README.md`, `tasks/qa.md`.

### Phase 4: Microphone / karaoke

- [ ] **Task 11: Input device discovery and gain control** (S) — `MicDeviceMonitor`: input
  devices, default input, hardware input volume get/set (input scope master or per-channel),
  software gain fallback, input level meter; no mic permission yet.
  - Acceptance: accurate device list; hardware volume works where supported; meter responds;
    no permission prompt until monitoring is enabled.
- [ ] **Task 12: Mic monitor passthrough with gain and mute** (M) — `MicMonitorController`
  (`AVAudioEngine`, small buffer, output selection, software gain 0–100%, mute, start/stop);
  mic permission requested on first enable, revert + guidance on denial; Bluetooth output
  disables with warning.
  - Acceptance: under ~20 ms with wired/headphones; gain/mute click-free; stopping releases
    mic (orange indicator off); denial leaves monitoring off.
- [ ] **Task 13: Karaoke mix and safety polish** (S) — monitor into chosen output while
  managed apps play; headphones hint; auto-mute on output change; handle mic unplug/replug
  and sample-rate changes.
  - Acceptance: music at 50% + mic on headphones both audible; unplug silences monitor and
    recovers on replug; Bluetooth switch disables with message.

### Checkpoint: Complete
- [ ] All MVP acceptance criteria met; QA runbook passes (manual audio checks need the user);
      known limitations documented.

## Risks and Mitigations

| Risk | Impact | Mitigation |
|------|--------|------------|
| Full Xcode not installed | Blocks Xcode project build | SwiftPM + bundle script fallback (Task 1); project.yml kept for later |
| TCC permission resets on rebuild (ad-hoc signing) | Re-grant after each build | Stable bundle ID; note in README |
| Tapped app silent after crash / `kill -9` | High | Ordered quit teardown, launch orphan cleanup, test early |
| Swift concurrency / allocation in real-time IOProc | Clicks, crashes | Preallocate; no locks/allocation in callback; ramp tests |
| ~50 ms blip when a tapped app starts | Low | Accept; tap only managed apps |
| Bluetooth adds ~0.5 s latency while tapped | Medium | QA + README; avoid latency-sensitive apps |
| Tapping FaceTime/Zoom breaks echo cancellation | Medium | README warning; backlog ignore list |
| Purple recording indicator while tap active | Low | Expected; README explains |
| Acoustic feedback when monitoring mic on speakers | High | Monitoring off by default, gain cap, headphone hint, auto-mute on route change |
| Monitor latency | Medium | Small IO buffer, measured latency shown, disable on Bluetooth |
| Mics without hardware volume | Low | Software gain fallback |
| AVAudioEngine + tap aggregates on same output | Medium | Verify coexistence in Task 12 before Task 13 |
| GPL contamination from FineTune reference | Low | Never copy its source |

## Open Questions

- App name `MiniMix` / bundle ID `dev.nugra.minimix` — change now if desired.
- Is ~0.5 s Bluetooth latency acceptable for controlled apps?
- Launch-at-login in backlog unless requested.

## Phase 6: Repository, CI release and DMG packaging

- [x] **Task 16: Git init and initial commit** — `main`, identity `nugrazurus <nugrazurus@gmail.com>`, remote `git@github-personal:nugrazurus/minimix.git`, MIT license.
- [x] **Task 17: Version stamping and DMG script** — `scripts/build-app.sh` (`VERSION`, `BUILD_NUMBER`), `scripts/build-dmg.sh` (UDZO DMG + Applications symlink + `hdiutil verify`).
- [x] **Task 18: GitHub Actions release workflow** — `.github/workflows/release.yml` on `v*` tags: `macos-26` runner, tag regex validation, `swift test`, build `.app`, build DMG, upload artifact, `gh release create` with `GITHUB_TOKEN` and `contents: write`.
- [x] **Task 19: README/license** — Releases download section, ad-hoc signing Gatekeeper/quarantine notes, release steps, MIT license.
- [ ] **Task 20: Verify first tag run** — push `main` and `v0.1.0`, confirm release asset `MiniMix-0.1.0.dmg` published.

Risks: ad-hoc signed DMGs are quarantined on download (documented workaround); GitHub-hosted macOS runner minutes are free for public repos; `macos-26` runner must provide Swift >= 6.2 (Xcode 27 image); arm64-only builds.
