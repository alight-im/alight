#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TarwinBlockWire
import XCTest

@testable import TarwinBlockHosted

/// The hosted zoned-device model: durable whole-zone control state, exact
/// sequential write-pointer enforcement and restart idempotence against the
/// real sparse image and its double-copy sidecar.
final class HostedZoneTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4zone.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  private struct WriteRig {
    let backing: UnsafeMutableRawBufferPointer
    let list: UnsafeMutableRawBufferPointer
    let listAddress: UInt64
    let backingBlocks: UInt32
    let map: HostedBlockDriver.Map

    static func make(blocks: UInt32) -> WriteRig {
      let backing = UnsafeMutableRawBufferPointer.allocate(
        byteCount: Int(blocks) * HostedBlockDevice.blockBytes, alignment: 4096)
      backing.initializeMemory(as: UInt8.self, repeating: 0x5C)
      let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
      let address = UInt64(UInt(bitPattern: backing.baseAddress!))
      let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
      let map: HostedBlockDriver.Map = { candidate, bytes, _ in
        if candidate == listAddress, bytes == 16 { return list }
        if candidate == address, bytes <= UInt64(backing.count), bytes <= UInt64(Int.max) {
          return UnsafeMutableRawBufferPointer(start: backing.baseAddress!, count: Int(bytes))
        }
        return nil
      }
      return WriteRig(
        backing: backing, list: list, listAddress: listAddress, backingBlocks: blocks, map: map)
    }

    func release() {
      backing.deallocate()
      list.deallocate()
    }

    func request(
      id: UInt64, lba: UInt64, blocks: UInt64, op: BlockOp = .write, epoch: UInt64 = 1
    ) -> BlockRequest {
      BlockRequest(
        id: id, epoch: epoch, lba: lba, blocks: blocks, queue: 0, op: op, qos: .standard,
        payload: BlockPayload(list: listAddress, vectors: 1))!
    }

    func serve(
      _ driver: HostedBlockDriver, _ request: BlockRequest, blocks: UInt32
    ) -> BlockStatus {
      precondition(blocks <= backingBlocks)
      let vectors = [
        BlockDmaVector(
          address: UInt64(UInt(bitPattern: backing.baseAddress!)),
          bytes: blocks * UInt32(HostedBlockDevice.blockBytes))
      ]
      return vectors.withUnsafeBufferPointer { driver.serve(request, vectors: $0, map: map) }.status
    }
  }

  func testSequentialWritePointerPersistsAndFinishResetControlTheZone() throws {
    let path = dir + "/zoned.img"
    do {
      let device = try HostedBlockDevice.create(path: path, blocks: 12, zoneBlocks: 4)
      let driver = HostedBlockDriver(device: device)
      XCTAssertEqual(driver.limits.zoneBlocks, 4)
      XCTAssertFalse(driver.limits.discard)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .empty, writePointer: 0))

      let rig = WriteRig.make(blocks: 2)
      defer { rig.release() }
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 1, lba: 0, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .implicitOpen, writePointer: 1))
      // End-of-pointer position alone is not enough: different bytes are a
      // random rewrite and remain refused, while byte-identical input is the
      // exact replay a lost completion produces.
      rig.backing[0] ^= 0xFF
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 1, lba: 0, blocks: 1, epoch: 2), blocks: 1), .unsupported)
      rig.backing[0] ^= 0xFF
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 1, lba: 0, blocks: 1, epoch: 2), blocks: 1), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 1)
      // A gap is not sequential media truth.
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 3, lba: 2, blocks: 1), blocks: 1), .unsupported)
      // Continuing exactly at the pointer is valid, including a multi-block
      // short write inside one zone.
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 4, lba: 1, blocks: 2), blocks: 2), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 3)
      // A second zone is independent.
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 5, lba: 4, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 4)?.writePointer, 1)
    }

    do {
      let device = try HostedBlockDevice.open(path: path)
      XCTAssertEqual(device.zoneBlocks, 4)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 3)
      XCTAssertEqual(device.zoneSnapshot(containing: 4)?.writePointer, 1)
      // The replay identity itself is durable control state: after a close
      // and reopen, only the same scheduler operation under a new epoch is
      // acknowledged at the end of the pointer. An unrelated write there is
      // still a random rewrite even when its bytes happen to match.
      let replayRig = WriteRig.make(blocks: 2)
      defer { replayRig.release() }
      let driver = HostedBlockDriver(device: device)
      XCTAssertEqual(
        replayRig.serve(
          driver, replayRig.request(id: 4, lba: 1, blocks: 2, epoch: 2), blocks: 2), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 3)
      XCTAssertEqual(
        replayRig.serve(
          driver, replayRig.request(id: 6, lba: 1, blocks: 2, epoch: 2), blocks: 2), .unsupported)
      XCTAssertEqual(device.zone(0, count: 4, action: .finish), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .full, writePointer: 4))
      // Finish is idempotent for a restart replay.
      XCTAssertEqual(device.zone(0, count: 4, action: .finish), .ok)
      XCTAssertEqual(device.zone(0, count: 4, action: .reset), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .empty, writePointer: 0))
    }

    let device = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .empty, writePointer: 0))
    let block = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 16)
    defer { block.deallocate() }
    block.initializeMemory(as: UInt8.self, repeating: 0xFF)
    XCTAssertTrue(device.read(0, into: block))
    XCTAssertTrue(block.allSatisfy { $0 == 0 }, "reset deterministically zeroes the reused zone")
  }

  func testOpenCloseAndImplicitOpenTransitionsSurviveReopen() throws {
    let path = dir + "/transitions.img"
    do {
      let device = try HostedBlockDevice.create(path: path, blocks: 8, zoneBlocks: 4)
      XCTAssertEqual(device.zone(0, count: 4, action: .open), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.condition, .explicitOpen)
      XCTAssertEqual(device.zone(0, count: 4, action: .open), .ok, "open replay is idempotent")
      XCTAssertEqual(device.zone(0, count: 4, action: .close), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.condition, .closed)
      let rig = WriteRig.make(blocks: 1)
      defer { rig.release() }
      let driver = HostedBlockDriver(device: device)
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 1, lba: 0, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.condition, .implicitOpen)
    }
    let device = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .implicitOpen, writePointer: 1))
    XCTAssertEqual(device.zone(0, count: 4, action: .close), .ok)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .closed, writePointer: 1))
  }

  func testZonedWritesCannotCrossZoneBoundaryAndZeroAdvancesPointer() throws {
    let device = try HostedBlockDevice.create(path: dir + "/bounds.img", blocks: 8, zoneBlocks: 4)
    let driver = HostedBlockDriver(device: device)
    let rig = WriteRig.make(blocks: 2)
    defer { rig.release() }
    XCTAssertEqual(
      rig.serve(driver, rig.request(id: 1, lba: 3, blocks: 2), blocks: 2), .unsupported)
    let zero = BlockRequest(
      id: 2, epoch: 1, lba: 0, blocks: 2, queue: 0, op: .zero, qos: .standard,
      payload: BlockPayload())!
    XCTAssertEqual(
      driver.serve(zero, vectors: .init(start: nil, count: 0), map: { _, _, _ in nil }).status,
      .ok)
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 2)
    let zeroReplay = BlockRequest(
      id: 2, epoch: 2, lba: 0, blocks: 2, queue: 0, op: .zero, qos: .standard,
      payload: BlockPayload())!
    XCTAssertEqual(
      driver.serve(zeroReplay, vectors: .init(start: nil, count: 0), map: { _, _, _ in nil }).status,
      .ok, "zero replay at the same end pointer is idempotent")
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 2)
  }

  func testHostAwareConventionalWritesPersistTheirModelAndPointerEffect() throws {
    let path = dir + "/host-aware.img"
    do {
      let device = try HostedBlockDevice.create(
        path: path, blocks: 8, zoneBlocks: 4, zoneModel: .hostAware)
      let driver = HostedBlockDriver(device: device)
      XCTAssertEqual(device.zoneModel, .hostAware)
      XCTAssertEqual(driver.limits.zoneModel, .hostAware)
      let rig = WriteRig.make(blocks: 1)
      defer { rig.release() }

      // A host-aware conventional write may begin away from the pointer. It
      // implicitly opens the zone but does not move the pointer it did not use.
      XCTAssertEqual(rig.serve(driver, rig.request(id: 1, lba: 1, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .implicitOpen, writePointer: 0))

      // A write beginning at the pointer still advances exactly by its own
      // length. This keeps sequential use of a host-aware device meaningful.
      XCTAssertEqual(rig.serve(driver, rig.request(id: 2, lba: 0, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .implicitOpen, writePointer: 1))

      // The replay is behind the advanced pointer. Host-aware media accepts
      // it as an idempotent conventional rewrite rather than needing the
      // host-managed byte-exact duplicate edge or moving the pointer twice.
      XCTAssertEqual(
        rig.serve(driver, rig.request(id: 2, lba: 0, blocks: 1, epoch: 2), blocks: 1), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 1)

      // Closing is management state, not a write prohibition on a host-aware
      // device: the next conventional write implicitly reopens the zone.
      XCTAssertEqual(device.zone(0, count: 4, action: .close), .ok)
      XCTAssertEqual(device.zoneSnapshot(containing: 0)?.condition, .closed)
      XCTAssertEqual(rig.serve(driver, rig.request(id: 3, lba: 2, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .implicitOpen, writePointer: 1))

      // Sequential writes still fill the zone. A host-aware full zone is not
      // write-protected media: conventional rewrites remain valid, while the
      // full condition and end pointer remain truthful zone-management state.
      XCTAssertEqual(rig.serve(driver, rig.request(id: 4, lba: 1, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(rig.serve(driver, rig.request(id: 5, lba: 2, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(rig.serve(driver, rig.request(id: 6, lba: 3, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .full, writePointer: 4))
      XCTAssertEqual(rig.serve(driver, rig.request(id: 7, lba: 0, blocks: 1), blocks: 1), .ok)
      XCTAssertEqual(
        device.zoneSnapshot(containing: 0),
        HostedZoneState(condition: .full, writePointer: 4))
    }

    let reopened = try HostedBlockDevice.open(path: path)
    XCTAssertEqual(reopened.zoneModel, .hostAware)
    XCTAssertEqual(
      reopened.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .full, writePointer: 4))
    XCTAssertEqual(HostedBlockDriver(device: reopened).limits.zoneModel, .hostAware)
  }

  func testVersionOneZoneMetadataMeansHostManagedAndVersionTwoIsStrict() {
    let header = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.headerBytes, alignment: 16)
    defer { header.deallocate() }
    header.initializeMemory(as: UInt8.self, repeating: 0)
    func put32(_ value: UInt32, at offset: Int) {
      for byte in 0..<4 { header[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
    }
    func put64(_ value: UInt64, at offset: Int) {
      for byte in 0..<8 { header[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
    }

    put32(HostedZoneMetadata.magic, at: 0)
    put32(1, at: 4)
    put64(4, at: 8)
    put64(2, at: 16)
    put32(
      HostedCRC32.checksum(UnsafeRawBufferPointer(start: header.baseAddress, count: 24)), at: 24)
    guard let legacy = HostedZoneMetadata.readHeader(.init(header)) else {
      return XCTFail("version-one host-managed header rejected")
    }
    XCTAssertEqual(legacy.zoneBlocks, 4)
    XCTAssertEqual(legacy.count, 2)
    XCTAssertEqual(legacy.model, .hostManaged)

    header.initializeMemory(as: UInt8.self, repeating: 0)
    HostedZoneMetadata.writeHeader(into: header, zoneBlocks: 4, count: 2, model: .hostAware)
    guard let current = HostedZoneMetadata.readHeader(.init(header)) else {
      return XCTFail("version-two host-aware header rejected")
    }
    XCTAssertEqual(current.model, .hostAware)
    header[40] = 1
    XCTAssertNil(HostedZoneMetadata.readHeader(.init(header)), "reserved header bytes fail closed")
  }
}
