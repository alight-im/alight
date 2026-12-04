import HIDInput
import TarwinDeviceKit
import TarwinIPC
import UsbHID
import UsbHost
import XCTest

final class ControllerTests: XCTestCase {
  private func bringUp(_ devices: [String], extra: [String] = []) throws -> (
    Machine, XHCIController, [UsbDeviceInfo]
  ) {
    let machine = try Machine(devices: devices, extra: extra)
    let controller = try XHCIController(registers: machine.registers, memory: machine, delay: machine)
    let (events, completions) = try controller.service().get()
    XCTAssertTrue(completions.isEmpty)
    var attached: [UsbDeviceInfo] = []
    for event in events {
      guard case .attached(let info) = event else {
        XCTFail("unexpected \(event)")
        continue
      }
      attached.append(info)
    }
    return (machine, controller, attached)
  }
  private func text(_ value: PropertyValue?) -> String? {
    if case .string(let string)? = value { return string }
    return nil
  }
  private func hid(_ info: UsbDeviceInfo) throws -> UsbHIDInterface {
    try XCTUnwrap(
      UsbHIDInterface(configuration: info.configuration, bytes: info.configurationBytes, number: 0))
  }
  private func drain(_ ring: inout RingEndpoint, _ reader: inout InputReportReader) -> [InputEvent]
  {
    var events: [InputEvent] = []
    var record = RingRecord()
    while case .transferred = ring.pop(into: &record) {
      if let event = reader.accept(record) { events.append(event) }
    }
    return events
  }

  func testEnumeratesTheTreeBehindAHub() throws {
    let (machine, controller, devices) = try bringUp(
      [
        "usb-hub,bus=xhci.0,port=1", "usb-kbd,bus=xhci.0,port=1.2",
        "usb-mouse,bus=xhci.0,port=1.5", "usb-tablet,bus=xhci.0,port=2",
        "usb-storage,bus=xhci.0,port=3,drive=disk,serial=TARWIN-0042",
      ], extra: ["-drive", "if=none,id=disk,driver=null-co,size=1M,read-zeroes=on"])
    defer { machine.stop() }
    XCTAssertEqual(devices.count, 5)
    let hub = try XCTUnwrap(devices.first { $0.isHub })
    XCTAssertEqual(hub.portPath.bytes.count, 1)
    let below = devices.filter { $0.portPath.bytes.count == 2 }
    XCTAssertEqual(below.count, 2)
    // Children sit on the hub's path, at the ports they were plugged into,
    // and are published after the hub they hang from.
    XCTAssertEqual(Set(below.map { $0.portPath.bytes[1] }), [2, 5])
    for child in below {
      XCTAssertEqual(child.portPath.bytes[0], hub.portPath.bytes[0])
      XCTAssertEqual(child.interfaces.count, 1)
      XCTAssertEqual(child.configuration.interfaces.first?.interfaceClass, 3)
      XCTAssertGreaterThan(
        try XCTUnwrap(devices.firstIndex { $0.slot == child.slot }),
        try XCTUnwrap(devices.firstIndex { $0.slot == hub.slot }))
    }
    // The serial the device was given is the one published.
    let storage = try XCTUnwrap(
      devices.first { $0.configuration.interfaces.first?.interfaceClass == 8 })
    XCTAssertEqual(storage.node.serial, Array("TARWIN-0042".utf8))
    XCTAssertEqual(Set(devices.map(\.slot)).count, 5)
    XCTAssertEqual(Set(devices.map { $0.portPath.bytes }).count, 5)

    // What was read during enumeration is what the device says when asked
    // again through the family.
    for device in devices {
      let again = try controller.control(
        slot: device.slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0),
        .input(length: 18)
      ).get()
      XCTAssertEqual(again.status, .completed)
      XCTAssertEqual(
        UsbDeviceDescriptor(bytes: again.data, speed: device.speed)?.product,
        device.descriptor.product)
      let current = try controller.control(
        slot: device.slot, UsbSetup(requestType: 0x80, request: 8, value: 0, index: 0),
        .input(length: 1)
      ).get()
      XCTAssertEqual(current.data, [device.configuration.configurationValue])
    }
    // Nothing changed, so nothing more is reported.
    let (events, _) = try controller.service().get()
    XCTAssertTrue(events.isEmpty)
  }

  func testKeyboardReportsReachTheInputRingWithMonotonicTime() throws {
    let (machine, controller, devices) = try bringUp([
      "usb-hub,bus=xhci.0,port=1", "usb-kbd,bus=xhci.0,port=1.1",
    ])
    defer { machine.stop() }
    let keyboard = try XCTUnwrap(devices.first { !$0.isHub })
    let memory = RingMemory()
    var driver = try UsbHIDDriver(
      controller: controller, device: keyboard, interface: try hid(keyboard),
      writer: memory.writer(device: 7), tag: 99)
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: 64)
    XCTAssertEqual(driver.device.descriptor.applications.first, HIDUsage(page: 1, id: 6))

    var seen: [InputEvent] = []
    var stamps: [UInt64] = []
    // A system monotonic clock need not share the controller frame counter's
    // epoch; the large base makes writing bus time to the ring visible here.
    let stampBase: UInt64 = 5_000_000_000_000
    for (code, down) in [("a", true), ("a", false), ("shift", true), ("b", true)] {
      try machine.key(code, down: down)
      machine.wait(microseconds: 20_000)
      let (events, completions) = try controller.service().get()
      XCTAssertTrue(events.isEmpty)
      XCTAssertEqual(completions.map(\.tag), [99])
      let observed = stampBase + machine.waited * 1000
      stamps.append(observed)
      for completion in completions {
        _ = try driver.completed(completion, timestampNanoseconds: observed).get()
      }
      seen += drain(&consumer, &reader)
    }
    XCTAssertEqual(seen.count, 4)
    XCTAssertEqual(seen.map(\.timestampNanoseconds), stamps)
    XCTAssertTrue(seen.allSatisfy { $0.device == 7 && $0.kind == .input && !$0.followsLoss })
    let descriptor = driver.device.descriptor
    func pressed(_ event: InputEvent) throws -> Set<UInt32> {
      let report = try HIDReport(event.report, kind: .input, descriptor: descriptor)
      var usages: Set<UInt32> = []
      report.forEachControl(in: descriptor) { usage, value, _ in
        if value != 0, usage.rawValue >> 16 == 7 { usages.insert(usage.rawValue & 0xffff) }
      }
      return usages
    }
    XCTAssertEqual(try pressed(seen[0]), [0x04])
    XCTAssertEqual(try pressed(seen[1]), [])
    XCTAssertEqual(try pressed(seen[2]), [0xe1])
    XCTAssertEqual(try pressed(seen[3]), [0xe1, 0x05])
    // Timestamps are the monotonic time at which the interrupt path observed
    // the reports: they advance by the virtual time that passed between them.
    for (earlier, later) in zip(seen, seen.dropFirst()) {
      let gap = later.timestampNanoseconds - earlier.timestampNanoseconds
      XCTAssertGreaterThanOrEqual(gap, 19_000_000)
      XCTAssertLessThanOrEqual(gap, 40_000_000)
    }

    // The controller's frame counter wraps every two seconds; using the
    // monotonic interrupt clock leaves a long idle stretch measured whole.
    machine.wait(microseconds: 7_000_000)
    try machine.key("b", down: false)
    machine.wait(microseconds: 20_000)
    let lateObserved = stampBase + machine.waited * 1000
    for completion in try controller.service().get().completions {
      _ = try driver.completed(completion, timestampNanoseconds: lateObserved).get()
    }
    let late = try XCTUnwrap(drain(&consumer, &reader).first)
    XCTAssertEqual(late.timestampNanoseconds, lateObserved)
    let idle = late.timestampNanoseconds - seen[3].timestampNanoseconds
    XCTAssertGreaterThanOrEqual(idle, 7_000_000_000)
    XCTAssertLessThanOrEqual(idle, 7_100_000_000)

    // An output report built from the descriptor is accepted by the device,
    // and one the descriptor does not describe never reaches it.
    var lights = try XCTUnwrap(HIDReportBuilder(.output, reportID: 0, descriptor: descriptor))
    try lights.set(HIDUsage(page: 8, id: 2), to: 1, descriptor: descriptor)
    try driver.device.send(lights.bytes).get()
    guard case .failure(.invalidRequest) = driver.device.send([1, 2, 3, 4, 5, 6, 7]) else {
      return XCTFail("an output report of the wrong size was sent")
    }
  }

  func testPointerMotionArrivesAsRelativeAxes() throws {
    let (machine, controller, devices) = try bringUp(["usb-mouse,bus=xhci.0,port=2"])
    defer { machine.stop() }
    let memory = RingMemory()
    var driver = try UsbHIDDriver(
      controller: controller, device: devices[0], interface: try hid(devices[0]),
      writer: memory.writer(device: 1), tag: 5)
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: 64)
    try machine.pointer(dx: 9, dy: -4)
    machine.wait(microseconds: 20_000)
    for completion in try controller.service().get().completions {
      _ = try driver.completed(completion, timestampNanoseconds: machine.waited * 1000).get()
    }
    let event = try XCTUnwrap(drain(&consumer, &reader).first)
    let descriptor = driver.device.descriptor
    let report = try HIDReport(event.report, kind: .input, descriptor: descriptor)
    var axes: [UInt32: Int64] = [:]
    report.forEachControl(in: descriptor) { usage, value, _ in axes[usage.rawValue] = Int64(value) }
    XCTAssertEqual(axes[HIDUsage(page: 1, id: 0x30).rawValue], 9)
    XCTAssertEqual(axes[HIDUsage(page: 1, id: 0x31).rawValue], -4)
  }

  func testPluggingAndUnpluggingPublishesAndRetractsWithoutLeaking() throws {
    let (machine, controller, devices) = try bringUp(["usb-hub,bus=xhci.0,port=1"])
    defer { machine.stop() }
    XCTAssertEqual(devices.count, 1)
    var steady: Int?
    for round in 0..<4 {
      // Alternate between a root port and a hub port.
      try machine.plug("usb-kbd", id: "k\(round)", port: round % 2 == 0 ? "2" : "1.3")
      machine.wait(microseconds: 300_000)
      let (arrived, _) = try controller.service().get()
      guard arrived.count == 1, case .attached(let info) = arrived[0] else {
        return XCTFail("round \(round): \(arrived)")
      }
      let endpoint = try hid(info).input.address
      try controller.submit(slot: info.slot, endpoint: endpoint, .input(length: 8), tag: 1).get()
      try controller.submit(slot: info.slot, endpoint: endpoint, .input(length: 8), tag: 2).get()

      try machine.unplug(id: "k\(round)")
      machine.wait(microseconds: 300_000)
      let (left, completions) = try controller.service().get()
      guard left.count == 1, case .detached(let slot) = left[0] else {
        return XCTFail("round \(round): \(left)")
      }
      XCTAssertEqual(slot, info.slot)
      // Transfers in flight end with the removal, in the order submitted.
      XCTAssertEqual(completions.map(\.tag), [1, 2])
      XCTAssertTrue(completions.allSatisfy { $0.status == .deviceRemoved })
      guard
        case .failure(.deviceRemoved) = controller.submit(
          slot: info.slot, endpoint: endpoint, .input(length: 8), tag: 3)
      else { return XCTFail("a removed device accepted a transfer") }
      if round >= 2 {
        if let steady { XCTAssertEqual(machine.live.count, steady, "round \(round)") }
        steady = machine.live.count
      }
    }
  }

  func testUnpluggingAHubRetractsEverythingBelowItFirst() throws {
    let (machine, controller, devices) = try bringUp(["usb-tablet,bus=xhci.0,port=4"])
    defer { machine.stop() }
    XCTAssertEqual(devices.count, 1)
    try machine.plug("usb-hub", id: "hub", port: "1")
    try machine.plug("usb-hub", id: "inner", port: "1.1")
    try machine.plug("usb-kbd", id: "kbd", port: "1.1.4")
    try machine.plug("usb-mouse", id: "mouse", port: "1.2")
    var attached: [UsbDeviceInfo] = []
    for _ in 0..<6 {
      machine.wait(microseconds: 300_000)
      for case .attached(let info) in try controller.service().get().events { attached.append(info) }
    }
    XCTAssertEqual(attached.count, 4)
    XCTAssertEqual(attached.map { $0.portPath.bytes.count }.max(), 3)
    try machine.unplug(id: "hub")
    machine.wait(microseconds: 300_000)
    var gone: [UInt8] = []
    for case .detached(let slot) in try controller.service().get().events { gone.append(slot) }
    XCTAssertEqual(Set(gone), Set(attached.map(\.slot)))
    let depth = Dictionary(uniqueKeysWithValues: attached.map { ($0.slot, $0.portPath.bytes.count) })
    let outer = try XCTUnwrap(gone.last)
    XCTAssertEqual(depth[outer], 1, "the hub itself goes last")
    // The device that was not below the hub still works.
    let alive = try controller.control(
      slot: devices[0].slot, UsbSetup(requestType: 0x80, request: 0, value: 0, index: 0),
      .input(length: 2)
    ).get()
    XCTAssertEqual(alive.status, .completed)
  }

  func testBulkTransfersCarryACommandItsDataAndItsStatus() throws {
    let (machine, controller, devices) = try bringUp(
      ["usb-storage,bus=xhci.0,port=1,drive=disk"],
      extra: ["-drive", "if=none,id=disk,driver=null-co,size=4M,read-zeroes=on"])
    defer { machine.stop() }
    let disk = devices[0]
    let endpoints = try XCTUnwrap(disk.configuration.interfaces.first).endpoints
    let bulkIn = try XCTUnwrap(endpoints.first { $0.isInput }).address
    let bulkOut = try XCTUnwrap(endpoints.first { !$0.isInput }).address
    func wrapper(tag: UInt32, length: UInt32, input: Bool, _ block: [UInt8]) -> [UInt8] {
      var bytes: [UInt8] = [0x55, 0x53, 0x42, 0x43]
      for value in [tag, length] { for shift in [0, 8, 16, 24] { bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) } }
      bytes += [input ? 0x80 : 0, 0, UInt8(block.count)]
      return bytes + block + [UInt8](repeating: 0, count: 16 - block.count)
    }
    func status(tag: UInt32) throws -> UInt8 {
      let done = try controller.transfer(slot: disk.slot, endpoint: bulkIn, .input(length: 13)).get()
      XCTAssertEqual(done.status, .completed)
      XCTAssertEqual(Array(done.data.prefix(4)), [0x55, 0x53, 0x42, 0x53])
      XCTAssertEqual(done.data[4], UInt8(truncatingIfNeeded: tag))
      return try XCTUnwrap(done.data.last)
    }
    // INQUIRY, asking for more than the device has: a short transfer says
    // how much actually arrived.
    let sent = try controller.transfer(
      slot: disk.slot, endpoint: bulkOut,
      .output(wrapper(tag: 0x11, length: 36, input: true, [0x12, 0, 0, 0, 36, 0]))
    ).get()
    XCTAssertEqual(sent.status, .completed)
    XCTAssertEqual(sent.transferred, 31)
    let inquiry = try controller.transfer(slot: disk.slot, endpoint: bulkIn, .input(length: 4096))
      .get()
    XCTAssertEqual(inquiry.status, .completed)
    XCTAssertEqual(inquiry.data.count, 36)
    XCTAssertEqual(inquiry.transferred, 36)
    XCTAssertEqual(String(decoding: inquiry.data[8..<12], as: UTF8.self), "QEMU")
    XCTAssertEqual(try status(tag: 0x11), 0)

    // A freshly attached SCSI unit answers its first commands with a unit
    // attention; ask until it is ready, as a storage driver does.
    for attempt in 0..<4 {
      _ = try controller.transfer(
        slot: disk.slot, endpoint: bulkOut,
        .output(wrapper(tag: 0x20 + UInt32(attempt), length: 0, input: false, [0, 0, 0, 0, 0, 0]))
      ).get()
      if try status(tag: 0x20 + UInt32(attempt)) == 0 { break }
      _ = try controller.transfer(
        slot: disk.slot, endpoint: bulkOut,
        .output(wrapper(tag: 0x30, length: 18, input: true, [3, 0, 0, 0, 18, 0]))
      ).get()
      _ = try controller.transfer(slot: disk.slot, endpoint: bulkIn, .input(length: 18)).get()
      _ = try status(tag: 0x30)
    }

    // A write and a read of a transfer that spans several 64 KiB
    // boundaries. The null drive reads zeroes, so what is checked is that
    // every byte moved and the device agreed.
    let blocks: UInt16 = 600
    let payload = [UInt8]((0..<Int(blocks) * 512).map { UInt8(truncatingIfNeeded: $0 &* 31) })
    _ = try controller.transfer(
      slot: disk.slot, endpoint: bulkOut,
      .output(
        wrapper(
          tag: 0x12, length: UInt32(payload.count), input: false,
          [0x2a, 0, 0, 0, 0, 0, 0, UInt8(blocks >> 8), UInt8(blocks & 0xff), 0]))
    ).get()
    let written = try controller.transfer(slot: disk.slot, endpoint: bulkOut, .output(payload)).get()
    XCTAssertEqual(written.status, .completed)
    XCTAssertEqual(written.transferred, payload.count)
    XCTAssertEqual(try status(tag: 0x12), 0)
    _ = try controller.transfer(
      slot: disk.slot, endpoint: bulkOut,
      .output(
        wrapper(
          tag: 0x13, length: UInt32(payload.count), input: true,
          [0x28, 0, 0, 0, 0, 0, 0, UInt8(blocks >> 8), UInt8(blocks & 0xff), 0]))
    ).get()
    let readBack = try controller.transfer(
      slot: disk.slot, endpoint: bulkIn, .input(length: payload.count)
    ).get()
    XCTAssertEqual(readBack.status, .completed)
    XCTAssertEqual(readBack.data, [UInt8](repeating: 0, count: payload.count))
    XCTAssertEqual(try status(tag: 0x13), 0)

    // Clearing a halt resets the endpoint on both sides and leaves it usable.
    try controller.clearHalt(slot: disk.slot, endpoint: bulkIn).get()
    try controller.clearHalt(slot: disk.slot, endpoint: bulkOut).get()
    _ = try controller.transfer(
      slot: disk.slot, endpoint: bulkOut,
      .output(wrapper(tag: 0x14, length: 0, input: false, [0, 0, 0, 0, 0, 0]))
    ).get()
    XCTAssertEqual(try status(tag: 0x14), 0)

    // Transfers the endpoint cannot carry are refused before the wire.
    guard
      case .failure(.invalidRequest) = controller.transfer(
        slot: disk.slot, endpoint: bulkIn, .output([1]))
    else { return XCTFail("an OUT transfer was queued on an IN endpoint") }
    guard
      case .failure(.invalidRequest) = controller.transfer(
        slot: disk.slot, endpoint: 0x8f, .input(length: 1))
    else { return XCTFail("a transfer was queued on an endpoint the device lacks") }
    guard
      case .failure(.invalidRequest) = controller.transfer(
        slot: disk.slot, endpoint: bulkIn, .input(length: UsbHostLimits.transferBytes + 1))
    else { return XCTFail("an oversized transfer was queued") }
  }

  func testAStalledRequestLeavesTheDeviceUsable() throws {
    let (machine, controller, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let slot = devices[0].slot
    for _ in 0..<3 {
      let refused = try controller.control(
        slot: slot, UsbSetup(requestType: 0x80, request: 6, value: 0x7f00, index: 0),
        .input(length: 64)
      ).get()
      XCTAssertEqual(refused.status, .stalled)
      XCTAssertTrue(refused.data.isEmpty)
      let fine = try controller.control(
        slot: slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0),
        .input(length: 18)
      ).get()
      XCTAssertEqual(fine.status, .completed)
      XCTAssertEqual(fine.data.count, 18)
    }
  }

  /// Control requests queued behind one the device refuses are other
  /// callers' requests: each still runs, in order, wherever the ring wraps.
  func testAStallDoesNotTakeQueuedControlRequestsWithIt() throws {
    let (machine, controller, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let slot = devices[0].slot
    var seen: [UsbCompletion] = []
    var tag: UInt64 = 0
    for _ in 0..<60 {
      for _ in 0..<2 {
        try controller.submitControl(
          slot: slot, UsbSetup(requestType: 0x80, request: 6, value: 0x7f00, index: 0),
          .input(length: 64), tag: tag
        ).get()
        try controller.submitControl(
          slot: slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0),
          .input(length: 18), tag: tag + 1
        ).get()
        tag += 2
      }
      // A waited request queued behind them is not lost to their stalls either.
      let waited = try controller.control(
        slot: slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0),
        .input(length: 18)
      ).get()
      XCTAssertEqual(waited.status, .completed)
      XCTAssertEqual(waited.data.count, 18)
      seen += try controller.service().get().completions
    }
    XCTAssertEqual(seen.map(\.tag), Array(0..<tag))
    for completion in seen {
      XCTAssertEqual(completion.status, completion.tag % 2 == 0 ? .stalled : .completed)
      XCTAssertEqual(completion.data.count, completion.tag % 2 == 0 ? 0 : 18)
    }
  }

  func testCancelledAndTimedOutTransfersGiveTheEndpointBack() throws {
    let (machine, controller, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let slot = devices[0].slot
    let endpoint = try hid(devices[0]).input.address
    try controller.submit(slot: slot, endpoint: endpoint, .input(length: 8), tag: 41).get()
    try controller.submit(slot: slot, endpoint: endpoint, .input(length: 8), tag: 42).get()
    try controller.cancel(slot: slot, endpoint: endpoint).get()
    let cancelled = try controller.service().get().completions
    XCTAssertEqual(cancelled.map(\.tag), [41, 42])
    XCTAssertTrue(cancelled.allSatisfy { $0.status == .cancelled })

    // No key is pressed, so a waited transfer runs out of time; the wait is
    // the one asked for, not a multiple of it.
    let before = machine.waited
    let silent = try controller.transfer(
      slot: slot, endpoint: endpoint, .input(length: 8), timeoutMicroseconds: 50_000
    ).get()
    XCTAssertEqual(silent.status, .timedOut)
    XCTAssertLessThan(machine.waited - before, 100_000)

    try controller.submit(slot: slot, endpoint: endpoint, .input(length: 8), tag: 43).get()
    try machine.key("q", down: true)
    machine.wait(microseconds: 20_000)
    let arrived = try controller.service().get().completions
    XCTAssertEqual(arrived.map(\.tag), [43])
    XCTAssertEqual(arrived.first?.status, .completed)
    XCTAssertEqual(arrived.first?.data.count, 8)
  }

  /// Thousands of transfers wrap the transfer, command and event rings many
  /// times. Prints the cost per transfer, and checks that late transfers
  /// cost what early ones did and that no memory accumulates.
  func testTransferCostStaysFlatAcrossRingWraps() throws {
    let (machine, controller, devices) = try bringUp(["usb-kbd,bus=xhci.0,port=1"])
    defer { machine.stop() }
    let slot = devices[0].slot
    let clock = ContinuousClock()
    func batch(_ count: Int) throws -> Duration {
      try clock.measure {
        for _ in 0..<count {
          let done = try controller.control(
            slot: slot, UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0),
            .input(length: 18)
          ).get()
          XCTAssertEqual(done.data.count, 18)
        }
      }
    }
    _ = try batch(100)
    let live = machine.live.count
    let early = try batch(500)
    _ = try batch(1500)
    let late = try batch(500)
    XCTAssertEqual(machine.live.count, live)
    let perTransfer = late / 500
    print("control transfer through QEMU's xHCI: \(perTransfer) each (\(early / 500) early)")
    XCTAssertLessThan(late, early * 3)
  }
}
