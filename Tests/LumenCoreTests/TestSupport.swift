import Foundation
@testable import LumenCore

/// Fixed UTC+2 calendar so tests don't depend on the machine's timezone.
let testCal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(secondsFromGMT: 7200)!
    return c
}()

func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
    testCal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
}

func testEnv(location: GeoLocation? = nil) -> TimeEnv { TimeEnv(calendar: testCal, location: location) }

/// 2026-06-22 is a Monday.
let monday = (2026, 6, 22)
func mon(_ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date { date(monday.0, monday.1, monday.2, h, m, s) }

func facts(_ now: Date, camera: Bool = false, mic: Bool = false, focus: FocusStatus = .off,
           locked: Bool = false, asleep: Bool = false, idle: Double = 0, app: String? = nil) -> Facts {
    var f = Facts(now: now)
    f.cameraActive = camera
    f.microphoneActive = mic
    f.focus = focus
    f.screenLocked = locked
    f.systemAsleep = asleep
    f.idleSeconds = idle
    f.frontmostBundleID = app
    return f
}

func makeEngine(_ config: Config? = nil, dayState: Engine.DayState = .init()) -> Engine {
    Engine(config: config ?? Defaults.starter(), env: testEnv(), dayState: dayState)
}
