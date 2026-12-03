import KCore

// The hosted IOMMU (sections 5.2 and 19.4): what the hardware does with the
// translations the kernel programs, never the kernel's choice of them. A
// device reaches host memory only through the domain it is attached to;
// the unit caches translations, and so does a device with its own
// translation cache, until the kernel invalidates them.

/// What a device may do to a page mapped into its domain.
public struct HostedDMAAccess: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  /// The device may read the page (a transfer to the device).
  public static let deviceRead = HostedDMAAccess(rawValue: 1)
  /// The device may write the page (a transfer from the device).
  public static let deviceWrite = HostedDMAAccess(rawValue: 2)
}

/// One translation domain of a hosted IOMMU. A value names the domain it
/// was created as and nothing after that domain is destroyed.
public struct HostedDMADomain: Hashable, Sendable {
  let slot: Int
  let generation: UInt64
}

public enum HostedDMAFaultReason: Sendable {
  /// The device is attached to no domain: all of its DMA is blocked.
  case noDomain
  /// The address is beyond the unit's address width.
  case addressSize
  /// Nothing is mapped at the address.
  case notMapped
  /// The page is mapped without the access the device attempted.
  case permission
  /// The access named a PASID the device has no page tables bound to.
  case noPASID
  /// A device assigned to a virtual machine (section 23.5) named an
  /// address the guest's own tables do not map: the guest's fault, which
  /// the kernel hands to the machine's virtual IOMMU.
  case guestNotMapped
  /// The guest's tables map the address without the access attempted.
  case guestPermission
  /// The guest's tables hold an entry that is no entry, or one that
  /// points beyond the guest's physical addresses.
  case guestTable
  /// The page is mapped onto a device's memory aperture that is gone.
  case peerAbsent
}

/// A blocked device access, as the unit's fault record reports it.
public struct HostedDMAFault: Equatable, Sendable {
  public let device: UInt64
  /// The I/O virtual address of the first byte that was refused.
  public let address: UInt64
  /// True when the device was writing memory.
  public let write: Bool
  public let reason: HostedDMAFaultReason
  /// The PASID of an access made with one (section 13.12).
  public var pasid: UInt32? = nil
  /// For an assigned device (section 23.5), when stage two refused: the
  /// guest physical address it refused, which is `address` only for a
  /// device whose guest has no tables of its own bound.
  public var guestAddress: UInt64? = nil
  /// True when stage two refused the unit's read of one of the guest's
  /// own tables rather than the device's access to the page.
  public var duringTableWalk = false
}

private struct DMATranslation {
  var host: UInt
  var access: HostedDMAAccess
  /// The device memory the page is part of, when it is not host memory
  /// (section 19.4 item 4).
  var aperture: HostedAperture? = nil
}

private enum DMAWalk {
  case host(DMATranslation)
  case refused(HostedDMAFaultReason)
}

/// A direct-mapped translation cache: the unit's per domain, or a
/// device's own. An entry is stale once the page tables no longer say
/// what it says.
private struct DMATranslationCache {
  struct Entry {
    var page: UInt64 = 0
    var translation = DMATranslation(host: 0, access: [])
    var valid = false
    var stale = false
  }
  var entries: [Entry]
  var staleCount = 0
  let mask: UInt64

  init(entryCount: Int) {
    entries = [Entry](repeating: Entry(), count: entryCount)
    mask = UInt64(entryCount - 1)
  }

  func lookup(_ page: UInt64) -> DMATranslation? {
    let entry = entries[Int(page & mask)]
    return entry.valid && entry.page == page ? entry.translation : nil
  }

  mutating func fill(_ page: UInt64, _ translation: DMATranslation) {
    let index = Int(page & mask)
    if entries[index].valid && entries[index].stale { staleCount -= 1 }
    entries[index] = Entry(page: page, translation: translation, valid: true, stale: false)
  }

  /// The page tables changed under `page`.
  mutating func markStale(_ page: UInt64) {
    let index = Int(page & mask)
    guard entries[index].valid, entries[index].page == page, !entries[index].stale else { return }
    entries[index].stale = true
    staleCount += 1
  }

  private mutating func drop(_ index: Int) {
    if entries[index].valid && entries[index].stale { staleCount -= 1 }
    entries[index].valid = false
    entries[index].stale = false
  }

  /// Costs the smaller of the range and the cache.
  mutating func invalidate(firstPage: UInt64, pageCount: UInt64) {
    if pageCount >= UInt64(entries.count) {
      for index in entries.indices
      where entries[index].valid && entries[index].page &- firstPage < pageCount {
        drop(index)
      }
    } else {
      for offset in 0..<pageCount {
        let page = firstPage &+ offset
        let index = Int(page & mask)
        if entries[index].valid && entries[index].page == page { drop(index) }
      }
    }
  }

  mutating func invalidateAll() {
    for index in entries.indices { entries[index].valid = false; entries[index].stale = false }
    staleCount = 0
  }
}

/// A device attached to a domain. Everything but `identity` is guarded by
/// the domain's lock.
final class DMADevice {
  let identity: UInt64
  let domain: DMADomainState
  var attached = true
  fileprivate var cache: DMATranslationCache?
  /// Shared virtual addressing, once enabled for the device.
  var shared: DMASharedState?
  /// The guest's own tables for an assigned device (`DeviceAssignment.swift`).
  var guestStage: DMAGuestStage?
  var keepsTranslations: Bool { cache != nil }
  init(identity: UInt64, domain: DMADomainState) {
    self.identity = identity
    self.domain = domain
  }
}

final class DMADomainState {
  let lock = HostMonitor()
  var alive = true
  fileprivate var table: [UInt64: DMATranslation] = [:]
  fileprivate var cache: DMATranslationCache
  var devices: [DMADevice] = []
  /// Set for the domain of a virtual machine's assigned devices, whose
  /// second stage is the machine's own (`DeviceAssignment.swift`).
  var nested: DMANestedState?
  init(cacheEntries: Int) { cache = DMATranslationCache(entryCount: cacheEntries) }

  /// Translations cached by the unit or a device that the tables no
  /// longer hold.
  var staleCount: Int {
    var count = cache.staleCount
    for device in devices { count += device.cache?.staleCount ?? 0 }
    return count
  }
}

/// A hosted IOMMU covering every device of a machine.
///
/// Host memory mapped into a domain is the caller's: whole host pages
/// that stay allocated until they are unmapped and every cached
/// translation of them has been invalidated. Device identities are the
/// ones `HostedMachine.signalMessage(from:)` takes.
public final class HostedIOMMU: @unchecked Sendable {
  public static let maximumDomainCount = 1 << 16
  public static let maximumAddressBits = 56

  public let pageBytes: Int
  public let addressBits: Int
  public let domainCapacity: Int
  let pageShift: UInt64
  let cacheEntries: Int

  private struct DomainSlot {
    var state: DMADomainState?
    var generation: UInt64 = 0
    var nextFree = -1
  }
  private let domainsLock = HostMonitor()
  private var slots: [DomainSlot] = []
  private var freeSlot = -1

  final class Shard {
    let lock = HostMonitor()
    fileprivate var devices: [UInt64: DMADevice] = [:]
    /// Where a device sits on the bus, once anything was said about it.
    var endpoints: [UInt64: DMAEndpoint] = [:]
  }
  private let shards: [Shard]
  /// Guards the bus topology as a whole: `switches` and the membership
  /// and aperture lists of every endpoint and switch.
  let topologyLock = HostMonitor()
  var switches: [DMASwitch] = []

  private let faultLock = HostMonitor()
  private var faults: [HostedDMAFault?]
  private var faultHead = 0
  private var faultCount = 0
  private var faultsLost: UInt64 = 0
  let machine: HostedMachine?
  private let faultLine: Int
  let pageRequests: DMAPageRequestQueue
  let pageRequestLine: Int
  /// Guards `assignments`. Taken before a shard's lock and a domain's.
  let assignmentLock = HostMonitor()
  /// The domain of each virtual machine that has a device assigned.
  var assignments: [ObjectIdentifier: DMADomainState] = [:]

  /// `pageBytes` defaults to the host's page size.
  /// `translationCacheEntries` is the size of each translation cache, a
  /// power of two. With `machine` and `faultLine`, every recorded fault
  /// raises that line, and with `pageRequestLine` so does every page
  /// request a device queues (section 13.12); `pageRequestCapacity` is
  /// how many the unit holds. Nil when a size is not one the unit can
  /// have.
  public init?(
    pageBytes requestedPageBytes: Int? = nil, addressBits: Int = 48, domainCapacity: Int = 256,
    translationCacheEntries: Int = 64, faultCapacity: Int = 64,
    machine: HostedMachine? = nil, faultLine: Int = -1,
    pageRequestCapacity: Int = 64, pageRequestLine: Int = -1
  ) {
    let pageBytes = requestedPageBytes ?? hostPageBytes()
    guard
      pageBytes >= 4096, pageBytes & (pageBytes - 1) == 0,
      addressBits > pageBytes.trailingZeroBitCount, addressBits <= Self.maximumAddressBits,
      domainCapacity > 0, domainCapacity <= Self.maximumDomainCount,
      translationCacheEntries > 0, translationCacheEntries <= 1 << 16,
      translationCacheEntries & (translationCacheEntries - 1) == 0,
      faultCapacity > 0, faultCapacity <= 1 << 16,
      (machine == nil) == (faultLine < 0),
      pageRequestCapacity > 0, pageRequestCapacity <= 1 << 16,
      pageRequestLine < 0 || machine != nil
    else { return nil }
    self.pageBytes = pageBytes
    self.addressBits = addressBits
    self.domainCapacity = domainCapacity
    pageShift = UInt64(pageBytes.trailingZeroBitCount)
    cacheEntries = translationCacheEntries
    shards = (0..<64).map { _ in Shard() }
    faults = [HostedDMAFault?](repeating: nil, count: faultCapacity)
    self.machine = machine
    self.faultLine = faultLine
    pageRequests = DMAPageRequestQueue(capacity: pageRequestCapacity)
    self.pageRequestLine = pageRequestLine
  }

  // MARK: Domains

  /// A new, empty domain; nil when the unit has no domain left.
  public func createDomain() -> HostedDMADomain? {
    domainsLock.withLock {
      var slot = freeSlot
      if slot >= 0 {
        freeSlot = slots[slot].nextFree
      } else {
        guard slots.count < domainCapacity else { return nil }
        slot = slots.count
        slots.append(DomainSlot())
      }
      slots[slot].state = DMADomainState(cacheEntries: cacheEntries)
      return HostedDMADomain(slot: slot, generation: slots[slot].generation)
    }
  }

  /// Destroys a domain and its mappings. Refused while a device is
  /// attached.
  @discardableResult
  public func destroyDomain(_ domain: HostedDMADomain) -> Bool {
    domainsLock.withLock {
      guard
        domain.slot >= 0, domain.slot < slots.count,
        slots[domain.slot].generation == domain.generation, let state = slots[domain.slot].state
      else { return false }
      let idle = state.lock.withLock { () -> Bool in
        guard state.devices.isEmpty else { return false }
        state.alive = false
        state.table = [:]
        return true
      }
      guard idle else { return false }
      slots[domain.slot].state = nil
      slots[domain.slot].generation &+= 1
      slots[domain.slot].nextFree = freeSlot
      freeSlot = domain.slot
      return true
    }
  }

  private func state(_ domain: HostedDMADomain) -> DMADomainState? {
    domainsLock.withLock {
      guard
        domain.slot >= 0, domain.slot < slots.count,
        slots[domain.slot].generation == domain.generation
      else { return nil }
      return slots[domain.slot].state
    }
  }

  // MARK: Devices

  func shard(_ device: UInt64) -> Shard {
    shards[Int(truncatingIfNeeded: (device &* 0x9E37_79B9_7F4A_7C15) >> 58)]
  }

  /// Attaches a device to a domain. A device is in one domain at a time;
  /// with `translationCache` it keeps translations of its own, which only
  /// `invalidateDevice` drops.
  @discardableResult
  public func attach(
    device: UInt64, to domain: HostedDMADomain, translationCache: Bool = false
  ) -> Bool {
    guard let state = state(domain) else { return false }
    let shard = shard(device)
    return shard.lock.withLock {
      guard shard.devices[device] == nil else { return false }
      let entry = DMADevice(identity: device, domain: state)
      if translationCache { entry.cache = DMATranslationCache(entryCount: cacheEntries) }
      let attached = state.lock.withLock { () -> Bool in
        guard state.alive else { return false }
        state.devices.append(entry)
        return true
      }
      if attached { shard.devices[device] = entry }
      return attached
    }
  }

  /// Detaches a device: its DMA is blocked from here on, and what it had
  /// cached is gone with the attachment. Accesses in flight have ended
  /// when this returns.
  @discardableResult
  public func detach(device: UInt64) -> Bool {
    let shard = shard(device)
    return shard.lock.withLock { () -> DMADomainState? in
      guard let entry = shard.devices.removeValue(forKey: device) else { return nil }
      let state = entry.domain
      state.lock.withLock {
        entry.attached = false
        entry.cache = nil
        entry.shared = nil
        entry.guestStage = nil
        state.nested?.forget(entry)
        if let index = state.devices.firstIndex(where: { $0 === entry }) {
          state.devices.swapAt(index, state.devices.count - 1)
          state.devices.removeLast()
        }
      }
      return state
    }.map { state in
      if state.nested != nil { retireAssignment(state) }
      return true
    } ?? false
  }

  // MARK: Mappings

  private func pages(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0,
      address >> UInt64(addressBits) == 0
    else { return nil }
    let limit = UInt64(1) << (UInt64(addressBits) - pageShift)
    let first = address >> pageShift
    guard UInt64(pageCount) <= limit - first else { return nil }
    return (first, UInt64(pageCount))
  }

  /// Maps `pageCount` host pages at `host` into the domain at `address`.
  /// Refused, with nothing mapped, when a page of the range is already
  /// mapped, the range leaves the address width, or anything is unaligned.
  @discardableResult
  public func map(
    _ domain: HostedDMADomain, address: UInt64, host: UnsafeMutableRawPointer, pageCount: Int,
    access: HostedDMAAccess
  ) -> Bool {
    mapPages(domain, address: address, hostBase: UInt(bitPattern: host), pageCount: pageCount, access: access, aperture: nil)
  }

  func mapPages(
    _ domain: HostedDMADomain, address: UInt64, hostBase: UInt, pageCount: Int,
    access: HostedDMAAccess, aperture: HostedAperture?
  ) -> Bool {
    guard
      let range = pages(address, pageCount), !access.isEmpty,
      access.subtracting([.deviceRead, .deviceWrite]).isEmpty,
      hostBase & UInt(pageBytes - 1) == 0,
      UInt(pageCount) <= (UInt.max - hostBase) / UInt(pageBytes),
      let state = state(domain)
    else { return false }
    return state.lock.withLock {
      guard state.alive else { return false }
      for offset in 0..<range.count where state.table[range.first + offset] != nil { return false }
      for offset in 0..<range.count {
        state.table[range.first + offset] = DMATranslation(
          host: hostBase + UInt(offset) * UInt(pageBytes), access: access, aperture: aperture)
      }
      return true
    }
  }

  /// Removes the mappings of a range from the domain's tables; unmapped
  /// pages in it are skipped. Returns how many pages were unmapped, nil
  /// for a bad range or domain. Translations already cached stay usable
  /// by the device until they are invalidated.
  @discardableResult
  public func unmap(_ domain: HostedDMADomain, address: UInt64, pageCount: Int) -> Int? {
    guard let range = pages(address, pageCount), let state = state(domain) else { return nil }
    return state.lock.withLock {
      guard state.alive else { return nil }
      var removed = 0
      for offset in 0..<range.count {
        let page = range.first + offset
        guard state.table.removeValue(forKey: page) != nil else { continue }
        removed += 1
        state.cache.markStale(page)
        for device in state.devices { device.cache?.markStale(page) }
      }
      return removed
    }
  }

  /// Drops the unit's cached translations of a range. Device accesses in
  /// flight have ended when this returns.
  @discardableResult
  public func invalidate(_ domain: HostedDMADomain, address: UInt64, pageCount: Int) -> Bool {
    guard let range = pages(address, pageCount), let state = state(domain) else { return false }
    return state.lock.withLock {
      guard state.alive else { return false }
      state.cache.invalidate(firstPage: range.first, pageCount: range.count)
      return true
    }
  }

  /// Drops every translation the unit has cached for the domain.
  @discardableResult
  public func invalidateAll(_ domain: HostedDMADomain) -> Bool {
    guard let state = state(domain) else { return false }
    return state.lock.withLock {
      guard state.alive else { return false }
      state.cache.invalidateAll()
      return true
    }
  }

  /// Drops a device's own cached translations of a range. False when the
  /// device is not attached; true, having done nothing, when it keeps no
  /// cache.
  @discardableResult
  public func invalidateDevice(_ device: UInt64, address: UInt64, pageCount: Int) -> Bool {
    guard let range = pages(address, pageCount), let entry = attached(device) else { return false }
    return entry.domain.lock.withLock {
      guard entry.attached else { return false }
      entry.cache?.invalidate(firstPage: range.first, pageCount: range.count)
      return true
    }
  }

  /// How many pages the domain's tables map.
  public func mappedPageCount(in domain: HostedDMADomain) -> Int? {
    guard let state = state(domain) else { return nil }
    return state.lock.withLock { state.alive ? state.table.count : nil }
  }

  /// How many translations the unit and the domain's devices still hold
  /// that the tables no longer do. While this is not zero, a device can
  /// reach a page that was unmapped: the page must not be reused.
  public func staleTranslationCount(in domain: HostedDMADomain) -> Int? {
    guard let state = state(domain) else { return nil }
    return state.lock.withLock { state.alive ? state.staleCount : nil }
  }

  // MARK: Device access

  /// Registers a device under its shard for `state`; the caller holds
  /// whatever keeps `state` current.
  func attach(_ entry: DMADevice, to state: DMADomainState) -> Bool {
    let shard = shard(entry.identity)
    return shard.lock.withLock {
      guard shard.devices[entry.identity] == nil else { return false }
      let attached = state.lock.withLock { () -> Bool in
        guard state.alive else { return false }
        state.devices.append(entry)
        return true
      }
      if attached { shard.devices[entry.identity] = entry }
      return attached
    }
  }

  func attached(_ device: UInt64) -> DMADevice? {
    let shard = shard(device)
    return shard.lock.withLock { shard.devices[device] }
  }

  /// Under the domain's lock: the device's cache, the unit's, the tables.
  /// A cached translation without the access asked for is walked again.
  private func translate(
    _ entry: DMADevice, page: UInt64, need: HostedDMAAccess
  ) -> DMAWalk {
    let state = entry.domain
    if let cached = entry.cache?.lookup(page), cached.access.contains(need) {
      return DMAWalk.host(cached)
    }
    if let cached = state.cache.lookup(page), cached.access.contains(need) {
      entry.cache?.fill(page, cached)
      return DMAWalk.host(cached)
    }
    guard let walked = state.table[page] else { return DMAWalk.refused(.notMapped) }
    guard walked.access.contains(need) else { return DMAWalk.refused(.permission) }
    state.cache.fill(page, walked)
    entry.cache?.fill(page, walked)
    return DMAWalk.host(walked)
  }

  func record(_ fault: HostedDMAFault) {
    faultLock.withLock {
      if faultCount == faults.count {
        faultsLost &+= 1
      } else {
        faults[(faultHead + faultCount) % faults.count] = fault
        faultCount += 1
      }
    }
    if let machine { machine.raiseLine(faultLine) }
  }

  private func transfer(
    device: UInt64, address: UInt64, byteCount: Int, need: HostedDMAAccess,
    _ copy: (_ host: UnsafeMutableRawPointer, _ done: Int, _ count: Int) -> Void
  ) -> Int {
    guard byteCount > 0 else { return 0 }
    let write = need == .deviceWrite
    let entry = attached(device)
    let direct = unredirectedSwitch(of: device)
    let limit = UInt64(1) << UInt64(addressBits)
    var done = 0
    var fault: HostedDMAFault?
    entry?.domain.lock.lock()
    while fault == nil, done < byteCount {
      let (current, overflow) = address.addingReportingOverflow(UInt64(done))
      if overflow || current >= limit {
        fault = HostedDMAFault(
          device: device, address: overflow ? UInt64.max : current, write: write,
          reason: .addressSize)
        break
      }
      let within = Int(current & UInt64(pageBytes - 1))
      let count = min(byteCount - done, pageBytes - within)
      // A switch that does not redirect delivers a peer's bus address to
      // the peer: the request never reaches the unit.
      if let direct {
        let moved = direct.deliver(from: device, busAddress: current, byteCount: count) {
          host, count in copy(host, done, count)
        }
        if moved > 0 {
          done += moved
          continue
        }
      }
      guard let entry, entry.attached else {
        fault = HostedDMAFault(device: device, address: current, write: write, reason: .noDomain)
        break
      }
      if let nested = entry.domain.nested {
        switch nested.translate(entry, page: current >> pageShift, write: write) {
        case .host(let base):
          copy(UnsafeMutableRawPointer(bitPattern: base + UInt(within))!, done, count)
          done += count
        case .refused(let reason, let guestAddress, let duringTableWalk):
          fault = HostedDMAFault(
            device: device, address: current, write: write, reason: reason,
            guestAddress: guestAddress, duringTableWalk: duringTableWalk)
        }
        continue
      }
      switch translate(entry, page: current >> pageShift, need: need) {
      case .host(let translation):
        let host = UnsafeMutableRawPointer(bitPattern: translation.host + UInt(within))!
        if let aperture = translation.aperture {
          guard aperture.whileDecoding({ copy(host, done, count) }) else {
            fault = HostedDMAFault(device: device, address: current, write: write, reason: .peerAbsent)
            break
          }
        } else {
          copy(host, done, count)
        }
        done += count
      case .refused(let reason):
        fault = HostedDMAFault(device: device, address: current, write: write, reason: reason)
      }
    }
    entry?.domain.lock.unlock()
    if let fault { record(fault) }
    return done
  }

  /// The device reads memory at an I/O virtual address into `buffer`.
  /// Returns how many bytes it got: the transfer ends at the first page
  /// the unit refuses, which is recorded as a fault.
  public func deviceRead(
    device: UInt64, address: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int {
    guard let base = buffer.baseAddress else { return 0 }
    return transfer(device: device, address: address, byteCount: buffer.count, need: .deviceRead) {
      host, done, count in
      (base + done).copyMemory(from: host, byteCount: count)
    }
  }

  /// The device writes `bytes` to memory at an I/O virtual address.
  /// Returns how many bytes reached memory, as `deviceRead` does.
  public func deviceWrite(
    device: UInt64, address: UInt64, from bytes: UnsafeRawBufferPointer
  ) -> Int {
    guard let base = bytes.baseAddress else { return 0 }
    return transfer(device: device, address: address, byteCount: bytes.count, need: .deviceWrite) {
      host, done, count in
      host.copyMemory(from: base + done, byteCount: count)
    }
  }

  // MARK: Faults

  /// The oldest recorded fault, removed from the record.
  public func takeFault() -> HostedDMAFault? {
    faultLock.withLock {
      guard faultCount > 0 else { return nil }
      let fault = faults[faultHead]
      faults[faultHead] = nil
      faultHead = (faultHead + 1) % faults.count
      faultCount -= 1
      return fault
    }
  }

  /// Faults that found the record full and were not recorded.
  public var lostFaultCount: UInt64 { faultLock.withLock { faultsLost } }
}
