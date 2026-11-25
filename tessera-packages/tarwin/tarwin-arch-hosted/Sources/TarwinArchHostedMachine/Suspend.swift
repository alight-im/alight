import KCore

// System suspend on the hosted machine (Tarwin.md sections 26.1 and 26.2):
// the other CPUs park in their deepest idle state, memory goes into
// self-refresh, and the suspending CPU idles until a wake source fires. The
// machine is the hardware here: it parks the CPUs, refuses the steps out of
// order, and decides what ends the idle. Which devices are wake-capable,
// the wake gate and the device power plane belong to the power layer.

/// How far a system suspend has got on a machine.
public enum HostedSuspendPhase: UInt8, Equatable, Sendable {
  /// No suspend in progress.
  case running
  /// Every other CPU is parked.
  case secondariesParked
  /// Every other CPU is parked and memory is in self-refresh.
  case selfRefresh
}

/// The machine's suspend state, changed only under `monitor`.
final class HostedSuspendState: @unchecked Sendable {
  let monitor = HostMonitor()
  var phase = HostedSuspendPhase.running
  /// The CPU that parked the others.
  var owner = -1
  /// The CPU the wake alarm is aimed at, or -1 when it is not armed.
  var alarmTarget = -1
  /// The CPUs asked to park, so resuming touches only them.
  var asked: [HostedCPU] = []
  let parkedCount = KernelAtomicUInt64(0)
  /// Counts CPUs that parked, so the suspending CPU cannot miss one
  /// between looking and waiting.
  let parkEvents = KernelAtomicUInt64(0)
  /// Nonzero while memory is in self-refresh; read where `monitor` cannot
  /// be taken.
  let selfRefresh = KernelAtomicUInt32(0)
}

extension HostedMachine {
  // MARK: Wake sources (section 26.2)

  /// Marks a wired line or a message vector as a wake source, or takes the
  /// mark away. A wake source pending on a CPU ends that CPU's suspended
  /// idle (`waitForWake`); other device interrupts stay pending through
  /// it. A delivery already pending counts from now on. Releasing a
  /// message vector clears its mark.
  @discardableResult
  public func setWakeCapable(_ line: Int, _ wake: Bool) -> Bool {
    withLine(line) { state -> Bool in
      state.wake = wake
      guard state.posted, state.lineClass == .ordinary else { return true }
      let vector = Self.firstLineVector + line
      let cpu = cpus[state.target]
      cpu.monitor.lock()
      if cpu.ordinary.contains(vector) {
        if wake { cpu.wakePending.insert(vector) } else { cpu.wakePending.remove(vector) }
        cpu.monitor.broadcast()
      }
      cpu.monitor.unlock()
      return true
    } ?? false
  }

  /// Whether the line or message vector is marked as a wake source.
  public func isWakeCapable(_ line: Int) -> Bool { withLine(line) { $0.wake } ?? false }

  /// Arms the machine's low-power wake alarm: once the counter reaches
  /// `deadline`, the wake-alarm interrupt is delivered on `cpu`, and it is
  /// a wake source. The machine has one alarm; arming replaces the
  /// previous deadline and target. Unlike a CPU's deadline comparator it
  /// keeps running while that CPU is in its suspended idle. A deadline
  /// already reached fires at the target's next delivery point. False for
  /// an invalid CPU.
  @discardableResult
  public func armWakeAlarm(_ deadline: UInt64, target cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    suspend.monitor.lock()
    defer { suspend.monitor.unlock() }
    if suspend.alarmTarget >= 0, suspend.alarmTarget != cpu { withdrawWakeAlarm(from: suspend.alarmTarget) }
    suspend.alarmTarget = cpu
    let target = cpus[cpu]
    target.monitor.lock()
    target.withdraw(Self.wakeAlarmVector)
    target.wakeAlarm.storeSeqCst(deadline)
    // A CPU already waiting recomputes how long it may wait.
    target.monitor.broadcast()
    target.monitor.unlock()
    return true
  }

  /// Disarms the wake alarm. An alarm interrupt that already became
  /// pending is withdrawn too, so none arrives after this returns.
  public func cancelWakeAlarm() {
    suspend.monitor.lock()
    if suspend.alarmTarget >= 0 { withdrawWakeAlarm(from: suspend.alarmTarget) }
    suspend.alarmTarget = -1
    suspend.monitor.unlock()
  }

  private func withdrawWakeAlarm(from index: Int) {
    let cpu = cpus[index]
    cpu.monitor.lock()
    cpu.wakeAlarm.storeSeqCst(.max)
    cpu.withdraw(Self.wakeAlarmVector)
    cpu.monitor.unlock()
  }

  /// Leaves a kick pending on `cpu`: its next suspended idle returns at
  /// once, or its current one ends. This is what a wake producer that is
  /// not an interrupt on that CPU uses, so its wake cannot fall between the
  /// suspending CPU's last check and its idle. One suspended idle consumes
  /// the kick. False for an invalid CPU.
  @discardableResult
  public func kickWake(_ cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let target = cpus[cpu]
    target.monitor.lock()
    target.wakeKicked = true
    target.monitor.broadcast()
    target.monitor.unlock()
    return true
  }

  /// The calling CPU's suspended idle, its deepest idle state: waits until
  /// a wake source is pending for it, then delivers what the mask allows.
  /// Wake sources are lines and message vectors marked wake-capable, the
  /// wake alarm, inter-processor interrupts, every non-maskable interrupt,
  /// a wake kick and the machine's reset. The CPU's own deadline
  /// comparator and other device interrupts do not end the wait; whatever
  /// of them became pending is delivered once something else ends it. Like
  /// `waitForInterrupt`, a masked pending wake ends the wait undelivered.
  public func waitForWake() {
    guard let cpu = current() else { return }
    cpu.monitor.lock()
    holdForHypervisor(cpu)
    while cpu.wakePending.isEmpty, cpu.nonMaskable.isEmpty || cpu.inNonMaskable, !cpu.wakeKicked,
      resetState.loadSeqCst() == 0
    {
      let alarm = cpu.wakeAlarm.loadAcquire()
      if alarm != .max, counter() >= alarm { break }
      rest(cpu)
      if alarm != .max {
        if manual { cpu.monitor.wait() } else { cpu.monitor.wait(untilHostNanos: alarm) }
      } else {
        cpu.monitor.wait()
      }
    }
    endRest(cpu)
    cpu.wakeKicked = false
    cpu.monitor.unlock()
    deliver(on: cpu)
  }

  // MARK: Parking the other CPUs (section 26.1)

  /// How far a suspend has got.
  public var suspendPhase: HostedSuspendPhase { suspend.monitor.withLock { suspend.phase } }

  /// CPUs parked for a suspend right now.
  public var parkedCPUCount: Int { Int(suspend.parkedCount.loadSeqCst()) }

  /// True while the CPU is parked for a suspend.
  public func isParked(_ cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let target = cpus[cpu]
    return target.monitor.withLock { target.parked }
  }

  /// Parks every other online CPU for a suspend and returns once each of
  /// them is parked: it took the park interrupt at a delivery point with
  /// interrupts unmasked, ran the remote calls already queued on it, and
  /// sits in its deepest idle state. A parked CPU executes nothing and
  /// takes no interrupt until `resumeSecondaryCPUs`, except a stop (a
  /// panic's halt or a reset), which it takes where it is parked; remote
  /// calls skip it, and its translation caches are flushed when it resumes.
  ///
  /// False, with every CPU running again, when the caller executes for no
  /// CPU, a suspend is already in progress, the machine has reset, or some
  /// CPU has not parked `withinHostNanos` nanoseconds of host time from
  /// now (it never unmasked). While waiting, the caller runs remote calls
  /// sent to it and takes non-maskable interrupts.
  public func parkSecondaryCPUs(withinHostNanos bound: UInt64) -> Bool {
    guard let me = current(), resetState.loadSeqCst() == 0 else { return false }
    suspend.monitor.lock()
    guard suspend.phase == .running else {
      suspend.monitor.unlock()
      return false
    }
    suspend.phase = .secondariesParked
    suspend.owner = me.index
    suspend.monitor.unlock()

    var asked: [HostedCPU] = []
    onlineCPUSet.forEach { index in
      let cpu = cpus[index]
      guard cpu !== me, cpu.onlineFlag.loadSeqCst() != 0 else { return }
      cpu.monitor.lock()
      if cpu.online, !cpu.stopped {
        cpu.parkWanted = true
        cpu.pend(Self.parkVector, nonMaskable: false)
        asked.append(cpu)
      }
      cpu.monitor.unlock()
    }
    suspend.monitor.lock()
    suspend.asked = asked
    suspend.monitor.unlock()
    let now = hostMonotonicNanos()
    let limit = now.addingReportingOverflow(bound).overflow ? UInt64.max : now + bound
    var parkedAll = true
    for cpu in asked {
      while true {
        let events = suspend.parkEvents.loadSeqCst()
        cpu.monitor.lock()
        let settled = !cpu.parkWanted || cpu.parked || cpu.stopped || !cpu.online
        cpu.monitor.unlock()
        if settled { break }
        if hostMonotonicNanos() >= limit || resetState.loadSeqCst() != 0 {
          parkedAll = false
          break
        }
        // The CPU being waited for may itself be waiting on this one.
        serviceWhileWaiting(me, until: limit, events: events)
      }
      if !parkedAll { break }
    }
    if parkedAll { return true }
    releaseParked()
    return false
  }

  /// Waits on the caller's own monitor for a short while or until
  /// something is sent to it, then runs the remote calls and non-maskable
  /// interrupts that arrived. A parking CPU broadcasts here.
  private func serviceWhileWaiting(_ me: HostedCPU, until limit: UInt64, events: UInt64) {
    me.monitor.lock()
    if me.calls.isEmpty, me.nonMaskable.isEmpty || me.inNonMaskable,
      suspend.parkEvents.loadSeqCst() == events
    {
      // Bounded: a CPU that settles by going offline or stopping tells nobody.
      me.monitor.wait(untilHostNanos: min(limit, hostMonotonicNanos() &+ 1_000_000))
    }
    let mine = me.calls
    me.calls.removeAll(keepingCapacity: true)
    if !mine.isEmpty { me.withdraw(Self.remoteCallVector) }
    me.monitor.unlock()
    let prior = me.mask
    me.mask = 1
    run(mine, on: me)
    if !me.inNonMaskable { deliver(on: me) }
    me.mask = prior
  }

  /// Lets every parked CPU run again, withdraws park requests not yet
  /// taken, waits until no CPU is parked and ends the suspend.
  private func releaseParked() {
    suspend.monitor.lock()
    let asked = suspend.asked
    suspend.asked = []
    suspend.monitor.unlock()
    for cpu in asked {
      cpu.monitor.lock()
      cpu.parkWanted = false
      cpu.withdraw(Self.parkVector)
      cpu.monitor.broadcast()
      cpu.monitor.unlock()
    }
    for cpu in asked {
      cpu.monitor.lock()
      while cpu.parked { cpu.monitor.wait() }
      cpu.monitor.unlock()
    }
    suspend.monitor.lock()
    suspend.phase = .running
    suspend.owner = -1
    suspend.selfRefresh.storeSeqCst(0)
    suspend.monitor.unlock()
  }

  /// A CPU that goes offline in the middle of its own suspend ends it:
  /// nothing else could resume the CPUs it parked.
  func abandonSuspend(by cpu: HostedCPU) {
    suspend.monitor.lock()
    let mine = suspend.phase != .running && suspend.owner == cpu.index
    suspend.monitor.unlock()
    if mine { releaseParked() }
  }

  /// Resumes the CPUs parked by `parkSecondaryCPUs` and returns once each
  /// of them runs again. Only the CPU that parked them may resume them,
  /// and not while memory is in self-refresh: a CPU that ran then would
  /// touch memory that is not there. False otherwise.
  @discardableResult
  public func resumeSecondaryCPUs() -> Bool {
    guard let me = current() else { return false }
    suspend.monitor.lock()
    let allowed = suspend.phase == .secondariesParked && suspend.owner == me.index
    suspend.monitor.unlock()
    guard allowed else { return false }
    releaseParked()
    return true
  }

  /// The park itself, on the CPU that took the park interrupt.
  func suspendPark(_ cpu: HostedCPU) {
    cpu.monitor.lock()
    // Withdrawn between the interrupt and here: the suspend was given up.
    guard cpu.parkWanted else {
      cpu.monitor.unlock()
      return
    }
    cpu.parked = true
    powerStateChanged(of: cpu)
    _ = suspend.parkedCount.wrappingAddAcquire(1)
    let calls = cpu.calls
    cpu.calls.removeAll(keepingCapacity: true)
    cpu.withdraw(Self.remoteCallVector)
    cpu.monitor.unlock()
    // Queued before the park, so their senders are not left waiting.
    run(calls, on: cpu)
    let owner = suspend.monitor.withLock { suspend.owner }
    if owner >= 0 {
      // The suspending CPU waits on its own monitor.
      cpus[owner].monitor.lock()
      _ = suspend.parkEvents.wrappingAddAcquire(1)
      cpus[owner].monitor.broadcast()
      cpus[owner].monitor.unlock()
    }
    cpu.monitor.lock()
    while cpu.parkWanted, !cpu.ordinary.contains(Self.stopVector),
      !cpu.nonMaskable.contains(Self.stopVector), resetState.loadSeqCst() == 0
    { cpu.monitor.wait() }
    // Left for a stop: the CPU is no longer parked, it halts.
    cpu.parkWanted = false
    cpu.parked = false
    powerStateChanged(of: cpu)
    _ = suspend.parkedCount.wrappingSubAcqRel(1)
    // Invalidations sent while parked skipped this CPU.
    cpu.tlb.flushAll()
    cpu.monitor.broadcast()
    cpu.monitor.unlock()
  }

  // MARK: Memory self-refresh (section 26.1)

  /// Puts memory into self-refresh. Refused, changing nothing, unless the
  /// caller is the CPU that parked the others and every other CPU is
  /// parked, stopped or offline: nothing but the suspending CPU may touch
  /// memory from here on. While it lasts no CPU can be brought online and
  /// the parked ones cannot be resumed.
  public func enterMemorySelfRefresh() -> Bool {
    guard let me = current() else { return false }
    suspend.monitor.lock()
    defer { suspend.monitor.unlock() }
    guard suspend.phase == .secondariesParked, suspend.owner == me.index else { return false }
    // Set first: a CPU coming online now sees it and is refused.
    suspend.selfRefresh.storeSeqCst(1)
    var quiet = true
    onlineCPUSet.forEach { index in
      guard quiet else { return }
      let cpu = cpus[index]
      guard cpu !== me, cpu.onlineFlag.loadSeqCst() != 0 else { return }
      quiet = cpu.monitor.withLock { !cpu.online || cpu.parked || cpu.stopped }
    }
    guard quiet else {
      suspend.selfRefresh.storeSeqCst(0)
      return false
    }
    suspend.phase = .selfRefresh
    return true
  }

  /// Takes memory out of self-refresh. False when it is not in it or the
  /// caller is not the suspending CPU.
  @discardableResult
  public func exitMemorySelfRefresh() -> Bool {
    guard let me = current() else { return false }
    suspend.monitor.lock()
    defer { suspend.monitor.unlock() }
    guard suspend.phase == .selfRefresh, suspend.owner == me.index else { return false }
    suspend.phase = .secondariesParked
    suspend.selfRefresh.storeSeqCst(0)
    return true
  }
}

/// The hardware half of a system suspend (sections 26.1 and 26.3) for the
/// suspend path's platform (`SuspendPlatform` in tarwin-power): the steps
/// that need nothing but the machine. The kernel composition adds the wake
/// sources, the device power plane and the wake gate around it, and passes
/// its sleep mode and wake plan down as the plain values taken here.
public struct HostedSuspendHardware: Sendable {
  public let machine: HostedMachine
  /// Host nanoseconds the other CPUs are given to park.
  public var parkBound: UInt64

  public init(machine: HostedMachine, parkBound: UInt64 = 1_000_000_000) {
    self.machine = machine
    self.parkBound = parkBound
  }

  /// The Boot clock: the machine counter, which counts through a suspend.
  public mutating func bootNow() -> UInt64 { machine.counter() }

  /// Parks every other CPU; false leaves all of them running.
  public mutating func parkSecondaryCPUs() -> Bool {
    machine.parkSecondaryCPUs(withinHostNanos: parkBound)
  }

  public mutating func prepareMemorySelfRefresh() -> Bool { machine.enterMemorySelfRefresh() }

  /// Idles the calling CPU in its deepest state until `armed` says the
  /// wake gate is no longer armed, with the wake alarm programmed for
  /// `wakeAt` on the Boot clock when one is given. The gate is checked
  /// with interrupts masked and the idle entered masked, so a wake that
  /// arrives after the check is still pending and ends the idle at once;
  /// the wake's interrupt is then delivered, and its handler is what
  /// signals the gate. The alarm is disarmed on return. A caller that
  /// came in with interrupts masked gets one idle: nothing can be
  /// delivered to tell it more.
  public mutating func parkBootCPU(wakeAt: UInt64?, while armed: () -> Bool) {
    guard let cpu = machine.currentCPU else { return }
    if let wakeAt { machine.armWakeAlarm(wakeAt, target: cpu) }
    while true {
      let prior = machine.maskInterrupts()
      guard armed() else {
        machine.restoreInterrupts(prior)
        break
      }
      machine.waitForWake()
      // Delivers what woke the CPU, unless the caller came in masked.
      machine.restoreInterrupts(prior)
      if prior != 0 { break }
    }
    if wakeAt != nil { machine.cancelWakeAlarm() }
  }

  public mutating func finishMemorySelfRefresh() { _ = machine.exitMemorySelfRefresh() }

  public mutating func resumeSecondaryCPUs() { _ = machine.resumeSecondaryCPUs() }
}
