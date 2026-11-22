/// Architecture-neutral cause of a synchronous user fault. Trap-table lookup
/// and architecture fault decoding happen before this value is made; this
/// package never guesses a TIR code from a raw machine error register.
public enum ExceptionCause: Equatable, Sendable {
  case pageNotMapped
  case permission
  case alignment
  case undefinedInstruction
  case breakpoint
  case tirTrap(code: UInt16)
  case forwardEdgeIntegrity
  case returnAddressIntegrity
  case stackProtector
  case stackOverflowGuard
  case tagCheck
  case pointerAuthentication
  case controlFlow
  case shadowStack

  /// Numeric part of the TIR-RT diagnostic, when Tarwin §11.4 says the fault
  /// maps to one. Generic machine-control faults do not acquire a runtime code
  /// merely because the same hardware mechanism can also implement a listed
  /// TIR check.
  public var tirRuntimeCode: UInt16? {
    @_semantics("tarwin.context.any")
    get {
      switch self {
      case .tirTrap(let code): code
      case .forwardEdgeIntegrity: 12
      case .returnAddressIntegrity: 13
      case .stackProtector: 14
      case .stackOverflowGuard: 21
      case .tagCheck: 32
      // A shadow-stack violation is the architectural backward-edge
      // return-address integrity failure named by TVISA; pointer authentication
      // and generic control-flow faults remain untagged because they are not by
      // themselves proof of that TIR check.
      case .shadowStack: 13
      case .pageNotMapped, .permission, .alignment, .undefinedInstruction, .breakpoint,
        .pointerAuthentication, .controlFlow:
        nil
      }
    }
  }
}

/// One exception message while it is being delivered. The register words and
/// frame-pointer PCs are borrowed from the faulting thread's pinned exception
/// frame/backtrace storage; they are never copied or reallocated by the router,
/// and no user-provided integer may become these storage addresses.
@safe
public struct ExceptionMessage {
  public let cause: ExceptionCause
  public let threadKoid: UInt64
  public let processKoid: UInt64
  public let faultingAddress: UInt64
  public let registers: UnsafeBufferPointer<UInt64>
  public let backtrace: UnsafeBufferPointer<UInt64>

  // Invariant: The two buffers are stored, not read; the caller keeps them
  // alive for as long as the message exists.
  @_semantics("tarwin.context.any")
  public init?(
    cause: ExceptionCause, threadKoid: UInt64, processKoid: UInt64, faultingAddress: UInt64,
    registers: UnsafeBufferPointer<UInt64>, backtrace: UnsafeBufferPointer<UInt64>
  ) {
    // A message without the architectural integer/control register snapshot is
    // not an exception message under §11.4. An empty backtrace can be valid
    // only when the architecture proves there are no frames beyond the faulting frame, so
    // construction accepts it and leaves that evidence to the collector.
    guard threadKoid != 0, processKoid != 0, !registers.isEmpty else { return nil }
    self.cause = cause
    self.threadKoid = threadKoid
    self.processKoid = processKoid
    self.faultingAddress = faultingAddress
    unsafe self.registers = registers
    unsafe self.backtrace = backtrace
  }

  public var tirRuntimeCode: UInt16? {
    @_semantics("tarwin.context.any") get { cause.tirRuntimeCode }
  }
}

public enum ExceptionDestination: Equatable, Sendable {
  case thread(threadKoid: UInt64)
  case process(processKoid: UInt64)
  case job(jobKoid: UInt64)
  case systemCrashHandler
}

/// A handler either leaves the exception unmatched or makes the one decision
/// that stops escalation. Terminating the thread is not process termination:
/// §11.4 names both handler replies separately from the unhandled-result rule.
public enum ExceptionResponse: Equatable, Sendable {
  case unhandled
  case resumeThread
  case terminateThread
}

public enum ExceptionDeliveryOutcome: Equatable, Sendable {
  case resumed(ExceptionDestination)
  case threadTerminated(ExceptionDestination)
  case processTerminatedUnhandled
}

/// Lazy exception-route cursor. Each `next` call is a short job-tree locked
/// operation; the composition can then release that lock while it writes the
/// channel message and waits for the lane's reply. This separation is required
/// because exception delivery may block: the tree lock itself must never be
/// held across channel transmission or a handler wait. While the exception is
/// unresolved the faulting thread remains admitted to its process, so the
/// process key and its live ancestry remain the authoritative route.
public struct ExceptionRouteCursor {
  private let process: ProcessKey
  private let threadKoid: UInt64
  private let processKoid: UInt64
  private var job: JobKey?
  private var state: UInt8 = 0

  @_semantics("tarwin.context.any")
  public init(process: ProcessKey, threadKoid: UInt64, processKoid: UInt64) {
    self.process = process
    self.threadKoid = threadKoid
    self.processKoid = processKoid
  }

  /// Return the next lane in exact §11.4 order. Call under the job-tree lock,
  /// then leave that lock while offering to the returned lane. A nil result is
  /// the end of escalation; `systemCrashHandler` is always the last non-nil lane.
  @_semantics("tarwin.context.any")
  public mutating func next(tree: borrowing JobTree) -> ExceptionDestination? {
    while true {
      switch state {
      case 0:
        state = 1
        return .thread(threadKoid: threadKoid)
      case 1:
        state = 2
        return .process(processKoid: processKoid)
      case 2:
        guard let enclosing = tree.enclosingJob(of: process) else {
          state = 4
          continue
        }
        job = enclosing
        state = 3
        return .job(jobKoid: enclosing.id)
      case 3:
        guard let current = job, let parent = tree.parent(of: current) else {
          state = 4
          continue
        }
        job = parent
        return .job(jobKoid: parent.id)
      case 4:
        state = 5
        return .systemCrashHandler
      default:
        return nil
      }
    }
  }
}

/// Synchronous convenience for compositions whose `offer` implementation is
/// already safe to run under the caller's locking regime (and for host tests).
/// Real channel delivery should normally use `ExceptionRouteCursor` directly
/// so the job-tree lock is not held while waiting for a handler. The order and
/// outcome algebra are identical either way.
@_semantics("tarwin.context.any")
public func deliverException(
  _ message: borrowing ExceptionMessage,
  process: ProcessKey,
  tree: borrowing JobTree,
  offer: (ExceptionDestination, borrowing ExceptionMessage) -> ExceptionResponse,
  recordCrash: (borrowing ExceptionMessage) -> Void
) -> ExceptionDeliveryOutcome {
  var cursor = ExceptionRouteCursor(
    process: process, threadKoid: message.threadKoid, processKoid: message.processKoid)
  while let destination = cursor.next(tree: tree) {
    switch offer(destination, message) {
    case .unhandled: continue
    case .resumeThread: return .resumed(destination)
    case .terminateThread: return .threadTerminated(destination)
    }
  }
  recordCrash(message)
  return .processTerminatedUnhandled
}
