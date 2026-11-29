// swift-tools-version:5.9
import PackageDescription

// Layout
//   LumenCore   – portable engine (colour math, daylight curve, scenes, rules, conductor). No Apple-only imports.
//   LumenGovee  – Govee LAN driver, POSIX UDP transport, simulated lamp for tests/demo.
//   lumenctl    – CLI: scan / status / set / eval / curve / demo.
//   LumenBluetooth – CoreBluetooth transport for Govee lamps (macOS only).
//   Lumen       – the macOS menu-bar app (only declared when building on macOS).
//
// The first three build and are tested on Linux; the app target needs macOS 13+ frameworks.

var products: [Product] = [
    .library(name: "LumenCore", targets: ["LumenCore"]),
    .library(name: "LumenGovee", targets: ["LumenGovee"]),
    .executable(name: "lumenctl", targets: ["lumenctl"]),
]

var targets: [Target] = [
    .target(name: "LumenCore"),
    .target(name: "LumenGovee", dependencies: ["LumenCore"]),
    .executableTarget(name: "lumenctl", dependencies: ["LumenCore", "LumenGovee"]),
    .testTarget(name: "LumenCoreTests", dependencies: ["LumenCore"]),
    .testTarget(name: "LumenGoveeTests", dependencies: ["LumenCore", "LumenGovee"]),
]

#if os(macOS)
// CoreBluetooth transport (macOS only). The CLI gets it too so `lumenctl ble scan/probe` works on a Mac.
targets.append(.target(name: "LumenBluetooth", dependencies: ["LumenCore", "LumenGovee"]))
products.append(.library(name: "LumenBluetooth", targets: ["LumenBluetooth"]))
if let i = targets.firstIndex(where: { $0.name == "lumenctl" }) {
    targets[i] = .executableTarget(name: "lumenctl", dependencies: ["LumenCore", "LumenGovee", "LumenBluetooth"])
}
products.append(.executable(name: "Lumen", targets: ["Lumen"]))
targets.append(
    .executableTarget(
        name: "Lumen",
        dependencies: ["LumenCore", "LumenGovee", "LumenBluetooth"],
        path: "Sources/LumenApp"
    )
)
#endif

let package = Package(
    name: "Lumen",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
