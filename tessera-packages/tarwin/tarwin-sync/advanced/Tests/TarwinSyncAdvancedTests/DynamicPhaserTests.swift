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
