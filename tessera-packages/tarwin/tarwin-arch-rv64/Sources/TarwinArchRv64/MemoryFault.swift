// Tarwin §13.5, §18.4: the architecture half of the page-fault entry. A
// trap that the memory manager can answer is decoded from scause, stval, the
// interrupted program counter and the leaf the faulting address translates
// through into the three facts the fault path decides from: which address,
// which access, and who made it. The raw values of the three enumerations
// are those of TarwinMM's `PageFaultAccess`, `PageFaultOrigin` and
// `PageFaultCause`; this package is below TarwinMM and does not import it,
// so the composition converts by raw value (decision AR-063).

public enum RvMemoryFaultAccess: UInt8, Equatable, Sendable {
  case read = 0
  case write = 1
  case execute = 2
}

public enum RvMemoryFaultOrigin: UInt8, Equatable, Sendable {
  /// Taken from U-mode.
  case user = 0
  /// Taken from the kernel at one of the §10.3 user-copy access
  /// instructions (`RvExpectedUserCopyFaults`).
  case kernelUserCopy = 1
  /// Any other kernel access.
  case kernel = 2
}

public enum RvMemoryFaultCause: UInt8, Equatable, Sendable {
  /// No valid leaf, or a leaf whose accessed bit (or, for a store, dirty
  /// bit) is clear.
  case translation = 0
  /// A valid leaf forbids the access (permission or shadow-stack rules).
  case permission = 1
}

public struct RvMemoryFault: Equatable, Sendable {
  /// The faulting virtual address, stval as the hart wrote it. When user
  /// pointer masking applies, the privileged architecture applies the ignore
  /// transformation before writing this CSR; no software unmasking is needed
  /// or possible because the discarded tag bits were never architectural
  /// object identity.
  public let address: UInt64
  public let access: RvMemoryFaultAccess
  public let origin: RvMemoryFaultOrigin
  public let cause: RvMemoryFaultCause
  /// The access was one only a shadow stack accepts, or a store a
  /// shadow-stack page refuses. When the fault is not resolved the thread's
  /// exception is a shadow-stack exception, not a memory one.
  public let shadowStack: Bool
  /// For `kernelUserCopy`, where the copy routine resumes when the fault is
  /// not resolved; otherwise zero. A fault the memory manager resolves
  /// (demand paging, copy on write) returns to the faulting instruction
  /// instead: the fixup is the failure path, not the first answer.
  public let copyFixup: UInt64

  @_semantics("tarwin.context.any")
  public init(
    address: UInt64, access: RvMemoryFaultAccess, origin: RvMemoryFaultOrigin,
    cause: RvMemoryFaultCause, shadowStack: Bool = false, copyFixup: UInt64 = 0
  ) {
    self.address = address
    self.access = access
    self.origin = origin
    self.cause = cause
    self.shadowStack = shadowStack
    self.copyFixup = copyFixup
  }
}

/// Whether `instruction` (the 32 bits at the faulting program counter; only
/// the low 16 matter for a compressed instruction) reads or writes memory as
/// a Zicfiss shadow-stack access: `sspush` and `sspopchk` of ra or t0 in
/// both lengths, and `ssamoswap.w` and `ssamoswap.d`. The first four are
/// may-be-operations that touch no memory where shadow stacks are off, so
/// one of them at the program counter of a store fault is a shadow-stack
/// access.
@_semantics("tarwin.context.any")
public func rvIsShadowStackAccess(instruction: UInt32) -> Bool {
  if instruction & 3 != 3 {
    let half = instruction & 0xffff
    // c.sspush ra (c.mop.1) and c.sspopchk t0 (c.mop.5).
    return half == 0x6081 || half == 0x6281
  }
  // sspush: mop.rr.7 with rd = x0, rs1 = x0 and rs2 = ra or t0.
  if instruction == 0xce10_4073 || instruction == 0xce50_4073 { return true }
  // sspopchk: mop.r.28 with rd = x0 and rs1 = ra or t0.
  if instruction == 0xcdc0_c073 || instruction == 0xcdc2_c073 { return true }
  // ssamoswap.w, ssamoswap.d: AMO opcode, funct5 01001, width 2 or 3.
  let amo = instruction & 0xf800_707f
  return amo == 0x4800_202f || amo == 0x4800_302f
}

/// Decodes a trap into a memory fault, or returns nil when the trap is not
/// one the memory manager answers:
///
/// - an interrupt, or any exception but an instruction, load or store page
///   fault and the one store access fault below;
/// - a load or instruction access fault, and a store access fault that
///   shadow-stack rules do not explain: those are physical memory
///   protection or bus failures (§18.5), which no mapping change repairs.
///
/// scause says which access faulted and not why, so the reason is read
/// from `leaf`: the page-table entry the faulting address space's walk ends
/// at for the address, or nil where the walk ends at an entry that is not
/// valid. The walk is made after the trap, so on a machine where another
/// hart may have repaired the entry since, `permission` can name a fault
/// that no longer exists; the memory manager's own lookup is what decides.
///
/// Zicfiss reports its two rule violations as store access faults: a store
/// by an ordinary instruction to a shadow-stack page, and a shadow-stack
/// instruction on a page that is not one. Both are `permission` faults with
/// `shadowStack` set; `shadowStackInstruction` is
/// `rvIsShadowStackAccess(instruction:)` of the instruction at
/// `exceptionPC`, which the caller reads (through the user-copy routines
/// for a user program counter). Every shadow-stack access, `sspopchk`
/// included, is reported as a store and is a write here.
///
/// The composition asks this before `rvExceptionDisposition`, which without
/// the leaf has to treat a kernel store access fault as fatal: a copy to a
/// user address that names shadow-stack memory is a failed copy.
@_semantics("tarwin.context.any")
public func rvMemoryFault(
  cause: RvTrapCause,
  trapValue: UInt64,
  exceptionPC: UInt64,
  fromUser: Bool,
  copyFaults: RvExpectedUserCopyFaults,
  leaf: UInt64?,
  shadowStackInstruction: Bool = false
) -> RvMemoryFault? {
  guard !cause.isInterrupt else { return nil }
  let valid = leaf.map { $0 & 1 != 0 && $0 & 0xe != 0 } ?? false
  let entry = valid ? leaf ?? 0 : 0
  // R = 0, W = 1, X = 0: the encoding Zicfiss gives shadow-stack memory.
  let shadowLeaf = valid && entry & 0xe == 0x4

  let access: RvMemoryFaultAccess
  let faultCause: RvMemoryFaultCause
  // The walker checks permission before it considers an A/D update. A leaf
  // with A or D clear therefore does not turn an independently forbidden
  // access into demand accounting: that would let the memory manager publish
  // write or execute authority the entry never had. When permission does
  // pass, missing A (or missing D for a store) is the software-update fault
  // Svade defines; otherwise the cause is permission evidence outside the
  // R/W/X bits, such as user/supervisor or shadow-stack rules.
  func accountingOrPermission(
    _ permitted: Bool, accessNeededDirty: Bool = false
  ) -> RvMemoryFaultCause {
    guard valid else { return .translation }
    guard permitted else { return .permission }
    if entry & 0x40 == 0 || (accessNeededDirty && entry & 0x80 == 0) {
      return .translation
    }
    return .permission
  }
  switch cause.code {
  case RvTrapCause.instructionPageFault.code:
    guard !shadowStackInstruction else { return nil }
    access = .execute
    faultCause = accountingOrPermission(valid && entry & 8 != 0)
  case RvTrapCause.loadPageFault.code:
    guard !shadowStackInstruction else { return nil }
    access = .read
    // Zicfiss shadow-stack memory is readable even though its architectural
    // permission encoding is write-without-read.
    faultCause = accountingOrPermission(valid && (entry & 2 != 0 || shadowLeaf))
  case RvTrapCause.storePageFault.code:
    access = .write
    // Ordinary writable memory is R=1/W=1. A shadow-stack instruction is
    // the one store form permitted by the write-without-read shadow page.
    let writable = valid && (entry & 6 == 6 || (shadowLeaf && shadowStackInstruction))
    faultCause = accountingOrPermission(writable, accessNeededDirty: true)
  case RvTrapCause.storeAccessFault.code:
    guard valid, shadowLeaf != shadowStackInstruction else { return nil }
    access = .write
    faultCause = .permission
  default:
    return nil
  }

  var origin: RvMemoryFaultOrigin = fromUser ? .user : .kernel
  var fixup: UInt64 = 0
  if !fromUser, access != .execute, !shadowStackInstruction,
    let resume = copyFaults.fixup(for: exceptionPC)
  {
    origin = .kernelUserCopy
    fixup = resume
  }
  return RvMemoryFault(
    address: trapValue, access: access, origin: origin, cause: faultCause,
    shadowStack: shadowStackInstruction || (shadowLeaf && access == .write),
    copyFixup: fixup)
}
