// Compiled for the kernel architectures, and hosted, where count
// validation is tested.
#if arch(arm64) || arch(riscv64) || arch(x86_64) || !os(none)
#if arch(arm64) || !os(none)
import TarwinArchAarch64
#endif
#if arch(riscv64) || !os(none)
import TarwinArchRv64
#endif
import TarwinSched

/// Whether a whole-machine idle composition has a valid architectural
/// processor count. The ceiling is the machine-wide processor limit of
/// section 32, so idle composition cannot become a silent machine-size
/// policy of its own.
@_semantics("tarwin.context.any")
public func kernelIdleCompositionCPUCountValid(_ cpuCount: Int) -> Bool {
  cpuCount > 0 && cpuCount <= 4_096
}
#endif

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// The fixed whole-machine aarch64 firmware-idle composition.
///
/// The PSCI client is machine-wide, while each governor table and the
/// suspend context whose pinned memory survives a power-down state are
/// private to one CPU. This value keeps exactly those ownership edges: boot
/// pins one validated table and one context for every processor, and idle
/// entry assembles the small lane handle in constant time without allocating
/// or scanning. The architectural WFI fallback needs no architecture-private
/// publication hook because the scheduler's reschedule interrupt itself ends
/// the wait.
///
/// The value owns no memory. Its sendability rests on the initializer's
/// ownership discipline: the tables and client are immutable boot facts and
/// `contexts[cpu]` is used only by the serialized idle path running on that
/// CPU.
@safe
public struct ArmKernelIdleComposition: @unchecked Sendable {
  /// Processors in the composed machine.
  public let cpuCount: Int
  /// The machine's exact PSCI client.
  public let client: ArmPSCIClient

  private let tables: UnsafeBufferPointer<ArmSchedulerIdleTable>
  private let contexts: UnsafeBufferPointer<ArmSuspendContext>

  /// Compose parallel per-CPU governor tables and suspend contexts with the
  /// machine's exact PSCI client. `tables[cpu]` and `contexts[cpu]` must be
  /// the pinned state of architectural CPU `cpu`. Nil when the arrays do not
  /// describe exactly one valid kernel machine.
  // Invariant: the caller of this `@unsafe` initializer keeps both buffers
  // and every context's backing memory valid, pinned and unaliased for the
  // composition's life. Tables are immutable after boot; context writes are
  // made only by the idle entry executing on the owning CPU. Bounds are
  // checked before element access.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    tables: UnsafeBufferPointer<ArmSchedulerIdleTable>, client: ArmPSCIClient,
    contexts: UnsafeBufferPointer<ArmSuspendContext>
  ) {
    guard kernelIdleCompositionCPUCountValid(contexts.count),
      tables.count == contexts.count
    else { return nil }
    cpuCount = contexts.count
    self.client = client
    unsafe self.tables = tables
    unsafe self.contexts = contexts
  }

  /// One CPU's validated governor table, or nil outside the composed
  /// machine.
  // Invariant: `cpu` is checked against the fixed count before the parallel
  // immutable table array is read.
  @_semantics("tarwin.context.any")
  public func table(on cpu: Int) -> ArmSchedulerIdleTable? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe tables[cpu]
  }

  /// One CPU's pinned suspend context, or nil outside the composed machine.
  // Invariant: `cpu` is checked against the fixed count before the parallel
  // immutable context array is read.
  @_semantics("tarwin.context.any")
  public func context(on cpu: Int) -> ArmSuspendContext? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe contexts[cpu]
  }

  /// One CPU's firmware-idle lane. The lane is assembled on demand because
  /// all state already lives in the immutable per-CPU table, machine client
  /// and pinned per-CPU context; copying the small handle creates no
  /// ownership edge.
  // Invariant: as `table(on:)` and `context(on:)`; the lane initializer
  // receives only the owning CPU's table and context.
  @_semantics("tarwin.context.any")
  public func lane(on cpu: Int) -> ArmSchedulerIdleLane? {
    guard let table = table(on: cpu), let context = context(on: cpu) else { return nil }
    return ArmSchedulerIdleLane(table: table, client: client, context: context)
  }

  /// Enter one CPU's governor-selected idle state without an independent
  /// wake alarm. Nil means the platform named a CPU outside the composed
  /// machine rather than an idle outcome.
  // Invariant: entry remains the lane's interrupt-masked, single-CPU
  // firmware operation.
  @_semantics("tarwin.context.any")
  public func enter(plan: IdleGovernorPlan, on cpu: Int) -> ArmSchedulerIdleOutcome? {
    lane(on: cpu)?.enter(plan: plan)
  }

  /// Enter one CPU's governor-selected idle state with the machine's exact
  /// independent wake alarm carrying a timer-stopping deadline. Registration
  /// and withdrawal ordering are the lane's, including withdrawal before a
  /// shallow architectural fallback.
  // Invariant: as `lane(on:)`; the alarm owner supplies the cross-CPU
  // serialization required by `SchedulerIdleWakeAlarm`.
  @_semantics("tarwin.context.any")
  public func enter<Alarm: SchedulerIdleWakeAlarm & ~Copyable>(
    plan: IdleGovernorPlan, on cpu: Int, wakeAlarm: inout Alarm
  ) -> ArmSchedulerIdleOutcome? {
    lane(on: cpu)?.enter(plan: plan, cpu: cpu, wakeAlarm: &wakeAlarm)
  }
}
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// The fixed whole-machine rv64 firmware-idle composition.
///
/// Each governor table and the pinned context that survives a non-retentive
/// hart suspend are private to one hart. Boot pins one validated table and
/// one context for every hart; idle entry assembles the small lane in
/// constant time and never allocates or scans. The architectural WFI
/// fallback needs no architecture-private publication hook because the
/// scheduler's reschedule interrupt itself ends the wait.
///
/// The value owns no memory. Its sendability rests on the initializer's
/// ownership discipline: the tables are immutable after validation and
/// `contexts[cpu]` is touched only by the serialized idle path running on
/// that hart.
@safe
public struct RvKernelIdleComposition: @unchecked Sendable {
  /// Harts in the composed machine.
  public let cpuCount: Int
  private let tables: UnsafeBufferPointer<RvSchedulerIdleTable>
  private let contexts: UnsafeBufferPointer<RvSuspendContext>

  /// Compose parallel per-hart governor tables and suspend contexts.
  /// `tables[cpu]` and `contexts[cpu]` must be the pinned state of
  /// architectural hart `cpu`. Nil when the arrays do not describe exactly
  /// one valid kernel machine.
  // Invariant: the caller of this `@unsafe` initializer keeps both buffers
  // and every context's backing memory valid, pinned and unaliased for the
  // composition's life. Tables are immutable after boot; context writes are
  // made only by the idle entry executing on the owning hart. Bounds are
  // checked before element access.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    tables: UnsafeBufferPointer<RvSchedulerIdleTable>,
    contexts: UnsafeBufferPointer<RvSuspendContext>
  ) {
    guard kernelIdleCompositionCPUCountValid(contexts.count),
      tables.count == contexts.count
    else { return nil }
    cpuCount = contexts.count
    unsafe self.tables = tables
    unsafe self.contexts = contexts
  }

  /// One hart's validated governor table, or nil outside the composed
  /// machine.
  // Invariant: `cpu` is checked against the fixed count before the parallel
  // immutable table array is read.
  @_semantics("tarwin.context.any")
  public func table(on cpu: Int) -> RvSchedulerIdleTable? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe tables[cpu]
  }

  /// One hart's pinned suspend context, or nil outside the composed machine.
  // Invariant: `cpu` is checked against the fixed count before the parallel
  // immutable context array is read.
  @_semantics("tarwin.context.any")
  public func context(on cpu: Int) -> RvSuspendContext? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe contexts[cpu]
  }

  /// One hart's firmware-idle lane. The lane is assembled on demand because
  /// all state already lives in the immutable per-hart table and pinned
  /// per-hart context; copying the small handle creates no ownership edge.
  // Invariant: as `table(on:)` and `context(on:)`; the lane initializer
  // receives only the owning hart's table and context.
  @_semantics("tarwin.context.any")
  public func lane(on cpu: Int) -> RvSchedulerIdleLane? {
    guard let table = table(on: cpu), let context = context(on: cpu) else { return nil }
    return RvSchedulerIdleLane(table: table, context: context)
  }

  /// Enter one hart's governor-selected idle state without an independent
  /// wake alarm. Nil means the platform named a hart outside the composed
  /// machine rather than an idle outcome.
  // Invariant: entry remains the lane's interrupt-masked, single-hart
  // firmware operation.
  @_semantics("tarwin.context.any")
  public func enter(plan: IdleGovernorPlan, on cpu: Int) -> RvSchedulerIdleOutcome? {
    lane(on: cpu)?.enter(plan: plan)
  }

  /// Enter one hart's governor-selected idle state with the machine's exact
  /// independent wake alarm carrying a timer-stopping deadline. Registration
  /// and withdrawal ordering are the lane's, including withdrawal before a
  /// shallow architectural fallback.
  // Invariant: as `lane(on:)`; the alarm owner supplies the cross-hart
  // serialization required by `SchedulerIdleWakeAlarm`.
  @_semantics("tarwin.context.any")
  public func enter<Alarm: SchedulerIdleWakeAlarm & ~Copyable>(
    plan: IdleGovernorPlan, on cpu: Int, wakeAlarm: inout Alarm
  ) -> RvSchedulerIdleOutcome? {
    lane(on: cpu)?.enter(plan: plan, cpu: cpu, wakeAlarm: &wakeAlarm)
  }
}
#endif
