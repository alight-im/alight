// PCIe L1 PM Substates discovery. The decode is trusted enumeration
// evidence only: it never enables, disables or retimes a link. Those ordered
// transitions belong to the PCI family's serialized power composition.

/// The complete fixed L1 PM Substates register evidence of one function.
/// Capability fields describe the port; control fields are the exact dynamic
/// sample enumeration found. Power composition fences or replaces that sample
/// under serialized configuration access rather than treating it as ongoing
/// ownership.
public struct PciL1SubstateCapabilityFacts: Equatable, Sendable {
  /// Byte offset of the extended capability header.
  public let offset: UInt32
  /// The exact capability, Control 1 and Control 2 dwords after validation.
  /// They are retained because the control state is a sample of mutable
  /// hardware state, while the enable ordering and timing fields have dense
  /// architectural encodings rather than independent byte grants.
  public let capabilityRegister: UInt32
  public let control1Register: UInt32
  public let control2Register: UInt32

  public let pciPmL12Supported: Bool
  public let pciPmL11Supported: Bool
  public let aspmL12Supported: Bool
  public let aspmL11Supported: Bool
  /// Bit 4 of the capability register. When clear the individual substate
  /// support and timing fields are not meaningful link evidence.
  public let l1PmSubstatesSupported: Bool
  public let portCommonModeRestoreMicroseconds: UInt8
  /// The architected two-bit Port T_POWER_ON scale. Encodings 0, 1 and 2
  /// denote 2 µs, 10 µs and 100 µs units; 3 is reserved and rejects decode.
  public let portPowerOnScale: UInt8
  public let portPowerOnValue: UInt8

  public let pciPmL12Enabled: Bool
  public let pciPmL11Enabled: Bool
  public let aspmL12Enabled: Bool
  public let aspmL11Enabled: Bool
  public let programmedCommonModeRestoreMicroseconds: UInt8
  /// The ten-bit LTR_L1.2_THRESHOLD value and its three-bit scale. Scales
  /// 0...5 denote 1 ns times 32^scale units; 6 and 7 are reserved.
  public let ltrThresholdValue: UInt16
  public let ltrThresholdScale: UInt8
  public let programmedPowerOnScale: UInt8
  public let programmedPowerOnValue: UInt8

  /// Decode the fixed register block after the extended-capability header.
  /// Reserved capability/control bits and reserved timing-scale encodings are
  /// malformed evidence. Unsupported-but-enabled bits are preserved as exact
  /// dynamic state: they are not reserved bits, and the power owner must
  /// fence enabled state before reprogramming either end of a link.
  public init?(offset: UInt32, dwords: borrowing InlineArray<4, UInt32>) {
    guard offset >= 0x100, offset <= 0xff0, offset & 3 == 0 else { return nil }

    let capability = dwords[1]
    let control1 = dwords[2]
    let control2 = dwords[3]

    // Capability bits 0...4 are the four substate support bits and the
    // aggregate L1 PM Substates Supported bit, bits 15...8 are
    // Port Common_Mode_Restore_Time, bits 17...16 Port T_POWER_ON Scale and
    // bits 23...19 Port T_POWER_ON Value. Every other bit is reserved.
    guard capability & ~UInt32(0x00fb_ff1f) == 0 else { return nil }
    let feature = capability & 0x10 != 0
    // Individual substate support cannot exist when the architecture's
    // aggregate support bit is clear. Other capability timing fields are
    // preserved exactly but are meaningful only with that aggregate bit.
    guard feature || capability & 0x0f == 0 else { return nil }
    let powerScale = UInt8((capability >> 16) & 0x3)
    guard powerScale != 3 else { return nil }

    // Control 1 owns the four enable bits, Common_Mode_Restore_Time,
    // LTR_L1.2_THRESHOLD Value and Scale. Bits 7...4 and 28...26 are
    // reserved; scales 6 and 7 are reserved encodings.
    guard control1 & ~UInt32(0xe3ff_ff0f) == 0 else { return nil }
    let thresholdScale = UInt8((control1 >> 29) & 0x7)
    guard thresholdScale <= 5 else { return nil }

    // Control 2 owns T_POWER_ON Scale in bits 1...0 and Value in bits
    // 7...3. Bit 2 and every bit above bit 7 are reserved; scale 3 is a
    // reserved encoding.
    guard control2 & ~UInt32(0xfb) == 0 else { return nil }
    let programmedScale = UInt8(control2 & 0x3)
    guard programmedScale != 3 else { return nil }

    self.offset = offset
    capabilityRegister = capability
    control1Register = control1
    control2Register = control2
    pciPmL12Supported = capability & 0x1 != 0
    pciPmL11Supported = capability & 0x2 != 0
    aspmL12Supported = capability & 0x4 != 0
    aspmL11Supported = capability & 0x8 != 0
    l1PmSubstatesSupported = feature
    portCommonModeRestoreMicroseconds = UInt8((capability >> 8) & 0xff)
    portPowerOnScale = powerScale
    portPowerOnValue = UInt8((capability >> 19) & 0x1f)
    pciPmL12Enabled = control1 & 0x1 != 0
    pciPmL11Enabled = control1 & 0x2 != 0
    aspmL12Enabled = control1 & 0x4 != 0
    aspmL11Enabled = control1 & 0x8 != 0
    programmedCommonModeRestoreMicroseconds = UInt8((control1 >> 8) & 0xff)
    ltrThresholdValue = UInt16((control1 >> 16) & 0x3ff)
    ltrThresholdScale = thresholdScale
    programmedPowerOnScale = programmedScale
    programmedPowerOnValue = UInt8((control2 >> 3) & 0x1f)
  }
}

public enum PciL1SubstateDiscoveryRejection: Error, Equatable, Sendable {
  /// A dword the fixed register layout requires did not complete.
  case malformedConfigurationRead
  /// The extended-capability chain itself cannot be trusted.
  case malformedExtendedCapabilityList
  /// The chain revisits a capability or exceeds the architected bound.
  case capabilityListCycle
  /// One function presented L1 PM Substates twice. Which instance controls
  /// the port's link power state would be ambiguous.
  case duplicateCapabilities
  case malformedL1SubstateCapability
}

/// L1 PM Substates discovery of one function. `capability == nil` inside
/// non-nil facts is exact absence on a valid extended-capability chain; a
/// nil result with a rejection is malformed evidence.
public struct PciL1SubstateConfigurationFacts: Equatable, Sendable {
  public let capability: PciL1SubstateCapabilityFacts?

  public init(capability: PciL1SubstateCapabilityFacts?) {
    self.capability = capability
  }

  /// Decode L1 PM Substates from an already validated security-capability
  /// list. The chain is therefore read in the same enumeration pass as the
  /// write-filter locations rather than rediscovered from mutable device
  /// state.
  public static func decode(
    capabilities: PciConfigSecurityCapabilityList,
    read: (UInt32) -> UInt32?
  ) -> Result<PciL1SubstateConfigurationFacts, PciL1SubstateDiscoveryRejection> {
    var l1Substate: PciL1SubstateCapabilityFacts?
    for index in 0..<capabilities.count {
      let capability = capabilities[index]
      guard capability.kind == .l1Substate else { continue }
      guard l1Substate == nil else { return .failure(.duplicateCapabilities) }
      var dwords = InlineArray<4, UInt32>(repeating: 0)
      for dword in 0..<4 {
        guard let word = read(capability.offset + UInt32(dword * 4)) else {
          return .failure(.malformedConfigurationRead)
        }
        dwords[dword] = word
      }
      guard dwords[0] & 0xffff == 0x001e, (dwords[0] >> 16) & 0xf == 1 else {
        return .failure(.malformedL1SubstateCapability)
      }
      guard let facts = PciL1SubstateCapabilityFacts(offset: capability.offset, dwords: dwords)
      else { return .failure(.malformedL1SubstateCapability) }
      l1Substate = facts
    }
    return .success(PciL1SubstateConfigurationFacts(capability: l1Substate))
  }

  /// Walk the extended-capability list and decode L1 PM Substates. Machine
  /// enumeration uses `decode` so the chain is scanned exactly once; this
  /// standalone form serves callers that do not already carry that scan.
  public static func discover(
    read: (UInt32) -> UInt32?
  ) -> Result<PciL1SubstateConfigurationFacts, PciL1SubstateDiscoveryRejection> {
    switch PciConfigWriteFilter.scanSecurityCapabilities(read: { offset, width in
      width == 4 ? read(offset) : nil
    }) {
    case .success(let capabilities):
      return decode(capabilities: capabilities, read: read)
    case .failure(.malformedConfigurationRead):
      return .failure(.malformedConfigurationRead)
    case .failure(.capabilityListCycle):
      return .failure(.capabilityListCycle)
    case .failure(.duplicateCapabilities):
      return .failure(.duplicateCapabilities)
    case .failure(.malformedExtendedCapabilityList):
      return .failure(.malformedExtendedCapabilityList)
    }
  }
}
