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
  /// Acquire the aperture reservation of a peer consent before installing
  /// one mapping that depends on it (Tarwin §19.4 rule 4). False refuses
  /// the installation before any translation is touched.
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool
  /// Give back one retired mapping's reference to the reservation of a
  /// peer consent (Tarwin §19.4 rule 4).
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
  // Shared-virtual contexts installed in the domain and not yet released.
  // They are not DMA pages, but they own the same domain lifetime: a lease
  // cannot end while one is live or quarantined.
  var sharedContexts: UInt64 = 0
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
    guard records[record].state == IommuGroupRecord<T>.idle, records[record].pages == 0,
      records[record].sharedContexts == 0
    else { return false }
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
    guard records[record].pages == 0, records[record].sharedContexts == 0 else { return false }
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

extension IommuDomains where T: SvaTranslation {
  @_semantics("tarwin.context.any")
  private func sharedPasid(_ bits: UInt8, _ pasid: UInt32) -> Bool {
    bits != 0 && pasid != 0 && pasid >> bits == 0
  }

  /// Install one process context in the live domain of (group, epoch). The
  /// composition owns PASID uniqueness and the pin and exact identity of
  /// `tables`; this layer only keeps the operation on the exact live group
  /// and refuses a PASID the domain cannot carry.
  @_semantics("tarwin.context.any")
  public func installSharedContext(
    group: UInt64, epoch: UInt64, pasid: UInt32, tables: T.ProcessTables, unit: inout T
  ) -> SvaContextKey? {
    let record = live(group, epoch)
    guard record >= 0, records[record].domain != nil,
      sharedPasid(unit.sharedPasidBits(of: records[record].domain!), pasid)
    else { return nil }
    guard let key = unit.installSharedContext(records[record].domain!, pasid: pasid, tables: tables)
    else { return nil }
    records[record].sharedContexts += 1
    return key
  }

  /// Stop new hardware walks through a context being retired. Retirement
  /// operations use the same quarantined-record rule as DMA page
  /// retirement: a failed step is retried for the same epoch, even after
  /// the group has begun leaving, and never in a newer lease's domain.
  @_semantics("tarwin.context.any")
  public func detachSharedContext(
    group: UInt64, epoch: UInt64, pasid: UInt32, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    guard record >= 0, records[record].domain != nil,
      sharedPasid(unit.sharedPasidBits(of: records[record].domain!), pasid)
    else { return false }
    return unit.detachSharedContext(records[record].domain!, pasid: pasid)
  }

  /// Invalidate the unit's cached copy of one detached process context.
  /// The backend declares whether one domain-wide invalidation is exact or
  /// the operation must be repeated once for every requester that can use
  /// the shared context; callers do not branch on the architecture.
  @_semantics("tarwin.context.any")
  public func invalidateSharedContext(
    group: UInt64, epoch: UInt64, pasid: UInt32, key: SvaContextKey, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    guard record >= 0, records[record].domain != nil,
      sharedPasid(unit.sharedPasidBits(of: records[record].domain!), pasid)
    else { return false }
    switch unit.sharedContextInvalidationScope {
    case .domain:
      return unit.invalidateSharedContext(records[record].domain!, pasid: pasid, key: key, requester: nil)
    case .requester:
      for i in 0..<records[record].requesters {
        guard
          unit.invalidateSharedContext(
            records[record].domain!, pasid: pasid, key: key,
            requester: requesters[record * requesterLimit + i].requester)
        else { return false }
      }
      return records[record].requesters != 0
    }
  }

  /// The smallest naturally aligned power-of-two 4 KiB-page span covering
  /// [base, base + bytes), as (address, span). `validSharedRange` has
  /// already proved alignment and non-overflow.
  @_semantics("tarwin.context.any")
  private func sharedSpan(_ base: UInt64, _ bytes: UInt64) -> (address: UInt64, span: UInt8) {
    let first = base >> 12
    let last = (base + bytes - 1) >> 12
    var span: UInt8 = 0
    while first >> span != last >> span { span += 1 }
    return (((first >> span) << span) << 12, span)
  }

  @_semantics("tarwin.context.any")
  private func validSharedRange(_ base: UInt64, _ bytes: UInt64) -> Bool {
    bytes != 0 && base & 4095 == 0 && bytes & 4095 == 0 && bytes <= UInt64.max - base
  }

  /// Invalidate a live process-address range in every requester's ATC for
  /// exactly this PASID, by the smallest aligned power-of-two span that
  /// covers it. The unit invalidation is a separate preceding operation;
  /// reordering those steps can let a device refill its cache from the
  /// unit's stale entry.
  @_semantics("tarwin.context.any")
  public func invalidateSharedContextDeviceCaches(
    group: UInt64, epoch: UInt64, pasid: UInt32, base: UInt64, bytes: UInt64, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    guard record >= 0, records[record].domain != nil,
      sharedPasid(unit.sharedPasidBits(of: records[record].domain!), pasid), validSharedRange(base, bytes)
    else { return false }
    if records[record].deviceCaches {
      let covered = sharedSpan(base, bytes)
      for i in 0..<records[record].requesters {
        guard
          unit.invalidateSharedDeviceCache(
            requester: requesters[record * requesterLimit + i].requester, pasid: pasid,
            address: covered.address, span: covered.span)
        else { return false }
      }
    }
    return true
  }

  /// Invalidate the whole PASID in every requester's ATC. This is the
  /// retirement step after whole-context invalidation: span 52 covers the
  /// architectural 4 KiB-page address space and backends encode it as the
  /// invalidate-all form they support.
  @_semantics("tarwin.context.any")
  public func invalidateSharedContextDeviceCaches(
    group: UInt64, epoch: UInt64, pasid: UInt32, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    guard record >= 0, records[record].domain != nil,
      sharedPasid(unit.sharedPasidBits(of: records[record].domain!), pasid)
    else { return false }
    if records[record].deviceCaches {
      for i in 0..<records[record].requesters {
        guard
          unit.invalidateSharedDeviceCache(
            requester: requesters[record * requesterLimit + i].requester, pasid: pasid,
            address: 0, span: 52)
        else { return false }
      }
    }
    return true
  }

  /// Invalidate one live process-address range after memory management
  /// removed or narrowed it. Every unit page invalidation completes before
  /// the first per-requester ATC invalidation; false leaves the affected
  /// memory quarantined and the same call is retried unchanged.
  @_semantics("tarwin.context.any")
  public func invalidateSharedPages(
    group: UInt64, epoch: UInt64, pasid: UInt32, key: SvaContextKey,
    base: UInt64, bytes: UInt64, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    guard record >= 0, records[record].domain != nil,
      sharedPasid(unit.sharedPasidBits(of: records[record].domain!), pasid), validSharedRange(base, bytes)
    else { return false }
    var done: UInt64 = 0
    while done < bytes {
      guard
        unit.invalidateSharedContextPage(
          records[record].domain!, pasid: pasid, key: key, address: base + done)
      else { return false }
      done += 4096
    }
    return invalidateSharedContextDeviceCaches(
      group: group, epoch: epoch, pasid: pasid, base: base, bytes: bytes, unit: &unit)
  }

  /// Make a detached and fully invalidated process context vacant. The
  /// caller still owns the separate release of the memory pin only after
  /// this answers true.
  @_semantics("tarwin.context.any")
  public func releaseSharedContext(
    group: UInt64, epoch: UInt64, pasid: UInt32, unit: inout T
  ) -> Bool {
    let record = retiring(group, epoch)
    guard record >= 0, records[record].domain != nil,
      sharedPasid(unit.sharedPasidBits(of: records[record].domain!), pasid)
    else { return false }
    guard records[record].sharedContexts != 0,
      unit.releaseSharedContext(records[record].domain!, pasid: pasid)
    else { return false }
    records[record].sharedContexts -= 1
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
  /// Acquire one peer mapping's consent-reservation reference. The ledger
  /// behind the memory pins owns the exact lifetime; this operation only
  /// forwards it under the same device lock that orders installation and
  /// retirement.
  @_semantics("tarwin.context.any")
  public mutating func acquirePeerConsent(_ consent: UInt64) -> Bool {
    pins.acquirePeerConsent(consent)
  }

  /// Install one authenticated peer aperture with no Memory pin. The
  /// source pages are still exact bus physical frames of the IOMMU; what
  /// makes the transfer authorized is the caller's consent and ACS/path
  /// evidence, not a host-memory pin. The table owner's read-authority
  /// evidence is exactly the consent's own access: `.both` consents to
  /// device reads, while device-write alone does not. A first stage
  /// without a write-only encoding therefore refuses device-write-only
  /// rather than widening the agreement.
  @_semantics("tarwin.context.any")
  public mutating func mapPeer(
    lease: GroupLease, address: UInt64, aperture: DeviceRange, access: DmaAccess
  ) -> Bool {
    let page = unit.pageBytes
    guard aperture.valid(), deviceAligned(aperture.base, page),
      deviceAligned(aperture.length, page)
    else { return false }
    return domains.map(
      group: lease.group, epoch: lease.epoch, address: address, bytes: aperture.length,
      access: access, memoryReadable: access == .both, unit: &unit
    ) { index in
      aperture.base + index * page
    }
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

extension IommuDma where T: SvaTranslation {
  /// Install one pinned process context for exactly the live slot lease.
  /// The memory and consent composition chooses the PASID and owns the
  /// process-table pin; this object only joins that decision to the exact
  /// group domain and unit it already serves for DMA.
  @_semantics("tarwin.context.any")
  public mutating func installSharedContext(
    lease: GroupLease, pasid: UInt32, tables: T.ProcessTables
  ) -> SvaContextKey? {
    domains.installSharedContext(
      group: lease.group, epoch: lease.epoch, pasid: pasid, tables: tables, unit: &unit)
  }

  /// Stop new hardware walks through the context. False is uncertainty:
  /// the same lease's retirement is retried, never a replacement lease's.
  @_semantics("tarwin.context.any")
  public mutating func detachSharedContext(lease: GroupLease, pasid: UInt32) -> Bool {
    domains.detachSharedContext(group: lease.group, epoch: lease.epoch, pasid: pasid, unit: &unit)
  }

  /// Invalidate the detached context in the unit, fanned out by the
  /// backend-neutral scope before any device-cache invalidation.
  @_semantics("tarwin.context.any")
  public mutating func invalidateSharedContext(
    lease: GroupLease, pasid: UInt32, key: SvaContextKey
  ) -> Bool {
    domains.invalidateSharedContext(
      group: lease.group, epoch: lease.epoch, pasid: pasid, key: key, unit: &unit)
  }

  /// Invalidate the whole PASID in every offered device cache.
  @_semantics("tarwin.context.any")
  public mutating func invalidateSharedContextDeviceCaches(lease: GroupLease, pasid: UInt32)
    -> Bool
  {
    domains.invalidateSharedContextDeviceCaches(
      group: lease.group, epoch: lease.epoch, pasid: pasid, unit: &unit)
  }

  /// Invalidate one live process range in the unit first and then in every
  /// offered device cache, all for exactly the PASID and architectural key
  /// of the binding. False leaves the memory range quarantined for retry.
  @_semantics("tarwin.context.any")
  public mutating func invalidateSharedPages(
    lease: GroupLease, pasid: UInt32, key: SvaContextKey, base: UInt64, bytes: UInt64
  ) -> Bool {
    domains.invalidateSharedPages(
      group: lease.group, epoch: lease.epoch, pasid: pasid, key: key, base: base, bytes: bytes,
      unit: &unit)
  }

  /// Make a fully detached and invalidated context vacant. Only after this
  /// answers true may the memory composition release the process-table pin.
  @_semantics("tarwin.context.any")
  public mutating func releaseSharedContext(lease: GroupLease, pasid: UInt32) -> Bool {
    domains.releaseSharedContext(group: lease.group, epoch: lease.epoch, pasid: pasid, unit: &unit)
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
