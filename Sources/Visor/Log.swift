import os

/// Unified-log categories under `com.artifact.visor`, read with
/// `log stream --predicate 'subsystem == "com.artifact.visor"'`.
enum Log {
    /// Clicks reaching the panel or the global monitor, and what they did.
    static let input = Logger(subsystem: "com.artifact.visor", category: "input")
    /// Each screen's measured notch.
    static let geometry = Logger(subsystem: "com.artifact.visor", category: "geometry")
}
