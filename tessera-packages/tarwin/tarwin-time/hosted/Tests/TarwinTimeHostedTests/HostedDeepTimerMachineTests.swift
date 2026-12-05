import Foundation
import Synchronization
import TarwinArchHostedMachine
import TarwinTime
import TarwinTimeDeep
import TarwinTimeHosted
import XCTest

private let clockResource: UInt64 = 0x436f_6f63_6b
private let powerResource: UInt64 = 0x506f_7765_72
private let second: UInt64 = 1_000_000_000

/// Pinned storage for one lane and one UTC queue, valid for the lifetime of
/// the test that allocates it. Kernel lanes and queues are pinned objects;
/// the heap stands for that pinning here so the host threads of different
/// CPUs can each serialize their own lane exactly as a kernel lane owner
/// would. Access is serialized by the test: one lane is only ever touched
/// from its owning CPU's thread.
private final class LaneStorage: @unchecked Sendable {
  var monotonicSlots: UnsafeMutableBufferPointer<TimerSlot>
  var bootSlots: UnsafeMutableBufferPointer<TimerSlot>
  var centerSlots: UnsafeMutableBufferPointer<DeepDeadlineSlot>
  var utcSlots: UnsafeMutableBufferPointer<TimerSlot>
  var lane: UnsafeMutablePointer<DeepTimerLane>
  var utcQueue: UnsafeMutablePointer<DeepUTCTimerQueue>
  var utcSourceKey: DeepDeadlineKey?

  init?(laneIdentitiesBase base: UInt64, utcIdentity: UInt64) {
    monotonicSlots = .allocate(capacity: 4)
    bootSlots = .allocate(capacity: 4)
    centerSlots = .allocate(capacity: 4)
    utcSlots = .allocate(capacity: 4)
    for index in 0..<4 {
      monotonicSlots.initializeElement(at: index, to: TimerSlot())
      bootSlots.initializeElement(at: index, to: TimerSlot())
      centerSlots.initializeElement(at: index, to: DeepDeadlineSlot())
      utcSlots.initializeElement(at: index, to: TimerSlot())
    }
    lane = .allocate(capacity: 1)
    utcQueue = .allocate(capacity: 1)
    guard let identities = DeepTimerLaneIdentities(
      monotonicQueue: base, bootQueue: base + 11, center: base + 22),
      let madeLane = unsafe DeepTimerLane(
        monotonicStorage: monotonicSlots, bootStorage: bootSlots,
        centerStorage: centerSlots, identities: identities, wakesSystem: true),
      let madeQueue = unsafe DeepUTCTimerQueue(
        storage: utcSlots, identity: utcIdentity, wakesSystem: true)
    else { return nil }
    lane.initialize(to: consume madeLane)
    utcQueue.initialize(to: consume madeQueue)
  }

  /// Register the queue as the lane's external Boot-domain source once.
  func bindUTCSource() {
    utcSourceKey = lane.pointee.registerDeadlineSource(token: 71, domain: .boot)
  }

  /// The external republication a clock transition owes this lane's UTC
  /// queue: the wall-clock deadlines do not move, their Boot projection
  /// does, inside the same snapshot as the lane-owned half.
  func republishUTC(_ lane: inout DeepTimerLane, _ clocks: SystemClocks, _ counter: UInt64) -> Bool {
    guard let key = utcSourceKey else { return false }
    return utcQueue.pointee.publish(into: &lane, key: key, clock: clocks, counter: counter)
  }
}

/// One recorded interrupt delivery.
private final class InterruptLog: @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [(Int, HostedInterruptSource)] = []

  func add(cpu: Int, source: HostedInterruptSource) {
    lock.lock()
    entries.append((cpu, source))
    lock.unlock()
  }

  func timerCount(for cpu: Int) -> Int {
    lock.lock()
    defer { lock.unlock() }
    return entries.filter { $0.0 == cpu && $0.1 == .timer }.count
  }
}

/// The shared pinned clock and rendezvous both CPU threads reach. The
/// rendezvous orders every access: the initiating CPU publishes before any
/// kick, and a target CPU reads only after its kick.
private final class MachineClockRig: @unchecked Sendable {
  let clock: UnsafeMutablePointer<DeepTimePageClock>
  let rendezvous: UnsafeMutablePointer<DeepClockRefreshRendezvous>

  init?(
    clock: UnsafeMutablePointer<DeepTimePageClock>,
    rendezvous: UnsafeMutablePointer<DeepClockRefreshRendezvous>
  ) {
    self.clock = clock
    self.rendezvous = rendezvous
  }
}

final class HostedDeepTimerMachineTests: XCTestCase {
  private func makeClock(
    page: UnsafeMutableRawBufferPointer, originCounter: UInt64 = 0
  ) -> UnsafeMutablePointer<DeepTimePageClock>? {
    guard let start = DeepClockStart(
      calibration: CalibratedCounter(frequency: second, evidence: .reported),
      reference: nil, originCounter: originCounter),
      let clock = unsafe DeepTimePageClock(
        freshPage: page, start: start, clockResource: clockResource,
        powerResource: powerResource, verificationCounter: originCounter)
    else { return nil }
    let pointer = UnsafeMutablePointer<DeepTimePageClock>.allocate(capacity: 1)
    pointer.initialize(to: consume clock)
    return pointer
  }

  private func makeRendezvous(cpuCount: Int) -> UnsafeMutablePointer<DeepClockRefreshRendezvous>? {
    let states = UnsafeMutableBufferPointer<DeepClockRefreshCpuState>.allocate(capacity: cpuCount)
    for index in states.indices {
      states.initializeElement(at: index, to: DeepClockRefreshCpuState())
    }
    let references = UnsafeMutableBufferPointer<DeepClockRefreshCpuReference>.allocate(
      capacity: cpuCount)
    for index in states.indices {
      references.initializeElement(
        at: index, to: DeepClockRefreshCpuReference(UnsafePointer(states.baseAddress! + index)))
    }
    let scratch = UnsafeMutableBufferPointer<Int>.allocate(capacity: cpuCount)
    scratch.initialize(repeating: 0)
    guard let made = DeepClockRefreshRendezvous(
      cpus: UnsafeBufferPointer(references), targetScratch: scratch)
    else { return nil }
    let pointer = UnsafeMutablePointer<DeepClockRefreshRendezvous>.allocate(capacity: 1)
    pointer.initialize(to: consume made)
    return pointer
  }

  // MARK: One CPU, real comparator

  /// A lane's boot timer is programmed on the machine comparator of the CPU
  /// that owns the lane, fires exactly when the machine counter crosses the
  /// closing window and never before, and drains with its exact cookie.
  func testBootTimerFiresThroughTheMachineComparatorAtItsExactWindow() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let log = InterruptLog()
    machine.setInterruptHandler { interrupt in log.add(cpu: interrupt.cpu, source: interrupt.source) }
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    let clock = try XCTUnwrap(makeClock(page: page))
    let storage = try XCTUnwrap(LaneStorage(laneIdentitiesBase: 11, utcIdentity: 101))

    try machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      let counter = hardware.readCounter()
      let snapshot = clock.pointee.withKernelClocks(counter: counter) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        storage.lane.pointee.arm(
          on: .boot, deadline: 5 * second, clock: clocks, counter: counter,
          tolerance: .strict, cookie: 55))
      XCTAssertEqual(
        storage.lane.pointee.replanComparator(clock: clocks, hardware: &hardware),
        .armed(counter: 5 * second, changed: true, uncertain: false),
        "boot time and counter ticks are one to one at the machine's frequency")

      machine.advanceCounter(by: 5 * second - 1)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 0, "the comparator cannot fire before the window closes")

      machine.advanceCounter(by: 1)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 1)

      var expirations = Array(
        repeating: DeepTimerExpiration(domain: .boot, expiration: TimerExpiration(
          cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 4)
      let service = expirations.withUnsafeMutableBufferPointer { output in
        unsafe storage.lane.pointee.serviceComparatorInterrupt(
          clock: clocks, hardware: &hardware, into: output)
      }
      XCTAssertEqual(service.drained, 1)
      XCTAssertEqual(expirations[0].expiration.cookie, 55)
      XCTAssertEqual(expirations[0].expiration.firedAt, 5 * second)
      XCTAssertEqual(
        service.update, .idle(cancelled: false, uncertain: false),
        "no further deadline stands, nothing is reprogrammed")
    }
  }

  // MARK: Two CPUs, one machine clock transition

  /// A UTC step on one CPU is machine-complete only after the remote CPU's
  /// lane has recomputed its wall-clock projections and reprogrammed its own
  /// architectural comparator; both CPUs then deliver their timers at the
  /// corrected instant, never at the pre-step one.
  func testUTCStepRendezvousRepairsRemoteComparatorBeforeCompletion() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    let log = InterruptLog()
    machine.setInterruptHandler { interrupt in log.add(cpu: interrupt.cpu, source: interrupt.source) }
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    let clock = try XCTUnwrap(makeClock(page: page))
    let rendezvous = try XCTUnwrap(makeRendezvous(cpuCount: 2))
    let rig = try XCTUnwrap(MachineClockRig(clock: clock, rendezvous: rendezvous))
    let storage0 = try XCTUnwrap(LaneStorage(laneIdentitiesBase: 11, utcIdentity: 101))
    let storage1 = try XCTUnwrap(LaneStorage(laneIdentitiesBase: 1_011, utcIdentity: 202))
    storage0.bindUTCSource()
    storage1.bindUTCSource()
    XCTAssertNotNil(storage0.utcSourceKey)
    XCTAssertNotNil(storage1.utcSourceKey)

    // UTC starts at one second so wall-clock timers can arm; the kernel
    // clock carries it before any CPU lane's first programming here.
    machine.run(cpu: 0) {
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      XCTAssertTrue(clock.pointee.stepUTC(
        to: second, counter: hardware.readCounter(), authorizedBy: clockResource))
    }

    // Arm one strict UTC timer per queue at wall now + ten seconds. The
    // pre-step Boot projection closes at counter 10 s on both lanes.
    let snapshot = machine.run(cpu: 0) {
      clock.pointee.withKernelClocks(counter: machine.counter()) { clocks, _ in clocks }
    } ?? nil
    let clocks = try XCTUnwrap(snapshot)
    _ = try XCTUnwrap(
      storage0.utcQueue.pointee.arm(
        deadlineUTC: 11 * second, clock: clocks, counter: 0, tolerance: .strict, cookie: 10))
    _ = try XCTUnwrap(
      storage1.utcQueue.pointee.arm(
        deadlineUTC: 11 * second, clock: clocks, counter: 0, tolerance: .strict, cookie: 20))
    XCTAssertTrue(storage0.republishUTC(&storage0.lane.pointee, clocks, 0))
    XCTAssertTrue(storage1.republishUTC(&storage1.lane.pointee, clocks, 0))

    let done = Atomic<Bool>(false)
    let ready = Atomic<Bool>(false)
    let serviced = Atomic<UInt64>(0)
    let remoteStorage = storage1

    // CPU 1 lives on its own host thread and serves only its own lane,
    // exactly as the target-CPU half of the rendezvous requires.
    let remote = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      if let snapshot = rig.clock.pointee.withKernelClocks(
        counter: hardware.readCounter(), { clocks, _ in clocks }) {
        _ = remoteStorage.lane.pointee.replanComparator(clock: snapshot, hardware: &hardware)
      }
      // The initial program is visible before the step's publication can be
      // written, so the snapshot read never races the clock writer.
      ready.store(true, ordering: .releasing)
      while !done.load(ordering: .acquiring) {
        machine.waitForInterrupt()
        guard rig.rendezvous.pointee.requestedRefresh(on: 1) != nil else { continue }
        let outcome = deepServeClockRefresh(
          on: 1, clock: rig.clock.pointee, lane: &remoteStorage.lane.pointee,
          hardware: &hardware, rendezvous: rig.rendezvous.pointee,
          republishExternal: { lane, clocks, counter in
            remoteStorage.republishUTC(&lane, clocks, counter)
          })
        if case .acknowledged(let ticket, _) = outcome {
          serviced.store(ticket, ordering: .releasing)
        }
      }
    })

    let readyDeadline = Date(timeIntervalSinceNow: 10)
    while !ready.load(ordering: .acquiring), Date() < readyDeadline { usleep(200) }
    XCTAssertTrue(ready.load(ordering: .acquiring), "CPU 1 came up and programmed its lane")

    // Everything CPU 0 does from here is one uninterrupted residence on the
    // CPU: leaving and re-entering would reset its comparator, exactly as
    // hardware losing power would.
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      if let snapshot = rig.clock.pointee.withKernelClocks(
        counter: hardware.readCounter(), { clocks, _ in clocks }) {
        _ = storage0.lane.pointee.replanComparator(clock: snapshot, hardware: &hardware)
      }
      let targets = [0, 1]
      let result = targets.withUnsafeBufferPointer { targetBuffer in
        unsafe deepStepUTCAndRefreshMachine(
          to: 4 * second, clock: &rig.clock.pointee, lane: &storage0.lane.pointee,
          hardware: &hardware, authorizedBy: clockResource,
          rendezvous: rig.rendezvous.pointee,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { cpu, _ in machine.sendReschedule(to: cpu) },
          republishExternal: { lane, clocks, counter in
            storage0.republishUTC(&lane, clocks, counter)
          })
      }
      guard case .pending(let ticket, let local) = result else {
        XCTFail("a two-target rendezvous starts pending, got \(result)")
        return
      }
      XCTAssertTrue(local.publicationsCurrent)

      // Completion waits for the exact ticket the remote CPU acknowledges
      // after its own comparator repair; it cannot be observed before.
      var completion = rig.rendezvous.pointee.completion()
      let waitDeadline = Date(timeIntervalSinceNow: 10)
      while Date() < waitDeadline {
        if case .complete = completion { break }
        usleep(500)
        completion = rig.rendezvous.pointee.completion()
      }
      XCTAssertEqual(completion, .complete(ticket))
      XCTAssertEqual(serviced.load(ordering: .acquiring), ticket)

      // The step moved UTC from 1 s to 4 s of the same wall clock, so the
      // deadline at wall 11 s now closes at boot/counter 7 s, not 10 s.
      machine.advanceCounter(by: 7 * second - 1)
      machine.pollInterrupts()
      usleep(20_000)
      XCTAssertEqual(log.timerCount(for: 0), 0,
        "the reprogrammed comparator cannot fire before the corrected window")
      XCTAssertEqual(log.timerCount(for: 1), 0,
        "the remote comparator is corrected, not left at the pre-step window end")

      machine.advanceCounter(by: 1)
      machine.pollInterrupts()
      // CPU 1's delivery runs on its own thread once the counter broadcast
      // ends its wait.
      usleep(20_000)
      XCTAssertEqual(log.timerCount(for: 0), 1, "CPU 0 fires at the corrected instant")
      XCTAssertEqual(log.timerCount(for: 1), 1,
        "CPU 1 fires at the corrected instant on its own comparator")
    }

    done.store(true, ordering: .releasing)
    _ = machine.sendReschedule(to: 1)
    remote.join()
  }
}
