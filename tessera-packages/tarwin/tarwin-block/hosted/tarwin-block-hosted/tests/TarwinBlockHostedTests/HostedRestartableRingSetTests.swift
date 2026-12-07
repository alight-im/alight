import TarwinBlock
import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import XCTest

@testable import TarwinBlockHosted

// Restart composition evidence for the hosted multi-queue driver. The generic
// synchronous restart owner is already tested in isolation; these tests wire
// the production hosted media backend and the real scheduler/ring exchange to
// it, so admission stop, drain, epoch exchange and byte truth are evidence of
// the composition a hosted storage worker actually uses.
final class HostedRestartableRingSetTests: XCTestCase {
  var dir = ""

  override func setUp() {
    var template = Array("/tmp/h4restart.XXXXXX".utf8CString)
    dir = String(cString: mkdtemp(&template))
  }

  override func tearDown() { removeTree(dir) }

  private struct LaneRig {
    let memories: [UnsafeMutableRawBufferPointer]
    let mappings: [IoRingMapping]
    let pairs: UnsafeMutableBufferPointer<BlockDriverRingPair>
    let kernelRequests: UnsafeMutableBufferPointer<RingEndpoint>
    let kernelCompletions: UnsafeMutableBufferPointer<RingEndpoint>

    init(lanes: Int, epoch: UInt64) {
      var memories: [UnsafeMutableRawBufferPointer] = []
      var mappings: [IoRingMapping] = []
      let pairs = UnsafeMutableBufferPointer<BlockDriverRingPair>.allocate(capacity: lanes)
      for index in 0..<lanes {
        let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 12_288, alignment: 4096)
        memories.append(memory)
        let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
        mappings.append(mapping)
        precondition(
          BlockDriverRingSet.initializePair(
            at: index, into: pairs, queue: UInt32(index), epoch: epoch,
            mapping: mapping))
      }
      let kernelRequests = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: lanes)
      let kernelCompletions = UnsafeMutableBufferPointer<RingEndpoint>.allocate(capacity: lanes)
      for index in 0..<lanes {
        kernelRequests.initializeElement(
          at: index, to: mappings[index].endpoint(completion: false, producer: true)!)
        kernelCompletions.initializeElement(
          at: index, to: mappings[index].endpoint(completion: true, producer: false)!)
      }
      self.memories = memories
      self.mappings = mappings
      self.pairs = pairs
      self.kernelRequests = kernelRequests
      self.kernelCompletions = kernelCompletions
    }

    func teardown() {
      kernelCompletions.deinitialize()
      kernelCompletions.deallocate()
      kernelRequests.deinitialize()
      kernelRequests.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
      for memory in memories { memory.deallocate() }
    }
  }

  private func flush(_ id: UInt64, queue: UInt32, epoch: UInt64) -> BlockRequest {
    BlockRequest(
      id: id, epoch: epoch, lba: 0, blocks: 0, queue: queue,
      op: .flush, qos: .standard, payload: BlockPayload())!
  }

  private func writeRequest(
    _ id: UInt64, epoch: UInt64, queue: UInt32, lba: UInt64, list: UInt64
  ) -> BlockRequest {
    BlockRequest(
      id: id, epoch: epoch, lba: lba, blocks: 1, queue: queue,
      op: .write, qos: .interactive, payload: BlockPayload(list: list, vectors: 1))!
  }

  private func grant(
    _ memory: LoopbackMemory, fill: UInt8
  ) -> (list: UInt64, data: UnsafeMutableRawBufferPointer) {
    let data = memory.allocate(bytes: HostedBlockDevice.blockBytes)
    data.initializeMemory(as: UInt8.self, repeating: fill)
    let address = UInt64(UInt(bitPattern: data.baseAddress!))
    return (memory.vectorList([(address: address, bytes: UInt32(HostedBlockDevice.blockBytes))]), data)
  }

  private func popCompletion(_ endpoint: inout RingEndpoint) -> BlockCompletion? {
    var raw = RingRecord()
    guard case .transferred = endpoint.pop(into: &raw) else { return nil }
    return BlockCompletion(record: raw)
  }

  func testReplacementRequiresDrainAndServesTheSameImageAtTheNextEpoch() throws {
    let oldRig = LaneRig(lanes: 2, epoch: 1)
    let wrongEpochRig = LaneRig(lanes: 2, epoch: 1)
    let wrongCountRig = LaneRig(lanes: 1, epoch: 2)
    let replacementRig = LaneRig(lanes: 2, epoch: 2)
    let secondReplacementRig = LaneRig(lanes: 2, epoch: 3)
    defer {
      oldRig.teardown()
      wrongEpochRig.teardown()
      wrongCountRig.teardown()
      replacementRig.teardown()
      secondReplacementRig.teardown()
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/restart.img", blocks: 24)
    let driver = HostedBlockDriver(device: device)
    if case .some = HostedBlockRestartableRingSetService(
      driver: driver, queueCount: 2, queueDepth: 2, epoch: 2, pairs: oldRig.pairs)
    { return XCTFail("the initial service accepted pairs from the wrong epoch") }
    if case .some = HostedBlockRestartableRingSetService(
      driver: driver, queueCount: 1, queueDepth: 2, epoch: 1, pairs: oldRig.pairs)
    { return XCTFail("the initial service accepted a fanout narrower than its pairs") }
    if case .some = HostedBlockRestartableRingSetService(
      driver: driver, queueCount: 2, queueDepth: 0, epoch: 1, pairs: oldRig.pairs)
    { return XCTFail("the initial service accepted zero registered queue depth") }
    guard var service = HostedBlockRestartableRingSetService(
      driver: driver, queueCount: 2, queueDepth: 2, epoch: 1, pairs: oldRig.pairs)
    else { return XCTFail("restartable hosted service rejected its registered shape") }

    XCTAssertEqual(
      service.installReplacement(pairs: replacementRig.pairs),
      .driverService(.notDrained))

    // Media work before the drain boundary is real hosted media work, not a
    // scripted answer: write one block and receive exactly its completion.
    let firstGrant = grant(memory, fill: 0xC3)
    XCTAssertEqual(
      oldRig.kernelRequests[0].push(writeRequest(7, epoch: 1, queue: 0, lba: 3, list: firstGrant.list).record()),
      .transferred(notifyPeer: false))
    let initial = service.drain(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1, map: memory.map)
    XCTAssertEqual(initial.served, 1)
    XCTAssertEqual(initial.completions, 1)
    XCTAssertEqual(
      popCompletion(&oldRig.kernelCompletions[0]),
      BlockCompletion(id: 7, epoch: 1, queue: 0, status: .ok))

    // Once draining begins even a valid queued request is scheduler-owned
    // recovery evidence, never new media work for the dying instance.
    service.beginDrain()
    XCTAssertEqual(
      oldRig.kernelRequests[0].push(flush(8, queue: 0, epoch: 1).record()),
      .transferred(notifyPeer: false))
    let stopped = service.drain(
      laneBudget: 2, perLaneBudget: 4, operationBudget: 4, map: memory.map)
    XCTAssertEqual(stopped.requests, 0)
    XCTAssertEqual(stopped.served, 0)
    XCTAssertEqual(service.drainRecovery(laneBudget: 2), .drained)
    XCTAssertEqual(service.phase, .drained)

    XCTAssertEqual(
      service.installReplacement(pairs: wrongEpochRig.pairs),
      .invalidReplacementRings)
    XCTAssertEqual(
      service.installReplacement(pairs: wrongCountRig.pairs),
      .invalidReplacementRings)
    XCTAssertNil(service.installReplacement(pairs: replacementRig.pairs))
    XCTAssertEqual(service.phase, .serving)
    XCTAssertEqual(service.epoch, 2)
    XCTAssertEqual(service.queueCount, 2)
    XCTAssertEqual(service.queueDepth, 2)

    // The replacement is a fresh epoch attachment over the same media. Its
    // write reaches the same sparse image and carries the replacement epoch
    // in completion identity.
    let secondGrant = grant(memory, fill: 0x3C)
    XCTAssertEqual(
      replacementRig.kernelRequests[1].push(
        writeRequest(9, epoch: 2, queue: 1, lba: 11, list: secondGrant.list).record()),
      .transferred(notifyPeer: false))
    let replacement = service.drain(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1, map: memory.map)
    XCTAssertEqual(replacement.served, 1)
    XCTAssertEqual(replacement.completions, 1)
    XCTAssertEqual(
      popCompletion(&replacementRig.kernelCompletions[1]),
      BlockCompletion(id: 9, epoch: 2, queue: 1, status: .ok))

    // Restart composition is repeatable rather than a one-transition owner:
    // the same service drains epoch two, accepts exactly epoch three and then
    // serves the next replacement attachment.
    service.beginDrain()
    XCTAssertEqual(service.drainRecovery(laneBudget: 2), .drained)
    XCTAssertNil(service.installReplacement(pairs: secondReplacementRig.pairs))
    XCTAssertEqual(service.epoch, 3)
    XCTAssertEqual(
      secondReplacementRig.kernelRequests[0].push(flush(10, queue: 0, epoch: 3).record()),
      .transferred(notifyPeer: false))
    let secondReplacement = service.drain(
      laneBudget: 2, perLaneBudget: 1, operationBudget: 1, map: memory.map)
    XCTAssertEqual(secondReplacement.served, 1)
    XCTAssertEqual(
      popCompletion(&secondReplacementRig.kernelCompletions[0]),
      BlockCompletion(id: 10, epoch: 3, queue: 0, status: .ok))

    let reader = device
    var block3 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    var block11 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    var block5 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    block3.withUnsafeMutableBytes { XCTAssertTrue(reader.read(3, into: $0)) }
    block11.withUnsafeMutableBytes { XCTAssertTrue(reader.read(11, into: $0)) }
    block5.withUnsafeMutableBytes { XCTAssertTrue(reader.read(5, into: $0)) }
    XCTAssertTrue(block3.allSatisfy { $0 == 0xC3 })
    XCTAssertTrue(block11.allSatisfy { $0 == 0x3C })
    XCTAssertTrue(block5.allSatisfy { $0 == 0 })
  }

  func testRecoveryPublishesARetainedCompletionBeforeReplacement() throws {
    let oldRig = LaneRig(lanes: 1, epoch: 3)
    let replacementRig = LaneRig(lanes: 1, epoch: 4)
    defer {
      oldRig.teardown()
      replacementRig.teardown()
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/retained.img", blocks: 8)
    let driver = HostedBlockDriver(device: device)
    guard var service = HostedBlockRestartableRingSetService(
      driver: driver, queueCount: 1, queueDepth: 2, epoch: 3, pairs: oldRig.pairs)
    else { return XCTFail("restartable hosted service rejected its registered shape") }

    // Fill the completion ring with ordinary flush completions, then serve
    // one further request whose exactly-once reply must be retained.
    for id: UInt64 in 1...64 {
      XCTAssertEqual(
        oldRig.kernelRequests[0].push(flush(id, queue: 0, epoch: 3).record()),
        .transferred(notifyPeer: false))
    }
    let fill = service.drain(
      laneBudget: 1, perLaneBudget: 64, operationBudget: 64, map: memory.map)
    XCTAssertEqual(fill.completions, 64)
    XCTAssertEqual(
      oldRig.kernelRequests[0].push(flush(100, queue: 0, epoch: 3).record()),
      .transferred(notifyPeer: false))
    let crowded = service.drain(
      laneBudget: 1, perLaneBudget: 1, operationBudget: 1, map: memory.map)
    XCTAssertEqual(crowded.served, 1)
    XCTAssertEqual(crowded.completions, 0)
    XCTAssertTrue(service.hasPendingCompletion)

    XCTAssertNotNil(popCompletion(&oldRig.kernelCompletions[0]))
    let completionOnly = service.drainCompletions(laneBudget: 1)
    XCTAssertEqual(completionOnly.requests, 0)
    XCTAssertEqual(completionOnly.served, 0)
    XCTAssertEqual(completionOnly.completions, 1)
    XCTAssertEqual(service.phase, .serving)
    XCTAssertFalse(service.hasPendingCompletion)

    service.beginDrain()
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .drained)
    var completions: [BlockCompletion] = []
    while let completion = popCompletion(&oldRig.kernelCompletions[0]) {
      completions.append(completion)
    }
    XCTAssertEqual(
      completions.last, BlockCompletion(id: 100, epoch: 3, queue: 0, status: .ok))
    XCTAssertNil(service.installReplacement(pairs: replacementRig.pairs))
    XCTAssertEqual(service.epoch, 4)
  }

  func testSchedulerReplayAfterRestartReachesReplacementMediaWithOneCompletion() throws {
    let oldRig = LaneRig(lanes: 1, epoch: 1)
    let replacementRig = LaneRig(lanes: 1, epoch: 2)
    defer {
      oldRig.teardown()
      replacementRig.teardown()
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/replay.img", blocks: 16)
    let driver = HostedBlockDriver(device: device)
    guard var service = HostedBlockRestartableRingSetService(
      driver: driver, queueCount: 1, queueDepth: 2, epoch: 1, pairs: oldRig.pairs)
    else { return XCTFail("restartable hosted service rejected its registered shape") }
    let slots = makeSlots(4)
    defer {
      slots.deinitialize()
      slots.deallocate()
    }
    guard var scheduler = makeRegisteredQueue(
      driver: driver, queueCount: 1, pendingLimit: 4, depth: 2, slots: slots)
    else { return XCTFail("registered scheduler rejected hosted shape") }

    // The kernel publishes one real write. The old driver may execute it,
    // but its completion is never consumed before the instance dies: whether
    // media executed is precisely why replay must remain idempotent.
    let writeGrant = grant(memory, fill: 0x96)
    let id = scheduler.enqueue(
      BlockCommand(op: .write, lba: 6, blocks: 1, qos: .interactive, queue: 0))
    XCTAssertNotEqual(id, 0)
    var resolutionEpochs: [UInt64] = []
    let payload: (UInt64, UInt64) -> BlockPayload? = { operation, epoch in
      guard operation == id else { return nil }
      resolutionEpochs.append(epoch)
      return BlockPayload(list: writeGrant.list, vectors: 1)
    }
    guard case .ring(.transferred) = scheduler.publish(
      queue: 0, payload: payload, ring: &oldRig.kernelRequests[0])
    else { return XCTFail("initial write did not reach the old driver ring") }
    let oldService = service.drain(
      laneBudget: 1, perLaneBudget: 1, operationBudget: 1, map: memory.map)
    XCTAssertEqual(oldService.served, 1)
    XCTAssertEqual(oldService.completions, 1)
    XCTAssertEqual(scheduler.epoch, 1)

    service.beginDrain()
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .drained)
    XCTAssertNil(service.installReplacement(pairs: replacementRig.pairs))
    XCTAssertTrue(scheduler.restart())
    XCTAssertEqual(scheduler.epoch, 2)
    guard let staleCompletion = popCompletion(&oldRig.kernelCompletions[0])
    else { return XCTFail("the dead driver's completion was not on its old epoch ring") }
    XCTAssertEqual(staleCompletion, BlockCompletion(id: id, epoch: 1, queue: 0, status: .ok))
    let staleRecord = staleCompletion.record()
    XCTAssertFalse(
      scheduler.finish(queue: 0, record: staleRecord) { _, _ in
        XCTFail("a dead-epoch completion retired scheduler work")
      })

    // The replay is the same operation under exactly the next epoch. Payload
    // resolution is re-entered, while command shape and identity are
    // scheduler-owned and therefore byte-stable.
    guard case .ring(.transferred) = scheduler.publish(
      queue: 0, payload: payload, ring: &replacementRig.kernelRequests[0])
    else { return XCTFail("replayed write did not reach the replacement ring") }
    XCTAssertEqual(resolutionEpochs, [1, 2])
    let replayedService = service.drain(
      laneBudget: 1, perLaneBudget: 1, operationBudget: 1, map: memory.map)
    XCTAssertEqual(replayedService.served, 1)
    XCTAssertEqual(replayedService.completions, 1)
    guard let completion = popCompletion(&replacementRig.kernelCompletions[0])
    else { return XCTFail("replacement produced no completion") }
    XCTAssertEqual(completion, BlockCompletion(id: id, epoch: 2, queue: 0, status: .ok))
    var reply: (UInt64, BlockStatus)?
    let completionRecord = completion.record()
    XCTAssertTrue(
      scheduler.finish(queue: 0, record: completionRecord) { operation, status in
        reply = (operation, status)
      })
    XCTAssertEqual(reply?.0, id)
    XCTAssertEqual(reply?.1, .ok)

    // The write is media-truthful after replay. Re-executing the same write
    // is idempotent because it is the same byte range and payload, while the
    // scheduler admits exactly one completion.
    let reader = device
    var block6 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    var block7 = [UInt8](repeating: 0, count: HostedBlockDevice.blockBytes)
    block6.withUnsafeMutableBytes { XCTAssertTrue(reader.read(6, into: $0)) }
    block7.withUnsafeMutableBytes { XCTAssertTrue(reader.read(7, into: $0)) }
    XCTAssertTrue(block6.allSatisfy { $0 == 0x96 })
    XCTAssertTrue(block7.allSatisfy { $0 == 0 })
  }

  /// The hosted production binding exposes removal as the same structural
  /// lifecycle as replacement rather than requiring callers to know the inner
  /// service type. A removed instance cannot consume queued media work and
  /// cannot be revived by a well-formed replacement fanout.
  func testRemovalIsTerminalForHostedMediaAndReplacement() throws {
    let oldRig = LaneRig(lanes: 1, epoch: 5)
    let replacementRig = LaneRig(lanes: 1, epoch: 6)
    defer {
      oldRig.teardown()
      replacementRig.teardown()
    }
    let memory = LoopbackMemory()
    let device = try HostedBlockDevice.create(path: dir + "/remove.img", blocks: 8)
    let driver = HostedBlockDriver(device: device)
    guard var service = HostedBlockRestartableRingSetService(
      driver: driver, queueCount: 1, queueDepth: 2, epoch: 5, pairs: oldRig.pairs)
    else { return XCTFail("restartable hosted service rejected its registered shape") }

    XCTAssertFalse(service.isRemovalDrained)
    XCTAssertFalse(service.finishRemoval())
    service.beginDrain()
    XCTAssertTrue(service.isRemovalDrained)
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .drained)
    XCTAssertTrue(service.finishRemoval())
    XCTAssertEqual(service.phase, .removed)
    XCTAssertEqual(service.drainRecovery(laneBudget: 1), .removed)
    XCTAssertEqual(
      service.installReplacement(pairs: replacementRig.pairs), .driverService(.removed))

    let writeGrant = grant(memory, fill: 0x5A)
    XCTAssertEqual(
      oldRig.kernelRequests[0].push(
        writeRequest(20, epoch: 5, queue: 0, lba: 2, list: writeGrant.list).record()),
      .transferred(notifyPeer: false))
    let inert = service.drain(
      laneBudget: 1, perLaneBudget: 4, operationBudget: 4, map: memory.map)
    XCTAssertEqual(inert, BlockDriverFanoutDrain(stop: .removed))
    XCTAssertNil(popCompletion(&oldRig.kernelCompletions[0]))

    let reader = device
    var block2 = [UInt8](repeating: 0xFF, count: HostedBlockDevice.blockBytes)
    block2.withUnsafeMutableBytes { XCTAssertTrue(reader.read(2, into: $0)) }
    XCTAssertTrue(block2.allSatisfy { $0 == 0 })
  }
}
