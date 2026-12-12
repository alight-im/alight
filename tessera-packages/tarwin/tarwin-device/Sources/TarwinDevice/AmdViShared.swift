/// A process address space a device reaches through one PASID, for shared
/// virtual addressing: the process's own four-level long-mode page-table
/// root, pinned by the caller for the life of the context.
///
/// The unit honours a request that asks for privileged mode with supervisor
/// rights and has no per-context way to refuse it. privilegedRequestsExcluded
/// is the caller's statement that no such request can reach these tables:
/// every requester of the group has PASID privileged mode disabled in
/// configuration space the driver cannot write, and none is a device whose
/// conformance to that setting is not trusted (an externally attached
/// one), or the tables map nothing with supervisor rights.
public struct AmdViProcessTables: Equatable, Sendable {
  public let table: UInt64, fiveLevel: Bool, privilegedRequestsExcluded: Bool
  public init(table: UInt64, fiveLevel: Bool, privilegedRequestsExcluded: Bool) {
    self.table = table
    self.fiveLevel = fiveLevel
    self.privilegedRequestsExcluded = privilegedRequestsExcluded
  }
}

/// The DMA address space of a slot whose group shares process address
/// spaces with its devices. The unit selects processor-format tables by
/// PASID: requests without one use PASID 0, a four-level table this domain
/// owns (39-bit input, 4 KiB pages), and process address spaces are bound
/// to further PASIDs. The PASID table is shared by every device of the
/// group. Host translation is off for these devices, so what the tables
/// name is system memory.
public struct AmdViSharedDomain: ~Copyable {
  public let id: UInt16, root: UInt64
  public let pasidBits: UInt8
  private let contexts: UInt64, twoLevel: Bool
  private static let present: UInt64 = 1, write: UInt64 = 1 << 1, user: UInt64 = 1 << 2
  private static let accessed: UInt64 = 1 << 5, dirty: UInt64 = 1 << 6
  private static let address: UInt64 = 0x000f_ffff_ffff_f000
  private static let link = present | write | user | accessed

  /// pasidBits is clamped to what the unit carries and to a PASID table of
  /// one page of second-level tables. A unit that cannot translate by
  /// PASID has no shared domain: use `AmdViDomain`.
  public init?<M: AmdViMemory & ~Copyable>(
    id: UInt16, pasidBits wanted: UInt8, unit: AmdViUnit, memory: inout M
  ) {
    let bits = min(min(wanted, unit.pasidBits), unit.contextLevels ? 15 : 9)
    guard id != 0, bits != 0, let root = memory.allocatePage(), AmdViUnit.page(root),
      let contexts = memory.allocatePage(), AmdViUnit.page(contexts), contexts != root
    else { return nil }
    let two = bits > 9
    if two {
      guard let first = memory.allocatePage(), AmdViUnit.page(first), first != root,
        first != contexts, memory.publish(first, root | Self.present),
        memory.publish(contexts, first | Self.present)
      else { return nil }
    } else {
      guard memory.publish(contexts, root | Self.present) else { return nil }
    }
    self.id = id
    self.root = root
    self.contexts = contexts
    twoLevel = two
    pasidBits = bits
  }

  private func context<M: AmdViMemory & ~Copyable>(
    _ pasid: UInt32, create: Bool, memory: inout M
  ) -> UInt64? {
    guard pasid != 0, pasid >> pasidBits == 0 else { return nil }
    guard twoLevel else { return contexts + UInt64(pasid) * 8 }
    let slot = contexts + UInt64(pasid >> 9) * 8
    guard let old = memory.word(slot) else { return nil }
    let table: UInt64
    if old == 0 {
      guard create, let fresh = memory.allocatePage(), AmdViUnit.page(fresh),
        memory.publish(slot, fresh | Self.present)
      else { return nil }
      table = fresh
    } else {
      table = old & Self.address
      guard old == table | Self.present, AmdViUnit.page(table) else { return nil }
    }
    return table + UInt64(pasid & 511) * 8
  }

  private func leaf<M: AmdViMemory & ~Copyable>(_ iova: UInt64, create: Bool, memory: inout M)
    -> UInt64?
  {
    guard iova != 0, iova & 4095 == 0, iova < (1 << 39) else { return nil }
    var table = root
    var shift: UInt64 = 39
    while shift > 12 {
      let slot = table + ((iova >> shift) & 511) * 8
      guard let entry = memory.word(slot) else { return nil }
      if entry == 0 {
        guard create, let fresh = memory.allocatePage(), AmdViUnit.page(fresh),
          memory.publish(slot, fresh | Self.link)
        else { return nil }
        table = fresh
      } else {
        let next = entry & Self.address
        guard entry == next | Self.link, AmdViUnit.page(next) else { return nil }
        table = next
      }
      shift -= 9
    }
    return table + ((iova >> 12) & 511) * 8
  }

  /// Read one host-table leaf without creating a table. A zero slot is
  /// vacant; a present processor-format user leaf is live; a not-present
  /// nonzero leaf is the detached quarantine marker of exactly that frame.
  /// Any other encoding is damaged evidence and makes the domain unusable
  /// rather than being reinterpreted as vacancy.
  public func leaf<M: AmdViMemory & ~Copyable>(iova: UInt64, memory: inout M) -> DmaLeaf {
    guard iova != 0, iova & 4095 == 0, iova < (1 << 39) else { return .damaged }
    var table = root
    var shift: UInt64 = 39
    while shift > 12 {
      let slot = table + ((iova >> shift) & 511) * 8
      guard let link = memory.word(slot) else { return .damaged }
      // An absent upper-level entry means the whole subtree is vacant; it
      // is not damage. A present one must be exactly the link encoding the
      // domain writes, or interpreting it as a table would hide corruption.
      if link == 0 { return .vacant }
      let next = link & Self.address
      guard link == next | Self.link, AmdViUnit.page(next) else { return .damaged }
      table = next
      shift -= 9
    }
    let slot = table + ((iova >> 12) & 511) * 8
    guard let word = memory.word(slot) else { return .damaged }
    if word == 0 { return .vacant }
    let frame = word & Self.address
    guard AmdViUnit.page(frame) else { return .damaged }
    if word & Self.present != 0 {
      let bits = word & ~Self.address
      let required = Self.present | Self.user | Self.accessed
      let allowed = required | Self.write | Self.dirty
      guard bits & required == required, bits & ~allowed == 0,
        bits & Self.write == 0 || bits & Self.dirty != 0
      else { return .damaged }
      return .live(frame)
    }
    return word == frame ? .detached(frame) : .damaged
  }

  /// The slot/domain owner supplies only a currently pinned, authorized
  /// frame. An existing entry cannot be widened or overwritten. Processor
  /// tables have no write-only encoding, so a device-write mapping is also
  /// device-readable: it is refused unless the caller holds read authority
  /// over the same memory. Leaves are user pages with accessed (and, when
  /// writable, dirty) set, so the unit never updates them.
  public func mapPage<M: AmdViMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, access: DmaAccess, memoryReadable: Bool, memory: inout M
  ) -> Bool {
    guard AmdViUnit.page(frame), access == .deviceRead || memoryReadable,
      let entry = leaf(iova, create: true, memory: &memory), memory.word(entry) == 0
    else { return false }
    var bits = Self.present | Self.user | Self.accessed
    if access != .deviceRead { bits |= Self.write | Self.dirty }
    return memory.publish(entry, frame | bits)
  }
  public func detach<M: AmdViMemory & ~Copyable>(iova: UInt64, frame: UInt64, memory: inout M)
    -> Bool
  {
    guard AmdViUnit.page(frame), let e = leaf(iova, create: false, memory: &memory),
      let old = memory.word(e), old & Self.present != 0, old & Self.address == frame
    else { return false }
    return memory.publish(e, frame)
  }
  /// A not-present but nonzero leaf quarantines the IOVA across failed
  /// invalidations; mapping requires a zero slot. Device caches are the
  /// caller's separate `invalidateDeviceCache` step (without a PASID)
  /// after this unit drain and before `releaseDetached`.
  public func drainDetached<M: AmdViMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    iova: UInt64, frame: UInt64, unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard AmdViUnit.page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == frame
    else { return false }
    return unit.execute(
      .guestPage(id, 0, iova, tables: false), nil, registers: &registers, memory: &memory)
  }
  /// Complete a detached page's quarantine after the unit and every offered
  /// device cache have been drained. The exact frame proof prevents a lost or
  /// reordered invalidation from becoming an aliased slot.
  public func releaseDetached<M: AmdViMemory & ~Copyable>(
    iova: UInt64, frame: UInt64, memory: inout M
  ) -> Bool {
    guard AmdViUnit.page(frame), let e = leaf(iova, create: false, memory: &memory),
      memory.word(e) == frame
    else { return false }
    return memory.publish(e, 0)
  }

  /// Bind a process address space to a vacant PASID. The kernel chose the
  /// PASID; its previous occupant was fully retired.
  public func installContext<M: AmdViMemory & ~Copyable>(
    pasid: UInt32, tables: AmdViProcessTables, memory: inout M
  ) -> Bool {
    guard tables.privilegedRequestsExcluded, !tables.fiveLevel, AmdViUnit.page(tables.table),
      tables.table != root, let c = context(pasid, create: true, memory: &memory),
      memory.word(c) == 0
    else { return false }
    return memory.publish(c, tables.table | Self.present)
  }
  /// Stop new walks through a process context. The table pointer stays as
  /// the quarantine marker until `releaseContext`.
  public func detachContext<M: AmdViMemory & ~Copyable>(pasid: UInt32, memory: inout M) -> Bool {
    guard let c = context(pasid, create: false, memory: &memory), let old = memory.word(c),
      old != 0
    else { return false }
    return old & Self.present == 0 || memory.publish(c, old & ~Self.present)
  }
  /// Drop the unit's cached copy of a detached context and every cached
  /// translation of it. Each bound device's cache is the caller's separate
  /// `invalidateDeviceCache(device:pasid:)` step.
  public func invalidateContext<M: AmdViMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    pasid: UInt32, unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard let c = context(pasid, create: false, memory: &memory), let old = memory.word(c),
      old != 0, old & Self.present == 0
    else { return false }
    return unit.execute(.guestAll(id, pasid), nil, registers: &registers, memory: &memory)
  }
  /// After the process removed or narrowed one page of a live context: drop
  /// the unit's cached translation of it, upper levels included. The
  /// process's own shootdown does not complete before this and the
  /// device-cache step have.
  public func invalidateContextPage<M: AmdViMemory & ~Copyable, R: AmdViRegisters & ~Copyable>(
    pasid: UInt32, address: UInt64, unit: AmdViUnit, memory: inout M, registers: inout R
  ) -> Bool {
    guard address & 4095 == 0, let c = context(pasid, create: false, memory: &memory),
      let old = memory.word(c), old != 0
    else { return false }
    return unit.execute(
      .guestPage(id, pasid, address, tables: true), nil, registers: &registers, memory: &memory)
  }
  /// After `invalidateContext` and every device's cache invalidation
  /// succeeded: make the PASID reusable.
  public func releaseContext<M: AmdViMemory & ~Copyable>(pasid: UInt32, memory: inout M) -> Bool {
    guard let c = context(pasid, create: false, memory: &memory), let old = memory.word(c),
      old != 0, old & Self.present == 0
    else { return false }
    return memory.publish(c, 0)
  }

  /// Install on a blocked device. The device stays unusable until
  /// `activate` succeeds. The address translation cache is offered to the
  /// device only when asked and forwarded by the unit.
  public func bind<M: AmdViMemory & ~Copyable>(
    device: UInt16, ats: Bool, unit: AmdViUnit, memory: inout M
  ) -> AmdViBinding? {
    guard unit.pasidBits != 0, unit.servicesPageRequests, !ats || unit.ats,
      let entry = unit.entry(device),
      memory.word(entry) == AmdViUnit.blocked, memory.word(entry + 8) == 0
    else { return nil }
    // The PASID table pointer is split over both words.
    let control =
      UInt64(id) | (ats ? 1 << 32 : 0) | ((contexts >> 15) & 0xffff) << 16
      | ((contexts >> 31) & 0x1f_ffff) << 43
    // No host table: the entry's own permissions admit what the PASID
    // tables translate. Requests without a PASID use PASID 0. Bit 52 is
    // the architectural page-request enable: binding a shared domain on a
    // unit that cannot log and answer requests would leave faulting devices
    // waiting forever, so the guard above fails closed instead.
    let translation =
      AmdViUnit.blocked | 1 << 61 | 1 << 62 | 1 << 55 | 1 << 54 | 1 << 52
      | (twoLevel ? 1 << 56 : 0) | ((contexts >> 12) & 7) << 58
    guard memory.publish(entry + 8, control), memory.publish(entry, translation) else {
      return nil
    }
    return AmdViBinding(
      device: device, entry: entry, translation: translation, control: control, domain: id,
      ats: ats, shared: true)
  }
}
