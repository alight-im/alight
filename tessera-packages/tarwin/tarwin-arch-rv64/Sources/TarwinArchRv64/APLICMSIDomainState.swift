/// Canonical architectural state of one MSI-delivery rv64 APLIC domain.
///
/// The model is deliberately an MSI-only implementation: DM is read-only one
/// and BE read-only zero, both legal implementation choices for the memory-
/// mapped controller. It owns exact source configuration, target, enable,
/// pending, wire/rectified-input and extempore-MSI state in fixed storage.
/// Snapshot and restore are all-or-nothing value operations, so a malformed
/// migration image never partially mutates a live interrupt domain.
///
/// Source zero is never implemented. Input wires are part of the modelled
/// implementation boundary because edge detection is synchronous controller
/// logic; the device that drives a wire still owns when that wire changes.
/// Delivery itself is exposed one MSI at a time rather than hidden in an
/// unbounded queue. The implementation scans source numbers upward whenever
/// the composition asks for the next outgoing message, a fixed-cost
/// deterministic order within the architecture's unspecified forwarding
/// order. A source's pending bit clears exactly when its MSI leaves this
/// domain.
public enum RvAPLICMSISourceConfiguration: Equatable, Sendable {
  case inactive
  case detached
  case edgeRising
  case edgeFalling
  case levelHigh
  case levelLow
  case delegated(UInt16)

  @_semantics("tarwin.context.any")
  public var isActive: Bool {
    switch self {
    case .inactive, .delegated: false
    case .detached, .edgeRising, .edgeFalling, .levelHigh, .levelLow: true
    }
  }

  @_semantics("tarwin.context.any")
  public var isEdge: Bool {
    self == .edgeRising || self == .edgeFalling
  }

  @_semantics("tarwin.context.any")
  public var isLevel: Bool {
    self == .levelHigh || self == .levelLow
  }

  /// Whether the source is inverted: falling-edge and low-level forms.
  @_semantics("tarwin.context.any")
  public var isInverted: Bool {
    self == .edgeFalling || self == .levelLow
  }

  /// Exact sourcecfg encoding, with every reserved upper bit zero.
  @_semantics("tarwin.context.any")
  public var encoded: UInt32 {
    switch self {
    case .inactive: 0
    case .detached: RvAPLICSourceMode.detached.rawValue
    case .edgeRising: RvAPLICSourceMode.edgeRising.rawValue
    case .edgeFalling: RvAPLICSourceMode.edgeFalling.rawValue
    case .levelHigh: RvAPLICSourceMode.levelHigh.rawValue
    case .levelLow: RvAPLICSourceMode.levelLow.rawValue
    case .delegated(let child): (UInt32(1) << 10) | UInt32(child)
    }
  }

  /// Decode the canonical non-reserved form. Reserved source-mode values and
  /// a child index outside the domain's fixed child table are not canonical
  /// state and decode as nil rather than being normalized into another mode.
  @_semantics("tarwin.context.any")
  public static func decode(_ encoded: UInt32, childCount: UInt16) -> Self? {
    if encoded & (UInt32(1) << 10) != 0 {
      guard encoded & 0xffff_f800 == 0 else { return nil }
      let child = UInt16(encoded & 0x3ff)
      guard child < childCount else { return nil }
      return .delegated(child)
    }
    guard encoded & 0xffff_fff8 == 0 else { return nil }
    switch encoded & 7 {
    case 0: return .inactive
    case 1: return .detached
    case 4: return .edgeRising
    case 5: return .edgeFalling
    case 6: return .levelHigh
    case 7: return .levelLow
    default: return nil
    }
  }
}

/// One decoded active-source target in MSI delivery mode.
public struct RvAPLICMSITarget: Equatable, Sendable {
  public let hartIndex: UInt16
  public let guestIndex: UInt8
  public let identity: UInt16

  @_semantics("tarwin.context.any")
  public init?(encoded: UInt32) {
    guard encoded & (UInt32(1) << 11) == 0 else { return nil }
    hartIndex = UInt16(encoded >> 18)
    guestIndex = UInt8((encoded >> 12) & 0x3f)
    identity = UInt16(encoded & 0x7ff)
  }

  @_semantics("tarwin.context.any")
  public init(hartIndex: UInt16, guestIndex: UInt8, identity: UInt16) {
    self.hartIndex = hartIndex & 0x3fff
    self.guestIndex = guestIndex & 0x3f
    self.identity = identity & 0x7ff
  }

  @_semantics("tarwin.context.any")
  public var encoded: UInt32 {
    UInt32(hartIndex) << 18 | UInt32(guestIndex) << 12 | UInt32(identity)
  }
}

/// One outgoing MSI. `source` is zero for an extempore genmsi message and
/// nonzero for a wired source. Identity zero is represented exactly because
/// the architectural target field can contain it; the receiving interrupt
/// file owns the fact that identity zero is not an interrupt.
public struct RvAPLICMSIDelivery: Equatable, Sendable {
  public let source: UInt16
  public let hartIndex: UInt16
  public let guestIndex: UInt8
  public let identity: UInt16

  @_semantics("tarwin.context.any")
  public init(source: UInt16, hartIndex: UInt16, guestIndex: UInt8, identity: UInt16) {
    self.source = source
    self.hartIndex = hartIndex
    self.guestIndex = guestIndex
    self.identity = identity
  }

  /// Serialize the message exactly as the outgoing MSI write: the address is
  /// the target interrupt-file page selected by hart, guest and group index,
  /// and the data is the EIID zero-extended to 32 bits. Identity zero is
  /// preserved rather than rewritten; the receiving interrupt file owns the
  /// architectural fact that it cannot become a pending interrupt.
  @_semantics("tarwin.context.any")
  public func imsicMessage(
    layout: RvIMSICInterruptFileLayout, groupIndex: UInt32 = 0
  ) -> RvIMSICMessage? {
    guard let address = layout.address(
      hartIndex: UInt32(hartIndex), guestIndex: UInt32(guestIndex), groupIndex: groupIndex)
    else { return nil }
    return RvIMSICMessage(address: address, data: UInt32(identity))
  }
}

/// Fixed canonical state of an MSI-only APLIC domain.
public struct RvAPLICMSIDomainState: Equatable, Sendable {
  public static let maximumSources: UInt16 = 1023
  public static let maximumChildren: UInt16 = 1024

  public let sourceCount: UInt16
  public let childCount: UInt16
  /// Highest interrupt-file identity targets may name. As with the IMSIC,
  /// implementable endpoints are 63 modulo 64.
  public let implementedIdentities: UInt16
  /// Whether this is a machine-level domain. Machine-level targets never use
  /// a guest interrupt file; supervisor-level domains implement the fixed
  /// guest-index width below.
  public let machineLevel: Bool
  /// Implemented width of the target guest-index field, zero through six.
  /// A supervisor implementation with no guest files chooses zero; this model
  /// otherwise truncates WLRL writes to exactly this width.
  public let guestIndexBits: UInt8
  /// domaincfg.IE. DM and BE are read-only implementation constants of this
  /// MSI-only little-endian domain and therefore have no mutable state.
  public private(set) var interruptEnable = false

  private var sourceConfigs: InlineArray<1024, UInt32> = .init(repeating: 0)
  private var targets: InlineArray<1024, UInt32> = .init(repeating: 0)
  private var pending: InlineArray<32, UInt32> = .init(repeating: 0)
  private var enabled: InlineArray<32, UInt32> = .init(repeating: 0)
  private var rectifiedInput: InlineArray<32, UInt32> = .init(repeating: 0)
  private var wireInput: InlineArray<32, UInt32> = .init(repeating: 0)
  private var pendingExtemporeMSI: UInt32? = nil

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    guard left.sourceCount == right.sourceCount,
      left.childCount == right.childCount,
      left.implementedIdentities == right.implementedIdentities,
      left.machineLevel == right.machineLevel,
      left.guestIndexBits == right.guestIndexBits,
      left.interruptEnable == right.interruptEnable,
      left.pendingExtemporeMSI == right.pendingExtemporeMSI
    else { return false }
    for index in 0..<1024 {
      guard left.sourceConfigs[index] == right.sourceConfigs[index],
        left.targets[index] == right.targets[index]
      else { return false }
    }
    for bank in 0..<32 {
      guard left.pending[bank] == right.pending[bank],
        left.enabled[bank] == right.enabled[bank],
        left.rectifiedInput[bank] == right.rectifiedInput[bank],
        left.wireInput[bank] == right.wireInput[bank]
      else { return false }
    }
    return true
  }

  /// Reset state of a deterministic MSI-only implementation: every source is
  /// inactive, no wire or rectified input is remembered, no pending or enable
  /// bit is set, targets are zero, IE is clear and genmsi is not busy.
  @_semantics("tarwin.context.any")
  public init?(
    sourceCount: UInt16,
    childCount: UInt16 = 0,
    implementedIdentities: UInt16,
    machineLevel: Bool = false,
    guestIndexBits: UInt8 = 6
  ) {
    guard sourceCount > 0, sourceCount <= Self.maximumSources,
      childCount <= Self.maximumChildren,
      UInt32(implementedIdentities) >= RvIMSIC.minimumArchitecturalIdentities,
      UInt32(implementedIdentities) <= RvIMSIC.maximumIdentity,
      implementedIdentities & 63 == 63,
      guestIndexBits <= 6,
      !machineLevel || guestIndexBits == 0
    else { return nil }
    self.sourceCount = sourceCount
    self.childCount = childCount
    self.implementedIdentities = implementedIdentities
    self.machineLevel = machineLevel
    self.guestIndexBits = guestIndexBits
  }

  @_semantics("tarwin.context.any")
  private func implemented(_ source: UInt16) -> Bool {
    source > 0 && source <= sourceCount
  }

  @_semantics("tarwin.context.any")
  private static func bitLocation(_ source: UInt16) -> (bank: Int, mask: UInt32)? {
    guard source > 0, source <= maximumSources else { return nil }
    return (Int(source / 32), UInt32(1) << (source & 31))
  }

  @_semantics("tarwin.context.any")
  private func bit(_ bitmap: InlineArray<32, UInt32>, source: UInt16) -> Bool {
    guard let location = Self.bitLocation(source) else { return false }
    return bitmap[location.bank] & location.mask != 0
  }

  @_semantics("tarwin.context.any")
  private mutating func setPendingBit(_ source: UInt16, _ value: Bool) {
    guard let location = Self.bitLocation(source) else { return }
    if value { pending[location.bank] |= location.mask }
    else { pending[location.bank] &= ~location.mask }
  }

  @_semantics("tarwin.context.any")
  private mutating func setEnabledBit(_ source: UInt16, _ value: Bool) {
    guard let location = Self.bitLocation(source) else { return }
    if value { enabled[location.bank] |= location.mask }
    else { enabled[location.bank] &= ~location.mask }
  }

  @_semantics("tarwin.context.any")
  private mutating func setRectifiedBit(_ source: UInt16, _ value: Bool) {
    guard let location = Self.bitLocation(source) else { return }
    if value { rectifiedInput[location.bank] |= location.mask }
    else { rectifiedInput[location.bank] &= ~location.mask }
  }

  @_semantics("tarwin.context.any")
  private mutating func setWireBit(_ source: UInt16, _ value: Bool) {
    guard let location = Self.bitLocation(source) else { return }
    if value { wireInput[location.bank] |= location.mask }
    else { wireInput[location.bank] &= ~location.mask }
  }

  /// Decode the exact stored source configuration. Unimplemented sources and
  /// reserved state are nil; mutation paths keep stored state canonical.
  @_semantics("tarwin.context.any")
  public func configuration(source: UInt16) -> RvAPLICMSISourceConfiguration? {
    guard implemented(source) else { return nil }
    return RvAPLICMSISourceConfiguration.decode(
      sourceConfigs[Int(source)], childCount: childCount)
  }

  @_semantics("tarwin.context.any")
  public func target(source: UInt16) -> RvAPLICMSITarget? {
    guard implemented(source), configuration(source: source)?.isActive == true
    else { return nil }
    return RvAPLICMSITarget(encoded: targets[Int(source)])
  }

  @_semantics("tarwin.context.any")
  public func isPending(source: UInt16) -> Bool {
    implemented(source) && bit(pending, source: source)
  }

  @_semantics("tarwin.context.any")
  public func isEnabled(source: UInt16) -> Bool {
    implemented(source) && bit(enabled, source: source)
  }

  @_semantics("tarwin.context.any")
  public func rectifiedInput(source: UInt16) -> Bool {
    implemented(source) && bit(rectifiedInput, source: source)
  }

  @_semantics("tarwin.context.any")
  public func wireInput(source: UInt16) -> Bool {
    implemented(source) && bit(wireInput, source: source)
  }

  @_semantics("tarwin.context.any")
  private func rectified(for configuration: RvAPLICMSISourceConfiguration, wire: Bool) -> Bool {
    guard configuration.isEdge || configuration.isLevel else { return false }
    return wire != configuration.isInverted
  }

  /// Write the raw wire of one source and perform the exact rectified-input
  /// transitions of its current source mode. Inactive and detached sources
  /// still remember the wire so a later sourcecfg write sees the current
  /// input rather than a fabricated reset level.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeWire(source: UInt16, value: Bool) -> Bool {
    guard implemented(source), let configuration = configuration(source: source)
    else { return false }
    setWireBit(source, value)
    let newRectified = rectified(for: configuration, wire: value)
    let oldRectified = bit(rectifiedInput, source: source)
    if configuration.isEdge || configuration.isLevel {
      if !oldRectified, newRectified {
        setPendingBit(source, true)
      }
      if configuration.isLevel, !newRectified {
        setPendingBit(source, false)
      }
    }
    setRectifiedBit(source, newRectified)
    return true
  }

  /// Write domaincfg. The writable IE field follows bit eight of the write.
  /// DM and BE are read-only implementation constants in this MSI-only
  /// little-endian domain; attempts to select another value leave them so.
  @_semantics("tarwin.context.any")
  public mutating func writeDomainConfig(_ value: UInt32) {
    interruptEnable = value & RvAPLICDomainConfig.interruptEnable != 0
  }

  @_semantics("tarwin.context.any")
  public var domainConfigValue: UInt32 {
    RvAPLICDomainConfig.readOnly | RvAPLICDomainConfig.msiDelivery
      | (interruptEnable ? RvAPLICDomainConfig.interruptEnable : 0)
  }

  /// Write one sourcecfg register. Reserved bits never enter stored state.
  /// Reserved source modes and impossible delegation forms use this
  /// implementation's deterministic WARL choice, inactive. A leaf-domain
  /// delegated write is zero exactly as the architecture requires. When a
  /// source becomes inactive its pending, enable and target state become
  /// read-only-zero state. When it remains or becomes active its rectified
  /// input is recomputed from the live wire; this implementation chooses the
  /// permitted sourcecfg-write behavior of setting pending whenever the new
  /// rectified input is high.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeSourceConfig(source: UInt16, value: UInt32) -> Bool {
    guard implemented(source) else { return false }
    let previous = configuration(source: source) ?? .inactive
    let next: RvAPLICMSISourceConfiguration
    if value & (UInt32(1) << 10) != 0 {
      let child = UInt16(value & 0x3ff)
      next = child < childCount ? .delegated(child) : .inactive
    } else {
      switch value & 7 {
      case 1: next = .detached
      case 4: next = .edgeRising
      case 5: next = .edgeFalling
      case 6: next = .levelHigh
      case 7: next = .levelLow
      default: next = .inactive
      }
    }

    sourceConfigs[Int(source)] = next.encoded
    let wire = bit(wireInput, source: source)
    let newRectified = rectified(for: next, wire: wire)
    if !next.isActive {
      setPendingBit(source, false)
      setEnabledBit(source, false)
      targets[Int(source)] = 0
    } else {
      if !previous.isActive {
        targets[Int(source)] = 0
        setEnabledBit(source, false)
        setPendingBit(source, false)
      }
      if newRectified {
        setPendingBit(source, true)
      } else if next.isLevel {
        setPendingBit(source, false)
      }
    }
    setRectifiedBit(source, newRectified)
    return true
  }

  /// Width of the EIID field selected by this implementation. Identity
  /// endpoints are always one less than a power of two, so the canonical
  /// width is exact and no upper bit is reserved.
  @_semantics("tarwin.context.any")
  private var identityMask: UInt32 {
    let width = 16 - implementedIdentities.leadingZeroBitCount
    return (UInt32(1) << width) - 1
  }

  /// Write an active source's MSI target. The reserved bit eleven never
  /// enters storage. Hart and guest fields use the full architectural widths
  /// of this implementation; EIID uses the exact width implied by the
  /// implemented identity endpoint, so unsupported upper bits are truncated
  /// by the WARL write rather than becoming hidden state. An inactive
  /// source's target is read-only zero.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeTarget(source: UInt16, value: UInt32) -> Bool {
    guard implemented(source), configuration(source: source)?.isActive == true
    else { return false }
    let guestMask = machineLevel || guestIndexBits == 0
      ? 0 : (UInt32(1) << guestIndexBits) - 1
    targets[Int(source)] = (value & (UInt32(0x3fff) << 18))
      | ((value >> 12) & 0x3f & guestMask) << 12
      | (value & 0x7ff & identityMask)
    return true
  }

  /// Set pending exactly as setip/setipnum does. Detached and edge sources
  /// accept the write unconditionally. In an MSI-delivery domain a level
  /// source accepts it only while its rectified input is high.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setPending(source: UInt16) -> Bool {
    guard implemented(source), let configuration = configuration(source: source),
      configuration.isActive
    else { return false }
    if configuration.isLevel, !bit(rectifiedInput, source: source) { return true }
    setPendingBit(source, true)
    return true
  }

  /// Clear pending exactly as in_clrip/clripnum does in MSI delivery mode.
  /// Level sources are clearable here; because only a later low-to-high input
  /// transition or a high-input setip write can set them again, this is the
  /// architectural ignore-until-deassertion behavior after forwarding.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func clearPending(source: UInt16) -> Bool {
    guard implemented(source), configuration(source: source)?.isActive == true
    else { return false }
    setPendingBit(source, false)
    return true
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setEnabled(source: UInt16, value: Bool) -> Bool {
    guard implemented(source), configuration(source: source)?.isActive == true
    else { return false }
    setEnabledBit(source, value)
    return true
  }

  /// Write genmsi. While Busy is set the write is ignored. The message is
  /// independent of domain IE and wired-source pending/enable state.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func writeGenerateMSI(_ value: UInt32) -> Bool {
    guard pendingExtemporeMSI == nil else { return false }
    let identity = value & 0x7ff & identityMask
    guard identity != 0, RvIMSIC.identityValid(identity) else { return false }
    pendingExtemporeMSI = (value & (UInt32(0x3fff) << 18)) | identity
    return true
  }

  @_semantics("tarwin.context.any")
  public var generateMSIValue: UInt32 {
    (pendingExtemporeMSI ?? 0) | (pendingExtemporeMSI == nil ? 0 : RvAPLICGenerateMSI.busy)
  }

  /// Take the next MSI that has left the domain. Extempore messages are not
  /// delayed behind domain IE. Wired-source messages require pending, enable
  /// and IE together; the pending bit clears exactly when this operation
  /// publishes the message. The scan has the architectural maximum-source
  /// bound and does not depend on interrupt history.
  @_semantics("tarwin.context.any")
  public mutating func nextDelivery() -> RvAPLICMSIDelivery? {
    if let extempore = pendingExtemporeMSI {
      pendingExtemporeMSI = nil
      return RvAPLICMSIDelivery(
        source: 0,
        hartIndex: UInt16(extempore >> 18),
        guestIndex: 0,
        identity: UInt16(extempore & 0x7ff))
    }
    guard interruptEnable else { return nil }
    var source: UInt16 = 1
    while source <= sourceCount {
      if bit(pending, source: source), bit(enabled, source: source),
        configuration(source: source)?.isActive == true
      {
        setPendingBit(source, false)
        let encoded = targets[Int(source)]
        return RvAPLICMSIDelivery(
          source: source,
          hartIndex: UInt16(encoded >> 18),
          guestIndex: UInt8((encoded >> 12) & 0x3f),
          identity: UInt16(encoded & 0x7ff))
      }
      source += 1
    }
    return nil
  }

  /// Read one memory-mapped register in the supervisor-domain control shape.
  /// Unimplemented registers, the clear-enable array, numbered write ports
  /// and big-endian-only setipnum read as zero. Reserved source or target
  /// rows of an inactive source also read as zero.
  @_semantics("tarwin.context.any")
  public func read32(offset: UInt32) -> UInt32? {
    if offset == RvAPLICRegister.domainConfig { return domainConfigValue }
    if offset == RvAPLICRegister.generateMSI { return generateMSIValue }
    if offset == RvAPLICRegister.setIPNumber || offset == RvAPLICRegister.clearIPNumber
      || offset == RvAPLICRegister.setIENumber || offset == RvAPLICRegister.clearIENumber
      || offset == RvAPLICRegister.setIPNumberLE || offset == RvAPLICRegister.setIPNumberBE
    { return 0 }

    if offset >= RvAPLICRegister.sourceConfigBase, offset < RvAPLICRegister.targetBase,
      (offset - RvAPLICRegister.sourceConfigBase) & 3 == 0
    {
      let source = UInt16((offset - RvAPLICRegister.sourceConfigBase) / 4) + 1
      guard implemented(source) else { return 0 }
      return sourceConfigs[Int(source)]
    }
    if offset >= RvAPLICRegister.targetBase, offset < RvAPLICRegister.interruptControlBase,
      (offset - RvAPLICRegister.targetBase) & 3 == 0
    {
      let source = UInt16((offset - RvAPLICRegister.targetBase) / 4) + 1
      guard implemented(source), configuration(source: source)?.isActive == true else { return 0 }
      return targets[Int(source)]
    }

    if offset >= RvAPLICRegister.setIPBase, offset < RvAPLICRegister.setIPBase + 128,
      (offset - RvAPLICRegister.setIPBase) & 3 == 0
    { return pending[Int((offset - RvAPLICRegister.setIPBase) / 4)] }
    if offset >= RvAPLICRegister.clearIPBase, offset < RvAPLICRegister.clearIPBase + 128,
      (offset - RvAPLICRegister.clearIPBase) & 3 == 0
    { return rectifiedInput[Int((offset - RvAPLICRegister.clearIPBase) / 4)] }
    if offset >= RvAPLICRegister.setIEBase, offset < RvAPLICRegister.setIEBase + 128,
      (offset - RvAPLICRegister.setIEBase) & 3 == 0
    { return enabled[Int((offset - RvAPLICRegister.setIEBase) / 4)] }
    if offset >= RvAPLICRegister.clearIEBase, offset < RvAPLICRegister.clearIEBase + 128,
      (offset - RvAPLICRegister.clearIEBase) & 3 == 0
    { return 0 }
    return nil
  }

  /// Write one memory-mapped register. Writes to read-only or unimplemented
  /// registers are ignored exactly as MMIO writes are; false is reserved for
  /// an offset outside the implemented control region.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func write32(offset: UInt32, value: UInt32) -> Bool {
    if offset == RvAPLICRegister.domainConfig {
      writeDomainConfig(value)
      return true
    }
    if offset == RvAPLICRegister.generateMSI {
      _ = writeGenerateMSI(value)
      return true
    }
    if offset == RvAPLICRegister.setIPNumber || offset == RvAPLICRegister.setIPNumberLE {
      guard value > 0, value <= UInt32(sourceCount) else { return true }
      _ = setPending(source: UInt16(value))
      return true
    }
    if offset == RvAPLICRegister.clearIPNumber {
      guard value > 0, value <= UInt32(sourceCount) else { return true }
      _ = clearPending(source: UInt16(value))
      return true
    }
    if offset == RvAPLICRegister.setIENumber {
      guard value > 0, value <= UInt32(sourceCount) else { return true }
      _ = setEnabled(source: UInt16(value), value: true)
      return true
    }
    if offset == RvAPLICRegister.clearIENumber {
      guard value > 0, value <= UInt32(sourceCount) else { return true }
      _ = setEnabled(source: UInt16(value), value: false)
      return true
    }
    if offset == RvAPLICRegister.setIPNumberBE { return true }

    if offset >= RvAPLICRegister.sourceConfigBase, offset < RvAPLICRegister.targetBase,
      (offset - RvAPLICRegister.sourceConfigBase) & 3 == 0
    {
      let source = UInt16((offset - RvAPLICRegister.sourceConfigBase) / 4) + 1
      if implemented(source) { _ = writeSourceConfig(source: source, value: value) }
      return true
    }
    if offset >= RvAPLICRegister.targetBase, offset < RvAPLICRegister.interruptControlBase,
      (offset - RvAPLICRegister.targetBase) & 3 == 0
    {
      let source = UInt16((offset - RvAPLICRegister.targetBase) / 4) + 1
      if implemented(source) { _ = writeTarget(source: source, value: value) }
      return true
    }

    if offset >= RvAPLICRegister.setIPBase, offset < RvAPLICRegister.setIPBase + 128,
      (offset - RvAPLICRegister.setIPBase) & 3 == 0
    {
      applySetBits(value, base: UInt16(((offset - RvAPLICRegister.setIPBase) / 4) * 32)) { source in
        _ = setPending(source: source)
      }
      return true
    }
    if offset >= RvAPLICRegister.clearIPBase, offset < RvAPLICRegister.clearIPBase + 128,
      (offset - RvAPLICRegister.clearIPBase) & 3 == 0
    {
      applySetBits(value, base: UInt16(((offset - RvAPLICRegister.clearIPBase) / 4) * 32)) { source in
        _ = clearPending(source: source)
      }
      return true
    }
    if offset >= RvAPLICRegister.setIEBase, offset < RvAPLICRegister.setIEBase + 128,
      (offset - RvAPLICRegister.setIEBase) & 3 == 0
    {
      applySetBits(value, base: UInt16(((offset - RvAPLICRegister.setIEBase) / 4) * 32)) { source in
        _ = setEnabled(source: source, value: true)
      }
      return true
    }
    if offset >= RvAPLICRegister.clearIEBase, offset < RvAPLICRegister.clearIEBase + 128,
      (offset - RvAPLICRegister.clearIEBase) & 3 == 0
    {
      applySetBits(value, base: UInt16(((offset - RvAPLICRegister.clearIEBase) / 4) * 32)) { source in
        _ = setEnabled(source: source, value: false)
      }
      return true
    }
    return false
  }

  @_semantics("tarwin.context.any")
  private func applySetBits(
    _ value: UInt32, base: UInt16, operation: (UInt16) -> Void
  ) {
    var bits = value
    while bits != 0 {
      let bit = UInt16(bits.trailingZeroBitCount)
      let source = base + bit
      if source <= sourceCount { operation(source) }
      bits &= bits - 1
    }
  }

  /// Canonical fixed-width snapshot. Unimplemented rows are encoded as zero,
  /// making the transport shape independent of the domain's size.
  @_semantics("tarwin.context.any")
  public var snapshot: RvAPLICMSIDomainSnapshot {
    var words = InlineArray<1161, UInt64>(repeating: 0)
    words[RvAPLICMSIDomainSnapshotLayout.version] = RvAPLICMSIDomainSnapshotLayout.formatVersion
    words[RvAPLICMSIDomainSnapshotLayout.sourceCount] = UInt64(sourceCount)
    words[RvAPLICMSIDomainSnapshotLayout.childCount] = UInt64(childCount)
    words[RvAPLICMSIDomainSnapshotLayout.implementedIdentities] = UInt64(implementedIdentities)
    words[RvAPLICMSIDomainSnapshotLayout.machineLevel] = machineLevel ? 1 : 0
    words[RvAPLICMSIDomainSnapshotLayout.guestIndexBits] = UInt64(guestIndexBits)
    words[RvAPLICMSIDomainSnapshotLayout.interruptEnable] = interruptEnable ? 1 : 0
    words[RvAPLICMSIDomainSnapshotLayout.extemporePending] = pendingExtemporeMSI == nil ? 0 : 1
    words[RvAPLICMSIDomainSnapshotLayout.extemporeValue] = UInt64(pendingExtemporeMSI ?? 0)
    for bank in 0..<32 {
      words[RvAPLICMSIDomainSnapshotLayout.wireBase + bank] = UInt64(wireInput[bank])
      words[RvAPLICMSIDomainSnapshotLayout.rectifiedBase + bank] = UInt64(rectifiedInput[bank])
      words[RvAPLICMSIDomainSnapshotLayout.pendingBase + bank] = UInt64(pending[bank])
      words[RvAPLICMSIDomainSnapshotLayout.enabledBase + bank] = UInt64(enabled[bank])
    }
    for index in 0..<1024 {
      words[RvAPLICMSIDomainSnapshotLayout.sourceStateBase + index] =
        UInt64(sourceConfigs[index]) << 32 | UInt64(targets[index])
    }
    return RvAPLICMSIDomainSnapshot(validatedWords: words)
  }

  @_semantics("tarwin.context.any")
  fileprivate init(restoring snapshot: RvAPLICMSIDomainSnapshot) {
    sourceCount = UInt16(snapshot.words[RvAPLICMSIDomainSnapshotLayout.sourceCount])
    childCount = UInt16(snapshot.words[RvAPLICMSIDomainSnapshotLayout.childCount])
    implementedIdentities = UInt16(snapshot.words[RvAPLICMSIDomainSnapshotLayout.implementedIdentities])
    machineLevel = snapshot.words[RvAPLICMSIDomainSnapshotLayout.machineLevel] == 1
    guestIndexBits = UInt8(snapshot.words[RvAPLICMSIDomainSnapshotLayout.guestIndexBits])
    interruptEnable = snapshot.words[RvAPLICMSIDomainSnapshotLayout.interruptEnable] == 1
    let extempore = UInt32(snapshot.words[RvAPLICMSIDomainSnapshotLayout.extemporeValue])
    pendingExtemporeMSI = snapshot.words[RvAPLICMSIDomainSnapshotLayout.extemporePending] == 1
      ? extempore : nil
    for bank in 0..<32 {
      wireInput[bank] = UInt32(snapshot.words[RvAPLICMSIDomainSnapshotLayout.wireBase + bank])
      rectifiedInput[bank] = UInt32(snapshot.words[RvAPLICMSIDomainSnapshotLayout.rectifiedBase + bank])
      pending[bank] = UInt32(snapshot.words[RvAPLICMSIDomainSnapshotLayout.pendingBase + bank])
      enabled[bank] = UInt32(snapshot.words[RvAPLICMSIDomainSnapshotLayout.enabledBase + bank])
    }
    for index in 0..<1024 {
      let packed = snapshot.words[RvAPLICMSIDomainSnapshotLayout.sourceStateBase + index]
      sourceConfigs[index] = UInt32(packed >> 32)
      targets[index] = UInt32(truncatingIfNeeded: packed)
    }
  }
}

/// Word indices of the canonical MSI-domain snapshot. Source state words
/// pack sourcecfg in the upper 32 bits and target in the lower 32 bits, both
/// already validated canonical register images.
public enum RvAPLICMSIDomainSnapshotLayout {
  public static let version = 0
  public static let sourceCount = 1
  public static let childCount = 2
  public static let implementedIdentities = 3
  public static let machineLevel = 4
  public static let guestIndexBits = 5
  public static let interruptEnable = 6
  public static let extemporePending = 7
  public static let extemporeValue = 8
  public static let wireBase = 9
  public static let rectifiedBase = 41
  public static let pendingBase = 73
  public static let enabledBase = 105
  public static let sourceStateBase = 137
  public static let wordCount = 1161
  public static let formatVersion: UInt64 = 1
}

/// Validated all-or-nothing snapshot of an MSI-only APLIC domain.
public struct RvAPLICMSIDomainSnapshot: Equatable, Sendable {
  public let words: InlineArray<1161, UInt64>

  @_semantics("tarwin.context.any")
  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<RvAPLICMSIDomainSnapshotLayout.wordCount {
      guard left.words[index] == right.words[index] else { return false }
    }
    return true
  }

  @_semantics("tarwin.context.any")
  fileprivate init(validatedWords words: InlineArray<1161, UInt64>) {
    self.words = words
  }

  /// Validate one complete snapshot. Besides encoding shape this checks the
  /// architectural invariants that make the state machine coherent: inactive
  /// rows have no target/pending/enable state, rectified input agrees with
  /// the live wire and polarity, MSI-mode level pending is never set while
  /// its rectified input is low, unimplemented rows are zero, and no target
  /// names an identity outside the implemented interrupt file.
  @_semantics("tarwin.context.any")
  public init?(words: InlineArray<1161, UInt64>) {
    typealias L = RvAPLICMSIDomainSnapshotLayout
    guard words[L.version] == L.formatVersion,
      let sourceCount = UInt16(exactly: words[L.sourceCount]),
      sourceCount > 0, sourceCount <= RvAPLICMSIDomainState.maximumSources,
      let childCount = UInt16(exactly: words[L.childCount]),
      childCount <= RvAPLICMSIDomainState.maximumChildren,
      let implementedIdentities = UInt16(exactly: words[L.implementedIdentities]),
      UInt32(implementedIdentities) >= RvIMSIC.minimumArchitecturalIdentities,
      UInt32(implementedIdentities) <= RvIMSIC.maximumIdentity,
      implementedIdentities & 63 == 63,
      words[L.machineLevel] <= 1,
      words[L.guestIndexBits] <= 6,
      words[L.machineLevel] == 0 || words[L.guestIndexBits] == 0,
      words[L.interruptEnable] <= 1,
      words[L.extemporePending] <= 1
    else { return nil }

    guard words[L.extemporeValue] <= UInt64(UInt32.max) else { return nil }
    let extempore = UInt32(words[L.extemporeValue])
    if words[L.extemporePending] == 0 {
      guard extempore == 0 else { return nil }
    } else {
      guard extempore & ~((UInt32(0x3fff) << 18) | 0x7ff) == 0,
        extempore & 0x7ff <= UInt32(implementedIdentities),
        RvAPLICGenerateMSI.identity(of: extempore) != nil
      else { return nil }
    }

    func bitmap(_ base: Int, _ bank: Int) -> UInt32 {
      UInt32(words[base + bank])
    }
    for bank in 0..<32 {
      guard words[L.wireBase + bank] <= UInt64(UInt32.max),
        words[L.rectifiedBase + bank] <= UInt64(UInt32.max),
        words[L.pendingBase + bank] <= UInt64(UInt32.max),
        words[L.enabledBase + bank] <= UInt64(UInt32.max)
      else { return nil }
      let first = bank * 32
      let unimplemented: UInt32
      if first > Int(sourceCount) {
        unimplemented = UInt32.max
      } else {
        let implemented = Int(sourceCount) - first + 1
        unimplemented = implemented >= 32 ? 0 : UInt32.max << UInt32(implemented)
      }
      let reserved = bank == 0 ? unimplemented | 1 : unimplemented
      guard bitmap(L.wireBase, bank) & reserved == 0,
        bitmap(L.rectifiedBase, bank) & reserved == 0,
        bitmap(L.pendingBase, bank) & reserved == 0,
        bitmap(L.enabledBase, bank) & reserved == 0
      else { return nil }
    }

    func bitmapBit(_ base: Int, source: Int) -> Bool {
      bitmap(base, source / 32) & (UInt32(1) << UInt32(source & 31)) != 0
    }

    for index in 0..<1024 {
      let packed = words[L.sourceStateBase + index]
      guard packed >> 32 <= UInt64(UInt32.max) else { return nil }
      let configurationWord = UInt32(packed >> 32)
      let targetWord = UInt32(truncatingIfNeeded: packed)
      if index == 0 || index > Int(sourceCount) {
        guard configurationWord == 0, targetWord == 0 else { return nil }
        continue
      }
      guard
        let configuration = RvAPLICMSISourceConfiguration.decode(
          configurationWord, childCount: childCount),
        configuration.encoded == configurationWord
      else { return nil }
      let wire = bitmapBit(L.wireBase, source: index)
      let rectified = bitmapBit(L.rectifiedBase, source: index)
      let expectedRectified = (configuration.isEdge || configuration.isLevel)
        && (wire != configuration.isInverted)
      guard rectified == expectedRectified else { return nil }
      let pending = bitmapBit(L.pendingBase, source: index)
      let enabled = bitmapBit(L.enabledBase, source: index)
      if !configuration.isActive {
        guard targetWord == 0, !pending, !enabled else { return nil }
      } else {
        let implementedGuestMask = words[L.machineLevel] == 1 || words[L.guestIndexBits] == 0
          ? 0 : (UInt32(1) << UInt32(words[L.guestIndexBits])) - 1
        guard targetWord & (UInt32(1) << 11) == 0,
          targetWord & 0x7ff <= UInt32(implementedIdentities),
          (targetWord >> 12) & 0x3f & ~implementedGuestMask == 0
        else { return nil }
        if configuration.isLevel, !rectified {
          guard !pending else { return nil }
        }
      }
    }
    self.words = words
  }

  /// Construct the exact domain state. Validation has already rejected every
  /// malformed image, so restoration cannot partially mutate a live domain.
  @_semantics("tarwin.context.any")
  public func restore() -> RvAPLICMSIDomainState {
    RvAPLICMSIDomainState(restoring: self)
  }
}
