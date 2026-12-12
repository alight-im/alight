import TarwinDevice

// PCIe SR-IOV and resizable-BAR policy (DeviceKit.md section 10.1). Pure
// decision logic: configuration writes, upstream aperture selection, bus
// scanning and the publication of child registry nodes remain serialized
// composition obligations. These types decide whether the exact hardware
// geometry may be used and which deterministic change the manager must make.

/// One decoded SR-IOV capability sample. First VF Offset and VF Stride are
/// deliberately not stored here: SR-IOV permits them to change with NumVFs,
/// so they are inputs to each exact geometry validation instead of reusable
/// capability facts.
public struct PciSriovCapability: Equatable, Sendable {
  public let migrationCapable: Bool
  public let initialVFs: UInt16
  public let totalVFs: UInt16
  public let vfDeviceID: UInt16
  /// Supported page-size bits. Bit n names a page of 2^(n + 12) bytes.
  public let supportedPageSizes: UInt32
  /// The immutable memory shape of the six VF BAR registers. Aperture sizing
  /// and assignment remain composition evidence; this layout only proves which
  /// indices are low memory BAR dwords and which memory-type bits they carry.
  public let vfBarLayout: PciSriovBarLayout

  public init?(
    migrationCapable: Bool, initialVFs: UInt16, totalVFs: UInt16,
    vfDeviceID: UInt16, supportedPageSizes: UInt32, vfBarLayout: PciSriovBarLayout
  ) {
    guard totalVFs != 0, initialVFs <= totalVFs else { return nil }
    // Without VF migration the initial set is exactly the total set;
    // accepting anything else would expose functions the PF never initially
    // described.
    guard migrationCapable || initialVFs == totalVFs else { return nil }
    // Every bit of the architected dword is meaningful: bit n names
    // 2^(n + 12) bytes. No page bit is discarded or interpreted locally.
    guard supportedPageSizes != 0 else { return nil }
    self.migrationCapable = migrationCapable
    self.initialVFs = initialVFs
    self.totalVFs = totalVFs
    self.vfDeviceID = vfDeviceID
    self.supportedPageSizes = supportedPageSizes
    self.vfBarLayout = vfBarLayout
  }

  /// The exact system-page-size word SR-IOV requires. Sizes smaller than the
  /// host page are unusable; of the remaining architected sizes the smallest
  /// is selected. The result is a one-hot word, never a bitmask union.
  public func systemPageSizeWord(hostPageBytes: UInt64) -> UInt32? {
    guard hostPageBytes != 0, hostPageBytes & (hostPageBytes - 1) == 0,
      hostPageBytes >= 4_096, hostPageBytes <= UInt64(1) << 43
    else { return nil }
    let hostShift = UInt32(hostPageBytes.trailingZeroBitCount) - 12
    let usable = supportedPageSizes & ~((UInt32(1) << hostShift) - 1)
    guard usable != 0 else { return nil }
    return usable & ~(usable - 1)
  }
}

/// Decode a one-hot SR-IOV System Page Size word to bytes. Bit n names
/// 2^(n + 12) bytes; zero and multi-bit words are malformed rather than a
/// locally chosen page size.
public func pciSriovSystemPageBytes(systemPageSize: UInt32) -> UInt64? {
  guard systemPageSize != 0, systemPageSize & (systemPageSize - 1) == 0 else { return nil }
  return UInt64(1) << UInt64(systemPageSize.trailingZeroBitCount + 12)
}

extension PciSriovCapability {
  /// Re-validate trusted enumeration evidence as the admission input used by
  /// `pciSriovEnablement`. The enumeration decoder already applies these
  /// invariants; this conversion returns nil rather than assuming a caller
  /// supplied the two views consistently.
  public init?(facts: PciSriovCapabilityFacts) {
    guard let layout = facts.vfBars.layout else { return nil }
    self.init(
      migrationCapable: facts.migrationCapable, initialVFs: facts.initialVFs,
      totalVFs: facts.totalVFs, vfDeviceID: facts.vfDeviceID,
      supportedPageSizes: facts.supportedPageSizes, vfBarLayout: layout)
  }
}

extension PciSriovConfigurationFacts {
  /// The policy-capability view of exact enumeration evidence, nil when the
  /// function has no SR-IOV capability or the two decoders disagree.
  public var policyCapability: PciSriovCapability? {
    guard let capability else { return nil }
    return PciSriovCapability(facts: capability)
  }
}

/// A validated requester-ID geometry for one exact number of enabled VFs.
/// Requester identifiers use PCIe's 16-bit bus/device/function encoding.
public struct PciSriovGeometry: Equatable, Sendable {
  public let count: UInt16
  public let requesters: [UInt16]
  public let highestBus: UInt8

  public init?(
    capability: PciSriovCapability, physicalFunction: UInt16, count: UInt16,
    firstVFOffset: UInt16, vfStride: UInt16
  ) {
    guard count > 0, count <= capability.totalVFs else { return nil }
    // A non-migrating PF cannot expose more than its initial VF set.
    guard capability.migrationCapable || count <= capability.initialVFs else { return nil }
    guard firstVFOffset != 0, count == 1 || vfStride != 0 else { return nil }

    var requesters: [UInt16] = []
    requesters.reserveCapacity(Int(count))
    var seen = Set<UInt16>()
    seen.reserveCapacity(Int(count))
    for index in 0..<count {
      let displacement = UInt32(firstVFOffset) + UInt32(vfStride) * UInt32(index)
      let sum = UInt32(physicalFunction) + displacement
      guard sum <= UInt32(UInt16.max) else { return nil }
      let requester = UInt16(sum)
      // A VF must never alias its PF or another VF. Stride zero for one VF is
      // legal, but any arithmetic alias is still fatal because requester DMA
      // and interrupts would be indistinguishable.
      guard requester != physicalFunction, seen.insert(requester).inserted else { return nil }
      requesters.append(requester)
    }
    self.count = count
    self.requesters = requesters
    self.highestBus = UInt8(requesters.last! >> 8)
  }

  /// True when every VF fits inside the bridge bus-number window the trusted
  /// PCI enumerator reported. `subordinateBus` is inclusive.
  public func fitsBusWindow(subordinateBus: UInt8) -> Bool {
    highestBus <= subordinateBus
  }
}

/// One VF BAR extent used to decide whether a requested VF count fits. The
/// composition supplies the exact BAR number and already assigned upstream
/// aperture length; untrusted device registers never size it here. Keeping
/// the BAR number in the capacity evidence prevents a valid aperture for one
/// VF BAR from being reused as publication evidence for another. The exact
/// prefetchable bit is retained because registry publication needs the same
/// memory-type evidence ordinary PCI BAR publication uses.
public struct PciSriovBar: Equatable, Sendable {
  public let barIndex: UInt8
  public let prefetchable: Bool
  public let perVirtualFunctionBytes: UInt64
  public let assignedApertureBytes: UInt64

  public init?(
    barIndex: UInt8, prefetchable: Bool, perVirtualFunctionBytes: UInt64,
    assignedApertureBytes: UInt64
  ) {
    guard barIndex < 6, perVirtualFunctionBytes != 0, assignedApertureBytes != 0,
      perVirtualFunctionBytes & 0xfff == 0, assignedApertureBytes & 0xfff == 0
    else { return nil }
    self.barIndex = barIndex
    self.prefetchable = prefetchable
    self.perVirtualFunctionBytes = perVirtualFunctionBytes
    self.assignedApertureBytes = assignedApertureBytes
  }

  public func fits(count: UInt16) -> Bool {
    let (required, overflow) = perVirtualFunctionBytes.multipliedReportingOverflow(
      by: UInt64(count))
    return !overflow && required <= assignedApertureBytes
  }
}

/// Canonicalize and validate VF BAR capacity evidence for one exact count and
/// system page granularity. This is module-internal shared validation so the
/// enable decision and transition constructor cannot diverge before hardware
/// mutation begins.
func pciSriovValidatedBars(
  _ bars: [PciSriovBar], count: UInt16, systemPageBytes: UInt64,
  layout: PciSriovBarLayout
) -> [PciSriovBar]? {
  let orderedBars = bars.sorted { $0.barIndex < $1.barIndex }
  guard orderedBars.count <= 6, systemPageBytes >= 4_096,
    systemPageBytes <= UInt64(1) << 43,
    systemPageBytes & (systemPageBytes - 1) == 0
  else { return nil }
  var seenBars = Set<UInt8>()
  seenBars.reserveCapacity(orderedBars.count)
  for bar in orderedBars {
    guard layout.memory(barIndex: bar.barIndex),
      layout.prefetchable(barIndex: bar.barIndex) == bar.prefetchable,
      bar.fits(count: count), bar.perVirtualFunctionBytes % systemPageBytes == 0,
      bar.assignedApertureBytes % systemPageBytes == 0,
      seenBars.insert(bar.barIndex).inserted
    else { return nil }
  }
  return orderedBars
}

/// One upstream memory aperture already assigned to one SR-IOV VF BAR. The
/// base and length are trusted resource-composition evidence, never bytes a
/// physical function or its driver supplied. `systemPageBytes` is the exact
/// SR-IOV System Page Size selected for the physical function: both the
/// aperture and every VF slice are architecturally aligned in that unit.
/// Every enabled VF receives one consecutive `perVirtualFunctionBytes` slice
/// of this aperture in VF order; any tail after the enabled count remains
/// upstream resource, not a device aperture. `prefetchable` is the exact VF
/// BAR memory-type bit carried through to registry aperture evidence.
public struct PciSriovBarWindow: Equatable, Sendable {
  public let barIndex: UInt8
  public let prefetchable: Bool
  public let aperture: DeviceRange
  public let perVirtualFunctionBytes: UInt64
  public let systemPageBytes: UInt64

  public init?(
    barIndex: UInt8, prefetchable: Bool, aperture: DeviceRange,
    perVirtualFunctionBytes: UInt64, systemPageBytes: UInt64
  ) {
    guard systemPageBytes >= 4_096, systemPageBytes <= UInt64(1) << 43,
      systemPageBytes & (systemPageBytes - 1) == 0,
      barIndex < 6, aperture.valid(), deviceAligned(aperture.base, systemPageBytes),
      aperture.length % systemPageBytes == 0, perVirtualFunctionBytes != 0,
      perVirtualFunctionBytes % systemPageBytes == 0, perVirtualFunctionBytes <= aperture.length
    else { return nil }
    self.barIndex = barIndex
    self.prefetchable = prefetchable
    self.aperture = aperture
    self.perVirtualFunctionBytes = perVirtualFunctionBytes
    self.systemPageBytes = systemPageBytes
  }

  public func fits(count: UInt16) -> Bool {
    let (required, overflow) = perVirtualFunctionBytes.multipliedReportingOverflow(
      by: UInt64(count))
    return !overflow && required <= aperture.length
  }

  /// The exact consecutive slice of one zero-based VF index, or nil when the
  /// window cannot represent the complete enabled count. Multiplication cannot
  /// overflow after `fits` has proved the whole count inside the aperture.
  public func range(forVirtualFunction index: UInt16, count: UInt16) -> DeviceRange? {
    guard count != 0, index < count, fits(count: count) else { return nil }
    let offset = perVirtualFunctionBytes * UInt64(index)
    return DeviceRange(base: aperture.base + offset, length: perVirtualFunctionBytes)
  }
}

/// One memory aperture of one virtual function. The range and prefetchable
/// memory type are exact MMIO resource evidence for registry publication; the
/// range is not a CPU mapping.
public struct PciVirtualFunctionBarAssignment: Equatable, Sendable {
  public let barIndex: UInt8
  public let prefetchable: Bool
  public let range: DeviceRange

  public init?(barIndex: UInt8, prefetchable: Bool, range: DeviceRange) {
    guard barIndex < 6, range.valid() else { return nil }
    self.barIndex = barIndex
    self.prefetchable = prefetchable
    self.range = range
  }
}

/// The registry facts of one virtual function that passed validation. Stable
/// identity, IOMMU grouping and slot construction remain kernel enumeration
/// work; this plan carries exactly what the PCI family must publish. `bars`
/// is empty until the serialized resource composition attaches exact upstream
/// aperture slices with `pciSriovAssignVirtualFunctionBars`.
public struct PciVirtualFunctionNodePlan: Equatable, Sendable {
  public let index: UInt16
  public let requester: UInt16
  public let deviceID: UInt16
  public let bars: [PciVirtualFunctionBarAssignment]

  public init(
    index: UInt16, requester: UInt16, deviceID: UInt16,
    bars: [PciVirtualFunctionBarAssignment] = []
  ) {
    self.index = index
    self.requester = requester
    self.deviceID = deviceID
    self.bars = bars
  }
}

/// Convert one validated VF publication plan into the fixed inline MMIO
/// aperture list a hardware registry node carries. The conversion is itself
/// fail-closed because registry records cannot represent a malformed or
/// noncanonical plan: assignments must already be sorted by BAR number, have
/// no duplicate BAR and occupy disjoint memory. `displayController` is trusted
/// class evidence for the VF; following ordinary PCI aperture publication,
/// only a prefetchable BAR of a display controller becomes write-combining
/// framebuffer aperture evidence.
public func pciSriovVirtualFunctionMmioApertures(
  _ plan: PciVirtualFunctionNodePlan, displayController: Bool
) -> MmioApertureList? {
  guard plan.bars.count <= 6 else { return nil }
  var apertures = MmioApertureList()
  for position in plan.bars.indices {
    let bar = plan.bars[position]
    if position != plan.bars.startIndex {
      guard plan.bars[position - 1].barIndex < bar.barIndex else { return nil }
    }
    for otherPosition in plan.bars.indices {
      guard otherPosition > position else { continue }
      if bar.range.overlaps(plan.bars[otherPosition].range) { return nil }
    }
    guard
      apertures.append(
        MmioAperture(range: bar.range, frameBuffer: displayController && bar.prefetchable))
    else { return nil }
  }
  guard !apertures.overflowed else { return nil }
  return apertures
}

/// Attach the exact VF BAR resource slices of one completed enablement to
/// its ascending node plans. `windows` names every memory VF BAR the same
/// validation admitted; unused or absent VF BARs remain absent rather than
/// acquiring invented zero resources. The input order of windows is not
/// publication order: each VF's assignments are sorted by BAR number so two
/// compositions cannot publish different resource evidence from the same
/// hardware shape. Nil means duplicate, overlapping, malformed or
/// mixed-page-size windows, malformed or non-ascending VF plans, or a window
/// that cannot represent every VF; no partial plan is produced.
public func pciSriovAssignVirtualFunctionBars(
  _ virtualFunctions: [PciVirtualFunctionNodePlan], windows: [PciSriovBarWindow]
) -> [PciVirtualFunctionNodePlan]? {
  guard !virtualFunctions.isEmpty, virtualFunctions.count <= Int(UInt16.max),
    windows.count <= 6
  else { return nil }
  let count = UInt16(virtualFunctions.count)
  var seenRequesters = Set<UInt16>()
  seenRequesters.reserveCapacity(virtualFunctions.count)
  let deviceID = virtualFunctions[0].deviceID
  for (position, function) in virtualFunctions.enumerated() {
    guard function.index == UInt16(position), function.deviceID == deviceID,
      seenRequesters.insert(function.requester).inserted
    else { return nil }
  }
  let orderedWindows = windows.sorted { $0.barIndex < $1.barIndex }
  for position in orderedWindows.indices {
    let window = orderedWindows[position]
    guard window.fits(count: count) else { return nil }
    if position != orderedWindows.startIndex {
      let previous = orderedWindows[position - 1]
      guard previous.barIndex != window.barIndex,
        previous.systemPageBytes == window.systemPageBytes
      else { return nil }
    }
    for otherPosition in orderedWindows.indices {
      guard otherPosition > position else { continue }
      if window.aperture.overlaps(orderedWindows[otherPosition].aperture) { return nil }
    }
  }
  var assignedPlans: [PciVirtualFunctionNodePlan] = []
  assignedPlans.reserveCapacity(virtualFunctions.count)
  for function in virtualFunctions {
    var assignments: [PciVirtualFunctionBarAssignment] = []
    assignments.reserveCapacity(orderedWindows.count)
    for window in orderedWindows {
      guard let range = window.range(forVirtualFunction: function.index, count: count)
      else { return nil }
      guard
        let assignment = PciVirtualFunctionBarAssignment(
          barIndex: window.barIndex, prefetchable: window.prefetchable, range: range)
      else { return nil }
      assignments.append(assignment)
    }
    assignedPlans.append(
      PciVirtualFunctionNodePlan(
        index: function.index, requester: function.requester, deviceID: function.deviceID,
        bars: assignments))
  }
  return assignedPlans
}

public enum PciSriovEnablement: Equatable, Sendable {
  /// Validation failed: nothing may be written and no VF node may appear.
  case refuse
  /// The manager may run this exact serialized composition. The page word is
  /// one-hot, NumVFs is written before VF Enable/VF Memory Space Enable, the
  /// composition waits the architected 100 ms after setting both, and child
  /// nodes are published only in ascending VF order. `bars` is the validated
  /// BAR-numbered capacity evidence, sorted by BAR number, that a completed
  /// transition must use when subdividing upstream apertures.
  case enable(
    systemPageSize: UInt32, count: UInt16, bars: [PciSriovBar],
    virtualFunctions: [PciVirtualFunctionNodePlan])
}

/// Validate one complete SR-IOV enable request. `bars` contains only memory
/// VF BARs that the PF driver requires; absent/unneeded BARs are not inputs.
/// Duplicate BAR numbers are malformed evidence because capacity for one VF
/// BAR can never substitute for another. Per-VF slices and aperture lengths
/// must be multiples of the exact system page selected above, never merely
/// 4 KiB quantities. The composition must reread First VF Offset and VF
/// Stride after writing NumVFs and pass those exact values here before
/// changing VF Enable.
public func pciSriovEnablement(
  capability: PciSriovCapability, physicalFunction: UInt16, count: UInt16,
  firstVFOffset: UInt16, vfStride: UInt16, hostPageBytes: UInt64,
  subordinateBus: UInt8, bars: [PciSriovBar]
) -> PciSriovEnablement {
  guard let page = capability.systemPageSizeWord(hostPageBytes: hostPageBytes),
    let systemPageBytes = pciSriovSystemPageBytes(systemPageSize: page),
    let geometry = PciSriovGeometry(
      capability: capability, physicalFunction: physicalFunction, count: count,
      firstVFOffset: firstVFOffset, vfStride: vfStride),
    geometry.fitsBusWindow(subordinateBus: subordinateBus)
  else { return .refuse }
  guard let orderedBars = pciSriovValidatedBars(
    bars, count: count, systemPageBytes: systemPageBytes, layout: capability.vfBarLayout)
  else { return .refuse }
  let virtualFunctions = geometry.requesters.enumerated().map { index, requester in
    PciVirtualFunctionNodePlan(
      index: UInt16(index), requester: requester, deviceID: capability.vfDeviceID)
  }
  return .enable(
    systemPageSize: page, count: count, bars: orderedBars, virtualFunctions: virtualFunctions)
}

/// One resizable-BAR entry. In the PCIe encoding bit n of the supported-size
/// mask names 2^(n + 20) bytes. The capability register's 28 size bits make
/// the architected encodings 0...27 (1 MiB through 128 TiB); encodings 28...31
/// of the five-bit control field are outside every architected support vector.
public struct PciResizableBar: Equatable, Sendable {
  public let barIndex: UInt8
  public let supportedSizes: UInt32

  public init?(barIndex: UInt8, supportedSizes: UInt32) {
    // The 32-bit capability register carries size support in bits 4...31,
    // which this shifted vector represents as bits 0...27. Bits 28...31 are
    // not architecturally representable support and must not become a
    // reserved control encoding through this policy interface.
    guard barIndex < 6, supportedSizes != 0, supportedSizes & 0xf000_0000 == 0 else { return nil }
    self.barIndex = barIndex
    self.supportedSizes = supportedSizes
  }

  public static func bytes(forEncoding encoding: UInt8) -> UInt64? {
    guard encoding < 28 else { return nil }
    return UInt64(1) << (UInt32(encoding) + 20)
  }

  public static func encoding(forBytes bytes: UInt64) -> UInt8? {
    guard bytes >= 1 << 20, bytes <= UInt64(1) << 47,
      bytes & (bytes - 1) == 0
    else { return nil }
    let log2 = bytes.trailingZeroBitCount
    return UInt8(log2 - 20)
  }

  public func supports(bytes: UInt64) -> Bool {
    guard let encoding = Self.encoding(forBytes: bytes) else { return false }
    return supportedSizes & (UInt32(1) << encoding) != 0
  }
}

public enum PciResizableBarDecision: Equatable, Sendable {
  /// The largest supported size the platform allows is already selected.
  case alreadyLargest(bytes: UInt64)
  /// Program this exact size encoding and byte count while the function is
  /// still in enumeration, before any driver receives its slot.
  case resize(barIndex: UInt8, encoding: UInt8, bytes: UInt64)
  /// No architected supported size fits the platform aperture, or enumeration
  /// has already passed the point where a resize is safe. The BAR remains
  /// unchanged rather than being partially reprogrammed.
  case leaveUnchanged
}

/// Choose the largest size the platform allows (DeviceKit.md section 10.1).
/// `platformMaximumBytes` is the trusted intersection of the BAR's upstream
/// window, host bridge decoding limit and platform policy. Resizing is only
/// valid during enumeration; once a driver has the slot the manager leaves
/// the BAR alone because the address-space change can invalidate DMA and
/// MMIO records the kernel has already published.
public func pciResizableBarDecision(
  capability: PciResizableBar, currentBytes: UInt64,
  platformMaximumBytes: UInt64, duringEnumeration: Bool
) -> PciResizableBarDecision {
  guard duringEnumeration, platformMaximumBytes != 0 else { return .leaveUnchanged }

  var selected: UInt8?
  var bit: UInt8 = 31
  while true {
    if capability.supportedSizes & (UInt32(1) << bit) != 0,
      let bytes = PciResizableBar.bytes(forEncoding: bit), bytes <= platformMaximumBytes
    {
      selected = bit
      break
    }
    if bit == 0 { break }
    bit -= 1
  }
  guard let encoding = selected, let bytes = PciResizableBar.bytes(forEncoding: encoding)
  else { return .leaveUnchanged }
  if bytes == currentBytes { return .alreadyLargest(bytes: bytes) }
  return .resize(barIndex: capability.barIndex, encoding: encoding, bytes: bytes)
}

extension PciResizableBar {
  /// The policy view of one trusted enumeration entry. The conversion is
  /// field-preserving: it does not reinterpret the size vector or invent a
  /// current size, and malformed entry evidence cannot reach this type
  /// because discovery construction has already rejected it.
  public init?(facts: PciResizableBarEntryFacts) {
    self.init(barIndex: facts.barIndex, supportedSizes: facts.supportedSizes)
  }
}

/// Apply the resizable-BAR policy directly to trusted enumeration facts.
/// Current size is the immutable enumeration sample carried with the entry;
/// the mediated programmer rereads the mutable control dword if composition
/// elects the resulting resize. Unknown or absent BAR evidence is exact
/// no-op evidence, never a guessed default size.
public func pciResizableBarDecision(
  facts: PciResizableBarConfigurationFacts, barIndex: UInt8,
  platformMaximumBytes: UInt64, duringEnumeration: Bool
) -> PciResizableBarDecision {
  guard let entry = facts.capability?.entries.entry(forBar: barIndex),
    let capability = PciResizableBar(facts: entry),
    let currentBytes = entry.currentBytes
  else { return .leaveUnchanged }
  return pciResizableBarDecision(
    capability: capability, currentBytes: currentBytes,
    platformMaximumBytes: platformMaximumBytes, duringEnumeration: duringEnumeration)
}

/// Apply the same resize policy to trusted VF Resizable BAR enumeration
/// facts. The platform maximum is the trusted upstream aperture available
/// to the SR-IOV VF BAR, not the physical function's own BAR window.
public func pciVfResizableBarDecision(
  facts: PciResizableBarConfigurationFacts, barIndex: UInt8,
  platformMaximumBytes: UInt64, duringEnumeration: Bool
) -> PciResizableBarDecision {
  guard let entry = facts.vfCapability?.entries.entry(forBar: barIndex),
    let capability = PciResizableBar(facts: entry),
    let currentBytes = entry.currentBytes
  else { return .leaveUnchanged }
  return pciResizableBarDecision(
    capability: capability, currentBytes: currentBytes,
    platformMaximumBytes: platformMaximumBytes, duringEnumeration: duringEnumeration)
}


extension PciL1SubstateTimingCapability {
  /// Re-validate trusted enumeration evidence as the timing input used by
  /// `pciL12TimingProgram`. A capability whose aggregate L1 PM Substates
  /// Supported bit is clear has no meaningful timing fields and produces no
  /// timing input rather than a zero-valued capability.
  public init?(facts: PciL1SubstateCapabilityFacts) {
    guard facts.l1PmSubstatesSupported else { return nil }
    self.init(capabilityWord: facts.capabilityRegister)
  }
}

extension PciL1SubstateConfigurationFacts {
  /// The timing view of exact enumeration evidence, nil when the function
  /// has no L1 PM Substates capability, aggregate support is absent or the
  /// capability encoding is not valid timing evidence.
  public var timingCapability: PciL1SubstateTimingCapability? {
    guard let capability else { return nil }
    return PciL1SubstateTimingCapability(facts: capability)
  }
}

/// Decoded L1 PM Substates capability timing fields. The capability bit
/// (bit 4) is mandatory evidence that the remaining fields are meaningful.
/// T_POWER_ON scale 3 is reserved and rejects the sample fail-closed.
public struct PciL1SubstateTimingCapability: Equatable, Sendable {
  public let commonModeRestoreMicroseconds: UInt8
  public let powerOnScale: UInt8
  public let powerOnValue: UInt8

  public init?(capabilityWord: UInt32) {
    guard capabilityWord & 0x10 != 0 else { return nil }
    let scale = UInt8((capabilityWord >> 16) & 0x3)
    guard scale != 3 else { return nil }
    commonModeRestoreMicroseconds = UInt8((capabilityWord >> 8) & 0xff)
    powerOnScale = scale
    powerOnValue = UInt8((capabilityWord >> 19) & 0x1f)
  }

  public var powerOnMicroseconds: UInt32 {
    let unit: UInt32 = powerOnScale == 0 ? 2 : powerOnScale == 1 ? 10 : 100
    return unit * UInt32(powerOnValue)
  }
}

/// Exact L1.2 timing fields programmed into both ports. `control1` contains
/// only Common_Mode_Restore_Time and LTR_L1.2_THRESHOLD bits; `control2`
/// contains only T_POWER_ON bits. Enable bits are deliberately absent because
/// PCIe requires them to be changed in the prescribed parent/child order.
public struct PciL12TimingProgram: Equatable, Sendable {
  public let control1: UInt32
  public let control2: UInt32
  public let commonModeRestoreMicroseconds: UInt8
  public let powerOnMicroseconds: UInt32
  public let thresholdNanoseconds: UInt64

  public init(
    control1: UInt32, control2: UInt32, commonModeRestoreMicroseconds: UInt8,
    powerOnMicroseconds: UInt32, thresholdNanoseconds: UInt64
  ) {
    self.control1 = control1
    self.control2 = control2
    self.commonModeRestoreMicroseconds = commonModeRestoreMicroseconds
    self.powerOnMicroseconds = powerOnMicroseconds
    self.thresholdNanoseconds = thresholdNanoseconds
  }
}

/// Calculate the exact L1.2 timing program for one link. PCIe requires the
/// larger Common_Mode_Restore_Time and the larger T_POWER_ON time of the two
/// ports. When equal, the downstream port's encoding is chosen
/// deterministically; both encodings denote the same time. LTR_L1.2_THRESHOLD
/// is the L0→L1.2→L0 transition time: bounded T_POWER_OFF (2 µs), minimum
/// T_L1.2 (4 µs), common-mode restore and T_POWER_ON, rounded up to the
/// architected threshold encoding so the link never enters L1.2 too early.
public func pciL12TimingProgram(
  upstream: PciL1SubstateTimingCapability,
  downstream: PciL1SubstateTimingCapability
) -> PciL12TimingProgram? {
  let common = max(
    upstream.commonModeRestoreMicroseconds, downstream.commonModeRestoreMicroseconds)
  let powerSource = upstream.powerOnMicroseconds > downstream.powerOnMicroseconds
    ? upstream : downstream
  let power = powerSource.powerOnMicroseconds
  let thresholdMicroseconds = UInt64(2 + 4) + UInt64(common) + UInt64(power)
  let thresholdNanoseconds = thresholdMicroseconds * 1_000

  var thresholdScale: UInt8 = 0
  var unit: UInt64 = 1
  var thresholdValue = thresholdNanoseconds
  while thresholdScale < 5, thresholdNanoseconds > unit * 0x3ff {
    thresholdScale += 1
    unit = thresholdScale == 1 ? 32 : unit * 32
    thresholdValue = (thresholdNanoseconds + unit - 1) / unit
  }
  if thresholdScale == 5, thresholdNanoseconds > unit * 0x3ff {
    thresholdValue = 0x3ff
  }

  let control1 = UInt32(common) << 8 | UInt32(thresholdValue) << 16
    | UInt32(thresholdScale) << 29
  let control2 = UInt32(powerSource.powerOnScale) | UInt32(powerSource.powerOnValue) << 3
  return PciL12TimingProgram(
    control1: control1, control2: control2,
    commonModeRestoreMicroseconds: common, powerOnMicroseconds: power,
    thresholdNanoseconds: thresholdNanoseconds)
}

/// The exact L1 PM Substates feature intersection of one link. Support is
/// meaningful only when both ports implement the capability and both set the
/// architecture's aggregate L1 PM Substates Supported bit. `timing` exists
/// when either PCI-PM or ASPM L1.2 survives that intersection; it is the
/// single timing program both ports must carry before L1.2 is enabled.
public struct PciL1SubstateLinkSupport: Equatable, Sendable {
  public let pciPmL11: Bool
  public let pciPmL12: Bool
  public let aspmL11: Bool
  public let aspmL12: Bool
  public let timing: PciL12TimingProgram?

  public init(
    pciPmL11: Bool, pciPmL12: Bool, aspmL11: Bool, aspmL12: Bool,
    timing: PciL12TimingProgram?
  ) {
    self.pciPmL11 = pciPmL11
    self.pciPmL12 = pciPmL12
    self.aspmL11 = aspmL11
    self.aspmL12 = aspmL12
    self.timing = timing
  }

  /// True when no link substate feature survives the intersection.
  public var isEmpty: Bool {
    !pciPmL11 && !pciPmL12 && !aspmL11 && !aspmL12
  }
}

/// Intersect trusted L1 PM Substates enumeration facts for the two ends of
/// one link. ASPM L1.2 additionally requires LTR evidence for the whole path
/// because its entry predicate is the programmed LTR_L1.2_THRESHOLD; PCI-PM
/// L1.2 does not use that ASPM latency mechanism. The result is decision
/// evidence only: device-class policy, acceptable-latency checks and the
/// ordered register writes remain PCI-family composition obligations.
public func pciL1SubstateLinkSupport(
  upstream: PciL1SubstateConfigurationFacts,
  downstream: PciL1SubstateConfigurationFacts,
  downstreamLtrPath: Bool
) -> PciL1SubstateLinkSupport {
  guard let upstreamCapability = upstream.capability,
    let downstreamCapability = downstream.capability,
    upstreamCapability.l1PmSubstatesSupported,
    downstreamCapability.l1PmSubstatesSupported
  else {
    return PciL1SubstateLinkSupport(
      pciPmL11: false, pciPmL12: false, aspmL11: false, aspmL12: false, timing: nil)
  }

  let pciPmL11 = upstreamCapability.pciPmL11Supported && downstreamCapability.pciPmL11Supported
  let pciPmL12 = upstreamCapability.pciPmL12Supported && downstreamCapability.pciPmL12Supported
  let aspmL11 = upstreamCapability.aspmL11Supported && downstreamCapability.aspmL11Supported
  let aspmL12 = downstreamLtrPath
    && upstreamCapability.aspmL12Supported && downstreamCapability.aspmL12Supported

  var timing: PciL12TimingProgram?
  if pciPmL12 || aspmL12,
    let upstreamTiming = upstream.timingCapability,
    let downstreamTiming = downstream.timingCapability
  {
    timing = pciL12TimingProgram(upstream: upstreamTiming, downstream: downstreamTiming)
  }
  return PciL1SubstateLinkSupport(
    pciPmL11: pciPmL11, pciPmL12: pciPmL12, aspmL11: aspmL11, aspmL12: aspmL12,
    timing: timing)
}

// PCIe ATS/PRI/PASID feature admission for shared virtual addressing
// (DeviceKit.md section 10.1, Tarwin.md section 13.12). This is exact
// decision logic over trusted capability and platform facts. The serialized
// PCI-family composition owns the register writes, IOMMU driver binding and
// verification readbacks.

/// Presence of the PCIe Address Translation Services capability. The
/// capability has no DeviceKit policy input beyond presence: ATS either is
/// available to the function or SVA cannot be enabled for it.
public struct PciAtsCapability: Equatable, Sendable {
  public init() {}
}

/// The trusted Page Request Interface capacity of one function. Capacity
/// zero cannot service device page faults, so it is not a usable PRI
/// capability for shared virtual addressing.
public struct PciPriCapability: Equatable, Sendable {
  public let outstandingPageRequestCapacity: UInt32

  public init?(outstandingPageRequestCapacity: UInt32) {
    guard outstandingPageRequestCapacity != 0 else { return nil }
    self.outstandingPageRequestCapacity = outstandingPageRequestCapacity
  }
}

/// The trusted PASID width of one function. PCIe's architected PASID space
/// is 20 bits; a width outside 1...20 cannot be a usable SVA capability.
public struct PciPasidCapability: Equatable, Sendable {
  public let maximumWidthBits: UInt8

  public init?(maximumWidthBits: UInt8) {
    guard maximumWidthBits >= 1, maximumWidthBits <= 20 else { return nil }
    self.maximumWidthBits = maximumWidthBits
  }
}

/// The three PCIe capabilities a function must have for shared virtual
/// addressing. Capability absence is represented explicitly rather than as
/// a zero-width or zero-capacity value.
public struct PciSvaCapabilities: Equatable, Sendable {
  public let ats: PciAtsCapability?
  public let pri: PciPriCapability?
  public let pasid: PciPasidCapability?

  public init(
    ats: PciAtsCapability?, pri: PciPriCapability?, pasid: PciPasidCapability?
  ) {
    self.ats = ats
    self.pri = pri
    self.pasid = pasid
  }

  /// Reduce kernel enumeration's exact register facts to the capability
  /// admission input. Dynamic enable/status state remains in the kernel
  /// facts for fencing policy; it is not capability evidence. A zero-width
  /// PASID capability admits only untagged PASID zero, so it is the same
  /// refusal as absence for shared virtual addressing.
  public init(configurationFacts facts: PciSvaConfigurationFacts) {
    self.init(
      ats: facts.ats == nil ? nil : PciAtsCapability(),
      pri: facts.pri.flatMap {
        PciPriCapability(outstandingPageRequestCapacity: $0.outstandingPageRequestCapacity)
      },
      pasid: facts.pasid.flatMap { PciPasidCapability(maximumWidthBits: $0.maximumWidthBits) })
  }
}

/// Trusted root-complex/IOMMU and ACS facts for the function's path. A
/// PASID width of zero means the platform has no PASID support. Widths above
/// PCIe's 20-bit architected space are malformed evidence and rejected.
public struct PciSvaPlatformSupport: Equatable, Sendable {
  public let supportsAts: Bool
  public let supportsPri: Bool
  public let pasidWidthBits: UInt8
  public let acsBlocksTranslation: Bool

  public init?(
    supportsAts: Bool, supportsPri: Bool, pasidWidthBits: UInt8,
    acsBlocksTranslation: Bool
  ) {
    guard pasidWidthBits <= 20 else { return nil }
    self.supportsAts = supportsAts
    self.supportsPri = supportsPri
    self.pasidWidthBits = pasidWidthBits
    self.acsBlocksTranslation = acsBlocksTranslation
  }
}

public enum PciSvaUnavailability: Equatable, Sendable {
  case missingAts
  case atsUnsupportedByPlatform
  case missingPri
  case priUnsupportedByPlatform
  case missingPasid
  case pasidUnsupportedByPlatform
  case acsBlocksTranslation
  case invalidPageRequestAllocation
}

/// The exact order in which the PCI family enables SVA features. PASID and
/// page requests are enabled before address translation; composition must
/// also keep ATS disabled to a PASID until `SvaDomain.bind` has installed
/// that PASID's process page tables in the IOMMU.
public enum PciSvaEnableStep: UInt8, Equatable, Sendable {
  case programPasidWidth = 0
  case enablePasid = 1
  case allocatePageRequests = 2
  case enablePageRequests = 3
  case enableAddressTranslation = 4
}

/// The exact reverse teardown order. ATS goes first so no new translated
/// traffic can be generated while PRI and PASID are still being dismantled;
/// PASID teardown remains tied to `SvaDomain` retirement completing.
public enum PciSvaDisableStep: UInt8, Equatable, Sendable {
  case disableAddressTranslation = 0
  case disablePageRequests = 1
  case releasePageRequestAllocation = 2
  case disablePasid = 3
}

public struct PciSvaEnablement: Equatable, Sendable {
  public let pasidWidthBits: UInt8
  public let outstandingPageRequests: UInt32
  public let enableSteps: [PciSvaEnableStep]
  public let disableSteps: [PciSvaDisableStep]

  public init?(pasidWidthBits: UInt8, outstandingPageRequests: UInt32) {
    guard pasidWidthBits >= 1, pasidWidthBits <= 20, outstandingPageRequests != 0
    else { return nil }
    self.pasidWidthBits = pasidWidthBits
    self.outstandingPageRequests = outstandingPageRequests
    self.enableSteps = [
      .programPasidWidth, .enablePasid, .allocatePageRequests,
      .enablePageRequests, .enableAddressTranslation,
    ]
    self.disableSteps = [
      .disableAddressTranslation, .disablePageRequests,
      .releasePageRequestAllocation, .disablePasid,
    ]
  }
}

public enum PciSvaFeatureDecision: Equatable, Sendable {
  /// The family does not need shared virtual addressing. DeviceKit neither
  /// enables nor requires the three capabilities for such a driver.
  case notRequired
  /// SVA is needed but unavailable. Every independent defect is reported in
  /// canonical order so the refusal is diagnosable rather than lossy.
  case unavailable([PciSvaUnavailability])
  /// Enable the exact width/allocation in the type's mandated order.
  case enable(PciSvaEnablement)
}

/// Decide whether the PCI family may enable shared virtual addressing for
/// one function. `requestedOutstandingPageRequests` is family policy input;
/// it must be nonzero and no larger than the function's trusted capacity.
/// The selected PASID width is the widest width both ends support: narrowing
/// unnecessarily would make the kernel's PASID allocation space depend on
/// the first device that happened to bind, while exceeding either end would
/// produce TLPs the receiver cannot interpret (DV-062).
public func pciSvaFeatureDecision(
  familyNeedsSva: Bool,
  capabilities: PciSvaCapabilities,
  platform: PciSvaPlatformSupport,
  requestedOutstandingPageRequests: UInt32
) -> PciSvaFeatureDecision {
  guard familyNeedsSva else { return .notRequired }
  var unavailable: [PciSvaUnavailability] = []

  if capabilities.ats == nil { unavailable.append(.missingAts) }
  if !platform.supportsAts { unavailable.append(.atsUnsupportedByPlatform) }
  if capabilities.pri == nil { unavailable.append(.missingPri) }
  if !platform.supportsPri { unavailable.append(.priUnsupportedByPlatform) }
  if capabilities.pasid == nil { unavailable.append(.missingPasid) }
  if platform.pasidWidthBits == 0 { unavailable.append(.pasidUnsupportedByPlatform) }
  if platform.acsBlocksTranslation { unavailable.append(.acsBlocksTranslation) }
  if requestedOutstandingPageRequests == 0 {
    unavailable.append(.invalidPageRequestAllocation)
  } else if let pri = capabilities.pri,
    requestedOutstandingPageRequests > pri.outstandingPageRequestCapacity
  {
    unavailable.append(.invalidPageRequestAllocation)
  }
  guard unavailable.isEmpty, let pasid = capabilities.pasid
  else { return .unavailable(unavailable) }

  let width = min(pasid.maximumWidthBits, platform.pasidWidthBits)
  // Validation above makes construction total; keep the exact failure joined
  // to input validation rather than trapping in library policy code.
  guard let enablement = PciSvaEnablement(
    pasidWidthBits: width,
    outstandingPageRequests: requestedOutstandingPageRequests)
  else { return .unavailable([.invalidPageRequestAllocation]) }
  return .enable(enablement)
}
