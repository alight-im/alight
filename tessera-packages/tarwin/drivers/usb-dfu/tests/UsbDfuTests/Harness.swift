import FirmwareUpdateDevice
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbDfu
import UsbDfuSimulation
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

/// A simulated DFU device on a simulated xHCI, the USB driver's ring
/// session in front of its DFU interface, and the class driver on it.
/// `connect()` makes a new session and driver for the device that is on
/// the port now, as the manager starts a new driver for a new node.
final class Rig {
  let device: SimulatedDfuDevice
  let bus: SimulatedBus
  let configuration: UsbDfuConfiguration
  private(set) var info: UsbDeviceInfo!
  private(set) var function: UsbDfuFunction!
  private(set) var driver: UsbDfuDriver!
  private var session: UInt16 = 0
  private var rings: [RingMemory] = []
  private var regions: [UnsafeMutableRawBufferPointer] = []
  var events: [UsbDfuEvent] = []
  var hostSignals = 0
  var clientSignals = 0
  /// The virtual time at which the driver is to be called again.
  var deadline: UInt64?
  /// Every wait the driver asked for, in milliseconds.
  var waits: [UInt32] = []
  /// When the driver was called back, against when it asked to be.
  var earlyCalls = 0

  init(_ options: SimulatedDfuDevice.Options = .init(), configuration: UsbDfuConfiguration = .init(),
    firmware: [UInt8] = [1, 2, 3, 4]
  ) throws {
    self.configuration = configuration
    let device = SimulatedDfuDevice(options, firmware: firmware)
    self.device = device
    bus = try SimulatedBus { $0.attach(device, port: 1) }
    try connect()
  }
  deinit { for region in regions { region.deallocate() } }

  func connect() throws {
    info = try XCTUnwrap(bus.device(port: 1))
    function = try XCTUnwrap(
      UsbDfuFunction(
        configuration: info.configuration, descriptors: info.configurationBytes,
        interface: device.dfuInterface))
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: UsbDfuDriver.regionBytes(function: function, configuration: configuration),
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
      UsbDfuDriver(
        function: function, configuration: configuration,
        client: UsbDeviceRingClient(ring: ring.view)!, region: region))
    events = []
    deadline = nil
  }

  var now: UInt64 { bus.model.clock.microseconds }

  func collect(_ result: UsbDfuService) {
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
  func turn() throws {
    collect(driver.service())
    try bus.turn()
    collect(driver.service())
    // The manager stops the driver of a node that is gone.
    if bus.sessions[session] == nil, driver.state != .removed { collect(driver.deviceLeft()) }
    if let due = deadline, now >= due {
      deadline = nil
      collect(driver.deadlinePassed())
    }
  }

  @discardableResult func run(turns: Int = 4000, until finished: () -> Bool) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn()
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
  func call<Answer>(_ operation: (UsbDfuDriver, inout UsbDfuService) -> Result<Answer, DriverError>)
    -> Result<Answer, DriverError>
  {
    var result = UsbDfuService()
    let answer = operation(driver, &result)
    collect(result)
    return answer
  }

  /// Writes an image as a client does: gives bytes whenever some are
  /// taken, until the operation has ended.
  @discardableResult
  func write(_ image: [UInt8], target: UInt8 = 0, piece: Int = 3000, turns: Int = 4000) throws
    -> FirmwareUpdatePhase
  {
    try call { $0.beginWrite(target: target, bytes: UInt64(image.count), &$1) }.get()
    var at = 0
    try run(turns: turns) {
      if at < image.count, self.driver.phase == .writing {
        let end = min(image.count, at + piece)
        if case .success(let taken) = self.call({ $0.write(Array(image[at..<end]), &$1) }) {
          at += taken
        }
      }
      switch self.driver.phase {
      case .writing, .committing: return false
      default: return !self.driver.isBusy || self.driver.state != .ready
      }
    }
    return driver.phase
  }

  /// Reads an image as a client does.
  func read(target: UInt8 = 0, piece: Int = 5000) throws -> [UInt8] {
    try call { $0.beginRead(target: target, &$1) }.get()
    var image: [UInt8] = []
    try run {
      if case .success(let bytes) = self.call({ $0.read(atMost: piece, &$1) }) { image += bytes }
      return self.driver.phase != .reading
    }
    while case .success(let bytes) = call({ $0.read(atMost: piece, &$1) }), !bytes.isEmpty {
      image += bytes
    }
    return image
  }

  func assertClean(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(bus.model.findings, [], file: file, line: line)
    XCTAssertEqual(device.protocolErrors, [], file: file, line: line)
    XCTAssertEqual(bus.refused, 0, file: file, line: line)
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
