/// Width of a wait-on-address word. `Sync.requeue` itself carries no width:
/// the width belongs to each already armed waiter, and the target constraint
/// applies exactly to the waiters the FIFO selection would move.
public enum RequeueWaitWidth: UInt8, Equatable, Sendable {
  case bits32 = 4
  case bits64 = 8
}

public enum RequeueWaiterAction: Equatable, Sendable {
  /// This waiter is inside the leading wake selection.
  case wake
  /// This waiter is inside the following move selection and may move to the
  /// target.
  case move
  /// The waiter is an object wait, outside the physical Sync key space, or is
  /// beyond both counts.
  case skip
  /// A 64-bit waiter inside the exact move selection names a target that is
  /// not valid for a 64-bit wait. Validation must fail the whole requeue
  /// before anyone is woken or moved.
  case invalidMove
}

/// Streaming classifier for the exact FIFO edge semantics of `Sync.requeue`.
///
/// Feed matching source waiters to `include` in queue order. The first
/// `wakeLimit` matching physical waiters are `.wake` regardless of width. The
/// next `moveLimit` are `.move` when compatible with the target. Everything
/// else is `.skip`. Object waiters are always `.skip` even when their numeric
/// key collides with a physical frame/offset pair: object waiting is a separate
/// key space and is level-triggered.
///
/// The classifier is deliberately two-pass in use:
///
/// 1. validation pass — if any `.invalidMove` appears, the syscall fails and
///    neither wakes nor moves anyone;
/// 2. execution pass — a fresh cursor classifies the same FIFO sequence again
///    while both bucket locks are held.
///
/// This is the shared semantic core used by tests of the queue implementation.
/// It carries no allocation and scans no storage itself, so its cost is the
/// caller's single pass over waiters it already had to visit.
public struct RequeuePlanCursor: Equatable, Sendable {
  public let wakeLimit: UInt32
  public let moveLimit: UInt32
  public let targetAccepts64: Bool
  public private(set) var wakeCount: UInt32
  public private(set) var moveCount: UInt32
  public private(set) var sawInvalidMove: Bool

  @_semantics("tarwin.context.any")
  public init(wakeLimit: UInt32, moveLimit: UInt32, targetAccepts64: Bool) {
    self.wakeLimit = wakeLimit
    self.moveLimit = moveLimit
    self.targetAccepts64 = targetAccepts64
    wakeCount = 0
    moveCount = 0
    sawInvalidMove = false
  }

  /// Classify one matching source waiter in FIFO order. `object` must be true
  /// for synchronous object waits sharing scheduler storage; they are not part
  /// of Sync.wait's physical-address key space.
  @_semantics("tarwin.context.any")
  public mutating func include(width: RequeueWaitWidth, object: Bool = false) -> RequeueWaiterAction {
    guard !object else { return .skip }
    if wakeCount < wakeLimit {
      wakeCount &+= 1
      return .wake
    }
    guard moveCount < moveLimit else { return .skip }
    if width == .bits64, !targetAccepts64 {
      sawInvalidMove = true
      return .invalidMove
    }
    moveCount &+= 1
    return .move
  }

  /// Whether the validation pass permits execution. Execution then performs
  /// all selected wakes before moving anyone, preserving FIFO arrival order at
  /// the target.
  @_semantics("tarwin.context.any")
  public borrowing func valid() -> Bool {
    !sawInvalidMove
  }

  /// The only target-width constraint requeue has: a moved 32-bit waiter can
  /// wait on any naturally aligned 32-bit word, while a moved 64-bit waiter
  /// requires a naturally aligned 64-bit target. Width does not constrain
  /// waiters consumed by `wakeCount` or waiters beyond `requeueCount`.
  @_semantics("tarwin.context.any")
  public static func targetAccepts(width: RequeueWaitWidth, targetNaturallyAligned64: Bool) -> Bool {
    width == .bits32 || targetNaturallyAligned64
  }
}

/// Exactly-once priority-inheritance owner resolution for a requeue execution.
///
/// Section 15.2 requires a moved 32-bit waiter to stop donating through the
/// source owner and donate to the owner named by the target word, with the
/// target word read once when the waiters are moved. A 64-bit wait has no PI
/// owner encoding and therefore never manufactures a donation. This cursor
/// implements the read-once/cache rule while leaving the architecture's user
/// load and its fault handling to the caller.
public struct RequeueDonationCursor: Equatable, Sendable {
  private var sampled = false
  private var owner: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  /// Owner for one waiter selected to move. `sample` is invoked at most once
  /// in the life of the cursor, on the first moved 32-bit waiter, and is not
  /// invoked at all when every moved waiter is 64-bit or no waiter moves.
  @_semantics("tarwin.context.any")
  public mutating func owner(for width: RequeueWaitWidth, sample: () -> UInt64) -> UInt64 {
    guard width == .bits32 else { return 0 }
    if !sampled {
      owner = sample()
      sampled = true
    }
    return owner
  }

  @_semantics("tarwin.context.any")
  public borrowing func wasSampled() -> Bool { sampled }
}
