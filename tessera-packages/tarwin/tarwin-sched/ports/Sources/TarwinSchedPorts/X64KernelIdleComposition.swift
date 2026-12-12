#if arch(x86_64) || !os(none)
import TarwinArchX64
import TarwinSched

/// Whether the four per-processor arrays of an x64 kernel idle composition
/// describe exactly one valid machine processor set. Tables, wake words,
/// observations and CPUID capabilities are parallel arrays: position `cpu`
/// is the architectural CPU index throughout. The count ceiling is the
/// machine-wide processor limit of section 32, not a policy choice of the
/// idle port.
@_semantics("tarwin.context.any")
public func x64KernelIdleCompositionShapeValid(
  tableCount: Int, wakeWordCount: Int, observationCount: Int, capabilityCount: Int
) -> Bool {
  kernelIdleCompositionCPUCountValid(tableCount) && wakeWordCount == tableCount
    && observationCount == tableCount && capabilityCount == tableCount
}

/// The uniform stride of a contiguous per-CPU wake-block array, or nil
/// when the processor evidence cannot use one layout. A CPU whose
/// MONITOR/MWAIT evidence is not usable receives a nil word and no storage
/// of its own is ever referenced, but its stride position is kept so every
/// word remains at `base + cpu * stride`. The stride is the largest usable
/// CPU's block size. Because every valid size is a power of two, that base
/// alignment also aligns each smaller CPU block; the larger stride never
/// lends one CPU's CPUID evidence to another because every word constructor
/// still validates its own processor's capabilities. Zero means every CPU
/// is unusable and no storage is needed.
// Invariant: indexes are bounded by the input buffer's validated count;
// capability values are copied before use.
@_semantics("tarwin.context.any")
public func x64KernelIdleUniformWakeBlockBytes(
  _ capabilities: UnsafeBufferPointer<X64MonitorWaitCapabilities>
) -> Int? {
  let cpuCount = capabilities.count
  guard cpuCount > 0, cpuCount <= 4_096 else { return nil }
  var block = 0
  for index in 0..<cpuCount {
    let cpuCapabilities = unsafe capabilities[index]
    guard cpuCapabilities.usable else { continue }
    let bytes = cpuCapabilities.wakeBlockBytes
    if bytes > block { block = bytes }
  }
  return block
}

/// Bytes of contiguous wake-block storage needed for the per-CPU evidence,
/// or nil when the count or geometry cannot be represented. The buffer has
/// one stride position for every CPU, including unusable ones, so the base's
/// alignment to the uniform block size makes every used block aligned too.
@_semantics("tarwin.context.any")
public func x64KernelIdleWakeStorageBytes(
  capabilities: UnsafeBufferPointer<X64MonitorWaitCapabilities>
) -> Int? {
  guard let block = unsafe x64KernelIdleUniformWakeBlockBytes(capabilities)
  else { return nil }
  guard block != 0 else { return 0 }
  let cpuCount = capabilities.count
  let (bytes, overflow) = cpuCount.multipliedReportingOverflow(by: block)
  return overflow ? nil : bytes
}
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Build every CPU's optional monitored wake word in one pinned contiguous
/// allocation. `storage` must have exactly
/// `x64KernelIdleWakeStorageBytes(capabilities:)` bytes and, when nonzero,
/// be aligned to the uniform block stride. The output is the parallel
/// optional-word array `X64KernelIdleComposition` takes. False
/// means the shape or machine evidence is malformed; output slots written
/// before the failure are still initialized values, never dangling handles,
/// but the composition must not use the array after a false result because
/// later slots may be untouched.
// Invariant: the caller keeps both buffers valid and pinned for the machine
// lifetime. `block` arithmetic uses a byte count validated nonzero by
// `capabilities.usable`; each word initializer independently validates the
// exact aligned block before zeroing it. Output indexes are loop indexes
// below the checked CPU count and output count.
@_semantics("tarwin.context.any")
@unsafe public func x64BuildKernelIdleWakeWords(
  capabilities: UnsafeBufferPointer<X64MonitorWaitCapabilities>,
  storage: UnsafeMutableRawBufferPointer,
  into words: UnsafeMutableBufferPointer<X64IdleWakeWord?>
) -> Bool {
  guard let block = unsafe x64KernelIdleUniformWakeBlockBytes(capabilities),
    let bytes = unsafe x64KernelIdleWakeStorageBytes(capabilities: capabilities),
    words.count >= capabilities.count, storage.count == bytes
  else { return false }
  guard block != 0 else {
    for cpu in capabilities.indices { unsafe words[cpu] = nil }
    return true
  }
  guard let base = storage.baseAddress else { return false }
  for cpu in capabilities.indices {
    let cpuCapabilities = unsafe capabilities[cpu]
    guard cpuCapabilities.usable else {
      unsafe words[cpu] = nil
      continue
    }
    guard
      let word = unsafe X64IdleWakeWord(
        storage: base.advanced(by: cpu * block), bytes: block,
        capabilities: cpuCapabilities)
    else { return false }
    unsafe words[cpu] = word
  }
  return true
}

/// The fixed per-processor x64 idle composition a kernel platform uses.
///
/// `X64SchedulerIdleLane` is deliberately one CPU's mechanism: its wake-word
/// block and pre-decision observation must never be shared. This composition
/// is the allocation-free whole-machine owner that keeps those pieces in
/// parallel CPU order. It does not allocate or scan at idle time. Boot pins
/// one validated idle table, one optional wake word, one capability record
/// and one observation cell for every processor; afterwards the platform's
/// small hooks are constant work:
///
/// * `KernelSchedulerPlatform.prepareIdleWait` calls `prepareWait` for the
///   current CPU before the scheduler decides there is no work;
/// * `KernelSchedulerPlatform.publishThreadWork` calls `signalWork` for the
///   remote CPU before the reschedule interrupt;
/// * `waitForInterrupt(plan:)` calls `enter`, with the machine's independent
///   wake alarm when the selected state may stop the local APIC timer.
///
/// A nil wake word is exact machine evidence, not composition corruption:
/// MONITOR/MWAIT rows in that CPU's lane fall back to the architectural halt
/// wait, while port and halt rows remain available. The reschedule interrupt
/// is still sent by the platform for every publication, so the word is the
/// architecture-private fast wake evidence rather than the correctness
/// fallback.
///
/// The value owns no memory. Its sendability rests on the exact ownership
/// discipline documented by the initializer: tables and words are immutable
/// boot facts, each observation cell is touched only by its owning CPU's
/// serialized idle path, and wake-word publication uses the architecture's
/// atomic signal operation. Arm64 and rv64 need no equivalent wake-word
/// composition because their architectural WFI waits end on the reschedule
/// interrupt itself; their scheduler idle lanes already expose the same
/// governor and independent-alarm contract without a monitored word.
@safe
public struct X64KernelIdleComposition: @unchecked Sendable {
  /// Processors in the composed machine.
  public let cpuCount: Int
  public let retention: X64IdleRetention
  public let clearBuffers: Bool

  private let capabilities: UnsafeBufferPointer<X64MonitorWaitCapabilities>
  private let tables: UnsafeBufferPointer<X64SchedulerIdleTable>
  private let wakeWords: UnsafeBufferPointer<X64IdleWakeWord?>
  private let observations: UnsafeMutableBufferPointer<X64SchedulerIdleObservation>

  /// Compose parallel pinned per-CPU state. `tables[cpu]` is that CPU's
  /// already validated governor table, `wakeWords[cpu]` its optional
  /// monitored-word handle, `capabilities[cpu]` the MONITOR/MWAIT evidence
  /// probed on that CPU and `observations[cpu]` storage private to that CPU.
  /// Every observation cell is initialized here, so the memory need only be
  /// valid for writing. Nil when the arrays do not describe exactly one
  /// valid processor set. Capabilities are deliberately per CPU: a machine
  /// whose processors do not enumerate identical MWAIT support must not
  /// borrow the boot CPU's evidence for another processor's instructions.
  // Invariant: the caller of this `@unsafe` initializer keeps all four
  // buffers valid, pinned and unaliased for the composition's life. Tables,
  // wake words and capabilities are immutable after boot. `observations[cpu]`
  // is written only through this composition by the idle path executing on
  // `cpu`, while publication reaches only the separate atomic wake-word
  // block. Bounds are checked before element access or pointer formation.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    tables: UnsafeBufferPointer<X64SchedulerIdleTable>,
    wakeWords: UnsafeBufferPointer<X64IdleWakeWord?>,
    observations: UnsafeMutableBufferPointer<X64SchedulerIdleObservation>,
    capabilities: UnsafeBufferPointer<X64MonitorWaitCapabilities>,
    retention: X64IdleRetention,
    clearBuffers: Bool = false
  ) {
    guard x64KernelIdleCompositionShapeValid(
      tableCount: tables.count, wakeWordCount: wakeWords.count,
      observationCount: observations.count, capabilityCount: capabilities.count)
    else { return nil }
    let observationCount = observations.count
    for index in 0..<observationCount {
      unsafe observations[index] = X64SchedulerIdleObservation()
    }
    cpuCount = tables.count
    unsafe self.tables = tables
    unsafe self.wakeWords = wakeWords
    unsafe self.observations = observations
    unsafe self.capabilities = capabilities
    self.retention = retention
    self.clearBuffers = clearBuffers
  }

  /// The MONITOR/MWAIT evidence probed on one CPU, or nil outside the
  /// composed processor set. Boot and diagnostics use this exact per-CPU
  /// evidence; the idle lane never substitutes another processor's CPUID.
  // Invariant: `cpu` is checked against the count fixed at initialization
  // before the immutable parallel capability array is read.
  @_semantics("tarwin.context.any")
  public func capabilities(on cpu: Int) -> X64MonitorWaitCapabilities? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe capabilities[cpu]
  }

  /// One CPU's validated governor table, or nil outside the composed
  /// processor set. The platform uses the table's `idleStates` buffer as its
  /// answer to the scheduler's idle-state hook.
  // Invariant: `cpu` is checked against the count fixed at initialization
  // before the parallel table array is read.
  @_semantics("tarwin.context.any")
  public func table(on cpu: Int) -> X64SchedulerIdleTable? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return unsafe tables[cpu]
  }

  /// One CPU's lane value. The lane is assembled on demand rather than
  /// stored per CPU: all of its state already lives in the pinned table,
  /// wake word and observation cell, so copying the small handle adds no
  /// ownership or synchronization edge.
  // Invariant: as the initializer. `observations.baseAddress` is valid for
  // `cpuCount` initialized cells; `cpu` is range-checked before the pointer
  // is advanced. The lane initializer receives only that CPU's cell.
  @_semantics("tarwin.context.any")
  public func lane(on cpu: Int) -> X64SchedulerIdleLane? {
    guard cpu >= 0, cpu < cpuCount, let observationBase = unsafe observations.baseAddress
    else { return nil }
    let table = unsafe tables[cpu]
    let wakeWord = unsafe wakeWords[cpu]
    let cpuCapabilities = unsafe capabilities[cpu]
    let observation = unsafe observationBase.advanced(by: cpu)
    return unsafe X64SchedulerIdleLane(
      table: table, capabilities: cpuCapabilities, retention: retention,
      wakeWord: wakeWord, observation: observation,
      clearBuffers: clearBuffers)
  }

  /// The kernel's pre-decision observation hook for one CPU. Invalid CPU
  /// evidence is ignored rather than faulting the idle loop; a valid CPU
  /// without a wake word simply has nothing to observe.
  // Invariant: as `lane(on:)`; the operation is one bounded word load and
  // cell write on the calling CPU.
  @_semantics("tarwin.context.any")
  public func prepareWait(on cpu: Int) {
    lane(on: cpu)?.prepareWait()
  }

  /// Publish scheduler-visible work to the CPU's monitored word. True means
  /// an exact wake word existed and was advanced. False means the CPU is
  /// outside the composition or has no monitored word; it is not a wake
  /// failure because the platform still sends the reschedule interrupt that
  /// every architectural fallback observes.
  // Invariant: `cpu` is checked before the immutable parallel word array is
  // read. The architecture signal operation is the single write to the
  // target CPU's independent wake block.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func signalWork(on cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount, let word = unsafe wakeWords[cpu] else { return false }
    _ = word.signal()
    return true
  }

  /// Enter one CPU's governor-selected idle state without an independent
  /// wake alarm, exactly as its lane defines. Nil means the platform named
  /// a CPU outside the composed machine rather than an idle outcome.
  // Invariant: as `lane(on:)`; entry remains the lane's interrupt-masked,
  // single-CPU hardware operation.
  @_semantics("tarwin.context.any")
  public func enter(plan: IdleGovernorPlan, on cpu: Int) -> X64SchedulerIdleOutcome? {
    lane(on: cpu)?.enter(plan: plan)
  }

  /// Enter one CPU's governor-selected idle state with the machine's exact
  /// independent wake alarm carrying a timer-stopping deadline. Registration
  /// and withdrawal ordering are the lane's, including the rule that the
  /// alarm is never held across the architectural halt fallback.
  // Invariant: as `lane(on:)`; the alarm owner supplies the cross-CPU
  // serialization required by `SchedulerIdleWakeAlarm`.
  @_semantics("tarwin.context.any")
  public func enter<Alarm: SchedulerIdleWakeAlarm & ~Copyable>(
    plan: IdleGovernorPlan, on cpu: Int, wakeAlarm: inout Alarm
  ) -> X64SchedulerIdleOutcome? {
    lane(on: cpu)?.enter(plan: plan, cpu: cpu, wakeAlarm: &wakeAlarm)
  }
}
#endif
