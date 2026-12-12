import TarwinTime

/// The hardware owner of one independent idle-wake alarm.
///
/// Deadlines and the clock sample are in one exact alarm timebase chosen by
/// the implementation. They may be scheduler Monotonic nanoseconds or the
/// hardware comparator's counter units, but conversion happens before this
/// boundary and both values always use the same monotonic timebase. The
/// alarm is independent because it keeps running in an idle state whose
/// per-CPU timer may stop; it is also machine-wide, so one target CPU is
/// woken for the earliest registered deadline at a time.
///
/// `armIdleWake` replaces the previous target atomically from the caller's
/// point of view. False means the old hardware state remains owned by the
/// alarm; an implementation must not report failure after partially moving
/// the alarm. Cancellation is unconditional: an alarm interrupt already
/// delivered may still be the reason the target leaves idle, but no new
/// deadline is pending after cancellation.
public protocol SchedulerIdleWakeHardware: ~Copyable {
  @_semantics("tarwin.context.any")
  mutating func armIdleWake(deadline: UInt64, target cpu: Int) -> Bool

  @_semantics("tarwin.context.any")
  mutating func cancelIdleWake()

  /// The same monotonic timebase as the deadlines.
  @_semantics("tarwin.context.any")
  mutating func idleWakeNow() -> UInt64
}

/// The scheduler-port boundary of one independent idle-wake alarm.
/// Implementations are serialized by their owner; registration and
/// withdrawal are normally paired around one timer-stopping idle entry.
/// `wakeAt` at this boundary is the scheduler's Monotonic nanosecond
/// deadline carried by `IdleGovernorPlan`. An implementation whose hardware
/// counts in another epoch or frequency converts internally and reports
/// failure rather than accepting an unrepresentable deadline.
public protocol SchedulerIdleWakeAlarm: ~Copyable {
  /// Register the wake the CPU must not lose. The value is the exact
  /// scheduler Monotonic nanosecond deadline. False means the exact alarm
  /// chain is unavailable, so a timer-stopping state must not be entered for
  /// this deadline.
  @_semantics("tarwin.context.any")
  mutating func enteringIdle(on cpu: Int, wakeAt: UInt64) -> Bool

  /// Withdraw the CPU's registration after any idle entry that used it.
  /// False is exact hardware-divergence evidence; the registration itself
  /// has still been removed.
  @_semantics("tarwin.context.any")
  @discardableResult
  mutating func leftIdle(on cpu: Int) -> Bool
}

/// A fixed-memory multiplexer for one machine-wide independent idle-wake
/// alarm.
///
/// Every CPU may register one pending scheduler wake. The multiplexer keeps
/// those registrations in a binary min-tree and programs the hardware for
/// the earliest one. An already-due alarm is never stolen from its target:
/// reprogramming could withdraw the very interrupt that makes the target
/// leave idle. Registration of another CPU therefore preserves a due target
/// and the target's withdrawal reprograms the next wake. A later wake also
/// leaves an earlier alarm unchanged; when the earlier target leaves, the
/// exact chain programs the later one.
///
/// This type owns no serialization. The composition that shares it between
/// CPUs must call every operation inside one alarm-owner critical section.
/// That section may be short and non-sleeping: a tree update costs at most
/// one comparison per level, with no allocation, scan of the machine or
/// retry. On the section 32 ceiling of 4,096 CPUs it is twelve comparisons.
///
/// The multiplexer is deliberately timebase-neutral: it multiplexes the
/// exact instants its hardware adapter accepts. It therefore does not itself
/// conform to `SchedulerIdleWakeAlarm`, whose public scheduler-port deadline
/// is Monotonic nanoseconds. A composition that reuses this engine performs
/// or proves that conversion in the small adapter layer that owns the
/// protocol boundary.
///
/// Storage is caller-pinned and initialized once at boot. The value is
/// noncopyable because its bookkeeping and the hardware ownership are one
/// state machine; copying it would give two owners divergent beliefs about
/// the same alarm.
@safe
public struct SchedulerIdleWakeMultiplexer<Hardware: SchedulerIdleWakeHardware & ~Copyable>:
  ~Copyable
{
  public let cpuCount: Int
  private let treeWidth: Int
  private let treeDeadlines: UnsafeMutableBufferPointer<UInt64>
  private let treeCPUs: UnsafeMutableBufferPointer<Int>
  private var armedCPU = -1
  private var armedDeadline = UInt64.max
  /// True after the hardware refused a replacement needed by a withdrawal.
  /// The multiplexer fails closed from then on: the registration that owned
  /// the old alarm is gone, so old hardware state is no longer exact evidence
  /// for every registered deadline. Entry-side refusal instead rolls the
  /// registration back, leaves the prior chain intact and does not fail the
  /// multiplexer.
  public private(set) var hardwareFailed = false
  public private(set) var hardware: Hardware

  /// Sample the hardware timebase for an adapter in this module. The public
  /// hardware property remains immutable outside the owner state machine;
  /// this internal operation is the one controlled mutation path needed by
  /// the Monotonic conversion adapter.
  // Invariant: the caller holds the same serialization as every other
  // multiplexer operation.
  @_semantics("tarwin.context.any")
  mutating func sampleIdleWakeNow() -> UInt64 {
    hardware.idleWakeNow()
  }

  /// Tree nodes needed for `cpuCount` CPUs, or nil when the shape cannot be
  /// represented. The count includes the unused node zero, so width one and
  /// one CPU need two elements in each parallel buffer.
  @_semantics("tarwin.context.any")
  public static func storageNodes(cpuCount: Int) -> Int? {
    guard cpuCount > 0 else { return nil }
    var width = 1
    while width < cpuCount {
      let (next, overflow) = width.multipliedReportingOverflow(by: 2)
      guard !overflow else { return nil }
      width = next
    }
    let (nodes, overflow) = width.multipliedReportingOverflow(by: 2)
    return overflow ? nil : nodes
  }

  /// Initialize the multiplex tree in caller-pinned scratch memory. Both
  /// buffers must have exactly `storageNodes(cpuCount:)` elements and stay
  /// pinned, private and unaliased for the machine's life. Nil for invalid
  /// geometry. The memory need only be valid for writing: every element is
  /// initialized before the multiplexer can be used.
  // Invariant: the caller of this unsafe initializer keeps both buffers
  // valid, pinned and exclusive for the multiplexer lifetime. Element writes
  // are bounds-checked by the validated count equality.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    cpuCount: Int, hardware: consuming Hardware,
    deadlines: UnsafeMutableBufferPointer<UInt64>,
    cpus: UnsafeMutableBufferPointer<Int>
  ) {
    guard cpuCount > 0,
      let nodes = Self.storageNodes(cpuCount: cpuCount),
      deadlines.count == nodes,
      cpus.count == nodes
    else { return nil }
    var width = 1
    while width < cpuCount { width <<= 1 }
    unsafe deadlines.initialize(repeating: UInt64.max)
    unsafe cpus.initialize(repeating: -1)
    self.cpuCount = cpuCount
    treeWidth = width
    unsafe treeDeadlines = deadlines
    unsafe treeCPUs = cpus
    self.hardware = hardware
  }

  /// The earliest registered wake. This is scheduler-side evidence: while a
  /// due target is being preserved it may differ from the alarm's current
  /// target.
  // Invariant: node one exists because initialization required the complete
  // fixed tree. External serialization makes the two words one consistent
  // registration.
  @_semantics("tarwin.context.any")
  public func earliestWake() -> (cpu: Int, deadline: UInt64)? {
    let cpu = unsafe treeCPUs[1]
    let deadline = unsafe treeDeadlines[1]
    return cpu >= 0 ? (cpu, deadline) : nil
  }

  // Invariant: `cpu` was checked by the public entry point. The tree shape
  // is the power-of-two shape proved at initialization, so the leaf exists
  // and every halving step reaches node one.
  @_semantics("tarwin.context.any")
  private func updateTree(cpu: Int, deadline: UInt64) {
    var node = treeWidth + cpu
    unsafe treeDeadlines[node] = deadline
    unsafe treeCPUs[node] = deadline == UInt64.max ? -1 : cpu
    node /= 2
    while node != 0 {
      let left = node * 2
      let right = left + 1
      if unsafe treeDeadlines[left] <= treeDeadlines[right] {
        unsafe treeDeadlines[node] = treeDeadlines[left]
        unsafe treeCPUs[node] = treeCPUs[left]
      } else {
        unsafe treeDeadlines[node] = treeDeadlines[right]
        unsafe treeCPUs[node] = treeCPUs[right]
      }
      node /= 2
    }
  }

  /// Reconcile the one hardware alarm with the tree root. True means either
  /// the correct earliest alarm is programmed or the existing earlier/due
  /// alarm is an exact link in the chain that will reach it. False means
  /// hardware refused a required replacement while preserving its old state;
  /// the caller decides whether the mutation can be rolled back or is exact
  /// hardware-divergence evidence.
  // Invariant: as `earliestWake`; the caller holds the multiplexer owner's
  // serialization. Hardware is touched only through the adapter contract.
  @_semantics("tarwin.context.any")
  private mutating func reconcile(preserveDueTarget: Bool) -> Bool {
    let bestCPU = unsafe treeCPUs[1]
    let bestDeadline = unsafe treeDeadlines[1]
    guard bestCPU >= 0 else {
      hardware.cancelIdleWake()
      armedCPU = -1
      armedDeadline = UInt64.max
      return !hardwareFailed
    }
    guard !hardwareFailed else { return false }

    if armedCPU >= 0 {
      if bestCPU == armedCPU, bestDeadline == armedDeadline { return true }
      if bestCPU != armedCPU {
        if preserveDueTarget, armedDeadline <= hardware.idleWakeNow() { return true }
        if bestDeadline >= armedDeadline { return true }
      }
    }

    guard hardware.armIdleWake(deadline: bestDeadline, target: bestCPU) else {
      return false
    }
    armedCPU = bestCPU
    armedDeadline = bestDeadline
    return true
  }

  /// Register `wakeAt` as the next wake `cpu` must not lose while its local
  /// timer is stopped. Registering again replaces the CPU's old registration.
  /// False for invalid input, hardware refusal or after hardware divergence.
  /// A hardware refusal rolls the tree back to the CPU's old registration:
  /// because the hardware contract preserves the old alarm atomically, the
  /// prior chain remains exact and a later attempt may succeed. A caller
  /// using the alarm to admit a timer-stopping idle state must fall back to
  /// the architectural shallow wait on false.
  // Invariant: as `updateTree` and `reconcile`.
  @_semantics("tarwin.context.any")
  public mutating func enteringIdle(on cpu: Int, wakeAt: UInt64) -> Bool {
    guard cpu >= 0, cpu < cpuCount, wakeAt != UInt64.max, !hardwareFailed else { return false }
    let leaf = treeWidth + cpu
    let oldDeadline = unsafe treeDeadlines[leaf]
    updateTree(cpu: cpu, deadline: wakeAt)
    guard reconcile(preserveDueTarget: true) else {
      updateTree(cpu: cpu, deadline: oldDeadline)
      return false
    }
    return true
  }

  /// Withdraw `cpu`'s registration after it leaves idle. When the CPU owned
  /// the hardware alarm, the earliest remaining registration is programmed
  /// before this returns; with none left the alarm is disarmed. A false
  /// result means the hardware replacement was refused and this multiplexer
  /// is failed closed; the tree withdrawal itself is still exact.
  // Invariant: as `updateTree` and `reconcile`.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func leftIdle(on cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    updateTree(cpu: cpu, deadline: UInt64.max)
    if cpu == armedCPU {
      armedCPU = -1
      armedDeadline = UInt64.max
    }
    let covered = reconcile(preserveDueTarget: false)
    if !covered { hardwareFailed = true }
    return covered
  }
}

/// A scheduler-port idle-wake alarm whose hardware programs absolute counter
/// comparator values while the governor speaks Monotonic nanoseconds.
///
/// The adapter owns the exact epoch conversion that a caller would otherwise
/// have to repeat at every idle entry. It samples the alarm counter through
/// the hardware adapter, converts the governor's Monotonic deadline with the
/// pinned `SystemClocks` running epoch, and registers the resulting compare
/// value in the timebase-neutral multiplexer. A past deadline converts to
/// the sample itself, so it is due immediately rather than being dropped or
/// rounded into the future. Suspend, overflow and every other unrepresentable
/// conversion fail registration; the architecture lane then uses its shallow
/// architectural fallback.
///
/// `SystemClocks` is the clock owner's pinned published copy. The adapter
/// never mutates it and does not recompute conversion parameters itself. As
/// with the underlying multiplexer, callers serialize operations across CPUs.
@safe
public struct SchedulerMonotonicIdleWakeAlarm<Hardware: SchedulerIdleWakeHardware & ~Copyable>:
  SchedulerIdleWakeAlarm, ~Copyable
{
  private var multiplexer: SchedulerIdleWakeMultiplexer<Hardware>
  private let clocks: UnsafePointer<SystemClocks>

  /// Tree-node requirement of the underlying fixed multiplexer.
  @_semantics("tarwin.context.any")
  public static func storageNodes(cpuCount: Int) -> Int? {
    SchedulerIdleWakeMultiplexer<Hardware>.storageNodes(cpuCount: cpuCount)
  }

  /// True after the hardware refused an atomic replacement. Registration
  /// through this adapter is failed closed from then on.
  public var hardwareFailed: Bool { multiplexer.hardwareFailed }

  /// Compose the conversion adapter and multiplex tree in caller-pinned
  /// memory. `clocks` must remain pinned and represent the same counter epoch
  /// that `hardware` samples for the composition's life. All other storage
  /// requirements are exactly those of `SchedulerIdleWakeMultiplexer`.
  // Invariant: the caller of this unsafe initializer keeps `clocks` and both
  // tree buffers valid, pinned and exclusive for the alarm lifetime. The
  // multiplexer invariant covers the tree element writes.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    cpuCount: Int, hardware: consuming Hardware,
    deadlines: UnsafeMutableBufferPointer<UInt64>,
    cpus: UnsafeMutableBufferPointer<Int>,
    clocks: UnsafePointer<SystemClocks>
  ) {
    guard
      let multiplexer = unsafe SchedulerIdleWakeMultiplexer(
        cpuCount: cpuCount, hardware: hardware, deadlines: deadlines, cpus: cpus)
    else { return nil }
    self.multiplexer = multiplexer
    unsafe self.clocks = clocks
  }

  /// Register the scheduler Monotonic wake after exact conversion into the
  /// counter epoch. False leaves the timer-stopping state inadmissible.
  // Invariant: `clocks` is the pinned published clock admitted by init. The
  // hardware counter sample and conversion happen inside the caller's alarm
  // serialization, and the resulting compare value uses the multiplexer's
  // timebase.
  @_semantics("tarwin.context.any")
  public mutating func enteringIdle(on cpu: Int, wakeAt: UInt64) -> Bool {
    let counter = multiplexer.sampleIdleWakeNow()
    guard let compare = unsafe clocks.pointee.compareValue(forMonotonic: wakeAt, counter: counter)
    else { return false }
    return multiplexer.enteringIdle(on: cpu, wakeAt: compare)
  }

  /// Withdraw the CPU's registration after the idle entry that used it.
  // Invariant: as the underlying multiplexer withdrawal.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func leftIdle(on cpu: Int) -> Bool {
    multiplexer.leftIdle(on: cpu)
  }
}
