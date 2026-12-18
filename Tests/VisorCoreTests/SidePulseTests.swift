import XCTest
@testable import VisorCore

final class SidePulseTests: XCTestCase {
    func item(_ id: String, _ state: ActivityItem.State, color: String? = nil) -> ActivityItem {
        var i = ActivityItem(id: id, source: "t", title: id, state: state)
        i.color = color
        return i
    }

    func testLayoutGivesTwoLEDsAnItemWithGapsThenOne() {
        XCTAssertEqual(SidePulse.layout(count: 1, leds: 8), [nil, nil, nil, 0, 0, nil, nil, nil])
        XCTAssertEqual(SidePulse.layout(count: 2, leds: 8), [nil, 0, 0, nil, 1, 1, nil, nil])
        XCTAssertEqual(SidePulse.layout(count: 3, leds: 8), [0, 0, nil, 1, 1, nil, 2, 2])
        XCTAssertEqual(SidePulse.layout(count: 4, leds: 8), [0, nil, 1, nil, 2, nil, 3, nil])
        XCTAssertEqual(SidePulse.layout(count: 5, leds: 8), [nil, 0, 1, 2, 3, 4, nil, nil])
        XCTAssertEqual(SidePulse.layout(count: 9, leds: 8), [0, 1, 2, 3, 4, 5, 6, 7])
        XCTAssertEqual(SidePulse.layout(count: 1, leds: 2), [0, 0])
        XCTAssertEqual(SidePulse.layout(count: 2, leds: 2), [0, 1])
        XCTAssertEqual(SidePulse.layout(count: 0, leds: 2), [nil, nil])
    }

    func testEveryLitStateFitsTheDevicesLimitsAtEveryCount() {
        let states: [ActivityItem.State] = [.needsInput, .blocked, .running, .queued, .failed, .userAction]
        for leds in [2, 8] {
            for count in 1...9 {
                let items = (0..<count).map { item("i\($0)", states[$0 % states.count]) }
                let p = SidePulse.program(items: items, leds: leds, phase: 0.7)
                XCTAssertNotEqual(p, SidePulse.off, "\(count) on \(leds)")
                XCTAssertLessThanOrEqual(p.utf8.count, SidePulse.maxBytes)
                let lines = p.split(separator: "\n")
                XCTAssertLessThanOrEqual(lines.count, SidePulse.maxLines)
                XCTAssertEqual(lines.last, "repeat")
                XCTAssertGreaterThanOrEqual(lines.count, 4, "\(count) on \(leds): too few keyframes")
                for line in lines.dropLast() { XCTAssertTrue(line.hasSuffix("ms linear"), String(line)) }
            }
        }
    }

    func testNothingLitTurnsTheLEDsOff() {
        XCTAssertEqual(SidePulse.program(items: [], leds: 8), SidePulse.off)
        XCTAssertEqual(SidePulse.program(items: [item("w", .waiting), item("d", .done)], leds: 8), SidePulse.off)
    }

    func testAnItemsColorReplacesItsStatesColor() {
        let l = SidePulse.Light(item("c", .running, color: "#ff8000"))
        XCTAssertEqual(l.red, 1); XCTAssertEqual(l.green, 128.0 / 255); XCTAssertEqual(l.blue, 0)
        XCTAssertEqual(l.led, StateLook(item("c", .running)).led)
    }

    func testColorsLightAtFullSaturation() {
        let pale = SidePulse.Light.saturated(1, 0.75, 0.5)
        XCTAssertEqual(pale.0, 1); XCTAssertEqual(pale.1, 0.5, accuracy: 1e-9); XCTAssertEqual(pale.2, 0)
        XCTAssertTrue(SidePulse.Light.saturated(0.6, 0.6, 0.6) == (1, 1, 1))
        let run = SidePulse.Light(item("r", .running))
        XCTAssertTrue((run.red, run.green, run.blue) == (1, 1, 1), "running lights full white")
        for state in [ActivityItem.State.needsInput, .failed, .userAction] {
            let l = SidePulse.Light(item("s", state))
            XCTAssertEqual(max(l.red, l.green, l.blue), 1, accuracy: 1e-9, "\(state)")
            XCTAssertEqual(min(l.red, l.green, l.blue), 0, accuracy: 1e-9, "\(state)")
        }
    }

    func testAFailedItemLightsRedOnItsTwoLEDs() {
        let p = SidePulse.program(items: [item("f", .failed, color: "#ff0000")], leds: 8)
        let first = p.split(separator: "\n")[0].split(separator: " ")
        // Three unlit LEDs, then the item's two; the trailing unlit ones are left out.
        XCTAssertEqual(first.prefix(3), ["#000000", "#000000", "#000000"])
        // Both red only, near full: a steady LED dips 15% on the wave, a slot apart.
        for led in first[3...4] {
            XCTAssertTrue(led.hasSuffix("0000"), String(led))
            XCTAssertGreaterThan(Int(led.dropFirst().prefix(2), radix: 16)!, 0xd0)
        }
    }

    func testTheChaseIsAWaveSevenSpacingsLongMovingRight() {
        let running = StateLook(item("r", .running)).led
        func at(_ slot: Double, _ t: Double) -> Double { LEDWave.level(running, slot: slot, middle: 0, t: t) }
        // Crests seven spacings apart, gaps included, and full; troughs at 75%.
        XCTAssertEqual(at(0, 0), 1, accuracy: 1e-9)
        XCTAssertEqual(at(7, 0), 1, accuracy: 1e-9)
        XCTAssertEqual(at(3.5, 0), 0.75, accuracy: 1e-9)
        // It moves one spacing to the right every chase step.
        for t in stride(from: 0.0, to: 3.0, by: 0.17) {
            XCTAssertEqual(at(5, t + LEDWave.chaseStep), at(4, t), accuracy: 1e-9)
        }
        // Eased: neighbouring samples 25 ms apart differ by under 2%, so nothing snaps.
        for t in stride(from: 0.0, to: LEDWave.period, by: 0.025) {
            XCTAssertLessThan(abs(at(2, t + 0.025) - at(2, t)), 0.02)
            XCTAssertGreaterThanOrEqual(at(2, t), 0.75 - 1e-12)
        }
        // One period holds whole laps, so a period of keyframes loops without a jump.
        XCTAssertEqual(LEDWave.period, 7, accuracy: 1e-9)
        XCTAssertEqual(at(2, 0.123), at(2, 0.123 + LEDWave.period), accuracy: 1e-9)
        XCTAssertEqual(at(2, 0.123), at(2, 0.123 + LEDWave.devicePeriod), accuracy: 1e-9)
    }

    func testThePulseRisesHardDecaysSlowlyAndTravelsRight() {
        let asking = StateLook(item("a", .needsInput)).led, running = StateLook.marquee
        XCTAssertEqual(StateLook(item("b", .blocked)).led, asking)
        func at(_ slot: Double, _ t: Double) -> Double { LEDWave.level(asking, slot: slot, middle: 0, t: t) }
        // Full at the start of the period, later by 0.03 s a spacing to the right.
        XCTAssertEqual(at(3.5, LEDWave.pulseRise + 0.105), 1, accuracy: 1e-9)
        XCTAssertEqual(at(13.5, LEDWave.pulseRise + 0.405), 1, accuracy: 1e-9)
        XCTAssertEqual(LEDWave.pulse(slot: 13.5, t: LEDWave.pulseRise + 0.105), 0, accuracy: 1e-5)
        // Rises in 0.075 s; takes far longer to fall the same distance.
        XCTAssertEqual(LEDWave.pulse(slot: 0, t: LEDWave.pulseRise / 2), 0.5, accuracy: 1e-9)
        XCTAssertGreaterThan(LEDWave.pulse(slot: 0, t: LEDWave.pulseRise + 0.3), 0.5)
        XCTAssertLessThan(LEDWave.pulse(slot: 0, t: LEDWave.pulseRise + 1.4), 0.05)
        // Decays without easing in: the steepest fall is right after the peak.
        let d0 = LEDWave.pulse(slot: 0, t: 0.1) - LEDWave.pulse(slot: 0, t: 0.15)
        let d1 = LEDWave.pulse(slot: 0, t: 0.5) - LEDWave.pulse(slot: 0, t: 0.55)
        XCTAssertGreaterThan(d0, d1)
        // Gone by the next pulse, so the loop has no step; between pulses it is the chase.
        XCTAssertLessThan(LEDWave.pulse(slot: 0, t: LEDWave.period - 0.001), 1e-5)
        XCTAssertEqual(at(3, 4), LEDWave.level(running, slot: 3, middle: 0, t: 4), accuracy: 1e-3)
        // A SidePulse leaves the pulse off.
        XCTAssertEqual(LEDWave.level(asking, slot: 0, middle: 0, t: 0.075, flashes: false),
                       LEDWave.level(running, slot: 0, middle: 0, t: 0.075), accuracy: 1e-9)
    }

    func testASteadyLightKeepsItsShallowWave() {
        let failed = StateLook(item("f", .failed)).led
        XCTAssertEqual(LEDWave.level(failed, slot: 0, middle: 0, t: 0), 1, accuracy: 1e-9)
        XCTAssertEqual(LEDWave.level(failed, slot: 0, middle: 0, t: LEDWave.steadyPeriod / 2), 0.85, accuracy: 1e-9)
        XCTAssertEqual(LEDWave.level(failed, slot: 1, middle: 0, t: 0.5 + LEDWave.wavestep),
                       LEDWave.level(failed, slot: 0, middle: 0, t: 0.5), accuracy: 1e-9)
    }

    func testDeviceNames() {
        XCTAssertTrue(SidePulse.isDevice(volumeName: "SIDEPULSE"))
        XCTAssertTrue(SidePulse.isDevice(volumeName: "SidePulse Pro"))
        XCTAssertTrue(SidePulse.isDevice(volumeName: "PULSEDOT"))
        XCTAssertFalse(SidePulse.isDevice(volumeName: "Macintosh HD"))
        XCTAssertEqual(SidePulse.ledCount(volumeName: "SIDEPULSE"), 8)
        XCTAssertEqual(SidePulse.ledCount(volumeName: "PULSEDOT"), 2)
    }

    /// With `SIDEPULSE_DUMP=<dir>`, writes sample programs there for `scripts/sidepulse-sim.mjs`
    /// to run through the device's own parser.
    func testDumpSamplePrograms() throws {
        guard let dir = ProcessInfo.processInfo.environment["SIDEPULSE_DUMP"] else { return }
        let states: [ActivityItem.State] = [.needsInput, .blocked, .running, .queued, .failed, .userAction]
        for leds in [2, 8] {
            for count in 1...9 {
                let items = (0..<count).map { item("i\($0)", states[$0 % states.count]) }
                try SidePulse.program(items: items, leds: leds).write(toFile: "\(dir)/\(leds)-\(count).LED", atomically: true, encoding: .utf8)
            }
        }
        for s in states {
            try SidePulse.program(items: [item("s", s)], leds: 8).write(toFile: "\(dir)/state-\(s.rawValue).LED", atomically: true, encoding: .utf8)
        }
    }
}
