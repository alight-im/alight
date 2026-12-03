// Tarwin §13.5, §18.4: the architecture half of the page-fault entry. An
// instruction or data abort that the memory manager can answer is decoded
// from ESR_EL2, FAR_EL2 and the interrupted program counter into the three
// facts the fault path decides from: which address, which access, and who
// made it. The raw values of the three enumerations are those of TarwinMM's
// `PageFaultAccess`, `PageFaultOrigin` and `PageFaultCause`; this package is
// below TarwinMM and does not import it, so the composition converts by raw
// value.

public enum ArmMemoryFaultAccess: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case execute = 2
}

public enum ArmMemoryFaultOrigin: UInt8, Equatable, Sendable {
  /// Taken from EL0.
  case user = 0
  /// Taken from the kernel at one of the §10.3 user-copy access
  /// instructions (`ArmExpectedUserCopyFaults`).
  case kernelUserCopy = 1
  /// Any other kernel access.
  case kernel = 2
}

public enum ArmMemoryFaultCause: UInt8, Equatable, Sendable {
  /// No valid descriptor at some level, or the access flag is clear.
  case translation = 0
  /// A valid descriptor forbids the access (permission, overlay or
  /// guarded-control-stack rules).
  case permission = 1
  /// A synchronous tag-check fault.
  case tagCheck = 2
}

public struct ArmMemoryFault: Equatable, Sendable {
  /// The faulting address in the form translation used: where the top byte
  /// is ignored for this access it is replaced by the sign extension of bit
  /// 55, elsewhere the address is as the processor reported it, so an address
  /// that is not canonical stays unmapped instead of becoming its alias.
  public let address: UInt64
  public let access: ArmMemoryFaultAccess
  public let origin: ArmMemoryFaultOrigin
  public let cause: ArmMemoryFaultCause
  /// The access was one only a guarded control stack accepts, or a data
  /// access to one. When the fault is not resolved the thread's exception is
  /// a shadow-stack exception, not a memory one.
  public let guardedControlStack: Bool
  /// For `kernelUserCopy`, where the copy routine resumes when the fault is
  /// not resolved; otherwise zero. A fault the memory manager resolves
  /// (demand paging, copy on write) returns to the faulting instruction
  /// instead: the fixup is the failure path, not the first answer.
  public let copyFixup: UInt64

  @_semantics("tarwin.context.any")
  public init(
    address: UInt64, access: ArmMemoryFaultAccess, origin: ArmMemoryFaultOrigin,
    cause: ArmMemoryFaultCause, guardedControlStack: Bool = false, copyFixup: UInt64 = 0
  ) {
    self.address = address
    self.access = access
    self.origin = origin
    self.cause = cause
    self.guardedControlStack = guardedControlStack
    self.copyFixup = copyFixup
  }
}

/// Decodes a synchronous abort into a memory fault, or returns nil when the
/// exception is not one the memory manager answers:
///
/// - anything but an instruction or data abort on an AArch64 synchronous
///   vector;
/// - an external abort, on the access or on the table walk, a parity or ECC
///   error (those are §18.5 memory errors), or a syndrome whose FAR is not
///   valid;
/// - an address-size fault, an alignment fault, a TLB conflict, an
///   unsupported atomic update, or any status this decoder does not know: no
///   mapping change repairs them;
/// - a syndrome with bits set outside its architected fields.
///
/// `translationControl` is the TCR_EL2 value the faulting regime ran under;
/// it says whether the top byte of the address was ignored (TBI0/TBI1, and
/// TBID0/TBID1 for an instruction fetch).
///
/// A write is WnR without CM: a fault of a cache-maintenance or
/// address-translation instruction reports WnR set although it stores
/// nothing, and is a read here. `DC ZVA` and its tag-setting forms are not
/// cache maintenance in this encoding and report as the writes they are.
@_semantics("tarwin.context.any")
public func armMemoryFault(
  slot: ArmExceptionVectorSlot,
  syndrome: ArmExceptionSyndrome,
  faultAddress: UInt64,
  exceptionLink: UInt64,
  copyFaults: ArmExpectedUserCopyFaults,
  translationControl: UInt64
) -> ArmMemoryFault? {
  guard !syndrome.hasReservedBits else { return nil }
  let exceptionClass = syndrome.exceptionClass
  let fromUser: Bool
  switch slot {
  case .lowerA64Sync:
    guard exceptionClass == .instructionAbortLower || exceptionClass == .dataAbortLower else {
      return nil
    }
    fromUser = true
  case .currentSP0Sync, .currentSPxSync:
    guard exceptionClass == .instructionAbortCurrent || exceptionClass == .dataAbortCurrent else {
      return nil
    }
    fromUser = false
  default:
    return nil
  }

  let iss = syndrome.syndrome
  let iss2 = syndrome.syndrome2
  let fetch = syndrome.isInstructionAbort
  // An instruction abort defines IFSC, S1PTW, EA, FnV, SET and PFV in ISS
  // and nothing else.
  if fetch {
    guard iss & ~UInt32(0x5ebf) == 0 else { return nil }
  }
  // FnV: FAR does not hold the address. EA: the abort came from outside.
  guard iss & (1 << 10) == 0, iss & (1 << 9) == 0 else { return nil }

  let status = ArmFaultStatus(rawValue: UInt8(iss & 0x3f))
  let cause: ArmMemoryFaultCause
  if status.isTranslationFault || status.isAccessFlagFault || status.rawValue == 0x2b {
    // 0x2b is the level -1 translation fault of the 52-bit 4 KiB layout.
    cause = .translation
  } else if status.isPermissionFault {
    cause = .permission
  } else if status.isSynchronousTagCheckFault && !fetch {
    cause = .tagCheck
  } else {
    return nil
  }

  let access: ArmMemoryFaultAccess
  if fetch {
    access = .execute
  } else {
    access = iss & (1 << 6) != 0 && iss & (1 << 8) == 0 ? .write : .read
  }

  let upper = faultAddress & armMTECanonicalSignBit != 0
  let ignoreBit: UInt64 = upper ? 1 << 38 : 1 << 37
  let dataOnlyBit: UInt64 = upper ? 1 << 52 : 1 << 51
  var topByteIgnored = translationControl & ignoreBit != 0
  if fetch && translationControl & dataOnlyBit != 0 { topByteIgnored = false }
  // A tag-check fault leaves FAR[63:60] unknown and is only taken where the
  // top byte is ignored.
  let address =
    topByteIgnored || cause == .tagCheck ? armMTEUntaggedAddress(faultAddress) : faultAddress

  var origin: ArmMemoryFaultOrigin = fromUser ? .user : .kernel
  var fixup: UInt64 = 0
  if !fromUser, !fetch, let resume = copyFaults.fixup(for: exceptionLink) {
    origin = .kernelUserCopy
    fixup = resume
  }
  return ArmMemoryFault(
    address: address, access: access, origin: origin, cause: cause,
    guardedControlStack: !fetch && iss2 & (1 << 8) != 0, copyFixup: fixup)
}
