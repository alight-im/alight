import TarwinABI
import TarwinObject
import TarwinSyscall

/// Result of the composition's atomic create operation. On `.created` the
/// thread object is admitted to the caller's process, still suspended, and
/// the returned handle is already installed with Thread.spawn's rights:
/// Wait | Inspect | Manage | SetProperty | Duplicate, never Transfer.
public enum ThreadCreateOutcome {
  case created(UInt64)
  case invalidArgument
  case outOfMemory
  case quotaExceeded
  case badState
}

public enum ThreadStartOutcome {
  case started
  case invalidHandle
  case wrongType
  case accessDenied
  case badState
}

/// Kernel composition boundary for the private suspended-thread primitives.
/// The implementation proves that the stack range is a writable Memory
/// mapping with at least ThreadLaunch.minimumGuardBytes of inaccessible guard
/// below it, proves the TCB range for the architecture, allocates the user
/// shadow stack and kernel stack, installs the machine context, admits the
/// thread to the current process and publishes its handle as one atomic
/// operation. It owns rollback of every allocation when any step fails.
public protocol ThreadCreationContext {
  mutating func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome
  /// Resolve in the caller's table with exact Thread type and Manage, prove
  /// that the object belongs to the caller's process, then make a created
  /// thread runnable. A thread that already started or terminated is badState.
  mutating func startThread(named: UInt64) -> ThreadStartOutcome
}

/// Tarwin §11.3 private wire:
/// Thread.create(entry, argument, stackBase, stackSize, threadControlBlock),
/// Thread.start(thread). These calls are train-private because LibTessera's
/// public Thread.spawn composes them with its own Memory/TLS setup.
public struct ThreadCreationCalls<C: ThreadCreationContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.threadCreate: 5
    case TarwinCall.threadStart: 1
    default: nil
    }
  }

  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    false
  }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  // Invariant: `words` holds exactly this call's argument count, checked before
  // any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number), words.count == Int(count) else {
      return Self.error(argumentCount(for: number) == nil ? 10 : 1)
    }
    if number == TarwinCall.threadStart {
      switch unsafe context.startThread(named: words[0]) {
      case .started: return CallResult()
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      case .badState: return Self.error(23)
      }
    }
    guard let launch = unsafe ThreadLaunch(
      entry: words[0], argument: words[1], stackBase: words[2], stackSize: words[3],
      threadControlBlock: words[4])
    else { return Self.error(1) }
    switch context.createThread(launch) {
    case .created(let handle): return CallResult(first: handle)
    case .invalidArgument: return Self.error(1)
    case .outOfMemory: return Self.error(30)
    case .quotaExceeded: return Self.error(32)
    case .badState: return Self.error(23)
    }
  }
}
