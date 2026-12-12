// §23.4 "vGICv3 with ITS, using GICv4.1 direct injection where present".
//
// With GICv4.1 the physical ITS delivers an assigned device's MSI straight
// into the pending table of the vCPU's virtual PE: no exit, no kernel work on
// the interrupt path. This file is the kernel's side of that: deciding when
// the hardware can do it, the vPE identifiers, the ITS commands that mirror
// the guest's own ITS programming onto the physical ITS, and the
// GICR_VPENDBASER values that make a vPE resident while its vCPU runs.
// Where the hardware lacks it, `VGicv3ITS.postInterrupt` remains the path.
//
// Encodings follow the GIC architecture specification (IHI 0069) v4.1.

public typealias ItsCommand = InlineArray<4, UInt64>

/// What the physical GIC offers. Direct injection needs the v4.1 forms: the
/// ITS's VMAPP with a vPE configuration table and the redistributors' vPE
/// identifier addressing. GICv4.0-only hardware is not used for it.
public struct GICv4Capabilities: Equatable {
  public let vpeBits: UInt8
  public let directSGI: Bool
  /// Whether direct configuration-cache invalidation through
  /// GICR_INVLPIR/GICR_INVALLR is available for virtual LPIs. DirectLPIS is
  /// one reporting form; RVPEID is another, and this composition already
  /// requires RVPEID before it offers v4.1 direct injection. GICR_CTLR.IR is
  /// deliberately not accepted as evidence here: it describes only the
  /// physical-LPI subset of direct invalidation.
  public let directLpiInvalidation: Bool

  /// `itsTyper` is GITS_TYPER, `redistributorTyper` the AND-reduction of the
  /// relevant bits over every GICR_TYPER, `vpeBits` the implemented vPE
  /// identifier width (GICD_TYPER2.VID + 1, or 16 when GICD_TYPER2.VIL is 0).
  public init?(itsTyper: UInt64, redistributorTyper: UInt64, vpeBits: UInt8) {
    let itsVirtual = itsTyper & (1 << 1) != 0  // VLPIS
    let itsPhysicalTargets = itsTyper & (1 << 19) != 0  // PTA
    let itsV41 = itsTyper & (1 << 40) != 0  // VMAPP
    let rdVirtual = redistributorTyper & (1 << 1) != 0  // VLPIS
    let rdV41 = redistributorTyper & (1 << 7) != 0  // RVPEID
    // This composition's command encoders carry redistributor base-address
    // targets. A PTA=0 ITS instead expects processor numbers in a narrower
    // field, so offering direct injection there would emit target bytes the
    // silicon cannot interpret as the intended CPU.
    guard itsVirtual && itsPhysicalTargets && itsV41 && rdVirtual && rdV41,
      vpeBits >= 1 && vpeBits <= 16
    else {
      return nil
    }
    self.vpeBits = vpeBits
    directSGI = redistributorTyper & (1 << 26) != 0  // VSGI
    // DirectLPIS or RVPEID.
    directLpiInvalidation = redistributorTyper & ((1 << 3) | (1 << 7)) != 0
  }

  public var vpeLimit: UInt32 { UInt32(1) << UInt32(vpeBits) }
}

/// vPE identifiers for the whole machine: one per vCPU with direct injection.
/// A bitmap over the 16-bit identifier space, so allocation scans at most
/// 1024 words from a rotating hint and release is one bit.
public struct GICv4VpeIDs {
  private var words = InlineArray<1024, UInt64>(repeating: 0)
  private let limit: UInt32
  private var hint: UInt32 = 0
  public private(set) var inUse: UInt32 = 0

  public init(capabilities: GICv4Capabilities) { limit = capabilities.vpeLimit }

  public mutating func allocate() -> UInt16? {
    guard inUse < limit else { return nil }
    let wordCount = (limit + 63) / 64
    var word = hint / 64
    for _ in 0...wordCount {
      let free = ~words[Int(word)]
      if free != 0 {
        let id = word * 64 + UInt32(free.trailingZeroBitCount)
        if id < limit {
          words[Int(word)] |= 1 << UInt64(id & 63)
          inUse += 1
          hint = id + 1 < limit ? id + 1 : 0
          return UInt16(id)
        }
      }
      word = word + 1 < wordCount ? word + 1 : 0
    }
    return nil
  }

  /// Whether `id` is currently allocated. Registry-style owners use this as
  /// a preflight so a multi-resource release either starts from coherent
  /// state or refuses before any bit is cleared.
  public func isAllocated(_ id: UInt16) -> Bool {
    guard UInt32(id) < limit else { return false }
    return (words[Int(id / 64)] & (UInt64(1) << UInt64(id & 63))) != 0
  }

  public mutating func release(_ id: UInt16) -> Bool {
    let bit = UInt64(1) << UInt64(id & 63)
    guard UInt32(id) < limit, words[Int(id / 64)] & bit != 0 else { return false }
    words[Int(id / 64)] &= ~bit
    inUse -= 1
    return true
  }
}

/// The physical ITS commands of direct injection.
public enum GICv4Command {
  /// "No doorbell": v4.1 uses the vPE's default doorbell, not one per vLPI.
  public static let noDoorbell: UInt32 = 1023

  /// Architectural LPIs occupy the twenty-four-bit INTID space from 8192.
  /// Higher UInt32 values are reserved INTID encodings, never doorbells or
  /// vLPI numbers the physical ITS can be commanded to use.
  static func isArchitecturalLpi(_ id: UInt32) -> Bool { id >= 8192 && id <= 0x00ff_ffff }

  private static func command(_ opcode: UInt64) -> ItsCommand { [opcode, 0, 0, 0] }

  /// Map a vPE: its pending table, its configuration table, the
  /// redistributor it starts on and its default doorbell LPI. `tableBits`
  /// is the vLPI INTID width both tables cover.
  public static func mapVpe(
    vpe: UInt16, redistributor: UInt64, pendingTable: UInt64, configurationTable: UInt64,
    tableBits: UInt8, doorbell: UInt32, pendingTableZeroed: Bool
  ) -> ItsCommand? {
    guard pendingTable & 0xffff == 0, configurationTable & 0xffff == 0,
      redistributor & 0xffff == 0, pendingTable >> 52 == 0, configurationTable >> 52 == 0,
      redistributor >> 52 == 0, tableBits >= 14 && tableBits <= 32, isArchitecturalLpi(doorbell)
    else { return nil }
    var c = command(0x29)
    c[0] |= configurationTable | 1 << 8 | (pendingTableZeroed ? 1 << 9 : 0)
    c[1] = UInt64(vpe) << 32 | UInt64(doorbell)
    c[2] = 1 << 63 | redistributor
    c[3] = pendingTable | UInt64(tableBits - 1)
    return c
  }

  /// Unmap a vPE. `last` says no other ITS still maps it, so bit eight is
  /// the architectural final-deallocation transition and the redistributor
  /// may drop its tables. Unmapping only one sharing ITS leaves that bit clear.
  public static func unmapVpe(vpe: UInt16, last: Bool) -> ItsCommand {
    var c = command(0x29)
    c[0] |= last ? 1 << 8 : 0
    c[1] = UInt64(vpe) << 32
    return c
  }

  /// Route a physical (device, event) to a vLPI of a vPE.
  public static func mapInterrupt(device: UInt32, event: UInt32, vpe: UInt16, intid: UInt32)
    -> ItsCommand?
  {
    guard isArchitecturalLpi(intid) else { return nil }
    var c = command(0x2a)
    c[0] |= UInt64(device) << 32
    c[1] = UInt64(vpe) << 32 | UInt64(event)
    c[2] = UInt64(noDoorbell) << 32 | UInt64(intid)
    return c
  }

  /// Retarget a mapped (device, event) to another vPE.
  public static func moveInterrupt(device: UInt32, event: UInt32, vpe: UInt16) -> ItsCommand {
    var c = command(0x21)
    c[0] |= UInt64(device) << 32
    c[1] = UInt64(vpe) << 32 | UInt64(event)
    // Bit zero is the doorbell-field-valid bit. In the v4.1 form the field
    // itself is the architectural no-doorbell selector, but it must still be
    // marked present; a zero bit instead describes an absent doorbell operand.
    c[2] = UInt64(noDoorbell) << 32 | 1
    return c
  }

  /// Invalidate the physical route of one assigned-device event. GICv4.1
  /// has no separate VINV opcode: the physical operation is the architectural
  /// INV command for the physical (device, event), with completion ordered
  /// against the target vPE by the VSYNC the coordinator appends. Device and
  /// event width validation remains machine assignment evidence rather than
  /// something this fixed packet encoder can infer.
  public static func invalidateInterrupt(device: UInt32, event: UInt32) -> ItsCommand {
    var c = command(0x0c)
    c[0] |= UInt64(device) << 32
    c[1] = UInt64(event)
    return c
  }

  /// Remove a (device, event) mapping and its pending state.
  public static func discard(device: UInt32, event: UInt32) -> ItsCommand {
    var c = command(0x0f)
    c[0] |= UInt64(device) << 32
    c[1] = UInt64(event)
    return c
  }

  /// The vPE's thread moved to another physical CPU.
  public static func moveVpe(
    vpe: UInt16, redistributor: UInt64, sequence: UInt16, itsList: UInt16, doorbell: UInt32
  ) -> ItsCommand? {
    guard redistributor & 0xffff == 0, redistributor >> 52 == 0, isArchitecturalLpi(doorbell) else {
      return nil
    }
    var c = command(0x22)
    c[0] |= UInt64(sequence) << 32
    c[1] = UInt64(vpe) << 32 | UInt64(itsList)
    c[2] = 1 << 63 | redistributor
    c[3] = UInt64(doorbell)
    return c
  }

  /// Reload every cached vLPI configuration of a vPE.
  public static func invalidateAll(vpe: UInt16) -> ItsCommand {
    var c = command(0x2d)
    c[1] = UInt64(vpe) << 32
    return c
  }

  /// Wait until earlier commands for this vPE have taken effect.
  public static func sync(vpe: UInt16) -> ItsCommand {
    var c = command(0x25)
    c[1] = UInt64(vpe) << 32
    return c
  }

  /// GICR_INVLPIR value reloading one vLPI's configuration after the guest
  /// changed its priority or enable in its own property table.
  public static func invalidateRegister(vpe: UInt16, intid: UInt32) -> UInt64? {
    guard isArchitecturalLpi(intid) else { return nil }
    return 1 << 63 | UInt64(vpe) << 32 | UInt64(intid)
  }

  /// GICR_INVALLR value reloading every cached vLPI configuration of one
  /// vPE. The register form is the redistributor-scoped counterpart of the
  /// VINVALL ITS command: V selects virtual invalidation and bits [47:32]
  /// carry the vPE identifier, with no interrupt operand in bits [31:0].
  public static func invalidateAllRegister(vpe: UInt16) -> UInt64 {
    1 << 63 | UInt64(vpe) << 32
  }
}

/// Where one vCPU's vPE is made resident for a run. The physical CPU and
/// redistributor belong together; `itsList` is the bitmap of physical ITS
/// blocks whose vPE caches must observe a VMOVP, exactly as encoded in that
/// command. Virtual group enables are deliberately absent: they are live
/// guest-controlled vGIC state and the run path reads them from the
/// serialized controller at entry rather than accepting a stale copy here.
public struct GICv4VpeTarget: Equatable, Sendable {
  public let cpu: UInt32
  public let redistributor: UInt64
  public let itsList: UInt16

  public init(cpu: UInt32, redistributor: UInt64, itsList: UInt16) {
    self.cpu = cpu
    self.redistributor = redistributor
    self.itsList = itsList
  }
}

/// One vCPU's virtual PE: resident on a redistributor exactly while its vCPU
/// runs there, so vLPIs go to the guest without an exit. While it is not
/// resident a pending vLPI raises the default doorbell, which wakes the vCPU.
public struct GICv4Vpe {
  public enum Residency: Equatable { case unmapped, parked, resident(cpu: UInt32) }

  public let id: UInt16
  public let doorbell: UInt32
  public private(set) var residency: Residency = .unmapped
  public private(set) var cpu: UInt32 = 0
  /// vLPIs were pending when the vPE last left its CPU or its doorbell fired.
  public private(set) var pendingWhileParked = false
  private var sequence: UInt16 = 0

  public init(id: UInt16, doorbell: UInt32) {
    self.id = id
    self.doorbell = doorbell
  }

  /// The vPE was mapped (VMAPP issued and synced) on `cpu`'s redistributor.
  public mutating func mapped(cpu: UInt32) -> Bool {
    guard residency == .unmapped else { return false }
    self.cpu = cpu
    residency = .parked
    return true
  }

  public mutating func unmapped() -> Bool {
    guard residency == .parked else { return false }
    residency = .unmapped
    pendingWhileParked = false
    return true
  }

  /// The vCPU is about to enter the guest on `cpu`. When the thread migrated
  /// since the vPE last ran, `move` must issue the returned VMOVP (and its
  /// sync) first. Returns the GICR_VPENDBASER value making the vPE resident,
  /// or nil when it is unmapped, already resident or the move failed.
  public mutating func load(
    cpu target: UInt32, redistributor: UInt64, itsList: UInt16, group0: Bool, group1: Bool,
    move: (ItsCommand) -> Bool
  ) -> UInt64? {
    guard residency == .parked else { return nil }
    if target != cpu {
      sequence &+= 1
      guard
        let command = GICv4Command.moveVpe(
          vpe: id, redistributor: redistributor, sequence: sequence, itsList: itsList,
          doorbell: doorbell), move(command)
      else { return nil }
      cpu = target
    }
    residency = .resident(cpu: target)
    pendingWhileParked = false
    // Valid, the group enables, and the vPE to schedule.
    return 1 << 63 | (group0 ? 1 << 59 : 0) | (group1 ? 1 << 58 : 0) | UInt64(id)
  }

  /// The control-only non-resident GICR_VPENDBASER value used when no live
  /// resident fields need preservation (notably initial table teardown). A
  /// blocked vCPU requests its default doorbell through bit 62. A runnable
  /// preempted vCPU instead writes the architecture's pending-last/no-
  /// doorbell parking state through bit 61; passing zero could strand a
  /// wake-producing interrupt.
  public static func nonResidentValue(requestDoorbell: Bool) -> UInt64 {
    UInt64(1) << (requestDoorbell ? 62 : 61)
  }

  /// Form the live non-resident transition from a clean resident
  /// GICR_VPENDBASER sample. The architecture requires read-modify-write
  /// polarity: Valid clears while the resident vPE/group fields are
  /// preserved; blocking selects Doorbell and clears PendingLast, while a
  /// runnable preemption selects PendingLast and clears Doorbell. Nil means
  /// the sample is not valid or is still dirty, so no safe deschedule write
  /// exists.
  public static func putTransition(currentReadback: UInt64, blocking: Bool) -> UInt64? {
    let valid = UInt64(1) << 63
    let dirty = UInt64(1) << 60
    let pendingLast = UInt64(1) << 61
    let doorbell = UInt64(1) << 62
    guard currentReadback & valid != 0, currentReadback & dirty == 0 else { return nil }
    var value = currentReadback & ~valid
    if blocking {
      value &= ~pendingLast
      value |= doorbell
    } else {
      value &= ~doorbell
      value |= pendingLast
    }
    return value
  }

  /// The vCPU left the guest. `readback` is GICR_VPENDBASER once its Dirty
  /// bit (60) has cleared. Nil means Dirty is still set or the readback is
  /// not a non-resident sample for this vPE; the caller treats the former as
  /// incomplete quiescence and the latter as consistency failure. Returns
  /// whether vLPIs are pending, in which case a blocking vCPU must not block.
  public mutating func put(readback: UInt64) -> Bool? {
    guard case .resident = residency else { return nil }
    guard readback & (UInt64(1) << 63) == 0,
      readback & (UInt64(1) << 60) == 0,
      readback & 0xffff == UInt64(id)
    else { return nil }
    residency = .parked
    pendingWhileParked = readback & (UInt64(1) << 61) != 0
    return pendingWhileParked
  }

  /// The default doorbell LPI fired. True when the vCPU must be woken; a
  /// doorbell racing the vPE becoming resident again is spurious.
  public mutating func doorbellFired() -> Bool {
    guard residency == .parked else { return false }
    pendingWhileParked = true
    return true
  }
}

/// How one guest ITS route of an assigned device is delivered.
public enum GICv4Route: Equatable {
  /// Mirror onto the physical ITS: the hardware injects.
  case direct
  /// Deliver through `VGicv3ITS.postInterrupt` from the kernel's physical
  /// interrupt path.
  case software
}

/// Direct injection is used for a route only when the hardware has GICv4.1,
/// the route's source is a physical device assigned to this machine, the
/// target vCPU has a mapped vPE and the guest's INTID is an architectural
/// LPI that fits the vPE's tables.
public func gicv4Route(
  capabilities: GICv4Capabilities?, assignedDevice: Bool, vpeMapped: Bool,
  translation: VGicItsTranslation, tableBits: UInt8
) -> GICv4Route {
  guard capabilities != nil, assignedDevice, vpeMapped, tableBits >= 14 && tableBits <= 32,
    GICv4Command.isArchitecturalLpi(translation.intid),
    UInt64(translation.intid) < UInt64(1) << UInt64(tableBits)
  else { return .software }
  return .direct
}
