// Tarwin §13.5, §18.4: the architecture half of the page-fault entry. A #PF
// that the memory manager can answer is decoded from its error code, CR2 and
// the interrupted frame into the three facts the fault path decides from:
// which address, which access, and who made it. The raw values of the three
// enumerations are those of TarwinMM's `PageFaultAccess`, `PageFaultOrigin`
// and `PageFaultCause`; this package is below TarwinMM and does not import
// it, so the composition converts by raw value (decision AX-054).

public enum X64MemoryFaultAccess: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case execute = 2
}

public enum X64MemoryFaultOrigin: UInt8, Equatable, Sendable {
  /// A user-mode access made from user mode.
  case user = 0
  /// Taken from the kernel at one of the §10.3 user-copy access
  /// instructions (`X64ExpectedUserCopyFaults`).
  case kernelUserCopy = 1
  /// Any other supervisor access, including one the processor made on its
  /// own while user code ran (a descriptor table, the task state segment or
  /// a supervisor shadow stack read while delivering an event).
  case kernel = 2
}

public enum X64MemoryFaultCause: UInt8, Equatable, Sendable {
  /// No present entry at some level.
  case translation = 0
  /// A present translation forbids the access (write, execute, user or
  /// supervisor, protection key or shadow-stack rules).
  case permission = 1
}

public struct X64MemoryFault: Equatable, Sendable {
  /// The faulting linear address, CR2 as the processor wrote it. It is
  /// always canonical: an access to a non-canonical address is a general
  /// protection or stack fault, never a page fault.
  public let address: UInt64
  public let access: X64MemoryFaultAccess
  public let origin: X64MemoryFaultOrigin
  public let cause: X64MemoryFaultCause
  /// The access was one only a shadow stack accepts, or a data access a
  /// shadow-stack page refuses. When the fault is not resolved the thread's
  /// exception is a shadow-stack exception, not a memory one.
  public let shadowStack: Bool
  /// The translation allowed the access and the protection key of the page
  /// forbade it.
  public let protectionKey: Bool
  /// For `kernelUserCopy`, where the copy routine resumes when the fault is
  /// not resolved; otherwise zero. A fault the memory manager resolves
  /// (demand paging, copy on write) returns to the faulting instruction
  /// instead: the fixup is the failure path, not the first answer.
  public let copyFixup: UInt64

  @_semantics("tarwin.context.any")
  public init(
    address: UInt64, access: X64MemoryFaultAccess, origin: X64MemoryFaultOrigin,
    cause: X64MemoryFaultCause, shadowStack: Bool = false, protectionKey: Bool = false,
    copyFixup: UInt64 = 0
  ) {
    self.address = address
    self.access = access
    self.origin = origin
    self.cause = cause
    self.shadowStack = shadowStack
    self.protectionKey = protectionKey
    self.copyFixup = copyFixup
  }
}

/// Decodes a page-fault exception into a memory fault, or returns nil when
/// the exception is not one the memory manager answers:
///
/// - any vector but #PF;
/// - an error code with the reserved-bit flag: a paging entry on the walk
///   has a reserved bit set, which is a corrupt table and not a missing or
///   forbidding mapping;
/// - an error code with the SGX flag, or with any bit this decoder does not
///   know (HLAT, the AMD reverse-map check, anything newer): no mapping
///   change the memory manager makes repairs them;
/// - a protection-key or instruction-fetch flag on a translation that is
///   not present, which the architecture never reports.
///
/// `fromUser` is whether the interrupted frame's code segment is the user
/// one. It and the error code's user flag differ in two cases, and the
/// origin follows the access, not the frame: an access the processor makes
/// on its own while user code runs is a supervisor access (`kernel`), and
/// the kernel's `WRUSS` is a user access made by the kernel (`kernel`
/// unless the instruction is a user-copy access).
///
/// An instruction fetch is reported as one because the kernel runs with
/// EFER.NXE and CR4.SMEP set (decision AX-042); without either the
/// processor would report it as a read.
@_semantics("tarwin.context.any")
public func x64MemoryFault(
  vector: UInt64,
  errorCode: UInt64,
  faultAddress: UInt64,
  instructionPointer: UInt64,
  fromUser: Bool,
  copyFaults: X64ExpectedUserCopyFaults
) -> X64MemoryFault? {
  guard vector == UInt64(X64ExceptionVector.pageFault.rawValue) else { return nil }
  let error = X64PageFaultError(rawValue: errorCode)
  guard !error.hasReservedOrNewBits, !error.reservedBitViolation, !error.softwareGuardExtension
  else { return nil }
  let present = error.protectionViolation
  if !present {
    guard !error.protectionKeyViolation else { return nil }
  }
  let fetch = error.instructionFetch
  // A fetch stores nothing and is never a shadow-stack access.
  if fetch {
    guard !error.write, !error.shadowStackAccess else { return nil }
  }

  let access: X64MemoryFaultAccess = fetch ? .execute : error.write ? .write : .read
  var origin: X64MemoryFaultOrigin = fromUser && error.userAccess ? .user : .kernel
  var fixup: UInt64 = 0
  if !fromUser, !fetch, !error.userAccess, let resume = copyFaults.fixup(for: instructionPointer) {
    origin = .kernelUserCopy
    fixup = resume
  }
  return X64MemoryFault(
    address: faultAddress, access: access, origin: origin,
    cause: present ? .permission : .translation,
    shadowStack: error.shadowStackAccess, protectionKey: error.protectionKeyViolation,
    copyFixup: fixup)
}
