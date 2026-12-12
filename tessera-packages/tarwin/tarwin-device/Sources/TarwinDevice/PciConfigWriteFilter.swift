// Kernel PCIe configuration-write filtering. The policy is built only from
// trusted enumeration facts: the header layout, the security-capability
// locations discovered by the kernel, and ordinary device-specific registers
// the platform has classified as plain read/write. A driver bitmap can never
// enlarge this set.

/// One kernel-discovered extended capability whose contents gate isolation or
/// IOMMU behavior or exact failure ownership. Writes to the control,
/// status, mask and severity bytes these capabilities carry are denied to the
/// raw driver path: capability, control and status semantics interact, and
/// Tarwin mediates the operations they control.
public struct PciConfigSecurityCapability: Equatable, Sendable {
  public enum Kind: UInt8, Equatable, Sendable {
    /// PCIe Advanced Error Reporting (extended capability ID 0x0001).
    /// Error mask, severity and status ownership affects failure containment
    /// in the same way isolation controls do: a driver may not rewrite it.
    case advancedError = 4
    /// PCIe ACS extended capability (extended capability ID 0x000d).
    case acs = 0
    /// Address Translation Services (0x000f).
    case ats = 1
    /// Page Request Interface (0x0013).
    case pri = 2
    /// Process Address Space ID (0x001b).
    case pasid = 3
    /// Single Root I/O Virtualization (0x0010).
    case sriov = 5
    /// L1 PM Substates (0x001e).
    case l1Substate = 6
    /// Resizable BAR (0x0015). Its block length is exact to the number of
    /// control entries discovered in the capability.
    case resizableBar = 7
    /// VF Resizable BAR (0x0024), with the same variable entry layout
    /// applied to the SR-IOV VF BARs.
    case vfResizableBar = 8

    public init?(extendedCapabilityID: UInt16) {
      switch extendedCapabilityID {
      case 0x0001: self = .advancedError
      case 0x000d: self = .acs
      case 0x000f: self = .ats
      case 0x0010: self = .sriov
      case 0x0013: self = .pri
      case 0x0015: self = .resizableBar
      case 0x0024: self = .vfResizableBar
      case 0x001b: self = .pasid
      case 0x001e: self = .l1Substate
      default: return nil
      }
    }
  }

  public let kind: Kind
  /// Byte offset of the extended capability header. PCIe extended
  /// capabilities are dword aligned and live in 0x100...0xfff.
  public let offset: UInt32
  /// Whether this AER capability belongs to a Root Port or Root Complex
  /// Event Collector and therefore carries the root-error register block.
  /// The flag is meaningless for every other capability kind and rejects
  /// construction there rather than becoming accidental protected state.
  public let protectsRootErrorRegisters: Bool
  /// Exact bytes in the protected extended-capability block, including the
  /// capability header. Fixed-layout capabilities have the architecture's
  /// fixed size. Resizable BAR supplies the size implied by its Number of
  /// Resizable BARs evidence; the default is its one-entry minimum.
  public let registerByteCount: UInt32

  public init?(
    kind: Kind, offset: UInt32, protectsRootErrorRegisters: Bool = false,
    registerByteCount: UInt32? = nil
  ) {
    guard kind == .advancedError || !protectsRootErrorRegisters else { return nil }
    let byteCount = registerByteCount ?? Self.registerBlockBytes(for: kind)
    if kind == .resizableBar || kind == .vfResizableBar {
      guard byteCount >= Self.registerBlockBytes(for: kind),
        byteCount <= Self.maximumResizableBarBlockBytes,
        (byteCount - 4) % 8 == 0
      else { return nil }
    } else {
      guard byteCount == Self.registerBlockBytes(for: kind) else { return nil }
    }
    // The version-one AER register map extends through the fourth TLP
    // Prefix Log dword at offset + 0x47. Root-error bytes occupy the middle
    // of that fixed map only on a root-error receiver, but the prefix-log
    // ownership boundary is the same either way. Accepting a capability any
    // later would invent truncated failure evidence at the end of the 4 KiB
    // configuration space. ACS, ATS, PRI and PASID need only their protected
    // dword pair; SR-IOV owns its fixed 0x40-byte register block, the L1 PM
    // Substates capability its fixed 16-byte header/capability/control block,
    // and Resizable BAR the exact entries its control evidence enumerates.
    guard offset >= 0x100, offset <= 0x1000 - byteCount, offset & 3 == 0
    else { return nil }
    self.kind = kind
    self.offset = offset
    self.protectsRootErrorRegisters = protectsRootErrorRegisters
    self.registerByteCount = byteCount
  }

  /// The one-entry minimum Resizable BAR block is the header plus one
  /// capability/control pair. Each additional architected BAR entry is one
  /// further pair, and there are only six standard BARs.
  public static var maximumResizableBarBlockBytes: UInt32 { 4 + 6 * 8 }

  public static func resizableBarBlockBytes(entryCount: UInt32) -> UInt32? {
    guard entryCount >= 1, entryCount <= 6 else { return nil }
    return 4 + entryCount * 8
  }

  fileprivate static func registerBlockBytes(for kind: Kind) -> UInt32 {
    switch kind {
    case .advancedError: 0x48
    case .sriov: 0x40
    case .l1Substate: 0x10
    case .resizableBar, .vfResizableBar: 0x0c
    case .acs, .ats, .pri, .pasid: 8
    }
  }

  /// The bytes whose mutation is mediated by the kernel or PCI family rather
  /// than a raw driver write. For ACS, ATS, PRI and PASID the first two
  /// dwords contain the header followed by the capability/control words used
  /// by the isolation boundary. AER instead owns its complete function-specific
  /// register block: writing status, mask, severity, ECRC/logging control,
  /// header/prefix-log bytes or root-error ownership bytes can hide or
  /// reclassify exact failure evidence. SR-IOV owns its fixed 0x40-byte block:
  /// control/status, NumVFs, page selection, VF BARs and migration state are
  /// device-composition state, never raw driver bytes. L1 PM Substates owns
  /// its capability and two control dwords because link power state and its
  /// timing are ordered link-composition state, never raw driver bytes.
  /// Resizable BAR and VF Resizable BAR own exactly their discovered
  /// capability/control entries because BAR geometry is resource-composition
  /// state, never raw driver bytes.
  public var protectedBytes: DeviceRange {
    DeviceRange(base: UInt64(offset), length: UInt64(registerByteCount))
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

/// The security capabilities of one function in ascending offset order. The
/// extended-capability chain is bounded, so the list is a fixed value.
public struct PciConfigSecurityCapabilityList: Equatable, Sendable {
  public static let capacity = 64
  private var offsets = InlineArray<64, UInt16>(repeating: 0)
  private var kinds = InlineArray<64, UInt8>(repeating: 0)
  private var rootErrorBlocks = InlineArray<64, UInt8>(repeating: 0)
  private var byteCounts = InlineArray<64, UInt8>(repeating: 0)
  public private(set) var count = 0

  public init() {}

  /// Insert keeping ascending offset order. False, with the list unchanged,
  /// when it is full.
  @discardableResult
  public mutating func insert(_ capability: PciConfigSecurityCapability) -> Bool {
    guard count < Self.capacity else { return false }
    var at = count
    while at > 0, UInt32(offsets[at - 1]) > capability.offset {
      offsets[at] = offsets[at - 1]
      kinds[at] = kinds[at - 1]
      rootErrorBlocks[at] = rootErrorBlocks[at - 1]
      byteCounts[at] = byteCounts[at - 1]
      at -= 1
    }
    offsets[at] = UInt16(capability.offset)
    kinds[at] = capability.kind.rawValue
    rootErrorBlocks[at] = capability.protectsRootErrorRegisters ? 1 : 0
    byteCounts[at] = UInt8(capability.registerByteCount)
    count += 1
    return true
  }

  public subscript(index: Int) -> PciConfigSecurityCapability {
    precondition(index >= 0 && index < count, "capability index outside the list")
    // Both fields were taken from a valid capability in `insert`.
    return PciConfigSecurityCapability(
      kind: PciConfigSecurityCapability.Kind(rawValue: kinds[index])!,
      offset: UInt32(offsets[index]),
      protectsRootErrorRegisters: rootErrorBlocks[index] != 0,
      registerByteCount: UInt32(byteCounts[index]))!
  }

  public static func == (
    left: PciConfigSecurityCapabilityList, right: PciConfigSecurityCapabilityList
  ) -> Bool {
    guard left.count == right.count else { return false }
    for index in 0..<left.count
    where left.offsets[index] != right.offsets[index] || left.kinds[index] != right.kinds[index]
      || left.rootErrorBlocks[index] != right.rootErrorBlocks[index]
      || left.byteCounts[index] != right.byteCounts[index]
    {
      return false
    }
    return true
  }
}

/// The complete write filter for one enumerated PCI function. Construction
/// rejects inconsistent trusted input rather than silently intersecting it.
/// Reads are outside this type; `ConfigSpace` may read every filtered
/// configuration register subject to normal config access rules.
///
/// Protected bytes are one bit per configuration byte, so the protection
/// test is a mask. The writable registers stay in the storage enumeration
/// classified them into, ordered by offset. One bit per configuration byte
/// marks where a register starts and each 64-byte word carries the number of
/// registers before it, so the register at an offset is found by one
/// population count however many are classified.
public struct PciConfigWriteFilter: Equatable, @unchecked Sendable {
  private var protected = InlineArray<64, UInt64>(repeating: 0)
  // Invariant: addresses the enumeration owner's initialized, immutable
  // register table, ascending by offset with no overlap, for the filter's
  // whole life. Nothing writes it after construction, which is what makes
  // sharing the filter across CPUs sound.
  private let writable: UnsafeBufferPointer<PciWritableConfigRegister>
  private var starts = InlineArray<64, UInt64>(repeating: 0)
  private var before = InlineArray<64, UInt16>(repeating: 0)

  /// True when any byte of `range`, which lies inside the 4 KiB space, is set.
  private func anyProtected(_ range: DeviceRange) -> Bool {
    var byte = Int(range.base)
    let end = byte + Int(range.length)
    while byte < end {
      if protected[byte >> 6] & (1 << UInt64(byte & 63)) != 0 { return true }
      byte += 1
    }
    return false
  }
  private mutating func protect(_ range: DeviceRange) {
    var byte = Int(range.base)
    let end = byte + Int(range.length)
    while byte < end {
      protected[byte >> 6] |= 1 << UInt64(byte & 63)
      byte += 1
    }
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
    /// An architecture-singleton security capability appeared twice. Unknown
    /// capabilities may repeat, but repeating one of the owned isolation,
    /// virtualization, power or error contracts makes control ownership
    /// ambiguous before any feature body is decoded.
    case duplicateCapabilities
  }

  /// Scan the PCIe extended-capability list for the capabilities whose
  /// control state is part of the kernel's isolation or failure-ownership
  /// boundary. `read` is a
  /// synchronous mediated little-endian configuration read; it is trusted
  /// only for access synchronisation, never for proving that malformed device
  /// bytes are well formed. Unknown capabilities do not fail enumeration, but
  /// a malformed chain does: a device must not be able to hide an ACS, ATS,
  /// SR-IOV, Resizable BAR, VF Resizable BAR, L1 PM Substates, PRI, PASID or
  /// Advanced Error Reporting capability behind bytes the kernel cannot parse.
  public static func scanSecurityCapabilities(
    read: (UInt32, UInt32) -> UInt32?,
    rootErrorRegisters: Bool = false
  ) -> Result<PciConfigSecurityCapabilityList, SecurityCapabilityScanRejection> {
    guard let first = read(0x100, 4) else { return .failure(.malformedConfigurationRead) }
    var capabilities = PciConfigSecurityCapabilityList()
    // Zero is the empty chain encoding; all ones at the architected first
    // header is the absence answer of a PCIe function with no extended
    // capability space. A later chain pointer may never use either as a
    // capability header, but standalone discovery must not turn the initial
    // architectural absence answer into malformed evidence.
    if first == 0 || first == 0xffff_ffff { return .success(capabilities) }

    var offset: UInt32 = 0x100
    var header = first
    // One bit per dword of the 4 KiB configuration space. The walk bound is
    // architectural rather than the much smaller capacity of the security
    // list: 960 dword positions exist below 4 KiB, and the visited map makes
    // any repeated position terminal cycle evidence. Unknown capabilities are
    // not stored, but they still consume chain positions.
    var visited = InlineArray<16, UInt64>(repeating: 0)
    for _ in 0..<((0x1000 - 0x100) / 4) {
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
      // A chain need not be monotonic. Whether reached directly or by jumping
      // forward and then back, no capability header may begin inside the fixed
      // register block of a security capability already in the chain.
      for index in 0..<capabilities.count {
        let prior = capabilities[index]
        let priorEnd = UInt32(prior.protectedBytes.base + prior.protectedBytes.length)
        if offset > prior.offset, offset < priorEnd {
          return .failure(.malformedExtendedCapabilityList)
        }
      }
      var currentBlockEnd: UInt32?
      if let kind = PciConfigSecurityCapability.Kind(extendedCapabilityID: id) {
        // The scan is the one place chain bytes become owned register ranges.
        // It recognizes only the version-one contract implemented by the
        // feature decoders and ACS programming below; a later version is not
        // approximated by version-one bit meanings.
        guard (header >> 16) & 0xf == 1 else {
          return .failure(.malformedExtendedCapabilityList)
        }
        // Every security capability this scan owns is architecturally unique
        // in one function. A second instance is not two equivalent byte
        // ranges: control ownership and enumeration meaning become ambiguous,
        // including ACS, whose control is consumed directly from this scan.
        for index in 0..<capabilities.count where capabilities[index].kind == kind {
          return .failure(.duplicateCapabilities)
        }
        var registerByteCount: UInt32?
        if kind == .resizableBar || kind == .vfResizableBar {
          // The first control register carries the capability's entry count.
          // That dword is part of the fixed first entry and must exist inside
          // configuration space for the capability to have a meaningful shape.
          // Do not issue an out-of-space access and mistake the impossible
          // chain shape for a transaction fault.
          guard offset
            <= 0x1000 - PciConfigSecurityCapability.registerBlockBytes(for: kind)
          else {
            return .failure(.malformedExtendedCapabilityList)
          }
          guard let firstControl = read(offset + 8, 4) else {
            return .failure(.malformedConfigurationRead)
          }
          let entries = (firstControl >> 5) & 0x7
          guard entries != 0,
            let blockBytes = PciConfigSecurityCapability.resizableBarBlockBytes(
              entryCount: entries)
          else { return .failure(.malformedExtendedCapabilityList) }
          registerByteCount = blockBytes
        }
        guard let capability = PciConfigSecurityCapability(
          kind: kind, offset: offset,
          protectsRootErrorRegisters: kind == .advancedError && rootErrorRegisters,
          registerByteCount: registerByteCount)
        else { return .failure(.malformedExtendedCapabilityList) }
        // A backward jump can make this capability cover a header the chain
        // already visited. Because capability order is not necessarily
        // ascending, inspect the visited headers as well as later arrivals.
        var interior = offset + 4
        let blockEnd = UInt32(capability.protectedBytes.base + capability.protectedBytes.length)
        currentBlockEnd = blockEnd
        while interior < blockEnd {
          let interiorDword = Int(interior >> 2)
          if visited[interiorDword >> 6] & (1 << UInt64(interiorDword & 63)) != 0 {
            return .failure(.malformedExtendedCapabilityList)
          }
          interior += 4
        }
        for index in 0..<capabilities.count
        where capabilities[index].protectedBytes.overlaps(capability.protectedBytes) {
          return .failure(.malformedExtendedCapabilityList)
        }
        guard capabilities.insert(capability)
        else { return .failure(.malformedExtendedCapabilityList) }
      }
      // A forward next pointer inside a fixed security register block makes
      // two capabilities overlap; a backward pointer is ordering evidence for
      // the chain walker, not an overlap of this block by itself.
      if let blockEnd = currentBlockEnd, next > offset, next < blockEnd {
        return .failure(.malformedExtendedCapabilityList)
      }
      if next == 0 { return .success(capabilities) }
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

  /// `writableRegisters` is the enumeration owner's storage. The filter
  /// reorders it by offset and keeps reading it: it must stay alive and
  /// unmodified for as long as any copy of the filter exists.
  public init?(
    headerType: UInt8,
    securityCapabilities: PciConfigSecurityCapabilityList,
    writableRegisters: UnsafeMutableBufferPointer<PciWritableConfigRegister>
  ) {
    writable = UnsafeBufferPointer(writableRegisters)
    protect(Self.standardProtectedBytes(headerType: headerType))
    for index in 0..<securityCapabilities.count {
      let bytes = securityCapabilities[index].protectedBytes
      guard !anyProtected(bytes) else { return nil }
      protect(bytes)
    }
    sortInPlace(writableRegisters) { $0.offset < $1.offset }
    for index in 0..<writableRegisters.count {
      let register = writableRegisters[index]
      if index != 0, writableRegisters[index - 1].bytes.overlaps(register.bytes) { return nil }
      if anyProtected(register.bytes) { return nil }
      starts[Int(register.offset) >> 6] |= 1 << UInt64(register.offset & 63)
    }
    var total = 0
    for word in 0..<64 {
      before[word] = UInt16(total)
      total += starts[word].nonzeroBitCount
    }
  }

  public static func == (left: PciConfigWriteFilter, right: PciConfigWriteFilter) -> Bool {
    guard left.writable.count == right.writable.count else { return false }
    for word in 0..<64 where left.protected[word] != right.protected[word] { return false }
    for index in 0..<left.writable.count where left.writable[index] != right.writable[index] {
      return false
    }
    return true
  }

  /// The kernel policy for one proposed access. Only an exactly matching
  /// classified register is plain writable; everything else is read-only to
  /// the raw configuration-write path. A wider access cannot write around a
  /// classified field, and a narrower access cannot alter write-one-to-clear
  /// or side-effect bits the classification did not admit.
  public func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    let none = ConfigPolicy(writable: 0, plainReadWrite: false)
    guard offset < 4096 else { return none }
    let word = Int(offset) >> 6
    let bit = UInt64(1) << UInt64(offset & 63)
    // Registers do not overlap, so at most one starts at this offset.
    guard starts[word] & bit != 0 else { return none }
    let register = writable[Int(before[word]) + (starts[word] & (bit - 1)).nonzeroBitCount]
    guard register.width == width else { return none }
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
    return !anyProtected(DeviceRange(base: UInt64(offset), length: UInt64(width)))
  }
}

#if !hasFeature(Embedded)
  extension PciConfigSecurityCapabilityList: RandomAccessCollection {
    public var startIndex: Int { 0 }
    public var endIndex: Int { count }
  }
#endif
