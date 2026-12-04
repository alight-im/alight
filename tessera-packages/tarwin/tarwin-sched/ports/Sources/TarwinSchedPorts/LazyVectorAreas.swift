import TarwinSched

/// The layout of a pinned slab holding one lazy-unit save area per slot.
/// A kernel memory composer chooses the byte size and alignment from the
/// architecture port, pins a contiguous range of at least `totalBytes`, and
/// uses this plan to fill the area descriptors the area bank indexes. The
/// stride keeps every slot at the architecture's alignment; it is never a
/// hard-coded size because scalable-vector lengths are machine properties.
public struct LazyVectorAreaPlan: Equatable, Sendable {
  public let bytes: Int
  public let alignment: Int
  public let slots: Int
  public let stride: Int
  public let totalBytes: Int

  @_semantics("tarwin.context.any")
  public init?(bytes: Int, alignment: Int, slots: Int) {
    guard bytes > 0, alignment > 0, alignment & (alignment - 1) == 0, slots > 0
    else { return nil }
    let round = alignment - 1
    let (sum, sumOverflow) = bytes.addingReportingOverflow(round)
    guard !sumOverflow else { return nil }
    let stride = sum & ~round
    let (total, totalOverflow) = stride.multipliedReportingOverflow(by: slots)
    guard !totalOverflow else { return nil }
    self.bytes = bytes
    self.alignment = alignment
    self.slots = slots
    self.stride = stride
    self.totalBytes = total
  }

  /// Fill caller-owned descriptors for a pinned range beginning at `base`.
  /// The range itself is not touched here; the caller's promise is that it
  /// is private kernel memory, pinned and exclusively owned by the bank for
  /// the bank's whole life.
  // Invariant: writes only inside `output`, whose count equals `slots`. The
  // caller of this `@unsafe` function vouches that `output` is writable for
  // its whole count and that `base` names `totalBytes` of pinned memory.
  @_semantics("tarwin.context.any")
  @unsafe public func populate(
    base: UInt64, into output: UnsafeMutableBufferPointer<LazyVectorArea>
  ) -> Bool {
    guard output.count == slots, base != 0, base & UInt64(alignment - 1) == 0,
      base <= UInt64.max - UInt64(totalBytes)
    else { return false }
    for slot in 0..<slots {
      unsafe output[slot] = LazyVectorArea(
        address: base + UInt64(slot * stride), count: bytes)
    }
    return true
  }
}

/// One parallel record for an area in a `LazyVectorUnitBank`. The bank owns
/// all fields; the composition supplies the storage so the kernel never
/// allocates or copies save memory while switching.
public struct LazyVectorAreaRecord {
  fileprivate var thread: UInt64 = 0
  fileprivate var nextFree = -1
  fileprivate var indexLeft = -1, indexRight = -1, indexParent = -1
  fileprivate var indexPriority: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Whole-bank state kept in caller-pinned memory rather than in the Swift
/// handle. Copies of the handle therefore name the same bank instead of
/// diverging, exactly as in the kernel's other intrusive fixed stores; the
/// owning lock, not Swift value copying, is the synchronization boundary.
public struct LazyVectorAreaBankState {
  fileprivate var freeHead = -1
  fileprivate var root = -1
  fileprivate var liveCount = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// Pinned, allocation-free storage for the save areas of one lazy unit.
///
/// Areas are assigned lazily, but only in the first-use trap path: once a
/// unit is in a thread's scheduler mask the assignment remains fixed until
/// `release(thread:)`, so a context switch is a lookup, never a memory
/// allocation. The thread identity index is an intrusive treap keyed by the
/// kernel's never-reused thread koid and heap-ordered by a mixed form of
/// that koid. Lookup therefore follows the index rather than scanning free
/// capacity or other threads, and the depth stays bounded by the fixed
/// capacity of the caller's pinned storage. Kernel object koids are issued
/// in sequence; the mixer keeps sequential identities from degenerating the
/// search tree.
///
/// The value type is a copyable handle because the architecture-port
/// boundary is generic over storage. Its mutable state lives in pinned
/// caller storage, so copies name the same bank rather than diverging. The
/// composition serializes every call with the scheduler run queue (or the
/// thread-lifecycle lock for `release`), exactly as it does for the object
/// and timer stores.
@safe
public struct LazyVectorUnitBank {
  private let areas: UnsafeBufferPointer<LazyVectorArea>
  private let records: UnsafeMutableBufferPointer<LazyVectorAreaRecord>
  private let state: UnsafeMutablePointer<LazyVectorAreaBankState>

  /// Construct a bank over parallel area and record arrays. Every area must
  /// satisfy the unit's minimum size and alignment; the architecture port
  /// still validates the exact machine-dependent layout before copying.
  // Invariant: `state` and `records` are pinned, exclusively held storage.
  // The caller of this `@unsafe` initializer vouches that every descriptor
  // in `areas` names pinned kernel memory that remains private to the thread
  // to which the bank assigns it and outlives the bank.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    state stateStorage: UnsafeMutablePointer<LazyVectorAreaBankState>,
    areas areaStorage: UnsafeBufferPointer<LazyVectorArea>,
    records recordStorage: UnsafeMutableBufferPointer<LazyVectorAreaRecord>,
    minimumBytes: Int,
    alignment: Int
  ) {
    guard !areaStorage.isEmpty, areaStorage.count == recordStorage.count, minimumBytes > 0,
      alignment > 0, alignment & (alignment - 1) == 0
    else { return nil }
    for index in areaStorage.indices {
      let area = unsafe areaStorage[index]
      guard area.address != 0, area.count >= minimumBytes,
        area.address & UInt64(alignment - 1) == 0
      else { return nil }
    }
    unsafe areas = unsafe areaStorage
    unsafe records = unsafe recordStorage
    unsafe state = unsafe stateStorage
    unsafe state.pointee = LazyVectorAreaBankState()
    for index in recordStorage.indices {
      unsafe records[index] = LazyVectorAreaRecord()
      unsafe records[index].nextFree = index + 1 == recordStorage.count ? -1 : index + 1
    }
    unsafe state.pointee.freeHead = 0
  }

  // Invariant: `state` is the pinned bank-state storage taken by the
  // initializer; reading the count touches no save bytes.
  @_semantics("tarwin.context.any")
  public var liveCount: Int { unsafe state.pointee.liveCount }

  // Invariant: `areas` is the pinned descriptor storage taken by the
  // initializer; reading its bounds metadata touches no save bytes.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe areas.count }

  @_semantics("tarwin.context.any")
  private static func indexPriority(_ thread: UInt64) -> UInt64 {
    var h = thread &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }

  // Invariant: `records` is the pinned storage taken by the initializer;
  // `root` is either -1 or an index in it.
  @_semantics("tarwin.context.any")
  private func find(_ thread: UInt64) -> Int? {
    var cursor = unsafe state.pointee.root
    while cursor != -1 {
      let id = unsafe records[cursor].thread
      if id == thread { return cursor }
      cursor = unsafe thread < id ? records[cursor].indexLeft : records[cursor].indexRight
    }
    return nil
  }

  // Invariant: `slot` and its parent are live indices in the treap stored
  // in `records`; rotation preserves the binary-search order and rewrites
  // only those nodes' intrusive links.
  @_semantics("tarwin.context.any")
  private mutating func rotateUp(_ slot: Int) {
    let parent = unsafe records[slot].indexParent
    guard parent != -1 else {
      unsafe state.pointee.root = slot
      return
    }
    let grandparent = unsafe records[parent].indexParent
    if unsafe records[parent].indexLeft == slot {
      let middle = unsafe records[slot].indexRight
      unsafe records[slot].indexRight = parent
      unsafe records[parent].indexLeft = middle
      if middle != -1 { unsafe records[middle].indexParent = parent }
    } else {
      let middle = unsafe records[slot].indexLeft
      unsafe records[slot].indexLeft = parent
      unsafe records[parent].indexRight = middle
      if middle != -1 { unsafe records[middle].indexParent = parent }
    }
    unsafe records[parent].indexParent = slot
    unsafe records[slot].indexParent = grandparent
    if grandparent == -1 {
      unsafe state.pointee.root = slot
    } else if unsafe records[grandparent].indexLeft == parent {
      unsafe records[grandparent].indexLeft = slot
    } else {
      unsafe records[grandparent].indexRight = slot
    }
  }

  // Invariant: `slot` is a free record index and `thread` is absent from
  // the treap. The insertion links the record once, then rotates only on
  // the path back to the root.
  @_semantics("tarwin.context.any")
  private mutating func insertIndex(_ slot: Int, thread: UInt64) {
    unsafe records[slot].indexLeft = -1
    unsafe records[slot].indexRight = -1
    unsafe records[slot].indexPriority = Self.indexPriority(thread)
    var parent = -1
    var cursor = unsafe state.pointee.root
    while cursor != -1 {
      parent = cursor
      cursor = unsafe thread < records[cursor].thread
        ? records[cursor].indexLeft : records[cursor].indexRight
    }
    unsafe records[slot].indexParent = parent
    if parent == -1 {
      unsafe state.pointee.root = slot
    } else if unsafe thread < records[parent].thread {
      unsafe records[parent].indexLeft = slot
    } else {
      unsafe records[parent].indexRight = slot
    }
    while unsafe records[slot].indexParent != -1,
      unsafe records[slot].indexPriority > records[records[slot].indexParent].indexPriority
    {
      rotateUp(slot)
    }
  }

  // Invariant: `slot` is in the treap. Rotating the larger-priority child
  // above it preserves both treap orders until the slot is a leaf, then
  // detaches that leaf.
  @_semantics("tarwin.context.any")
  private mutating func removeIndex(_ slot: Int) {
    while true {
      let left = unsafe records[slot].indexLeft
      let right = unsafe records[slot].indexRight
      if left == -1 && right == -1 {
        let parent = unsafe records[slot].indexParent
        if parent == -1 {
          if unsafe state.pointee.root == slot { unsafe state.pointee.root = -1 }
        } else if unsafe records[parent].indexLeft == slot {
          unsafe records[parent].indexLeft = -1
        } else {
          unsafe records[parent].indexRight = -1
        }
        unsafe records[slot].indexLeft = -1
        unsafe records[slot].indexRight = -1
        unsafe records[slot].indexParent = -1
        unsafe records[slot].indexPriority = 0
        return
      }
      var child = right
      if left != -1 {
        let leftPriority = unsafe records[left].indexPriority
        let rightPriority = right == -1 ? 0 : unsafe records[right].indexPriority
        if right == -1 || leftPriority > rightPriority { child = left }
      }
      rotateUp(child)
    }
  }

  /// The fixed area already assigned to `thread`. This is the context-switch
  /// lookup path: it never assigns memory, because a switch cannot wait for
  /// or fail memory work after the scheduler has committed to the thread.
  // Invariant: `records` and `areas` are the parallel pinned arrays taken
  // by the initializer. A slot enters the treap exactly while it is owned
  // by a live thread.
  @_semantics("tarwin.context.any")
  public mutating func area(thread: UInt64) -> LazyVectorArea? {
    guard thread != 0, let slot = find(thread) else { return nil }
    return unsafe areas[slot]
  }

  // Invariant: `area` passed the bank initializer's size and alignment
  // validation and names `area.count` bytes of writable pinned memory owned
  // by no thread yet. The writes stay below that count.
  @_semantics("tarwin.context.any")
  private func scrub(_ area: LazyVectorArea) {
    guard let base = unsafe UnsafeMutableRawPointer(bitPattern: UInt(area.address))
    else { return }
    var offset = 0
    while offset + 8 <= area.count {
      unsafe base.storeBytes(of: UInt64(0), toByteOffset: offset, as: UInt64.self)
      offset += 8
    }
    while offset < area.count {
      unsafe base.storeBytes(of: UInt8(0), toByteOffset: offset, as: UInt8.self)
      offset += 1
    }
  }

  /// Return the fixed area for `thread`, assigning and clearing a free one
  /// when this is the thread's first use of the unit. Failure means capacity
  /// is exhausted; it never scans or reallocates unrelated memory. Clearing
  /// happens only on this bounded first-use path, so recycled memory can
  /// never carry another thread's bits into a restored initial state.
  // Invariant: `records` and `areas` are the parallel pinned arrays taken
  // by the initializer. A slot enters the treap exactly while it is owned
  // by a live thread.
  @_semantics("tarwin.context.any")
  public mutating func prepareArea(thread: UInt64) -> LazyVectorArea? {
    guard thread != 0 else { return nil }
    if let slot = find(thread) { return unsafe areas[slot] }
    guard unsafe state.pointee.freeHead != -1 else { return nil }
    let slot = unsafe state.pointee.freeHead
    let nextFree = unsafe records[slot].nextFree
    unsafe state.pointee.freeHead = nextFree
    unsafe records[slot].nextFree = -1
    unsafe records[slot].thread = thread
    insertIndex(slot, thread: thread)
    unsafe state.pointee.liveCount += 1
    let area = unsafe areas[slot]
    scrub(area)
    return area
  }

  /// Make the area fixed to `thread` available to a later thread. The koid
  /// itself is never reused; the memory is. False means the thread had no
  /// area, including a repeated or teardown-ordering error.
  // Invariant: `records` and `areas` are the parallel pinned arrays taken
  // by the initializer; removal unlinks the exact owner before the slot
  // returns to the free list.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func release(thread: UInt64) -> Bool {
    guard thread != 0, let slot = find(thread) else { return false }
    removeIndex(slot)
    unsafe records[slot].thread = 0
    let freeHead = unsafe state.pointee.freeHead
    unsafe records[slot].nextFree = freeHead
    unsafe state.pointee.freeHead = slot
    unsafe state.pointee.liveCount -= 1
    return true
  }

  /// Whether `thread` currently owns an area in this bank.
  @_semantics("tarwin.context.any")
  public func owns(thread: UInt64) -> Bool {
    thread != 0 && find(thread) != nil
  }
}

/// The lazy-unit save-area store a kernel composition gives its
/// architecture port. There is one independent bank per unit because SVE,
/// SME and AMX have different machine-sized areas; a thread may hold any
/// subset. The scheduler calls `release(thread:)` exactly once when the
/// thread leaves its run queues for good, after the thread can no longer run
/// on any CPU.
public struct LazyVectorAreas: LazyVectorStorage {
  public var sve: LazyVectorUnitBank?
  public var sme: LazyVectorUnitBank?
  public var amx: LazyVectorUnitBank?

  @_semantics("tarwin.context.any")
  public init(
    sve: LazyVectorUnitBank? = nil,
    sme: LazyVectorUnitBank? = nil,
    amx: LazyVectorUnitBank? = nil
  ) {
    self.sve = sve
    self.sme = sme
    self.amx = amx
  }

  @_semantics("tarwin.context.any")
  public mutating func area(of unit: ExtendedVectorUnit, thread: UInt64) -> LazyVectorArea? {
    switch unit {
    case .sve: sve?.area(thread: thread)
    case .sme: sme?.area(thread: thread)
    case .amx: amx?.area(thread: thread)
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func prepareArea(
    of unit: ExtendedVectorUnit, thread: UInt64
  ) -> LazyVectorArea? {
    switch unit {
    case .sve: sve?.prepareArea(thread: thread)
    case .sme: sme?.prepareArea(thread: thread)
    case .amx: amx?.prepareArea(thread: thread)
    }
  }

  /// Release every unit area owned by a departing thread. The result has
  /// the bit of each unit whose area existed; zero means either that the
  /// thread never used a lazy unit or that teardown already released them,
  /// with `ownedUnitMask` the authoritative way to audit before release.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func release(thread: UInt64) -> UInt8 {
    var released: UInt8 = 0
    if sve?.release(thread: thread) == true { released |= ExtendedVectorUnit.sve.bit }
    if sme?.release(thread: thread) == true { released |= ExtendedVectorUnit.sme.bit }
    if amx?.release(thread: thread) == true { released |= ExtendedVectorUnit.amx.bit }
    return released
  }

  /// Count the units for which `thread` currently owns pinned state. This
  /// is lifecycle evidence, not a scan: each bank resolves through its own
  /// koid index.
  @_semantics("tarwin.context.any")
  public func ownedUnitMask(thread: UInt64) -> UInt8 {
    var mask: UInt8 = 0
    if sve?.owns(thread: thread) == true { mask |= ExtendedVectorUnit.sve.bit }
    if sme?.owns(thread: thread) == true { mask |= ExtendedVectorUnit.sme.bit }
    if amx?.owns(thread: thread) == true { mask |= ExtendedVectorUnit.amx.bit }
    return mask
  }
}
