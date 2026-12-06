import PinctrlSingle
import PinctrlSingleSimulation
import PlatformServices
import TarwinDeviceKit
import XCTest

/// The `pinctrl-single` driver as DeviceKit runs it, against the register
/// model.
final class DriverTests: XCTestCase {
  /// 32-bit registers whose low three bits select the function; 7 is the
  /// function of a pin nothing uses.
  private func plain(off: UInt32? = 7) -> PinctrlSingleDescription {
    PinctrlSingleDescription(
      registerWidth: 32, functionMask: 0x7, functionOff: off,
      states: [
        state("uart0/default", 10, [(0x10, 0x1), (0x14, 0x101)]),
        state("uart0/sleep", 11, [(0x10, 0x2), (0x18, 0x3)]),
        state("spi0", 12, [(0x14, 0x4), (0x20, 0x4)]),
        state("unreferenced", nil, [(0x40, 0x5)]),
      ])
  }

  // MARK: Matching and starting

  func testProbeAcceptsBothNamesOfTheBinding() async {
    let driver = Bench(plain()).driver
    for properties: [String: PropertyValue] in [
      ["dt.compatible": .string("pinctrl-single")],
      ["dt.compatible": .array([.string("ti,am437-padconf"), .string("pinconf-single")])],
    ] {
      guard case .accept = await driver.probe(node: Manager.node(properties)) else {
        return XCTFail("\(properties) was declined")
      }
    }
    for properties: [String: PropertyValue] in [
      [:], ["dt.compatible": .string("arm,pl061")], ["acpi.hid": .string("pinctrl-single")],
    ] {
      guard case .decline = await driver.probe(node: Manager.node(properties)) else {
        return XCTFail("\(properties) was accepted")
      }
    }
    XCTAssertEqual(
      PinctrlSingleDriver.manifestEntry.familiesOffered, [PinControlFamily.familyName])
  }

  func testStartRegistersTheFamilyAndTouchesNoRegister() async throws {
    let bench = Bench(plain(), reset: 0xabcd_0005)
    try await bench.start().get()
    XCTAssertEqual(bench.manager.registered?.family, PinControlFamily.familyName)
    XCTAssertEqual(bench.manager.registered?.node.rawValue, 6)
    XCTAssertEqual(bench.model.accesses, 0)
    let pins = try bench.pins
    XCTAssertEqual(pins.pinCount, 64)
    XCTAssertEqual(pins.stateCount, 4)
    // What firmware left is what a pin has.
    XCTAssertEqual(try pins.multiplexer(pin: 9).get(), 5)
    XCTAssertNil(try pins.holder(pin: 9).get())
    XCTAssertEqual(bench.model.writes, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStartIsRefusedWithoutASlotOrWithADescriptionTheRegistersCannotHold() async throws {
    let noSlot = Bench(plain())
    noSlot.manager.hasSlot = false
    assertRefused(await noSlot.start())

    for description in [
      PinctrlSingleDescription(registerWidth: 24, functionMask: 0x7),
      PinctrlSingleDescription(registerWidth: 8, functionMask: 0x100),
      PinctrlSingleDescription(registerWidth: 32, functionMask: 0),
      PinctrlSingleDescription(registerWidth: 32, functionMask: 0x7, functionOff: 8),
      PinctrlSingleDescription(registerWidth: 32, functionMask: 0x7, bitPerMux: true),
    ] {
      let model = SimulatedPinctrlSingle(registers: 4, width: 32)
      let environment = Environment(model: model, description: description)
      let manager = Manager(properties: ["dt.compatible": .string("pinctrl-single")])
      let driver = PinctrlSingleDriver(environment: environment)
      assertUnsupported(await driver.start(context: DriverContext(backend: manager), restart: nil))
      XCTAssertNil(manager.registered)
      XCTAssertEqual(model.accesses, 0)
    }

    let refused = Bench(plain())
    refused.manager.refuseRegistration = true
    assertRefused(await refused.start())
    // The driver can be started again once the manager takes it.
    refused.manager.refuseRegistration = false
    try await refused.start().get()
  }

  func testStatesTheRegistersCannotHoldAreNotOfferedAndAreReported() async throws {
    var description = plain()
    description.states += [
      state("past-the-end", 20, [(0x100, 1)]),
      state("unaligned", 21, [(0x12, 1)]),
      state("empty", 22, []),
      state("same-handle", 10, [(0x30, 1)]),
      PinctrlSingleState(
        name: "bits", phandle: 23, entries: [PinctrlSingleEntry(offset: 0, value: 1, mask: 7)]),
      state("good", 24, [(0x30, 1)]),
    ]
    let bench = Bench(description)
    try await bench.start().get()
    let pins = try bench.pins
    XCTAssertEqual(pins.stateCount, 5)
    for handle: UInt32 in [20, 21, 22, 23] { assertRefused(pins.state(firmwareHandle: handle)) }
    XCTAssertEqual(try pins.describe(state: pins.state(firmwareHandle: 24).get()).get().name, "good")
    // The first state to have a handle keeps it.
    XCTAssertEqual(
      try pins.describe(state: pins.state(firmwareHandle: 10).get()).get().name, "uart0/default")
    let controller = try XCTUnwrap(try bench.pins as? PinctrlSingleController)
    XCTAssertEqual(controller.diagnostics.count, 5)
    for name in ["past-the-end", "unaligned", "empty", "same-handle", "bits"] {
      XCTAssertTrue(bench.manager.journal.lines.contains { $0.contains(name) }, name)
    }
  }

  // MARK: States

  func testDescribingAStateSaysWhatFirmwareCallsItAndWhichPinsItHolds() async throws {
    let bench = Bench(plain())
    try await bench.start().get()
    let pins = try bench.pins
    let sleep = try pins.state(firmwareHandle: 11).get()
    let description = try pins.describe(state: sleep).get()
    XCTAssertEqual(description.name, "uart0/sleep")
    XCTAssertEqual(description.firmwareHandle, 11)
    XCTAssertEqual(description.pins, [4, 6])
    XCTAssertTrue(description.configuration.isEmpty)
    var unreferenced = 0
    for index in 0..<pins.stateCount
    where try pins.describe(state: index).get().firmwareHandle == nil { unreferenced += 1 }
    XCTAssertEqual(unreferenced, 1)
    assertRefused(pins.describe(state: pins.stateCount))
    assertRefused(pins.describe(state: -1))
    assertRefused(pins.state(firmwareHandle: 99))
    assertRefused(pins.describe(pin: 64))
    assertRefused(pins.multiplexer(pin: -1))
    XCTAssertNotEqual(try pins.describe(pin: 3).get(), try pins.describe(pin: 4).get())
    XCTAssertEqual(bench.model.accesses, 0)
  }

  func testSelectingAStateWritesOnlyTheFunctionBitsOfItsPins() async throws {
    let bench = Bench(plain(), reset: 0xffff_fff8)
    try await bench.start().get()
    let pins = try bench.pins
    let uart = try pins.state(firmwareHandle: 10).get()
    try pins.select(state: uart, replacing: nil).get()
    // 0x101 names bits outside the function mask; they stay firmware's.
    XCTAssertEqual(bench.model.register(0x10), 0xffff_fff9)
    XCTAssertEqual(bench.model.register(0x14), 0xffff_fff9)
    XCTAssertEqual(bench.model.written, [0x10, 0x14])
    XCTAssertEqual(try pins.multiplexer(pin: 4).get(), 1)
    XCTAssertEqual(try pins.holder(pin: 4).get(), uart)
    XCTAssertEqual(try pins.holder(pin: 5).get(), uart)
    XCTAssertNil(try pins.holder(pin: 6).get())

    // Selecting it again changes nothing.
    let before = bench.model.accesses
    try pins.select(state: uart, replacing: nil).get()
    XCTAssertEqual(bench.model.accesses, before)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAPinHeldByOneStateIsRefusedToAnotherAndNothingIsWritten() async throws {
    let bench = Bench(plain())
    try await bench.start().get()
    let pins = try bench.pins
    let uart = try pins.state(firmwareHandle: 10).get()
    let spi = try pins.state(firmwareHandle: 12).get()
    try pins.select(state: uart, replacing: nil).get()
    let writes = bench.model.writes
    // spi0 wants pin 5, which uart0 holds, and pin 8, which is free.
    assertRefused(pins.select(state: spi, replacing: nil))
    XCTAssertEqual(bench.model.writes, writes)
    XCTAssertNil(try pins.holder(pin: 8).get())
    XCTAssertEqual(try pins.multiplexer(pin: 5).get(), 1)

    try pins.release(state: uart).get()
    try pins.select(state: spi, replacing: nil).get()
    XCTAssertEqual(try pins.multiplexer(pin: 5).get(), 4)
    XCTAssertEqual(try pins.holder(pin: 5).get(), spi)
  }

  func testReleasingAStateParksItsPinsAndFreesThem() async throws {
    let bench = Bench(plain(), reset: 0x100)
    try await bench.start().get()
    let pins = try bench.pins
    let uart = try pins.state(firmwareHandle: 10).get()
    assertRefused(pins.release(state: uart))
    try pins.select(state: uart, replacing: nil).get()
    try pins.release(state: uart).get()
    XCTAssertEqual(bench.model.register(0x10), 0x107)
    XCTAssertEqual(bench.model.register(0x14), 0x107)
    XCTAssertNil(try pins.holder(pin: 4).get())
    assertRefused(pins.release(state: uart))

    // A controller with no function for unused pins leaves them be.
    let other = Bench(plain(off: nil))
    try await other.start().get()
    let otherPins = try other.pins
    try otherPins.select(state: uart, replacing: nil).get()
    let writes = other.model.writes
    try otherPins.release(state: uart).get()
    XCTAssertEqual(other.model.writes, writes)
    XCTAssertEqual(other.model.register(0x10), 1)
    XCTAssertNil(try otherPins.holder(pin: 4).get())
  }

  func testReplacingAStateKeepsTheSharedPinsAndLetsTheOthersGo() async throws {
    let bench = Bench(plain())
    try await bench.start().get()
    let pins = try bench.pins
    let active = try pins.state(firmwareHandle: 10).get()
    let sleep = try pins.state(firmwareHandle: 11).get()
    // A state that is not selected cannot be replaced.
    assertRefused(pins.select(state: sleep, replacing: active))
    XCTAssertEqual(bench.model.accesses, 0)

    try pins.select(state: active, replacing: nil).get()
    assertRefused(pins.select(state: sleep, replacing: nil))
    try pins.select(state: sleep, replacing: active).get()
    XCTAssertEqual(bench.model.register(0x10), 2)  // shared: straight to the new function
    XCTAssertEqual(bench.model.register(0x14), 7)  // only the old state's: parked
    XCTAssertEqual(bench.model.register(0x18), 3)
    XCTAssertEqual(try pins.holder(pin: 4).get(), sleep)
    XCTAssertNil(try pins.holder(pin: 5).get())
    XCTAssertEqual(try pins.holder(pin: 6).get(), sleep)
    // The shared pin never passed through the parked function.
    XCTAssertEqual(bench.model.written.filter { $0 == 0x10 }.count, 2)
    assertRefused(pins.release(state: active))
    try pins.select(state: active, replacing: sleep).get()
    XCTAssertEqual(bench.model.register(0x18), 7)
    XCTAssertEqual(bench.model.register(0x14), 1)
  }

  func testBatchedStatesMoveTheirCombinedOwnershipInOneTransition() async throws {
    let description = PinctrlSingleDescription(
      registerWidth: 32, functionMask: 0x7, functionOff: 7,
      states: [
        state("tx", 1, [(0x10, 1)]),
        state("rx", 2, [(0x14, 2)]),
        state("sleep", 3, [(0x10, 3)]),
        state("other", 4, [(0x18, 4)]),
      ])
    let bench = Bench(description)
    try await bench.start().get()
    let pins = try bench.pins

    try pins.select(states: [0, 1], replacing: []).get()
    XCTAssertEqual(bench.model.written, [0x10, 0x14])
    XCTAssertEqual(try pins.holder(pin: 4).get(), 0)
    XCTAssertEqual(try pins.holder(pin: 5).get(), 1)

    // A batched target that overlaps itself is impossible ownership evidence,
    // not two ordered applications. Refusal happens before a register access.
    var overlapping = description
    overlapping.states.append(state("also-tx", 5, [(0x10, 4)]))
    let bad = Bench(overlapping)
    try await bad.start().get()
    let writesBeforeOverlap = bad.model.writes
    let badPins = try bad.pins
    assertRefused(badPins.select(states: [0, 4], replacing: []))
    XCTAssertEqual(bad.model.writes, writesBeforeOverlap)

    // One state of the new position shares pin 4 with the old position. It
    // moves directly to the sleep function while pin 5, present only in the
    // old position, is parked after ownership has moved.
    try pins.select(states: [2], replacing: [0, 1]).get()
    XCTAssertEqual(bench.model.register(0x10), 3)
    XCTAssertEqual(bench.model.register(0x14), 7)
    XCTAssertEqual(try pins.holder(pin: 4).get(), 2)
    XCTAssertNil(try pins.holder(pin: 5).get())

    // An empty target is the exact batched release of the whole previous
    // position; selecting the same empty position again is a no-op.
    try pins.select(states: [], replacing: [2]).get()
    XCTAssertEqual(bench.model.register(0x10), 7)
    XCTAssertNil(try pins.holder(pin: 4).get())
    let accesses = bench.model.accesses
    try pins.select(states: [], replacing: []).get()
    XCTAssertEqual(bench.model.accesses, accesses)
    XCTAssertEqual(bench.model.findings, [])
  }

  // MARK: GPIO ranges

  private func withGPIORanges(
    _ description: inout PinctrlSingleDescription,
    ranges: [PinctrlSingleGPIORange]? = nil
  ) -> PinctrlSingleDescription {
    description.gpioRanges = ranges ?? [
      PinctrlSingleGPIORange(
        handle: 30, nodeName: "gpio-a", pinBase: 4, pinCount: 3, gpioFunction: 5),
      PinctrlSingleGPIORange(
        handle: 31, nodeName: "gpio-overlap", pinBase: 5, pinCount: 2, gpioFunction: 6),
      PinctrlSingleGPIORange(
        handle: 32, nodeName: "gpio-broken", pinBase: 62, pinCount: 4, gpioFunction: 1),
    ]
    return description
  }

  func testGPIORequestMuxesThePinAndOwnsItUntilRelease() async throws {
    var description = plain()
    let bench = Bench(withGPIORanges(&description), reset: 0xffff_fff8)
    try await bench.start().get()
    let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)
    let pins = try bench.pins

    try gpio.requestGPIO(pin: 6).get()
    XCTAssertEqual(bench.model.register(0x18), 0xffff_fffd)
    XCTAssertEqual(try pins.multiplexer(pin: 6).get(), 5)
    XCTAssertNil(try pins.holder(pin: 6).get(), "a GPIO hold is not a selected state")
    let accesses = bench.model.accesses
    assertRefused(gpio.requestGPIO(pin: 6))
    XCTAssertEqual(bench.model.accesses, accesses, "a duplicate request is refused before hardware")
    assertUnsupported(pins.configure(pin: 6, PinConfiguration(bias: .pullUp)))
    XCTAssertEqual(bench.model.accesses, accesses)

    try gpio.releaseGPIO(pin: 6).get()
    XCTAssertEqual(bench.model.register(0x18), 0xffff_ffff)
    assertRefused(gpio.releaseGPIO(pin: 6))
    // The line can be requested again after release.
    try gpio.requestGPIO(pin: 6).get()
    XCTAssertEqual(try pins.multiplexer(pin: 6).get(), 5)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testGPIOAndStateOwnershipExcludeEachOtherAtomically() async throws {
    var description = plain()
    let bench = Bench(withGPIORanges(&description))
    try await bench.start().get()
    let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)
    let pins = try bench.pins
    let uart = try pins.state(firmwareHandle: 10).get()

    try gpio.requestGPIO(pin: 5).get()
    let writes = bench.model.writes
    assertRefused(pins.select(state: uart, replacing: nil))
    XCTAssertEqual(bench.model.writes, writes)
    XCTAssertNil(try pins.holder(pin: 4).get())
    assertRefused(gpio.releaseGPIO(pin: 4))
    try gpio.releaseGPIO(pin: 5).get()

    try pins.select(state: uart, replacing: nil).get()
    let selectedWrites = bench.model.writes
    assertRefused(gpio.requestGPIO(pin: 5))
    XCTAssertEqual(bench.model.writes, selectedWrites)
    XCTAssertEqual(try pins.multiplexer(pin: 5).get(), 1)
  }

  func testOverlappingGPIORangesUseFirmwareOrderAndBadRangesAreNotUsable() async throws {
    var description = plain()
    let bench = Bench(withGPIORanges(&description))
    try await bench.start().get()
    let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)

    try gpio.requestGPIO(pin: 5).get()
    XCTAssertEqual(try bench.pins.multiplexer(pin: 5).get(), 5, "the first range wins the overlap")
    assertRefused(gpio.requestGPIO(pin: 63))
    assertRefused(gpio.requestGPIO(pin: 8))
    let controller = try XCTUnwrap(try bench.pins as? PinctrlSingleController)
    XCTAssertTrue(controller.diagnostics.contains { $0.contains("gpio-broken") })
    XCTAssertEqual(controller.counters.gpioRequests, 1)
    XCTAssertEqual(controller.counters.refusedGPIORequests, 2)
  }

  func testGPIORequestOnOnePinPerRegisterUsesTheBindingsInPlaceValue() async throws {
    let description = PinctrlSingleDescription(
      registerWidth: 32, functionMask: 0x30, functionOff: 3,
      gpioRanges: [
        PinctrlSingleGPIORange(
          handle: 41, nodeName: "gpio", pinBase: 0, pinCount: 2, gpioFunction: 0x20),
        PinctrlSingleGPIORange(
          handle: 42, nodeName: "bad-function", pinBase: 2, pinCount: 1, gpioFunction: 0x04),
      ])
    let bench = Bench(description, registers: 3, reset: 0xcf)
    try await bench.start().get()
    let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)

    try gpio.requestGPIO(pin: 1).get()
    XCTAssertEqual(bench.model.register(4), 0xef)
    XCTAssertEqual(try bench.pins.multiplexer(pin: 1).get(), 2)
    try gpio.releaseGPIO(pin: 1).get()
    XCTAssertEqual(bench.model.register(4), 0xff)
    assertRefused(gpio.requestGPIO(pin: 2))
    let controller = try XCTUnwrap(try bench.pins as? PinctrlSingleController)
    XCTAssertTrue(controller.diagnostics.contains { $0.contains("bad-function") })
    XCTAssertEqual(bench.model.findings, [])
  }

  func testGPIORequestWithBitPerMuxChangesOnlyThatPinsField() async throws {
    let description = PinctrlSingleDescription(
      registerWidth: 32, functionMask: 0xf, functionOff: 0, bitPerMux: true,
      gpioRanges: [
        PinctrlSingleGPIORange(
          handle: 40, nodeName: "gpio", pinBase: 0, pinCount: 8, gpioFunction: 3)
      ])
    let bench = Bench(description, registers: 2, reset: 0x1122_3344)
    try await bench.start().get()
    let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)

    try gpio.requestGPIO(pin: 1).get()
    XCTAssertEqual(bench.model.register(0), 0x1122_3334)
    try gpio.releaseGPIO(pin: 1).get()
    XCTAssertEqual(bench.model.register(0), 0x1122_3304)
    assertRefused(gpio.requestGPIO(pin: 8))
    XCTAssertEqual(bench.model.findings, [])
  }

  func testNarrowRegistersAreReadAndWrittenAtTheirWidth() async throws {
    for width: UInt32 in [8, 16] {
      let bytes = width / 8
      let description = PinctrlSingleDescription(
        registerWidth: width, functionMask: 0x30, functionOff: 0,
        states: [state("a", 1, [(bytes * 3, 0x20), (bytes * 5, 0xff)])])
      let bench = Bench(description, registers: 8, reset: 0xff)
      try await bench.start().get()
      let pins = try bench.pins
      XCTAssertEqual(pins.pinCount, 8)
      try pins.select(state: 0, replacing: nil).get()
      XCTAssertEqual(bench.model.register(UInt64(bytes) * 3), 0xef)
      XCTAssertEqual(bench.model.register(UInt64(bytes) * 5), 0xff)
      XCTAssertEqual(try pins.multiplexer(pin: 3).get(), 2)
      try pins.release(state: 0).get()
      XCTAssertEqual(bench.model.register(UInt64(bytes) * 3), 0xcf)
      XCTAssertEqual(bench.model.findings, [], "\(width)")
    }
  }

  // MARK: Several pins in a register

  func testWithBitPerMuxEachFieldOfARegisterIsAPinOfItsOwn() async throws {
    let description = PinctrlSingleDescription(
      registerWidth: 32, functionMask: 0xf, functionOff: 0, bitPerMux: true,
      states: [
        PinctrlSingleState(
          name: "i2c", phandle: 1,
          entries: [PinctrlSingleEntry(offset: 4, value: 0x0000_2200, mask: 0x0000_ff00)]),
        PinctrlSingleState(
          name: "pwm", phandle: 2,
          entries: [PinctrlSingleEntry(offset: 4, value: 0x0003_0000, mask: 0x000f_0000)]),
        PinctrlSingleState(
          name: "clash", phandle: 3,
          entries: [PinctrlSingleEntry(offset: 4, value: 0x0000_0500, mask: 0x0000_0f00)]),
        PinctrlSingleState(
          name: "half", phandle: 4,
          entries: [PinctrlSingleEntry(offset: 4, value: 0x1, mask: 0x3)]),
        PinctrlSingleState(
          name: "no-mask", phandle: 5, entries: [PinctrlSingleEntry(offset: 4, value: 0x1)]),
      ])
    let bench = Bench(description, registers: 4, reset: 0x1111_1111)
    try await bench.start().get()
    let pins = try bench.pins
    XCTAssertEqual(pins.pinCount, 32)
    XCTAssertEqual(pins.stateCount, 3)
    let i2c = try pins.state(firmwareHandle: 1).get()
    let pwm = try pins.state(firmwareHandle: 2).get()
    let clash = try pins.state(firmwareHandle: 3).get()
    XCTAssertEqual(try pins.describe(state: i2c).get().pins, [10, 11])
    try pins.select(state: i2c, replacing: nil).get()
    try pins.select(state: pwm, replacing: nil).get()
    XCTAssertEqual(bench.model.register(4), 0x1113_2211)
    XCTAssertEqual(bench.model.register(0), 0x1111_1111)
    XCTAssertEqual(try pins.multiplexer(pin: 12).get(), 3)
    XCTAssertEqual(try pins.multiplexer(pin: 13).get(), 1)
    assertRefused(pins.select(state: clash, replacing: nil))
    try pins.release(state: i2c).get()
    XCTAssertEqual(bench.model.register(4), 0x1113_0011)
    try pins.select(state: clash, replacing: nil).get()
    XCTAssertEqual(bench.model.register(4), 0x1113_0511)
    // A register of several pins has no per-pin configuration.
    assertUnsupported(pins.configure(pin: 10, PinConfiguration(bias: .pullUp)))
    XCTAssertEqual(bench.model.findings, [])
  }

  // MARK: Configuration

  /// Bit 4 pulls up and bit 3 enables the pull (down when bit 4 is clear),
  /// bit 5 is the input's hysteresis, bits 6 and 7 the drive strength.
  private func configurable() -> PinctrlSingleDescription {
    var uart = state("uart", 1, [(0x0, 0x1), (0x4, 0x1)])
    uart.pullUp = PinctrlSingleSwitch(input: 0x18, enable: 0x18, disable: 0, mask: 0x18)
    uart.pullDown = PinctrlSingleSwitch(input: 0, enable: 0x08, disable: 0, mask: 0x18)
    uart.inputSchmitt = PinctrlSingleSwitch(input: 0x20, enable: 0x20, disable: 0, mask: 0x20)
    uart.driveStrength = PinctrlSingleField(value: 0x80, mask: 0xc0)
    var led = state("led", 2, [(0x8, 0x2)])
    led.pullDown = PinctrlSingleSwitch(input: 0, enable: 0x08, disable: 0, mask: 0x18)
    let bare = state("bare", 3, [(0xc, 0x3)])
    var both = state("both", 4, [(0x10, 0x3)])
    both.pullUp = PinctrlSingleSwitch(input: 0x18, enable: 0x18, disable: 0, mask: 0x18)
    both.pullDown = PinctrlSingleSwitch(input: 0x08, enable: 0x08, disable: 0, mask: 0x08)
    return PinctrlSingleDescription(
      registerWidth: 32, functionMask: 0x7, configurable: true, states: [uart, led, bare, both])
  }

  func testAStateCarriesItsConfigurationToItsPins() async throws {
    let bench = Bench(configurable(), reset: 0xf00, compatible: "pinconf-single")
    try await bench.start().get()
    let pins = try bench.pins
    // A state that pulls both ways is not offered.
    XCTAssertEqual(pins.stateCount, 3)
    let uart = try pins.state(firmwareHandle: 1).get()
    XCTAssertEqual(
      try pins.describe(state: uart).get().configuration,
      PinConfiguration(bias: .pullUp, inputSchmitt: true, driveStrength: 2))
    XCTAssertEqual(
      try pins.describe(state: pins.state(firmwareHandle: 2).get()).get().configuration,
      PinConfiguration(bias: PinBias.none))

    // A pin no state holds has no configuration to read.
    XCTAssertTrue(try pins.configuration(pin: 0).get().isEmpty)
    try pins.select(state: uart, replacing: nil).get()
    XCTAssertEqual(bench.model.register(0), 0xf00 | 0x80 | 0x20 | 0x18 | 0x1)
    XCTAssertEqual(bench.model.register(4), 0xf00 | 0x80 | 0x20 | 0x18 | 0x1)
    // One read and one write for each pin, function and configuration together.
    XCTAssertEqual(bench.model.written, [0, 4])
    XCTAssertEqual(
      try pins.configuration(pin: 1).get(),
      PinConfiguration(bias: .pullUp, inputSchmitt: true, driveStrength: 2))
  }

  func testAPinsConfigurationIsChangedMemberByMember() async throws {
    let bench = Bench(configurable(), compatible: "pinconf-single")
    try await bench.start().get()
    let pins = try bench.pins
    try pins.select(state: 0, replacing: nil).get()
    try pins.select(state: 1, replacing: nil).get()

    try pins.configure(pin: 0, PinConfiguration(bias: .pullDown)).get()
    XCTAssertEqual(
      try pins.configuration(pin: 0).get(),
      PinConfiguration(bias: .pullDown, inputSchmitt: true, driveStrength: 2))
    XCTAssertEqual(try pins.configuration(pin: 1).get().bias, .pullUp)
    XCTAssertEqual(try pins.multiplexer(pin: 0).get(), 1)

    try pins.configure(pin: 0, PinConfiguration(bias: PinBias.none, driveStrength: 3)).get()
    XCTAssertEqual(
      try pins.configuration(pin: 0).get(),
      PinConfiguration(bias: PinBias.none, inputSchmitt: true, driveStrength: 3))
    try pins.configure(pin: 0, PinConfiguration(inputSchmitt: false, driveStrength: 0)).get()
    XCTAssertEqual(bench.model.register(0), 0x1)

    // Nothing to change touches nothing.
    let before = bench.model.accesses
    try pins.configure(pin: 0, PinConfiguration()).get()
    XCTAssertEqual(bench.model.accesses, before)

    // What the pin's state does not say how to write is refused whole.
    let writes = bench.model.writes
    assertRefused(pins.configure(pin: 0, PinConfiguration(driveStrength: 4)))
    assertUnsupported(pins.configure(pin: 0, PinConfiguration(bias: .pullUp, slewRate: 1)))
    assertUnsupported(pins.configure(pin: 2, PinConfiguration(bias: .pullUp)))
    assertUnsupported(pins.configure(pin: 2, PinConfiguration(inputSchmitt: true)))
    assertUnsupported(pins.configure(pin: 5, PinConfiguration(bias: PinBias.none)))
    assertRefused(pins.configure(pin: 64, PinConfiguration(bias: PinBias.none)))
    XCTAssertEqual(bench.model.writes, writes)
    XCTAssertEqual(try pins.configuration(pin: 2).get(), PinConfiguration(bias: PinBias.none))
    try pins.configure(pin: 2, PinConfiguration(bias: .pullDown)).get()
    XCTAssertEqual(bench.model.register(8), 0x0a)

    // A state with nothing to say about configuration gives its pins none.
    try pins.select(state: 2, replacing: nil).get()
    XCTAssertTrue(try pins.configuration(pin: 3).get().isEmpty)
    assertUnsupported(pins.configure(pin: 3, PinConfiguration(bias: PinBias.none)))
  }

  func testAControllerThatIsNotConfigurableIgnoresWhatStatesSayAboutIt() async throws {
    var description = configurable()
    description.configurable = false
    let bench = Bench(description)
    try await bench.start().get()
    let pins = try bench.pins
    XCTAssertEqual(pins.stateCount, 4)
    XCTAssertTrue(try pins.describe(state: 0).get().configuration.isEmpty)
    try pins.select(state: 0, replacing: nil).get()
    XCTAssertEqual(bench.model.register(0), 0x1)
    assertUnsupported(pins.configure(pin: 0, PinConfiguration(bias: .pullUp)))
  }

  // MARK: Power and leaving

  func testAControllerTurnedOffGetsEveryRegisterBack() async throws {
    var description = plain()
    let bench = Bench(withGPIORanges(&description), registers: 16, reset: 0x40)
    bench.model.preset(0x3c, 0x1234_5675)
    try await bench.start().get()
    let pins = try bench.pins
    let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)
    let uart = try pins.state(firmwareHandle: 10).get()
    try pins.select(state: uart, replacing: nil).get()
    try gpio.requestGPIO(pin: 6).get()

    assertRefused(await bench.driver.suspend(target: .on))
    try await bench.driver.suspend(target: .off).get()
    assertRefused(pins.select(state: uart, replacing: nil))
    assertRefused(pins.multiplexer(pin: 4))
    assertRefused(gpio.requestGPIO(pin: 6))
    assertRefused(gpio.releaseGPIO(pin: 6))
    assertRefused(await bench.driver.suspend(target: .off))
    bench.model.losePower()
    try await bench.driver.resume().get()
    XCTAssertEqual(bench.model.register(0x10), 0x41)
    XCTAssertEqual(bench.model.register(0x14), 0x41)
    XCTAssertEqual(bench.model.register(0x18), 0x45)
    XCTAssertEqual(bench.model.register(0x00), 0x40)
    XCTAssertEqual(bench.model.register(0x3c), 0x1234_5675)
    // The states are as they were.
    XCTAssertEqual(try pins.holder(pin: 4).get(), uart)
    assertRefused(gpio.requestGPIO(pin: 6))
    try gpio.releaseGPIO(pin: 6).get()
    XCTAssertEqual(bench.model.register(0x18), 0x47)
    try pins.release(state: uart).get()
    XCTAssertEqual(bench.model.register(0x10), 0x47)
    assertRefused(await bench.driver.resume())
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAControllerThatKeepsItsContextIsNotTouchedBySuspendAndResume() async throws {
    let bench = Bench(plain())
    try await bench.start().get()
    let pins = try bench.pins
    try pins.select(state: 0, replacing: nil).get()
    let before = bench.model.accesses
    for target: NodePowerState in [.idle, .standby] {
      try await bench.driver.suspend(target: target).get()
      assertRefused(pins.release(state: 0))
      try await bench.driver.resume().get()
    }
    XCTAssertEqual(bench.model.accesses, before)
    XCTAssertEqual(try pins.holder(pin: 4).get(), 0)
  }

  func testStoppingLeavesThePinsAsTheyAreAndEndsTheFamily() async throws {
    let bench = Bench(plain())
    try await bench.start().get()
    let pins = try bench.pins
    try pins.select(state: 0, replacing: nil).get()
    let before = bench.model.accesses
    XCTAssertFalse(bench.driver.diagnostics(topic: "state").isEmpty)
    try await bench.driver.prepareForRemoval().get()
    XCTAssertEqual(pins.release(state: 0).failure, .deviceRemoved)
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.model.accesses, before)
    XCTAssertEqual(bench.model.register(0x10), 1)
    XCTAssertEqual(pins.multiplexer(pin: 4).failure, .deviceRemoved)
    XCTAssertEqual(bench.driver.diagnostics(topic: "state"), "")
    try await bench.driver.stop(reason: .unbind).get()
    assertRefused(await bench.driver.resume())

    // A driver started after it finds the pins where they were left.
    let next = PinctrlSingleDriver(environment: bench.environment)
    let manager = Manager(properties: ["dt.compatible": .string("pinctrl-single")])
    try await next.start(
      context: DriverContext(backend: manager), restart: RestartInfo(count: 1, lastFailure: "crashed", state: nil)
    ).get()
    XCTAssertEqual(bench.model.accesses, before)
    let again = try XCTUnwrap(manager.registered?.controller)
    XCTAssertEqual(try again.multiplexer(pin: 4).get(), 1)
    XCTAssertNil(try again.holder(pin: 4).get())
    try again.select(state: 0, replacing: nil).get()
  }

  func testAControllerThatIsGoneAnswersDeviceRemovedFromThenOn() async throws {
    let bench = Bench(plain())
    try await bench.start().get()
    let pins = try bench.pins
    bench.model.remove()
    XCTAssertEqual(pins.select(state: 0, replacing: nil).failure, .deviceRemoved)
    // Even what needs no register.
    XCTAssertEqual(pins.describe(state: 0).failure, .deviceRemoved)
    let suspended = await bench.driver.suspend(target: .off)
    XCTAssertEqual(suspended.failure, .deviceRemoved)
    try await bench.driver.stop(reason: .removed).get()
  }

  // MARK: Against a reference

  /// A seeded run of every operation, checked against registers and
  /// holders the test keeps by the binding's rules.
  func testARandomRunAgreesWithTheBindingsRules() async throws {
    var generator = SystemRandomNumberGenerator()
    let seed = UInt64.random(in: 0...UInt64.max, using: &generator)
    var random = SplitMix(seed: seed)
    let registers = 24
    let mask: UInt32 = 0x0f
    let off: UInt32 = 0x0f
    var states: [PinctrlSingleState] = []
    for index in 0..<16 {
      let count = Int(random.next() % 4) + 1
      var entries: [(UInt32, UInt32)] = []
      for _ in 0..<count {
        entries.append((UInt32(random.next() % UInt64(registers)) * 4, UInt32(truncatingIfNeeded: random.next())))
      }
      states.append(state("s\(index)", UInt32(index + 1), entries))
    }
    let gpioRanges = [
      PinctrlSingleGPIORange(
        handle: 100, nodeName: "gpio-a", pinBase: 2, pinCount: 7, gpioFunction: 4),
      PinctrlSingleGPIORange(
        handle: 101, nodeName: "gpio-overlap", pinBase: 6, pinCount: 5, gpioFunction: 5),
      PinctrlSingleGPIORange(
        handle: 102, nodeName: "gpio-b", pinBase: 16, pinCount: 5, gpioFunction: 2),
    ]
    let description = PinctrlSingleDescription(
      registerWidth: 32, functionMask: mask, functionOff: off, states: states,
      gpioRanges: gpioRanges)
    let bench = Bench(description, registers: registers, reset: 0xa5a5_a5a0)
    try await bench.start().get()
    let pins = try bench.pins
    let gpio = try XCTUnwrap(try bench.pins as? any PinGPIOController)

    var expected = [UInt32](repeating: 0xa5a5_a5a0, count: registers)
    // State indexes are nonnegative and -1 is the reference model's GPIO owner.
    var holders = [Int?](repeating: nil, count: registers)
    var selected = Set<Int>()
    let gpioOwner = -1
    var gpioFunctions = [Int: UInt32]()
    for range in gpioRanges {
      for offset in 0..<Int(range.pinCount) {
        let pin = Int(range.pinBase) + offset
        if gpioFunctions[pin] == nil { gpioFunctions[pin] = range.gpioFunction }
      }
    }
    func pinsOf(_ index: Int) -> [Int] { states[index].entries.map { Int($0.offset / 4) } }
    func park(_ pin: Int) { expected[pin] = expected[pin] & ~mask | off }

    for step in 0..<4000 {
      let index = Int(random.next() % 16)
      switch random.next() % 5 {
      case 0:
        let free = pinsOf(index).allSatisfy { holders[$0] == nil }
        let result = pins.select(state: index, replacing: nil)
        if selected.contains(index) || free {
          try result.get()
          if !selected.contains(index) {
            for entry in states[index].entries {
              let pin = Int(entry.offset / 4)
              expected[pin] = expected[pin] & ~mask | entry.value & mask
              holders[pin] = index
            }
            selected.insert(index)
          }
        } else {
          assertRefused(result)
        }
      case 1:
        let result = pins.release(state: index)
        if selected.contains(index) {
          try result.get()
          selected.remove(index)
          for pin in Set(pinsOf(index)) where holders[pin] == index {
            holders[pin] = nil
            park(pin)
          }
        } else {
          assertRefused(result)
        }
      case 2:
        let pin = Int(random.next() % UInt64(registers))
        let result = gpio.requestGPIO(pin: pin)
        if gpioFunctions[pin] != nil, holders[pin] == nil {
          try result.get()
          expected[pin] = expected[pin] & ~mask | gpioFunctions[pin]!
          holders[pin] = gpioOwner
        } else {
          assertRefused(result)
        }
      case 3:
        let pin = Int(random.next() % UInt64(registers))
        let result = gpio.releaseGPIO(pin: pin)
        if holders[pin] == gpioOwner {
          try result.get()
          holders[pin] = nil
          park(pin)
        } else {
          assertRefused(result)
        }
      default:
        let old = Int(random.next() % 16)
        let free = pinsOf(index).allSatisfy { holders[$0] == nil || holders[$0] == old }
        let result = pins.select(state: index, replacing: old)
        if !selected.contains(old) {
          assertRefused(result)
        } else if selected.contains(index) {
          try result.get()
        } else if free {
          try result.get()
          for entry in states[index].entries {
            let pin = Int(entry.offset / 4)
            expected[pin] = expected[pin] & ~mask | entry.value & mask
            holders[pin] = index
          }
          selected.insert(index)
          selected.remove(old)
          for pin in Set(pinsOf(old)) where holders[pin] == old {
            holders[pin] = nil
            park(pin)
          }
        } else {
          assertRefused(result)
        }
      }
      for pin in 0..<registers {
        let holder = try pins.holder(pin: pin).get()
        let owner = holders[pin]
        guard bench.model.register(UInt64(pin) * 4) == expected[pin],
          owner == gpioOwner ? holder == nil : holder == owner
        else { return XCTFail("seed \(seed), step \(step): pin \(pin) differs") }
      }
    }
    XCTAssertEqual(bench.model.findings, [], "seed \(seed)")
  }
}

struct SplitMix {
  var state: UInt64
  init(seed: UInt64) { state = seed }
  mutating func next() -> UInt64 {
    state &+= 0x9e37_79b9_7f4a_7c15
    var z = state
    z = (z ^ z >> 30) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ z >> 27) &* 0x94d0_49bb_1331_11eb
    return z ^ z >> 31
  }
}

extension Result {
  var failure: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
