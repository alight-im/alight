import TarwinBlockQos
import TarwinBlockQosLifecycle
import TarwinTaskLifecycle
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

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

/// A downstream consumer that counts rather than stores, so the benchmark
/// measures the fanout and its fixed tables rather than probe evidence
/// accumulation.
private struct CountingLifecycleConsumer: LifecyclePolicyConsumer {
  var applications = 0
  var removals = 0

  mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64) {
    applications += 1
  }

  mutating func remove(process: UInt64) {
    removals += 1
  }
}

/// Scale proof for the lifecycle-worker fanout. Policy publication is on
/// every lifecycle kick the worker drains, so one publication must remain a
/// constant-time function of the one policy being projected: no scan of the
/// process table, no cost that grows with live projections or with the
/// publication history of the machine.
final class LifecycleConsumerScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// The whole fanout — one policy into the block ceiling projection and
  /// the same policy into the downstream consumer — at a constant occupancy
  /// of thousands of live process projections. Updating an existing
  /// projection is the common case; every sixteenth iteration replaces one
  /// projection exactly (teardown removal plus re-admission at the same
  /// occupancy), the lifecycle mutation these tables exist for. Growth
  /// across the run is cost the projection count or history added, not the
  /// fanout's fixed bucket links. Assertions live outside the timed loop.
  func testPolicyPublicationCostDoesNotGrowWithProjectedProcesses() {
    let projectionCount = 4096
    let storage = LifecycleConsumerStorage(slotCount: projectionCount)
    var consumer = BlockQosLifecycleConsumer(
      threading: {
        let ceilings = BlockQosProcessCeilings(slots: storage.slots, buckets: storage.buckets)!
        let context = LifecycleConsumerExecutionContext(report: nil)
        return BlockQosProcessThreading(context: context, ceilings: ceilings)
      }(), next: CountingLifecycleConsumer())
    var processIDs: [UInt64] = []
    processIDs.reserveCapacity(projectionCount)
    for index in 0..<projectionCount {
      // Nonsequential IDs keep this from measuring one convenient bucket or
      // insertion-order layout. The directory's mixer is part of the path.
      let process = UInt64(index + 1) &* 1_000_003 &+ 17
      processIDs.append(process)
      consumer.apply(policy(ioRank: BlockThreadClass.standard), process: process)
    }
    XCTAssertEqual(consumer.threading.processCount, projectionCount)

    let iterations = 160_000
    let batch = 20_000
    var batchTimes: [UInt64] = []
    var removals = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let process = processIDs[iteration % projectionCount]
      consumer.apply(
        policy(ioRank: UInt8(truncatingIfNeeded: iteration / 11)), process: process)
      if iteration % 16 == 0 {
        consumer.remove(process: process)
        removals += 1
        consumer.apply(policy(ioRank: BlockThreadClass.utility), process: process)
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(removals, iterations / 16)
    XCTAssertEqual(consumer.threading.processCount, projectionCount)
    XCTAssertEqual(consumer.next.removals, removals)
    XCTAssertGreaterThan(consumer.next.applications, 0)
    XCTAssertGreaterThanOrEqual(batchTimes.count, 8)
    let window = max(1, batchTimes.count / 4)
    guard let first = batchTimes.prefix(window).min(), let last = batchTimes.suffix(window).min()
    else { return }
    print(
      "lifecycle fanout publication: \(Double(batchTimes.last!) / Double(batch)) ns per publication in the final batch"
    )
    print("lifecycle fanout publication batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "lifecycle fanout publication cost grew from \(first) to \(last) ns per batch over the run")
  }
}
