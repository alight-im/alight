import Synchronization
import TRFS
import TarwinSync

/// One version of one file as memory: the contents a mapping was made of.
public struct FileMemoryRecord {
  var id: UInt64 = 0
  var volume: UInt64 = 0
  var mount: UInt64 = 0
  var object: UInt64 = 0
  var size: UInt64 = 0
  var root: TrfsSnapshot? = nil
  /// The server-volume outside-change generation this version belongs to.
  /// TRFS snapshots and server volumes with no overflow evidence use zero.
  var coherenceEpoch: UInt64 = 0
  var references = 0
  var current = false
  var writable = false
  // The records of one index bucket; the free records, or the unreferenced
  // ones oldest first.
  var chain = -1
  var next = -1
  var previous = -1
  public init() {}
}

/// What an acquisition answers: the identity the pager knows the version by
/// and its size in bytes, neither of which ever changes.
public struct FileMemory: Equatable {
  public let id: UInt64
  public let size: UInt64
}

/// What the pager's store needs to read or write a version. `root` is the
/// snapshot a version of a TRFS file reads; a version of a file on a
/// file-system server's volume has none, and reads the server.
public struct FileMemoryVersion {
  public let volume, mount, object, size: UInt64
  public let root: TrfsSnapshot?
  public let writable: Bool
}

/// The file memory of mounted volumes (Tarwin section 20.3): which version
/// of which file stands behind each file memory object, so that the pages
/// the TRFS pager caches are the pages mappings see.
///
/// A version is the contents of one file as one snapshot of its volume has
/// them, at the size it had. A file-system server's volume (section 20.5)
/// has no snapshots: a version of one of its files is the file between two
/// changes the kernel or an exactly reported server event made to it, at the
/// size the server gave. A server overflow is not exact evidence: it crosses
/// the mount's coherence generation, so versions already acquired keep their
/// snapshot-like meaning for existing mappings but are never shared with a
/// new one. Every mapping of a file made while no file
/// call or reported outside change changed it shares one version, and so one
/// set of cached pages; the
/// version stays, with its pages, after the last mapping went, until the
/// file changes or the table needs the record. A file call that changes the
/// file ends the version for new mappings: they get a new one, with a new
/// identity, and the mappings that exist keep the contents they were made
/// of. An identity is never given to two versions.
///
/// All storage is the caller's, pinned for as long as the table exists. The
/// gate is a leaf lock: it is taken under a mount, under the pager's lock,
/// or under neither, and nothing is called while it is held.
@safe
public struct KernelFileMemory: ~Copyable, @unchecked Sendable {
  private let records: FileSlab<FileMemoryRecord>
  private let index: FileSlab<Int>
  private let gate = KernelSpinLock()
  // All under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let idleHead = Atomic<Int>(-1)
  private let idleTail = Atomic<Int>(-1)
  private let issued = Atomic<UInt64>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let written = Atomic<Int>(0)

  /// Both buffers are pinned kernel storage that outlives the table and is
  /// reached only through it. `index` has a power-of-two count.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside a count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    records: UnsafeMutableBufferPointer<FileMemoryRecord>, index: UnsafeMutableBufferPointer<Int>
  ) {
    guard let records = unsafe FileSlab(records), let index = unsafe FileSlab(index),
      index.count & (index.count - 1) == 0
    else { return nil }
    self.records = records
    self.index = index
    for slot in 0..<records.count {
      records.initialize(slot, to: FileMemoryRecord())
      records[slot].next = slot + 1 < records.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
  }

  /// Versions the table holds, mapped or kept for their cached pages.
  public var liveCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }

  // MARK: Parts. Callers hold the gate.

  @_semantics("tarwin.context.any")
  private func bucket(_ volume: UInt64, _ object: UInt64) -> Int {
    let word = (volume &* 0x9e37_79b9_7f4a_7c15) ^ (object &* 0xc2b2_ae3d_27d4_eb4f)
    return Int(truncatingIfNeeded: (word ^ (word >> 29)) &* 0x9e37_79b9_7f4a_7c15 >> 32)
      & (index.count - 1)
  }

  @_semantics("tarwin.context.any")
  private func names(_ slot: Int, _ volume: UInt64, _ mount: UInt64, _ object: UInt64) -> Bool {
    records[slot].object == object && records[slot].volume == volume
      && records[slot].mount == mount
  }

  /// The slot a live identity names.
  @_semantics("tarwin.context.any")
  private func slot(of id: UInt64) -> Int? {
    guard id != 0 else { return nil }
    let slot = Int((id - 1) % UInt64(records.count))
    return records[slot].id == id ? slot : nil
  }

  @_semantics("tarwin.context.any")
  private func rest(_ slot: Int) {
    let tail = idleTail.load(ordering: .relaxed)
    records[slot].previous = tail
    records[slot].next = -1
    if tail != -1 { records[tail].next = slot } else { idleHead.store(slot, ordering: .relaxed) }
    idleTail.store(slot, ordering: .relaxed)
  }

  @_semantics("tarwin.context.any")
  private func rouse(_ slot: Int) {
    let next = records[slot].next, previous = records[slot].previous
    if previous != -1 { records[previous].next = next } else {
      idleHead.store(next, ordering: .relaxed)
    }
    if next != -1 { records[next].previous = previous } else {
      idleTail.store(previous, ordering: .relaxed)
    }
    records[slot].next = -1
    records[slot].previous = -1
  }

  /// End a version nothing references: its identity names nothing from now on.
  @_semantics("tarwin.context.any")
  private func free(_ slot: Int) {
    let bucket = bucket(records[slot].volume, records[slot].object)
    var at = index[bucket]
    if at == slot {
      index[bucket] = records[slot].chain
    } else {
      while at != -1 {
        if records[at].chain == slot {
          records[at].chain = records[slot].chain
          break
        }
        at = records[at].chain
      }
    }
    if records[slot].writable { written.wrappingSubtract(1, ordering: .relaxed) }
    records[slot] = FileMemoryRecord()
    records[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    live.wrappingSubtract(1, ordering: .relaxed)
  }

  // MARK: Mappings

  /// Take one reference to the version of file `object` that is its
  /// contents now, making it when the file has none: `root` is the volume's
  /// snapshot (nil on a file-system server's volume) and `size` the file's
  /// length in it. The caller holds the
  /// mount, so no file call changes the file between reading those and
  /// here. `writable` says the mapping may write the file back.
  /// `coherenceEpoch` is the server mount's outside-change generation: an
  /// overflow means the kernel can no longer know which server object changed,
  /// so versions made before it are never shared with a mapping made after it.
  /// TRFS versions pass zero because their snapshot root is exact coherence
  /// evidence. Nil when every record is mapped.
  @_semantics("tarwin.context.any")
  public func acquire(
    volume: UInt64, mount: UInt64, object: UInt64, root: TrfsSnapshot?, size: UInt64,
    writable: Bool, coherenceEpoch: UInt64 = 0
  ) -> FileMemory? {
    gate.lock()
    defer { gate.unlock() }
    let bucket = bucket(volume, object)
    var at = index[bucket]
    while at != -1 {
      if records[at].current, records[at].coherenceEpoch == coherenceEpoch,
        names(at, volume, mount, object)
      {
        if records[at].references == 0 { rouse(at) }
        records[at].references += 1
        if writable, !records[at].writable {
          records[at].writable = true
          written.wrappingAdd(1, ordering: .relaxed)
        }
        return FileMemory(id: records[at].id, size: records[at].size)
      }
      at = records[at].chain
    }
    let count = UInt64(records.count)
    let turn = issued.load(ordering: .relaxed)
    // An identity is a turn and a slot; the turns of a table do not run out
    // in the life of a machine, and when they would it makes no more.
    guard turn < UInt64.max / count - 1 else { return nil }
    if freeHead.load(ordering: .relaxed) == -1 {
      // The version unmapped longest gives up its record. Its cached pages
      // are clean and nobody's: the pager reuses them like any other.
      let oldest = idleHead.load(ordering: .relaxed)
      guard oldest != -1 else { return nil }
      rouse(oldest)
      free(oldest)
    }
    let slot = freeHead.load(ordering: .relaxed)
    freeHead.store(records[slot].next, ordering: .relaxed)
    issued.store(turn + 1, ordering: .relaxed)
    let id = (turn + 1) * count + UInt64(slot) + 1
    records[slot].id = id
    records[slot].volume = volume
    records[slot].mount = mount
    records[slot].object = object
    records[slot].size = size
    records[slot].root = root
    records[slot].coherenceEpoch = coherenceEpoch
    records[slot].references = 1
    records[slot].current = true
    records[slot].writable = writable
    records[slot].next = -1
    records[slot].previous = -1
    records[slot].chain = index[bucket]
    index[bucket] = slot
    live.wrappingAdd(1, ordering: .relaxed)
    if writable { written.wrappingAdd(1, ordering: .relaxed) }
    return FileMemory(id: id, size: size)
  }

  /// Give back one reference. `keep` is false when the version's changed
  /// pages could not be written back: it is then not kept for later
  /// mappings. True when the version is over, so the pager may give up
  /// whatever it still caches for it.
  @_semantics("tarwin.context.any")
  public func release(_ id: UInt64, keep: Bool = true) -> Bool {
    gate.lock()
    defer { gate.unlock() }
    guard let slot = slot(of: id), records[slot].references > 0 else { return false }
    if !keep { records[slot].current = false }
    records[slot].references -= 1
    guard records[slot].references == 0 else { return false }
    if records[slot].current {
      rest(slot)
      return false
    }
    free(slot)
    return true
  }

  /// A file call or an exact server notification changed file `object`:
  /// every version that was its contents is no longer what a new mapping
  /// gets. More than one such current version can exist after a server
  /// overflow generation boundary, so the whole hash bucket is examined;
  /// that bucket chain is the same indexed collision chain the other file
  /// questions already walk, never the table or its history. The caller
  /// holds the mount for a kernel-mediated change, or is delivering the
  /// server event under that mount's lock.
  @_semantics("tarwin.context.any")
  public func changed(volume: UInt64, mount: UInt64, object: UInt64) {
    guard live.load(ordering: .acquiring) != 0 else { return }
    gate.lock()
    defer { gate.unlock() }
    var at = index[bucket(volume, object)]
    while at != -1 {
      let next = records[at].chain
      if records[at].current, names(at, volume, mount, object) {
        if records[at].references == 0 {
          rouse(at)
          free(at)
        } else {
          records[at].current = false
        }
      }
      at = next
    }
  }

  /// Whether no mapping of file `object` reaches past `size` bytes, so the
  /// file may be cut to that size (Tarwin section 20.3).
  @_semantics("tarwin.context.any")
  public func isUnmapped(volume: UInt64, mount: UInt64, object: UInt64, above size: UInt64)
    -> Bool
  {
    guard live.load(ordering: .acquiring) != 0 else { return true }
    gate.lock()
    defer { gate.unlock() }
    var at = index[bucket(volume, object)]
    while at != -1 {
      if records[at].references > 0, records[at].size > size, names(at, volume, mount, object) {
        return false
      }
      at = records[at].chain
    }
    return true
  }

  /// The mapped versions of file `object` that may hold changed pages, one
  /// call at a time in rising order of identity: the first after `after`.
  @_semantics("tarwin.context.any")
  public func nextWritten(volume: UInt64, mount: UInt64, object: UInt64, after: UInt64)
    -> UInt64?
  {
    guard written.load(ordering: .acquiring) != 0 else { return nil }
    gate.lock()
    defer { gate.unlock() }
    var found: UInt64? = nil
    var at = index[bucket(volume, object)]
    while at != -1 {
      let id = records[at].id
      if records[at].writable, records[at].references > 0, id > after, id < found ?? .max,
        names(at, volume, mount, object)
      {
        found = id
      }
      at = records[at].chain
    }
    return found
  }

  // MARK: The pager's store

  /// What the identity `id` names, or nil when its version is over.
  @_semantics("tarwin.context.any")
  public func version(_ id: UInt64) -> FileMemoryVersion? {
    gate.lock()
    defer { gate.unlock() }
    guard let slot = slot(of: id) else { return nil }
    return FileMemoryVersion(
      volume: records[slot].volume, mount: records[slot].mount, object: records[slot].object,
      size: records[slot].size, root: records[slot].root, writable: records[slot].writable)
  }

  /// A page of the version `id` was written back into its file: `root` is
  /// the volume's snapshot with it, which is what the version reads from now
  /// on. The caller holds the mount.
  @_semantics("tarwin.context.any")
  public func wroteBack(_ id: UInt64, root: TrfsSnapshot) {
    gate.lock()
    defer { gate.unlock() }
    guard let slot = slot(of: id) else { return }
    records[slot].root = root
  }
}
