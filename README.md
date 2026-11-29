# Lumen

Menu-bar macOS app that drives two **Govee Floor Lamp 3 (LuminBlend+)** lamps from what your Mac is doing:
cool blue-white to wake you up, bright neutral light when your camera turns on, warm and dim in the evening,
different looks per Focus mode — all configurable, all explainable ("why is it like this?").

* Product spec & UX: [`docs/SPEC.md`](docs/SPEC.md)
* Architecture & testing: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md)
* Govee protocols, reliability, LuminBlend+: [`docs/GOVEE.md`](docs/GOVEE.md)
* Signals (camera, Focus, lock …) and permissions: [`docs/SIGNALS.md`](docs/SIGNALS.md)

## Status — what is verified and what is not

| Part | State |
|---|---|
| Engine: rules, priorities, daylight curve, sun times, scenes, overrides, pause, fades | ✅ built + 102 tests on Linux (Swift 6.1.3) |
| Govee LAN driver (discovery, control, status, rate gate, retry, drift correction) | ✅ tested over **real UDP sockets against a simulated lamp**, incl. 40 % packet loss |
| `lumenctl` (scan/status/set/eval/curve/check/init/demo) | ✅ builds; `eval`, `curve`, `check`, `init`, `demo` run here; `scan/status/set` need your lamps |
| **Real Govee Floor Lamp 3** | ❌ **never tested.** Whether this model supports the LAN API (and has LAN Control in the app) is unknown — run `lumenctl scan` first |
| macOS app (menu bar, settings, camera/mic/lock/idle/Focus signals, login item) | 🟡 **written and desk-reviewed (two passes), never compiled** — needs macOS frameworks that don't exist in the authoring sandbox. The review caught and fixed 2 certain compile errors and several runtime/UX bugs; expect a few more on first build |
| Focus-mode *names* | 🟡 DB parser tested on hand-made fixtures; real file layout on macOS 26 unverified |
| **Bluetooth LE control (no Wi-Fi)**: frame codec, driver, router, simulator | ✅ tested on Linux against a simulated lamp (incl. mixed Wi-Fi + Bluetooth lamps through the Conductor) |
| Bluetooth: CoreBluetooth transport, `lumenctl ble …`, Settings UI | 🟡 written, never compiled or run. **Which command dialect your lamp speaks is unknown** → `lumenctl ble probe` |
| LuminBlend+ segments/gradients, Govee Cloud/HomeKit drivers, Focus Filter intent | 📝 specified, not built |

## Try it (any machine with Swift ≥ 5.9, no lamps needed)
```bash
swift test                                   # 102 tests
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
# or, without Wi-Fi:
swift run lumenctl ble scan && swift run lumenctl ble probe <id>     # Bluetooth, see docs/GOVEE.md §6
swift run lumenctl set <device-id> --on --brightness 40 --kelvin 3000
./scripts/build-app.sh && open build/Lumen.app      # menu-bar app (ad-hoc signed)
```
First launch: allow **Local Network**; the app auto-adds the lamps it finds (rename them in Settings → Lamps).
Optional: Full Disk Access for Focus names (Settings → General shows status and a button).
If the build fails, please send the compiler errors — that is the expected next iteration.

## Layout
```
Sources/LumenCore    portable engine (no Apple-only imports)      Tests/LumenCoreTests
Sources/LumenGovee   Govee LAN + Bluetooth drivers, UDP, simulators Tests/LumenGoveeTests
Sources/LumenBluetooth  CoreBluetooth transport (macOS only)
Sources/lumenctl     CLI
Sources/LumenApp     macOS menu-bar app (only built on macOS)
Resources/Info.plist  scripts/build-app.sh  docs/
```

## Roadmap
* **v0.1 (this)** menu bar, scenes, rules, daylight curve, camera/mic/lock/idle/Focus(DB) signals, Govee LAN.
* **v0.2** Bluetooth: verify on the real lamp, state notifications, per-segment gradients · Govee Cloud fallback driver · Focus Filter intent (Xcode target) · URL scheme + Shortcuts actions ·
  draggable curve editor · CoreLocation for sunrise/sunset.
* **v0.3** LuminBlend+ gradients/segments · Calendar signal · rule side-effects (run Shortcut, notify) ·
  HomeKit/Matter driver if the lamp supports it.

## License
MIT — see [LICENSE](LICENSE).
