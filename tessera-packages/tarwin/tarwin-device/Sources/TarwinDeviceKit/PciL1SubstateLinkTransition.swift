import TarwinDevice

// PCI-family composition of L1 PM Substates enablement (DeviceKit.md
// section 10.1). The kernel register machine owns the child/parent write
// ordering; this adapter supplies the production feature-intersection and
// timing calculation as its exact input. Device-class power policy and the
// acceptable-latency decision choose the feature selection before this
// object is constructed; the selection is then revalidated here against the
// same trusted facts and shared timing evidence.

/// The concrete substates power policy chose for one link. Bit positions in
/// `controlMask` are the Control 1 architecture positions: bit 0 PCI-PM
/// L1.2, bit 1 PCI-PM L1.1, bit 2 ASPM L1.2 and bit 3 ASPM L1.1.
public struct PciL1SubstateFeatureSelection: Equatable, Sendable {
  public let pciPmL11: Bool
  public let pciPmL12: Bool
  public let aspmL11: Bool
  public let aspmL12: Bool

  public init?(
    pciPmL11: Bool = false, pciPmL12: Bool = false,
    aspmL11: Bool = false, aspmL12: Bool = false
  ) {
    guard pciPmL11 || pciPmL12 || aspmL11 || aspmL12 else { return nil }
    self.pciPmL11 = pciPmL11
    self.pciPmL12 = pciPmL12
    self.aspmL11 = aspmL11
    self.aspmL12 = aspmL12
  }

  public var controlMask: UInt8 {
    var mask: UInt8 = 0
    if pciPmL12 { mask |= 0x1 }
    if pciPmL11 { mask |= 0x2 }
    if aspmL12 { mask |= 0x4 }
    if aspmL11 { mask |= 0x8 }
    return mask
  }

  public var includesL12: Bool { pciPmL12 || aspmL12 }
}

/// One serialized L1 PM Substates transition for one PCIe link. The support
/// intersection is recomputed from the same trusted enumeration facts used
/// to locate the registers. A selection outside that intersection is not
/// constructible; so is an L1.2 selection for which the production timing
/// calculation has no shared program. The register machine receives only
/// exact architecture encodings, never caller-restated timing fields.
public struct PciL1SubstateLinkTransition<Access: PciL1SubstateLinkConfigAccess & ~Copyable>: ~Copyable {
  public var programmer: PciL1SubstateLinkProgrammer<Access>
  public let support: PciL1SubstateLinkSupport
  public let selection: PciL1SubstateFeatureSelection

  public init?(
    access: consuming Access,
    upstreamFacts: PciL1SubstateConfigurationFacts,
    downstreamFacts: PciL1SubstateConfigurationFacts,
    downstreamLtrPath: Bool,
    selection: PciL1SubstateFeatureSelection
  ) {
    let support = pciL1SubstateLinkSupport(
      upstream: upstreamFacts, downstream: downstreamFacts,
      downstreamLtrPath: downstreamLtrPath)
    guard (!selection.pciPmL11 || support.pciPmL11),
      (!selection.pciPmL12 || support.pciPmL12),
      (!selection.aspmL11 || support.aspmL11),
      (!selection.aspmL12 || support.aspmL12)
    else { return nil }

    var control1Timing: UInt32 = 0
    var control2: UInt32 = 0
    if selection.includesL12 {
      guard let timing = support.timing else { return nil }
      control1Timing = timing.control1
      control2 = timing.control2
    }
    guard let program = PciL1SubstateRegisterProgram(
      enableMask: selection.controlMask,
      control1Timing: control1Timing,
      control2: control2),
      let programmer = PciL1SubstateLinkProgrammer(
        access: access,
        upstreamFacts: upstreamFacts,
        downstreamFacts: downstreamFacts,
        program: program)
    else { return nil }

    self.programmer = programmer
    self.support = support
    self.selection = selection
  }

  public var inProgress: Bool { programmer.inProgress }

  /// Continue the exact register enable operation. The composition must
  /// already have decided that L0s/L1 entry policy permits the selected
  /// substates; this method owns only the L1-substate capability ordering.
  public mutating func enable() -> DeviceControlCompletion {
    programmer.enable()
  }

  /// Continue exact substate teardown. The composition owns any separate
  /// Link Control ASPM state transition and latency-policy recalculation.
  public mutating func disable() -> DeviceControlCompletion {
    programmer.disable()
  }
}
