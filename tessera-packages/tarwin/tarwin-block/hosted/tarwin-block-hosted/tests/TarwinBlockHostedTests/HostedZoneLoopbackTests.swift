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
    memory: LoopbackMemory, lane: UInt32 = 0
  ) -> (id: UInt64, status: BlockStatus)? {
    for _ in 0..<64 {
      _ = service.pump(
        epoch: queue.epoch, queue: lane, requests: &rings.requestReader,
        replies: &rings.replyWriter, map: memory.map)
      var record = RingRecord()
      guard case .transferred = rings.replyReader.pop(into: &record) else { continue }
      var accepted: (UInt64, BlockStatus)?
      let finished = queue.finish(queue: lane, record: record) { id, status in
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
    let driver = HostedBlockDriver(device: device)
    let service = HostedBlockService(driver: driver)
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver, queueCount: 1, pendingLimit: 8, depth: 4,
      slots: slots)!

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

  func testZonedWritePointerOrdersWritesBeforeQoSOnTheRealWire() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/zoned-order.img", blocks: 8, zoneBlocks: 4)
    let driver = HostedBlockDriver(device: device)
    let service = HostedBlockService(driver: driver)
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver, queueCount: 1, pendingLimit: 8, depth: 2,
      slots: slots)!

    func grant(_ seed: UInt8) -> (list: UInt64, data: UnsafeMutableRawBufferPointer) {
      let data = memory.allocate(bytes: HostedBlockDevice.blockBytes)
      data.initializeMemory(as: UInt8.self, repeating: seed)
      let address = UInt64(UInt(bitPattern: data.baseAddress!))
      return (memory.vectorList([(address: address, bytes: UInt32(HostedBlockDevice.blockBytes))]), data)
    }
    let firstGrant = grant(0x31)
    let secondGrant = grant(0x72)
    let first = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    let second = queue.enqueue(
      BlockCommand(op: .write, lba: 1, blocks: 1, qos: .deadline, queue: 0))
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)
    let grants = [first: firstGrant.list, second: secondGrant.list]
    func publish() -> BlockPublish {
      queue.publish(
        queue: 0,
        payload: { id, _ in grants[id].map { BlockPayload(list: $0, vectors: 1) } },
        ring: &rings.requestWriter)
    }

    // Even though the second write is Deadline work and touches disjoint
    // blocks, the zone write pointer makes the earlier Standard write the
    // only operation the device may see first.
    guard case .ring(.transferred) = publish() else {
      return XCTFail("the first zoned write did not reach the ring")
    }
    XCTAssertEqual(publish(), .idle)
    let firstResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(firstResult?.id, first)
    XCTAssertEqual(firstResult?.status, .ok)

    guard case .ring(.transferred) = publish() else {
      return XCTFail("the second zoned write did not reach the ring")
    }
    let secondResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(secondResult?.id, second)
    XCTAssertEqual(secondResult?.status, .ok)
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 2)

    let onDisk = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes * 2, alignment: 4096)
    defer { onDisk.deallocate() }
    XCTAssertTrue(device.read(0, into: onDisk))
    XCTAssertEqual(Array(onDisk.prefix(HostedBlockDevice.blockBytes)), Array(firstGrant.data))
    XCTAssertEqual(Array(onDisk.suffix(HostedBlockDevice.blockBytes)), Array(secondGrant.data))
  }

  /// Hardware queues have independent ring pairs and workers, but the zone
  /// write pointer is device-wide media state. A later write in the same zone
  /// must not reach its own queue's wire before the earlier one completes,
  /// even when it is more urgent and its queue is otherwise empty.
  func testZonedWritePointerOrdersWritesAcrossHardwareQueues() throws {
    let ringMemory0 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory0.deallocate() }
    let ringMemory1 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory1.deallocate() }
    guard var rings0 = LoopbackRings(memory: ringMemory0),
      var rings1 = LoopbackRings(memory: ringMemory1)
    else { return XCTFail("ring mapping rejected") }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/zoned-mq-order.img", blocks: 8, zoneBlocks: 4)
    let driver0 = HostedBlockDriver(device: device)
    let driver1 = HostedBlockDriver(device: device)
    let service0 = HostedBlockService(driver: driver0)
    let service1 = HostedBlockService(driver: driver1)
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver0, queueCount: 2, pendingLimit: 8, depth: 1,
      slots: slots)!

    func grant(_ seed: UInt8) -> (list: UInt64, data: UnsafeMutableRawBufferPointer) {
      let data = memory.allocate(bytes: HostedBlockDevice.blockBytes)
      data.initializeMemory(as: UInt8.self, repeating: seed)
      let address = UInt64(UInt(bitPattern: data.baseAddress!))
      return (memory.vectorList([(address: address, bytes: UInt32(HostedBlockDevice.blockBytes))]), data)
    }
    let firstGrant = grant(0x41)
    let secondGrant = grant(0x82)
    let first = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    let second = queue.enqueue(
      BlockCommand(op: .write, lba: 1, blocks: 1, qos: .deadline, queue: 1))
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)
    let grants = [first: firstGrant.list, second: secondGrant.list]
    func payload(_ id: UInt64, _: UInt64) -> BlockPayload? {
      grants[id].map { BlockPayload(list: $0, vectors: 1) }
    }

    // Queue 1 is empty and the second write is Deadline work, yet it is not
    // independent: both writes share the zone's one write pointer.
    XCTAssertEqual(
      queue.publish(queue: 1, payload: payload, ring: &rings1.requestWriter), .idle)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: payload, ring: &rings0.requestWriter)
    else { return XCTFail("the first zoned write did not reach queue 0") }
    XCTAssertEqual(
      queue.publish(queue: 1, payload: payload, ring: &rings1.requestWriter), .idle)

    let firstResult = serveOne(
      &queue, service: service0, rings: &rings0, memory: memory, lane: 0)
    XCTAssertEqual(firstResult?.id, first)
    XCTAssertEqual(firstResult?.status, .ok)
    guard case .ring(.transferred) = queue.publish(
      queue: 1, payload: payload, ring: &rings1.requestWriter)
    else { return XCTFail("the second zoned write did not reach queue 1") }
    let secondResult = serveOne(
      &queue, service: service1, rings: &rings1, memory: memory, lane: 1)
    XCTAssertEqual(secondResult?.id, second)
    XCTAssertEqual(secondResult?.status, .ok)
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 2)

    let onDisk = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes * 2, alignment: 4096)
    defer { onDisk.deallocate() }
    XCTAssertTrue(device.read(0, into: onDisk))
    XCTAssertEqual(Array(onDisk.prefix(HostedBlockDevice.blockBytes)), Array(firstGrant.data))
    XCTAssertEqual(Array(onDisk.suffix(HostedBlockDevice.blockBytes)), Array(secondGrant.data))
  }

  /// A completion can be lost after a zoned write and its pointer advance
  /// are already durable. Restart replay is then not a second write: the
  /// byte-exact command and payload come back under a new epoch, the hosted
  /// medium recognizes the same scheduler identity at the end of the pointer,
  /// and the completion is acknowledged without moving the pointer again.
  func testZonedWriteReplayAfterLostCompletionDoesNotAdvancePointerTwice() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/zoned-replay.img", blocks: 8, zoneBlocks: 4)
    let driver = HostedBlockDriver(device: device)
    let service = HostedBlockService(driver: driver)
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver, queueCount: 1, pendingLimit: 8, depth: 4,
      slots: slots)!

    let data = memory.allocate(bytes: HostedBlockDevice.blockBytes)
    for index in data.indices { data[index] = UInt8(truncatingIfNeeded: 19 + index / 97) }
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let list = memory.vectorList([
      (address: dataAddress, bytes: UInt32(HostedBlockDevice.blockBytes))
    ])
    let writeId = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    XCTAssertNotEqual(writeId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: list, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("write publication did not reach the ring") }

    // Serve the original epoch fully, then drop its completion on the floor
    // of the old driver instance. The media write and write-pointer record
    // have happened; the scheduler still owes the client an answer.
    guard case .completed(let lostCompletion, _) = service.pump(
      epoch: 1, queue: 0, requests: &rings.requestReader, replies: &rings.replyWriter,
      map: memory.map)
    else { return XCTFail("the original zoned write was not served") }
    XCTAssertEqual(lostCompletion.id, writeId)
    XCTAssertEqual(lostCompletion.status, .ok)
    var lostRecord = RingRecord()
    guard case .transferred = rings.replyReader.pop(into: &lostRecord) else {
      return XCTFail("the lost completion did not reach the reply ring")
    }
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 1)

    XCTAssertTrue(queue.restart())
    XCTAssertEqual(queue.epoch, 2)
    XCTAssertFalse(queue.finish(queue: 0, record: lostRecord) { _, _ in
      XCTFail("the dying driver's epoch-1 completion reached the client")
    })

    // Replay resolves the payload again under the new epoch. Observe the
    // exact record before handing it back to the same service ring: it is
    // the same scheduler operation and media shape, not a freshly stamped
    // write.
    guard case .ring(.transferred) = queue.publish(
      queue: 0,
      payload: { id, epoch in
        XCTAssertEqual(id, writeId)
        XCTAssertEqual(epoch, 2)
        return BlockPayload(list: list, vectors: 1)
      },
      ring: &rings.requestWriter)
    else { return XCTFail("the zoned write replay did not reach the ring") }
    var replayRecord = RingRecord()
    guard case .transferred = rings.requestReader.pop(into: &replayRecord),
      let replayed = BlockRequest(record: replayRecord, epoch: 2, queue: 0)
    else { return XCTFail("the replayed zoned write did not decode") }
    XCTAssertEqual(replayed.id, writeId)
    XCTAssertEqual(replayed.op, .write)
    XCTAssertEqual(replayed.lba, 0)
    XCTAssertEqual(replayed.blocks, 1)
    XCTAssertEqual(replayed.payload.list, list)
    XCTAssertEqual(replayed.payload.vectors, 1)
    guard case .transferred = rings.requestWriter.push(replayed.record()) else {
      return XCTFail("could not hand the zoned write replay to the service")
    }

    let result = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(result?.id, writeId)
    XCTAssertEqual(result?.status, .ok)
    XCTAssertEqual(device.zoneSnapshot(containing: 0)?.writePointer, 1)
    XCTAssertEqual(queue.count, 0)
    let onDisk = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 4096)
    defer { onDisk.deallocate() }
    XCTAssertTrue(device.read(0, into: onDisk))
    XCTAssertEqual(Array(onDisk), Array(data))
  }

  /// Zone-management actions are scheduler-owned command state. A restart
  /// after the action reached the medium but before its completion arrived
  /// replays the same action byte-exactly; the medium's idempotent state
  /// machine acknowledges that replay rather than inventing a different or
  /// repeated control operation.
  func testZoneActionReplayAfterLostCompletionCarriesTheSameAction() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/zone-action-replay.img", blocks: 8, zoneBlocks: 4)
    let driver = HostedBlockDriver(device: device)
    let service = HostedBlockService(driver: driver)
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver, queueCount: 1, pendingLimit: 8, depth: 4,
      slots: slots)!

    let finishId = queue.enqueue(
      BlockCommand(op: .zone, lba: 0, blocks: 4, qos: .standard, queue: 0, zone: .finish))
    XCTAssertNotEqual(finishId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload() }, ring: &rings.requestWriter)
    else { return XCTFail("finish publication did not reach the ring") }
    guard case .completed(let lostCompletion, _) = service.pump(
      epoch: 1, queue: 0, requests: &rings.requestReader, replies: &rings.replyWriter,
      map: memory.map)
    else { return XCTFail("the original finish was not served") }
    XCTAssertEqual(lostCompletion.id, finishId)
    XCTAssertEqual(lostCompletion.status, .ok)
    var lostRecord = RingRecord()
    guard case .transferred = rings.replyReader.pop(into: &lostRecord) else {
      return XCTFail("the lost finish completion did not reach the reply ring")
    }
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .full, writePointer: 4))

    XCTAssertTrue(queue.restart())
    XCTAssertFalse(queue.finish(queue: 0, record: lostRecord) { _, _ in
      XCTFail("the dying driver's finish completion reached the client")
    })
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, epoch in
        XCTAssertEqual(epoch, 2)
        return BlockPayload()
      }, ring: &rings.requestWriter)
    else { return XCTFail("the finish replay did not reach the ring") }
    var replayRecord = RingRecord()
    guard case .transferred = rings.requestReader.pop(into: &replayRecord),
      let replayed = BlockRequest(record: replayRecord, epoch: 2, queue: 0)
    else { return XCTFail("the replayed zone action did not decode") }
    XCTAssertEqual(replayed.id, finishId)
    XCTAssertEqual(replayed.op, .zone)
    XCTAssertEqual(replayed.payload.zone, .finish)
    XCTAssertEqual(replayed.lba, 0)
    XCTAssertEqual(replayed.blocks, 4)
    guard case .transferred = rings.requestWriter.push(replayed.record()) else {
      return XCTFail("could not hand the finish replay to the service")
    }

    let result = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(result?.id, finishId)
    XCTAssertEqual(result?.status, .ok)
    XCTAssertEqual(
      device.zoneSnapshot(containing: 0),
      HostedZoneState(condition: .full, writePointer: 4))
    XCTAssertEqual(queue.count, 0)
  }
}
