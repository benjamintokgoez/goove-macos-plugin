import AppKit
import CoreAudio
import CoreGraphics
import CoreMediaIO
import LumenCore

/// Everything that tells us what the Mac is doing, apart from Focus:
/// camera / microphone in use, lock, display & system sleep, idle time, frontmost app.
///
/// Camera and mic are *polled* (1.5 s): reading "is a device running somewhere" is a couple of cheap property
/// reads and needs no camera/microphone permission — we never open the devices.
final class SystemSignals: NSObject, @unchecked Sendable {
    struct State: Sendable, Equatable {
        var camera = false
        var microphone = false
        var screenLocked = false
        var displayAsleep = false
        var systemAsleep = false
        var idleBucket: Double = 0          // seconds, quantised to 5 s
        var frontmost: String?
    }

    private let conductor: Conductor
    private var state = State()
    private var lastPushed: State?
    private var timers: [Timer] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var signalSources: [DispatchSourceSignal] = []

    init(conductor: Conductor) { self.conductor = conductor; super.init() }

    /// Separate from `start()` so that quitting during the start-up scan switches the lamps off too.
    func watchForQuit() {
        // Posted for the Quit button and for the quit request macOS sends on shut down, restart and log out.
        observe(.default, NSApplication.willTerminateNotification) { [weak self] in self?.willTerminate() }
        quitOnTerminationSignals()
    }

    func start() {
        noteFrontApp(&state)
        poll()
        timers.append(Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.poll() })

        let ws = NSWorkspace.shared.notificationCenter
        observe(ws, NSWorkspace.willSleepNotification) { [weak self] in self?.willSleep() }
        observe(ws, NSWorkspace.didWakeNotification) { [weak self] in self?.mutate { $0.systemAsleep = false; $0.displayAsleep = false } }
        observe(ws, NSWorkspace.screensDidSleepNotification) { [weak self] in self?.mutate { $0.displayAsleep = true } }
        observe(ws, NSWorkspace.screensDidWakeNotification) { [weak self] in self?.mutate { $0.displayAsleep = false } }
        observe(ws, NSWorkspace.sessionDidResignActiveNotification) { [weak self] in self?.mutate { $0.screenLocked = true } }   // fast user switching
        observe(ws, NSWorkspace.sessionDidBecomeActiveNotification) { [weak self] in self?.mutate { $0.screenLocked = false } }
        observe(ws, NSWorkspace.didActivateApplicationNotification) { [weak self] in
            self?.mutate { self?.noteFrontApp(&$0) }
        }
        // Undocumented but long-stable lock/unlock broadcasts.
        // `.deliverImmediately`: by default distributed notifications can be held back while the app isn't frontmost.
        let dc = DistributedNotificationCenter.default()
        dc.addObserver(self, selector: #selector(screenWasLocked), name: Notification.Name("com.apple.screenIsLocked"),
                       object: nil, suspensionBehavior: .deliverImmediately)
        dc.addObserver(self, selector: #selector(screenWasUnlocked), name: Notification.Name("com.apple.screenIsUnlocked"),
                       object: nil, suspensionBehavior: .deliverImmediately)
    }

    func stop() {
        timers.forEach { $0.invalidate() }
        observers.forEach { $0.0.removeObserver($0.1) }
        DistributedNotificationCenter.default().removeObserver(self)
        signalSources.forEach { $0.cancel(); signal(Int32($0.handle), SIG_DFL) }
        timers = []; observers = []; signalSources = []
    }

    /// Opening the Studio or Settings brings Lumen to the front. An "app in front" automation must keep applying
    /// then, or opening the Studio would end it, so Lumen itself is skipped.
    private func noteFrontApp(_ state: inout State) {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        state.frontmost = front.bundleIdentifier
    }

    @objc private func screenWasLocked(_ n: Notification) { mutate { $0.screenLocked = true } }
    @objc private func screenWasUnlocked(_ n: Notification) { mutate { $0.screenLocked = false } }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in handler() }
        observers.append((center, token))
    }

    private func poll() {
        let cam = Self.cameraInUse()
        let mic = Self.microphoneInUse()
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        mutate {
            $0.camera = cam
            $0.microphone = mic
            $0.idleBucket = (idle / 5).rounded(.down) * 5
        }
    }

    private func mutate(_ change: (inout State) -> Void) {
        change(&state)
        push()
    }

    private func push() {
        guard state != lastPushed else { return }
        lastPushed = state
        let s = state
        Task { [conductor] in
            await conductor.update { f in
                f.cameraActive = s.camera
                f.microphoneActive = s.microphone
                f.screenLocked = s.screenLocked
                f.displayAsleep = s.displayAsleep
                f.systemAsleep = s.systemAsleep
                f.idleSeconds = s.idleBucket
                f.frontmostBundleID = s.frontmost
            }
        }
    }

    /// Switch the lamps off *before* the Mac sleeps: block the main thread (≤ 2 s) until the Conductor has sent it.
    private func willSleep() {
        state.systemAsleep = true
        lastPushed = state
        let s = state
        let done = DispatchSemaphore(value: 0)
        Task { [conductor] in
            await conductor.update { f in
                f.systemAsleep = true
                f.cameraActive = s.camera
                f.screenLocked = s.screenLocked
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }

    /// Switch the lamps off before the app goes away. The process exits as soon as this returns, so block the main
    /// thread (≤ 5 s). The task is detached so that it can never end up waiting for that blocked thread.
    private func willTerminate() {
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) { [conductor] in
            await conductor.shutDown()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 5)
    }

    /// `kill` / `pkill` would end the process without any AppKit notification: turn those signals into a normal quit.
    /// (A force quit or `kill -9` can't be caught.)
    private func quitOnTerminationSignals() {
        signalSources = [SIGTERM, SIGINT].map { number in
            signal(number, SIG_IGN)   // or the default action kills us before the dispatch source sees it
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            return source
        }
    }

    // MARK: CoreMediaIO / CoreAudio probes

    static func cameraInUse() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(0)  /* == kCMIOObjectPropertyElementMain */)
        var size: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return false }
        var devices = [CMIODeviceID](repeating: 0, count: Int(size) / MemoryLayout<CMIODeviceID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == 0 else { return false }

        var running = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(0)  /* == kCMIOObjectPropertyElementMain */)
        for dev in devices {
            var value: UInt32 = 0
            var got: UInt32 = 0
            if CMIOObjectGetPropertyData(dev, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &got, &value) == 0, value != 0 {
                return true
            }
        }
        return false
    }

    static func microphoneInUse() -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: 0)  // == kAudioObjectPropertyElementMain
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return false }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }
}
