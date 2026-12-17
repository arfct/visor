import os

/// Unified-log categories under `com.artifact.visor`, read with
/// `log stream --predicate 'subsystem == "com.artifact.visor"'`.
enum Log {
    /// Clicks reaching the panel or the global monitor, and what they did.
    static let input = Logger(subsystem: "com.artifact.visor", category: "input")
    /// Each screen's measured notch.
    static let geometry = Logger(subsystem: "com.artifact.visor", category: "geometry")
    /// Main-thread work long enough to delay a click: opening the panel, and refreshes over 8 ms.
    static let timing = Logger(subsystem: "com.artifact.visor", category: "timing")
    /// Hiding the pointer over the notch, and what the window server answered.
    static let cursor = Logger(subsystem: "com.artifact.visor", category: "cursor")
}
