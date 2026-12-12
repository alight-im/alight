/// Cross-state admission evidence for entering one production rv64 vCPU.
///
/// `Rv64HypervisorControlState` and `Rv64GuestSystemState` are deliberately
/// separate formats: the run path owns the hypervisor CSRs it must publish,
/// while migration and register-set composition own the virtual-supervisor
/// image. They are not independent at entry. The two copies of `htimedelta`
/// must be the same architectural clock offset, counter-overflow delegation
/// in `hideleg` must be the same fact under which the VS interrupt image was
/// validated, the VM's stage-one guest-physical width must fit the selected
/// x4 mode, and the HGATP VMID must be live machine-wide ownership evidence.
///
/// Bare HGATP is not admitted here. It remains useful to diagnostic probes,
/// but a production Tarwin guest requires correctly constructed stage-two
/// translation rather than an unchecked alias of host physical memory. Integer
/// registers, vector state, interrupt-file ownership and memory composition
/// remain separate entry inputs. The value is evidence at one instant:
/// composition constructs it under the same serialization that owns VMID
/// lifetime, vCPU state mutation and entry.
public struct Rv64GuestRunAdmission: Equatable, Sendable {
  /// Hypervisor-control image admitted for this entry.
  public let control: Rv64HypervisorControlState
  /// Virtual-supervisor system image admitted for this entry.
  public let system: Rv64GuestSystemState
  /// Translated x4 mode published through HGATP.
  public let mode: Rv64GuestTranslationMode
  /// Live nonzero VMID published through HGATP.
  public let vmid: UInt16

  /// Validate both state images against the machine evidence they will run
  /// with, then validate every cross-state fact neither image can prove on
  /// its own. `processorFeatures` is the machine-wide hart intersection of
  /// section 5.1 and `machineASIDBits` the narrowest implemented stage-one
  /// ASID width read back on those harts; both bind the system-state
  /// contract itself, not merely the image currently being entered. Nil is
  /// fail-closed admission evidence; no field is normalized into a nearby
  /// valid shape.
  @_semantics("tarwin.context.any")
  public init?(
    control: Rv64HypervisorControlState,
    system: Rv64GuestSystemState,
    hypervisorCapabilities: Rv64HypervisorExecutionCapabilities,
    systemCapabilities: Rv64GuestSystemCapabilities,
    processorFeatures: RvProcessorSetFeatures,
    machineASIDBits: UInt8,
    allocator: borrowing Rv64VMIDAllocator
  ) {
    guard processorFeatures.supportsTarwin, machineASIDBits <= 16,
      systemCapabilities.asidBits <= machineASIDBits,
      !systemCapabilities.sv57 || processorFeatures.featureIsMachineWide(.sv57),
      Rv64HypervisorControlState.valid(
        control.words, capabilities: hypervisorCapabilities),
      control.admitsGuestEntry(capabilities: hypervisorCapabilities),
      Rv64GuestSystemState.valid(system.words, capabilities: systemCapabilities)
    else { return nil }

    let hgatp = control.words[Rv64HypervisorControlLayout.hgatp]
    guard let mode = rv64GuestTranslationMode(hgatp >> 60), mode != .bare,
      systemCapabilities.guestPhysicalBits
        <= Rv64GuestTranslationGeometry.guestPhysicalBits(mode)
    else { return nil }
    let vmid = UInt16((hgatp >> 44) & 0x3fff)
    guard vmid != 0, allocator.vmidBits == hypervisorCapabilities.vmidBits,
      allocator.owns(vmid),
      control.words[Rv64HypervisorControlLayout.htimedelta]
        == system.words[Rv64GuestSystemStateLayout.htimedelta]
    else { return nil }

    let counterOverflowDelegated = control.words[Rv64HypervisorControlLayout.hideleg]
      & (UInt64(1) << 13) != 0
    guard counterOverflowDelegated == systemCapabilities.counterOverflowDelegated
    else { return nil }

    self.control = control
    self.system = system
    self.mode = mode
    self.vmid = vmid
  }
}
