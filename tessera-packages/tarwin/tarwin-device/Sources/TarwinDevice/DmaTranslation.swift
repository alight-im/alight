/// What a domain's tables hold for one I/O virtual page.
public enum DmaLeaf: Equatable, Sendable {
  /// Nothing: the page was never mapped, or its retirement completed.
  case vacant
  /// A translation to this frame that the unit walks.
  case live(UInt64)
  /// The translation was removed and its frame is kept as the quarantine
  /// marker until the unit's cached copy and every offered device-cache
  /// copy have been invalidated and the marker is released.
  case detached(UInt64)
  /// The address is outside the domain, or the walk met memory it could not
  /// read or an entry no operation of the domain writes. Nothing may be
  /// concluded about the page.
  case damaged
}

/// One translation unit as the kernel's DMA path drives it (Tarwin §19.4
/// rule 1): the operations the backends (`Smmuv3Unit`, `VtdLegacyUnit`,
/// `VtdScalableUnit`, `AmdViUnit`, `RiscvIommuUnit`) have in common, with
/// the unit's registers and table memory behind them. A value is a handle
/// onto the unit, used under the lock that serializes the unit; no function
/// sleeps or allocates outside the unit's own table memory.
public protocol DmaTranslation {
  /// One group's address space in the unit.
  associatedtype Domain: ~Copyable
  /// One requester attached to a domain.
  associatedtype Binding: ~Copyable

  /// The I/O virtual addresses a domain of this unit translates.
  var aperture: DeviceRange { get }
  /// The size of one translated page.
  var pageBytes: UInt64 { get }
  /// The largest domain identifier the unit carries; identifiers are
  /// 1...domainLimit and unique among the unit's live domains.
  var domainLimit: UInt16 { get }
  /// Whether a requester may be offered an address translation cache.
  var deviceCaches: Bool { get }

  /// A fresh, empty domain under `id`.
  mutating func makeDomain(id: UInt16) -> Domain?
  /// Attach a blocked requester to `domain`. The requester stays unusable
  /// until `activate` answers true.
  mutating func bind(_ domain: borrowing Domain, requester: UInt32, deviceCache: Bool) -> Binding?
  /// The unit has observed the binding.
  mutating func activate(_ binding: inout Binding) -> Bool
  /// Detach a stopped and drained requester and drop everything the unit
  /// cached for it. False is retried with the same binding.
  mutating func retire(_ binding: inout Binding) -> Bool
  /// What the domain holds at `iova`.
  mutating func leaf(_ domain: borrowing Domain, iova: UInt64) -> DmaLeaf
  /// Install one pinned frame with exactly `access`; a unit without a
  /// write-only encoding refuses a device-write page when `memoryReadable`
  /// is false. An occupied page is never overwritten.
  mutating func mapPage(
    _ domain: borrowing Domain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool
  /// Remove a live translation, leaving its quarantine marker.
  mutating func detach(_ domain: borrowing Domain, iova: UInt64, frame: UInt64) -> Bool
  /// Invalidate the unit's cached translation of a detached page and wait
  /// for that to complete, which also waits out requests translated before
  /// it. The marker stays in force through every offered device-cache
  /// invalidation; only `releaseDetached` opens the slot.
  mutating func drainDetached(_ domain: borrowing Domain, iova: UInt64, frame: UInt64) -> Bool
  /// Clear a detached page's marker after the unit drain and every offered
  /// device-cache invalidation completed. Exact frame proof prevents a lost
  /// or reordered invalidation from becoming an aliased slot.
  mutating func releaseDetached(_ domain: borrowing Domain, iova: UInt64, frame: UInt64) -> Bool
  /// Invalidate 2^span pages at `address` in a requester's address
  /// translation cache and wait for its answer.
  mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8) -> Bool
}

/// An SMMUv3 as a `DmaTranslation`: stage 1 domains of 39-bit input and
/// 4 KiB pages, one ASID each.
public struct Smmuv3Translation<R: Smmuv3Registers, M: Smmuv3Memory>: DmaTranslation {
  public let unit: Smmuv3Unit
  public var registers: R
  public var memory: M
  /// Width of substream identifiers domains of this value may carry. Zero
  /// is the ordinary DMA-only profile; shared-virtual composition supplies
  /// the machine-admitted width explicitly.
  public let sharedPasidBits: UInt8

  public init(unit: Smmuv3Unit, registers: R, memory: M, sharedPasidBits: UInt8 = 0) {
    self.unit = unit
    self.registers = registers
    self.memory = memory
    self.sharedPasidBits = sharedPasidBits
  }

  // Page 0 is never an I/O virtual address of a domain.
  public var aperture: DeviceRange { DeviceRange(base: 4096, length: (1 << 39) - 4096) }
  public var pageBytes: UInt64 { 4096 }
  public var domainLimit: UInt16 { unit.maxAsid }
  public var deviceCaches: Bool { unit.ats }

  public mutating func makeDomain(id: UInt16) -> Smmuv3Domain? {
    Smmuv3Domain(asid: id, substreamBits: sharedPasidBits, unit: unit, memory: &memory)
  }
  public mutating func bind(
    _ domain: borrowing Smmuv3Domain, requester: UInt32, deviceCache: Bool
  ) -> Smmuv3Binding? {
    domain.bind(stream: requester, ats: deviceCache, unit: unit, memory: &memory)
  }
  public mutating func activate(_ binding: inout Smmuv3Binding) -> Bool {
    binding.activate(unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func retire(_ binding: inout Smmuv3Binding) -> Bool {
    binding.retire(
      requesterStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func leaf(_ domain: borrowing Smmuv3Domain, iova: UInt64) -> DmaLeaf {
    domain.leaf(iova: iova, memory: &memory)
  }
  public mutating func mapPage(
    _ domain: borrowing Smmuv3Domain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool {
    domain.mapPage(
      iova: iova, frame: frame, access: access, memoryReadable: memoryReadable, memory: &memory)
  }
  public mutating func detach(_ domain: borrowing Smmuv3Domain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.detach(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func drainDetached(_ domain: borrowing Smmuv3Domain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.drainDetached(
      iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func releaseDetached(
    _ domain: borrowing Smmuv3Domain, iova: UInt64, frame: UInt64
  ) -> Bool {
    domain.releaseDetached(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8)
    -> Bool
  {
    unit.invalidateDeviceCache(
      stream: requester, address: address, span: span, registers: &registers, memory: &memory)
  }
}

/// A legacy VT-d unit as a `DmaTranslation`: second-level domains of 39-bit
/// input and 4 KiB pages, reached through the unit's root table. The legacy
/// profile offers no device address-translation cache, so every device-cache
/// operation is refused rather than silently omitted.
public struct VtdLegacyTranslation<R: VtdRegisters, M: VtdTableMemory>: DmaTranslation {
  public let unit: VtdLegacyUnit
  public let rootTable: UInt64
  public let physicalBits: UInt8
  public var registers: R
  public var memory: M

  public init(unit: VtdLegacyUnit, rootTable: UInt64, physicalBits: UInt8, registers: R, memory: M) {
    self.unit = unit
    self.rootTable = rootTable
    self.physicalBits = physicalBits
    self.registers = registers
    self.memory = memory
  }

  public var aperture: DeviceRange { DeviceRange(base: 4096, length: (1 << 39) - 4096) }
  public var pageBytes: UInt64 { 4096 }
  public var domainLimit: UInt16 { unit.maxDomain }
  public var deviceCaches: Bool { false }

  public mutating func makeDomain(id: UInt16) -> VtdDomain? {
    VtdDomain(id: id, physicalBits: physicalBits, memory: &memory)
  }
  public mutating func bind(
    _ domain: borrowing VtdDomain, requester: UInt32, deviceCache: Bool
  ) -> VtdBinding? {
    guard !deviceCache, let source = UInt16(exactly: requester) else { return nil }
    return domain.bind(rootTable: rootTable, requester: source, unit: unit, memory: &memory)
  }
  /// Legacy units cache context entries. Publishing a binding therefore ends
  /// in the same synchronous context and translation invalidation pair that
  /// retirement uses; both operations are idempotent, so a timed-out attempt
  /// is retried exactly as written.
  public mutating func activate(_ binding: inout VtdBinding) -> Bool {
    unit.flushContexts(registers: &registers) && unit.flushTranslations(registers: &registers)
  }
  public mutating func retire(_ binding: inout VtdBinding) -> Bool {
    binding.retire(
      requesterStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func leaf(_ domain: borrowing VtdDomain, iova: UInt64) -> DmaLeaf {
    domain.leaf(iova: iova, memory: &memory)
  }
  /// Legacy second-level entries carry read and write separately, so a
  /// device-write page needs no read authority.
  public mutating func mapPage(
    _ domain: borrowing VtdDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool {
    domain.mapPage(iova: iova, frame: frame, access: access, memory: &memory)
  }
  public mutating func detach(_ domain: borrowing VtdDomain, iova: UInt64, frame: UInt64) -> Bool {
    domain.detach(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func drainDetached(_ domain: borrowing VtdDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.drainDetached(iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func releaseDetached(_ domain: borrowing VtdDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.releaseDetached(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8)
    -> Bool
  {
    false
  }
}

/// A scalable-mode VT-d unit as a `DmaTranslation`: second-level domains of
/// 39-bit input and 4 KiB pages that requests without a PASID use.
public struct VtdScalableTranslation<R: VtdRegisters, M: VtdTableMemory>: DmaTranslation {
  public let unit: VtdScalableUnit
  public var registers: R
  public var memory: M
  /// Width of PASIDs domains of this value may carry. Zero is the ordinary
  /// DMA-only profile; shared-virtual composition supplies the
  /// machine-admitted width explicitly.
  public let sharedPasidBits: UInt8

  public init(unit: VtdScalableUnit, registers: R, memory: M, sharedPasidBits: UInt8 = 0) {
    self.unit = unit
    self.registers = registers
    self.memory = memory
    self.sharedPasidBits = sharedPasidBits
  }

  public var aperture: DeviceRange { DeviceRange(base: 4096, length: (1 << 39) - 4096) }
  public var pageBytes: UInt64 { 4096 }
  public var domainLimit: UInt16 { unit.maxDomain }
  public var deviceCaches: Bool { unit.deviceTlb }

  public mutating func makeDomain(id: UInt16) -> VtdScalableDomain? {
    VtdScalableDomain(id: id, pasidBits: sharedPasidBits, unit: unit, memory: &memory)
  }
  public mutating func bind(
    _ domain: borrowing VtdScalableDomain, requester: UInt32, deviceCache: Bool
  ) -> VtdScalableBinding? {
    guard let source = UInt16(exactly: requester) else { return nil }
    return domain.bind(requester: source, deviceTlb: deviceCache, unit: unit, memory: &memory)
  }
  /// The root table is walked on every request and the unit caches no
  /// absent entry, so a published binding is in force.
  public mutating func activate(_ binding: inout VtdScalableBinding) -> Bool { true }
  public mutating func retire(_ binding: inout VtdScalableBinding) -> Bool {
    binding.retire(
      requesterStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func leaf(_ domain: borrowing VtdScalableDomain, iova: UInt64) -> DmaLeaf {
    domain.leaf(iova: iova, memory: &memory)
  }
  /// Second-level entries carry read and write separately, so a
  /// device-write page needs no read authority.
  public mutating func mapPage(
    _ domain: borrowing VtdScalableDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool {
    domain.mapPage(iova: iova, frame: frame, access: access, memory: &memory)
  }
  public mutating func detach(_ domain: borrowing VtdScalableDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.detach(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func drainDetached(
    _ domain: borrowing VtdScalableDomain, iova: UInt64, frame: UInt64
  ) -> Bool {
    domain.drainDetached(
      iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func releaseDetached(
    _ domain: borrowing VtdScalableDomain, iova: UInt64, frame: UInt64
  ) -> Bool {
    domain.releaseDetached(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8)
    -> Bool
  {
    guard let source = UInt16(exactly: requester) else { return false }
    return unit.invalidateDeviceCache(
      requester: source, address: address, span: span, registers: &registers, memory: &memory)
  }
}

/// An AMD-Vi unit as a `DmaTranslation`: host page table domains of 39-bit
/// input and 4 KiB pages.
public struct AmdViTranslation<R: AmdViRegisters, M: AmdViMemory>: DmaTranslation {
  public let unit: AmdViUnit
  public var registers: R
  public var memory: M

  public init(unit: AmdViUnit, registers: R, memory: M) {
    self.unit = unit
    self.registers = registers
    self.memory = memory
  }

  public var aperture: DeviceRange { DeviceRange(base: 4096, length: (1 << 39) - 4096) }
  public var pageBytes: UInt64 { 4096 }
  public var domainLimit: UInt16 { .max }
  public var deviceCaches: Bool { unit.ats }

  public mutating func makeDomain(id: UInt16) -> AmdViDomain? {
    AmdViDomain(id: id, memory: &memory)
  }
  public mutating func bind(_ domain: borrowing AmdViDomain, requester: UInt32, deviceCache: Bool)
    -> AmdViBinding?
  {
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
  public mutating func leaf(_ domain: borrowing AmdViDomain, iova: UInt64) -> DmaLeaf {
    domain.leaf(iova: iova, memory: &memory)
  }
  /// Host page table entries carry read and write separately, so a
  /// device-write page needs no read authority.
  public mutating func mapPage(
    _ domain: borrowing AmdViDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool {
    domain.mapPage(iova: iova, frame: frame, access: access, memory: &memory)
  }
  public mutating func detach(_ domain: borrowing AmdViDomain, iova: UInt64, frame: UInt64) -> Bool
  {
    domain.detach(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func drainDetached(_ domain: borrowing AmdViDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.drainDetached(
      iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func releaseDetached(_ domain: borrowing AmdViDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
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

/// A RISC-V IOMMU as a `DmaTranslation`: first-stage Sv39 domains of 4 KiB
/// pages over the lower half of the input space.
public struct RiscvIommuTranslation<R: RiscvIommuRegisters, M: RiscvIommuMemory>: DmaTranslation {
  public let unit: RiscvIommuUnit
  public var registers: R
  public var memory: M
  /// Width of process identifiers (PASIDs) domains of this value may
  /// carry. Zero is the ordinary DMA-only profile; shared-virtual
  /// composition supplies the machine-admitted width explicitly.
  public let sharedPasidBits: UInt8

  public init(unit: RiscvIommuUnit, registers: R, memory: M, sharedPasidBits: UInt8 = 0) {
    self.unit = unit
    self.registers = registers
    self.memory = memory
    self.sharedPasidBits = sharedPasidBits
  }

  public var aperture: DeviceRange { DeviceRange(base: 4096, length: (1 << 38) - 4096) }
  public var pageBytes: UInt64 { 4096 }
  public var domainLimit: UInt16 { .max }
  public var deviceCaches: Bool { unit.ats }

  public mutating func makeDomain(id: UInt16) -> RiscvIommuDomain? {
    RiscvIommuDomain(space: UInt32(id), processBits: sharedPasidBits, unit: unit, memory: &memory)
  }
  public mutating func bind(
    _ domain: borrowing RiscvIommuDomain, requester: UInt32, deviceCache: Bool
  ) -> RiscvIommuBinding? {
    domain.bind(device: requester, ats: deviceCache, unit: unit, memory: &memory)
  }
  public mutating func activate(_ binding: inout RiscvIommuBinding) -> Bool {
    binding.activate(unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func retire(_ binding: inout RiscvIommuBinding) -> Bool {
    binding.retire(
      deviceStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func leaf(_ domain: borrowing RiscvIommuDomain, iova: UInt64) -> DmaLeaf {
    domain.leaf(iova: iova, memory: &memory)
  }
  public mutating func mapPage(
    _ domain: borrowing RiscvIommuDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool {
    domain.mapPage(
      iova: iova, frame: frame, access: access, memoryReadable: memoryReadable, memory: &memory)
  }
  public mutating func detach(_ domain: borrowing RiscvIommuDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    domain.detach(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func drainDetached(
    _ domain: borrowing RiscvIommuDomain, iova: UInt64, frame: UInt64
  ) -> Bool {
    domain.drainDetached(
      iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers)
  }
  public mutating func releaseDetached(
    _ domain: borrowing RiscvIommuDomain, iova: UInt64, frame: UInt64
  ) -> Bool {
    domain.releaseDetached(iova: iova, frame: frame, memory: &memory)
  }
  public mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8)
    -> Bool
  {
    unit.invalidateDeviceCache(
      device: requester, address: address, span: span, registers: &registers, memory: &memory)
  }
}
