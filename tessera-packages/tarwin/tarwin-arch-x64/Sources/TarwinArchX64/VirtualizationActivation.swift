/// CPU-local activation of the x64 virtualization host modes (Tarwin §5.1,
/// §23.1). Admission proves that VMX or SVM exists; it does not put the CPU
/// into the mode whose instructions the guest-entry primitive uses. These
/// operations make that transition exact and cold-start only: a firmware or
/// earlier kernel owner is evidence to refuse, never state to adopt.
///
/// The caller runs on the CPU being activated with interrupts masked, has
/// machine-wide admission evidence, owns the pinned physical pages it names
/// and serializes the operation with every other use of virtualization state
/// on that CPU. Activation is intentionally separate from VMCS/VMCB creation:
/// entering root or host mode before those objects exist is what lets their
/// later validation failures remain ordinary composition failures rather
/// than a partially entered guest machine.

/// IA32_FEATURE_CONTROL bits consumed by VMX activation. Tarwin runs outside
/// SMX operation; SMX enable bits are preserved but are neither required nor
/// interpreted here.
public enum X64VMXFeatureControl {
  public static let msr: UInt32 = 0x3a
  public static let locked: UInt64 = 1
  public static let enabledOutsideSMX: UInt64 = 1 << 2
}

/// Additional virtualization MSRs. `vmxBasic` and the VMX capability-control
/// registers are present when CPUID admits VMX; `vmHsavePA` is the AMD
/// host-state physical-address MSR. The TRUE control forms are selected only
/// when IA32_VMX_BASIC bit 55 enumerates them.
public enum X64VirtualizationMSR {
  public static let vmxBasic: UInt32 = 0x480
  /// Legacy IA32_VMX_PINBASED_CTLS capability-control MSR.
  public static let vmxPinBasedControls: UInt32 = 0x481
  /// Legacy IA32_VMX_PROCBASED_CTLS capability-control MSR.
  public static let vmxPrimaryControls: UInt32 = 0x482
  /// IA32_VMX_PROCBASED_CTLS2 capability-control MSR.
  public static let vmxSecondaryControls: UInt32 = 0x48b
  /// IA32_VMX_EPT_VPID_CAP capability MSR.
  public static let vmxEPTVPIDCapability: UInt32 = 0x48c
  /// IA32_VMX_TRUE_PINBASED_CTLS, the exact pin-control form when supported.
  public static let vmxTruePinBasedControls: UInt32 = 0x48d
  /// IA32_VMX_TRUE_PROCBASED_CTLS, the exact primary-control form when supported.
  public static let vmxTruePrimaryControls: UInt32 = 0x48e
  public static let vmHsavePA: UInt32 = 0xc001_0117
}

/// IA32_VMX_BASIC bit 55: the TRUE pin/primary capability-control MSRs are
/// implemented and must be used for exact allowed-zero/allowed-one evidence.
public enum X64VMXBasicCapability {
  public static let trueControlMSRs: UInt64 = UInt64(1) << 55
}

/// CR4.VMXE, the control that makes VMXON architecturally available.
public enum X64VMXControl {
  public static let cr4Bit: UInt64 = 1 << 13
}

/// EFER.SVME, the control that makes VMRUN and the SVM host-save mechanism
/// architecturally available.
public enum X64SVMControl {
  public static let eferBit: UInt64 = X64EFER.svme
}

/// Admission state of IA32_FEATURE_CONTROL for a cold VMX activation.
public enum X64VMXFeatureControlAdmission: Equatable, Sendable {
  /// VMX outside SMX is already locked on.
  case admitted
  /// The register is unlocked; activation may atomically publish lock and
  /// outside-SMX enable before any VMX instruction executes on this CPU.
  case requiresLockAndEnable
  /// Firmware locked VMX off outside SMX. No later software transition can
  /// repair that refusal on this boot.
  case lockedOff
}

/// The architectural result of VMXON or VMXOFF. `error` is VMfailValid: the
/// instruction-error evidence lives in the current VMCS/VMXON error path of
/// the architecture and is not guessed here. `invalid` is VMfailInvalid.
public enum X64VMXInstructionResult: UInt64, Equatable, Sendable {
  case success = 0
  case invalid = 1
  case error = 2
}

/// Exactly how a VMX activation attempt ended. Publication-failure cases mean
/// the named write was issued and its readback did not prove the image; they
/// are partial machine transitions, never pre-access refusals.
public enum X64VMXActivationOutcome: Equatable, Sendable {
  case refused
  case featureControlPublicationFailed
  case controlPublicationFailed
  case vmxInstruction(X64VMXInstructionResult)
}

/// Exactly how VMX teardown ended. `instructionFailed` carries the VMXOFF
/// result; `controlPublicationFailed` means VMXOFF succeeded but CR4.VMXE did
/// not clear under readback.
public enum X64VMXDeactivationOutcome: Equatable, Sendable {
  case deactivated
  case instructionFailed(X64VMXInstructionResult)
  case controlPublicationFailed
}

/// Exactly how an SVM activation attempt ended. Publication-failure cases are
/// partial machine transitions and therefore terminal boot evidence for the
/// caller's cold-start machine model.
public enum X64SVMActivationOutcome: Equatable, Sendable {
  case refused
  case hostStatePublicationFailed
  case svmePublicationFailed
  case activated
}

/// Classify one IA32_FEATURE_CONTROL image without mutating it. An unlocked
/// register is admissible only because activation itself performs the one
/// cold-start lock-and-enable publication; a locked register missing the
/// outside-SMX bit is terminal firmware refusal evidence.
@_semantics("tarwin.context.any")
public func x64VMXFeatureControlAdmission(_ value: UInt64) -> X64VMXFeatureControlAdmission {
  if value & X64VMXFeatureControl.locked == 0 { return .requiresLockAndEnable }
  return value & X64VMXFeatureControl.enabledOutsideSMX != 0 ? .admitted : .lockedOff
}

/// The exact IA32_FEATURE_CONTROL image activation publishes for an unlocked
/// register. Existing SMX and other feature-control ownership bits are
/// preserved; only lock and outside-SMX VMX enable are added.
@_semantics("tarwin.context.any")
public func x64VMXFeatureControlActivationWrite(_ value: UInt64) -> UInt64? {
  guard x64VMXFeatureControlAdmission(value) == .requiresLockAndEnable else { return nil }
  return value | X64VMXFeatureControl.locked | X64VMXFeatureControl.enabledOutsideSMX
}

/// The 31-bit VMCS revision identifier written into a VMXON or ordinary VMCS
/// region. IA32_VMX_BASIC bit 31 is shadow-VMCS capability evidence, never
/// part of an ordinary region identifier, so it is always masked out.
@_semantics("tarwin.context.any")
public func x64VMXRevisionIdentifier(basic: UInt64) -> UInt32 {
  UInt32(basic & 0x7fff_ffff)
}

/// The IA32_VMX_BASIC facts that constrain one VMXON region. Tarwin requires
/// the TRUE control capability, write-back VMCS memory and a representable
/// architectural region size, then intersects the host width with the MSR's
/// optional 32-bit VMX address restriction before accepting a physical page.
public struct X64VMXRegionEvidence: Equatable, Sendable {
  public let revision: UInt32
  public let vmxRegionBytes: UInt16
  public let physicalAddressBits: UInt8
  /// Hardware VMCS-shadowing evidence from IA32_VMX_BASIC bit 31. This is
  /// capability evidence only: admitting or composing a nested VMX machine is
  /// the hypervisor package's separate exact operation.
  public let supportsVMCSShadowing: Bool

  @_semantics("tarwin.context.any")
  public init?(basic: UInt64, hostAddressBits: UInt8) {
    let reportedBytes = UInt16((basic >> 32) & 0x1fff)
    let memoryType = (basic >> 50) & 0xf
    let vmxWidth: UInt8 = basic & (UInt64(1) << 48) != 0 ? 32 : hostAddressBits
    guard (32...52).contains(hostAddressBits), reportedBytes > 0, reportedBytes <= 4096,
      memoryType == 6, basic & (UInt64(1) << 55) != 0
    else { return nil }
    revision = x64VMXRevisionIdentifier(basic: basic)
    vmxRegionBytes = reportedBytes
    physicalAddressBits = vmxWidth
    supportsVMCSShadowing = basic & (UInt64(1) << 31) != 0
  }
}

@_semantics("tarwin.context.any")
private func x64ActivationPageValid(
  physical: UInt64, bytes: Int, physicalAddressBits: UInt8
) -> Bool {
  guard bytes == 4096, physical != 0, physical & 4095 == 0 else { return false }
  let limit = UInt64(1) << UInt64(physicalAddressBits)
  return physical < limit && UInt64(bytes) - 1 <= limit - 1 - physical
}

/// Whether a physical VMXON region extent is representable under both the
/// discovered host width and the restrictions of IA32_VMX_BASIC. Tarwin backs
/// the region with exactly one pinned nonzero 4 KiB-aligned page even when the
/// machine reports a smaller architectural VMX region size.
@_semantics("tarwin.context.any")
public func x64VMXRegionValid(
  physical: UInt64, bytes: Int, basic: UInt64, hostAddressBits: UInt8
) -> Bool {
  guard let evidence = X64VMXRegionEvidence(basic: basic, hostAddressBits: hostAddressBits)
  else { return false }
  return x64ActivationPageValid(
    physical: physical, bytes: bytes, physicalAddressBits: evidence.physicalAddressBits)
}

/// Whether a physical VM_HSAVE_PA page is representable. The page is used by
/// the host-state save/restore half of every VMRUN and therefore has the same
/// exact extent discipline as a pinned VMXON page, without VMX_BASIC's
/// optional 32-bit address restriction.
@_semantics("tarwin.context.any")
public func x64SVMHostStateValid(physical: UInt64, hostAddressBits: UInt8) -> Bool {
  guard (32...52).contains(hostAddressBits) else { return false }
  return x64ActivationPageValid(
    physical: physical, bytes: 4096, physicalAddressBits: hostAddressBits)
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_vmxon")
  @_semantics("tarwin.context.any")
  private func vmxon(_ physical: UInt64) -> UInt64

  @_extern(c, "tarwin_x64_vmxoff")
  @_semantics("tarwin.context.any")
  private func vmxoff() -> UInt64

  /// Enter VMX root operation on this CPU through a cold-start validated
  /// VMXON region. `.refused` means no write or instruction was issued: the
  /// region, feature-control evidence, existing CR4 state, live/captured
  /// IA32_VMX_BASIC parity or backing shape is not exact. Otherwise the exact
  /// outcome reports either a failed partial publication or the architectural
  /// VMXON result.
  ///
  /// The operation is deliberately not a takeover primitive. Pre-existing
  /// CR4.VMXE is refusal evidence because the architecture cannot prove
  /// whether the CPU is already in root operation or the bit is stale state
  /// owned by someone else. If IA32_FEATURE_CONTROL is unlocked, activation
  /// first publishes lock plus outside-SMX enable and proves the readback.
  /// After a VMXON failure CR4.VMXE is left as architectural evidence of the
  /// partial transition; retrying can be unsafe when VMfailInvalid means the
  /// CPU was already in root operation, so boot treats the machine as
  /// inadmissible rather than guessing teardown.
  // Invariant: `region` is exactly one page and its base non-nil and 4-byte
  // aligned by the guards, so the first store writes exactly the four-byte
  // revision field and no pointer escapes. The caller of this `@unsafe`
  // operation vouches that `physical` is that same pinned page's machine
  // address.
  @_semantics("tarwin.context.any")
  @unsafe public func x64ActivateVMX(
    region: UnsafeMutableRawBufferPointer,
    physical: UInt64,
    basic: UInt64,
    hostAddressBits: UInt8
  ) -> X64VMXActivationOutcome {
    let liveBasic = x64MSR(X64VirtualizationMSR.vmxBasic)
    guard liveBasic == basic,
      x64VMXRegionValid(
        physical: physical, bytes: region.count, basic: liveBasic, hostAddressBits: hostAddressBits),
      let evidence = X64VMXRegionEvidence(basic: liveBasic, hostAddressBits: hostAddressBits),
      let base = region.baseAddress,
      UInt(bitPattern: base) & 3 == 0,
      x64ReadControl4() & X64VMXControl.cr4Bit == 0
    else { return .refused }

    let initialControl = x64MSR(X64VMXFeatureControl.msr)
    switch x64VMXFeatureControlAdmission(initialControl) {
    case .admitted:
      break
    case .requiresLockAndEnable:
      guard let published = x64VMXFeatureControlActivationWrite(initialControl)
      else { return .refused }
      x64WriteMSR(X64VMXFeatureControl.msr, published)
      guard x64MSR(X64VMXFeatureControl.msr) == published
      else { return .featureControlPublicationFailed }
    case .lockedOff:
      return .refused
    }

    unsafe base.storeBytes(of: evidence.revision.littleEndian, toByteOffset: 0, as: UInt32.self)

    let control = x64ReadControl4()
    x64WriteControl4(control | X64VMXControl.cr4Bit)
    guard x64ReadControl4() & X64VMXControl.cr4Bit != 0
    else { return .controlPublicationFailed }
    return .vmxInstruction(
      X64VMXInstructionResult(rawValue: vmxon(physical)) ?? .invalid
    )
  }

  /// Leave VMX root operation and clear CR4.VMXE. `.deactivated` means VMXOFF
  /// succeeded and the control bit is absent afterwards. Every other outcome
  /// preserves which transition failed so the caller can quarantine or take
  /// the CPU offline without conflating architectural failure with control
  /// publication failure.
  @_semantics("tarwin.context.any")
  public func x64DeactivateVMX() -> X64VMXDeactivationOutcome {
    guard let instruction = X64VMXInstructionResult(rawValue: vmxoff())
    else { return .instructionFailed(.invalid) }
    guard instruction == .success else { return .instructionFailed(instruction) }
    let control = x64ReadControl4()
    guard control & X64VMXControl.cr4Bit != 0 else { return .deactivated }
    x64WriteControl4(control & ~X64VMXControl.cr4Bit)
    return x64ReadControl4() & X64VMXControl.cr4Bit == 0 ? .deactivated : .controlPublicationFailed
  }

  /// Enter SVM host mode on this CPU and publish the host-state page every
  /// VMRUN uses. This is cold-start activation: nonzero VM_HSAVE_PA or an
  /// already-set EFER.SVME is pre-existing ownership evidence, never state to
  /// overwrite. The caller keeps the host-state page pinned for as long as
  /// SVM remains enabled.
  @_semantics("tarwin.context.any")
  public func x64ActivateSVM(hostStatePhysical: UInt64, hostAddressBits: UInt8)
    -> X64SVMActivationOutcome {
    guard x64SVMHostStateValid(
      physical: hostStatePhysical, hostAddressBits: hostAddressBits),
      x64MSR(X64VirtualizationMSR.vmHsavePA) == 0,
      x64MSR(X64MSRNumber.efer) & X64SVMControl.eferBit == 0
    else { return .refused }

    x64WriteMSR(X64VirtualizationMSR.vmHsavePA, hostStatePhysical)
    guard x64MSR(X64VirtualizationMSR.vmHsavePA) == hostStatePhysical
    else { return .hostStatePublicationFailed }
    let efer = x64MSR(X64MSRNumber.efer)
    let publishedEFER = efer | X64SVMControl.eferBit
    x64WriteMSR(X64MSRNumber.efer, publishedEFER)
    return x64MSR(X64MSRNumber.efer) == publishedEFER ? .activated : .svmePublicationFailed
  }
#endif
