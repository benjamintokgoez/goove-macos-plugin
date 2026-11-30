# Lumen

Menu-bar macOS app that drives two **Govee Floor Lamp 3 (LuminBlend+)** lamps from what your Mac is doing:
cool blue-white to wake you up, bright neutral light when your camera turns on, warm and dim in the evening,
different looks per Focus mode — all configurable, all explainable ("why is it like this?").

* **Studio** (play with colours, whites and moving looks), remembered looks, flash safety: [`docs/STUDIO.md`](docs/STUDIO.md)
* Product spec & UX: [`docs/SPEC.md`](docs/SPEC.md)
* Architecture & testing: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)
* Govee protocols, reliability, LuminBlend+: [`docs/GOVEE.md`](docs/GOVEE.md)
* Signals (camera, Focus, lock …) and permissions: [`docs/SIGNALS.md`](docs/SIGNALS.md)

## Status — what is verified and what is not

| Part | State |
|---|---|
| Engine: rules, priorities, daylight curve, sun times, scenes, overrides, pause, fades | ✅ 197 tests pass on macOS 27.2 (Swift 6.4.2), including the Studio engine; Linux (Swift 6.1.3) last ran an earlier 102 and has not been rerun since |
| Govee LAN driver (discovery, control, status, rate gate, retry, drift correction) | ✅ tested over **real UDP sockets against a simulated lamp**, incl. 40 % packet loss |
| Studio window, "Remember my look", moving looks, flash limit | 🟡 engine unit-tested; window checked with a scripted run against pretend lamps. On two real lamps (Wi-Fi) the owner reported that a still look, *Aurora*, the camera takeover and the restore after a restart worked; other moving styles are untried there ([`docs/STUDIO.md`](docs/STUDIO.md)) |
| `lumenctl` (scan/status/set/eval/curve/check/init/demo) | ✅ builds; `eval`, `curve`, `check`, `init`, `demo` run here; `scan/status/set` need your lamps |
| **Real lamps (two `H16B0`)** | 🟡 over Wi-Fi both are **discovered and report their state** (LAN Control on, same network as the Mac, not guest Wi-Fi). **Power on/off, brightness, RGB colour and white temperature work**, judged by the state they report back. Lookups are occasionally unreliable (see [`docs/GOVEE.md`](docs/GOVEE.md) §5). On launch the app set both lamps to the daylight look (confirmed by eye). Camera and other rule changes and fade smoothness are not yet verified. Over Bluetooth, see below |
| macOS app (menu bar, settings, camera/mic/lock/idle/Focus signals, login item) | 🟡 **builds, launches and stays running** on macOS 27.2 (arm64). Menu-bar UI, settings, signals and login item are **not yet verified by use** |
| Focus-mode *names* | 🟡 DB parser tested on hand-made fixtures; real file layout on macOS 26 unverified |
| **Bluetooth LE control (no Wi-Fi)**: frame codec, driver, router, simulator | ✅ tested on Linux against a simulated lamp (incl. mixed Wi-Fi + Bluetooth lamps through the Conductor) |
| Bluetooth: CoreBluetooth transport, `lumenctl ble …`, Settings UI | ❌ **assume it can't control the real lamp yet.** Scan and connect work with `Govee_H16B0_XXXX`, but it hangs up after 10 s and likely needs an encrypted session that isn't implemented ([`docs/GOVEE.md`](docs/GOVEE.md) §6). Settings UI untested |
| LuminBlend+ segments/gradients, Govee Cloud/HomeKit drivers, Focus Filter intent | 📝 specified, not built |

## Try it (any machine with Swift ≥ 5.9, no lamps needed)
```bash
swift test                                   # 197 tests
swift run lumenctl demo                      # a whole day, real UDP, simulated lamps
swift run lumenctl eval --time 07:10 --first-activity 07:00          # who wins at 07:10?
swift run lumenctl eval --time 14:00 --camera --focus Work           # call during Work focus
swift run lumenctl curve --lat 52.5 --lon 13.4                       # daylight curve with sun anchors
swift run lumenctl init && swift run lumenctl check                  # write/validate config.json
```

## On your Mac
```bash
# 0) In the Govee Home app: each lamp → ⚙ → LAN Control → on.
swift run lumenctl scan                      # Wi-Fi: must list both lamps; if not, see docs/GOVEE.md §5
# or, without Wi-Fi (see docs/GOVEE.md §6):
./scripts/lumenctl-ble.sh scan
./scripts/lumenctl-ble.sh probe <id>
swift run lumenctl set <device-id> --on --brightness 40 --kelvin 3000
./scripts/build-app.sh && open build/Lumen.app      # menu-bar app (ad-hoc signed)
```
Use the script for every `ble` command: macOS can kill a bare `swift run lumenctl ble …` for lacking a Bluetooth permission.
Quitting Lumen, including when you shut down, restart or log out, switches the lamps off.

**Lights on when your Mac starts:** turn on *Launch at login* in Settings → General → *When your Mac starts*. Whenever Lumen
starts it lights the lamps for an hour, at least 30 % bright even at night, then follows your automations as usual. In the
same place you can switch this off or change the look (daylight or any of your scenes), the duration and the minimum
brightness. Active automations take priority. Choosing anything yourself or putting the Mac to sleep ends the start-up
look, so waking up doesn't bring it back. In `config.json` (these are the defaults; `minutes: 0` means no time limit, and
an optional `"sceneID": "relax"` picks a scene):

```json
"startup": { "turnOn": true, "minutes": 60, "minimumBrightness": 30 }
```

First launch: allow **Local Network**; the app auto-adds the lamps it finds (rename them in Settings → Lamps).
Optional: Full Disk Access for Focus names (Settings → General shows status and a button).

## Layout
```
Sources/LumenCore    portable engine (no Apple-only imports)      Tests/LumenCoreTests
Sources/LumenGovee   Govee LAN + Bluetooth drivers, UDP, simulators Tests/LumenGoveeTests
Sources/LumenBluetooth  CoreBluetooth transport (macOS only)
Sources/lumenctl     CLI
Sources/LumenApp     macOS menu-bar app (only built on macOS)
Resources/Info.plist  scripts/ (build-app.sh, lumenctl-ble.sh)  docs/
```

## Roadmap
* **v0.1 (this)** menu bar, scenes, rules, daylight curve, camera/mic/lock/idle/Focus(DB) signals, Govee LAN.
* **v0.2** Bluetooth: verify on the real lamp, state notifications, per-segment gradients · Govee Cloud fallback driver · Focus Filter intent (Xcode target) · URL scheme + Shortcuts actions ·
  draggable curve editor · CoreLocation for sunrise/sunset.
* **v0.3** LuminBlend+ gradients/segments · Calendar signal · rule side-effects (run Shortcut, notify) ·
  HomeKit/Matter driver if the lamp supports it.

## License
[PolyForm Noncommercial 1.0.0](LICENSE): source-available and free for noncommercial use. For commercial use that the
license doesn't permit, you need separate permission from the copyright holder.
