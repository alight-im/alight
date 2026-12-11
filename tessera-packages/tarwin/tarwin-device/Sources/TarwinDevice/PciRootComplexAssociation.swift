// PCI Express Root Complex Event Collector endpoint association evidence.
// The association capability is read-only topology evidence: it names which
// Root Complex Integrated Endpoint requesters signal PME and error events to
// one collector. Enumeration keeps the exact bitmap and bus-range form so
// routing never rescans a mutable extended-capability chain at interrupt time.

/// Why Root Complex Event Collector endpoint association evidence cannot be
/// trusted. Chain-shape cases mirror the bounded extended-capability walk;
/// capability-shape cases mean the collector's own association bytes are not
/// the architecture's unambiguous evidence.
public enum PciRootComplexAssociationDiscoveryRejection: Error, Equatable, Sendable {
  /// A naturally aligned dword required to find or decode the association
  /// capability did not complete.
  case malformedConfigurationRead
  /// A zero or all-ones capability identifier, malformed next pointer or
  /// other chain byte makes the extended-capability chain untrustworthy.
  case malformedExtendedCapabilityList
  /// The next-pointer chain revisits a capability or exceeds the bounded walk.
  case capabilityListCycle
  /// The association capability is duplicated, truncated, version zero,
  /// carries nonzero reserved bus-number bits or advertises an inverted bus
  /// range. Which endpoints hardware associates would be implementation
  /// evidence rather than architecture, so routing fails closed.
  case malformedAssociationCapability
}

/// The endpoint association of one Root Complex Event Collector, decoded in
/// the enumeration transaction. PCIe extended capability 0x0007 carries a
/// device bitmap for the collector's own bus at offset +4. Capability version
/// 2 adds the Associated Bus Numbers dword at offset +8: bits 15:8 are the
/// next bus and bits 23:16 the last bus, while the all-ones/zero pair means
/// no additional bus range.
public struct PciRootComplexEventCollectorAssociation: Equatable, Sendable {
  /// Bus-number association beyond the collector's own bus.
  public enum AssociatedBuses: Equatable, Sendable {
    /// Capability version one has no Associated Bus Numbers register.
    case capabilityOmitsBusNumbers
    /// Version two or later carries the architected no-additional-buses pair.
    case sameBusOnly
    /// Every bus in this inclusive range is associated. The collector's own
    /// bus remains governed by the bitmap even if it numerically lies in the
    /// range, exactly as the architecture's association rule states.
    case range(next: UInt8, last: UInt8)
  }

  /// Byte offset of the extended-capability header.
  public let capabilityOffset: UInt32
  public let version: UInt8
  /// One bit per device number on the collector's own bus. Function numbers
  /// do not participate: every function of an associated device is associated.
  public let sameBusDeviceBitmap: UInt32
  public let associatedBuses: AssociatedBuses

  public init?(
    capabilityOffset: UInt32, version: UInt8, sameBusDeviceBitmap: UInt32,
    associatedBuses: AssociatedBuses
  ) {
    guard version != 0, version <= 0x0f else { return nil }
    let lastStart: UInt32 = version >= 2 ? 0xff4 : 0xff8
    guard capabilityOffset >= 0x100, capabilityOffset <= lastStart,
      capabilityOffset & 3 == 0
    else { return nil }
    switch associatedBuses {
    case .capabilityOmitsBusNumbers:
      guard version < 2 else { return nil }
    case .sameBusOnly:
      guard version >= 2 else { return nil }
    case .range(let next, let last):
      guard version >= 2, next <= last else { return nil }
    }
    self.capabilityOffset = capabilityOffset
    self.version = version
    self.sameBusDeviceBitmap = sameBusDeviceBitmap
    self.associatedBuses = associatedBuses
  }

  private static func registerLength(version: UInt8) -> UInt32 {
    version >= 2 ? 0x0c : 0x08
  }

  /// Whether `candidateRequester` is associated with the collector whose
  /// requester is `collectorRequester`. Both values are segment-local PCI
  /// requester identifiers in bus/device/function form. Association across
  /// segments is impossible and is rejected by topology composition before
  /// this test is used.
  public func includes(collectorRequester: UInt16, candidateRequester: UInt16) -> Bool {
    let collectorBus = UInt8(truncatingIfNeeded: collectorRequester >> 8)
    let candidateBus = UInt8(truncatingIfNeeded: candidateRequester >> 8)
    if candidateBus == collectorBus {
      let device = UInt8(truncatingIfNeeded: candidateRequester >> 3) & 0x1f
      return sameBusDeviceBitmap & (UInt32(1) << device) != 0
    }
    guard case .range(let next, let last) = associatedBuses else { return false }
    return candidateBus >= next && candidateBus <= last
  }

  /// Scan one already enumeration-owned extended-capability chain for the
  /// collector association capability. The scan is nevertheless fully
  /// bounded and cyclic input is rejected because configuration bytes can
  /// change between enumeration transactions; absence is exact only when the
  /// whole chain is well formed.
  public static func decode(
    read: (UInt32) -> UInt32?
  ) -> Result<PciRootComplexEventCollectorAssociation?, PciRootComplexAssociationDiscoveryRejection> {
    guard let first = read(0x100) else { return .failure(.malformedConfigurationRead) }
    if first == 0 { return .success(nil) }

    var offset: UInt32 = 0x100
    var header = first
    var found: PciRootComplexEventCollectorAssociation?
    // One bit per dword of the 4 KiB configuration space.
    var visited = InlineArray<16, UInt64>(repeating: 0)
    for _ in 0..<64 {
      guard offset >= 0x100, offset <= 0xffc, offset & 3 == 0 else {
        return .failure(.capabilityListCycle)
      }
      let dword = Int(offset >> 2)
      guard visited[dword >> 6] & (1 << UInt64(dword & 63)) == 0 else {
        return .failure(.capabilityListCycle)
      }
      visited[dword >> 6] |= 1 << UInt64(dword & 63)

      let id = UInt16(truncatingIfNeeded: header)
      let next = (header >> 20) & 0xfff
      guard id != 0, id != 0xffff else { return .failure(.malformedExtendedCapabilityList) }
      if let prior = found,
        offset > prior.capabilityOffset,
        offset < prior.capabilityOffset + Self.registerLength(version: prior.version)
      {
        return .failure(.malformedAssociationCapability)
      }
      if id == 0x0007 {
        guard found == nil else { return .failure(.malformedAssociationCapability) }
        let version = UInt8(truncatingIfNeeded: header >> 16) & 0x0f
        guard version != 0, offset <= 0xff8 else {
          return .failure(.malformedAssociationCapability)
        }
        let length = Self.registerLength(version: version)
        // A backward jump can make this association capability cover a
        // header the chain already visited. Capability order is not required
        // to be ascending, so prove the fixed register extent interior free
        // of visited headers rather than trusting the chain shape.
        var interior = offset + 4
        let blockEnd = min(offset + length, 0x1000)
        while interior < blockEnd {
          let interiorDword = Int(interior >> 2)
          if visited[interiorDword >> 6] & (1 << UInt64(interiorDword & 63)) != 0 {
            return .failure(.malformedAssociationCapability)
          }
          interior += 4
        }
        if next != 0, next >= offset + 4, next < offset + length {
          return .failure(.malformedAssociationCapability)
        }
        guard let bitmap = read(offset + 4) else {
          return .failure(.malformedConfigurationRead)
        }
        var buses = AssociatedBuses.capabilityOmitsBusNumbers
        if version >= 2 {
          guard offset <= 0xff4 else { return .failure(.malformedAssociationCapability) }
          guard let busNumbers = read(offset + 8) else {
            return .failure(.malformedConfigurationRead)
          }
          // Bits 7:0 and 31:24 are reserved zero. Bits 15:8 and 23:16 are
          // the inclusive next/last bus numbers; 0xff/0x00 is the architected
          // pair meaning no additional buses rather than an inverted range.
          guard busNumbers & 0xff00_00ff == 0 else {
            return .failure(.malformedAssociationCapability)
          }
          let nextBus = UInt8(truncatingIfNeeded: busNumbers >> 8)
          let lastBus = UInt8(truncatingIfNeeded: busNumbers >> 16)
          if nextBus == 0xff, lastBus == 0x00 {
            buses = .sameBusOnly
          } else {
            guard nextBus <= lastBus else {
              return .failure(.malformedAssociationCapability)
            }
            buses = .range(next: nextBus, last: lastBus)
          }
        }
        guard let association = PciRootComplexEventCollectorAssociation(
          capabilityOffset: offset, version: version,
          sameBusDeviceBitmap: bitmap, associatedBuses: buses)
        else { return .failure(.malformedAssociationCapability) }
        found = association
      }

      if next == 0 { return .success(found) }
      guard next >= 0x100, next <= 0xffc, next & 3 == 0 else {
        return .failure(.malformedExtendedCapabilityList)
      }
      offset = next
      guard let following = read(offset) else { return .failure(.malformedConfigurationRead) }
      guard following != 0 else { return .failure(.malformedExtendedCapabilityList) }
      header = following
    }
    return .failure(.capabilityListCycle)
  }
}
