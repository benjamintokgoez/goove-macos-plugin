# Lumen — Product Spec (v0.1 draft)

> Working name: **Lumen**. A macOS menu-bar app that drives two Govee Floor Lamp 3 (LuminBlend+)
> lamps from what your Mac is doing: time of day, camera/mic, Focus mode, lock/idle state.

Status legend used in all docs: ✅ implemented + tested on Linux · 🟡 written but never compiled/run (needs a Mac;
not possible in the authoring sandbox) · 📝 specified only. See README for the current verification table.

---

## 1. Goals

1. **The lamps follow your day without you touching them.** Cool blue-white to wake up, bright neutral
   light on calls, warm and dim in the evening.
2. **Everything is configurable, nothing is a black box.** Every automatic decision can be explained
   in one line ("Call lighting — camera in use since 14:02").
3. **Manual control always works and never gets fought.** A click on a scene beats automation until
   the context changes.
4. **Robust on flaky Wi-Fi/UDP hardware.** Lamps drop packets, change IPs, get power-cycled. The app
   converges back to the desired state instead of drifting.
5. **Testable without hardware.** The whole decision pipeline runs against a simulated lamp.

Non-goals (v1): multi-room/multi-user, Govee music/video sync, HomeKit/Matter, iOS.

---

## 2. Scenarios the app must nail

| # | Situation | Expected behaviour |
|---|-----------|--------------------|
| S1 | 06:50, you power on the Mac and unlock it | Both lamps fade up over ~90 s to **6800 K, 100 %** (strong blue-white). After 45 min it hands over to the daylight curve. Happens **once per day**. |
| S2 | Camera turns on (Zoom/Meet/FaceTime…) | Within ~1 s lamps go to the **Call scene** (default 5000 K neutral-white, 90 %), turning on if they were off. When the camera has been off for 8 s they fade back to whatever was active before. |
| S3 | 21:00 → 23:30 | Lamps drift to 2700 K → 2000 K and 60 % → 15 % following the **daylight curve** (no rules involved), off at the end of the curve. |
| S4 | You enable Focus “Sleep” | Lamps go to the **Night** scene. “Work” Focus → 5000 K / 70 %. Focus → scene mapping is a table in Settings. |
| S5 | You lock the screen / walk away 10 min | Lamps dim to 10 % (or off — configurable). Coming back restores the right state with a short fade. |
| S6 | Mac goes to sleep | Lamps switch off *before* sleep. |
| S7 | You click “Relax” in the menu | Manual override. Stays until the **context changes** (e.g. a call starts) or its timeout, whichever first. |
| S8 | “Pomodoro 25 min” | Timer override: Focus scene for 25 min, then a gentle double-pulse and return to automation. |
| S9 | You set Left lamp cooler than Right | Per-lamp settings in every scene. “Link” toggle makes sliders move both. |
| S10 | A lamp is unplugged / Wi-Fi drops | UI shows it offline, the other lamp keeps working, state is re-applied when it returns. |

---

## 3. Concepts (the mental model)

```
        Signals                Rules / Overrides            Scene              Lamps
   ┌────────────────┐        ┌──────────────────┐       ┌───────────┐     ┌──────────┐
   │ time, sun      │        │ highest priority │       │ Left  = … │     │ Lamp A   │
   │ camera, mic    │  Facts │ active rule wins │ Scene │ Right = … │ Fade│ Lamp B   │
   │ Focus mode     ├───────►│ else Daylight    ├──────►│ (per lamp)├────►│ (UDP)    │
   │ lock/idle/sleep│        │ curve (base)     │       └───────────┘     └──────────┘
   │ frontmost app  │        └──────────────────┘
   └────────────────┘
```

* **Lamp** – a physical device with a stable id (Govee device id), a friendly name (“Left”, “Right”),
  an IP (discovered) and a transport (LAN, later Cloud).
* **Scene** – a named look. A list of entries *target → setting*; target is `all` or one lamp. A
  setting has **power** (on/off/keep), **brightness** (fixed / keep / follow daylight × scale) and
  **color** (fixed Kelvin / fixed RGB / keep / follow daylight ± shift).
* **Daylight curve** (the *base layer*) – keyframes `time → Kelvin + brightness`, times can be
  clock times or `sunrise ± n min` / `sunset ± n min`. Smoothly interpolated. This is what runs when
  nothing else applies.
* **Rule** – *when* `Condition` *then* `Scene`, with a priority, fade-in time, optional
  **once per day**, **max duration**, **linger** (keep active N seconds after condition ends — debounce).
* **Override** – a manual choice or countdown timer. Outranks rules (default). Cleared when the set of
  active rules changes (“context change”), on timeout, or by the user.
* **Remembered look** – the last look you chose (optional: today / always). It sits under the rules, so an
  automation takes over and the look comes back afterwards.
* **Pause** – automation suspended for N min / until tomorrow; lamps left as they are unless you change them.

### 3.1 Resolution order

1. Pause active → automations hold (no commands). A manual choice made *during* the pause still applies.
2. Highest-priority among *overrides and active rules* (override default priority 1000 > any rule).
3. Else the **remembered look**, if "Remember my look" is on and it hasn't expired (STUDIO.md).
4. Else, just after Lumen starts, the **start-up look** (§3.1.1).
5. Else the **base layer** (daylight curve applied to all lamps).

A scene may carry a **motion** (STUDIO.md, "Moving looks"); every frame sent to a lamp passes the flash limit.

#### 3.1.1 Start-up look

"Turn the lamps on when I start my Mac" (with *Launch at login*). It temporarily stands in for the base layer, so any
active rule or override still wins, and it shows again when that rule ends within the window.

| `startup` key | Default | Meaning |
|---|---|---|
| `turnOn` | `true` | `false` → rules and the daylight curve apply from the start |
| `sceneID` | none | scene to show; none (or a deleted one) → the base layer, i.e. daylight |
| `minutes` | `60` | how long it lasts at most, counted from Lumen's start; `0` → no time limit |
| `minimumBrightness` | `30` | meanwhile, daylight-following brightness never goes below this (the curve is 0 % at night) |

The first manual choice (scene, slider, timer, pause, *Back to automatic*) ends it for good, so it can't switch lamps back
on after you turned them off. The Mac going to sleep ends it too: it applies on every start of Lumen, never on wake from
sleep (display sleep and screen lock don't end it). A file without the `startup` key gets the defaults.

### 3.2 Rule semantics (precise)

* A rule is **active** while its condition is true, subject to:
  * `oncePerDay` — activates at most once per “day” (day boundary = `dayStartHour`, default 04:00).
  * `maxDurationSeconds` — deactivates after N s of continuous activity and stays *spent* until the
    condition has been false once.
  * `lingerSeconds` — after the condition turns false the rule stays active for N s (anti-flapping).
* Ties on priority → list order.
* **First activity of day** is tracked by the engine (first moment the user is present after the day
  boundary), persisted so an app restart at noon does not replay the wake-up boost.
  Condition: `sinceFirstActivityToday(lessThanMinutes: 45)`.
* *User present* = screen unlocked ∧ display awake ∧ system awake ∧ idle < `presenceIdleThreshold`.

### 3.3 Conditions

`always` · `all(of)` · `any(of)` · `not(of)` · `timeWindow(from,to,weekdays)` (wraps midnight) ·
`camera(active)` · `microphone(active)` · `focus(match: any | none | named[…])` · `userPresent` ·
`screenLocked` · `idle(atLeastSeconds)` · `frontmostApp(bundleIDs)` · `sinceFirstActivityToday(lessThanMinutes)` ·
`systemAsleep`.

### 3.4 Transitions

Each rule/override has a fade `seconds` + easing. Lamps have no native fade over the LAN API, so the
app **interpolates client-side** (default 4 frames/s): colour in OKLab (so red→blue doesn't go
muddy), Kelvin in mireds (perceptually even), brightness eased. Turning *on* from off sets
brightness 1 % first, so a wake-up ramp starts dark; fading *off* ends at 1 % then powers off (so the
next power-on doesn't flash at the old brightness).

---

## 4. Default starter configuration

| Scene | Look |
|-------|------|
| **Wake-up Boost** | both lamps 6800 K, 100 %, fade-in 90 s |
| **On a Call** | both 5000 K, 90 % (edit per lamp: key lamp brighter, fill lamp softer) |
| **Focus – Work** | 5000 K, 70 % |
| **Relax** | 2700 K, 40 % |
| **Night** | 2000 K, 8 % |
| **Away** | 2700 K, 10 % |
| **Off** | off |

| Rule (priority) | When | Scene | Notes |
|---|---|---|---|
| Call (90) | camera active | On a Call | fade 1.5 s, linger 8 s |
| Mac asleep (85) | systemAsleep | Off | instant, sent before the Mac sleeps |
| Sleep Focus (70) | focus named “Sleep” | Night | disabled until a Focus is mapped |
| Away (68) | screen locked ∨ idle ≥ 10 min | Away | beats Work Focus and Wake-up: an empty room shouldn't blaze |
| Work Focus (65) | focus named “Work” | Focus – Work | disabled until mapped |
| Wake-up Boost (60) | 05:00–11:00 ∧ first-activity < 45 min | Wake-up Boost | once/day, fade 90 s; keeps running underneath Away, so it resumes if you return within the 45 min |

Base layer: daylight curve — 06:00 off → 06:30 6500 K/70 % → 09:00 5600 K/100 % → 13:00 5000 K/100 % →
sunset−60 min 4000 K/85 % → 20:00 3000 K/60 % → 21:30 2400 K/35 % → 23:00 2000 K/15 % → 23:45 off.
(The 06:00 "off" key matters: without it the curve would ramp up from 23:45 and the lamps would glow all night.)

---

## 5. UX

### 5.1 Menu-bar icon
A lamp glyph filled with the *current mix* of both lamps (so you can see state without opening
anything). Variants: dimmed ring = automation paused; ⚠︎ badge = a lamp offline; pulsing dot = fading.

### 5.2 Popover (click)

```
┌──────────────────────────────────────────┐
│  ● On a Call                       Auto ⏽│  ← winning source + why, global Auto/pause toggle
│    camera in use since 14:02             │
├──────────────────────────────────────────┤
│  ┌─────────────┐    ┌─────────────┐      │
│  │   ◉ glow    │ ⛓  │   ◉ glow    │      │  ← one card per lamp, live colour, ⛓ = link sliders
│  │  Left       │    │  Right      │      │
│  │ 5000 K      │    │ 4600 K      │      │
│  │ ▬▬▬▬▬▬●▬ 90%│    │ ▬▬▬●▬▬▬▬ 55%│      │
│  │ [Kelvin|RGB]│    │ [Kelvin|RGB]│      │
│  └─────────────┘    └─────────────┘      │
├──────────────────────────────────────────┤
│  Scenes  (Wake) (Call) (Work) (Relax) (Night) (Off) │
│  Timers  25 min Focus · Off in 30 min · Pause 1 h   │
├──────────────────────────────────────────┤
│  📷 off  🎙 off  🎯 Work  🔓 unlocked  ☀ sunset 16:12│  ← live signals (debug at a glance)
├──────────────────────────────────────────┤
│  Settings…                          Quit │
└──────────────────────────────────────────┘
```

### 5.3 Settings window (tabs)
1. **Lamps** – discovery list (name, SKU, IP, firmware, online), rename, *Identify* (blink), manual IP.
   **Per-lamp transport: Wi-Fi (LAN) or Bluetooth** (scan, add, pick command dialect); a lamp can be on either.
   Optional Govee Cloud API key (fallback transport, not built).
2. **Scenes** – list + editor. Segmented `Both | Left | Right`; per target: power, brightness, colour
   (Kelvin slider with real colour gradient, or colour wheel). *Try on lamps* live preview.
3. **Automations** – drag-to-reorder list (order = priority). Row: toggle · name · plain-English
   summary (“When camera is on → On a Call”). Editor: **When** (chips: time window, camera, mic,
   Focus, presence, idle, app, weekdays; AND/OR groups) · **Then** (scene, fade) · **Options**
   (once per day, max duration, linger). Template gallery for the scenarios in §2.
4. **Daylight** – 24 h graph: top = Kelvin gradient bar, line = brightness; draggable keyframes,
   sunrise/sunset markers, presets (Early bird · Standard · Night owl), location (manual or CoreLocation).
5. **Focus** – detected Focus modes with scene picker per mode (writes ordinary rules).
6. **General** – launch at login, icon style, fade smoothness, day-start hour, presence threshold,
   import/export JSON, **Diagnostics** (live signal values, last 200 decisions with reasons, per-lamp
   packet log, “why isn’t it doing X?” explainer).

### 5.4 Other entry points
* URL scheme 🟡/📝: `lumen://scene/Call`, `lumen://pause?minutes=60`, `lumen://timer?scene=Work&minutes=25`
  (usable from Shortcuts, Raycast, Stream Deck).
* CLI `lumenctl` ✅: `scan`, `status`, `set`, `eval` (dry-run the rule engine for a hypothetical situation),
  `curve`, `demo` (full pipeline against simulated lamps).
* Config is a plain JSON file ✅ (`~/Library/Application Support/Lumen/config.json`), hot-reloaded 🟡.
  Times read naturally: `"from": "05:00"`, `"to": "sunset-60"`.

---

## 6. Requirements

**Functional** – see §2–§5.

**Non-functional**
* Idle CPU < 1 %: while nothing fades the app ticks once a second; camera/mic are polled every 1.5 s (two cheap
  property reads), lock/sleep/app-switch are event-driven, Focus is polled every 2 s by file mtime.
* No camera/microphone TCC permission: the app only asks the OS whether a device is *in use*, it
  never opens one.
* Local only. No account needed. Cloud API key (optional) stored in Keychain.
* macOS 13+ (MenuBarExtra, SMAppService). Apple Silicon + Intel.
* Lamp command latency from signal to first packet < 300 ms.

**Privacy** – nothing leaves the LAN in LAN mode. No analytics.

---

## 7. Open questions (need the real hardware / a Mac)

1. Does the **Floor Lamp 3** support Govee's LAN API? (Must be enabled per device in Govee Home →
   device → settings → *LAN Control*; not all models/firmware have it.) → run `lumenctl scan`.
   Fallback: Cloud API driver (rate limited, no smooth fades) → see `GOVEE.md`.
2. Can we address **LuminBlend+ segments** (gradient between top/bottom, per-segment colours)? Only via
   passthrough/Cloud; deferred to v0.3.
3. Does reading `~/Library/DoNotDisturb/DB/*.json` still work on macOS 26 and which Focus identifiers
   does it expose? → `SIGNALS.md`; Diagnostics tab shows the raw state so we can adapt quickly.
4. Where should the “day” start for people who work nights? (`dayStartHour` configurable.)
