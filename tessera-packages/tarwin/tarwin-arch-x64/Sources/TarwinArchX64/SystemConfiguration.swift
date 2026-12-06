/// x64 architectural MSRs used by Tarwin machine setup.
public enum X64MSRNumber {
  public static let efer: UInt32 = 0xc000_0080
  public static let star: UInt32 = 0xc000_0081
  public static let lstar: UInt32 = 0xc000_0082
  public static let sfmask: UInt32 = 0xc000_0084
  public static let fsBase: UInt32 = 0xc000_0100
  public static let gsBase: UInt32 = 0xc000_0101
  public static let kernelGSBase: UInt32 = 0xc000_0102
  public static let tscDeadline: UInt32 = 0x6e0
  public static let vmxPinBasedControls: UInt32 = 0x481
  public static let vmxPrimaryControls: UInt32 = 0x482
  public static let vmxSecondaryControls: UInt32 = 0x48b
  public static let vmxEPTVPIDCapability: UInt32 = 0x48c
}

public enum X64EFER {
  public static let sce: UInt64 = 1
  public static let lme: UInt64 = 1 << 8
  public static let lma: UInt64 = 1 << 10
  public static let nxe: UInt64 = 1 << 11
  public static let svme: UInt64 = 1 << 12
  public static let tarwinMandatory = sce | lme | nxe
}

/// RFLAGS bits masked by SFMASK at SYSCALL entry. IF is included: the entry
/// is non-restartable until it reaches the per-CPU kernel stack.
public enum X64SyscallMask {
  public static let carry: UInt64 = 1
  public static let trap: UInt64 = 1 << 8
  public static let interrupt: UInt64 = 1 << 9
  public static let direction: UInt64 = 1 << 10
  public static let nestedTask: UInt64 = 1 << 14
  public static let alignmentCheck: UInt64 = 1 << 18
  public static let tarwin = trap | interrupt | direction | nestedTask | alignmentCheck
}

/// Architectural STAR selector packing. Tarwin returns with IRET rather than
/// SYSRET, but STAR still carries the architectural user/kernel selector facts.
@_semantics("tarwin.context.any")
public func x64StarValue(kernelCode: UInt64, userCode: UInt64) -> UInt64? {
  guard kernelCode == X64SegmentLayout.kernelCode, userCode == X64SegmentLayout.userCode
  else { return nil }
  return (kernelCode << 32) | (userCode << 48)
}

@_semantics("tarwin.context.any")
public func x64SyscallEntryValid(_ entry: UInt64, la57: Bool = false) -> Bool {
  x64CanonicalKernelAddress(entry, la57: la57) && entry & 3 == 0
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_lgdt") private func lgdt(_ pointer: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_lidt") private func lidt(_ pointer: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_ltr") private func ltr(_ selector: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_reload_kernel_segments") private func reloadSegments(_ code: UInt64, _ data: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_fred_entrypoint_user_address") private func fredUserEntrypointAddress() -> UInt64

  /// Install the caller-serialized fixed GDT, reload flat segments and load
  /// the TSS. Storage must remain pinned forever after this operation.
  @_semantics("tarwin.context.any")
  @unsafe public func x64InstallSegmentation(
    gdtPointer: UnsafeRawBufferPointer, tssSelector: UInt16
  ) -> Bool {
    guard gdtPointer.count >= 10, let base = gdtPointer.baseAddress,
      tssSelector == X64GDTLayout.tssSelector
    else { return false }
    lgdt(UInt64(UInt(bitPattern: base)))
    reloadSegments(X64SegmentLayout.kernelCode, X64SegmentLayout.kernelData)
    ltr(UInt64(tssSelector))
    return true
  }

  /// Install the caller-serialized 256-entry IDT. Its pseudo-descriptor must
  /// remain pinned forever after this operation.
  @_semantics("tarwin.context.any")
  @unsafe public func x64InstallIDT(pointer: UnsafeRawBufferPointer) -> Bool {
    guard pointer.count >= 10, let base = pointer.baseAddress else { return false }
    lidt(UInt64(UInt(bitPattern: base)))
    return true
  }


  /// Enable FRED on this CPU with Tarwin's single-level event-stack model.
  /// Every event is configured for stack level zero because the entry's
  /// per-CPU exception stack and nesting count already provide Tarwin §8.3's
  /// bounded nested-event discipline; RSP1...RSP3 are architectural zero and
  /// are never selected. `initialStackTop` is the kernel stack used for the
  /// first ring-3 event before the composition publishes thread stacks.
  ///
  /// The caller must have machine-wide CPUID evidence for FRED, run with
  /// interrupts masked, and serialize this with every other event/return
  /// transition on this CPU. The entry point is the linked assembly object's
  /// exact architectural address; a link that did not preserve its required
  /// 4 KiB alignment is refused instead of half-enabling the machine.
  @_semantics("tarwin.context.any")
  public func x64ConfigureFRED(initialStackTop: UInt64, la57: Bool = false) -> Bool {
    let entry = fredUserEntrypointAddress()
    guard X64MachineContextLayout.validStackTop(initialStackTop),
      x64CanonicalKernelAddress(initialStackTop, la57: la57),
      let configuration = X64FREDConfiguration(
        entryPoint: entry, redzone64ByteFrames: 0, interruptStackLevel: 0, la57: la57),
      configuration.userEntryPoint == entry
    else { return false }

    x64WriteMSR(X64FREDMSR.config, configuration.rawValue)
    x64WriteMSR(X64FREDMSR.stackLevels, 0)
    x64WriteMSR(X64FREDMSR.rsp0, initialStackTop)
    x64WriteMSR(X64FREDMSR.rsp1, 0)
    x64WriteMSR(X64FREDMSR.rsp2, 0)
    x64WriteMSR(X64FREDMSR.rsp3, 0)
    guard x64MSR(X64FREDMSR.config) == configuration.rawValue,
      x64MSR(X64FREDMSR.stackLevels) == 0,
      x64MSR(X64FREDMSR.rsp0) == initialStackTop,
      x64MSR(X64FREDMSR.rsp1) == 0,
      x64MSR(X64FREDMSR.rsp2) == 0,
      x64MSR(X64FREDMSR.rsp3) == 0
    else { return false }

    x64WriteControl4(x64ReadControl4() | X64FREDControl.cr4Bit)
    return x64ReadControl4() & X64FREDControl.cr4Bit != 0
  }

  /// Configure architectural SYSCALL entry. This does not publish per-CPU
  /// stack/selector facts; X64PerCPULayout installation is a separate gate.
  @_semantics("tarwin.context.any")
  public func x64ConfigureSyscall(entry: UInt64, la57: Bool = false) -> Bool {
    guard x64SyscallEntryValid(entry, la57: la57), let star = x64StarValue(
      kernelCode: X64SegmentLayout.kernelCode, userCode: X64SegmentLayout.userCode)
    else { return false }
    let efer = x64MSR(X64MSRNumber.efer)
    x64WriteMSR(X64MSRNumber.star, star)
    x64WriteMSR(X64MSRNumber.lstar, entry)
    x64WriteMSR(X64MSRNumber.sfmask, X64SyscallMask.tarwin)
    x64WriteMSR(X64MSRNumber.efer, efer | X64EFER.tarwinMandatory)
    return x64MSR(X64MSRNumber.lstar) == entry
      && x64MSR(X64MSRNumber.star) == star
      && (x64MSR(X64MSRNumber.sfmask) & X64SyscallMask.tarwin) == X64SyscallMask.tarwin
      && (x64MSR(X64MSRNumber.efer) & X64EFER.tarwinMandatory) == X64EFER.tarwinMandatory
  }
#endif
