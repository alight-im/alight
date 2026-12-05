import TarwinBlockQos
import TarwinBlockQosLifecycle
import TarwinTaskLifecycle
import XCTest

private final class LifecycleConsumerStorage {
  let slots: UnsafeMutableBufferPointer<BlockQosCeilingSlot>
  let buckets: UnsafeMutableBufferPointer<Int32>

  init(slotCount: Int) {
    slots = UnsafeMutableBufferPointer<BlockQosCeilingSlot>.allocate(capacity: slotCount)
    for index in slots.indices {
      slots.baseAddress!.advanced(by: index).initialize(to: BlockQosCeilingSlot())
    }
    buckets = UnsafeMutableBufferPointer<Int32>.allocate(capacity: slotCount)
    buckets.initialize(repeating: -1)
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }
}

private struct LifecycleConsumerExecutionContext: BlockQosExecutionContext {
  var report: BlockQosExecutionReport?

  mutating func executionReport() -> BlockQosExecutionReport? { report }
}

private enum ProbeEvent: Equatable {
  case apply(LifecycleProcessPolicy, UInt64)
  case remove(UInt64)
}

private struct ProbeLifecycleConsumer: LifecyclePolicyConsumer {
  var events: [ProbeEvent] = []

  mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {
    events.append(.apply(policy, process))
  }

  mutating func remove(process: UInt64) {
    events.append(.remove(process))
  }
}

private func policy(ioRank: UInt8, terminating: Bool = false) -> LifecycleProcessPolicy {
  LifecycleProcessPolicy(
    ioRank: ioRank, cpuShare: 100, realtimeLimitPpb: .max, maxQos: BlockThreadClass.deadline,
    frozen: false, terminating: terminating)
}

private typealias ProbeConsumer = BlockQosLifecycleConsumer<
  LifecycleConsumerExecutionContext, ProbeLifecycleConsumer>

final class LifecycleConsumerTests: XCTestCase {
  private func threading(
    storage: LifecycleConsumerStorage, process: UInt64
  ) -> BlockQosProcessThreading<LifecycleConsumerExecutionContext> {
    let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
    let context = LifecycleConsumerExecutionContext(
      report: BlockQosExecutionReport(
        effectiveClass: BlockThreadClass.interactive, process: process))
    return BlockQosProcessThreading(context: context, ceilings: ceilings)
  }

  private func consumer(storage: LifecycleConsumerStorage, process: UInt64) -> ProbeConsumer {
    BlockQosLifecycleConsumer(
      threading: threading(storage: storage, process: process), next: ProbeLifecycleConsumer())
  }

  func testLifecyclePolicyConsumerPublishesCeilingAndTerminalGate() {
    let storage = LifecycleConsumerStorage(slotCount: 2)
    var consumer = consumer(storage: storage, process: 77)

    consumer.apply(policy(ioRank: BlockThreadClass.utility), process: 77)
    XCTAssertEqual(consumer.threading.threadReport()?.ioCeiling, BlockThreadClass.utility)
    XCTAssertEqual(consumer.threading.processCount, 1)

    // The lifecycle terminating bit is the exact condemned gate: new mediated
    // work loses authentication immediately, and a nonterminal reapplication
    // cannot reopen a generation that is already one-way toward teardown.
    consumer.apply(policy(ioRank: BlockThreadClass.deadline, terminating: true), process: 77)
    XCTAssertNil(consumer.threading.threadReport())
    consumer.apply(policy(ioRank: BlockThreadClass.deadline), process: 77)
    XCTAssertNil(consumer.threading.threadReport())

    consumer.remove(process: 77)
    consumer.apply(policy(ioRank: BlockThreadClass.utility), process: 78)
    consumer.threading.context.report = BlockQosExecutionReport(
      effectiveClass: BlockThreadClass.interactive, process: 78)
    XCTAssertEqual(consumer.threading.threadReport()?.ioCeiling, BlockThreadClass.utility)
  }

  func testOverflowIsLevelStateWhenProtocolHasNoFailureResult() {
    let storage = LifecycleConsumerStorage(slotCount: 1)
    var consumer = consumer(storage: storage, process: 77)

    consumer.apply(policy(ioRank: BlockThreadClass.utility), process: 77)
    XCTAssertFalse(consumer.threading.didOverflow)
    consumer.apply(policy(ioRank: BlockThreadClass.background), process: 88)
    XCTAssertTrue(consumer.threading.didOverflow)

    // The overflow latch is historical boot-capacity evidence. It does not
    // prevent an admitted projection from being tightened, nor does the next
    // successful admission erase evidence of the earlier inconsistency.
    consumer.apply(policy(ioRank: BlockThreadClass.background), process: 77)
    XCTAssertEqual(consumer.threading.threadReport()?.ioCeiling, BlockThreadClass.background)
    consumer.remove(process: 77)
    consumer.apply(policy(ioRank: BlockThreadClass.background), process: 88)
    XCTAssertTrue(consumer.threading.didOverflow)
  }

  func testFanoutPublishesCompletePolicyAndExactRemovalToBothConsumers() {
    let storage = LifecycleConsumerStorage(slotCount: 2)
    var consumer = consumer(storage: storage, process: 77)
    let published = policy(ioRank: BlockThreadClass.utility)

    consumer.apply(published, process: 77)
    XCTAssertEqual(consumer.threading.threadReport()?.ioCeiling, BlockThreadClass.utility)
    XCTAssertEqual(consumer.next.events, [.apply(published, 77)])

    consumer.remove(process: 77)
    XCTAssertNil(consumer.threading.threadReport())
    XCTAssertEqual(consumer.next.events, [.apply(published, 77), .remove(77)])
  }

  func testFanoutDrivesTheProductionLifecyclePolicyProjection() {
    let storage = LifecycleConsumerStorage(slotCount: 2)
    let records = UnsafeMutableBufferPointer<LifecyclePolicyProjectionRecord>.allocate(
      capacity: 2)
    records.initialize(repeating: LifecyclePolicyProjectionRecord())
    defer {
      records.deinitialize()
      records.deallocate()
    }
    let projection = LifecyclePolicyProjection(records: records)!
    var consumer = BlockQosLifecycleConsumer(
      threading: threading(storage: storage, process: 77), next: projection)
    let published = policy(ioRank: BlockThreadClass.utility)

    consumer.apply(published, process: 77)
    XCTAssertEqual(consumer.threading.threadReport()?.ioCeiling, BlockThreadClass.utility)
    XCTAssertEqual(consumer.next.policy(forProcess: 77), published)

    consumer.remove(process: 77)
    XCTAssertNil(consumer.threading.threadReport())
    XCTAssertNil(consumer.next.policy(forProcess: 77))
  }
}
