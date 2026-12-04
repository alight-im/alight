import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlockHosted

// Multi-queue end-to-end loopback: section 20.1 gives a block device one
// ring pair per hardware queue, so the composition wires the in-kernel
// scheduler's per-queue publications into one ring pair each, with one
// hosted worker serving every queue over the same image. Neither side is
// stubbed: the records these tests read are the bytes a booted device's
// queues would carry, and the independence they prove is the independence
// the composition relies on — one saturated hardware queue must never hold
// back another queue's work.
final class HostedMultiQueueLoopbackTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4mqloop.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  /// Pump one queue's worker until one completion reaches the scheduler's
  /// reply ring and hand it to `finish` for exactly that queue.
  private func serveOne(
    _ queue: inout BlockQueue, service: HostedBlockService, rings: inout LoopbackRings,
    index: UInt32, memory: LoopbackMemory
  ) -> (id: UInt64, status: BlockStatus)? {
    for _ in 0..<64 {
      _ = service.pump(
        epoch: queue.epoch, queue: index, requests: &rings.requestReader,
        replies: &rings.replyWriter, map: memory.map)
      var record = RingRecord()
      guard case .transferred = rings.replyReader.pop(into: &record) else { continue }
      var accepted: (UInt64, BlockStatus)?
      let finished = queue.finish(queue: index, record: record) { id, status in
        accepted = (id, status)
      }
      return finished ? accepted : (0, .media)
    }
    return nil
  }

  private func grant(
    _ memory: LoopbackMemory, blocks: UInt64, fill: UInt8 = 0
  ) -> (list: UInt64, vectors: UInt32, data: UnsafeMutableRawBufferPointer) {
    let bytes = Int(blocks) * HostedBlockDevice.blockBytes
    let data = memory.allocate(bytes: bytes)
    if fill != 0 { data.initializeMemory(as: UInt8.self, repeating: fill) }
    let address = UInt64(UInt(bitPattern: data.baseAddress!))
    return (memory.vectorList([(address: address, bytes: UInt32(bytes))]), 1, data)
  }

  func testOneSaturatedQueueNeverHoldsBackAnotherQueue() throws {
    let ringMemory0 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory0.deallocate() }
    let ringMemory1 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory1.deallocate() }
    guard var rings0 = LoopbackRings(memory: ringMemory0),
      var rings1 = LoopbackRings(memory: ringMemory1)
    else { return XCTFail("ring mapping rejected") }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/mq.img", blocks: 32)
    // One worker per hardware queue, both serving the same image the way
    // independent hardware queues of one device would.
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

    // Depth one on both queues: the first write of queue 0 fills it, so the
    // second write of queue 0 has to wait. The write of queue 1 must not.
    let grantA = grant(memory, blocks: 1, fill: 0xA0)
    let grantB = grant(memory, blocks: 1, fill: 0xB0)
    let grantC = memory.allocate(bytes: HostedBlockDevice.blockBytes)
    grantC.initializeMemory(as: UInt8.self, repeating: 0xC0)
    let grantCAddress = UInt64(UInt(bitPattern: grantC.baseAddress!))
    let grantCList = memory.vectorList([(address: grantCAddress, bytes: 4096)])
    let writeA = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .interactive, queue: 0))
    let writeB = queue.enqueue(
      BlockCommand(op: .write, lba: 4, blocks: 1, qos: .interactive, queue: 0))
    let writeC = queue.enqueue(
      BlockCommand(op: .write, lba: 8, blocks: 1, qos: .interactive, queue: 1))
    XCTAssertNotEqual(writeA, 0)
    XCTAssertNotEqual(writeB, 0)
    XCTAssertNotEqual(writeC, 0)
    let grants: [UInt64: (list: UInt64, vectors: UInt32)] = [
      writeA: (grantA.list, grantA.vectors),
      writeB: (grantB.list, grantB.vectors),
      writeC: (grantCList, 1),
    ]
    func payload(_ id: UInt64, _: UInt64) -> BlockPayload? {
      guard let grant = grants[id] else { return nil }
      return BlockPayload(list: grant.list, vectors: grant.vectors)
    }

    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: payload, ring: &rings0.requestWriter)
    else { return XCTFail("the first queue-0 write did not reach its ring") }
    // Queue 0 is at depth: nothing more may be issued to it, and the ring
    // must not carry a second record.
    XCTAssertEqual(
      queue.publish(queue: 0, payload: payload, ring: &rings0.requestWriter), .idle)
    // Queue 1's independent work is issued on its own ring pair regardless.
    guard case .ring(.transferred) = queue.publish(
      queue: 1, payload: payload, ring: &rings1.requestWriter)
    else { return XCTFail("the queue-1 write was held back by queue 0's depth") }

    // The wire records of each ring name their own queue in the wire field
    // (u32 word 13 of the A.4 request layout), never another queue's.
    var record0 = RingRecord()
    guard case .transferred = rings0.requestReader.pop(into: &record0),
      let decoded0 = BlockRequest(record: record0, epoch: queue.epoch, queue: 0)
    else { return XCTFail("the queue-0 record did not cross its ring intact") }
    XCTAssertEqual(decoded0.id, writeA)
    XCTAssertEqual(record0.words[13], 0)
    guard case .transferred = rings0.requestWriter.push(decoded0.record()) else {
      return XCTFail("could not hand the queue-0 record back")
    }
    var record1 = RingRecord()
    guard case .transferred = rings1.requestReader.pop(into: &record1),
      let decoded1 = BlockRequest(record: record1, epoch: queue.epoch, queue: 1)
    else { return XCTFail("the queue-1 record did not cross its ring intact") }
    XCTAssertEqual(decoded1.id, writeC)
    XCTAssertEqual(record1.words[13], 1)
    guard case .transferred = rings1.requestWriter.push(decoded1.record()) else {
      return XCTFail("could not hand the queue-1 record back")
    }

    let resultC = serveOne(&queue, service: service1, rings: &rings1, index: 1, memory: memory)
    XCTAssertEqual(resultC?.id, writeC)
    XCTAssertEqual(resultC?.status, .ok)
    let resultA = serveOne(&queue, service: service0, rings: &rings0, index: 0, memory: memory)
    XCTAssertEqual(resultA?.id, writeA)
    XCTAssertEqual(resultA?.status, .ok)

    // With queue 0 below depth again the waiting write is issued and served,
    // and every byte landed in the image through its own queue's path.
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: payload, ring: &rings0.requestWriter)
    else { return XCTFail("the waiting queue-0 write was not issued after depth freed") }
    let resultB = serveOne(&queue, service: service0, rings: &rings0, index: 0, memory: memory)
    XCTAssertEqual(resultB?.id, writeB)
    XCTAssertEqual(resultB?.status, .ok)
    for (lba, expected) in [(UInt64(0), UInt8(0xA0)), (UInt64(4), UInt8(0xB0)), (UInt64(8), UInt8(0xC0))] {
      let block = UnsafeMutableRawBufferPointer.allocate(
        byteCount: HostedBlockDevice.blockBytes, alignment: 4096)
      defer { block.deallocate() }
      XCTAssertTrue(device.read(lba, into: block))
      XCTAssertTrue(
        block.allSatisfy { $0 == expected }, "lba \(lba) is not the byte its queue wrote")
    }
    XCTAssertEqual(queue.count, 0)
  }

  func testCompletionOfferedToTheWrongQueueIsRefused() throws {
    let ringMemory0 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory0.deallocate() }
    guard var rings0 = LoopbackRings(memory: ringMemory0) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/xq.img", blocks: 16)
    let driver0 = HostedBlockDriver(device: device)
    let service0 = HostedBlockService(driver: driver0)
    let slots = makeSlots(4)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver0, queueCount: 2, pendingLimit: 4, depth: 2,
      slots: slots)!

    let writeGrant = grant(memory, blocks: 1, fill: 0x5A)
    let write = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .interactive, queue: 0))
    XCTAssertNotEqual(write, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: writeGrant.list, vectors: 1) },
      ring: &rings0.requestWriter)
    else { return XCTFail("the write did not reach the ring") }
    _ = service0.pump(
      epoch: queue.epoch, queue: 0, requests: &rings0.requestReader,
      replies: &rings0.replyWriter, map: memory.map)
    var completion = RingRecord()
    guard case .transferred = rings0.replyReader.pop(into: &completion) else {
      return XCTFail("the service produced no completion")
    }
    // Queue 1 finishing a queue-0 completion would be cross-queue evidence
    // corruption: the record names the queue it belongs to and only that
    // queue may retire it. The operation stays in flight either way.
    XCTAssertFalse(queue.finish(queue: 1, record: completion) { _, _ in
      XCTFail("a completion crossed queues")
    })
    XCTAssertTrue(queue.finish(queue: 0, record: completion) { id, status in
      XCTAssertEqual(id, write)
      XCTAssertEqual(status, .ok)
    })
    XCTAssertEqual(queue.count, 0)
  }

  func testRestartReplaysEachOperationOnItsOwnQueue() throws {
    let ringMemory0 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory0.deallocate() }
    let ringMemory1 = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory1.deallocate() }
    guard var rings0 = LoopbackRings(memory: ringMemory0),
      var rings1 = LoopbackRings(memory: ringMemory1)
    else { return XCTFail("ring mapping rejected") }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/mr.img", blocks: 32)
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
      driver: driver0, queueCount: 2, pendingLimit: 8, depth: 2,
      slots: slots)!

    // One write in flight on each queue, then the driver restarts. Replays
    // must republish each operation on the queue its command names, under
    // the new epoch, never migrated across ring pairs.
    let grant0 = grant(memory, blocks: 1, fill: 0x11)
    let grant1 = grant(memory, blocks: 1, fill: 0x22)
    let write0 = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .initiated, queue: 0))
    let write1 = queue.enqueue(
      BlockCommand(op: .write, lba: 8, blocks: 1, qos: .initiated, queue: 1))
    XCTAssertNotEqual(write0, 0)
    XCTAssertNotEqual(write1, 0)
    let grants: [UInt64: (list: UInt64, vectors: UInt32)] = [
      write0: (grant0.list, grant0.vectors),
      write1: (grant1.list, grant1.vectors),
    ]
    func payload(_ id: UInt64, _: UInt64) -> BlockPayload? {
      guard let grant = grants[id] else { return nil }
      return BlockPayload(list: grant.list, vectors: grant.vectors)
    }
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: payload, ring: &rings0.requestWriter)
    else { return XCTFail("queue-0 write did not publish") }
    guard case .ring(.transferred) = queue.publish(
      queue: 1, payload: payload, ring: &rings1.requestWriter)
    else { return XCTFail("queue-1 write did not publish") }

    // The old driver answers the queue-1 write at epoch 1; the stale
    // completion must be refused even on its own queue after the restart.
    _ = service1.pump(
      epoch: 1, queue: 1, requests: &rings1.requestReader,
      replies: &rings1.replyWriter, map: memory.map)
    var stale = RingRecord()
    guard case .transferred = rings1.replyReader.pop(into: &stale) else {
      return XCTFail("the old-epoch service produced no completion")
    }
    XCTAssertTrue(queue.restart())
    XCTAssertEqual(queue.epoch, 2)
    XCTAssertFalse(queue.finish(queue: 1, record: stale) { _, _ in
      XCTFail("a stale-epoch completion reached the client")
    })

    // Consume the original queue-0 request as the dead driver's leftover so
    // the only records left are the replays.
    var leftover = RingRecord()
    guard case .transferred = rings0.requestReader.pop(into: &leftover) else {
      return XCTFail("the original queue-0 record vanished")
    }

    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: payload, ring: &rings0.requestWriter)
    else { return XCTFail("queue-0 replay did not publish") }
    guard case .ring(.transferred) = queue.publish(
      queue: 1, payload: payload, ring: &rings1.requestWriter)
    else { return XCTFail("queue-1 replay did not publish") }

    var replay0 = RingRecord()
    guard case .transferred = rings0.requestReader.pop(into: &replay0),
      let decoded0 = BlockRequest(record: replay0, epoch: 2, queue: 0)
    else { return XCTFail("queue-0 replay is not a current-epoch request") }
    XCTAssertEqual(decoded0.id, write0)
    XCTAssertEqual(replay0.words[13], 0)
    var replay1 = RingRecord()
    guard case .transferred = rings1.requestReader.pop(into: &replay1),
      let decoded1 = BlockRequest(record: replay1, epoch: 2, queue: 1)
    else { return XCTFail("queue-1 replay is not a current-epoch request") }
    XCTAssertEqual(decoded1.id, write1)
    XCTAssertEqual(replay1.words[13], 1)
    // Nothing migrated: neither ring carries work beyond its own replay.
    var extra = RingRecord()
    if case .transferred = rings0.requestReader.pop(into: &extra) {
      XCTFail("queue 0's ring carries work beyond its own replay")
    }
    if case .transferred = rings1.requestReader.pop(into: &extra) {
      XCTFail("queue 1's ring carries work beyond its own replay")
    }
    guard case .transferred = rings0.requestWriter.push(decoded0.record()) else {
      return XCTFail("could not hand the queue-0 replay to the service")
    }
    guard case .transferred = rings1.requestWriter.push(decoded1.record()) else {
      return XCTFail("could not hand the queue-1 replay to the service")
    }

    let result0 = serveOne(&queue, service: service0, rings: &rings0, index: 0, memory: memory)
    XCTAssertEqual(result0?.id, write0)
    XCTAssertEqual(result0?.status, .ok)
    let result1 = serveOne(&queue, service: service1, rings: &rings1, index: 1, memory: memory)
    XCTAssertEqual(result1?.id, write1)
    XCTAssertEqual(result1?.status, .ok)
    XCTAssertEqual(queue.count, 0)

    // Both writes landed in the one image their two queues share.
    let block = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedBlockDevice.blockBytes, alignment: 4096)
    defer { block.deallocate() }
    XCTAssertTrue(device.read(0, into: block))
    XCTAssertTrue(block.allSatisfy { $0 == 0x11 })
    XCTAssertTrue(device.read(8, into: block))
    XCTAssertTrue(block.allSatisfy { $0 == 0x22 })
  }
}
