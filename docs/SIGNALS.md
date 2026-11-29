# Signals: what the Mac tells Lumen, and how

| Signal | macOS source | Permission | Mode | Confidence |
|---|---|---|---|---|
| Camera in use | CoreMediaIO `kCMIODevicePropertyDeviceIsRunningSomewhere` on all video devices | none (never opens a device) | poll 1.5 s | 🟡 standard technique (used by e.g. OverSight); written, not run on a Mac |
| Microphone in use | CoreAudio `kAudioDevicePropertyDeviceIsRunningSomewhere` on the default input | none | poll 1.5 s | 🟡 |
| Screen locked/unlocked | `DistributedNotificationCenter` `com.apple.screenIsLocked/Unlocked` | none | event | 🟡 undocumented but long-stable |
| Display sleep/wake, system sleep/wake | `NSWorkspace` notifications | none | event | 🟡 |
| Idle time | `CGEventSource.secondsSinceLastEventType(.combinedSessionState, …)` | none | poll 1.5 s | 🟡 |
| Frontmost app | `NSWorkspace.didActivateApplicationNotification` | none | event | 🟡 |
| Focus mode **name** | `~/Library/DoNotDisturb/DB/Assertions.json` + `ModeConfigurations.json` | **Full Disk Access** | poll 2 s (mtime) | parser ✅ (fixtures), file layout on macOS 26 **unverified** |
| Focus on/off (no name) | `INFocusStatusCenter` (Intents) | Focus Status prompt + **Communication Notifications entitlement** | poll | ❌ not usable in ad-hoc builds |
| Time / sun | `Calendar`, built-in NOAA-style solar calc | none (location typed in) | tick | ✅ |
| LAN access to lamps | UDP 4001/4002/4003 + multicast | **Local Network** prompt | – | see GOVEE.md |

## Camera & microphone
Both APIs answer "is *any* process using this device right now?" — exactly what a "on a call" rule needs —
without us ever opening the device, so no Camera/Microphone permission prompt and no green privacy dot.
Caveats: virtual cameras (OBS, Continuity Camera) count as cameras; apps that grab the mic permanently
(some dictation/voice tools) keep `microphone` true. Rules can combine signals (`camera ∧ frontmostApp(zoom)`).

## Focus — the honest state of play
macOS has **no public API that returns the active Focus's name**. Options, in the order Lumen tries them:

1. **Focus database (implemented).** `Assertions.json` has the active mode's identifier
   (`assertionDetailsModeIdentifier`, e.g. `com.apple.focus.work`); `ModeConfigurations.json` maps identifiers
   to user-visible names (also custom Focuses). `FocusParser` finds those keys *recursively*, so cosmetic layout
   changes between releases don't break it. Requires Full Disk Access; without it macOS returns a permission error
   and the app says so in Settings → General → Focus modes (with a button to the right System Settings pane).
   Risk: it is undocumented and could change on macOS 26 — the Diagnostics panel prints the raw identifier so the
   mapping can be fixed quickly, and rules can match either the display name or the identifier.
2. **`INFocusStatusCenter` (implemented fallback, currently unusable).** Official; returns only `isFocused`. It would let
   a rule like "any Focus is on → dim" work with no Full Disk Access, but macOS 27.2 refused it in our ad-hoc build:
   `DNDErrorDomain 1004 "App is missing Communication Notifications entitlement"`. The app checks its own signature for that
   entitlement and doesn't query without it. So today **Focus rules need Full Disk Access**. Using the fallback needs a signed build with that entitlement.
3. **Focus Filter App Intent (specified, not built).** The *officially supported* way to react to a specific Focus:
   the app ships a `SetFocusFilterIntent` ("Set Lumen scene"); the user opens System Settings → Focus → *Work* →
   Focus Filters → Add → Lumen and picks a scene; macOS then calls the intent when that Focus turns on/off.
   Pros: sandbox-safe, no Full Disk Access, per-Focus configuration lives where users expect it.
   Cons: App Intents metadata is extracted by Xcode at build time, so it needs a real Xcode project/target
   (not the SwiftPM-only `build-app.sh`) and I can't test it from here. Planned for v0.2 via an XcodeGen `project.yml`.

## Lifecycle details
* **Sleep:** on `willSleep` the app sets `systemAsleep` and waits up to 2 s for the lamps to receive "off"
  (default rule "Mac asleep → Off", instant). If macOS doesn't wait for apps there, lamps may stay on until the
  next wake — then the rule fires once the Mac is awake and the app is running again (verify on real hardware).
* **Quit, shut down, restart, log out:** the lamps are switched off before Lumen exits, even while automation is paused.
  macOS sends running apps a quit request on shut down, so this and the Quit button both end in
  `willTerminateNotification`. There the app blocks (≤ 5 s) while `Conductor.shutDown()` stops all other commands,
  sends "off", reads each lamp back and resends if it is still on. `SIGTERM`/`SIGINT` (`pkill Lumen`, Ctrl-C) are turned
  into a normal quit. **Not covered:** force quit, `kill -9`, a crash, or losing power. Verified 2026-11-29 on two
  `H16B0` over Wi-Fi with a quit Apple event and `SIGTERM` (both off, exit within about 1 s; the `kill -9` control left
  them on). A real shut down and the Quit button were not tried; Bluetooth lamps weren't either.
* **Wake:** Wi-Fi often reconnects a few seconds after `didWake`. Commands that fail are retried with a 3 s back-off and
  the convergence loop fixes anything that slipped through.
* **Login/boot:** with *Launch at login* on, the app is a Login Item (`SMAppService`), so it starts once you log in
  (not at the login window). Each start of Lumen opens the **start-up look** (SPEC.md §3.1.1). If the network isn't up
  yet, failed commands are retried. The wake-up boost is separate: first presence of the day after `dayStartHour`,
  persisted in `state.json`. Verified 2026-11-29 on two `H16B0` over Wi-Fi by launching the app, with the curve
  temporarily set to 0 % and the lamps off: start-up off → stayed off; no `startup` key → on at 30 %; scene `relax` →
  40 % 2700 K; 15 s window → off again when checked at 35 s. A real reboot with the login item was not tried. Sleep
  ending the start-up look is covered by unit tests only, not tried with a real sleep.

## Permissions the user will see (first run)
1. **Local Network** (macOS 15+; text from `NSLocalNetworkUsageDescription`) — required for lamp discovery.
2. **Full Disk Access** — optional, only for Focus *names* (granted manually in System Settings).
3. **Focus Status** — optional, only for the boolean fallback.
No Camera, Microphone, Accessibility or Screen Recording permission is needed.

## Candidates for later
Calendar (EventKit: "meeting starts in 2 min → pre-glow"), Wi-Fi network (office vs home), power source,
audio output device, Now Playing, external display connected, Bluetooth headset connected.
