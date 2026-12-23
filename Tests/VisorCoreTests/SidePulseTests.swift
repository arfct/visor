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
        // Both red only, and never below the shallow beat's low.
        for led in first[3...4] {
            XCTAssertTrue(led.hasSuffix("0000"), String(led))
            XCTAssertGreaterThan(Int(led.dropFirst().prefix(2), radix: 16)!, 0xa0)
        }
    }

    func testAttentionBeatsTwiceAsOftenAsTheRest() {
        func flares(_ led: StateLook.LED) -> [Int] {
            let v = (0..<200).map { LEDWave.level(led, slot: 0, t: Double($0) / 100) }
            return (0..<200).filter { v[$0] > 0.99 * led.peak && v[$0] > v[($0 + 199) % 200] && v[$0] >= v[($0 + 1) % 200] }
        }
        XCTAssertEqual(flares(StateLook.flashing), [11, 111])
        XCTAssertEqual(flares(StateLook.marquee), [28])
        XCTAssertEqual(flares(.steady(brightness: 1)), [18])
        XCTAssertEqual(flares(.steady(brightness: 0.4)), [18])
    }

    func testABeatDropsFlaresAndSettles() {
        for b in [LEDWave.attention, LEDWave.working, LEDWave.quiet] {
            XCTAssertEqual(b.level(0), b.low, accuracy: 1e-9)
            XCTAssertEqual(b.level(b.rise), b.high, accuracy: 1e-9)
            // The working beat is dropping toward its echo by then.
            if b.echo == 0 { XCTAssertEqual(b.level(b.rise + b.settle), b.rest + (b.high - b.rest) / M_E, accuracy: 0.02) }
            XCTAssertEqual(b.level(b.every - 1e-6), b.low, accuracy: 1e-4, "no step where it loops")
            XCTAssertEqual(b.level(0.3 - LEDWave.period), b.level(0.3), accuracy: 1e-9)
        }
    }

    func testWorkingBeatsAgainHalfwayAThirdAsStrong() {
        let b = LEDWave.working, half = b.every / 2
        XCTAssertEqual(b.level(half) - b.rest, (b.low - b.rest) / 3, accuracy: 1e-9)
        XCTAssertEqual(b.level(half - 1e-6), b.level(half), accuracy: 1e-4, "no step into the second beat")
        XCTAssertEqual(b.level(half + b.rise) - b.rest, (b.high - b.rest) / 3, accuracy: 1e-9)
        XCTAssertEqual(b.level(half + b.rise) - b.level(half), (b.high - b.low) / 3, accuracy: 1e-9)
    }

    func testLessMotionKeepsThePeakAndShrinksTheDips() {
        for led in [StateLook.flashing, StateLook.marquee, .steady(brightness: 1), .steady(brightness: 0.4)] {
            for t in stride(from: 0.0, to: LEDWave.period, by: 0.01) {
                let full = LEDWave.level(led, slot: 2, t: t)
                XCTAssertEqual(led.peak - LEDWave.level(led, slot: 2, t: t, motion: .subtle), (led.peak - full) / 3, accuracy: 1e-9)
                XCTAssertEqual(LEDWave.level(led, slot: 2, t: t, motion: .still), led.peak)
            }
        }
    }

    func testAverageIsTheFullBeatsMeanLevel() {
        XCTAssertEqual(LEDWave.average(StateLook.flashing), 0.53, accuracy: 0.005)
        XCTAssertEqual(LEDWave.average(StateLook.marquee), 0.566, accuracy: 0.005)
        XCTAssertEqual(LEDWave.average(.steady(brightness: 1)), 0.846, accuracy: 0.005)
        XCTAssertEqual(LEDWave.average(.steady(brightness: 0.4)), 0.4 * 0.846, accuracy: 0.005)
        XCTAssertEqual(LEDWave.average(.none), 0)
    }

    func testNoMotionHoldsTheColors() {
        let items = [item("r", .running), item("f", .failed, color: "#ff0000")]
        let p = SidePulse.program(items: items, leds: 8, phase: 0.7, motion: .still)
        XCTAssertEqual(p, "#000000 #ffffff #ffffff #000000 #ff0000 #ff0000\n")
        XCTAssertEqual(SidePulse.program(items: [], leds: 8, motion: .still), SidePulse.off)
    }

    func testTheBeatTravelsRight() {
        for led in [StateLook.flashing, StateLook.marquee, .steady(brightness: 1)] {
            for t in stride(from: 0.0, to: LEDWave.period, by: 0.13) {
                XCTAssertEqual(LEDWave.level(led, slot: 5, t: t + LEDWave.step), LEDWave.level(led, slot: 4, t: t), accuracy: 1e-9)
            }
        }
    }

    func testTheProgramKeepsEveryFlare() {
        // Up to four items (all eight LEDs' worth), an attention light still flares and drops twice.
        for count in 1...4 {
            let items = (0..<count).map { item("i\($0)", $0 == 0 ? .needsInput : .running) }
            let p = SidePulse.program(items: items, leds: 8)
            let slot = SidePulse.layout(count: count, leds: 8).firstIndex(of: 0)!
            var held = "", at = 0
            var keys: [(at: Int, red: Int)] = []
            for line in p.split(separator: "\n").dropLast() {
                let words = line.split(separator: " ")
                let colors = words.dropLast(2).map(String.init)
                if colors[0].contains(":") {
                    if let c = colors.first(where: { $0.hasPrefix("\(slot):") }) { held = String(c.dropFirst(2)) }
                } else { held = colors[slot] }
                at += Int(words[words.count - 2].dropLast(2))!
                keys.append((at, Int(held.dropFirst().prefix(2), radix: 16)!))
            }
            XCTAssertEqual(at, 2000)
            for half in [0..<1000, 1000..<2000] {
                let reds = keys.filter { half.contains($0.at % 2000) }.map(\.red)
                XCTAssertGreaterThan(reds.max() ?? 0, 0xc0, "\(count) items, \(half)")
                XCTAssertLessThan(reds.min() ?? 255, 0x60, "\(count) items, \(half)")
            }
        }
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
        for m in LEDWave.Motion.allCases {
            try SidePulse.program(items: [item("r", .running), item("n", .needsInput)], leds: 8, motion: m)
                .write(toFile: "\(dir)/motion-\(m.rawValue).LED", atomically: true, encoding: .utf8)
        }
        for s in states {
            try SidePulse.program(items: [item("s", s)], leds: 8).write(toFile: "\(dir)/state-\(s.rawValue).LED", atomically: true, encoding: .utf8)
        }
    }
}
