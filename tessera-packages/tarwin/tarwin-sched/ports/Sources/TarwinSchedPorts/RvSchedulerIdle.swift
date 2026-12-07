// Compiled for the kernel of this architecture, and hosted, where the
// tests run the table validation and fallback decisions.
#if arch(riscv64) || !os(none)
import TarwinArchRv64
import TarwinSched

/// One rv64 firmware idle state: the scheduler governor's power/latency row
/// tied to the exact SBI hart-suspend type that row means. Platform-table
/// decoding belongs to boot composition; this port keeps the validated pair
/// immutable for the machine's life.
public struct RvSchedulerIdleState: Equatable, Sendable {
  public let scheduler: IdleState
  public let suspendType: RvHartSuspendType
  /// Whether platform evidence says the hart's own timer stops in this
  /// state. An exact external wake-timer replacement is machine-composition
  /// evidence outside this port; without it a programmed scheduler wake
  /// makes the state unsafe.
  public let localTimerStops: Bool

  @_semantics("tarwin.context.any")
  public init(
    scheduler: IdleState, suspendType: RvHartSuspendType, localTimerStops: Bool
  ) {
    self.scheduler = scheduler
    self.suspendType = suspendType
    self.localTimerStops = localTimerStops
  }
}

@_semantics("tarwin.context.any")
private func rvSchedulerIdleRowValid(_ state: IdleState) -> Bool {
  let (_, overflow) = state.entryLatency.addingReportingOverflow(state.exitLatency)
  return !overflow
}

/// A pinned machine idle-state table for rv64. `output` is the contiguous
/// scheduler table and `entries` is the parallel architecture table. Both
/// are caller-pinned because the kernel cannot allocate while composing or
/// entering idle.
@safe
public struct RvSchedulerIdleTable {
  private let entries: UnsafeBufferPointer<RvSchedulerIdleState>
  private let states: UnsafeMutableBufferPointer<IdleState>

  // Invariant: the caller of this `@unsafe` initializer keeps both buffers
  // pinned and immutable for the table's life. Writes are only to `output`
  // elements whose indexes were checked against its count.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    entries entryStorage: UnsafeBufferPointer<RvSchedulerIdleState>,
    into output: UnsafeMutableBufferPointer<IdleState>
  ) {
    guard !entryStorage.isEmpty, entryStorage.count == output.count
    else { return nil }
    for index in entryStorage.indices {
      let entry = unsafe entryStorage[index]
      guard rvSchedulerIdleRowValid(entry.scheduler) else { return nil }
      for earlier in 0..<index {
        guard unsafe entryStorage[earlier].suspendType != entry.suspendType else { return nil }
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

  /// The SBI hart-suspend type behind a governor-selected index.
  // Invariant: `index` is checked against the validated row count before
  // the parallel entry buffer is read.
  @_semantics("tarwin.context.any")
  public func suspendType(at index: Int) -> RvHartSuspendType? {
    guard index >= 0, index < (unsafe entries.count) else { return nil }
    return unsafe entries[index].suspendType
  }

  /// Whether the selected row's local timer stops. Nil only for an index
  /// outside the validated table.
  // Invariant: as `suspendType(at:)`.
  @_semantics("tarwin.context.any")
  public func localTimerStops(at index: Int) -> Bool? {
    guard index >= 0, index < (unsafe entries.count) else { return nil }
    return unsafe entries[index].localTimerStops
  }

  /// Resolve a governor choice before any firmware or architectural wait is
  /// entered. A programmed wake dominates a row whose local timer stops:
  /// entering it could erase the deadline that made the deep-state
  /// prediction safe. With no programmed wake the state remains valid
  /// because work wakes are interrupts.
  // Invariant: as `suspendType(at:)`; no storage is written.
  @_semantics("tarwin.context.any")
  public func entryResolution(
    at index: Int?, programmedWake: UInt64?
  ) -> RvSchedulerIdleEntryResolution {
    guard let index, let type = suspendType(at: index),
      let stopsTimer = localTimerStops(at: index)
    else { return .architecturalWait }
    if programmedWake != nil, stopsTimer { return .timerUnsafeFallback }
    return .enter(type)
  }
}

/// The timer-safe entry decision of one rv64 idle row.
public enum RvSchedulerIdleEntryResolution: Equatable, Sendable {
  /// No valid governed row was selected; use the architectural wait.
  case architecturalWait
  /// Enter this exact firmware suspend type.
  case enter(RvHartSuspendType)
  /// The row is valid but unsafe with a programmed wake; use the
  /// architectural wait instead.
  case timerUnsafeFallback
}

/// What one rv64 idle entry did. As on the other architectures, a fallback
/// case still means the hart waited; it did not successfully enter the named
/// firmware state.
public enum RvSchedulerIdleOutcome: Equatable, Sendable {
  case architecturalWait
  case firmwareWoke(state: Int, contextLost: Bool)
  /// The selected state could stop the hart timer while the scheduler had
  /// a programmed wake, so the architectural wait was used instead.
  case timerUnsafeFallback(state: Int)
  case firmwareRefusedFallback
  case firmwareFailureFallback(RvHartSuspendError)
  case malformedFallback
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// One hart's rv64 idle lane. The suspend context is per-hart pinned memory;
/// the table is machine-wide immutable memory. Nothing is allocated or
/// reprobed after boot.
public struct RvSchedulerIdleLane {
  public let table: RvSchedulerIdleTable
  public let context: RvSuspendContext

  @_semantics("tarwin.context.any")
  public init(table: RvSchedulerIdleTable, context: RvSuspendContext) {
    self.table = table
    self.context = context
  }

  /// Enter the state selected by the scheduler governor. The caller is the
  /// idle loop with supervisor interrupts masked and no scheduler lock held.
  /// Every failure path falls back to the architectural WFI, which remains
  /// correct because the scheduler's work wake is an enabled interrupt.
  @_semantics("tarwin.context.any")
  public func enter(plan: IdleGovernorPlan) -> RvSchedulerIdleOutcome {
    let selected = plan.state
    switch table.entryResolution(at: selected, programmedWake: plan.wakeAt) {
    case .architecturalWait:
      rv64WaitForInterrupt()
      return .architecturalWait
    case .timerUnsafeFallback:
      rv64WaitForInterrupt()
      return .timerUnsafeFallback(state: selected ?? -1)
    case .enter(let type):
      switch enterRvFirmwareIdle(type, context: context) {
      case .woke(let contextLost):
        return .firmwareWoke(state: selected ?? -1, contextLost: contextLost)
      case .refused:
        rv64WaitForInterrupt()
        return .firmwareRefusedFallback
      case .failure(let error):
        rv64WaitForInterrupt()
        return .firmwareFailureFallback(error)
      case .malformed:
        rv64WaitForInterrupt()
        return .malformedFallback
      }
    }
  }
}
#endif
#endif
