/// How a translation unit invalidates one detached shared-virtual context.
/// Some architectures cache the context per requester; others invalidate it
/// for the whole domain in one operation. The composition must use this
/// scope rather than guessing from the architecture.
public enum SvaContextInvalidationScope: UInt8, Equatable, Sendable {
  /// One invalidation covers the context in the unit.
  case domain = 0
  /// The invalidation must be repeated once for every requester bound to
  /// the domain.
  case requester = 1
}

/// The architecture's stable invalidation key of a bound process context.
/// This is not a process or PASID identity: on SMMUv3 it is the process
/// context's ASID, and on the RISC-V IOMMU its process address-space
/// identifier. Architectures whose invalidation is fully named by domain
/// and PASID use zero. The key is returned when the context is installed
/// because detaching can destroy the table entry from which it was read.
public struct SvaContextKey: Equatable, Sendable {
  public let addressSpace: UInt64

  public init(addressSpace: UInt64) {
    self.addressSpace = addressSpace
  }
}

/// A translation unit's shared-virtual-addressing operations (Tarwin
/// §19.4 rule 5 and §13.12), beside the ordinary DMA operations of
/// `DmaTranslation`. The domain still translates no-PASID traffic; nonzero
/// PASIDs name pinned process page tables. Every operation is synchronous,
/// idempotent where hardware makes repetition visible, and false means the
/// context remains quarantined for retry rather than reusable.
///
/// The implementation does not choose PASIDs, authenticate consent or pin
/// process page tables. `SvaDomain` and the memory composition own those
/// decisions. This protocol is the exact hardware fanout they need:
/// install, detach, unit invalidation, per-requester ATC invalidation,
/// live-page invalidation and final release.
public protocol SvaTranslation: DmaTranslation {
  /// The architecture-specific description of the process page tables.
  associatedtype ProcessTables

  /// Whether whole-context invalidation is domain-scoped or must be
  /// repeated once per bound requester.
  var sharedContextInvalidationScope: SvaContextInvalidationScope { get }

  /// The nonzero PASID bits this domain can carry. Zero means the domain
  /// is ordinary DMA-only and cannot accept a shared-virtual context.
  func sharedPasidBits(of domain: borrowing Domain) -> UInt8

  /// Install the pinned process tables at a vacant nonzero PASID and
  /// answer the invalidation key retirement must carry. Nil installs
  /// nothing; an occupied or architecturally impossible context is false
  /// evidence, never overwritten.
  mutating func installSharedContext(
    _ domain: borrowing Domain, pasid: UInt32, tables: ProcessTables
  ) -> SvaContextKey?

  /// Stop new hardware walks through the context. The table entry remains
  /// nonzero as the quarantine marker until invalidation and release both
  /// complete.
  mutating func detachSharedContext(_ domain: borrowing Domain, pasid: UInt32) -> Bool

  /// Invalidate the unit's cached detached context and every translation
  /// derived from it. When `sharedContextInvalidationScope` is
  /// `.requester`, `requester` is mandatory and the caller repeats this
  /// once for every requester bound to the domain. When it is `.domain`,
  /// `requester` must be nil and one call covers the domain.
  mutating func invalidateSharedContext(
    _ domain: borrowing Domain, pasid: UInt32, key: SvaContextKey, requester: UInt32?
  ) -> Bool

  /// Invalidate one live process page after memory management removed or
  /// narrowed its translation. The unit invalidation completes before the
  /// caller's per-requester ATC invalidation, so a device cannot refill its
  /// cache from the unit's stale entry.
  mutating func invalidateSharedContextPage(
    _ domain: borrowing Domain, pasid: UInt32, key: SvaContextKey, address: UInt64
  ) -> Bool

  /// Invalidate 2^span 4 KiB pages at `address` in one requester's ATC for
  /// exactly this PASID. Completion includes the device's answer; false
  /// keeps the affected translation quarantined for retry.
  mutating func invalidateSharedDeviceCache(
    requester: UInt32, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Bool

  /// Make a fully detached and invalidated context vacant. The exact
  /// detach/invalidation order is proved by the operations above; false
  /// means the PASID is still quarantined.
  mutating func releaseSharedContext(_ domain: borrowing Domain, pasid: UInt32) -> Bool
}

extension Smmuv3Translation: SvaTranslation {
  public typealias ProcessTables = Smmuv3ProcessTables

  public var sharedContextInvalidationScope: SvaContextInvalidationScope { .requester }

  public func sharedPasidBits(of domain: borrowing Smmuv3Domain) -> UInt8 {
    domain.substreamBits
  }

  public mutating func installSharedContext(
    _ domain: borrowing Smmuv3Domain, pasid: UInt32, tables: Smmuv3ProcessTables
  ) -> SvaContextKey? {
    guard domain.installContext(substream: pasid, tables: tables, unit: unit, memory: &memory)
    else { return nil }
    return SvaContextKey(addressSpace: UInt64(tables.asid))
  }

  public mutating func detachSharedContext(_ domain: borrowing Smmuv3Domain, pasid: UInt32)
    -> Bool
  {
    domain.detachContext(substream: pasid, memory: &memory)
  }

  public mutating func invalidateSharedContext(
    _ domain: borrowing Smmuv3Domain, pasid: UInt32, key: SvaContextKey, requester: UInt32?
  ) -> Bool {
    guard let requester, let asid = UInt16(exactly: key.addressSpace) else { return false }
    return domain.invalidateContext(
      substream: pasid, asid: asid, stream: requester, unit: unit, memory: &memory,
      registers: &registers)
  }

  public mutating func invalidateSharedContextPage(
    _ domain: borrowing Smmuv3Domain, pasid: UInt32, key: SvaContextKey, address: UInt64
  ) -> Bool {
    guard let asid = UInt16(exactly: key.addressSpace) else { return false }
    return domain.invalidateContextPage(
      substream: pasid, asid: asid, address: address, unit: unit, memory: &memory,
      registers: &registers)
  }

  public mutating func invalidateSharedDeviceCache(
    requester: UInt32, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Bool {
    unit.invalidateDeviceCache(
      stream: requester, substream: pasid, address: address, span: span, registers: &registers,
      memory: &memory)
  }

  public mutating func releaseSharedContext(_ domain: borrowing Smmuv3Domain, pasid: UInt32)
    -> Bool
  {
    domain.releaseContext(substream: pasid, memory: &memory)
  }
}

extension VtdScalableTranslation: SvaTranslation {
  public typealias ProcessTables = VtdProcessTables

  public var sharedContextInvalidationScope: SvaContextInvalidationScope { .domain }

  public func sharedPasidBits(of domain: borrowing VtdScalableDomain) -> UInt8 {
    domain.pasidBits
  }

  public mutating func installSharedContext(
    _ domain: borrowing VtdScalableDomain, pasid: UInt32, tables: VtdProcessTables
  ) -> SvaContextKey? {
    guard domain.installContext(pasid: pasid, tables: tables, unit: unit, memory: &memory)
    else { return nil }
    return SvaContextKey(addressSpace: 0)
  }

  public mutating func detachSharedContext(_ domain: borrowing VtdScalableDomain, pasid: UInt32)
    -> Bool
  {
    domain.detachContext(pasid: pasid, memory: &memory)
  }

  public mutating func invalidateSharedContext(
    _ domain: borrowing VtdScalableDomain, pasid: UInt32, key: SvaContextKey, requester: UInt32?
  ) -> Bool {
    guard requester == nil, key.addressSpace == 0 else { return false }
    return domain.invalidateContext(pasid: pasid, unit: unit, memory: &memory, registers: &registers)
  }

  public mutating func invalidateSharedContextPage(
    _ domain: borrowing VtdScalableDomain, pasid: UInt32, key: SvaContextKey, address: UInt64
  ) -> Bool {
    guard key.addressSpace == 0 else { return false }
    return domain.invalidateContextPage(
      pasid: pasid, address: address, unit: unit, memory: &memory, registers: &registers)
  }

  public mutating func invalidateSharedDeviceCache(
    requester: UInt32, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Bool {
    guard let source = UInt16(exactly: requester) else { return false }
    return unit.invalidateDeviceCache(
      requester: source, pasid: pasid, address: address, span: span, registers: &registers,
      memory: &memory)
  }

  public mutating func releaseSharedContext(_ domain: borrowing VtdScalableDomain, pasid: UInt32)
    -> Bool
  {
    domain.releaseContext(pasid: pasid, memory: &memory)
  }
}

/// An AMD-Vi unit as a shared-virtual `DmaTranslation`. PASID zero reaches
/// the domain-owned host tables, while nonzero PASIDs are process contexts
/// of the shared PASID table. Use `AmdViTranslation` for a machine that
/// deliberately has no shared-virtual support; this adapter never emulates
/// it on a unit without PASID translation and page-request service.
public struct AmdViSharedTranslation<R: AmdViRegisters, M: AmdViMemory>: DmaTranslation {
  public let unit: AmdViUnit
  public var registers: R
  public var memory: M
  public let sharedPasidWidth: UInt8

  public init(unit: AmdViUnit, registers: R, memory: M, sharedPasidBits: UInt8) {
    self.unit = unit
    self.registers = registers
    self.memory = memory
    sharedPasidWidth = sharedPasidBits
  }

  public var aperture: DeviceRange { DeviceRange(base: 4096, length: (1 << 39) - 4096) }
  public var pageBytes: UInt64 { 4096 }
  public var domainLimit: UInt16 { .max }
  public var deviceCaches: Bool { unit.ats }

  public mutating func makeDomain(id: UInt16) -> AmdViSharedDomain? {
    AmdViSharedDomain(id: id, pasidBits: sharedPasidWidth, unit: unit, memory: &memory)
  }
  public mutating func bind(
    _ domain: borrowing AmdViSharedDomain, requester: UInt32, deviceCache: Bool
  ) -> AmdViBinding? {
    guard let device = UInt16(exactly: requester) else { return nil }
    return domain.bind(device: device, ats: deviceCache, unit: unit, memory: &memory)
  }
  public mutating func activate(_ binding: inout AmdViBinding) -> Bool {
    binding.activate(unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func retire(_ binding: inout AmdViBinding) -> Bool {
    binding.retire(
      deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func leaf(_ domain: borrowing AmdViSharedDomain, iova: UInt64) -> DmaLeaf {
    domain.leaf(iova: iova, memory: &memory)
  }
  public mutating func mapPage(
    _ domain: borrowing AmdViSharedDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool {
    domain.mapPage(
      iova: iova, frame: frame, access: access, memoryReadable: memoryReadable, memory: &memory)
  }
  public mutating func detach(_ domain: borrowing AmdViSharedDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.detach(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func drainDetached(
    _ domain: borrowing AmdViSharedDomain, iova: UInt64, frame: UInt64
  ) -> Bool {
    domain.drainDetached(iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func releaseDetached(
    _ domain: borrowing AmdViSharedDomain, iova: UInt64, frame: UInt64
  ) -> Bool {
    domain.releaseDetached(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8)
    -> Bool
  {
    guard let device = UInt16(exactly: requester) else { return false }
    return unit.invalidateDeviceCache(
      device: device, address: address, span: span, registers: &registers, memory: &memory)
  }
}

extension AmdViSharedTranslation: SvaTranslation {
  public typealias ProcessTables = AmdViProcessTables

  public var sharedContextInvalidationScope: SvaContextInvalidationScope { .domain }

  public func sharedPasidBits(of domain: borrowing AmdViSharedDomain) -> UInt8 {
    domain.pasidBits
  }

  public mutating func installSharedContext(
    _ domain: borrowing AmdViSharedDomain, pasid: UInt32, tables: AmdViProcessTables
  ) -> SvaContextKey? {
    guard domain.installContext(pasid: pasid, tables: tables, memory: &memory) else { return nil }
    return SvaContextKey(addressSpace: 0)
  }

  public mutating func detachSharedContext(_ domain: borrowing AmdViSharedDomain, pasid: UInt32)
    -> Bool
  {
    domain.detachContext(pasid: pasid, memory: &memory)
  }

  public mutating func invalidateSharedContext(
    _ domain: borrowing AmdViSharedDomain, pasid: UInt32, key: SvaContextKey, requester: UInt32?
  ) -> Bool {
    guard requester == nil, key.addressSpace == 0 else { return false }
    return domain.invalidateContext(pasid: pasid, unit: unit, memory: &memory, registers: &registers)
  }

  public mutating func invalidateSharedContextPage(
    _ domain: borrowing AmdViSharedDomain, pasid: UInt32, key: SvaContextKey, address: UInt64
  ) -> Bool {
    guard key.addressSpace == 0 else { return false }
    return domain.invalidateContextPage(
      pasid: pasid, address: address, unit: unit, memory: &memory, registers: &registers)
  }

  public mutating func invalidateSharedDeviceCache(
    requester: UInt32, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Bool {
    guard let device = UInt16(exactly: requester) else { return false }
    return unit.invalidateDeviceCache(
      device: device, pasid: pasid, address: address, span: span, registers: &registers,
      memory: &memory)
  }

  public mutating func releaseSharedContext(_ domain: borrowing AmdViSharedDomain, pasid: UInt32)
    -> Bool
  {
    domain.releaseContext(pasid: pasid, memory: &memory)
  }
}

extension RiscvIommuTranslation: SvaTranslation {
  public typealias ProcessTables = RiscvIommuProcessTables

  public var sharedContextInvalidationScope: SvaContextInvalidationScope { .requester }

  public func sharedPasidBits(of domain: borrowing RiscvIommuDomain) -> UInt8 {
    domain.processBits
  }

  public mutating func installSharedContext(
    _ domain: borrowing RiscvIommuDomain, pasid: UInt32, tables: RiscvIommuProcessTables
  ) -> SvaContextKey? {
    guard domain.installContext(process: pasid, tables: tables, unit: unit, memory: &memory)
    else { return nil }
    return SvaContextKey(addressSpace: UInt64(tables.space))
  }

  public mutating func detachSharedContext(_ domain: borrowing RiscvIommuDomain, pasid: UInt32)
    -> Bool
  {
    domain.detachContext(process: pasid, memory: &memory)
  }

  public mutating func invalidateSharedContext(
    _ domain: borrowing RiscvIommuDomain, pasid: UInt32, key: SvaContextKey, requester: UInt32?
  ) -> Bool {
    guard let requester, let space = UInt32(exactly: key.addressSpace) else { return false }
    return domain.invalidateContext(
      process: pasid, space: space, device: requester, unit: unit, memory: &memory,
      registers: &registers)
  }

  public mutating func invalidateSharedContextPage(
    _ domain: borrowing RiscvIommuDomain, pasid: UInt32, key: SvaContextKey, address: UInt64
  ) -> Bool {
    guard let space = UInt32(exactly: key.addressSpace) else { return false }
    return domain.invalidateContextPage(
      process: pasid, space: space, address: address, unit: unit, memory: &memory,
      registers: &registers)
  }

  public mutating func invalidateSharedDeviceCache(
    requester: UInt32, pasid: UInt32, address: UInt64, span: UInt8
  ) -> Bool {
    unit.invalidateDeviceCache(
      device: requester, process: pasid, address: address, span: span, registers: &registers,
      memory: &memory)
  }

  public mutating func releaseSharedContext(_ domain: borrowing RiscvIommuDomain, pasid: UInt32)
    -> Bool
  {
    domain.releaseContext(process: pasid, memory: &memory)
  }
}
