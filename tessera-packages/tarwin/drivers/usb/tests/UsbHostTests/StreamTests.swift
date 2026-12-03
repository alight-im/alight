import TarwinDeviceKit
import UsbHost
import XCTest

/// Bulk streams against QEMU's USB Attached SCSI device: one command pipe
/// and three stream pipes (status, data in, data out), where a command's
/// tag is the stream its data and its status travel on.
final class StreamTests: XCTestCase {
  static let serial = "TARWIN-0042"
  /// A UAS device with one disk behind it. It goes in ahead of `devices`
  /// because the disk hangs from the bus the UAS device makes.
  static func uas(port: Int = 1) -> [String] {
    [
      "-drive", "if=none,id=disk,driver=null-co,size=4M,read-zeroes=on",
      "-device", "usb-uas,id=uas,bus=xhci.0,port=\(port)",
      "-device", "scsi-hd,bus=uas.0,scsi-id=0,lun=0,drive=disk,serial=\(serial)",
    ]
  }
  static let command: UInt8 = 0x01
  static let status: UInt8 = 0x82
  static let dataIn: UInt8 = 0x83
  static let dataOut: UInt8 = 0x04

  /// A command information unit: the tag and a SCSI command block.
  static func commandUnit(tag: UInt16, _ block: [UInt8]) -> [UInt8] {
    [1, 0, UInt8(tag >> 8), UInt8(tag & 0xff), 0, 0, 0, 0] + [UInt8](repeating: 0, count: 8)
      + block + [UInt8](repeating: 0, count: 16 - block.count)
  }
  static let inquiry: [UInt8] = [0x12, 0, 0, 0, 36, 0]
  /// The unit serial number page, which carries the disk's serial.
  static let serialPage: [UInt8] = [0x12, 1, 0x80, 0, 64, 0]
  static let testUnitReady: [UInt8] = [0, 0, 0, 0, 0, 0]
  static let writeOneBlock: [UInt8] = [0x2a, 0, 0, 0, 0, 0, 0, 0, 1, 0]

  private func bringUp() throws -> (Machine, XHCIController, UsbDeviceInfo) {
    let (machine, controller, disk, _) = try bringUpAll([])
    return (machine, controller, disk)
  }
  private func bringUpAll(_ devices: [String]) throws -> (
    Machine, XHCIController, UsbDeviceInfo, [UsbDeviceInfo]
  ) {
    let machine = try Machine(devices: devices, extra: Self.uas())
    let controller = try XHCIController(registers: machine.registers, memory: machine, delay: machine)
    var attached: [UsbDeviceInfo] = []
    for case .attached(let info) in try controller.service().get().events { attached.append(info) }
    let disk = try XCTUnwrap(
      attached.first { $0.configuration.interfaces.contains { $0.interfaceProtocol == 0x62 } })
    return (machine, controller, disk, attached.filter { $0.slot != disk.slot })
  }
  /// Switches the three stream pipes over and returns how many streams
  /// they have.
  private func enable(_ controller: XHCIController, _ disk: UsbDeviceInfo, count: Int = 64) throws
    -> Int
  {
    var granted: Set<Int> = []
    for endpoint in [Self.status, Self.dataIn, Self.dataOut] {
      granted.insert(try controller.enableStreams(slot: disk.slot, endpoint: endpoint, count: count).get())
    }
    XCTAssertEqual(granted.count, 1)
    return try XCTUnwrap(granted.first)
  }
  private func collect(_ machine: Machine, _ controller: XHCIController, _ count: Int) throws
    -> [UInt64: UsbCompletion]
  {
    var seen: [UInt64: UsbCompletion] = [:]
    for _ in 0..<400 {
      for completion in try controller.service().get().completions { seen[completion.tag] = completion }
      if seen.count >= count { break }
      machine.wait(microseconds: 1000)
    }
    return seen
  }
  /// Runs one command on a stream: the status and data pipes listen on it,
  /// then the command goes out. Returns the data and the status unit.
  private func run(
    _ machine: Machine, _ controller: XHCIController, _ disk: UsbDeviceInfo, stream: UInt16,
    _ block: [UInt8], input: Int = 0, output: [UInt8] = []
  ) throws -> (data: UsbCompletion?, status: UsbCompletion) {
    let base = UInt64(stream) << 8
    try controller.submit(
      slot: disk.slot, endpoint: Self.status, .input(length: 64), stream: stream, tag: base | 1
    ).get()
    var expected = 1
    if input > 0 {
      try controller.submit(
        slot: disk.slot, endpoint: Self.dataIn, .input(length: input), stream: stream, tag: base | 2
      ).get()
      expected += 1
    } else if !output.isEmpty {
      try controller.submit(
        slot: disk.slot, endpoint: Self.dataOut, .output(output), stream: stream, tag: base | 2
      ).get()
      expected += 1
    }
    let sent = try controller.transfer(
      slot: disk.slot, endpoint: Self.command, .output(Self.commandUnit(tag: stream, block))
    ).get()
    XCTAssertEqual(sent.status, .completed)
    let seen = try collect(machine, controller, expected)
    return (seen[base | 2], try XCTUnwrap(seen[base | 1]))
  }
  /// A status unit that reports a command done: a sense unit carrying the
  /// command's tag and SCSI status GOOD.
  private func assertGood(
    _ status: UsbCompletion, tag: UInt16, file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(status.status, .completed, file: file, line: line)
    guard status.data.count >= 7 else { return XCTFail("status unit is short", file: file, line: line) }
    XCTAssertEqual(status.data[0], 3, file: file, line: line)
    XCTAssertEqual(UInt16(status.data[2]) << 8 | UInt16(status.data[3]), tag, file: file, line: line)
    XCTAssertEqual(status.data[6], 0, file: file, line: line)
  }

  func testCommandsRunSideBySideOnTheirOwnStreams() throws {
    let (machine, controller, disk) = try bringUp()
    defer { machine.stop() }
    XCTAssertEqual(controller.streamCount(slot: disk.slot, endpoint: Self.status), 0)
    let limit = controller.streamLimit(slot: disk.slot, endpoint: Self.status)
    XCTAssertGreaterThan(limit, 1)
    let streams = try enable(controller, disk)
    XCTAssertEqual(streams, limit)
    XCTAssertEqual(controller.streamCount(slot: disk.slot, endpoint: Self.dataIn), streams)

    // Two commands in flight at once, on the first and the last stream:
    // both listen before either command is sent, and the commands go out
    // in the other order.
    let first: UInt16 = 1, last = UInt16(streams)
    for (stream, length) in [(first, 36), (last, 64)] {
      try controller.submit(
        slot: disk.slot, endpoint: Self.status, .input(length: 64), stream: stream,
        tag: UInt64(stream) << 8 | 1
      ).get()
      try controller.submit(
        slot: disk.slot, endpoint: Self.dataIn, .input(length: length), stream: stream,
        tag: UInt64(stream) << 8 | 2
      ).get()
    }
    XCTAssertTrue(try controller.service().get().completions.isEmpty)
    for (stream, block) in [(last, Self.serialPage), (first, Self.inquiry)] {
      let sent = try controller.transfer(
        slot: disk.slot, endpoint: Self.command, .output(Self.commandUnit(tag: stream, block))
      ).get()
      XCTAssertEqual(sent.status, .completed)
    }
    let seen = try collect(machine, controller, 4)
    XCTAssertEqual(seen.count, 4)
    // Each stream carried its own command's answer.
    let standard = try XCTUnwrap(seen[UInt64(first) << 8 | 2])
    XCTAssertEqual(standard.status, .completed)
    XCTAssertEqual(standard.data.count, 36)
    XCTAssertEqual(String(decoding: standard.data[8..<12], as: UTF8.self), "QEMU")
    let page = try XCTUnwrap(seen[UInt64(last) << 8 | 2])
    XCTAssertEqual(page.status, .completed)
    XCTAssertEqual(page.data[1], 0x80)
    XCTAssertEqual(
      String(decoding: page.data[4..<4 + Int(page.data[3])], as: UTF8.self), Self.serial)
    assertGood(try XCTUnwrap(seen[UInt64(first) << 8 | 1]), tag: first)
    assertGood(try XCTUnwrap(seen[UInt64(last) << 8 | 1]), tag: last)

    // Data out on a stream: once the unit has said its piece about having
    // just been attached, a written block is taken whole.
    var ready = false
    for _ in 0..<4 where !ready {
      let answer = try run(machine, controller, disk, stream: 2, Self.testUnitReady)
      ready = answer.status.data.count >= 7 && answer.status.data[6] == 0
    }
    XCTAssertTrue(ready)
    let written = try run(
      machine, controller, disk, stream: 3, Self.writeOneBlock,
      output: [UInt8](repeating: 0x5a, count: 512))
    XCTAssertEqual(written.data?.status, .completed)
    XCTAssertEqual(written.data?.transferred, 512)
    assertGood(written.status, tag: 3)
  }

  func testOnlyAStreamEndpointTakesStreamsAndOnlyOnItsStreams() throws {
    let (machine, controller, disk, others) = try bringUpAll(["usb-kbd,bus=xhci.0,port=2"])
    defer { machine.stop() }
    // Before the switch a stream means nothing.
    XCTAssertThrowsError(
      try controller.submit(slot: disk.slot, endpoint: Self.status, .input(length: 64), stream: 1, tag: 1)
        .get())
    let streams = try enable(controller, disk, count: 3)
    XCTAssertEqual(streams, 3)
    // After it, a transfer names one of the endpoint's streams.
    for stream in [0, UInt16(streams) + 1, 0xffff] as [UInt16] {
      XCTAssertThrowsError(
        try controller.submit(
          slot: disk.slot, endpoint: Self.status, .input(length: 64), stream: stream, tag: 1
        ).get())
    }
    XCTAssertThrowsError(
      try controller.enableStreams(slot: disk.slot, endpoint: Self.status, count: 2).get())
    XCTAssertThrowsError(
      try controller.enableStreams(slot: disk.slot, endpoint: 0x85, count: 2).get())
    XCTAssertThrowsError(
      try controller.disableStreams(slot: disk.slot, endpoint: Self.command).get())
    XCTAssertThrowsError(
      try controller.transfer(
        slot: disk.slot, endpoint: Self.command, .output(Self.commandUnit(tag: 1, Self.inquiry)),
        stream: 1
      ).get())
    // An interrupt endpoint has no streams to give.
    let keyboard = try XCTUnwrap(others.first).slot
    XCTAssertEqual(controller.streamLimit(slot: keyboard, endpoint: 0x81), 0)
    XCTAssertThrowsError(
      try controller.enableStreams(slot: keyboard, endpoint: 0x81, count: 2).get())
    // None of that disturbed the streams there are.
    let answer = try run(machine, controller, disk, stream: 3, Self.inquiry, input: 36)
    XCTAssertEqual(answer.data?.data.count, 36)
    assertGood(answer.status, tag: 3)
  }

  func testCancellingSuspendingAndSwitchingBackLeaveEveryStreamUsable() throws {
    let (machine, controller, disk) = try bringUp()
    defer { machine.stop() }
    let streams = try enable(controller, disk)
    func listen(_ range: ClosedRange<UInt16>) throws {
      for stream in range {
        try controller.submit(
          slot: disk.slot, endpoint: Self.status, .input(length: 64), stream: stream,
          tag: 0x1000 | UInt64(stream)
        ).get()
      }
    }
    func cancelled(_ completions: [UsbCompletion], _ range: ClosedRange<UInt16>) {
      XCTAssertEqual(
        Set(completions.filter { $0.status == .cancelled }.map(\.tag)),
        Set(range.map { 0x1000 | UInt64($0) }))
    }
    func works(_ stream: UInt16) throws {
      let answer = try run(machine, controller, disk, stream: stream, Self.inquiry, input: 36)
      XCTAssertEqual(answer.data?.data.count, 36)
      assertGood(answer.status, tag: stream)
    }

    // Listens the device never answers, taken back: each completes
    // cancelled and its stream carries the next command.
    try works(2)
    try listen(1...4)
    try controller.cancel(slot: disk.slot, endpoint: Self.status).get()
    cancelled(try controller.service().get().completions, 1...4)
    for stream in [1, 2, 4, UInt16(streams)] { try works(stream) }

    // The same across a suspend.
    try listen(2...3)
    _ = try controller.suspend(slot: disk.slot, remoteWakeup: false).get()
    cancelled(try controller.service().get().completions, 2...3)
    try controller.resume(slot: disk.slot).get()
    for stream in [2, 3, 5] as [UInt16] { try works(stream) }

    // Switched back, the endpoint is an ordinary bulk endpoint: it takes a
    // transfer without a stream and none with one.
    try listen(1...2)
    for endpoint in [Self.status, Self.dataIn, Self.dataOut] {
      try controller.disableStreams(slot: disk.slot, endpoint: endpoint).get()
      XCTAssertEqual(controller.streamCount(slot: disk.slot, endpoint: endpoint), 0)
    }
    cancelled(try controller.service().get().completions, 1...2)
    XCTAssertThrowsError(
      try controller.submit(slot: disk.slot, endpoint: Self.status, .input(length: 64), stream: 1, tag: 9)
        .get())
    try controller.submit(slot: disk.slot, endpoint: Self.status, .input(length: 64), tag: 9).get()
    try controller.cancel(slot: disk.slot, endpoint: Self.status).get()
    let plain = try controller.service().get().completions
    XCTAssertEqual(plain.map(\.tag), [9])
    XCTAssertEqual(plain.first?.status, .cancelled)

    // And over again.
    XCTAssertEqual(try enable(controller, disk), streams)
    for stream in [1, UInt16(streams)] { try works(stream) }
  }

  /// Benchmark: a command on a stream costs the same however many have
  /// run on it (the stream rings wrap on the way) and however many streams
  /// the endpoints have.
  func testStreamTransferCostStaysFlat() throws {
    func cost(streams: Int) throws -> (early: UInt64, late: UInt64) {
      let (machine, controller, disk) = try bringUp()
      defer { machine.stop() }
      let granted = try enable(controller, disk, count: streams)
      let stream = UInt16(granted)
      var rounds: [UInt64] = []
      for _ in 0..<600 {
        let exchanges = machine.exchanges
        let answer = try run(machine, controller, disk, stream: stream, Self.inquiry, input: 36)
        XCTAssertEqual(answer.data?.data.count, 36)
        rounds.append(machine.exchanges - exchanges)
      }
      return (rounds[..<200].reduce(0, +), rounds[400...].reduce(0, +))
    }
    let few = try cost(streams: 2)
    let many = try cost(streams: 64)
    print("command on a stream: \(many.late / 200) register and memory accesses")
    XCTAssertLessThanOrEqual(few.late * 10, few.early * 11)
    XCTAssertLessThanOrEqual(many.late * 10, many.early * 11)
    XCTAssertLessThanOrEqual(many.late * 10, few.late * 11)
  }
}
