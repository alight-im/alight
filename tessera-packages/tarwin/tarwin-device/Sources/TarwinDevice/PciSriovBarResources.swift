// PCIe SR-IOV VF BAR sizing and aperture programming (DeviceKit.md section
// 10.1). Discovery records the raw registers but deliberately does not write
// them. This primitive is the serialized resource-composition step that runs
// after VF Enable/VF Memory Space Enable have been fenced and before the
// feature programmer makes any virtual function visible.
//
// Sizing follows the ordinary PCI base-register probe while preserving every
// original dword. Assignment writes the exact upstream aperture base the PCI
// family selected; it does not choose that aperture, scan virtual functions
// or publish registry nodes. Nothing here allocates or sleeps.

/// One implemented VF BAR whose size was measured while VF decode was off.
/// `bytes` is the architected size of one VF's aperture, not the aggregate
/// aperture of all VFs. The aggregate resource assignment is a whole number
/// of these consecutive slices.
public struct PciSriovSizedBar: Equatable, Sendable {
  public let barIndex: UInt8
  public let wide: Bool
  public let prefetchable: Bool
  public let bytes: UInt64

  public init?(barIndex: UInt8, wide: Bool, prefetchable: Bool, bytes: UInt64) {
    guard barIndex < 6, bytes >= 16, bytes & (bytes - 1) == 0 else { return nil }
    if wide {
      guard barIndex < 5 else { return nil }
    }
    self.barIndex = barIndex
    self.wide = wide
    self.prefetchable = prefetchable
    self.bytes = bytes
  }
}

/// Fixed inline storage for the implemented VF BARs of one physical
/// function. Insertion order is evidence order; consumers which touch
/// registers iterate by BAR number so host input order cannot change the
/// hardware sequence.
public struct PciSriovSizedBarSet: Equatable, Sendable {
  private var entries = InlineArray<6, PciSriovSizedBar?>(repeating: nil)
  public private(set) var count = 0

  public init() {}

  @discardableResult
  public mutating func insert(_ bar: PciSriovSizedBar) -> Bool {
    guard count < 6, bar.barIndex < 6 else { return false }
    for index in 0..<count where entries[index]?.barIndex == bar.barIndex {
      return false
    }
    entries[count] = bar
    count += 1
    return true
  }

  public subscript(ordinal index: Int) -> PciSriovSizedBar? {
    index >= 0 && index < count ? entries[index] : nil
  }

  public func bar(for index: UInt8) -> PciSriovSizedBar? {
    for ordinal in 0..<count {
      if let bar = entries[ordinal], bar.barIndex == index { return bar }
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

/// One upstream memory aperture selected for one VF BAR. The base is the
/// base of the first VF's slice; later VF slices are consecutive multiples
/// of that BAR's measured per-VF size. `range.length` is the complete
/// upstream reservation and may be larger than the enabled count requires;
/// the tail remains upstream resource rather than device aperture.
public struct PciSriovBarAperture: Equatable, Sendable {
  public let barIndex: UInt8
  public let range: DeviceRange

  public init?(barIndex: UInt8, range: DeviceRange) {
    guard barIndex < 6, range.valid() else { return nil }
    self.barIndex = barIndex
    self.range = range
  }
}

/// Fixed inline aperture evidence for assignment. Duplicate BAR numbers are
/// contradictory evidence because one VF BAR register cannot have two base
/// addresses.
public struct PciSriovBarApertureSet: Equatable, Sendable {
  private var entries = InlineArray<6, PciSriovBarAperture?>(repeating: nil)
  public private(set) var count = 0

  public init() {}

  @discardableResult
  public mutating func insert(_ aperture: PciSriovBarAperture) -> Bool {
    guard count < 6, aperture.barIndex < 6 else { return false }
    for index in 0..<count where entries[index]?.barIndex == aperture.barIndex {
      return false
    }
    entries[count] = aperture
    count += 1
    return true
  }

  public subscript(ordinal index: Int) -> PciSriovBarAperture? {
    index >= 0 && index < count ? entries[index] : nil
  }

  public func aperture(for index: UInt8) -> PciSriovBarAperture? {
    for ordinal in 0..<count {
      if let aperture = entries[ordinal], aperture.barIndex == index { return aperture }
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

public enum PciSriovBarResourceRejection: Error, Equatable, Sendable {
  /// VF Enable or VF Memory Space Enable is still set. Sizing or changing a
  /// base register in that state is not owned by the resource transition.
  case vfDecodeEnabled
  /// Live control/status evidence contradicts the architected bits or the
  /// immutable capability shape.
  case malformedControl
  /// A BAR's hardwired memory shape or sizing behavior contradicts the
  /// trusted enumeration evidence.
  case malformedBar
  /// Assignment was requested before this machine completed the sizing
  /// operation whose evidence it must use.
  case unmeasured
  /// A synchronous configuration transaction did not complete or exact
  /// readback did not contain the value the architecture requires.
  case transactionFault
  /// The aperture evidence is malformed, overlapping, misaligned, incomplete
  /// or inconsistent with the measured BAR set.
  case invalidAperture
}

/// Serialized sizing and aperture programming for the six VF BARs of one
/// physical function. The caller owns hotplug/configuration exclusion and
/// lends the same mediated access used by the feature programmer only for
/// each synchronous operation, so a noncopyable configuration token can be
/// consumed by the enablement machine after resource assignment completes.
public struct PciSriovBarResources: ~Copyable {
  private static var vfEnable: UInt16 { 0x0001 }
  private static var vfMemorySpaceEnable: UInt16 { 0x0008 }
  private static var controlValidMask: UInt16 { 0x001f }
  private static var statusValidMask: UInt16 { 0x0001 }

  public let facts: PciSriovConfigurationFacts
  /// The measurement this machine completed, retained so assignment cannot
  /// be connected to a caller-restated subset or to another function's BARs.
  public private(set) var measuredBars: PciSriovSizedBarSet?
  private let capability: PciSriovCapabilityFacts

  public init?(facts: PciSriovConfigurationFacts) {
    guard let capability = facts.capability, capability.offset <= 0xfc0 else { return nil }
    self.facts = facts
    self.capability = capability
  }

  private var controlOffset: UInt32 { capability.offset + 8 }
  private var statusOffset: UInt32 { capability.offset + 10 }

  private func barOffset(_ index: UInt8) -> UInt32 {
    capability.offset + 0x24 + UInt32(index) * 4
  }

  private mutating func readControlStatus<Access: PciSriovConfigAccess & ~Copyable>(
    access: inout Access
  ) -> (control: UInt16, status: UInt16)? {
    guard let control = access.read16(controlOffset),
      let status = access.read16(statusOffset),
      control & ~Self.controlValidMask == 0,
      status & ~Self.statusValidMask == 0
    else { return nil }
    if !capability.migrationCapable {
      guard control & 0x0006 == 0, status == 0 else { return nil }
    }
    return (control, status)
  }

  private mutating func vfDecodeIsClear<Access: PciSriovConfigAccess & ~Copyable>(
    access: inout Access
  ) -> Result<Void, PciSriovBarResourceRejection> {
    guard let state = readControlStatus(access: &access) else { return .failure(.malformedControl) }
    guard state.control & (Self.vfEnable | Self.vfMemorySpaceEnable) == 0 else {
      return .failure(.vfDecodeEnabled)
    }
    return .success(())
  }

  /// Probe one dword with all ones and always attempt to restore its
  /// original value, including when the probe transaction itself fails. A
  /// failure is exact fault evidence; the operation never treats an
  /// uncertain write as success merely because a later read looks useful.
  private mutating func sizingMask<Access: PciSriovConfigAccess & ~Copyable>(
    access: inout Access, at offset: UInt32, original: UInt32
  ) -> UInt32? {
    let wroteProbe = access.write32(offset, 0xffff_ffff)
    let sampled = access.read32(offset)
    let restored = access.write32(offset, original)
    guard wroteProbe, let sampled, restored else { return nil }
    return sampled
  }

  /// Measure every implemented VF BAR. Unimplemented BARs are absent from
  /// the result rather than represented as zero-sized resources. The raw
  /// type/prefetchable bits must still have the shape trusted enumeration
  /// decoded; address bits are mutable evidence and are intentionally not
  /// compared. All original dwords are restored before the answer returns.
  public mutating func size<Access: PciSriovConfigAccess & ~Copyable>(
    access: inout Access
  ) -> Result<PciSriovSizedBarSet, PciSriovBarResourceRejection> {
    // A failed remeasure invalidates the prior measurement as assignment
    // authority. The composition must either complete one fresh exact probe or
    // stop; it cannot silently fall back to evidence taken before uncertain
    // configuration transactions.
    measuredBars = nil
    switch vfDecodeIsClear(access: &access) {
    case .failure(let rejection): return .failure(rejection)
    case .success: break
    }
    guard let layout = capability.vfBars.layout else { return .failure(.malformedBar) }

    var measured = PciSriovSizedBarSet()
    var index: UInt8 = 0
    while index < 6 {
      if layout.highDword(barIndex: index) || !layout.memory(barIndex: index) {
        index += 1
        continue
      }
      let offset = barOffset(index)
      guard let originalLow = access.read32(offset) else {
        return .failure(.transactionFault)
      }
      let enumeratedLow = capability.vfBars[Int(index)]
      guard originalLow & 0xf == enumeratedLow & 0xf else { return .failure(.malformedBar) }
      guard let sizeLow = sizingMask(access: &access, at: offset, original: originalLow) else {
        return .failure(.transactionFault)
      }

      let wide = layout.wide(barIndex: index)
      var highMask: UInt32 = 0
      var originalHigh: UInt32 = 0
      if wide {
        guard index < 5, let high = access.read32(offset + 4) else {
          return .failure(.transactionFault)
        }
        originalHigh = high
        guard let highSizing = sizingMask(access: &access, at: offset + 4, original: originalHigh) else {
          return .failure(.transactionFault)
        }
        highMask = highSizing
      }

      let lowMask = UInt64(sizeLow & ~UInt32(0xf))
      let mask =
        wide
        ? (UInt64(highMask) << 32) | lowMask
        : lowMask | 0xffff_ffff_0000_0000
      let implemented = wide ? mask != 0 : lowMask != 0
      if implemented {
        let bytes = ~mask &+ 1
        guard
          let bar = PciSriovSizedBar(
            barIndex: index, wide: wide,
            prefetchable: layout.prefetchable(barIndex: index), bytes: bytes),
          measured.insert(bar)
        else { return .failure(.malformedBar) }
      }
      index += wide ? 2 : 1
    }
    measuredBars = measured
    return .success(measured)
  }

  /// Validate then program the exact upstream aperture base of every
  /// implemented VF BAR. Coverage is exact: every measured BAR must have
  /// one aperture and no aperture may name another BAR. This is the same
  /// ownership rule as the SR-IOV enable composition — an implemented VF BAR
  /// left with stale firmware or probe state must never become decodable
  /// when VF Memory Space Enable is set.
  ///
  /// All validation completes before the first base-register write, so bad
  /// input produces no partial resource mutation. A transaction fault after
  /// mutation begins is hardware fault evidence; retrying the same operation
  /// is idempotent because the desired encoding is a function only of the
  /// immutable sized evidence and trusted aperture.
  public mutating func assign<Access: PciSriovConfigAccess & ~Copyable>(
    access: inout Access, _ apertures: PciSriovBarApertureSet,
    vfCount: UInt16, systemPageBytes: UInt64
  ) -> Result<Void, PciSriovBarResourceRejection> {
    switch vfDecodeIsClear(access: &access) {
    case .failure(let rejection): return .failure(rejection)
    case .success: break
    }
    guard let layout = capability.vfBars.layout else { return .failure(.malformedBar) }
    guard let sizedBars = measuredBars else { return .failure(.unmeasured) }
    guard vfCount != 0, vfCount <= capability.totalVFs,
      systemPageBytes >= 4_096, systemPageBytes <= UInt64(1) << 43,
      systemPageBytes & (systemPageBytes - 1) == 0,
      capability.supportedPageSizes
        & (UInt32(1) << UInt32(systemPageBytes.trailingZeroBitCount - 12)) != 0,
      apertures.count == sizedBars.count
    else { return .failure(.invalidAperture) }

    for ordinal in 0..<sizedBars.count {
      guard let bar = sizedBars[ordinal: ordinal] else { return .failure(.invalidAperture) }
      guard layout.memory(barIndex: bar.barIndex),
        layout.wide(barIndex: bar.barIndex) == bar.wide,
        layout.prefetchable(barIndex: bar.barIndex) == bar.prefetchable,
        let aperture = apertures.aperture(for: bar.barIndex)
      else { return .failure(.invalidAperture) }
      let range = aperture.range
      guard deviceAligned(range.base, systemPageBytes),
        deviceAligned(range.base, bar.bytes), range.length / bar.bytes >= UInt64(vfCount),
        bar.bytes % systemPageBytes == 0, range.length % systemPageBytes == 0
      else { return .failure(.invalidAperture) }
      if !bar.wide {
        // The end is exclusive and may be exactly 4 GiB. Compare lengths
        // instead of forming base + length: a malformed high range must be
        // rejection evidence, never arithmetic overflow in validation.
        guard range.base < UInt64(1) << 32,
          range.length <= (UInt64(1) << 32) - range.base
        else { return .failure(.invalidAperture) }
      }
    }
    for ordinal in 0..<apertures.count {
      guard let aperture = apertures[ordinal: ordinal] else { return .failure(.invalidAperture) }
      guard sizedBars.bar(for: aperture.barIndex) != nil else {
        return .failure(.invalidAperture)
      }
      for otherOrdinal in ordinal + 1..<apertures.count {
        guard let other = apertures[ordinal: otherOrdinal] else { return .failure(.invalidAperture) }
        if aperture.range.overlaps(other.range) { return .failure(.invalidAperture) }
      }
    }

    var barIndex: UInt8 = 0
    while barIndex < 6 {
      defer { barIndex += 1 }
      guard let aperture = apertures.aperture(for: barIndex),
        let bar = sizedBars.bar(for: barIndex)
      else { continue }
      let offset = barOffset(barIndex)
      let lowType: UInt32 = bar.wide ? 2 << 1 : 0
      let lowPrefetch: UInt32 = bar.prefetchable ? 8 : 0
      let low =
        (UInt32(truncatingIfNeeded: aperture.range.base) & ~UInt32(0xf))
        | lowType | lowPrefetch

      if bar.wide {
        let high = UInt32(truncatingIfNeeded: aperture.range.base >> 32)
        guard access.write32(offset + 4, high), access.read32(offset + 4) == high else {
          return .failure(.transactionFault)
        }
      }
      guard access.write32(offset, low), access.read32(offset) == low else {
        return .failure(.transactionFault)
      }
    }
    return .success(())
  }
}
