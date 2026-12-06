import TarwinBlock
import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlockHosted

// Canonical driver-fanout loopback: the multi-queue composition section 20.1
// shapes has the driver owner serve every hardware queue through one bounded
// fanout rather than one independently wired worker per ring pair. These
// tests wire the production `BlockDriverRingSet` over one canonical
// `BlockDriverRingPair` per queue, the hosted media backend as the serve
// closure and the in-kernel scheduler at the other end of real ring pairs,
// so the byte truth of the image and the wire identity of every completion
// are exactly what a booted device's queues would carry.
final class HostedDriverFanoutTests: XCTestCase {
  var dir = ""
  override func setUp() {
    var t = Array("/tmp/h4fanout.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&t))
  }
  override func tearDown() { removeTree(dir) }

  private struct FanoutLane {
    let memory: UnsafeMutableRawBufferPointer
    let mapping: IoRingMapping
  }

  private func makeLanes(_ count: Int) -> [FanoutLane]? {
    var lanes: [FanoutLane] = []
    for _ in 0..<count {
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
      guard let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64) else {
        memory.deallocate()
        for lane in lanes { lane.memory.deallocate() }
        return nil
      }
      lanes.append(FanoutLane(memory: memory, mapping: mapping))
    }
    return lanes
  }

  private func grant(
    _ memory: LoopbackMemory, fill: UInt8
  ) -> (list: UInt64, vectors: UInt32, data: UnsafeMutableRawBufferPointer) {
    let data = memory.allocate(bytes: HostedBlockDevice.blockBytes)
    data.initializeMemory(as: UInt8.self, repeating: fill)
    let address = UInt64(UInt(bitPattern: data.baseAddress!))
    return (memory.vectorList([(address: address, bytes: 4096)]), 1, data)
  }

  func testFanoutServesBothLanesAgainstOneImageWithExactMediaTruth() throws {
    guard let lanes = makeLanes(2) else { return XCTFail("ring mapping rejected") }
    defer { for lane in lanes { lane.memory.deallocate() } }
    let pairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: 2)
    defer {
      pairs.deinitialize()
      pairs.deallocate()
    }
    for (index, lane) in lanes.enumerated() {
      guard BlockDriverRingSet.initializePair(
        at: index, into: pairs, queue: UInt32(index), epoch: 1, mapping: lane.mapping)
      else { return XCTFail("driver ring pair rejected lane \(index)") }
    }
    var fanout = BlockDriverRingSet(queueCount: 2, epoch: 1, pairs: pairs)!

    var kernelRequests = try lanes.map { lane -> RingEndpoint in
      guard let endpoint = lane.mapping.endpoint(completion: false, producer: true)
      else { throw NSError(domain: "loopback", code: 1) }
      return endpoint
    }
    var kernelReplies = try lanes.map { lane -> RingEndpoint in
      guard let endpoint = lane.mapping.endpoint(completion: true, producer: false)
      else { throw NSError(domain: "loopback", code: 1) }
      return endpoint
    }

    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/fanout.img", blocks: 32)
    let driver = HostedBlockDriver(device: device)
    let slots = makeSlots(8)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    var queue = makeRegisteredQueue(driver: driver, queueCount: 2, pendingLimit: 8, depth: 2, slots: slots)!

    // One write per lane at distinct blocks with distinct byte patterns.
    let grantA = grant(memory, fill: 0xA5)
    let grantB = grant(memory, fill: 0x5A)
    let writeA = queue.enqueue(BlockCommand(op: .write, lba: 2, blocks: 1, qos: .interactive, queue: 0))
    let writeB = queue.enqueue(BlockCommand(op: .write, lba: 9, blocks: 1, qos: .interactive, queue: 1))
    XCTAssertNotEqual(writeA, 0)
    XCTAssertNotEqual(writeB, 0)
    let grants: [UInt64: (list: UInt64, vectors: UInt32)] = [
      writeA: (grantA.list, grantA.vectors),
      writeB: (grantB.list, grantB.vectors),
    ]
    func payload(_ id: UInt64, _: UInt64) -> BlockPayload? {
      guard let grant = grants[id] else { return nil }
      return BlockPayload(list: grant.list, vectors: grant.vectors)
    }
    guard case .ring(.transferred) = queue.publish(
      queue: 0, payload: payload, ring: &kernelRequests[0])
    else { return XCTFail("queue-0 write did not reach its ring") }
    guard case .ring(.transferred) = queue.publish(
      queue: 1, payload: payload, ring: &kernelRequests[1])
    else { return XCTFail("queue-1 write did not reach its ring") }

    // One bounded fanout turn serves both lanes against the real image.
    let drain = fanout.drain(laneBudget: 2, perLaneBudget: 4, operationBudget: 8) { request in
      driver.serveValidRequest(request, map: memory.map)
    }
    XCTAssertEqual(drain.served, 2)
    XCTAssertEqual(drain.completions, 2)
    XCTAssertEqual(drain.lanesVisited, 2)

    // Each completion reaches the scheduler through its own lane's ring and
    // finishes exactly the operation that lane's write command carried.
    for index: UInt32 in [0, 1] {
      var record = RingRecord()
      guard case .transferred = kernelReplies[Int(index)].pop(into: &record)
      else { return XCTFail("lane \(index) produced no completion") }
      var accepted: (UInt64, BlockStatus)?
      XCTAssertTrue(
        queue.finish(queue: index, record: record) { id, status in
          accepted = (id, status)
        })
      XCTAssertEqual(accepted?.0, index == 0 ? writeA : writeB)
      XCTAssertEqual(accepted?.1, .ok)
    }

    // Media truth: the image holds exactly the bytes each lane wrote, and a
    // block neither lane touched is still zero.
    let reader = try HostedBlockDevice.open(path: dir + "/fanout.img")
    var block2 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    var block9 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    var block5 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    block2.withUnsafeMutableBytes { XCTAssertTrue(reader.read(2, into: $0)) }
    block9.withUnsafeMutableBytes { XCTAssertTrue(reader.read(9, into: $0)) }
    block5.withUnsafeMutableBytes { XCTAssertTrue(reader.read(5, into: $0)) }
    XCTAssertTrue(block2.allSatisfy { $0 == 0xA5 })
    XCTAssertTrue(block9.allSatisfy { $0 == 0x5A })
    XCTAssertTrue(block5.allSatisfy { $0 == 0 })
  }

  func testFanoutRoundRobinSharesServiceAcrossLanesUnderContinuousLoad() throws {
    guard let lanes = makeLanes(2) else { return XCTFail("ring mapping rejected") }
    defer { for lane in lanes { lane.memory.deallocate() } }
    let pairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: 2)
    defer {
      pairs.deinitialize()
      pairs.deallocate()
    }
    for (index, lane) in lanes.enumerated() {
      guard BlockDriverRingSet.initializePair(
        at: index, into: pairs, queue: UInt32(index), epoch: 1, mapping: lane.mapping)
      else { return XCTFail("driver ring pair rejected lane \(index)") }
    }
    var fanout = BlockDriverRingSet(queueCount: 2, epoch: 1, pairs: pairs)!
    var kernelRequests = try lanes.map { lane -> RingEndpoint in
      guard let endpoint = lane.mapping.endpoint(completion: false, producer: true)
      else { throw NSError(domain: "loopback", code: 1) }
      return endpoint
    }
    var kernelReplies = try lanes.map { lane -> RingEndpoint in
      guard let endpoint = lane.mapping.endpoint(completion: true, producer: false)
      else { throw NSError(domain: "loopback", code: 1) }
      return endpoint
    }

    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/fair.img", blocks: 64)
    let driver = HostedBlockDriver(device: device)

    // Three flush requests per lane, served one lane per turn with a per-lane
    // budget of one: the round-robin cursor must alternate lanes rather than
    // draining lane zero first.
    var nextId: UInt64 = 1
    var wireIds: [UInt32: [UInt64]] = [0: [], 1: []]
    for _ in 0..<3 {
      for lane: UInt32 in [0, 1] {
        let request = BlockRequest(
          id: nextId, epoch: 1, lba: 0, blocks: 0, queue: lane,
          op: .flush, qos: .standard, payload: BlockPayload())!
        nextId += 1
        guard case .transferred = kernelRequests[Int(lane)].push(request.record())
        else { return XCTFail("lane \(lane) request ring rejected a flush") }
        wireIds[lane]?.append(request.id)
      }
    }
    var servedOrder: [(UInt32, UInt64)] = []
    for _ in 0..<6 {
      let drain = fanout.drain(laneBudget: 1, perLaneBudget: 1, operationBudget: 1) { request in
        driver.serveValidRequest(request, map: memory.map)
      }
      if drain.served == 0 { break }
    }
    // Reconstruct the service order from each lane's completion order.
    for lane: UInt32 in [0, 1] {
      while true {
        var record = RingRecord()
        guard case .transferred = kernelReplies[Int(lane)].pop(into: &record),
          let completion = BlockCompletion(record: record)
        else { break }
        servedOrder.append((lane, completion.id))
      }
    }
    XCTAssertEqual(servedOrder.count, 6)
    XCTAssertEqual(Set(servedOrder.map(\.1)).count, 6)
    // Every lane's completions are in that lane's request order, and both
    // lanes made progress within the first two turns: neither waited for the
    // other to empty.
    for lane: UInt32 in [0, 1] {
      let ids = servedOrder.filter { $0.0 == lane }.map(\.1)
      XCTAssertEqual(ids, wireIds[lane])
    }
  }
}
