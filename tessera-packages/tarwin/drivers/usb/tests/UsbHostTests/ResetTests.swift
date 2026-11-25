import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbHostDriver
import UsbSimulation
import XCTest

/// A device that answers its next reset as something else, as a device
/// told to enter its firmware upgrade mode does: other descriptors, another
/// product. Its one interface is of the firmware upgrade class.
final class SimulatedShifter: SimulatedUsbDevice {
  /// Whether the next reset changes what the device is.
  var armed = false
  private(set) var shifted = false

  init(speed: UsbSpeed = .full, classCode: UInt8 = 0xfe) {
    super.init(
      speed: speed,
      configurations: [
        SimulatedConfiguration(
          attributes: 0x80, maxPower: 50,
          interfaces: [
            SimulatedInterface(number: 0, classCode: 0xff, endpoints: []),
            SimulatedInterface(
              number: 1, classCode: classCode, subclass: 1, interfaceProtocol: 1, endpoints: []),
          ])
      ])
    product = 0x0100
  }

  override func reset() {
    super.reset()
    guard armed else { return }
    armed = false
    shifted = true
    product = 0x0101
    configurations = [
      SimulatedConfiguration(
        attributes: 0x80, maxPower: 50,
        interfaces: [
          SimulatedInterface(number: 0, classCode: 0xfe, subclass: 1, interfaceProtocol: 2, endpoints: [])
        ])
    ]
  }
}

/// The reset a class driver asks for over its ring: the device leaves the
/// bus and what answers afterwards is enumerated as a new device.
final class ResetTests: XCTestCase {
  /// A class driver's session on a device of the simulated bus.
  private final class Link {
    let host: UsbDeviceRingHost
    let session: UsbDeviceRingSession
    var client: UsbDeviceRingClient
    let ring = RingMemory()
    let bytes: UnsafeMutableRawBufferPointer

    init(_ bus: SimulationTests.Bus, _ info: UsbDeviceInfo, scope: UsbRingScope) throws {
      host = UsbDeviceRingHost(controller: bus.controller)
      bytes = .allocate(byteCount: 4096, alignment: 4096)
      bytes.initializeMemory(as: UInt8.self, repeating: 0)
      session = try host.open(
        device: info, scope: scope, ring: ring.view, region: UsbTransferRegion(bytes)
      ).get()
      guard let made = UsbDeviceRingClient(ring: ring.view) else {
        throw DriverError.invalidRequest("the ring is not a ring")
      }
      client = made
    }
    deinit { bytes.deallocate() }

    /// Everything the host has published for the client.
    func completions() -> [UsbRingCompletion] {
      _ = host.pump(session)
      var found: [UsbRingCompletion] = []
      while let next = client.next().completion { found.append(next) }
      return found
    }
  }

  /// Services the bus as the host driver does, sessions included.
  private func settle(_ bus: inout SimulationTests.Bus, _ link: Link) throws {
    for _ in 0..<12 {
      let (events, done) = try bus.controller.service().get()
      _ = link.host.deliver(done)
      for event in events {
        switch event {
        case .attached(let info): bus.devices[info.slot] = info
        case .detached(let slot): bus.devices[slot] = nil
        case .wokeUp(let slot): bus.woke.append(slot)
        case .refused(let path, let error): bus.refused.append((path, error))
        }
      }
      bus.model.advance(microseconds: 1000)
    }
  }

  func testAResetBringsBackWhatAnswersAsANewDevice() throws {
    let shifter = SimulatedShifter()
    var bus = try SimulationTests.Bus { $0.attach(shifter, port: 1) }
    let before = try XCTUnwrap(bus.device(at: [1]))
    XCTAssertEqual(before.configuration.interfaces.count, 2)
    let link = try Link(bus, before, scope: .device)
    let resets = shifter.resets

    shifter.armed = true
    guard case .transferred = link.client.reset(tag: 5) else { return XCTFail("no room") }
    let answers = link.completions()
    XCTAssertEqual(answers.map(\.tag), [5])
    XCTAssertEqual(answers.first?.status, .completed)
    XCTAssertTrue(bus.controller.busWorkWaiting)
    try settle(&bus, link)
    XCTAssertFalse(bus.controller.busWorkWaiting)

    XCTAssertGreaterThan(shifter.resets, resets)
    XCTAssertTrue(shifter.shifted)
    XCTAssertEqual(bus.devices.count, 1)
    let after = try XCTUnwrap(bus.device(at: [1]))
    // What came back was read anew: nothing of the old device is kept.
    XCTAssertEqual(after.configuration.interfaces.count, 1)
    XCTAssertEqual(after.configuration.interfaces.first?.interfaceProtocol, 2)
    XCTAssertNotEqual(after.descriptor.product, before.descriptor.product)
    XCTAssertEqual(shifter.configuration, 1)
    // The new device answers.
    let descriptor = UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0)
    XCTAssertEqual(
      try bus.controller.control(slot: after.slot, descriptor, .input(length: 18)).get().status,
      .completed)
    XCTAssertTrue(bus.refused.isEmpty)
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(shifter.protocolErrors, [])
  }

  func testWhatWasOnTheBusIsGivenBackWhenTheDeviceIsReset() throws {
    let device = SimulatedLoopback(speed: .high)
    var bus = try SimulationTests.Bus { $0.attach(device, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    let link = try Link(bus, info, scope: .device)
    // Nothing was sent, so the device has nothing to echo: this waits.
    guard case .transferred = link.client.transfer(endpoint: 0x81, offset: 0, length: 512, tag: 1)
    else { return XCTFail("no room") }
    XCTAssertTrue(link.completions().isEmpty)
    try settle(&bus, link)
    XCTAssertTrue(link.completions().isEmpty)

    guard case .transferred = link.client.reset(tag: 2) else { return XCTFail("no room") }
    var answers = link.completions()
    try settle(&bus, link)
    answers += link.completions()
    XCTAssertEqual(answers.first { $0.tag == 2 }?.status, .completed)
    XCTAssertEqual(answers.first { $0.tag == 1 }?.status, .deviceRemoved)
    let again = try XCTUnwrap(bus.device(at: [1]))
    XCTAssertEqual(again.descriptor.product, info.descriptor.product)
    XCTAssertEqual(bus.devices.count, 1)
    XCTAssertEqual(bus.model.findings, [])
  }

  /// A USB 3 link that is up is reset all the same.
  func testASuperSpeedDeviceIsReset() throws {
    let device = SimulatedLoopback(speed: .superSpeed)
    var bus = try SimulationTests.Bus { $0.attach(device, port: 3) }
    let info = try XCTUnwrap(bus.devices.values.first)
    let link = try Link(bus, info, scope: .device)
    let resets = device.resets
    guard case .transferred = link.client.reset(tag: 1) else { return XCTFail("no room") }
    XCTAssertEqual(link.completions().first?.status, .completed)
    try settle(&bus, link)
    XCTAssertGreaterThan(device.resets, resets)
    XCTAssertEqual(bus.devices.count, 1)
    XCTAssertEqual(bus.devices.values.first?.speed, .superSpeed)
    XCTAssertEqual(device.configuration, 1)
    XCTAssertTrue(bus.refused.isEmpty)
    XCTAssertEqual(bus.model.findings, [])
  }

  /// Below a hub only the device's own port is reset: its neighbours stay.
  func testADeviceBelowAHubIsResetAlone() throws {
    for speed in [UsbSpeed.high, .superSpeed] {
      let hub = SimulatedHub(speed: speed, ports: 4)
      let shifter = SimulatedShifter(speed: speed == .high ? .full : .superSpeed)
      let neighbour = SimulatedLoopback(speed: speed)
      hub.attach(shifter, port: 2)
      hub.attach(neighbour, port: 3)
      let root = speed == .high ? 1 : 3
      var bus = try SimulationTests.Bus { $0.attach(hub, port: root) }
      let path = [UInt8(root), 2]
      let before = try XCTUnwrap(bus.device(at: path), "\(speed)")
      let beside = try XCTUnwrap(bus.device(at: [UInt8(root), 3]), "\(speed)")
      let link = try Link(bus, before, scope: .device)
      let (resets, others, hubs) = (shifter.resets, neighbour.resets, hub.resets)

      shifter.armed = true
      guard case .transferred = link.client.reset(tag: 1) else { return XCTFail("no room") }
      XCTAssertEqual(link.completions().first?.status, .completed)
      try settle(&bus, link)
      XCTAssertGreaterThan(shifter.resets, resets, "\(speed)")
      XCTAssertEqual(neighbour.resets, others, "\(speed)")
      XCTAssertEqual(hub.resets, hubs, "\(speed)")
      let after = try XCTUnwrap(bus.device(at: path), "\(speed)")
      XCTAssertEqual(after.configuration.interfaces.count, 1, "\(speed)")
      XCTAssertEqual(bus.device(at: [UInt8(root), 3])?.slot, beside.slot, "\(speed)")
      XCTAssertEqual(bus.devices.count, 3, "\(speed)")
      XCTAssertTrue(bus.refused.isEmpty, "\(speed)")
      XCTAssertEqual(bus.model.findings, [], "\(speed)")
      XCTAssertEqual(shifter.protocolErrors, [], "\(speed)")
    }
  }

  /// A reset takes the device from every interface's driver, so one
  /// interface's session may not ask for it, except the firmware upgrade
  /// interface, whose class has the host reset the device.
  func testOnlyTheDeviceOrItsFirmwareUpgradeInterfaceMayResetIt() throws {
    let shifter = SimulatedShifter()
    var bus = try SimulationTests.Bus { $0.attach(shifter, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    let resets = shifter.resets

    let other = try Link(bus, info, scope: .interfaces([0]))
    guard case .transferred = other.client.reset(tag: 1) else { return XCTFail("no room") }
    let refused = try XCTUnwrap(other.completions().first)
    XCTAssertEqual(refused.status, .rejected)
    XCTAssertEqual(refused.detail, UsbRingRefusal.notPermitted.rawValue)
    XCTAssertFalse(bus.controller.busWorkWaiting)
    try settle(&bus, other)
    XCTAssertEqual(shifter.resets, resets)
    XCTAssertEqual(bus.device(at: [1])?.slot, info.slot)

    let upgrade = try Link(bus, info, scope: .interfaces([1]))
    guard case .transferred = upgrade.client.reset(tag: 2) else { return XCTFail("no room") }
    XCTAssertEqual(upgrade.completions().first?.status, .completed)
    try settle(&bus, upgrade)
    XCTAssertGreaterThan(shifter.resets, resets)

    // An interface that only looks alike (another class) is no exception.
    let plain = SimulatedShifter(classCode: 0xff)
    var second = try SimulationTests.Bus { $0.attach(plain, port: 1) }
    let found = try XCTUnwrap(second.device(at: [1]))
    let link = try Link(second, found, scope: .interfaces([1]))
    guard case .transferred = link.client.reset(tag: 3) else { return XCTFail("no room") }
    XCTAssertEqual(link.completions().first?.status, .rejected)
    try settle(&second, link)
    XCTAssertEqual(second.device(at: [1])?.slot, found.slot)
  }

  /// A device unplugged between the request and the reset is simply gone.
  func testADeviceUnpluggedBeforeItsResetIsNotBroughtBack() throws {
    let shifter = SimulatedShifter()
    var bus = try SimulationTests.Bus { $0.attach(shifter, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    let link = try Link(bus, info, scope: .device)
    guard case .transferred = link.client.reset(tag: 1) else { return XCTFail("no room") }
    XCTAssertEqual(link.completions().first?.status, .completed)
    bus.model.detach(port: 1)
    try settle(&bus, link)
    XCTAssertTrue(bus.devices.isEmpty)
    XCTAssertFalse(bus.controller.busWorkWaiting)
    // The port takes the next device.
    let keyboard = SimulatedKeyboard()
    bus.model.attach(keyboard, port: 1)
    try settle(&bus, link)
    XCTAssertEqual(bus.devices.count, 1)
    XCTAssertEqual(bus.model.findings, [])
  }

  // MARK: The host driver

  /// Through the xHCI driver as DeviceKit runs it: the class driver of the
  /// firmware upgrade interface asks, its nodes go, and the device that
  /// answers the reset is published with nodes of its own.
  func testTheHostDriverRepublishesAResetDevice() async throws {
    let model = SimulatedXHCI()
    let shifter = SimulatedShifter()
    let keyboard = SimulatedKeyboard()
    model.attach(shifter, port: 1)
    model.attach(keyboard, port: 2)
    let environment = SensorHubTests.Environment(model: model)
    let manager = DriverTests.Manager()
    let driver = XHCIHostDriver(environment: environment, port: 70, key: 71)
    func settle(_ milliseconds: Int = 40) {
      for _ in 0..<milliseconds {
        model.advance(microseconds: 1000)
        guard model.interruptAsserted else { continue }
        let before = environment.line.completions
        driver.interruptDelivered()
        if environment.line.completions == before { return }
      }
    }
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    settle()
    let node = try XCTUnwrap(manager.nodes("usb.interfaceClass", 0xfe).first)
    XCTAssertEqual(manager.children[node]?.properties["usb.interfaceProtocol"], .u64(1))
    XCTAssertEqual(manager.nodes(family: "Input").count, 1)
    let endpoint = try manager.device(node)
    let untouched = keyboard.resets

    let ring = RingMemory()
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { bytes.deallocate() }
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(bytes)
    let session = try endpoint.open(ring: UsbRingMapping(ring.view), region: region).get()
    guard var client = UsbDeviceRingClient(ring: ring.view) else {
      return XCTFail("the ring is not a ring")
    }
    shifter.armed = true
    guard case .transferred = client.reset(tag: 9) else { return XCTFail("no room") }
    // No interrupt announces the reset: it is done because it was asked.
    try endpoint.requestsWaiting(session: session).get()
    let answer = try XCTUnwrap(client.next().completion)
    XCTAssertEqual(answer.tag, 9)
    XCTAssertEqual(answer.status, .completed)
    XCTAssertTrue(shifter.shifted)
    settle()

    // The old nodes are gone and their endpoint answers for no later device.
    XCTAssertNil(manager.children[node])
    guard case .failure(.deviceRemoved) = endpoint.requestsWaiting(session: session) else {
      return XCTFail("the old device's session is still served")
    }
    let fresh = try XCTUnwrap(manager.nodes("usb.interfaceClass", 0xfe).first)
    XCTAssertNotEqual(fresh, node)
    XCTAssertEqual(manager.children[fresh]?.properties["usb.interfaceProtocol"], .u64(2))
    XCTAssertEqual(manager.nodes("usb.interfaceClass", 0xfe).count, 1)
    // The keyboard beside it was not disturbed.
    XCTAssertEqual(manager.nodes(family: "Input").count, 1)
    XCTAssertEqual(keyboard.resets, untouched)
    XCTAssertEqual(model.findings, [])
  }

  // MARK: Scale

  /// A reset costs what one device's enumeration costs, however many
  /// resets came before and whatever else is on the bus.
  func testResetCostStaysFlat() throws {
    func cost(crowded: Bool) throws -> (early: Int, late: Int) {
      let shifter = SimulatedShifter()
      var bus = try SimulationTests.Bus { model in
        model.attach(shifter, port: 1)
        guard crowded else { return }
        let hub = SimulatedHub(speed: .high, ports: 4)
        for port in 1...4 { hub.attach(SimulatedKeyboard(), port: port) }
        model.attach(hub, port: 2)
        model.attach(SimulatedLoopback(speed: .superSpeed), port: 3)
      }
      var rounds: [Int] = []
      for round in 0..<240 {
        let info = try XCTUnwrap(bus.device(at: [1]), "round \(round)")
        let link = try Link(bus, info, scope: .device)
        let before = bus.model.accesses
        guard case .transferred = link.client.reset(tag: 1) else { throw DriverError.outOfMemory }
        _ = link.completions()
        try settle(&bus, link)
        rounds.append(bus.model.accesses - before)
        link.host.close(link.session)
      }
      XCTAssertEqual(bus.model.findings, [])
      XCTAssertTrue(bus.refused.isEmpty)
      return (rounds[..<80].reduce(0, +), rounds[160...].reduce(0, +))
    }
    let alone = try cost(crowded: false)
    let crowded = try cost(crowded: true)
    print("device reset: \(alone.late / 80) register and memory accesses")
    XCTAssertLessThanOrEqual(alone.late * 10, alone.early * 11)
    XCTAssertLessThanOrEqual(crowded.late * 10, crowded.early * 11)
    XCTAssertLessThanOrEqual(crowded.late * 10, alone.late * 11)
  }
}
