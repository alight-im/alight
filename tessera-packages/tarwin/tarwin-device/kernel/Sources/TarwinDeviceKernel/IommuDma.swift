import TarwinDevice
import TarwinObject

/// What DMA needs from the memory manager and the random generator (Tarwin
/// §19.4 rule 1): the Memory pages behind a mapping. Every function runs
/// under the device lock with preemption disabled.
public protocol DmaMemoryPins {
  /// `DeviceDmaHardware.prepare`: the one function here that runs in the
  /// calling thread with no lock held and may wait. A memory manager whose
  /// pins can wait answers here and leaves `bytes(of:)` nil and `pin` zero;
  /// nil, the default, pins in `pin`.
  mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> DmaPrepared?
  /// The size of a Memory object in bytes; nil when it cannot be read now.
  mutating func bytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64?
  /// Pin the pages of `span` for its access, copy-on-write resolved and the
  /// pages charged; a nonzero token owns the pin until `unpin`.
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64
  /// The physical address of page `page` of a pin, counted from the start
  /// of its span; nil when the token names no pin or the page is outside it.
  mutating func frame(pin: UInt64, page: UInt64) -> UInt64?
  mutating func unpin(_ pin: UInt64) -> Bool
  /// Give back the reservation of a peer consent (Tarwin §19.4 rule 4).
  mutating func releasePeerConsent(_ consent: UInt64) -> Bool
  /// One word from the kernel's random generator; nil when none is ready.
  mutating func randomWord() -> UInt64?
  /// Developer-mode recording (Tarwin §33).
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64)
  mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64)
}

extension DmaMemoryPins {
  // Invariant: Nothing is read through the header.
  @_semantics("tarwin.context.any")
  public mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan)
    -> DmaPrepared?
  { nil }
  @_semantics("tarwin.context.any")
  public mutating func recordDmaMap(
    lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64
  ) {}
  @_semantics("tarwin.context.any")
  public mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {}
}

/// One group's domain in a translation unit. The domain and its tables stay
/// with the record from the first lease of the group on: a later lease of
/// the same group attaches its requesters to the same, by then empty,
/// tables, so a lease allocates table memory only for addresses no earlier
/// lease reached.
public struct IommuGroupRecord<T: DmaTranslation>: ~Copyable {
  static var unused: UInt8 { @_semantics("tarwin.context.any") get { 0 } }
  // The record has a group and no requester is attached.
  static var idle: UInt8 { @_semantics("tarwin.context.any") get { 1 } }
  static var attached: UInt8 { @_semantics("tarwin.context.any") get { 2 } }
  // A requester could not be detached yet: the group stays quarantined.
  static var retiring: UInt8 { @_semantics("tarwin.context.any") get { 3 } }

  var group: UInt64 = 0
  var epoch: UInt64 = 0
  var state: UInt8 = 0
  var deviceCaches = false
  var requesters = 0
  // Pages whose leaf is not vacant.
  var pages: UInt64 = 0
  var domain: T.Domain? = nil
  // The next record without a group, or -1; in record 0, `free` is the
  // first of them.
  var next: Int32 = -1
  var free: Int32 = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One requester of a group's domain: its identifier in the unit and the
/// binding that attached it.
public struct IommuRequesterRecord<T: DmaTranslation>: ~Copyable {
  var requester: UInt32 = 0
  var binding: T.Binding? = nil
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The domains of one translation unit, by device group (Tarwin §19.4 rule
/// 1): what `DeviceCallMachine.isolate` attaches, what `DeviceDmaHardware`
/// maps into and what the group's teardown detaches. Nothing is allocated:
/// the records are the composition's pinned storage, a group is found by
/// one probe of an index, and a record's position is its domain identifier,
/// so identifiers are unique in the unit by construction. Every function
/// runs under the device lock, which serializes the unit.
@safe
public struct IommuDomains<T: DmaTranslation>: @unchecked Sendable {
  private let records: DeviceSlab<IommuGroupRecord<T>>
  private let requesters: DeviceSlab<IommuRequesterRecord<T>>
  private let index: DeviceSlab<Int32>
  /// The most requesters (functions and their aliases) one group attaches.
  public let requesterLimit: Int

  /// `records` holds one initialized record for every group the machine
  /// can hold behind the unit (a group keeps its record, and its domain,
  /// until `forget`), no more than the unit has domain identifiers, or
  /// the attach of a group past them is refused; `requesters` `requesterLimit` times as
  /// many initialized records, and `index` a power of two of words, at
  /// least twice the record count. The storage outlives the value and is
  /// reached only through it.
  // Invariant: The caller's promise above, taken once by the slabs.
  @_semantics("tarwin.context.any")
  public init?(
    records: UnsafeMutableBufferPointer<IommuGroupRecord<T>>,
    requesters: UnsafeMutableBufferPointer<IommuRequesterRecord<T>>,
    index: UnsafeMutableBufferPointer<Int32>
  ) {
    guard let records = unsafe DeviceSlab(records), let requesters = unsafe DeviceSlab(requesters),
      let index = unsafe DeviceSlab(index), records.count <= Int(UInt16.max),
      requesters.count % records.count == 0, index.count >= 2 * records.count,
      index.count & (index.count - 1) == 0
    else { return nil }
    self.records = records
    self.requesters = requesters
    self.index = index
    requesterLimit = requesters.count / records.count
    for i in 0..<index.count { index[i] = -1 }
    for i in 0..<records.count {
      records[i].next = i + 1 < records.count ? Int32(truncatingIfNeeded: i + 1) : -1
    }
    records[0].free = 0
  }

  @_semantics("tarwin.context.any")
  @inline(__always)
  private func home(_ group: UInt64) -> Int {
    var x = group &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return Int(truncatingIfNeeded: x ^ (x >> 31)) & (index.count - 1)
  }

  /// The record of `group`, or -1. The index holds at most half its slots,
  /// so the probe ends.
  @_semantics("tarwin.context.any")
  private func find(_ group: UInt64) -> Int {
    var at = home(group)
    while true {
      let value = Int(index[at])
      if value < 0 { return -1 }
      if records[value].group == group { return value }
      at = (at + 1) & (index.count - 1)
    }
  }

  @_semantics("tarwin.context.any")
  private func insert(_ group: UInt64, _ record: Int) {
    var at = home(group)
    while index[at] >= 0 { at = (at + 1) & (index.count - 1) }
    index[at] = Int32(truncatingIfNeeded: record)
  }

  /// Remove `group`'s entry and close the probe run behind it.
  @_semantics("tarwin.context.any")
  private func remove(_ group: UInt64) {
    let mask = index.count - 1
    var at = home(group)
    while true {
      let value = Int(index[at])
      if value < 0 { return }
      if records[value].group == group { break }
      at = (at + 1) & mask
    }
    var hole = at
    var next = (at + 1) & mask
    while index[next] >= 0 {
      let wanted = home(records[Int(index[next])].group)
      // Move the entry back when the hole lies between its home and it.
      if ((next - wanted) & mask) >= ((next - hole) & mask) {
        index[hole] = index[next]
        hole = next
      }
      next = (next + 1) & mask
    }
    index[hole] = -1
  }

  /// Attach every requester of `group` to the group's domain for the lease
  /// of `epoch` (Tarwin §19.4 rule 1). The requesters are blocked at the
  /// bus; they may be enabled once this answers true. `deviceCaches` offers
  /// them an address translation cache, where the unit forwards one. False
  /// attaches nothing: a requester that was attached and could not be
  /// detached again leaves the group quarantined until `detach` succeeds.
  // Invariant: Record and requester slots are indexed below the slab
  // counts, which the guard and the limit establish.
  @_semantics("tarwin.context.any")
  public func attach(
    group: UInt64, epoch: UInt64, requesters list: UnsafeBufferPointer<UInt32>,
    deviceCaches: Bool, unit: inout T
  ) -> Bool {
    guard !list.isEmpty, list.count <= requesterLimit, !deviceCaches || unit.deviceCaches else {
      return false
    }
    var record = find(group)
    if record < 0 {
      // The first record without a group, which the free list names.
      record = Int(records[0].free)
      guard record >= 0, record < Int(unit.domainLimit) else { return false }
      records[0].free = records[record].next
      records[record].group = group
      records[record].state = IommuGroupRecord<T>.idle
      insert(group, record)
    }
    // An earlier attachment that failed and could not be undone at once is
    // undone first.
    if records[record].state == IommuGroupRecord<T>.retiring {
      guard detach(group: group, unit: &unit) else { return false }
    }
    guard records[record].state == IommuGroupRecord<T>.idle, records[record].pages == 0 else {
      return false
    }
    if records[record].domain == nil {
      records[record].domain = unit.makeDomain(id: UInt16(record + 1))
      guard records[record].domain != nil else { return false }
    }
    let base = record * requesterLimit
    var bound = 0
    var complete = true
    while bound < list.count {
      let requester = unsafe list[bound]
      guard let binding = unit.bind(records[record].domain!, requester: requester, deviceCache: deviceCaches)
      else {
        complete = false
        break
      }
      requesters[base + bound].requester = requester
      requesters[base + bound].binding = consume binding
      bound += 1
    }
    records[record].epoch = epoch
    records[record].deviceCaches = deviceCaches
    records[record].requesters = bound
    records[record].state = IommuGroupRecord<T>.attached
    if complete {
      for i in 0..<bound where !unit.activate(&requesters[base + i].binding!) {
        complete = false
        break
      }
    }
    if complete { return true }
    _ = detach(group: group, unit: &unit)
    return false
  }

  /// The attached record of (group, epoch), or -1.
  @_semantics("tarwin.context.any")
  private func live(_ group: UInt64, _ epoch: UInt64) -> Int {
    let record = find(group)
    guard record >= 0, records[record].state == IommuGroupRecord<T>.attached,
      records[record].epoch == epoch
    else { return -1 }
    return record
  }

  /// Whether requesters of `group` are being detached: its devices were
  /// reset and a detach has not finished.
  @_semantics("tarwin.context.any")
  public func isDetaching(group: UInt64) -> Bool {
    let record = find(group)
    return record >= 0 && records[record].state == IommuGroupRecord<T>.retiring
  }

  /// Whether (group, epoch) is attached.
  @_semantics("tarwin.context.any")
  public func isAttached(group: UInt64, epoch: UInt64) -> Bool { live(group, epoch) >= 0 }

  /// Pages of (group, epoch) that are mapped or not yet fully retired.
  @_semantics("tarwin.context.any")
  public func pages(group: UInt64, epoch: UInt64) -> UInt64 {
    let record = live(group, epoch)
    return record < 0 ? 0 : records[record].pages
  }

  /// Detach the requesters of a group whose devices are stopped and reset,
  /// after every mapping of the lease was retired (Tarwin §19.6 step 1).
  /// False keeps the group quarantined and is tried again: it cannot be
  /// attached for a new lease before this answers true.
  @_semantics("tarwin.context.any")
  public func detach(group: UInt64, unit: inout T) -> Bool {
    let record = find(group)
    // A group that was never attached has nothing to detach.
    guard record >= 0, records[record].state != IommuGroupRecord<T>.idle else { return true }
    guard records[record].pages == 0 else { return false }
    records[record].state = IommuGroupRecord<T>.retiring
    let base = record * requesterLimit
    while records[record].requesters > 0 {
      let last = base + records[record].requesters - 1
      guard unit.retire(&requesters[last].binding!) else { return false }
      requesters[last].binding = nil
      records[record].requesters -= 1
    }
    records[record].state = IommuGroupRecord<T>.idle
    return true
  }

  /// The group left the machine: its record, with the empty tables it
  /// holds, serves the next group that needs one. False while the group is
  /// attached or quarantined.
  @_semantics("tarwin.context.any")
  public func forget(group: UInt64) -> Bool {
    let record = find(group)
    guard record >= 0 else { return true }
    guard records[record].state == IommuGroupRecord<T>.idle else { return false }
    remove(group)
    records[record].group = 0
    records[record].epoch = 0
    records[record].state = IommuGroupRecord<T>.unused
    records[record].next = records[0].free
    records[0].free = Int32(truncatingIfNeeded: record)
    return true
  }

  // MARK: Mappings

  /// Install `bytes` at `address`, page `i` translating to `frame(i)`. On
  /// false the pages installed so far are taken out again at once, so a
  /// device reaches none of a mapping its driver was refused; one that
  /// cannot be taken out now stays for the retirement of the whole range,
  /// which the caller owes for a failed mapping.
  @_semantics("tarwin.context.any")
  public func map(
    group: UInt64, epoch: UInt64, address: UInt64, bytes: UInt64, access: DmaAccess,
    memoryReadable: Bool, unit: inout T, frame: (UInt64) -> UInt64?
  ) -> Bool {
    let record = live(group, epoch)
    let page = unit.pageBytes
    guard record >= 0, covers(unit.aperture, page, address, bytes) else { return false }
    var i: UInt64 = 0
    while i < bytes / page {
      guard let physical = frame(i),
        unit.mapPage(
          records[record].domain!, iova: address + i * page, frame: physical, access: access,
          memoryReadable: memoryReadable)
      else {
        var undone: UInt64 = 0
        while undone < i {
          let iova = address + undone * page
          if case .live(let installed) = unit.leaf(records[record].domain!, iova: iova) {
            _ = unit.detach(records[record].domain!, iova: iova, frame: installed)
          }
          if case .detached(let marker) = unit.leaf(records[record].domain!, iova: iova),
            unit.drainDetached(records[record].domain!, iova: iova, frame: marker)
          {
            var cachesDrained = true
            if records[record].deviceCaches {
              for requester in 0..<records[record].requesters {
                cachesDrained = cachesDrained
                  && unit.invalidateDeviceCache(
                    requester: requesters[record * requesterLimit + requester].requester,
                    address: iova, span: 0)
              }
            }
            if cachesDrained,
              unit.releaseDetached(records[record].domain!, iova: iova, frame: marker)
            {
              records[record].pages -= 1
            }
          }
          undone += 1
        }
        return false
      }
      records[record].pages += 1
      i += 1
    }
    return true
  }

  @_semantics("tarwin.context.any")
  private func covers(_ aperture: DeviceRange, _ page: UInt64, _ base: UInt64, _ bytes: UInt64)
    -> Bool
  {
    page != 0 && bytes != 0 && base % page == 0 && bytes % page == 0 && base >= aperture.base
      && base - aperture.base <= aperture.length && bytes <= aperture.length - (base - aperture.base)
  }

  /// The record a retirement step of (group, epoch) works on. A retirement
  /// continues while the group is quarantined, so the state is not asked.
  @_semantics("tarwin.context.any")
  private func retiring(_ group: UInt64, _ epoch: UInt64) -> Int {
    let record = find(group)
    guard record >= 0, records[record].epoch == epoch,
      records[record].state != IommuGroupRecord<T>.unused, records[record].domain != nil
    else { return -1 }
    return record
  }

  /// Remove the live translations of a range. Pages the range never got,
  /// or that an earlier attempt already removed, are passed over.
  @_semantics("tarwin.context.any")
  public func detachPages(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64, unit: inout T)
    -> Bool
  {
    let record = retiring(group, epoch)
    let page = unit.pageBytes
    guard record >= 0, covers(unit.aperture, page, base, bytes) else { return false }
    var iova = base
    while iova - base < bytes {
      switch unit.leaf(records[record].domain!, iova: iova) {
      case .vacant, .detached: break
      case .live(let frame):
        guard unit.detach(records[record].domain!, iova: iova, frame: frame) else { return false }
      case .damaged: return false
      }
      iova += page
    }
    return true
  }

  /// Invalidate the unit's cached translations of a detached range and wait
  /// for each invalidation. The markers stay in force through the requester
  /// cache invalidations that follow; a page that is still live makes this
  /// false.
  @_semantics("tarwin.context.any")
  public func invalidatePages(
    group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    let page = unit.pageBytes
    guard record >= 0, covers(unit.aperture, page, base, bytes) else { return false }
    var iova = base
    while iova - base < bytes {
      switch unit.leaf(records[record].domain!, iova: iova) {
      case .vacant: break
      case .detached(let frame):
        guard unit.drainDetached(records[record].domain!, iova: iova, frame: frame) else {
          return false
        }
      case .live, .damaged: return false
      }
      iova += page
    }
    return true
  }

  /// Invalidate the range in the address translation cache of every
  /// requester of the group, by the smallest aligned power of two of pages
  /// that covers it, and wait for each answer. A group that was offered no
  /// cache has none to invalidate: its translation requests are refused.
  /// Only after every offered cache answered are the unit-drained markers
  /// released, because invalidating a device first could let it refill from
  /// the unit's stale entry.
  @_semantics("tarwin.context.any")
  public func invalidateDeviceCaches(
    group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    guard record >= 0, covers(unit.aperture, unit.pageBytes, base, bytes), unit.pageBytes == 4096
    else { return false }
    if records[record].deviceCaches {
      let first = base >> 12
      let last = (base + bytes - 1) >> 12
      var span: UInt8 = 0
      while first >> span != last >> span { span += 1 }
      let address = ((first >> span) << span) << 12
      for i in 0..<records[record].requesters {
        guard
          unit.invalidateDeviceCache(
            requester: requesters[record * requesterLimit + i].requester, address: address,
            span: span)
        else { return false }
      }
    }
    var iova = base
    while iova - base < bytes {
      switch unit.leaf(records[record].domain!, iova: iova) {
      case .vacant: break
      case .detached(let frame):
        guard unit.releaseDetached(records[record].domain!, iova: iova, frame: frame) else {
          return false
        }
        records[record].pages -= 1
      case .live, .damaged: return false
      }
      iova += unit.pageBytes
    }
    return true
  }

  /// True once no page of the range has a translation or a marker left:
  /// the unit and device-cache invalidations before each marker's release
  /// waited out the requests translated before them.
  @_semantics("tarwin.context.any")
  public func drained(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64, unit: inout T)
    -> Bool
  {
    let record = retiring(group, epoch)
    let page = unit.pageBytes
    guard record >= 0, covers(unit.aperture, page, base, bytes) else { return false }
    var iova = base
    while iova - base < bytes {
      guard unit.leaf(records[record].domain!, iova: iova) == .vacant else { return false }
      iova += page
    }
    return true
  }
}

/// The DMA hardware of a machine with a translation unit (Tarwin §19.4
/// rule 1): `DeviceDmaHardware` over the unit's group domains and the
/// memory manager's pins. A machine names it as its `Dma` and answers
/// `dma()` with a value over its pinned domains.
@safe
public struct IommuDma<T: DmaTranslation, P: DmaMemoryPins>: DeviceDmaHardware {
  public let domains: IommuDomains<T>
  public var unit: T
  public var pins: P

  @_semantics("tarwin.context.any")
  public init(domains: IommuDomains<T>, unit: T, pins: P) {
    self.domains = domains
    self.unit = unit
    self.pins = pins
  }

  @_semantics("tarwin.context.any")
  public func geometry(group: UInt64, epoch: UInt64) -> DmaDomainGeometry? {
    guard domains.isAttached(group: group, epoch: epoch) else { return nil }
    return DmaDomainGeometry(aperture: unit.aperture, pageBytes: unit.pageBytes)
  }
  // Invariant: The header is the caller's pinned Memory object.
  public mutating func prepare(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan)
    -> DmaPrepared?
  {
    unsafe pins.prepare(memory, span: span)
  }
  // Invariant: The header is the caller's pinned Memory object.
  @_semantics("tarwin.context.any")
  public mutating func memoryBytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? {
    unsafe pins.bytes(of: memory)
  }
  @_semantics("tarwin.context.any")
  public mutating func randomWord() -> UInt64? { pins.randomWord() }
  // Invariant: As for `memoryBytes`.
  @_semantics("tarwin.context.any")
  public mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 {
    unsafe pins.pin(memory, span: span)
  }
  @_semantics("tarwin.context.any")
  public mutating func map(
    lease: GroupLease, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
  ) -> Bool {
    guard pin != 0 else { return false }
    var pins = self.pins
    let mapped = domains.map(
      group: lease.group, epoch: lease.epoch, address: address, bytes: span.bytes,
      access: span.access, memoryReadable: memoryReadable, unit: &unit
    ) { pins.frame(pin: pin, page: $0) }
    self.pins = pins
    return mapped
  }
  @_semantics("tarwin.context.any")
  public mutating func detach(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    domains.detachPages(group: group, epoch: epoch, base: base, bytes: bytes, unit: &unit)
  }
  @_semantics("tarwin.context.any")
  public mutating func invalidateTranslations(
    group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64
  ) -> Bool {
    domains.invalidatePages(group: group, epoch: epoch, base: base, bytes: bytes, unit: &unit)
  }
  @_semantics("tarwin.context.any")
  public mutating func invalidateDeviceCaches(
    group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64
  ) -> Bool {
    domains.invalidateDeviceCaches(
      group: group, epoch: epoch, base: base, bytes: bytes, unit: &unit)
  }
  @_semantics("tarwin.context.any")
  public mutating func drainWrites(group: UInt64, epoch: UInt64, base: UInt64, bytes: UInt64)
    -> Bool
  {
    domains.drained(group: group, epoch: epoch, base: base, bytes: bytes, unit: &unit)
  }
  @_semantics("tarwin.context.any")
  public mutating func release(_ reservation: DmaReservation) -> Bool {
    switch reservation {
    case .memoryPin(let pin): pins.unpin(pin)
    case .peerConsent(let consent): pins.releasePeerConsent(consent)
    }
  }
  @_semantics("tarwin.context.any")
  public mutating func recordDmaMap(
    lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64
  ) {
    pins.recordDmaMap(lease: lease, memory: memory, span: span, iova: iova)
  }
  @_semantics("tarwin.context.any")
  public mutating func recordDmaUnmap(lease: GroupLease, iova: UInt64, bytes: UInt64) {
    pins.recordDmaUnmap(lease: lease, iova: iova, bytes: bytes)
  }
}

/// The teardown of a machine with a translation unit (Tarwin §19.6 step 1):
/// the machine's own steps, and after the reset of a group's devices the
/// detachment of its requesters from the unit, so the group is blocked
/// again until its next lease. A machine names it as its `Teardown`.
@safe
public struct IommuTeardown<Inner: GroupTeardown, T: DmaTranslation>: GroupTeardown {
  public var inner: Inner
  public let domains: IommuDomains<T>
  public var unit: T

  @_semantics("tarwin.context.any")
  public init(inner: Inner, domains: IommuDomains<T>, unit: T) {
    self.inner = inner
    self.domains = domains
    self.unit = unit
  }
  @_semantics("tarwin.context.any")
  public mutating func maskInterrupts(group: UInt64) -> Bool { inner.maskInterrupts(group: group) }
  @_semantics("tarwin.context.any")
  public mutating func revokeMaps(group: UInt64) -> Bool { inner.revokeMaps(group: group) }
  @_semantics("tarwin.context.any")
  public mutating func retireDma(group: UInt64) -> Bool { inner.retireDma(group: group) }
  /// The devices are reset once: a detach that did not finish is taken up
  /// again without resetting them a second time.
  @_semantics("tarwin.context.any")
  public mutating func reset(group: UInt64) -> Bool {
    guard domains.isDetaching(group: group) || inner.reset(group: group) else { return false }
    return domains.detach(group: group, unit: &unit)
  }
}
