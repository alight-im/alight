import SmartCardDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbCcid
import UsbCcidSimulation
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

/// A simulated xHCI with devices on it, serviced as the USB host driver
/// services it: devices come and go, and sessions end with their device.
final class SimulatedBus {
  let model: SimulatedXHCI
  let controller: XHCIController
  let host: UsbDeviceRingHost
  var devices: [UInt8: UsbDeviceInfo] = [:]
  var sessions: [UInt16: UsbDeviceRingSession] = [:]
  var refused = 0

  init(_ plug: (SimulatedXHCI) -> Void) throws {
    model = SimulatedXHCI()
    plug(model)
    controller = try XHCIController(registers: model, memory: model, delay: model)
    host = UsbDeviceRingHost(controller: controller)
    try settle()
  }

  /// One turn of the USB host's loop and of the bus.
  func turn(microseconds: UInt64 = 125) throws {
    for session in sessions.values { _ = host.pump(session) }
    var rounds = 0
    repeat {
      rounds += 1
      let serviced = try controller.service().get()
      _ = host.deliver(serviced.completions)
      for event in serviced.events {
        switch event {
        case .attached(let info): devices[info.slot] = info
        case .detached(let slot):
          devices[slot] = nil
          for session in host.sessions(slot: slot) {
            _ = host.pump(session)
            host.close(session)
            sessions[session.id] = nil
          }
        case .refused: refused += 1
        case .wokeUp: break
        }
      }
    } while controller.busWorkWaiting && rounds < 8
    for session in sessions.values { _ = host.pump(session) }
    model.advance(microseconds: microseconds)
  }

  func settle(turns: Int = 24) throws {
    for _ in 0..<turns { try turn(microseconds: 1000) }
  }

  func device(port: UInt8) -> UsbDeviceInfo? {
    devices.values.first { $0.portPath.bytes == [port] }
  }

  func open(_ info: UsbDeviceInfo, scope: UsbRingScope, ring: RingMemory, region: UsbTransferRegion)
    throws -> UsbDeviceRingSession
  {
    let session = try host.open(device: info, scope: scope, ring: ring.view, region: region).get()
    sessions[session.id] = session
    return session
  }
}

/// A simulated reader on a simulated xHCI, the USB driver's ring session
/// in front of its CCID interface, and the class driver on it.
final class Rig {
  let reader: SimulatedCardReader
  let bus: SimulatedBus
  let configuration: UsbCcidConfiguration
  private(set) var info: UsbDeviceInfo!
  private(set) var function: UsbCcidFunction!
  private(set) var driver: UsbCcidDriver!
  private var session: UInt16 = 0
  private var rings: [RingMemory] = []
  private var regions: [UnsafeMutableRawBufferPointer] = []
  var events: [UsbCcidEvent] = []
  var hostSignals = 0
  var clientSignals = 0
  /// The virtual time at which the driver is to be called again.
  var deadline: UInt64?
  /// Every wait the driver asked for, in milliseconds.
  var waits: [UInt32] = []

  init(
    _ options: SimulatedCardReader.Options = .init(),
    configuration: UsbCcidConfiguration = .init(), cards: [SimulatedSmartCard?] = []
  ) throws {
    self.configuration = configuration
    let reader = SimulatedCardReader(options)
    for (slot, card) in cards.enumerated() { if let card { reader.insert(card, slot: slot) } }
    self.reader = reader
    bus = try SimulatedBus { $0.attach(reader, port: 1) }
    try connect()
  }
  deinit { for region in regions { region.deallocate() } }

  func connect() throws {
    info = try XCTUnwrap(bus.device(port: 1))
    function = try XCTUnwrap(
      UsbCcidFunction(
        configuration: info.configuration, descriptors: info.configurationBytes,
        interface: reader.interface))
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: UsbCcidDriver.regionBytes(function: function, configuration: configuration),
      alignment: 4096)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    regions.append(bytes)
    let ring = RingMemory()
    rings.append(ring)
    let region = UsbTransferRegion(bytes)
    session = try bus.open(
      info, scope: .interfaces(function.interfaces), ring: ring, region: region
    ).id
    driver = try XCTUnwrap(
      UsbCcidDriver(
        function: function, configuration: configuration,
        client: UsbDeviceRingClient(ring: ring.view)!, region: region))
    events = []
    deadline = nil
  }

  var now: UInt64 { bus.model.clock.microseconds }

  func collect(_ result: UsbCcidService) {
    events += result.events
    if result.notifyHost { hostSignals += 1 }
    if result.notifyClient { clientSignals += 1 }
    if let wait = result.wait {
      waits.append(wait)
      deadline = now + UInt64(wait) * 1000
    }
  }

  /// One turn of every loop: the class driver, the USB driver, the bus,
  /// and the timer.
  func turn(microseconds: UInt64 = 125) throws {
    collect(driver.service())
    try bus.turn(microseconds: microseconds)
    collect(driver.service())
    // The manager stops the driver of a node that is gone.
    if bus.sessions[session] == nil, driver.state != .removed { collect(driver.deviceLeft()) }
    if let due = deadline, now >= due {
      deadline = nil
      collect(driver.deadlinePassed())
    }
  }

  @discardableResult func run(
    turns: Int = 4000, microseconds: UInt64 = 125, until finished: () -> Bool
  ) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn(microseconds: microseconds)
    }
    return finished()
  }

  /// Starts the driver and runs until it is ready (or has given up).
  @discardableResult func start() throws -> Bool {
    collect(driver.start())
    try run { self.driver.state != .starting }
    return driver.state == .ready
  }

  /// Calls an operation of the driver.
  func call<Answer>(
    _ operation: (UsbCcidDriver, inout UsbCcidService) -> Result<Answer, DriverError>
  ) -> Result<Answer, DriverError> {
    var result = UsbCcidService()
    let answer = operation(driver, &result)
    collect(result)
    return answer
  }

  func state(_ slot: UInt8 = 0) throws -> SmartCardSlotState { try driver.slotState(slot).get() }

  /// Runs until the slot's operation has ended.
  @discardableResult
  func finish(_ slot: UInt8 = 0, turns: Int = 4000) throws -> SmartCardSlotState {
    try run(turns: turns) { (try? self.state(slot).activity) != .exchanging
      && (try? self.state(slot).activity) != .poweringOn
      && (try? self.state(slot).activity) != .poweringOff }
    return try state(slot)
  }

  @discardableResult func powerOn(_ slot: UInt8 = 0) throws -> SmartCardSlotState {
    try call { $0.powerOn(slot: slot, &$1) }.get()
    return try finish(slot)
  }

  /// Sends a command APDU and gives the response APDU; nil when the
  /// exchange failed (the slot's state says why).
  func exchange(_ apdu: [UInt8], slot: UInt8 = 0, turns: Int = 4000) throws -> [UInt8]? {
    try call { $0.transmit(slot: slot, apdu: apdu, &$1) }.get()
    try finish(slot, turns: turns)
    return try driver.takeResponse(slot: slot).get()
  }

  /// Lets what the reader has to tell by itself arrive.
  func settle(turns: Int = 40) throws { try run(turns: turns) { false } }

  func assertClean(
    _ cards: [SimulatedSmartCard] = [], file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(bus.model.findings, [], file: file, line: line)
    XCTAssertEqual(reader.protocolErrors, [], file: file, line: line)
    for card in cards { XCTAssertEqual(card.protocolErrors, [], file: file, line: line) }
    XCTAssertEqual(bus.refused, 0, file: file, line: line)
  }
}

/// A command APDU with the short lengths.
func command(_ instruction: UInt8, _ first: UInt8 = 0, _ second: UInt8 = 0, data: [UInt8] = [],
  expects: Int? = nil
) -> [UInt8] {
  var apdu: [UInt8] = [0x00, instruction, first, second]
  if !data.isEmpty { apdu += [UInt8(data.count)] + data }
  if let expects { apdu.append(UInt8(truncatingIfNeeded: expects)) }
  return apdu
}

/// A command APDU with the extended lengths.
func extendedCommand(_ instruction: UInt8, _ first: UInt8 = 0, _ second: UInt8 = 0,
  data: [UInt8] = [], expects: Int? = nil
) -> [UInt8] {
  var apdu: [UInt8] = [0x00, instruction, first, second, 0]
  if !data.isEmpty { apdu += [UInt8(data.count >> 8), UInt8(data.count & 0xff)] + data }
  if let expects { apdu += [UInt8(expects >> 8 & 0xff), UInt8(expects & 0xff)] }
  return apdu
}

/// What the simulated card's pattern command (INS 0xB0) answers with.
func cardPattern(_ count: Int) -> [UInt8] { (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) } }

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
