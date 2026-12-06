import TarwinBlock
import TarwinBlockKernel
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import TarwinIoCompletion
import XCTest

private struct RingFanoutPorts: IoPorts, ~Copyable {
  var storage: CompletionPort
  var retained = 0

  init(storage: UnsafeMutableBufferPointer<PortSlot>) {
    self.storage = CompletionPort(storage: storage)!
  }

  mutating func retainPort(_ koid: UInt64) -> Bool {
    guard koid == 7 else { return false }
    retained += 1
    return true
  }

  mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(koid == 7)
    visit(&storage)
  }

  mutating func releasePort(_ koid: UInt64) {
    precondition(koid == 7)
    retained -= 1
  }

  mutating func wakePort(_ koid: UInt64, count: Int) {
    precondition(koid == 7)
  }
}

final class BlockKernelRingFanoutTests: XCTestCase {
  private func limits() -> BlockLimits {
    BlockLimits(
      capacity: 8192, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false)!
  }

  private func command(_ lba: UInt64, queue: UInt32) -> BlockCommand {
    BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: queue)
  }

  private func initializeSlots(_ count: Int) -> UnsafeMutableBufferPointer<BlockSlot> {
    let slots = UnsafeMutableBufferPointer<BlockSlot>.allocate(capacity: count)
    for index in slots.indices { slots.initializeElement(at: index, to: BlockSlot()) }
    return slots
  }

  private func initializePortSlots(_ count: Int) -> UnsafeMutableBufferPointer<BlockPortSlot> {
    let slots = UnsafeMutableBufferPointer<BlockPortSlot>.allocate(capacity: count)
    for index in slots.indices { slots.initializeElement(at: index, to: BlockPortSlot()) }
    return slots
  }

  private func makeLaneMemory() -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
  }

  private func makePairs(
    _ first: IoRingMapping, _ second: IoRingMapping
  ) -> UnsafeMutableBufferPointer<BlockKernelRingPair> {
    let pairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: 2)
    precondition(BlockKernelRingSet.initializePair(at: 0, into: pairs, queue: 0, mapping: first))
    precondition(BlockKernelRingSet.initializePair(at: 1, into: pairs, queue: 1, mapping: second))
    return pairs
  }

  func testFanoutVisitsLanesInPersistentRoundRobinOrder() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let slots = initializeSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      slots.deinitialize()
      slots.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var driver0 = mapping0.endpoint(completion: false, producer: false)!
    var driver1 = mapping1.endpoint(completion: false, producer: false)!
    var fanout = BlockKernelRingSet(queueCount: 2, pairs: pairs)!
    var queue = BlockQueue(
      limits: limits(), queueCount: 2, pendingLimit: 8, depth: 2, slots: slots)!

    let lane0 = queue.enqueue(command(0, queue: 0))
    let lane1 = queue.enqueue(command(1, queue: 1))
    XCTAssertNotEqual(lane0, 0)
    XCTAssertNotEqual(lane1, 0)
    let payload: (UInt64, UInt64) -> BlockPayload? = { _, _ in
      BlockPayload(list: 0x4000, vectors: 1)
    }

    XCTAssertEqual(
      fanout.drainRequests(
        from: &queue, laneBudget: 1, perLaneBudget: 1, operationBudget: 8,
        payload: payload),
      BlockKernelFanoutPublishDrain(
        count: 1, lanesVisited: 1, payloadRefusals: 0, notifyPeer: false,
        stop: .laneBudget))
    XCTAssertEqual(
      fanout.drainRequests(
        from: &queue, laneBudget: 1, perLaneBudget: 1, operationBudget: 8,
        payload: payload),
      BlockKernelFanoutPublishDrain(
        count: 1, lanesVisited: 1, payloadRefusals: 0, notifyPeer: false,
        stop: .laneBudget))

    var record = RingRecord()
    XCTAssertEqual(driver0.pop(into: &record), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 0)?.id, lane0)
    XCTAssertEqual(driver1.pop(into: &record), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 1)?.id, lane1)

    XCTAssertEqual(
      fanout.drainRequests(
        from: &queue, laneBudget: 2, perLaneBudget: 1, operationBudget: 8,
        payload: payload),
      BlockKernelFanoutPublishDrain(
        count: 0, lanesVisited: 2, payloadRefusals: 0, notifyPeer: false,
        stop: .turnComplete))
  }

  func testPerLaneBudgetStopsOneBusyLaneFromTakingTheWholeTurn() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let slots = initializeSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      slots.deinitialize()
      slots.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var driver0 = mapping0.endpoint(completion: false, producer: false)!
    var driver1 = mapping1.endpoint(completion: false, producer: false)!
    var fanout = BlockKernelRingSet(queueCount: 2, pairs: pairs)!
    var queue = BlockQueue(
      limits: limits(), queueCount: 2, pendingLimit: 8, depth: 4, slots: slots)!

    let first0 = queue.enqueue(command(0, queue: 0))
    let second0 = queue.enqueue(command(1, queue: 0))
    let first1 = queue.enqueue(command(2, queue: 1))
    XCTAssertNotEqual(first0, 0)
    XCTAssertNotEqual(second0, 0)
    XCTAssertNotEqual(first1, 0)
    let drain = fanout.drainRequests(
      from: &queue, laneBudget: 2, perLaneBudget: 1, operationBudget: 3
    ) { _, _ in BlockPayload(list: 0x4000, vectors: 1) }
    XCTAssertEqual(drain.count, 2)
    XCTAssertEqual(drain.lanesVisited, 2)
    XCTAssertEqual(drain.stop, .turnComplete)

    var record = RingRecord()
    XCTAssertEqual(driver0.pop(into: &record), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 0)?.id, first0)
    XCTAssertEqual(driver0.pop(into: &record), RingStep.wait)
    XCTAssertEqual(driver1.pop(into: &record), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 1)?.id, first1)
    XCTAssertEqual(driver1.pop(into: &record), RingStep.wait)
  }

  func testPayloadRefusalOnOneLaneDoesNotStarveAnotherLane() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let slots = initializeSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      slots.deinitialize()
      slots.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var driver0 = mapping0.endpoint(completion: false, producer: false)!
    var driver1 = mapping1.endpoint(completion: false, producer: false)!
    var fanout = BlockKernelRingSet(queueCount: 2, pairs: pairs)!
    var queue = BlockQueue(
      limits: limits(), queueCount: 2, pendingLimit: 8, depth: 2, slots: slots)!

    let refused = queue.enqueue(command(0, queue: 0))
    let published = queue.enqueue(command(1, queue: 1))
    XCTAssertNotEqual(refused, 0)
    XCTAssertNotEqual(published, 0)
    let drain = fanout.drainRequests(
      from: &queue, laneBudget: 2, perLaneBudget: 1, operationBudget: 1
    ) { id, _ in
      id == refused ? nil : BlockPayload(list: 0x4000, vectors: 1)
    }
    XCTAssertEqual(
      drain,
      BlockKernelFanoutPublishDrain(
        count: 1, lanesVisited: 2, payloadRefusals: 1, notifyPeer: false,
        stop: .operationBudget))

    var record = RingRecord()
    XCTAssertEqual(driver0.pop(into: &record), RingStep.wait)
    XCTAssertEqual(driver1.pop(into: &record), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: record, epoch: 1, queue: 1)?.id, published)
  }

  func testCompletionFanoutIsBoundedByLaneAndPreservesExactLaneValidation() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let slots = initializeSlots(8)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      slots.deinitialize()
      slots.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var completions0 = mapping0.endpoint(completion: true, producer: true)!
    var completions1 = mapping1.endpoint(completion: true, producer: true)!
    var fanout = BlockKernelRingSet(queueCount: 2, pairs: pairs)!
    var queue = BlockQueue(
      limits: limits(), queueCount: 2, pendingLimit: 8, depth: 2, slots: slots)!

    let lane0 = queue.enqueue(command(0, queue: 0))
    let lane1 = queue.enqueue(command(1, queue: 1))
    XCTAssertNotEqual(lane0, 0)
    XCTAssertNotEqual(lane1, 0)
    _ = fanout.drainRequests(
      from: &queue, laneBudget: 2, perLaneBudget: 1, operationBudget: 2
    ) { _, _ in BlockPayload(list: 0x4000, vectors: 1) }

    XCTAssertEqual(
      completions1.push(BlockCompletion(id: lane1, epoch: 1, queue: 1, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(
      completions0.push(BlockCompletion(id: lane1, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(
      completions0.push(BlockCompletion(id: lane0, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))

    var replies: [UInt64] = []
    let first = fanout.drainCompletions(
      into: &queue, laneBudget: 1, perLaneBudget: 4, operationBudget: 4,
      events: { _ in }
    ) { id, _ in replies.append(id) }
    XCTAssertEqual(first.count, 2)
    XCTAssertEqual(first.accepted, 1)
    XCTAssertEqual(first.rejected, 1)
    XCTAssertEqual(first.lanesVisited, 1)
    XCTAssertEqual(first.stop, .laneBudget)
    XCTAssertEqual(replies, [lane0])

    let second = fanout.drainCompletions(
      into: &queue, laneBudget: 1, perLaneBudget: 4, operationBudget: 4,
      events: { _ in }
    ) { id, _ in replies.append(id) }
    XCTAssertEqual(second.count, 1)
    XCTAssertEqual(second.accepted, 1)
    XCTAssertEqual(second.rejected, 0)
    XCTAssertEqual(second.lanesVisited, 1)
    XCTAssertEqual(second.stop, .laneBudget)
    XCTAssertEqual(replies, [lane0, lane1])
  }

  func testPortBackedFanoutKeepsTerminalPacketsUntilRelease() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let portMemory = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 2)
    portMemory.initialize(repeating: PortSlot())
    let slots = initializePortSlots(4)
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = makePairs(mapping0, mapping1)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      portMemory.deinitialize()
      portMemory.deallocate()
      slots.deinitialize()
      slots.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    var completions0 = mapping0.endpoint(completion: true, producer: true)!
    var completions1 = mapping1.endpoint(completion: true, producer: true)!
    var fanout = BlockKernelRingSet(queueCount: 2, pairs: pairs)!
    var ports = RingFanoutPorts(storage: portMemory)
    var queue = PortBlockQueue(limits: limits(), queueCount: 2, depth: 2, slots: slots)!

    let lane0 = queue.submit(command(0, queue: 0), object: 9, key: 42, port: 7, ports: &ports)
    let lane1 = queue.submit(command(1, queue: 1), object: 9, key: 43, port: 7, ports: &ports)
    XCTAssertNotEqual(lane0, 0)
    XCTAssertNotEqual(lane1, 0)
    XCTAssertEqual(ports.retained, 2)
    let published = fanout.drainRequests(
      from: &queue, laneBudget: 2, perLaneBudget: 1, operationBudget: 2
    ) { _, _ in BlockPayload(list: 0x5000, vectors: 1) }
    XCTAssertEqual(published.count, 2)

    XCTAssertEqual(
      completions0.push(BlockCompletion(id: lane0, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(
      completions1.push(BlockCompletion(id: lane1, epoch: 1, queue: 1, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    let drained = fanout.drainCompletions(
      into: &queue, laneBudget: 2, perLaneBudget: 1, operationBudget: 2)
    XCTAssertEqual(drained.count, 2)
    XCTAssertEqual(drained.accepted, 2)
    XCTAssertNil(ports.storage.take(), "accepted completion is not yet terminal release")

    XCTAssertEqual(
      queue.releaseTerminal(at: 20, ports: &ports, retireBuffers: { _ in true }),
      .released(lane0))
    XCTAssertEqual(
      queue.releaseTerminal(at: 21, ports: &ports, retireBuffers: { _ in true }),
      .released(lane1))
    XCTAssertEqual(ports.storage.take()?.key, 42)
    XCTAssertEqual(ports.storage.take()?.key, 43)
    XCTAssertEqual(ports.retained, 0)
  }

  func testSetRejectsAPairWhoseBindingIsNotItsHardwarePosition() {
    let memory0 = makeLaneMemory()
    let memory1 = makeLaneMemory()
    let mapping0 = IoRingMapping(initializing: memory0, count: 64, stride: 64)!
    let mapping1 = IoRingMapping(initializing: memory1, count: 64, stride: 64)!
    let pairs = UnsafeMutableBufferPointer<BlockKernelRingPair>.allocate(capacity: 2)
    precondition(BlockKernelRingSet.initializePair(at: 0, into: pairs, queue: 0, mapping: mapping0))
    XCTAssertFalse(BlockKernelRingSet.initializePair(at: 1, into: pairs, queue: 0, mapping: mapping1))
    pairs.initializeElement(at: 1, to: BlockKernelRingPair(queue: 0, mapping: mapping1)!)
    defer {
      memory0.deallocate()
      memory1.deallocate()
      pairs.deinitialize()
      pairs.deallocate()
    }
    if case .some = BlockKernelRingSet(queueCount: 2, pairs: pairs) {
      XCTFail("a pair bound outside its hardware position constructed a fanout")
    }
  }
}
