import TarwinMM

/// A file object is bound to one stable snapshot/version and extent map before
/// entering the pager. The volume owns allocation and encryption; load/store
/// may use encryptedPageIn/encryptedWriteback, never plaintext driver DMA.
public protocol TrfsPageStore {
  mutating func mayFault(object: UInt64, write: Bool) -> Bool
  mutating func acquireFrame(bytes: UInt64) -> UInt64?
  mutating func load(object: UInt64, offset: UInt64, valid: UInt64, into frame: UInt64) -> Bool
  mutating func clear(frame: UInt64, from: UInt64, to: UInt64)
  mutating func store(object: UInt64, offset: UInt64, valid: UInt64, from frame: UInt64) -> Bool
  mutating func releaseFrame(_ frame: UInt64, bytes: UInt64)
}

/// One page of the file cache. The cache's indexes live in the records
/// themselves, so the slab the caller pins is all the storage there is: a
/// link holds a slot number plus one, and zero is no slot. `chain` and
/// `owners` are bucket heads (the bucket whose number is this slot's), the
/// other links are this page's own memberships.
public struct CachedFilePage {
  fileprivate var object: UInt64 = 0, offset: UInt64 = 0, frame: UInt64 = 0
  fileprivate var valid: UInt64 = 0, size: UInt64 = 0
  fileprivate var references: Int = 0, writer = false, dirty = false
  /// Pages by (object, offset).
  fileprivate var chain: UInt32 = 0, chainNext: UInt32 = 0, chainPrev: UInt32 = 0
  /// Clean pages nobody holds, oldest first, or the free slots.
  fileprivate var idleNext: UInt32 = 0, idlePrev: UInt32 = 0, idle = false
  /// Pages that are dirty or have a writer: one leader per object in the
  /// object's bucket, the object's other such pages in a ring through it.
  fileprivate var owners: UInt32 = 0, leaderNext: UInt32 = 0, leaderPrev: UInt32 = 0
  fileprivate var ringNext: UInt32 = 0, ringPrev: UInt32 = 0
  fileprivate var watched: UInt8 = 0
  public init() {}
}
public struct FileLeaseRecord {
  fileprivate var token: UInt64 = 0, page: Int = 0, writable = false
  fileprivate var next: UInt32 = 0
  public init() {}
}

/// All copies of the VM's FilePager view share one serialized state. The
/// caller owns the initialized slabs and store until shutdown() succeeds.
public struct TrfsPagerState<Store: TrfsPageStore>: ~Copyable {
  fileprivate var store: Store
  fileprivate let pages: UnsafeMutableBufferPointer<CachedFilePage>
  fileprivate let leases: UnsafeMutableBufferPointer<FileLeaseRecord>
  fileprivate var issued: UInt64 = 0
  /// Slots below `fresh` have been used; a slot given back is on a list.
  fileprivate var fresh = 0, free: UInt32 = 0
  fileprivate var oldest: UInt32 = 0, newest: UInt32 = 0
  fileprivate var freshLease = 0, freeLease: UInt32 = 0
  fileprivate var outstanding = 0
  public init(
    store: Store, pages: UnsafeMutableBufferPointer<CachedFilePage>,
    leases: UnsafeMutableBufferPointer<FileLeaseRecord>
  ) {
    self.store = store
    // A link is 32 bits; a longer slab is used up to that.
    let most = Int(UInt32.max) - 1
    self.pages = pages.count > most ? .init(rebasing: pages[0..<most]) : pages
    self.leases = leases.count > most ? .init(rebasing: leases[0..<most]) : leases
  }
}

private let watchedMember: UInt8 = 1, watchedLeader: UInt8 = 2

/// The file cache behind the memory manager's `FilePager`. Every operation
/// reaches its page, lease or object through an index in the slab: a fault,
/// a release, an eviction and a flush cost the same whatever the cache
/// holds.
public struct TrfsFilePager<Store: TrfsPageStore>: FilePager {
  private let state: UnsafeMutablePointer<TrfsPagerState<Store>>
  public init(state: UnsafeMutablePointer<TrfsPagerState<Store>>) { self.state = state }

  private var pages: UnsafeMutableBufferPointer<CachedFilePage> { state.pointee.pages }

  private func bucket(_ object: UInt64, _ offset: UInt64) -> Int {
    var mixed = object &* 0x9e37_79b9_7f4a_7c15
    mixed ^= (offset >> 12) &* 0xc2b2_ae3d_27d4_eb4f
    mixed ^= mixed >> 29
    mixed = mixed &* 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 32
    return Int(mixed % UInt64(pages.count))
  }

  private func find(_ object: UInt64, _ offset: UInt64) -> Int? {
    let pages = self.pages
    guard pages.count > 0 else { return nil }
    var at = pages[bucket(object, offset)].chain
    while at != 0 {
      let index = Int(at) - 1
      if pages[index].object == object && pages[index].offset == offset { return index }
      at = pages[index].chainNext
    }
    return nil
  }

  private func link(_ index: Int) {
    let pages = self.pages
    let head = bucket(pages[index].object, pages[index].offset)
    let first = pages[head].chain
    pages[index].chainNext = first
    pages[index].chainPrev = 0
    if first != 0 { pages[Int(first) - 1].chainPrev = UInt32(index + 1) }
    pages[head].chain = UInt32(index + 1)
  }

  private func unlink(_ index: Int) {
    let pages = self.pages
    let next = pages[index].chainNext, previous = pages[index].chainPrev
    if previous != 0 {
      pages[Int(previous) - 1].chainNext = next
    } else {
      pages[bucket(pages[index].object, pages[index].offset)].chain = next
    }
    if next != 0 { pages[Int(next) - 1].chainPrev = previous }
    pages[index].chainNext = 0
    pages[index].chainPrev = 0
  }

  private func rest(_ index: Int) {
    let pages = self.pages
    let last = state.pointee.newest
    pages[index].idlePrev = last
    pages[index].idleNext = 0
    pages[index].idle = true
    if last != 0 { pages[Int(last) - 1].idleNext = UInt32(index + 1) } else {
      state.pointee.oldest = UInt32(index + 1)
    }
    state.pointee.newest = UInt32(index + 1)
  }

  private func rouse(_ index: Int) {
    let pages = self.pages
    let next = pages[index].idleNext, previous = pages[index].idlePrev
    if previous != 0 { pages[Int(previous) - 1].idleNext = next } else {
      state.pointee.oldest = next
    }
    if next != 0 { pages[Int(next) - 1].idlePrev = previous } else {
      state.pointee.newest = previous
    }
    pages[index].idleNext = 0
    pages[index].idlePrev = 0
    pages[index].idle = false
  }

  private func group(_ object: UInt64) -> Int {
    var mixed = object &* 0xd6e8_feb8_6659_fd93
    mixed ^= mixed >> 32
    return Int(mixed % UInt64(pages.count))
  }

  /// The object's leader among the pages that are dirty or being written.
  private func leader(of object: UInt64) -> Int? {
    let pages = self.pages
    guard pages.count > 0 else { return nil }
    var at = pages[group(object)].owners
    while at != 0 {
      let index = Int(at) - 1
      if pages[index].object == object { return index }
      at = pages[index].leaderNext
    }
    return nil
  }

  private func watch(_ index: Int) {
    let pages = self.pages
    let own = UInt32(index + 1)
    if let leader = leader(of: pages[index].object) {
      let after = pages[leader].ringNext
      pages[index].ringPrev = UInt32(leader + 1)
      pages[index].ringNext = after
      pages[Int(after) - 1].ringPrev = own
      pages[leader].ringNext = own
      pages[index].watched = watchedMember
      return
    }
    let head = group(pages[index].object)
    let first = pages[head].owners
    pages[index].leaderNext = first
    pages[index].leaderPrev = 0
    if first != 0 { pages[Int(first) - 1].leaderPrev = own }
    pages[head].owners = own
    pages[index].ringNext = own
    pages[index].ringPrev = own
    pages[index].watched = watchedLeader
  }

  private func unwatch(_ index: Int) {
    let pages = self.pages
    let own = UInt32(index + 1)
    let next = pages[index].ringNext, previous = pages[index].ringPrev
    if pages[index].watched == watchedLeader {
      let after = pages[index].leaderNext, before = pages[index].leaderPrev
      // The next page of the ring leads in this one's place, or the object
      // leaves its bucket.
      let heir: UInt32 = next == own ? 0 : next
      if heir != 0 {
        pages[Int(heir) - 1].leaderNext = after
        pages[Int(heir) - 1].leaderPrev = before
        pages[Int(heir) - 1].watched = watchedLeader
      }
      let follows = heir != 0 ? heir : after
      if before != 0 { pages[Int(before) - 1].leaderNext = follows } else {
        pages[group(pages[index].object)].owners = follows
      }
      if heir != 0 {
        if after != 0 { pages[Int(after) - 1].leaderPrev = heir }
      } else if after != 0 {
        pages[Int(after) - 1].leaderPrev = before
      }
    }
    if next != own {
      pages[Int(previous) - 1].ringNext = next
      pages[Int(next) - 1].ringPrev = previous
    }
    pages[index].ringNext = 0
    pages[index].ringPrev = 0
    pages[index].leaderNext = 0
    pages[index].leaderPrev = 0
    pages[index].watched = 0
  }

  /// Put a cached page on the lists its state calls for.
  private func settle(_ index: Int) {
    let page = pages[index]
    let attention = page.writer || page.dirty
    if attention != (page.watched != 0) {
      if attention { watch(index) } else { unwatch(index) }
    }
    let unused = page.references == 0 && !attention
    if unused != page.idle {
      if unused { rest(index) } else { rouse(index) }
    }
  }

  /// Give a cached page's frame and slot back. The bucket heads the slot
  /// holds for other pages stay.
  private func drop(_ index: Int) {
    let pages = self.pages
    if pages[index].watched != 0 { unwatch(index) }
    if pages[index].idle { rouse(index) }
    unlink(index)
    state.pointee.store.releaseFrame(pages[index].frame, bytes: pages[index].size)
    vacate(index)
  }

  private func vacate(_ index: Int) {
    let pages = self.pages
    pages[index].object = 0
    pages[index].offset = 0
    pages[index].frame = 0
    pages[index].valid = 0
    pages[index].size = 0
    pages[index].references = 0
    pages[index].writer = false
    pages[index].dirty = false
    pages[index].idleNext = state.pointee.free
    state.pointee.free = UInt32(index + 1)
  }

  /// A slot for a new page: one never used or given back, else the clean
  /// page that has gone unused longest.
  private func claim() -> Int? {
    let pages = self.pages
    if state.pointee.free == 0 {
      if state.pointee.fresh < pages.count {
        state.pointee.fresh += 1
        return state.pointee.fresh - 1
      }
      guard state.pointee.oldest != 0 else { return nil }
      drop(Int(state.pointee.oldest) - 1)
    }
    let index = Int(state.pointee.free) - 1
    state.pointee.free = pages[index].idleNext
    pages[index].idleNext = 0
    return index
  }

  private func lease(_ token: UInt64) -> Int? {
    let leases = state.pointee.leases
    guard token != 0, leases.count > 0 else { return nil }
    let index = Int((token - 1) % UInt64(leases.count))
    return leases[index].token == token ? index : nil
  }

  public mutating func pinFilePage(
    _ object: UInt64, offset: UInt64, validBytes: UInt64,
    pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    let none = FilePageLease(token: 0, physical: 0)
    let pages = self.pages
    let leases = state.pointee.leases
    guard object != 0, pageSize == 4096 || pageSize == 16384, offset % pageSize == 0,
      validBytes > 0, validBytes <= pageSize,
      offset <= UInt64.max - (validBytes - 1), leases.count > 0,
      state.pointee.issued < UInt64.max / UInt64(leases.count) - 1,
      state.pointee.freeLease != 0 || state.pointee.freshLease < leases.count,
      state.pointee.store.mayFault(object: object, write: write)
    else { return none }
    let index: Int
    if let existing = find(object, offset) {
      guard pages[existing].size == pageSize, pages[existing].valid == validBytes,
        !pages[existing].writer, !write || pages[existing].references == 0
      else { return none }
      index = existing
    } else {
      guard let available = claim() else { return none }
      index = available
      guard let frame = state.pointee.store.acquireFrame(bytes: pageSize) else {
        vacate(index)
        return none
      }
      guard frame % pageSize == 0, frame <= .max - (pageSize - 1),
        state.pointee.store.load(object: object, offset: offset, valid: validBytes, into: frame)
      else {
        // Allocator owns frame validity; releaseFrame must scrub even after failed I/O.
        state.pointee.store.releaseFrame(frame, bytes: pageSize)
        vacate(index)
        return none
      }
      state.pointee.store.clear(frame: frame, from: validBytes, to: pageSize)
      pages[index].object = object
      pages[index].offset = offset
      pages[index].frame = frame
      pages[index].size = pageSize
      pages[index].valid = validBytes
      link(index)
    }
    let slot: Int
    if state.pointee.freeLease != 0 {
      slot = Int(state.pointee.freeLease) - 1
      state.pointee.freeLease = leases[slot].next
    } else {
      slot = state.pointee.freshLease
      state.pointee.freshLease += 1
    }
    // The slot is the token's remainder, so a release finds its lease
    // without a search and a token is never issued twice.
    state.pointee.issued += 1
    let token = state.pointee.issued * UInt64(leases.count) + UInt64(slot) + 1
    leases[slot].token = token
    leases[slot].page = index
    leases[slot].writable = write
    leases[slot].next = 0
    state.pointee.outstanding += 1
    pages[index].references += 1
    pages[index].writer = write
    settle(index)
    return FilePageLease(token: token, physical: pages[index].frame)
  }

  /// Atomically upgrade the sole read lease on a cached page to its exclusive
  /// writable lease. The token and frame stay unchanged, so the VM can gate a
  /// write fault without dropping the read lease before unmapping and TLB
  /// invalidation. Any other lease on the same cache page keeps the writer
  /// exclusion and fails the upgrade.
  public mutating func upgradeFilePage(_ token: UInt64) -> FilePageLease {
    let none = FilePageLease(token: 0, physical: 0)
    let pages = self.pages
    let leases = state.pointee.leases
    guard let lease = lease(token) else { return none }
    let index = leases[lease].page
    guard !leases[lease].writable, pages[index].references == 1, !pages[index].writer,
      state.pointee.store.mayFault(object: pages[index].object, write: true)
    else { return none }
    leases[lease].writable = true
    pages[index].writer = true
    settle(index)
    return FilePageLease(token: token, physical: pages[index].frame)
  }

  public mutating func unpinFilePage(_ token: UInt64, dirty: Bool) {
    let pages = self.pages
    let leases = state.pointee.leases
    guard let i = lease(token) else { return }
    let index = leases[i].page
    if leases[i].writable {
      pages[index].writer = false
      pages[index].dirty = pages[index].dirty || dirty
      // A writable PTE covers the entire last page, including bytes past EOF.
      state.pointee.store.clear(
        frame: pages[index].frame, from: pages[index].valid, to: pages[index].size)
    }
    pages[index].references -= 1
    leases[i] = FileLeaseRecord()
    leases[i].next = state.pointee.freeLease
    state.pointee.freeLease = UInt32(i + 1)
    state.pointee.outstanding -= 1
    settle(index)
  }

  /// Write the object's dirty pages back. False when one has a writer or
  /// could not be stored; that page and the ones not reached stay dirty.
  public mutating func flush(object: UInt64) -> Bool {
    let pages = self.pages
    while let index = leader(of: object) {
      let page = pages[index]
      guard !page.writer,
        state.pointee.store.store(
          object: object, offset: page.offset, valid: page.valid, from: page.frame)
      else { return false }
      pages[index].dirty = false
      settle(index)
    }
    return true
  }

  /// Give up the dirty pages of an object whose backing is gone for good (a
  /// file version nothing can write back any more), so they do not hold
  /// cache slots for ever. A page somebody still holds stays; false then.
  public mutating func abandon(object: UInt64) -> Bool {
    let pages = self.pages
    guard var index = leader(of: object) else { return true }
    // One turn of the ring: a page is dropped or, held, stays where it is;
    // the walk ends at the first page that stayed.
    var stop = -1
    while true {
      let next = Int(pages[index].ringNext) - 1
      if pages[index].references == 0 { drop(index) } else if stop < 0 { stop = index }
      if next == index || next == stop { break }
      index = next
    }
    return stop < 0
  }

  /// VM must unmap and synchronize CPU TLBs before dropping its final lease.
  /// A failed writeback or an outstanding lease keeps the slab alive.
  public mutating func shutdown() -> Bool {
    let pages = self.pages
    guard state.pointee.outstanding == 0 else { return false }
    for index in 0..<state.pointee.fresh where pages[index].object != 0 {
      if pages[index].dirty {
        let page = pages[index]
        guard
          state.pointee.store.store(
            object: page.object, offset: page.offset, valid: page.valid, from: page.frame)
        else { return false }
        pages[index].dirty = false
      }
      drop(index)
    }
    return true
  }
}
