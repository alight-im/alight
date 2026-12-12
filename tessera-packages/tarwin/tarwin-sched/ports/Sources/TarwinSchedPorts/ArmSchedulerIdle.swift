// Compiled for the kernel of this architecture, and hosted, where the
// tests run the table validation and fallback decisions.
#if arch(arm64) || !os(none)
import TarwinArchAarch64
import TarwinSched

/// One aarch64 firmware idle state in the form the scheduler port needs:
/// the power/latency row the governor selects and the exact PSCI power-state
/// word that row means. Firmware-table decoding belongs to the boot
/// composition; this port keeps the two facts tied together so a selected
/// index can never drift onto another power state.
public struct ArmSchedulerIdleState: Equatable, Sendable {
  public let scheduler: IdleState
  public let powerState: ArmPSCIPowerState
  /// Whether platform evidence says the CPU's own timer stops in this state.
  /// Such a row is unsafe for a programmed scheduler wake unless the caller
  /// first proves an independent wake alarm carries that exact deadline.
  public let localTimerStops: Bool

  @_semantics("tarwin.context.any")
  public init(
    scheduler: IdleState, powerState: ArmPSCIPowerState, localTimerStops: Bool
  ) {
    self.scheduler = scheduler
    self.powerState = powerState
    self.localTimerStops = localTimerStops
  }
}

@_semantics("tarwin.context.any")
private func armSchedulerIdleRowValid(_ state: IdleState) -> Bool {
  let (_, overflow) = state.entryLatency.addingReportingOverflow(state.exitLatency)
  return !overflow
}

/// A pinned machine idle-state table for aarch64. `entries` and `output`
/// are parallel caller-owned storage: the entries keep the architecture
/// words and `output` becomes the contiguous `IdleState` table supplied to
/// `KernelSchedulerPlatform.idleStates(on:)`. The port copies once at boot;
/// idle entry never allocates, sorts or scans firmware tables.
@safe
public struct ArmSchedulerIdleTable {
  private let entries: UnsafeBufferPointer<ArmSchedulerIdleState>
  private let states: UnsafeMutableBufferPointer<IdleState>

  /// Nil for empty or mismatched storage, a latency that cannot be represented, or the same PSCI state
  /// at two indexes. Duplicate states are malformed rather than redundant:
  /// they make recovery and residency accounting ambiguous while adding no
  /// behavior.
  // Invariant: the caller of this `@unsafe` initializer keeps both buffers
  // pinned and immutable for the table's life. Writes are only to `output`
  // elements whose indexes were checked against its count.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    entries entryStorage: UnsafeBufferPointer<ArmSchedulerIdleState>,
    into output: UnsafeMutableBufferPointer<IdleState>
  ) {
    guard !entryStorage.isEmpty, entryStorage.count == output.count
    else { return nil }
    for index in entryStorage.indices {
      let entry = unsafe entryStorage[index]
      guard armSchedulerIdleRowValid(entry.scheduler) else { return nil }
      for earlier in 0..<index {
        let old = unsafe entryStorage[earlier].powerState
        guard old.rawValue != entry.powerState.rawValue
          || old.extendedFormat != entry.powerState.extendedFormat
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

  /// The PSCI state behind a governor-selected index.
  // Invariant: `index` is checked against the validated row count before
  // the parallel entry buffer is read.
  @_semantics("tarwin.context.any")
  public func powerState(at index: Int) -> ArmPSCIPowerState? {
    guard index >= 0, index < (unsafe entries.count) else { return nil }
    return unsafe entries[index].powerState
  }

  /// Whether the selected row's local timer stops. Nil only for an index
  /// outside the validated table.
  // Invariant: as `powerState(at:)`.
  @_semantics("tarwin.context.any")
  public func localTimerStops(at index: Int) -> Bool? {
    guard index >= 0, index < (unsafe entries.count) else { return nil }
    return unsafe entries[index].localTimerStops
  }

  /// Resolve a governor choice before any firmware or architectural wait is
  /// entered. A state that stops the CPU timer cannot be entered while the
  /// scheduler has a programmed wake: entry would erase the very deadline
  /// that bounded the idle prediction. `independentWakeRegistered` is not
  /// machine evidence by itself; callers pass it only after an alarm has
  /// accepted that exact wake. With no programmed wake the state is valid
  /// because work wakes remain interrupts.
  // Invariant: as `powerState(at:)`; no storage is written.
  @_semantics("tarwin.context.any")
  public func entryResolution(
    at index: Int?, programmedWake: UInt64?, independentWakeRegistered: Bool = false
  ) -> ArmSchedulerIdleEntryResolution {
    guard let index, let power = powerState(at: index),
      let stopsTimer = localTimerStops(at: index)
    else { return .architecturalWait }
    if programmedWake != nil, stopsTimer, !independentWakeRegistered { return .timerUnsafeFallback }
    return .enter(power)
  }
}

/// The timer-safe entry decision of one aarch64 idle row.
public enum ArmSchedulerIdleEntryResolution: Equatable, Sendable {
  /// No valid governed row was selected; use the architectural wait.
  case architecturalWait
  /// Enter this exact firmware power state.
  case enter(ArmPSCIPowerState)
  /// The row is valid but unsafe with a programmed wake; use the
  /// architectural wait instead.
  case timerUnsafeFallback
}

/// What one aarch64 idle entry did. The detailed outcome matters to boot
/// validation and diagnostics even though the scheduler platform hook itself
/// returns void: a firmware failure must never be misreported as a successful
/// deep idle residency.
public enum ArmSchedulerIdleOutcome: Equatable, Sendable {
  /// No governed state was selected or the selected row was absent; the
  /// architectural wait-for-interrupt was used.
  case architecturalWait
  /// The selected firmware state was entered and the CPU woke. `state` is
  /// the governor's index and `contextLost` is the PSCI power-down fact.
  case firmwareWoke(state: Int, contextLost: Bool)
  /// The selected state could stop the CPU timer while the scheduler had a
  /// programmed wake, so the architectural wait was used instead.
  case timerUnsafeFallback(state: Int)
  /// The port's own preconditions failed before firmware was called; the
  /// architectural wait was used instead.
  case firmwareRefusedFallback
  /// Firmware rejected the state; the architectural wait was used instead.
  case firmwareFailureFallback(ArmPSCIError)
  /// Firmware or the suspend routine returned a shape outside the PSCI
  /// contract. The CPU still used the architectural wait so the idle loop
  /// remains correct, but this is composition-corruption evidence.
  case malformedFallback
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// One CPU's aarch64 idle lane. It binds the machine-wide table to the
/// firmware client and the per-CPU suspend context whose pinned block the
/// architecture package uses to survive power-down states.
public struct ArmSchedulerIdleLane {
  public let table: ArmSchedulerIdleTable
  public let client: ArmPSCIClient
  public let context: ArmSuspendContext

  @_semantics("tarwin.context.any")
  public init(table: ArmSchedulerIdleTable, client: ArmPSCIClient, context: ArmSuspendContext) {
    self.table = table
    self.client = client
    self.context = context
  }

  /// Decode one firmware idle outcome without taking its shallow fallback.
  /// The caller performs the fallback only after every independent-wake
  /// registration used for the entry has been withdrawn, so the alarm chain
  /// is never held across a shallow wait the firmware entry refused.
  @_semantics("tarwin.context.any")
  private func decodeFirmware(
    _ result: ArmFirmwareIdleOutcome, selected: Int?
  ) -> (outcome: ArmSchedulerIdleOutcome, fallback: Bool) {
    switch result {
    case .woke(let contextLost):
      return (.firmwareWoke(state: selected ?? -1, contextLost: contextLost), false)
    case .refused:
      return (.firmwareRefusedFallback, true)
    case .failure(let error):
      return (.firmwareFailureFallback(error), true)
    case .malformed:
      return (.malformedFallback, true)
    }
  }

  /// Enter one resolved firmware state. The architectural fallback is taken
  /// inside this helper for the unalarmed lane exactly where the refused
  /// firmware entry ended.
  @_semantics("tarwin.context.any")
  private func enterFirmware(
    _ power: ArmPSCIPowerState, selected: Int?
  ) -> ArmSchedulerIdleOutcome {
    let decoded = decodeFirmware(client.enterIdle(power, context: context), selected: selected)
    if decoded.fallback { armWaitForInterrupt() }
    return decoded.outcome
  }

  /// Enter the state selected by the scheduler governor. The caller is the
  /// idle loop with interrupts masked and no scheduler lock held, exactly as
  /// `KernelSchedulerPlatform.waitForInterrupt(plan:)` requires. A nil or
  /// invalid plan index, a port refusal and any firmware error fall back to
  /// the architectural wait, which is always a shallower correct state. The
  /// outcome is returned rather than logged here because the port owns no
  /// diagnostic policy.
  @_semantics("tarwin.context.any")
  public func enter(plan: IdleGovernorPlan) -> ArmSchedulerIdleOutcome {
    let selected = plan.state
    switch table.entryResolution(at: selected, programmedWake: plan.wakeAt) {
    case .architecturalWait:
      armWaitForInterrupt()
      return .architecturalWait
    case .timerUnsafeFallback:
      armWaitForInterrupt()
      return .timerUnsafeFallback(state: selected ?? -1)
    case .enter(let power):
      return enterFirmware(power, selected: selected)
    }
  }

  /// Enter the selected state with an exact independent wake alarm available
  /// for a row whose local timer stops. Registration happens before firmware
  /// entry and withdrawal after every firmware or refusal path, so the deep
  /// state never runs with its programmed scheduler wake uncarried and the
  /// alarm is never held across the shallow fallback. If the alarm cannot
  /// cover the deadline the row remains unsafe and the architectural wait is
  /// used exactly as in the unalarmed form.
  @_semantics("tarwin.context.any")
  public func enter<Alarm: SchedulerIdleWakeAlarm & ~Copyable>(
    plan: IdleGovernorPlan, cpu: Int, wakeAlarm: inout Alarm
  ) -> ArmSchedulerIdleOutcome {
    let selected = plan.state
    var resolution = table.entryResolution(at: selected, programmedWake: plan.wakeAt)
    var registered = false
    if resolution == .timerUnsafeFallback,
      let wakeAt = plan.wakeAt,
      wakeAlarm.enteringIdle(on: cpu, wakeAt: wakeAt)
    {
      registered = true
      resolution = table.entryResolution(
        at: selected, programmedWake: plan.wakeAt, independentWakeRegistered: true)
    }

    switch resolution {
    case .architecturalWait:
      if registered { _ = wakeAlarm.leftIdle(on: cpu) }
      armWaitForInterrupt()
      return .architecturalWait
    case .timerUnsafeFallback:
      if registered { _ = wakeAlarm.leftIdle(on: cpu) }
      armWaitForInterrupt()
      return .timerUnsafeFallback(state: selected ?? -1)
    case .enter(let power):
      if !registered { return enterFirmware(power, selected: selected) }
      let decoded = decodeFirmware(client.enterIdle(power, context: context), selected: selected)
      _ = wakeAlarm.leftIdle(on: cpu)
      if decoded.fallback { armWaitForInterrupt() }
      return decoded.outcome
    }
  }
}
#endif
#endif
