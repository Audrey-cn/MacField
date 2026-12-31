// Capture queue only. Observe outstanding video sends and the shared four
// encoder/send slots, never discard encoded H.264 reference pictures.
struct LanVideoPacing {
    private(set) var fps = 60
    private var lastAdmission: Double?
    private var lastPressure: Double?
    private var pressureSince: Double?
    private var clearSince: Double?

    // Return seconds until the latest retained sample can be retried.
    // Replacements do not move the deadline. At 60 Hz SCStream sets the pace.
    mutating func delay(now: Double, inFlight: Int) -> Double {
        if inFlight >= 3 { busy(now: now) }
        if inFlight > 1 { clearSince = nil }
        guard fps < 60, let lastAdmission else { return 0 }
        return max(0, lastAdmission + 1.0 / Double(fps) - now)
    }

    // Require pressure across several refreshes. Ignore bursts separated
    // by an idle desktop and duplicate observations at the same instant.
    mutating func busy(now: Double) {
        clearSince = nil
        defer { lastPressure = now }
        guard let lastPressure, now - lastPressure <= 0.120,
              let start = pressureSince else {
            pressureSince = now
            return
        }
        if now - start >= (fps == 60 ? 0.050 : 0.150) {
            fps = fps == 60 ? 30 : 20
            pressureSince = now
        }
    }

    // Only successful admissions count towards recovery. Timer wakeups
    // against a full encoder and a long gap between frames cannot promote.
    mutating func admitted(now: Double) {
        defer { lastAdmission = now }
        guard fps < 60 else { return }
        guard let previous = lastAdmission, now - previous <= 0.120,
              let start = clearSince else {
            clearSince = now
            return
        }
        if now - start >= 0.750 {
            fps = fps == 20 ? 30 : 60
            clearSince = nil
            pressureSince = nil
        }
    }
}
