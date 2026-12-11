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
/// would. Access is serialized by the test: owner-local cases touch a lane only
/// from its owning CPU's thread, while remote-mutation cases hold an explicit
/// lane lock around owner and foreign accesses.
private final class LaneStorage: @unchecked Sendable {
  var monotonicSlots: UnsafeMutableBufferPointer<TimerSlot>
  var bootSlots: UnsafeMutableBufferPointer<TimerSlot>
  var centerSlots: UnsafeMutableBufferPointer<DeepDeadlineSlot>
  var utcSlots: UnsafeMutableBufferPointer<TimerSlot>
  var lane: UnsafeMutablePointer<DeepTimerLane>
  var utcQueue: UnsafeMutablePointer<DeepUTCTimerQueue>
  var utcSourceKey: DeepDeadlineKey?
  let utcIdentity: UInt64

  init?(laneIdentitiesBase base: UInt64, utcIdentity: UInt64) {
    self.utcIdentity = utcIdentity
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
    utcSourceKey = lane.pointee.registerDeadlineSource(token: utcIdentity, domain: .boot)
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

/// A clock pointer whose publication protocol is already safe for machine
/// threads. The wrapper makes that lifecycle and synchronization explicit to
/// Swift concurrency instead of capturing the raw pointer in a CPU closure.
private final class HostedClockHandle: @unchecked Sendable {
  let clock: UnsafeMutablePointer<DeepTimePageClock>

  init(clock: UnsafeMutablePointer<DeepTimePageClock>) {
    self.clock = clock
  }
}

/// The timer expirations and comparator updates CPU 1 services. The hosting
/// thread and the test thread synchronize through this lock rather than
/// inferring lane state while the owner is mutating it.
private final class TimerDeliveryLog: @unchecked Sendable {
  private let lock = NSLock()
  private var expirations: [DeepTimerExpiration] = []
  private var updates: [DeepTicklessUpdate] = []

  func add(expirations drained: [DeepTimerExpiration], update: DeepTicklessUpdate) {
    lock.lock()
    expirations.append(contentsOf: drained)
    updates.append(update)
    lock.unlock()
  }

  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return expirations.count
  }

  func cookie(at index: Int) -> UInt64? {
    lock.lock()
    defer { lock.unlock() }
    guard expirations.indices.contains(index) else { return nil }
    return expirations[index].expiration.cookie
  }

  func firedAt(at index: Int) -> UInt64? {
    lock.lock()
    defer { lock.unlock() }
    guard expirations.indices.contains(index) else { return nil }
    return expirations[index].expiration.firedAt
  }

  func update(at index: Int) -> DeepTicklessUpdate? {
    lock.lock()
    defer { lock.unlock() }
    guard updates.indices.contains(index) else { return nil }
    return updates[index]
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
        powerResource: powerResource, verificationCounter: { originCounter })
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
    let remoteUTCKey = try XCTUnwrap(storage1.utcSourceKey)
    let localUTCKey = try XCTUnwrap(storage0.utcSourceKey)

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
        let outcome = remoteStorage.utcQueue.pointee.serveClockRefresh(
          on: 1, clock: rig.clock.pointee, into: &remoteStorage.lane.pointee,
          key: remoteUTCKey, hardware: &hardware, rendezvous: rig.rendezvous.pointee)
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
        unsafe storage0.utcQueue.pointee.stepUTCAndRefreshMachine(
          to: 4 * second, clock: &rig.clock.pointee, into: &storage0.lane.pointee,
          key: localUTCKey, hardware: &hardware, authorizedBy: clockResource,
          rendezvous: rig.rendezvous.pointee,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { cpu, _ in machine.sendReschedule(to: cpu) })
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

  // MARK: Two CPUs, one machine sleep and resume

  /// System sleep is machine-complete only after every CPU has disarmed its
  /// architectural comparator, and resume is complete only after every CPU
  /// has reprogrammed its own comparator in the new epoch. The timer used
  /// here needs the same compare word after the sleep as before it, while
  /// the machine really withdrew that program for the suspended idle; a
  /// lane that confused its bookkeeping with hardware state would leave the
  /// timer silent at the deadline. Monotonic stands still across the sleep
  /// while Boot and the hosted counter advance together.
  func testMachineSuspendResumeDisarmsAndRepairsEveryComparator() throws {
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

    let initial = try XCTUnwrap(
      clock.pointee.withKernelClocks(counter: 0) { clocks, _ in clocks })
    let deadline = 10 * second
    _ = try XCTUnwrap(
      storage0.lane.pointee.arm(
        on: .boot, deadline: deadline, clock: initial, counter: 0,
        tolerance: .strict, cookie: 110, wakeSource: true))
    _ = try XCTUnwrap(
      storage1.lane.pointee.arm(
        on: .boot, deadline: deadline, clock: initial, counter: 0,
        tolerance: .strict, cookie: 210, wakeSource: true))

    // Both lanes owe the same Boot wake instant. The independent alarm is
    // programmed from the package sleep plan, not rederived by the test.
    var owed = SystemSleepTimers()
    storage0.lane.pointee.includeSleepTimers(in: &owed, clock: initial, counter: 0)
    storage1.lane.pointee.includeSleepTimers(in: &owed, clock: initial, counter: 0)
    guard case .alarm(let wakeAlarm, let wakeBoot) = deepSleepClockPlan(
      clock: initial, counter: 0, owed: owed)
    else {
      XCTFail("two admissible Boot wake timers must produce one alarm")
      return
    }
    XCTAssertEqual(wakeBoot, deadline)
    XCTAssertEqual(wakeAlarm, deadline, "Boot and counter ticks begin one to one")

    enum ServePhase: UInt64 {
      case none = 0
      case suspend = 1
      case resume = 2
    }
    let phase = Atomic<UInt64>(ServePhase.none.rawValue)
    let done = Atomic<Bool>(false)
    let ready = Atomic<Bool>(false)
    let suspendServiced = Atomic<UInt64>(0)
    let resumeServiced = Atomic<UInt64>(0)
    let remoteDisarmed = Atomic<Bool>(false)
    let remoteStorage = storage1

    // CPU 1 owns only its own lane. While the machine is awake it services
    // clock rendezvous tickets; while it is suspend-parked the machine
    // itself stops the thread inside the park interrupt exactly as hardware
    // stops executing the CPU.
    let remote = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      if let snapshot = rig.clock.pointee.withKernelClocks(
        counter: hardware.readCounter(), { clocks, _ in clocks }) {
        _ = remoteStorage.lane.pointee.replanComparator(clock: snapshot, hardware: &hardware)
      }
      ready.store(true, ordering: .releasing)
      while !done.load(ordering: .acquiring) {
        machine.waitForInterrupt()
        guard rig.rendezvous.pointee.requestedRefresh(on: 1) != nil else { continue }
        switch phase.load(ordering: .acquiring) {
        case ServePhase.suspend.rawValue:
          let outcome = deepServeClockSuspend(
            on: 1, lane: &remoteStorage.lane.pointee, hardware: &hardware,
            rendezvous: rig.rendezvous.pointee)
          if case .acknowledged(let ticket, let disarmed) = outcome {
            remoteDisarmed.store(disarmed, ordering: .releasing)
            suspendServiced.store(ticket, ordering: .releasing)
          }
        case ServePhase.resume.rawValue:
          let outcome = deepServeClockResumeRefresh(
            on: 1, clock: rig.clock.pointee, lane: &remoteStorage.lane.pointee,
            hardware: &hardware, rendezvous: rig.rendezvous.pointee)
          if case .acknowledged(let ticket, _) = outcome {
            resumeServiced.store(ticket, ordering: .releasing)
          }
        default:
          continue
        }
      }
    })
    defer {
      done.store(true, ordering: .releasing)
      _ = machine.sendReschedule(to: 1)
      remote.join()
    }

    let readyDeadline = Date(timeIntervalSinceNow: 10)
    while !ready.load(ordering: .acquiring), Date() < readyDeadline { usleep(200) }
    XCTAssertTrue(ready.load(ordering: .acquiring), "CPU 1 programmed its initial timer")

    // CPU 0 remains resident for the whole machine transition. Leaving and
    // re-entering would itself discard the hosted comparator, which is not
    // the evidence this test is taking.
    try machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      XCTAssertEqual(
        storage0.lane.pointee.replanComparator(clock: initial, hardware: &hardware),
        .armed(counter: deadline, changed: true, uncertain: false))
      let before = try XCTUnwrap(rig.clock.pointee.read(counter: { hardware.readCounter() }))
      let targets = [0, 1]

      func finishRendezvous(_ ticket: UInt64, alreadyComplete: Bool) -> DeepClockRefreshCompletion {
        if alreadyComplete { return .complete(ticket) }
        var completion = rig.rendezvous.pointee.completion()
        let waitDeadline = Date(timeIntervalSinceNow: 10)
        while Date() < waitDeadline {
          if case .complete = completion { break }
          usleep(500)
          completion = rig.rendezvous.pointee.completion()
        }
        return completion
      }

      // The suspend publication is irreversible: both CPUs must acknowledge
      // comparator disarm before the machine may park the secondary.
      phase.store(ServePhase.suspend.rawValue, ordering: .releasing)
      let suspendResult = targets.withUnsafeBufferPointer { targetBuffer in
        unsafe deepSuspendClockAndDisarmMachine(
          clock: &rig.clock.pointee, lane: &storage0.lane.pointee,
          hardware: &hardware, authorizedBy: powerResource,
          rendezvous: rig.rendezvous.pointee,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { cpu, _ in machine.sendReschedule(to: cpu) })
      }
      let suspendTicket: UInt64
      let suspendAlreadyComplete: Bool
      switch suspendResult {
      case .complete(let ticket, let localDisarmed):
        XCTAssertTrue(localDisarmed)
        suspendTicket = ticket
        suspendAlreadyComplete = true
      case .pending(let ticket, let localDisarmed):
        XCTAssertTrue(localDisarmed)
        suspendTicket = ticket
        suspendAlreadyComplete = false
      default:
        XCTFail("the suspend rendezvous did not start: \(suspendResult)")
        return
      }
      XCTAssertEqual(
        finishRendezvous(suspendTicket, alreadyComplete: suspendAlreadyComplete),
        .complete(suspendTicket))
      XCTAssertEqual(suspendServiced.load(ordering: .acquiring), suspendTicket)
      XCTAssertTrue(remoteDisarmed.load(ordering: .acquiring))
      XCTAssertNil(rig.clock.pointee.read(counter: { hardware.readCounter() }),
        "process clock reads are absent while the machine sleeps")

      // Park the secondary, put memory in self-refresh and enter the boot
      // CPU's deepest idle. The timer's alarm is armed for 10 s, but an
      // external wake at 5 s ends this sleep early; the not-yet-due timer
      // must still be reprogrammed after resume.
      XCTAssertTrue(machine.parkSecondaryCPUs(withinHostNanos: second))
      XCTAssertTrue(machine.enterMemorySelfRefresh())
      let stoppedAt = machine.counter()
      XCTAssertTrue(machine.armWakeAlarm(wakeAlarm, target: 0))
      let prior = machine.maskInterrupts()
      let waker = Thread {
        usleep(20_000)
        machine.advanceCounter(by: 5 * second)
        _ = machine.kickWake(0)
      }
      waker.start()
      machine.waitForWake()
      machine.restoreInterrupts(prior)
      machine.cancelWakeAlarm()
      let slept = machine.counter() - stoppedAt
      XCTAssertEqual(slept, 5 * second)
      XCTAssertTrue(machine.exitMemorySelfRefresh())
      XCTAssertTrue(machine.resumeSecondaryCPUs())

      // Resume completion is exact remote repair evidence. CPU 1's lane
      // publishes the same Boot deadline in the new epoch and programs its
      // own comparator before its acknowledgment can complete the ticket.
      phase.store(ServePhase.resume.rawValue, ordering: .releasing)
      let resumeResult = targets.withUnsafeBufferPointer { targetBuffer in
        unsafe deepResumeClockAndRefreshMachine(
          sleptNS: slept, clock: &rig.clock.pointee, lane: &storage0.lane.pointee,
          hardware: &hardware, authorizedBy: powerResource,
          rendezvous: rig.rendezvous.pointee,
          initiatingCpu: 0, targets: targetBuffer,
          kick: { cpu, _ in machine.sendReschedule(to: cpu) })
      }
      let resumeTicket: UInt64
      let resumeAlreadyComplete: Bool
      switch resumeResult {
      case .complete(let ticket, let local):
        XCTAssertTrue(local.publicationsCurrent)
        XCTAssertEqual(
          local.comparator, .armed(counter: deadline, changed: true, uncertain: false))
        resumeTicket = ticket
        resumeAlreadyComplete = true
      case .pending(let ticket, let local):
        XCTAssertTrue(local.publicationsCurrent)
        XCTAssertEqual(
          local.comparator, .armed(counter: deadline, changed: true, uncertain: false))
        resumeTicket = ticket
        resumeAlreadyComplete = false
      default:
        XCTFail("the resume rendezvous did not start: \(resumeResult)")
        return
      }
      XCTAssertEqual(
        finishRendezvous(resumeTicket, alreadyComplete: resumeAlreadyComplete),
        .complete(resumeTicket))
      XCTAssertEqual(resumeServiced.load(ordering: .acquiring), resumeTicket)

      let after = try XCTUnwrap(rig.clock.pointee.read(counter: { hardware.readCounter() }))
      XCTAssertEqual(after.monotonic, before.monotonic)
      XCTAssertEqual(after.boot, before.boot + slept)

      // Neither comparator may fire before the closing window. At exactly
      // that window both machines deliver independently: the program was
      // present on each CPU even though its value is unchanged from before
      // the sleep.
      machine.advanceCounter(by: deadline - machine.counter() - 1)
      machine.pollInterrupts()
      usleep(20_000)
      XCTAssertEqual(log.timerCount(for: 0), 0)
      XCTAssertEqual(log.timerCount(for: 1), 0)

      machine.advanceCounter(by: 1)
      machine.pollInterrupts()
      let fireDeadline = Date(timeIntervalSinceNow: 10)
      while log.timerCount(for: 1) == 0, Date() < fireDeadline { usleep(200) }
      XCTAssertEqual(log.timerCount(for: 0), 1)
      XCTAssertEqual(log.timerCount(for: 1), 1)
    }
  }

  // MARK: Coalescing and tickless machine evidence

  /// Section 17.2 rule 1 coalesces timers within their slack to minimize
  /// wake-ups, and rule 3 has no periodic tick: on the machine this means
  /// one comparator interrupt delivers every timer whose deadline the
  /// closing window has passed, delivery never happens before the window
  /// closes even when the deadline itself has already passed, and once the
  /// batch is drained the comparator stays disarmed no matter how far the
  /// counter runs. Three one-shot boot timers whose interactive-slack
  /// windows all intersect prove the whole contract end to end: exactly one
  /// interrupt, three cookies in one batch, silence afterwards.
  func testCoalescedTimersDrainInOneInterruptAndTheMachineNeverTicks() throws {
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

      // Interactive tolerance caps slack at one millisecond. The three
      // deadlines sit inside the first timer's window, so the earliest
      // closing window is the first timer's and every deadline has passed
      // when it closes.
      let first = 10 * second
      let millisecond: UInt64 = 1_000_000
      _ = try XCTUnwrap(
        storage.lane.pointee.arm(
          on: .boot, deadline: first, clock: clocks, counter: counter,
          tolerance: .interactive, cookie: 71))
      _ = try XCTUnwrap(
        storage.lane.pointee.arm(
          on: .boot, deadline: first + millisecond / 2, clock: clocks, counter: counter,
          tolerance: .interactive, cookie: 72))
      _ = try XCTUnwrap(
        storage.lane.pointee.arm(
          on: .boot, deadline: first + 9 * millisecond / 10, clock: clocks, counter: counter,
          tolerance: .interactive, cookie: 73))

      // The comparator programs the earliest closing window, not the
      // earliest deadline: coalescing defers delivery into the slack.
      XCTAssertEqual(
        storage.lane.pointee.replanComparator(clock: clocks, hardware: &hardware),
        .armed(counter: first + millisecond, changed: true, uncertain: false))

      // The counter crosses all three deadlines one tick before the window
      // closes. No interrupt may fire: delivery earlier than the closing
      // window is exactly the wake-up coalescing exists to avoid.
      machine.advanceCounter(by: first + millisecond - 1)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 0,
        "deadlines passing inside their slack never wake the machine early")

      machine.advanceCounter(by: 1)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 1,
        "one interrupt at the closing window, never one per timer")

      var expirations = Array(
        repeating: DeepTimerExpiration(domain: .boot, expiration: TimerExpiration(
          cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 4)
      let service = expirations.withUnsafeMutableBufferPointer { output in
        unsafe storage.lane.pointee.serviceComparatorInterrupt(
          clock: clocks, hardware: &hardware, into: output)
      }
      XCTAssertEqual(service.drained, 3,
        "the single wake-up delivers every timer the window covers")
      XCTAssertEqual(expirations[0].expiration.cookie, 71)
      XCTAssertEqual(expirations[1].expiration.cookie, 72)
      XCTAssertEqual(expirations[2].expiration.cookie, 73)
      XCTAssertEqual(expirations[0].expiration.firedAt, first + millisecond)
      XCTAssertEqual(expirations[2].expiration.firedAt, first + millisecond,
        "every coalesced timer is delivered at the one wake-up instant")
      XCTAssertEqual(
        service.update, .idle(cancelled: false, uncertain: false),
        "nothing remains armed: the comparator is off, not re-programmed")

      // Rule 3: with no deadline source published there is no periodic
      // tick. However far the counter runs, no further timer interrupt can
      // be delivered to this CPU.
      machine.advanceCounter(by: 60 * second)
      machine.pollInterrupts()
      machine.advanceCounter(by: 60 * second)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 1,
        "an idle machine never ticks after the batch is drained")
    }
  }

  // MARK: Two CPUs, one remote timer mutation

  /// A foreign CPU that arms an earlier timer receives kick evidence in the
  /// same serialized mutation, uses the machine's inter-processor interrupt,
  /// and the owning CPU repairs its own comparator before the new window can
  /// pass. The late timer already behind the old program remains owned by
  /// the lane and fires at its own exact closing window afterward.
  func testCrossCPUArmKickRepairsOwnerComparatorAndFiresExactly() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    let interrupts = InterruptLog()
    let deliveries = TimerDeliveryLog()
    machine.setInterruptHandler { interrupt in
      interrupts.add(cpu: interrupt.cpu, source: interrupt.source)
    }
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    let clock = try XCTUnwrap(makeClock(page: page))
    let storage = try XCTUnwrap(LaneStorage(laneIdentitiesBase: 1_011, utcIdentity: 202))
    let clockHandle = HostedClockHandle(clock: clock)
    let laneLock = NSLock()
    let ready = Atomic<Bool>(false)
    let done = Atomic<Bool>(false)
    let programmed = Atomic<UInt64>(0)

    let owner = try XCTUnwrap(machine.start(cpu: 1) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      laneLock.lock()
      let startCounter = hardware.readCounter()
      if let clocks = clockHandle.clock.pointee.withKernelClocks(counter: startCounter, { clocks, _ in clocks }) {
        _ = storage.lane.pointee.arm(
          on: .boot, deadline: 10 * second, clock: clocks, counter: startCounter,
          tolerance: .strict, cookie: 10)
        if case .armed(let compare, _, _) = storage.lane.pointee.replanComparator(
          clock: clocks, hardware: &hardware)
        {
          programmed.store(compare, ordering: .releasing)
        }
      }
      laneLock.unlock()
      ready.store(true, ordering: .releasing)

      var seenTimerInterrupts = 0
      while !done.load(ordering: .acquiring) {
        machine.waitForInterrupt()
        let timerInterrupts = interrupts.timerCount(for: 1)
        laneLock.lock()
        let counter = hardware.readCounter()
        guard let clocks = clockHandle.clock.pointee.withKernelClocks(counter: counter, { clocks, _ in clocks })
        else {
          laneLock.unlock()
          continue
        }
        if timerInterrupts != seenTimerInterrupts {
          seenTimerInterrupts = timerInterrupts
          var expirations = Array(
            repeating: DeepTimerExpiration(domain: .boot, expiration: TimerExpiration(
              cookie: 0, expirations: 0, firedAt: 0, more: false)),
            count: 4)
          let service = expirations.withUnsafeMutableBufferPointer { output in
            unsafe storage.lane.pointee.serviceComparatorInterrupt(
              clock: clocks, hardware: &hardware, into: output)
          }
          deliveries.add(
            expirations: Array(expirations.prefix(service.drained)), update: service.update)
          if case .armed(let compare, _, _) = service.update {
            programmed.store(compare, ordering: .releasing)
          }
        } else {
          let update = storage.lane.pointee.replanComparator(clock: clocks, hardware: &hardware)
          if case .armed(let compare, _, _) = update {
            programmed.store(compare, ordering: .releasing)
          }
        }
        laneLock.unlock()
      }
    })

    let readyDeadline = Date(timeIntervalSinceNow: 10)
    while !ready.load(ordering: .acquiring), Date() < readyDeadline { usleep(200) }
    XCTAssertTrue(ready.load(ordering: .acquiring), "CPU 1 programmed its initial lane deadline")
    XCTAssertEqual(programmed.load(ordering: .acquiring), 10 * second)

    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      let counter = machine.counter()
      let clocks = clockHandle.clock.pointee.withKernelClocks(counter: counter) { clocks, _ in clocks }
      XCTAssertNotNil(clocks)
      guard let clocks else { return }
      laneLock.lock()
      let result = storage.lane.pointee.armAndRemoteNeed(
        on: .boot, deadline: 2 * second, clock: clocks, counter: counter,
        tolerance: .strict, cookie: 20)
      laneLock.unlock()

      XCTAssertNotNil(result.mutation)
      XCTAssertEqual(
        result.need,
        DeepRemoteComparatorNeed(
          action: .reprogramEarlier(counter: 2 * second, programmed: 10 * second),
          uncertain: false))
      XCTAssertEqual(result.need?.requiresKick, true)
      XCTAssertTrue(machine.sendReschedule(to: 1))
    }

    let repairDeadline = Date(timeIntervalSinceNow: 10)
    while programmed.load(ordering: .acquiring) != 2 * second, Date() < repairDeadline {
      usleep(200)
    }
    XCTAssertEqual(programmed.load(ordering: .acquiring), 2 * second,
      "the owner reprogrammed its own comparator after the kick")

    machine.advanceCounter(by: 2 * second - 1)
    machine.pollInterrupts()
    usleep(20_000)
    XCTAssertEqual(interrupts.timerCount(for: 1), 0,
      "the repaired comparator cannot fire before the earlier window closes")

    machine.advanceCounter(by: 1)
    machine.pollInterrupts()
    let firstDeadline = Date(timeIntervalSinceNow: 10)
    while deliveries.count < 1, Date() < firstDeadline { usleep(200) }
    XCTAssertEqual(deliveries.count, 1)
    XCTAssertEqual(deliveries.cookie(at: 0), 20)
    XCTAssertEqual(deliveries.firedAt(at: 0), 2 * second)
    XCTAssertEqual(
      deliveries.update(at: 0), .armed(counter: 10 * second, changed: true, uncertain: false),
      "draining the remote arming preserves and reprograms the later timer")

    machine.advanceCounter(by: 8 * second)
    machine.pollInterrupts()
    let secondDeadline = Date(timeIntervalSinceNow: 10)
    while deliveries.count < 2, Date() < secondDeadline { usleep(200) }
    XCTAssertEqual(deliveries.count, 2)
    XCTAssertEqual(deliveries.cookie(at: 1), 10)
    XCTAssertEqual(deliveries.firedAt(at: 1), 10 * second)
    XCTAssertEqual(interrupts.timerCount(for: 1), 2,
      "each closing window causes exactly one architectural timer interrupt")

    done.store(true, ordering: .releasing)
    _ = machine.sendReschedule(to: 1)
    owner.join()
  }

  // MARK: CPU offline on the machine

  /// Produce real secondary-admission evidence with the peer serving its
  /// rounds from inside the asker's waiting, exactly as it would on its own
  /// CPU between the asker's bracketed counter reads.
  private func scriptedSecondaryProof(cpu: Int) -> DeepCounterEpochProof? {
    guard var sequencer = DeepCounterRoundSequencer() else { return nil }
    let exchange = CounterExchange()
    var now = UInt64(4_000_000)
    var served = UInt64(0)
    var looks = 0
    return deepAdmitSecondaryClockCPU(
      cpu: cpu, frequency: second, exchange: exchange, sequencer: &sequencer,
      counter: { now },
      waiting: {
        looks += 1
        now &+= 1_000_000
        if let round = exchange.answer(after: served, counter: { now }, waiting: { false }) {
          served = round
        }
        return looks < 100_000
      }
    ).proof
  }

  /// CPU-offline evacuation is exact machine behavior, not a host-model
  /// property: the departing CPU's comparator is disarmed on its own CPU,
  /// exact ownership of every lane-owned timer moves to the survivor in one
  /// serialized operation, the survivor's real machine comparator is
  /// programmed from the migrated windows, and each migrated timer fires
  /// through that comparator at the deadline it was armed with — never
  /// early, never dropped and never re-armed with recomputed slack.
  func testCPUOfflineEvacuationFiresMigratedTimersOnTheSurvivingMachineComparator() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 0)))
    let log = InterruptLog()
    machine.setInterruptHandler { interrupt in log.add(cpu: interrupt.cpu, source: interrupt.source) }
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    let clock = try XCTUnwrap(makeClock(page: page))

    let admissionSlots = UnsafeMutableBufferPointer<DeepClockAdmissionSlot>.allocate(capacity: 2)
    admissionSlots.initialize(repeating: DeepClockAdmissionSlot())
    defer { admissionSlots.deinitialize(); admissionSlots.deallocate() }
    guard let admission = unsafe DeepMachineClockAdmission(
      storage: admissionSlots, frequency: second, bootCPU: 0)
    else {
      XCTFail("admission table refused valid fixed storage")
      return
    }
    let admissionPointer = UnsafeMutablePointer<DeepMachineClockAdmission>.allocate(capacity: 1)
    admissionPointer.initialize(to: consume admission)
    defer { admissionPointer.deallocate() }
    let proof1 = try XCTUnwrap(scriptedSecondaryProof(cpu: 1))
    XCTAssertNil(admissionPointer.pointee.record(cpu: 1, outcome: .admitted(proof1)))
    XCTAssertEqual(
      admissionPointer.pointee.refreshParticipation(forCPU: 1), .participating)

    let source = try XCTUnwrap(LaneStorage(laneIdentitiesBase: 2_011, utcIdentity: 301))
    let destination = try XCTUnwrap(LaneStorage(laneIdentitiesBase: 3_011, utcIdentity: 302))

    // The departing CPU arms its own lane and programs its own machine
    // comparator, then quiesces: eviction evidence is produced on the CPU
    // that is going away, exactly as hotplug requires.
    let quiesceRun: DeepTimerLaneOfflineQuiesceOutcome?? = machine.run(cpu: 1) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      let counter = hardware.readCounter()
      guard let clocks = clock.pointee.withKernelClocks(counter: counter, { clocks, _ in clocks })
      else { return nil }
      guard source.lane.pointee.arm(
        on: .boot, deadline: 2 * second, clock: clocks, counter: counter,
        tolerance: .strict, cookie: 31) != nil,
        source.lane.pointee.arm(
          on: .monotonic, deadline: 4 * second, clock: clocks, counter: counter,
          tolerance: .strict, cookie: 32) != nil,
        source.lane.pointee.arm(
          on: .boot, deadline: 10 * second, clock: clocks, counter: counter,
          tolerance: .strict, cookie: 33) != nil
      else { return nil }
      guard case .armed(let compare, _, _) = source.lane.pointee.replanComparator(
        clock: clocks, hardware: &hardware), compare == 2 * second
      else { return nil }
      return deepQuiesceTimerLaneForCPUOffline(
        cpu: 1, admission: admissionPointer.pointee,
        lane: &source.lane.pointee, hardware: &hardware)
    }
    let quiesce = try XCTUnwrap(try XCTUnwrap(quiesceRun))
    guard case .quiesced(let quiesceProof) = quiesce else {
      XCTFail("CPU 1 did not quiesce its lane: \(String(describing: quiesce))")
      return
    }
    XCTAssertTrue(quiesceProof.comparatorDisarmed)
    XCTAssertEqual(quiesceProof.cpu, 1)
    XCTAssertEqual(source.lane.pointee.timerCount, 3)

    // The survivor performs the whole evacuation in one residence on its own
    // CPU: migration, comparator repair and withholding are one operation,
    // and the migrated timers then fire through the real machine comparator.
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      var hardware = HostedDeadlineTimerHardware(machine: machine)
      let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: 3)
      defer { entries.deallocate() }
      let outcome = unsafe deepEvacuateOfflineTimerLane(
        proof: quiesceProof,
        source: &source.lane.pointee, destination: &destination.lane.pointee,
        admission: admissionPointer.pointee, destinationCPU: 0,
        clock: clock.pointee, destinationHardware: &hardware,
        output: entries)
      guard case .complete(let evacuation) = outcome else {
        XCTFail("evacuation did not complete: \(outcome)")
        return
      }
      XCTAssertEqual(evacuation.moved, 3)
      XCTAssertTrue(evacuation.sourceComparatorDisarmed)
      XCTAssertEqual(
        evacuation.destinationComparator,
        .armed(counter: 2 * second, changed: true, uncertain: false))
      XCTAssertEqual(evacuation.withholding, .withheld)
      XCTAssertEqual(
        admissionPointer.pointee.refreshParticipation(forCPU: 1), .withheld)

      let movedCookies = (0..<3).map { entries[$0].cookie }.sorted()
      XCTAssertEqual(movedCookies, [31, 32, 33])
      for entry in 0..<3 {
        if entries[entry].cookie == 32 {
          XCTAssertEqual(entries[entry].domain, .monotonic)
        } else {
          XCTAssertEqual(entries[entry].domain, .boot)
        }
      }
      XCTAssertEqual(source.lane.pointee.timerCount, 0)
      XCTAssertEqual(destination.lane.pointee.timerCount, 3)

      guard let clocks = clock.pointee.withKernelClocks(
        counter: machine.counter(), { clocks, _ in clocks })
      else {
        XCTFail("kernel clock unavailable after evacuation")
        return
      }

      machine.advanceCounter(by: 2 * second - 1)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 0,
        "the migrated comparator cannot fire before the first window closes")

      machine.advanceCounter(by: 1)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 1)
      var expirations = Array(
        repeating: DeepTimerExpiration(domain: .boot, expiration: TimerExpiration(
          cookie: 0, expirations: 0, firedAt: 0, more: false)),
        count: 4)
      let first = expirations.withUnsafeMutableBufferPointer { output in
        unsafe destination.lane.pointee.serviceComparatorInterrupt(
          clock: clocks, hardware: &hardware, into: output)
      }
      XCTAssertEqual(first.drained, 1)
      XCTAssertEqual(expirations[0].expiration.cookie, 31)
      XCTAssertEqual(expirations[0].expiration.firedAt, 2 * second)
      XCTAssertEqual(
        first.update, .armed(counter: 4 * second, changed: true, uncertain: false),
        "draining the earliest migrated timer reprograms the next exact window")

      machine.advanceCounter(by: 2 * second)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 2)
      let secondService = expirations.withUnsafeMutableBufferPointer { output in
        unsafe destination.lane.pointee.serviceComparatorInterrupt(
          clock: clocks, hardware: &hardware, into: output)
      }
      XCTAssertEqual(secondService.drained, 1)
      XCTAssertEqual(expirations[0].expiration.cookie, 32)
      XCTAssertEqual(expirations[0].expiration.firedAt, 4 * second)
      XCTAssertEqual(
        secondService.update, .armed(counter: 10 * second, changed: true, uncertain: false))

      machine.advanceCounter(by: 6 * second)
      machine.pollInterrupts()
      XCTAssertEqual(log.timerCount(for: 0), 3)
      let third = expirations.withUnsafeMutableBufferPointer { output in
        unsafe destination.lane.pointee.serviceComparatorInterrupt(
          clock: clocks, hardware: &hardware, into: output)
      }
      XCTAssertEqual(third.drained, 1)
      XCTAssertEqual(expirations[0].expiration.cookie, 33)
      XCTAssertEqual(expirations[0].expiration.firedAt, 10 * second)
      XCTAssertEqual(third.update, .idle(cancelled: false, uncertain: false))
      XCTAssertEqual(log.timerCount(for: 1), 0,
        "the offlined CPU's comparator never fires after evacuation")
    }
  }

}
