import KCore

// Shared virtual addressing (sections 13.12 and 19.4 item 5): a device
// that addresses memory through a process's own page tables. The kernel
// binds a `HostedTranslationTable` to one of the device's PASIDs; the
// device then reaches what those tables map, with their permissions, and
// asks for a page it cannot reach with a page request the kernel answers
// as it would a CPU's fault. As with the rest of the unit, translations
// stay cached, in the unit and in a device that keeps its own, until the
// kernel invalidates them.

/// How a device access made with a PASID ended.
public enum HostedSharedTransferEnd: Equatable, Sendable {
  /// Every byte was transferred.
  case complete
  /// The device could not reach a page and has asked the kernel for it:
  /// `group` names the request in the response the device waits for.
  case pageRequested(group: UInt16)
  /// The device could not reach a page and could not ask: it has as many
  /// requests outstanding as it was allowed, or the unit's queue is full.
  case throttled
  /// The unit refused the access and recorded a fault.
  case blocked
}

public struct HostedSharedTransfer: Equatable, Sendable {
  /// How many bytes were transferred before the access ended.
  public let byteCount: Int
  public let end: HostedSharedTransferEnd
}

/// A device's request for one page of a bound address space.
public struct HostedPageRequest: Equatable, Sendable {
  public let device: UInt64
  public let pasid: UInt32
  /// The address of the page.
  public let address: UInt64
  /// True when the device wants to write the page, false to read it.
  public let write: Bool
  /// Names the request, among the device's outstanding ones.
  public let group: UInt16
}

public enum HostedPageResponse: Equatable, Sendable {
  /// The page can be reached now: the device repeats the access.
  case success
  /// The address or the access is not one the address space allows.
  case invalid
  /// The request could not be served; the device stops asking.
  case failure
}

/// The unit's queue of page requests, a ring.
final class DMAPageRequestQueue {
  private let lock = HostMonitor()
  private var ring: [HostedPageRequest?]
  private var head = 0
  private var count = 0
  private var lost: UInt64 = 0

  init(capacity: Int) { ring = [HostedPageRequest?](repeating: nil, count: capacity) }

  func append(_ request: HostedPageRequest) -> Bool {
    lock.withLock {
      guard count < ring.count else {
        lost &+= 1
        return false
      }
      ring[(head + count) % ring.count] = request
      count += 1
      return true
    }
  }

  func take() -> HostedPageRequest? {
    lock.withLock {
      guard count > 0 else { return nil }
      let request = ring[head]
      ring[head] = nil
      head = (head + 1) % ring.count
      count -= 1
      return request
    }
  }

  var lostCount: UInt64 { lock.withLock { lost } }
}

/// A device's shared-addressing state, guarded by its domain's lock.
final class DMASharedState {
  struct Entry {
    var valid = false
    var pasid: UInt32 = 0
    var page: UInt64 = 0
    var translation = HostedTranslation(host: 0, access: [])
    var table: HostedTranslationTable?
  }

  /// A translation cache tagged by PASID, direct-mapped.
  struct Cache {
    var entries: [Entry]
    init(entryCount: Int) { entries = [Entry](repeating: Entry(), count: entryCount) }

    func slot(_ pasid: UInt32, _ page: UInt64) -> Int {
      Int(truncatingIfNeeded: (page ^ (UInt64(pasid) &* 0x9E37_79B9)) & UInt64(entries.count - 1))
    }

    func lookup(_ pasid: UInt32, _ page: UInt64) -> HostedTranslation? {
      let entry = entries[slot(pasid, page)]
      return entry.valid && entry.pasid == pasid && entry.page == page ? entry.translation : nil
    }

    mutating func fill(
      _ pasid: UInt32, _ page: UInt64, _ translation: HostedTranslation,
      _ table: HostedTranslationTable
    ) {
      entries[slot(pasid, page)] = Entry(
        valid: true, pasid: pasid, page: page, translation: translation, table: table)
    }

    /// Costs the smaller of the range and the cache.
    mutating func invalidate(pasid: UInt32, firstPage: UInt64, pageCount: UInt64) {
      if pageCount >= UInt64(entries.count) {
        for index in entries.indices
        where entries[index].valid && entries[index].pasid == pasid
          && entries[index].page &- firstPage < pageCount
        {
          entries[index] = Entry()
        }
      } else {
        for offset in 0..<pageCount {
          let index = slot(pasid, firstPage + offset)
          if entries[index].valid, entries[index].pasid == pasid,
            entries[index].page == firstPage + offset
          {
            entries[index] = Entry()
          }
        }
      }
    }

    mutating func invalidate(pasid: UInt32) {
      for index in entries.indices where entries[index].valid && entries[index].pasid == pasid {
        entries[index] = Entry()
      }
    }

    func staleCount(_ bound: [UInt32: HostedTranslationTable]) -> Int {
      var count = 0
      for entry in entries where entry.valid {
        guard let table = entry.table, bound[entry.pasid] === table,
          let now = table.walk(entry.page), now.host == entry.translation.host,
          now.access == entry.translation.access
        else {
          count += 1
          continue
        }
      }
      return count
    }
  }

  struct Outstanding {
    var request: HostedPageRequest
    var response: HostedPageResponse?
  }

  let pasidCount: UInt64
  let outstandingCapacity: Int
  var bound: [UInt32: HostedTranslationTable] = [:]
  var unitCache: Cache
  var deviceCache: Cache?
  /// In the order the requests were made; never longer than
  /// `outstandingCapacity`.
  var outstanding: [Outstanding] = []
  var nextGroup: UInt16 = 0

  init(pasidBits: Int, outstandingCapacity: Int, cacheEntries: Int, deviceCache: Bool) {
    pasidCount = UInt64(1) << UInt64(pasidBits)
    self.outstandingCapacity = outstandingCapacity
    unitCache = Cache(entryCount: cacheEntries)
    self.deviceCache = deviceCache ? Cache(entryCount: cacheEntries) : nil
    outstanding.reserveCapacity(outstandingCapacity)
  }

  /// A group index no outstanding request has.
  func freeGroup() -> UInt16 {
    while true {
      let group = nextGroup
      nextGroup = (nextGroup &+ 1) & 0x1FF
      if !outstanding.contains(where: { $0.request.group == group }) { return group }
    }
  }
}

extension HostedIOMMU {
  public static let maximumPASIDBits = 20
  /// A page request names its group in nine bits.
  public static let maximumOutstandingPageRequests = 256

  private func withShared<Result>(
    _ device: UInt64, _ body: (DMADevice, DMASharedState) -> Result
  ) -> Result? {
    guard let entry = attached(device) else { return nil }
    return entry.domain.lock.withLock {
      guard entry.attached, let shared = entry.shared else { return nil }
      return body(entry, shared)
    }
  }

  private func sharedPages(_ address: UInt64, _ pageCount: Int) -> (first: UInt64, count: UInt64)? {
    let limit = UInt64(HostedAddressSpace.userLimit)
    guard
      pageCount > 0, address & UInt64(pageBytes - 1) == 0, address < limit,
      UInt64(pageCount) <= (limit - address) >> pageShift
    else { return nil }
    return (address >> pageShift, UInt64(pageCount))
  }

  // MARK: Enabling and binding

  /// Gives an attached device PASIDs `0 ..< 1 << pasidBits` and lets it
  /// have `outstandingPageRequests` page requests unanswered at a time;
  /// with none, a page it cannot reach is a fault. Refused for a device
  /// that is not attached or already has shared addressing.
  @discardableResult
  public func enableSharedAddressing(
    device: UInt64, pasidBits: Int = HostedIOMMU.maximumPASIDBits,
    outstandingPageRequests: Int = 0
  ) -> Bool {
    guard
      pasidBits >= 1, pasidBits <= Self.maximumPASIDBits, outstandingPageRequests >= 0,
      outstandingPageRequests <= Self.maximumOutstandingPageRequests,
      let entry = attached(device)
    else { return false }
    return entry.domain.lock.withLock {
      // An assigned device's addresses are its guest's (section 23.5).
      guard entry.attached, entry.shared == nil, entry.domain.nested == nil else { return false }
      entry.shared = DMASharedState(
        pasidBits: pasidBits, outstandingCapacity: outstandingPageRequests,
        cacheEntries: cacheEntries, deviceCache: entry.keepsTranslations)
      return true
    }
  }

  /// Ends a device's shared addressing: its bindings, everything cached
  /// through them and its outstanding requests are gone. Requests already
  /// in the unit's queue stay there.
  @discardableResult
  public func disableSharedAddressing(device: UInt64) -> Bool {
    guard let entry = attached(device) else { return false }
    return entry.domain.lock.withLock {
      guard entry.attached, entry.shared != nil else { return false }
      entry.shared = nil
      return true
    }
  }

  /// Binds page tables to one of the device's PASIDs. Refused for a
  /// PASID that is bound or that the device does not have, and for
  /// tables of another page size.
  @discardableResult
  public func bind(device: UInt64, pasid: UInt32, table: HostedTranslationTable) -> Bool {
    guard table.pageBytes == pageBytes else { return false }
    return withShared(device) { _, shared in
      guard UInt64(pasid) < shared.pasidCount, shared.bound[pasid] == nil else { return false }
      shared.bound[pasid] = table
      return true
    } ?? false
  }

  /// Removes a PASID's binding. Translations already cached under the
  /// PASID stay usable by the device until they are invalidated.
  @discardableResult
  public func unbind(device: UInt64, pasid: UInt32) -> Bool {
    withShared(device) { _, shared in shared.bound.removeValue(forKey: pasid) != nil } ?? false
  }

  // MARK: Invalidation

  /// Drops the unit's cached translations of a range under a PASID.
  /// Device accesses in flight have ended when this returns.
  @discardableResult
  public func invalidateShared(
    device: UInt64, pasid: UInt32, address: UInt64, pageCount: Int
  ) -> Bool {
    guard let range = sharedPages(address, pageCount) else { return false }
    return withShared(device) { _, shared in
      shared.unitCache.invalidate(pasid: pasid, firstPage: range.first, pageCount: range.count)
      return true
    } ?? false
  }

  /// Drops everything the unit has cached under a PASID.
  @discardableResult
  public func invalidateShared(device: UInt64, pasid: UInt32) -> Bool {
    withShared(device) { _, shared in
      shared.unitCache.invalidate(pasid: pasid)
      return true
    } ?? false
  }

  /// Drops the device's own cached translations of a range under a
  /// PASID; true, having done nothing, when it keeps no cache.
  @discardableResult
  public func invalidateDeviceShared(
    device: UInt64, pasid: UInt32, address: UInt64, pageCount: Int
  ) -> Bool {
    guard let range = sharedPages(address, pageCount) else { return false }
    return withShared(device) { _, shared in
      shared.deviceCache?.invalidate(pasid: pasid, firstPage: range.first, pageCount: range.count)
      return true
    } ?? false
  }

  /// Drops everything the device has cached under a PASID.
  @discardableResult
  public func invalidateDeviceShared(device: UInt64, pasid: UInt32) -> Bool {
    withShared(device) { _, shared in
      shared.deviceCache?.invalidate(pasid: pasid)
      return true
    } ?? false
  }

  /// How many translations the unit and the device hold under PASIDs
  /// that the bound tables no longer give. While this is not zero the
  /// device can reach a page the process no longer maps: it must not be
  /// reused. This reads both caches whole: it is for a test to assert
  /// on, not something a kernel calls.
  public func staleSharedTranslationCount(device: UInt64) -> Int? {
    withShared(device) { _, shared in
      shared.unitCache.staleCount(shared.bound) + (shared.deviceCache?.staleCount(shared.bound) ?? 0)
    }
  }

  // MARK: Device access

  private enum SharedWalk {
    case host(UInt)
    /// The tables do not give the access: the kernel may be asked.
    case absent(HostedDMAFaultReason)
  }

  /// Under the domain's lock: the device's cache, the unit's, the bound
  /// tables. A cached translation without the access asked for is walked
  /// again; one with it is used whether or not the PASID is still bound.
  private func translateShared(
    _ shared: DMASharedState, pasid: UInt32, page: UInt64, need: HostedUserAccess
  ) -> SharedWalk {
    // A store through a translation cached before the page was marked
    // dirty is walked again, as a CPU's is.
    func serves(_ cached: HostedTranslation) -> Bool {
      cached.access.contains(need) && (!need.isStore || cached.marks.contains(.dirty))
    }
    if let cached = shared.deviceCache?.lookup(pasid, page), serves(cached) {
      return .host(cached.host)
    }
    if let cached = shared.unitCache.lookup(pasid, page), serves(cached),
      let table = shared.unitCache.entries[shared.unitCache.slot(pasid, page)].table
    {
      shared.deviceCache?.fill(pasid, page, cached, table)
      return .host(cached.host)
    }
    guard let table = shared.bound[pasid] else { return .absent(.noPASID) }
    // The unit's walk marks the page as a CPU's does; in tables whose
    // marks the kernel keeps, a missing mark is an access the tables do
    // not give yet.
    let walk = table.walkPage(page, for: need)
    guard let walked = walk.0 else {
      if case .notMapped = walk.1 { return .absent(.notMapped) }
      return .absent(.permission)
    }
    shared.unitCache.fill(pasid, page, walked, table)
    shared.deviceCache?.fill(pasid, page, walked, table)
    return .host(walked.host)
  }

  private func sharedTransfer(
    device: UInt64, pasid: UInt32, address: UInt64, byteCount: Int, write: Bool,
    _ copy: (_ host: UnsafeMutableRawPointer, _ done: Int, _ count: Int) -> Void
  ) -> HostedSharedTransfer {
    guard byteCount > 0 else { return HostedSharedTransfer(byteCount: 0, end: .complete) }
    func refuse(_ at: UInt64, _ reason: HostedDMAFaultReason, _ done: Int) -> HostedSharedTransfer {
      record(HostedDMAFault(device: device, address: at, write: write, reason: reason, pasid: pasid))
      return HostedSharedTransfer(byteCount: done, end: .blocked)
    }
    guard let entry = attached(device) else { return refuse(address, .noDomain, 0) }
    let need: HostedUserAccess = write ? .write : .read
    let limit = UInt64(HostedAddressSpace.userLimit)
    var done = 0
    var fault: (UInt64, HostedDMAFaultReason)?
    var end = HostedSharedTransferEnd.complete
    var queued = false
    entry.domain.lock.lock()
    if !entry.attached {
      fault = (address, .noDomain)
    } else if let shared = entry.shared {
      while done < byteCount {
        let (current, overflow) = address.addingReportingOverflow(UInt64(done))
        if overflow || current >= limit {
          fault = (overflow ? UInt64.max : current, .addressSize)
          break
        }
        let within = Int(current & UInt64(pageBytes - 1))
        let count = min(byteCount - done, pageBytes - within)
        let page = current >> pageShift
        switch translateShared(shared, pasid: pasid, page: page, need: need) {
        case .host(let host):
          copy(UnsafeMutableRawPointer(bitPattern: host + UInt(within))!, done, count)
          done += count
          continue
        case .absent(let reason):
          // A device asks only for a page of an address space it was
          // given, and only when it may ask at all.
          guard reason != .noPASID, shared.outstandingCapacity > 0 else {
            fault = (current, reason)
            break
          }
          let base = page << pageShift
          if let waiting = shared.outstanding.first(where: {
            $0.response == nil && $0.request.pasid == pasid && $0.request.address == base
              && $0.request.write == write
          }) {
            end = .pageRequested(group: waiting.request.group)
          } else if shared.outstanding.count >= shared.outstandingCapacity {
            end = .throttled
          } else {
            let request = HostedPageRequest(
              device: device, pasid: pasid, address: base, write: write,
              group: shared.freeGroup())
            if pageRequests.append(request) {
              shared.outstanding.append(DMASharedState.Outstanding(request: request, response: nil))
              end = .pageRequested(group: request.group)
              queued = true
            } else {
              end = .throttled
            }
          }
        }
        break
      }
    } else {
      fault = (address, .noPASID)
    }
    entry.domain.lock.unlock()
    if let fault { return refuse(fault.0, fault.1, done) }
    if queued, pageRequestLine >= 0, let machine { machine.raiseLine(pageRequestLine) }
    return HostedSharedTransfer(byteCount: done, end: end)
  }

  /// The device reads memory at a virtual address of the address space
  /// bound to `pasid` into `buffer`. The access ends at the first page
  /// the device cannot reach.
  public func deviceRead(
    device: UInt64, pasid: UInt32, address: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> HostedSharedTransfer {
    guard let base = buffer.baseAddress else { return HostedSharedTransfer(byteCount: 0, end: .complete) }
    return sharedTransfer(
      device: device, pasid: pasid, address: address, byteCount: buffer.count, write: false
    ) { host, done, count in
      (base + done).copyMemory(from: host, byteCount: count)
    }
  }

  /// The device writes `bytes` at a virtual address of the address space
  /// bound to `pasid`, as `deviceRead` reads.
  public func deviceWrite(
    device: UInt64, pasid: UInt32, address: UInt64, from bytes: UnsafeRawBufferPointer
  ) -> HostedSharedTransfer {
    guard let base = bytes.baseAddress else { return HostedSharedTransfer(byteCount: 0, end: .complete) }
    return sharedTransfer(
      device: device, pasid: pasid, address: address, byteCount: bytes.count, write: true
    ) { host, done, count in
      host.copyMemory(from: base + done, byteCount: count)
    }
  }

  // MARK: Page requests

  /// The oldest page request in the unit's queue, removed from it.
  public func takePageRequest() -> HostedPageRequest? { pageRequests.take() }

  /// Page requests that found the unit's queue full. The device was not
  /// told to wait for an answer to them.
  public var lostPageRequestCount: UInt64 { pageRequests.lostCount }

  /// Answers a page request. False when the device has no such request
  /// unanswered, as when it was detached or lost shared addressing since.
  @discardableResult
  public func respond(to request: HostedPageRequest, _ response: HostedPageResponse) -> Bool {
    withShared(request.device) { _, shared in
      guard
        let index = shared.outstanding.firstIndex(where: {
          $0.request == request && $0.response == nil
        })
      else { return false }
      shared.outstanding[index].response = response
      return true
    } ?? false
  }

  /// The device receives the oldest answer it has not yet received, which
  /// frees the request for another.
  public func takePageResponse(
    device: UInt64
  ) -> (request: HostedPageRequest, response: HostedPageResponse)? {
    withShared(device) { _, shared -> (request: HostedPageRequest, response: HostedPageResponse)? in
      guard let index = shared.outstanding.firstIndex(where: { $0.response != nil }) else {
        return nil
      }
      let answered = shared.outstanding.remove(at: index)
      return (answered.request, answered.response!)
    } ?? nil
  }
}
