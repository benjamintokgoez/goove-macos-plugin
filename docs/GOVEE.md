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
swift run lumenctl ble scan                  # ★ lines = Govee lamps (name like ihoment_H6xxx_ABCD)
swift run lumenctl ble probe <id>            # watch the lamp, note which steps worked
swift run lumenctl ble set <id> --on --brightness 40 --kelvin 3000 --profile segmented
```
