public enum DmaAccess: Equatable, Sendable {
  case deviceRead
  case deviceWrite
  case both
  /// The rights the Memory handle of a mapping with this access carries.
  public var memoryRights: UInt64 {
    switch self {
    case .deviceRead: 4
    case .deviceWrite: 8
    case .both: 12
    }
  }
}
public struct DmaSpan: Equatable {
  public let offset: UInt64
  public let bytes: UInt64
  public let access: DmaAccess

  public init(offset: UInt64, bytes: UInt64, access: DmaAccess) {
    self.offset = offset
    self.bytes = bytes
    self.access = access
  }
}
public struct DmaMapping: Equatable {
  public let id: UInt64
  public let address: UInt64

  public init(id: UInt64, address: UInt64) {
    self.id = id
    self.address = address
  }
}
public enum MapDma: Equatable {
  case refused
  case retry
  case mapped(DmaMapping)
  case quarantined(UInt64)
}
public struct DomainEntry {
  let id: UInt64
  var buffer: UInt64 = 0
  var peer: PeerDmaReference? = nil
  var retirement: DmaRetirement

  public static var vacant: Self {
    Self(id: 0, retirement: DmaRetirement(domain: 0, pin: 0, base: 0, bytes: 0, phase: .released))
  }
}

// Serialized with slot revocation. VM's pin resolves COW, exact writable
// range, ownership and charge; mapPinned installs only the requested access.
// A zero pin is failure; no identity address, pin, or partially installed
// translation is ever returned to a driver.
public struct SlotDomain: ~Copyable {
  public let group: UInt64
  public let koid: UInt64
  public let epoch: UInt64
  public let aperture: DeviceRange
  public let page: UInt64
  public internal(set) var serial: UInt64 = 0
  public internal(set) var count: Int = 0
  public private(set) var revoking = false
  private let entries: UnsafeMutableBufferPointer<DomainEntry>

  var hasCapacity: Bool { count < entries.count && serial < .max }

  /// Under the domain lock, before installing the new buffer handle.
  mutating func bindLastMapping(_ id: UInt64, buffer: UInt64) {
    precondition(
      count > 0 && entries[count - 1].id == id && entries[count - 1].buffer == 0 && buffer != 0)
    entries[count - 1].buffer = buffer
  }

  func mapping(forBuffer buffer: UInt64) -> UInt64? {
    guard buffer != 0 else { return nil }
    for i in 0..<count where entries[i].buffer == buffer { return entries[i].id }
    return nil
  }

  /// True while a mapping made for the DmaBuffer with this koid is still in
  /// the domain: mapped, or part-way through its retirement.
  public func holds(buffer: UInt64) -> Bool { mapping(forBuffer: buffer) != nil }

  func extent(for id: UInt64) -> (base: UInt64, bytes: UInt64)? {
    for i in 0..<count where entries[i].id == id {
      return (entries[i].retirement.base, entries[i].retirement.bytes)
    }
    return nil
  }

  /// Peer metadata is visible to the registry composition so it can choose
  /// the correct reservation-release operation and can fence every target
  /// domain when the source slot's epoch is revoked.
  public func peerMapping(for id: UInt64) -> PeerDmaReference? {
    for i in 0..<count where entries[i].id == id { return entries[i].peer }
    return nil
  }

  public mutating func create(
    _ domain: borrowing PinnedIoHandle, _ memory: borrowing PinnedIoHandle, _ slot: DeviceSlotState,
    _ process: UInt64,
    _ memorySize: UInt64, _ span: DmaSpan, _ randomWord: UInt64, _ pin: (UInt64, DmaSpan) -> UInt64,
    _ mapPinned: (UInt64, UInt64, UInt64, DmaSpan) -> Bool
  ) -> MapDma {
    if revoking || !domain.permits(.dmaBufferCreate, koid) || slot.group != group
      || !slot.owns(process, epoch)
      || !hasCapacity
      || !deviceAligned(span.offset, page)
      || span.bytes == 0 || !deviceAligned(span.bytes, page) || span.offset >= memorySize
      || span.bytes > memorySize - span.offset
    {
      return .refused
    }
    let required = span.access.memoryRights
    if memory.koid == 0 || memory.kind != .memory || memory.rights & required != required {
      return .refused
    }
    let candidate = chooseDmaAddress(aperture, span.bytes, page, randomWord, count) { i in
      DeviceRange(base: entries[i].retirement.base, length: entries[i].retirement.bytes)
    }
    switch candidate {
    case .unavailable: return .retry
    case .selected(let iova):
      let pinned = pin(memory.koid, span)
      if pinned == 0 { return .refused }
      serial += 1
      let entry = DomainEntry(
        id: serial,
        retirement: DmaRetirement(
          domain: koid, pin: pinned, base: iova, bytes: span.bytes, phase: .mapped))
      entries[count] = entry
      count += 1
      if !mapPinned(koid, iova, pinned, span) { return .quarantined(serial) }
      return .mapped(DmaMapping(id: serial, address: iova))
    }
  }

  /// Install one authenticated peer aperture in this target domain. The
  /// caller holds the target domain lock and supplies DeviceKit's live-pair
  /// authentication plus the platform's ACS/IOMMU path verdict. The physical
  /// aperture is device memory, so there is no memory-object pin. After every
  /// authentication and admission check passes, `acquireConsent` takes the
  /// mapping's reference before the entry exists or the IOMMU is touched;
  /// the reservation remains held until the same synchronous retirement
  /// sequence as an ordinary DMA mapping completes.
  public mutating func createPeer(
    _ domain: borrowing PinnedIoHandle, _ slot: DeviceSlotState, _ process: UInt64,
    _ consent: PeerDmaConsent, _ randomWord: UInt64,
    _ acquireConsent: (UInt64) -> Bool,
    _ validateConsent: (PeerDmaConsent) -> Bool,
    _ isolatedPath: (PeerDmaConsent) -> Bool,
    _ installPeer: (UInt64, UInt64, DeviceRange, DmaAccess) -> Bool
  ) -> MapDma {
    if revoking || !domain.permits(.dmaBufferCreate, koid) || slot.group != group
      || !slot.owns(process, epoch)
      || consent.target.group != group || consent.target.epoch != epoch
      || consent.target.process != process
      || !hasCapacity
      || !deviceAligned(consent.aperture.base, page)
      || !deviceAligned(consent.aperture.length, page)
      || consent.aperture.length > aperture.length
      || !validateConsent(consent) || !isolatedPath(consent)
    {
      return .refused
    }
    let candidate = chooseDmaAddress(aperture, consent.aperture.length, page, randomWord, count) { i in
      DeviceRange(base: entries[i].retirement.base, length: entries[i].retirement.bytes)
    }
    switch candidate {
    case .unavailable:
      return .retry
    case .selected(let iova):
      // The reservation reference must exist before the mapping can exist.
      // Taking it here, after admission and before the entry is published,
      // makes an acquisition failure an ordinary refusal rather than a
      // quarantined mapping whose retirement could never release anything.
      guard acquireConsent(consent.id) else { return .refused }
      serial += 1
      var entry = DomainEntry(
        id: serial,
        retirement: DmaRetirement(
          domain: koid, pin: consent.id, base: iova, bytes: consent.aperture.length,
          phase: .mapped))
      entry.peer = PeerDmaReference(
        consent: consent.id, sourceGroup: consent.source.group,
        sourceEpoch: consent.source.epoch, aperture: consent.aperture, access: consent.access)
      entries[count] = entry
      count += 1
      if !installPeer(koid, iova, consent.aperture, consent.access) {
        return .quarantined(serial)
      }
      return .mapped(DmaMapping(id: serial, address: iova))
    }
  }

  /// Retire every peer mapping whose source is exactly the revoked group and
  /// epoch. Target-domain teardown uses `revokeAll`; this narrower sweep is
  /// for source-slot restart or removal, where the aperture may be reassigned
  /// while the target device and domain continue running. A failed step keeps
  /// both the IOVA and the aperture reservation quarantined for retry.
  public mutating func retirePeerSource(
    sourceGroup: UInt64, sourceEpoch: UInt64,
    detach: (UInt64, UInt64, UInt64) -> Bool,
    invalidate: (UInt64, UInt64, UInt64) -> Bool,
    drainAtcs: (UInt64, UInt64, UInt64) -> Bool,
    drainWrites: (UInt64, UInt64, UInt64) -> Bool,
    releaseReservation: (UInt64) -> Bool,
    retired: (UInt64) -> Void
  ) -> Bool {
    guard !revoking else { return false }
    var i = count
    while i > 0 {
      i -= 1
      guard let peer = entries[i].peer,
        peer.sourceGroup == sourceGroup, peer.sourceEpoch == sourceEpoch
      else { continue }
      let id = entries[i].id
      guard retireEntry(i, detach, invalidate, drainAtcs, drainWrites, releaseReservation)
      else { return false }
      retired(id)
    }
    return true
  }

  /// Retire every peer mapping made from exactly one revoked consent. The
  /// consent identifier, not a driver-restated aperture or IOVA, is the
  /// authority key: several mappings may share one continuing consent and
  /// all of them end when DeviceKit withdraws or invalidates it. Each entry
  /// still completes the full synchronous retirement sequence before its
  /// reservation reference is dropped; a failed step leaves that entry
  /// quarantined for the same call to retry, while entries already retired
  /// are not revisited.
  public mutating func retirePeerConsent(
    _ consent: UInt64,
    detach: (UInt64, UInt64, UInt64) -> Bool,
    invalidate: (UInt64, UInt64, UInt64) -> Bool,
    drainAtcs: (UInt64, UInt64, UInt64) -> Bool,
    drainWrites: (UInt64, UInt64, UInt64) -> Bool,
    releaseReservation: (UInt64) -> Bool,
    retired: (UInt64) -> Void
  ) -> Bool {
    guard !revoking else { return false }
    var i = count
    while i > 0 {
      i -= 1
      guard entries[i].peer?.consent == consent else { continue }
      let id = entries[i].id
      guard retireEntry(i, detach, invalidate, drainAtcs, drainWrites, releaseReservation)
      else { return false }
      retired(id)
    }
    return true
  }

  // Internal mapping IDs only, after DmaBuffer-close authority has been
  // resolved. A failed retirement stays in the address allocator's set.
  public mutating func retire(
    _ id: UInt64, _ detach: (UInt64, UInt64, UInt64) -> Bool,
    _ invalidate: (UInt64, UInt64, UInt64) -> Bool, _ drainAtcs: (UInt64, UInt64, UInt64) -> Bool,
    _ drainWrites: (UInt64, UInt64, UInt64) -> Bool,
    _ releaseReservation: (DmaReservation) -> Bool
  ) -> Bool {
    guard !revoking else { return false }
    for i in 0..<count {
      if entries[i].id == id {
        let peer = entries[i].peer != nil
        func releasePin(_ token: UInt64) -> Bool {
          releaseReservation(peer ? .peerConsent(token) : .memoryPin(token))
        }
        return retireEntry(i, detach, invalidate, drainAtcs, drainWrites, releasePin)
      }
    }
    return false
  }

  private mutating func retireEntry(
    _ i: Int, _ detach: (UInt64, UInt64, UInt64) -> Bool,
    _ invalidate: (UInt64, UInt64, UInt64) -> Bool, _ drainAtcs: (UInt64, UInt64, UInt64) -> Bool,
    _ drainWrites: (UInt64, UInt64, UInt64) -> Bool, _ releasePin: (UInt64) -> Bool
  ) -> Bool {
    guard entries[i].retirement.retire(detach, invalidate, drainAtcs, drainWrites, releasePin)
    else { return false }
    count -= 1
    entries[i] = entries[count]
    entries[count] = .vacant
    return true
  }

  /// Under the original domain lock during group teardown. Seal admission
  /// before testing quiescence. Successful entries never reappear on retry.
  public mutating func revokeAll(
    group: UInt64, epoch: UInt64, requestersStoppedAndDrained: Bool,
    detach: (UInt64, UInt64, UInt64) -> Bool, invalidate: (UInt64, UInt64, UInt64) -> Bool,
    drainAtcs: (UInt64, UInt64, UInt64) -> Bool, drainWrites: (UInt64, UInt64, UInt64) -> Bool,
    releaseReservation: (DmaReservation) -> Bool,
    retired: (UInt64, UInt64?) -> Void
  ) -> Bool {
    guard self.group == group, self.epoch == epoch else { return false }
    revoking = true
    guard requestersStoppedAndDrained else { return false }
    while count > 0 {
      let i = count - 1
      let id = entries[i].id
      let buffer = entries[i].buffer
      let peer = entries[i].peer != nil
      func releasePin(_ token: UInt64) -> Bool {
        releaseReservation(peer ? .peerConsent(token) : .memoryPin(token))
      }
      guard retireEntry(i, detach, invalidate, drainAtcs, drainWrites, releasePin) else { return false }
      retired(id, buffer == 0 ? nil : buffer)
    }
    return true
  }

  /// The registry supplies exclusively owned, initialized slab storage that
  /// outlives this domain. Drain all mappings before releasing that slab.
  public init(
    group: UInt64, koid: UInt64, epoch: UInt64, aperture: DeviceRange, page: UInt64,
    storage: UnsafeMutableBufferPointer<DomainEntry>
  ) {
    self.group = group
    self.koid = koid
    self.epoch = epoch
    self.aperture = aperture
    self.page = page
    self.entries = storage
  }
}
