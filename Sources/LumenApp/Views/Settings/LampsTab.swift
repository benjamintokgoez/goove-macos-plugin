import LumenCore
import LumenGovee
import SwiftUI

struct LampsTab: View {
    @EnvironmentObject var model: AppModel
    @State private var manualIP = ""
    @State private var scanning = false

    var body: some View {
        Form {
            Section("Your lamps") {
                if model.config.lamps.isEmpty {
                    Text("None yet — scan below and add them.").foregroundStyle(.secondary)
                }
                ForEach(model.config.lamps) { lamp in
                    HStack {
                        TextField("Name", text: Binding(get: { lamp.name },
                                                        set: { n in model.updateConfig { c in if let i = c.lamps.firstIndex(where: { $0.id == lamp.id }) { c.lamps[i].name = n } } }))
                            .frame(width: 160)
                        Text(lamp.sku ?? "").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        if lamp.usesBluetooth {
                            Label("Bluetooth", systemImage: "dot.radiowaves.left.and.right").font(.caption).foregroundStyle(.secondary)
                            Picker("", selection: Binding(get: { lamp.bleProfile ?? "segmented" },
                                                          set: { p in model.updateConfig { c in if let i = c.lamps.firstIndex(where: { $0.id == lamp.id }) { c.lamps[i].bleProfile = p } } })) {
                                ForEach(GoveeBLEProfile.presetNames, id: \.self) { Text($0).tag($0) }
                            }.labelsHidden().frame(width: 130).help("Command dialect. If colours/brightness look wrong, try another (see docs/GOVEE.md → Bluetooth).")
                        } else {
                            Text(model.discovered.first { $0.id == lamp.id }?.ip ?? "not seen").font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        statusDot(lamp.id)
                        Spacer()
                        Button("Blink") { model.identify(lamp.id) }
                        Button(role: .destructive) { model.updateConfig { $0.lamps.removeAll { $0.id == lamp.id } } } label: { Image(systemName: "trash") }
                    }
                }
            }
            Section("Discover") {
                HStack {
                    Button(scanning ? "Scanning…" : "Scan network") {
                        scanning = true
                        Task { await model.scan(); scanning = false }
                    }.disabled(scanning)
                    TextField("or lamp IP, e.g. 192.168.1.23", text: $manualIP).frame(width: 220)
                    Button("Add by IP") { Task { await model.scan(extraIP: manualIP.trimmingCharacters(in: .whitespaces)) } }
                        .disabled(manualIP.isEmpty)
                }
                ForEach(model.discovered, id: \.id) { d in
                    HStack {
                        Text(d.sku).frame(width: 70, alignment: .leading)
                        Text(d.id).font(.caption.monospaced())
                        Text(d.ip).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        if model.config.lamps.contains(where: { $0.id == d.id }) {
                            Label("Added", systemImage: "checkmark").foregroundStyle(.secondary)
                        } else {
                            Button("Add") { model.addLamp(d) }
                        }
                    }
                }
            }
            Section("Bluetooth (no Wi-Fi needed)") {
                HStack {
                    Button(model.bleScanning ? "Scanning…" : "Scan Bluetooth") { Task { await model.scanBluetooth() } }
                        .disabled(model.bleScanning)
                    Text("Keep the lamp powered and close. Close the Govee app on your phone first — a lamp talks to one Bluetooth controller at a time.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(model.bleDevices.filter { $0.isGovee }) { d in
                    HStack {
                        Text(d.name ?? "Govee device").frame(width: 190, alignment: .leading)
                        Text("\(d.rssi) dBm").font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        if model.config.lamps.contains(where: { $0.bleID == d.id }) {
                            Label("Added", systemImage: "checkmark").foregroundStyle(.secondary)
                        } else {
                            Button("Add as Bluetooth lamp") { model.addBluetoothLamp(d) }
                        }
                    }
                }
            }
            Section("Not finding your lamps?") {
                Text("""
                1. Govee Home app → lamp → ⚙ → **LAN Control** → on (not every model has it).
                2. macOS → Privacy & Security → **Local Network** → allow Lumen.
                3. Router with “client isolation” or multicast filtering? Use *Add by IP*.
                """)
                .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func statusDot(_ id: String) -> some View {
        let online = model.snapshot?.lamps.first { $0.id == id }?.online ?? false
        return Circle().fill(online ? Color.green : Color.orange).frame(width: 8, height: 8).help(online ? "Online" : "Offline")
    }
}
