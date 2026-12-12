// Compiled for the kernel of this architecture, and hosted, where the
// tests run the table validation and fallback decisions.
#if arch(x86_64) || !os(none)
import TarwinArchX64
import TarwinSched

/// How one governed x64 idle row is entered. The governor sees only the
/// power/latency row; this architecture fact is what the selected index
/// means. MONITOR/MWAIT rows carry their exact hint and interrupt delivery;
/// ACPI port rows carry whether platform evidence says the local APIC timer
/// may stop in the state.
public enum X64SchedulerIdleKind: Equatable, Sendable {
  /// The architectural halt wait. This is normally the nil-plan fallback
  /// rather than a governed row, but an enumerated C1 row may use it.
  case halt
  case monitor(X64IdleHint, X64IdleInterruptDelivery)
  case port(X64PortIdleState, stopsLocalTimer: Bool)
}

/// One x64 idle state: the scheduler's power/latency row tied to the exact
/// architectural entry mechanism.
public struct X64SchedulerIdleState: Equatable, Sendable {
  public let scheduler: IdleState
  public let kind: X64SchedulerIdleKind

  @_semantics("tarwin.context.any")
  public init(scheduler: IdleState, kind: X64SchedulerIdleKind) {
    self.scheduler = scheduler
    self.kind = kind
  }
}

@_semantics("tarwin.context.any")
private func x64SchedulerIdleRowValid(_ state: IdleState) -> Bool {
  let (_, overflow) = state.entryLatency.addingReportingOverflow(state.exitLatency)
  return !overflow
}

/// Whether two rows enter the same physical state. Interrupt delivery is a
/// wait policy, not a second state, and the local-timer fact is platform
/// evidence about a port state rather than part of its identity.
@_semantics("tarwin.context.any")
private func x64SchedulerIdleSameState(_ a: X64SchedulerIdleKind, _ b: X64SchedulerIdleKind) -> Bool {
  switch (a, b) {
  case (.halt, .halt): return true
  case (.monitor(let first, _), .monitor(let second, _)): return first == second
  case (.port(let first, _), .port(let second, _)): return first == second
  default: return false
  }
}

/// A pinned machine idle-state table for x64. Construction validates every
/// MONITOR/MWAIT row against the processor's exact CPUID capabilities rather
/// than trusting a firmware table. Rows the hardware does not admit are not
/// filtered out after selection; the machine model itself is refused.
@safe
public struct X64SchedulerIdleTable {
  private let entries: UnsafeBufferPointer<X64SchedulerIdleState>
  private let states: UnsafeMutableBufferPointer<IdleState>

  // Invariant: the caller of this `@unsafe` initializer keeps both buffers
  // pinned and immutable for the table's life. Writes are only to `output`
  // elements whose indexes were checked against its count.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    entries entryStorage: UnsafeBufferPointer<X64SchedulerIdleState>,
    into output: UnsafeMutableBufferPointer<IdleState>,
    capabilities: X64MonitorWaitCapabilities
  ) {
    guard !entryStorage.isEmpty, entryStorage.count == output.count
    else { return nil }
    for index in entryStorage.indices {
      let entry = unsafe entryStorage[index]
      guard x64SchedulerIdleRowValid(entry.scheduler) else { return nil }
      if case .monitor(let hint, let delivery) = entry.kind {
        guard capabilities.admits(hint, delivery: delivery) else { return nil }
      }
      for earlier in 0..<index {
        guard !x64SchedulerIdleSameState(unsafe entryStorage[earlier].kind, entry.kind)
        else { return nil }
      }
      unsafe output[index] = entry.scheduler
    }
    unsafe entries = unsafe entryStorage
    unsafe states = unsafe output
  }

  /// The contiguous table the scheduler's idle governor selects from.
  // Invariant: the initializer pinned and filled this buffer for the same
  // lifetime as the table.
  @_semantics("tarwin.context.any")
  public var idleStates: UnsafeBufferPointer<IdleState> {
    unsafe UnsafeBufferPointer(start: states.baseAddress, count: states.count)
  }

  /// The architectural entry mechanism behind a governor-selected index.
  // Invariant: `index` is checked against the validated row count before
  // the parallel entry buffer is read.
  @_semantics("tarwin.context.any")
  public func kind(at index: Int) -> X64SchedulerIdleKind? {
    guard index >= 0, index < (unsafe entries.count) else { return nil }
    return unsafe entries[index].kind
  }
}

/// The pinned observation state connecting the kernel's pre-decision idle
/// hook to x64 MONITOR/MWAIT entry. `prepareIdleWait` arms exactly one
/// observation; the next idle entry consumes it whether it uses it or not,
/// so a value left from an earlier iteration can never masquerade as a
/// correct pre-decision read.
public struct X64SchedulerIdleObservation: Equatable, Sendable {
  public private(set) var expected: UInt64 = 0
  public private(set) var armed = false

  @_semantics("tarwin.context.any")
  public init() {}

  /// Record the wake-word value read before the scheduler's no-work
  /// decision. Re-arming replaces an unused older value; only the newest
  /// pre-decision observation is meaningful.
  @_semantics("tarwin.context.any")
  public mutating func arm(_ expected: UInt64) {
    self.expected = expected
    armed = true
  }

  /// Consume the observation for this idle entry. Nil means the kernel did
  /// not prepare one since the last entry, so MONITOR/MWAIT must fall back
  /// rather than using a stale expected value.
  @_semantics("tarwin.context.any")
  public mutating func take() -> UInt64? {
    let value = armed ? expected : nil
    armed = false
    return value
  }
}

/// The timer- and observation-safe entry decision for one x64 row. This is
/// deliberately separable from the embedded wait instructions so hosted
/// tests exercise the same branch conditions the production lane executes.
public enum X64SchedulerIdleEntryDecision: Equatable, Sendable {
  /// No valid governed row was selected.
  case missingStateFallback
  /// Enter the architectural halt wait as the selected state.
  case enterHalt
  /// The selected state may stop the local timer while the scheduler has a
  /// programmed wake.
  case timerUnsafeFallback
  /// MONITOR/MWAIT lacks the exact wake word or fresh pre-decision
  /// observation needed to avoid missing a store-only wake.
  case monitorObservationUnavailable
  /// Enter MONITOR/MWAIT with this hint, interrupt delivery and consumed
  /// expected wake-word value.
  case enterMonitor(X64IdleHint, X64IdleInterruptDelivery, expected: UInt64)
  /// Enter this ACPI port state.
  case enterPort(X64PortIdleState)
}

/// Resolve the part of x64 idle entry that depends only on validated machine
/// evidence. Hardware refusal can still occur later; this function answers
/// whether entry is semantically allowed at all. A nil wake word makes
/// MONITOR/MWAIT unavailable even when an observation exists, and a nil
/// observation does so even when a wake word exists.
/// `independentWakeRegistered` is passed only after an exact independent wake
/// alarm has accepted the programmed scheduler wake.
@_semantics("tarwin.context.any")
public func x64SchedulerIdleEntryDecision(
  kind: X64SchedulerIdleKind?, programmedWake: UInt64?, retention: X64IdleRetention,
  wakeWordAvailable: Bool, monitorExpected: UInt64?, independentWakeRegistered: Bool = false
) -> X64SchedulerIdleEntryDecision {
  guard let kind else { return .missingStateFallback }
  switch kind {
  case .halt:
    return .enterHalt
  case .monitor(let hint, let delivery):
    if programmedWake != nil, retention.stopsLocalTimer(hint), !independentWakeRegistered {
      return .timerUnsafeFallback
    }
    guard wakeWordAvailable, let expected = monitorExpected else {
      return .monitorObservationUnavailable
    }
    return .enterMonitor(hint, delivery, expected: expected)
  case .port(let port, let stopsLocalTimer):
    if programmedWake != nil, stopsLocalTimer, !independentWakeRegistered { return .timerUnsafeFallback }
    return .enterPort(port)
  }
}

/// What one x64 idle entry did. Fallback cases still mean the CPU idled in
/// the architectural halt wait; they are distinguished so validation does
/// not mistake a refused deep state for a successful deep residency.
public enum X64SchedulerIdleOutcome: Equatable, Sendable {
  case haltWoke
  case monitorWoke(state: Int, signalled: Bool)
  case portWoke(state: Int)
  case monitorRefusedFallback(state: Int)
  case portRefusedFallback(state: Int)
  /// The state was not entered because the governor had a programmed wake
  /// and platform evidence says the local timer may stop in that state.
  case timerUnsafeFallback(state: Int)
  case missingStateFallback
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// One CPU's x64 idle lane. The lane deliberately uses the architectural
/// halt wait as its only fallback: it is defined on every admitted x64 CPU,
/// wakes on the reschedule interrupt and never depends on firmware behavior.
@safe
public struct X64SchedulerIdleLane {
  public let table: X64SchedulerIdleTable
  public let capabilities: X64MonitorWaitCapabilities
  public let retention: X64IdleRetention
  public let wakeWord: X64IdleWakeWord?
  private let observation: UnsafeMutablePointer<X64SchedulerIdleObservation>?
  public let clearBuffers: Bool

  // Invariant: the caller of this `@unsafe` initializer keeps `observation`
  // pinned and private to this CPU for the lane's life. The lane writes only
  // that one record, under the idle CPU's serialization.
  @_semantics("tarwin.context.any")
  @unsafe public init(
    table: X64SchedulerIdleTable, capabilities: X64MonitorWaitCapabilities,
    retention: X64IdleRetention, wakeWord: X64IdleWakeWord? = nil,
    observation: UnsafeMutablePointer<X64SchedulerIdleObservation>? = nil,
    clearBuffers: Bool = false
  ) {
    self.table = table
    self.capabilities = capabilities
    self.retention = retention
    self.wakeWord = wakeWord
    unsafe self.observation = observation
    self.clearBuffers = clearBuffers
  }

  /// The kernel's pre-decision idle hook: read the wake word now, before the
  /// scheduler decides there is nothing to run. A composition whose x64
  /// platform implements `KernelSchedulerPlatform.prepareIdleWait` forwards
  /// to this operation for that CPU.
  // Invariant: `observation` is the pinned record admitted by the
  // initializer; the write is its one record and this CPU owns the lane.
  @_semantics("tarwin.context.any")
  public func prepareWait() {
    guard let wakeWord, let observation = unsafe self.observation else { return }
    unsafe observation.pointee.arm(wakeWord.load())
  }

  /// Execute one validated entry decision without taking its shallow HLT
  /// fallback. The caller performs the fallback only after any independent
  /// wake registration used to admit the decision has been withdrawn. HLT as
  /// the selected state is not a fallback and executes here.
  // Invariant: the caller has already consumed the observation whose exact
  // value is carried in `decision`; hardware entry happens on this CPU with
  // interrupts masked.
  @_semantics("tarwin.context.any")
  private func performDecision(
    _ decision: X64SchedulerIdleEntryDecision, selected: Int?
  ) -> (outcome: X64SchedulerIdleOutcome, fallback: Bool) {
    switch decision {
    case .missingStateFallback:
      return (.missingStateFallback, true)
    case .enterHalt:
      _ = x64HaltWait(clearBuffers: clearBuffers)
      return (.haltWoke, false)
    case .timerUnsafeFallback:
      return (.timerUnsafeFallback(state: selected ?? -1), true)
    case .monitorObservationUnavailable:
      return (.monitorRefusedFallback(state: selected ?? -1), true)
    case .enterMonitor(let hint, let delivery, let expected):
      guard let word = wakeWord else {
        return (.monitorRefusedFallback(state: selected ?? -1), true)
      }
      switch x64MonitorWait(
        hint, capabilities: capabilities, word: word, expected: expected,
        delivery: delivery, clearBuffers: clearBuffers)
      {
      case .signalled:
        return (.monitorWoke(state: selected ?? -1, signalled: true), false)
      case .woke:
        return (.monitorWoke(state: selected ?? -1, signalled: false), false)
      case .refused:
        return (.monitorRefusedFallback(state: selected ?? -1), true)
      }
    case .enterPort(let port):
      switch x64PortWait(port, clearBuffers: clearBuffers) {
      case .woke:
        return (.portWoke(state: selected ?? -1), false)
      case .refused:
        return (.portRefusedFallback(state: selected ?? -1), true)
      }
    }
  }

  /// Finish an unalarmed decision, whose HLT fallback can be taken
  /// immediately because no independent wake registration is outstanding.
  // Invariant: as `performDecision`.
  @_semantics("tarwin.context.any")
  private func finishDecision(
    _ decision: X64SchedulerIdleEntryDecision, selected: Int?
  ) -> X64SchedulerIdleOutcome {
    let result = performDecision(decision, selected: selected)
    if result.fallback { _ = x64HaltWait(clearBuffers: clearBuffers) }
    return result.outcome
  }

  /// Consume exactly the observation prepared for this idle iteration.
  // Invariant: `observation` is the pinned record admitted by the
  // initializer; no other storage is written through it.
  @_semantics("tarwin.context.any")
  private func takeObservation() -> UInt64? {
    guard let observation = unsafe self.observation else { return nil }
    return unsafe observation.pointee.take()
  }

  /// Enter the state selected by the scheduler governor. The caller is the
  /// idle loop with interrupts masked and no scheduler lock held. A selected
  /// state that could stop the local APIC timer is refused whenever the
  /// governor has a programmed wake: taking it could lose that deadline.
  /// Without a programmed wake the state remains valid because every work
  /// wake is an interrupt, not the timer's local countdown.
  ///
  /// The observation is consumed even when the row is not a MONITOR/MWAIT
  /// row. If `prepareWait` did not run in this idle iteration there is no
  /// correct expected value; MONITOR/MWAIT then falls back to HLT rather
  /// than risking a store-only wake being missed.
  // Invariant: as `takeObservation` and `performDecision`.
  @_semantics("tarwin.context.any")
  public func enter(plan: IdleGovernorPlan) -> X64SchedulerIdleOutcome {
    let selected = plan.state
    let decision = x64SchedulerIdleEntryDecision(
      kind: selected.flatMap { table.kind(at: $0) }, programmedWake: plan.wakeAt,
      retention: retention, wakeWordAvailable: wakeWord != nil,
      monitorExpected: takeObservation())
    return finishDecision(decision, selected: selected)
  }

  /// Enter the selected state with an exact independent wake alarm carrying
  /// a programmed wake whose state may stop the local APIC timer. The alarm
  /// registration is made before MONITOR/MWAIT or port entry, is withdrawn
  /// after every entry or refusal, and is never held across the HLT
  /// fallback. Failure to register leaves the decision exactly the unalarmed
  /// timer-unsafe fallback.
  // Invariant: as `takeObservation` and `performDecision`; the alarm owner
  // serializes registrations across CPUs.
  @_semantics("tarwin.context.any")
  public func enter<Alarm: SchedulerIdleWakeAlarm & ~Copyable>(
    plan: IdleGovernorPlan, cpu: Int, wakeAlarm: inout Alarm
  ) -> X64SchedulerIdleOutcome {
    let selected = plan.state
    let kind = selected.flatMap { table.kind(at: $0) }
    let monitorExpected = takeObservation()
    var decision = x64SchedulerIdleEntryDecision(
      kind: kind, programmedWake: plan.wakeAt, retention: retention,
      wakeWordAvailable: wakeWord != nil, monitorExpected: monitorExpected)
    var registered = false
    if decision == .timerUnsafeFallback,
      let wakeAt = plan.wakeAt,
      wakeAlarm.enteringIdle(on: cpu, wakeAt: wakeAt)
    {
      registered = true
      decision = x64SchedulerIdleEntryDecision(
        kind: kind, programmedWake: plan.wakeAt, retention: retention,
        wakeWordAvailable: wakeWord != nil, monitorExpected: monitorExpected,
        independentWakeRegistered: true)
    }

    let result = performDecision(decision, selected: selected)
    if registered { _ = wakeAlarm.leftIdle(on: cpu) }
    if result.fallback { _ = x64HaltWait(clearBuffers: clearBuffers) }
    return result.outcome
  }
}
#endif
#endif
