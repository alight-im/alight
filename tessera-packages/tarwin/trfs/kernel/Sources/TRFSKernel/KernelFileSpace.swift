import Synchronization
import TRFS
import TarwinFsWire
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSync

/// The payload of one Node, File or Watch object. The capability fields are
/// written before the object is published and never change; the rest is the
/// space's, under its gate.
public struct FileObjectRecord: ~Copyable {
  var next = -1
  var chain = -1
  var koid: UInt64 = 0
  var volume: UInt64 = 0
  var mount: UInt64 = 0
  var object: UInt64 = 0
  var rights: UInt64 = 0
  var mode: UInt64 = 0
  var mask: UInt32 = 0
  // File: the lock table it has used. Watch: its queue, its place in the
  // chain of watches on one node and in the chain of recursive watches.
  var locks = -1
  var queue = -1
  var watchNext = -1
  var recursiveNext = -1
  var recursivePrevious = -1
  public init() {}
}

/// The byte-range locks of one underlying file while any File object holds
/// or awaits one.
public struct FileLockSlot {
  var next = -1
  var chain = -1
  var volume: UInt64 = 0
  var object: UInt64 = 0
  var users = 0
  var table: TrfsFileLockTable? = nil
  public init() {}
}

/// A `File.lock` that is waiting: its ticket in the file's lock table and
/// the completion it owes.
public struct FileLockPending: ~Copyable {
  var ticket: UInt64 = 0
  var owner: UInt64 = 0
  var reservation: IoReservation? = nil
  public init() {}
}

/// The event queue of one Watch object.
public struct FileWatchSlot: ~Copyable {
  var next = -1
  var reading = false
  var watch: TrfsWatch? = nil
  public init() {}
}

/// What an object names, copied out while the object is pinned.
public struct FileObjectView {
  public let slot: Int
  public let koid: UInt64
  public let volume: UInt64
  public let mount: UInt64
  public let object: UInt64
  public let rights: UInt64
  public let mode: UInt64
  var node: TrfsNodeCapability {
    TrfsNodeCapability(volume: volume, mount: mount, object: object, rights: rights)
  }
  var file: TrfsFileCapability {
    TrfsFileCapability(volume: volume, mount: mount, object: object, rights: rights, mode: mode)
  }
}

public enum FileLockStart { case acquired, waiting, full, invalid }
/// The bytes of `.bytes` are the watch's staging area: valid until
/// `finishDrain`, which the caller of `drain` owes.
@safe
public enum FileWatchDrain {
  case busy, empty, overrun
  case bytes(UnsafeRawBufferPointer)
}

/// The kernel's owner of every Node, File and Watch object (Tarwin §20.4):
/// their headers and payloads, the byte-range locks File objects hold, and
/// the event queues Watch objects read. All storage is the caller's, pinned
/// for as long as the space exists; nothing here allocates.
///
/// An object is created with one reference owned by its creator, published
/// by installing its handle, and destroyed when the last reference goes: the
/// kernel's `CallMachine.destroy` routes a header of these three types to
/// `destroy`. A destroyed object's slot is reused only after every reader of
/// the object space's epoch has left (`reclaim`).
@safe
public struct KernelFileSpace: ~Copyable, @unchecked Sendable {
  public static var nodeMaximumRights: UInt64 {
    @_semantics("tarwin.context.any") get { TrfsRights.namespaceMask }
  }
  public static var watchRights: UInt64 {
    @_semantics("tarwin.context.any") get {
      TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.read | TarwinRights.wait
        | TarwinRights.inspect
    }
  }

  public let objects: UnsafePointer<KernelObjectSpace>
  private let koids: UnsafePointer<KoidSource>
  private let resources: UnsafePointer<ResourceDirectory>

  private let records: FileSlab<FileObjectRecord>
  private let headers: FileSlab<ObjectHeader>
  private let index: FileSlab<Int>
  private let lockSlots: FileSlab<FileLockSlot>
  private let lockIndex: FileSlab<Int>
  private let pending: FileSlab<FileLockPending>
  private let watchSlots: FileSlab<FileWatchSlot>
  private let watchIndex: FileSlab<Int>
  private let watchBytes: FileSlab<UInt8>
  /// Waiters one file's lock table holds, and bytes one watch queues.
  public let waitersPerFile: Int
  public let watchQueueBytes: Int

  private let gate = KernelSpinLock()
  // All under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let retiredTail = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTail = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  private let waiting = Atomic<Int>(0)
  private let graceCount = Atomic<Int>(0)
  private let freeLocks = Atomic<Int>(-1)
  private let freeWatches = Atomic<Int>(-1)
  private let recursiveHead = Atomic<Int>(-1)
  private let cookie = Atomic<UInt16>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)
  private let recursive = Atomic<Int>(0)

  /// Every buffer is pinned kernel storage that outlives the space and is
  /// reached only through it. `objectIndex`, `lockIndex` and `watchIndex`
  /// have power-of-two counts. Each lock slot gets an equal share of
  /// `lockSegments`, `lockWaiters` and `lockPending` (the last two of equal
  /// count); each watch slot gets an equal share of `watchBytes`, half of it
  /// queue and half the staging area of a read.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside a count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>,
    objectRecords: UnsafeMutableBufferPointer<FileObjectRecord>,
    objectHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    objectIndex: UnsafeMutableBufferPointer<Int>,
    lockSlots: UnsafeMutableBufferPointer<FileLockSlot>,
    lockIndex: UnsafeMutableBufferPointer<Int>,
    lockSegments: UnsafeMutableBufferPointer<TrfsLockSegment>,
    lockWaiters: UnsafeMutableBufferPointer<TrfsLockWaiter>,
    lockPending: UnsafeMutableBufferPointer<FileLockPending>,
    watchSlots: UnsafeMutableBufferPointer<FileWatchSlot>,
    watchIndex: UnsafeMutableBufferPointer<Int>,
    watchBytes: UnsafeMutableBufferPointer<UInt8>
  ) {
    guard let records = unsafe FileSlab(objectRecords),
      let headers = FileSlab(objectHeaders), let index = FileSlab(objectIndex),
      let locks = unsafe FileSlab(lockSlots), let lockBuckets = unsafe FileSlab(lockIndex),
      let pending = unsafe FileSlab(lockPending), let watches = unsafe FileSlab(watchSlots),
      let watchBuckets = unsafe FileSlab(watchIndex), let bytes = unsafe FileSlab(watchBytes),
      let segmentBase = unsafe lockSegments.baseAddress,
      let waiterBase = unsafe lockWaiters.baseAddress,
      headers.count == records.count, index.count & (index.count - 1) == 0,
      lockBuckets.count & (lockBuckets.count - 1) == 0,
      watchBuckets.count & (watchBuckets.count - 1) == 0,
      lockSegments.count >= locks.count, lockSegments.count % locks.count == 0,
      lockWaiters.count >= locks.count, lockWaiters.count % locks.count == 0,
      pending.count == lockWaiters.count,
      bytes.count % (watches.count * 2) == 0, bytes.count / (watches.count * 2) >= 64
    else { return nil }
    unsafe self.objects = objects
    unsafe self.koids = koids
    unsafe self.resources = resources
    self.records = records
    self.headers = headers
    self.index = index
    self.lockSlots = locks
    self.lockIndex = lockBuckets
    self.pending = pending
    self.watchSlots = watches
    self.watchIndex = watchBuckets
    self.watchBytes = bytes
    waitersPerFile = lockWaiters.count / locks.count
    watchQueueBytes = bytes.count / (watches.count * 2)
    let segmentsPerFile = lockSegments.count / locks.count
    for slot in 0..<records.count {
      records.initialize(slot, to: FileObjectRecord())
      records[slot].next = slot + 1 < records.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
    for bucket in 0..<lockBuckets.count { lockBuckets.initialize(bucket, to: -1) }
    for bucket in 0..<watchBuckets.count { watchBuckets.initialize(bucket, to: -1) }
    for item in 0..<pending.count { pending.initialize(item, to: FileLockPending()) }
    for item in 0..<lockSegments.count {
      unsafe (segmentBase + item).initialize(to: TrfsLockSegment())
    }
    for item in 0..<lockWaiters.count {
      unsafe (waiterBase + item).initialize(to: TrfsLockWaiter())
    }
    for slot in 0..<locks.count {
      var made = FileLockSlot()
      made.next = slot + 1 < locks.count ? slot + 1 : -1
      unsafe made.table = TrfsFileLockTable(
        segments: UnsafeMutableBufferPointer(
          start: segmentBase + slot * segmentsPerFile, count: segmentsPerFile),
        waiters: UnsafeMutableBufferPointer(
          start: waiterBase + slot * waitersPerFile, count: waitersPerFile))
      locks.initialize(slot, to: made)
    }
    freeLocks.store(0, ordering: .relaxed)
    for slot in 0..<watches.count {
      watches.initialize(slot, to: FileWatchSlot())
      watches[slot].next = slot + 1 < watches.count ? slot + 1 : -1
    }
    freeWatches.store(0, ordering: .relaxed)
  }

  public var liveCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }
  public var retiredCount: Int {
    @_semantics("tarwin.context.any") get { retired.load(ordering: .acquiring) }
  }
  /// Recursive watches alive: a change need look for a directory's ancestors
  /// only when this is not zero.
  public var recursiveCount: Int {
    @_semantics("tarwin.context.any") get { recursive.load(ordering: .acquiring) }
  }

  /// Whether `resource` is the registered `Namespace` resource (Tarwin
  /// §10.2), the authority to mint a Node for a mounted volume. The caller
  /// holds a reference to the header.
  // Invariant: `resources` is the pinned directory the initializer was
  // promised; the header is alive by the caller's reference.
  @_semantics("tarwin.context.any")
  public func authorizesNamespace(_ resource: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe resources.pointee.authorizes(resource.pointee, kind: .namespace)
  }

  // MARK: Hashing. Callers hold the gate.

  @_semantics("tarwin.context.any")
  private func mix(_ a: UInt64, _ b: UInt64, _ count: Int) -> Int {
    let word = (a &* 0x9e37_79b9_7f4a_7c15) ^ (b &* 0xc2b2_ae3d_27d4_eb4f)
    return Int(truncatingIfNeeded: (word ^ (word >> 29)) &* 0x9e37_79b9_7f4a_7c15 >> 32)
      & (count - 1)
  }

  @_semantics("tarwin.context.any")
  private func unlinkObject(_ slot: Int) {
    let bucket = mix(records[slot].koid, 0, index.count)
    var at = index[bucket]
    if at == slot {
      index[bucket] = records[slot].chain
    } else {
      while at != -1 {
        let next = records[at].chain
        if next == slot {
          records[at].chain = records[slot].chain
          break
        }
        at = next
      }
    }
    records[slot].chain = -1
    records[slot].koid = 0
  }

  @_semantics("tarwin.context.any")
  private func find(_ koid: UInt64) -> Int {
    var at = index[mix(koid, 0, index.count)]
    while at != -1, records[at].koid != koid { at = records[at].chain }
    return at
  }

  // MARK: Objects

  /// Create a Node, File or Watch object charged to `ownerJob`, or nil when
  /// no slot is free (the caller may `reclaim` and try again) or no koid is
  /// left. The creator owns one reference, released by `publish`.
  // Invariant: The slot was taken from the free chain, so its header and
  // record are this caller's alone until the slot is indexed.
  @_semantics("tarwin.context.any")
  public func create(
    kind: UInt32, ownerJob: UInt64, volume: UInt64, mount: UInt64, object: UInt64, rights: UInt64,
    mode: UInt64 = 0, mask: UInt32 = 0, queue: Int = -1
  ) -> Int? {
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: kind, maximumRights: rights)
    else { return nil }
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else {
      gate.unlock()
      return nil
    }
    freeHead.store(records[slot].next, ordering: .relaxed)
    let koid = header.koid
    headers.initialize(slot, to: header)
    records[slot].next = -1
    records[slot].koid = koid
    records[slot].volume = volume
    records[slot].mount = mount
    records[slot].object = object
    records[slot].rights = rights
    records[slot].mode = mode
    records[slot].mask = mask
    records[slot].locks = -1
    records[slot].queue = queue
    records[slot].watchNext = -1
    records[slot].recursiveNext = -1
    records[slot].recursivePrevious = -1
    let bucket = mix(koid, 0, index.count)
    records[slot].chain = index[bucket]
    index[bucket] = slot
    if queue != -1 {
      let chain = mix(volume, object, watchIndex.count)
      records[slot].watchNext = watchIndex[chain]
      watchIndex[chain] = slot
      if mask & TrfsWatchMask.recursive != 0 {
        let head = recursiveHead.load(ordering: .relaxed)
        records[slot].recursiveNext = head
        if head != -1 { records[head].recursivePrevious = slot }
        recursiveHead.store(slot, ordering: .relaxed)
        recursive.wrappingAdd(1, ordering: .relaxed)
      }
    }
    gate.unlock()
    live.wrappingAdd(1, ordering: .relaxed)
    return slot
  }

  /// The header of a slot `create` returned.
  // Invariant: `slot` came from `create`; the address stays inside the slab.
  @_semantics("tarwin.context.any")
  public func header(of slot: Int) -> UnsafePointer<ObjectHeader> {
    unsafe UnsafePointer(headers.address(slot))
  }

  /// Release the creator's reference once the handle is installed, or to
  /// discard an object whose handle could not be.
  // Invariant: As for `header(of:)`.
  @_semantics("tarwin.context.any")
  public func publish(_ slot: Int, retire: (UnsafePointer<ObjectHeader>) -> Void) {
    if headers[slot].release() == .destroy { unsafe retire(UnsafePointer(headers.address(slot))) }
  }

  /// What the object behind `header` names, or nil when the header is not
  /// one of this space's. The caller holds a reference to the header or
  /// reads inside the object space's epoch.
  // Invariant: The header's address is only compared with the slab; the
  // record read is the slot it lies in.
  @_semantics("tarwin.context.any")
  public func view(_ header: UnsafePointer<ObjectHeader>) -> FileObjectView? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    return FileObjectView(
      slot: slot, koid: records[slot].koid, volume: records[slot].volume,
      mount: records[slot].mount, object: records[slot].object, rights: records[slot].rights,
      mode: records[slot].mode)
  }

  /// The last reference to `header` has gone (the `CallMachine.destroy`
  /// hook). False when the header is not one of this space's. A File's locks
  /// are released and the locks that were waiting behind them are granted;
  /// `finish` posts the completion of each waiter that ends, with its error
  /// code. A Watch's queue is freed.
  // Invariant: The header is the one whose last reference was just
  // released, so nothing else reaches its slot but the epoch's readers,
  // which the retirement waits for.
  @_semantics("tarwin.context.any")
  public func destroy(
    _ header: UnsafePointer<ObjectHeader>, finish: (consuming IoReservation, UInt32) -> Void
  ) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    let koid = records[slot].koid
    let locks = records[slot].locks
    if locks != -1 {
      records[slot].locks = -1
      lockSlots[locks].table?.close(file: koid)
      settleLocks(locks, finish)
      dropLockUser(locks)
    }
    let queue = records[slot].queue
    if queue != -1 {
      records[slot].queue = -1
      let bucket = mix(records[slot].volume, records[slot].object, watchIndex.count)
      var at = watchIndex[bucket]
      if at == slot {
        watchIndex[bucket] = records[slot].watchNext
      } else {
        while at != -1 {
          let next = records[at].watchNext
          if next == slot {
            records[at].watchNext = records[slot].watchNext
            break
          }
          at = next
        }
      }
      if records[slot].mask & TrfsWatchMask.recursive != 0 {
        let next = records[slot].recursiveNext, previous = records[slot].recursivePrevious
        if previous == -1 {
          recursiveHead.store(next, ordering: .relaxed)
        } else {
          records[previous].recursiveNext = next
        }
        if next != -1 { records[next].recursivePrevious = previous }
        recursive.wrappingSubtract(1, ordering: .relaxed)
      }
      freeWatch(queue)
    }
    unlinkObject(slot)
    records[slot].next = -1
    let tail = retiredTail.load(ordering: .relaxed)
    if tail == -1 {
      retiredHead.store(slot, ordering: .relaxed)
    } else {
      records[tail].next = slot
    }
    retiredTail.store(slot, ordering: .relaxed)
    waiting.wrappingAdd(1, ordering: .relaxed)
    gate.unlock()
    retired.wrappingAdd(1, ordering: .relaxed)
    live.wrappingSubtract(1, ordering: .relaxed)
    return true
  }

  /// Advance reclamation: free the slots whose grace period has ended and
  /// start one for the slots destroyed since. Returns the slots freed. Call
  /// it from the kernel's periodic work and when `create` finds no slot.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var freed = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      records[graceTail.load(ordering: .relaxed)].next = freeHead.load(ordering: .relaxed)
      freeHead.store(graceHead.load(ordering: .relaxed), ordering: .relaxed)
      graceHead.store(-1, ordering: .relaxed)
      graceTail.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
      freed = graceCount.load(ordering: .relaxed)
      graceCount.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0,
      retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      graceTail.store(retiredTail.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      retiredTail.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
      graceCount.store(waiting.load(ordering: .relaxed), ordering: .relaxed)
      waiting.store(0, ordering: .relaxed)
    }
    gate.unlock()
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }

  // MARK: Byte-range locks. Private functions run under the gate.

  @_semantics("tarwin.context.any")
  private func lockSlot(volume: UInt64, object: UInt64, make: Bool) -> Int {
    let bucket = mix(volume, object, lockIndex.count)
    var at = lockIndex[bucket]
    while at != -1, lockSlots[at].volume != volume || lockSlots[at].object != object {
      at = lockSlots[at].chain
    }
    if at != -1 || !make { return at }
    at = freeLocks.load(ordering: .relaxed)
    guard at != -1 else { return -1 }
    freeLocks.store(lockSlots[at].next, ordering: .relaxed)
    lockSlots[at].volume = volume
    lockSlots[at].object = object
    lockSlots[at].users = 0
    lockSlots[at].chain = lockIndex[bucket]
    lockIndex[bucket] = at
    return at
  }

  @_semantics("tarwin.context.any")
  private func dropLockUser(_ slot: Int) {
    lockSlots[slot].users -= 1
    guard lockSlots[slot].users == 0 else { return }
    let bucket = mix(lockSlots[slot].volume, lockSlots[slot].object, lockIndex.count)
    var at = lockIndex[bucket]
    if at == slot {
      lockIndex[bucket] = lockSlots[slot].chain
    } else {
      while at != -1 {
        let next = lockSlots[at].chain
        if next == slot {
          lockSlots[at].chain = lockSlots[slot].chain
          break
        }
        at = next
      }
    }
    lockSlots[slot].chain = -1
    lockSlots[slot].volume = 0
    lockSlots[slot].object = 0
    lockSlots[slot].next = freeLocks.load(ordering: .relaxed)
    freeLocks.store(slot, ordering: .relaxed)
  }

  /// Complete every waiter of one file's table that a release granted or a
  /// close removed.
  @_semantics("tarwin.context.any")
  private func settleLocks(_ slot: Int, _ finish: (consuming IoReservation, UInt32) -> Void) {
    for item in slot * waitersPerFile..<(slot + 1) * waitersPerFile {
      let ticket = pending[item].ticket
      guard ticket != 0 else { continue }
      let code: UInt32
      switch lockSlots[slot].table?.poll(ticket) {
      case .waiting?: continue
      case .acquired?: code = 0
      case .invalid?, nil: code = 26
      }
      pending[item].ticket = 0
      pending[item].owner = 0
      if let reservation = pending[item].reservation.take() { finish(reservation, code) }
    }
  }

  /// `File.lock` by the File object `file`. `.waiting` keeps `reservation`
  /// until the lock is granted, the File is destroyed or the operation is
  /// cancelled; every other outcome hands it back for the caller to finish.
  @_semantics("tarwin.context.any")
  public func lock(
    _ file: FileObjectView, offset: UInt64, length: UInt64, mode: TrfsFileLockMode,
    reservation: inout IoReservation?
  ) -> FileLockStart {
    gate.lock()
    defer { gate.unlock() }
    guard records[file.slot].koid == file.koid else { return .invalid }
    var slot = records[file.slot].locks
    if slot == -1 {
      slot = lockSlot(volume: file.volume, object: file.object, make: true)
      guard slot != -1 else { return .full }
      lockSlots[slot].users += 1
      records[file.slot].locks = slot
    }
    switch lockSlots[slot].table?.lock(
      file: file.koid, offset: offset, length: length, mode: mode)
    {
    case .acquired?: return .acquired
    case .invalid?, nil: return .invalid
    case .full?: return .full
    case .waiting(let ticket)?:
      for item in slot * waitersPerFile..<(slot + 1) * waitersPerFile
      where pending[item].ticket == 0 {
        pending[item].ticket = ticket
        pending[item].owner = file.koid
        pending[item].reservation = reservation.take()
        return .waiting
      }
      // The table took a waiter the space has no place for: its capacity and
      // the pending slab's are equal, so this is unreachable; undo it.
      _ = lockSlots[slot].table?.cancel(ticket)
      return .full
    }
  }

  /// `File.unlock`: false when the range is malformed or splitting it needs
  /// more segments than the file's table has.
  @_semantics("tarwin.context.any")
  public func unlock(
    _ file: FileObjectView, offset: UInt64, length: UInt64,
    finish: (consuming IoReservation, UInt32) -> Void
  ) -> TrfsLockUnlock {
    gate.lock()
    defer { gate.unlock() }
    guard records[file.slot].koid == file.koid else { return .invalid }
    let slot = records[file.slot].locks
    // A File that never locked holds nothing: releasing is a no-op.
    guard slot != -1 else { return offset > UInt64.max - length ? .invalid : .ok }
    let result = lockSlots[slot].table?.unlock(file: file.koid, offset: offset, length: length)
    if result == .ok { settleLocks(slot, finish) }
    return result ?? .invalid
  }

  /// Cancel a waiting `File.lock` of the object `source` whose completion is
  /// `operation` on `port` (`Port.cancel`). False when no such lock waits.
  /// The completion carries `Cancelled`, or success when the lock had been
  /// granted first.
  @_semantics("tarwin.context.any")
  public func cancelLock(
    source: UInt64, port: UInt64, operation: PortOperation,
    finish: (consuming IoReservation, UInt32) -> Void
  ) -> Bool {
    gate.lock()
    defer { gate.unlock() }
    let object = find(source)
    guard object != -1 else { return false }
    let slot = records[object].locks
    guard slot != -1 else { return false }
    for item in slot * waitersPerFile..<(slot + 1) * waitersPerFile
    where pending[item].owner == source && pending[item].ticket != 0 {
      guard let reservation = pending[item].reservation.take() else { continue }
      guard reservation.matches(port: port, operation: operation) else {
        pending[item].reservation = consume reservation
        continue
      }
      let ticket = pending[item].ticket
      pending[item].ticket = 0
      pending[item].owner = 0
      if lockSlots[slot].table?.cancel(ticket) == true {
        finish(reservation, 26)
      } else {
        _ = lockSlots[slot].table?.poll(ticket)
        finish(reservation, 0)
      }
      return true
    }
    return false
  }

  // MARK: Watches

  @_semantics("tarwin.context.any")
  private func freeWatch(_ queue: Int) {
    watchSlots[queue].watch = nil
    watchSlots[queue].reading = false
    watchSlots[queue].next = freeWatches.load(ordering: .relaxed)
    freeWatches.store(queue, ordering: .relaxed)
  }

  /// Take a watch queue, or -1 when none is free. The caller either gives it
  /// to a Watch object (`armWatch` then `create`) or returns it.
  @_semantics("tarwin.context.any")
  public func takeWatch() -> Int {
    gate.lock()
    defer { gate.unlock() }
    let queue = freeWatches.load(ordering: .relaxed)
    if queue != -1 { freeWatches.store(watchSlots[queue].next, ordering: .relaxed) }
    return queue
  }

  @_semantics("tarwin.context.any")
  public func returnWatch(_ queue: Int) {
    gate.lock()
    freeWatch(queue)
    gate.unlock()
  }

  /// The bytes a taken queue stores its events in.
  // Invariant: `queue` came from `takeWatch`, so the range is inside the slab.
  @_semantics("tarwin.context.any")
  public func watchStorage(_ queue: Int) -> UnsafeMutableBufferPointer<UInt8> {
    unsafe UnsafeMutableBufferPointer(
      start: watchBytes.address(queue * watchQueueBytes * 2), count: watchQueueBytes)
  }

  @_semantics("tarwin.context.any")
  public func armWatch(_ queue: Int, _ watch: consuming TrfsWatch) {
    gate.lock()
    watchSlots[queue].watch = consume watch
    gate.unlock()
  }

  @_semantics("tarwin.context.any")
  private func raise(_ slot: Int, _ queue: Int, _ notify: (UnsafePointer<ObjectHeader>) -> Void) {
    guard let watch = watchSlots[queue].watch.take() else { return }
    let set = (watch.readable ? TarwinSignal.readable : 0)
      | (watch.overrun ? TarwinSignal.overrun : 0)
    let clear = (TarwinSignal.readable | TarwinSignal.overrun) & ~set
    watchSlots[queue].watch = consume watch
    let before = headers[slot].signals
    guard headers[slot].updateSignals(clear: clear, set: set) != before else { return }
    unsafe notify(UnsafePointer(headers.address(slot)))
  }

  /// A new rename cookie: never zero.
  @_semantics("tarwin.context.any")
  public func renameCookie() -> UInt16 {
    gate.lock()
    defer { gate.unlock() }
    var next = cookie.load(ordering: .relaxed) &+ 1
    if next == 0 { next = 1 }
    cookie.store(next, ordering: .relaxed)
    return next
  }

  /// Deliver one event to the watches on the node `object` of a mount: to
  /// all of them, or with `recursiveOnly` to those that watch the subtree.
  /// `notify` is called for each Watch whose signals changed.
  @_semantics("tarwin.context.any")
  public func post(
    volume: UInt64, mount: UInt64, object: UInt64, event: UInt32, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>, recursiveOnly: Bool,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    gate.lock()
    defer { gate.unlock() }
    var at = watchIndex[mix(volume, object, watchIndex.count)]
    while at != -1 {
      let slot = at
      at = records[slot].watchNext
      guard records[slot].volume == volume, records[slot].object == object,
        records[slot].mount == mount,
        !recursiveOnly || records[slot].mask & TrfsWatchMask.recursive != 0
      else { continue }
      let queue = records[slot].queue
      guard queue != -1, var watch = watchSlots[queue].watch.take() else { continue }
      unsafe watch.post(event: event, node: node, cookie: cookie, name: name)
      watchSlots[queue].watch = consume watch
      unsafe raise(slot, queue, notify)
    }
  }

  /// A change could not be routed to the watches above it: every recursive
  /// watch of the mount reports an overrun, and its consumer rescans. The
  /// object the exact event concerned may be excluded: its recursive watches
  /// already have that fact, while watches of every other directory cannot
  /// learn whether it was their descendant.
  @_semantics("tarwin.context.any")
  public func overflowRecursive(
    volume: UInt64, mount: UInt64, except object: UInt64? = nil,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    gate.lock()
    defer { gate.unlock() }
    var at = recursiveHead.load(ordering: .relaxed)
    while at != -1 {
      let slot = at
      at = records[slot].recursiveNext
      let queue = records[slot].queue
      guard records[slot].volume == volume, records[slot].mount == mount, queue != -1,
        records[slot].object != object, var watch = watchSlots[queue].watch.take()
      else { continue }
      watch.overflow()
      watchSlots[queue].watch = consume watch
      unsafe raise(slot, queue, notify)
    }
  }

  /// A server-originated event (ST-078): the direct watches of `object`
  /// receive exactly the fact the server reported. Recursive watches cannot
  /// be walked without a parent chain, so they rescan instead.
  @_semantics("tarwin.context.any")
  public func postServerEvent(
    volume: UInt64, mount: UInt64, object: UInt64, event: UInt32, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    unsafe post(
      volume: volume, mount: mount, object: object, event: event, node: node, cookie: cookie,
      name: name, recursiveOnly: false, notify: notify)
    guard recursiveCount != 0 else { return }
    unsafe overflowRecursive(volume: volume, mount: mount, except: object, notify: notify)
  }

  /// A server lost events of one mount. Every Watch of the mount, direct or
  /// recursive, must rescan: there is no remaining evidence about which
  /// object each lost event concerned. This exceptional path scans the fixed
  /// object slots; it never scans event history.
  @_semantics("tarwin.context.any")
  public func overflow(
    volume: UInt64, mount: UInt64, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    gate.lock()
    defer { gate.unlock() }
    for slot in 0..<records.count {
      let queue = records[slot].queue
      guard queue != -1, records[slot].volume == volume, records[slot].mount == mount,
        var watch = watchSlots[queue].watch.take()
      else { continue }
      watch.overflow()
      watchSlots[queue].watch = consume watch
      unsafe raise(slot, queue, notify)
    }
  }

  /// Begin `Watch.read`: move whole events, at most `limit` bytes of them,
  /// into the watch's staging area, which is the caller's until
  /// `finishDrain`. The caller holds a reference to the Watch.
  // Invariant: The staging range is the second half of the queue's share of
  // the slab.
  @_semantics("tarwin.context.any")
  public func drain(
    _ watch: FileObjectView, limit: Int, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> FileWatchDrain {
    gate.lock()
    defer { gate.unlock() }
    let queue = records[watch.slot].queue
    guard queue != -1, !watchSlots[queue].reading, var events = watchSlots[queue].watch.take()
    else { return .busy }
    let staging = unsafe UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(
        watchBytes.address(queue * watchQueueBytes * 2 + watchQueueBytes)),
      count: min(limit, watchQueueBytes))
    let read = unsafe events.read(into: staging)
    watchSlots[queue].watch = consume events
    unsafe raise(watch.slot, queue, notify)
    switch read {
    case .empty: return .empty
    case .overrun: return .overrun
    case .bytes(let count):
      watchSlots[queue].reading = true
      return unsafe .bytes(UnsafeRawBufferPointer(rebasing: staging[0..<count]))
    }
  }

  /// End a `Watch.read` that `drain` answered with bytes. Events that did
  /// not reach the reader are lost, so the watch reports an overrun.
  @_semantics("tarwin.context.any")
  public func finishDrain(
    _ watch: FileObjectView, delivered: Bool, notify: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    gate.lock()
    defer { gate.unlock() }
    let queue = records[watch.slot].queue
    guard queue != -1 else { return }
    watchSlots[queue].reading = false
    guard !delivered, var events = watchSlots[queue].watch.take() else { return }
    events.overflow()
    watchSlots[queue].watch = consume events
    unsafe raise(watch.slot, queue, notify)
  }
}
