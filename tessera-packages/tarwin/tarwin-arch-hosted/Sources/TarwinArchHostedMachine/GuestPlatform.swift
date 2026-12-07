import KCore

// Tarwin as a guest (Tarwin.md section 23.7: "Tarwin detects hypervisors and
// uses paravirtual devices, the paravirtual clock, steal-time accounting and
// paravirtual spin and yield hints"). A hosted machine can be a virtual
// machine: a hypervisor under it, which a test plays, takes a virtual CPU's
// processor away and gives it back, pauses the whole machine, and offers the
// paravirtual interface a guest kernel reads and calls. A machine never
// given a hypervisor is bare metal and has none of it.

/// The paravirtual facilities a hypervisor offers its guest.
public struct HostedParavirtualFeatures: OptionSet, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }

  /// The clock record (`readParavirtualClock`).
  public static let clock = HostedParavirtualFeatures(rawValue: 1 << 0)
  /// Steal-time records (`enableStealTime`, `stolenTicks`, `isPreempted`).
  public static let stealTime = HostedParavirtualFeatures(rawValue: 1 << 1)
  /// Waking a CPU that waits for a lock (`waitForKick`, `kick`).
  public static let kick = HostedParavirtualFeatures(rawValue: 1 << 2)
  /// Giving the processor up (`yieldToHypervisor`).
  public static let yield = HostedParavirtualFeatures(rawValue: 1 << 3)

  public static let all: HostedParavirtualFeatures = [.clock, .stealTime, .kick, .yield]
}

/// The hypervisor a hosted machine runs under, as the guest detects it.
public struct HostedHypervisor: Equatable, Sendable {
  /// The signature it identifies itself by, at most twelve ASCII bytes.
  public var signature: String
  public var features: HostedParavirtualFeatures
  /// True for a hypervisor that acts on a directed yield by running the
  /// virtual CPU it names; one that does not only counts the hint.
  public var honoursDirectedYield: Bool

  public init(
    signature: String, features: HostedParavirtualFeatures = .all,
    honoursDirectedYield: Bool = true
  ) {
    self.signature = signature
    self.features = features
    self.honoursDirectedYield = honoursDirectedYield
  }
}

/// One read of the paravirtual clock record: guest time is `nanoseconds` at
/// counter value `counterStamp` and counts with the counter from there. It
/// leaves out the time the hypervisor held the whole machine paused, which
/// the counter itself counted through.
public struct HostedParavirtualClock: Equatable, Sendable {
  public let counterStamp: UInt64
  public let nanoseconds: UInt64
  /// The machine was paused since the calling CPU last acknowledged it
  /// (`acknowledgeGuestPause`): what a guest's own watchdogs read before
  /// they take a long gap for a hang.
  public let guestWasPaused: Bool

  /// Guest time at a counter value at or after the stamp.
  public func nanoseconds(atCounter counter: UInt64) -> UInt64 {
    nanoseconds &+ (counter &- counterStamp)
  }
}

/// What the hypervisor does with one CPU. Guarded by the CPU's monitor.
struct HostedCPUGuestState {
  /// The hypervisor has taken the processor away.
  var preempted = false
  /// The whole machine is paused.
  var paused = false
  /// The CPU's host thread has stopped for one of the two.
  var holding = false
  /// Guest time from which the current preemption is stolen time: nil
  /// while the CPU is idle and has nothing to run anyway.
  var stolenSince: UInt64?
  /// A kick not yet consumed by a wait.
  var kicked = false
}

extension HostedCPU {
  /// The preempted CPU has work to do from `time`. Called with `monitor`
  /// held.
  func beginStolenTime(at time: UInt64) {
    guest.stolenSince = time
    _ = stealRecord.bitwiseOrAcqRel(2)
  }
}

/// The machine's hypervisor. Its monitor orders pauses and guards the
/// description; it is taken before any CPU's.
final class HostedGuestState: @unchecked Sendable {
  let monitor = HostMonitor()
  var hypervisor: HostedHypervisor?
  var paused = false
  /// Bit 31 a hypervisor is present, bit 30 it honours directed yields,
  /// the low bits its features.
  let features = KernelAtomicUInt32(0)
  let yields = KernelAtomicUInt64(0)
  let kicks = KernelAtomicUInt64(0)
  let pauses = KernelAtomicUInt64(0)

  static let present: UInt32 = 1 << 31
  static let honoursYield: UInt32 = 1 << 30

  func offers(_ feature: HostedParavirtualFeatures) -> Bool {
    features.loadAcquire() & feature.rawValue != 0
  }
}

extension HostedMachine {
  // MARK: The hypervisor's side

  /// Puts the machine under a hypervisor, or with nil on bare metal again.
  /// A test says this as the platform, before any CPU is online; false,
  /// changing nothing, once one is, while the machine is paused, or for a
  /// signature that is empty, not ASCII or longer than twelve bytes.
  @discardableResult
  public func installHypervisor(_ hypervisor: HostedHypervisor?) -> Bool {
    if let hypervisor {
      let bytes = hypervisor.signature.utf8
      guard !bytes.isEmpty, bytes.count <= 12, bytes.allSatisfy({ $0 >= 0x20 && $0 < 0x7f }) else {
        return false
      }
    }
    guest.monitor.lock()
    defer { guest.monitor.unlock() }
    guard !guest.paused else { return false }
    for cpu in cpus where cpu.onlineFlag.loadSeqCst() != 0 { return false }
    guest.hypervisor = hypervisor
    guest.features.storeSeqCst(
      hypervisor.map {
        HostedGuestState.present | ($0.honoursDirectedYield ? HostedGuestState.honoursYield : 0)
          | ($0.features.rawValue & HostedParavirtualFeatures.all.rawValue)
      } ?? 0)
    return true
  }

  /// The hypervisor takes a CPU's processor away: from its next delivery
  /// point the CPU executes nothing and takes no interrupt, non-maskable
  /// ones included, until `hypervisorSchedule`. The time until then is
  /// stolen from the CPU while it has work: all of it for a CPU that was
  /// executing, and for one waiting for an interrupt, in an idle state or
  /// in `waitForKick`, what follows the event that would have ended the
  /// wait. A test calls this, from any thread. False on bare metal, for a
  /// CPU that is offline or already preempted, and once the machine has
  /// reset.
  @discardableResult
  public func hypervisorPreempt(cpu index: Int) -> Bool {
    guard index >= 0, index < cpuCount, guest.features.loadAcquire() != 0 else { return false }
    let cpu = cpus[index]
    cpu.monitor.lock()
    defer { cpu.monitor.unlock() }
    guard cpu.online, !cpu.guest.preempted, resetState.loadSeqCst() == 0 else { return false }
    cpu.guest.preempted = true
    if !cpu.resting || cpu.attention.loadSeqCst() != 0 {
      cpu.beginStolenTime(at: clock.guestNow())
      // Its next delivery point is where it stops.
      cpu.attention.storeSeqCst(1)
    }
    return true
  }

  /// The hypervisor runs a preempted CPU again. False when it was not
  /// preempted.
  @discardableResult
  public func hypervisorSchedule(cpu index: Int) -> Bool {
    guard index >= 0, index < cpuCount else { return false }
    let cpu = cpus[index]
    cpu.monitor.lock()
    defer { cpu.monitor.unlock() }
    guard cpu.guest.preempted else { return false }
    endPreemption(of: cpu)
    return true
  }

  /// Ends a preemption and books what it stole. Called with the CPU's
  /// monitor held.
  func endPreemption(of cpu: HostedCPU) {
    guard cpu.guest.preempted else { return }
    cpu.guest.preempted = false
    if let since = cpu.guest.stolenSince {
      let now = clock.guestNow()
      if now > since { _ = cpu.stolen.wrappingAddRelease(now - since) }
      cpu.guest.stolenSince = nil
    }
    _ = cpu.stealRecord.bitwiseAndAcqRel(~2)
    cpu.monitor.broadcast()
  }

  /// True while the CPU's host thread stands still for the hypervisor.
  public func isHeldByHypervisor(cpu index: Int) -> Bool {
    guard index >= 0, index < cpuCount else { return false }
    let cpu = cpus[index]
    return cpu.monitor.withLock { cpu.guest.holding }
  }

  /// Waits, for at most `limit` host nanoseconds, until a preempted or
  /// paused CPU has reached a delivery point and stands still. A test's
  /// way to know nothing more runs there.
  public func awaitHypervisorHold(cpu index: Int, withinHostNanos limit: UInt64) -> Bool {
    guard index >= 0, index < cpuCount else { return false }
    let cpu = cpus[index]
    let (sum, overflow) = hostMonotonicNanos().addingReportingOverflow(limit)
    let end = overflow ? UInt64.max : sum
    cpu.monitor.lock()
    defer { cpu.monitor.unlock() }
    while !cpu.guest.holding {
      guard cpu.guest.preempted || cpu.guest.paused, hostMonotonicNanos() < end else { return false }
      cpu.monitor.wait(untilHostNanos: end)
    }
    return true
  }

  /// What the hypervisor has stolen from a CPU so far, the preemption in
  /// progress included: its own figure, which the record the guest reads
  /// reaches when the CPU runs again.
  public func hypervisorStolenTicks(cpu index: Int) -> UInt64 {
    guard index >= 0, index < cpuCount else { return 0 }
    let cpu = cpus[index]
    cpu.monitor.lock()
    defer { cpu.monitor.unlock() }
    var total = cpu.stolen.loadAcquire()
    if let since = cpu.guest.stolenSince {
      let now = clock.guestNow()
      if now > since { total &+= now - since }
    }
    return total
  }

  /// The hypervisor pauses the whole machine (a snapshot, a migration, a
  /// stopped debugger): every CPU stands still from its next delivery
  /// point, the paravirtual clock and the watchdog stand still, and none of
  /// it is stolen time. The counter counts on. False on bare metal, when
  /// already paused and once the machine has reset.
  @discardableResult
  public func pauseGuest() -> Bool {
    guest.monitor.lock()
    defer { guest.monitor.unlock() }
    guard guest.hypervisor != nil, !guest.paused, resetState.loadSeqCst() == 0 else { return false }
    guest.paused = true
    watchdog.monitor.lock()
    let now = counter()
    settleWatchdog(at: now)
    watchdog.frozenAt = now
    watchdog.monitor.unlock()
    _ = clock.guestSequence.wrappingAddAcquire(1)
    clock.pauseStart.storeSeqCst(now)
    _ = clock.guestSequence.wrappingAddAcquire(1)
    for cpu in cpus {
      cpu.monitor.lock()
      cpu.guest.paused = true
      // A CPU in a wait stops when the wait ends; any other at its next
      // delivery point.
      if !cpu.resting { cpu.attention.storeSeqCst(1) }
      cpu.monitor.unlock()
    }
    return true
  }

  /// The hypervisor lets a paused machine run again. The clock record is
  /// republished from here, and every CPU finds `guestWasPaused` set until
  /// it acknowledges. False when the machine was not paused.
  @discardableResult
  public func resumeGuest() -> Bool {
    guest.monitor.lock()
    defer { guest.monitor.unlock() }
    guard guest.paused else { return false }
    guest.paused = false
    _ = guest.pauses.wrappingAddRelease(1)
    watchdog.monitor.lock()
    let now = counter()
    if let frozen = watchdog.frozenAt {
      if watchdog.armed, watchdog.deadline != .max, now > frozen {
        let (deadline, overflow) = watchdog.deadline.addingReportingOverflow(now - frozen)
        watchdog.deadline = overflow ? .max : deadline
      }
      watchdog.frozenAt = nil
    }
    watchdog.monitor.unlock()
    let start = clock.pauseStart.loadSeqCst()
    _ = clock.guestSequence.wrappingAddAcquire(1)
    if now > start { _ = clock.pausedTotal.wrappingAddAcquire(now - start) }
    clock.pauseStart.storeSeqCst(.max)
    clock.resumeStamp.storeSeqCst(max(now, start))
    _ = clock.guestSequence.wrappingAddAcquire(1)
    for cpu in cpus {
      cpu.monitor.lock()
      cpu.guest.paused = false
      cpu.pauseFlag.storeSeqCst(1)
      cpu.monitor.broadcast()
      cpu.monitor.unlock()
    }
    return true
  }

  /// How many pauses of the whole machine have ended.
  public var guestPauseCount: UInt64 { guest.pauses.loadAcquire() }
  /// Yield hints the hypervisor has received.
  public var yieldHintCount: UInt64 { guest.yields.loadAcquire() }
  /// Kicks the hypervisor has received.
  public var kickCount: UInt64 { guest.kicks.loadAcquire() }

  /// Stops the calling CPU's host thread while the hypervisor has taken the
  /// CPU or paused the machine. Called on that thread with the CPU's
  /// monitor held, at every delivery point with something to look at and
  /// around every wait. A reset ends it: the hypervisor resets a machine
  /// whatever it was doing with it.
  func holdForHypervisor(_ cpu: HostedCPU) {
    guard cpu.guest.preempted || cpu.guest.paused else { return }
    if cpu.guest.preempted, cpu.guest.stolenSince == nil {
      // Out of a wait with nothing posted: its comparator or alarm ended
      // it, at the moment they were due.
      let due = min(cpu.deadline, cpu.wakeAlarm.loadAcquire())
      let raw = counter()
      let late = due < raw ? raw - due : 0
      let now = clock.guestNow()
      cpu.beginStolenTime(at: now > late ? now - late : 0)
    }
    cpu.guest.holding = true
    cpu.monitor.broadcast()
    while cpu.guest.preempted || cpu.guest.paused, resetState.loadSeqCst() == 0 { cpu.monitor.wait() }
    cpu.guest.holding = false
    // The request to stop here is spent; what is pending is not.
    if cpu.ordinary.isEmpty, cpu.nonMaskable.isEmpty { cpu.attention.storeSeqCst(0) }
  }

  // MARK: The guest's side

  /// The hypervisor the machine runs under, as the kernel detects it; nil
  /// on bare metal.
  public var hypervisor: HostedHypervisor? {
    guard guest.features.loadAcquire() != 0 else { return nil }
    return guest.monitor.withLock { guest.hypervisor }
  }

  /// Registers the calling CPU's steal-time record. Each CPU does this for
  /// itself when it comes online; until it has, its record reads as absent.
  /// False without the facility and off the machine.
  @discardableResult
  public func enableStealTime() -> Bool {
    guard let cpu = current(), guest.offers(.stealTime) else { return false }
    _ = cpu.stealRecord.bitwiseOrAcqRel(1)
    return true
  }

  /// The calling CPU's record: the counter ticks it had work to do while
  /// the hypervisor ran something else, in total since the machine started.
  /// It never goes backwards. Nil until the CPU has enabled its record.
  public func stolenTicks() -> UInt64? {
    guard let cpu = current(), cpu.stealRecord.loadAcquire() & 1 != 0 else { return nil }
    return cpu.stolen.loadAcquire()
  }

  /// The steal-time record of `index`, as another virtual CPU can read it
  /// once that record is registered in guest memory. This is the published
  /// total in `stolenTicks()`; it deliberately does not include a preemption
  /// still in progress, because the host publishes that time only when the
  /// virtual CPU runs again. Nil without the facility, for an index outside
  /// the machine and whenever the target CPU has not enabled its own record
  /// since it last came online.
  public func stolenTicks(cpu index: Int) -> UInt64? {
    guard index >= 0, index < cpuCount, guest.offers(.stealTime) else { return nil }
    let cpu = cpus[index]
    guard cpu.stealRecord.loadAcquire() & 1 != 0 else { return nil }
    return cpu.stolen.loadAcquire()
  }

  /// Whether another CPU is preempted with work to do, which a lock's
  /// waiter reads before it spins on that CPU's holder. One load. False
  /// for a CPU that has not enabled its record; nil without the facility
  /// and for an index outside the machine.
  public func isPreempted(cpu index: Int) -> Bool? {
    guard index >= 0, index < cpuCount, guest.offers(.stealTime) else { return nil }
    return cpus[index].stealRecord.loadAcquire() == 3
  }

  /// One consistent read of the paravirtual clock record on the calling
  /// CPU; nil without the facility and off the machine.
  public func readParavirtualClock() -> HostedParavirtualClock? {
    guard let cpu = current(), guest.offers(.clock) else { return nil }
    while true {
      let sequence = clock.guestSequence.loadSeqCst()
      guard sequence & 1 == 0 else { continue }
      let stamp = clock.resumeStamp.loadSeqCst()
      let total = clock.pausedTotal.loadSeqCst()
      let paused = cpu.pauseFlag.loadSeqCst() != 0
      if clock.guestSequence.loadSeqCst() == sequence {
        return HostedParavirtualClock(
          counterStamp: stamp, nanoseconds: stamp &- total, guestWasPaused: paused)
      }
    }
  }

  /// Clears the calling CPU's pause indication and says whether it was
  /// set.
  @discardableResult
  public func acknowledgeGuestPause() -> Bool {
    guard let cpu = current() else { return false }
    return cpu.pauseFlag.exchangeRelease(0) != 0
  }

  /// The calling CPU tells the hypervisor it has nothing useful to do,
  /// naming the CPU it waits on when it knows one (a lock holder). A
  /// hypervisor that honours directed yields runs a preempted target at
  /// once. False, with nothing told, without the facility, off the machine
  /// and for a target outside the machine or the caller itself.
  @discardableResult
  public func yieldToHypervisor(toward target: Int? = nil) -> Bool {
    guard let cpu = current(), guest.offers(.yield) else { return false }
    if let target {
      guard target >= 0, target < cpuCount, target != cpu.index else { return false }
    }
    _ = guest.yields.wrappingAddRelease(1)
    if let target, guest.features.loadAcquire() & HostedGuestState.honoursYield != 0 {
      hypervisorSchedule(cpu: target)
    }
    return true
  }

  /// Wakes a CPU out of `waitForKick`, or keeps its next one from waiting:
  /// a kick is remembered until a wait consumes it. False without the
  /// facility, off the machine and for an index outside the machine.
  @discardableResult
  public func kick(cpu index: Int) -> Bool {
    guard current() != nil, index >= 0, index < cpuCount, guest.offers(.kick) else { return false }
    _ = guest.kicks.wrappingAddRelease(1)
    let cpu = cpus[index]
    cpu.monitor.lock()
    cpu.guest.kicked = true
    // A preempted CPU that was waiting has work from here.
    if cpu.guest.preempted, cpu.guest.stolenSince == nil { cpu.beginStolenTime(at: clock.guestNow()) }
    cpu.monitor.broadcast()
    cpu.monitor.unlock()
    return true
  }

  /// The calling CPU's halt while it waits for a lock: like
  /// `waitForInterrupt`, and a kick ends it too, whatever the interrupt
  /// mask. A kick sent before the wait began ends it at once, so a waiter
  /// that checks the lock and then waits cannot miss its wake. Without the
  /// facility no kick ever arrives and this is `waitForInterrupt`.
  public func waitForKick() {
    guard let cpu = current() else { return }
    cpu.monitor.lock()
    holdForHypervisor(cpu)
    while !cpu.guest.kicked, cpu.attention.loadSeqCst() == 0, resetState.loadSeqCst() == 0 {
      let deadline = min(cpu.deadline, cpu.wakeAlarm.loadAcquire())
      if deadline != .max, counter() >= deadline { break }
      rest(cpu)
      if deadline != .max {
        if manual { cpu.monitor.wait() } else { cpu.monitor.wait(untilHostNanos: deadline) }
      } else {
        cpu.monitor.wait()
      }
    }
    endRest(cpu)
    cpu.guest.kicked = false
    cpu.monitor.unlock()
    deliver(on: cpu)
  }
}
