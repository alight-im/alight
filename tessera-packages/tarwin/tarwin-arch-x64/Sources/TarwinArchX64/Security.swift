/// x64 CR4 feature bits used by Tarwin.  Values are architectural constants,
/// not policy; composition decides exactly when each may be enabled during
/// boot, but §5.1 makes SMEP, SMAP, UMIP and CET mandatory before kernel code
/// runs on every CPU.
public enum X64CR4 {
  public static let pae: UInt64 = 1 << 5
  public static let osfxsr: UInt64 = 1 << 9
  public static let osxmmexcpt: UInt64 = 1 << 10
  public static let umip: UInt64 = 1 << 11
  public static let fsgsbase: UInt64 = 1 << 16
  public static let pcide: UInt64 = 1 << 17
  public static let osxsave: UInt64 = 1 << 18
  public static let smep: UInt64 = 1 << 20
  public static let smap: UInt64 = 1 << 21
  public static let pke: UInt64 = 1 << 22
  public static let cet: UInt64 = 1 << 23
  public static let pks: UInt64 = 1 << 24
  public static let la57: UInt64 = 1 << 12
  /// Linear Address Space Separation (§5.1, used when present): every
  /// supervisor data access and instruction fetch in the user half faults.
  /// STAC lifts it for data exactly as it lifts SMAP, so the user-copy
  /// primitives are unchanged; the kernel arms it per CPU at the first
  /// point all execution is upper-half (AX-066).
  public static let lass: UInt64 = 1 << 27
  /// CR4.LAM_SUP, Linear Address Masking for supervisor linear addresses.
  /// Tarwin keeps this control clear in baseline state: user masking is the
  /// per-address-space CR3 mode, while masking supervisor addresses would
  /// change the canonical kernel-half contract rather than accelerate it.
  public static let lamSupervisor: UInt64 = 1 << 28

  /// Mandatory controls only. PKS remains an optional accelerator for the
  /// gated writer because §5.1 lists it under "used when present"; absence of
  /// the bit never licenses skipping the writer's read-only/aliasing rules.
  public static let tarwinMandatory = umip | smep | smap | cet
}

/// x64 CR0 bits needed by the kernel's long-mode execution state.  ET/MP/NE
/// are the architectural x87 baseline, WP protects kernel read-only memory,
/// and cache-disable/not-write-through can never be part of a coherent boot.
public enum X64CR0 {
  public static let protectionEnable: UInt64 = 1 << 0
  public static let monitorCoprocessor: UInt64 = 1 << 1
  public static let emulation: UInt64 = 1 << 2
  public static let taskSwitched: UInt64 = 1 << 3
  public static let extensionType: UInt64 = 1 << 4
  public static let numericError: UInt64 = 1 << 5
  public static let writeProtect: UInt64 = 1 << 16
  public static let alignmentMask: UInt64 = 1 << 18
  public static let notWriteThrough: UInt64 = 1 << 29
  public static let cacheDisable: UInt64 = 1 << 30
  public static let paging: UInt64 = 1 << 31

  public static let tarwinRequired = protectionEnable | monitorCoprocessor | extensionType
    | numericError | writeProtect | paging
  public static let tarwinForbidden = emulation | taskSwitched | notWriteThrough | cacheDisable
}

/// IA32_S_CET control bits.
public enum X64SupervisorCET {
  public static let shadowStackEnable: UInt64 = 1 << 0
  public static let shadowStackWriteEnable: UInt64 = 1 << 1
  public static let indirectBranchTrackingEnable: UInt64 = 1 << 2
  public static let legacyInterworkEnable: UInt64 = 1 << 3
  public static let noTrackEnable: UInt64 = 1 << 4
  public static let suppressDisable: UInt64 = 1 << 5

  /// Kernel CET state: both backward-edge and forward-edge integrity active.
  /// Legacy interworking and NOTRACK remain disabled: Tarwin kernel text is
  /// compiled with ENDBR and context switch resumes through RET rather than a
  /// tracking exception. WRSS remains available only to privileged token
  /// construction instructions; it does not loosen indirect-branch tracking.
  public static let tarwinKernel = shadowStackEnable | shadowStackWriteEnable
    | indirectBranchTrackingEnable
}

/// A supervisor shadow-stack token is its own canonical linear address with
/// bit zero clear.  Busy is bit zero after SETSSBSY; constructing the token
/// always produces the clear form.  The token address must be inside the
/// kernel half and 8-byte aligned.
@_semantics("tarwin.context.any")
public func x64SupervisorShadowToken(address: UInt64, la57: Bool = false) -> UInt64? {
  guard address != 0, address & 7 == 0, x64CanonicalKernelAddress(address, la57: la57)
  else { return nil }
  return address & ~UInt64(1)
}

/// Value written at a restore-token address.  Intel's restore-token encoding
/// names the SSP that becomes active after restore (token + 8) and sets bit
/// zero for 64-bit mode.  The caller writes it with WRSS, never an ordinary
/// store, while the token's shadow-stack page is inactive.
@_semantics("tarwin.context.any")
public func x64ShadowRestoreTokenValue(tokenAddress: UInt64) -> UInt64? {
  guard tokenAddress != 0, tokenAddress & 7 == 0, tokenAddress < UInt64.max - 8
  else { return nil }
  return (tokenAddress + 8) | 1
}

/// The two shadow-stack words a first kernel thread needs before the first
/// context switch. At `tokenAddress` composition writes `restoreToken`; the
/// following qword receives `returnAddress`, the thread-entry continuation
/// consumed by the first RET. Both writes use WRSS while the new stack is
/// inactive. RSTORSSP/SAVEPREVSSP then leaves SSP exactly on that return word.
@_semantics("tarwin.context.any")
public func x64InitialSupervisorShadowStack(
  tokenAddress: UInt64, threadEntry: UInt64, la57: Bool = false
) -> (restoreToken: UInt64, returnAddress: UInt64)? {
  guard x64SupervisorShadowToken(address: tokenAddress, la57: la57) != nil,
    let restoreToken = x64ShadowRestoreTokenValue(tokenAddress: tokenAddress),
    threadEntry & 15 == 0, x64CanonicalKernelAddress(threadEntry, la57: la57)
  else { return nil }
  return (restoreToken, threadEntry)
}

/// Whether a live RDSSP result proves supervisor shadow stacks are active.
/// RDSSP is a NOP when inactive; the primitive seeds its output with one, and
/// every architectural SSP is at least 4-byte aligned, so one cannot be live.
@_semantics("tarwin.context.any")
public func x64ShadowStackActive(rdsspResult: UInt64) -> Bool {
  rdsspResult != 1 && rdsspResult & 3 == 0
}

/// Required bytes in a user shadow stack for a user stack of `stackBytes`.
/// §11.1 requires one eighth of the stack, at least 16 KiB, rounded to whole
/// 4 KiB pages.  Guard pages are additional and owned by the VM composition.
@_semantics("tarwin.context.any")
public func x64UserShadowStackBytes(stackBytes: UInt64) -> UInt64? {
  guard stackBytes >= 4096, stackBytes <= UInt64(1) << 47 else { return nil }
  let minimum = max(UInt64(16384), stackBytes / 8)
  let remainder = minimum & 4095
  return remainder == 0 ? minimum : minimum + 4096 - remainder
}

/// Validate the layout of one kernel stack allocation: 24 KiB of usable stack
/// on x64, one guard page below, and a page-aligned shadow-stack allocation
/// beside it.  The returned ranges are byte counts, not addresses; placement
/// and the gated page-table attributes are MM composition work.
@_semantics("tarwin.context.any")
public func x64KernelStackAllocation(
  guardBytes: UInt64 = 4096, stackBytes: UInt64 = 24576, shadowBytes: UInt64
) -> (guardBytes: UInt64, stackBytes: UInt64, shadowBytes: UInt64, total: UInt64)? {
  guard guardBytes == 4096, stackBytes == 24576, shadowBytes >= 4096,
    shadowBytes & 4095 == 0, shadowBytes <= 1 << 20
  else { return nil }
  return (guardBytes, stackBytes, shadowBytes, guardBytes + stackBytes + shadowBytes)
}
