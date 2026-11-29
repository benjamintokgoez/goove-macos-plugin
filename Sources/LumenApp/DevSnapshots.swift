#if DEBUG
import AppKit
import LumenCore
import SwiftUI

/// Developer check, debug builds only: `LUMEN_SNAPSHOT=<folder> .build/debug/Lumen` plays a script against pretend
/// lamps, writes pictures of the windows into the folder, prints what the lamps show at each step and quits.
/// It renders its own views off screen, so it needs no screen-recording permission and touches nothing real.
@MainActor
enum DevSnapshots {
    static func run(model: AppModel, conductor: Conductor, into folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let studio = StudioModel()
        let window = offscreenWindow(StudioView(studio: studio).environmentObject(model), CGSize(width: 1080, height: 800))

        func shot(_ name: String, wait: Double = 1.0) async {
            await pause(wait)
            write(window, to: folder.appendingPathComponent("\(name).png"))
            let s = model.snapshot
            let lamps = s?.lamps.map { "\($0.name)=\($0.shown?.summary ?? "?")" }.joined(separator: "  ") ?? ""
            print("[\(name)] source=\(s.map { "\($0.source)" } ?? "?") kept=\(model.memory.kept?.name ?? "-") \(lamps)")
        }

        await pause(2.5)
        await shot("1-start")
        studio.use(SceneLibrary.all.first { $0.id == "relax" }!)
        await shot("2-relax", wait: 2.5)
        studio.use(SceneLibrary.all.first { $0.id == "chill" }!)
        studio.target = .lamp(id: "DEMO:LEFT")
        await shot("3-chill-one-lamp", wait: 2.5)
        studio.use(SceneLibrary.all.first { $0.id == "aurora" }!)
        await shot("4-aurora", wait: 6)

        print("--- camera on ---")
        await conductor.update { $0.cameraActive = true }
        await shot("5-call-takes-over", wait: 3.5)
        studio.target = .all
        studio.setBrightness(40)
        await shot("6-change-during-call", wait: 2)

        print("--- camera off ---")
        await conductor.update { $0.cameraActive = false }
        await shot("7-look-comes-back", wait: 14)

        print("--- preview off and on again without changing anything ---")
        studio.setLive(false)
        await pause(0.5)
        studio.setLive(true)
        await shot("7b-looked-only", wait: 2)

        studio.setLive(false)
        studio.use(SceneLibrary.all.first { $0.id == "fireside" }!)
        await shot("8-preview-only", wait: 2)
        studio.discardPreview()
        await shot("9-after-discard", wait: 1.5)

        studio.use(SceneLibrary.all.first { $0.id == "reading" }!)
        window.appearance = NSAppearance(named: .aqua)
        await shot("10-reading-light-mode", wait: 2.5)
        window.appearance = NSAppearance(named: .darkAqua)

        let popover = offscreenWindow(MenuPopoverView().environmentObject(model), nil)
        await pause(1.5)
        write(popover, to: folder.appendingPathComponent("11-menu.png"))

        let sheet = offscreenWindow(SaveLookSheet(studio: studio, isPresented: .constant(true)).environmentObject(model), nil)
        await pause(1)
        write(sheet, to: folder.appendingPathComponent("12-save.png"))

        model.backToAutomatic()
        await shot("13-back-to-automatic", wait: 6)
        print("done")
        exit(0)
    }

    private static func pause(_ seconds: Double) async {
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }

    private static func offscreenWindow<V: View>(_ view: V, _ size: CGSize?) -> NSWindow {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let size = size ?? host.fittingSize
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        window.orderFrontRegardless()
        return window
    }

    private static func write(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
