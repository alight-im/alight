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
@safe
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
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  @unsafe public init(
    store: Store, pages: UnsafeMutableBufferPointer<CachedFilePage>,
    leases: UnsafeMutableBufferPointer<FileLeaseRecord>
  ) {
    self.store = store
    // A link is 32 bits; a longer slab is used up to that.
    let most = Int(UInt32.max) - 1
    unsafe self.pages = pages.count > most ? .init(rebasing: pages[0..<most]) : pages
    unsafe self.leases = leases.count > most ? .init(rebasing: leases[0..<most]) : leases
  }
}

private let watchedMember: UInt8 = 1, watchedLeader: UInt8 = 2

/// The file cache behind the memory manager's `FilePager`. Every operation
/// reaches its page, lease or object through an index in the slab: a fault,
/// a release, an eviction and a flush cost the same whatever the cache
/// holds.
@safe
public struct TrfsFilePager<Store: TrfsPageStore>: FilePager {
  private let state: UnsafeMutablePointer<TrfsPagerState<Store>>
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  @unsafe public init(state: UnsafeMutablePointer<TrfsPagerState<Store>>) { unsafe self.state = state }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private var pages: UnsafeMutableBufferPointer<CachedFilePage> { unsafe state.pointee.pages }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func bucket(_ object: UInt64, _ offset: UInt64) -> Int {
    var mixed = object &* 0x9e37_79b9_7f4a_7c15
    mixed ^= (offset >> 12) &* 0xc2b2_ae3d_27d4_eb4f
    mixed ^= mixed >> 29
    mixed = mixed &* 0xbf58_476d_1ce4_e5b9
    mixed ^= mixed >> 32
    return unsafe Int(mixed % UInt64(pages.count))
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func find(_ object: UInt64, _ offset: UInt64) -> Int? {
    let pages = unsafe self.pages
    guard pages.count > 0 else { return nil }
    var at = unsafe pages[bucket(object, offset)].chain
    while at != 0 {
      let index = Int(at) - 1
      if unsafe pages[index].object == object && pages[index].offset == offset { return index }
      at = unsafe pages[index].chainNext
    }
    return nil
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func link(_ index: Int) {
    let pages = unsafe self.pages
    let head = unsafe bucket(pages[index].object, pages[index].offset)
    let first = unsafe pages[head].chain
    unsafe pages[index].chainNext = first
    unsafe pages[index].chainPrev = 0
    if first != 0 { unsafe pages[Int(first) - 1].chainPrev = UInt32(index + 1) }
    unsafe pages[head].chain = UInt32(index + 1)
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func unlink(_ index: Int) {
    let pages = unsafe self.pages
    let next = unsafe pages[index].chainNext, previous = unsafe pages[index].chainPrev
    if previous != 0 {
      unsafe pages[Int(previous) - 1].chainNext = next
    } else {
      unsafe pages[bucket(pages[index].object, pages[index].offset)].chain = next
    }
    if next != 0 { unsafe pages[Int(next) - 1].chainPrev = previous }
    unsafe pages[index].chainNext = 0
    unsafe pages[index].chainPrev = 0
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func rest(_ index: Int) {
    let pages = unsafe self.pages
    let last = unsafe state.pointee.newest
    unsafe pages[index].idlePrev = last
    unsafe pages[index].idleNext = 0
    unsafe pages[index].idle = true
    if last != 0 { unsafe pages[Int(last) - 1].idleNext = UInt32(index + 1) } else {
      unsafe state.pointee.oldest = UInt32(index + 1)
    }
    unsafe state.pointee.newest = UInt32(index + 1)
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func rouse(_ index: Int) {
    let pages = unsafe self.pages
    let next = unsafe pages[index].idleNext, previous = unsafe pages[index].idlePrev
    if previous != 0 { unsafe pages[Int(previous) - 1].idleNext = next } else {
      unsafe state.pointee.oldest = next
    }
    if next != 0 { unsafe pages[Int(next) - 1].idlePrev = previous } else {
      unsafe state.pointee.newest = previous
    }
    unsafe pages[index].idleNext = 0
    unsafe pages[index].idlePrev = 0
    unsafe pages[index].idle = false
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func group(_ object: UInt64) -> Int {
    var mixed = object &* 0xd6e8_feb8_6659_fd93
    mixed ^= mixed >> 32
    return unsafe Int(mixed % UInt64(pages.count))
  }

  /// The object's leader among the pages that are dirty or being written.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func leader(of object: UInt64) -> Int? {
    let pages = unsafe self.pages
    guard pages.count > 0 else { return nil }
    var at = unsafe pages[group(object)].owners
    while at != 0 {
      let index = Int(at) - 1
      if unsafe pages[index].object == object { return index }
      at = unsafe pages[index].leaderNext
    }
    return nil
  }

  /// A writable lease on the object's watch ring. Writers are the stable
  /// nodes of one write-protected flush pass: they remain watched after
  /// their bytes are stored, while dirty-only pages may leave the ring.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func writerWatched(of object: UInt64) -> Int? {
    let pages = unsafe self.pages
    guard let first = leader(of: object) else { return nil }
    var index = first
    while true {
      if unsafe pages[index].writer { return index }
      let next = unsafe Int(pages[index].ringNext) - 1
      if next == first { return nil }
      index = next
    }
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func watch(_ index: Int) {
    let pages = unsafe self.pages
    let own = UInt32(index + 1)
    if let leader = unsafe leader(of: pages[index].object) {
      let after = unsafe pages[leader].ringNext
      unsafe pages[index].ringPrev = UInt32(leader + 1)
      unsafe pages[index].ringNext = after
      unsafe pages[Int(after) - 1].ringPrev = own
      unsafe pages[leader].ringNext = own
      unsafe pages[index].watched = watchedMember
      return
    }
    let head = unsafe group(pages[index].object)
    let first = unsafe pages[head].owners
    unsafe pages[index].leaderNext = first
    unsafe pages[index].leaderPrev = 0
    if first != 0 { unsafe pages[Int(first) - 1].leaderPrev = own }
    unsafe pages[head].owners = own
    unsafe pages[index].ringNext = own
    unsafe pages[index].ringPrev = own
    unsafe pages[index].watched = watchedLeader
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func unwatch(_ index: Int) {
    let pages = unsafe self.pages
    let own = UInt32(index + 1)
    let next = unsafe pages[index].ringNext, previous = unsafe pages[index].ringPrev
    if unsafe pages[index].watched == watchedLeader {
      let after = unsafe pages[index].leaderNext, before = unsafe pages[index].leaderPrev
      // The next page of the ring leads in this one's place, or the object
      // leaves its bucket.
      let heir: UInt32 = next == own ? 0 : next
      if heir != 0 {
        unsafe pages[Int(heir) - 1].leaderNext = after
        unsafe pages[Int(heir) - 1].leaderPrev = before
        unsafe pages[Int(heir) - 1].watched = watchedLeader
      }
      let follows = heir != 0 ? heir : after
      if before != 0 { unsafe pages[Int(before) - 1].leaderNext = follows } else {
        unsafe pages[group(pages[index].object)].owners = follows
      }
      if heir != 0 {
        if after != 0 { unsafe pages[Int(after) - 1].leaderPrev = heir }
      } else if after != 0 {
        unsafe pages[Int(after) - 1].leaderPrev = before
      }
    }
    if next != own {
      unsafe pages[Int(previous) - 1].ringNext = next
      unsafe pages[Int(next) - 1].ringPrev = previous
    }
    unsafe pages[index].ringNext = 0
    unsafe pages[index].ringPrev = 0
    unsafe pages[index].leaderNext = 0
    unsafe pages[index].leaderPrev = 0
    unsafe pages[index].watched = 0
  }

  /// Put a cached page on the lists its state calls for.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func settle(_ index: Int) {
    let page = unsafe pages[index]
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
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func drop(_ index: Int) {
    let pages = unsafe self.pages
    if unsafe pages[index].watched != 0 { unwatch(index) }
    if unsafe pages[index].idle { rouse(index) }
    unlink(index)
    unsafe state.pointee.store.releaseFrame(pages[index].frame, bytes: pages[index].size)
    vacate(index)
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func vacate(_ index: Int) {
    let pages = unsafe self.pages
    unsafe pages[index].object = 0
    unsafe pages[index].offset = 0
    unsafe pages[index].frame = 0
    unsafe pages[index].valid = 0
    unsafe pages[index].size = 0
    unsafe pages[index].references = 0
    unsafe pages[index].writer = false
    unsafe pages[index].dirty = false
    unsafe pages[index].idleNext = state.pointee.free
    unsafe state.pointee.free = UInt32(index + 1)
  }

  /// A slot for a new page: one never used or given back, else the clean
  /// page that has gone unused longest.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func claim() -> Int? {
    let pages = unsafe self.pages
    if unsafe state.pointee.free == 0 {
      if unsafe state.pointee.fresh < pages.count {
        unsafe state.pointee.fresh += 1
        return unsafe state.pointee.fresh - 1
      }
      guard unsafe state.pointee.oldest != 0 else { return nil }
      unsafe drop(Int(state.pointee.oldest) - 1)
    }
    let index = unsafe Int(state.pointee.free) - 1
    unsafe state.pointee.free = pages[index].idleNext
    unsafe pages[index].idleNext = 0
    return index
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private func lease(_ token: UInt64) -> Int? {
    let leases = unsafe state.pointee.leases
    guard token != 0, leases.count > 0 else { return nil }
    let index = Int((token - 1) % UInt64(leases.count))
    return unsafe leases[index].token == token ? index : nil
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func pinFilePage(
    _ object: UInt64, offset: UInt64, validBytes: UInt64,
    pageSize: UInt64, write: Bool
  ) -> FilePageLease {
    let none = FilePageLease(token: 0, physical: 0)
    let pages = unsafe self.pages
    let leases = unsafe state.pointee.leases
    guard object != 0, pageSize == 4096 || pageSize == 16384, offset % pageSize == 0,
      validBytes > 0, validBytes <= pageSize,
      offset <= UInt64.max - (validBytes - 1), leases.count > 0,
      unsafe state.pointee.issued < UInt64.max / UInt64(leases.count) - 1,
      unsafe state.pointee.freeLease != 0 || state.pointee.freshLease < leases.count,
      unsafe state.pointee.store.mayFault(object: object, write: write)
    else { return none }
    let index: Int
    if let existing = find(object, offset) {
      guard unsafe pages[existing].size == pageSize, unsafe pages[existing].valid == validBytes,
        unsafe !pages[existing].writer, unsafe !write || pages[existing].references == 0
      else { return none }
      index = existing
    } else {
      guard let available = claim() else { return none }
      index = available
      guard let frame = unsafe state.pointee.store.acquireFrame(bytes: pageSize) else {
        vacate(index)
        return none
      }
      guard frame % pageSize == 0, frame <= .max - (pageSize - 1),
        unsafe state.pointee.store.load(object: object, offset: offset, valid: validBytes, into: frame)
      else {
        // Allocator owns frame validity; releaseFrame must scrub even after failed I/O.
        unsafe state.pointee.store.releaseFrame(frame, bytes: pageSize)
        vacate(index)
        return none
      }
      unsafe state.pointee.store.clear(frame: frame, from: validBytes, to: pageSize)
      unsafe pages[index].object = object
      unsafe pages[index].offset = offset
      unsafe pages[index].frame = frame
      unsafe pages[index].size = pageSize
      unsafe pages[index].valid = validBytes
      link(index)
    }
    let slot: Int
    if unsafe state.pointee.freeLease != 0 {
      slot = unsafe Int(state.pointee.freeLease) - 1
      unsafe state.pointee.freeLease = leases[slot].next
    } else {
      slot = unsafe state.pointee.freshLease
      unsafe state.pointee.freshLease += 1
    }
    // The slot is the token's remainder, so a release finds its lease
    // without a search and a token is never issued twice.
    unsafe state.pointee.issued += 1
    let token = unsafe state.pointee.issued * UInt64(leases.count) + UInt64(slot) + 1
    unsafe leases[slot].token = token
    unsafe leases[slot].page = index
    unsafe leases[slot].writable = write
    unsafe leases[slot].next = 0
    unsafe state.pointee.outstanding += 1
    unsafe pages[index].references += 1
    unsafe pages[index].writer = write
    settle(index)
    return unsafe FilePageLease(token: token, physical: pages[index].frame)
  }

  /// Atomically upgrade the sole read lease on a cached page to its exclusive
  /// writable lease. The token and frame stay unchanged, so the VM can gate a
  /// write fault without dropping the read lease before unmapping and TLB
  /// invalidation. Any other lease on the same cache page keeps the writer
  /// exclusion and fails the upgrade.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func upgradeFilePage(_ token: UInt64) -> FilePageLease {
    let none = FilePageLease(token: 0, physical: 0)
    let pages = unsafe self.pages
    let leases = unsafe state.pointee.leases
    guard let lease = lease(token) else { return none }
    let index = unsafe leases[lease].page
    guard unsafe !leases[lease].writable, unsafe pages[index].references == 1, unsafe !pages[index].writer,
      unsafe state.pointee.store.mayFault(object: pages[index].object, write: true)
    else { return none }
    unsafe leases[lease].writable = true
    unsafe pages[index].writer = true
    settle(index)
    return unsafe FilePageLease(token: token, physical: pages[index].frame)
  }

  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func unpinFilePage(_ token: UInt64, dirty: Bool) {
    let pages = unsafe self.pages
    let leases = unsafe state.pointee.leases
    guard let i = lease(token) else { return }
    let index = unsafe leases[i].page
    if unsafe leases[i].writable {
      unsafe pages[index].writer = false
      unsafe pages[index].dirty = pages[index].dirty || dirty
      // A writable PTE covers the entire last page, including bytes past EOF.
      unsafe state.pointee.store.clear(
        frame: pages[index].frame, from: pages[index].valid, to: pages[index].size)
    }
    unsafe pages[index].references -= 1
    unsafe leases[i] = FileLeaseRecord()
    unsafe leases[i].next = state.pointee.freeLease
    unsafe state.pointee.freeLease = UInt32(i + 1)
    unsafe state.pointee.outstanding -= 1
    settle(index)
  }

  /// Write the object's dirty pages back. False when one has a writer or
  /// could not be stored; that page and the ones not reached stay dirty.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func flush(object: UInt64) -> Bool {
    let pages = unsafe self.pages
    while let index = leader(of: object) {
      let page = unsafe pages[index]
      guard !page.writer,
        unsafe state.pointee.store.store(
          object: object, offset: page.offset, valid: page.valid, from: page.frame)
      else { return false }
      unsafe pages[index].dirty = false
      settle(index)
    }
    return true
  }

  /// Write every watched page a flush mode may write, using one stable
  /// writer as the ring sentinel when writers are present. `writeWriters`
  /// is true only after the caller proved every writable translation
  /// quiescent; false leaves writable leases and their bytes untouched.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  private mutating func flushWatched(object: UInt64, writeWriters: Bool) -> Bool {
    let pages = unsafe self.pages
    guard let writer = writerWatched(of: object) else {
      // No writable lease anchors the ring: every watched page leaves it as
      // its writeback succeeds, exactly as in the ordinary flush.
      while let index = leader(of: object) {
        let page = unsafe pages[index]
        guard
          unsafe state.pointee.store.store(
            object: object, offset: page.offset, valid: page.valid, from: page.frame)
        else { return false }
        unsafe pages[index].dirty = false
        settle(index)
      }
      return true
    }
    // Writers stay on the ring throughout the pass, so the first one is a
    // stable sentinel. Capture the next edge before storing the page: a
    // dirty-only current page may leave the ring in `settle`, but the next
    // page itself is still there until its own turn.
    var index = writer
    while true {
      let next = unsafe Int(pages[index].ringNext) - 1
      let page = unsafe pages[index]
      if writeWriters || !page.writer {
        guard
          unsafe state.pointee.store.store(
            object: object, offset: page.offset, valid: page.valid, from: page.frame)
        else { return false }
        unsafe pages[index].dirty = false
      }
      settle(index)
      if next == writer { return true }
      index = next
    }
  }

  /// Write the object's dirty or writably leased pages back after the memory
  /// manager has withdrawn write access from every translation of those
  /// leases and completed the required TLB invalidation. A writable lease is
  /// writeback evidence in itself: the pager is not told whether the frame
  /// changed until the lease is released, so every such page is stored
  /// conservatively. The lease remains writable ownership of the cache frame;
  /// this operation changes only its translations' relationship to the bytes,
  /// never the lease token or frame. False when a page cannot be stored; that
  /// page and the ones not reached stay dirty or watched for writeback.
  ///
  /// The caller's write-protection proof is part of the contract. Calling
  /// this while a writable translation can still change a frame would race
  /// the store; calling it without external serialization against new
  /// writable publication would make that proof meaningless.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func flushWriteProtected(object: UInt64) -> Bool {
    flushWatched(object: object, writeWriters: true)
  }

  /// Write every dirty page that has no writable lease, leaving writable
  /// leases and their frames untouched. This is the release-path form of
  /// writeback: a writer owned by a surviving backing reference is deferred
  /// work, not evidence that the version cannot be written back. False only
  /// when a page that was safe to store could not be stored.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func flushDeferringWriters(object: UInt64) -> Bool {
    flushWatched(object: object, writeWriters: false)
  }

  /// Give up the dirty pages of an object whose backing is gone for good (a
  /// file version nothing can write back any more), so they do not hold
  /// cache slots for ever. A page somebody still holds stays; false then.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func abandon(object: UInt64) -> Bool {
    let pages = unsafe self.pages
    guard var index = leader(of: object) else { return true }
    // One turn of the ring: a page is dropped or, held, stays where it is;
    // the walk ends at the first page that stayed.
    var stop = -1
    while true {
      let next = unsafe Int(pages[index].ringNext) - 1
      if unsafe pages[index].references == 0 { drop(index) } else if stop < 0 { stop = index }
      if next == index || next == stop { break }
      index = next
    }
    return stop < 0
  }

  /// VM must unmap and synchronize CPU TLBs before dropping its final lease.
  /// A failed writeback or an outstanding lease keeps the slab alive.
  // Invariant: pager slabs are pinned and live; indexes are checked or cache links, and frames stay mapped.
  public mutating func shutdown() -> Bool {
    let pages = unsafe self.pages
    guard unsafe state.pointee.outstanding == 0 else { return false }
    let freshPages = unsafe state.pointee.fresh
    for index in 0..<freshPages where unsafe pages[index].object != 0 {
      if unsafe pages[index].dirty {
        let page = unsafe pages[index]
        guard
          unsafe state.pointee.store.store(
            object: page.object, offset: page.offset, valid: page.valid, from: page.frame)
        else { return false }
        unsafe pages[index].dirty = false
      }
      drop(index)
    }
    return true
  }
}
