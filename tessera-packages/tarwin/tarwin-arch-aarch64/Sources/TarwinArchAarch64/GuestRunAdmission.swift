/// Cross-state admission evidence for entering one production aarch64 vCPU.
///
/// The stage-two publication identity, the EL1 system transfer image and the
/// run-state hypervisor control words are deliberately separate formats: the
/// translation context is machine composition, the system image migrates with
/// the vCPU and the HCR/SPSR pair belongs to the entry path. They are not
/// independent at entry. HCR_EL2 must admit the guest and must enable
/// stage-two translation, the VTTBR_EL2 VMID must be live machine-wide
/// ownership evidence, the virtual machine's guest-physical width must fit
/// the stage-two input width the context walks, and every optional behavior
/// the translation control selects must be machine-wide feature evidence on
/// the machine the vCPU enters. The stage-two output width must additionally
/// not exceed the narrowest implemented physical width: a wider output size
/// would let the walk produce addresses no CPU of the machine can back.
///
/// HCR_EL2.VM clear is not admitted here. Running with stage-two translation
/// disabled remains useful to diagnostic probes, but a production Tarwin
/// guest requires correctly constructed stage-two translation rather than an
/// unchecked alias of host physical memory. Integer registers, vector state,
/// virtual interrupt controller ownership and memory composition remain
/// separate entry inputs. The value is evidence at one instant: composition
/// constructs it under the same serialization that owns VMID lifetime, vCPU
/// state mutation and entry.
public struct ArmGuestRunAdmission: Equatable, Sendable {
  /// Exact stage-two translation context admitted for this entry.
  public let context: ArmGuestTranslationContext
  /// EL1 system image admitted for this entry.
  public let system: ArmGuestSystemState
  /// HCR_EL2 value admitted for the run.
  public let hypervisorControl: UInt64
  /// SPSR_EL2 exception-return image admitted for the entry.
  public let savedProgramState: UInt64

  /// Validate each format against the machine evidence it runs with, then
  /// validate every cross-state fact no format can prove on its own. Nil is
  /// fail-closed admission evidence; no field is normalized into a nearby
  /// valid shape.
  @_semantics("tarwin.context.any")
  public init?(
    context: ArmGuestTranslationContext,
    system: ArmGuestSystemState,
    hypervisorControl: UInt64,
    savedProgramState: UInt64,
    machine: ArmProcessorSetFeatures,
    systemCapabilities: ArmGuestSystemCapabilities,
    allocator: borrowing ArmVMIDAllocator
  ) {
    guard machine.supportsTarwin,
      ArmGuestSystemState.valid(system.words, capabilities: systemCapabilities),
      ArmGuestHypervisorControl.admitsGuest(hypervisorControl),
      hypervisorControl & 1 != 0,
      ArmGuestSavedProgramState.admitsGuest(savedProgramState)
    else { return nil }

    // The translation context's own construction already proves the VTTBR is
    // the exact encoding of its root and VMID under its control. What it
    // cannot prove is ownership, width fit against the virtual machine's
    // contract and machine-wide evidence for every optional behavior the
    // control selects; those are the cross-state facts of this admission.
    let control = context.control
    guard allocator.vmidBits == control.vmidBits,
      allocator.owns(context.vmid),
      systemCapabilities.guestPhysicalBits <= control.inputAddressBits,
      control.outputAddressBits <= machine.minimumPhysicalAddressBits
    else { return nil }

    // The ASID width and optional features the capabilities validate images
    // against are machine evidence, not per-VM preferences: a wider contract
    // than the machine-wide intersection would admit state some CPU here
    // cannot execute, even when the particular stopped image does not yet
    // exercise that feature.
    guard systemCapabilities.asidBits <= machine.minimumASIDBits,
      machine.commonOptionalFeatures.isSuperset(of: systemCapabilities.features)
    else { return nil }

    if control.vmidBits == 16 {
      guard machine.featureIsMachineWide(.vmid16) else { return nil }
    }
    if control.format == .bits52 {
      guard machine.featureIsMachineWide(.lpa2Stage2) else { return nil }
    }
    if control.hardwareAccessFlag {
      guard machine.featureIsMachineWide(.hardwareAccessFlag) else { return nil }
    }
    if control.hardwareDirtyState {
      guard machine.featureIsMachineWide(.hardwareDirtyState) else { return nil }
    }
    if control.hardwareDirtyTrackingStructure {
      guard machine.featureIsMachineWide(.hardwareDirtyBitmap) else { return nil }
    }
    if control.permissionIndirection {
      guard machine.featureIsMachineWide(.stage2PermissionIndirection) else { return nil }
    }
    if control.permissionOverlay {
      guard machine.featureIsMachineWide(.stage2PermissionOverlay) else { return nil }
    }

    self.context = context
    self.system = system
    self.hypervisorControl = hypervisorControl
    self.savedProgramState = savedProgramState
  }

  /// Whether the admitted HCR enables stage-two translation for the run.
  /// Admission guarantees this bit; the accessor exists so entry composition
  /// reads the fact from the evidence rather than re-decoding the register.
  @_semantics("tarwin.context.any")
  public var stageTwoEnabled: Bool { hypervisorControl & 1 != 0 }

  /// Input width in bits of the admitted stage-two walk. The virtual
  /// machine's whole guest-physical exposure is translatable inside this
  /// width, and no narrower width was silently substituted.
  @_semantics("tarwin.context.any")
  public var inputAddressBits: UInt8 { context.control.inputAddressBits }
}
