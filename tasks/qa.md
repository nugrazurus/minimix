# QA Runbook — MiniMix

Automated checks (verified): `swift test` → 48 tests pass; `./scripts/build-app.sh release`
→ `build/MiniMix.app` valid, Info.plist lint OK.

Manual checks below require launching `build/MiniMix.app` and listening. They have **not** been
verified yet (no audible/GUI testing was possible from the build agent).

## A. Launch / skeleton
- [ ] Menu-bar slider icon appears; no Dock icon.
- [ ] Click icon → 360 pt panel with "App volume", empty state, Microphone / Karaoke section, Quit.
- [ ] Quit closes the app (`pgrep -fl MiniMix` empty).
- [ ] On first launch, no permission dialogs are shown yet and no purple recording dot appears.

## B. Discovery (no taps yet)
- [ ] Play a song/video in Music/browser → row appears within ~1 s with icon and name.
- [ ] Pause/close → row disappears (or shows Idle if managed).
- [ ] Chrome, Spotify, Safari helpers appear as a single row per app.
- [ ] Before Continue, sliders are disabled and there is still no permission prompt / purple dot.

## C. Permission + per-app volume
- [ ] Click **Continue** → Screen & System Audio Recording prompt appears for MiniMix.
- [ ] Deny case: card switches to "Open System Settings"; **Open System Settings** opens the right pane.
- [ ] Allow case: rows become enabled. (If the prompt was previously answered, toggling the
      permission in System Settings may need an app relaunch.)
- [ ] Play audio in one app, drag its slider to ~50% → volume audibly drops; 0% is silent;
      100% returns to normal. Other apps are unaffected.
- [ ] Mute button silences / restores the app; icon reflects state.
- [ ] Purple dot appears while a managed app is playing and disappears when it is reset/closed.
- [ ] Untouched apps have no tap (no purple dot if no app is managed).

## D. Lifecycle / recovery
- [ ] Quit MiniMix while an app is at 50% → audio returns to normal immediately.
- [ ] **Reset all** → all apps return to 100% and all taps/devices are removed.
- [ ] `kill -9 $(pgrep -x MiniMix)` while an app is at 50% → audio in the app returns to normal
      (or after relaunching MiniMix). Check no `MiniMix-*` aggregate devices remain:
      `system_profiler SPAudioDataType | grep -i minimix` (may be empty either way for private devices).
- [ ] Relaunch after kill -9 and adjust volume again → works.

## E. Persistence / device changes
- [ ] Set Music to 30% and mute the browser, quit, relaunch, play → values restored and applied
      when each app starts playing; idle managed rows visible.
- [ ] While an app plays at 50%, switch output speakers → wired headphones (or Bluetooth):
      app keeps playing at 50% on the new output within ~1 s; slider still works.
- [ ] Start a second audio process for the same app bundle → still controlled by one slider.

## F. Microphone / karaoke
- [ ] Input picker lists built-in mic + connected inputs; no mic prompt at this point.
- [ ] Hardware input level slider appears only for devices that support it; software mic gain
      and mute button always work.
- [ ] Turn on **Monitor mic to output** → microphone permission prompt appears.
- [ ] Allow + wired headphones → speaking is audible with < ~20 ms perceived delay; gain
      slider changes level; mute button silences it; level meter responds.
- [ ] Turn off monitoring → meter empties, orange mic indicator clears (when app volume taps off).
- [ ] Deny mic permission (reset via System Settings → Privacy & Security → Microphone) →
      monitoring stays off, inline message + "Open Microphone Settings" shown.
- [ ] Select Bluetooth/AirPlay output as monitor output → warning is shown; toggle still works
      (with noticeable delay).
- [ ] While monitoring on default output, switch the system output device → monitoring stops
      with a message (auto-mute), no blast of audio.
- [ ] Unplug mic while monitoring → stops/recovers without crash; replug → selectable and works.
- [ ] Music at 50% + mic monitoring on headphones: both are audible together.

## G. Known-limitation spot checks (document, don't fix in MVP)
- [ ] First-sound blip ~50 ms when a managed app starts.
- [ ] Call app (FaceTime/Zoom) still behaves or is left unmanaged.
- [ ] TCC re-prompt after rebuilding the bundle (ad-hoc signing).

## H. Visibility filter + Liquid Glass (new)

- [ ] Only apps currently outputting sound have rows; pausing removes the row; no idle placeholders.
- [ ] Daemons are hidden: no `com.apple.controlcenter`, `PowerChime`, `universalaccessd`, `com.logi.*`, `coreaudiod`, or raw `com.xxxx` rows.
- [ ] Regular Apple apps still appear when playing (e.g. Apple Music/Safari) with icon and name.
- [ ] Helper outputs fold into a single parent row (e.g. Microsoft Teams helpers → Microsoft Teams; Edge helpers → Microsoft Edge); slider affects that app's audio.
- [ ] Saved settings for an app that stops playing remain (e.g. via Reset all) and re-apply when it plays again.
- [ ] Panel renders as Liquid Glass cards/buttons in light and dark mode; rows materialize/slide when apps start/stop; sliders/pickers/mute/Quit/Reset all remain usable.
- [ ] Build binary requires macOS 26+ (`otool -l build/MiniMix.app/Contents/MacOS/MiniMix | grep -A3 LC_BUILD_VERSION` → minos 26.0) and runs on macOS 27.3.1.
