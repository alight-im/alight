import KCore

/// Where the code that took an exception was running.
public enum HostedExceptionOrigin: UInt8, Equatable, Sendable {
  case user = 0
  case kernel = 1
}

/// The access a faulting instruction attempted.
public enum HostedFaultAccess: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case execute = 2
}

/// Why a synchronous exception was taken (section 18.4). The first use of
/// a lazy vector unit is not among them: `useExtendedUnit` takes that trap.
public enum HostedExceptionCause: Equatable, Sendable {
  /// The system-call instruction (section 10.2).
  case systemCall
  case pageFault(address: UInt64, access: HostedFaultAccess)
  case alignment(address: UInt64)
  case undefinedInstruction
  case breakpoint
  /// A failed branch-target or pointer-authentication check.
  case controlFlow
  case shadowStack
  case tagCheck(address: UInt64)
  case floatingPoint
  /// The instruction consumed memory holding an uncorrected error
  /// (section 18.5).
  case memoryError(address: UInt64)
}

/// The coarse cause of a user fault, as the process exception path of
/// section 11.4 receives it.
public enum HostedUserFaultKind: UInt8, Equatable, Sendable {
  case instructionFault = 0
  case dataFault = 1
  case alignment = 2
  case tagCheck = 3
  case controlFlow = 4
  case shadowStack = 5
  case debug = 6
  case floatingPoint = 7
  case undefinedInstruction = 8
}

/// Which kernel path an exception goes to.
public enum HostedExceptionDisposition: Equatable, Sendable {
  case systemCall
  /// A fault in user code, delivered per section 11.4.
  case userFault(HostedUserFaultKind)
  /// Consumed memory error; containment follows section 18.5.
  case machineCheck
  /// A fault in the kernel itself, or an exception nested too deeply to
  /// have a stack: section 30.
  case kernelPanic
}

/// Section 18.4's dispatch as a function of the evidence. A hosted kernel
/// has no expected kernel faults: its user copies go through
/// `HostedUserCopy`, which returns failure instead of faulting, so every
/// synchronous fault of kernel origin is a panic.
public func hostedExceptionDisposition(
  origin: HostedExceptionOrigin, cause: HostedExceptionCause
) -> HostedExceptionDisposition {
  if case .memoryError = cause { return .machineCheck }
  guard origin == .user else { return .kernelPanic }
  switch cause {
  case .systemCall: return .systemCall
  case .pageFault(_, let access):
    return .userFault(access == .execute ? .instructionFault : .dataFault)
  case .alignment: return .userFault(.alignment)
  case .undefinedInstruction: return .userFault(.undefinedInstruction)
  case .breakpoint: return .userFault(.debug)
  case .controlFlow: return .userFault(.controlFlow)
  case .shadowStack: return .userFault(.shadowStack)
  case .tagCheck: return .userFault(.tagCheck)
  case .floatingPoint: return .userFault(.floatingPoint)
  case .memoryError: return .machineCheck
  }
}

/// The interrupted context an exception entry saves, and the context the
/// return resumes: the handler may edit any of it. Thirty-one general
/// registers, the program counter, the stack pointer and the flags, held
/// inline so taking an exception allocates nothing.
public struct HostedTrapFrame: Sendable {
  public static var registerCount: Int { 31 }

  private typealias Eight = (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
  private var registers: (Eight, Eight, Eight, Eight) = (
    (0, 0, 0, 0, 0, 0, 0, 0), (0, 0, 0, 0, 0, 0, 0, 0),
    (0, 0, 0, 0, 0, 0, 0, 0), (0, 0, 0, 0, 0, 0, 0, 0)
  )
  public var programCounter: UInt64 = 0
  public var stackPointer: UInt64 = 0
  public var flags: UInt64 = 0
  /// The thread pointer register of the interrupted thread (section 11.3
  /// rule 4). Exception entry fills it in; a value the handler stores
  /// here is the thread's register when it resumes.
  public var threadPointer: UInt64 = 0
  public var origin: HostedExceptionOrigin
  /// Whether ordinary interrupts were masked in the interrupted context.
  /// Exception entry fills it in; the return restores the mask from it.
  public var interruptsMasked = false

  public init(origin: HostedExceptionOrigin) { self.origin = origin }

  /// General register `index`; reads of an invalid index give zero and
  /// writes to one are ignored.
  public subscript(index: Int) -> UInt64 {
    get {
      guard index >= 0, index < Self.registerCount else { return 0 }
      // The tuple is 32 contiguous UInt64 and `index` is below 31.
      return withUnsafeBytes(of: registers) { $0.load(fromByteOffset: index * 8, as: UInt64.self) }
    }
    set {
      guard index >= 0, index < Self.registerCount else { return }
      // The tuple is 32 contiguous UInt64 and `index` is below 31.
      withUnsafeMutableBytes(of: &registers) {
        $0.storeBytes(of: newValue, toByteOffset: index * 8, as: UInt64.self)
      }
    }
  }
}

/// The kernel's exception dispatch: it runs on the CPU that took the
/// exception, with ordinary interrupts masked, and may edit the frame.
public typealias HostedExceptionHandler =
  @Sendable (inout HostedTrapFrame, HostedExceptionCause, HostedExceptionDisposition) -> Void

/// The installed handler. CPUs keep their own copy and reread this only
/// when `generation` moved, so taking an exception shares no lock.
final class HostedExceptionTable: @unchecked Sendable {
  let monitor = HostMonitor()
  let generation = KernelAtomicUInt64(0)
  var handler: HostedExceptionHandler?
  var threadWork: HostedThreadWorkHandler?
}

/// A CPU's exception state, touched only by the thread executing for it.
struct HostedCPUExceptionState {
  var generation = UInt64.max
  var handler: HostedExceptionHandler?
  var threadWork: HostedThreadWorkHandler?
  var taken: UInt64 = 0
  var overflows: UInt64 = 0
}

extension HostedMachine {
  /// How deeply exceptions may nest on one kernel stack. The stacks of
  /// section 8.3 are finite; an exception taken beyond this depth has no
  /// stack to run on.
  public static var maximumExceptionDepth: Int { 8 }

  /// Installs the kernel's exception dispatch for every CPU.
  public func setExceptionHandler(_ handler: HostedExceptionHandler?) {
    exceptionTable.monitor.lock()
    exceptionTable.handler = handler
    _ = exceptionTable.generation.wrappingAddRelease(1)
    exceptionTable.monitor.unlock()
  }

  /// Takes a synchronous exception on the calling CPU (section 18.4): the
  /// interrupted mask is saved in the frame, ordinary interrupts are
  /// masked, and the handler runs with the frame and the disposition, on
  /// the CPU's exception stack where the machine has them
  /// (`installExceptionStacks`), followed by any thread work it asked for. On
  /// return the mask is restored from the frame, which is a delivery point
  /// when that unmasks. Returns the disposition, or nil when the caller
  /// executes for no CPU.
  ///
  /// An exception taken at `maximumExceptionDepth` is `kernelPanic` and
  /// is returned without running the handler, which could only nest again.
  @discardableResult
  public func takeException(
    _ frame: inout HostedTrapFrame, cause: HostedExceptionCause
  ) -> HostedExceptionDisposition? {
    let record = hostedThreadRecord()
    guard record.machine === self, let cpu = record.cpu else { return nil }
    guard record.exceptionDepth < Self.maximumExceptionDepth else {
      cpu.exceptions.overflows &+= 1
      return .kernelPanic
    }
    refreshExceptionHandlers(of: cpu)
    let disposition = hostedExceptionDisposition(origin: frame.origin, cause: cause)
    frame.interruptsMasked = cpu.mask != 0
    let interrupted = cpu.frames.loaded
    let threadPointer = cpu.frames.liveThreadPointer
    frame.threadPointer = threadPointer
    cpu.mask = 1
    record.exceptionDepth += 1
    cpu.exceptions.taken &+= 1
    // Section 25.8: before the kernel's first indirect branch.
    if frame.origin == .user { applyEntrySpeculationControl(cpu) }
    if let handler = cpu.exceptions.handler {
      // Section 8.3: on the CPU's exception stack, where the machine has them.
      let outermost = onExceptionStack(of: cpu) { handler(&frame, cause, disposition) }
      // Left for work that sleeps or switches threads, unless what was
      // interrupted is kernel code that had interrupts masked.
      if outermost, frame.origin == .user || !frame.interruptsMasked {
        runThreadWork(on: cpu, frame: &frame)
      }
    }
    record.exceptionDepth -= 1
    // The handler may have blocked and resumed on another CPU; the return
    // restores the mask of the CPU the thread runs on now.
    guard let resumed = record.cpu else { return disposition }
    if frame.threadPointer != threadPointer {
      // The frame is the interrupted thread's: the handler's value goes to
      // that thread, wherever it is by now.
      if resumed.frames.loaded === interrupted {
        resumed.frames.liveThreadPointer = frame.threadPointer
      } else if let interrupted {
        frameTable.monitor.withLock {
          if interrupted.loadedOn < 0 { interrupted.threadPointer = frame.threadPointer }
        }
      }
    }
    resumed.mask = frame.interruptsMasked ? 1 : 0
    if resumed.mask == 0 { pollInterrupts() }
    return disposition
  }

  /// Exceptions being handled on the calling thread's stack, nested ones
  /// included. The depth belongs to the stack: it follows a thread that
  /// blocks inside a handler and resumes on another CPU.
  public var exceptionDepth: Int {
    let record = hostedThreadRecord()
    return record.machine === self ? record.exceptionDepth : 0
  }

  /// Exceptions the calling CPU has taken.
  public var exceptionCount: UInt64 { current()?.exceptions.taken ?? 0 }

  /// Exceptions the calling CPU refused for want of exception stack.
  public var exceptionOverflowCount: UInt64 { current()?.exceptions.overflows ?? 0 }
}
