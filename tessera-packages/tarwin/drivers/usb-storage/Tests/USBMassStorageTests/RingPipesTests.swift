@testable import USBMassStorage
import Synchronization
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

// The Bulk-Only transport over the `UsbDevice` ring session: the same
// serialized SCSI contract as the in-process boot transport, driven
// through the real ring host on the simulated xHCI controller.

/// An A.4 ring pair as the driver and the host would share it.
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

/// The test pump: one wait turns the controller, moves completions into
/// the session's ring and pumps its requests onto the bus, advancing the
/// model's clock a step at a time until the deadline.
private final class Harness: UsbRingStoragePump {
  let model = SimulatedXHCI()
  let device = SimulatedMassStorage()
  let controller: XHCIController
  let host: UsbDeviceRingHost
  let ring = RingMemory()
  let bytes: UnsafeMutableRawBufferPointer
  let region: UsbTransferRegion
  private(set) var session: UsbDeviceRingSession?

  init() throws {
    model.attach(device, port: 1)
    controller = try XHCIController(registers: model, memory: model, delay: model)
    host = UsbDeviceRingHost(controller: controller)
    bytes = .allocate(
      byteCount: Int(UsbRingStoragePipes.bulkOffset) + BulkOnly.limit, alignment: 4096)
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    region = UsbTransferRegion(bytes)
  }
  deinit { bytes.deallocate() }

  var microseconds: UInt64 { model.clock.microseconds }
  /// Waits the transport made, for the cost benchmark.
  private(set) var waits = 0

  /// Enumerates the device and opens the session on its interface.
  func open() throws -> (session: UsbDeviceRingSession, info: UsbDeviceInfo) {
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
    return (session, info)
  }

  /// One turn of everything that moves the session: the bus, the
  /// completions into its ring and its requests onto the bus. The pipes
  /// drain the ring before and after every wait, so one turn a wait
  /// converges; their deadline ends a host that never answers.
  func awaitSession(deadlineMicroseconds deadline: UInt64) {
    guard let session, model.clock.microseconds < deadline else { return }
    waits += 1
    guard let serviced = try? controller.service().get() else { return }
    _ = host.deliver(serviced.completions)
    _ = host.pump(session)
    model.advance(microseconds: 50)
  }
}

final class RingPipesTests: XCTestCase {
  private func pipes(_ harness: Harness) throws -> UsbRingStoragePipes {
    _ = try harness.open()
    return UsbRingStoragePipes(
      client: UsbDeviceRingClient(ring: harness.ring.view)!, region: harness.region,
      pump: harness)
  }

  func testProbeReadWriteThroughRing() throws {
    let harness = try Harness()
    let transport = try pipes(harness)
    let interface = try BulkInterface(
      configuration: harness.session!.device.configurationBytes, number: 0)
    var disk = try USBDisk(pipes: transport, interface: interface, lun: 0)
    XCTAssertEqual(disk.blocks, 128)
    XCTAssertEqual(disk.blockBytes, 512)
    let written = [UInt8](repeating: 0xa5, count: 1024)
    try disk.write(lba: 3, blocks: 2, data: written)
    XCTAssertEqual(try disk.read(lba: 3, blocks: 2), written)
    try disk.flush()
    XCTAssertEqual(deviceFindings(harness), [])
  }

  func testRemovalDetachesTheTransport() throws {
    let harness = try Harness()
    let transport = try pipes(harness)
    let interface = try BulkInterface(
      configuration: harness.session!.device.configurationBytes, number: 0)
    var disk = try USBDisk(pipes: transport, interface: interface, lun: 0)
    harness.model.detach(port: 1)
    XCTAssertThrowsError(try disk.read(lba: 0, blocks: 1)) { error in
      XCTAssertEqual(error as? StorageError, .detached)
    }
  }

  func testUnservicedSessionTimesOut() throws {
    let harness = try Harness()
    _ = try harness.open()
    // A pump whose clock runs but whose bus never moves: no completion
    // ever arrives, and the transport gives up inside its time limit.
    final class DeadPump: UsbRingStoragePump {
      var clock: UInt64 = 0
      var microseconds: UInt64 { clock }
      func awaitSession(deadlineMicroseconds deadline: UInt64) { clock = deadline }
    }
    let dead = DeadPump()
    let transport = UsbRingStoragePipes(
      client: UsbDeviceRingClient(ring: harness.ring.view)!, region: harness.region,
      pump: dead, timeoutMicroseconds: 5000)
    XCTAssertThrowsError(try transport.massStorageReset(interface: 0)) { error in
      XCTAssertEqual(error as? StorageError, .transport)
    }
  }

  private func deviceFindings(_ harness: Harness) -> [String] {
    harness.device.protocolErrors
  }

  /// Benchmark: a command costs the same waits however many have run.
  func testCommandCostStaysFlat() throws {
    let harness = try Harness()
    let transport = try pipes(harness)
    let interface = try BulkInterface(
      configuration: harness.session!.device.configurationBytes, number: 0)
    var disk = try USBDisk(pipes: transport, interface: interface, lun: 0)
    func batch(_ count: Int) throws -> Int {
      let before = harness.waits
      for index in 0..<count {
        _ = try disk.read(lba: UInt64(index % 100), blocks: 1)
      }
      return harness.waits - before
    }
    _ = try batch(200)
    let early = try batch(200)
    _ = try batch(4000)
    let late = try batch(200)
    print("ring transport: \(late) waits for 200 reads (\(early) early)")
    XCTAssertLessThanOrEqual(late * 10, early * 11)
    XCTAssertEqual(deviceFindings(harness), [])
  }
}
