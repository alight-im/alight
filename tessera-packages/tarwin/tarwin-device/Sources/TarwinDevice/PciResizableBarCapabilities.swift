// PCIe Resizable BAR discovery and register programming (DeviceKit.md
// section 10.1). Enumeration owns the extended-capability decode and the
// kernel protects the control bytes from raw driver writes. The PCI family
// chooses whether a resize is safe for its upstream aperture; this machine
// owns only the exact control-register transition while enumeration still
// owns the function.

/// One Resizable BAR capability/control pair. `supportedSizes` is the
/// architecture's decoded bit vector in the form the DeviceKit policy uses:
/// bit n names 2^(n + 20) bytes. The raw capability dword carries that
/// vector at bits 4...31, so the shift is performed once here rather than
/// being restated by every consumer.
public struct PciResizableBarEntryFacts: Equatable, Sendable {
  /// Byte offset of this entry's control dword. Its capability dword is
  /// always four bytes earlier.
  public let controlOffset: UInt32
  public let barIndex: UInt8
  public let supportedSizes: UInt32
  public let currentSizeEncoding: UInt8

  public var capabilityOffset: UInt32 { controlOffset - 4 }

  public static func bytes(forEncoding encoding: UInt8) -> UInt64? {
    // Encodings 28...31 exist in the five-bit control field but outside the
    // 28 architected support bits and are never a valid byte count.
    guard encoding < 28 else { return nil }
    return UInt64(1) << (UInt32(encoding) + 20)
  }

  public var currentBytes: UInt64? {
    Self.bytes(forEncoding: currentSizeEncoding)
  }

  /// Decode one pair. `firstEntry` distinguishes the architected Number of
  /// Resizable BARs field, which exists only in the first control dword;
  /// the field is reserved zero in every later control dword.
  public init?(
    controlOffset: UInt32, capabilityRawValue: UInt32, controlRawValue: UInt32,
    firstEntry: Bool, entryCount: UInt32
  ) {
    // Extended-capability headers are dword aligned, not eight-byte aligned:
    // a capability that begins at 0x104 still has its first control dword at
    // 0x10c. Requiring pair alignment here would reject architecture-valid
    // chains merely because another capability consumed one dword modulo 8.
    guard controlOffset >= 0x108, controlOffset <= 0xffc, controlOffset & 3 == 0,
      entryCount >= 1, entryCount <= 6
    else { return nil }

    // Capability bits 0...3 are reserved. Bits 4...31 are the supported-size
    // vector shifted down for policy use.
    guard capabilityRawValue & 0x0000_000f == 0 else { return nil }
    let supported = capabilityRawValue >> 4
    guard supported != 0 else { return nil }

    // BAR index occupies bits 0...2, the entry count bits 5...7 of the first
    // control dword, and BAR Size bits 8...12. Every other bit is reserved.
    guard controlRawValue & ~UInt32(0x0000_1fe7) == 0 else { return nil }
    let countField = (controlRawValue >> 5) & 0x7
    if firstEntry {
      guard countField == entryCount else { return nil }
    } else {
      guard countField == 0 else { return nil }
    }

    let sizeEncoding = UInt8((controlRawValue >> 8) & 0x1f)
    // The selected size must be one the same entry declares. Accepting an
    // unsupported encoding as current evidence would let firmware create a
    // size the architecture never offered to the composition.
    guard supported & (UInt32(1) << sizeEncoding) != 0 else { return nil }

    self.controlOffset = controlOffset
    barIndex = UInt8(controlRawValue & 0x7)
    supportedSizes = supported
    currentSizeEncoding = sizeEncoding
  }
}

/// The fixed-capacity entry set of one Resizable BAR capability. Entries are
/// indexed both by their ordinal pair and by architected BAR index; duplicate
/// BAR indices are contradictory firmware evidence rather than a vector a
/// composition may choose between.
public struct PciResizableBarEntrySet: Equatable, Sendable {
  private var entries = InlineArray<6, PciResizableBarEntryFacts?>(repeating: nil)
  public private(set) var count = 0

  public init() {}

  @discardableResult
  public mutating func insert(_ entry: PciResizableBarEntryFacts) -> Bool {
    guard count < 6, entry.barIndex < 6 else { return false }
    for index in 0..<count where entries[index]?.barIndex == entry.barIndex {
      return false
    }
    entries[count] = entry
    count += 1
    return true
  }

  public subscript(ordinal index: Int) -> PciResizableBarEntryFacts? {
    index >= 0 && index < count ? entries[index] : nil
  }

  public func entry(forBar index: UInt8) -> PciResizableBarEntryFacts? {
    for ordinal in 0..<count {
      if let entry = entries[ordinal], entry.barIndex == index { return entry }
    }
    return nil
  }

  public static func == (left: Self, right: Self) -> Bool {
    guard left.count == right.count else { return false }
    for index in 0..<left.count where left.entries[index] != right.entries[index] {
      return false
    }
    return true
  }
}

/// Validated Resizable BAR discovery of one function. Control values are an
/// enumeration sample, not permission to resize after enumeration: resource
/// composition rereads the control dword in the same serialized transaction
/// as any resize write. `virtualFunctions` distinguishes the architecturally
/// identical VF Resizable BAR capability, whose entries size SR-IOV VF BARs,
/// from the function's own Resizable BAR capability.
public struct PciResizableBarCapabilityFacts: Equatable, Sendable {
  /// Byte offset of the extended capability header.
  public let offset: UInt32
  public let entries: PciResizableBarEntrySet
  public let virtualFunctions: Bool

  public init?(
    offset: UInt32, entries: PciResizableBarEntrySet, virtualFunctions: Bool = false
  ) {
    guard offset >= 0x100, offset <= 0xffc, offset & 3 == 0,
      entries.count != 0,
      let blockBytes = PciConfigSecurityCapability.resizableBarBlockBytes(
        entryCount: UInt32(entries.count)),
      offset <= 0x1000 - blockBytes
    else { return nil }
    // Entries are not independent addresses a caller may choose. Their
    // control dwords are the contiguous architecture-owned pairs of this
    // capability block; retaining any other offset would let later mediated
    // programming write a register discovery never proved to be BAR control.
    for ordinal in 0..<entries.count {
      guard entries[ordinal: ordinal]?.controlOffset == offset + 8 + UInt32(ordinal * 8)
      else { return nil }
    }
    self.offset = offset
    self.entries = entries
    self.virtualFunctions = virtualFunctions
  }
}

public enum PciResizableBarDiscoveryRejection: Error, Equatable, Sendable {
  /// A dword the register layout requires did not complete.
  case malformedConfigurationRead
  /// The extended-capability chain itself cannot be trusted.
  case malformedExtendedCapabilityList
  /// The chain revisits a capability or exceeds the architected bound.
  case capabilityListCycle
  /// One function presented Resizable BAR twice. Which instance controls BAR
  /// sizing would be ambiguous, so the evidence is unusable.
  case duplicateCapabilities
  /// The capability header/version, entry count, reserved bits, supported
  /// sizes or control shape are not exact architecture-owned evidence.
  case malformedResizableBarCapability
}

/// Resizable BAR discovery of one function. `capability == nil` or
/// `vfCapability == nil` inside non-nil facts is exact absence on a valid
/// extended-capability chain; nil facts with a rejection are malformed
/// evidence. The VF capability has the same entry layout but sizes the
/// SR-IOV VF BARs rather than the function's own standard BARs.
public struct PciResizableBarConfigurationFacts: Equatable, Sendable {
  public let capability: PciResizableBarCapabilityFacts?
  public let vfCapability: PciResizableBarCapabilityFacts?

  public init(
    capability: PciResizableBarCapabilityFacts?,
    vfCapability: PciResizableBarCapabilityFacts? = nil
  ) {
    self.capability = capability
    self.vfCapability = vfCapability
  }

  /// Decode Resizable BAR entries in an already validated security-capability
  /// list. This reuses enumeration's one chain walk and its exact protected
  /// block length rather than rediscovering mutable chain state.
  public static func decode(
    capabilities: PciConfigSecurityCapabilityList,
    read: (UInt32) -> UInt32?
  ) -> Result<PciResizableBarConfigurationFacts, PciResizableBarDiscoveryRejection> {
    func decodeOne(
      _ capability: PciConfigSecurityCapability, expectedID: UInt32,
      virtualFunctions: Bool
    ) -> Result<PciResizableBarCapabilityFacts, PciResizableBarDiscoveryRejection> {
      guard let header = read(capability.offset) else {
        return .failure(.malformedConfigurationRead)
      }
      guard header & 0xffff == expectedID, (header >> 16) & 0xf == 1 else {
        return .failure(.malformedResizableBarCapability)
      }

      let pairCount = Int((capability.registerByteCount - 4) / 8)
      var entries = PciResizableBarEntrySet()
      var malformed = false
      for ordinal in 0..<pairCount {
        let capabilityOffset = capability.offset + 4 + UInt32(ordinal * 8)
        let controlOffset = capabilityOffset + 4
        guard let capabilityWord = read(capabilityOffset),
          let controlWord = read(controlOffset)
        else { return .failure(.malformedConfigurationRead) }
        guard let entry = PciResizableBarEntryFacts(
          controlOffset: controlOffset,
          capabilityRawValue: capabilityWord,
          controlRawValue: controlWord,
          firstEntry: ordinal == 0,
          entryCount: UInt32(pairCount)),
          entries.insert(entry)
        else {
          malformed = true
          break
        }
      }
      guard !malformed, let facts = PciResizableBarCapabilityFacts(
        offset: capability.offset, entries: entries, virtualFunctions: virtualFunctions)
      else { return .failure(.malformedResizableBarCapability) }
      return .success(facts)
    }

    var resizableBar: PciResizableBarCapabilityFacts?
    var vfResizableBar: PciResizableBarCapabilityFacts?
    for index in 0..<capabilities.count {
      let capability = capabilities[index]
      let virtualFunctions: Bool
      let expectedID: UInt32
      switch capability.kind {
      case .resizableBar:
        guard resizableBar == nil else { return .failure(.duplicateCapabilities) }
        virtualFunctions = false
        expectedID = 0x0015
      case .vfResizableBar:
        guard vfResizableBar == nil else { return .failure(.duplicateCapabilities) }
        virtualFunctions = true
        expectedID = 0x0024
      case .acs, .ats, .pri, .pasid, .sriov, .l1Substate, .advancedError:
        continue
      }
      switch decodeOne(
        capability, expectedID: expectedID, virtualFunctions: virtualFunctions)
      {
      case .success(let facts):
        if virtualFunctions { vfResizableBar = facts } else { resizableBar = facts }
      case .failure(let rejection):
        return .failure(rejection)
      }
    }
    return .success(PciResizableBarConfigurationFacts(
      capability: resizableBar, vfCapability: vfResizableBar))
  }

  /// Walk the extended-capability list and decode Resizable BAR. Machine
  /// enumeration uses `decode` so the chain is scanned exactly once; this
  /// standalone form serves callers that do not already carry that scan.
  public static func discover(
    read: (UInt32) -> UInt32?
  ) -> Result<PciResizableBarConfigurationFacts, PciResizableBarDiscoveryRejection> {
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

public enum PciResizableBarResizeWrite: Equatable, Sendable {
  /// The selected encoding already occupied, or now observably occupies, the
  /// exact BAR Size field.
  case complete
  /// The write completed but the control dword did not read back exactly.
  /// Retrying the same write is idempotent.
  case uncertain(offset: UInt32)
  /// A configuration transaction did not complete.
  case transactionFault(offset: UInt32)
  /// Live control evidence no longer has the shape enumeration validated.
  case malformedControl(offset: UInt32, rawValue: UInt32)
  /// The requested encoding is outside the architecture's five-bit field or
  /// is not in the entry's trusted supported-size vector.
  case unsupportedEncoding(UInt8)
  /// No entry of the trusted capability names the requested standard BAR.
  case unknownBar(UInt8)
}

/// Mediated configuration access for one function's Resizable BAR control
/// registers. Accesses are little endian, naturally aligned and synchronous;
/// nil/false means the configuration transaction did not complete. The caller
/// owns hotplug exclusion and the enumeration-only policy decision.
public protocol PciResizableBarConfigAccess: ~Copyable {
  mutating func read32(_ offset: UInt32) -> UInt32?
  mutating func write32(_ offset: UInt32, _ value: UInt32) -> Bool
}

/// One serialized Resizable BAR control owner for one function. The machine
/// does not decide the platform aperture and does not reprogram the BAR base;
/// those are enumeration/resource-composition obligations around the exact
/// size write. Every operation rereads the control dword because resize state
/// is mutable hardware evidence, while support and entry topology come only
/// from the trusted enumeration facts.
public struct PciResizableBarProgrammer<Access: PciResizableBarConfigAccess & ~Copyable>: ~Copyable {
  public var access: Access
  public let facts: PciResizableBarCapabilityFacts

  public init(access: consuming Access, facts: PciResizableBarCapabilityFacts) {
    self.access = access
    self.facts = facts
  }

  private func controlShapeValid(
    _ rawValue: UInt32, entry: PciResizableBarEntryFacts, ordinal: Int
  ) -> Bool {
    guard rawValue & ~UInt32(0x0000_1fe7) == 0,
      rawValue & 0x7 == UInt32(entry.barIndex)
    else { return false }
    // Enumeration refuses a current size the entry never declared. The live
    // sample must satisfy the same rule before mutation: an unsupported
    // encoding is not merely a different size, it means the control evidence
    // no longer has the validated architectural shape.
    let liveSizeEncoding = UInt8((rawValue >> 8) & 0x1f)
    guard entry.supportedSizes & (UInt32(1) << liveSizeEncoding) != 0 else { return false }
    let countField = (rawValue >> 5) & 0x7
    if ordinal == 0 { return countField == UInt32(facts.entries.count) }
    return countField == 0
  }

  /// Program `encoding` as the BAR Size of the entry trusted enumeration
  /// bound to `barIndex`. Bits outside the size field are preserved exactly:
  /// they are read-only topology/count evidence in the same dword. A complete
  /// synchronous write followed by a different control value is hardware
  /// uncertainty, never guessed success.
  @discardableResult
  public mutating func resize(barIndex: UInt8, encoding: UInt8)
    -> PciResizableBarResizeWrite
  {
    guard encoding < 32 else { return .unsupportedEncoding(encoding) }
    guard let entry = facts.entries.entry(forBar: barIndex) else {
      return .unknownBar(barIndex)
    }
    guard entry.supportedSizes & (UInt32(1) << encoding) != 0 else {
      return .unsupportedEncoding(encoding)
    }

    var ordinal = 0
    for index in 0..<facts.entries.count {
      if facts.entries[ordinal: index]?.barIndex == barIndex {
        ordinal = index
        break
      }
    }

    let offset = entry.controlOffset
    guard let rawValue = access.read32(offset) else {
      return .transactionFault(offset: offset)
    }
    guard controlShapeValid(rawValue, entry: entry, ordinal: ordinal) else {
      return .malformedControl(offset: offset, rawValue: rawValue)
    }
    let sizeMask = UInt32(0x0000_1f00)
    let target = (rawValue & ~sizeMask) | (UInt32(encoding) << 8)
    guard target != rawValue else { return .complete }
    guard access.write32(offset, target) else {
      return .transactionFault(offset: offset)
    }
    guard let readback = access.read32(offset) else {
      return .transactionFault(offset: offset)
    }
    guard controlShapeValid(readback, entry: entry, ordinal: ordinal) else {
      return .malformedControl(offset: offset, rawValue: readback)
    }
    return readback == target ? .complete : .uncertain(offset: offset)
  }
}
