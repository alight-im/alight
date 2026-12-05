@testable import USBMassStorage
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

// UAS over the `UsbDevice` ring session, driven through the real ring host
// on the register-level simulated controller. These tests use the same
// device model as the in-process xHCI transport so the wire order and the
// transport recovery are compared with the boot path.

private final class RingMemory {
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

private final class UASHarness: UsbRingStoragePump {
  let model = SimulatedXHCI()
  let device: SimulatedUASStorage
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let ring = RingMemory()
  let bytes: UnsafeMutableRawBufferPointer
  let region: UsbTransferRegion
  private(set) var session: UsbDeviceRingSession?
  private(set) var waits = 0

  init(speed: UsbSpeed, unitAttention: Bool = false) throws {
    device = SimulatedUASStorage(speed: speed, unitAttention: unitAttention)
    model.attach(device, port: speed.usesSuperSpeedEndpointCompanions ? 3 : 1)
    controller = try XHCIController(registers: model, memory: model, delay: model)
    host = UsbDeviceRingHost(controller: controller)
    bytes = .allocate(
      byteCount: Int(UsbRingUASTransport.dataOffset) + 1024 * 1024, alignment: 4096)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    region = UsbTransferRegion(bytes)
  }
  deinit { bytes.deallocate() }

  var microseconds: UInt64 { model.clock.microseconds }

  func open() throws -> UsbDeviceInfo {
    var found: UsbDeviceInfo?
    for _ in 0..<64 where found == nil {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { found = info }
      }
      model.advance(microseconds: 1000)
    }
    let info = try XCTUnwrap(found)
    let session = try host.open(
      device: info, scope: .interfaces([0]), ring: ring.view, region: region
    ).get()
    self.session = session
    return info
  }

  func transport(info: UsbDeviceInfo) throws -> UsbRingUASTransport {
    try UsbRingUASTransport(
      client: UsbDeviceRingClient(ring: ring.view)!, region: region, device: info,
      interfaceNumber: 0, pump: self)
  }

  func awaitSession(deadlineMicroseconds deadline: UInt64) {
    guard let session, model.clock.microseconds < deadline else { return }
    waits += 1
    guard let serviced = try? controller.service().get() else { return }
    _ = host.deliver(serviced.completions)
    _ = host.pump(session)
    model.advance(microseconds: 50)
  }
}

final class RingUASTests: XCTestCase {
  private func machine(
    speed: UsbSpeed, unitAttention: Bool = false
  ) throws -> (harness: UASHarness, transport: UsbRingUASTransport) {
    let harness = try UASHarness(speed: speed, unitAttention: unitAttention)
    let info = try harness.open()
    return (harness, try harness.transport(info: info))
  }

  private func exerciseDisk(speed: UsbSpeed) throws {
    let (harness, transport) = try machine(speed: speed, unitAttention: true)
    var disk = try USBDisk(ringUAS: transport)
    XCTAssertGreaterThan(disk.blocks, 4)
    let written = (0..<(2 * SimulatedUASStorage.blockBytes)).map {
      UInt8(truncatingIfNeeded: $0 * 37 + 11)
    }
    try disk.write(lba: 1, blocks: 2, data: written)
    try disk.flush()
    XCTAssertEqual(try disk.read(lba: 1, blocks: 2), written)
    XCTAssertEqual(
      try disk.read(lba: 0, blocks: 1),
      [UInt8](repeating: 0, count: SimulatedUASStorage.blockBytes))
    try disk.discard(lba: 1, blocks: 1)
    XCTAssertEqual(
      try disk.read(lba: 1, blocks: 1),
      [UInt8](repeating: 0, count: SimulatedUASStorage.blockBytes))
    XCTAssertEqual(
      try disk.read(lba: 2, blocks: 1), Array(written.suffix(SimulatedUASStorage.blockBytes)))
    XCTAssertEqual(harness.model.findings, [])
    XCTAssertEqual(harness.device.protocolErrors, [])
  }

  func testSuperSpeedDiskRunsThroughRingStreams() throws {
    try exerciseDisk(speed: .superSpeed)
  }

  func testHighSpeedDiskRunsThroughRingWithoutStreams() throws {
    try exerciseDisk(speed: .high)
  }

  func testCheckConditionKeepsAutomaticSense() throws {
    let (harness, transport) = try machine(speed: .superSpeed)
    XCTAssertThrowsError(
      try transport.run([0x28, 0, 0, 0, 0, 200, 0, 0, 1, 0], .input(SimulatedUASStorage.blockBytes))
    ) {
      XCTAssertEqual($0 as? StorageError, .commandFailed)
    }
    XCTAssertEqual(transport.automaticSense?.count, 18)
    XCTAssertEqual(transport.automaticSense?[2], 5)
    _ = try transport.run([0, 0, 0, 0, 0, 0], .none)
    let inquiry = try transport.run([0x12, 0, 0, 0, 36, 0], .input(36))
    XCTAssertEqual(inquiry.count, 36)
    XCTAssertEqual(harness.model.findings, [])
    XCTAssertEqual(harness.device.protocolErrors, [])
  }

  func testTransportRecoversAfterAProtocolError() throws {
    let (harness, transport) = try machine(speed: .superSpeed)
    harness.device.corruptNextStatus = true
    XCTAssertThrowsError(try transport.run([0, 0, 0, 0, 0, 0], .none)) {
      XCTAssertEqual($0 as? StorageError, .invalidStatus)
    }
    _ = try transport.run([0, 0, 0, 0, 0, 0], .none)
    let inquiry = try transport.run([0x12, 0, 0, 0, 36, 0], .input(36))
    XCTAssertEqual(inquiry.count, 36)
    XCTAssertEqual(harness.model.findings, [])
    XCTAssertEqual(harness.device.protocolErrors, [])
  }

  func testRemovalDetachesTheTransport() throws {
    let (harness, transport) = try machine(speed: .superSpeed)
    var disk = try USBDisk(ringUAS: transport)
    harness.model.detach(port: 3)
    XCTAssertThrowsError(try disk.read(lba: 0, blocks: 1)) {
      XCTAssertEqual($0 as? StorageError, .detached)
    }
  }

  /// Benchmark: a serialized command costs the same waits however many
  /// commands and ring wraps came before it.
  func testCommandCostStaysFlat() throws {
    let (harness, transport) = try machine(speed: .superSpeed)
    var disk = try USBDisk(ringUAS: transport)
    func batch(_ count: Int) throws -> Int {
      let before = harness.waits
      for index in 0..<count {
        _ = try disk.read(lba: UInt64(index % 100), blocks: 1)
      }
      return harness.waits - before
    }
    _ = try batch(100)
    let early = try batch(100)
    _ = try batch(2000)
    let late = try batch(100)
    print("ring UAS transport: \(late) waits for 100 reads (\(early) early)")
    XCTAssertLessThanOrEqual(late * 10, early * 11)
    XCTAssertEqual(harness.device.protocolErrors, [])
  }
}
