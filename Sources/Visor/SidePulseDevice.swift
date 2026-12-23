import AppKit
import VisorCore

/// Settings' SidePulse switch: whether Visor drives a connected SidePulse. On unless turned off;
/// `-SidePulse NO` at launch overrides it.
enum SidePulseSetting {
    static let key = "SidePulse"
    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

/// Mirrors the notch's LEDs onto every SidePulse mounted under `/Volumes` (`SidePulse` in
/// VisorCore has the layout and the program). It writes `LEDS.LED` when what the strip shows
/// changes, touches `keepalive` once a minute because the MacBook Pro's SD reader powers the
/// card off after 3 idle minutes, and turns the LEDs off when Visor quits (or gets SIGTERM) or
/// the switch goes off.
/// `-SidePulsePath <dir>` at launch adds a folder to write to as if it were a device, and
/// `-SidePulseLEDs <n>` gives it a LED count other than 8.
final class SidePulseDevice {
    static let shared = SidePulseDevice()

    struct Device: Equatable {
        let root: URL
        let leds: Int
        var file: URL { root.appendingPathComponent("LEDS.LED") }
    }

    private(set) var devices: [Device] = []
    private var lights: [SidePulse.Light] = []
    /// What each device last showed, as its program from phase 0, so a refresh that changes
    /// nothing the device shows writes nothing.
    private var shown: [URL: String] = [:]
    private let queue = DispatchQueue(label: "com.artifact.visor.sidepulse")
    private var keepalive: Timer?
    private var terminate: DispatchSourceSignal?
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.scan() }
        }
        keepalive = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.touch() }
        // SIGTERM ends the process without `applicationWillTerminate`; turn the LEDs off first.
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in self?.stop(); exit(0) }
        source.resume()
        terminate = source
        scan()
    }

    /// Finds the devices: each volume whose name is a SidePulse's and that holds `LEDS.LED`.
    func scan() {
        var found: [Device] = []
        let volumes = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "/Volumes"),
                                                                     includingPropertiesForKeys: nil)) ?? []
        for v in volumes where SidePulse.isDevice(volumeName: v.lastPathComponent) {
            let d = Device(root: v, leds: SidePulse.ledCount(volumeName: v.lastPathComponent))
            if FileManager.default.fileExists(atPath: d.file.path) { found.append(d) }
        }
        if let path = UserDefaults.standard.string(forKey: "SidePulsePath"), !path.isEmpty {
            let n = UserDefaults.standard.integer(forKey: "SidePulseLEDs")
            found.append(Device(root: URL(fileURLWithPath: (path as NSString).expandingTildeInPath), leds: n > 0 ? n : 8))
        }
        guard found != devices else { return }
        let added = found.filter { !devices.contains($0) }
        devices = found
        shown = shown.filter { key, _ in found.contains { $0.root == key } }
        for d in added { NSLog("Visor: SidePulse at \(d.root.path), \(d.leds) LEDs") }
        push()
    }

    /// The items the notch lights, in the strip's order.
    func update(_ items: [ActivityItem]) {
        let next = items.filter { StateLook($0).led.isLit }.map(SidePulse.Light.init)
        guard next != lights else { return }
        lights = next
        push()
    }

    /// Re-reads the switch and LED motion, after Settings changes one.
    func settingChanged() { push() }

    /// Writes each device's program where it changed, starting at the beat's current phase so it
    /// runs in step with the notch (whose clock starts at media time 0).
    private func push() {
        let on = SidePulseSetting.isOn, motion = LEDWave.Motion.current
        let phase = CACurrentMediaTime().truncatingRemainder(dividingBy: LEDWave.period)
        for d in devices {
            let key = on ? SidePulse.program(lights, leds: d.leds, motion: motion) : SidePulse.off
            guard shown[d.root] != key else { continue }
            shown[d.root] = key
            write(on ? SidePulse.program(lights, leds: d.leds, phase: phase, motion: motion) : SidePulse.off, to: d)
        }
    }

    private func write(_ program: String, to d: Device) {
        queue.async { Self.write(program, to: d.file) }
    }

    /// Writes `program` and syncs it, so the device's controller reads it now rather than when
    /// macOS flushes the card.
    private static func write(_ program: String, to file: URL) {
        let fd = open(file.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { NSLog("Visor: SidePulse write to \(file.path) failed: \(String(cString: strerror(errno)))"); return }
        defer { close(fd) }
        let bytes = Array(program.utf8)
        let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        if n != bytes.count { NSLog("Visor: SidePulse wrote \(n) of \(bytes.count) bytes to \(file.path)") }
        fsync(fd)
    }

    private func touch() {
        let roots = devices.map(\.root)
        queue.async {
            for r in roots {
                let f = r.appendingPathComponent("keepalive")
                if !FileManager.default.createFile(atPath: f.path, contents: Data()) {
                    NSLog("Visor: SidePulse keepalive at \(f.path) failed")
                }
            }
        }
    }

    /// Turns every device's LEDs off before Visor quits.
    func stop() {
        let files = devices.map(\.file)
        queue.sync { files.forEach { Self.write(SidePulse.off, to: $0) } }
    }
}
