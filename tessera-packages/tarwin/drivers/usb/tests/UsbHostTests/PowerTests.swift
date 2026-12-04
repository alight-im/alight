import HIDInput
import TarwinDeviceKit
import TarwinIPC
import UsbHID
import UsbHost
import XCTest

/// QEMU's controller never loses power, yet it answers every restore with
/// a restore error. Behind this wrapper it is a controller that keeps its
/// state across a save and restore: what the driver writes back between
/// the two is what the controller already holds, and the error is cleared
/// before the driver can read it.
final class RetainingRegisters: MmioRegisterBackend, @unchecked Sendable {
  private let inner: Machine.Registers
  private let operational: UInt64
  private var restoring = false
  init(_ machine: Machine) throws {
    inner = machine.registers
    operational = try inner.load(offset: 0, width: .u32, ordering: .relaxed).get() & 0xff
  }
  var byteCount: UInt64 { inner.byteCount }
  func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering)
    -> Result<UInt64, DriverError>
  { inner.load(offset: offset, width: width, ordering: ordering) }
  func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
    -> Result<Void, DriverError>
  {
    if offset == operational {
      if value & 1 << 8 != 0 { restoring = true }
      if value & 1 << 9 != 0 {
        restoring = false
        return inner.store(offset: offset, width: width, value: value, ordering: ordering)
          .flatMap {
            inner.store(offset: operational + 4, width: .u32, value: 1 << 10, ordering: ordering)
          }
      }
    } else if restoring {
      return .success(())
    }
    return inner.store(offset: offset, width: width, value: value, ordering: ordering)
  }
}

final class PowerTests: XCTestCase {
  private func bringUp(_ devices: [String], retaining: Bool = false) throws -> (
    Machine, XHCIController, [UsbDeviceInfo]
  ) {
    let machine = try Machine(devices: devices)
    let registers: any MmioRegisterBackend =
      retaining ? try RetainingRegisters(machine) : machine.registers
    let controller = try XHCIController(registers: registers, memory: machine, delay: machine)
    var attached: [UsbDeviceInfo] = []
    for case .attached(let info) in try controller.service().get().events { attached.append(info) }
    return (machine, controller, attached)
  }
  private func input(_ info: UsbDeviceInfo) throws -> UsbEndpointDescription {
    try XCTUnwrap(info.configuration.interfaces.first?.endpoints.first { $0.isInput })
  }
  private func listen(_ controller: XHCIController, _ info: UsbDeviceInfo, tag: UInt64) throws {
    try controller.submit(
      slot: info.slot, endpoint: try input(info).address, .input(length: 8), tag: tag
    ).get()
  }
  private func deviceStatus(_ controller: XHCIController, _ slot: UInt8) throws -> [UInt8] {
    let done = try controller.control(
      slot: slot, UsbSetup(requestType: 0x80, request: 0, value: 0, index: 0), .input(length: 2)
    ).get()
    XCTAssertEqual(done.status, .completed)
    return done.data
  }
  private func kind(_ info: UsbDeviceInfo) -> UInt8? {
    info.isHub ? nil : info.configuration.interfaces.first?.interfaceProtocol
  }
  private func depth(_ info: UsbDeviceInfo) -> Int { info.portPath.bytes.count }
  private func wokeUp(_ events: [UsbBusEvent]) -> [UInt8] {
    events.compactMap { if case .wokeUp(let slot) = $0 { slot } else { nil } }
  }
  private func detached(_ events: [UsbBusEvent]) -> [UInt8] {
    events.compactMap { if case .detached(let slot) = $0 { slot } else { nil } }
  }

  func testASuspendedKeyboardWakesItselfAndThenDeliversTheKey() throws {
    let (machine, controller, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let keyboard = try XCTUnwrap(devices.first)
    try listen(controller, keyboard, tag: 1)

    XCTAssertTrue(try controller.suspend(slot: keyboard.slot, remoteWakeup: true).get())
    XCTAssertEqual(controller.isSuspended(slot: keyboard.slot), true)
    // The transfer that was waiting is handed back, and nothing new is
    // taken while the device sleeps.
    let (events, completions) = try controller.service().get()
    XCTAssertTrue(events.isEmpty)
    XCTAssertEqual(completions.map(\.tag), [1])
    XCTAssertEqual(completions.first?.status, .cancelled)
    guard case .failure(.invalidRequest) = controller.submit(
      slot: keyboard.slot, endpoint: try input(keyboard).address, .input(length: 8), tag: 2)
    else { return XCTFail("a suspended device took a transfer") }
    guard case .failure(.invalidRequest) = controller.control(
      slot: keyboard.slot, UsbSetup(requestType: 0x80, request: 0, value: 0, index: 0),
      .input(length: 2))
    else { return XCTFail("a suspended device took a request") }
    machine.wait(microseconds: 500_000)
    XCTAssertTrue(try controller.service().get().events.isEmpty)

    try machine.key("a", down: true)
    machine.wait(microseconds: 20_000)
    let woke = try controller.service().get()
    XCTAssertEqual(wokeUp(woke.events), [keyboard.slot])
    XCTAssertEqual(woke.events.count, 1)
    XCTAssertEqual(controller.isSuspended(slot: keyboard.slot), false)
    // Awake, the device is no longer armed to wake.
    XCTAssertEqual(try deviceStatus(controller, keyboard.slot)[0] & 2, 0)
    // The key that woke it is the first report.
    try listen(controller, keyboard, tag: 3)
    machine.wait(microseconds: 20_000)
    let report = try XCTUnwrap(try controller.service().get().completions.first)
    XCTAssertEqual(report.tag, 3)
    XCTAssertEqual(report.status, .completed)
    XCTAssertEqual(report.data.count, 8)
    XCTAssertEqual(report.data[2], 0x04)
  }

  func testAKeyThatWakesTheKeyboardReachesTheInputRing() throws {
    let (machine, controller, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let keyboard = try XCTUnwrap(devices.first)
    let memory = RingMemory()
    var driver = try UsbHIDDriver(
      controller: controller, device: keyboard,
      interface: try XCTUnwrap(
        UsbHIDInterface(
          configuration: keyboard.configuration, bytes: keyboard.configurationBytes, number: 0)),
      writer: memory.writer(device: 3), tag: 50)
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: 64)
    func reports() throws -> [InputEvent] {
      var woke = false
      let (events, completions) = try controller.service().get()
      for completion in completions {
        _ = try driver.completed(completion, timestampNanoseconds: machine.waited * 1000).get()
      }
      for case .wokeUp(let slot) in events where slot == keyboard.slot { woke = true }
      if woke { try driver.resumed().get() }
      var seen: [InputEvent] = []
      var record = RingRecord()
      while case .transferred = consumer.pop(into: &record) {
        if let event = reader.accept(record) { seen.append(event) }
      }
      return seen
    }
    _ = try controller.suspend(slot: keyboard.slot, remoteWakeup: true).get()
    // Going to sleep delivers nothing: a cancelled read is not a report.
    XCTAssertTrue(try reports().isEmpty)
    try machine.key("b", down: true)
    machine.wait(microseconds: 20_000)
    var seen = try reports()
    machine.wait(microseconds: 20_000)
    seen += try reports()
    XCTAssertEqual(seen.count, 1)
    let descriptor = driver.device.descriptor
    let report = try HIDReport(try XCTUnwrap(seen.first).report, kind: .input, descriptor: descriptor)
    var pressed: Set<UInt32> = []
    report.forEachControl(in: descriptor) { usage, value, _ in
      if value != 0, usage.rawValue >> 16 == 7 { pressed.insert(usage.rawValue & 0xffff) }
    }
    XCTAssertEqual(pressed, [0x05])
    // And the keyboard keeps reporting afterwards.
    try machine.key("b", down: false)
    machine.wait(microseconds: 20_000)
    XCTAssertEqual(try reports().count, 1)
  }

  func testADeviceSuspendedWithoutWakeupSleepsUntilTheHostResumesIt() throws {
    let (machine, controller, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let keyboard = try XCTUnwrap(devices.first)
    XCTAssertFalse(try controller.suspend(slot: keyboard.slot, remoteWakeup: false).get())
    try machine.key("a", down: true)
    machine.wait(microseconds: 100_000)
    let quiet = try controller.service().get()
    XCTAssertTrue(quiet.events.isEmpty)
    XCTAssertTrue(quiet.completions.isEmpty)
    XCTAssertEqual(controller.isSuspended(slot: keyboard.slot), true)

    try controller.resume(slot: keyboard.slot).get()
    XCTAssertEqual(controller.isSuspended(slot: keyboard.slot), false)
    XCTAssertTrue(wokeUp(try controller.service().get().events).isEmpty)
    XCTAssertEqual(try deviceStatus(controller, keyboard.slot).count, 2)
    // Suspending and resuming again and again leaves the device working
    // and holds no memory.
    let held = machine.live.count
    for _ in 0..<20 {
      _ = try controller.suspend(slot: keyboard.slot, remoteWakeup: true).get()
      try controller.resume(slot: keyboard.slot).get()
    }
    XCTAssertEqual(try deviceStatus(controller, keyboard.slot)[0] & 2, 0)
    XCTAssertEqual(machine.live.count, held)
    try listen(controller, keyboard, tag: 9)
    try machine.key("b", down: true)
    machine.wait(microseconds: 20_000)
    XCTAssertEqual(try controller.service().get().completions.map(\.tag), [9])
  }

  func testAHubSleepsAfterWhatIsBelowItAndAWakeupBelowBringsBothBack() throws {
    let (machine, controller, devices) = try bringUp([
      "usb-hub,bus=xhci.0,port=1", "usb-kbd,bus=xhci.0,port=1.2",
      "usb-mouse,bus=xhci.0,port=1.3",
    ])
    defer { machine.stop() }
    let hub = try XCTUnwrap(devices.first { $0.isHub })
    let keyboard = try XCTUnwrap(
      devices.first { $0.configuration.interfaces.first?.interfaceProtocol == 1 })
    let mouse = try XCTUnwrap(
      devices.first { $0.configuration.interfaces.first?.interfaceProtocol == 2 })

    guard case .failure(.invalidRequest) = controller.suspend(slot: hub.slot, remoteWakeup: false)
    else { return XCTFail("a hub was suspended above running devices") }
    XCTAssertTrue(try controller.suspend(slot: keyboard.slot, remoteWakeup: true).get())
    // The mouse still works beside its suspended neighbour.
    try listen(controller, mouse, tag: 4)
    machine.wait(microseconds: 20_000)
    try machine.pointer(dx: 3, dy: 1)
    machine.wait(microseconds: 20_000)
    XCTAssertEqual(try controller.service().get().completions.map(\.tag), [4])
    XCTAssertFalse(try controller.suspend(slot: mouse.slot, remoteWakeup: false).get())
    // The hub is armed because the keyboard below it is, whatever was asked.
    XCTAssertTrue(try controller.suspend(slot: hub.slot, remoteWakeup: false).get())
    guard case .failure(.invalidRequest) = controller.resume(slot: keyboard.slot) else {
      return XCTFail("a device was resumed below a suspended hub")
    }
    _ = try controller.service().get()

    try machine.key("a", down: true)
    machine.wait(microseconds: 50_000)
    var woke: [UInt8] = []
    for _ in 0..<4 where woke.count < 2 {
      let (events, _) = try controller.service().get()
      XCTAssertTrue(detached(events).isEmpty)
      woke += wokeUp(events)
      machine.wait(microseconds: 20_000)
    }
    // The hub first, then the device that called; the mouse sleeps on.
    XCTAssertEqual(woke, [hub.slot, keyboard.slot])
    XCTAssertEqual(controller.isSuspended(slot: mouse.slot), true)
    try listen(controller, keyboard, tag: 6)
    machine.wait(microseconds: 20_000)
    let report = try XCTUnwrap(try controller.service().get().completions.first { $0.tag == 6 })
    XCTAssertEqual(report.data[2], 0x04)

    // The host resumes the mouse through the hub, and it reports again.
    try controller.resume(slot: mouse.slot).get()
    try listen(controller, mouse, tag: 7)
    machine.wait(microseconds: 20_000)
    try machine.pointer(dx: -2, dy: 5)
    machine.wait(microseconds: 20_000)
    let (events, completions) = try controller.service().get()
    XCTAssertTrue(wokeUp(events).isEmpty)
    XCTAssertEqual(completions.map(\.tag), [7])
  }

  func testUnpluggingASuspendedDeviceRetractsIt() throws {
    let (machine, controller, devices) = try bringUp([
      "usb-hub,bus=xhci.0,port=1", "usb-kbd,bus=xhci.0,port=1.2,id=below",
      "usb-kbd,bus=xhci.0,port=2,id=root",
    ])
    defer { machine.stop() }
    let below = try XCTUnwrap(devices.first { depth($0) == 2 })
    let root = try XCTUnwrap(devices.first { depth($0) == 1 && !$0.isHub })
    _ = try controller.suspend(slot: below.slot, remoteWakeup: true).get()
    _ = try controller.suspend(slot: root.slot, remoteWakeup: true).get()
    try machine.unplug(id: "below")
    try machine.unplug(id: "root")
    machine.wait(microseconds: 300_000)
    var gone: [UInt8] = []
    for _ in 0..<3 {
      let (events, _) = try controller.service().get()
      XCTAssertTrue(wokeUp(events).isEmpty)
      gone += detached(events)
      machine.wait(microseconds: 50_000)
    }
    XCTAssertEqual(Set(gone), [below.slot, root.slot])
    XCTAssertNil(controller.isSuspended(slot: below.slot))
    guard case .failure(.deviceRemoved) = controller.resume(slot: root.slot) else {
      return XCTFail("a removed device was resumed")
    }
  }

  func testAControllerThatLosesItsStateInSleepFindsItsDevicesAgain() throws {
    let (machine, controller, devices) = try bringUp([
      "usb-hub,bus=xhci.0,port=1", "usb-kbd,bus=xhci.0,port=1.2",
      "usb-tablet,bus=xhci.0,port=2",
    ])
    defer { machine.stop() }
    XCTAssertEqual(devices.count, 3)
    var known = devices
    // Memory in use once a sleep and wake have been through, buffers the
    // driver keeps for reuse included.
    var held: Int?
    var before: UInt64 = 0

    for _ in 0..<4 {
      let keyboard = try XCTUnwrap(known.first { depth($0) == 2 })
      let hub = try XCTUnwrap(known.first { $0.isHub })
      try listen(controller, keyboard, tag: 1)
      try controller.suspendController(wake: UsbWakePolicy(remoteWakeup: true, connection: true))
        .get()
      XCTAssertTrue(controller.isAsleep)
      guard case .failure(.invalidRequest) = controller.service() else {
        return XCTFail("a sleeping controller was serviced")
      }
      guard case .failure(.invalidRequest) = controller.suspend(
        slot: keyboard.slot, remoteWakeup: false)
      else { return XCTFail("a sleeping controller took a request") }
      machine.wait(microseconds: 1_000_000)

      // Everything it knew is retracted, a device before the hub above it.
      let events = try controller.resumeController().get()
      XCTAssertFalse(controller.isAsleep)
      XCTAssertEqual(events.count, 3)
      let gone = detached(events)
      XCTAssertEqual(Set(gone), Set(known.map(\.slot)))
      XCTAssertLessThan(
        try XCTUnwrap(gone.firstIndex(of: keyboard.slot)),
        try XCTUnwrap(gone.firstIndex(of: hub.slot)))

      // The same devices come back at the same places with the same identity.
      var again: [UsbDeviceInfo] = []
      var leftovers: [UsbCompletion] = []
      for _ in 0..<3 where again.count < 3 {
        let (found, completions) = try controller.service().get()
        for case .attached(let info) in found { again.append(info) }
        leftovers += completions
        machine.wait(microseconds: 100_000)
      }
      XCTAssertEqual(Set(again.map { $0.portPath.bytes }), Set(devices.map { $0.portPath.bytes }))
      XCTAssertEqual(Set(again.map(\.descriptor.product)), Set(devices.map(\.descriptor.product)))
      // What was queued came back, once.
      XCTAssertEqual(leftovers.map(\.tag), [1])
      XCTAssertNotEqual(leftovers.first?.status, .completed)
      known = again
      let found = try XCTUnwrap(again.first { depth($0) == 2 })
      try listen(controller, found, tag: 2)
      machine.wait(microseconds: 20_000)
      try machine.key("a", down: true)
      machine.wait(microseconds: 20_000)
      let report = try XCTUnwrap(try controller.service().get().completions.first)
      XCTAssertEqual(report.status, .completed)
      // The controller's clock never runs backwards across a sleep.
      XCTAssertGreaterThan(report.microframe, before)
      before = report.microframe
      try listen(controller, found, tag: 2)
      machine.wait(microseconds: 20_000)
      try machine.key("a", down: false)
      machine.wait(microseconds: 20_000)
      XCTAssertEqual(try controller.service().get().completions.count, 1)
      if let held { XCTAssertEqual(machine.live.count, held) }
      held = machine.live.count
    }
  }

  func testAControllerThatKeepsItsStateResumesItsDevicesInPlace() throws {
    let (machine, controller, devices) = try bringUp(
      [
        "usb-hub,bus=xhci.0,port=1", "usb-kbd,bus=xhci.0,port=1.2",
        "usb-mouse,bus=xhci.0,port=2,id=mouse", "usb-tablet,bus=xhci.0,port=3",
      ], retaining: true)
    defer { machine.stop() }
    XCTAssertEqual(devices.count, 4)
    let hub = try XCTUnwrap(devices.first { $0.isHub })
    let keyboard = try XCTUnwrap(devices.first { depth($0) == 2 })
    let mouse = try XCTUnwrap(devices.first { kind($0) == 2 })
    let tablet = try XCTUnwrap(devices.first { depth($0) == 1 && kind($0) == 0 })
    // The tablet was suspended by its own driver before the system slept.
    _ = try controller.suspend(slot: tablet.slot, remoteWakeup: false).get()
    try listen(controller, keyboard, tag: 1)
    let stamp = try XCTUnwrap(
      try controller.control(
        slot: keyboard.slot, UsbSetup(requestType: 0x80, request: 0, value: 0, index: 0),
        .input(length: 2)
      ).get().microframe)

    try controller.suspendController(wake: UsbWakePolicy(remoteWakeup: true, connection: true))
      .get()
    machine.wait(microseconds: 3_000_000)
    // Asleep: a key is pressed, the mouse is unplugged, a keyboard plugged.
    try machine.key("a", down: true)
    try machine.unplug(id: "mouse")
    try machine.plug("usb-kbd", id: "late", port: "4")
    machine.wait(microseconds: 300_000)

    let events = try controller.resumeController().get()
    XCTAssertEqual(detached(events), [mouse.slot])
    // The hub carried the keyboard's wakeup to the system.
    XCTAssertEqual(wokeUp(events), [hub.slot, keyboard.slot])
    let arrived = events.compactMap { if case .attached(let info) = $0 { info } else { nil } }
    XCTAssertEqual(arrived.map { kind($0) }, [1])
    XCTAssertEqual(arrived.map { depth($0) }, [1])
    XCTAssertEqual(events.count, 4)
    // Devices are where they were: same slots, running again, except the
    // one that was asleep before the system was.
    XCTAssertEqual(controller.isSuspended(slot: hub.slot), false)
    XCTAssertEqual(controller.isSuspended(slot: keyboard.slot), false)
    XCTAssertEqual(controller.isSuspended(slot: tablet.slot), true)

    try listen(controller, keyboard, tag: 2)
    machine.wait(microseconds: 20_000)
    let (later, completions) = try controller.service().get()
    XCTAssertTrue(later.isEmpty)
    XCTAssertEqual(completions.filter { $0.tag == 1 }.map(\.status), [.cancelled])
    let report = try XCTUnwrap(completions.first { $0.tag == 2 })
    XCTAssertEqual(report.data[2], 0x04)
    XCTAssertGreaterThan(report.microframe, stamp)
    try controller.resume(slot: tablet.slot).get()
    XCTAssertEqual(try deviceStatus(controller, tablet.slot).count, 2)
  }

  /// Benchmark: a suspend and resume costs the same however many have gone
  /// before and however many other devices are on the bus.
  func testSuspendAndResumeCostStaysFlat() throws {
    func cost(_ devices: [String]) throws -> (early: UInt64, late: UInt64) {
      let (machine, controller, found) = try bringUp(devices)
      defer { machine.stop() }
      let keyboard = try XCTUnwrap(found.first { depth($0) == 1 && kind($0) == 1 })
      var rounds: [UInt64] = []
      for _ in 0..<300 {
        let exchanges = machine.exchanges
        _ = try controller.suspend(slot: keyboard.slot, remoteWakeup: true).get()
        try controller.resume(slot: keyboard.slot).get()
        rounds.append(machine.exchanges - exchanges)
      }
      return (rounds[..<100].reduce(0, +), rounds[200...].reduce(0, +))
    }
    let alone = try cost(["usb-kbd,bus=xhci.0,port=1"])
    let crowded = try cost([
      "usb-kbd,bus=xhci.0,port=1", "usb-hub,bus=xhci.0,port=2", "usb-mouse,bus=xhci.0,port=2.1",
      "usb-tablet,bus=xhci.0,port=2.2", "usb-mouse,bus=xhci.0,port=3", "usb-mouse,bus=xhci.0,port=4",
    ])
    print("suspend and resume: \(alone.late / 100) register and memory accesses")
    // Ring wraps come and go; beyond them nothing grows.
    XCTAssertLessThanOrEqual(alone.late * 10, alone.early * 11)
    XCTAssertLessThanOrEqual(crowded.late * 10, crowded.early * 11)
    XCTAssertLessThanOrEqual(crowded.late * 10, alone.late * 11)
  }
}
