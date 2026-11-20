// Kernel PCIe configuration-write filtering. The policy is built only from
// trusted enumeration facts: the header layout, the security-capability
// locations discovered by the kernel, and ordinary device-specific registers
// the platform has classified as plain read/write. A driver bitmap can never
// enlarge this set.

/// One kernel-discovered extended capability whose contents gate isolation or
/// IOMMU behavior. Writes to the whole leading control dword-pair are denied,
/// not merely to one enable bit: capability, control and status semantics in
/// these registers interact, and Tarwin mediates the operations they control.
public struct PciConfigSecurityCapability: Equatable, Sendable {
  public enum Kind: UInt8, Equatable, Sendable {
    /// PCIe ACS extended capability (extended capability ID 0x000d).
    case acs
    /// Address Translation Services (0x000f).
    case ats
    /// Page Request Interface (0x0013).
    case pri
    /// Process Address Space ID (0x001b).
    case pasid

    public init?(extendedCapabilityID: UInt16) {
      switch extendedCapabilityID {
      case 0x000d: self = .acs
      case 0x000f: self = .ats
      case 0x0013: self = .pri
      case 0x001b: self = .pasid
      default: return nil
      }
    }
  }

  public let kind: Kind
  /// Byte offset of the extended capability header. PCIe extended
  /// capabilities are dword aligned and live in 0x100...0xfff.
  public let offset: UInt32

  public init?(kind: Kind, offset: UInt32) {
    guard offset >= 0x100, offset <= 0xff8, offset & 3 == 0 else { return nil }
    self.kind = kind
    self.offset = offset
  }

  /// The first two dwords contain the extended-capability header followed by
  /// the capability/control words used by ACS, ATS, PRI and PASID. Protecting
  /// that exact pair also protects every write which could alter ACS or
  /// change the IOMMU-facing enable state.
  public var protectedBytes: DeviceRange {
    DeviceRange(base: UInt64(offset), length: 8)
  }
}

/// A `SlotConfigSpace` adapter that supplies the kernel-owned write filter
/// while delegating the actual synchronized configuration reads and writes to
/// the platform backend. Composition constructs the filter once from trusted
/// enumeration and wraps the function's backend before registering
/// `DeviceConfigCalls`; the driver never supplies the policy or the backend.
public struct FilteredSlotConfigSpace<Backend: SlotConfigSpace>: SlotConfigSpace {
  public var backend: Backend
  public let writeFilter: PciConfigWriteFilter

  public init(backend: Backend, writeFilter: PciConfigWriteFilter) {
    self.backend = backend
    self.writeFilter = writeFilter
  }

  public func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    writeFilter.policy(offset: offset, width: width)
  }

  public mutating func read(offset: UInt32, width: UInt32) -> ConfigReply {
    backend.read(offset: offset, width: width)
  }

  public mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool {
    backend.write(offset: offset, width: width, value: value)
  }
}

/// One ordinary register trusted enumeration has classified as safe for raw
/// driver writes. The access shape is exact: a byte, word or dword write must
/// use the same offset and width that classification proved plain. Mixed or
/// side-effect fields cannot be represented accidentally by widening or
/// narrowing the access.
public struct PciWritableConfigRegister: Equatable, Sendable {
  public let offset: UInt32
  public let width: UInt32
  /// Writable bit positions within one naturally aligned access of `width`.
  public let writableMask: UInt32

  public init?(offset: UInt32, width: UInt32, writableMask: UInt32) {
    guard width == 1 || width == 2 || width == 4, offset < 4096, offset % width == 0,
      writableMask != 0
    else { return nil }
    let accessMask: UInt32 = width == 1 ? 0xff : width == 2 ? 0xffff : 0xffff_ffff
    guard writableMask & ~accessMask == 0 else { return nil }
    self.offset = offset
    self.width = width
    self.writableMask = writableMask
  }

  public var bytes: DeviceRange {
    DeviceRange(base: UInt64(offset), length: UInt64(width))
  }
}

/// The complete write filter for one enumerated PCI function. Construction
/// rejects inconsistent trusted input rather than silently intersecting it.
/// Reads are outside this type; `ConfigSpace` may read every filtered
/// configuration register subject to normal config access rules.
public struct PciConfigWriteFilter: Equatable, Sendable {
  private let protectedBytes: [DeviceRange]
  private let writableByShape: [UInt32: PciWritableConfigRegister]

  private static func shapeKey(offset: UInt32, width: UInt32) -> UInt32 {
    // The offset is below 4,096 and the width is one of 1, 2 and 4, so the
    // pair has an exact small integer encoding.
    offset << 8 | width
  }

  /// PCI/PCIe standard-header bytes whose mutation is forbidden by Tarwin
  /// §19.2. BAR-moving writes are refused for every header form. Bridge bus
  /// numbers are protected with their type-1/type-2 BAR area; unknown header
  /// layouts protect the whole type-specific header because the kernel cannot
  /// prove where those controlling fields are.
  public static func standardProtectedBytes(headerType: UInt8) -> DeviceRange {
    switch headerType & 0x7f {
    case 0x00:
      // Type 0 BAR0...BAR5: 0x10 through 0x27 inclusive.
      return DeviceRange(base: 0x10, length: 0x18)
    case 0x01, 0x02:
      // Type 1 BAR0/BAR1 plus primary/secondary/subordinate bus numbers, and
      // the CardBus bus-number area. The trailing latency byte is included:
      // it shares the bus-number dword and has no independent driver write.
      return DeviceRange(base: 0x10, length: 0x0c)
    default:
      return DeviceRange(base: 0x10, length: 0x30)
    }
  }

  public enum SecurityCapabilityScanRejection: Error, Equatable, Sendable {
    /// A required naturally aligned dword of the extended-capability list
    /// could not be read. Enumeration fails closed rather than treating the
    /// absent answer as no capability.
    case malformedConfigurationRead
    /// A header, next pointer, reserved zero identifier or chain bound is
    /// malformed. Unknown capability IDs themselves are valid and ignored.
    case malformedExtendedCapabilityList
    /// The next-pointer chain revisits a capability.
    case capabilityListCycle
  }

  /// Scan the PCIe extended-capability list for the capabilities whose
  /// control state is part of the kernel's isolation boundary. `read` is a
  /// synchronous mediated little-endian configuration read; it is trusted
  /// only for access synchronisation, never for proving that malformed device
  /// bytes are well formed. Unknown capabilities do not fail enumeration, but
  /// a malformed chain does: a device must not be able to hide an ACS, ATS,
  /// PRI or PASID capability behind bytes the kernel cannot parse.
  public static func scanSecurityCapabilities(
    read: (UInt32, UInt32) -> UInt32?
  ) -> Result<[PciConfigSecurityCapability], SecurityCapabilityScanRejection> {
    guard let first = read(0x100, 4) else { return .failure(.malformedConfigurationRead) }
    if first == 0 { return .success([]) }

    var offset: UInt32 = 0x100
    var header = first
    var visited = Set<UInt32>()
    var capabilities: [PciConfigSecurityCapability] = []
    for _ in 0..<64 {
      guard offset >= 0x100, offset <= 0xffc, offset & 3 == 0,
        visited.insert(offset).inserted
      else { return .failure(.capabilityListCycle) }
      let id = UInt16(truncatingIfNeeded: header)
      let next = (header >> 20) & 0xfff
      guard id != 0, id != 0xffff else { return .failure(.malformedExtendedCapabilityList) }
      if let kind = PciConfigSecurityCapability.Kind(extendedCapabilityID: id) {
        guard let capability = PciConfigSecurityCapability(kind: kind, offset: offset) else {
          return .failure(.malformedExtendedCapabilityList)
        }
        capabilities.append(capability)
      }
      if next == 0 {
        capabilities.sort { $0.offset < $1.offset }
        return .success(capabilities)
      }
      guard next >= 0x100, next <= 0xffc, next & 3 == 0 else {
        return .failure(.malformedExtendedCapabilityList)
      }
      offset = next
      guard let following = read(offset, 4) else { return .failure(.malformedConfigurationRead) }
      guard following != 0 else { return .failure(.malformedExtendedCapabilityList) }
      header = following
    }
    return .failure(.capabilityListCycle)
  }

  public init?(
    headerType: UInt8,
    securityCapabilities: [PciConfigSecurityCapability],
    writableRegisters: [PciWritableConfigRegister]
  ) {
    var protected = [Self.standardProtectedBytes(headerType: headerType)]
    protected.reserveCapacity(securityCapabilities.count + 1)
    var capabilityOffsets = Set<UInt32>()
    for capability in securityCapabilities {
      guard capabilityOffsets.insert(capability.offset).inserted else { return nil }
      let bytes = capability.protectedBytes
      for existing in protected where existing.overlaps(bytes) { return nil }
      protected.append(bytes)
    }

    let sortedWritable = writableRegisters.sorted { left, right in
      if left.offset != right.offset { return left.offset < right.offset }
      return left.width < right.width
    }
    var shapes: [UInt32: PciWritableConfigRegister] = [:]
    shapes.reserveCapacity(sortedWritable.count)
    for index in sortedWritable.indices {
      let register = sortedWritable[index]
      if index != sortedWritable.startIndex {
        let prior = sortedWritable[sortedWritable.index(before: index)]
        if prior.bytes.overlaps(register.bytes) { return nil }
      }
      if protected.contains(where: { $0.overlaps(register.bytes) }) { return nil }
      let key = Self.shapeKey(offset: register.offset, width: register.width)
      guard shapes.updateValue(register, forKey: key) == nil else { return nil }
    }
    protectedBytes = protected.sorted { $0.base < $1.base }
    writableByShape = shapes
  }

  /// The kernel policy for one proposed access. Only an exactly matching
  /// classified register is plain writable; everything else is read-only to
  /// the raw configuration-write path. A wider access cannot write around a
  /// classified field, and a narrower access cannot alter write-one-to-clear
  /// or side-effect bits the classification did not admit.
  public func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    guard let register = writableByShape[Self.shapeKey(offset: offset, width: width)] else {
      return ConfigPolicy(writable: 0, plainReadWrite: false)
    }
    return ConfigPolicy(writable: register.writableMask, plainReadWrite: true)
  }

  /// True when every byte of an access is outside the security-protected
  /// standard-header and extended-capability extents. This is exposed for
  /// family-level mediated accesses that are not raw driver writes; it does
  /// not by itself make a register writable.
  public func bytesAreOutsideProtectedExtents(offset: UInt32, width: UInt32) -> Bool {
    guard width == 1 || width == 2 || width == 4, offset < 4096, offset % width == 0 else {
      return false
    }
    let bytes = DeviceRange(base: UInt64(offset), length: UInt64(width))
    // Protected extents are sorted by base. Find the first extent that does
    // not end at or before the access; because both the extents and access
    // are bounded in one 4 KiB page, these additions cannot overflow.
    var low = protectedBytes.startIndex
    var high = protectedBytes.endIndex
    while low < high {
      let middle = protectedBytes.index(low, offsetBy: protectedBytes.distance(from: low, to: high) / 2)
      let range = protectedBytes[middle]
      if range.base + range.length <= UInt64(offset) {
        low = protectedBytes.index(after: middle)
      } else {
        high = middle
      }
    }
    guard low != protectedBytes.endIndex else { return true }
    return !protectedBytes[low].overlaps(bytes)
  }
}
