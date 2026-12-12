import SerialPort
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbSerial
import UsbSerialSimulation
import UsbSimulation
import XCTest

/// The chip is not one the driver has a function for.
struct NoFunction: Error {}

/// A simulated bridge chip on a simulated xHCI, the USB driver's ring
/// session in front of it, the driver on that session, and the port's
/// client.
final class BridgeRig<Chip: SimulatedSerialBridge> {
  let chip: Chip
  let model = SimulatedXHCI()
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let session: UsbDeviceRingSession
  let info: UsbDeviceInfo
  let function: UsbSerialFunction
  let driver: UsbSerialDriver
  let usbRing = RingMemory()
  let streamRing: RingMemory
  let regionBytes: UnsafeMutableRawBufferPointer
  let client: StreamClient
  var events: [UsbSerialEvent] = []

  init(
    _ chip: Chip, interface: UInt8 = 0,
    configuration: UsbSerialConfiguration = UsbSerialConfiguration()
  ) throws {
    self.chip = chip
    model.attach(chip, port: 1)
    controller = try XHCIController(registers: model, memory: model, delay: model)
    var found: UsbDeviceInfo?
    for _ in 0..<64 where found == nil {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { found = info }
      }
      model.advance(microseconds: 1000)
    }
    info = try XCTUnwrap(found)
    let bridge = try XCTUnwrap(
      UsbSerialBridge.known(vendor: info.descriptor.vendor, product: info.descriptor.product))
    guard
      let function = UsbSerialFunction(
        bridge: bridge, device: info.descriptor, configuration: info.configuration,
        interface: interface)
    else { throw NoFunction() }
    self.function = function
    host = UsbDeviceRingHost(controller: controller)
    regionBytes = .allocate(byteCount: configuration.regionBytes, alignment: 4096)
    regionBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(regionBytes)
    // The session the chip's node gives: the device's where the chip's
    // requests go to the device, the interface's otherwise.
    session = try host.open(
      device: info, scope: bridge.ownsDevice ? .device : .interfaces(function.interfaces),
      ring: usbRing.view, region: region
    ).get()
    streamRing = RingMemory(count: UInt32(configuration.streamBacklog))
    client = StreamClient(ring: streamRing.view)
    driver = try XCTUnwrap(
      UsbSerialDriver(
        function: function, configuration: configuration,
        client: UsbDeviceRingClient(ring: usbRing.view)!, region: region, stream: streamRing.view))
  }
  deinit { regionBytes.deallocate() }

  func turn() throws {
    collect(driver.service())
    let serviced = try controller.service().get()
    _ = host.deliver(serviced.completions)
    _ = host.pump(session)
    collect(driver.service())
    model.advance(microseconds: 125)
  }
  func collect(_ result: UsbSerialService) {
    events += result.events
    client.read()
  }
  @discardableResult func run(turns: Int = 4000, until finished: () -> Bool) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn()
    }
    return finished()
  }
  @discardableResult func start() throws -> UsbSerialRegistration? {
    collect(driver.start())
    try run { self.driver.state != .starting }
    return driver.registration
  }
  /// Asks for a line and returns the answer.
  func set(_ coding: SerialLineCoding, tag: UInt32) throws -> SerialStatus? {
    client.request(.setLineCoding(coding, tag: tag))
    try run { self.client.replies[tag] != nil }
    return client.replies[tag]
  }
  func assertClean(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(model.findings, [], file: file, line: line)
    XCTAssertEqual(chip.protocolErrors, [], file: file, line: line)
    XCTAssertEqual(client.malformed, 0, file: file, line: line)
  }
}

/// The serial driver against bridge chips that are not CDC ACM.
final class BridgeTests: XCTestCase {
  private func coding(
    _ rate: UInt32, _ bits: UInt8 = 8, _ parity: SerialParity = .none,
    _ stop: SerialStopBits = .one
  ) -> SerialLineCoding {
    SerialLineCoding(bitsPerSecond: rate, dataBits: bits, parity: parity, stopBits: stop)
  }

  /// Whether the chip's line is the one asked for: the framing exactly,
  /// the rate as near as two ends of an asynchronous line have to be.
  private func assertLine(
    _ chip: SimulatedSerialBridge, is wanted: SerialLineCoding, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let actual = Double(chip.line.bitsPerSecond)
    XCTAssertLessThan(
      abs(actual - Double(wanted.bitsPerSecond)) / Double(wanted.bitsPerSecond), 0.031,
      "\(wanted.bitsPerSecond) asked, \(chip.line.bitsPerSecond) set", file: file, line: line)
    XCTAssertEqual(chip.line.dataBits, wanted.dataBits, file: file, line: line)
    XCTAssertEqual(chip.line.parity, wanted.parity.rawValue, file: file, line: line)
    XCTAssertEqual(chip.line.stopHalves, wanted.stopBits.rawValue + 2, file: file, line: line)
  }

  /// What every chip has to do: come up with a line and both control
  /// lines down, carry bytes both ways, take lines it has, move DTR and
  /// RTS, and keep a line change behind the bytes sent before it.
  private func exercise<Chip: SimulatedSerialBridge>(
    _ rig: BridgeRig<Chip>, rates: [UInt32], framings: [SerialLineCoding]
  ) throws {
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertEqual(rig.events, [.ready(registration)])
    XCTAssertEqual(registration.sendsBreak, rig.driver.function.sendsBreak)
    let first = try XCTUnwrap(rig.driver.lineCoding)
    assertLine(rig.chip, is: first)
    XCTAssertFalse(rig.chip.line.dataTerminalReady)
    XCTAssertFalse(rig.chip.line.requestToSend)
    XCTAssertTrue(rig.chip.enabled)

    let outgoing = pattern(9000, seed: 3)
    let incoming = pattern(7000, seed: 4)
    rig.chip.receive(incoming)
    var sent = 0
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        sent += rig.client.send(Array(outgoing[sent...]))
        return rig.chip.sent.count == outgoing.count && rig.client.received.count == incoming.count
      })
    XCTAssertEqual(rig.chip.sent, outgoing)
    XCTAssertEqual(rig.client.received, incoming)

    var tag: UInt32 = 100
    for wanted in rates.map({ coding($0) }) + framings {
      tag += 1
      XCTAssertEqual(try rig.set(wanted, tag: tag), .done, "\(wanted)")
      assertLine(rig.chip, is: wanted)
      XCTAssertEqual(rig.driver.lineCoding, wanted)
    }

    for lines: SerialControlLines in [
      .dataTerminalReady, [.dataTerminalReady, .requestToSend], .requestToSend, [],
    ] {
      tag += 1
      rig.client.request(.setControlLines(lines, tag: tag))
      XCTAssertTrue(try rig.run { rig.client.replies[tag] != nil })
      XCTAssertEqual(rig.client.replies[tag], .done)
      XCTAssertEqual(rig.chip.line.dataTerminalReady, lines.contains(.dataTerminalReady))
      XCTAssertEqual(rig.chip.line.requestToSend, lines.contains(.requestToSend))
      XCTAssertEqual(rig.driver.controlLines, lines)
    }

    // The bytes before a line change leave at the old line.
    let before = rig.chip.sent.count
    let changes = rig.chip.lineChangedAfter.count
    XCTAssertEqual(rig.client.send(pattern(500, seed: 5)), 500)
    rig.client.request(.setLineCoding(coding(19_200), tag: 999))
    XCTAssertEqual(rig.client.send(pattern(300, seed: 6)), 300)
    XCTAssertTrue(try rig.run { rig.chip.sent.count == before + 800 })
    XCTAssertEqual(rig.client.replies[999], .done)
    XCTAssertEqual(
      Set(rig.chip.lineChangedAfter[changes...]), [before + 500],
      "the line moved where the client asked")

    // A break holds the line until the driver's certified deadline ends
    // it; the timing and interleaving are BreakTests' subject.
    rig.client.request(.sendBreak(milliseconds: 10, tag: 1000))
    XCTAssertTrue(try rig.run { rig.client.replies[1000] != nil })
    if rig.driver.function.sendsBreak {
      XCTAssertEqual(rig.client.replies[1000], .done)
      XCTAssertTrue(rig.chip.line.breaking)
      rig.collect(rig.driver.deadlinePassed())
      XCTAssertTrue(try rig.run { !rig.chip.line.breaking })
    } else {
      XCTAssertEqual(rig.client.replies[1000], .unsupported)
    }
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  private let common: [UInt32] = [
    300, 1200, 2400, 9600, 19_200, 38_400, 57_600, 115_200, 230_400, 460_800, 921_600,
    1_000_000, 2_000_000, 3_000_000,
  ]

  func testCP210x() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    XCTAssertFalse(rig.function.reportsSignals)
    try exercise(
      rig, rates: common,
      framings: [
        coding(9600, 7, .even), coding(9600, 8, .odd, .two), coding(9600, 5, .none, .onePointFive),
        coding(9600, 6, .mark), coding(9600, 8, .space),
      ])
    // A rate the chip refuses is told, and the line stays.
    XCTAssertEqual(try rig.set(coding(50), tag: 2000), .unsupported)
    XCTAssertEqual(rig.driver.lineCoding?.bitsPerSecond, 19_200)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  /// CP210x input lines have no interrupt endpoint: they appear only
  /// after the poll deadline, move with `GET_MDMSTS`, and do not repeat
  /// without another deadline.
  func testCP210xInputLinesArePolled() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertTrue(registration.reportsSignals)

    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true))
    for _ in 0..<100 { try rig.turn() }
    XCTAssertEqual(rig.client.signals, [])

    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals.last, [.dataSetReady, .carrierDetect, .ringIndicator])
    XCTAssertEqual(rig.driver.signals, [.dataSetReady, .carrierDetect])

    // The completed poll rearms the timer but does not itself poll again:
    // unchanged input is not noise on the port's stream.
    for _ in 0..<100 { try rig.turn() }
    XCTAssertEqual(rig.client.signals.count, 1)

    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: false))
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { rig.client.signals.count >= 2 })
    XCTAssertEqual(rig.client.signals.last, [.dataSetReady])
    XCTAssertEqual(rig.driver.signals, [.dataSetReady])

    rig.chip.setInputs(.init(dataSetReady: false, ring: false, carrier: true))
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { rig.client.signals.count >= 3 })
    XCTAssertEqual(rig.client.signals.last, [.carrierDetect])
    XCTAssertEqual(rig.driver.signals, [.carrierDetect])
    rig.assertClean()
  }

  /// The first `GET_MDMSTS` answer proves the capability and establishes
  /// the port's initial levels; it is not itself a change event.
  func testCP210xInitialInputStateIsProbed() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    rig.chip.setInputs(.init(dataSetReady: true, ring: false, carrier: false))
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertTrue(registration.reportsSignals)
    XCTAssertEqual(rig.driver.signals, [.dataSetReady])
    XCTAssertEqual(rig.client.signals, [])

    rig.chip.setInputs(.init(dataSetReady: false, ring: true, carrier: false))
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals.last, [.ringIndicator])
    XCTAssertEqual(rig.driver.signals, [])
    rig.assertClean()
  }

  /// A bridge that clearly declines `GET_MDMSTS` remains a serial port;
  /// it only does not claim signal evidence it cannot have.
  func testCP210xWithoutModemStatusDoesNotClaimSignals() throws {
    let chip = SimulatedCP210x()
    chip.supportsModemStatus = false
    let rig = try BridgeRig(chip)
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertFalse(registration.reportsSignals)
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertEqual(try rig.set(coding(115_200), tag: 30), .done)
    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true))
    rig.collect(rig.driver.deadlinePassed())
    for _ in 0..<100 { try rig.turn() }
    XCTAssertEqual(rig.client.signals, [])
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  /// A deadline that fires while the device is suspended is not forgotten:
  /// no control request is made asleep, and the poll is the first timed
  /// work after resume.
  func testCP210xPollDeadlineSurvivesSuspendAndResume() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    try rig.start()
    rig.collect(rig.driver.suspend())
    XCTAssertEqual(rig.driver.state, .suspended)
    rig.chip.setInputs(.init(dataSetReady: true, ring: false, carrier: true))
    rig.collect(rig.driver.deadlinePassed())
    for _ in 0..<100 { try rig.turn() }
    XCTAssertEqual(rig.client.signals, [])
    XCTAssertEqual(rig.driver.state, .suspended)

    rig.collect(rig.driver.resume())
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals.last, [.dataSetReady, .carrierDetect])
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  /// A control request already in the port's stream owns the control
  /// pipe ahead of a poll whose deadline has passed.
  func testCP210xPollYieldsToAClientControlRequest() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    try rig.start()
    rig.client.request(.setLineCoding(coding(115_200), tag: 10))
    rig.collect(rig.driver.deadlinePassed())
    rig.chip.setInputs(.init(dataSetReady: true, ring: false, carrier: true))
    XCTAssertTrue(
      try rig.run { rig.client.replies[10] != nil && !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.replies[10], .done)
    XCTAssertEqual(rig.driver.lineCoding, coding(115_200))
    let reply = try XCTUnwrap(
      rig.client.events.firstIndex {
        if case .reply(10, _) = $0 { return true }
        return false
      })
    let signal = try XCTUnwrap(
      rig.client.events.firstIndex {
        if case .signals = $0 { return true }
        return false
      })
    XCTAssertLessThan(reply, signal)
    rig.assertClean()
  }

  /// A CP2105's second port is polled through its own interface index.
  func testSecondCP210xPortInputLinesArePolled() throws {
    let rig = try BridgeRig(SimulatedCP210x(ports: 2), interface: 1)
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertTrue(registration.reportsSignals)
    rig.chip.setInputsOnSecond(.init(dataSetReady: true, ring: false, carrier: true))
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals.last, [.dataSetReady, .carrierDetect])
    // The first port's inputs are evidence of no port here.
    rig.chip.setInputs(.init(dataSetReady: false, ring: true, carrier: false))
    rig.chip.setInputsOnSecond(.init(dataSetReady: false, ring: false, carrier: true))
    rig.collect(rig.driver.deadlinePassed())
    XCTAssertTrue(try rig.run { rig.client.signals.count >= 2 })
    XCTAssertEqual(rig.client.signals.last, [.carrierDetect])
    rig.assertClean()
  }

  /// The polling policy can be disabled; the port then does not claim
  /// signal evidence it cannot have.
  func testCP210xInputPollingCanBeDisabled() throws {
    var configuration = UsbSerialConfiguration()
    configuration.statusPollMilliseconds = 0
    let rig = try BridgeRig(SimulatedCP210x(), configuration: configuration)
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertFalse(registration.reportsSignals)
    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true))
    rig.collect(rig.driver.deadlinePassed())
    for _ in 0..<100 { try rig.turn() }
    XCTAssertEqual(rig.client.signals, [])
    rig.assertClean()
  }

  func testEachPortOfATwoPortCP210xIsItsOwn() throws {
    let rig = try BridgeRig(SimulatedCP210x(ports: 2), interface: 1)
    try rig.start()
    XCTAssertEqual(try rig.set(coding(115_200, 7, .even), tag: 1), .done)
    let second = try XCTUnwrap(rig.chip.second)
    XCTAssertTrue(second.enabled)
    XCTAssertEqual(second.line.bitsPerSecond, 115_200)
    XCTAssertEqual(second.line.dataBits, 7)
    // The first port was not touched.
    XCTAssertFalse(rig.chip.enabled)
    XCTAssertEqual(rig.chip.line, SimulatedSerialBridge.Line())
    let bytes = pattern(700, seed: 8)
    XCTAssertEqual(rig.client.send(Array(bytes[..<400])), 400)
    rig.chip.receiveOnSecond(bytes.reversed())
    XCTAssertTrue(
      try rig.run { rig.chip.second!.sent.count == 400 && rig.client.received.count == 700 })
    XCTAssertEqual(rig.chip.second?.sent, Array(bytes[..<400]))
    XCTAssertEqual(rig.client.received, bytes.reversed())
    XCTAssertEqual(rig.chip.sent, [])
    rig.assertClean()
  }

  func testFT232R() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    XCTAssertTrue(rig.function.reportsSignals)
    try exercise(
      rig, rates: common,
      framings: [coding(9600, 7, .even), coding(9600, 8, .odd, .two), coding(9600, 7, .space)])
    // Lines the chip does not have: fewer than seven bits, and rates no
    // divisor reaches.
    XCTAssertEqual(try rig.set(coding(9600, 5), tag: 2000), .unsupported)
    XCTAssertEqual(try rig.set(coding(50), tag: 2001), .unsupported)
    XCTAssertEqual(try rig.set(coding(6_000_000), tag: 2002), .unsupported)
    XCTAssertEqual(rig.driver.lineCoding, coding(19_200))
    assertLine(rig.chip, is: coding(19_200))
    rig.assertClean()
  }

  /// The original FTDI bridge: the alternate product identity, a serial
  /// number, or the latency probe can all lead to it, and its divisor
  /// rounding is the legacy one.
  func testFT8U232AM() throws {
    let chip = SimulatedFTDI(release: 0x0200, legacyDivisors: true)
    chip.serial = "FT8U232AM"
    let rig = try BridgeRig(chip)
    XCTAssertEqual(rig.function.dialect, .ftdi8u232am)
    XCTAssertTrue(rig.function.reportsSignals)
    try exercise(
      rig, rates: [300, 9600, 14_400, 115_200, 921_600, 2_000_000, 3_000_000],
      framings: [coding(9600, 7, .even), coding(9600, 8, .odd, .two), coding(9600, 7, .space)])
    XCTAssertEqual(try rig.set(coding(9600, 5), tag: 2000), .unsupported)
    XCTAssertEqual(try rig.set(coding(50), tag: 2001), .unsupported)
    XCTAssertEqual(try rig.set(coding(6_000_000), tag: 2002), .unsupported)
    rig.assertClean()

    let alternate = SimulatedFTDI(product: 0x6006, release: 0x0200, legacyDivisors: true)
    let alt = try BridgeRig(alternate)
    XCTAssertEqual(alt.function.dialect, .ftdi8u232am)
    XCTAssertNotNil(try alt.start())
    alt.assertClean()
  }

  /// Release 2.00 without a serial number is the corrupted descriptor of
  /// some FT232B chips as well as the FT8U232AM's honest one. The latency
  /// timer answers only on the later chip, so the probe chooses the right
  /// baud-rate encoding before either is used.
  func testFTDIReleaseTwoChipsAreToldApartByLatencyProbe() throws {
    let legacy = try BridgeRig(SimulatedFTDI(release: 0x0200, legacyDivisors: true))
    XCTAssertEqual(legacy.function.dialect, .ftdi8u232amOrB)
    XCTAssertNotNil(try legacy.start())
    XCTAssertEqual(legacy.driver.function.dialect, .ftdi8u232am)
    // 127000 needs five eighths. The legacy encoding has no five-eighths
    // step and uses a half in the value; the later encoding carries the
    // divisor encoding's third bit in the index.
    XCTAssertEqual(try legacy.set(coding(127_000), tag: 1), .done)
    assertLine(legacy.chip, is: coding(127_000))
    XCTAssertEqual(legacy.chip.baudRequests.last?.value, 0x4000 | 23)
    XCTAssertEqual(legacy.chip.baudRequests.last?.index, 0)
    legacy.assertClean()

    let bm = try BridgeRig(SimulatedFTDI(release: 0x0200))
    XCTAssertEqual(bm.function.dialect, .ftdi8u232amOrB)
    XCTAssertNotNil(try bm.start())
    XCTAssertEqual(bm.driver.function.dialect, .ftdi(highSpeed: false, channelled: false))
    XCTAssertEqual(try bm.set(coding(127_000), tag: 1), .done)
    assertLine(bm.chip, is: coding(127_000))
    XCTAssertEqual(bm.chip.baudRequests.last?.value, 0x4000 | 23)
    XCTAssertEqual(bm.chip.baudRequests.last?.index, 1)
    bm.assertClean()
  }

  func testFT232H() throws {
    let rig = try BridgeRig(SimulatedFTDI(highSpeed: true))
    // Its faster clock reaches further, and the slow rates come from the
    // slower one.
    try exercise(
      rig, rates: common + [200, 6_000_000, 12_000_000], framings: [coding(250_000, 7, .odd)])
    rig.assertClean()
  }

  func testFT232HPSinglePortGeneration() throws {
    // The HP single-port chips speak the high-speed channelled encoding of
    // the FT232H. Product and bcdDevice identity are the whole difference
    // the serial driver sees; power delivery is another function's concern.
    let hp = try BridgeRig(SimulatedFTDI(highSpeed: true, product: 0x6045, release: 0x3300))
    try exercise(
      hp, rates: [300, 9600, 115_200, 3_000_000, 12_000_000],
      framings: [coding(250_000, 7, .odd)])

    let ft233 = try BridgeRig(SimulatedFTDI(highSpeed: true, product: 0x6044, release: 0x3200))
    XCTAssertEqual(ft233.function.controlInterface, 0)
    XCTAssertNotNil(try ft233.start())
    ft233.assertClean()
  }

  func testAnFTDIChipsStatusBytesNeverReachTheClient() throws {
    for highSpeed in [false, true] {
      let rig = try BridgeRig(SimulatedFTDI(highSpeed: highSpeed))
      try rig.start()
      // Bytes that look like status, over many packets and in single ones.
      let bytes = [UInt8](repeating: 0x01, count: 3000) + [0x60, 0x01, 0x60]
      rig.chip.receive(bytes)
      XCTAssertTrue(try rig.run { rig.client.received.count >= bytes.count })
      for piece in 1...5 {
        rig.chip.receive(pattern(piece, seed: piece))
        XCTAssertTrue(try rig.run { rig.chip.bytesWaiting == 0 })
      }
      try rig.run(turns: 50) { false }
      XCTAssertEqual(
        rig.client.received, bytes + (1...5).flatMap { pattern($0, seed: $0) })
      XCTAssertEqual(rig.client.signals, [])
      rig.assertClean()
    }
  }

  func testAnFTDIChipTellsItsLinesWithItsBytes() throws {
    let rig = try BridgeRig(SimulatedFTDI())
    try rig.start()
    rig.chip.setInputs(.init(dataSetReady: true, carrier: true))
    XCTAssertTrue(try rig.run { rig.client.signals.count == 1 })
    XCTAssertEqual(rig.client.signals, [[.dataSetReady, .carrierDetect]])
    XCTAssertEqual(rig.driver.signals, [.dataSetReady, .carrierDetect])
    // A ring is told when it starts, not for as long as it lasts.
    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true))
    XCTAssertTrue(try rig.run { rig.client.signals.count == 2 })
    XCTAssertEqual(rig.client.signals[1], [.dataSetReady, .carrierDetect, .ringIndicator])
    rig.chip.receive(pattern(200, seed: 9))
    XCTAssertTrue(try rig.run { rig.client.received.count == 200 })
    XCTAssertEqual(rig.client.signals.count, 2)
    // What went wrong on the line follows the bytes it came with.
    rig.chip.lineErrors = 0x02 | 0x08
    rig.chip.receive([0x55])
    XCTAssertTrue(try rig.run { rig.client.signals.count == 3 })
    XCTAssertEqual(
      rig.client.signals[2], [.dataSetReady, .carrierDetect, .overrun, .framingError])
    guard case .signals = rig.client.events.last, rig.client.events.count >= 2,
      case .data(let last) = rig.client.events[rig.client.events.count - 2]
    else { return XCTFail("\(rig.client.events.suffix(2))") }
    XCTAssertEqual(last.last, 0x55)
    rig.chip.setInputs(.init())
    XCTAssertTrue(try rig.run { rig.client.signals.count == 4 })
    XCTAssertEqual(rig.client.signals[3], [])
    rig.assertClean()
  }

  func testCH340() throws {
    let rig = try BridgeRig(SimulatedCH340())
    XCTAssertEqual(rig.function.dialect, .ch34x(.unknown))
    XCTAssertFalse(rig.function.sendsBreak)
    XCTAssertTrue(rig.function.reportsSignals)
    try exercise(
      rig, rates: [50, 110] + common,
      framings: [
        coding(9600, 7, .even), coding(9600, 8, .odd, .two), coding(9600, 5), coding(9600, 6, .mark),
        coding(9600, 8, .space),
      ])
    // One and a half stop bits the chip does not have, nor every rate.
    XCTAssertEqual(try rig.set(coding(9600, 5, .none, .onePointFive), tag: 2000), .unsupported)
    XCTAssertEqual(try rig.set(coding(20), tag: 2001), .unsupported)
    XCTAssertEqual(try rig.set(coding(20_000_000), tag: 2002), .unsupported)
    assertLine(rig.chip, is: coding(19_200))
    XCTAssertEqual(rig.driver.function.dialect, .ch34x(.full))
    XCTAssertEqual(Array(rig.chip.vendorRequests.prefix(3)), [0x95, 0x5f, 0xa1])

    rig.chip.setInputs(.init(dataSetReady: true))
    XCTAssertTrue(try rig.run { rig.client.signals.count == 1 })
    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true))
    XCTAssertTrue(try rig.run { rig.client.signals.count == 2 })
    rig.chip.setInputs(.init(ring: true))
    XCTAssertTrue(try rig.run { rig.client.signals.count == 3 })
    XCTAssertEqual(
      rig.client.signals,
      [[.dataSetReady], [.dataSetReady, .carrierDetect, .ringIndicator], []])
    rig.assertClean()
  }

  /// The CH34x subset without a break register is told apart before any
  /// baud-rate request: its probe stall resolves the limited prescaler,
  /// rates are encoded with the lower base clock below the fastest
  /// prescaler, and the port never claims a break it cannot send.
  func testCH340LimitedPrescalerIsProbedAndNeverClaimedToBreak() throws {
    let rig = try BridgeRig(SimulatedCH340(limitedPrescaler: true))
    XCTAssertEqual(rig.function.dialect, .ch34x(.unknown))
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(rig.driver.function.dialect, .ch34x(.limitedPrescaler))
    XCTAssertFalse(registration.sendsBreak)
    XCTAssertTrue(registration.reportsSignals)
    XCTAssertTrue(rig.chip.enabled)
    assertLine(rig.chip, is: coding(9600))
    XCTAssertEqual(Array(rig.chip.vendorRequests.prefix(3)), [0x95, 0x5f, 0xa1])

    // These rates have a nearer undivided-clock encoding on the whole
    // chip. The limited variant cannot use that clock below prescaler
    // three, so the divisor words are the lower-base-clock encodings.
    var tag: UInt32 = 1
    for rate: UInt32 in [110, 38_400, 115_200] {
      XCTAssertEqual(try rig.set(coding(rate), tag: tag), .done, "\(rate)")
      assertLine(rig.chip, is: coding(rate))
      tag += 1
    }
    XCTAssertEqual(Array(rig.chip.rateRegisterWrites.suffix(3)), [0x9580, 0x6483, 0xcc83])

    rig.client.request(.sendBreak(milliseconds: 250, tag: 20))
    XCTAssertTrue(try rig.run { rig.client.replies[20] != nil })
    XCTAssertEqual(rig.client.replies[20], .unsupported)
    XCTAssertFalse(rig.chip.line.breaking)
    XCTAssertEqual(rig.driver.state, .running)

    // Bytes and the interrupt status are unaffected by the missing
    // break capability.
    XCTAssertEqual(rig.client.send([1, 2, 3]), 3)
    XCTAssertTrue(try rig.run { rig.chip.sent.count == 3 })
    rig.chip.receive([4, 5])
    XCTAssertTrue(try rig.run { rig.client.received.count == 2 })
    rig.chip.setInputs(.init(dataSetReady: true, carrier: true))
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals.last, [.dataSetReady, .carrierDetect])
    rig.assertClean()
  }

  /// A probe answer that is not the register's two bytes is not variant
  /// evidence: the function is given up rather than spoken to with a
  /// guessed clocking.
  func testCH340ProbeThatDoesNotAnswerIsGivenUp() throws {
    let rig = try BridgeRig(SimulatedCH340())
    var first = true
    rig.chip.tamper = { response in
      guard first else { return response }
      first = false
      return .data([0])
    }
    XCTAssertNil(try rig.start())
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertFalse(rig.chip.enabled)
    XCTAssertEqual(rig.chip.vendorRequests, [0x95])
    guard case .failed = rig.events.last else { return XCTFail("\(rig.events)") }
  }

  func testPL2303HXN() throws {
    let rig = try BridgeRig(SimulatedPL2303())
    XCTAssertTrue(rig.function.reportsSignals)
    try exercise(
      rig, rates: common + [100, 5_000_000, 12_000_000],
      framings: [
        coding(9600, 7, .even), coding(9600, 8, .odd, .two),
        coding(9600, 5, .none, .onePointFive), coding(9600, 6, .mark), coding(9600, 8, .space),
      ])
    XCTAssertEqual(try rig.set(coding(12_000_001), tag: 2000), .unsupported)
    assertLine(rig.chip, is: coding(19_200))

    rig.chip.setInputs(.init(dataSetReady: true, carrier: true))
    XCTAssertTrue(try rig.run { rig.client.signals.count == 1 })
    XCTAssertEqual(rig.client.signals, [[.dataSetReady, .carrierDetect]])
    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true))
    XCTAssertTrue(try rig.run { rig.client.signals.count == 2 })
    XCTAssertEqual(rig.client.signals[1], [.dataSetReady, .carrierDetect, .ringIndicator])
    rig.chip.lineErrors = 0x04 | 0x20 | 0x40
    XCTAssertTrue(try rig.run { rig.client.signals.count == 3 })
    XCTAssertEqual(
      rig.client.signals[2],
      [.dataSetReady, .carrierDetect, .breakReceived, .parityError, .overrun])
    rig.assertClean()
  }

  /// The original product identity at release 3.00 hides both a TA and a
  /// GT. The control probe decides which clocking the chip has before its
  /// port is offered.
  func testPL2303TAAndGTAreToldApartByProbe() throws {
    let ta = try BridgeRig(SimulatedPL2303(release: .ta))
    XCTAssertEqual(ta.function.dialect, .pl2303(.gtOrTa))
    XCTAssertNotNil(try ta.start())
    XCTAssertEqual(ta.driver.function.dialect, .pl2303(.ta))
    XCTAssertEqual(try ta.set(coding(5_000_000), tag: 1), .done)
    assertLine(ta.chip, is: coding(5_000_000))
    XCTAssertEqual(try ta.set(coding(6_000_001), tag: 2), .unsupported)
    ta.assertClean()

    let gt = try BridgeRig(SimulatedPL2303(release: .gt))
    XCTAssertEqual(gt.function.dialect, .pl2303(.gtOrTa))
    XCTAssertNotNil(try gt.start())
    XCTAssertEqual(gt.driver.function.dialect, .pl2303(.hxn))
    XCTAssertEqual(try gt.set(coding(5_000_000), tag: 1), .done)
    assertLine(gt.chip, is: coding(5_000_000))
    XCTAssertEqual(try gt.set(coding(12_000_000), tag: 2), .done)
    gt.assertClean()
  }

  func testEveryPL2303ReleaseComesUpOnItsOwnClocking() throws {
    let releases: [(SimulatedPL2303Release, rates: [UInt32])] = [
      (.h, [110, 300, 9600, 115_200, 921_600, 1_000_000]),
      (.hx, [110, 300, 9600, 115_200, 1_000_000, 3_000_000, 6_000_000]),
      (.hxd, [110, 300, 9600, 115_200, 1_000_000, 6_000_000, 12_000_000]),
      (.ta, [110, 300, 9600, 115_200, 1_000_000, 3_000_000, 6_000_000]),
      (.tb, [110, 300, 9600, 115_200, 1_000_000, 6_000_000, 12_000_000]),
      (.gt, [110, 300, 9600, 115_200, 1_000_000, 6_000_000, 12_000_000]),
    ]
    for (release, rates) in releases {
      let rig = try BridgeRig(
        SimulatedPL2303(release: release, splitStatusEndpoint: release == .h))
      try rig.start()
      XCTAssertEqual(rig.driver.state, .running, "\(release)")
      var tag: UInt32 = 1
      for rate in rates {
        XCTAssertEqual(try rig.set(coding(rate), tag: tag), .done, "\(release) at \(rate)")
        assertLine(rig.chip, is: coding(rate))
        tag += 1
      }
      if release == .h {
        rig.chip.setInputs(.init(dataSetReady: true))
        XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
        XCTAssertEqual(rig.client.signals, [[.dataSetReady]])
      }
      rig.assertClean()
    }
  }

  /// A PL256x port is driven through its own interface number: its UART
  /// reset and line requests reach that port only, direct rates reach the
  /// family's ceiling, and its interrupt status stays the port's own.
  func testPL256XFourthPort() throws {
    let rig = try BridgeRig(SimulatedPL256X(), interface: 3)
    XCTAssertEqual(rig.function.dialect, .pl2303(.mp))
    XCTAssertTrue(rig.function.reportsSignals)
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(rig.events, [.ready(registration)])
    let port = rig.chip.ports[3]
    XCTAssertEqual(port.resets, 1)
    XCTAssertTrue(port.enabled)
    XCTAssertEqual(port.line.bitsPerSecond, 9600)

    let outgoing = pattern(2500, seed: 41)
    let incoming = pattern(1800, seed: 42)
    rig.chip.receive(incoming, port: 3)
    var sent = 0
    XCTAssertTrue(
      try rig.run(turns: 10_000) {
        sent += rig.client.send(Array(outgoing[sent...]))
        return port.sent.count == outgoing.count && rig.client.received.count == incoming.count
      })
    XCTAssertEqual(port.sent, outgoing)
    XCTAssertEqual(rig.client.received, incoming)

    var tag: UInt32 = 1
    for rate: UInt32 in [300, 115_200, 12_000_000, 24_000_000] {
      XCTAssertEqual(try rig.set(coding(rate), tag: tag), .done, "\(rate)")
      XCTAssertEqual(port.line.bitsPerSecond, rate)
      tag += 1
    }
    XCTAssertEqual(try rig.set(coding(24_000_001), tag: tag), .unsupported)
    XCTAssertEqual(port.line.bitsPerSecond, 24_000_000)

    rig.client.request(.setControlLines([.dataTerminalReady, .requestToSend], tag: 20))
    XCTAssertTrue(try rig.run { rig.client.replies[20] != nil })
    XCTAssertEqual(rig.client.replies[20], .done)
    XCTAssertTrue(port.line.dataTerminalReady)
    XCTAssertTrue(port.line.requestToSend)

    for (index, other) in rig.chip.ports.enumerated() where index != 3 {
      XCTAssertEqual(other.sent, [], "port \(index)")
      XCTAssertFalse(other.enabled, "port \(index)")
      XCTAssertEqual(other.resets, 0, "port \(index)")
    }

    rig.chip.setInputs(.init(dataSetReady: true, ring: true, carrier: true), port: 3)
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals.last, [.dataSetReady, .carrierDetect, .ringIndicator])
    port.lineErrors = 0x04 | 0x20 | 0x40
    XCTAssertTrue(try rig.run { rig.client.signals.count >= 2 })
    XCTAssertEqual(
      rig.client.signals.last,
      [.dataSetReady, .carrierDetect, .breakReceived, .parityError, .overrun])
    rig.assertClean()
  }

  func testAChipThatRefusesItsBringUpIsGivenUp() throws {
    let rig = try BridgeRig(SimulatedCP210x())
    rig.chip.tamper = { _ in .stall }
    XCTAssertNil(try rig.start())
    XCTAssertEqual(rig.driver.state, .failed)
    guard case .failed = rig.events.last else { return XCTFail("\(rig.events)") }
  }

  func testOnlyChipsTheDriverSpeaksToAreFunctions() throws {
    // A release of the family that does not exist (and is still validly
    // BCD, unlike 0x0b00 which no device may announce) carries the FT232's
    // identity family but not its requests.
    for release: UInt16 in [0x1100] {
      let chip = SimulatedFTDI()
      chip.release = release
      XCTAssertThrowsError(try BridgeRig(chip), "release \(release)") {
        XCTAssertTrue($0 is NoFunction)
      }
    }
    // A known chip has no function on an interface it does not have.
    XCTAssertThrowsError(try BridgeRig(SimulatedCP210x(), interface: 1)) {
      XCTAssertTrue($0 is NoFunction)
    }
    XCTAssertNil(UsbSerialBridge.known(vendor: 0x1209, product: 0x0001))
  }

  /// A line change costs the same however many came before, and bytes
  /// through a chip that frames every packet cost in proportion.
  func testChangesAndBytesCostTheSameAfterMany() throws {
    let rig = try BridgeRig(SimulatedFTDI(highSpeed: true))
    try rig.start()
    func changes(_ count: Int, from tag: UInt32) throws -> Int {
      var turns = 0
      for index in 0..<count {
        let tag = tag + UInt32(index)
        rig.client.request(.setLineCoding(coding(index % 2 == 0 ? 9600 : 115_200), tag: tag))
        while rig.client.replies[tag] == nil {
          try rig.turn()
          turns += 1
          if turns > count * 100 { return turns }
        }
        rig.client.replies[tag] = nil
      }
      return turns
    }
    let early = try changes(200, from: 1)
    _ = try changes(3000, from: 1000)
    let late = try changes(200, from: 10_000)
    XCTAssertLessThanOrEqual(late, early)

    func carry(_ count: Int) throws -> Int {
      rig.client.received = []
      rig.chip.receive(pattern(count, seed: count))
      var turns = 0
      while rig.client.received.count < count, turns < count {
        try rig.turn()
        turns += 1
      }
      return turns
    }
    let small = try carry(20_000)
    let large = try carry(200_000)
    print("bridge: 200 line changes \(early) turns early, \(late) late; 20000 bytes \(small) turns, 200000 bytes \(large)")
    XCTAssertLessThanOrEqual(large, small * 11)
    rig.assertClean()
  }

  // MARK: As DeviceKit runs it

  private typealias Bench = NodeDriverTests.Bench

  private func matched(_ bench: Bench) -> Bool {
    UsbSerialNodeDriver.manifestEntry.matchDictionaries.contains {
      $0.matches(bench.manager.info.properties)
    }
  }

  /// A chip whose requests go to the device is driven from the device's
  /// node; one whose requests go to an interface, from that interface's.
  func testEachChipIsDrivenFromTheNodeThatReachesItsRequests() async throws {
    let makers: [(name: String, make: () -> SimulatedSerialBridge, node: UInt8?)] = [
      ("FTDI", { SimulatedFTDI() }, nil), ("FT232H", { SimulatedFTDI(highSpeed: true) }, nil),
      (
        "FT232HP",
        { SimulatedFTDI(highSpeed: true, product: 0x6045, release: 0x3300) }, nil),
      ("CH340", { SimulatedCH340() }, nil),
      ("CH340 limited", { SimulatedCH340(limitedPrescaler: true) }, nil),
      ("CP210x", { SimulatedCP210x() }, 0),
      ("CP2105 second port", { SimulatedCP210x(ports: 2) }, 1),
      ("PL2303", { SimulatedPL2303() }, nil),
    ]
    for (name, make, node) in makers {
      let bench = try Bench(chip: make(), interface: node)
      XCTAssertTrue(matched(bench), name)
      guard case .accept = await bench.driver.probe(node: bench.manager.info) else {
        return XCTFail("\(name) declined")
      }
      let result = await bench.start()
      guard case .success = result else { return XCTFail("\(name): \(result)") }
      let endpoint = try XCTUnwrap(bench.endpoint)
      XCTAssertEqual(bench.manager.registered?.family, SerialFamily.familyName)
      let expectedBreak: Bool
      if let ch34x = bench.bus.device as? SimulatedCH340 {
        expectedBreak = !ch34x.limitedPrescaler
      } else {
        expectedBreak = bench.function.sendsBreak
      }
      XCTAssertEqual(endpoint.description.sendsBreak, expectedBreak, name)
      XCTAssertEqual(
        endpoint.description.reportsSignals,
        bench.function.reportsSignals || bench.function.dialect == .cp210x)
      XCTAssertNotNil(try endpoint.state().get().lineCoding)

      let chip = bench.bus.device as! SimulatedSerialBridge
      let two = node == 1 ? chip as? SimulatedCP210x : nil
      let outgoing = pattern(4000, seed: 31)
      let incoming = pattern(3000, seed: 32)
      if let two {
        two.receiveOnSecond(incoming)
      } else {
        chip.receive(incoming)
      }
      var next = 0
      let sent = { two?.second?.sent ?? chip.sent }
      XCTAssertTrue(
        bench.run(turns: 10_000) {
          next += bench.client.send(Array(outgoing[next...]))
          return sent().count == outgoing.count && bench.client.received.count == incoming.count
        }, name)
      XCTAssertEqual(sent(), outgoing, name)
      XCTAssertEqual(bench.client.received, incoming, name)
      let coding = SerialLineCoding(
        bitsPerSecond: 115_200, dataBits: 7, parity: .even, stopBits: .one)
      bench.client.request(.setLineCoding(coding, tag: 1))
      XCTAssertTrue(bench.run { bench.client.replies[1] != nil }, name)
      XCTAssertEqual(try endpoint.state().get().lineCoding, coding, name)
      bench.assertClean()
    }
  }

  func testAChipsOtherNodesAreNotTheDrivers() async throws {
    // The interface of a chip driven from its device: its identity is the
    // device's, so it is the probe that tells the two nodes apart.
    for chip in [SimulatedFTDI(), SimulatedCH340()] as [SimulatedSerialBridge] {
      let bench = try Bench(chip: chip, interface: 0)
      guard case .decline = await bench.driver.probe(node: bench.manager.info) else {
        return XCTFail("accepted")
      }
      guard case .failure(.unsupported) = await bench.start() else { return XCTFail("started") }
      XCTAssertEqual(bench.bus.opened, 0)
    }
    // The device of a chip driven by interface.
    let whole = try Bench(chip: SimulatedCP210x())
    guard case .decline = await whole.driver.probe(node: whole.manager.info) else {
      return XCTFail("accepted")
    }
    XCTAssertFalse(matched(whole))
    // A chip in the family the driver has no requests for.
    let old = SimulatedFTDI()
    old.release = 0x0200
    let bus = try NodeDriverTests.Bus(device: old)
    let link = NodeDriverTests.Link(bus: bus, scope: .device)
    let manager = NodeDriverTests.Manager(
      properties: usbDeviceProperties(device: bus.info.descriptor, speed: bus.info.speed),
      link: link)
    let driver = UsbSerialNodeDriver(environment: NodeDriverTests.Environment(bus: bus))
    let result = await driver.start(context: DriverContext(backend: manager), restart: nil)
    guard case .failure(.unsupported) = result else { return XCTFail("\(result)") }
    XCTAssertNil(manager.registered)
    XCTAssertEqual(bus.opened, bus.closed)
  }

  /// A multi-port FTDI chip driven through one of its ports: the requests
  /// name the port's channel, and no other port is touched.
  private func exerciseMultiPort(
    ports: Int, highSpeed: Bool, interface: UInt8, rates: [UInt32],
    product: UInt16? = nil, release: UInt16? = nil,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let rig = try BridgeRig(
      SimulatedFTDIMulti(
        ports: ports, highSpeed: highSpeed, product: product, release: release),
      interface: interface)
    let registration = try XCTUnwrap(try rig.start(), file: file, line: line)
    XCTAssertEqual(rig.driver.state, .running, file: file, line: line)
    XCTAssertEqual(rig.events, [.ready(registration)], file: file, line: line)
    let chip = rig.chip
    let driven = chip.ports[Int(interface)]
    XCTAssertEqual(rig.function.controlInterface, interface, file: file, line: line)

    // Bytes both ways on the driven port only.
    let outgoing = pattern(4000, seed: 11)
    let incoming = pattern(3000, seed: 12)
    chip.receive(incoming, port: Int(interface))
    var sent = 0
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        sent += rig.client.send(Array(outgoing[sent...]))
        return driven.sent.count == outgoing.count && rig.client.received.count == incoming.count
      }, file: file, line: line)
    XCTAssertEqual(driven.sent, outgoing, file: file, line: line)
    XCTAssertEqual(rig.client.received, incoming, file: file, line: line)

    // Line codings land on the driven port, at its channel.
    var tag: UInt32 = 100
    for wanted in rates.map({ coding($0) }) {
      tag += 1
      XCTAssertEqual(try rig.set(wanted, tag: tag), .done, "\(wanted)", file: file, line: line)
      let actual = Double(driven.line.bitsPerSecond)
      XCTAssertLessThan(
        abs(actual - Double(wanted.bitsPerSecond)) / Double(wanted.bitsPerSecond), 0.031,
        "\(wanted.bitsPerSecond) asked, \(driven.line.bitsPerSecond) set", file: file, line: line)
      XCTAssertEqual(rig.driver.lineCoding, wanted, file: file, line: line)
    }

    // Control lines as well.
    tag += 1
    rig.client.request(.setControlLines([.dataTerminalReady, .requestToSend], tag: tag))
    XCTAssertTrue(try rig.run { rig.client.replies[tag] != nil }, file: file, line: line)
    XCTAssertEqual(rig.client.replies[tag], .done, file: file, line: line)
    XCTAssertTrue(driven.line.dataTerminalReady, file: file, line: line)
    XCTAssertTrue(driven.line.requestToSend, file: file, line: line)

    // Every other port is as it was at power-on, and nothing the driver
    // did was a breach of the chip's rules.
    for (index, port) in chip.ports.enumerated() where index != Int(interface) {
      XCTAssertEqual(
        port.line, SimulatedSerialBridge.Line(), "port \(index)", file: file, line: line)
      XCTAssertEqual(port.sent, [], "port \(index)", file: file, line: line)
    }
    rig.assertClean(file: file, line: line)
  }

  func testFT2232HFirstPort() throws {
    try exerciseMultiPort(
      ports: 2, highSpeed: true, interface: 0,
      rates: [300, 9600, 115_200, 921_600, 3_000_000])
  }

  func testFT2232HSecondPort() throws {
    try exerciseMultiPort(
      ports: 2, highSpeed: true, interface: 1,
      rates: [300, 9600, 115_200, 921_600, 3_000_000])
  }

  func testFT4232HFourthPort() throws {
    try exerciseMultiPort(
      ports: 4, highSpeed: true, interface: 3,
      rates: [300, 9600, 115_200, 921_600, 3_000_000])
  }

  func testFT2232HPSecondPort() throws {
    try exerciseMultiPort(
      ports: 2, highSpeed: true, interface: 1,
      rates: [300, 9600, 115_200, 921_600, 3_000_000, 12_000_000],
      product: 0x6042, release: 0x3000)
  }

  func testFTDIHPMultiPortIdentitiesAreKnown() throws {
    let identities: [(product: UInt16, release: UInt16, ports: Int)] = [
      (0x6040, 0x2800, 2),  // FT2233HP
      (0x6041, 0x2900, 4),  // FT4233HP
      (0x6042, 0x3000, 2),  // FT2232HP
      (0x6043, 0x3100, 4),  // FT4232HP
      (0x6048, 0x3600, 4),  // FT4232HA
    ]
    for identity in identities {
      let bridge = try XCTUnwrap(UsbSerialBridge.known(vendor: 0x0403, product: identity.product))
      XCTAssertTrue(bridge.multiport, "\(String(identity.product, radix: 16))")
      let chip = SimulatedFTDIMulti(
        ports: identity.ports, highSpeed: true, product: identity.product,
        release: identity.release)
      let interface = UInt8(identity.ports - 1)
      let rig = try BridgeRig(chip, interface: interface)
      XCTAssertEqual(rig.function.controlInterface, interface)
    }
  }

  func testFT2232CIsFullSpeedWithChannels() throws {
    try exerciseMultiPort(
      ports: 2, highSpeed: false, interface: 1,
      rates: [300, 9600, 115_200, 921_600])
    // Framing the chip does not have is answered unsupported, as it is
    // on the full-speed single-port chips.
    let rig = try BridgeRig(SimulatedFTDIMulti(ports: 2, highSpeed: false), interface: 0)
    try rig.start()
    XCTAssertEqual(try rig.set(coding(3_000_000), tag: 7), .done)
    XCTAssertEqual(try rig.set(coding(9600, 5), tag: 8), .unsupported)
    rig.assertClean()
  }

  func testAMultiPortChipsModemLinesAreItsOwnPorts() throws {
    let rig = try BridgeRig(SimulatedFTDIMulti(ports: 2, highSpeed: true), interface: 1)
    try rig.start()
    // The far end of the second port raises the carrier; the first
    // port's lines stay out of it.
    rig.chip.setInputs(.init(dataSetReady: true, ring: false, carrier: true), port: 1)
    rig.chip.receive(pattern(100, seed: 13), port: 1)
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals.last, [.dataSetReady, .carrierDetect])
    rig.assertClean()
  }

}

