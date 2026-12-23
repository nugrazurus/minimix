# Todo: MiniMix (per-app volume + mic monitor)

Plan: `tasks/plan.md` · Project dir: `/Users/nugra/Development/per-app-volume`

## Phase 0: Environment and skeleton

- [x] **Task 1: Toolchain fallback and MiniMix app shell** (S) — SwiftPM `Package.swift`, `scripts/build-app.sh` (bundle + ad-hoc sign), `MenuBarExtra` placeholder + Quit, Info.plist keys (`LSUIElement`, `NSAudioCaptureUsageDescription`, `NSMicrophoneUsageDescription`).
  - Verify: `swift build` succeeds; `scripts/build-app.sh` produces signed `MiniMix.app`; Info.plist keys present.
  - Depends on: none.
- [x] **Task 1b: Save plan + todo** (XS) — `tasks/plan.md`, `tasks/todo.md` written. (done once files exist)

### Checkpoint: Skeleton
- [ ] Builds clean, bundle exists, Info.plist correct.

## Phase 1: See who is playing (no audio modified)

- [x] **Task 2: Process discovery service** (M) — `AudioProcessMonitor` + `AudioApp`; enumerate `kAudioHardwarePropertyProcessObjectList`, group by bundle ID, watch `IsRunningOutput` + process-list listeners with 1 s refresh fallback; unit-test grouping.
  - Verify: tests pass; play/pause → app appears/disappears in ~1 s; helpers merge.
  - Depends on: Task 1.

- [x] **Task 3: Menu bar panel with live app rows** (M) — icon, name, 0–100% slider, mute button, scroll, empty state, idle managed apps dimmed; in-memory state.
  - Verify: rows update live; moving controls changes no audio, no permission prompt / purple dot; light/dark and VoiceOver OK.
  - Depends on: Task 2.

### Checkpoint: Phase 1
- [ ] Builds, tests pass, live list updates, audio untouched, no permission prompt or purple dot.

## Phase 2: Control audio for one app

- [x] **Task 4: Tap + aggregate pipeline for one app** (M) — `PerAppAudioController`: tap (private, `mutedWhenTapped`, stereo mixdown), aggregate on default output, IOProc constant gain; permission card on first slider use, revert + guidance on denial.
  - Verify: 50% quieter, 0% silent, 100% normal, others unaffected; untouched apps have no tap; prompt only after explicit action; denial leaves audio unchanged.
  - Depends on: Task 3.

- [x] **Task 5: Gain smoothing and mute** (S) — real-time-safe target gain, ~30 ms ramp scaled by actual sample rate, mute = 0, clamp 0…1.
  - Verify: ramp unit tests converge monotonically; no clicks; 0% is digital silence.
  - Depends on: Task 4.

- [x] **Task 6: Safe teardown and crash recovery** (M) — ordered teardown on quit/app-exit/reset; launch-time orphan cleanup of `MiniMix-*` aggregates.
  - Verify: quit restores audio; reset removes tap + device; `kill -9` → audio returns and next launch removes orphan aggregates.
  - Depends on: Task 4.

### Checkpoint: Phase 2
- [ ] Volume + mute work end-to-end on a real app; quit and `kill -9` recovery verified.

## Phase 3: Robustness and polish

- [x] **Task 7: Persistence and managed set** (S) — `VolumeStore` in `UserDefaults` keyed by bundle ID; restore on launch; taps only when managed app plays; Reset all.
  - Verify: store round-trip tests; settings survive relaunch and apply when app plays; reset tears down taps.
  - Depends on: Task 6.

- [x] **Task 8: Output device changes and multi-process apps** (M) — follow default output changes, recreate tap when a bundle's process set changes, use tap's actual format.
  - Verify: speakers→Bluetooth keeps 50% within ~1 s; Chrome helpers one slider; no leaked aggregates.
  - Depends on: Task 7.

- [x] **Task 9: Error and empty states polish** (S) — inline error row, permission-denied card with Settings button, starting state, keyboard/scroll slider support.
  - Verify: failure paths leave audio untouched/restored + actionable messages.
  - Depends on: Task 8.

- [x] **Task 10: QA runbook and README** (S) — `README.md`, `tasks/qa.md`.
  - Verify: clean rebuild + runbook passes or records limitation.
  - Depends on: Task 9.

## Phase 4: Microphone / karaoke

- [x] **Task 11: Input device discovery and gain control** (S) — `MicDeviceMonitor`: input devices, default input, hardware input volume get/set, software gain fallback, level meter; no mic permission yet.
  - Verify: accurate list; hardware volume works where supported; meter responds; no permission prompt yet.
  - Depends on: Task 1.

- [x] **Task 12: Mic monitor passthrough with gain and mute** (M) — `MicMonitorController` (`AVAudioEngine`, small buffer, output selection, software gain 0–100%, mute, start/stop); permission on first enable; Bluetooth disables with warning.
  - Verify: under ~20 ms wired/headphones; click-free gain/mute; stopping releases mic; denial leaves monitoring off.
  - Depends on: Task 11.

- [x] **Task 13: Karaoke mix and safety polish** (S) — monitor into chosen output while managed apps play; headphones hint; auto-mute on output change; mic unplug/replug.
  - Verify: music at 50% + mic both audible on headphones; unplug/replug handled; Bluetooth switch disables with message.
  - Depends on: Task 12.

### Checkpoint: Complete
- [ ] All MVP criteria met; manual audio checks completed by user; limitations documented.

## Backlog
- [ ] Boost above 100% with limiter
- [ ] Per-app output routing
- [ ] Per-app input level (needs virtual input driver)
- [ ] Echo cancellation / noise suppression
- [ ] EQ
- [ ] Launch at login via `SMAppService`
- [ ] Ignore list for call apps (FaceTime/Zoom)
- [ ] Signed + notarized distribution

## Phase 5: Visibility filter + Liquid Glass revamp (done)

- [x] **Task 14: Visible-app resolver** (S) — `AppVisibility` keeps only `isPlaying` rows resolved to Dock-visible (`.regular`) apps, merges helpers into longest-prefix parent bundle ID, drops daemons/accessory agents; `AppState.displayApps` + 1 s metadata refresh; unit tests `AppVisibilityTests` (9 tests).
- [x] **Task 15: Liquid Glass revamp** (M) — target bumped to macOS 26 (`Package.swift` tools 6.2 / `.macOS(.v26)`, `project.yml`, `Info.plist`); `glassCard()` replaces hardcoded cards; `GlassEffectContainer` + `glassEffectID` + `.glassEffectTransition(.materialize)` rows; `.glass` / `.glassProminent` buttons; glass level meter; 380 pt panel.
  - Verify: `swift build` clean; `swift test` 57 tests pass; visual glass rendering still needs user check in menu bar.

## Phase 6: Git repo, CI release, DMG (done)

- [x] **Task 16: Git init + initial commit** — `main` branch, local identity `nugrazurus <nugrazurus@gmail.com>`, remote `git@github-personal:nugrazurus/minimix.git`, MIT `LICENSE`.
- [x] **Task 17: Version stamping + DMG script** — `scripts/build-app.sh` accepts `VERSION` / `BUILD_NUMBER`; `scripts/build-dmg.sh` creates `build/MiniMix-<version>.dmg` with an Applications symlink and runs `hdiutil verify`.
- [x] **Task 18: Tag-triggered GitHub Actions release** — `.github/workflows/release.yml`: `v*` tags on `macos-26`, tag validation, `swift test`, build app, build DMG, upload artifact, `gh release create` with `GITHUB_TOKEN`.
- [x] **Task 19: README + license** — download/Gatekeeper/quarantine notes, release instructions, MIT license.
- [ ] **Task 20: Verify first Actions run** — push `main` + tag `v0.1.0`; confirm workflow is green and Release v0.1.0 has `MiniMix-0.1.0.dmg` (needs GitHub Actions page; `gh` not installed locally).
