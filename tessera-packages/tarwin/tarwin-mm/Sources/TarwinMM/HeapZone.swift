import KCore

/// Out-of-line metadata for a provisioned slab. No links or type information
/// are stored in allocator clients' writable bytes.
public struct HeapSlab {
  fileprivate var start: UInt = 0
  fileprivate var sizeClass: UInt = 0
  fileprivate var typeID: UInt64 = 0
  fileprivate var slots: Int = 0
  fileprivate var ready: UInt64 = 0
  fileprivate var live: UInt64 = 0
  fileprivate var pending: UInt64 = 0
  fileprivate var draining: UInt64 = 0
  fileprivate var cached: UInt64 = 0
  fileprivate var tagged: UInt64 = 0
  fileprivate var tags0: UInt64 = 0
  fileprivate var tags1: UInt64 = 0
  fileprivate var tags2: UInt64 = 0
  fileprivate var tags3: UInt64 = 0
  /// Next/previous same-key slab that currently has ready slots. The zone
  /// tree contains one representative per key; this doubly linked availability
  /// chain contains only slabs whose `ready` bitmap is nonzero, so allocation
  /// never scans full slabs that accumulated in the zone's history.
  fileprivate var bucketNext = -1
  fileprivate var bucketPrevious = -1
  fileprivate var bucketLinked = false
  /// Representative tree node for this slab's exact type/size key. The first
  /// slab provisioned for a key is its permanent representative; duplicate
  /// slabs use the representative only for ownership of the availability head.
  fileprivate var zoneOwner = -1
  /// Head of the ready-slab availability chain. Meaningful only on the exact
  /// key's representative (`zoneOwner`); duplicates keep their own chain links.
  fileprivate var zoneAvailableHead = -1
  /// Insert-only AVL tree links and height for the representative slab of a
  /// type/size key. Duplicate slabs do not join the tree themselves.
  fileprivate var zoneLeft = -1
  fileprivate var zoneRight = -1
  fileprivate var zoneHeight = 1
  /// Intrusive membership in the next quarantine batch while `pending` is
  /// nonzero. The arena never scans slabs that have no freed slots waiting.
  fileprivate var pendingLinked = false
  fileprivate var pendingNext = -1
  /// Intrusive membership in the in-flight batch while `draining` is nonzero.
  fileprivate var drainingLinked = false
  fileprivate var drainingNext = -1
  public init() {}
}

public enum HeapTagPolicy {
  case noHardwareTags
  case synchronousMTE
}

/// The platform's memory tagging, as the tagged heap uses it (section 14.3):
/// a random tag for an allocation, and the store of a tag on the memory
/// itself, which is what makes the processor refuse a pointer carrying
/// another tag at the access. Two C-convention functions plus an explicit
/// context are the kernel composition boundary: they can name boot or
/// per-CPU state without embedding a capturing, escaping Swift closure in
/// fixed allocator metadata.
///
/// `store` receives an address without a tag, as `HeapTags.untag` returns
/// it, and a length; both are multiples of `HeapTags.granuleBytes` and the
/// length is not zero. When it returns, every granule of the range carries
/// the tag. The heap reaches its own memory (zero fill, copies on
/// reallocation) through untagged addresses, so the platform leaves an
/// access through one unchecked (on aarch64 the match-all tag of TCMA1), and
/// the heap never gives an allocation the tag an untagged address carries.
@safe
public struct MemoryTagPlatform {
  public typealias Draw = @convention(c) (UnsafeRawPointer?) -> UInt8
  public typealias Store = @convention(c) (UnsafeRawPointer?, UInt, UInt, UInt8) -> Void

  #if !hasFeature(Embedded)
    /// Hosted tests may use ordinary Swift closures. The box is retained by
    /// this value so the C-convention kernel boundary never depends on a
    /// dangling capture. This adapter is compiled out of the kernel profile.
    private final class ClosureBox {
      let draw: () -> UInt8
      let store: (UInt, UInt, UInt8) -> Void
      init(draw: @escaping () -> UInt8, store: @escaping (UInt, UInt, UInt8) -> Void) {
        self.draw = draw
        self.store = store
      }
    }
  #endif

  private let context: UnsafeRawPointer?
  private let draw: Draw
  private let store: Store
  #if !hasFeature(Embedded)
    private let closureBox: ClosureBox?
  #endif

  // Invariant: the callbacks and the context word are supplied together by
  // the composition, which keeps the context valid for as long as either
  // callback can run; they are only stored here.
  @_semantics("tarwin.context.any")
  public init(context: UnsafeRawPointer? = nil, draw: Draw, store: Store) {
    unsafe self.context = context
    unsafe self.draw = draw
    unsafe self.store = store
    #if !hasFeature(Embedded)
      closureBox = nil
    #endif
  }

  #if !hasFeature(Embedded)
    public init(
      draw: @escaping () -> UInt8, store: @escaping (UInt, UInt, UInt8) -> Void
    ) {
      let box = ClosureBox(draw: draw, store: store)
      context = UnsafeRawPointer(Unmanaged.passUnretained(box).toOpaque())
      self.draw = { context in
        guard let context else { return 0 }
        return Unmanaged<ClosureBox>.fromOpaque(context).takeUnretainedValue().draw()
      }
      self.store = { context, address, length, tag in
        guard let context else { return }
        Unmanaged<ClosureBox>.fromOpaque(context).takeUnretainedValue().store(address, length, tag)
      }
      closureBox = box
    }
  #endif

  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the word is only handed back to it.
  public func drawTag() -> UInt8 {
    unsafe draw(context)
  }

  /// Put `tag` on the memory of one slot or payload. `address` may carry a
  /// tag; `length` is rounded up to whole granules, which the heap's sizes
  /// already are.
  // Invariant: as for `drawTag`; the address is passed as a number and is
  // not accessed here.
  public func storeTag(_ tag: UInt8, address: UInt, length: UInt) {
    let granule = HeapTags.granuleBytes
    let start = HeapTags.untag(address)
    precondition(length != 0 && start & (granule - 1) == 0 && length <= UInt.max - (granule - 1))
    unsafe store(context, start, (length + granule - 1) & ~(granule - 1), tag & 15)
  }
}

public struct HeapQuarantineBatch {
  fileprivate let owner: UInt
  fileprivate let serial: UInt64
}

/// A serialized, non-sleeping small-object arena. Provision virtual ranges
/// only while bootstrapping/refilling. Never remap an issued range to another
/// zone, even after every object in the zone has been freed.
@safe
public struct HeapArena: ~Copyable {
  private let bytes: UnsafeMutableRawBufferPointer
  private let slabs: RecordTable<HeapSlab>
  private var tail: UInt
  private var used = 0
  private var epoch: UInt64 = 0
  private var inFlight = false
  /// Root of an insert-only AVL tree over exact type/size keys. The tree
  /// links live in the fixed slab records themselves, so lookup is logarithmic
  /// in provisioned zones without allocating a side index.
  private var zoneRoot = -1
  /// Heads of the exact slab sets participating in the next and in-flight
  /// quarantine batches. Membership is maintained at the free/batch state
  /// transition, so batch work is proportional to batch members only.
  private var pendingSlabHead = -1
  private var drainingSlabHead = -1
  var lastQuarantineBeginVisits = 0
  var lastQuarantineCompleteVisits = 0
  /// Same-key ready-chain slabs inspected by the most recent direct arena
  /// allocation. This is conformance evidence that full slab history does not
  /// enter the allocation fast path; it is not part of the kernel interface.
  var lastReadyChainProbes = 0
  private let policy: HeapTagPolicy
  private let tags: MemoryTagPlatform?

  /// Both mappings are exclusively owned for the arena lifetime, never shared
  /// with users or other arenas. Storage stays bound to this allocator and its
  /// zone keys for the lifetime of the kernel VA reservation. Metadata must be
  /// initialized, disjoint from storage, and not accessible to object clients.
  /// Select policy from admitted CPU features; never substitute quarantine on MTE.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer,
    metadata: UnsafeMutableBufferPointer<HeapSlab>, policy: HeapTagPolicy,
    tags: MemoryTagPlatform? = nil
  ) {
    guard let base = storage.baseAddress,
      let m = metadata.baseAddress, metadata.count > 0, storage.count >= 16
    else { return nil }
    if policy == .synchronousMTE && tags == nil { return nil }
    let p = UInt(bitPattern: base)
    let q = UInt(bitPattern: m)
    let n = UInt(storage.count)
    let z = UInt(metadata.count * MemoryLayout<HeapSlab>.stride)
    guard n <= UInt.max - p, z <= UInt.max - q, p + n <= q || q + z <= p else { return nil }
    // Invariant: the arena's creator keeps this storage allocated and to itself
    // for the arena's life; it is only stored here.
    unsafe bytes = storage
    // Invariant: the arena's creator keeps this storage allocated and to itself
    // for the arena's life; it is only stored here.
    slabs = unsafe RecordTable(metadata)
    tail = p
    self.policy = policy
    self.tags = tags
  }

  #if !hasFeature(Embedded)
    /// Hosted-test convenience; kernel composition uses the explicit
    /// `MemoryTagPlatform` function-pointer binding above.
    @unsafe public init?(
      storage: UnsafeMutableRawBufferPointer,
      metadata: UnsafeMutableBufferPointer<HeapSlab>, policy: HeapTagPolicy,
      randomTag: @escaping () -> UInt8, storeTag: @escaping (UInt, UInt, UInt8) -> Void
    ) {
      self.init(
        storage: storage, metadata: metadata, policy: policy,
        tags: MemoryTagPlatform(draw: randomTag, store: storeTag))
    }
  #endif

  /// Negative when the key orders before `slab`, zero when exactly equal and
  /// positive when after it. The complete type identifier participates, so no
  /// truncated hash can ever mix types.
  private func zoneOrder(typeID: UInt64, sizeClass: Int, slab: Int) -> Int {
    if typeID != slabs[slab].typeID { return typeID < slabs[slab].typeID ? -1 : 1 }
    let size = UInt(sizeClass)
    if size != slabs[slab].sizeClass { return size < slabs[slab].sizeClass ? -1 : 1 }
    return 0
  }

  private func zoneHeight(_ slab: Int) -> Int { slab >= 0 ? slabs[slab].zoneHeight : 0 }

  private mutating func updateZoneHeight(_ slab: Int) {
    slabs[slab].zoneHeight = 1 + max(zoneHeight(slabs[slab].zoneLeft), zoneHeight(slabs[slab].zoneRight))
  }

  private mutating func rotateZoneLeft(_ root: Int) -> Int {
    let right = slabs[root].zoneRight
    slabs[root].zoneRight = slabs[right].zoneLeft
    slabs[right].zoneLeft = root
    updateZoneHeight(root)
    updateZoneHeight(right)
    return right
  }

  private mutating func rotateZoneRight(_ root: Int) -> Int {
    let left = slabs[root].zoneLeft
    slabs[root].zoneLeft = slabs[left].zoneRight
    slabs[left].zoneRight = root
    updateZoneHeight(root)
    updateZoneHeight(left)
    return left
  }

  private mutating func rebalanceZone(_ root: Int) -> Int {
    updateZoneHeight(root)
    let balance = zoneHeight(slabs[root].zoneLeft) - zoneHeight(slabs[root].zoneRight)
    if balance > 1 {
      let left = slabs[root].zoneLeft
      if zoneHeight(slabs[left].zoneLeft) < zoneHeight(slabs[left].zoneRight) {
        slabs[root].zoneLeft = rotateZoneLeft(left)
      }
      return rotateZoneRight(root)
    }
    if balance < -1 {
      let right = slabs[root].zoneRight
      if zoneHeight(slabs[right].zoneRight) < zoneHeight(slabs[right].zoneLeft) {
        slabs[root].zoneRight = rotateZoneRight(right)
      }
      return rotateZoneLeft(root)
    }
    return root
  }

  /// Insert `new` under the exact-key AVL tree. Equal keys do not join the
  /// tree; the permanent representative owns their separate ready-availability
  /// chain. The way down is kept in a `TreePath`; nothing recurses.
  private mutating func insertZone(_ root: Int, new: Int) -> Int {
    let typeID = slabs[new].typeID
    let sizeClass = Int(slabs[new].sizeClass)
    var path = TreePath()
    var node = root
    while node >= 0 {
      let order = zoneOrder(typeID: typeID, sizeClass: sizeClass, slab: node)
      if order == 0 {
        slabs[new].zoneOwner = node
        return root
      }
      path.push(node)
      node = order < 0 ? slabs[node].zoneLeft : slabs[node].zoneRight
    }
    var subtree = new
    while let parent = path.pop() {
      if zoneOrder(typeID: typeID, sizeClass: sizeClass, slab: parent) < 0 {
        slabs[parent].zoneLeft = subtree
      } else {
        slabs[parent].zoneRight = subtree
      }
      subtree = rebalanceZone(parent)
    }
    return subtree
  }

  /// Find the representative slab for an exact type/size key. The AVL height
  /// is logarithmic in the provisioned slab count; duplicate chains never add
  /// unrelated keys to the lookup path.
  private func zoneRepresentative(
    typeID: UInt64, sizeClass: Int
  ) -> Int {
    var probes = 0
    return zoneRepresentative(typeID: typeID, sizeClass: sizeClass, probes: &probes)
  }

  private func zoneRepresentative(
    typeID: UInt64, sizeClass: Int, probes: inout Int
  ) -> Int {
    var node = zoneRoot
    while node >= 0 {
      probes += 1
      let order = zoneOrder(typeID: typeID, sizeClass: sizeClass, slab: node)
      if order == 0 { return node }
      node = order < 0 ? slabs[node].zoneLeft : slabs[node].zoneRight
    }
    return -1
  }

  /// Head of the exact key's availability chain. Lookup itself is the AVL
  /// operation above; slabs with no immediately reusable slots are absent from
  /// the chain rather than skipped by every allocation.
  private func zoneAvailableHead(typeID: UInt64, sizeClass: Int) -> Int {
    let owner = zoneRepresentative(typeID: typeID, sizeClass: sizeClass)
    guard owner >= 0 else { return -1 }
    return slabs[owner].zoneAvailableHead
  }

  /// Link one slab whose ready bitmap has become nonzero. Chain membership is
  /// intrusive and doubly linked: making the last ready slot unavailable or
  /// making a full slab ready again are both constant-time operations.
  private mutating func linkAvailable(_ slab: Int) {
    guard slabs.indices.contains(slab), !slabs[slab].bucketLinked,
      slabs[slab].ready != 0
    else { return }
    let owner = slabs[slab].zoneOwner
    guard slabs.indices.contains(owner), owner >= 0 else { return }
    let oldHead = slabs[owner].zoneAvailableHead
    slabs[slab].bucketNext = oldHead
    slabs[slab].bucketPrevious = -1
    if oldHead >= 0 { slabs[oldHead].bucketPrevious = slab }
    slabs[owner].zoneAvailableHead = slab
    slabs[slab].bucketLinked = true
  }

  /// Remove one slab whose ready bitmap is now empty. The slab remains in the
  /// insert-only zone forever; only availability membership changes.
  private mutating func unlinkAvailable(_ slab: Int) {
    guard slabs.indices.contains(slab), slabs[slab].bucketLinked else { return }
    let owner = slabs[slab].zoneOwner
    let previous = slabs[slab].bucketPrevious
    let next = slabs[slab].bucketNext
    if previous >= 0 {
      slabs[previous].bucketNext = next
    } else if slabs.indices.contains(owner), owner >= 0 {
      slabs[owner].zoneAvailableHead = next
    }
    if next >= 0 { slabs[next].bucketPrevious = previous }
    slabs[slab].bucketNext = -1
    slabs[slab].bucketPrevious = -1
    slabs[slab].bucketLinked = false
  }

  /// Publish newly reusable slots while preserving exact chain membership.
  private mutating func markReady(_ slab: Int, bits: UInt64) {
    guard bits != 0 else { return }
    let wasReady = slabs[slab].ready != 0
    slabs[slab].ready |= bits
    if !wasReady { linkAvailable(slab) }
  }

  /// Consume one ready slot and drop the slab from availability exactly when
  /// its last ready slot disappears.
  private mutating func consumeReadyBit(_ slab: Int, bit: UInt64) {
    slabs[slab].ready &= ~bit
    if slabs[slab].ready == 0 { unlinkAvailable(slab) }
  }

  /// Locate the slab whose contiguous storage extent contains `p`. Provision
  /// appends non-overlapping extents in increasing address order, so the fixed
  /// metadata table is already a binary-search index by address. Pointer-owner
  /// validation is logarithmic in provisioned zones, never a scan of them.
  private func slabIndex(containing p: UInt) -> Int? {
    var probes = 0
    return slabIndex(containing: p, probes: &probes)
  }

  private func slabIndex(containing p: UInt, probes: inout Int) -> Int? {
    var low = 0
    var high = used
    while low < high {
      probes += 1
      let middle = low + (high - low) / 2
      let start = slabs[middle].start
      let size = slabs[middle].sizeClass * UInt(slabs[middle].slots)
      let end = start + size
      if p < start {
        high = middle
      } else if p >= end {
        low = middle + 1
      } else {
        return middle
      }
    }
    return nil
  }

  /// Diagnostic evidence for the fixed zone index: number of AVL nodes
  /// inspected before finding the exact type/size key. Conformance tests use
  /// this; allocation itself does not expose probe counts.
  borrowing func zoneLookupProbeCount(typeID: UInt64, sizeClass: Int) -> Int {
    var probes = 0
    _ = zoneRepresentative(typeID: typeID, sizeClass: sizeClass, probes: &probes)
    return probes
  }

  /// Diagnostic evidence for the address index: number of binary-search
  /// probes used to identify the slab that owns a pointer.
  borrowing func addressLookupProbeCount(_ ptr: UnsafeMutableRawPointer) -> Int {
    var probes = 0
    _ = slabIndex(containing: UInt(bitPattern: ptr), probes: &probes)
    return probes
  }

  /// The complete Swift typeid is the bucket key: no two distinct keys share a
  /// slab. There is no operation to remove a slab or change its key.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func provision(typeID: UInt64, sizeClass: Int, slots: Int) -> Bool {
    guard typeID != 0, (16...65536).contains(sizeClass), isPowerOfTwo(UInt64(sizeClass)),
      (1...64).contains(slots), used < slabs.count
    else { return false }
    let stride = UInt(sizeClass)
    let size = stride * UInt(slots)
    let end = unsafe UInt(bitPattern: bytes.baseAddress!) + UInt(bytes.count)
    let skip = (0 &- tail) & (stride - 1)
    guard skip <= end - tail, size <= end - tail - skip else { return false }
    var slab = HeapSlab()
    slab.start = tail + skip
    slab.sizeClass = stride
    slab.typeID = typeID
    slab.slots = slots
    slab.ready = slots == 64 ? .max : (1 << slots) - 1
    slab.zoneOwner = used
    slabs[used] = slab
    if zoneRoot < 0 { zoneRoot = used } else { zoneRoot = insertZone(zoneRoot, new: used) }
    linkAvailable(used)
    used += 1
    tail = slab.start + size
    return true
  }

  private func tagWord(_ slot: Int) -> Int { slot / 16 }
  private func tagShift(_ slot: Int) -> Int { (slot % 16) * 4 }

  private func readTag(_ slab: Int, slot: Int) -> UInt8 {
    let shift = tagShift(slot)
    let word: UInt64
    switch tagWord(slot) {
    case 0: word = slabs[slab].tags0
    case 1: word = slabs[slab].tags1
    case 2: word = slabs[slab].tags2
    default: word = slabs[slab].tags3
    }
    return UInt8((word >> shift) & 15)
  }

  private func writeTag(_ slab: Int, slot: Int, tag: UInt8) {
    let shift = tagShift(slot)
    let mask = UInt64(15) << shift
    let value = UInt64(tag & 15) << shift
    switch tagWord(slot) {
    case 0: slabs[slab].tags0 = (slabs[slab].tags0 & ~mask) | value
    case 1: slabs[slab].tags1 = (slabs[slab].tags1 & ~mask) | value
    case 2: slabs[slab].tags2 = (slabs[slab].tags2 & ~mask) | value
    default: slabs[slab].tags3 = (slabs[slab].tags3 & ~mask) | value
    }
  }

  /// AnyContext fast path for the boot CPU or an exclusively locked arena.
  /// Never wait or provision on the allocation path. The caller performs job
  /// charging and must not publish the object until initialization completes.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  @unsafe public mutating func allocate(size: Int, alignment: Int, typeID: UInt64)
    -> UnsafeMutableRawPointer? {
    guard size > 0, size <= 65536, alignment > 0, alignment <= 65536,
      isPowerOfTwo(UInt64(alignment)), typeID != 0
    else { return nil }
    var stride = UInt(max(16, alignment))
    while stride < UInt(size) { stride <<= 1 }
    lastReadyChainProbes = 0
    var slabIndex = zoneAvailableHead(typeID: typeID, sizeClass: Int(stride))
    while slabIndex >= 0 {
      let i = slabIndex
      lastReadyChainProbes += 1
      slabIndex = slabs[i].bucketNext
      guard slabs[i].sizeClass == stride && slabs[i].typeID == typeID && slabs[i].ready != 0
      else { continue }
      let slot = slabs[i].ready.trailingZeroBitCount
      let bit: UInt64 = 1 << slot
      guard let untagged = unsafe UnsafeMutableRawPointer(bitPattern: slabs[i].start + UInt(slot) * stride)
      else { return nil }
      let result: UnsafeMutableRawPointer
      if policy == .synchronousMTE {
        guard let taggedValue = presentedSlot(i, slot: slot),
          let tagged = unsafe UnsafeMutableRawPointer(bitPattern: taggedValue) else { return nil }
        unsafe result = tagged
      } else {
        unsafe result = untagged
      }
      consumeReadyBit(i, bit: bit)
      slabs[i].live |= bit
      unsafe clear(untagged, count: Int(stride))
      return unsafe result
    }
    return nil
  }

  /// Validate that exactly this live slot can be returned through `free`.
  /// Ownership prevalidation lets object-entry destruction run before the
  /// zeroing free without exposing a destroyed object to a wrong-heap failure.
  public borrowing func canFree(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let presented = UInt(bitPattern: ptr)
    let p = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard let i = slabIndex(containing: p) else { return false }
    let stride = slabs[i].sizeClass
    let offset = p - slabs[i].start
    guard offset & (stride - 1) == 0 else { return false }
    let slot = Int(offset / stride)
    let bit = UInt64(1) << slot
    guard slabs[i].live & bit != 0 else { return false }
    if policy == .synchronousMTE,
      !HeapTags.check(presented, expected: readTag(i, slot: slot), mode: .synchronousMTE) {
      return false
    }
    return true
  }

  /// Only a live, exact slot start can be returned. The client has already
  /// destroyed/deinitialized the object and excluded all further accesses.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  @unsafe public mutating func free(_ ptr: UnsafeMutableRawPointer) -> Bool {
    let presented = UInt(bitPattern: ptr)
    let p = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard let i = slabIndex(containing: p) else { return false }
    let stride = slabs[i].sizeClass
    let offset = p - slabs[i].start
    guard offset & (stride - 1) == 0 else { return false }
    let slot = Int(offset / stride)
    let bit = UInt64(1) << slot
    guard slabs[i].live & bit != 0 else { return false }
    guard let untagged = unsafe UnsafeMutableRawPointer(bitPattern: p) else { return false }
    if policy == .synchronousMTE {
      guard let tags,
        HeapTags.check(presented, expected: readTag(i, slot: slot), mode: .synchronousMTE)
      else { return false }
      slabs[i].live &= ~bit
      unsafe clear(untagged, count: Int(stride))
      // The new tag goes on the memory before the slot can be issued again,
      // so from here every use of the freed pointer is a tag fault.
      let replacement = HeapTags.allocationTag(
        at: p, random: tags.drawTag(), replacing: readTag(i, slot: slot))
      writeTag(i, slot: slot, tag: replacement)
      tags.storeTag(replacement, address: p, length: stride)
      markReady(i, bits: bit)
      return true
    }
    slabs[i].live &= ~bit
    unsafe clear(untagged, count: Int(stride))
    slabs[i].pending |= bit
    linkPendingSlab(i)
    return true
  }

  private mutating func linkPendingSlab(_ slab: Int) {
    guard !slabs[slab].pendingLinked else { return }
    slabs[slab].pendingNext = pendingSlabHead
    pendingSlabHead = slab
    slabs[slab].pendingLinked = true
  }

  private mutating func unlinkPendingSlabHead() {
    let slab = pendingSlabHead
    guard slab >= 0, slabs[slab].pendingLinked else { return }
    pendingSlabHead = slabs[slab].pendingNext
    slabs[slab].pendingNext = -1
    slabs[slab].pendingLinked = false
  }

  private mutating func linkDrainingSlab(_ slab: Int) {
    guard !slabs[slab].drainingLinked else { return }
    slabs[slab].drainingNext = drainingSlabHead
    drainingSlabHead = slab
    slabs[slab].drainingLinked = true
  }

  private mutating func unlinkDrainingSlabHead() {
    let slab = drainingSlabHead
    guard slab >= 0, slabs[slab].drainingLinked else { return }
    drainingSlabHead = slabs[slab].drainingNext
    slabs[slab].drainingNext = -1
    slabs[slab].drainingLinked = false
  }

  // Invariant: every address touched here lies in the storage this
  // allocator's creator handed over and keeps allocated: it is formed from
  // the allocator's own slab, extent or token records, or is a pointer the
  // callers found live in those records first. The byte counts used are those
  // records' sizes, so no access leaves the storage.
  private func clear(_ p: UnsafeMutableRawPointer, count: Int) {
    // Exact, exclusively owned slot, with no live/bound object.
    for i in 0..<count { unsafe p.storeBytes(of: UInt8(0), toByteOffset: i, as: UInt8.self) }
  }

  private func allocationStride(size: Int, alignment: Int) -> UInt? {
    guard size > 0, size <= 65536, alignment > 0, alignment <= 65536,
      isPowerOfTwo(UInt64(alignment))
    else { return nil }
    var stride = UInt(max(16, alignment))
    while stride < UInt(size) { stride <<= 1 }
    return stride
  }

  private func cachedLocation(_ word: UInt, typeID: UInt64, sizeClass: Int) -> (slab: Int, slot: Int, bit: UInt64)? {
    let presented = word
    let p = policy == .synchronousMTE ? HeapTags.untag(presented) : presented
    guard let i = slabIndex(containing: p),
      slabs[i].typeID == typeID && slabs[i].sizeClass == UInt(sizeClass)
    else { return nil }
    let stride = slabs[i].sizeClass
    let offset = p - slabs[i].start
    guard offset & (stride - 1) == 0 else { return nil }
    let slot = Int(offset / stride)
    let bit = UInt64(1) << slot
    guard slabs[i].cached & bit != 0 else { return nil }
    if policy == .synchronousMTE,
      !HeapTags.check(presented, expected: readTag(i, slot: slot), mode: .synchronousMTE) {
      return nil
    }
    return (i, slot, bit)
  }

  private mutating func presentedSlot(_ slab: Int, slot: Int) -> UInt? {
    let stride = slabs[slab].sizeClass
    let untagged = slabs[slab].start + UInt(slot) * stride
    if policy == .synchronousMTE {
      guard let tags else { return nil }
      let bit = UInt64(1) << slot
      if slabs[slab].tagged & bit == 0 {
        // A slot's first tag is stored on its memory before any pointer to
        // it exists; later tags are stored when the slot is freed.
        let first = HeapTags.allocationTag(at: untagged, random: tags.drawTag(), replacing: nil)
        writeTag(slab, slot: slot, tag: first)
        tags.storeTag(first, address: untagged, length: stride)
        slabs[slab].tagged |= bit
      }
      return HeapTags.tag(untagged, tag: readTag(slab, slot: slot), mode: .synchronousMTE)
    }
    return untagged
  }

  /// Move ready slots of one exact type/size zone behind the per-CPU cache.
  /// Cached slots are neither ready nor live inside the arena, so the zone can
  /// never issue the same bytes through a cache miss while the cache owns them.
  /// Non-MTE callers invoke this only after the owning quarantine batch has
  /// completed; MTE slots are already retagged when they become ready.
  @unsafe public mutating func refillCache(
    cpu: Int, typeID: UInt64, sizeClass: Int, cache: inout PerCPUCaches
  ) -> Int {
    guard typeID != 0, sizeClass > 0 else { return 0 }
    var moved = 0
    var slabIndex = zoneAvailableHead(typeID: typeID, sizeClass: sizeClass)
    while slabIndex >= 0 {
      let i = slabIndex
      slabIndex = slabs[i].bucketNext
      guard slabs[i].typeID == typeID && slabs[i].sizeClass == UInt(sizeClass) else { continue }
      var bits = slabs[i].ready
      while bits != 0 {
        let slot = bits.trailingZeroBitCount
        let bit = UInt64(1) << slot
        bits &= ~bit
        guard let word = presentedSlot(i, slot: slot),
          cache.push(cpu: cpu, typeID: typeID, sizeClass: sizeClass, pointer: word)
        else {
          if slabs[i].ready == 0 { unlinkAvailable(i) }
          return moved
        }
        consumeReadyBit(i, bit: bit)
        slabs[i].cached |= bit
        moved += 1
      }
    }
    return moved
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private mutating func activateCached(_ word: UInt, typeID: UInt64, sizeClass: Int)
    -> UnsafeMutableRawPointer? {
    guard let found = cachedLocation(word, typeID: typeID, sizeClass: sizeClass) else { return nil }
    slabs[found.slab].cached &= ~found.bit
    slabs[found.slab].live |= found.bit
    let untagged = policy == .synchronousMTE ? HeapTags.untag(word) : word
    guard let pointer = unsafe UnsafeMutableRawPointer(bitPattern: untagged) else { return nil }
    unsafe clear(pointer, count: Int(slabs[found.slab].sizeClass))
    return unsafe UnsafeMutableRawPointer(bitPattern: word)
  }

  /// Small-allocation front end required by §14.4. A cache hit is activated
  /// without changing its type bucket; a miss first refills from quarantine-
  /// released ready slots and only then falls back to the owning zone.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  @unsafe public mutating func allocateCached(
    size: Int, alignment: Int, typeID: UInt64, cpu: Int, cache: inout PerCPUCaches
  ) -> UnsafeMutableRawPointer? {
    guard let stride = allocationStride(size: size, alignment: alignment), typeID != 0 else {
      return nil
    }
    let sizeClass = Int(stride)
    if let word = cache.pop(cpu: cpu, typeID: typeID, sizeClass: sizeClass) {
      return unsafe activateCached(word, typeID: typeID, sizeClass: sizeClass)
    }
    _ = unsafe refillCache(cpu: cpu, typeID: typeID, sizeClass: sizeClass, cache: &cache)
    if let word = cache.pop(cpu: cpu, typeID: typeID, sizeClass: sizeClass) {
      return unsafe activateCached(word, typeID: typeID, sizeClass: sizeClass)
    }
    return unsafe allocate(size: size, alignment: alignment, typeID: typeID)
  }

  /// Freeze a batch before starting its external quarantine/grace interval.
  /// Subsequent frees can only enter the next batch.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func beginQuarantine() -> HeapQuarantineBatch? {
    guard !inFlight, epoch < .max else { return nil }
    var any = false
    var visits = 0
    // Every iteration unlinks the current pending head, so the walk costs the
    // number of slabs in this batch rather than every provisioned slab.
    while pendingSlabHead >= 0 {
      let slab = pendingSlabHead
      visits += 1
      unlinkPendingSlabHead()
      guard slabs[slab].pending != 0 else { continue }
      slabs[slab].draining = slabs[slab].pending
      slabs[slab].pending = 0
      linkDrainingSlab(slab)
      any = true
    }
    lastQuarantineBeginVisits = visits
    guard any else { return nil }
    inFlight = true
    epoch += 1
    return unsafe HeapQuarantineBatch(owner: UInt(bitPattern: slabs.baseAddress!), serial: epoch)
  }

  /// Called by the quarantine owner, once its grace interval for this exact
  /// arena/batch has elapsed. Never drain merely because allocation failed.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public mutating func completeQuarantine(_ ticket: HeapQuarantineBatch) -> Bool {
    guard inFlight, epoch == ticket.serial, unsafe ticket.owner == UInt(bitPattern: slabs.baseAddress!)
    else { return false }
    var visits = 0
    while drainingSlabHead >= 0 {
      let slab = drainingSlabHead
      visits += 1
      unlinkDrainingSlabHead()
      markReady(slab, bits: slabs[slab].draining)
      slabs[slab].draining = 0
    }
    lastQuarantineCompleteVisits = visits
    inFlight = false
    return true
  }
}
