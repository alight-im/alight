import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// `Thread.create` and `Thread.start` for lifecycle composition. The generic
/// context remains the memory, machine, object, scheduler and job owner; this
/// provider makes the scalar creation input canonical before that ownership
/// is consumed. In particular nonzero entry shape, byte-granular stack
/// extent arithmetic, the contiguous 64 KiB guard below it, user-range
/// containment of stack/guard/control block, and control-block disjointness
/// are proved once by
/// `ThreadCreateScalarContract` rather than privately restated here.
///
/// Validation is total before creation authority is invoked. The immutable
/// 64-byte initial control-block image is copied exactly once through the
/// context's fault-recoverable user-memory edge and validated by
/// `InitialThreadControlBlockWire`; malformed scalar geometry or a malformed
/// copied image cannot allocate a shadow stack, kernel stack, machine frame,
/// process membership or handle. The object owner's `ThreadLaunch` shadow
/// payload must equal the canonical contract bit-for-bit before creation;
/// divergence is validation drift and fails closed rather than publishing a
/// thread whose resource terms differ by owner. Mapping access, first-entry
/// machine encoding, resource ownership, atomic admission and rollback remain
/// the context's composition responsibilities.
public struct LifecycleThreadCreationCalls<C: ThreadCreationContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.threadCreate: UInt32(ThreadCreateScalarContract.argumentCount)
    case TarwinCall.threadStart: UInt32(ThreadLifecycleScalarContract.oneArgumentCount)
    default: nil
    }
  }

  /// These calls have fixed scalar register input only. The variable initial
  /// control block is copied inside `invoke` after the scalar geometry proves
  /// its exact address, so the legacy numberless tail-copy hook fails closed.
  // Invariant: The caller's buffer is never touched here.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func result(_ outcome: ThreadCreateOutcome) -> CallResult {
    switch outcome {
    case .created(let handle):
      return CallResult(first: handle)
    case .invalidArgument:
      return Self.error(1)
    case .outOfMemory:
      return Self.error(30)
    case .quotaExceeded:
      return Self.error(32)
    case .badState:
      return Self.error(23)
    }
  }

  // Invariant: `words` is the dispatcher's checked argument buffer and every
  // control-block byte passed onward is kernel scratch whose lifetime is this
  // invocation. User addresses remain integers and are copied only by the
  // context's fault-recoverable edge.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    if number == TarwinCall.threadStart {
      guard case .valid(.start(let thread)) = unsafe ThreadLifecycleScalarContract
        .assessStart(words: words)
      else { return Self.error(1) }
      switch context.startThread(named: thread) {
      case .started: return CallResult()
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      case .badState: return Self.error(23)
      }
    }
    guard number == TarwinCall.threadCreate else { return Self.error(10) }

    guard case .valid(let contract) = unsafe ThreadCreateScalarContract.assess(
      words: words, userRange: context.userRange)
    else { return Self.error(1) }

    var controlBlock = InlineArray<64, UInt8>(repeating: 0)
    let copied = withUnsafeMutableBytes(of: &controlBlock) { raw in
      unsafe context.readThreadControlBlock(
        at: contract.threadControlBlock, into: raw)
    }
    guard copied else { return Self.error(1) }
    let imageValid = withUnsafeBytes(of: &controlBlock) { raw in
      switch unsafe InitialThreadControlBlockWire.validate(
        raw, at: contract.threadControlBlock) {
      case .valid: true
      case .refused: false
      }
    }
    guard imageValid,
      let launch = ThreadLaunch(
        entry: contract.entry,
        argument: contract.argument,
        stackBase: contract.stackBase,
        stackSize: contract.stackSize,
        threadControlBlock: contract.threadControlBlock),
      launch.shadowBytes == contract.shadowBytes
    else { return Self.error(1) }

    return Self.result(context.createThread(launch))
  }
}
