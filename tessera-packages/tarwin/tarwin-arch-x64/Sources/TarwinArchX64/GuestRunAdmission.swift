/// Cross-state admission evidence for entering one production x64 vCPU.
///
/// The system transfer image, the stage-two publication identity and the
/// translation-identifier lease are deliberately separate formats: the image
/// migrates with the vCPU, the root publication belongs to the virtual
/// machine's memory composition and the lease belongs to one logical CPU's
/// identifier pool. They are not independent at entry. The image must be
/// valid against the machine contract it runs with, the guest-physical width
/// the virtual machine exposes must fit the machine's narrowest implemented
/// physical width, the lease must be the exact current-generation proof of
/// the pool it will enter on, and the vendor of the publication and lease
/// must be one uniform machine-wide hypervisor interface. Intel VMX and AMD
/// SVM execution state never mix in one admission.
///
/// Presenting no stage-two root is not admitted here. Running with nested
/// translation disabled remains useful to diagnostic probes, but a
/// production Tarwin guest requires correctly constructed nested paging
/// rather than an unchecked alias of host physical memory. Integer registers,
/// vector state, interrupt-controller ownership and memory composition
/// remain separate entry inputs. The value is evidence at one instant:
/// composition constructs it under the same serialization that owns
/// identifier lifetime, vCPU state mutation and entry.

/// Whether `cr4` selects five-level guest paging. CR4.LA57 is architectural
/// bit twelve; the fact matters at entry because the machine must implement
/// the mode on every CPU the vCPU can migrate to, not only the CPU that
/// constructed the state.
@_semantics("tarwin.context.any")
private func x64GuestStateSelectsLA57(_ cr4: UInt64) -> Bool {
  cr4 & (1 << 12) != 0
}

/// Whether the machine-wide hardware evidence can preserve every extended
/// component a guest contract offers. The x87/SSE/AVX triple is part of the
/// mandatory x64 closure and needs no optional bit here; the three eager
/// ZMM/opmask components are optional machine state and must exist on every
/// CPU before a capabilities contract may offer them, even if the particular
/// stopped image currently has them disabled in XCR0.
@_semantics("tarwin.context.any")
private func x64MachineAdmitsOfferedExtendedState(
  _ components: UInt64,
  machine: X64ProcessorSetFeatures
) -> Bool {
  if components & 0xe0 != 0 {
    guard machine.machineWideOptionalMachineFeatures?.avx512.xsaveComponents == true
    else { return false }
  }
  return true
}

/// Cross-state admission of one production Intel VMX entry.
///
/// Nil is fail-closed admission evidence; no field is normalized into a
/// nearby valid shape. A machine without one uniform VMX interface, an EPTP
/// outside the narrowest implemented physical width, a VM-exposed width
/// beyond that physical width, guest state selecting five-level paging the
/// machine does not implement on every CPU, or a lease that is not the
/// pool's exact current-generation proof are all refused before any guest
/// instruction can run.
public struct X64VMXGuestRunAdmission: Equatable, Sendable {
  /// System image admitted for this entry.
  public let system: X64GuestSystemState
  /// Exact EPTP admitted for this entry.
  public let eptp: UInt64
  /// Exact current-generation VPID lease admitted for this entry.
  public let lease: X64VPIDAssignment

  @_semantics("tarwin.context.any")
  public init?(
    system: X64GuestSystemState,
    eptp: UInt64,
    lease: X64VPIDAssignment,
    machine: X64ProcessorSetFeatures,
    systemCapabilities: X64GuestSystemCapabilities,
    pool: borrowing X64VPIDPool
  ) {
    guard machine.supportsTarwin, machine.vmxMandatoryOnEveryCPU,
      let widths = machine.machineWideAddressWidths,
      X64GuestSystemState.valid(system.words, capabilities: systemCapabilities),
      x64MachineAdmitsOfferedExtendedState(
        systemCapabilities.extendedStateComponents, machine: machine),
      x64EPTPValid(eptp, physicalBits: widths.physicalAddressBits),
      systemCapabilities.guestPhysicalBits <= widths.physicalAddressBits
    else { return nil }

    // The EPTP's four-level walk length and write-back memory type need no
    // separate machine binding here: `vmxMandatoryOnEveryCPU` is itself the
    // closure that already requires exactly those IA32_VMX_EPT_VPID_CAP bits
    // on every inserted CPU.

    // Guest state and the CR4 contract validating it both bind the machine,
    // not only the CPU that captured the image. Even when the current image
    // has LA57 clear, offering the bit would admit a later migrated image no
    // processor here can execute.
    let cr4 = system.words[X64GuestSystemStateLayout.cr4]
    if x64GuestStateSelectsLA57(cr4)
      || x64GuestStateSelectsLA57(systemCapabilities.cr4Allowed)
    {
      guard machine.admitsMachineWidePagingMode(la57: true) else { return nil }
    }

    // The lease is valid only as the exact current-generation proof of the
    // pool the vCPU enters on. A foreign pool may have chosen the same
    // number in the same generation on another CPU; the owner word is part
    // of the proof for exactly that reason.
    guard lease.vpid != 0, UInt32(lease.vpid) < pool.limit,
      lease.generation == pool.generation, lease.owner == pool.owner
    else { return nil }

    self.system = system
    self.eptp = eptp
    self.lease = lease
  }
}

/// Cross-state admission of one production AMD SVM entry.
///
/// The same fail-closed rule as the VMX form, against the machine-wide SVM
/// interface: the nCR3 root must be a nonzero aligned frame inside the
/// narrowest implemented physical width, and the ASID lease must be the
/// exact current-generation proof of the entering CPU's pool. A lease
/// carrying the generation-wrap all-ASIDs flush obligation is admissible:
/// the first VMRUN consumes that obligation architecturally before guest
/// execution, which is exactly the evidence the pool design requires.
public struct X64SVMGuestRunAdmission: Equatable, Sendable {
  /// System image admitted for this entry.
  public let system: X64GuestSystemState
  /// Exact nCR3 root frame admitted for this entry.
  public let nestedPagingRoot: UInt64
  /// Exact current-generation ASID lease admitted for this entry.
  public let lease: X64SVMASIDAssignment

  @_semantics("tarwin.context.any")
  public init?(
    system: X64GuestSystemState,
    nestedPagingRoot: UInt64,
    lease: X64SVMASIDAssignment,
    machine: X64ProcessorSetFeatures,
    systemCapabilities: X64GuestSystemCapabilities,
    pool: borrowing X64SVMASIDPool
  ) {
    guard machine.supportsTarwin, machine.svmMandatoryOnEveryCPU,
      let widths = machine.machineWideAddressWidths,
      X64GuestSystemState.valid(system.words, capabilities: systemCapabilities),
      x64MachineAdmitsOfferedExtendedState(
        systemCapabilities.extendedStateComponents, machine: machine),
      systemCapabilities.guestPhysicalBits <= widths.physicalAddressBits
    else { return nil }

    // nCR3 names one 4096-byte nested table root frame. Zero is the
    // architectural no-translation shape rather than a production root, and
    // the whole frame must lie inside the narrowest implemented width.
    guard nestedPagingRoot != 0, nestedPagingRoot & 4095 == 0,
      widths.physicalAddressBits < 64,
      nestedPagingRoot >> UInt64(widths.physicalAddressBits) == 0
    else { return nil }
    let physicalLimit = UInt64(1) << UInt64(widths.physicalAddressBits)
    guard nestedPagingRoot <= physicalLimit - 4096 else { return nil }

    let cr4 = system.words[X64GuestSystemStateLayout.cr4]
    if x64GuestStateSelectsLA57(cr4)
      || x64GuestStateSelectsLA57(systemCapabilities.cr4Allowed)
    {
      guard machine.admitsMachineWidePagingMode(la57: true) else { return nil }
    }

    guard lease.asid != 0, lease.asid < pool.count,
      lease.generation == pool.generation, lease.owner == pool.owner
    else { return nil }

    // The pool itself is machine evidence: one constructed for a wider ASID
    // count than this machine implements on every CPU would lease identifiers
    // no CPU here can represent. Admission binds the pool to the machine it
    // enters on rather than trusting the lease's numeric shape alone.
    guard let machineCount = machine.machineWideSVMASIDCount,
      pool.count <= machineCount
    else { return nil }

    self.system = system
    self.nestedPagingRoot = nestedPagingRoot
    self.lease = lease
  }
}
