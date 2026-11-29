# Architecture

## 1. Layers

```
┌───────────────────────────── Sources/LumenApp  (macOS only, SwiftUI/AppKit) ─────────────────────────────┐
│  MenuBarExtra popover · Studio · Settings · AppModel (@MainActor) · SystemSignals · FocusMonitor · login  │
└───────────────┬───────────────────────────────────────────────────────────────────────┬──────────────────┘
                │ Facts (Conductor.update)                                              │ Snapshot (observer)
┌───────────────▼──────────────── Sources/LumenCore  (portable, tested on Linux) ───────▼──────────────────┐
│  Conductor (actor) ── evaluates ──► Engine (pure) ──► Decision(scene, fade, reason)                       │
│       │  per-lamp Track (multi-segment fade, OKLab/mired interpolation)                                   │
│       │  frame diffing · rate limiting · convergence loop (reconcile)                                     │
│       ▼                                                                                                   │
│  LampDriver protocol ◄──────────────────────────────────────────────────────────────────┐                 │
│  Model (Scene/Rule/Condition/Config) · Curve · Solar · Color · ConfigStore · FocusParser · Editing        │
│  Motion (moving looks) · FlashGuard (output safety) · LookMemory · StudioLook · SceneLibrary              │
└───────────────┬──────────────────────────────────────────────────────────────────────────────────────────┘
                │ implements
┌───────────────▼──────────────── Sources/LumenGovee (portable) ───────────────────────────────────────────┐
│  GoveeLANDriver (actor) · GoveeCodec · UDPSocket (POSIX) · GoveeSimulator (software lamps)                │
│  GoveeBLEDriver (actor) · GoveeBLECodec · BLELink protocol · SimulatedBLELamp                             │
└───────────────────────────────────────────────────────────────────────────────────────────────────────────┘
        LumenBluetooth (macOS only): CoreBluetooth BLELink + scanner      RoutingDriver sends each lamp to LAN or BLE
        lumenctl (CLI): scan · status · set · eval · curve · check · init · demo · ble scan/probe/set
```

**Rule of thumb:** anything that decides *what the lamps should do* lives in `LumenCore` and has unit tests.
The macOS layer only *collects signals* and *renders state*. That is why the app target is thin and why the
engine can be verified without a Mac.

## 2. Data flow for one event (camera turns on)

1. `SystemSignals.poll()` (1.5 s) sees `kCMIODevicePropertyDeviceIsRunningSomewhere` → state changes →
   `conductor.update { $0.cameraActive = true }`.
2. `Conductor.step(now:)` → `Engine.evaluate(facts)`:
   rules are activated/lingered/expired, overrides pruned, winner chosen → `Decision`.
3. `retarget`: for each configured lamp, `scene.resolve(for:current:daylight:)` → desired `LampState`.
   If the winner changed → a `Track` over the rule's `Fade`; if only the daylight drifted → 2 s linear nudge.
4. `emitFrames`: sample each `Track` at `now`; `diff` against what we believe the lamp shows; send only the
   changed fields through `LampDriver.apply` (power first when turning on, power last when turning off).
   Just before sending, `FlashGuard.permits` may hold a frame that would turn the light around too soon; the track
   stays, so the frame goes out a moment later. For a moving scene the lamp's track *follows* a `MotionRun`
   (a pure function of time), and complete frames are re-sent now and then in place of the state comparison.
5. `reconcileIfDue` (every 20 s, no fade running): `fetchState`, and if the lamp differs beyond tolerance,
   a zero-length track re-sends the target.
6. `publish()` → `Snapshot` → `AppModel` → SwiftUI (popover, menu-bar icon).

## 3. Determinism & testing

* `Engine` takes `Facts.now`; it never reads the clock. `Conductor` takes a `TimeSource`, and `step(now:)` is
  public, so tests (and `lumenctl demo`) drive simulated time in 0.25 s increments.
* `FakeDriver` (unit tests) and `GoveeSimulator` (UDP on loopback, with a configurable packet-drop rate) stand in
  for hardware. The simulator speaks the same JSON as real lamps and replies to the client's listen port.
* 194 tests: moving looks, remembered looks, the flash limit (with a random stress run), colour math, solar times (Berlin solstices ±8 min), curve properties (lamps dark all night, monotone
  evening), rule semantics (priority, linger, once-per-day, max-duration, midnight-wrapping windows, weekday
  windows, overrides, pause, restart), fade tracks, frame diffing, offline lamps, drift correction, Govee codec,
  discovery/control/status over real sockets, packet loss, Focus-DB parsing, editor helpers, config round-trip.

Run: `swift test` (Swift ≥ 5.9; developed against 6.1.3 on Linux). `swift run lumenctl demo` shows a full day.

## 4. Concurrency model
* `Conductor` and `GoveeLANDriver` are actors. `Conductor.step` is re-entrancy guarded (`stepping`/`rerun`) so
  signal bursts coalesce into one more evaluation instead of interleaving.
* Receive path: a dedicated `Thread` per UDP socket → `AsyncStream<Datagram>` → actor. No locks held across awaits.
* App layer: `AppModel` is `@MainActor`; `SystemSignals`/`FocusMonitor` are plain classes that hop into the
  Conductor with `Task { await … }`.
* `willSleep` (≤ 2 s) and `willTerminate` (≤ 5 s) are the two places that block the main thread, so lamps are told to
  switch off before the Mac sleeps or the app exits (see SIGNALS.md, "Lifecycle details").

## 5. Persistence
* `~/Library/Application Support/Lumen/config.json` — pretty-printed, sorted keys, human-editable. Time anchors
  are strings (`"05:00"`, `"sunset-60"`). Hot-reloaded (directory watcher; ignores our own writes for 1.5 s).
* `state.json` — day bookkeeping only (`dayKey`, `firstActiveAt`) so restarts don't replay "first activity".
* `looks.json` — the remembered look and the last hand-made look (`LookMemory`); written shortly after a change and
  on quit. Optional new `config.json` keys (`keepLook`, a scene's `motion`) leave older files loading unchanged.
* Secrets (Govee Cloud API key, when that driver exists) → Keychain, never the JSON.
* `Config.schemaVersion` exists for migrations; none needed yet.

## 6. Extension points
| To add… | Do this |
|---|---|
| another lamp brand/transport | implement `LampDriver` (`apply`, `fetchState`, `capabilities`); the Conductor adapts (no fades → jumps) |
| a new condition | add a `Condition` case + `Engine.evaluate` branch + `summary` + `ConditionDraft` field + test |
| a new signal | add a field to `Facts`, fill it in a provider, expose it as a `Condition` |
| segment/gradient looks (LuminBlend+) | extend `LampSetting` with an optional `gradient`, add `LampChange.segments`, implement in the driver (`ptReal`/Cloud) |
| side effects (run a Shortcut, notify) | `Rule.effects: [Effect]`, executed by the app on activate/deactivate (not built) |

## 7. Known design trade-offs
* **Reconcile tolerance** (±3 % brightness, ±150 K): lamps round and report differently, so tighter bounds
  would cause false "drift" loops; the price is that a lost *final* fade frame can leave a lamp a few % off.
* **Overrides clear on context change** (the set of active rules changes). A manual choice therefore never
  fights a call starting. With "Remember my look" on, the choice is also stored underneath the rules and comes
  back afterwards. `activate(forSeconds:clearOnContextChange:)` supports timers that don't clear.
* **The flash limit delays, it doesn't reshape.** Dragging a slider quickly back and forth makes the lamps lag by up
  to about a second. That is the price of one simple rule at one output point.
* **Polling for camera/mic** instead of CoreMediaIO/CoreAudio property listeners: two cheap reads / 1.5 s,
  no listener lifetime bugs. Listeners can be added later without touching the engine.
* **Single colour per lamp** (no LuminBlend+ segments) in v0.1.
