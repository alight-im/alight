import TarwinBlock
import TarwinBlockKernel
import TarwinBlockWire
import TarwinDevice
import TarwinIPC
import TarwinIoCompletion
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct RingPairPorts: IoPorts, ~Copyable {
  var storage: CompletionPort
  var retained = 0
  var woken = 0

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
    woken += count
  }
}

final class BlockKernelRingPairTests: XCTestCase {
  private func limits() -> BlockLimits {
    BlockLimits(
      capacity: 8192, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false)!
  }

  private func command(_ lba: UInt64, queue: UInt32 = 0) -> BlockCommand {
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

  func testBoundedPairPublishesAndConsumesExactCompletionsInOrder() {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
    let slots = initializeSlots(8)
    defer {
      memory.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    var pair = BlockKernelRingPair(queue: 0, mapping: mapping)!
    var driverRequests = mapping.endpoint(completion: false, producer: false)!
    var driverCompletions = mapping.endpoint(completion: true, producer: true)!
    var queue = BlockQueue(
      limits: limits(), queueCount: 1, pendingLimit: 8, depth: 4, slots: slots)!

    let first = queue.enqueue(command(0))
    let second = queue.enqueue(command(1))
    XCTAssertNotEqual(first, 0)
    XCTAssertNotEqual(second, 0)

    let payload: (UInt64, UInt64) -> BlockPayload? = { _, _ in
      BlockPayload(list: 0x4000, vectors: 1)
    }
    XCTAssertEqual(
      pair.drainRequests(from: &queue, budget: 1, payload: payload),
      BlockKernelPublishDrain(count: 1, notifyPeer: false, stop: .budget))
    XCTAssertEqual(
      pair.drainRequests(from: &queue, budget: 8, payload: payload),
      BlockKernelPublishDrain(count: 1, notifyPeer: false, stop: .idle))

    var wire = RingRecord()
    XCTAssertEqual(driverRequests.pop(into: &wire), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: wire, epoch: 1, queue: 0)?.id, first)
    XCTAssertEqual(driverRequests.pop(into: &wire), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: wire, epoch: 1, queue: 0)?.id, second)

    // A hostile or broken driver cannot use malformed or stale records as
    // permanent backpressure: each is consumed exactly once, rejected, and
    // the later valid completion still retires its operation.
    XCTAssertEqual(driverCompletions.push(RingRecord()), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(
      driverCompletions.push(
        BlockCompletion(id: first, epoch: 9, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(
      driverCompletions.push(
        BlockCompletion(id: first, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))

    var replies: [(UInt64, BlockStatus)] = []
    let drain = pair.drainCompletions(into: &queue, budget: 8, events: { _ in }) { id, status in
      replies.append((id, status))
    }
    XCTAssertEqual(
      drain,
      BlockKernelCompletionDrain(
        count: 3, accepted: 1, rejected: 2, notifyPeer: false, stop: .idle))
    XCTAssertEqual(replies.count, 1)
    XCTAssertEqual(replies.first?.0, first)
    XCTAssertEqual(replies.first?.1, .ok)

    XCTAssertEqual(
      driverCompletions.push(
        BlockCompletion(id: first, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: true))
    XCTAssertEqual(
      pair.drainCompletions(into: &queue, budget: 8, events: { _ in }) { _, _ in XCTFail() },
      BlockKernelCompletionDrain(
        count: 1, accepted: 0, rejected: 1, notifyPeer: false, stop: .idle))
  }

  func testPairDoesNotPublishOrRetireAnotherHardwareQueue() {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
    let slots = initializeSlots(8)
    defer {
      memory.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    var pair = BlockKernelRingPair(queue: 0, mapping: mapping)!
    var driverRequests = mapping.endpoint(completion: false, producer: false)!
    var driverCompletions = mapping.endpoint(completion: true, producer: true)!
    var queue = BlockQueue(
      limits: limits(), queueCount: 2, pendingLimit: 8, depth: 2, slots: slots)!

    let laneZero = queue.enqueue(command(0, queue: 0))
    let laneOne = queue.enqueue(command(1, queue: 1))
    XCTAssertNotEqual(laneZero, 0)
    XCTAssertNotEqual(laneOne, 0)
    XCTAssertEqual(
      pair.drainRequests(from: &queue, budget: 8) { _, _ in
        BlockPayload(list: 0x4000, vectors: 1)
      },
      BlockKernelPublishDrain(count: 1, notifyPeer: false, stop: .idle))
    var wire = RingRecord()
    XCTAssertEqual(driverRequests.pop(into: &wire), RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(BlockRequest(record: wire, epoch: 1, queue: 0)?.id, laneZero)
    XCTAssertEqual(driverRequests.pop(into: &wire), RingStep.wait)

    // Even if a driver writes queue zero into the record, the scheduler's
    // stored hardware lane refuses completion of lane one's operation.
    XCTAssertEqual(
      driverCompletions.push(
        BlockCompletion(id: laneOne, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(
      driverCompletions.push(
        BlockCompletion(id: laneZero, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    var replies: [UInt64] = []
    XCTAssertEqual(
      pair.drainCompletions(into: &queue, budget: 4, events: { _ in }) { id, _ in
        replies.append(id)
      },
      BlockKernelCompletionDrain(
        count: 2, accepted: 1, rejected: 1, notifyPeer: false, stop: .idle))
    XCTAssertEqual(replies, [laneZero])
  }

  func testPortBackedPairPublishesAndAcceptsBeforeTerminalRelease() {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
    let portMemory = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 2)
    let slots = initializePortSlots(2)
    portMemory.initialize(repeating: PortSlot())
    defer {
      memory.deallocate()
      portMemory.deinitialize()
      portMemory.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    var pair = BlockKernelRingPair(queue: 0, mapping: mapping)!
    var driverCompletions = mapping.endpoint(completion: true, producer: true)!
    var ports = RingPairPorts(storage: portMemory)
    var queue = PortBlockQueue(limits: limits(), queueCount: 1, depth: 2, slots: slots)!

    let id = queue.submit(command(0), object: 9, key: 42, port: 7, ports: &ports)
    XCTAssertNotEqual(id, 0)
    XCTAssertEqual(ports.retained, 1)
    XCTAssertEqual(
      pair.drainRequests(from: &queue, budget: 4) { _, _ in
        BlockPayload(list: 0x5000, vectors: 1)
      },
      BlockKernelPublishDrain(count: 1, notifyPeer: false, stop: .idle))

    XCTAssertEqual(
      driverCompletions.push(BlockCompletion(id: id, epoch: 1, queue: 0, status: .ok).record()),
      RingStep.transferred(notifyPeer: false))
    XCTAssertEqual(
      pair.drainCompletions(into: &queue, budget: 4),
      BlockKernelCompletionDrain(
        count: 1, accepted: 1, rejected: 0, notifyPeer: false, stop: .idle))
    XCTAssertNil(ports.storage.take())
    XCTAssertEqual(
      queue.releaseTerminal(at: 20, ports: &ports, retireBuffers: { _ in true }),
      .released(id))
    XCTAssertEqual(ports.storage.take()?.key, 42)
    XCTAssertEqual(ports.retained, 0)
  }

  func testBusyModeAppliesToBothHalves() {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 4096)
    defer { memory.deallocate() }
    let mapping = IoRingMapping(initializing: memory, count: 64, stride: 64)!
    var pair = BlockKernelRingPair(queue: 3, mapping: mapping)!
    XCTAssertFalse(pair.isBusy)
    pair.setBusy(true)
    XCTAssertTrue(pair.isBusy)
    pair.setBusy(false)
    XCTAssertFalse(pair.isBusy)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func completionDrainCost(depth: Int, completions: Int) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<3 {
      let ringBytes = 4096 + 2 * 2048 * 64
      let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: ringBytes, alignment: 4096)
      let slots = initializeSlots(depth)
      let mapping = IoRingMapping(initializing: memory, count: 2048, stride: 64)!
      var pair = BlockKernelRingPair(queue: 0, mapping: mapping)!
      var driverCompletions = mapping.endpoint(completion: true, producer: true)!
      var queue = BlockQueue(
        limits: limits(), queueCount: 1, pendingLimit: depth,
        depth: UInt32(depth), slots: slots)!
      for index in 0..<depth {
        XCTAssertNotEqual(queue.enqueue(command(UInt64(index))), 0)
      }
      let published = pair.drainRequests(from: &queue, budget: UInt32(depth)) { _, _ in
        BlockPayload(list: 0x6000, vectors: 1)
      }
      XCTAssertEqual(published.count, UInt32(depth))
      for index in 0..<completions {
        let record = BlockCompletion(
          id: UInt64(index + 1), epoch: 1, queue: 0, status: .ok).record()
        XCTAssertEqual(driverCompletions.push(record), RingStep.transferred(notifyPeer: false))
      }
      let start = Self.nanoseconds()
      let drain = pair.drainCompletions(
        into: &queue, budget: UInt32(completions), events: { _ in }) { _, _ in }
      best = min(best, Self.nanoseconds() - start)
      XCTAssertEqual(drain.accepted, UInt32(completions))
      memory.deallocate()
      slots.deinitialize()
      slots.deallocate()
    }
    return best
  }

  func testCompletionDrainCostDoesNotScanLiveOperationSlab() {
    let completions = 128
    let small = completionDrainCost(depth: 256, completions: completions)
    let large = completionDrainCost(depth: 1024, completions: completions)
    print(
      "block kernel completion drain: \(small / UInt64(completions)) ns with 256 live slots, "
        + "\(large / UInt64(completions)) ns with 1,024")
    XCTAssertLessThanOrEqual(large, small * 4)
  }
}
