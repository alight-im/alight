import TarwinSched

/// One CPU lane's architecture implementation of the kernel
/// floating-point bracket of Tarwin section 12.10 rule 2.
///
/// The architecture packages own the register copies. This small boundary
/// is what the scheduler port composes: a conforming lane has fixed,
/// pinned frame storage before it is installed, answers the number of
/// nesting frames that storage holds and copies into or out of one frame
/// without changing which scheduler machine operation is in flight. The
/// methods are separate names from the architecture lanes' unsafe machine
/// entry points so the port can state the composition invariant once and
/// the same boundary can be exercised against a processor model on the
/// host.
public protocol SchedulerKernelFloatingPointBracket {
  /// Number of zero-based nesting frames installed in pinned storage.
  /// Scheduler compositions require at least
  /// `SchedulerHeart.maximumKernelFloatingPointDepth` frames per CPU.
  @_semantics("tarwin.context.any")
  var kernelFloatingPointFrames: Int { get }

  /// Save the live ordinary floating-point/vector state into frame
  /// `depth` and install the architecture's reset kernel control state.
  /// False means the frame or the machine state needed for the copy is
  /// absent; no floating-point instruction may be executed on that
  /// evidence.
  @_semantics("tarwin.context.any")
  func enterKernelBracket(depth: Int) -> Bool

  /// Restore the state saved by the matching `enterKernelBracket` on the
  /// same CPU. False carries the same fail-closed meaning as entry.
  @_semantics("tarwin.context.any")
  func leaveKernelBracket(depth: Int) -> Bool
}

/// A scheduler machine with its kernel floating-point bracket wired to
/// the architecture lane of its CPU. All ordinary scheduler-machine work
/// remains the inner machine's; only `saveUserFPForKernel` and
/// `restoreUserFPForKernel` are intercepted. This split is the port's
/// composition boundary: TarwinSched owns bracket nesting and deferred
/// dispatch, the architecture owns the register copy, and the machine
/// that knows thread frames, accounting, idle and tracing remains
/// independent of both.
///
/// Construction refuses a lane with fewer frames than the scheduler's
/// fixed nesting depth. After construction a refusal is impossible in a
/// correct composition because the scheduler bounds depth itself; one is
/// nevertheless latched in `bracketRefused` rather than being silently
/// treated as a saved or restored register frame. The scheduler machine
/// contract has no failure return for these hooks, so the latch is the
/// composition's exact evidence that user state can no longer be trusted.
public struct KernelFloatingPointMachine<
  Machine: SchedulerMachine & ~Copyable,
  Bracket: SchedulerKernelFloatingPointBracket
>: SchedulerMachine, ~Copyable {
  public var machine: Machine
  public let bracket: Bracket
  /// True after the architecture lane refused an entry or exit copy.
  /// This is composition corruption evidence and is deliberately sticky.
  public private(set) var bracketRefused = false

  /// Compose a machine and bracket lane. Nil when the lane cannot hold
  /// every nesting frame `SchedulerHeart` may use. The caller owns the
  /// lane storage and keeps it pinned and CPU-private for the composed
  /// machine's lifetime.
  @_semantics("tarwin.context.any")
  public init?(machine: consuming Machine, bracket: Bracket) {
    guard bracket.kernelFloatingPointFrames
      >= SchedulerHeart<Machine>.maximumKernelFloatingPointDepth
    else { return nil }
    self.machine = machine
    self.bracket = bracket
  }

  @_semantics("tarwin.context.any")
  public mutating func save(thread: UInt64) { machine.save(thread: thread) }

  @_semantics("tarwin.context.any")
  public mutating func restore(thread: UInt64) { machine.restore(thread: thread) }

  /// Forward entry to the CPU lane at exactly the scheduler-selected
  /// nesting depth. The scheduler claims the depth before this call; the
  /// lane owns the interrupt-excluded register copy.
  @_semantics("tarwin.context.any")
  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    if !bracket.enterKernelBracket(depth: depth) { bracketRefused = true }
  }

  /// Forward exit to the matching CPU-lane frame. The scheduler releases
  /// the depth only after this call returns, preserving strict LIFO frame
  /// ownership across interrupting brackets.
  @_semantics("tarwin.context.any")
  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    if !bracket.leaveKernelBracket(depth: depth) { bracketRefused = true }
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle() { machine.enterIdle() }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle(state: Int?) { machine.enterIdle(state: state) }

  @_semantics("tarwin.context.any")
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.endCPUAccounting(executing: executing, charging: charging)
  }

  @_semantics("tarwin.context.any")
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginCPUAccounting(executing: executing, charging: charging)
  }

  @_semantics("tarwin.context.any")
  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.saveExtendedVectors(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {
    machine.restoreExtendedVectors(thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool {
    machine.enableExtendedVector(unit, thread: thread, mask: mask)
  }

  @_semantics("tarwin.context.any")
  public mutating func releaseExtendedVectors(thread: UInt64) {
    machine.releaseExtendedVectors(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public mutating func schedulerEvent(_ event: SchedulerEvent) {
    machine.schedulerEvent(event)
  }

  @_semantics("tarwin.context.any")
  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {
    machine.schedulerMeasure(measure)
  }

  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() { machine.settleEnergy() }

  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() { machine.frequencyChanged() }

  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    machine.frequencyWriteAccepted(cpu: cpu, hz: hz)
  }
}
