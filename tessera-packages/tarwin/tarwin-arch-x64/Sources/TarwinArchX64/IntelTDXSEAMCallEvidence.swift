/// Intel TDX SEAMCALL selector and status evidence (Tarwin §5.1 and §23.6).
/// These types encode only the architectural instruction interface. A valid
/// selector or decoded status is not admission evidence for confidential
/// guests: Tarwin still requires initialized-module evidence produced through
/// the ordered TDX module lifecycle, exact TDMR/PAMT ownership and KeyID
/// lifetime evidence.

/// Host module leaf numbers used by the TDX lifecycle and physical-memory control. These
/// constants are architectural numbers, not a capability policy. The presence
/// of a number in this namespace never means the loaded module implements it;
/// only a successful SEAMCALL made at the correct point in the lifecycle can
/// provide that evidence.
public enum X64TDXSEAMCallLeaf {
  /// Read one TDX module global metadata field.
  public static let systemRead: UInt16 = 34
  /// Initialize module-global state once for the machine.
  public static let systemInitialize: UInt16 = 33
  /// Initialize the local logical processor for subsequent module calls.
  public static let logicalProcessorInitialize: UInt16 = 35
  /// Supply the machine's TDMR and PAMT layout to the module.
  public static let systemConfigure: UInt16 = 45
  /// Continue initialization of one TDX memory region. This leaf is resumable:
  /// an interrupted-resumable status is progress evidence, not failure.
  public static let memoryRegionInitialize: UInt16 = 36
  /// Configure the module-global KeyID after system configuration has bound
  /// that KeyID and before TDMR initialization consumes PAMT through it.
  public static let keyConfigure: UInt16 = 31
  /// Shut the module down through the architectural handoff token.
  public static let systemShutdown: UInt16 = 52
  /// Apply a TDX module runtime update.
  public static let systemUpdate: UInt16 = 53
  /// Write back cachelines of TDX-private memory before KeyID destruction.
  /// RCX selects the initial operation or its architectural resumption.
  public static let physicalMemoryCacheWriteback: UInt16 = 40
  /// Write back and invalidate one keyed TDX-private physical page.
  public static let physicalMemoryPageWriteback: UInt16 = 41
  /// Install dynamic-PAMT backing for one 2 MiB physical region.
  public static let physicalMemoryPAMTAdd: UInt16 = 58
  /// Remove dynamic-PAMT backing from one 2 MiB physical region and return
  /// its two backing pages in the common output registers.
  public static let physicalMemoryPAMTRemove: UInt16 = 59
  /// Disable TDX on a machine where runtime update support requires it.
  public static let systemDisable: UInt16 = 69
}

/// One exact SEAMCALL RAX selector. The architectural encoding uses bits
/// 15...0 for the leaf, bits 23...16 for the leaf ABI version, bit 24 for the
/// pending-interrupt detection mode and bit 63 to select a persistent SEAM
/// loader leaf rather than a TDX module leaf. All other bits are reserved and
/// therefore fail closed here.
public struct X64TDXSEAMCallSelector: Equatable, Sendable {
  /// Architectural selector bits 15...0.
  public let leaf: UInt16
  /// Architectural selector bits 23...16.
  public let abiVersion: UInt8
  /// Architectural selector bit 24. This type preserves the mode bit exactly;
  /// lifecycle composition decides when a leaf requires it.
  public let pendingInterruptDetection: Bool
  /// Architectural selector bit 63: false for a TDX module leaf and true for
  /// a persistent SEAM loader leaf.
  public let persistentSEAMLoader: Bool

  /// Construct a selector field-by-field. This initializer does not infer an
  /// ABI version from a leaf number; module metadata and composition evidence
  /// own that decision. Most current host lifecycle leaves use ABI version
  /// zero, represented explicitly rather than hidden.
  @_semantics("tarwin.context.any")
  public init(
    leaf: UInt16,
    abiVersion: UInt8,
    pendingInterruptDetection: Bool = false,
    persistentSEAMLoader: Bool = false
  ) {
    self.leaf = leaf
    self.abiVersion = abiVersion
    self.pendingInterruptDetection = pendingInterruptDetection
    self.persistentSEAMLoader = persistentSEAMLoader
  }

  /// Decode one proposed RAX selector. Reserved bits 62...25 must be zero;
  /// otherwise the input is not an architecturally encodable selector and nil
  /// is returned. Decoding a reserved leaf number is valid here because leaf
  /// assignment is module-version evidence handled by the caller, while
  /// malformed selector bits are not.
  @_semantics("tarwin.context.any")
  public init?(encodedRAX: UInt64) {
    guard encodedRAX & 0x7fff_ffff_fe00_0000 == 0 else { return nil }
    leaf = UInt16(encodedRAX & 0xffff)
    abiVersion = UInt8((encodedRAX >> 16) & 0xff)
    pendingInterruptDetection = encodedRAX & (UInt64(1) << 24) != 0
    persistentSEAMLoader = encodedRAX & (UInt64(1) << 63) != 0
  }

  /// The exact RAX image consumed by the SEAMCALL instruction.
  @_semantics("tarwin.context.any")
  public var encodedRAX: UInt64 {
    UInt64(leaf) | UInt64(abiVersion) << 16
      | (pendingInterruptDetection ? UInt64(1) << 24 : 0)
      | (persistentSEAMLoader ? UInt64(1) << 63 : 0)
  }
}

/// Architectural TDX module status values relevant to host initialization and
/// instruction-entry failure. Class `0xff` values are software-synthesized
/// instruction failures because the architecture reserves that class from the
/// module; they are represented here so composition never mistakes an absent
/// module for a module-reported error.
public enum X64TDXSEAMCallStatusValue {
  public static let success: UInt64 = 0
  /// Returned when hardware random-number generation cannot supply entropy.
  /// It is an exact architectural retry indication, not a generic busy state.
  public static let randomNoEntropy: UInt64 = 0x8000_0203_0000_0000
  /// A long-running leaf was interrupted with enough state to resume it.
  public static let interruptedResumable: UInt64 = 0x8000_0003_0000_0000
  /// TDH.PHYMEM.CACHE.WB found no private KeyID waiting for cache writeback.
  /// This is an exact non-error module status; whether it completes a wider
  /// key-destruction proof depends on the composition's serialization evidence.
  public static let noHKIDReadyToWritebackCache: UInt64 = 0x0000_0821_0000_0000
  /// A module-global resource is busy. Correct composition obeys its
  /// serialization owner instead of turning this into uncontrolled spinning.
  public static let systemBusy: UInt64 = 0x8000_0202_0000_0000
  /// One operand is invalid. The low 32 bits carry the architectural operand
  /// detail and are interpreted separately by the leaf's contract.
  public static let operandInvalid: UInt64 = 0xc000_0100_0000_0000
  /// One operand is busy in the module's ownership state machine.
  public static let operandBusy: UInt64 = 0x8000_0200_0000_0000
  /// SEAMCALL executed while not in VMX root operation or without a loaded
  /// SEAM image. This is synthesized by the entry wrapper from VMfailInvalid;
  /// the module did not execute and RAX was not architectural module output.
  public static let vmFailInvalid: UInt64 = 0x8000_ff00_ffff_0000
  /// SEAMCALL raised #GP, synthesized because the module did not execute.
  public static let generalProtectionFault: UInt64 = 0x8000_ff00_0000_000d
  /// SEAMCALL raised #UD, synthesized because the instruction is unavailable.
  public static let undefinedInstruction: UInt64 = 0x8000_ff00_0000_0006
}

/// Exact decomposition of one SEAMCALL RAX status. The architecture carries
/// the error indication in bit 63, the non-recoverable indication in bit 62,
/// the status class in bits 47...40, and leaf/class-specific detail in the low
/// 32 bits. This type deliberately does not collapse those facts into a retry
/// or admission policy: interrupted-resumable, entropy retry, ownership
/// ordering and fatal module state are different behaviors.
public struct X64TDXSEAMCallStatus: Equatable, Sendable {
  /// The exact RAX value supplied by the caller or instruction entry.
  public let rawValue: UInt64
  /// Architectural status bit 63.
  public let error: Bool
  /// Architectural status bit 62, meaningful only with `error`.
  public let nonRecoverable: Bool
  /// Architectural status bits 47...40.
  public let statusClass: UInt8
  /// Architectural leaf/class-specific detail in bits 31...0.
  public let detail: UInt32

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
    error = rawValue & (UInt64(1) << 63) != 0
    nonRecoverable = error && rawValue & (UInt64(1) << 62) != 0
    statusClass = UInt8((rawValue >> 40) & 0xff)
    detail = UInt32(rawValue & 0xffff_ffff)
  }

  /// Whether the module completed the leaf successfully. This is exact only
  /// for raw value zero, not merely for a clear error bit.
  @_semantics("tarwin.context.any")
  public var succeeded: Bool { rawValue == X64TDXSEAMCallStatusValue.success }

  /// Whether this value belongs to the reserved class used by host software
  /// to report that the SEAMCALL instruction itself did not enter the module.
  /// Such evidence refuses TDX admission regardless of the detail field.
  @_semantics("tarwin.context.any")
  public var instructionEntryFailure: Bool {
    error && statusClass == 0xff
  }

  /// Whether the value is the architecture's exact entropy-underflow retry
  /// indication. No other error is generalized into a retry here.
  @_semantics("tarwin.context.any")
  public var entropyRetry: Bool {
    rawValue == X64TDXSEAMCallStatusValue.randomNoEntropy
  }

  /// Whether the value is the architecture's exact resumable-interruption
  /// indication. A caller resumes the same leaf with its preserved state; it
  /// does not restart the operation as a fresh attempt.
  @_semantics("tarwin.context.any")
  public var resumableInterruption: Bool {
    rawValue == X64TDXSEAMCallStatusValue.interruptedResumable
  }

  /// Whether the value is TDH.PHYMEM.CACHE.WB's exact no-key-waiting status.
  /// It is not raw success and must not be generalized into one; composition
  /// may use it only with the serialization proof described by the leaf.
  @_semantics("tarwin.context.any")
  public var noHKIDReadyToWritebackCache: Bool {
    rawValue == X64TDXSEAMCallStatusValue.noHKIDReadyToWritebackCache
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_tdx_seamcall") private func seamcall(
    _ selector: UInt64, _ registers: UInt64
  ) -> UInt64

  /// Execute one basic host-module SEAMCALL using six caller-owned 64-bit
  /// register cells in RCX, RDX, R8, R9, R10, R11 order. On an instruction
  /// execution the cells are overwritten with the same registers in that
  /// order; whether each value is meaningful remains the leaf-specific
  /// architectural contract. On VMfailInvalid the module did not execute, the
  /// cells are left unchanged, and the returned raw status is
  /// `X64TDXSEAMCallStatusValue.vmFailInvalid`.
  ///
  /// The selector already contains the leaf ABI version and mode bits. This
  /// primitive intentionally has no retry, cache-flush, preemption, VMXON,
  /// module-initialization or lifecycle logic: those are machine-composition
  /// obligations and hiding them here would fabricate evidence. Callers must
  /// be on a logical processor admitted for TDX module operation, in the
  /// correct VMX root state and lifecycle position for the leaf. This surface
  /// is for control-plane leaves using the six-register common ABI; TD entry
  /// and leaves using callee-saved or extra registers require their own exact
  /// entry contracts.
  // Invariant: The guard proved six aligned words at a non-nil base, and only
  // that address is handed to assembly. The assembly reads and writes exactly
  // those six words; no Swift object is exposed. The caller of this `@unsafe`
  // function owns pinned storage and vouches for the privileged machine state.
  @_semantics("tarwin.context.any")
  @unsafe public func x64InvokeTDXSEAMCall(
    selector: X64TDXSEAMCallSelector,
    registers: UnsafeMutableBufferPointer<UInt64>
  ) -> UInt64? {
    guard registers.count >= 6, let base = registers.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    return seamcall(selector.encodedRAX, UInt64(UInt(bitPattern: base)))
  }
#endif
