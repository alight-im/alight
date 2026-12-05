import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlockHosted

// End-to-end loopback: the in-kernel scheduler (`BlockQueue`) publishes wire
// records into one side of a real ring pair, the hosted service consumes the
// other side against a real sparse image, and the completions it publishes
// come back to the scheduler through `finish`. Neither side is stubbed: what
// the tests check is what a booted composition wires together.
final class HostedLoopbackTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4loop.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  // The ring, pinned-memory and slot fixtures live in LoopbackSupport.swift
  // so the QoS enforcement loopback composes exactly the same machinery.

  /// Pump until one completion record reaches the scheduler's reply ring and
  /// hand it to `finish`, returning the terminal status the scheduler
  /// accepted. Fails the test if the service never answers.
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

  /// The registration is not merely a description beside the driver: building
  /// the scheduler through it carries the served medium's feature truth into
  /// admission. A read-only image therefore refuses write-shaped work before a
  /// request can occupy the wire, while reads of the same shape remain valid.
  func testRegisteredShapeCarriesReadOnlyRefusalIntoSchedulerAdmission() throws {
    let path = dir + "/registered-read-only.img"
    do {
      _ = try HostedBlockDevice.create(path: path, blocks: 16)
    }
    let device = try HostedBlockDevice.open(path: path, readOnly: true)
    let driver = HostedBlockDriver(device: device)
    let slots = makeSlots(4)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(
      driver: driver, queueCount: 1, pendingLimit: 4, depth: 2,
      slots: slots)!

    let write = queue.enqueue(BlockCommand(op: .write, lba: 0, blocks: 1, qos: .standard, queue: 0))
    let read = queue.enqueue(BlockCommand(op: .read, lba: 0, blocks: 1, qos: .standard, queue: 0))
    XCTAssertEqual(write, 0)
    XCTAssertNotEqual(read, 0)
  }

  func testSchedulerToHostedServiceWriteReadFlushRoundTrip() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/loop.img", blocks: 16)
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

    // One two-block write whose payload resolution and DMA pinning are the
    // real loopback memory, not a fake driver.
    let written = memory.allocate(bytes: 8192)
    for index in 0..<written.count { written[index] = UInt8(truncatingIfNeeded: index / 128 + 5) }
    let writtenAddress = UInt64(UInt(bitPattern: written.baseAddress!))
    let writeList = memory.vectorList([(address: writtenAddress, bytes: 8192)])
    let writeId = queue.enqueue(
      BlockCommand(op: .write, lba: 2, blocks: 2, qos: .standard, queue: 0))
    XCTAssertNotEqual(writeId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: writeList, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("write publication did not reach the ring") }
    let writeResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(writeResult?.id, writeId)
    XCTAssertEqual(writeResult?.status, .ok)
    let onDisk = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    defer { onDisk.deallocate() }
    XCTAssertTrue(device.read(2, into: onDisk))
    XCTAssertEqual(Array(onDisk), Array(written))

    // A flush is media truth through the same path, not a scheduler fiction.
    let flushId = queue.enqueue(
      BlockCommand(op: .flush, lba: 0, blocks: 0, qos: .standard, queue: 0))
    XCTAssertNotEqual(flushId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload() }, ring: &rings.requestWriter)
    else { return XCTFail("flush publication did not reach the ring") }
    let flushResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(flushResult?.id, flushId)
    XCTAssertEqual(flushResult?.status, .ok)

    // The read comes back through the same rings and lands in client memory
    // byte-identical to what the write put there.
    written.initializeMemory(as: UInt8.self, repeating: 0)
    let readId = queue.enqueue(
      BlockCommand(op: .read, lba: 2, blocks: 2, qos: .standard, queue: 0))
    XCTAssertNotEqual(readId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: writeList, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("read publication did not reach the ring") }
    let readResult = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(readResult?.id, readId)
    XCTAssertEqual(readResult?.status, .ok)
    XCTAssertEqual(Array(written), Array(onDisk))
  }

  func testQosBypassIsVisibleInWireOrder() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/order.img", blocks: 16)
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

    func grant(blocks: UInt64) -> (list: UInt64, vectors: UInt32) {
      let bytes = Int(blocks) * HostedBlockDevice.blockBytes
      let data = memory.allocate(bytes: bytes)
      let address = UInt64(UInt(bitPattern: data.baseAddress!))
      return (memory.vectorList([(address: address, bytes: UInt32(bytes))]), 1)
    }
    // Background first, interactive second, disjoint ranges: acceptance order
    // would send the background write first, the class rule must not.
    let backgroundGrant = grant(blocks: 1)
    let background = queue.enqueue(
      BlockCommand(op: .write, lba: 0, blocks: 1, qos: .background, queue: 0))
    let interactiveGrant = grant(blocks: 1)
    let interactive = queue.enqueue(
      BlockCommand(op: .write, lba: 4, blocks: 1, qos: .interactive, queue: 0))
    XCTAssertNotEqual(background, 0)
    XCTAssertNotEqual(interactive, 0)
    // Payload resolution keys on the request id the scheduler is issuing,
    // exactly as the composition's pinning layer would.
    let grants: [UInt64: (list: UInt64, vectors: UInt32)] = [
      background: backgroundGrant, interactive: interactiveGrant,
    ]
    for _ in 0..<2 {
      guard case .ring(.transferred) = queue.publish(
        queue: 0,
        payload: { id, _ in
          guard let grant = grants[id] else { return nil }
          return BlockPayload(list: grant.list, vectors: grant.vectors)
        },
        ring: &rings.requestWriter)
      else { return XCTFail("a published request did not reach the ring") }
    }
    // Read the wire in FIFO order, then hand both records back in that same
    // order so the service can serve them: the loopback observes the ring,
    // it does not consume it.
    var orderOnTheWire: [UInt64] = []
    var observed: [RingRecord] = []
    for _ in 0..<2 {
      var record = RingRecord()
      guard case .transferred = rings.requestReader.pop(into: &record),
        let decoded = BlockRequest(record: record, epoch: queue.epoch, queue: 0)
      else { return XCTFail("a published request did not cross the ring intact") }
      orderOnTheWire.append(decoded.id)
      observed.append(decoded.record())
    }
    XCTAssertEqual(orderOnTheWire, [interactive, background])
    for record in observed {
      guard case .transferred = rings.requestWriter.push(record) else {
        return XCTFail("could not hand the observed requests to the service")
      }
    }
    var served: [UInt64: BlockStatus] = [:]
    for _ in 0..<2 {
      guard let result = serveOne(&queue, service: service, rings: &rings, memory: memory),
        result.id != 0
      else { return XCTFail("the service did not complete both requests") }
      served[result.id] = result.status
    }
    XCTAssertEqual(served[interactive], .ok)
    XCTAssertEqual(served[background], .ok)
  }

  func testRestartReplaysAcrossTheWireAndStaleEpochCompletionIsRefused() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var rings = LoopbackRings(memory: ringMemory) else {
      return XCTFail("ring mapping rejected")
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/epoch.img", blocks: 16)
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

    let data = memory.allocate(bytes: 4096)
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let list = memory.vectorList([(address: dataAddress, bytes: 4096)])
    let writeId = queue.enqueue(
      BlockCommand(op: .write, lba: 6, blocks: 1, qos: .initiated, queue: 0))
    XCTAssertNotEqual(writeId, 0)
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: list, vectors: 1) },
      ring: &rings.requestWriter)
    else { return XCTFail("write publication did not reach the ring") }

    // The driver restart happens with the write in flight. The old driver's
    // late completion — for the epoch it was issued in — must not complete
    // the replayed operation.
    XCTAssertTrue(queue.restart())
    XCTAssertEqual(queue.epoch, 2)
    _ = service.pump(
      epoch: 1, queue: 0, requests: &rings.requestReader, replies: &rings.replyWriter,
      map: memory.map)
    var staleRecord = RingRecord()
    guard case .transferred = rings.replyReader.pop(into: &staleRecord) else {
      return XCTFail("the old-epoch service produced no completion")
    }
    XCTAssertFalse(queue.finish(queue: 0, record: staleRecord) { _, _ in
      XCTFail("a stale-epoch completion reached the client")
    })

    // The replay publishes again under the new epoch, the restarted driver
    // serves it and the scheduler accepts exactly that completion.
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: { _, epoch in
        XCTAssertEqual(epoch, 2)
        return BlockPayload(list: list, vectors: 1)
      }, ring: &rings.requestWriter)
    else { return XCTFail("the replay did not reach the ring") }
    var replayRecord = RingRecord()
    guard case .transferred = rings.requestReader.pop(into: &replayRecord),
      let replayed = BlockRequest(record: replayRecord, epoch: 2, queue: 0)
    else { return XCTFail("the replayed record is not a current-epoch request") }
    XCTAssertEqual(replayed.id, writeId)
    guard case .transferred = rings.requestWriter.push(replayed.record()) else {
      return XCTFail("could not hand the replay to the service")
    }
    let result = serveOne(&queue, service: service, rings: &rings, memory: memory)
    XCTAssertEqual(result?.id, writeId)
    XCTAssertEqual(result?.status, .ok)
    XCTAssertEqual(queue.count, 0)
  }
}
