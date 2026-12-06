import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

#if os(macOS)
  import Darwin
#else
  import Glibc
#endif

@testable import TarwinBlockHosted

private func putLE64(_ value: UInt64, at offset: Int, into memory: UnsafeMutableRawBufferPointer) {
  for byte in 0..<8 { memory[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
}

private func putLE32(_ value: UInt32, at offset: Int, into memory: UnsafeMutableRawBufferPointer) {
  for byte in 0..<4 { memory[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
}

private func putVector(
  _ memory: UnsafeMutableRawBufferPointer, index: Int, address: UInt64, bytes: UInt32,
  reserved: UInt32 = 0
) {
  let at = index * 16
  putLE64(address, at: at, into: memory)
  putLE32(bytes, at: at + 8, into: memory)
  putLE32(reserved, at: at + 12, into: memory)
}

final class HostedBlockServiceTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4svc.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  private struct ServiceRingEnds: ~Copyable {
    var requestWriter: RingEndpoint
    var requestReader: RingEndpoint
    var replyWriter: RingEndpoint
    var replyReader: RingEndpoint

    init?(memory: UnsafeMutableRawBufferPointer) {
      guard let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64),
        let requestWriter = mapping.endpoint(completion: false, producer: true),
        let requestReader = mapping.endpoint(completion: false, producer: false),
        let replyWriter = mapping.endpoint(completion: true, producer: true),
        let replyReader = mapping.endpoint(completion: true, producer: false)
      else { return nil }
      self.requestWriter = requestWriter
      self.requestReader = requestReader
      self.replyWriter = replyWriter
      self.replyReader = replyReader
    }
  }

  private func writeRequest(
    id: UInt64, epoch: UInt64, list: UInt64, vectors: UInt32, lba: UInt64, blocks: UInt64
  ) -> BlockRequest {
    BlockRequest(
      id: id, epoch: epoch, lba: lba, blocks: blocks, queue: 0, op: .write,
      qos: .standard, payload: BlockPayload(list: list, vectors: vectors))!
  }

  func testRingPumpServesWriteAndRead() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    defer {
      ringMemory.deallocate()
      data.deallocate()
      list.deallocate()
    }
    guard var ends = ServiceRingEnds(memory: ringMemory)
    else { return XCTFail("ring mapping rejected") }

    let device = try HostedBlockDevice.create(path: dir + "/service.img", blocks: 16)
    let service = HostedBlockService(driver: HostedBlockDriver(device: device))
    for index in 0..<data.count { data[index] = UInt8(truncatingIfNeeded: index / 64 + 3) }
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    putVector(list, index: 0, address: dataAddress, bytes: UInt32(data.count))
    let map: HostedBlockDriver.Map = { address, bytes, _ in
      if address == listAddress && bytes == UInt64(list.count) { return list }
      if address == dataAddress && bytes == UInt64(data.count) { return data }
      return nil
    }

    var emptyReply = RingRecord()
    guard case .wait = ends.replyReader.pop(into: &emptyReply) else {
      return XCTFail("empty completion ring did not arm its consumer")
    }
    let write = writeRequest(
      id: 7, epoch: 3, list: listAddress, vectors: 1, lba: 4, blocks: 2)
    guard case .transferred = ends.requestWriter.push(write.record()) else {
      return XCTFail("write request did not enter the ring")
    }
    guard case .completed(let writeDone, let writeSignals) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("write was not completed") }
    XCTAssertEqual(writeDone.id, 7)
    XCTAssertEqual(writeDone.status, .ok)
    XCTAssertFalse(writeSignals.requestPeer)
    XCTAssertTrue(writeSignals.completionPeer)
    var replyRecord = RingRecord()
    guard case .transferred = ends.replyReader.pop(into: &replyRecord),
      let decodedWrite = BlockCompletion(record: replyRecord)
    else { return XCTFail("write completion did not reach the client ring") }
    XCTAssertEqual(decodedWrite.id, 7)
    XCTAssertEqual(decodedWrite.status, .ok)
    let diskBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    defer { diskBytes.deallocate() }
    XCTAssertTrue(device.read(4, into: diskBytes))
    XCTAssertEqual(Array(diskBytes), Array(data))

    data.initializeMemory(as: UInt8.self, repeating: 0)
    let read = BlockRequest(
      id: 8, epoch: 3, lba: 4, blocks: 2, queue: 0, op: .read,
      qos: .standard, payload: BlockPayload(list: listAddress, vectors: 1))!
    guard case .transferred = ends.requestWriter.push(read.record()) else {
      return XCTFail("read request did not enter the ring")
    }
    guard case .completed(let readDone, _) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("read was not completed") }
    XCTAssertEqual(readDone.id, 8)
    XCTAssertEqual(readDone.status, .ok)
    XCTAssertEqual(Array(data), Array(diskBytes))
  }

  func testRecordVectorReservedWordIsRejectedBeforeMediaAccess() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    defer {
      ringMemory.deallocate()
      data.deallocate()
      list.deallocate()
    }
    guard var ends = ServiceRingEnds(memory: ringMemory)
    else { return XCTFail("ring mapping rejected") }

    let device = try HostedBlockDevice.create(path: dir + "/reserved.img", blocks: 8)
    let service = HostedBlockService(driver: HostedBlockDriver(device: device))
    data.initializeMemory(as: UInt8.self, repeating: 0xa5)
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    putVector(list, index: 0, address: dataAddress, bytes: 4096, reserved: 1)
    let map: HostedBlockDriver.Map = { address, bytes, _ in
      if address == listAddress && bytes == UInt64(list.count) { return list }
      if address == dataAddress && bytes == UInt64(data.count) { return data }
      return nil
    }
    let write = writeRequest(id: 9, epoch: 3, list: listAddress, vectors: 1, lba: 2, blocks: 1)
    guard case .transferred = ends.requestWriter.push(write.record()) else {
      return XCTFail("request did not enter the ring")
    }
    guard case .completed(let done, _) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("reserved vector was not answered") }
    XCTAssertEqual(done.status, .unsupported)
    let diskBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { diskBytes.deallocate() }
    XCTAssertTrue(device.read(2, into: diskBytes))
    XCTAssertTrue(diskBytes.allSatisfy { $0 == 0 }, "media changed before vector validation")
  }

  func testVectorCountOverLimitIsRejectedBeforeListMapping() throws {
    let device = try HostedBlockDevice.create(path: dir + "/limit.img", blocks: 8)
    let driver = HostedBlockDriver(device: device, maxVectors: 1)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 16)
    defer { list.deallocate() }
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    var maps = 0
    let map: HostedBlockDriver.Map = { _, _, _ in
      maps += 1
      return nil
    }
    let write = writeRequest(id: 21, epoch: 3, list: listAddress, vectors: 2, lba: 1, blocks: 1)
    let completion = driver.serveRecord(write.record(), epoch: 3, queue: 0, map: map)
    XCTAssertEqual(completion?.status, .unsupported)
    XCTAssertEqual(maps, 0, "an unregistered vector count allocated or read a list")
  }

  func testFullRequestRingSignalsProducerWake() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    defer {
      ringMemory.deallocate()
      data.deallocate()
      list.deallocate()
    }
    guard var ends = ServiceRingEnds(memory: ringMemory)
    else { return XCTFail("ring mapping rejected") }

    let device = try HostedBlockDevice.create(path: dir + "/wake.img", blocks: 8)
    let service = HostedBlockService(driver: HostedBlockDriver(device: device))
    data.initializeMemory(as: UInt8.self, repeating: 0x31)
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    putVector(list, index: 0, address: dataAddress, bytes: 4096)
    let map: HostedBlockDriver.Map = { address, bytes, _ in
      if address == listAddress && bytes == UInt64(list.count) { return list }
      if address == dataAddress && bytes == UInt64(data.count) { return data }
      return nil
    }

    let write = writeRequest(id: 55, epoch: 3, list: listAddress, vectors: 1, lba: 1, blocks: 1)
    guard case .transferred = ends.requestWriter.push(write.record()) else {
      return XCTFail("first request did not enter the ring")
    }
    for _ in 0..<63 {
      guard case .transferred = ends.requestWriter.push(RingRecord()) else {
        return XCTFail("request ring did not fill")
      }
    }
    guard case .wait = ends.requestWriter.push(RingRecord()) else {
      return XCTFail("full request ring accepted another record")
    }
    guard case .completed(let done, let signals) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("queued write was not completed") }
    XCTAssertEqual(done.id, 55)
    XCTAssertTrue(signals.requestPeer)
    XCTAssertFalse(signals.completionPeer)
  }

  func testMalformedRecordIsAProtocolFaultWithoutCompletion() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard var ends = ServiceRingEnds(memory: ringMemory)
    else { return XCTFail("ring mapping rejected") }
    let device = try HostedBlockDevice.create(path: dir + "/bad.img", blocks: 8)
    let service = HostedBlockService(driver: HostedBlockDriver(device: device))
    let map: HostedBlockDriver.Map = { _, _, _ in nil }
    guard case .transferred = ends.requestWriter.push(RingRecord()) else {
      return XCTFail("malformed request did not enter the ring")
    }
    guard case .malformedRequest(_) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("malformed request was not reported as a protocol fault") }
    var reply = RingRecord()
    guard case .wait = ends.replyReader.pop(into: &reply) else {
      return XCTFail("a malformed request produced a completion")
    }
  }

  func testCompletionBackpressureIsRetainedAndRetriedWithoutReexecution() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    defer {
      ringMemory.deallocate()
      data.deallocate()
      list.deallocate()
    }
    guard var ends = ServiceRingEnds(memory: ringMemory)
    else { return XCTFail("ring mapping rejected") }

    for index in 0..<64 {
      let filler = BlockCompletion(
        id: UInt64(1000 + index), epoch: 3, queue: 0, status: .ok)
      guard case .transferred = ends.replyWriter.push(filler.record()) else {
        return XCTFail("completion ring did not accept filler")
      }
    }

    let device = try HostedBlockDevice.create(path: dir + "/pressure.img", blocks: 8)
    let service = HostedBlockService(driver: HostedBlockDriver(device: device))
    data.initializeMemory(as: UInt8.self, repeating: 0x5c)
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    putVector(list, index: 0, address: dataAddress, bytes: 4096)
    var listMaps = 0
    let map: HostedBlockDriver.Map = { address, bytes, _ in
      if address == listAddress && bytes == UInt64(list.count) {
        listMaps += 1
        return list
      }
      if address == dataAddress && bytes == UInt64(data.count) { return data }
      return nil
    }
    let write = writeRequest(id: 77, epoch: 3, list: listAddress, vectors: 1, lba: 1, blocks: 1)
    guard case .transferred = ends.requestWriter.push(write.record()) else {
      return XCTFail("request did not enter the ring")
    }
    guard case .completionBackpressure(let firstPending, _) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("full completion ring did not backpressure the reply") }
    XCTAssertEqual(firstPending.id, 77)
    let mapsAfterExecution = listMaps
    XCTAssertGreaterThan(mapsAfterExecution, 0)

    guard case .completionBackpressure(let stillPending, _) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("pending completion was not retained") }
    XCTAssertEqual(stillPending.id, 77)
    XCTAssertEqual(listMaps, mapsAfterExecution, "the media operation executed again")

    var drained = RingRecord()
    guard case .transferred = ends.replyReader.pop(into: &drained),
      let firstFiller = BlockCompletion(record: drained), firstFiller.id == 1000
    else { return XCTFail("could not drain a filler completion") }
    guard case .completed(let retried, _) = service.pump(
      epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map)
    else { return XCTFail("retained completion was not retried") }
    XCTAssertEqual(retried.id, 77)
    XCTAssertEqual(listMaps, mapsAfterExecution)

    var realReplies = 0
    for _ in 0..<64 {
      guard case .transferred = ends.replyReader.pop(into: &drained),
        let completion = BlockCompletion(record: drained)
      else { return XCTFail("completion ring ended early") }
      if completion.id == 77 {
        realReplies += 1
        XCTAssertEqual(completion.status, .ok)
      }
    }
    XCTAssertEqual(realReplies, 1)
  }

  func testRingPumpCostDoesNotGrowWithCompletionHistory() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    let list = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    defer {
      ringMemory.deallocate()
      data.deallocate()
      list.deallocate()
    }
    guard var ends = ServiceRingEnds(memory: ringMemory)
    else { return XCTFail("ring mapping rejected") }

    let device = try HostedBlockDevice.create(path: dir + "/scale.img", blocks: 16)
    let service = HostedBlockService(driver: HostedBlockDriver(device: device))
    data.initializeMemory(as: UInt8.self, repeating: 0)
    let dataAddress = UInt64(UInt(bitPattern: data.baseAddress!))
    let listAddress = UInt64(UInt(bitPattern: list.baseAddress!))
    putVector(list, index: 0, address: dataAddress, bytes: 4096)
    let map: HostedBlockDriver.Map = { address, bytes, _ in
      if address == listAddress && bytes == UInt64(list.count) { return list }
      if address == dataAddress && bytes == UInt64(data.count) { return data }
      return nil
    }

    let iterations = 20_000
    let batch = 2_000
    var batchTimes: [UInt64] = []
    var failures = 0
    var reply = RingRecord()
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let id = UInt64(iteration + 1)
      let read = BlockRequest(
        id: id, epoch: 3, lba: UInt64(iteration % 8), blocks: 1, queue: 0, op: .read,
        qos: .standard, payload: BlockPayload(list: listAddress, vectors: 1))!
      guard case .transferred = ends.requestWriter.push(read.record()) else {
        failures += 1
        continue
      }
      guard case .completed(let done, _) = service.pump(
        epoch: 3, queue: 0, requests: &ends.requestReader, replies: &ends.replyWriter, map: map),
        done.id == id, done.status == .ok,
        case .transferred = ends.replyReader.pop(into: &reply)
      else {
        failures += 1
        continue
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    let window = max(1, batchTimes.count / 4)
    guard let first = batchTimes.prefix(window).min(), let last = batchTimes.suffix(window).min(),
      let finalBatch = batchTimes.last
    else { return XCTFail("benchmark produced no batches") }
    let perOperation = Double(finalBatch) / Double(batch)
    print("hosted block ring pump: \(perOperation) ns per operation in the final batch")
    print("hosted block ring pump batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "ring pump cost grew from \(first) to \(last) ns per batch over \(iterations) operations")
    XCTAssertLessThan(perOperation, 200_000, "ring pump is not constant-time bounded work")
  }

  func testOwnedRingServiceUsesCanonicalDriverRingAndPublishesExactCompletion() throws {
    let ringMemory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
    defer { ringMemory.deallocate() }
    guard let mapping = IoRingMapping(initializing: ringMemory, count: 64, stride: 64),
      var kernelRequests = mapping.endpoint(completion: false, producer: true),
      var kernelReplies = mapping.endpoint(completion: true, producer: false)
    else { return XCTFail("ring mapping rejected") }

    let device = try HostedBlockDevice.create(path: dir + "/owned-service.img", blocks: 16)
    let driver = HostedBlockDriver(device: device)
    guard var service = HostedBlockRingService(driver: driver, queue: 2, epoch: 9, mapping: mapping)
    else { return XCTFail("driver ring pair rejected") }

    let request = BlockRequest(
      id: 91, epoch: 9, lba: 0, blocks: 0, queue: 2, op: .flush,
      qos: .standard, payload: BlockPayload())!
    guard case .transferred = kernelRequests.push(request.record())
    else { return XCTFail("request ring rejected the first request") }
    let step = service.pump(map: { _, _, _ in nil })
    guard case .completed(let completion, _) = step else {
      return XCTFail("owned ring service did not complete the flush: \(step)")
    }
    XCTAssertEqual(completion, BlockCompletion(id: 91, epoch: 9, queue: 2, status: .ok))

    var raw = RingRecord()
    guard case .transferred = kernelReplies.pop(into: &raw),
      let wireCompletion = BlockCompletion(record: raw)
    else { return XCTFail("completion missing from the wire ring") }
    XCTAssertEqual(wireCompletion, completion)
    guard case .idle = service.pump(map: { _, _, _ in nil })
    else { return XCTFail("empty owned ring service was not idle") }
  }

}
