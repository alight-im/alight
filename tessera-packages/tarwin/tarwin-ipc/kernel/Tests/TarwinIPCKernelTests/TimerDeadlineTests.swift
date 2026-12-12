import Foundation
import Synchronization
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinTime
import TarwinTimeDeep
import XCTest

private struct TimerDeadlineHardware: DeepDeadlineTimerHardware {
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

final class TimerDeadlineTests: XCTestCase {
  private func withLane<Result>(
    centerSlots count: Int = 8,
    _ body: (inout DeepTimerLane) throws -> Result
  ) throws -> Result {
    var monotonicSlots = Array(repeating: TarwinTime.TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TarwinTime.TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: count)
    return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          guard let identities = DeepTimerLaneIdentities(
            monotonicQueue: 71, bootQueue: 72, center: 73),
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

  /// A timer shard's already coalesced earliest Monotonic window is the one
  /// external center source its CPU's deep lane programs. Boot-clock members
  /// are already represented on that Monotonic axis by the timer table, and
  /// empty state withdraws the comparator rather than leaving a stale timer
  /// window behind.
  func testDeepLaneProgramsTheEarliestTimerShardDeadline() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.set(timer, at: 100, port: port, key: 4), 0)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 100)

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelTimerDeadlineSource(lane: &lane, token: 27))
      let wrong = try XCTUnwrap(lane.registerDeadlineSource(token: 28, domain: .boot))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware()
      XCTAssertFalse(
        publishKernelTimerDeadline(
          lane: &lane, source: wrong, timers: UnsafePointer(host.timers), shard: 0))
      XCTAssertNil(
        programKernelTimerDeadline(
          lane: &lane, source: wrong, timers: UnsafePointer(host.timers), shard: 0,
          clock: clock, hardware: &hardware))
      XCTAssertFalse(
        publishKernelTimerDeadline(
          lane: &lane, source: source, timers: UnsafePointer(host.timers), shard: 1))

      let armed = try XCTUnwrap(
        programKernelTimerDeadline(
          lane: &lane, source: source, timers: UnsafePointer(host.timers), shard: 0,
          clock: clock, hardware: &hardware))
      XCTAssertEqual(armed.mutation, true)
      XCTAssertEqual(armed.comparator, .armed(counter: 100, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 100)

      host.manualClock.store(100, ordering: .relaxed)
      XCTAssertNil(kernel.context.fire(shard: 0))
      let empty = try XCTUnwrap(
        programKernelTimerDeadline(
          lane: &lane, source: source, timers: UnsafePointer(host.timers), shard: 0,
          clock: clock, hardware: &hardware))
      XCTAssertTrue(empty.mutation)
      XCTAssertEqual(empty.comparator, .idle(cancelled: true, uncertain: false))
      XCTAssertNil(hardware.programmed)
    }
    XCTAssertEqual(kernel.take(port).map(\.key), [4])
  }

  /// The machine hook only posts; the lane worker claims one post and
  /// republishes the shard's atomic authoritative head. A post raised while
  /// the comparator itself is being programmed asks for exactly one more
  /// worker pass rather than being lost behind the first publication.
  func testTimerDeadlinePostDuringPublicationRequestsAnotherPass() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.set(timer, at: 100, port: port, key: 4), 0)
    let signalStorage = UnsafeMutablePointer<KernelTimerDeadlineSignal>.allocate(capacity: 1)
    signalStorage.initialize(to: KernelTimerDeadlineSignal())
    defer {
      signalStorage.deinitialize(count: 1)
      signalStorage.deallocate()
    }

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelTimerDeadlineSource(lane: &lane, token: 27))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware()
      hardware.programSideEffect = { _ = signalStorage.pointee.post() }

      XCTAssertTrue(signalStorage.pointee.post())
      let first = try XCTUnwrap(
        programKernelTimerDeadlineFromPost(
          signal: signalStorage.pointee, lane: &lane, source: source,
          timers: UnsafePointer(host.timers), shard: 0, clock: clock, hardware: &hardware))
      XCTAssertTrue(first.again)
      XCTAssertEqual(hardware.programmed, 100)

      hardware.programSideEffect = nil
      let second = try XCTUnwrap(
        programKernelTimerDeadlineFromPost(
          signal: signalStorage.pointee, lane: &lane, source: source,
          timers: UnsafePointer(host.timers), shard: 0, clock: clock, hardware: &hardware))
      XCTAssertFalse(second.again)
      XCTAssertNil(
        programKernelTimerDeadlineFromPost(
          signal: signalStorage.pointee, lane: &lane, source: source,
          timers: UnsafePointer(host.timers), shard: 0, clock: clock, hardware: &hardware))
    }
  }

  /// The composition-facing posting table bounds hook work to one atomic
  /// post, rejects a shard outside the timer space, and lets the serialized
  /// lane worker claim exactly that shard's signal for republication.
  func testShardPostingTableRoutesAHookToItsLaneWorker() throws {
    let host = Host(channels: 1, timerShards: 2)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.set(timer, at: 100, port: port, key: 5), 0)

    let storage = UnsafeMutableBufferPointer<KernelTimerDeadlineSignal>.allocate(capacity: 2)
    defer {
      storage.baseAddress?.deinitialize(count: storage.count)
      storage.deallocate()
    }
    guard
      let posts = KernelTimerDeadlinePosts(
        storage: storage, timers: UnsafePointer(host.timers))
    else {
      XCTFail("valid timer posting storage was refused")
      return
    }
    XCTAssertEqual(posts.count, 2)
    XCTAssertFalse(posts.post(shard: 2))
    XCTAssertTrue(posts.post(shard: 0))
    XCTAssertFalse(posts.post(shard: 0))

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelTimerDeadlineSource(lane: &lane, token: 27))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware()
      let pass = try XCTUnwrap(
        posts.programFromPost(
          shard: 0, lane: &lane, source: source, timers: UnsafePointer(host.timers),
          clock: clock, hardware: &hardware))
      XCTAssertFalse(pass.again)
      XCTAssertEqual(pass.comparator, .armed(counter: 100, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 100)
      XCTAssertNil(
        posts.programFromPost(
          shard: 0, lane: &lane, source: source, timers: UnsafePointer(host.timers),
          clock: clock, hardware: &hardware))
    }
  }

  /// The lane-assignment table is the machine hook's fixed routing half:
  /// only a newly appearing post asks for a worker, the answer is the shard's
  /// atomically installed CPU owner, an unassigned owner is explicit, and an
  /// already carried post performs no duplicate scheduling.
  func testShardPostingAssignmentsRouteOnlyNewPostsToTheirLaneOwner() throws {
    let host = Host(channels: 1, timerShards: 2)
    let signalStorage = UnsafeMutableBufferPointer<KernelTimerDeadlineSignal>.allocate(capacity: 2)
    defer {
      signalStorage.baseAddress?.deinitialize(count: signalStorage.count)
      signalStorage.deallocate()
    }
    guard
      let posts = KernelTimerDeadlinePosts(
        storage: signalStorage, timers: UnsafePointer(host.timers))
    else {
      XCTFail("valid timer posting storage was refused")
      return
    }
    let ownerStorage = UnsafeMutableBufferPointer<Atomic<UInt32>>.allocate(capacity: 2)
    defer {
      ownerStorage.baseAddress?.deinitialize(count: ownerStorage.count)
      ownerStorage.deallocate()
    }
    guard
      let assignments = KernelTimerDeadlineLaneAssignments(
        storage: ownerStorage, timers: UnsafePointer(host.timers))
    else {
      XCTFail("valid timer lane-assignment storage was refused")
      return
    }

    XCTAssertEqual(assignments.count, 2)
    XCTAssertNil(assignments.owner(of: 0))
    XCTAssertEqual(assignments.postForHook(shard: 1, posts: posts), .noOwner)
    XCTAssertTrue(assignments.assign(shard: 0, cpu: 3))
    XCTAssertEqual(assignments.owner(of: 0), 3)
    XCTAssertEqual(assignments.postForHook(shard: 0, posts: posts), .schedule(cpu: 3))
    XCTAssertEqual(assignments.postForHook(shard: 0, posts: posts), .carried)
    XCTAssertEqual(assignments.postForHook(shard: 2, posts: posts), .invalid)
    XCTAssertFalse(assignments.assign(shard: 2, cpu: 0))
    XCTAssertFalse(assignments.assign(shard: 0, cpu: .max))

    XCTAssertTrue(assignments.assign(shard: 1, cpu: 4))
    XCTAssertEqual(assignments.owner(of: 1), 4)
    XCTAssertTrue(assignments.assign(shard: 0, cpu: nil))
    XCTAssertNil(assignments.owner(of: 0))
  }

  /// A hook carries no deadline value. If the timer is rearmed later before
  /// the lane worker runs, the worker publishes the shard's authoritative
  /// atomic head rather than resurrecting the earlier hook's stale instant.
  func testATimerPostRepublishesTheAuthoritativeHeadNotAStaleHook() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.set(timer, at: 100, port: port, key: 8), 0)
    XCTAssertEqual(kernel.set(timer, at: 200, port: port, key: 9), 0)
    let signal = KernelTimerDeadlineSignal()
    XCTAssertTrue(signal.post())

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelTimerDeadlineSource(lane: &lane, token: 27))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware()
      let pass = try XCTUnwrap(
        programKernelTimerDeadlineFromPost(
          signal: signal, lane: &lane, source: source, timers: UnsafePointer(host.timers),
          shard: 0, clock: clock, hardware: &hardware))
      XCTAssertFalse(pass.again)
      XCTAssertEqual(pass.comparator, .armed(counter: 200, changed: true, uncertain: false))
      XCTAssertEqual(hardware.programmed, 200)
    }
  }

  /// CPU-offline migration keeps the machine's two kinds of routing evidence
  /// in step: the atomic assignment table chooses the destination for later
  /// posts, while the copyable lane-source snapshot picks up the replacement
  /// registration key for resume republication in that destination lane.
  func testMigrationUpdatesPostingOwnerAndResumeSourceSnapshot() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer(clock: .boot)
    XCTAssertEqual(kernel.set(timer, at: 150, port: port, key: 6), 0)

    let signalStorage = UnsafeMutableBufferPointer<KernelTimerDeadlineSignal>.allocate(capacity: 1)
    defer {
      signalStorage.baseAddress?.deinitialize(count: 1)
      signalStorage.deallocate()
    }
    guard
      let posts = KernelTimerDeadlinePosts(
        storage: signalStorage, timers: UnsafePointer(host.timers))
    else {
      XCTFail("valid timer posting storage was refused")
      return
    }
    let ownerStorage = UnsafeMutableBufferPointer<Atomic<UInt32>>.allocate(capacity: 1)
    defer {
      ownerStorage.baseAddress?.deinitialize(count: 1)
      ownerStorage.deallocate()
    }
    guard
      let assignments = KernelTimerDeadlineLaneAssignments(
        storage: ownerStorage, timers: UnsafePointer(host.timers))
    else {
      XCTFail("valid timer lane-assignment storage was refused")
      return
    }

    try withLane { oldLane in
      try withLane { newLane in
        guard
          var router = KernelTimerDeadlineRouter(
            lane: &oldLane, shard: 0, token: 27, timers: UnsafePointer(host.timers))
        else {
          XCTFail("valid timer deadline router was refused")
          return
        }
        XCTAssertTrue(assignments.assign(shard: 0, cpu: 0))
        XCTAssertEqual(assignments.postForHook(shard: 0, posts: posts), .schedule(cpu: 0))
        XCTAssertTrue(
          router.moveToLane(
            fromLane: &oldLane, toLane: &newLane, posts: posts,
            timers: UnsafePointer(host.timers)))
        XCTAssertTrue(assignments.assign(shard: 0, cpu: 1))
        XCTAssertEqual(assignments.postForHook(shard: 0, posts: posts), .carried)

        // The migration rendezvous's one unconditional destination-worker
        // kick claims the post that crossed the move. Only after that bounded
        // pass does a later hook become a new scheduling edge.
        XCTAssertTrue(signalStorage[0].begin())
        XCTAssertFalse(signalStorage[0].finish())
        XCTAssertEqual(assignments.postForHook(shard: 0, posts: posts), .schedule(cpu: 1))

        let snapshot = router.laneSource
        XCTAssertEqual(snapshot.shard, 0)
        XCTAssertEqual(snapshot.token, 27)
        let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
        var hardware = TimerDeadlineHardware(counter: 10)
        let sources = [snapshot]
        let resumed = try sources.withUnsafeBufferPointer { buffer in
          try XCTUnwrap(
            reprogramKernelTimerDeadlineLaneAfterSleep(
              lane: &newLane, sources: buffer, timers: UnsafePointer(host.timers),
              clock: clock, hardware: &hardware))
        }
        XCTAssertEqual(resumed.sources, 1)
        XCTAssertEqual(resumed.republished, 1)
        XCTAssertEqual(
          resumed.comparator, .armed(counter: 150, changed: true, uncertain: false))
      }
    }
  }

  /// CPU offline moves one shard source as one center publication: the new
  /// lane has that shard's current earliest window before the old
  /// registration is withdrawn. The shard itself does not move, so any
  /// online CPU can still drain exactly the same timer table.
  func testTimerDeadlineSourceMovesBetweenLanesWithoutLosingItsWindow() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer()
    XCTAssertEqual(kernel.set(timer, at: 100, port: port, key: 4), 0)
    let storage = UnsafeMutableBufferPointer<KernelTimerDeadlineSignal>.allocate(capacity: 1)
    defer {
      storage.baseAddress?.deinitialize(count: storage.count)
      storage.deallocate()
    }
    guard
      let posts = KernelTimerDeadlinePosts(
        storage: storage, timers: UnsafePointer(host.timers))
    else {
      XCTFail("valid timer posting storage was refused")
      return
    }

    try withLane { oldLane in
      try withLane { newLane in
        guard
          var router = KernelTimerDeadlineRouter(
            lane: &oldLane, shard: 0, token: 27, timers: UnsafePointer(host.timers))
        else {
          XCTFail("valid timer deadline router was refused")
          return
        }
        let source = router.source
        XCTAssertTrue(router.publish(lane: &oldLane, timers: UnsafePointer(host.timers)))
        XCTAssertTrue(storage[0].post())
        XCTAssertTrue(storage[0].begin())
        XCTAssertTrue(posts.workerOwned(shard: 0))
        XCTAssertFalse(
          router.moveToLane(
            fromLane: &oldLane, toLane: &newLane, posts: posts,
            timers: UnsafePointer(host.timers)))
        XCTAssertEqual(router.source, source)
        XCTAssertFalse(storage[0].finish())
        XCTAssertTrue(storage[0].post())
        XCTAssertTrue(
          router.moveToLane(
            fromLane: &oldLane, toLane: &newLane, posts: posts,
            timers: UnsafePointer(host.timers)))
        let destination = router.source

        XCTAssertNil(oldLane.deadlineSourceDomain(source))
        XCTAssertEqual(newLane.deadlineSourceDomain(destination), .monotonic)
        let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
        let now = try XCTUnwrap(clock.read(counter: 0))
        XCTAssertNil(oldLane.nextDeadline(at: now))
        XCTAssertEqual(newLane.nextDeadline(at: now)?.windowEnd, 100)
        XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 100)
      }
    }
  }

  /// A due timer backlog is bounded by the interrupt owner's limit. The
  /// post-drain publication is the next still-due timer, so the lane's one
  /// final replan asks for another bounded pass instead of looping inside
  /// the first interrupt or dropping the rest of the backlog.
  func testComparatorInterruptBoundsADueTimerBacklogAndRequestsAnotherPass() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let first = kernel.timer()
    let second = kernel.timer()
    XCTAssertEqual(kernel.set(first, at: 100, port: port, key: 1), 0)
    XCTAssertEqual(kernel.set(second, at: 101, port: port, key: 2), 0)

    try withLane { lane in
      guard
        let router = KernelTimerDeadlineRouter(
          lane: &lane, shard: 0, token: 27, timers: UnsafePointer(host.timers))
      else {
        XCTFail("valid timer deadline router was refused")
        return
      }
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware()
      _ = try XCTUnwrap(
        router.program(
          lane: &lane, timers: UnsafePointer(host.timers), clock: clock, hardware: &hardware))
      XCTAssertEqual(hardware.programmed, 100)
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
        XCTAssertTrue(kernelTimerDeadlineSourceDue(batch: batch, source: router.source))
        let drained = try XCTUnwrap(
          router.drainComparatorDeadline(
            lane: &lane, batch: batch, context: kernel.context,
            timers: UnsafePointer(host.timers), limit: 1))
        let update = lane.finishComparatorInterrupt(clock: clock, hardware: &hardware)
        if round == 0 {
          XCTAssertEqual(
            drained, KernelTimerDeadlineDrain(fired: 1, next: 101, republished: true))
          XCTAssertEqual(update, .fireNow)
          XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 101)
        } else {
          XCTAssertEqual(
            drained, KernelTimerDeadlineDrain(fired: 1, next: nil, republished: true))
          XCTAssertEqual(update, .idle(cancelled: false, uncertain: false))
          XCTAssertNil(host.timers.pointee.nextDeadline(shard: 0))
        }
      }
    }

    XCTAssertEqual(kernel.take(port).map(\.key), [1, 2])
  }

  /// System sleep does not raise the ordinary earlier-deadline hook. The
  /// resume composition republishes the shard source, and a Boot timer whose
  /// deadline passed while the Monotonic clock was stopped becomes an
  /// immediate deep-center interrupt rather than remaining hidden behind its
  /// pre-sleep Monotonic projection.
  func testResumeRepublicationMakesABootTimerDueAfterSleep() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer(clock: .boot)
    XCTAssertEqual(kernel.set(timer, at: 150, port: port, key: 6), 0)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 150)

    host.timers.pointee.systemSlept(for: 1000)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 0)

    try withLane { lane in
      let source = try XCTUnwrap(registerKernelTimerDeadlineSource(lane: &lane, token: 27))
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware(counter: 10)
      let resumed = try XCTUnwrap(
        programKernelTimerDeadline(
          lane: &lane, source: source, timers: UnsafePointer(host.timers), shard: 0,
          clock: clock, hardware: &hardware))
      XCTAssertEqual(resumed.comparator, .fireNow)
      XCTAssertNil(hardware.programmed)

      var output = Array(
        repeating: DeepTimerExpiration(
          domain: .monotonic,
          expiration: TimerExpiration(cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 1)
      let batch = output.withUnsafeMutableBufferPointer { buffer in
        unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: buffer)
      }
      XCTAssertTrue(kernelTimerDeadlineSourceDue(batch: batch, source: source))
      let drained = try XCTUnwrap(
        drainKernelTimerDeadline(
          lane: &lane, source: source, batch: batch, context: kernel.context,
          timers: UnsafePointer(host.timers), shard: 0, limit: 1))
      XCTAssertEqual(drained, KernelTimerDeadlineDrain(fired: 1, next: nil, republished: true))
      XCTAssertEqual(
        lane.finishComparatorInterrupt(clock: clock, hardware: &hardware),
        .idle(cancelled: false, uncertain: false))
    }

    XCTAssertEqual(kernel.take(port).map(\.key), [6])
  }

  /// A lane can own several timer-shard sources after CPU-offline migration.
  /// Resume republishes every one before the single final comparator replan:
  /// two future Boot deadlines initially cost exactly one architectural
  /// program, and sleep turns the complete post-sleep center into one
  /// immediate-interrupt decision rather than a sequence of stale per-shard
  /// decisions.
  func testResumeRepublicationReprogramsEveryShardOfALaneInOneComparatorPass() throws {
    let host = Host(channels: 1, timerShards: 2)
    host.manualClock.store(10, ordering: .relaxed)
    let process = host.process(handles: 32)
    var firstKernel = TimerKernel(host, process, thread: 0)
    var secondKernel = TimerKernel(host, process, thread: 1)
    let port = firstKernel.kernel.create()
    let firstTimer = firstKernel.timer(clock: .boot)
    let secondTimer = secondKernel.timer(clock: .boot)
    XCTAssertEqual(firstKernel.set(firstTimer, at: 150, port: port, key: 6), 0)
    XCTAssertEqual(secondKernel.set(secondTimer, at: 180, port: port, key: 7), 0)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 150)
    XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 1), 180)

    try withLane { lane in
      let storage = UnsafeMutableBufferPointer<KernelTimerDeadlineLaneSource>.allocate(capacity: 2)
      var initialized = 0
      defer {
        if initialized != 0 { storage.baseAddress?.deinitialize(count: initialized) }
        storage.deallocate()
      }
      guard
        let first = KernelTimerDeadlineRouter(
          lane: &lane, shard: 0, token: 27, timers: UnsafePointer(host.timers))
      else {
        XCTFail("the first timer deadline router was refused")
        return
      }
      storage.initializeElement(at: 0, to: first.laneSource)
      initialized = 1
      guard
        let second = KernelTimerDeadlineRouter(
          lane: &lane, shard: 1, token: 28, timers: UnsafePointer(host.timers))
      else {
        XCTFail("the second timer deadline router was refused")
        return
      }
      storage.initializeElement(at: 1, to: second.laneSource)
      initialized = 2

      let sources = UnsafeBufferPointer(storage)
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware(counter: 10)
      let initial = try XCTUnwrap(
        reprogramKernelTimerDeadlineLaneAfterSleep(
          lane: &lane, sources: sources, timers: UnsafePointer(host.timers),
          clock: clock, hardware: &hardware))
      XCTAssertEqual(
        initial,
        KernelTimerDeadlineResumePass(
          sources: 2, republished: 2,
          comparator: .armed(counter: 150, changed: true, uncertain: false)))
      XCTAssertEqual(hardware.programs, 1)
      XCTAssertEqual(hardware.programmed, 150)

      host.timers.pointee.systemSlept(for: 1000)
      XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 0), 0)
      XCTAssertEqual(host.timers.pointee.nextDeadline(shard: 1), 0)
      let programsBeforeResume = hardware.programs
      let cancelsBeforeResume = hardware.cancels
      let resumed = try XCTUnwrap(
        reprogramKernelTimerDeadlineLaneAfterSleep(
          lane: &lane, sources: sources, timers: UnsafePointer(host.timers),
          clock: clock, hardware: &hardware))
      XCTAssertEqual(
        resumed,
        KernelTimerDeadlineResumePass(sources: 2, republished: 2, comparator: .fireNow))
      XCTAssertEqual(hardware.programs, programsBeforeResume)
      XCTAssertEqual(hardware.cancels, cancelsBeforeResume + 1)
      XCTAssertNil(hardware.programmed)
    }

    _ = firstKernel.context.fire(shard: 0)
    _ = firstKernel.context.fire(shard: 1)
    XCTAssertEqual(firstKernel.take(port, max: 4).map(\.key), [6, 7])
  }

  /// Validation of a resume source-record set is a separate pass. A key
  /// registered in another lane refuses the whole resume before any center
  /// publication or comparator write, so a routing mistake cannot leave half
  /// of one lane's post-sleep state standing behind an unowned key.
  func testResumeRepublicationRefusesAForeignLaneKeyBeforeTouchingTheLane() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer(clock: .boot)
    XCTAssertEqual(kernel.set(timer, at: 150, port: port, key: 6), 0)

    try withLane { owningLane in
      try withLane { foreignLane in
        let storage = UnsafeMutableBufferPointer<KernelTimerDeadlineLaneSource>.allocate(capacity: 1)
        var initialized = false
        defer {
          if initialized { storage.baseAddress?.deinitialize(count: 1) }
          storage.deallocate()
        }
        guard
          let router = KernelTimerDeadlineRouter(
            lane: &owningLane, shard: 0, token: 27, timers: UnsafePointer(host.timers))
        else {
          XCTFail("valid timer deadline router was refused")
          return
        }
        storage.initializeElement(at: 0, to: router.laneSource)
        initialized = true

        let sources = UnsafeBufferPointer(storage)
        let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
        var hardware = TimerDeadlineHardware(counter: 10)
        XCTAssertNil(
          reprogramKernelTimerDeadlineLaneAfterSleep(
            lane: &foreignLane, sources: sources, timers: UnsafePointer(host.timers),
            clock: clock, hardware: &hardware))
        XCTAssertEqual(hardware.programs, 0)
        XCTAssertEqual(hardware.cancels, 0)
        let now = try XCTUnwrap(clock.read(counter: 10))
        XCTAssertNil(foreignLane.nextDeadline(at: now))

        let correct = try XCTUnwrap(
          reprogramKernelTimerDeadlineLaneAfterSleep(
            lane: &owningLane, sources: sources, timers: UnsafePointer(host.timers),
            clock: clock, hardware: &hardware))
        XCTAssertEqual(correct.sources, 1)
        XCTAssertEqual(correct.republished, 1)
        XCTAssertEqual(
          correct.comparator, .armed(counter: 150, changed: true, uncertain: false))
      }
    }
  }

  /// The copyable resume record's token is validated as well as its key. A
  /// mismatched token is refused before publication or comparator mutation,
  /// preventing a fixed assignment array with torn rendezvous evidence from
  /// republishing a shard through an unrelated registration.
  func testResumeRepublicationRefusesAMismatchedTokenBeforeTouchingTheLane() throws {
    let host = Host(channels: 1, timerShards: 1)
    host.manualClock.store(10, ordering: .relaxed)
    var kernel = TimerKernel(host, host.process(handles: 16))
    let port = kernel.kernel.create()
    let timer = kernel.timer(clock: .boot)
    XCTAssertEqual(kernel.set(timer, at: 150, port: port, key: 6), 0)

    try withLane { lane in
      guard
        let router = KernelTimerDeadlineRouter(
          lane: &lane, shard: 0, token: 27, timers: UnsafePointer(host.timers))
      else {
        XCTFail("valid timer deadline router was refused")
        return
      }
      let wrong = [
        KernelTimerDeadlineLaneSource(shard: 0, token: 28, source: router.source)
      ]
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware(counter: 10)
      XCTAssertNil(
        wrong.withUnsafeBufferPointer { sources in
          reprogramKernelTimerDeadlineLaneAfterSleep(
            lane: &lane, sources: sources, timers: UnsafePointer(host.timers),
            clock: clock, hardware: &hardware)
        })
      XCTAssertEqual(hardware.programs, 0)
      XCTAssertEqual(hardware.cancels, 0)
      let now = try XCTUnwrap(clock.read(counter: 10))
      XCTAssertNil(lane.nextDeadline(at: now))

      let correct = [router.laneSource]
      let pass = try correct.withUnsafeBufferPointer { sources in
        try XCTUnwrap(
          reprogramKernelTimerDeadlineLaneAfterSleep(
            lane: &lane, sources: sources, timers: UnsafePointer(host.timers),
            clock: clock, hardware: &hardware))
      }
      XCTAssertEqual(pass.republished, 1)
      XCTAssertEqual(
        pass.comparator, .armed(counter: 150, changed: true, uncertain: false))
    }
  }

  /// CPU-offline migration can leave a lane with no timer-object shard while
  /// still leaving its own scheduler and queue deadlines in the same center.
  /// An empty source-record buffer is therefore a valid resume input: no
  /// shard work is invented, but the lane's comparator is still replanned
  /// once from its complete center.
  func testResumeRepublicationWithNoShardStillReplansTheLaneComparatorOnce() throws {
    let host = Host(channels: 1, timerShards: 1)
    try withLane { lane in
      let sources = UnsafeBufferPointer<KernelTimerDeadlineLaneSource>(start: nil, count: 0)
      let clock = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
      var hardware = TimerDeadlineHardware(counter: 10)
      let pass = try XCTUnwrap(
        reprogramKernelTimerDeadlineLaneAfterSleep(
          lane: &lane, sources: sources, timers: UnsafePointer(host.timers),
          clock: clock, hardware: &hardware))
      XCTAssertEqual(
        pass,
        KernelTimerDeadlineResumePass(
          sources: 0, republished: 0,
          comparator: .idle(cancelled: false, uncertain: false)))
      XCTAssertEqual(hardware.programs, 0)
      XCTAssertEqual(hardware.cancels, 0)
    }
  }
}
