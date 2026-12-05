import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlockHosted

/// End-to-end zoned loopback: zone actions and sequential write refusals are
/// carried by the real scheduler, rings, hosted service and sparse image.
final class HostedZoneLoopbackTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4zloop.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  private func serveOne(
    _ queue: inout BlockQueue, service: HostedBlockService, rings: inout LoopbackRings,
    memory: LoopbackMemory
  ) -> (id: UInt64, status: BlockStatus)? {
    for _ in 0..<64 {
      _ = service.pump(
        epoch: queue.epoch, queue: 0, requests: &rings.requestReader,
        replies: &rings.replyWriter, map: memory.map)
      var record = RingRecord()
      guard case .transferred = rings.replyReader.pop(into: &record) else { continue }
      var accepted: (UInt64, BlockStatus)?
      let finished = queue.finish(queue: 0, record: record) { id, status in
        accepted = (id, status)
      }
      return finished ? accepted : (0, .media)
    }
    return nil
  }

  private func publishEmpty(
    _ queue: inout BlockQueue, rings: inout LoopbackRings, command: BlockCommand
  ) -> Bool {
    let id = queue.enqueue(command)
    guard id != 0,
      case .ring(.transferred) = queue.publish(
        queue: 0, payload: { _, _ in BlockPayload() }, ring: &rings.requestWriter)
    else { return false }
    return true
  }

  func testZoneActionsAndWritePointerReachMediaThroughTheRealWire() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/wire-zoned.img", blocks: 8, zoneBlocks: 4)
    let service = HostedBlockService(driver: HostedBlockDriver(device: device))
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = BlockQueue(
      limits: schedulerLimits(device), queueCount: 1, pendingLimit: 8, depth: 4, slots: slots)!

    // A first sequential write moves the zone's durable write pointer through
    // exactly the same wire path an ordinary hosted write uses.
    let data = memory.allocate(bytes: HostedBlockDevice.blockBytes)
    data.initializeMemory(as: UInt8.self, repeating: 0x6A)
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let list = memory.vectorList([(address: dataAddress, bytes: UInt32(HostedBlockDevice.blockBytes))])
    let writeId = queue.enqueue(BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    XCTAssertNotEqual(writeId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: list, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("write publication did not reach the ring") }
    XCTAssertEqual(serveOne(&queue, service: service, rings: &rings, memory: memory)?.status, .ok)
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 1)

    // Finish and reset are not driver-local side effects: the scheduler owns
    // their byte-exact command state and the wire payload carries the action.
    XCTAssertTrue(
      publishEmpty(
        &queue, rings: &rings,
        command: BlockCommand(op: .zone, lba: 0, blocks: 4, qos: .standard, queue: 0, zone: .finish)))
    XCTAssertEqual(serveOne(&queue, service: service, rings: &rings, memory: memory)?.status, .ok)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .full, writePointer: 4))

    // The wire shape admits this write, but the zoned medium correctly
    // refuses it because the zone is full rather than silently random-writing.
    let fullWrite = memory.allocate(bytes: HostedBlockDevice.blockBytes)
    let fullWriteAddress = UInt64(UInt(bitPattern: fullWrite.baseAddress!))
    let fullWriteList = memory.vectorList([
      (address: fullWriteAddress, bytes: UInt32(HostedBlockDevice.blockBytes))
    ])
    let refusedId = queue.enqueue(
      BlockCommand(op: .write, lba: 3, blocks: 1, qos: .standard, queue: 0))
    XCTAssertNotEqual(refusedId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: fullWriteList, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("full-zone write publication did not reach the ring") }
    XCTAssertEqual(
      serveOne(&queue, service: service, rings: &rings, memory: memory)?.status, .unsupported)

    XCTAssertTrue(
      publishEmpty(
        &queue, rings: &rings,
        command: BlockCommand(op: .zone, lba: 0, blocks: 4, qos: .standard, queue: 0, zone: .reset)))
    XCTAssertEqual(serveOne(&queue, service: service, rings: &rings, memory: memory)?.status, .ok)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .empty, writePointer: 0))

    // Reset makes the zone writable from its start again. This is reuse, not
    // a downgrade to random writes: the write must still begin at pointer 0.
    let reusedId = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    XCTAssertNotEqual(reusedId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: list, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("reuse write publication did not reach the ring") }
    XCTAssertEqual(serveOne(&queue, service: service, rings: &rings, memory: memory)?.status, .ok)
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 1)
  }
}
