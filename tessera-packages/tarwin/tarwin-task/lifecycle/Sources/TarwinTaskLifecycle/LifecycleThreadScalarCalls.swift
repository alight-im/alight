import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

/// `Thread.current` at the lifecycle boundary. Canonical zero-width scalar
/// validation runs before the scheduler's current-process/current-thread
/// owner is consulted; handle installation remains that owner's behavior.
public struct LifecycleThreadCurrentCalls<C: CurrentThreadContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadCurrent
      ? UInt32(ThreadLifecycleScalarContract.zeroArgumentCount) : nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment is total before the current-thread owner is
  // entered; no user address is formed here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadCurrent else { return Self.error(10) }
    guard case .valid(.current) = unsafe ThreadLifecycleScalarContract.assessCurrent(words: words)
    else { return Self.error(1) }
    guard let result = context.withCaller({ $0.currentThreadHandle($2, tree: $1) }) else {
      return Self.error(23)
    }
    switch result {
    case .installed(let name): return CallResult(first: name)
    case .accessDenied: return Self.error(4)
    case .invalidHandle: return Self.error(23)
    case .limit: return Self.error(33)
    }
  }
}

/// `Thread.exit` at the lifecycle boundary. The exact signed scalar code is
/// interpreted once by the canonical contract and then forwarded as terminal
/// generation evidence; the thread owner remains responsible for safe-point
/// completion and the nonreturning execution edge.
public struct LifecycleThreadExitCalls<C: ThreadExitContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadExit
      ? UInt32(ThreadLifecycleScalarContract.oneArgumentCount) : nil
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment is total before execution ownership is
  // entered. The code's bit pattern is preserved exactly.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadExit else { return Self.error(10) }
    guard case .valid(.exit(let code)) = unsafe ThreadLifecycleScalarContract.assessExit(words: words)
    else { return Self.error(1) }
    context.exitCurrentThread(code: code)
    // Production never returns from a successful terminal dispatch. A test
    // double that does return observes success, which the caller never sees.
    return CallResult()
  }
}

/// `Thread.id` at the lifecycle boundary. Canonical scalar validation runs
/// before the caller's handle table is consulted; object type, pinning and
/// koid disclosure remain object-owner behavior.
public struct LifecycleThreadObjectCalls<C: ThreadObjectContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.threadId
      ? UInt32(ThreadLifecycleScalarContract.oneArgumentCount) : nil
  }

  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: scalar assessment is total before object authority is
  // consulted. An object header returned by the context is pinned for the
  // whole closure by that context.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.threadId else { return Self.error(10) }
    guard case .valid(.id(let thread)) = unsafe ThreadLifecycleScalarContract.assessId(words: words)
    else { return Self.error(1) }
    switch unsafe context.withThread(named: thread, need: 0, { unsafe $0.pointee.koid }) {
    case .value(let id): return CallResult(first: id)
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    }
  }
}
