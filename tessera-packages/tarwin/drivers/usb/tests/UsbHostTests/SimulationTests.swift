import TarwinDeviceKit
import UsbHost
import UsbSimulation
import XCTest

/// The driver against the Swift register-level controller and device models
/// (DeviceKit.md section 20.3): the paths no emulator's device set reaches.
/// Every test ends by asking the model what the driver did that the xHCI
/// specification does not allow.
final class SimulationTests: XCTestCase {
  struct Bus {
    let model: SimulatedXHCI
    let controller: XHCIController
    var devices: [UInt8: UsbDeviceInfo] = [:]
    var completions: [UsbCompletion] = []
    var woke: [UInt8] = []
    var detachedSlots: [UInt8] = []
    var attachments = 0
    var refused: [(path: [UInt8], error: DriverError)] = []

    init(_ configuration: SimulatedXHCIConfiguration = SimulatedXHCIConfiguration(), _ plug: (SimulatedXHCI) -> Void = { _ in })
      throws
    {
      model = SimulatedXHCI(configuration: configuration)
      plug(model)
      controller = try XHCIController(registers: model, memory: model, delay: model)
      try settle()
    }
    /// Services the controller until the bus has nothing new to say.
    mutating func settle(rounds: Int = 6) throws {
      var quiet = 0
      for _ in 0..<64 where quiet < rounds {
        let (events, done) = try controller.service().get()
        completions += done
        quiet = events.isEmpty && done.isEmpty ? quiet + 1 : 0
        for event in events {
          switch event {
          case .attached(let info):
            devices[info.slot] = info
            attachments += 1
          case .detached(let slot):
            devices[slot] = nil
            detachedSlots.append(slot)
          case .wokeUp(let slot): woke.append(slot)
          case .refused(let path, let error): refused.append((path, error))
          }
        }
        model.advance(microseconds: 1000)
      }
    }
    func device(at path: [UInt8]) -> UsbDeviceInfo? { devices.values.first { $0.portPath.bytes == path } }
    mutating func take(tag: UInt64) -> UsbCompletion? {
      guard let index = completions.firstIndex(where: { $0.tag == tag }) else { return nil }
      return completions.remove(at: index)
    }
  }

  func testKeyboardOnRootPortEnumeratesAndReports() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    XCTAssertEqual(info.speed, .low)
    XCTAssertEqual(keyboard.configuration, 1)
    keyboard.press(4)
    try bus.controller.submit(slot: info.slot, endpoint: 0x81, .input(length: 8), stream: 0, tag: 7).get()
    try bus.settle()
    XCTAssertEqual(bus.take(tag: 7)?.data, [0, 0, 4, 0, 0, 0, 0, 0])
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(keyboard.protocolErrors, [])
  }

  func testARootPortRecoversFromOvercurrentWithoutUnplugging() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try Bus { $0.attach(keyboard, port: 1) }
    XCTAssertNotNil(bus.device(at: [1]))

    bus.model.setOvercurrent(port: 1, true)
    try bus.settle()
    XCTAssertNil(bus.device(at: [1]))
    XCTAssertEqual(bus.refused.filter { $0.path == [1] }.count, 1)
    let refusals = bus.refused.count
    try bus.settle()
    XCTAssertEqual(bus.refused.count, refusals)

    bus.model.setOvercurrent(port: 1, false)
    try bus.settle()
    let restored = try XCTUnwrap(bus.device(at: [1]))
    XCTAssertEqual(restored.speed, .low)
    XCTAssertEqual(keyboard.configuration, 1)
    keyboard.press(4)
    try bus.controller.submit(slot: restored.slot, endpoint: 0x81, .input(length: 8), tag: 8).get()
    try bus.settle()
    XCTAssertEqual(bus.take(tag: 8)?.data, [0, 0, 4, 0, 0, 0, 0, 0])
    XCTAssertEqual(bus.refused.count, refusals)
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(keyboard.protocolErrors, [])
  }

  func testARootPortOvercurrentPulseStillReenumeratesTheDevice() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try Bus { $0.attach(keyboard, port: 1) }
    let original = try XCTUnwrap(bus.device(at: [1]))
    let attachments = bus.attachments

    bus.model.setOvercurrent(port: 1, true)
    bus.model.setOvercurrent(port: 1, false)
    try bus.settle()

    XCTAssertTrue(bus.detachedSlots.contains(original.slot))
    XCTAssertEqual(bus.attachments, attachments + 1)
    XCTAssertNotNil(bus.device(at: [1]))
    XCTAssertEqual(bus.refused.map(\.path), [])
    XCTAssertEqual(bus.model.findings, [])
  }

  private func pattern(_ count: Int, seed: UInt8) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ Int(seed)) }
  }
  private func echo(_ bus: Bus, _ slot: UInt8, _ bytes: [UInt8], stream: UInt16 = 0) throws -> [UInt8] {
    let out = try bus.controller.transfer(slot: slot, endpoint: 0x01, .output(bytes), stream: stream).get()
    XCTAssertEqual(out.status, .completed)
    let back = try bus.controller.transfer(
      slot: slot, endpoint: 0x81, .input(length: bytes.count), stream: stream
    ).get()
    XCTAssertEqual(back.status, .completed)
    return back.data
  }

  // MARK: Hubs

  func testLowAndFullSpeedDevicesBelowAHighSpeedHubUseItsTransactionTranslator() throws {
    let hub = SimulatedHub(speed: .high, ports: 4)
    let keyboard = SimulatedKeyboard()
    let loopback = SimulatedLoopback(speed: .full)
    hub.attach(keyboard, port: 2)
    hub.attach(loopback, port: 3)
    var bus = try Bus { $0.attach(hub, port: 1) }
    XCTAssertTrue(try XCTUnwrap(bus.device(at: [1])).isHub)
    let keys = try XCTUnwrap(bus.device(at: [1, 2]))
    let data = try XCTUnwrap(bus.device(at: [1, 3]))
    XCTAssertEqual(keys.speed, .low)
    XCTAssertEqual(data.speed, .full)
    // The model addresses a device only through the translator the slot
    // context names, so data moving proves the context is right.
    XCTAssertEqual(try echo(bus, data.slot, pattern(200, seed: 3)), pattern(200, seed: 3))
    keyboard.press(9)
    try bus.controller.submit(slot: keys.slot, endpoint: 0x81, .input(length: 8), tag: 1).get()
    try bus.settle()
    XCTAssertEqual(bus.take(tag: 1)?.data, [0, 0, 9, 0, 0, 0, 0, 0])
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(hub.protocolErrors + keyboard.protocolErrors + loopback.protocolErrors, [])
  }

  func testAHighSpeedDeviceBelowAHighSpeedHubNeedsNoTranslator() throws {
    let hub = SimulatedHub(speed: .high, ports: 2)
    let loopback = SimulatedLoopback(speed: .high)
    hub.attach(loopback, port: 1)
    let bus = try Bus { $0.attach(hub, port: 2) }
    let data = try XCTUnwrap(bus.device(at: [2, 1]))
    XCTAssertEqual(data.speed, .high)
    XCTAssertEqual(try echo(bus, data.slot, pattern(3000, seed: 1)), pattern(3000, seed: 1))
    XCTAssertEqual(bus.model.findings, [])
  }

  func testAHubPortRecoversFromOvercurrentWithoutUnplugging() throws {
    let hub = SimulatedHub(speed: .high, ports: 2)
    let keyboard = SimulatedKeyboard()
    hub.attach(keyboard, port: 1)
    var bus = try Bus { $0.attach(hub, port: 1) }
    XCTAssertNotNil(bus.device(at: [1, 1]))

    hub.setOvercurrent(port: 1, true)
    try bus.settle()
    XCTAssertNil(bus.device(at: [1, 1]))
    XCTAssertEqual(bus.refused.filter { $0.path == [1, 1] }.count, 1)
    let refusals = bus.refused.count
    try bus.settle()
    XCTAssertEqual(bus.refused.count, refusals)

    hub.setOvercurrent(port: 1, false)
    try bus.settle()
    let restored = try XCTUnwrap(bus.device(at: [1, 1]))
    XCTAssertEqual(restored.speed, .low)
    XCTAssertEqual(keyboard.configuration, 1)
    keyboard.press(7)
    try bus.controller.submit(slot: restored.slot, endpoint: 0x81, .input(length: 8), tag: 9).get()
    try bus.settle()
    XCTAssertEqual(bus.take(tag: 9)?.data, [0, 0, 7, 0, 0, 0, 0, 0])
    XCTAssertEqual(bus.refused.count, refusals)
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(hub.protocolErrors + keyboard.protocolErrors, [])
  }

  func testAHubPortOvercurrentPulseStillReenumeratesTheDevice() throws {
    let hub = SimulatedHub(speed: .high, ports: 2)
    let keyboard = SimulatedKeyboard()
    hub.attach(keyboard, port: 1)
    var bus = try Bus { $0.attach(hub, port: 1) }
    let original = try XCTUnwrap(bus.device(at: [1, 1]))
    let attachments = bus.attachments

    hub.setOvercurrent(port: 1, true)
    hub.setOvercurrent(port: 1, false)
    try bus.settle()

    XCTAssertTrue(bus.detachedSlots.contains(original.slot))
    XCTAssertEqual(bus.attachments, attachments + 1)
    XCTAssertNotNil(bus.device(at: [1, 1]))
    XCTAssertEqual(bus.refused.map(\.path), [])
    XCTAssertEqual(bus.model.findings, [])
  }

  func testSuperSpeedHubsAreToldTheirDepthAndRouteToWhatIsBelow() throws {
    let outer = SimulatedHub(speed: .superSpeed, ports: 4)
    let inner = SimulatedHub(speed: .superSpeed, ports: 4)
    let near = SimulatedLoopback(speed: .superSpeed)
    let far = SimulatedLoopback(speed: .superSpeed)
    outer.attach(near, port: 4)
    outer.attach(inner, port: 2)
    inner.attach(far, port: 3)
    let bus = try Bus { $0.attach(outer, port: 3) }
    XCTAssertEqual(outer.depth, 0)
    XCTAssertEqual(inner.depth, 1)
    let nearInfo = try XCTUnwrap(bus.device(at: [3, 4]))
    let farInfo = try XCTUnwrap(bus.device(at: [3, 2, 3]))
    XCTAssertEqual(farInfo.speed, .superSpeed)
    // Each device answers on its own route and nobody else's.
    XCTAssertEqual(try echo(bus, nearInfo.slot, pattern(1500, seed: 5)), pattern(1500, seed: 5))
    XCTAssertEqual(try echo(bus, farInfo.slot, pattern(900, seed: 8)), pattern(900, seed: 8))
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(outer.protocolErrors + inner.protocolErrors + far.protocolErrors, [])
  }

  func testADeviceBelowASuperSpeedHubSleepsThroughTheHubsPortTimeouts() throws {
    let hub = SimulatedHub(speed: .superSpeed, ports: 2)
    let device = SimulatedLoopback(speed: .superSpeed)
    hub.attach(device, port: 1)
    let bus = try Bus { $0.attach(hub, port: 3) }
    let info = try XCTUnwrap(bus.device(at: [3, 1]))
    let power = try XCTUnwrap(bus.controller.linkPower(slot: info.slot))
    XCTAssertTrue(power.u1 || power.u2)
    // The device was told the exit latencies before its sleep states were
    // enabled (it refuses otherwise), and the hub port holds what makes
    // the link go to sleep.
    XCTAssertNotNil(device.exitLatencies)
    XCTAssertEqual(device.u1Enabled, power.u1)
    XCTAssertEqual(device.u2Enabled, power.u2)
    let held = hub.timeouts(port: 1)
    XCTAssertEqual(held.u1 != 0, power.u1)
    XCTAssertEqual(held.u2 != 0, power.u2)
    // Off again: the port stops initiating and the device stops accepting.
    let off = try bus.controller.setLinkPowerManagement(slot: info.slot, enabled: false).get()
    XCTAssertFalse(off.isEnabled)
    XCTAssertFalse(device.u1Enabled || device.u2Enabled)
    let after = hub.timeouts(port: 1)
    XCTAssertTrue(after.u1 == 0 && after.u2 == 0)
    XCTAssertEqual(try echo(bus, info.slot, pattern(64, seed: 2)), pattern(64, seed: 2))
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testAHubPortThatHoldsNoTimeoutsLeavesTheLinkAwake() throws {
    let hub = SimulatedHub(speed: .superSpeed, ports: 2)
    hub.holdsTimeouts = false
    let device = SimulatedLoopback(speed: .superSpeed)
    hub.attach(device, port: 2)
    let bus = try Bus { $0.attach(hub, port: 4) }
    let info = try XCTUnwrap(bus.device(at: [4, 2]))
    XCTAssertEqual(bus.controller.linkPower(slot: info.slot)?.isEnabled, false)
    XCTAssertFalse(device.u1Enabled || device.u2Enabled)
    XCTAssertEqual(bus.model.findings, [])
  }

  /// A high-speed device drawing nothing but its configuration's declared
  /// bus power, for power-budget tests.
  private func powerDevice(maxPower: UInt8, configuration value: UInt8 = 1) -> SimulatedUsbDevice {
    SimulatedUsbDevice(
      speed: .high,
      configurations: [
        SimulatedConfiguration(
          value: value, attributes: 0x80, maxPower: maxPower,
          interfaces: [SimulatedInterface(number: 0, classCode: 255, endpoints: [])])
      ])
  }

  func testABusPoweredHubBudgetsThePowerBelowIt() throws {
    let hub = SimulatedHub(speed: .high, ports: 3, selfPowered: false)
    // The hub configuration's own draw is 350 mA (the hub controller and
    // non-removable circuitry; external ports are not included in bMaxPower).
    // Its root-port budget is 500 mA, leaving 150 mA downstream.
    hub.configurations[0].maxPower = 175
    hub.controllerCurrent = 100
    let first = powerDevice(maxPower: 50)  // 100 mA
    // A 100 mA configuration numbered 1 and a 20 mA one numbered 2: the
    // lower-numbered one is preferred whenever it fits.
    let second = SimulatedUsbDevice(
      speed: .high,
      configurations: [
        SimulatedConfiguration(
          value: 1, attributes: 0x80, maxPower: 50,
          interfaces: [SimulatedInterface(number: 0, classCode: 255, endpoints: [])]),
        SimulatedConfiguration(
          value: 2, attributes: 0x80, maxPower: 10,
          interfaces: [SimulatedInterface(number: 0, classCode: 255, endpoints: [])]),
      ])
    let third = powerDevice(maxPower: 50)
    hub.attach(first, port: 1)
    hub.attach(second, port: 2)
    hub.attach(third, port: 3)
    var bus = try Bus { $0.attach(hub, port: 1) }

    XCTAssertNotNil(bus.device(at: [1, 1]))
    let secondInfo = try XCTUnwrap(bus.device(at: [1, 2]))
    XCTAssertEqual(second.configuration, 2, "the lower-power configuration was not chosen")
    XCTAssertEqual(secondInfo.configuration.configurationValue, 2)
    XCTAssertNil(bus.device(at: [1, 3]))
    XCTAssertEqual(bus.refused.map(\.path), [[1, 3]])
    XCTAssertEqual(
      bus.refused.first?.error, .unsupported("no configuration fits the port's power budget"))

    // Power is a live budget, not a one-time admission count: removing the
    // 100 mA device and plugging the refused one back in admits it now.
    hub.detach(port: 1)
    try bus.settle()
    XCTAssertNil(bus.device(at: [1, 1]))
    hub.detach(port: 3)
    try bus.settle()
    hub.attach(third, port: 3)
    try bus.settle()
    let thirdInfo = try XCTUnwrap(bus.device(at: [1, 3]))
    XCTAssertEqual(third.configuration, 1)
    XCTAssertEqual(thirdInfo.configuration.encodedMaxPower, 50)
    XCTAssertEqual(bus.model.findings, [])
  }

  func testPowerBelowNestedBusPoweredHubsIsChargedThroughEachOne() throws {
    let outer = SimulatedHub(speed: .high, ports: 4, selfPowered: false)
    // 198 mA for the hub itself leaves 302 mA of its root-port budget below it.
    outer.configurations[0].maxPower = 99
    let inner = SimulatedHub(speed: .high, ports: 1, selfPowered: false)
    // 2 mA for the inner hub leaves 98 mA of its one-unit upstream budget.
    inner.configurations[0].maxPower = 1
    let far = powerDevice(maxPower: 39)  // 78 mA
    inner.attach(far, port: 1)
    outer.attach(inner, port: 1)
    var bus = try Bus { $0.attach(outer, port: 1) }
    XCTAssertNotNil(bus.device(at: [1, 1, 1]))

    // The outer hub has 222 mA left once the inner hub and the device below
    // it are charged through it. Two further 100 mA devices fit; the third
    // would fit only if the grandchild's power were not charged through both hubs.
    let first = powerDevice(maxPower: 50)
    let second = powerDevice(maxPower: 50)
    let third = powerDevice(maxPower: 50)
    outer.attach(first, port: 2)
    outer.attach(second, port: 3)
    outer.attach(third, port: 4)
    try bus.settle()
    XCTAssertNotNil(bus.device(at: [1, 2]))
    XCTAssertNotNil(bus.device(at: [1, 3]))
    XCTAssertNil(bus.device(at: [1, 4]))
    XCTAssertEqual(bus.refused.map(\.path), [[1, 4]])
    XCTAssertEqual(bus.model.findings, [])
  }

  func testPowerBelowASelfPoweredHubDoesNotPassThroughItsBusPoweredParent() throws {
    let outer = SimulatedHub(speed: .high, ports: 4, selfPowered: false)
    // 200 mA for the outer hub itself leaves exactly 300 mA below it.
    outer.configurations[0].maxPower = 100
    let inner = SimulatedHub(speed: .high, ports: 1, selfPowered: true)
    let independent = powerDevice(maxPower: 125)  // 250 mA, supplied by the inner hub
    inner.attach(independent, port: 1)
    outer.attach(inner, port: 1)
    var bus = try Bus { $0.attach(outer, port: 1) }
    XCTAssertNotNil(bus.device(at: [1, 1, 1]))

    // All three remaining outer ports may take their unit load: the 250 mA
    // device below the self-powered hub is not part of the outer hub's budget.
    let devices = (0..<3).map { _ in powerDevice(maxPower: 50) }
    for (index, device) in devices.enumerated() { outer.attach(device, port: index + 2) }
    try bus.settle()
    XCTAssertNotNil(bus.device(at: [1, 2]))
    XCTAssertNotNil(bus.device(at: [1, 3]))
    XCTAssertNotNil(bus.device(at: [1, 4]))
    XCTAssertEqual(bus.refused.map(\.path), [])
    XCTAssertEqual(bus.model.findings, [])
  }

  func testUnpluggingAHubRetractsEverythingBelowIt() throws {
    let hub = SimulatedHub(speed: .high, ports: 4)
    let keyboard = SimulatedKeyboard()
    hub.attach(keyboard, port: 1)
    hub.attach(SimulatedLoopback(speed: .high), port: 4)
    var bus = try Bus { $0.attach(hub, port: 1) }
    let keys = try XCTUnwrap(bus.device(at: [1, 1]))
    XCTAssertEqual(bus.devices.count, 3)
    try bus.controller.submit(slot: keys.slot, endpoint: 0x81, .input(length: 8), tag: 4).get()
    bus.model.detach(port: 1)
    try bus.settle()
    XCTAssertTrue(bus.devices.isEmpty)
    XCTAssertEqual(bus.take(tag: 4)?.status, .deviceRemoved)
    // Plugged in again elsewhere, it all comes back.
    bus.model.attach(hub, port: 2)
    try bus.settle()
    XCTAssertEqual(Set(bus.devices.values.map(\.portPath.bytes)), [[2], [2, 1], [2, 4]])
    XCTAssertEqual(bus.model.findings, [])
  }

  func testADevicePluggedIntoAHubLaterIsFoundAndOneUnpluggedIsRetracted() throws {
    let hub = SimulatedHub(speed: .superSpeed, ports: 4)
    var bus = try Bus { $0.attach(hub, port: 3) }
    XCTAssertEqual(bus.devices.count, 1)
    hub.attach(SimulatedLoopback(speed: .superSpeed), port: 2)
    try bus.settle()
    let info = try XCTUnwrap(bus.device(at: [3, 2]))
    XCTAssertEqual(try echo(bus, info.slot, pattern(100, seed: 1)), pattern(100, seed: 1))
    hub.detach(port: 2)
    try bus.settle()
    XCTAssertNil(bus.device(at: [3, 2]))
    XCTAssertEqual(bus.devices.count, 1)
    XCTAssertEqual(bus.model.findings, [])
  }

  func testASuperSpeedLinkThatDidNotTrainIsBroughtUpByAWarmReset() throws {
    let device = SimulatedLoopback(speed: .superSpeed)
    let bus = try Bus {
      $0.setTrainingFails(port: 3, true)
      $0.attach(device, port: 3)
    }
    let info = try XCTUnwrap(bus.device(at: [3]))
    XCTAssertEqual(try echo(bus, info.slot, pattern(10, seed: 0)), pattern(10, seed: 0))
    XCTAssertEqual(bus.model.findings, [])
  }

  // MARK: Isochronous input

  private func capture(speed: UsbSpeed, hub: Bool = false) throws -> (Bus, UsbDeviceInfo, SimulatedLoopback) {
    let device = SimulatedLoopback(speed: speed)
    let bus = try Bus { $0.attach(device, port: speed.usesSuperSpeedEndpointCompanions ? 3 : 1) }
    let info = try XCTUnwrap(bus.devices.values.first)
    try bus.controller.setInterface(slot: info.slot, interface: 1, alternate: 1).get()
    return (bus, info, device)
  }

  func testIsochronousInputArrivesOnePacketPerServiceInterval() throws {
    for speed in [UsbSpeed.full, .high, .superSpeed] {
      var (bus, info, _) = try capture(speed: speed)
      try bus.controller.submitIsochronous(
        slot: info.slot, endpoint: 0x82, .input(length: 8 * 64), packetBytes: [Int](repeating: 64, count: 8),
        tag: 11
      ).get()
      let start = bus.model.clock.microseconds
      try bus.settle(rounds: 12)
      let done = try XCTUnwrap(bus.take(tag: 11), "\(speed)")
      XCTAssertEqual(done.status, .completed)
      XCTAssertEqual(done.packets.map(\.transferred), [Int](repeating: 64, count: 8))
      // The device counts bytes as it sends: nothing lost, nothing twice.
      XCTAssertEqual(done.data, (0..<512).map { UInt8(truncatingIfNeeded: $0) })
      // Eight intervals of one millisecond cannot be over sooner.
      XCTAssertGreaterThanOrEqual(bus.model.clock.microseconds - start, 8000)
      XCTAssertEqual(bus.model.findings, [], "\(speed)")
    }
  }

  func testAShortIsochronousPacketIsReportedWithWhatCame() throws {
    var (bus, info, device) = try capture(speed: .high)
    device.capturePacketBytes = 40
    try bus.controller.submitIsochronous(
      slot: info.slot, endpoint: 0x82, .input(length: 3 * 64), packetBytes: [64, 64, 64], tag: 12
    ).get()
    try bus.settle(rounds: 12)
    let done = try XCTUnwrap(bus.take(tag: 12))
    XCTAssertEqual(done.packets.map(\.transferred), [40, 40, 40])
    XCTAssertEqual(done.packets.map(\.status), [.completed, .completed, .completed])
    XCTAssertEqual(done.packets.map(\.offset), [0, 64, 128])
    XCTAssertEqual(Array(done.data[64..<104]), (40..<80).map { UInt8($0) })
    XCTAssertEqual(bus.model.findings, [])
  }

  func testMissedServiceIntervalsAreReportedPerPacket() throws {
    for named in [true, false] {
      var (bus, info, _) = try capture(speed: .high)
      bus.model.missedServiceNamesTransfer = named
      // The first two intervals pass before the controller gets to the ring.
      bus.model.missedServices[Int(info.slot) << 8 | 5] = 2
      try bus.controller.submitIsochronous(
        slot: info.slot, endpoint: 0x82, .input(length: 5 * 64), packetBytes: [Int](repeating: 64, count: 5),
        tag: 13
      ).get()
      try bus.settle(rounds: 12)
      let done = try XCTUnwrap(bus.take(tag: 13), "named \(named)")
      XCTAssertEqual(done.packets.map(\.status), [.missed, .missed, .completed, .completed, .completed])
      XCTAssertEqual(done.packets.map(\.transferred), [0, 0, 64, 64, 64])
      XCTAssertEqual(done.transferred, 192)
      // What did arrive sits where its packet belongs.
      XCTAssertEqual(Array(done.data[128..<320]), (0..<192).map { UInt8($0) })
      XCTAssertEqual(bus.model.findings, [])
    }
  }

  func testIsochronousOutputReachesTheDeviceInOrder() throws {
    var (bus, info, device) = try capture(speed: .full)
    let data = pattern(4 * 48, seed: 9)
    try bus.controller.submitIsochronous(
      slot: info.slot, endpoint: 0x02, .output(data), packetBytes: [48, 48, 48, 48], tag: 14
    ).get()
    try bus.settle(rounds: 12)
    XCTAssertEqual(bus.take(tag: 14)?.status, .completed)
    XCTAssertEqual(device.played.flatMap { $0 }, data)
    XCTAssertEqual(device.played.count, 4)
    XCTAssertEqual(bus.model.findings, [])
  }

  func testEnumerationChoosesTheNextConfigurationWhenBandwidthWillNotAdmitTheFirst() throws {
    var configuration = SimulatedXHCIConfiguration()
    configuration.highSpeedPeriodicBytes = 20
    // Configuration 1's isochronous endpoint needs 24 bytes each microframe
    // once its interval is accounted for. Configuration 2's sparse interrupt
    // endpoint fits in the controller's 20-byte periodic budget.
    let wide = SimulatedEndpoint(address: 0x82, attributes: 0x05, maxPacket: 192, interval: 4)
    let narrow = SimulatedEndpoint(address: 0x81, attributes: 0x03, maxPacket: 8, interval: 10)
    let device = SimulatedUsbDevice(
      speed: .high,
      configurations: [
        SimulatedConfiguration(
          value: 1, attributes: 0x80, maxPower: 50,
          interfaces: [SimulatedInterface(number: 0, classCode: 255, endpoints: [wide])]),
        SimulatedConfiguration(
          value: 2, attributes: 0x80, maxPower: 50,
          interfaces: [SimulatedInterface(number: 0, classCode: 255, endpoints: [narrow])]),
      ])
    let bus = try Bus(configuration) { $0.attach(device, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    XCTAssertEqual(device.configuration, 2)
    XCTAssertEqual(info.configuration.configurationValue, 2)
    XCTAssertEqual(bus.refused.map(\.path), [])
    XCTAssertEqual(bus.model.findings, [])
  }

  func testAnInterfaceTheControllerHasNoBandwidthForStaysInItsSetting() throws {
    var configuration = SimulatedXHCIConfiguration()
    configuration.highSpeedPeriodicBytes = 20
    let device = SimulatedLoopback(speed: .high)
    let bus = try Bus(configuration) { $0.attach(device, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    XCTAssertThrowsError(try bus.controller.setInterface(slot: info.slot, interface: 1, alternate: 1).get())
    XCTAssertEqual(bus.controller.alternateSetting(slot: info.slot, interface: 1), 0)
    XCTAssertEqual(device.alternates[1] ?? 0, 0)
    XCTAssertThrowsError(
      try bus.controller.submitIsochronous(
        slot: info.slot, endpoint: 0x82, .input(length: 64), packetBytes: [64], tag: 1
      ).get())
    // The rest of the device is untouched.
    XCTAssertEqual(try echo(bus, info.slot, pattern(700, seed: 4)), pattern(700, seed: 4))
    XCTAssertEqual(bus.model.findings, [])
  }

  // MARK: USB 2 link power management

  func testAUsb2DeviceWithLpmSleepsInL1AndWakesForATransfer() throws {
    let device = SimulatedLoopback(speed: .high, lpm: true)
    let bus = try Bus { $0.attach(device, port: 2) }
    let info = try XCTUnwrap(bus.device(at: [2]))
    XCTAssertEqual(bus.controller.linkPower(slot: info.slot)?.l1, true)
    // Idle long enough, the port puts the link to sleep by itself.
    bus.model.advance(microseconds: 50_000)
    XCTAssertEqual(bus.model.linkState(port: 2), 2)
    XCTAssertEqual(try echo(bus, info.slot, pattern(300, seed: 6)), pattern(300, seed: 6))
    XCTAssertEqual(bus.model.linkState(port: 2), 0)
    // Switched off, the link is brought back and stays awake.
    bus.model.advance(microseconds: 50_000)
    XCTAssertEqual(bus.model.linkState(port: 2), 2)
    XCTAssertEqual(try bus.controller.setLinkPowerManagement(slot: info.slot, enabled: false).get().l1, false)
    bus.model.advance(microseconds: 50_000)
    XCTAssertEqual(bus.model.linkState(port: 2), 0)
    XCTAssertEqual(try bus.controller.setLinkPowerManagement(slot: info.slot, enabled: true).get().l1, true)
    bus.model.advance(microseconds: 50_000)
    XCTAssertEqual(bus.model.linkState(port: 2), 2)
    XCTAssertEqual(bus.model.findings, [])
  }

  func testL1StaysOffWhereThePortTheDeviceOrThePathCannotDoIt() throws {
    // A port without hardware LPM.
    var configuration = SimulatedXHCIConfiguration()
    configuration.hardwareLPM = false
    var bus = try Bus(configuration) { $0.attach(SimulatedLoopback(speed: .high, lpm: true), port: 1) }
    XCTAssertEqual(bus.controller.linkPower(slot: try XCTUnwrap(bus.device(at: [1])).slot)?.l1, false)
    // A device that does not declare it.
    bus = try Bus { $0.attach(SimulatedLoopback(speed: .high), port: 1) }
    XCTAssertEqual(bus.controller.linkPower(slot: try XCTUnwrap(bus.device(at: [1])).slot)?.l1, false)
    bus.model.advance(microseconds: 50_000)
    XCTAssertEqual(bus.model.linkState(port: 1), 0)
    // A device below a hub: the root port's link is the hub's.
    let hub = SimulatedHub(speed: .high, ports: 2)
    hub.attach(SimulatedLoopback(speed: .high, lpm: true), port: 1)
    bus = try Bus { $0.attach(hub, port: 1) }
    XCTAssertEqual(bus.controller.linkPower(slot: try XCTUnwrap(bus.device(at: [1, 1])).slot)?.l1, false)
    XCTAssertEqual(bus.model.findings, [])
  }

  func testASuperSpeedDeviceOnARootPortSleepsInU1AndU2() throws {
    let device = SimulatedLoopback(speed: .superSpeed)
    let bus = try Bus { $0.attach(device, port: 4) }
    let info = try XCTUnwrap(bus.device(at: [4]))
    let power = try XCTUnwrap(bus.controller.linkPower(slot: info.slot))
    XCTAssertTrue(power.u1 && power.u2)
    bus.model.advance(microseconds: 200_000)
    XCTAssertEqual(bus.model.linkState(port: 4), 2)
    XCTAssertEqual(try echo(bus, info.slot, pattern(2048, seed: 6)), pattern(2048, seed: 6))
    XCTAssertEqual(bus.model.linkState(port: 4), 0)
    XCTAssertEqual(bus.model.findings, [])
  }

  // MARK: Suspend and wakeup

  func testAKeyboardBelowAHubWakesItselfThroughTheHub() throws {
    for speed in [UsbSpeed.high, .full] {
      let hub = SimulatedHub(speed: speed, ports: 2)
      let keyboard = SimulatedKeyboard()
      hub.attach(keyboard, port: 2)
      var bus = try Bus { $0.attach(hub, port: 1) }
      let keys = try XCTUnwrap(bus.device(at: [1, 2]))
      XCTAssertEqual(try bus.controller.suspend(slot: keys.slot, remoteWakeup: true).get(), true)
      XCTAssertTrue(keyboard.suspended && keyboard.remoteWakeArmed)
      try bus.settle()
      XCTAssertEqual(bus.woke, [])
      keyboard.press(7)
      try bus.settle()
      XCTAssertEqual(bus.woke, [keys.slot])
      XCTAssertFalse(keyboard.suspended)
      try bus.controller.submit(slot: keys.slot, endpoint: 0x81, .input(length: 8), tag: 2).get()
      try bus.settle()
      XCTAssertEqual(bus.take(tag: 2)?.data, [0, 0, 7, 0, 0, 0, 0, 0])
      XCTAssertEqual(bus.model.findings, [])
    }
  }

  func testADeviceBelowASuperSpeedHubSuspendsAndIsResumedByTheHost() throws {
    let hub = SimulatedHub(speed: .superSpeed, ports: 2)
    let device = SimulatedLoopback(speed: .superSpeed)
    hub.attach(device, port: 1)
    var bus = try Bus { $0.attach(hub, port: 3) }
    let info = try XCTUnwrap(bus.device(at: [3, 1]))
    _ = try bus.controller.suspend(slot: info.slot, remoteWakeup: false).get()
    XCTAssertTrue(device.suspended)
    XCTAssertEqual(bus.controller.isSuspended(slot: info.slot), true)
    try bus.controller.resume(slot: info.slot).get()
    XCTAssertFalse(device.suspended)
    try bus.settle()
    XCTAssertEqual(bus.woke, [])
    XCTAssertEqual(try echo(bus, info.slot, pattern(77, seed: 1)), pattern(77, seed: 1))
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(device.protocolErrors, [])
  }

  func testADeviceUnpluggedWhileItsPortIsLookedAtIsFoundWhenPluggedAgain() throws {
    // A port raises an event only when its change bits go from none to
    // some, so a change landing between the driver's read of the port and
    // its acknowledgement raises none.
    for early in [true, false] {
      var bus = try Bus { _ in }
      let keyboard = SimulatedKeyboard()
      bus.model.attach(keyboard, port: 1)
      var reads = 0
      let model = bus.model
      var status: UInt64?
      model.tamperRegister = { offset, value in
        // The port's status is the first register showing a connect change.
        if status == nil, value & 1 << 17 != 0, value & 1 != 0 { status = offset }
        guard offset == status else { return value }
        reads += 1
        if reads == (early ? 1 : 2) { model.detach(port: 1) }
        return value
      }
      try bus.settle()
      XCTAssertTrue(bus.devices.isEmpty, "\(bus.devices)")
      model.tamperRegister = nil
      bus.model.attach(keyboard, port: 1)
      try bus.settle()
      XCTAssertEqual(bus.devices.values.map(\.portPath.bytes), [[1]])
      bus.model.detach(port: 1)
      try bus.settle()
      XCTAssertTrue(bus.devices.isEmpty)
      XCTAssertEqual(bus.model.findings, [])
    }
  }

  func testAControllerThatStopsOnItsOwnIsReportedDead() throws {
    var bus = try Bus { $0.attach(SimulatedKeyboard(), port: 1) }
    XCTAssertEqual(bus.devices.count, 1)
    bus.model.losePower()
    XCTAssertThrowsError(try bus.controller.service().get())
  }

  func testAControllerThatLosesPowerInSleepFindsHubsAndDevicesAgain() throws {
    let hub = SimulatedHub(speed: .high, ports: 2, selfPowered: false)
    // 200 mA for the hub itself leaves 300 mA below it. The two 100 mA
    // devices fit only when a controller restart does not charge them twice.
    hub.configurations[0].maxPower = 100
    hub.attach(powerDevice(maxPower: 50), port: 1)
    hub.attach(powerDevice(maxPower: 50), port: 2)
    var bus = try Bus {
      $0.attach(hub, port: 1)
      $0.attach(SimulatedLoopback(speed: .superSpeed), port: 3)
    }
    XCTAssertEqual(bus.devices.count, 4)
    try bus.controller.suspendController(wake: UsbWakePolicy(remoteWakeup: true, connection: false)).get()
    bus.model.losePower()
    for event in try bus.controller.resumeController().get() {
      if case .detached(let slot) = event { bus.devices[slot] = nil }
    }
    XCTAssertTrue(bus.devices.isEmpty)
    try bus.settle()
    XCTAssertEqual(Set(bus.devices.values.map(\.portPath.bytes)), [[1], [1, 1], [1, 2], [3]])
    let data = try XCTUnwrap(bus.device(at: [3]))
    XCTAssertEqual(try echo(bus, data.slot, pattern(33, seed: 3)), pattern(33, seed: 3))
    XCTAssertEqual(bus.model.findings, [])
  }

  func testAControllerThatKeepsItsStateResumesDevicesBelowHubsInPlace() throws {
    let hub = SimulatedHub(speed: .high, ports: 2)
    let device = SimulatedLoopback(speed: .high)
    hub.attach(device, port: 2)
    var bus = try Bus { $0.attach(hub, port: 2) }
    let info = try XCTUnwrap(bus.device(at: [2, 2]))
    let resets = device.resets
    try bus.controller.suspendController(wake: UsbWakePolicy(remoteWakeup: false, connection: true)).get()
    XCTAssertTrue(hub.suspended)
    let events = try bus.controller.resumeController().get()
    XCTAssertTrue(events.isEmpty, "\(events)")
    XCTAssertFalse(hub.suspended || device.suspended)
    XCTAssertEqual(device.resets, resets, "a device that slept in place was reset")
    try bus.settle()
    XCTAssertEqual(bus.devices.count, 2)
    XCTAssertEqual(try echo(bus, info.slot, pattern(513, seed: 3)), pattern(513, seed: 3))
    XCTAssertEqual(bus.model.findings, [])
  }

  /// The transfer that was waiting when the system slept is cancelled for
  /// good: the first report after waking goes to the transfer submitted
  /// then, not to the one the controller stopped in.
  func testTheFirstReportAfterSleepGoesToTheTransferSubmittedAfterIt() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try Bus { $0.attach(keyboard, port: 1) }
    let keys = try XCTUnwrap(bus.device(at: [1]))
    try bus.controller.submit(slot: keys.slot, endpoint: 0x81, .input(length: 8), tag: 1).get()
    try bus.settle()
    try bus.controller.suspendController(wake: UsbWakePolicy(remoteWakeup: false, connection: false)).get()
    _ = try bus.controller.resumeController().get()
    try bus.controller.submit(slot: keys.slot, endpoint: 0x81, .input(length: 8), tag: 2).get()
    keyboard.press(4)
    try bus.settle()
    XCTAssertEqual(bus.completions.filter { $0.tag == 1 }.map(\.status), [.cancelled])
    let report = try XCTUnwrap(bus.completions.first { $0.tag == 2 })
    XCTAssertEqual(report.status, .completed)
    XCTAssertEqual(report.data.dropFirst(2).first, 4)
    XCTAssertEqual(bus.model.findings, [])
  }

  // MARK: Errors and streams

  func testAStalledEndpointRecoversAndADeadDeviceTimesOut() throws {
    let device = SimulatedLoopback(speed: .high)
    let bus = try Bus { $0.attach(device, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    device.stallNextInput = true
    XCTAssertEqual(
      try bus.controller.transfer(slot: info.slot, endpoint: 0x81, .input(length: 8)).get().status, .stalled)
    try bus.controller.clearHalt(slot: info.slot, endpoint: 0x81).get()
    XCTAssertFalse(device.halted.contains(0x81))
    XCTAssertEqual(try echo(bus, info.slot, pattern(31, seed: 3)), pattern(31, seed: 3))
    // Nothing to read: the transfer ends by its timeout, and the endpoint
    // works afterwards.
    let late = try bus.controller.transfer(
      slot: info.slot, endpoint: 0x81, .input(length: 8), timeoutMicroseconds: 20_000
    ).get()
    XCTAssertEqual(late.status, .timedOut)
    XCTAssertEqual(try echo(bus, info.slot, pattern(31, seed: 4)), pattern(31, seed: 4))
    // A request the device does not have stalls and leaves control working.
    let refused = try bus.controller.control(
      slot: info.slot, UsbSetup(requestType: 0xc0, request: 0x77, value: 0, index: 0), .input(length: 4)
    ).get()
    XCTAssertEqual(refused.status, .stalled)
    let status = try bus.controller.control(
      slot: info.slot, UsbSetup(requestType: 0x80, request: 0, value: 0, index: 0), .input(length: 2)
    ).get()
    XCTAssertEqual(status.data.count, 2)
    XCTAssertEqual(bus.model.findings, [])
  }

  func testBulkStreamsKeepTheirDataApart() throws {
    let device = SimulatedLoopback(speed: .superSpeed)
    let bus = try Bus { $0.attach(device, port: 3) }
    let info = try XCTUnwrap(bus.device(at: [3]))
    let granted = try bus.controller.enableStreams(slot: info.slot, endpoint: 0x01, count: 8).get()
    XCTAssertEqual(try bus.controller.enableStreams(slot: info.slot, endpoint: 0x81, count: 8).get(), granted)
    XCTAssertGreaterThanOrEqual(granted, 2)
    for stream in 1...UInt16(granted) {
      let out = try bus.controller.transfer(
        slot: info.slot, endpoint: 0x01, .output(pattern(100, seed: UInt8(stream))), stream: stream
      ).get()
      XCTAssertEqual(out.status, .completed)
    }
    for stream in (1...UInt16(granted)).reversed() {
      let back = try bus.controller.transfer(
        slot: info.slot, endpoint: 0x81, .input(length: 100), stream: stream
      ).get()
      XCTAssertEqual(back.data, pattern(100, seed: UInt8(stream)))
    }
    try bus.controller.disableStreams(slot: info.slot, endpoint: 0x01).get()
    try bus.controller.disableStreams(slot: info.slot, endpoint: 0x81).get()
    XCTAssertEqual(try echo(bus, info.slot, pattern(50, seed: 0)), pattern(50, seed: 0))
    XCTAssertEqual(bus.model.findings, [])
  }

  func testWideContextsAndNoScratchpadsBehaveTheSame() throws {
    var configuration = SimulatedXHCIConfiguration()
    configuration.wideContexts = true
    configuration.scratchpads = 0
    configuration.firmwareOwned = false
    let hub = SimulatedHub(speed: .high, ports: 2)
    hub.attach(SimulatedLoopback(speed: .full), port: 1)
    let bus = try Bus(configuration) { $0.attach(hub, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1, 1]))
    XCTAssertEqual(try echo(bus, info.slot, pattern(129, seed: 3)), pattern(129, seed: 3))
    XCTAssertEqual(bus.model.findings, [])
  }

  func testEverythingAllocatedIsReleasedWhenDevicesLeave() throws {
    let hub = SimulatedHub(speed: .superSpeed, ports: 2)
    hub.attach(SimulatedLoopback(speed: .superSpeed), port: 1)
    var bus = try Bus()
    var idle: Int?
    for _ in 0..<4 {
      bus.model.attach(hub, port: 3)
      try bus.settle()
      XCTAssertEqual(bus.devices.count, 2)
      let info = try XCTUnwrap(bus.device(at: [3, 1]))
      _ = try bus.controller.enableStreams(slot: info.slot, endpoint: 0x81, count: 4).get()
      bus.model.detach(port: 3)
      try bus.settle()
      XCTAssertTrue(bus.devices.isEmpty)
      // The same every time round: nothing a device needed outlives it.
      XCTAssertEqual(bus.model.live.count, idle ?? bus.model.live.count)
      idle = bus.model.live.count
    }
    XCTAssertEqual(bus.model.findings, [])
  }

  // MARK: Cost

  /// A transfer through two hubs costs the controller the same work the
  /// thousandth time as the first: rings wrap, nothing accumulates.
  func testTransferCostBelowHubsStaysFlat() throws {
    let outer = SimulatedHub(speed: .superSpeed, ports: 2)
    let inner = SimulatedHub(speed: .superSpeed, ports: 2)
    outer.attach(inner, port: 1)
    inner.attach(SimulatedLoopback(speed: .superSpeed), port: 1)
    let bus = try Bus { $0.attach(outer, port: 3) }
    let info = try XCTUnwrap(bus.device(at: [3, 1, 1]))
    func round() throws -> Int {
      let before = bus.model.accesses
      for _ in 0..<64 { _ = try echo(bus, info.slot, pattern(256, seed: 1)) }
      return bus.model.accesses - before
    }
    let first = try round()
    for _ in 0..<20 { _ = try round() }
    let last = try round()
    XCTAssertLessThanOrEqual(last, first + first / 10, "first \(first), last \(last)")
    XCTAssertEqual(bus.model.findings, [])
  }
}
