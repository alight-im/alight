import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

/// The kernel's context for the work-interval calls of one thread (Tarwin
/// §12.4): the native call context and the work-interval space.
@safe
public struct KernelWorkIntervalContext<M: WorkIntervalMachine> {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelWorkIntervalSpace>

  /// `space` is the pinned work-interval space of the kernel `calls`
  /// belongs to.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelWorkIntervalSpace>) {
    self.calls = calls
    unsafe self.space = space
  }

  /// Resolve one publication of the caller's handle to an object of `kind`
  /// carrying `need` and run `body` on its pinned header. The type is checked
  /// before the rights (Tarwin §9.3.2) in the same lookup, so a close and
  /// reuse of the table slot can never splice the type check of one object
  /// onto the operation of its successor.
  // Invariant: The header handed to `body` is the pinned one.
  private mutating func resolve<R>(
    _ name: UInt64, kind: UInt32, need: UInt64,
    _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> Resolved<R> {
    switch unsafe calls.withTypedObject(named: name, kind: kind, need: need, body) {
    case .invalidHandle: return .refused(.invalidHandle)
    case .wrongType: return .refused(.wrongType)
    case .accessDenied: return .refused(.accessDenied)
    case .value(let value): return .value(value)
    }
  }

  /// One operation on the interval `name`, with the space settled first so
  /// a destroyed interval's members are free to join another.
  // Invariant: `space` is the pinned space the initializer was promised;
  // the header is the pinned one.
  private mutating func use(
    _ name: UInt64, need: UInt64,
    _ body: (borrowing KernelWorkIntervalSpace, UnsafePointer<ObjectHeader>, M)
      -> WorkIntervalOutcome
  ) -> WorkIntervalOutcome {
    let machine = calls.machine
    let space = unsafe self.space
    unsafe space.pointee.settle(machine: machine)
    let done = unsafe resolve(name, kind: TarwinKind.workInterval, need: need) {
      unsafe body(space.pointee, $0, machine)
    }
    switch done {
    case .refused(let outcome): return outcome
    case .value(let outcome): return outcome
    }
  }

  /// The koid of the thread `name` names. A thread handle never leaves its
  /// process, so the thread is the caller's own; changing which deadline
  /// it works to takes `manage`.
  // Invariant: The header is read while pinned.
  private mutating func thread(_ name: UInt64) -> Resolved<UInt64> {
    unsafe resolve(name, kind: TarwinKind.thread, need: TarwinRights.manage) {
      unsafe $0.pointee.koid
    }
  }

  /// `WorkInterval.create`: a new, empty interval and its handle.
  // Invariant: `space` and `calls.process` are pinned storage the
  // initializers were promised; the new header is this call's alone until
  // the handle is installed, and its reference is dropped exactly once.
  public mutating func create() -> WorkIntervalOutcome {
    let machine = calls.machine
    let space = unsafe self.space
    unsafe space.pointee.settle(machine: machine)
    unsafe space.pointee.reclaim()
    let job = unsafe calls.process.pointee.job
    var memoryRefused = false
    guard let header = unsafe space.pointee.create(ownerJob: job, memoryRefused: &memoryRefused)
    else { return memoryRefused ? .outOfMemory : .limit }
    let name: UInt64? = calls.withWriter { table, lifecycle in
      var installed: UInt64? = nil
      if case .installed(let name) = unsafe table.install(
        header, rights: KernelWorkIntervalSpace.intervalRights)
      {
        installed = name
      }
      if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
      return installed
    }
    guard let name else {
      unsafe space.pointee.settle(machine: machine)
      return .limit
    }
    return .ok(name)
  }

  /// `WorkInterval.join`: the thread works to the interval's deadlines.
  public mutating func join(_ interval: UInt64, thread: UInt64) -> WorkIntervalOutcome {
    // The interval is looked at first so its refusals come before the
    // thread's, in argument order.
    // Invariant: The body reads nothing of the pinned header it is given,
    // so resolution's own type-and-rights lookup is the whole contract here.
    if case .refused(let outcome) = unsafe resolve(
      interval, kind: TarwinKind.workInterval, need: TarwinRights.manage, { _ in () })
    {
      return outcome
    }
    let koid: UInt64
    switch self.thread(thread) {
    case .refused(let outcome): return outcome
    case .value(let value): koid = value
    }
    // Invariant: `use` settles and resolves under the table's own rules;
    // the header the closure receives is the pinned one its contract
    // states, which is what the space's `join` requires.
    return unsafe use(interval, need: TarwinRights.manage) { space, header, machine in
      unsafe space.join(header, thread: koid, machine: machine)
    }
  }

  /// `WorkInterval.leave`: the thread no longer works to them.
  public mutating func leave(_ interval: UInt64, thread: UInt64) -> WorkIntervalOutcome {
    // Invariant: As `join`'s first lookup: the body reads nothing of the
    // pinned header.
    if case .refused(let outcome) = unsafe resolve(
      interval, kind: TarwinKind.workInterval, need: TarwinRights.manage, { _ in () })
    {
      return outcome
    }
    let koid: UInt64
    switch self.thread(thread) {
    case .refused(let outcome): return outcome
    case .value(let value): koid = value
    }
    // Invariant: As `join`: the closure's header is the pinned one.
    return unsafe use(interval, need: TarwinRights.manage) { space, header, machine in
      unsafe space.leave(header, thread: koid, machine: machine)
    }
  }

  /// `WorkInterval.begin`: declare an interval's start and deadline.
  public mutating func begin(_ interval: UInt64, start: UInt64, deadline: UInt64)
    -> WorkIntervalOutcome
  {
    // Invariant: As `join`: the closure's header is the pinned one.
    unsafe use(interval, need: TarwinRights.write) { space, header, machine in
      unsafe space.begin(header, start: start, deadline: deadline, machine: machine)
    }
  }

  /// `WorkInterval.complete`: mark the interval `epoch` complete.
  public mutating func complete(_ interval: UInt64, epoch: UInt64) -> WorkIntervalOutcome {
    // Invariant: As `join`: the closure's header is the pinned one.
    unsafe use(interval, need: TarwinRights.write) { space, header, machine in
      unsafe space.complete(header, epoch: epoch, machine: machine)
    }
  }
}

/// A handle resolved, or why the call is refused.
private enum Resolved<R> {
  case value(R)
  case refused(WorkIntervalOutcome)
}

/// The work-interval system calls (Tarwin §12.4; decision EX-188).
///
/// | Call | Words | Answer |
/// | --- | --- | --- |
/// | `WorkInterval.create` | none | the handle |
/// | `WorkInterval.join` | interval, thread | |
/// | `WorkInterval.leave` | interval, thread | |
/// | `WorkInterval.begin` | interval, start, deadline | the epoch |
/// | `WorkInterval.complete` | interval, epoch | |
@safe
public struct WorkIntervalCalls<M: WorkIntervalMachine>: CallProvider {
  public var context: KernelWorkIntervalContext<M>
  @_semantics("tarwin.context.any")
  public init(context: KernelWorkIntervalContext<M>) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.workIntervalCreate: return 0
    case TarwinCall.workIntervalJoin, TarwinCall.workIntervalLeave,
      TarwinCall.workIntervalComplete:
      return 2
    case TarwinCall.workIntervalBegin: return 3
    default: return nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func map(_ outcome: WorkIntervalOutcome) -> CallResult {
    switch outcome {
    case .ok(let first): return CallResult(first: first)
    case .invalidArgument: return error(1)
    case .invalidHandle: return error(2)
    case .wrongType: return error(3)
    case .accessDenied: return error(4)
    case .notFound: return error(20)
    case .badState: return error(23)
    case .limit: return error(33)
    case .outOfMemory: return error(30)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    switch number {
    case TarwinCall.workIntervalCreate: return Self.map(context.create())
    case TarwinCall.workIntervalJoin:
      return unsafe Self.map(context.join(words[0], thread: words[1]))
    case TarwinCall.workIntervalLeave:
      return unsafe Self.map(context.leave(words[0], thread: words[1]))
    case TarwinCall.workIntervalBegin:
      return unsafe Self.map(context.begin(words[0], start: words[1], deadline: words[2]))
    default:
      return unsafe Self.map(context.complete(words[0], epoch: words[1]))
    }
  }
}
