/// The integer registers of a virtual CPU that neither the VMCB nor the VMCS
/// holds, in the order the guest-entry assembly loads and stores them.
public enum X64GuestSpill: Int, Sendable {
  case rbx, rcx, rdx, rsi, rdi, rbp, r8, r9, r10, r11, r12, r13, r14, r15

  /// Words in a spill bank.
  public static let count = X64GuestSpill.r15.rawValue + 1
}

/// The Tarwin section 25.8 guest-to-host mitigations one CPU applies around a
/// guest's run: buffer overwriting as the last instruction before the entry,
/// and after the exit the same predictor work as the user-to-kernel boundary
/// (branch-history clearing, return-stack filling, a predictor barrier, and
/// the kernel's IA32_SPEC_CTRL value written back).
///
/// The guest's own IA32_SPEC_CTRL value is not part of this word: the
/// hypervisor gives it to the processor through the VMCB's virtual
/// SPEC_CTRL or the VMCS's MSR-load area.
public struct X64GuestSpeculationControl: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  private init(rawValue: UInt64) { self.rawValue = rawValue }

  /// The CPU needs nothing at this boundary.
  public static let none = Self(rawValue: 0)

  private static let buffers: UInt64 = 1 << 5

  /// - Parameters:
  ///   - clearBuffersBeforeEntry: overwrite the CPU's buffers with VERW
  ///     immediately before the guest runs.
  ///   - branchHistory: the clearing sequence to run after the exit.
  ///   - fillReturnStack: overwrite the return stack buffer after the exit.
  ///   - barrier: the predictor barrier to issue after the exit.
  ///   - kernelControl: the kernel's IA32_SPEC_CTRL value, written after the
  ///     exit on CPUs where the guest ran with a different one.
  @_semantics("tarwin.context.any")
  public init(
    clearBuffersBeforeEntry: Bool = false, branchHistory: X64BranchHistoryClearing = .none,
    fillReturnStack: Bool = false, barrier: X64PredictorBarrier? = nil,
    kernelControl: UInt16? = nil
  ) {
    var word: UInt64 = clearBuffersBeforeEntry ? Self.buffers : 0
    switch branchHistory {
    case .none: break
    case .short: word |= 1
    case .long: word |= 16
    }
    if fillReturnStack { word |= 2 }
    if let barrier { word |= 4 | UInt64(barrier.rawValue) << 24 }
    if let kernelControl { word |= 8 | UInt64(kernelControl) << 32 }
    self.init(rawValue: word)
  }

  @_semantics("tarwin.context.any")
  public var clearsBuffersBeforeEntry: Bool { rawValue & Self.buffers != 0 }
  @_semantics("tarwin.context.any")
  public var branchHistory: X64BranchHistoryClearing {
    rawValue & 16 != 0 ? .long : rawValue & 1 != 0 ? .short : .none
  }
  @_semantics("tarwin.context.any")
  public var fillsReturnStack: Bool { rawValue & 2 != 0 }
  @_semantics("tarwin.context.any")
  public var barrier: X64PredictorBarrier? {
    rawValue & 4 != 0 ? X64PredictorBarrier(rawValue: UInt8(truncatingIfNeeded: rawValue >> 24)) : nil
  }
  @_semantics("tarwin.context.any")
  public var kernelControl: UInt16? {
    rawValue & 8 != 0 ? UInt16(truncatingIfNeeded: rawValue >> 32) : nil
  }
}

/// How a VMX entry ended.
public enum X64VMXRunResult: UInt64, Equatable, Sendable {
  /// The guest ran and a VM exit returned control; the exit reason is in the
  /// VMCS.
  case exited = 0
  /// The entry failed because the CPU has no current VMCS.
  case noCurrentVMCS = 1
  /// The entry failed; the VMCS's VM-instruction error field says why.
  case entryFailed = 2
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_svm_run")
  @_semantics("tarwin.context.any")
  private func svmRun(
    _ vmcbPhysical: UInt64, _ spills: UnsafeMutablePointer<UInt64>, _ hostStatePhysical: UInt64,
    _ speculation: UInt64)

  @_extern(c, "tarwin_x64_vmx_run")
  @_semantics("tarwin.context.any")
  private func vmxRun(
    _ spills: UnsafeMutablePointer<UInt64>, _ rax: UnsafeMutablePointer<UInt64>,
    _ launched: UInt64, _ speculation: UInt64
  ) -> UInt64

  /// Run the guest the VMCB describes until its next #VMEXIT.
  ///
  /// The caller has interrupts disabled, owns both pages on this CPU (the
  /// VMCB, and a zeroed page-aligned page for this CPU's own VMSAVE state),
  /// has completed `x64ActivateSVM` so EFER.SVME is set and VM_HSAVE_PA names
  /// that host page, and reads the exit code from the VMCB afterwards.
  /// `spills` holds the guest's registers in
  /// `X64GuestSpill` order and is updated with their values at the exit.
  /// Returns false, running nothing, when an argument cannot be valid.
  // Invariant: The guard proved the spill bank holds exactly
  // `X64GuestSpill.count` words, the number the assembly routine reads and
  // writes; the caller of this `@unsafe` function vouches for the VMCB and
  // host-state pages and that interrupts are disabled.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RunSVMGuest(
    vmcbPhysical: UInt64, spills: UnsafeMutableBufferPointer<UInt64>, hostStatePhysical: UInt64,
    speculation: X64GuestSpeculationControl
  ) -> Bool {
    guard vmcbPhysical != 0, vmcbPhysical & 4095 == 0, hostStatePhysical != 0,
      hostStatePhysical & 4095 == 0, hostStatePhysical != vmcbPhysical,
      spills.count == X64GuestSpill.count, let base = spills.baseAddress
    else { return false }
    unsafe svmRun(vmcbPhysical, base, hostStatePhysical, speculation.rawValue)
    return true
  }

  /// Enter the guest of this CPU's current VMCS and return at its next VM
  /// exit, or report why the entry failed.
  ///
  /// The caller has interrupts disabled, has entered VMX root operation with
  /// `x64ActivateVMX`, has loaded this CPU's current VMCS and has written every
  /// host-state field except the host RSP, RIP and SSP, which belong to this call.
  /// `launched` is false for the first entry on a VMCS since it was cleared.
  /// `spills` and `rax` hold the guest's registers and are updated at the
  /// exit; they are unchanged when the entry fails. Returns nil, entering
  /// nothing, when the spill bank has the wrong size.
  // Invariant: The guard proved the spill bank holds exactly
  // `X64GuestSpill.count` words, the number the assembly routine reads and
  // writes, and `rax` is one word the caller of this `@unsafe` function owns
  // for the call.
  @_semantics("tarwin.context.any")
  @unsafe public func x64RunVMXGuest(
    spills: UnsafeMutableBufferPointer<UInt64>, rax: UnsafeMutablePointer<UInt64>,
    launched: Bool, speculation: X64GuestSpeculationControl
  ) -> X64VMXRunResult? {
    guard spills.count == X64GuestSpill.count, let base = spills.baseAddress
    else { return nil }
    return unsafe X64VMXRunResult(rawValue: vmxRun(base, rax, launched ? 1 : 0, speculation.rawValue))
  }
#endif
