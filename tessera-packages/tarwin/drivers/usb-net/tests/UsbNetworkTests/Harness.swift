import Synchronization
import TarwinDeviceKit
import TarwinIPC
import TarwinNetWire
import UsbDeviceRing
import UsbHost
import UsbNetwork
import UsbNetworkSimulation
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

/// The frame memory the stack granted the interface: one span at `base`.
final class FrameMemory: UsbNetworkFrameMemory {
  let base: UInt64 = 0x4000_0000
  var bytes: [UInt8]
  init(count: Int) { bytes = .init(repeating: 0, count: count) }
  private func range(_ address: UInt64, _ count: Int) -> Range<Int>? {
    guard address >= base, count >= 0, address - base <= UInt64(bytes.count),
      count <= bytes.count - Int(address - base)
    else { return nil }
    return Int(address - base)..<Int(address - base) + count
  }
  func read(_ address: UInt64, count: Int) -> [UInt8]? {
    range(address, count).map { Array(bytes[$0]) }
  }
  func write(_ address: UInt64, _ data: ArraySlice<UInt8>) -> Bool {
    guard let range = range(address, data.count) else { return false }
    bytes.replaceSubrange(range, with: data)
    return true
  }
}

/// A simulated adapter on a simulated xHCI, the USB driver's ring session
/// in front of it, the class driver on that session, and the network
/// stack's end of the frame ring.
final class Rig {
  static let epoch: UInt64 = 7
  static let slotBytes = 2048

  let adapter: SimulatedNetworkAdapter
  let model: SimulatedXHCI
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let session: UsbDeviceRingSession
  let info: UsbDeviceInfo
  let function: UsbNetworkFunction
  let driver: UsbNetworkDriver
  let usbRing = RingMemory()
  let frameRing: RingMemory
  let regionBytes: UnsafeMutableRawBufferPointer
  let memory: FrameMemory
  var toDriver: RingEndpoint
  var fromDriver: RingEndpoint
  var events: [UsbNetworkEvent] = []
  var done: [NetFrameDone] = []
  private var nextID: UInt64 = 1
  private var freeSlots: [Int]
  private var slotOf: [UInt64: Int] = [:]

  init(
    _ options: SimulatedNetworkAdapter.Options = .init(),
    configuration: UsbNetworkConfiguration = .init(), frameSlots: Int = 256
  ) throws {
    adapter = SimulatedNetworkAdapter(options)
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
      UsbNetworkFunction.functions(
        configuration: info.configuration, bytes: info.configurationBytes
      ).first)
    host = UsbDeviceRingHost(controller: controller)
    regionBytes = .allocate(byteCount: configuration.regionBytes, alignment: 4096)
    regionBytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(regionBytes)
    session = try host.open(
      device: info, scope: .interfaces(function.interfaces), ring: usbRing.view, region: region
    ).get()
    frameRing = RingMemory(count: UInt32(configuration.frameBacklog))
    memory = FrameMemory(count: frameSlots * Self.slotBytes)
    freeSlots = Array((0..<frameSlots).reversed())
    toDriver = RingEndpoint(fresh: frameRing.view, completion: false, producer: true)!
    fromDriver = RingEndpoint(fresh: frameRing.view, completion: true, producer: false)!
    driver = try XCTUnwrap(
      UsbNetworkDriver(
        function: function, configuration: configuration,
        client: UsbDeviceRingClient(ring: usbRing.view)!, region: region,
        frames: frameRing.view, memory: memory, epoch: Self.epoch))
  }
  deinit { regionBytes.deallocate() }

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
  private func collect(_ result: UsbNetworkService) {
    events += result.events
    var record = RingRecord()
    while case .transferred = fromDriver.pop(into: &record) {
      guard let completion = NetFrameDone(record: record) else {
        XCTFail("the driver published a malformed completion")
        continue
      }
      done.append(completion)
      if let slot = slotOf.removeValue(forKey: completion.id) { lastSlot[completion.id] = slot }
    }
  }
  private var lastSlot: [UInt64: Int] = [:]

  @discardableResult func run(turns: Int = 2000, until finished: () -> Bool) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try turn()
    }
    return finished()
  }

  /// Starts the driver and runs until it is ready (or has given up).
  @discardableResult func start() throws -> UsbNetworkRegistration? {
    events += driver.start().events
    try run { self.driver.state != .starting }
    return driver.registration
  }

  private func slot() throws -> (index: Int, address: UInt64) {
    let index = try XCTUnwrap(freeSlots.popLast(), "the test ran out of frame buffers")
    return (index, memory.base + UInt64(index * Self.slotBytes))
  }

  /// Lends the driver a receive buffer; false when the ring is full.
  @discardableResult func post(bytes: Int? = nil, epoch: UInt64 = Rig.epoch) throws -> UInt64? {
    let (index, address) = try slot()
    let id = nextID
    let frame = try XCTUnwrap(
      NetFrame(
        direction: .receive, queue: 0, id: id, epoch: epoch, iova: address,
        bytes: UInt32(bytes ?? driver.registration?.maximumFrameBytes ?? 1514)))
    guard case .transferred = toDriver.push(frame.record()) else {
      freeSlots.append(index)
      return nil
    }
    nextID += 1
    slotOf[id] = index
    return id
  }

  /// Hands the driver a frame to send; nil when the ring is full.
  @discardableResult func send(
    _ bytes: [UInt8], epoch: UInt64 = Rig.epoch, offloads: UInt32 = 0, address: UInt64? = nil
  ) throws -> UInt64? {
    let (index, own) = try slot()
    _ = memory.write(own, bytes[...])
    let id = nextID
    let frame = try XCTUnwrap(
      NetFrame(
        direction: .transmit, queue: 0, id: id, epoch: epoch, iova: address ?? own,
        bytes: UInt32(bytes.count), offloads: offloads))
    guard case .transferred = toDriver.push(frame.record()) else {
      freeSlots.append(index)
      return nil
    }
    nextID += 1
    slotOf[id] = index
    return id
  }

  /// The bytes of a received frame, and its buffer back to the pool.
  func received(_ completion: NetFrameDone) -> [UInt8] {
    guard let index = lastSlot.removeValue(forKey: completion.id) else { return [] }
    freeSlots.append(index)
    return memory.read(memory.base + UInt64(index * Self.slotBytes), count: Int(completion.bytes)) ?? []
  }
  /// Gives the buffers of finished transmit frames back to the pool.
  func recycle() {
    for completion in done where completion.direction == .transmit {
      if let index = lastSlot.removeValue(forKey: completion.id) { freeSlots.append(index) }
    }
  }

  func assertClean(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(model.findings, [], file: file, line: line)
    XCTAssertEqual(adapter.protocolErrors, [], file: file, line: line)
  }
}

/// An Ethernet frame of `count` bytes whose content says which it is.
func frame(_ count: Int, seed: Int) -> [UInt8] {
  var bytes: [UInt8] = [0x0a, 0x1b, 0x2c, 0x3d, 0x4e, 0x5f, 2, 0, 0, 0, 0, 1, 0x88, 0xb5]
  var state = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ count)
  while bytes.count < count {
    state = state &* 1_664_525 &+ 1_013_904_223
    bytes.append(UInt8(state >> 24))
  }
  return Array(bytes.prefix(count))
}
