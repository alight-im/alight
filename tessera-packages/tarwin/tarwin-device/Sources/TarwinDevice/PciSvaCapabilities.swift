// Discovery of the PCIe capabilities shared virtual addressing uses
// (DeviceKit.md section 10.1, Tarwin.md section 13.12). Enumeration owns
// this decoding: a driver bitmap is never evidence that ATS, PRI or PASID
// exists. The values here are the exact static capabilities and the exact
// control/status state the function presented when enumerated, so the PCI
// family can refuse a firmware-enabled function instead of assuming ownership
// of a feature already in use.

/// The Address Translation Services capability of one function. The control
/// state is discovery evidence, not permission to use the capability.
public struct PciAtsCapabilityFacts: Equatable, Sendable {
  /// Byte offset of the extended capability header.
  public let offset: UInt32
  /// Outstanding invalidate requests the function accepts, in 1...32. The
  /// architecture encodes 32 as zero.
  public let invalidateQueueDepth: UInt8
  /// Untranslated requests are always aligned to the translation unit.
  public let pageAlignedRequests: Bool
  /// ATS Enable as read at enumeration.
  public let enabled: Bool
  /// The shift of the Smallest Translation Unit field as read at
  /// enumeration. The architected minimum is 12 (4 KiB).
  public let smallestTranslationUnitShift: UInt8

  /// Decode the dword at offset + 4: the capability word in its low half and
  /// the control word in its high half. Reserved bits must be zero; treating
  /// them as meaningful would let a device change the isolation protocol
  /// underneath the kernel.
  public init?(offset: UInt32, capabilityControl: UInt32) {
    guard offset >= 0x100, offset <= 0xff8, offset & 3 == 0 else { return nil }
    let capability = UInt16(truncatingIfNeeded: capabilityControl)
    let control = UInt16(truncatingIfNeeded: capabilityControl >> 16)
    guard capability & ~0x003f == 0, control & ~0x801f == 0 else { return nil }
    let encodedDepth = capability & 0x001f
    self.offset = offset
    invalidateQueueDepth = UInt8(encodedDepth == 0 ? 32 : encodedDepth)
    pageAlignedRequests = capability & 0x0020 != 0
    enabled = control & 0x8000 != 0
    smallestTranslationUnitShift = UInt8(12 + (control & 0x001f))
  }
}

/// The Page Request Interface capability of one function. Dynamic status bits
/// are retained exactly: a firmware-left response failure or a not-stopped
/// page-request group is evidence for the fencing policy, never something
/// discovery may clear as a side effect.
public struct PciPriCapabilityFacts: Equatable, Sendable {
  /// Byte offset of the extended capability header.
  public let offset: UInt32
  /// Maximum outstanding page requests the function supports.
  public let outstandingPageRequestCapacity: UInt32
  /// Outstanding page requests allocated when enumerated.
  public let allocatedOutstandingPageRequests: UInt32
  public let enabled: Bool
  /// The control reset bit as read. It is retained as evidence only;
  /// discovery never initiates a reset.
  public let resetRequested: Bool
  public let responseFailure: Bool
  public let unexpectedPageRequestGroupIndex: Bool
  /// PRI Stopped: no page-request group operation is in flight.
  public let stopped: Bool
  /// Page Request Group responses must carry a PASID.
  public let responsePasidRequired: Bool

  /// Decode the register block. A PRI capability occupies sixteen bytes, so
  /// it cannot begin inside the last dword-pair of configuration space. A
  /// zero capacity is represented exactly even though it cannot service SVA;
  /// only contradictory allocation state is malformed.
  public init?(
    offset: UInt32, controlStatus: UInt32, maximumOutstanding: UInt32,
    allocatedOutstanding: UInt32
  ) {
    guard offset >= 0x100, offset <= 0xff0, offset & 3 == 0 else { return nil }
    let control = UInt16(truncatingIfNeeded: controlStatus)
    let status = UInt16(truncatingIfNeeded: controlStatus >> 16)
    // Control bits: Enable and Reset. Status bits: Response Failure,
    // Unexpected PRG Index, PRI Stopped and PRG Response PASID Required.
    guard control & ~0x0003 == 0, status & ~0x8103 == 0 else { return nil }
    guard allocatedOutstanding <= maximumOutstanding else { return nil }
    self.offset = offset
    outstandingPageRequestCapacity = maximumOutstanding
    allocatedOutstandingPageRequests = allocatedOutstanding
    enabled = control & 0x0001 != 0
    resetRequested = control & 0x0002 != 0
    responseFailure = status & 0x0001 != 0
    unexpectedPageRequestGroupIndex = status & 0x0002 != 0
    stopped = status & 0x0100 != 0
    responsePasidRequired = status & 0x8000 != 0
  }
}

/// The Process Address Space ID capability of one function. A width of zero
/// is represented exactly: such a function has only PASID zero, which is the
/// untagged transaction space and therefore not usable for shared virtual
/// addressing. DeviceKit's admission input turns it into absence.
public struct PciPasidCapabilityFacts: Equatable, Sendable {
  /// Byte offset of the extended capability header.
  public let offset: UInt32
  /// Maximum PASID width in bits, exactly the architected 0...20 field.
  public let maximumWidthBits: UInt8
  public let executePermissionSupported: Bool
  public let privilegedModeSupported: Bool
  public let enabled: Bool
  public let executePermissionEnabled: Bool
  public let privilegedModeEnabled: Bool

  /// Decode the dword at offset + 4. Enablement of an unsupported permission
  /// is contradictory hardware state and rejects discovery.
  public init?(offset: UInt32, capabilityControl: UInt32) {
    guard offset >= 0x100, offset <= 0xff8, offset & 3 == 0 else { return nil }
    let capability = UInt16(truncatingIfNeeded: capabilityControl)
    let control = UInt16(truncatingIfNeeded: capabilityControl >> 16)
    guard capability & ~0x1f06 == 0, control & ~0x0007 == 0 else { return nil }
    let width = UInt8((capability & 0x1f00) >> 8)
    guard width <= 20 else { return nil }
    let executeSupported = capability & 0x0002 != 0
    let privilegedSupported = capability & 0x0004 != 0
    let executeEnabled = control & 0x0002 != 0
    let privilegedEnabled = control & 0x0004 != 0
    guard executeSupported || !executeEnabled,
      privilegedSupported || !privilegedEnabled
    else { return nil }
    self.offset = offset
    maximumWidthBits = width
    executePermissionSupported = executeSupported
    privilegedModeSupported = privilegedSupported
    enabled = control & 0x0001 != 0
    executePermissionEnabled = executeEnabled
    privilegedModeEnabled = privilegedEnabled
  }
}

public enum PciSvaDiscoveryRejection: Error, Equatable, Sendable {
  /// A dword the fixed register layout requires did not complete.
  case malformedConfigurationRead
  /// The extended-capability chain itself cannot be trusted.
  case malformedExtendedCapabilityList
  /// The chain revisits a capability or exceeds the architected bound.
  case capabilityListCycle
  /// One function presented the same SVA capability twice. Which instance a
  /// packet obeys would be ambiguous, so the evidence is unusable.
  case duplicateCapabilities
  case malformedAtsCapability
  case malformedPriCapability
  case malformedPasidCapability
}

/// The complete ATS/PRI/PASID discovery result of one function. Absence is
/// ordinary evidence; malformed bytes are a discovery failure.
public struct PciSvaConfigurationFacts: Equatable, Sendable {
  public let ats: PciAtsCapabilityFacts?
  public let pri: PciPriCapabilityFacts?
  public let pasid: PciPasidCapabilityFacts?

  public init(
    ats: PciAtsCapabilityFacts?, pri: PciPriCapabilityFacts?,
    pasid: PciPasidCapabilityFacts?
  ) {
    self.ats = ats
    self.pri = pri
    self.pasid = pasid
  }

  /// Any feature firmware or another agent left enabled. Tarwin composition
  /// must fence or explicitly adopt that state before it owns the feature;
  /// it must not write its own configuration over unknown in-flight traffic.
  public var hasEnabledFeatures: Bool {
    ats?.enabled == true || pri?.enabled == true || pasid?.enabled == true
  }

  /// Decode the three SVA capabilities in an already validated extended
  /// capability list. Enumeration uses this entry point so the chain is read
  /// in one pass; `discover` is the same decode preceded by that validating
  /// scan. `read` is a synchronous mediated little-endian dword read; nil
  /// means no completion. Version fields must be the architected version-one
  /// form this decoder implements; a later version is not interpreted by
  /// older rules.
  public static func decode(
    capabilities: PciConfigSecurityCapabilityList,
    read: (UInt32) -> UInt32?
  ) -> Result<PciSvaConfigurationFacts, PciSvaDiscoveryRejection> {
    var ats: PciAtsCapabilityFacts?
    var pri: PciPriCapabilityFacts?
    var pasid: PciPasidCapabilityFacts?

    for index in 0..<capabilities.count {
      let capability = capabilities[index]
      guard let header = read(capability.offset) else {
        return .failure(.malformedConfigurationRead)
      }
      let versionOne = (header >> 16) & 0xf == 1
      switch capability.kind {
      case .acs, .advancedError, .sriov, .resizableBar, .vfResizableBar, .l1Substate:
        continue
      case .ats:
        guard ats == nil else { return .failure(.duplicateCapabilities) }
        guard header & 0xffff == 0x000f, versionOne
        else { return .failure(.malformedAtsCapability) }
        guard let body = read(capability.offset + 4)
        else { return .failure(.malformedConfigurationRead) }
        guard let facts = PciAtsCapabilityFacts(
          offset: capability.offset, capabilityControl: body)
        else { return .failure(.malformedAtsCapability) }
        ats = facts
      case .pri:
        guard pri == nil else { return .failure(.duplicateCapabilities) }
        guard header & 0xffff == 0x0013, versionOne
        else { return .failure(.malformedPriCapability) }
        guard let controlStatus = read(capability.offset + 4),
          let maximum = read(capability.offset + 8),
          let allocated = read(capability.offset + 12)
        else { return .failure(.malformedConfigurationRead) }
        guard let facts = PciPriCapabilityFacts(
          offset: capability.offset, controlStatus: controlStatus,
          maximumOutstanding: maximum, allocatedOutstanding: allocated)
        else { return .failure(.malformedPriCapability) }
        pri = facts
      case .pasid:
        guard pasid == nil else { return .failure(.duplicateCapabilities) }
        guard header & 0xffff == 0x001b, versionOne
        else { return .failure(.malformedPasidCapability) }
        guard let body = read(capability.offset + 4)
        else { return .failure(.malformedConfigurationRead) }
        guard let facts = PciPasidCapabilityFacts(
          offset: capability.offset, capabilityControl: body)
        else { return .failure(.malformedPasidCapability) }
        pasid = facts
      }
    }
    return .success(PciSvaConfigurationFacts(ats: ats, pri: pri, pasid: pasid))
  }

  /// Walk the extended-capability list and decode the three SVA capabilities.
  /// This standalone form is for callers that do not already carry the
  /// security-capability scan; machine enumeration uses `decode` so the chain
  /// is scanned exactly once.
  public static func discover(
    read: (UInt32) -> UInt32?
  ) -> Result<PciSvaConfigurationFacts, PciSvaDiscoveryRejection> {
    let scan = PciConfigWriteFilter.scanSecurityCapabilities { offset, width in
      width == 4 ? read(offset) : nil
    }
    switch scan {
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
