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
}
