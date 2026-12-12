import Dispatch
import Foundation
import Synchronization
import XCTest

private struct ScopedPhaserFailure: Error {}

@testable import TarwinSync
@testable import TarwinSyncAdvanced

/// Fixed pinned storage for one dynamic phaser. The reference object is only
/// the host test's pinning box; the primitive remains noncopyable and performs
/// no allocation after initialization.
private final class PhaserFixture: @unchecked Sendable {
  let state: UnsafeMutablePointer<KernelPhaserState>
  let parties: UnsafeMutableBufferPointer<KernelPhaserParty>
  let sleepers: UnsafeMutableBufferPointer<WaitQueueSleeper>
  let head: UnsafeMutablePointer<Int>
  let tail: UnsafeMutablePointer<Int>
  let phaser: KernelPhaser

  init?(partyCapacity: Int = 4, waiterCapacity: Int? = nil) {
    let waiterCapacity = waiterCapacity ?? max(1, partyCapacity - 1)
    let state = UnsafeMutablePointer<KernelPhaserState>.allocate(capacity: 1)
    let parties = UnsafeMutableBufferPointer<KernelPhaserParty>.allocate(capacity: partyCapacity)
    let sleepers = UnsafeMutableBufferPointer<WaitQueueSleeper>.allocate(capacity: waiterCapacity)
    let head = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    let tail = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    state.initialize(to: KernelPhaserState())
    parties.initialize(repeating: KernelPhaserParty())
    sleepers.initialize(repeating: WaitQueueSleeper())
    head.initialize(to: -1)
    tail.initialize(to: -1)
    guard let queue = KernelWaitQueue(sleepers: sleepers, head: head, tail: tail),
      let phaser = KernelPhaser(state: state, parties: parties, queue: consume queue)
    else {
      state.deinitialize(count: 1)
      state.deallocate()
      parties.deinitialize()
      parties.deallocate()
      sleepers.deinitialize()
      sleepers.deallocate()
      head.deinitialize(count: 1)
      head.deallocate()
      tail.deinitialize(count: 1)
      tail.deallocate()
      return nil
    }
    self.state = state
    self.parties = parties
    self.sleepers = sleepers
    self.head = head
    self.tail = tail
    self.phaser = phaser
  }

  func registerParty() -> PhaserRegistration? {
    guard case .registered(let registration) = phaser.register() else { return nil }
    return registration
  }

  deinit {
    state.deinitialize(count: 1)
    state.deallocate()
    parties.deinitialize()
    parties.deallocate()
    sleepers.deinitialize()
    sleepers.deallocate()
    head.deinitialize(count: 1)
    head.deallocate()
    tail.deinitialize(count: 1)
    tail.deallocate()
  }
}

private final class PhaserMachine: WaitQueueBlockingMachine, @unchecked Sendable {
  var events: [String] = []
  var waitEnds: [BlockingParkEnd] = []
  var waitParks: [WaitTicket] = []
  var wakes: [WaitWake] = []
  var onParkWait: ((PhaserMachine, WaitTicket) -> BlockingParkEnd)?

  func parkWait(_ ticket: WaitTicket, deadline: UInt64) -> BlockingParkEnd {
    events.append("park")
    waitParks.append(ticket)
    if let onParkWait { return onParkWait(self, ticket) }
    return waitEnds.isEmpty ? .woken : waitEnds.removeFirst()
  }

  func wakeWait(_ wake: WaitWake) {
    events.append("wake\(wake.thread)")
    wakes.append(wake)
  }
}

private final class PhaserArrivalResults: @unchecked Sendable {
  private let lock = NSLock()
  private var completed = 0
  private var queued = 0
  private var other = 0

  func record(_ result: PhaserArriveResult) {
    lock.lock()
    switch result {
    case .completed: completed += 1
    case .queued: queued += 1
    case .alreadyArrived, .full, .invalid: other += 1
    }
    lock.unlock()
  }

  func counts() -> (completed: Int, queued: Int, other: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (completed, queued, other)
  }
}

private final class PhaserBox<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value?

  func store(_ result: Value) {
    lock.lock()
    value = result
    lock.unlock()
  }

  func load() -> Value? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

final class DynamicPhaserTests: XCTestCase {
  func testUndersizedWaitStorageIsRefusedAndRegistrationCapacityIsExact() throws {
    XCTAssertNil(PhaserFixture(partyCapacity: 3, waiterCapacity: 1))
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), let second = fixture.registerParty() else {
      return XCTFail("fixed registration capacity was not admitted")
    }
    XCTAssertEqual(fixture.phaser.register(), .full)
    XCTAssertEqual(first.slot, 0)
    XCTAssertEqual(second.slot, 1)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 0, queued: 0, capacity: 2))
  }

  /// Batch registration admits the exact fixed free prefix as one generation
  /// edge. Capabilities are published in allocation order, all members join
  /// the same collecting generation and none has arrived merely by registering.
  func testRegisterBatchAdmitsExactPopulationInOrder() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    var published: [PhaserRegistration] = []
    published.reserveCapacity(3)

    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 3, publish: { published.append($0) }),
      .registered(count: 3))
    XCTAssertEqual(published.map(\.slot), [0, 1, 2])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 3, arrived: 0, queued: 0, capacity: 4))

    // The batch joined the same generation: one member's arrival is only one
    // numerator unit of a denominator of three and cannot complete it.
    guard case .queued = fixture.phaser.arrive(published[0], thread: 1, context: 101) else {
      return XCTFail("batch-registered arrival did not queue")
    }
    XCTAssertEqual(fixture.phaser.snapshot().generation, 0)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 3)
    XCTAssertEqual(fixture.phaser.snapshot().arrived, 1)
  }

  /// Batch refusal is atomic. Whether the count is zero or the free prefix is
  /// shorter than the batch, no callback runs and no registration becomes
  /// live — not even a prefix that would have fit on its own.
  func testRegisterBatchRefusalIsNonDestructive() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let existing = fixture.registerParty() else {
      return XCTFail("initial registration was not admitted")
    }
    var callbacks = 0

    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 0, publish: { _ in callbacks += 1 }),
      .invalid)
    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 2, publish: { _ in callbacks += 1 }),
      .full)
    XCTAssertEqual(callbacks, 0)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 1, arrived: 0, queued: 0, capacity: 2))

    // The one-member suffix that does fit remains available after the refused
    // batch, proving refusal did not consume or disturb the free chain.
    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 1, publish: { replacement in
        callbacks += 1
        XCTAssertNotEqual(replacement, existing)
      }),
      .registered(count: 1))
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 2)
  }

  /// Retirement reuses fixed slots through the same exact free-chain order in
  /// a later batch. Replacement capabilities differ from retired ones through
  /// their serials even when their diagnostic slot numbers repeat.
  func testRegisterBatchReusesRetiredSlotsInExactOrder() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    var initial: [PhaserRegistration] = []
    initial.reserveCapacity(3)
    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 3, publish: { initial.append($0) }),
      .registered(count: 3))

    XCTAssertEqual(fixture.phaser.deregister(initial[1]), .deregistered)
    var replacements: [PhaserRegistration] = []
    replacements.reserveCapacity(2)
    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 2, publish: { replacements.append($0) }),
      .registered(count: 2))

    // Initial admission consumed slots 0, 1 and 2, leaving 3 at the free head.
    // Retiring slot 1 pushed it ahead of 3, so the exact reuse order is 1, 3.
    XCTAssertEqual(replacements.map(\.slot), [1, 3])
    XCTAssertNotEqual(replacements[0], initial[1])
    XCTAssertEqual(fixture.phaser.snapshot().registered, 4)
  }

  /// The interrupt-safe batch keeps capability publication inside the same
  /// masked admission edge. The exact event order proves no capability is
  /// emitted before the mask or after the restore.
  func testRegisterBatchInterruptsPublishesInsideOneMaskPair() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 66
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.phaser.registerBatchInterrupts(
        count: 2, mask: mask, restore: restore,
        publish: { events.append("publish\($0.slot)") }),
      .registered(count: 2))
    XCTAssertEqual(events, ["mask", "publish0", "publish1", "restore:66"])
    XCTAssertEqual(fixture.phaser.snapshot().registered, 2)
  }

  /// Batch retirement removes exactly the input population in one edge. Every
  /// retired capability becomes stale while registrations outside the batch
  /// remain live in the same generation.
  func testDeregisterBatchRetiresExactPopulation() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    var registrations: [PhaserRegistration] = []
    registrations.reserveCapacity(4)
    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 4, publish: { registrations.append($0) }),
      .registered(count: 4))

    let retired = Array(registrations[0...1])
    let result = retired.withUnsafeBufferPointer {
      fixture.phaser.deregisterBatch($0)
    }
    XCTAssertEqual(result, .deregistered(count: 2))
    XCTAssertEqual(fixture.phaser.snapshot().registered, 2)
    XCTAssertEqual(fixture.phaser.deregister(retired[0]), .invalid)
    XCTAssertEqual(fixture.phaser.deregister(retired[1]), .invalid)
    XCTAssertEqual(fixture.phaser.deregister(registrations[2]), .deregistered)

    let empty: [PhaserRegistration] = []
    let emptyResult = empty.withUnsafeBufferPointer {
      fixture.phaser.deregisterBatch($0)
    }
    XCTAssertEqual(emptyResult, .invalid)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 1)
  }

  /// Stale and duplicate input indexes are exact refusal evidence. Both forms
  /// are atomic: even valid capabilities elsewhere in the input remain live,
  /// and duplicate-detection metadata is exactly retracted.
  func testDeregisterBatchInvalidAndDuplicateInputAreNonDestructive() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), let second = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    XCTAssertEqual(fixture.phaser.deregister(first), .deregistered)

    let staleInput = [first, second]
    let staleResult = staleInput.withUnsafeBufferPointer {
      fixture.phaser.deregisterBatch($0)
    }
    XCTAssertEqual(staleResult, .invalidRegistration(index: 0))
    XCTAssertEqual(fixture.phaser.snapshot().registered, 1)

    let duplicateInput = [second, second]
    let duplicateResult = duplicateInput.withUnsafeBufferPointer {
      fixture.phaser.deregisterBatch($0)
    }
    XCTAssertEqual(duplicateResult, .invalidRegistration(index: 1))
    XCTAssertEqual(fixture.phaser.snapshot().registered, 1)

    // Exact rollback after the duplicate leaves the valid capability live and
    // still retireable through the ordinary single edge.
    XCTAssertEqual(fixture.phaser.deregister(second), .completed(generation: 0, releases: 0))
    XCTAssertEqual(fixture.phaser.snapshot().registered, 0)
  }

  /// Batch retirement performs one post-batch denominator test rather than a
  /// generation test after every member. Repeated single retirements of this
  /// population would complete generation zero when the denominator first
  /// reaches the committed arrival count and then complete empty generation
  /// one when the final registration leaves; the atomic batch completes only
  /// generation zero once.
  func testDeregisterBatchCompletesOnlyOnePostBatchGeneration() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    var registrations: [PhaserRegistration] = []
    registrations.reserveCapacity(3)
    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 3, publish: { registrations.append($0) }),
      .registered(count: 3))
    guard case .queued = fixture.phaser.arrive(
      registrations[0], thread: 1, context: 101)
    else { return XCTFail("arrival did not queue") }

    var machine = PhaserMachine()
    let result = registrations.withUnsafeBufferPointer {
      fixture.phaser.deregisterBatchBlocking($0, machine: &machine)
    }
    XCTAssertEqual(result, .completed(generation: 0, releases: 1))
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(machine.wakes.map(\.context), [101])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 3))

    // The empty successor generation did not also complete inside the batch.
    // A replacement registration joins generation one, not a later generation.
    guard case .registered(let replacement) = fixture.phaser.register() else {
      return XCTFail("replacement registration failed")
    }
    XCTAssertEqual(fixture.phaser.snapshot().generation, 1)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 1)
    XCTAssertEqual(fixture.phaser.deregister(replacement), .completed(generation: 1, releases: 0))
  }

  /// The interrupt-safe retirement batch keeps validation, retirement, the
  /// one generation-completion edge and release publication inside a single
  /// exact mask/restore pair.
  func testDeregisterBatchInterruptsPublishesInsideOneMaskPair() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    var registrations: [PhaserRegistration] = []
    registrations.reserveCapacity(2)
    XCTAssertEqual(
      fixture.phaser.registerBatch(count: 2, publish: { registrations.append($0) }),
      .registered(count: 2))
    guard case .queued = fixture.phaser.arrive(
      registrations[0], thread: 1, context: 101)
    else { return XCTFail("arrival did not queue") }

    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 66
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result = registrations.withUnsafeBufferPointer {
      fixture.phaser.deregisterBatchInterrupts(
        $0, mask: mask, restore: restore,
        release: { events.append("release\($0.thread)") })
    }
    XCTAssertEqual(result, .completed(generation: 0, releases: 1))
    XCTAssertEqual(events, ["mask", "release1", "restore:66"])
  }

  /// A scoped registration batch publishes exact capabilities into
  /// caller-pinned uninitialized output storage, keeps all of them live for
  /// the body and atomically retires the complete population before return.
  func testScopedRegistrationBatchAdmitsAndRetiresExactPopulation() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    var machine = PhaserMachine()
    let storage = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    defer { storage.deallocate() }
    var retired: [PhaserRegistration] = []

    let result: BlockingScopedPhaserRegistrationBatchResult<Int> =
      fixture.phaser.withRegistrationBatchBlocking(storage, machine: &machine) { live in
        XCTAssertEqual(live.count, 2)
        XCTAssertEqual(live.map(\.slot), [0, 1])
        XCTAssertEqual(fixture.phaser.snapshot().registered, 2)
        retired.append(live[0])
        retired.append(live[1])
        return 41
      }
    guard case .completed(let value) = result else {
      return XCTFail("scoped registration batch was not admitted")
    }
    XCTAssertEqual(value, 41)

    // Retirement of the complete batch performs one post-batch denominator
    // test. With no committed arrivals this is the ordinary empty-generation
    // completion edge, so generation zero advances exactly once.
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 3))
    XCTAssertEqual(retired.count, 2)
    for registration in retired {
      XCTAssertEqual(fixture.phaser.deregister(registration), .invalid)
    }
  }

  /// Throwing machine work still retires the complete admitted batch. The
  /// error is the body's exact error rather than synchronization evidence.
  func testScopedRegistrationBatchRetiresAcrossThrow() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    var machine = PhaserMachine()
    let storage = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    defer { storage.deallocate() }
    var escaped: [PhaserRegistration] = []

    do {
      let result: BlockingScopedPhaserRegistrationBatchResult<Int> =
        try fixture.phaser.withRegistrationBatchBlocking(storage, machine: &machine) { live in
          escaped.append(live[0])
          escaped.append(live[1])
          XCTAssertEqual(fixture.phaser.snapshot().registered, 2)
          throw ScopedPhaserFailure()
        }
      XCTFail("scoped registration batch unexpectedly returned")
      _ = consume result
    } catch is ScopedPhaserFailure {
      // Expected.
    }

    XCTAssertEqual(fixture.phaser.snapshot().registered, 0)
    XCTAssertEqual(fixture.phaser.snapshot().generation, 1)
    XCTAssertEqual(escaped.count, 2)
    for registration in escaped {
      XCTAssertEqual(fixture.phaser.deregister(registration), .invalid)
    }
  }

  /// Capacity refusal and empty output storage are exact admission evidence.
  /// Neither case runs the body nor leaves a partial population behind.
  func testScopedRegistrationBatchRefusalRunsNoBodyAndAdmitsNothing() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 1, waiterCapacity: 1))
    var machine = PhaserMachine()
    var bodyRuns = 0

    let fullStorage = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    defer { fullStorage.deallocate() }
    let full: BlockingScopedPhaserRegistrationBatchResult<Int> =
      fixture.phaser.withRegistrationBatchBlocking(fullStorage, machine: &machine) { _ in
        bodyRuns += 1
        return 1
      }
    guard case .full = full else { return XCTFail("oversized batch was not refused as full") }

    let emptyStorage = UnsafeMutableBufferPointer<PhaserRegistration>(start: nil, count: 0)
    let empty: BlockingScopedPhaserRegistrationBatchResult<Int> =
      fixture.phaser.withRegistrationBatchBlocking(emptyStorage, machine: &machine) { _ in
        bodyRuns += 1
        return 2
      }
    guard case .invalid = empty else { return XCTFail("empty batch storage was not invalid") }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 0)
    XCTAssertEqual(fixture.phaser.snapshot().generation, 0)
  }

  /// Arrive-and-leave applies to every member of the scoped batch. Their
  /// committed arrivals remain in the numerator while the atomic retirement
  /// reduces the denominator once; the resulting generation completion is
  /// forwarded through the scheduler machine in exact FIFO order.
  func testScopedRegistrationBatchArriveAndLeaveCompletionUsesBatchEdge() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    guard let permanentWaiting = fixture.registerParty(), fixture.registerParty() != nil else {
      return XCTFail("permanent registrations were not admitted")
    }
    guard case .queued = fixture.phaser.arrive(permanentWaiting, thread: 1, context: 101) else {
      return XCTFail("permanent arrival did not queue")
    }

    var machine = PhaserMachine()
    let storage = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    defer { storage.deallocate() }
    let result: BlockingScopedPhaserRegistrationBatchResult<Int> =
      fixture.phaser.withRegistrationBatchBlocking(storage, machine: &machine) { live in
        guard case .queued = fixture.phaser.arrive(live[0], thread: 2, context: 102),
          case .queued = fixture.phaser.arrive(live[1], thread: 3, context: 103)
        else {
          XCTFail("scoped batch arrivals did not queue")
          return 0
        }
        XCTAssertEqual(fixture.phaser.snapshot().registered, 4)
        XCTAssertEqual(fixture.phaser.snapshot().arrived, 3)
        return 7
      }
    guard case .completed(let value) = result else {
      return XCTFail("scoped registration batch was not admitted")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2, 3])
    XCTAssertEqual(machine.wakes.map(\.context), [101, 102, 103])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 2, arrived: 0, queued: 0, capacity: 4))
  }

  /// Interrupt-safe scoped batches have two disjoint masked primitive edges:
  /// atomic admission and atomic retirement. The body remains outside both.
  func testScopedRegistrationBatchInterruptsMaskOnlyPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 1, waiterCapacity: 1))
    var machine = PhaserMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 88
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let storage = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 1)
    defer { storage.deallocate() }
    let result: BlockingScopedPhaserRegistrationBatchResult<Int> =
      fixture.phaser.withRegistrationBatchBlockingInterrupts(
        storage, machine: &machine, mask: mask, restore: restore
      ) { live in
        XCTAssertEqual(live.count, 1)
        events.append("body")
        return 9
      }
    guard case .completed(let value) = result else {
      return XCTFail("interrupt scoped registration batch was not admitted")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, ["mask", "restore:88", "body", "mask", "restore:88"])
  }

  func testDuplicateAndInvalidArrivalsDoNotChangeAccounting() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3))
    guard let first = fixture.registerParty(), let second = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    XCTAssertEqual(fixture.phaser.arrive(first, thread: 0, context: 10), .invalid)
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    XCTAssertEqual(fixture.phaser.arrive(first, thread: 9, context: 109), .alreadyArrived)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 1, queued: 1, capacity: 3))

    XCTAssertEqual(
      fixture.phaser.deregister(second),
      .completed(generation: 0, releases: 1))
    XCTAssertEqual(fixture.phaser.arrive(second, thread: 2, context: 102), .invalid)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 1, arrived: 0, queued: 0, capacity: 3))
  }

  func testCompletionReleasesExactFifoBatchAndRegistrationsReenterSuccessorGeneration() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    var registrations: [PhaserRegistration] = []
    for _ in 0..<4 {
      guard let registration = fixture.registerParty() else {
        return XCTFail("registration was not admitted")
      }
      registrations.append(registration)
    }
    for index in 0..<3 {
      guard case .queued = fixture.phaser.arrive(
        registrations[index], thread: UInt64(index + 1), context: UInt64(101 + index))
      else { return XCTFail("arrival \(index) did not queue") }
    }
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 4, arrived: 3, queued: 3, capacity: 4))

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.phaser.arrive(
        registrations[3], thread: 4, context: 104, release: { wakes.append($0) }),
      .completed(generation: 0, releases: 3))
    XCTAssertEqual(wakes.map(\.thread), [1, 2, 3])
    XCTAssertEqual(wakes.map(\.context), [101, 102, 103])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 4, arrived: 0, queued: 0, capacity: 4))

    guard case .queued = fixture.phaser.arrive(registrations[0], thread: 5, context: 105) else {
      return XCTFail("registration did not re-enter successor generation")
    }
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 4, arrived: 1, queued: 1, capacity: 4))
  }

  func testWinningCancellationRetractsArrivalAndCompletionWinsLateCancellation() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), let second = fixture.registerParty(),
      let third = fixture.registerParty()
    else { return XCTFail("registrations were not admitted") }

    guard case .queued(let cancelled) = fixture.phaser.arrive(first, thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    XCTAssertTrue(fixture.phaser.cancel(cancelled))
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 3, arrived: 0, queued: 0, capacity: 3))

    guard case .queued(let completedTicket) = fixture.phaser.arrive(first, thread: 1, context: 101) else {
      return XCTFail("cancelled arrival could not be retried")
    }
    guard case .queued = fixture.phaser.arrive(second, thread: 2, context: 102) else {
      return XCTFail("second arrival did not queue")
    }
    XCTAssertEqual(
      fixture.phaser.arrive(third, thread: 3, context: 103),
      .completed(generation: 0, releases: 2))
    XCTAssertFalse(fixture.phaser.cancel(completedTicket))
    XCTAssertFalse(fixture.phaser.cancel(cancelled))
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 3, arrived: 0, queued: 0, capacity: 3))
  }

  func testDeregisteringMissingPartyCompletesGenerationAndStaleRegistrationCannotReuse() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let arrivedParty = fixture.registerParty(), let missing = fixture.registerParty(),
      let final = fixture.registerParty()
    else { return XCTFail("registrations were not admitted") }

    guard case .queued = fixture.phaser.arrive(arrivedParty, thread: 1, context: 101) else {
      return XCTFail("first arrival did not queue")
    }
    guard case .queued = fixture.phaser.arrive(final, thread: 3, context: 103) else {
      return XCTFail("second arrival did not queue")
    }

    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.phaser.deregister(missing, release: { wakes.append($0) }),
      .completed(generation: 0, releases: 2))
    XCTAssertEqual(wakes.map(\.thread), [1, 3])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 2, arrived: 0, queued: 0, capacity: 3))
    XCTAssertEqual(fixture.phaser.deregister(missing), .invalid)
    XCTAssertEqual(fixture.phaser.arrive(missing, thread: 2, context: 102), .invalid)

    guard case .registered(let replacement) = fixture.phaser.register() else {
      return XCTFail("retired registration slot was not reusable")
    }
    XCTAssertEqual(replacement.slot, missing.slot)
    XCTAssertEqual(fixture.phaser.arrive(missing, thread: 2, context: 102), .invalid)
    guard case .queued = fixture.phaser.arrive(replacement, thread: 4, context: 104) else {
      return XCTFail("replacement registration did not arrive")
    }
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 3, arrived: 1, queued: 1, capacity: 3))
  }

  func testPredecessorCancellationDoesNotRetractReplacementRegistration() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), let second = fixture.registerParty(),
      let third = fixture.registerParty()
    else { return XCTFail("registrations were not admitted") }

    guard case .queued(let predecessorTicket) = fixture.phaser.arrive(
      first, thread: 1, context: 101)
    else { return XCTFail("predecessor arrival did not queue") }
    XCTAssertEqual(fixture.phaser.deregister(first), .deregistered)
    guard case .registered(let replacement) = fixture.phaser.register() else {
      return XCTFail("retired slot was not replaced in the same generation")
    }
    XCTAssertEqual(replacement.slot, first.slot)

    guard case .queued = fixture.phaser.arrive(replacement, thread: 4, context: 104) else {
      return XCTFail("replacement registration did not queue its own arrival")
    }
    XCTAssertTrue(fixture.phaser.cancel(predecessorTicket))
    XCTAssertEqual(
      fixture.phaser.arrive(replacement, thread: 4, context: 104), .alreadyArrived)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 3, arrived: 1, queued: 1, capacity: 3))

    guard case .queued = fixture.phaser.arrive(second, thread: 2, context: 102) else {
      return XCTFail("second live registration did not queue")
    }
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.phaser.arrive(third, thread: 3, context: 103, release: { wakes.append($0) }),
      .completed(generation: 0, releases: 2))
    XCTAssertEqual(wakes.map(\.thread), [4, 2])
  }

  func testArrivedPartyCanDeregisterWithoutErasingCommittedArrival() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), let second = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101) else {
      return XCTFail("arrival did not queue")
    }
    var wakes: [WaitWake] = []
    XCTAssertEqual(
      fixture.phaser.deregister(first, release: { wakes.append($0) }),
      .completed(generation: 0, releases: 1))
    XCTAssertEqual(wakes.map(\.thread), [1])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 1, arrived: 0, queued: 0, capacity: 2))
    XCTAssertEqual(
      fixture.phaser.arrive(second, thread: 2, context: 102),
      .completed(generation: 1, releases: 0))
  }

  func testRetiringFinalUnarrivedPartyCompletesEmptyGeneration() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 1, waiterCapacity: 1))
    guard let only = fixture.registerParty() else {
      return XCTFail("registration was not admitted")
    }
    XCTAssertEqual(fixture.phaser.deregister(only), .completed(generation: 0, releases: 0))
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 1))
  }

  func testInterruptFormsMaskExactlyTheOuterCompositionEdges() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 91
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    guard case .registered(let first) = fixture.phaser.registerInterrupts(
      mask: mask, restore: restore)
    else { return XCTFail("masked registration was not admitted") }
    guard case .registered(let second) = fixture.phaser.register() else {
      return XCTFail("unmasked registration was not admitted")
    }
    guard case .queued(let ticket) = fixture.phaser.arriveInterrupts(
      first, thread: 1, context: 101, mask: mask, restore: restore)
    else { return XCTFail("masked arrival did not queue") }
    XCTAssertEqual(
      fixture.phaser.arriveInterrupts(
        second, thread: 2, context: 102, mask: mask, restore: restore),
      .completed(generation: 0, releases: 1))
    XCTAssertFalse(fixture.phaser.cancelInterrupts(ticket, mask: mask, restore: restore))
    XCTAssertEqual(
      fixture.phaser.snapshotInterrupts(mask: mask, restore: restore),
      KernelPhaserSnapshot(generation: 1, registered: 2, arrived: 0, queued: 0, capacity: 2))
    XCTAssertEqual(events, [
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
      "mask", "restore:91",
    ])
  }

  func testBlockingTimeoutAndCancellationRetractArrivals() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), fixture.registerParty() != nil else {
      return XCTFail("registrations were not admitted")
    }
    var machine = PhaserMachine()
    machine.waitEnds = [.timeout]
    XCTAssertEqual(
      fixture.phaser.arriveBlocking(
        first, thread: 1, context: 101, deadline: 44, machine: &machine),
      .timeout)
    XCTAssertEqual(machine.waitParks.count, 1)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 0, queued: 0, capacity: 2))

    machine.waitEnds = [.cancelled]
    XCTAssertEqual(
      fixture.phaser.arriveBlocking(first, thread: 1, context: 101, machine: &machine),
      .cancelled)
    XCTAssertEqual(machine.waitParks.count, 2)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 0, queued: 0, capacity: 2))
  }

  func testBlockingCompletionBeforeTimeoutIsReleaseAndWakeIsForwarded() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), let second = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    var machine = PhaserMachine()
    machine.onParkWait = { machine, _ in
      var releases: [WaitWake] = []
      XCTAssertEqual(
        fixture.phaser.arrive(second, thread: 2, context: 102, release: { releases.append($0) }),
        .completed(generation: 0, releases: 1))
      for release in releases { machine.wakeWait(release) }
      return .timeout
    }
    XCTAssertEqual(
      fixture.phaser.arriveBlocking(
        first, thread: 1, context: 101, deadline: 44, machine: &machine),
      .released)
    XCTAssertEqual(machine.wakes.count, 1)
    XCTAssertEqual(machine.wakes[0].thread, 1)
    XCTAssertEqual(machine.wakes[0].context, 101)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 2, arrived: 0, queued: 0, capacity: 2))
  }

  func testBlockingInterruptTimeoutMasksAdmissionAndCancellationButNotPark() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), fixture.registerParty() != nil else {
      return XCTFail("registrations were not admitted")
    }
    var machine = PhaserMachine()
    machine.waitEnds = [.timeout]
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    XCTAssertEqual(
      fixture.phaser.arriveBlockingInterrupts(
        first, thread: 1, context: 101, deadline: 44, machine: &machine,
        mask: mask, restore: restore),
      .timeout)
    XCTAssertEqual(machine.events, ["park"])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 0, queued: 0, capacity: 2))
    XCTAssertEqual(events, [
      "mask", "restore:55",
      "mask", "restore:55",
    ])
  }

  func testDeregisterBlockingForwardsFifoReleaseEvidence() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), let missing = fixture.registerParty(),
      let third = fixture.registerParty()
    else { return XCTFail("registrations were not admitted") }
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101),
      case .queued = fixture.phaser.arrive(third, thread: 3, context: 103)
    else { return XCTFail("arrivals did not queue") }
    var machine = PhaserMachine()
    XCTAssertEqual(
      fixture.phaser.deregisterBlocking(missing, machine: &machine),
      .completed(generation: 0, releases: 2))
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 3])
    XCTAssertEqual(machine.wakes.map(\.context), [101, 103])
  }

  func testConcurrentArrivalsCommitExactlyOneCompletionAtScale() throws {
    let count = 128
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: count, waiterCapacity: count - 1))
    var registrations: [PhaserRegistration] = []
    for _ in 0..<count {
      guard let registration = fixture.registerParty() else {
        return XCTFail("scale registration was not admitted")
      }
      registrations.append(registration)
    }
    let results = PhaserArrivalResults()
    let arrivalRegistrations = registrations
    DispatchQueue.concurrentPerform(iterations: count) { index in
      let thread = UInt64(index + 1)
      results.record(fixture.phaser.arrive(
        arrivalRegistrations[index], thread: thread, context: 1_000 + thread))
    }
    let counts = results.counts()
    XCTAssertEqual(counts.completed, 1)
    XCTAssertEqual(counts.queued, count - 1)
    XCTAssertEqual(counts.other, 0)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(
        generation: 1, registered: UInt64(count), arrived: 0, queued: 0, capacity: count))
  }

  func testFixedStorageTurnoverAcrossManyGenerationsAtScale() throws {
    let count = 65
    let generations = 64
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: count, waiterCapacity: count - 1))
    var registrations: [PhaserRegistration] = []
    for _ in 0..<count {
      guard let registration = fixture.registerParty() else {
        return XCTFail("scale registration was not admitted")
      }
      registrations.append(registration)
    }
    for generation in UInt64(0)..<UInt64(generations) {
      for index in 0..<(count - 1) {
        let thread = UInt64(index + 1)
        guard case .queued = fixture.phaser.arrive(
          registrations[index], thread: thread, context: 10_000 + thread)
        else { return XCTFail("generation \(generation) arrival \(index) did not queue") }
      }
      var wakes: [WaitWake] = []
      XCTAssertEqual(
        fixture.phaser.arrive(
          registrations[count - 1], thread: UInt64(count), context: 20_000,
          release: { wakes.append($0) }),
        .completed(generation: generation, releases: UInt32(count - 1)))
      XCTAssertEqual(wakes.count, count - 1)
      XCTAssertEqual(wakes.map(\.thread), (1..<count).map { UInt64($0) })
      XCTAssertEqual(
        fixture.phaser.snapshot(),
        KernelPhaserSnapshot(
          generation: generation + 1, registered: UInt64(count), arrived: 0,
          queued: 0, capacity: count))
    }
  }

  /// Compare a deterministic hostile operation stream against an independent
  /// registration-instance model. Instances rather than slots are the parity
  /// key because a registration retired after arriving may be replaced in the
  /// same generation, and the replacement is a distinct accountable party.
  func testRegistrationArrivalAndCancellationParityWithIndependentModel() throws {
    enum ModelArrival {
      case completed(generation: UInt64, releases: Int)
      case queued
      case alreadyArrived
      case invalid
    }
    enum ModelDeregistration {
      case completed(generation: UInt64, releases: Int)
      case deregistered
      case invalid
    }
    struct Model {
      var generation: UInt64 = 0
      var live: [Int: Int] = [:]
      var nextInstance = 0
      var arrived: Set<Int> = []
      var queued: Set<Int> = []

      mutating func register(slot: Int) -> Int {
        nextInstance += 1
        live[slot] = nextInstance
        return nextInstance
      }

      mutating func arrive(slot: Int) -> ModelArrival {
        guard let instance = live[slot] else { return .invalid }
        guard !arrived.contains(instance) else { return .alreadyArrived }
        arrived.insert(instance)
        if arrived.count == live.count {
          let completed = generation
          let releases = queued.count
          generation += 1
          arrived.removeAll()
          queued.removeAll()
          return .completed(generation: completed, releases: releases)
        }
        queued.insert(instance)
        return .queued
      }

      mutating func deregister(slot: Int) -> ModelDeregistration {
        guard live.removeValue(forKey: slot) != nil else { return .invalid }
        if arrived.count >= live.count {
          let completed = generation
          let releases = queued.count
          generation += 1
          arrived.removeAll()
          queued.removeAll()
          return .completed(generation: completed, releases: releases)
        }
        return .deregistered
      }

      mutating func cancel(instance: Int) -> Bool {
        guard queued.remove(instance) != nil else { return false }
        arrived.remove(instance)
        return true
      }
    }

    let capacity = 9
    let fixture = try XCTUnwrap(PhaserFixture(
      partyCapacity: capacity, waiterCapacity: capacity - 1))
    var model = Model()
    var registrations: [Int: PhaserRegistration] = [:]
    var registrationInstances: [Int: Int] = [:]
    var tickets: [Int: PhaserTicket] = [:]
    var seed: UInt64 = 0x9E37_79B9_7F4A_7C15

    func random(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1
      return Int((seed >> 32) % UInt64(bound))
    }
    func checkSnapshot() {
      XCTAssertEqual(
        fixture.phaser.snapshot(),
        KernelPhaserSnapshot(
          generation: model.generation,
          registered: UInt64(model.live.count),
          arrived: UInt64(model.arrived.count),
          queued: model.queued.count,
          capacity: capacity))
    }

    for step in 0..<240 {
      let liveSlots = model.live.keys.sorted()
      let emptySlots = (0..<capacity).filter { model.live[$0] == nil }
      let choice = random(100)
      if (choice < 25 || liveSlots.isEmpty) && !emptySlots.isEmpty {
        guard case .registered(let registration) = fixture.phaser.register() else {
          return XCTFail("parity step \(step): registration was refused")
        }
        let slot = registration.slot
        guard model.live[slot] == nil else {
          return XCTFail("parity step \(step): phaser reused a live registration slot")
        }
        let instance = model.register(slot: slot)
        registrations[slot] = registration
        registrationInstances[slot] = instance
      } else if choice < 68 && !liveSlots.isEmpty {
        let slot = liveSlots[random(liveSlots.count)]
        guard let registration = registrations[slot], let instance = registrationInstances[slot]
        else { return XCTFail("parity step \(step): missing registration evidence") }
        let expected = model.arrive(slot: slot)
        let actual = fixture.phaser.arrive(
          registration, thread: UInt64(slot + 1), context: UInt64(500 + step))
        switch (expected, actual) {
        case (.queued, .queued(let ticket)):
          tickets[instance] = ticket
        case (
          .completed(generation: let expectedGeneration, releases: let expectedReleases),
          .completed(generation: let actualGeneration, releases: let actualReleases)
        ):
          XCTAssertEqual(actualGeneration, expectedGeneration)
          XCTAssertEqual(Int(actualReleases), expectedReleases)
          tickets.removeAll()
        case (.alreadyArrived, .alreadyArrived), (.invalid, .invalid):
          break
        default:
          return XCTFail("parity step \(step): arrival outcomes diverged: \(expected) vs \(actual)")
        }
      } else if choice < 86 && !liveSlots.isEmpty {
        let slot = liveSlots[random(liveSlots.count)]
        guard let registration = registrations[slot] else {
          return XCTFail("parity step \(step): missing registration")
        }
        let expected = model.deregister(slot: slot)
        let actual = fixture.phaser.deregister(registration)
        registrations.removeValue(forKey: slot)
        registrationInstances.removeValue(forKey: slot)
        switch (expected, actual) {
        case (.deregistered, .deregistered), (.invalid, .invalid):
          break
        case (
          .completed(generation: let expectedGeneration, releases: let expectedReleases),
          .completed(generation: let actualGeneration, releases: let actualReleases)
        ):
          XCTAssertEqual(actualGeneration, expectedGeneration)
          XCTAssertEqual(Int(actualReleases), expectedReleases)
          tickets.removeAll()
        default:
          return XCTFail("parity step \(step): deregistration outcomes diverged")
        }
      } else if !tickets.isEmpty {
        let instances = tickets.keys.sorted()
        let instance = instances[random(instances.count)]
        guard let ticket = tickets[instance] else {
          return XCTFail("parity step \(step): missing ticket")
        }
        XCTAssertEqual(model.cancel(instance: instance), fixture.phaser.cancel(ticket))
        tickets.removeValue(forKey: instance)
      }
      checkSnapshot()
    }

    XCTAssertGreaterThan(model.generation, 0)
    XCTAssertGreaterThan(model.nextInstance, capacity)
  }

  /// The caller-shaped pause belongs to the short outer generation gate, not
  /// to phase waiting. Completion's release publication is inside that gate,
  /// so contenders started there can enter only through the shaped spinlock
  /// retry. One exact edge covers registration, successor arrival and stale
  /// cancellation while phase waiting itself remains scheduler parking.
  func testStateGatePauseShapesRegistrationArrivalAndCancellationContentionOnly() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    var fastRegisterPauses = 0
    guard case .registered(let first) = fixture.phaser.register(
      pause: { fastRegisterPauses += 1 })
    else { return XCTFail("first registration was not admitted") }
    guard case .registered(let second) = fixture.phaser.register() else {
      return XCTFail("second registration was not admitted")
    }
    XCTAssertEqual(fastRegisterPauses, 0)

    var fastArrivePauses = 0
    guard case .queued(let completedTicket) = fixture.phaser.arrive(
      pause: { fastArrivePauses += 1 },
      first, thread: 1, context: 101)
    else { return XCTFail("first arrival did not queue") }
    XCTAssertEqual(fastArrivePauses, 0)

    let registerPauses = Atomic<Int>(0)
    let arrivePauses = Atomic<Int>(0)
    let cancelPauses = Atomic<Int>(0)
    let registerResult = PhaserBox<PhaserRegisterResult>()
    let arriveResult = PhaserBox<PhaserArriveResult>()
    let cancelResult = PhaserBox<Bool>()
    let registrar = Thread {
      registerResult.store(fixture.phaser.register(
        pause: { registerPauses.wrappingAdd(1, ordering: .relaxed) }))
    }
    let arriver = Thread {
      arriveResult.store(fixture.phaser.arrive(
        pause: { arrivePauses.wrappingAdd(1, ordering: .relaxed) },
        second, thread: 3, context: 103))
    }
    let canceller = Thread {
      cancelResult.store(fixture.phaser.cancel(
        pause: { cancelPauses.wrappingAdd(1, ordering: .relaxed) },
        completedTicket))
    }
    var observedRegisterPauseInsideGate = false
    var observedArrivePauseInsideGate = false
    var observedCancelPauseInsideGate = false

    guard case .completed(generation: 0, releases: 1) = fixture.phaser.arrive(
      second, thread: 2, context: 102,
      release: { _ in
        registrar.start()
        arriver.start()
        canceller.start()
        var spins = 0
        while (registerPauses.load(ordering: .relaxed) == 0
          || arrivePauses.load(ordering: .relaxed) == 0
          || cancelPauses.load(ordering: .relaxed) == 0), spins < 200_000_000
        {
          spins += 1
        }
        observedRegisterPauseInsideGate = registerPauses.load(ordering: .relaxed) != 0
        observedArrivePauseInsideGate = arrivePauses.load(ordering: .relaxed) != 0
        observedCancelPauseInsideGate = cancelPauses.load(ordering: .relaxed) != 0
      })
    else { return XCTFail("second arrival did not complete the generation") }
    while !registrar.isFinished || !arriver.isFinished || !canceller.isFinished {
      Thread.sleep(forTimeInterval: 0.001)
    }

    XCTAssertTrue(observedRegisterPauseInsideGate)
    XCTAssertTrue(observedArrivePauseInsideGate)
    XCTAssertTrue(observedCancelPauseInsideGate)
    XCTAssertGreaterThan(registerPauses.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(arrivePauses.load(ordering: .relaxed), 0)
    XCTAssertGreaterThan(cancelPauses.load(ordering: .relaxed), 0)
    guard case .registered = try XCTUnwrap(registerResult.load()) else {
      return XCTFail("gate contender did not register the remaining fixed slot")
    }
    guard case .queued(let successor) = try XCTUnwrap(arriveResult.load()) else {
      return XCTFail("gate contender did not enter the successor generation")
    }
    XCTAssertEqual(try XCTUnwrap(cancelResult.load()), false)
    XCTAssertTrue(fixture.phaser.cancel(successor))
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(
        generation: 1, registered: 3, arrived: 0, queued: 0, capacity: 3))
  }

  /// A scoped registration runs its body exactly once while the exact
  /// capability is live and retires that registration across normal or
  /// throwing return. Retiring the only registration completes the empty
  /// generation, so repeated scopes also prove that the fixed slot and its
  /// replacement serial remain reusable rather than stranded.
  func testScopedRegistrationReturnsValueAndRetiresAcrossThrow() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    var machine = PhaserMachine()
    var escaped: PhaserRegistration?

    let result: BlockingScopedPhaserRegistrationResult<Int> =
      fixture.phaser.withRegistrationBlocking(machine: &machine) { registration in
        escaped = registration
        XCTAssertEqual(
          fixture.phaser.snapshot(),
          KernelPhaserSnapshot(
            generation: 0, registered: 1, arrived: 0, queued: 0, capacity: 2))
        return registration.slot + 31
      }
    switch consume result {
    case .completed(let value):
      XCTAssertEqual(value, 31)
    default:
      XCTFail("uncontended scoped registration did not complete")
    }
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(
        generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 2))
    XCTAssertTrue(machine.wakes.isEmpty)
    let stale = try XCTUnwrap(escaped)
    XCTAssertEqual(fixture.phaser.arrive(stale, thread: 9, context: 109), .invalid)

    var bodyRuns = 0
    do {
      let throwing: BlockingScopedPhaserRegistrationResult<Int> =
        try fixture.phaser.withRegistrationBlocking(machine: &machine) { registration in
          bodyRuns += 1
          XCTAssertEqual(registration.slot, stale.slot)
          throw ScopedPhaserFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped registration body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPhaserFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(
        generation: 2, registered: 0, arrived: 0, queued: 0, capacity: 2))
    XCTAssertTrue(machine.wakes.isEmpty)
  }

  /// Scoped refusal is the primitive's exact registration evidence. Full
  /// fixed registration storage never runs the body and changes neither the
  /// live population nor the generation.
  func testScopedRegistrationFullRunsNoBodyAndRegistersNothing() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 1, waiterCapacity: 1))
    guard fixture.registerParty() != nil else {
      return XCTFail("fixed registration capacity was not admitted")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0

    let result: BlockingScopedPhaserRegistrationResult<Int> =
      fixture.phaser.withRegistrationBlocking(machine: &machine) { _ in
        bodyRuns += 1
        return 1
      }
    guard case .full = consume result else {
      return XCTFail("fixed-capacity refusal was not preserved")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(
        generation: 0, registered: 1, arrived: 0, queued: 0, capacity: 1))
  }

  /// The deferred retirement is an ordinary generation-accounting edge. A
  /// scoped party that arrives inside its body remains counted as it leaves;
  /// when that arrive-and-leave reaches the reduced denominator, the exact
  /// FIFO release batch is forwarded to the scheduler machine before the
  /// scoped result escapes.
  func testScopedRegistrationArriveAndLeaveReleasesGenerationThroughMachine() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    guard let first = fixture.registerParty(), let second = fixture.registerParty(),
      fixture.registerParty() != nil
    else { return XCTFail("registrations were not admitted") }
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101),
      case .queued = fixture.phaser.arrive(second, thread: 2, context: 102)
    else { return XCTFail("initial arrivals did not queue") }
    var machine = PhaserMachine()

    let result: BlockingScopedPhaserRegistrationResult<Int> =
      fixture.phaser.withRegistrationBlocking(machine: &machine) { registration in
        guard case .queued = fixture.phaser.arrive(
          registration, thread: 4, context: 104)
        else {
          XCTFail("scoped registration did not commit its arrival")
          return 0
        }
        XCTAssertEqual(
          fixture.phaser.snapshot(),
          KernelPhaserSnapshot(
            generation: 0, registered: 4, arrived: 3, queued: 3, capacity: 4))
        return 5
      }
    guard case .completed(let value) = consume result else {
      return XCTFail("scoped registration did not complete")
    }
    XCTAssertEqual(value, 5)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2, 4])
    XCTAssertEqual(machine.wakes.map(\.context), [101, 102, 104])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(
        generation: 1, registered: 3, arrived: 0, queued: 0, capacity: 4))
  }

  /// The interrupt-safe scoped form masks exactly registration admission and
  /// deferred retirement. The body runs outside every architecture-masked
  /// interval even though it receives the live registration capability.
  func testScopedRegistrationInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    var machine = PhaserMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 77
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedPhaserRegistrationResult<Int> =
      fixture.phaser.withRegistrationBlockingInterrupts(
        machine: &machine, mask: mask, restore: restore
      ) { _ in
        events.append("body")
        XCTAssertEqual(events, ["mask", "restore:77", "body"])
        return 9
      }
    guard case .completed(let value) = consume result else {
      return XCTFail("scoped registration did not complete")
    }
    XCTAssertEqual(value, 9)
    XCTAssertEqual(events, [
      "mask", "restore:77",
      "body",
      "mask", "restore:77",
    ])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(
        generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 2))
  }

  /// A scoped arrival runs its body once outside every gate and then
  /// performs exactly one ordinary blocking arrival. When that arrival is
  /// the final one of the generation, the exact FIFO release batch is
  /// forwarded to the scheduler machine before the scoped result pairs the
  /// body value with release evidence.
  func testScopedArrivalCompletesGenerationAndForwardsReleases() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), let second = fixture.registerParty(),
      let third = fixture.registerParty()
    else { return XCTFail("registrations were not admitted") }
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101),
      case .queued = fixture.phaser.arrive(second, thread: 2, context: 102)
    else { return XCTFail("initial arrivals did not queue") }
    var machine = PhaserMachine()
    var bodyRuns = 0

    let result: BlockingScopedPhaserArrivalResult<Int> =
      fixture.phaser.withArrivalBlocking(
        third, thread: 3, context: 103, machine: &machine
      ) {
        bodyRuns += 1
        XCTAssertEqual(
          fixture.phaser.snapshot(),
          KernelPhaserSnapshot(
            generation: 0, registered: 3, arrived: 2, queued: 2, capacity: 3))
        return 41
      }
    guard case .released(let value) = consume result else {
      return XCTFail("completing scoped arrival was not released")
    }
    XCTAssertEqual(value, 41)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2])
    XCTAssertEqual(machine.wakes.map(\.context), [101, 102])
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 3, arrived: 0, queued: 0, capacity: 3))
  }

  /// Timeout of a scoped arrival retracts the exact committed arrival after
  /// the body has already run, so the body value survives paired with
  /// retraction evidence. The retraction also clears the duplicate-arrival
  /// mark of the still-live registration, allowing an explicit retry of the
  /// same generation.
  func testScopedArrivalTimeoutCarriesResultAndRetracts() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), fixture.registerParty() != nil else {
      return XCTFail("registrations were not admitted")
    }
    var machine = PhaserMachine()
    machine.waitEnds = [.timeout]
    var bodyRuns = 0

    let result: BlockingScopedPhaserArrivalResult<Int> =
      fixture.phaser.withArrivalBlocking(
        first, thread: 1, context: 101, deadline: 44, machine: &machine
      ) {
        bodyRuns += 1
        return 7
      }
    guard case .timeout(let value) = consume result else {
      return XCTFail("timed-out scoped arrival did not carry its result")
    }
    XCTAssertEqual(value, 7)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.events, ["park"])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 0, queued: 0, capacity: 2))

    // The retraction cleared the duplicate mark: the same registration can
    // commit a fresh arrival in the same generation.
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101) else {
      return XCTFail("retracted scoped arrival could not be retried")
    }
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 1, queued: 1, capacity: 2))
  }

  /// Upfront refusal is exact: a zero thread identifier or a registration
  /// already dead at entry can never constitute a party of the generation,
  /// so the body never runs and no state changes.
  func testScopedArrivalInvalidRunsNoBodyAndDoesNotMutate() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty() else {
      return XCTFail("registration was not admitted")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0

    let zeroThread: BlockingScopedPhaserArrivalResult<Int> =
      fixture.phaser.withArrivalBlocking(
        first, thread: 0, context: 100, machine: &machine
      ) {
        bodyRuns += 1
        return 1
      }
    guard case .invalid = consume zeroThread else {
      return XCTFail("zero-thread scoped arrival was not refused upfront")
    }

    XCTAssertEqual(fixture.phaser.deregister(first), .completed(generation: 0, releases: 0))
    let dead: BlockingScopedPhaserArrivalResult<Int> =
      fixture.phaser.withArrivalBlocking(
        first, thread: 1, context: 101, machine: &machine
      ) {
        bodyRuns += 1
        return 2
      }
    guard case .invalid = consume dead else {
      return XCTFail("dead-registration scoped arrival was not refused upfront")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 2))
  }

  /// A throwing body still performs exactly one arrival before the error
  /// escapes. When that deferred arrival is the generation's final one, the
  /// release batch reaches the machine even though no scoped result exists:
  /// participant failure cannot strand the remaining parties.
  func testScopedArrivalThrowingBodyStillArrives() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), let second = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101) else {
      return XCTFail("initial arrival did not queue")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedPhaserArrivalResult<Int> =
        try fixture.phaser.withArrivalBlocking(
          second, thread: 2, context: 102, machine: &machine
        ) {
          bodyRuns += 1
          throw ScopedPhaserFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped arrival body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPhaserFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(machine.wakes.map(\.context), [101])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 2, arrived: 0, queued: 0, capacity: 2))
  }

  /// A duplicate scoped arrival in one generation is never counted twice.
  /// The body still ran — its work is exact redundant-work evidence paired
  /// with `.alreadyArrived` — while the generation numerator retains only
  /// the original committed contribution.
  func testScopedArrivalDuplicateCarriesResultWithoutDoubleCounting() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), let second = fixture.registerParty(),
      fixture.registerParty() != nil
    else { return XCTFail("registrations were not admitted") }
    guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101) else {
      return XCTFail("initial arrival did not queue")
    }
    var machine = PhaserMachine()
    machine.waitEnds = [.woken]
    var bodyRuns = 0

    let result: BlockingScopedPhaserArrivalResult<Int> =
      fixture.phaser.withArrivalBlocking(
        first, thread: 1, context: 111, machine: &machine
      ) {
        bodyRuns += 1
        return 13
      }
    guard case .alreadyArrived(let value) = consume result else {
      return XCTFail("duplicate scoped arrival evidence was not preserved")
    }
    XCTAssertEqual(value, 13)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 3, arrived: 1, queued: 1, capacity: 3))

    // The duplicate consumed nothing: the remaining live party still
    // completes exactly the same generation numerator.
    guard case .queued = fixture.phaser.arrive(second, thread: 2, context: 102) else {
      return XCTFail("second arrival did not queue")
    }
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 3, arrived: 2, queued: 2, capacity: 3))
  }

  /// Entry validation proves the capability live but cannot close the race
  /// against retirement. Retiring the registration inside the body makes
  /// that race deterministic: the arrival edge answers invalid evidence,
  /// which the scope carries paired with the body result because the work
  /// already happened.
  func testScopedArrivalRetirementRaceCarriesResult() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), fixture.registerParty() != nil,
      fixture.registerParty() != nil
    else { return XCTFail("registrations were not admitted") }
    var machine = PhaserMachine()
    var bodyRuns = 0

    let result: BlockingScopedPhaserArrivalResult<Int> =
      fixture.phaser.withArrivalBlocking(
        first, thread: 1, context: 101, machine: &machine
      ) {
        bodyRuns += 1
        XCTAssertEqual(fixture.phaser.deregister(first), .deregistered)
        return 17
      }
    guard case .invalidRegistration(let value) = consume result else {
      return XCTFail("retirement-race scoped arrival did not carry its result")
    }
    XCTAssertEqual(value, 17)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 0, queued: 0, capacity: 3))
  }

  /// The interrupt-safe scoped form masks exactly entry validation and the
  /// primitive arrival edges. The body runs outside every
  /// architecture-masked interval, and a completing arrival never parks.
  func testScopedArrivalInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 1, waiterCapacity: 1))
    guard let first = fixture.registerParty() else {
      return XCTFail("registration was not admitted")
    }
    var machine = PhaserMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 66
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedPhaserArrivalResult<Int> =
      fixture.phaser.withArrivalBlockingInterrupts(
        first, thread: 1, context: 101, machine: &machine,
        mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(events, ["mask", "restore:66", "body"])
        return 23
      }
    guard case .released(let value) = consume result else {
      return XCTFail("single-party scoped arrival did not complete its generation")
    }
    XCTAssertEqual(value, 23)
    XCTAssertEqual(events, [
      "mask", "restore:66",
      "body",
      "mask", "restore:66",
    ])
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 1, arrived: 0, queued: 0, capacity: 1))
  }

  /// Scoped registration turnover is two constant-time fixed-table edges:
  /// admit one free record and retire exactly it. The measured loop pins the
  /// composition to slot reuse with no parking, no wake and no scan of the
  /// registration capacity.
  func testScopedRegistrationTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    var machine = PhaserMachine()
    var sections = 0
    var failed = false
    measure {
      for _ in 0..<1024 {
        let section: BlockingScopedPhaserRegistrationResult<Void> =
          fixture.phaser.withRegistrationBlocking(machine: &machine) { _ in }
        guard case .completed = consume section else {
          failed = true
          continue
        }
        sections &+= 1
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertTrue(machine.waitParks.isEmpty)
    XCTAssertTrue(machine.wakes.isEmpty)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 0)
    XCTAssertEqual(fixture.phaser.snapshot().arrived, 0)
    XCTAssertEqual(fixture.phaser.snapshot().queued, 0)
  }

  /// A scoped deregistration runs its body once outside every gate and then
  /// performs exactly one retirement edge. The result pairs the body value
  /// with the exact non-completing retirement evidence, and the retired
  /// capability is dead afterwards.
  func testScopedDeregistrationRetiresPartyAndPairsResult() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), fixture.registerParty() != nil else {
      return XCTFail("registrations were not admitted")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0

    let result: BlockingScopedPhaserDeregistrationResult<Int> =
      fixture.phaser.withDeregistrationBlocking(first, machine: &machine) {
        bodyRuns += 1
        XCTAssertEqual(fixture.phaser.snapshot().registered, 2)
        return 31
      }
    guard case .deregistered(let value) = consume result else {
      return XCTFail("scoped deregistration did not retire without completion")
    }
    XCTAssertEqual(value, 31)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 1, arrived: 0, queued: 0, capacity: 3))
    XCTAssertEqual(fixture.phaser.deregister(first), .invalid)
  }

  /// Retiring the generation's missing party inside the scope completes the
  /// generation at the deferred edge: the frozen FIFO release batch is
  /// forwarded to the machine before the scoped result returns, and the
  /// result carries the exact generation and release count.
  func testScopedDeregistrationCompletionForwardsExactReleases() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let waiting = fixture.registerParty(), let missing = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    guard case .queued = fixture.phaser.arrive(waiting, thread: 1, context: 101) else {
      return XCTFail("initial arrival did not queue")
    }
    var machine = PhaserMachine()

    let result: BlockingScopedPhaserDeregistrationResult<Int> =
      fixture.phaser.withDeregistrationBlocking(missing, machine: &machine) {
        XCTAssertEqual(fixture.phaser.snapshot().arrived, 1)
        return 37
      }
    guard case .completed(let value, let generation, let releases) = consume result else {
      return XCTFail("scoped deregistration did not complete the generation")
    }
    XCTAssertEqual(value, 37)
    XCTAssertEqual(generation, 0)
    XCTAssertEqual(releases, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(machine.wakes.map(\.context), [101])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 1, arrived: 0, queued: 0, capacity: 2))
  }

  /// A throwing body still performs exactly one retirement edge before the
  /// error escapes: participant failure cannot leave the denominator
  /// elevated behind work the composition represented as ending.
  func testScopedDeregistrationThrowingBodyStillRetires() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let waiting = fixture.registerParty(), let failing = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    guard case .queued = fixture.phaser.arrive(waiting, thread: 1, context: 101) else {
      return XCTFail("initial arrival did not queue")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedPhaserDeregistrationResult<Int> =
        try fixture.phaser.withDeregistrationBlocking(failing, machine: &machine) {
          bodyRuns += 1
          throw ScopedPhaserFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped deregistration body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPhaserFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 1, arrived: 0, queued: 0, capacity: 2))
  }

  /// A registration already dead at entry can never be retired: retirement
  /// is terminal and serials never regress, so the upfront refusal is exact
  /// and neither the body nor any phaser state changes.
  func testScopedDeregistrationInvalidRunsNoBodyAndDoesNotMutate() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty() else {
      return XCTFail("registration was not admitted")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0

    XCTAssertEqual(fixture.phaser.deregister(first), .completed(generation: 0, releases: 0))
    let dead: BlockingScopedPhaserDeregistrationResult<Int> =
      fixture.phaser.withDeregistrationBlocking(first, machine: &machine) {
        bodyRuns += 1
        return 2
      }
    guard case .invalid = consume dead else {
      return XCTFail("dead-registration scoped deregistration was not refused upfront")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 2))
  }

  /// Entry validation proves the capability live but cannot close the race
  /// against a concurrent retirement. Retiring the registration inside the
  /// body makes that race deterministic: the deferred edge answers invalid
  /// evidence, which the scope carries paired with the body result because
  /// the work already happened. No second retirement is manufactured.
  func testScopedDeregistrationRetirementRaceCarriesResult() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), fixture.registerParty() != nil else {
      return XCTFail("registrations were not admitted")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0

    let result: BlockingScopedPhaserDeregistrationResult<Int> =
      fixture.phaser.withDeregistrationBlocking(first, machine: &machine) {
        bodyRuns += 1
        XCTAssertEqual(fixture.phaser.deregister(first), .deregistered)
        return 43
      }
    guard case .invalidRegistration(let value) = consume result else {
      return XCTFail("retirement-race scoped deregistration did not carry its result")
    }
    XCTAssertEqual(value, 43)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 1, arrived: 0, queued: 0, capacity: 3))
  }

  /// The interrupt-safe scoped form masks exactly entry validation and the
  /// deferred retirement edge. The body runs outside every
  /// architecture-masked interval.
  func testScopedDeregistrationInterruptFormMasksPrimitiveEdgesOnly() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 1, waiterCapacity: 1))
    guard let first = fixture.registerParty() else {
      return XCTFail("registration was not admitted")
    }
    var machine = PhaserMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 55
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }

    let result: BlockingScopedPhaserDeregistrationResult<Int> =
      fixture.phaser.withDeregistrationBlockingInterrupts(
        first, machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(events, ["mask", "restore:55", "body"])
        return 47
      }
    // Retiring the only registered party completes the empty generation.
    guard case .completed(let value, let generation, let releases) = consume result else {
      return XCTFail("single-party scoped deregistration did not complete its generation")
    }
    XCTAssertEqual(value, 47)
    XCTAssertEqual(generation, 0)
    XCTAssertEqual(releases, 0)
    XCTAssertEqual(events, [
      "mask", "restore:55",
      "body",
      "mask", "restore:55",
    ])
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 1))
  }

  /// A scoped deregistration batch runs the collective body once and then
  /// retires exactly the input population in one atomic edge. The result
  /// pairs the body value with the exact consumed count.
  func testScopedDeregistrationBatchRetiresExactPopulation() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    guard let first = fixture.registerParty(), let second = fixture.registerParty(),
      fixture.registerParty() != nil
    else { return XCTFail("registrations were not admitted") }
    var machine = PhaserMachine()
    let backing = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    backing.initialize(repeating: first)
    defer {
      backing.deinitialize()
      backing.deallocate()
    }
    backing[0] = first
    backing[1] = second
    var bodyRuns = 0

    let result: BlockingScopedPhaserDeregistrationBatchResult<Int> =
      fixture.phaser.withDeregistrationBatchBlocking(
        UnsafeBufferPointer(backing), machine: &machine
      ) {
        bodyRuns += 1
        XCTAssertEqual(fixture.phaser.snapshot().registered, 3)
        return 53
      }
    guard case .deregistered(let value, let count) = consume result else {
      return XCTFail("scoped deregistration batch did not retire its population")
    }
    XCTAssertEqual(value, 53)
    XCTAssertEqual(count, 2)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 1, arrived: 0, queued: 0, capacity: 4))
    XCTAssertEqual(fixture.phaser.deregister(first), .invalid)
    XCTAssertEqual(fixture.phaser.deregister(second), .invalid)
  }

  /// The batch edge is atomic: one stale capability in the input refuses
  /// the complete retirement without changing any registration, and the
  /// exact input index is paired with the body result because the
  /// collective work already happened.
  func testScopedDeregistrationBatchInvalidInputCarriesResultAndRetiresNothing() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let first = fixture.registerParty(), let second = fixture.registerParty(),
      let third = fixture.registerParty()
    else { return XCTFail("registrations were not admitted") }
    XCTAssertEqual(fixture.phaser.deregister(third), .deregistered)
    var machine = PhaserMachine()
    let backing = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    backing.initialize(repeating: first)
    defer {
      backing.deinitialize()
      backing.deallocate()
    }
    backing[0] = first
    backing[1] = third
    var bodyRuns = 0

    let result: BlockingScopedPhaserDeregistrationBatchResult<Int> =
      fixture.phaser.withDeregistrationBatchBlocking(
        UnsafeBufferPointer(backing), machine: &machine
      ) {
        bodyRuns += 1
        return 59
      }
    guard case .invalidRegistration(let value, let index) = consume result else {
      return XCTFail("stale batch input did not carry its exact refusal evidence")
    }
    XCTAssertEqual(value, 59)
    XCTAssertEqual(index, 1)
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 0, registered: 2, arrived: 0, queued: 0, capacity: 3))
    // Non-destructive refusal: the live member of the refused batch is
    // still an exact live capability afterwards.
    XCTAssertEqual(fixture.phaser.deregister(first), .deregistered)
    XCTAssertEqual(fixture.phaser.deregister(second), .completed(generation: 0, releases: 0))
  }

  /// Empty input storage is upfront refusal: validity of a zero-length
  /// batch depends on neither the body nor live state, so no body runs and
  /// nothing changes.
  func testScopedDeregistrationBatchEmptyInputRunsNoBody() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 1, waiterCapacity: 1))
    guard fixture.registerParty() != nil else {
      return XCTFail("registration was not admitted")
    }
    var machine = PhaserMachine()
    var bodyRuns = 0
    let empty = UnsafeBufferPointer<PhaserRegistration>(start: nil, count: 0)

    let result: BlockingScopedPhaserDeregistrationBatchResult<Int> =
      fixture.phaser.withDeregistrationBatchBlocking(empty, machine: &machine) {
        bodyRuns += 1
        return 61
      }
    guard case .invalid = consume result else {
      return XCTFail("empty scoped deregistration batch was not refused upfront")
    }
    XCTAssertEqual(bodyRuns, 0)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 1)
    XCTAssertEqual(fixture.phaser.snapshot().generation, 0)
  }

  /// A throwing collective body still performs exactly one atomic batch
  /// retirement before the error escapes. When the batch holds the
  /// generation's missing parties, the completion's frozen FIFO release
  /// batch reaches the machine even though no scoped result exists.
  func testScopedDeregistrationBatchThrowingBodyStillRetiresAtomically() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 3, waiterCapacity: 2))
    guard let waiting = fixture.registerParty(), let first = fixture.registerParty(),
      let second = fixture.registerParty()
    else { return XCTFail("registrations were not admitted") }
    guard case .queued = fixture.phaser.arrive(waiting, thread: 1, context: 101) else {
      return XCTFail("initial arrival did not queue")
    }
    var machine = PhaserMachine()
    let backing = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    backing.initialize(repeating: first)
    defer {
      backing.deinitialize()
      backing.deallocate()
    }
    backing[0] = first
    backing[1] = second
    var bodyRuns = 0

    do {
      let throwing: BlockingScopedPhaserDeregistrationBatchResult<Int> =
        try fixture.phaser.withDeregistrationBatchBlocking(
          UnsafeBufferPointer(backing), machine: &machine
        ) {
          bodyRuns += 1
          throw ScopedPhaserFailure()
        }
      _ = consume throwing
      XCTFail("throwing scoped deregistration batch body returned normally")
    } catch {
      XCTAssertTrue(error is ScopedPhaserFailure)
    }
    XCTAssertEqual(bodyRuns, 1)
    XCTAssertEqual(machine.wakes.map(\.thread), [1])
    XCTAssertEqual(machine.wakes.map(\.context), [101])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 1, arrived: 0, queued: 0, capacity: 3))
    XCTAssertEqual(fixture.phaser.deregister(first), .invalid)
    XCTAssertEqual(fixture.phaser.deregister(second), .invalid)
  }

  /// Batch retirement completes the generation once through the single
  /// post-batch denominator test even when every member had already
  /// committed its arrival; intermediate denominator reductions inside the
  /// batch are not separate generation edges.
  func testScopedDeregistrationBatchArriveAndLeaveCompletesOnce() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 4, waiterCapacity: 3))
    guard let permanent = fixture.registerParty(), let first = fixture.registerParty(),
      let second = fixture.registerParty(), fixture.registerParty() != nil
    else { return XCTFail("registrations were not admitted") }
    guard case .queued = fixture.phaser.arrive(permanent, thread: 1, context: 101),
      case .queued = fixture.phaser.arrive(first, thread: 2, context: 102),
      case .queued = fixture.phaser.arrive(second, thread: 3, context: 103)
    else { return XCTFail("arrivals did not queue") }
    var machine = PhaserMachine()
    let backing = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 2)
    backing.initialize(repeating: first)
    defer {
      backing.deinitialize()
      backing.deallocate()
    }
    backing[0] = first
    backing[1] = second

    let result: BlockingScopedPhaserDeregistrationBatchResult<Int> =
      fixture.phaser.withDeregistrationBatchBlocking(
        UnsafeBufferPointer(backing), machine: &machine
      ) {
        XCTAssertEqual(fixture.phaser.snapshot().arrived, 3)
        return 67
      }
    guard case .completed(let value, let generation, let releases) = consume result else {
      return XCTFail("arrive-and-leave scoped batch did not complete the generation")
    }
    XCTAssertEqual(value, 67)
    XCTAssertEqual(generation, 0)
    XCTAssertEqual(releases, 3)
    XCTAssertEqual(machine.wakes.map(\.thread), [1, 2, 3])
    XCTAssertEqual(machine.wakes.map(\.context), [101, 102, 103])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 2, arrived: 0, queued: 0, capacity: 4))
  }

  /// Interrupt-safe scoped batches mask exactly the deferred atomic edge.
  /// Empty input validation is outside the mask because it touches no
  /// primitive state; the body remains outside every masked interval.
  func testScopedDeregistrationBatchInterruptsMaskOnlyPrimitiveEdges() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty() else {
      return XCTFail("registration was not admitted")
    }
    var machine = PhaserMachine()
    var events: [String] = []
    func mask() -> UInt64 {
      events.append("mask")
      return 44
    }
    func restore(_ token: UInt64) {
      events.append("restore:\(token)")
    }
    let backing = UnsafeMutableBufferPointer<PhaserRegistration>.allocate(capacity: 1)
    backing.initialize(repeating: first)
    defer {
      backing.deinitialize()
      backing.deallocate()
    }

    let result: BlockingScopedPhaserDeregistrationBatchResult<Int> =
      fixture.phaser.withDeregistrationBatchBlockingInterrupts(
        UnsafeBufferPointer(backing), machine: &machine, mask: mask, restore: restore
      ) {
        events.append("body")
        XCTAssertEqual(events, ["body"])
        return 71
      }
    guard case .completed(let value, let generation, let releases) = consume result else {
      return XCTFail("interrupt scoped deregistration batch did not complete")
    }
    XCTAssertEqual(value, 71)
    XCTAssertEqual(generation, 0)
    XCTAssertEqual(releases, 0)
    XCTAssertEqual(events, ["body", "mask", "restore:44"])
    XCTAssertEqual(
      fixture.phaser.snapshot(),
      KernelPhaserSnapshot(generation: 1, registered: 0, arrived: 0, queued: 0, capacity: 2))
  }

  /// Scoped deregistration turnover is one constant-time entry validation
  /// plus the fixed-table retirement edge. Reregistration inside the body
  /// keeps the population exact across the measured loop with no scan of
  /// the registration capacity.
  func testScopedDeregistrationTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    var machine = PhaserMachine()
    var sections = 0
    var failed = false
    measure {
      for _ in 0..<1024 {
        guard case .registered(let registration) = fixture.phaser.register() else {
          failed = true
          continue
        }
        let section: BlockingScopedPhaserDeregistrationResult<Void> =
          fixture.phaser.withDeregistrationBlocking(registration, machine: &machine) {}
        guard case .completed = consume section else {
          failed = true
          continue
        }
        sections &+= 1
      }
    }
    XCTAssertFalse(failed)
    XCTAssertGreaterThan(sections, 0)
    XCTAssertTrue(machine.events.isEmpty)
    XCTAssertEqual(fixture.phaser.snapshot().registered, 0)
    XCTAssertEqual(fixture.phaser.snapshot().arrived, 0)
    XCTAssertEqual(fixture.phaser.snapshot().queued, 0)
  }

  func testGenerationTurnoverBenchmark() throws {
    let fixture = try XCTUnwrap(PhaserFixture(partyCapacity: 2, waiterCapacity: 1))
    guard let first = fixture.registerParty(), let second = fixture.registerParty() else {
      return XCTFail("registrations were not admitted")
    }
    measure {
      for _ in 0..<128 {
        guard case .queued = fixture.phaser.arrive(first, thread: 1, context: 101) else {
          XCTFail("benchmark first arrival did not queue")
          return
        }
        guard case .completed = fixture.phaser.arrive(second, thread: 2, context: 102) else {
          XCTFail("benchmark second arrival did not complete")
          return
        }
      }
    }
  }
}
