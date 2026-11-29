import PrinterDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbPrinter
import UsbPrinterSimulation
import UsbSimulation
import XCTest

/// An A.4 ring pair as two processes would share it.
final class RingMemory {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init(count: UInt32 = 64) {
    let bytes = Int(RingFormat.records) + 2 * Int(count) * 64
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for index in cells.indices { cells.initializeElement(at: index, to: Atomic(0)) }
    cells[0].store(RingFormat.magic, ordering: .relaxed)
    cells[1].store(UInt32(RingFormat.version), ordering: .relaxed)
    cells[2].store(count, ordering: .relaxed)
    cells[3].store(64, ordering: .relaxed)
  }
  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
}

/// The channel's client: its ends of the stream, and what it has read.
final class StreamClient {
  var toDriver: RingEndpoint
  var fromDriver: RingEndpoint
  var received: [UInt8] = []
  var replies: [UInt32: PrinterStatus] = [:]
  var statuses: [(port: PrinterPortStatus, status: PrinterStatus)] = []
  var lost = 0
  var restarts = 0
  /// Everything read, in order.
  var events: [PrinterEvent] = []
  var malformed = 0
  /// A client that does not read leaves the events on the ring.
  var reads = true

  init(ring: UnsafeBufferPointer<Atomic<UInt32>>) {
    toDriver = RingEndpoint(fresh: ring, completion: false, producer: true)!
    fromDriver = RingEndpoint(fresh: ring, completion: true, producer: false)!
  }

  func read(keepingEvents: Bool = true) {
    guard reads else { return }
    var record = RingRecord()
    while case .transferred = fromDriver.pop(into: &record) {
      guard let event = PrinterEvent(record: record) else {
        malformed += 1
        continue
      }
      if keepingEvents { events.append(event) }
      switch event {
      case .data(let bytes): received += bytes
      case .reply(let tag, let status): replies[tag] = status
      case .portStatus(let port, let status): statuses.append((port, status))
      case .lost(let bytes): lost += Int(bytes)
      case .restarted: restarts += 1
      }
    }
  }

  /// False when the ring is full.
  @discardableResult func request(_ request: PrinterRequest) -> Bool {
    guard let record = request.record() else { return false }
    if case .transferred = toDriver.push(record) { return true }
    return false
  }

  /// Sends bytes as records of `piece` at most; returns how many the ring took.
  @discardableResult func send(_ bytes: [UInt8], piece: Int = PrinterStreamLimits.recordBytes) -> Int {
    var at = 0
    while at < bytes.count {
      let end = min(bytes.count, at + piece)
      guard request(.data(Array(bytes[at..<end]))) else { break }
      at = end
    }
    return at
  }
}

/// A simulated printer on a simulated xHCI, the USB driver's ring session
/// in front of one of its interfaces, the class driver on that session,
/// and the channel's client.
final class Rig {
  let adapter: SimulatedPrinter
  let channel: Int
  let model: SimulatedXHCI
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let session: UsbDeviceRingSession
  let info: UsbDeviceInfo
  let function: UsbPrinterFunction
  let driver: UsbPrinterDriver
  let usbRing = RingMemory()
  let streamRing: RingMemory
  let regionBytes: UnsafeMutableRawBufferPointer
  let client: StreamClient
  var events: [UsbPrinterEvent] = []
  var hostSignals = 0
  var clientSignals = 0

  init(
    _ options: SimulatedPrinter.Options = .init(),
    configuration: UsbPrinterConfiguration = .init(), channel: Int = 0
  ) throws {
    self.channel = channel
    adapter = SimulatedPrinter(options)
    model = SimulatedXHCI()
    model.attach(adapter, port: 1)
    controller = try XHCIController(registers: model, memory: model, delay: model)
    var found: UsbDeviceInfo?
    for _ in 0..<64 where found == nil {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { found = info }
      }
      model.advance(microseconds: 1000)
    }
    info = try XCTUnwrap(found)
    function = try XCTUnwrap(
      UsbPrinterFunction(
        configuration: info.configuration, interface: adapter.interface(of: channel)))
    host = UsbDeviceRingHost(controller: controller)
    regionBytes = .allocate(byteCount: configuration.regionBytes, alignment: 4096)
    regionBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(regionBytes)
    session = try host.open(
      device: info, scope: .interfaces(function.interfaces), ring: usbRing.view, region: region
    ).get()
    streamRing = RingMemory(count: UInt32(configuration.streamBacklog))
    client = StreamClient(ring: streamRing.view)
    driver = try XCTUnwrap(
      UsbPrinterDriver(
        function: function, configuration: configuration,
        client: UsbDeviceRingClient(ring: usbRing.view)!, region: region, stream: streamRing.view))
  }
  deinit { regionBytes.deallocate() }

  var keepsEvents = true

  /// One turn of every loop: the class driver, the USB driver, the bus.
  func turn() throws {
    collect(driver.service())
    let serviced = try controller.service().get()
    _ = host.deliver(serviced.completions)
    for event in serviced.events {
      if case .wokeUp(let slot) = event { host.wokeUp(slot: slot) }
    }
    _ = host.pump(session)
    collect(driver.service())
    model.advance(microseconds: 125)
  }
  func collect(_ result: UsbPrinterService) {
    events += result.events
    if result.notifyHost { hostSignals += 1 }
    if result.notifyClient { clientSignals += 1 }
    client.read(keepingEvents: keepsEvents)
  }

  @discardableResult func run(turns: Int = 2000, until finished: () -> Bool) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn()
    }
    return finished()
  }

  /// Starts the driver and runs until it is ready (or has given up).
  @discardableResult func start() throws -> PrinterIdentity? {
    collect(driver.start())
    try run { self.driver.state != .starting }
    return driver.state == .running ? driver.identity : nil
  }

  /// What the printer got on the rig's channel.
  var sent: [UInt8] { adapter.sent[channel] }
  func respond(_ bytes: [UInt8]) { adapter.respond(bytes, channel: channel) }
  var bytesWaiting: Int { adapter.bytesWaiting(channel: channel) }

  func assertClean(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(model.findings, [], file: file, line: line)
    XCTAssertEqual(adapter.protocolErrors, [], file: file, line: line)
    XCTAssertEqual(client.malformed, 0, file: file, line: line)
  }
}

/// `count` bytes whose content says which they are.
func pattern(_ count: Int, seed: Int) -> [UInt8] {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(count)
  var state = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ 12345)
  for _ in 0..<count {
    state = state &* 1_664_525 &+ 1_013_904_223
    bytes.append(UInt8(state >> 24))
  }
  return bytes
}
