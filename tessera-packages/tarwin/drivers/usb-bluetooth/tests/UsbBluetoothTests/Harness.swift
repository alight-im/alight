import BluetoothTransport
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbBluetooth
import UsbBluetoothSimulation
import UsbDeviceRing
import UsbHost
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

/// The Bluetooth service: its ends of the stream, and what it has read.
final class StreamClient {
  var toDriver: RingEndpoint
  var fromDriver: RingEndpoint
  /// Whole packets read, in order.
  var packets: [BluetoothPacket] = []
  var lost: [BluetoothPacketKind] = []
  var malformed = 0
  /// A service that does not read leaves the records on the ring.
  var reads = true
  /// What is left of a packet being sent.
  private var unsent: [RingRecord] = []
  private var assembler = BluetoothPacketAssembler()

  init(ring: UnsafeBufferPointer<Atomic<UInt32>>) {
    toDriver = RingEndpoint(fresh: ring, completion: false, producer: true)!
    fromDriver = RingEndpoint(fresh: ring, completion: true, producer: false)!
  }

  var events: [[UInt8]] { packets.filter { $0.kind == .event }.map(\.bytes) }
  var data: [[UInt8]] { packets.filter { $0.kind == .data }.map(\.bytes) }

  func read() {
    guard reads else { return }
    var record = RingRecord()
    while case .transferred = fromDriver.pop(into: &record) {
      switch BluetoothTransportEvent(record: record) {
      case .fragment(let fragment):
        switch assembler.add(fragment) {
        case .more: break
        case .packet(let packet): packets.append(packet)
        case .refused: malformed += 1
        }
      case .lost(let kind): lost.append(kind)
      case nil: malformed += 1
      }
    }
  }

  @discardableResult func push(_ record: RingRecord) -> Bool {
    if case .transferred = toDriver.push(record) { return true }
    return false
  }

  /// Whether nothing is left of the packets given to `send`.
  var idle: Bool { unsent.isEmpty }

  /// Puts what the ring has room for of the packet being sent; true once
  /// it is all there.
  @discardableResult func flush() -> Bool {
    var sent = 0
    while sent < unsent.count, push(unsent[sent]) { sent += 1 }
    unsent.removeFirst(sent)
    return unsent.isEmpty
  }

  /// Sends a packet; false when an earlier one has not gone yet or the
  /// packet is not well formed.
  @discardableResult func send(_ kind: BluetoothPacketKind, _ bytes: [UInt8]) -> Bool {
    guard flush() else { return false }
    let records = BluetoothPacket(kind: kind, bytes: bytes).records()
    guard !records.isEmpty else { return false }
    unsent = records
    flush()
    return true
  }
}

/// A command with `opcode` and its parameters.
func command(_ opcode: UInt16, _ parameters: [UInt8] = []) -> [UInt8] {
  [UInt8(opcode & 0xff), UInt8(opcode >> 8), UInt8(parameters.count)] + parameters
}

/// A data packet on `handle` with a payload that says which it is.
func dataPacket(_ payload: Int, seed: Int, handle: UInt16 = 0x0040) -> [UInt8] {
  [UInt8(handle & 0xff), UInt8(handle >> 8) | 0x20, UInt8(payload & 0xff), UInt8(payload >> 8)]
    + pattern(payload, seed: seed)
}

/// An event with a payload that says which it is.
func eventPacket(_ payload: Int, seed: Int, code: UInt8 = 0xff) -> [UInt8] {
  [code, UInt8(payload)] + pattern(payload, seed: seed)
}

/// A simulated controller on a simulated xHCI, the USB driver's ring
/// session in front of it, the transport driver on that session, and the
/// Bluetooth service.
final class Rig {
  let adapter: SimulatedBluetoothController
  let model: SimulatedXHCI
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let session: UsbDeviceRingSession
  let info: UsbDeviceInfo
  let function: UsbBluetoothFunction
  let driver: UsbBluetoothDriver
  let usbRing = RingMemory()
  let streamRing: RingMemory
  let regionBytes: UnsafeMutableRawBufferPointer
  let client: StreamClient
  var events: [UsbBluetoothEvent] = []
  var hostSignals = 0
  var clientSignals = 0

  init(
    _ options: SimulatedBluetoothController.Options = .init(),
    configuration: UsbBluetoothConfiguration = .init()
  ) throws {
    adapter = SimulatedBluetoothController(options)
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
      UsbBluetoothFunction.first(device: info.descriptor, configuration: info.configuration))
    host = UsbDeviceRingHost(controller: controller)
    regionBytes = .allocate(byteCount: configuration.regionBytes(function: function), alignment: 4096)
    regionBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(regionBytes)
    // As the USB driver gives it: the whole device on the device's node,
    // the function's interfaces on an interface's.
    session = try host.open(
      device: info,
      scope: function.commandRecipient == .device ? .device : .interfaces(function.interfaces),
      ring: usbRing.view, region: region
    ).get()
    streamRing = RingMemory(count: UInt32(configuration.streamBacklog))
    client = StreamClient(ring: streamRing.view)
    driver = try XCTUnwrap(
      UsbBluetoothDriver(
        function: function, configuration: configuration,
        client: UsbDeviceRingClient(ring: usbRing.view)!, region: region, stream: streamRing.view))
  }
  deinit { regionBytes.deallocate() }

  /// One turn of every loop: the transport driver, the USB driver, the bus.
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
  func collect(_ result: UsbBluetoothService) {
    events += result.events
    if result.notifyHost { hostSignals += 1 }
    if result.notifyClient { clientSignals += 1 }
    client.read()
    client.flush()
  }

  @discardableResult func run(turns: Int = 2000, until finished: () -> Bool) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn()
    }
    return finished()
  }

  @discardableResult func start() throws -> UsbBluetoothRegistration? {
    collect(driver.start())
    try turn()
    return driver.registration
  }

  /// Sends a packet whole, turning the loops until the stream took it.
  func send(_ kind: BluetoothPacketKind, _ bytes: [UInt8]) throws {
    XCTAssertTrue(try run { self.client.send(kind, bytes) })
    XCTAssertTrue(try run { self.client.idle })
  }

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
