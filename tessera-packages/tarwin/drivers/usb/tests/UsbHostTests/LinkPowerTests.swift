import TarwinDeviceKit
import UsbHost
import XCTest

/// QEMU's controller has no link power management: its root ports do not
/// hold the U1 and U2 timeouts and it reports no exit latency of its own.
/// Behind this wrapper it is a controller that does: the port power
/// management registers keep what is written to them, and HCSPARAMS3 says
/// what the root ports need to wake. Everything else is QEMU's.
final class LinkCapableRegisters: MmioRegisterBackend, @unchecked Sendable {
  private let inner: Machine.Registers
  let operational: UInt64
  private var held: [UInt64: UInt64] = [:]
  static let rootExit: (u1: UInt64, u2: UInt64) = (4, 100)
  init(_ machine: Machine) throws {
    inner = machine.registers
    operational = try inner.load(offset: 0, width: .u32, ordering: .relaxed).get() & 0xff
    ports = try inner.load(offset: 4, width: .u32, ordering: .relaxed).get() >> 24
  }
  private let ports: UInt64
  var byteCount: UInt64 { inner.byteCount }
  private func isPowerManagement(_ offset: UInt64) -> Bool {
    let first = operational + 0x400
    return offset >= first && offset < first + 0x10 * ports && (offset - first) % 0x10 == 4
  }
  /// What a root port's power management register holds.
  func powerManagement(port: UInt8) -> UInt32 {
    UInt32(held[operational + 0x400 + 0x10 * UInt64(port - 1) + 4] ?? 0)
  }
  func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering)
    -> Result<UInt64, DriverError>
  {
    if offset == 0x0c { return .success(Self.rootExit.u1 | Self.rootExit.u2 << 16) }
    if isPowerManagement(offset) { return .success(held[offset] ?? 0) }
    return inner.load(offset: offset, width: width, ordering: ordering)
  }
  func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
    -> Result<Void, DriverError>
  {
    if isPowerManagement(offset) {
      held[offset] = value
      return .success(())
    }
    return inner.store(offset: offset, width: width, value: value, ordering: ordering)
  }
}

final class LinkPowerTests: XCTestCase {
  // MARK: What a device says

  /// A BOS descriptor with a USB 2.0 Extension and a SuperSpeed capability.
  private func bos(attributes: UInt32 = 1 << 1, u1: UInt8 = 10, u2: UInt16 = 32) -> [UInt8] {
    [
      5, 0x0f, 22, 0, 2,
      7, 0x10, 2, UInt8(attributes & 0xff), UInt8(attributes >> 8 & 0xff), 0, 0,
      10, 0x10, 3, 0, 0x0e, 0, 1, u1, UInt8(u2 & 0xff), UInt8(u2 >> 8),
    ]
  }

  func testCapabilitiesAreReadFromASoundDescriptorOnly() throws {
    let plain = try XCTUnwrap(UsbLinkCapabilities(bos: bos()))
    XCTAssertTrue(plain.l1)
    XCTAssertFalse(plain.besl)
    XCTAssertNil(plain.baselineBESL)
    XCTAssertEqual(plain.u1ExitMicroseconds, 10)
    XCTAssertEqual(plain.u2ExitMicroseconds, 32)

    // BESL supported, baseline 3 and deep 9 both given.
    let tuned = try XCTUnwrap(
      UsbLinkCapabilities(bos: bos(attributes: 1 << 1 | 1 << 2 | 1 << 3 | 1 << 4 | 3 << 8 | 9 << 12)))
    XCTAssertTrue(tuned.besl)
    XCTAssertEqual(tuned.baselineBESL, 3)
    XCTAssertEqual(tuned.deepBESL, 9)
    // Recommended values mean nothing from a device without BESL.
    let stray = try XCTUnwrap(UsbLinkCapabilities(bos: bos(attributes: 1 << 1 | 1 << 3 | 3 << 8)))
    XCTAssertNil(stray.baselineBESL)

    // A descriptor cut short, one that counts capabilities it does not
    // have, one whose capability overruns it, and exit latencies in the
    // reserved range are all refused whole.
    let sound = bos()
    XCTAssertNil(UsbLinkCapabilities(bos: Array(sound.dropLast())))
    var miscounted = sound
    miscounted[4] = 3
    XCTAssertNil(UsbLinkCapabilities(bos: miscounted))
    var overrun = sound
    overrun[12] = 11
    XCTAssertNil(UsbLinkCapabilities(bos: overrun))
    XCTAssertNil(UsbLinkCapabilities(bos: bos(u1: 11)))
    XCTAssertNil(UsbLinkCapabilities(bos: bos(u2: 0x0800)))
    XCTAssertNil(UsbLinkCapabilities(bos: []))
    // Capabilities the driver does not know are stepped over.
    let extended = [5, 0x0f, 13, 0, 2, 4, 0x10, 0x7f, 0, 4, 0x10, 0x7e, 0] as [UInt8]
    XCTAssertEqual(UsbLinkCapabilities(bos: extended), UsbLinkCapabilities())
  }

  // MARK: USB 3 plans

  private func plan(
    device: (u1: UInt32, u2: UInt32), root: (u1: UInt32, u2: UInt32) = (0, 0),
    intervals: [UInt64] = []
  ) -> Usb3LinkPlan? {
    let parameters = Usb3LinkParameters(
      device: device, hub: root, hubParameters: Usb3LinkParameters(), hubsAbove: 0)
    return Usb3LinkPlan(parameters: parameters, device: device, serviceIntervals: intervals)
  }

  func testADeviceOnARootPortSleepsAfterItsOwnExitLatency() throws {
    let direct = try XCTUnwrap(plan(device: (10, 32)))
    // The device is told what it takes the path to wake, and neither
    // timeout is shorter than that.
    XCTAssertEqual(direct.exitLatencies, [10, 10, 32, 0, 32, 0])
    XCTAssertGreaterThanOrEqual(UInt32(direct.u1Timeout), 10)
    XCTAssertGreaterThanOrEqual(UInt32(direct.u2Timeout) * 256, 32)
    XCTAssertEqual(direct.maxExitLatencyMicroseconds, 32)

    // A slower root port sets the pace of the link.
    let slowRoot = try XCTUnwrap(plan(device: (10, 32), root: (10, 500)))
    XCTAssertEqual(slowRoot.exitLatencies, [10, 10, 0xf4, 0x01, 0xf4, 0x01])
    XCTAssertEqual(slowRoot.maxExitLatencyMicroseconds, 500)
    XCTAssertGreaterThanOrEqual(UInt32(slowRoot.u2Timeout) * 256, 500)
  }

  func testAStateTheDeviceDoesNotImplementOrCannotAffordStaysOff() throws {
    // No exit latency for a state: the device does not have it.
    let onlyU2 = try XCTUnwrap(plan(device: (0, 32)))
    XCTAssertEqual(onlyU2.u1Timeout, 0)
    XCTAssertNotEqual(onlyU2.u2Timeout, 0)
    XCTAssertNil(plan(device: (0, 0)))

    // An endpoint served every 125 microseconds outruns a 500 microsecond
    // U2 exit but not a 10 microsecond U1 exit.
    let streaming = try XCTUnwrap(plan(device: (10, 500), intervals: [125_000, 1_000_000]))
    XCTAssertNotEqual(streaming.u1Timeout, 0)
    XCTAssertEqual(streaming.u2Timeout, 0)
    XCTAssertEqual(streaming.maxExitLatencyMicroseconds, 10)
    // Served as often as the path wakes: nothing is left.
    XCTAssertNil(plan(device: (10, 500), root: (10, 2047), intervals: [125_000, 8000]))
  }

  func testEveryHubOnTheWayAddsToTheLatency() throws {
    var above = Usb3LinkParameters()
    var hub: (u1: UInt32, u2: UInt32) = (0, 0)
    var last: Usb3LinkParameters?
    for depth in 0..<5 {
      let parameters = Usb3LinkParameters(
        device: (10, 300), hub: hub, hubParameters: above, hubsAbove: depth)
      if let last {
        XCTAssertGreaterThan(parameters.u1.maxExit, last.u1.maxExit)
        XCTAssertGreaterThan(parameters.u2.maxExit, last.u2.maxExit)
        XCTAssertGreaterThan(parameters.u1.systemExit, last.u1.systemExit)
        XCTAssertGreaterThan(parameters.u2.systemExit, last.u2.systemExit)
      }
      // The device never hears the answer before its path is awake.
      XCTAssertGreaterThanOrEqual(parameters.u1.systemExit, parameters.u1.pathExit)
      XCTAssertGreaterThanOrEqual(parameters.u2.pathExit, 300_000)
      let plan = try XCTUnwrap(
        Usb3LinkPlan(parameters: parameters, device: (10, 300), serviceIntervals: []))
      XCTAssertGreaterThanOrEqual(
        UInt64(plan.maxExitLatencyMicroseconds) * 1000, parameters.u2.maxExit)
      last = parameters
      above = parameters
      hub = (10, 300)
    }
  }

  // MARK: USB 2 plans

  func testAUsb2PlanSpeaksThePortsEncoding() throws {
    var device = UsbLinkCapabilities()
    XCTAssertNil(Usb2LinkPlan(device: device, portSpeaksBESL: true, portExitMicroseconds: 0))
    device.l1 = true

    // A plain L1 device on a HIRD port: the port's own resume time, in 75
    // microsecond steps above 50.
    let quick = try XCTUnwrap(
      Usb2LinkPlan(device: device, portSpeaksBESL: false, portExitMicroseconds: 40))
    let slow = try XCTUnwrap(
      Usb2LinkPlan(device: device, portSpeaksBESL: false, portExitMicroseconds: 300))
    XCTAssertFalse(quick.usesBESL)
    XCTAssertEqual(quick.exitEncoding, 0)
    XCTAssertGreaterThanOrEqual(50 + 75 * UInt32(slow.exitEncoding), 300)
    XCTAssertLessThan(50 + 75 * (UInt32(slow.exitEncoding) - 1), 300)
    let slowest = try XCTUnwrap(
      Usb2LinkPlan(device: device, portSpeaksBESL: false, portExitMicroseconds: 60000))
    XCTAssertEqual(slowest.exitEncoding, 15)

    // On a BESL port the device's recommendation is used as given, and
    // the controller is told the latency it stands for.
    device.besl = true
    device.baselineBESL = 6
    device.deepBESL = 11
    let tuned = try XCTUnwrap(
      Usb2LinkPlan(device: device, portSpeaksBESL: true, portExitMicroseconds: 300))
    XCTAssertTrue(tuned.usesBESL)
    XCTAssertEqual(tuned.exitEncoding, 6)
    XCTAssertEqual(tuned.maxExitLatencyMicroseconds, Usb2LinkPlan.beslMicroseconds[6])
    XCTAssertEqual(tuned.deepBESL, 11)
    // A BESL device on a HIRD port: its recommendation on top of the
    // port's need, never past the field.
    let mixed = try XCTUnwrap(
      Usb2LinkPlan(device: device, portSpeaksBESL: false, portExitMicroseconds: 300))
    XCTAssertGreaterThan(mixed.exitEncoding, 6)
    XCTAssertLessThanOrEqual(mixed.exitEncoding, 15)
  }

  // MARK: On the bus

  private static let disk = ["-drive", "if=none,id=disk,driver=null-co,size=1M,read-zeroes=on"]
  private func bringUp(_ devices: [String], capable: Bool) throws -> (
    Machine, XHCIController, LinkCapableRegisters?, [UsbDeviceInfo]
  ) {
    let machine = try Machine(devices: devices, extra: Self.disk)
    let capableRegisters = capable ? try LinkCapableRegisters(machine) : nil
    let registers: any MmioRegisterBackend = capableRegisters ?? machine.registers
    let controller = try XHCIController(registers: registers, memory: machine, delay: machine)
    var attached: [UsbDeviceInfo] = []
    for case .attached(let info) in try controller.service().get().events { attached.append(info) }
    return (machine, controller, capableRegisters, attached)
  }
  private func word(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
    (0..<4).reduce(0) { $0 | UInt64(bytes[offset + $1]) << UInt64(8 * $1) }
  }
  /// The exit latency the controller itself holds for a slot, read from
  /// the device context it owns.
  private func controllerExitLatency(_ machine: Machine, slot: UInt8) throws -> UInt32 {
    let registers = machine.registers
    let operational = try registers.load(offset: 0, width: .u32, ordering: .relaxed).get() & 0xff
    let low = try registers.load(offset: operational + 0x30, width: .u32, ordering: .relaxed).get()
    let high = try registers.load(offset: operational + 0x34, width: .u32, ordering: .relaxed).get()
    let entry = try machine.read((low & ~0x3f) | high << 32 + 8 * UInt64(slot), count: 8).get()
    let context = try machine.read(word(entry, 0) | word(entry, 4) << 32, count: 8).get()
    return UInt32(word(context, 4) & 0xffff)
  }
  private func alive(_ controller: XHCIController, _ info: UsbDeviceInfo) throws {
    let again = try controller.control(
      slot: info.slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0),
      .input(length: 18)
    ).get()
    XCTAssertEqual(again.status, .completed)
    XCTAssertEqual(again.data.count, 18)
  }

  func testAPortThatHoldsNoTimeoutsLeavesTheLinkAwake() throws {
    // QEMU as it is: a SuperSpeed device that describes its exit
    // latencies, on a controller whose ports take no timeouts.
    let (machine, controller, _, devices) = try bringUp(
      ["usb-storage,bus=xhci.0,port=1,drive=disk", "usb-kbd,bus=xhci.0,port=2"], capable: false)
    defer { machine.stop() }
    XCTAssertEqual(devices.count, 2)
    for device in devices {
      XCTAssertFalse(device.linkPower.isEnabled)
      XCTAssertEqual(controller.linkPower(slot: device.slot), UsbLinkPower())
      XCTAssertEqual(try controllerExitLatency(machine, slot: device.slot), 0)
      try alive(controller, device)
      // Asking for it changes nothing and is not an error.
      XCTAssertFalse(
        try controller.setLinkPowerManagement(slot: device.slot, enabled: true).get().isEnabled)
    }
  }

  func testASuperSpeedDeviceIsGivenItsSleepStatesAndLosesThemWhileSuspended() throws {
    let (machine, controller, registers, devices) = try bringUp(
      ["usb-storage,bus=xhci.0,port=1,drive=disk,id=stick", "usb-kbd,bus=xhci.0,port=2"],
      capable: true)
    defer { machine.stop() }
    let capable = try XCTUnwrap(registers)
    let disk = try XCTUnwrap(devices.first { $0.speed == .superSpeed })
    let keyboard = try XCTUnwrap(devices.first { $0.speed != .superSpeed })
    let port = try XCTUnwrap(disk.portPath.bytes.first)

    // The keyboard predates link power management and is left alone.
    XCTAssertFalse(keyboard.linkPower.isEnabled)
    try alive(controller, keyboard)

    // The disk: both states on, the port waits at least as long as the
    // link takes to wake (the slower of the device and the root port),
    // and the controller was told the same latency the driver reports.
    let power = disk.linkPower
    XCTAssertTrue(power.u1)
    XCTAssertTrue(power.u2)
    XCTAssertEqual(controller.linkPower(slot: disk.slot), power)
    let held = capable.powerManagement(port: port)
    XCTAssertGreaterThanOrEqual(held & 0xff, 10)
    XCTAssertGreaterThanOrEqual((held >> 8 & 0xff) * 256, UInt32(LinkCapableRegisters.rootExit.u2))
    XCTAssertGreaterThanOrEqual(
      power.maxExitLatencyMicroseconds, UInt32(LinkCapableRegisters.rootExit.u2))
    XCTAssertEqual(try controllerExitLatency(machine, slot: disk.slot), power.maxExitLatencyMicroseconds)
    try alive(controller, disk)

    // A class driver that cannot afford the latency switches it off.
    let off = try controller.setLinkPowerManagement(slot: disk.slot, enabled: false).get()
    XCTAssertEqual(off, UsbLinkPower())
    XCTAssertEqual(capable.powerManagement(port: port) & 0xffff, 0)
    XCTAssertEqual(try controllerExitLatency(machine, slot: disk.slot), 0)
    // Suspended and resumed meanwhile, it stays off.
    _ = try controller.suspend(slot: disk.slot, remoteWakeup: false).get()
    try controller.resume(slot: disk.slot).get()
    XCTAssertEqual(capable.powerManagement(port: port) & 0xffff, 0)
    let on = try controller.setLinkPowerManagement(slot: disk.slot, enabled: true).get()
    XCTAssertEqual(on, power)
    XCTAssertEqual(capable.powerManagement(port: port), held)

    // A suspended link is in U3 and nothing else: the timeouts are gone
    // for as long as it sleeps and back when it runs.
    _ = try controller.suspend(slot: disk.slot, remoteWakeup: false).get()
    XCTAssertEqual(capable.powerManagement(port: port) & 0xffff, 0)
    XCTAssertEqual(controller.linkPower(slot: disk.slot), UsbLinkPower())
    try controller.resume(slot: disk.slot).get()
    XCTAssertEqual(capable.powerManagement(port: port), held)
    XCTAssertEqual(controller.linkPower(slot: disk.slot), power)
    XCTAssertEqual(try controllerExitLatency(machine, slot: disk.slot), power.maxExitLatencyMicroseconds)
    try alive(controller, disk)

    // Unplugged: the port keeps nothing of the device for the next one.
    try machine.unplug(id: "stick")
    let events = try controller.service().get().events
    XCTAssertTrue(events.contains { if case .detached(disk.slot) = $0 { true } else { false } })
    XCTAssertEqual(capable.powerManagement(port: port) & 0xffff, 0)
    XCTAssertNil(controller.linkPower(slot: disk.slot))
  }

  /// Benchmark: switching a device's link power management off and on
  /// costs the same however often it has been done.
  func testSwitchingCostStaysFlat() throws {
    let (machine, controller, _, devices) = try bringUp(
      ["usb-storage,bus=xhci.0,port=1,drive=disk"], capable: true)
    defer { machine.stop() }
    let disk = try XCTUnwrap(devices.first)
    var rounds: [UInt64] = []
    for _ in 0..<150 {
      let exchanges = machine.exchanges
      XCTAssertFalse(
        try controller.setLinkPowerManagement(slot: disk.slot, enabled: false).get().isEnabled)
      XCTAssertTrue(
        try controller.setLinkPowerManagement(slot: disk.slot, enabled: true).get().isEnabled)
      rounds.append(machine.exchanges - exchanges)
    }
    let early = rounds[..<50].reduce(0, +), late = rounds[100...].reduce(0, +)
    print("link power off and on: \(late / 50) register and memory accesses")
    // Ring wraps come and go; beyond them nothing grows.
    XCTAssertLessThanOrEqual(late * 10, early * 11)
  }
}
