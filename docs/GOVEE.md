# Govee integration notes

Everything here is from Govee's public developer docs and community reverse-engineering **as I know
them**. None of it could be tested against real hardware in the authoring sandbox; the LAN driver is
tested against a simulator that implements the same message shapes. Treat the first `lumenctl scan`
on your network as the real acceptance test.

## 1. Transports

| | LAN (UDP/JSON) | **Bluetooth LE** | Cloud (Platform API v2) | HomeKit/Matter |
|---|---|---|---|---|
| Needs Wi-Fi / internet | Wi-Fi (same LAN) | **neither** | both + API key | Wi-Fi/Thread |
| Latency | ~10–50 ms | ~50–150 ms | 300 ms–2 s | ~100 ms |
| Smooth fades | ✅ | ✅ | ❌ rate-limited | ✅ |
| Works on which lamps | only models on Govee's LAN list, enabled in the app | nearly all Govee lamps with BLE | most | only Matter-capable |
| Read state back | ✅ `devStatus` | ❌ (we remember what we sent) | ✅ | ✅ |
| Concurrent controllers | many | **one at a time** (phone app blocks it) | many | many |
| Range | LAN | ~10 m, walls matter | anywhere | LAN |
| Status here | ✅ implemented, tested vs simulator | 🟡 codec + driver tested vs simulator; **CoreBluetooth transport written, never run**; protocol dialect for your lamp unverified | 📝 specified | 📝 |

Each lamp picks its own transport (`transport: "bluetooth"` in config.json, or "Add as Bluetooth lamp" in
Settings → Lamps). A `RoutingDriver` sends every command to the right driver, so one lamp can be on Wi-Fi and
the other on Bluetooth. `LampDriver` is the only interface the engine knows; slow drivers get step changes
instead of fades via `DriverCapabilities`.

## 2. LAN protocol (what the driver speaks)

Enable first: **Govee Home app → lamp → ⚙ → LAN Control → on** (per device).

* **Discovery** – send to multicast `239.255.255.250:4001`
  `{"msg":{"cmd":"scan","data":{"account_topic":"reserve"}}}`
  Each lamp answers **unicast to the sender's UDP port 4002**:
  `{"msg":{"cmd":"scan","data":{"ip":"192.168.1.23","device":"1F:80:C5:32:32:36:72:4E","sku":"H6xxx","bleVersionHard":…,"wifiVersionSoft":…}}}`
  → the app binds `0.0.0.0:4002`. Multicast is sent once per up/multicast-capable IPv4 interface
  (VPNs and multiple NICs break “default route” multicast). A unicast scan to a configured IP (port
  4001) is the fallback for VLAN/mDNS-filtered networks.
* **Control** – unicast to `<lamp ip>:4003`, no reply expected:
  * `{"msg":{"cmd":"turn","data":{"value":1}}}`
  * `{"msg":{"cmd":"brightness","data":{"value":1..100}}}`
  * `{"msg":{"cmd":"colorwc","data":{"color":{"r":..,"g":..,"b":..},"colorTemInKelvin":0}}}`
    `colorTemInKelvin` > 0 selects white-temperature mode (range 2000–9000), 0 selects RGB.
* **State** – `{"msg":{"cmd":"devStatus","data":{}}}` → reply (to port 4002)
  `{"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":100,"color":{…},"colorTemInKelvin":7200}}}`
* Optional `ptReal` passthrough: `{"msg":{"cmd":"ptReal","data":{"command":["<base64 20-byte BLE frame>"]}}}`
  — how segment colours could be sent (reported by community projects such as `wez/govee2mqtt`;
  **not verified for the Floor Lamp 3**). Out of scope for v0.1.

### Reliability design (UDP has no ACK for control)
1. **Rate gate**: ≥ 60 ms between datagrams to one lamp (bursts get dropped).
2. **Convergence loop** (Conductor): every 20 s ask each lamp for `devStatus`; if it differs from the
   desired state beyond tolerance (±3 % brightness, ±150 K, ±12 per RGB channel), re-send. Handles dropped
   packets, power cycles, and someone using the Govee app/remote.
3. **Re-discovery** every 5 min and whenever a command times out (DHCP may change the IP). Lamps are
   keyed by `device` id, never by IP.
4. **Quantised frames**: only fields that changed since the last frame are sent (fades cost ≤ 2
   datagrams/frame/lamp).
5. **Turn-off protocol**: fade to 1 %, then `turn 0`. Turn-on: `turn 1` → `brightness` → `colorwc`.
   (Lamps remember the last brightness; leaving them at 1 % makes the next wake-up ramp start dark.)

### Kelvin vs RGB
`colorTemInKelvin` is the lamp's real tunable-white channel (better CRI than synthesising white from
RGB). Scenes should use **Kelvin for white-ish looks** and RGB only for tinted colours. Kelvin is clamped
to the device range (2000–9000 K). Interpolating Kelvin↔RGB mixes through RGB and switches mode at the end.

## 3. Cloud fallback (Platform API v2) — planned shape
* Base `https://openapi.api.govee.com`, header `Govee-API-Key: <key>` (developer.govee.com → apply for key).
* `GET /router/api/v1/user/devices` · `POST /router/api/v1/device/control` with
  `{"requestId":"…","payload":{"sku":"…","device":"…","capability":{"type":"devices.capabilities.on_off","instance":"powerSwitch","value":1}}}`.
  Other capabilities: `devices.capabilities.range`/`brightness`, `devices.capabilities.color_setting`/`colorRgb`
  (int `r<<16|g<<8|b`) and `colorTemperatureK`.
* Limits are low (on the order of 10 control calls/min/device) ⇒ `minimumCommandInterval ≈ 7 s`,
  “latest desired state wins” coalescing, no fades.

## 4. LuminBlend+
I only know this as Govee's marketing name for the segmented RGBIC (+ warm/cool white) engine that
blends colours smoothly along the lamp. For v0.1 the lamp is treated as a **single-colour device**
(top-level colour/brightness, which the lamp spreads across its segments). v0.3 adds a scene
setting `gradient(top, bottom)` via `ptReal` or Cloud segment capabilities — needs experiments on
the real lamp (capture the frames the Govee app sends).

## 5. What `lumenctl scan` should print if everything works
```
Found 2 device(s):
  1F:80:C5:…:4E  192.168.1.23  H6xxx  wifi 1.00.10
  2A:11:…        192.168.1.24  H6xxx  wifi 1.00.10
```
If it prints nothing: (a) LAN Control not enabled in the app, (b) lamp not on LAN API list, (c) macOS
Local Network permission denied (System Settings → Privacy & Security → Local Network), (d) multicast
blocked by router/AP isolation → use `lumenctl scan --ip 192.168.1.23`.

Also check:
* **macOS firewall** (System Settings → Network → Firewall). Observed 2026-11-29: it held inbound UDP replies to an
  ad-hoc-signed test script until the user answered its prompt. It also prompted for `lumenctl` and for `Lumen.app`;
  once `Lumen.app` was allowed, the held replies were released. The `socketfilterfw` process logs held flows.
* Quit `Lumen` before using `lumenctl`: both use UDP 4002. With the app running, `lumenctl status` found neither lamp.
* **Guest Wi-Fi.** This was the cause on 2026-11-29: the lamps were on the router's guest network and the Mac was
  not. With LAN Control on, nothing answered, not even unicast to every address of the Mac's subnet. After both lamps
  moved to the Mac's network, `lumenctl scan` found them.

**Confirmed on real hardware (2026-11-29):** two `H16B0`, Wi-Fi firmware 1.01.14, answer both `scan` and `devStatus`.
`lumenctl set` with brightness and RGB colour was accepted by both: `devStatus` read back 40 % red and 40 % blue (one
lamp still reported its old colour 300 ms after the command and the new one on later reads). Power off, power on and
white 3000 K at 40 % also read back correctly on both. Fades are not tested. Open issue: for about 10 s after the first
power-off, `lumenctl` run with the device *id* (multicast discovery only) failed 6 lookups in a row, so two `--on`
commands were never sent; a repeat addressed by *IP* (adds a unicast scan) had no failures. One run each, cause not
proven. Setting `ip` on a lamp in `config.json` makes the app send the unicast scan too. Before the colour test, both reported `colorTemInKelvin` 1000, below the 2000–9000 range this app
assumes; what range the lamp accepts is unverified. Discovery with one scan datagram per call found neither lamp in
2 of 8 runs of 2.5 s; with three datagrams per call (current code) 8 of 8 found both.

## 6. Bluetooth LE (no Wi-Fi)

**Why:** it removes the biggest risk in this project (does the Floor Lamp 3 speak Govee's LAN API?) and works with
the router off. **How:** `GoveeBLEDriver` (portable, tested) + `BluetoothCentral` (CoreBluetooth, macOS only).

### What is known vs guessed
* GATT: service `00010203-0405-0607-0809-0A0B0C0D1910`, write characteristic `…2B11`, notify `…2B10`.
  Frames are 20 bytes: `33 <cmd> <payload…>` zero-padded to 19 bytes + XOR checksum. Known vector (power on):
  `33 01 01 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 33`. *(from community projects; unit-tested for self-consistency only)*
* **Dialect differs per model**, so the app has a `bleProfile`:
  | profile | brightness byte | colour frame | white |
  |---|---|---|---|
  | `segmented` (default; RGBIC / LuminBlend-style) | 0–100 | `33 05 15 01 R G B 00 00 00 00 00 FF 7F` | approximated with RGB |
  | `manual` | 0–255 | `33 05 02 R G B` | tint channel `33 05 02 FF FF FF 01 r g b` |
  | `manual-percent` | 0–100 | `33 05 02 R G B` | tint channel |
  I **cannot tell which one the Floor Lamp 3 uses** → run `lumenctl ble probe <id>` (9 steps, 30 s) and tell me which
  steps did something. The `segmented` frame also assumes the lamp has ≤ 15 segments in its mask (`FF 7F`).
* Not implemented: per-segment gradients (the actual LuminBlend+ look), reading state back from notifications.

### Behaviour & caveats
* **One controller at a time.** If the Govee app on your phone is connected over Bluetooth, the Mac can't connect (and
  vice-versa). Close the phone app, or keep the phone's Bluetooth off near the desk.
* Lazy connect on first command, reconnect after any failed write, 3 s back-off (Conductor), writes spaced ≥ 30 ms.
* State is *remembered, not read*: after a restart the app doesn't know the lamp's real state until it sends something
  (`DriverError.stateUnknown`, shown as online). The first command after launch jumps instead of fading.
* Someone changing the lamp with the Govee app/remote is **not detected** over Bluetooth (no drift correction).
* macOS prompts for **Bluetooth** permission on first use (`NSBluetoothAlwaysUsageDescription`).
* After Mac sleep the connection drops; the next command reconnects (first command after wake can take a few seconds).
* Lamp identity is the CoreBluetooth peripheral UUID (stable per Mac, differs on another Mac) — config ids look like `ble:<uuid>`.

### First-run checklist
```
./scripts/lumenctl-ble.sh scan               # ★ lines = Govee lamps (name like ihoment_H6xxx_ABCD or Govee_H16B0_ABCD)
./scripts/lumenctl-ble.sh probe <id>         # watch the lamp, note which steps worked
./scripts/lumenctl-ble.sh set <id> --on --brightness 40 --kelvin 3000 --profile segmented
```
The script wraps `lumenctl` in a small `.app` so that it has its own Bluetooth permission. Run bare from a process that
declares none, macOS kills it with `SIGABRT` (observed on macOS 27.2 from an IDE-hosted shell; not tried in Terminal).

### First test on a real lamp (2026-11-29, `Govee_H16B0_XXXX`)
The setup has two lamps (one left, one right); only this one has shown up in scans, and which side it is on is unknown.

**Observed**
* Connecting and GATT discovery work. The lamp drops the link **10.0 s after connecting**, both with probe commands
  every 3 s and with `aa 01` keep-alives every 2 s (macOS logs it as remotely initiated).
* No notification came back for the plaintext queries `aa 01` / `aa 04`.
* Probe steps 1–4 were written without response, so delivery is not confirmed; steps 5–9 failed with "not connected".
* Govee service `…1910` has `…2b10` (read, notify), `…2b11` (read, write, write-no-response, notify) and
  `…2b12` (read), which reads `01 02 00 …`. A second service `02F00000-…-FE00` is present (purpose unknown; untouched).

**Likely, not proven:** this lamp ignores plaintext frames and needs an encrypted session. The
[lasswellt/govee-homeassistant v2026.8.5 notes](https://newreleases.io/project/github/lasswellt/govee-homeassistant/release/v2026.8.5)
(MIT project) say newer models silently discard plaintext frames and take the same 20-byte frames wrapped in AES-GCM
after a session handshake; their field test was on an H1270, not an H16B0. A summary of that project's protocol
reference ties this to "version 2" on `…2b12`; neither that section nor the byte layout has been checked directly.
Until this is solved, **the Bluetooth driver should be assumed not to work with this lamp.**

**Other routes:** Wi-Fi LAN Control (implemented here; H16B0 discovery and status are confirmed, see §5) or
Matter (the [CSA listing](https://csa-iot.org/csa_product/govee-floor-lamp-3/) for "Govee Floor Lamp 3", product ID
`0x16B0`, shows Wi-Fi and Bluetooth; matching that ID to H16B0 is an inference).
