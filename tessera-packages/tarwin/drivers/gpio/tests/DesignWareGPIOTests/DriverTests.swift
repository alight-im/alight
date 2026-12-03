import DesignWareGPIO
import DesignWareGPIOSimulation
import GPIOBus
import TarwinDeviceKit
import XCTest

final class DriverTests: XCTestCase {
  // MARK: Matching and starting

  func testProbeAcceptsTheControllerUnderEveryNameItGoesBy() async {
    let driver = Bench().driver
    let accepted: [([String: PropertyValue], DesignWareGPIORegisterLayout)] = [
      (["dt.compatible": .string("snps,dw-apb-gpio")], .standard),
      (["dt.compatible": .array([.string("vendor,soc-gpio"), .string("snps,dw-apb-gpio")])], .standard),
      (["dt.compatible": .string("apm,dw-apb-gpio")], .relocated),
      (["acpi.hid": .string("APMC0D07")], .standard),
      (["acpi.hid": .string("HISI0181")], .standard),
      (["acpi.hid": .string("APMC0D81")], .relocated),
      (["acpi.hid": .string("VEND0002"), "acpi.cid": .string("APMC0D07")], .standard),
      (["acpi.hid": .string("APMC0D81"), "acpi.cid": .string("APMC0D07")], .relocated),
    ]
    for (properties, layout) in accepted {
      guard case .accept = await driver.probe(node: Manager.node(properties)) else {
        return XCTFail("\(properties) was declined")
      }
      XCTAssertEqual(DesignWareGPIODriver.layout(of: properties), layout)
    }
    for properties: [String: PropertyValue] in [
      [:], ["dt.compatible": .string("snps,dw-apb-gpio-port")],
      ["dt.compatible": .string("snps,designware-i2c")], ["acpi.hid": .string("ARMH0061")],
      ["dt.compatible": .u64(4)],
    ] {
      guard case .decline = await driver.probe(node: Manager.node(properties)) else {
        return XCTFail("\(properties) was accepted")
      }
    }
    XCTAssertEqual(DesignWareGPIODriver.manifestEntry.familiesOffered, [GPIOFamily.familyName])
    // Every name the driver answers to is one the manifest matches.
    for (properties, _) in accepted {
      XCTAssertTrue(
        DesignWareGPIODriver.manifestEntry.matchDictionaries.contains {
          $0.matches(properties)
        }, "\(properties)")
    }
  }

  func testStartRegistersTheLinesSilencesFirmwaresInterruptsAndLeavesItsOutputsAlone() async throws {
    let bench = Bench(widths: [16, 8])
    bench.model.firmwareDrives(line: 2, high: true)
    bench.model.firmwareDrives(line: 35, high: false)
    bench.model.firmwareDrives(line: 36, high: true)
    bench.model.firmwareEnablesInterrupts(0b1_0000, debounce: 0b1_0000)
    bench.model.drive(line: 4, high: true)
    XCTAssertTrue(bench.model.interruptAsserted)
    try await bench.start().get()
    XCTAssertEqual(bench.manager.registered?.family, GPIOFamily.familyName)
    XCTAssertEqual(bench.manager.registered?.node.rawValue, 6)
    XCTAssertEqual(bench.environment.lines[0].bound?.port, Bench.port)
    XCTAssertEqual(bench.environment.lines[0].bound?.key, Bench.key)
    XCTAssertEqual(try bench.bus.lineCount, 40)
    XCTAssertNotNil(bench.manager.properties["gpio.lines"])
    // Nothing firmware left enabled is delivered to anybody.
    XCTAssertFalse(bench.model.interruptAsserted)
    XCTAssertEqual(bench.model.openLines, 0)
    XCTAssertEqual(bench.deliver(), 0)
    // What firmware drove is still driven, at the same level, without a glitch.
    for (line, level) in [(2, true), (35, false), (36, true)] {
      XCTAssertTrue(bench.model.isOutput(line: line))
      XCTAssertEqual(bench.model.level(line: line), level)
      XCTAssertEqual(bench.model.history(line: line), [level])
    }
    // And the driver knows them as outputs.
    try bench.line(2).write(high: false).get()
    XCTAssertFalse(bench.model.level(line: 2))
    try bench.line(35).write(high: true).get()
    XCTAssertTrue(bench.model.level(line: 35))
    XCTAssertTrue(bench.model.level(line: 36))
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertFalse(bench.driver.diagnostics(topic: "state").isEmpty)
  }

  func testStartFailsClosed() async throws {
    let wrongNode = Bench(properties: ["dt.compatible": .string("arm,pl061")])
    guard case .failure(.unsupported) = await wrongNode.start() else {
      return XCTFail("a node of another kind was started")
    }
    XCTAssertEqual(wrongNode.model.accesses, 0)
    let noSlot = Bench()
    noSlot.manager.hasSlot = false
    guard case .failure(.invalidRequest) = await noSlot.start() else {
      return XCTFail("started without a slot")
    }
    let undescribed = Bench()
    undescribed.environment.ports = .failure(.invalidRequest("firmware names no port"))
    guard case .failure(.invalidRequest) = await undescribed.start() else {
      return XCTFail("started without knowing the ports")
    }
    XCTAssertEqual(undescribed.model.accesses, 0)
    let gone = Bench()
    gone.model.remove()
    guard case .failure(.deviceRemoved) = await gone.start() else {
      return XCTFail("started on a controller that is gone")
    }
    XCTAssertNil(gone.environment.lines[0].bound)
    // Neither one interrupt for the port nor one for each of its lines.
    let odd = Bench(widths: [8], interrupts: 3)
    guard case .failure(.invalidRequest) = await odd.start() else {
      return XCTFail("started with interrupts that fit no build of the controller")
    }
    XCTAssertEqual(odd.model.accesses, 0)
    // The registers of the other arrangement do not fit a shorter block.
    let short = Bench(
      layout: .relocated, properties: ["dt.compatible": .string("snps,dw-apb-gpio")])
    guard case .failure(.invalidRequest) = await short.start() else {
      return XCTFail("started on a block too short for its registers")
    }
    XCTAssertEqual(short.model.accesses, 0)
    let refused = Bench()
    refused.manager.refuseRegistration = true
    guard case .failure = await refused.start() else {
      return XCTFail("started without its family")
    }
    XCTAssertEqual(refused.driver.diagnostics(topic: "state"), "")
    // A driver that failed to start can be started.
    refused.manager.refuseRegistration = false
    try await refused.start().get()
    guard case .failure(.invalidRequest) = await refused.start() else {
      return XCTFail("started twice")
    }
  }

  // MARK: Lines

  func testOutputsDriveAndInputsReadOnEveryPort() async throws {
    let bench = Bench(widths: [32, 4, 0, 9])
    try await bench.start().get()
    for number in [0, 31, 32, 35, 96, 104] {
      let line = try bench.line(number)
      XCTAssertFalse(try line.read().get())
      bench.model.drive(line: number, high: true)
      XCTAssertTrue(try line.read().get())
      guard case .failure(.invalidRequest) = line.write(high: true) else {
        return XCTFail("an input was written")
      }
      bench.model.drive(line: number, high: nil)
      // An output starts at the level asked for: no other level shows first.
      try line.configure(.output(high: true)).get()
      XCTAssertEqual(bench.model.history(line: number), [true])
      XCTAssertTrue(try line.read().get())
      try line.write(high: false).get()
      XCTAssertFalse(bench.model.level(line: number))
      // Asked again, it changes level and stays an output.
      try line.configure(.output(high: true)).get()
      XCTAssertEqual(bench.model.history(line: number), [true, false, true])
      try line.configure(.input).get()
      XCTAssertFalse(bench.model.isOutput(line: number))
      // What it last drove does not come back by itself.
      try line.configure(.output(high: false)).get()
      XCTAssertEqual(bench.model.history(line: number), [true, false, true, false])
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testLinesThatDoNotExistAreRefused() async throws {
    let bench = Bench(widths: [12, 4, 0, 9])
    try await bench.start().get()
    XCTAssertEqual(try bench.bus.lineCount, 105)
    let before = bench.model.accesses
    for number in [-1, 12, 31, 36, 63, 64, 70, 95, 105, 127, 128, 1 << 20, Int.max, Int.min] {
      let line = try bench.line(number)
      guard case .failure(.invalidRequest) = line.read(),
        case .failure(.invalidRequest) = line.configure(.output(high: true)),
        case .failure(.invalidRequest) = line.configure(.input),
        case .failure(.invalidRequest) = line.write(high: true),
        case .failure(.invalidRequest) = line.interrupt(trigger: .risingEdge),
        case .failure(.invalidRequest) = line.releaseInterrupt()
      else { return XCTFail("line \(number) was taken for one") }
    }
    XCTAssertEqual(bench.model.accesses, before)
  }

  func testRandomOperationsAgreeWithTheWiring() async throws {
    let widths = [32, 5, 17, 1]
    let bench = Bench(widths: widths)
    try await bench.start().get()
    let numbers = widths.enumerated().flatMap { port, width in (0..<width).map { port * 32 + $0 } }
    var random = Lehmer(state: 0x51ed_270b)
    var outputs = [Int: Bool]()  // The level driven, for outputs.
    var outside = [Int: Bool]()
    for _ in 0..<6000 {
      let number = numbers.randomElement(using: &random)!
      let line = try bench.line(number)
      switch Int.random(in: 0..<5, using: &random) {
      case 0:
        let high = Bool.random(using: &random)
        if outside[number] == nil || outside[number] == high {
          try line.configure(.output(high: high)).get()
          outputs[number] = high
        }
      case 1:
        try line.configure(.input).get()
        outputs[number] = nil
      case 2:
        let high = Bool.random(using: &random)
        if outputs[number] == nil {
          guard case .failure(.invalidRequest) = line.write(high: high) else {
            return XCTFail("an input was written")
          }
        } else if outside[number] == nil || outside[number] == high {
          try line.write(high: high).get()
          outputs[number] = high
        }
      case 3:
        let high: Bool? = Bool.random(using: &random) ? Bool.random(using: &random) : nil
        if outputs[number] == nil || high == nil || outputs[number] == high {
          bench.model.drive(line: number, high: high)
          outside[number] = high
        }
      default: break
      }
      for check in [number, numbers.randomElement(using: &random)!] {
        let expected = outputs[check] ?? outside[check] ?? false
        XCTAssertEqual(try bench.line(check).read().get(), expected)
        XCTAssertEqual(bench.model.isOutput(line: check), outputs[check] != nil)
      }
    }
    for check in numbers {
      XCTAssertEqual(try bench.line(check).read().get(), outputs[check] ?? outside[check] ?? false)
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  // MARK: Lifecycle

  func testSuspendSilencesLinesAndResumeRestoresEverythingAfterPowerLoss() async throws {
    for detects in [false, true] {
      let bench = Bench(widths: [16, 8], detectsBothEdges: detects)
      bench.model.firmwareEnablesInterrupts(0, debounce: 0b11_0000)
      try await bench.start().get()
      try bench.line(0).configure(.output(high: true)).get()
      try bench.line(1).configure(.output(high: false)).get()
      try bench.line(33).configure(.output(high: true)).get()
      let edge = try bench.watch(4, .fallingEdge)
      let level = try bench.watch(5, .levelHigh)
      let both = try bench.watch(6, .bothEdges)
      bench.model.drive(line: 4, high: true)
      bench.deliver()
      XCTAssertEqual(bench.keys, [])

      guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .on) else {
        return XCTFail("on was taken for a suspended state")
      }
      try await bench.driver.suspend(target: .off).get()
      // Outputs hold while there is power; nothing interrupts.
      XCTAssertTrue(bench.model.level(line: 0))
      bench.model.drive(line: 5, high: true)
      XCTAssertFalse(bench.model.interruptAsserted)
      guard case .failure(.invalidRequest) = try bench.line(0).write(high: false) else {
        return XCTFail("a suspended controller was written")
      }
      bench.model.drive(line: 5, high: false)

      bench.model.powerCycle()
      XCTAssertFalse(bench.model.isOutput(line: 0))
      try await bench.driver.resume().get()
      for (line, high) in [(0, true), (1, false), (33, true)] {
        XCTAssertTrue(bench.model.isOutput(line: line))
        XCTAssertEqual(bench.model.level(line: line), high)
      }
      XCTAssertEqual(bench.model.debounce, 0b11_0000)
      XCTAssertEqual(bench.deliver(), 0)
      XCTAssertEqual(bench.keys, [])
      // The interrupts work as before, with their triggers.
      bench.model.drive(line: 4, high: false)
      bench.model.drive(line: 5, high: true)
      bench.model.drive(line: 6, high: true)
      bench.deliver()
      XCTAssertEqual(Set(bench.keys), [4, 5, 6])
      XCTAssertEqual(edge.noteDelivery(), .pending)
      try edge.complete().get()
      XCTAssertEqual(both.noteDelivery(), .pending)
      try both.complete().get()
      XCTAssertEqual(level.noteDelivery(), .pending)
      bench.model.drive(line: 5, high: false)
      try level.complete().get()
      XCTAssertEqual(bench.deliver(), 0)
      bench.model.drive(line: 6, high: false)
      bench.deliver()
      XCTAssertEqual(bench.keys.count, 4)
      guard case .failure(.invalidRequest) = await bench.driver.resume() else {
        return XCTFail("resumed while running")
      }
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testEdgeWhileSuspendedWithPowerIsDeliveredOnceOnResume() async throws {
    for (trigger, detects) in [
      (GPIOTrigger.risingEdge, false), (.bothEdges, false), (.bothEdges, true),
    ] {
      let bench = Bench(detectsBothEdges: detects)
      try await bench.start().get()
      let source = try bench.watch(9, trigger)
      try await bench.driver.suspend(target: .standby).get()
      bench.model.drive(line: 9, high: true)
      XCTAssertEqual(bench.deliver(), 0)
      try await bench.driver.resume().get()
      bench.deliver()
      XCTAssertEqual(bench.keys, [9], "\(trigger), detected \(detects)")
      XCTAssertEqual(source.noteDelivery(), .pending)
      try source.complete().get()
      XCTAssertEqual(bench.deliver(), 0)
      XCTAssertEqual(bench.keys, [9])
      // And the line still tells its next edge.
      bench.model.drive(line: 9, high: false)
      bench.model.drive(line: 9, high: true)
      bench.deliver()
      XCTAssertEqual(bench.keys.count, 2)
    }
  }

  func testStopSilencesInterruptsKeepsOutputsAndEndsTheFamily() async throws {
    let bench = Bench()
    try await bench.start().get()
    let bus = try bench.bus
    try bench.line(0).configure(.output(high: true)).get()
    _ = try bench.watch(4, .levelHigh)
    try await bench.driver.stop(reason: .unbind).get()
    bench.model.drive(line: 4, high: true)
    XCTAssertFalse(bench.model.interruptAsserted)
    XCTAssertTrue(bench.model.level(line: 0))
    guard case .failure(.deviceRemoved) = bus.read(line: 0),
      case .failure(.deviceRemoved) = bus.write(line: 0, high: false),
      case .failure(.deviceRemoved) = bus.interrupt(line: 1, trigger: .risingEdge)
    else { return XCTFail("the family outlived its driver") }
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.driver.diagnostics(topic: "state"), "")
    XCTAssertEqual(bench.model.findings, [])
  }

  func testRemovalIsReportedAndNothingTouchesTheControllerAfterwards() async throws {
    let bench = Bench()
    try await bench.start().get()
    let bus = try bench.bus
    let source = try bench.watch(4, .risingEdge)
    bench.model.remove()
    guard case .failure(.deviceRemoved) = bus.read(line: 0) else {
      return XCTFail("a controller that is gone was read")
    }
    let before = bench.model.accesses
    guard case .failure(.deviceRemoved) = bus.configure(line: 1, .output(high: true)),
      case .failure(.deviceRemoved) = bus.releaseInterrupt(line: 4)
    else { return XCTFail("a controller that is gone was used") }
    _ = source.noteDelivery()
    guard case .failure(.deviceRemoved) = source.complete() else {
      return XCTFail("a line of a controller that is gone was completed")
    }
    bench.driver.interruptDelivered(key: Bench.key)
    XCTAssertEqual(bench.environment.lines[0].completions, 0)
    guard case .failure(.deviceRemoved) = await bench.driver.suspend(target: .off) else {
      return XCTFail("a controller that is gone was suspended")
    }
    try await bench.driver.stop(reason: .removed).get()
    XCTAssertEqual(bench.model.accesses, before)
  }

  func testPrepareForRemovalQuietsTheControllerAndEndsTheFamily() async throws {
    let bench = Bench()
    try await bench.start().get()
    let bus = try bench.bus
    _ = try bench.watch(4, .levelHigh)
    try await bench.driver.prepareForRemoval().get()
    bench.model.drive(line: 4, high: true)
    XCTAssertFalse(bench.model.interruptAsserted)
    guard case .failure(.deviceRemoved) = bus.read(line: 0) else {
      return XCTFail("a controller about to leave was read")
    }
    try await bench.driver.stop(reason: .removed).get()
  }

  func testLifecycleCallsBeforeStartAreRefused() async {
    let bench = Bench()
    guard case .failure(.invalidRequest) = await bench.driver.suspend(target: .off),
      case .failure(.invalidRequest) = await bench.driver.resume(),
      case .failure(.invalidRequest) = await bench.driver.prepareForRemoval()
    else { return XCTFail("a driver that was not started took a lifecycle call") }
    guard case .success = await bench.driver.stop(reason: .unbind) else {
      return XCTFail("stopping what never started failed")
    }
    bench.driver.interruptDelivered(key: Bench.key)
    XCTAssertEqual(bench.model.accesses, 0)
  }
}
