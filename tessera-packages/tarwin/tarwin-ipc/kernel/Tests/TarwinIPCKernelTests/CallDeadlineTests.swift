import Foundation
import TarwinTime
import TarwinTimeDeep
import TarwinIPCKernel
import XCTest

private struct CallDeadlineHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64? = nil
  var programs = 0
  var cancels = 0
  var programSideEffect: (() -> Void)? = nil

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programSideEffect?()
    programmed = counter
    programs += 1
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
    cancels += 1
  }
}

final class CallDeadlineTests: XCTestCase {
  private func withLane<Result>(
    centerSlots count: Int = 8,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: count)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 61, bootQueue: 62, center: 63),
            var lane = DeepTimerLane(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, identities: identities, wakesSystem: true)
          else {
            XCTFail("lane refused valid fixed storage")
            throw XCTSkip("lane construction failed")
          }
          return try body(&lane)
        }
      }
    }
  }

  /// The hook-side posting state is coalesced but never lost: an idle post
  /// schedules one worker, posts while it runs ask for exactly one following
  /// worker pass, and finishing without such a post returns it to idle.
  func testDeadlineSignalCoalescesWithoutLosingAPost() {
    let signal = KernelCallDeadlineSignal()
    XCTAssertTrue(signal.post())
    XCTAssertFalse(signal.post())
    XCTAssertTrue(signal.begin())
    XCTAssertFalse(signal.begin())

    XCTAssertFalse(signal.post())
    XCTAssertTrue(signal.finish())
    XCTAssertTrue(signal.begin())
    XCTAssertFalse(signal.finish())

    XCTAssertTrue(signal.post())
    XCTAssertTrue(signal.begin())
    XCTAssertFalse(signal.finish())
  }

  /// A hook posted while the lane worker programs the comparator is carried
  /// out by exactly one following worker pass, even though the first pass
  /// already read and programmed the authoritative deadline once.
  func testDeadlineSignalPostDuringPublicationRequestsAnotherPass() throws {
    let kernel = CallHost(channels: 2)
    kernel.host.manualClock.store(10, ordering: .relaxed)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 100), 0)
    let signalStorage = UnsafeMutablePointer<KernelCallDeadlineSignal>.allocate(capacity: 1)
    signalStorage.initialize(to: KernelCallDeadlineSignal())
    defer {
      signalStorage.deinitialize(count: 1)
      signalStorage.deallocate()
    }

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelCallDeadlineSource(lane: &lane, token: 17))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CallDeadlineHardware()
      hardware.programSideEffect = { _ = signalStorage.pointee.post() }

      XCTAssertTrue(signalStorage.pointee.post())
      let first = try XCTUnwrap(
        programKernelCallDeadlineFromPost(
          signal: signalStorage.pointee, lane: &lane, source: source,
          calls: UnsafePointer(kernel.space), clock: clock, hardware: &hardware))
      XCTAssertTrue(first.again)

      hardware.programSideEffect = nil
      let second = try XCTUnwrap(
        programKernelCallDeadlineFromPost(
          signal: signalStorage.pointee, lane: &lane, source: source,
          calls: UnsafePointer(kernel.space), clock: clock, hardware: &hardware))
      XCTAssertFalse(second.again)
      XCTAssertNil(
        programKernelCallDeadlineFromPost(
          signal: signalStorage.pointee, lane: &lane, source: source,
          calls: UnsafePointer(kernel.space), clock: clock, hardware: &hardware))
    }
    _ = b
  }

  /// The call space's already coalesced earliest Monotonic deadline is the
  /// one external center source a deep lane programs. Empty state withdraws
  /// the comparator rather than leaving a stale call deadline behind.
  func testDeepLaneProgramsTheEarliestCallDeadline() throws {
    let kernel = CallHost(channels: 2)
    kernel.host.manualClock.store(10, ordering: .relaxed)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelCallDeadlineSource(lane: &lane, token: 17))
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 18, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CallDeadlineHardware()
      XCTAssertFalse(
        publishKernelCallDeadline(lane: &lane, source: wrong, calls: UnsafePointer(kernel.space)))
      XCTAssertNil(
        programKernelCallDeadline(
          lane: &lane, source: wrong, calls: UnsafePointer(kernel.space),
          clock: clock, hardware: &hardware))

      let empty = try XCTUnwrap(
        programKernelCallDeadline(
          lane: &lane, source: source, calls: UnsafePointer(kernel.space),
          clock: clock, hardware: &hardware))
      XCTAssertTrue(empty.mutation)
      XCTAssertEqual(empty.comparator, .idle(cancelled: false, uncertain: false))
      XCTAssertNil(hardware.programmed)

      XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 100), 0)
      let signal = KernelCallDeadlineSignal()
      // The machine hook only posts. The lane worker claims the post and
      // republishes the authoritative heap head rather than the hook's
      // possibly stale value.
      XCTAssertTrue(signal.post())
      let armed = try XCTUnwrap(
        programKernelCallDeadlineFromPost(
          signal: signal, lane: &lane, source: source, calls: UnsafePointer(kernel.space),
          clock: clock, hardware: &hardware))
      XCTAssertEqual(
        armed,
        KernelCallDeadlinePublicationPass(
          mutation: true, comparator: .armed(counter: 100, changed: true, uncertain: false),
          again: false))
      XCTAssertEqual(hardware.programmed, 100)
      XCTAssertNil(
        programKernelCallDeadlineFromPost(
          signal: signal, lane: &lane, source: source, calls: UnsafePointer(kernel.space),
          clock: clock, hardware: &hardware))
      _ = b
    }
  }

  /// CPU offline moves the kernel-global source as one center publication:
  /// the new lane has the heap's current earliest window before the old
  /// registration is withdrawn.
  func testDeadlineSourceMovesBetweenLanesWithoutLosingItsWindow() throws {
    let kernel = CallHost(channels: 2)
    kernel.host.manualClock.store(10, ordering: .relaxed)
    let user = CallUser(kernel, kernel.host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 100), 0)

    try withLane { oldLane in
      try withLane { newLane in
        guard var router = KernelCallDeadlineRouter(lane: &oldLane, token: 17) else {
          XCTFail("valid asynchronous-call deadline router was refused")
          return
        }
        let source = router.source
        XCTAssertTrue(
          publishKernelCallDeadline(
            lane: &oldLane, source: source, calls: UnsafePointer(kernel.space)))
        XCTAssertTrue(
          router.moveToLane(
            fromLane: &oldLane, toLane: &newLane, calls: UnsafePointer(kernel.space)))
        let destination = router.source

        XCTAssertNil(oldLane.deadlineSourceDomain(source))
        XCTAssertEqual(newLane.deadlineSourceDomain(destination), .monotonic)
        let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
        let now = try XCTUnwrap(clock.read(counter: 0))
        XCTAssertNil(oldLane.nextDeadline(at: now))
        XCTAssertEqual(newLane.nextDeadline(at: now)?.windowEnd, 100)
        XCTAssertEqual(kernel.space.pointee.nextDeadline, 100)
      }
    }
    _ = b
  }

  /// A due backlog is bounded by the caller's limit. The post-drain
  /// publication is the next still-due call, so the final comparator replan
  /// asks for another bounded pass instead of looping inside the first one
  /// or dropping the rest of the backlog.
  func testComparatorInterruptBoundsABacklogAndRequestsAnotherPass() throws {
    let kernel = CallHost(channels: 2)
    let host = kernel.host
    host.manualClock.store(10, ordering: .relaxed)
    let user = CallUser(kernel, host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 100), 0)
    XCTAssertEqual(user.call(a, transaction: 7, port: port, key: 2, deadline: 101), 0)

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelCallDeadlineSource(lane: &lane, token: 17))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CallDeadlineHardware()
      _ = try XCTUnwrap(
        programKernelCallDeadline(
          lane: &lane, source: source, calls: UnsafePointer(kernel.space),
          clock: clock, hardware: &hardware))
      host.manualClock.store(120, ordering: .relaxed)
      hardware.counter = 120
      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)

      for round in 0..<2 {
        let batch = output.withUnsafeMutableBufferPointer { buffer in
          unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: buffer)
        }
        hardware.programmed = nil
        let drained = try XCTUnwrap(
          drainKernelCallDeadline(
            lane: &lane, source: source, batch: batch,
            machine: user.context.ports.calls.machine, routing: kernel.routing, limit: 1))
        XCTAssertEqual(drained, KernelCallDeadlineDrain(expired: 1, republished: true))
        let update = lane.finishComparatorInterrupt(clock: clock, hardware: &hardware)
        if round == 0 {
          XCTAssertEqual(update, .fireNow)
          XCTAssertEqual(kernel.space.pointee.nextDeadline, 101)
        } else {
          XCTAssertEqual(update, .idle(cancelled: false, uncertain: false))
          XCTAssertEqual(kernel.space.pointee.nextDeadline, .max)
        }
      }
    }

    var done: [CallCompletion] = []
    while done.count < 2 {
      let waited = user.wait(port)
      guard waited.status == 0 else { return XCTFail("a bounded timeout was not completed") }
      done += waited.done
    }
    XCTAssertEqual(Set(done.map(\.key)), [1, 2])
    XCTAssertEqual(done.map(\.error), [25, 25])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    _ = b
  }

  /// In a split comparator interrupt the due external source itself expires
  /// a bounded batch of calls, republishes the heap, and lets the lane's one
  /// final replan disarm the comparator when no call remains.
  func testComparatorInterruptDrainsDueCallsAndRepublishes() throws {
    let kernel = CallHost(channels: 2)
    let host = kernel.host
    host.manualClock.store(10, ordering: .relaxed)
    let user = CallUser(kernel, host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 100), 0)

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelCallDeadlineSource(lane: &lane, token: 17))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CallDeadlineHardware()
      _ = try XCTUnwrap(
        programKernelCallDeadline(
          lane: &lane, source: source, calls: UnsafePointer(kernel.space),
          clock: clock, hardware: &hardware))
      XCTAssertEqual(hardware.programmed, 100)

      host.manualClock.store(120, ordering: .relaxed)
      hardware.counter = 120
      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)
      let batch = output.withUnsafeMutableBufferPointer { buffer in
        unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: buffer)
      }
      // An architectural one-shot comparator has consumed its program by
      // raising this interrupt; the lane correctly does not cancel it again.
      hardware.programmed = nil
      XCTAssertTrue(kernelCallDeadlineSourceDue(batch: batch, source: source))

      let drained = try XCTUnwrap(
        drainKernelCallDeadline(
          lane: &lane, source: source, batch: batch,
          machine: user.context.ports.calls.machine, routing: kernel.routing))
      XCTAssertEqual(drained, KernelCallDeadlineDrain(expired: 1, republished: true))
      XCTAssertEqual(kernel.space.pointee.nextDeadline, .max)
      XCTAssertEqual(
        lane.finishComparatorInterrupt(clock: clock, hardware: &hardware),
        .idle(cancelled: false, uncertain: false))
      XCTAssertNil(hardware.programmed)
    }

    XCTAssertEqual(user.wait(port).done.map(\.error), [25])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    _ = b
  }

  /// The composition-facing router keeps the source and posting signal
  /// together: the machine hook performs one bounded post, the lane worker
  /// republishes the authoritative heap head, and only the router's own due
  /// center root drains bounded exact-once expirations before the finish
  /// pass's single comparator write.
  func testCallDeadlineRouterRoutesItsHookAndDueDrain() throws {
    let kernel = CallHost(channels: 2)
    let host = kernel.host
    host.manualClock.store(10, ordering: .relaxed)
    let user = CallUser(kernel, host.process(handles: 16))
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 6, port: port, key: 1, deadline: 100), 0)

    try withLane { lane in
      guard let router = KernelCallDeadlineRouter(lane: &lane, token: 37) else {
        XCTFail("valid asynchronous-call deadline router was refused")
        return
      }
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = CallDeadlineHardware()
      XCTAssertTrue(router.deadlineChanged())
      XCTAssertFalse(router.deadlineChanged())
      let pass = try XCTUnwrap(
        router.programFromPost(
          lane: &lane, calls: UnsafePointer(kernel.space), clock: clock, hardware: &hardware))
      XCTAssertFalse(pass.again)
      XCTAssertEqual(hardware.programmed, 100)
      XCTAssertNil(
        router.programFromPost(
          lane: &lane, calls: UnsafePointer(kernel.space), clock: clock, hardware: &hardware))

      host.manualClock.store(120, ordering: .relaxed)
      hardware.counter = 120
      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)
      let batch = output.withUnsafeMutableBufferPointer { buffer in
        unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: buffer)
      }
      hardware.programmed = nil
      let drained = try XCTUnwrap(
        router.drainComparatorDeadline(
          lane: &lane, batch: batch, machine: user.context.ports.calls.machine,
          routing: kernel.routing))
      XCTAssertEqual(drained, KernelCallDeadlineDrain(expired: 1, republished: true))
      XCTAssertEqual(
        lane.finishComparatorInterrupt(clock: clock, hardware: &hardware),
        .idle(cancelled: false, uncertain: false))
    }

    XCTAssertEqual(user.wait(port).done.map(\.error), [25])
    XCTAssertEqual(kernel.space.pointee.boundCount, 0)
    _ = b
  }
}
