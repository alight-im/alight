// PCIe Single Root I/O Virtualization discovery. The decode is trusted
// enumeration evidence only: it never writes NumVFs, VF Enable, VF Memory
// Space Enable or the VF BARs, because those transitions belong to the PCI
// family's serialized SR-IOV composition.

/// The six raw VF BAR dwords of one SR-IOV capability. They are preserved
/// exactly rather than interpreted as assigned apertures: sizing and upstream
/// resource assignment are trusted enumeration/composition inputs, and raw
/// writes to these registers remain mediated until VF Memory Space Enable is
/// owned by the PCI family.
public struct PciSriovBarFacts: Equatable, Sendable {
  public let bar0: UInt32
  public let bar1: UInt32
  public let bar2: UInt32
  public let bar3: UInt32
  public let bar4: UInt32
  public let bar5: UInt32

  public init(
    bar0: UInt32, bar1: UInt32, bar2: UInt32,
    bar3: UInt32, bar4: UInt32, bar5: UInt32
  ) {
    self.bar0 = bar0
    self.bar1 = bar1
    self.bar2 = bar2
    self.bar3 = bar3
    self.bar4 = bar4
    self.bar5 = bar5
  }

  public subscript(index: Int) -> UInt32 {
    switch index {
    case 0: bar0
    case 1: bar1
    case 2: bar2
    case 3: bar3
    case 4: bar4
    case 5: bar5
    default: 0
    }
  }

  /// Decode the architected memory BAR shape of the six raw dwords, or nil
  /// when a low VF BAR claims I/O space, uses a reserved memory-type encoding,
  /// or starts a 64-bit BAR in the final slot. The upper dword of a 64-bit BAR
  /// carries address bits only and is reported in `highDwordMask`, never
  /// interpreted as another BAR header. An all-zero dword is indistinguishable
  /// from an unimplemented 32-bit memory BAR until sizing; `memoryMask` means
  /// memory-decodable register shape, not proof that the BAR is implemented or
  /// assigned.
  public var layout: PciSriovBarLayout? {
    PciSriovBarLayout(bars: self)
  }
}

/// The fixed VF BAR memory-shape evidence of one SR-IOV capability. Masks use
/// bit n for VF BAR n. `memoryMask` and `wideMask` mark only the low dword of
/// each memory BAR; `highDwordMask` marks indices consumed as upper address
/// dwords and therefore having no independent type or prefetchable bit.
public struct PciSriovBarLayout: Equatable, Sendable {
  public let memoryMask: UInt8
  public let wideMask: UInt8
  public let prefetchableMask: UInt8
  public let highDwordMask: UInt8

  public init?(bars: PciSriovBarFacts) {
    var memory: UInt8 = 0
    var wide: UInt8 = 0
    var prefetchable: UInt8 = 0
    var highDword: UInt8 = 0
    var index = 0
    while index < 6 {
      let raw = bars[index]
      // VF BARs are memory BARs. Type encodings 01 and 11 are reserved, as
      // they are for ordinary memory BARs.
      guard raw & 1 == 0 else { return nil }
      let type = (raw >> 1) & 3
      guard type != 1, type != 3 else { return nil }
      let bit = UInt8(1) << UInt8(index)
      memory |= bit
      if raw & 8 != 0 { prefetchable |= bit }
      if type == 2 {
        guard index < 5 else { return nil }
        wide |= bit
        highDword |= UInt8(1) << UInt8(index + 1)
        index += 2
      } else {
        index += 1
      }
    }
    self.memoryMask = memory
    self.wideMask = wide
    self.prefetchableMask = prefetchable
    self.highDwordMask = highDword
  }

  public func memory(barIndex: UInt8) -> Bool {
    barIndex < 6 && memoryMask & (UInt8(1) << barIndex) != 0
  }

  public func wide(barIndex: UInt8) -> Bool {
    barIndex < 6 && wideMask & (UInt8(1) << barIndex) != 0
  }

  public func prefetchable(barIndex: UInt8) -> Bool {
    barIndex < 6 && prefetchableMask & (UInt8(1) << barIndex) != 0
  }

  public func highDword(barIndex: UInt8) -> Bool {
    barIndex < 6 && highDwordMask & (UInt8(1) << barIndex) != 0
  }
}

/// The complete fixed SR-IOV register evidence of one physical function.
/// Geometry fields that PCIe permits to change with NumVFs are retained as
/// the exact enumeration sample; enablement validation rereads them after
/// writing NumVFs rather than treating this sample as immutable truth.
public struct PciSriovCapabilityFacts: Equatable, Sendable {
  /// Byte offset of the extended capability header.
  public let offset: UInt32
  public let migrationCapable: Bool
  public let ariCapableHierarchyPreserved: Bool
  /// The architected eleven-bit VF Migration Interrupt Message Number field.
  public let migrationInterruptMessage: UInt16
  public let vfEnabled: Bool
  public let vfMigrationEnabled: Bool
  public let vfMigrationInterruptEnabled: Bool
  public let vfMemorySpaceEnabled: Bool
  public let ariCapableHierarchyEnabled: Bool
  public let vfMigrationStatus: Bool
  public let initialVFs: UInt16
  public let totalVFs: UInt16
  public let numVFs: UInt16
  /// The bus-local device/function number whose removal or reset also affects
  /// this physical function's VFs.
  public let functionDependencyLink: UInt8
  public let firstVFOffset: UInt16
  public let vfStride: UInt16
  public let vfDeviceID: UInt16
  /// Supported page-size bits. Bit n names a page of 2^(n + 12) bytes.
  public let supportedPageSizes: UInt32
  /// The one-hot system page-size selection, zero when firmware has not
  /// programmed one. Enablement requires a supported nonzero selection.
  public let systemPageSize: UInt32
  public let vfBars: PciSriovBarFacts
  /// Raw VF Migration State Array dword: bits 2...0 are its BAR indicator and
  /// the upper bits its BAR-relative byte offset.
  public let migrationStateArray: UInt32

  /// Decode the fixed register block after the extended-capability header.
  /// Reserved control/status bits and contradictory enablement of unsupported
  /// migration controls are malformed evidence. Dynamic state is not
  /// cleared or adopted: composition must fence an enabled feature before it
  /// owns the capability.
  public init?(offset: UInt32, dwords: borrowing InlineArray<16, UInt32>) {
    guard offset >= 0x100, offset <= 0xfc0, offset & 3 == 0 else { return nil }

    let capability = dwords[1]
    let controlStatus = dwords[2]
    let initialTotal = dwords[3]
    let numbersLink = dwords[4]
    let offsetStride = dwords[5]
    let deviceIDRsvd = dwords[6]
    let supportedPages = dwords[7]
    let systemPages = dwords[8]

    // Bits 2...20 of the capabilities dword are reserved. Bit 0 is migration,
    // bit 1 ARI hierarchy preservation, and bits 21...31 the migration
    // interrupt message number.
    guard capability & ~0xffe0_0003 == 0 else { return nil }
    let control = UInt16(truncatingIfNeeded: controlStatus)
    let status = UInt16(truncatingIfNeeded: controlStatus >> 16)
    guard control & ~0x001f == 0, status & ~0x0001 == 0 else { return nil }

    let migration = capability & 1 != 0
    let ariPreserved = capability & 2 != 0
    let migrationEnabled = control & 0x0002 != 0
    let migrationInterruptEnabled = control & 0x0004 != 0
    let ariEnabled = control & 0x0010 != 0
    // ARI Capable Hierarchy Preserved is persistence evidence, not permission
    // for the control bit: composition may need the control on an ARI hierarchy
    // even when the device does not preserve it across a power transition.
    guard migration || (!migrationEnabled && !migrationInterruptEnabled && status & 1 == 0)
    else { return nil }

    let initial = UInt16(truncatingIfNeeded: initialTotal)
    let total = UInt16(truncatingIfNeeded: initialTotal >> 16)
    let number = UInt16(truncatingIfNeeded: numbersLink)
    let link = UInt16(truncatingIfNeeded: numbersLink >> 16)
    guard total != 0, initial <= total, migration || initial == total,
      number <= total, link <= 0xff
    else { return nil }

    let firstOffset = UInt16(truncatingIfNeeded: offsetStride)
    let stride = UInt16(truncatingIfNeeded: offsetStride >> 16)
    // First VF Offset and VF Stride are dynamic geometry samples here, not
    // admission proof: PCIe permits them to depend on NumVFs and the ARI
    // hierarchy control. `pciSriovEnablement` validates the exact reread
    // values for the VF count being enabled.
    // The high half of the dword at +0x18 is VF Device ID; its low half is
    // reserved.
    guard deviceIDRsvd & 0xffff == 0 else { return nil }

    guard supportedPages != 0 else { return nil }
    if systemPages != 0 {
      guard systemPages & (systemPages - 1) == 0,
        systemPages & ~supportedPages == 0
      else { return nil }
    }
    let vfEnabled = control & 0x0001 != 0
    if vfEnabled {
      guard number != 0, systemPages != 0 else { return nil }
    }

    let migrationArray = dwords[15]
    guard migration || migrationArray == 0 else { return nil }
    // BAR indicators six and seven are reserved encodings.
    if migrationArray != 0 {
      guard (migrationArray & 7) < 6 else { return nil }
    }

    self.offset = offset
    self.migrationCapable = migration
    self.ariCapableHierarchyPreserved = ariPreserved
    self.migrationInterruptMessage = UInt16(truncatingIfNeeded: capability >> 21)
    self.vfEnabled = vfEnabled
    self.vfMigrationEnabled = migrationEnabled
    self.vfMigrationInterruptEnabled = migrationInterruptEnabled
    self.vfMemorySpaceEnabled = control & 0x0008 != 0
    self.ariCapableHierarchyEnabled = ariEnabled
    self.vfMigrationStatus = status & 1 != 0
    self.initialVFs = initial
    self.totalVFs = total
    self.numVFs = number
    self.functionDependencyLink = UInt8(truncatingIfNeeded: link)
    self.firstVFOffset = firstOffset
    self.vfStride = stride
    self.vfDeviceID = UInt16(truncatingIfNeeded: deviceIDRsvd >> 16)
    self.supportedPageSizes = supportedPages
    self.systemPageSize = systemPages
    let vfBars = PciSriovBarFacts(
      bar0: dwords[9], bar1: dwords[10], bar2: dwords[11],
      bar3: dwords[12], bar4: dwords[13], bar5: dwords[14])
    // The BAR memory-type bits are architected shape, not mutable aperture
    // bytes. A reserved encoding makes the whole capability untrustworthy.
    guard vfBars.layout != nil else { return nil }
    self.vfBars = vfBars
    self.migrationStateArray = migrationArray
  }
}

public enum PciSriovDiscoveryRejection: Error, Equatable, Sendable {
  /// A dword the fixed register layout requires did not complete.
  case malformedConfigurationRead
  /// The extended-capability chain itself cannot be trusted.
  case malformedExtendedCapabilityList
  /// The chain revisits a capability or exceeds the architected bound.
  case capabilityListCycle
  /// One function presented SR-IOV twice. Which instance controls its VFs
  /// would be ambiguous, so the evidence is unusable.
  case duplicateCapabilities
  case malformedSriovCapability
}

/// SR-IOV discovery of one function. `capability == nil` inside non-nil
/// facts is exact absence on a valid extended-capability chain; a nil result
/// with a rejection is malformed evidence.
public struct PciSriovConfigurationFacts: Equatable, Sendable {
  public let capability: PciSriovCapabilityFacts?

  public init(capability: PciSriovCapabilityFacts?) {
    self.capability = capability
  }

  /// Decode SR-IOV from an already validated security-capability list. The
  /// chain is therefore read in the same enumeration pass as the write-filter
  /// locations rather than rediscovered from mutable device state.
  public static func decode(
    capabilities: PciConfigSecurityCapabilityList,
    read: (UInt32) -> UInt32?
  ) -> Result<PciSriovConfigurationFacts, PciSriovDiscoveryRejection> {
    var sriov: PciSriovCapabilityFacts?
    for index in 0..<capabilities.count {
      let capability = capabilities[index]
      guard capability.kind == .sriov else { continue }
      guard sriov == nil else { return .failure(.duplicateCapabilities) }
      var dwords = InlineArray<16, UInt32>(repeating: 0)
      for dword in 0..<16 {
        guard let word = read(capability.offset + UInt32(dword * 4)) else {
          return .failure(.malformedConfigurationRead)
        }
        dwords[dword] = word
      }
      guard dwords[0] & 0xffff == 0x0010, (dwords[0] >> 16) & 0xf == 1 else {
        return .failure(.malformedSriovCapability)
      }
      guard let facts = PciSriovCapabilityFacts(offset: capability.offset, dwords: dwords)
      else { return .failure(.malformedSriovCapability) }
      sriov = facts
    }
    return .success(PciSriovConfigurationFacts(capability: sriov))
  }

  /// Walk the extended-capability list and decode SR-IOV. Machine
  /// enumeration uses `decode` so the chain is scanned exactly once; this
  /// standalone form serves callers that do not already carry that scan.
  public static func discover(
    read: (UInt32) -> UInt32?
  ) -> Result<PciSriovConfigurationFacts, PciSriovDiscoveryRejection> {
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
