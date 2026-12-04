import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import TarwinSched
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// §16.4.4 bounds the round trip of a 64-byte call and reply at 0.6 µs on
/// reference devices. The hosted benchmark cannot reproduce device timing,
/// but the kernel-side work it measures — waiter lookup, message delivery,
/// donation, reply and restoration — is exactly the work whose cost must stay
/// constant. These tests prove that cost does not grow with the number of
/// round trips performed or with unrelated load in the waiter registry, and
/// record the per-round-trip cost so a regression is visible.
///
/// The round trip is measured twice, because two packages share the budget:
/// once through the production `BootstrapCPU` boundary (IPC state machine
/// plus scheduler accounting and policy), and once through the test harness
/// CPU, which keeps only the ordering facts of the boundary, so that figure
/// is the IPC state machine's own share.
final class DirectSwitchBenchmarkTests: XCTestCase {

  private final class BenchFixture {
    let heads = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 3)
    let senderCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    let receiverCells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 512, alignment: 8)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
    let areaBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
    let areaNames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
    let areaSizes = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
    var sender: HandleTable
    var receiver: HandleTable
    var pair: ChannelPair

    init(ids: borrowing KoidSource) {
      for index in 0..<2 {
        (heads + index).initialize(
          to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.channel, maximumRights: 15)!)
      }
      (heads + 2).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: TarwinKind.service, maximumRights: 0)!)
      lengths.initialize(repeating: ChannelSize())
      areaBytes.initializeMemory(as: UInt8.self, repeating: 0xcc)
      areaNames.initialize(repeating: 0)
      areaSizes.initialize(repeating: ChannelSize())
      sender = HandleTable(storage: senderCells, salt: 31)!
      receiver = HandleTable(storage: receiverCells, salt: 32)!
      let lengths = self.lengths
      let payload = self.payload
      let grants = self.grants
      func queue(_ index: Int) -> ChannelQueue {
        ChannelQueue(
          lengths: .init(start: lengths.baseAddress! + index, count: 1),
          bytes: .init(start: payload.baseAddress! + index * 256, count: 256),
          grants: .init(start: grants.baseAddress! + index * 64, count: 64))!
      }
      pair = ChannelPair(a: .init(heads), b: .init(heads + 1), toA: queue(0), toB: queue(1))!
    }

    convenience init() {
      let ids = KoidSource()
      self.init(ids: ids)
    }

    deinit {
      pair.close(.a, retire: { _ in }, notify: { _ in })
      pair.close(.b, retire: { _ in }, notify: { _ in })
      sender.drain { _ in }
      receiver.drain { _ in }
      for index in 0..<3 { _ = (heads + index).pointee.release() }
      heads.deinitialize(count: 3)
      heads.deallocate()
      senderCells.deinitialize()
      senderCells.deallocate()
      receiverCells.deinitialize()
      receiverCells.deallocate()
      lengths.deinitialize()
      lengths.deallocate()
      payload.deallocate()
      grants.deallocate()
      areaBytes.deallocate()
      areaNames.deinitialize()
      areaNames.deallocate()
      areaSizes.deinitialize()
      areaSizes.deallocate()
    }

    var service: ServiceEnd { ServiceEnd(object: .init(heads + 2), pair: pair, end: .b)! }

    func area(_ index: Int, _ table: borrowing HandleTable) -> ServiceArea {
      ServiceArea(
        bytes: .init(rebasing: areaBytes[index * 128..<(index + 1) * 128]),
        names: .init(rebasing: areaNames[index * 4..<(index + 1) * 4]),
        size: areaSizes.baseAddress! + index, table: table)
    }
    var serverArea: ServiceArea { area(1, receiver) }
    var clientArea: ServiceArea { area(0, sender) }

    /// Hand the channel and both handle tables to a measured loop as one
    /// access. Reaching them through the fixture on every operation would put
    /// a dynamic exclusivity check of the class's stored properties around
    /// each call and time the test instead of the state machine.
    func withTables(
      _ body: (inout ChannelPair, inout HandleTable, inout HandleTable) -> Void
    ) {
      body(&pair, &sender, &receiver)
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private static let unrelatedCount = 48
  private static let iterations = 4000
  // Small batches: the scale gate compares the fastest batch of each half of
  // a run (steadyEnds), and a preemption only ever adds time, so each halve's
  // fastest batch is the closest estimate of the operation's real cost. The
  // estimate is only as good as the number of batches it is taken over: with
  // two batches a half, one quiet window in the wrong half fails a run on a
  // heavily shared host although nothing grew. One hundred round trips still
  // dwarf the two clock reads of a batch boundary.
  private static let batch = 100

  /// Run complete §16.4 round trips on `cpu` and return the time of each
  /// batch. One iteration: the server parks in Service.receive, the client's
  /// 64-byte call switches directly onto it under donation, and its 64-byte
  /// reply switches back. Thread 1 is the server and thread 2 the client;
  /// threads from 100 up park in unrelated services for the whole run, in
  /// lower waiter slots than the measured service, so a slot-order scan would
  /// show up in the per-round-trip cost.
  private func roundTrips<CPU: RoundTripCPU & ~Copyable>(
    on cpu: inout CPU, unrelatedCount: Int = DirectSwitchBenchmarkTests.unrelatedCount,
    iterations: Int = DirectSwitchBenchmarkTests.iterations
  ) -> (batches: [UInt64], failures: Int) {
    let ids = KoidSource()
    let fixture = BenchFixture(ids: ids)
    var unrelated: [BenchFixture] = []
    for _ in 0..<unrelatedCount { unrelated.append(BenchFixture(ids: ids)) }
    let storage = UnsafeMutableBufferPointer<ServiceWaiterSlot<CPU>>.allocate(
      capacity: unrelatedCount + 4)
    storage.initialize(repeating: ServiceWaiterSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    var waiters = ServiceWaiters<CPU>(slots: storage)!
    let activeStorage = UnsafeMutableBufferPointer<ActiveServiceCallSlot<CPU>>.allocate(
      capacity: 1)
    activeStorage.baseAddress!.initialize(to: ActiveServiceCallSlot())
    defer {
      activeStorage.deinitialize()
      activeStorage.deallocate()
    }
    var active = ActiveServiceCalls<CPU>(slots: activeStorage)!
    var failures = 0

    // Setup is outside the measured batches; count its failures rather than
    // paying thousands of XCTest assertions when the scale fixture is large.
    for index in 0..<unrelatedCount {
      let thread = UInt64(100 + index)
      if !cpu.wake(thread, now: 0) || cpu.pick(now: 0) != thread
        || !waiters.receive(
          service: unrelated[index].service, pair: unrelated[index].pair,
          into: unrelated[index].serverArea, cpu: &cpu, now: 0)
      { failures &+= 1 }
    }
    if waiters.count != unrelatedCount { failures &+= 1 }
    XCTAssertTrue(cpu.wake(1, now: 0))
    XCTAssertEqual(cpu.pick(now: 0), 1)

    let batch = Self.batch
    var batchTimes: [UInt64] = []
    batchTimes.reserveCapacity(iterations / batch)
    let wireCall = wireRequestMessage(1, byteCount: 64, fill: 0x5a)
    let wireReply = wireReplyMessage(1, byteCount: 64, fill: 0xa5)
    let call = ServiceMessage(
      bytes: wireCall.bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0))
    let reply = ServiceMessage(
      bytes: wireReply.bytes, names: UnsafeBufferPointer<UInt64>(start: nil, count: 0))
    let service = fixture.service
    let serverArea = fixture.serverArea
    let clientArea = fixture.clientArea

    fixture.withTables { pair, sender, receiver in
      // Assertions live outside the timed loop: each XCTest check costs
      // far more than the state machine being measured.
      var start = Self.nanoseconds()
      var now: UInt64 = 1
      for iteration in 0..<iterations {
        // The server (higher class) is selected and parks in receive.
        now &+= 1
        if cpu.pick(now: now) != 1 { failures &+= 1 }
        now &+= 1
        if !waiters.receive(service: service, pair: pair, into: serverArea, cpu: &cpu, now: now) {
          failures &+= 1
        }
        // Only the client remains runnable, so it runs and calls.
        now &+= 1
        _ = cpu.wake(2, now: now)
        now &+= 1
        if cpu.pick(now: now) != 2 { failures &+= 1 }
        now &+= 1
        // Measure the composition edge a kernel syscall uses, not a loose
        // donation token: reservation, direct switch and installation are
        // one table-owned operation.
        if active.submitTracked(
          service: service, pair: &pair, from: .a,
          transaction: 1, deadline: .max, now: now, cpu: &cpu,
          waiters: &waiters, message: call, replyTo: clientArea,
          sender: &sender, receiver: &receiver,
          invalidate: { _ in }, retire: { _ in }, notify: { _ in }) != .direct
        {
          failures &+= 1
        }
        now &+= 1
        if active.reply(
          service: service, transaction: 1, channel: &pair,
          now: now, cpu: &cpu, message: reply,
          sender: &receiver, receiver: &sender,
          invalidate: { _ in }) != .replied
        {
          failures &+= 1
        }
        if (iteration + 1) % batch == 0 {
          let end = Self.nanoseconds()
          batchTimes.append(end - start)
          start = end
        }
      }
    }
    return (batchTimes, failures)
  }

  private func check(
    _ result: (batches: [UInt64], failures: Int), _ label: String,
    iterations: Int = DirectSwitchBenchmarkTests.iterations
  ) {
    XCTAssertEqual(result.failures, 0)
    XCTAssertEqual(result.batches.count, iterations / Self.batch)
    guard let (first, last) = steadyEnds(result.batches) else { return }
    let perTrip = Double(result.batches.min() ?? last) / Double(Self.batch)
    print("\(label): \(perTrip) ns per 64-byte call+reply")
    print("batch times (ns per \(Self.batch) round trips): \(result.batches)")
    // No accumulation: the final batch must be within noise of the first.
    // A linear scan over accrued state would diverge far beyond this factor.
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(label) grew from \(first) to \(last) ns per batch over \(iterations) iterations")
    // Generous debug-build ceiling on the shared host. At -Onone without
    // inlining, the fixed-slot state machine costs tens of microseconds here
    // while the Embedded kernel path is the constant-time work §16.4.4 bounds
    // at 0.6 µs on reference devices. This ceiling only rules out accidental
    // scans over unbounded kernel state; the batch comparison above is the
    // scale-invariance gate.
    XCTAssertLessThan(
      perTrip, 200_000,
      "\(label) costs \(perTrip) ns, beyond the constant-time bound for the state machine")
  }

  /// Complete round trips through the production scheduler boundary, with
  /// enough caller-pinned scheduler storage for the unrelated receivers.
  private func bootstrapRoundTrips(
    unrelatedCount: Int, iterations: Int
  ) -> (batches: [UInt64], failures: Int) {
    // BootstrapCPU's inline tier is 64 threads. The measured service has two;
    // one extension element keeps even the small case on the same initializer.
    let extensionCount = max(1, unrelatedCount + 2 - 64)
    let queueStorage = UnsafeMutableBufferPointer<SchedulerQueueSlot>.allocate(
      capacity: extensionCount)
    // The queue owns this storage for its whole lifetime. Keep the queue in
    // an inner scope so that lifetime is over before the storage is released.
    let measured = { () -> (batches: [UInt64], failures: Int) in
      var cpu = BootstrapCPU(now: 0, identity: 1, extending: queueStorage)
      XCTAssertTrue(cpu.create(id: 1, qos: SchedClass.interactive))
      XCTAssertTrue(cpu.create(id: 2, qos: SchedClass.background))
      for index in 0..<unrelatedCount {
        XCTAssertTrue(cpu.create(id: UInt64(100 + index), qos: SchedClass.utility))
      }
      return roundTrips(on: &cpu, unrelatedCount: unrelatedCount, iterations: iterations)
    }()
    queueStorage.deinitialize()
    queueStorage.deallocate()
    return measured
  }

  /// The complete round trip through the production scheduler boundary.
  func testRoundTripCostDoesNotGrowAtScale() {
    check(
      bootstrapRoundTrips(
        unrelatedCount: Self.unrelatedCount, iterations: Self.iterations),
      "direct-switch round trip")
  }

  /// The production scheduler boundary must not turn direct donation into a
  /// scan over sleeping receivers either. The measured threads are the only
  /// runnable ones; the unrelated receivers stay parked in Service.receive.
  func testRoundTripCostDoesNotGrowWithParkedServiceLoad() {
    let iterations = 2000
    let small = bootstrapRoundTrips(unrelatedCount: 16, iterations: iterations)
    let large = bootstrapRoundTrips(unrelatedCount: 4096, iterations: iterations)
    check(small, "direct-switch round trip, 16 unrelated receivers", iterations: iterations)
    check(large, "direct-switch round trip, 4096 unrelated receivers", iterations: iterations)
    guard let smallBest = small.batches.min(), let largeBest = large.batches.min() else { return }
    print(
      "production parked-service scale: small \(smallBest) ns, large \(largeBest) ns per \(Self.batch) round trips")
    XCTAssertLessThanOrEqual(
      largeBest, smallBest * 3,
      "production direct switching cost \(largeBest) ns with 4,096 unrelated receivers against \(smallBest) ns with 16")
  }

  /// The IPC state machine's own share of the round trip: the same calls on
  /// a CPU that only tracks who runs, who waits and who lent its context.
  func testStateMachineCostDoesNotGrowAtScale() {
    var cpu = SwitchOnlyCPU()
    check(roundTrips(on: &cpu), "direct-switch IPC state machine")
  }

  /// The waiter registry is a fixed hash table whose chains live in its
  /// slots. Prove the direct-call lookup and removal do not become scans as
  /// unrelated services fill the registry: the same round trip is timed with
  /// a small working set and with 4,096 other parked receivers. Each side's
  /// fastest batch is the measurement, so host preemption cannot make a
  /// constant-time table look worse than it is.
  func testStateMachineCostDoesNotGrowWithParkedServiceLoad() {
    let iterations = 2000
    var smallCPU = SwitchOnlyCPU()
    let small = roundTrips(on: &smallCPU, unrelatedCount: 16, iterations: iterations)
    var largeCPU = SwitchOnlyCPU()
    let large = roundTrips(on: &largeCPU, unrelatedCount: 4096, iterations: iterations)
    check(small, "direct-switch IPC state machine, 16 unrelated receivers", iterations: iterations)
    check(large, "direct-switch IPC state machine, 4096 unrelated receivers", iterations: iterations)
    guard let smallBest = small.batches.min(), let largeBest = large.batches.min() else { return }
    print(
      "parked-service scale: small \(smallBest) ns, large \(largeBest) ns per \(Self.batch) round trips")
    XCTAssertLessThanOrEqual(
      largeBest, smallBest * 3,
      "direct switching cost \(largeBest) ns with 4,096 unrelated receivers against \(smallBest) ns with 16")
  }

}

/// What the measured loop needs from a CPU besides the §16.4 boundary.
private protocol RoundTripCPU: DirectSwitchCPU, ~Copyable {
  mutating func wake(_ id: UInt64, now: UInt64) -> Bool
  /// Give up the CPU and return the thread that runs next.
  mutating func pick(now: UInt64) -> UInt64
}

extension BootstrapCPU: RoundTripCPU {
  fileprivate mutating func pick(now: UInt64) -> UInt64 { select(now: now, yield: true) }
  fileprivate mutating func wake(_ id: UInt64, now: UInt64) -> Bool {
    wake(id, now: now, owedAt: .max)
  }
}

/// The §16.4 boundary with no scheduling policy behind it: one running
/// thread, at most one thread made ready, and at most one loan. Every
/// operation is a few field updates, so a round trip timed on it is the IPC
/// state machine's cost and nothing else. `DirectSwitchHarness` checks the
/// ordering rules in the behavior tests; this type exists only to be cheap.
private struct SwitchOnlyCPU: RoundTripCPU {
  struct Receiver: DirectSwitchReceiver {
    let service: UInt64
    let thread: UInt64
  }

  struct Donation: DirectSwitchDonation {
    let receiver: Receiver
    let caller: UInt64
  }

  private var current: UInt64 = 0
  private var ready: UInt64 = 0
  private var executor: UInt64 = 0

  var running: UInt64 {
    mutating get { executor != 0 ? executor : current }
  }

  mutating func wake(_ id: UInt64, now: UInt64) -> Bool {
    ready = id
    return true
  }

  mutating func pick(now: UInt64) -> UInt64 {
    if ready != 0 {
      current = ready
      ready = 0
    }
    return current
  }

  mutating func waitForService(_ service: UInt64, now: UInt64) -> Receiver? {
    guard service != 0, current != 0, executor == 0 else { return nil }
    let wait = Receiver(service: service, thread: current)
    current = 0
    return wait
  }

  mutating func withdraw(_ wait: Receiver, now: UInt64) -> Bool {
    ready = wait.thread
    return true
  }

  mutating func call(
    _ service: UInt64, waiting: Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> Donation? {
    guard current != 0, executor == 0, service == waiting.service, deliver() else { return nil }
    executor = waiting.thread
    return Donation(receiver: waiting, caller: current)
  }

  mutating func reply(_ loan: Donation, now: UInt64, deliver: () -> Bool) -> Bool {
    guard executor == loan.receiver.thread, current == loan.caller, deliver() else {
      return false
    }
    executor = 0
    ready = loan.receiver.thread
    return true
  }

  mutating func revoke(_ loan: Donation, now: UInt64) -> Bool {
    guard executor == loan.receiver.thread, current == loan.caller else { return false }
    executor = 0
    ready = loan.receiver.thread
    return true
  }
}
