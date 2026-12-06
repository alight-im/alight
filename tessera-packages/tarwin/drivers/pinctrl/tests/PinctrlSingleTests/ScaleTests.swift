import PinctrlSingle
import PinctrlSingleSimulation
import PlatformServices
import TarwinDeviceKit
import XCTest

/// What each operation costs the controller, and that it does not cost
/// more as the controller has more pins and states. Register accesses are
/// asserted; times are printed.
final class ScaleTests: XCTestCase {
  private func measure(_ name: String, _ count: Int, _ body: () throws -> Void) rethrows {
    let clock = ContinuousClock()
    let start = clock.now
    try body()
    let elapsed = clock.now - start
    let nanoseconds =
      Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
    print("benchmark \(name): \(Int(nanoseconds / Double(count))) ns each over \(count)")
  }

  /// A controller of `pins` pins with a state for every four of them.
  private func description(pins: Int) -> PinctrlSingleDescription {
    let pull = PinctrlSingleSwitch(input: 0x18, enable: 0x18, disable: 0, mask: 0x18)
    var states = stride(from: 0, to: pins, by: 4).map { first in
      var one = state(
        "group\(first / 4)", UInt32(first / 4 + 1),
        (first..<first + 4).map { (UInt32($0) * 4, UInt32($0 % 7)) })
      one.pullUp = pull
      return one
    }
    // One more that wants a pin of the first group.
    states.append(state("overlap", UInt32(pins), [(0, 3)]))
    return PinctrlSingleDescription(
      registerWidth: 32, functionMask: 0x7, functionOff: 0x7, configurable: true, states: states,
      gpioRanges: [
        PinctrlSingleGPIORange(
          handle: 0xffff, nodeName: "gpio", pinBase: 0, pinCount: UInt32(pins), gpioFunction: 6)
      ])
  }

  func testStartingTouchesNoRegisterHoweverManyPinsThereAre() async throws {
    for pins in [8, 60_000] {
      let bench = Bench(description(pins: pins), registers: pins, compatible: "pinconf-single")
      let clock = ContinuousClock()
      let start = clock.now
      try await bench.start().get()
      print("benchmark start with \(pins) pins: \(clock.now - start)")
      XCTAssertEqual(bench.model.accesses, 0)
      XCTAssertEqual(try bench.pins.stateCount, pins / 4 + 1)
    }
  }

  func testAnOperationCostsTheSameOnTheLastStateOfManyPins() async throws {
    var costs: [[Int]] = []
    for pins in [8, 60_000] {
      let bench = Bench(description(pins: pins), registers: pins, compatible: "pinconf-single")
      try await bench.start().get()
      let controller = try bench.pins
      let last = controller.stateCount - 2
      let overlap = last + 1
      let pin = pins - 1
      // Everything else is selected first, so the last state is one of many held.
      for index in 0..<last { try controller.select(state: index, replacing: nil).get() }
      var cost: [Int] = []
      func run(_ name: String, _ body: () throws -> Void) throws {
        let before = bench.model.accesses
        try body()
        cost.append(bench.model.accesses - before)
        let rounds = 20_000
        try measure("\(name), \(pins) pins", rounds) { for _ in 0..<rounds { try body() } }
      }
      try run("find a state by its handle") {
        XCTAssertEqual(try controller.state(firmwareHandle: UInt32(last + 1)).get(), last)
      }
      try run("describe a state") { _ = try controller.describe(state: last).get() }
      try run("select and release") {
        try controller.select(state: last, replacing: nil).get()
        try controller.release(state: last).get()
      }
      try controller.select(state: last, replacing: nil).get()
      try run("select a state that is selected") {
        try controller.select(state: last, replacing: nil).get()
      }
      try run("holder of a pin") { XCTAssertEqual(try controller.holder(pin: pin).get(), last) }
      try run("function of a pin") { _ = try controller.multiplexer(pin: pin).get() }
      try run("configuration of a pin") { _ = try controller.configuration(pin: pin).get() }
      try run("configure a pin") {
        try controller.configure(pin: pin, PinConfiguration(bias: PinBias.none)).get()
      }
      try run("a refused selection") {
        // The first group holds the pin; nothing is read to find out.
        assertRefused(controller.select(state: overlap, replacing: nil))
      }
      costs.append(cost)
      XCTAssertEqual(bench.model.findings, [])
    }
    XCTAssertEqual(costs[0], costs[1])
    // A state of four pins: a read and a write each to select, and again to park.
    XCTAssertEqual(costs[0][2], 16)
    XCTAssertEqual(costs[0][0], 0)
    XCTAssertEqual(costs[0][1], 0)
    XCTAssertEqual(costs[0][4], 0)
    XCTAssertEqual(costs[0].last, 0)
  }

  func testGPIORequestAndReleaseCostStaysFlatHoweverManyPinsThereAre() async throws {
    var costs: [Int] = []
    for pins in [8, 60_000] {
      let bench = Bench(description(pins: pins), registers: pins, compatible: "pinconf-single")
      try await bench.start().get()
      let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)
      let pin = pins - 1
      let before = bench.model.accesses
      try gpio.requestGPIO(pin: pin).get()
      try gpio.releaseGPIO(pin: pin).get()
      costs.append(bench.model.accesses - before)
      try measure("GPIO request and release, \(pins) pins", 20_000) {
        for _ in 0..<20_000 {
          try gpio.requestGPIO(pin: pin).get()
          try gpio.releaseGPIO(pin: pin).get()
        }
      }
      XCTAssertEqual(bench.model.findings, [])
    }
    // One read and one write to mux, and one read and one write to park.
    XCTAssertEqual(costs, [4, 4])
  }

  func testATurnedOffControllerIsSavedAndRestoredInOnePassOverItsRegisters() async throws {
    for pins in [8, 60_000] {
      let bench = Bench(description(pins: pins), registers: pins, compatible: "pinconf-single")
      try await bench.start().get()
      try bench.pins.select(state: 0, replacing: nil).get()
      let before = bench.model.accesses
      let clock = ContinuousClock()
      let start = clock.now
      try await bench.driver.suspend(target: .off).get()
      XCTAssertEqual(bench.model.accesses - before, pins)
      bench.model.losePower()
      try await bench.driver.resume().get()
      print("benchmark suspend, power loss and resume with \(pins) pins: \(clock.now - start)")
      // One read of each register, and a write of each that had changed.
      XCTAssertLessThanOrEqual(bench.model.accesses - before, 3 * pins)
      XCTAssertEqual(bench.model.register(0), 0x18)
    }
  }

  func testReadingTheTreeIsOnePassOverIt() throws {
    typealias Node = SimulatedTreeNode
    for states in [2, 15_000] {
      var children: [SimulatedTreeNode] = []
      children.reserveCapacity(states)
      for index in 0..<states {
        let pinCells: [UInt32] = (0..<4).flatMap { [UInt32(index * 16 + $0 * 4), 1] }
        children.append(
          Node(
            "group\(index)",
            [
              ("phandle", Node.cells([UInt32(index + 1)])),
              ("pinctrl-single,pins", Node.cells(pinCells)),
            ]))
      }
      let blob = Node(
        "", [],
        [
          Node(
            "pinmux",
            [
              ("compatible", Node.strings(["pinctrl-single"])),
              ("pinctrl-single,register-width", Node.cells([32])),
              ("pinctrl-single,function-mask", Node.cells([7])),
            ], children)
        ]
      ).flattened()
      var read = 0
      try measure("read a tree of \(states) states, per state", states) {
        read = try pinctrlSingleDescription(deviceTree: blob, path: "/pinmux").get().states.count
      }
      XCTAssertEqual(read, states)
    }
  }
}
