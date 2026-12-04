import KCore

// CPU idle states on the hosted machine (Tarwin.md sections 12.7 and 26.1).
// A CPU has a table of idle states, shallowest first, as firmware would
// describe them. The scheduler's idle governor chooses one; entering it is
// the architecture's job, and that is what is here: what ends the stay, how
// long the CPU takes to run code again, and what a state takes away while
// the CPU is in it. Which state to choose, and the kernel's residency book,
// belong to the scheduler and the power layer.

/// One idle state of a hosted CPU. Times are counter ticks (nanoseconds).
/// The members are those of `CPUIdleState` in tarwin-power that the
/// architecture acts on.
public struct HostedIdleState: Equatable, Sendable {
  /// The part of `wakeLatency` spent getting into the state.
  public let entryLatency: UInt64
  /// The longest delay from a wake event to running code again.
  public let wakeLatency: UInt64
  /// The shortest stay, entry included, for which the state saves energy.
  /// The machine does not act on it; the governor does.
  public let minResidency: UInt64
  /// The CPU's deadline comparator does not fire while the CPU is in the
  /// state: a wake by time needs the wake alarm or another CPU.
  public let localTimerStops: Bool
  /// The CPU is powered down: what it cached is gone when it comes back.
  public let losesContext: Bool

  /// The wait every CPU has: no latency, keeps the timer and all context.
  public static var architectural: HostedIdleState {
    HostedIdleState(
      entryLatency: 0, wakeLatency: 0, minResidency: 0, localTimerStops: false,
      losesContext: false, checked: ())
  }

  private init(
    entryLatency: UInt64, wakeLatency: UInt64, minResidency: UInt64, localTimerStops: Bool,
    losesContext: Bool, checked: Void
  ) {
    self.entryLatency = entryLatency
    self.wakeLatency = wakeLatency
    self.minResidency = minResidency
    self.localTimerStops = localTimerStops
    self.losesContext = losesContext
  }

  /// Nil when the entry latency is longer than the whole wake latency.
  public init?(
    entryLatency: UInt64, wakeLatency: UInt64, minResidency: UInt64, localTimerStops: Bool,
    losesContext: Bool
  ) {
    guard entryLatency <= wakeLatency else { return nil }
    self.init(
      entryLatency: entryLatency, wakeLatency: wakeLatency, minResidency: minResidency,
      localTimerStops: localTimerStops, losesContext: losesContext, checked: ())
  }

  /// Ticks from leaving the state to running code.
  var exitLatency: UInt64 { wakeLatency - entryLatency }
}

/// What ended a stay in an idle state.
public enum HostedIdleWake: Equatable, Sendable {
  /// An interrupt became pending for the CPU, masked or not.
  case interrupt
  /// The CPU's own deadline comparator reached its deadline.
  case localTimer
  /// The machine's wake alarm, aimed at this CPU, reached its deadline.
  case wakeAlarm
  /// The machine reset.
  case reset
}

/// Why an idle state was not entered.
public enum HostedIdleRefusal: Equatable, Sendable {
  /// The calling thread executes for no CPU.
  case noCPU
  /// The CPU has no state with that index.
  case noSuchState
  /// A state that loses context is entered with ordinary interrupts masked.
  case interruptsUnmasked
  /// A state that loses context is entered from the idle context: no
  /// thread's frame is loaded and no kernel floating-point bracket is open.
  case registersLive
  /// A state that loses context is entered with no writable alias onto
  /// protected data open.
  case aliasOpen
}

/// One stay of a CPU in an idle state.
public struct HostedIdleStay: Equatable, Sendable {
  public let state: Int
  /// False when a wake was already pending at entry: the CPU never left
  /// the running state, kept everything and paid no latency.
  public let entered: Bool
  public let cause: HostedIdleWake
  /// The counter at entry, at the wake event, and when the CPU ran again.
  public let enteredAt: UInt64
  public let wokeAt: UInt64
  public let resumedAt: UInt64
  /// True when the CPU was powered down: its cached translations and its
  /// branch predictor state are gone.
  public let contextLost: Bool

  /// Ticks from entry to running code again, for the residency book.
  public var residency: UInt64 { resumedAt - enteredAt }
  /// Ticks from the wake event to running code again.
  public var latency: UInt64 { resumedAt - wokeAt }
}

public enum HostedIdleResult: Equatable, Sendable {
  case stayed(HostedIdleStay)
  case refused(HostedIdleRefusal)
}

/// A CPU's idle states and the hardware's own count of its stays. Guarded
/// by the CPU's monitor: the table may be installed from any thread.
struct HostedCPUIdleState {
  var states = [HostedIdleState.architectural]
  /// The power state firmware knows each state by; zero for the wait.
  var powerStates: [UInt32] = [0]
  /// The states firmware does not take although its tables describe them,
  /// a bit a state, and the calls it has yet to deny.
  var firmwareRejects: UInt64 = 0
  var firmwareDenials: UInt64 = 0
  var firmwareCalls = HostedIdleFirmwareCalls()
  var ticks: [UInt64] = [0]
  var entries: [UInt64] = [0]
  var contextLosses: UInt64 = 0
  /// Counts the tables installed, so a stay is counted against its own.
  var table: UInt64 = 0
  /// The state the CPU is in right now.
  var current: Int?
  /// The counter when something first became pending during this stay.
  var wakeStamp: UInt64?
}

extension HostedMachine {
  /// The most idle states one CPU can have.
  public static var maximumIdleStateCount: Int { 16 }

  /// Gives `cpus` their idle states, shallowest first, as boot gives each
  /// cluster the states firmware describes for it. The first state must
  /// keep the local timer and context, so there is always a state a CPU
  /// may enter whatever it holds. The CPUs' residency counts start again.
  /// False, changing nothing, for an empty or oversized table, a first
  /// state that takes something away, or a CPU outside the machine. A CPU
  /// never given a table has the architectural wait alone. A CPU that is
  /// in a state finishes that stay as it began it; the new table does not
  /// count it.
  @discardableResult
  public func installIdleStates(_ states: [HostedIdleState], cpus range: Range<Int>) -> Bool {
    guard let first = states.first, states.count <= Self.maximumIdleStateCount,
      !first.localTimerStops, !first.losesContext,
      range.lowerBound >= 0, range.upperBound <= cpuCount,
      let powerStates = idleFirmware.powerStates(of: states)
    else { return false }
    for index in range {
      let cpu = cpus[index]
      cpu.monitor.lock()
      cpu.idle.states = states
      cpu.idle.powerStates = powerStates
      cpu.idle.firmwareRejects = 0
      cpu.idle.firmwareDenials = 0
      cpu.idle.table &+= 1
      cpu.idle.ticks = [UInt64](repeating: 0, count: states.count)
      cpu.idle.entries = [UInt64](repeating: 0, count: states.count)
      cpu.monitor.unlock()
    }
    return true
  }

  /// The number of idle states of a CPU; zero for a CPU outside the machine.
  public func idleStateCount(cpu: Int) -> Int {
    guard cpu >= 0, cpu < cpuCount else { return 0 }
    return cpus[cpu].monitor.withLock { cpus[cpu].idle.states.count }
  }

  public func idleState(cpu: Int, index: Int) -> HostedIdleState? {
    guard cpu >= 0, cpu < cpuCount, index >= 0 else { return nil }
    let target = cpus[cpu]
    return target.monitor.withLock { index < target.idle.states.count ? target.idle.states[index] : nil }
  }

  /// The hardware's count of a CPU's completed stays in one state: total
  /// ticks from entry to running again, and their number. A state that was
  /// asked for but not entered, because a wake was pending, is not a stay.
  public func idleResidency(cpu: Int, state: Int) -> (ticks: UInt64, entries: UInt64)? {
    guard cpu >= 0, cpu < cpuCount, state >= 0 else { return nil }
    let target = cpus[cpu]
    return target.monitor.withLock {
      state < target.idle.states.count ? (target.idle.ticks[state], target.idle.entries[state]) : nil
    }
  }

  /// The idle state the CPU is in right now, coming out of it included;
  /// nil while it runs.
  public func currentIdleState(cpu: Int) -> Int? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return cpus[cpu].monitor.withLock { cpus[cpu].idle.current }
  }

  /// How many times the CPU came back from a state that loses context.
  public func idleContextLossCount(cpu: Int) -> UInt64 {
    guard cpu >= 0, cpu < cpuCount else { return 0 }
    return cpus[cpu].monitor.withLock { cpus[cpu].idle.contextLosses }
  }

  /// Puts the calling CPU in idle state `index` until a wake event, then
  /// delivers what the interrupt mask allows, like `waitForInterrupt`.
  ///
  /// A wake event is an interrupt pending for the CPU (masked or not), the
  /// wake alarm when it is aimed at this CPU, the machine's reset, and the
  /// CPU's own deadline comparator unless the state stops the local timer.
  /// A stopped comparator keeps its deadline and fires once the CPU runs
  /// again. With a wake already pending the state is not entered at all.
  ///
  /// Otherwise the CPU runs code again one exit latency after the later of
  /// the wake event and the end of its entry, so never later than the
  /// state's wake latency after the event; nothing is delivered to it in
  /// between. On a manual counter that moment comes when the counter is
  /// advanced to it.
  ///
  /// A state that loses context powers the CPU down. What the kernel left
  /// in registers (the per-CPU base, the interrupt mask, the comparator,
  /// the address space, the performance counters and the mitigation
  /// controls) is kept, as a port that saves and restores them around the
  /// firmware call keeps it. What the CPU merely cached is gone: its
  /// translation cache is empty and its branch predictor holds nothing.
  /// Floating-point and vector registers are not part of what is kept, so
  /// such a state is refused unless they are dead, and it is entered
  /// masked.
  public func enterIdleState(_ index: Int) -> HostedIdleResult {
    guard let cpu = current() else { return .refused(.noCPU) }
    cpu.monitor.lock()
    guard index >= 0, index < cpu.idle.states.count else {
      cpu.monitor.unlock()
      return .refused(.noSuchState)
    }
    return stay(of: cpu, in: cpu.idle.states[index], index: index, counted: true)
  }

  /// One stay of `cpu`, the calling CPU, in `state`. Called with the CPU's
  /// monitor held, which it releases. `index` is what the stay reports and,
  /// when `counted`, the row of the CPU's residency counts it is added to.
  func stay(
    of cpu: HostedCPU, in state: HostedIdleState, index: Int, counted: Bool
  ) -> HostedIdleResult {
    let table = cpu.idle.table
    if state.losesContext {
      var refusal: HostedIdleRefusal?
      if cpu.mask == 0 {
        refusal = .interruptsUnmasked
      } else if cpu.frames.loaded != nil || cpu.frames.kernelFrames.contains(where: { $0 != nil }) {
        refusal = .registersLive
      } else if cpu.protectedAlias != nil {
        refusal = .aliasOpen
      }
      if let refusal {
        cpu.monitor.unlock()
        return .refused(refusal)
      }
    }

    holdForHypervisor(cpu)
    let enteredAt = counter()
    var cause: HostedIdleWake?
    var wokeAt = enteredAt
    var entered = false
    while true {
      let now = counter()
      let timer = state.localTimerStops && entered ? UInt64.max : cpu.deadline
      let alarm = cpu.wakeAlarm.loadAcquire()
      if cpu.attention.loadSeqCst() != 0 {
        cause = .interrupt
        wokeAt = cpu.idle.wakeStamp ?? now
      }
      if now >= min(timer, alarm) {
        // The event is the deadline itself, however late the host noticed.
        let reached = entered ? max(min(timer, alarm), enteredAt) : now
        if cause == nil || reached < wokeAt {
          cause = timer <= alarm ? .localTimer : .wakeAlarm
          wokeAt = reached
        }
      }
      if cause == nil, resetState.loadSeqCst() != 0 {
        cause = .reset
        wokeAt = now
      }
      if cause != nil { break }
      entered = true
      cpu.idle.current = index
      rest(cpu)
      // The comparator of a state that stops the timer no longer counts.
      let wait = state.localTimerStops ? alarm : min(timer, alarm)
      if manual || wait == .max { cpu.monitor.wait() } else { cpu.monitor.wait(untilHostNanos: wait) }
    }

    var resumedAt = wokeAt
    if entered {
      let (ready, early) = enteredAt.addingReportingOverflow(state.entryLatency)
      let (resume, late) = max(wokeAt, early ? .max : ready).addingReportingOverflow(state.exitLatency)
      resumedAt = late ? .max : resume
      // Coming out of the state: nothing reaches the CPU until it is out.
      while counter() < resumedAt, resetState.loadSeqCst() == 0 {
        if manual { cpu.monitor.wait() } else { cpu.monitor.wait(untilHostNanos: resumedAt) }
      }
      resumedAt = max(counter(), wokeAt)
      endRest(cpu)
      cpu.idle.current = nil
      cpu.idle.wakeStamp = nil
      if counted, cpu.idle.table == table {
        let (sum, overflow) = cpu.idle.ticks[index].addingReportingOverflow(resumedAt - enteredAt)
        cpu.idle.ticks[index] = overflow ? .max : sum
        cpu.idle.entries[index] &+= 1
      }
      if state.losesContext { cpu.idle.contextLosses &+= 1 }
    }
    cpu.monitor.unlock()

    let lost = entered && state.losesContext
    if lost {
      cpu.tlb.flushAll()
      cpu.speculation.target = 0
      cpu.speculation.trainer = 0
      cpu.speculation.userHistory = 0
      cpu.bufferData.storeSeqCst(0)
      cpu.speculation.bufferWriter = 0
      // The protection-key register is part of the lost context: every
      // key is open again until the kernel reloads it.
      cpu.keys.register = .open
      // So is the CPU's performance request: firmware's again.
      resetPerformanceRequest(of: cpu)
    }
    let stay = HostedIdleStay(
      state: index, entered: entered, cause: cause ?? .interrupt, enteredAt: enteredAt,
      wokeAt: wokeAt, resumedAt: resumedAt, contextLost: lost)
    deliver(on: cpu)
    return .stayed(stay)
  }

  /// Enters the state the scheduler's idle governor selected at the last
  /// idle entry (`selectedIdleState`), or the shallowest one when it
  /// selected none or one the CPU does not have.
  public func enterSelectedIdleState() -> HostedIdleResult {
    guard let cpu = current() else { return .refused(.noCPU) }
    let count = cpu.monitor.withLock { cpu.idle.states.count }
    let selected = cpu.frames.idleState ?? 0
    return enterIdleState(selected >= 0 && selected < count ? selected : 0)
  }
}

/// What the hosted machine can do for a CPU whose idle state takes
/// something away, in the shape of `IdleCapabilities` in tarwin-power: the
/// wake alarm and the other CPUs' interrupts wake a CPU whose timer
/// stopped, and the port keeps the kernel's register context.
public struct HostedIdleCapabilities: Equatable, Sendable {
  public let wakesWithoutLocalTimer: Bool
  public let restoresContext: Bool
  public init() {
    wakesWithoutLocalTimer = true
    restoresContext = true
  }
}
