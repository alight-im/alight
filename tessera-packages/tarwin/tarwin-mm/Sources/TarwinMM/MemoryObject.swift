import KCore

public enum MemoryObjectKind: UInt8, Equatable, Sendable {
  case empty = 0
  case anonymous = 1
  case file = 2
  case clone = 3
  case physical = 4
  case contiguous = 5
  case code = 6
  /// A window whose entries write through to another memory object. Shared is
  /// a view kind, not a backing kind; backing remains anonymous/file/clone/
  /// physical/contiguous/code in the target object.
  case shared = 7
}

/// The only clients permitted to create physical memory objects. The handle
/// type determines which DeviceKit or firmware owner may consume it; anonymous
/// RAM and DMA-contiguous memory never use this authority.
public enum PhysicalMemoryUse: UInt8, Equatable, Sendable {
  case mmioRange = 1
  case firmwareTable = 2
}

public typealias MemoryCachePolicy = KCore.MemoryCachePolicy

/// Greatest page count admitted by the §32 memory-object byte-size limit for
/// one architecture page size: exactly 2^46 bytes. Capacity smaller than this
/// is ordinary fixed-storage resource exhaustion; capacity above it is never
/// a valid memory-object configuration.
// Invariant: each buffer is the caller's, valid for its count for the
// duration of the call, or this structure's own storage, fixed for its life.
// Every position and byte count used comes from those counts or from the
// structure's page geometry, so no access leaves them.
public func memoryObjectPageLimit(pageSize: Int) -> Int? {
  switch pageSize {
  case 4096: return 1 << 34
  case 16384: return 1 << 32
  default: return nil
  }
}

public struct MemoryObjectHandle: Equatable, Sendable {
  public let slot: Int
  /// Generation is composition metadata: exact backing-coordination keys and
  /// reacquisition inside the memory owner need it, but it is not part of the
  /// user handle interface.
  let generation: UInt64

  init(slot: Int, generation: UInt64) {
    self.slot = slot
    self.generation = generation
  }

  /// Generation-qualified identity used by backing coordination. The value
  /// is not a capability by itself: every use is still validated against the
  /// live object record, and a stale generation names nothing.
  public var coordinationGeneration: UInt64 { generation }

  /// Rebuild the kernel-internal handle named by backing-coordination
  /// evidence. `objectEvidence` is the nonzero slot encoding carried by
  /// `VirtBackingIdentity`; nil when it is zero, negative or unrepresentable.
  /// The memory owner still validates slot and generation before use, so a
  /// reconstructed stale handle can never resurrect a destroyed object.
  public init?(coordinationObject objectEvidence: UInt64, generation: UInt64) {
    guard objectEvidence != 0, objectEvidence <= UInt64(Int.max) + 1 else { return nil }
    self.init(slot: Int(objectEvidence - 1), generation: generation)
  }
}

/// Opaque identity of one resident physical frame, valid only while an object
/// entry continues to hold that frame. Equality lets a process integrator
/// deduplicate clone/slice aliases before applying cross-process ownership.
public struct ResidentPage: Equatable, Sendable {
  fileprivate let frame: Int
}

/// The exact backing storage one logical object page resolves to (section
/// 13.5, MM-245). This is coordination evidence rather than a fault action:
/// two entries reporting the same storage generation share backing exactly,
/// and a generation that has been reclaimed and reissued never compares
/// equal to the one it replaced. `tagged` is the logical memory-tag state
/// the backing layer preserves: compressed and swap storage carry it with
/// the page, while for resident frames and file leases the tag state is a
/// property of the mapping's heap policy rather than of backing storage, so
/// it is reported false here and supplied by the integrator.
/// Result of attaching object ownership to a swap frame that was published
/// non-destructively. The transaction's failure cases are distinct because
/// they decide whether abandoning the publication is still safe: invalid
/// compressed backing and reference-capacity failure leave the publication's
/// initial transaction reference untouched, while an already consumed
/// publication may belong to live objects and must never be abandoned.
public enum CompressedSwapAdoption: Equatable, Sendable {
  /// Every validated compressed owner now names the swap slot. The count is
  /// object backing references, including clone-shared references.
  case adopted(owners: Int)
  /// The compressed block, its owner chain, its frame metadata or its exact
  /// reference cardinality is not the publication's source. The publication
  /// remains a complete unpublished transaction and may be abandoned.
  case invalidCompressedBacking
  /// The slot is absent or the ledger metadata/nonce is not exactly the
  /// publication being adopted. Nothing was changed.
  case invalidPublication
  /// The exact publication is active but no longer carries only the initial
  /// transaction reference. Some owner has already consumed it, so aborting
  /// it would destroy memory; this is composition-invariant evidence.
  case publicationAlreadyConsumed
  /// Retaining one ledger reference per compressed owner would overflow or
  /// otherwise be refused. The publication remains exactly as published.
  case referenceCapacity
}

public struct MemoryBackingIdentity: Equatable, Sendable {
  public enum Storage: UInt8, Equatable, Sendable {
    /// An anonymous hole the fault fills with zeroed memory.
    case demandZero = 1
    /// A file-backed hole whose bytes the pager has not supplied.
    case fileHole = 2
    /// One frame slot of the object space's frame memory.
    case residentFrame = 3
    /// One compressed block, exact by segment identity, mutation serial and
    /// slot inside `compressed`.
    case compressedBlock = 4
    /// One swap generation: a slot is reused after reclamation, so the nonce
    /// is part of the identity.
    case swapSlot = 5
    /// One pinned file-cache lease.
    case fileLease = 6
  }
  public let storage: Storage
  /// Frame slot of `.residentFrame` storage; -1 otherwise. `exclusive` is
  /// true when this entry is the frame's only owner: a write may then use
  /// the frame without a copy even if it once arrived through a clone.
  public let frame: Int
  public let exclusive: Bool
  /// Exact compressed-block reference of `.compressedBlock` storage.
  public let compressed: CompressedPage?
  public let swapSlot: Int
  public let swapNonce: UInt64
  public let leaseToken: UInt64
  public let leasePhysical: UInt64
  public let leaseWritable: Bool
  public let leaseDirty: Bool
  public let tagged: Bool

  public init(
    storage: Storage, frame: Int, exclusive: Bool, compressed: CompressedPage?,
    swapSlot: Int, swapNonce: UInt64,
    leaseToken: UInt64, leasePhysical: UInt64, leaseWritable: Bool, leaseDirty: Bool,
    tagged: Bool
  ) {
    self.storage = storage
    self.frame = frame
    self.exclusive = exclusive
    self.compressed = compressed
    self.swapSlot = swapSlot
    self.swapNonce = swapNonce
    self.leaseToken = leaseToken
    self.leasePhysical = leasePhysical
    self.leaseWritable = leaseWritable
    self.leaseDirty = leaseDirty
    self.tagged = tagged
  }
}

/// Run one compressed-segment operation against the exact issuer of
/// `reference`. The primary remains the fast path of the legacy one-segment
/// API. Any other identity must resolve through the composition's fixed
/// population; substituting a different segment is never valid because slot
/// and mutation serial are meaningful only under the issuing identity. The
/// answer is optional rather than a boolean confusion case: nil means the
/// composition owns no issuer, while the operation's own result is preserved
/// exactly when the issuer exists.
// Invariant: `primary` is the caller's live segment for the duration of the
// call; every population pointer names caller-pinned segment storage with
// the same serialized lifetime. The operation runs synchronously inside
// that lifetime and is never stored.
private func withCompressedPool<Result>(
  for reference: CompressedPage,
  primary: inout CompressedSegment,
  population: CompressedPoolReferences?,
  operation: (inout CompressedSegment) -> Result
) -> Result? {
  if reference.segmentIdentity == primary.identity { return operation(&primary) }
  guard let segment = unsafe population?.pool(forIdentity: reference.segmentIdentity) else { return nil }
  return unsafe operation(&segment.pointee)  // Invariant: population lookup returns composition-pinned segment storage valid for this synchronous operation.
}

private func compressedReferenceValid(
  _ reference: CompressedPage, primary: inout CompressedSegment,
  population: CompressedPoolReferences?
) -> Bool {
  withCompressedPool(for: reference, primary: &primary, population: population) {
    $0.codec(reference) != nil
  } ?? false
}

private func retainCompressedReference(
  _ reference: CompressedPage, primary: inout CompressedSegment,
  population: CompressedPoolReferences?
) -> Bool {
  withCompressedPool(for: reference, primary: &primary, population: population) {
    $0.retain(reference)
  } ?? false
}

private func discardCompressedReference(
  _ reference: CompressedPage, primary: inout CompressedSegment,
  population: CompressedPoolReferences?
) -> Bool {
  withCompressedPool(for: reference, primary: &primary, population: population) {
    $0.discard(reference)
  } ?? false
}

public struct MemoryObjectRecord {
  fileprivate var kind = MemoryObjectKind.empty
  fileprivate var pages = 0
  fileprivate var generation: UInt64 = 0
  fileprivate var physicalBase: UInt64 = 0
  fileprivate var physicalUse: PhysicalMemoryUse?
  fileprivate var cachePolicy = MemoryCachePolicy.writeBack
  fileprivate var cachePolicyGeneration: UInt64 = 0
  fileprivate var purge = PurgeState(isVolatile: false, lost: false)
  fileprivate var sealed = false
  fileprivate var fileObject: UInt64 = 0
  fileprivate var fileSize: UInt64 = 0
  /// Absolute file offset of page zero in a private file window.
  fileprivate var fileOffset: UInt64 = 0
  fileprivate var fileLastAccess = -1
  fileprivate var fileAccessStride: UInt64 = 0
  fileprivate var fileAccessPattern = FileAccessPattern.random
  /// Next record in the empty-object list while `kind` is empty; -1 ends it.
  fileprivate var freeNext = -1
  /// Number of shared-slice entries targeting this object. A positive count
  /// is an ownership reference: the object cannot be finalized while any
  /// window still aliases its entries.
  fileprivate var sliceReferences: UInt64 = 0
  /// Intrusive membership in the volatile-object reclamation list. The list
  /// is doubly linked because marking nonvolatile, sealing and finalization
  /// remove arbitrary members without scanning unrelated objects.
  fileprivate var volatileLinked = false
  fileprivate var volatilePrevious = -1
  fileprivate var volatileNext = -1
  /// Shared-view membership for one cache-policy domain. The head is used only
  /// on the backing owner; the remaining links and owner identity are used on
  /// each shared view. Keeping membership in the fixed object records makes
  /// policy updates proportional to live views of that backing, never to
  /// unrelated objects in the space.
  fileprivate var cachePolicySharedHead = -1
  fileprivate var cachePolicySharedLinked = false
  fileprivate var cachePolicySharedPrevious = -1
  fileprivate var cachePolicySharedNext = -1
  fileprivate var cachePolicySharedOwner = -1
  /// Entries of this slot the footprint summary currently charges (section
  /// 13.13, MM-223): what lets a mapping of an object nothing is charged
  /// for be counted without reading its pages. Slot state, like the entries
  /// it counts: it outlives the object and is brought to zero by the drain
  /// that follows the object's destruction.
  fileprivate var footprintEntries = 0
  public init() {}
}

public struct MemoryObjectPage {
  fileprivate var page = -1
  fileprivate var compressed: CompressedPage?
  fileprivate var compressedTagged = false
  fileprivate var swapSlot = -1
  fileprivate var swapNonce: UInt64 = 0
  fileprivate var fileLease: UInt64 = 0
  fileprivate var leasePhysical: UInt64 = 0
  fileprivate var leaseDirty = false
  fileprivate var leaseWritable = false
  /// A private file page explicitly reset to zero rather than the file.
  fileprivate var privateZero = false
  /// Backing retired after an uncorrectable memory error. The logical entry
  /// remains so object shape, pins and shared-window ownership stay exact,
  /// but no fault, read, write or reclamation operation may reinterpret the
  /// hole left behind as demand-zero or file data.
  fileprivate var backingFailed = false
  /// Pin count belonging to this object entry. For a shared-slice alias the
  /// count belongs to the slice; the backing lease or frame carries the total.
  fileprivate var filePins: UInt64 = 0
  /// Resident-frame pins belonging to this object entry. MemoryPageSlot.pins
  /// remains the backing-wide DMA wiring count.
  fileprivate var framePins: UInt64 = 0
  /// Live sealed shared slices that protect this backing page.
  fileprivate var writeSealReferences: UInt64 = 0
  /// File-lease DMA pins held through shared-slice aliases of this backing
  /// page. The aggregate is ownership metadata on the backing entry: pin and
  /// unpin update it in the same serialized operation as the owning view's
  /// count, so lease lifetime never scans unrelated objects.
  fileprivate var aliasFilePins: UInt64 = 0
  /// Shared-slice entries targeting this backing page. Unlike backing bytes,
  /// this ownership count survives decommit and volatile discard: a hole in a
  /// live shared window still pins the object's shape against resize.
  fileprivate var aliasReferences: UInt64 = 0
  /// Write-through alias target. Nonnegative object/page means this entry
  /// owns no backing fields itself; every access resolves the target entry.
  fileprivate var aliasObject = -1
  fileprivate var aliasPage = -1
  /// Intrusive membership in the reverse share list of the resident frame
  /// named by `page`. Only backing entries join a list; write-through aliases
  /// never own the frame they resolve to. Entry indexes are global into the
  /// caller-owned entry storage, so a frame can enumerate exactly its sharers
  /// without scanning unrelated objects or pages.
  fileprivate var frameShareLinked = false
  fileprivate var frameSharePrevious = -1
  fileprivate var frameShareNext = -1
  /// Intrusive exact-block hash chain for one compressed reference. Every
  /// entry slot also carries one bucket head whether active or not; that head
  /// is index storage, not payload, and survives payload replacement so live
  /// chains can pass through inactive or reused slots safely.
  fileprivate var compressedLinked = false
  fileprivate var compressedPrevious = -1
  fileprivate var compressedNext = -1
  fileprivate var compressedBucketHead = -1
  /// Intrusive exact-physical-frame hash chain for one file-cache lease.
  /// Independent leases of one cache frame join one chain; as with compressed
  /// ownership, every entry slot carries bucket-head index storage whether or
  /// not its payload currently holds a lease.
  fileprivate var fileLeaseLinked = false
  fileprivate var fileLeasePrevious = -1
  fileprivate var fileLeaseNext = -1
  fileprivate var fileLeaseBucketHead = -1
  /// Intrusive membership in the access-age list of resident compression
  /// candidates. Only backing entries join; write-through aliases neither own
  /// a frame nor consume index membership. The age is duplicated in the node
  /// so unlinking is constant-time even while the frame is being dismantled.
  fileprivate var compressionCandidateLinked = false
  fileprivate var compressionCandidateAge: UInt8 = 0
  /// The node is in the first-in-line list of frozen processes' pages
  /// rather than in an access-age list (§11.1, MM-189).
  fileprivate var compressionCandidateFirst = false
  fileprivate var compressionCandidatePrevious = -1
  fileprivate var compressionCandidateNext = -1
  /// Intrusive membership in the clean unpinned file-lease eviction list.
  /// Only backing entries join; write-through aliases resolve to the backing
  /// entry whose lease they use. Membership lets reclamation find exactly the
  /// file-cache pages it may drop without scanning unrelated objects.
  fileprivate var fileEvictLinked = false
  fileprivate var fileEvictPrevious = -1
  fileprivate var fileEvictNext = -1
  /// Transient mark for one serialized footprint pass. It is not backing
  /// state: a pass clears every mark it can set before returning, so no
  /// allocation or per-pass generation is needed.
  fileprivate var footprintMarked = false
  /// What the footprint summary last charged for this entry (MM-223): a
  /// resident frame nothing else owns, and the stored size of its
  /// compressed block. They change only in `drainFootprintChanges`, so a
  /// reader between two drains sees one consistent charge.
  fileprivate var footprintResident = false
  fileprivate var footprintCompressedBytes: UInt32 = 0
  /// Membership in the list of entries whose backing state no longer
  /// matches that charge.
  fileprivate var footprintPending = false
  fileprivate var footprintPendingNext = -1
  public init() {}
}

@safe
private struct ScratchFrameBuffer: ByteBuffer {
  let bytes: UnsafeMutableBufferPointer<UInt8>
  // Invariant: `bytes` is the caller's scratch frame, valid for its count while
  // this view is used; the codec asks only for offsets below `byteCount()`.
  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 { unsafe UInt64(bytes.count) }
  // Invariant: `bytes` is the caller's scratch frame, valid for its count while
  // this view is used; the codec asks only for offsets below `byteCount()`.
  @_semantics("tarwin.context.any")
  func byteAt(_ offset: UInt64) -> UInt8 { unsafe bytes[Int(offset)] }
  // Invariant: `bytes` is the caller's scratch frame, valid for its count while
  // this view is used; the codec asks only for offsets below `byteCount()`.
  @_semantics("tarwin.context.any")
  mutating func putByte(_ offset: UInt64, value: UInt8) { unsafe bytes[Int(offset)] = value }
}

/// Caller-injected file pager binding: pin one file-cache page lease for a
/// file object identity at a page-aligned offset, valid byte count, page size
/// and access type. The closure owns all TRFS interaction; the memory manager
/// only validates and holds the lease. A lease with token zero is a pin
/// failure.
public typealias FilePagePin = (
  _ object: UInt64, _ offset: UInt64, _ validBytes: UInt64, _ pageSize: UInt64, _ write: Bool
) -> FilePageLease

/// Release one file-cache lease. `dirty` reports whether the page was written
/// while leased, which is exactly the pager's writeback discipline.
public typealias FilePageUnpin = (_ token: UInt64, _ dirty: Bool) -> Void

/// Atomically upgrade one read lease to the pager's exclusive writable lease.
/// The token and frame identity are preserved. This is a distinct operation
/// because unpinning before unmapping/TLB invalidation would violate lease
/// lifetime; write access must never be implemented as release-plus-repin.
public typealias FilePageUpgrade = (_ token: UInt64) -> FilePageLease

/// Marker for "no order" in the per-frame buddy and reservation fields.
private let noOrder: UInt8 = 0xff

/// Largest free block the ordinary frame pool keeps whole: 2^18 frames, the
/// 1 GiB large page of the 4 KiB-page architectures (§13.2).
public let ordinaryFrameMaximumOrder = 18

/// Largest extent a fault may set frames aside for: 2^9 frames, the 2 MiB
/// large page of the 4 KiB-page architectures. Breaking a reservation
/// visits its frames, so this bounds that work.
public let largePageReservationMaximumOrder = 9

/// Node marker used when firmware owns no whole frame extent. It never
/// collides with a valid node because section 32 caps the machine at 64.
private let memoryNodeUnowned: UInt8 = 0xff

/// One ordinary-pool class per firmware memory node, plus one class for
/// frames no range owns wholly. Section 32 bounds the first part at 64.
private let ordinaryMemoryClassCount = 65

/// Number of buddy orders, 0 through `ordinaryFrameMaximumOrder`.
private let ordinaryMemoryOrderCount = 19

/// Where a faulting page sits in the smallest transparent large-page extent
/// of its mapping (§13.2): the object page that maps the extent's first
/// base page, and the extent's size as a power of two of base pages. The
/// fault entry derives it from the mapping; the frame pool uses it to put
/// the page's frame where the extent can later become one large page.
public struct LargePagePlacement: Equatable, Sendable {
  public let firstPage: Int
  public let order: UInt8
  public init(firstPage: Int, order: UInt8) {
    self.firstPage = firstPage
    self.order = order
  }
}

public struct MemoryPageSlot {
  fileprivate var references = 0
  fileprivate var pins = 0
  fileprivate var dirty = false
  fileprivate var accessAge: UInt8 = 0
  /// Set while the frame belongs to a frozen process and nothing has used it
  /// since the freeze: reclamation takes such frames before any other
  /// (§11.1, MM-189). Any access clears it.
  fileprivate var reclaimFirst = false
  /// Next slot in the ordinary free-page list while `references` is zero;
  /// -1 terminates the list. Reserved and physical frames never join it.
  fileprivate var ordinaryFreeNext = -1
  fileprivate var ordinaryFreePrevious = -1
  /// Order of the free buddy block this frame heads, or `noOrder` when the
  /// frame is not the head of a free block (in use, inside a larger free
  /// block, or set aside in a large-page reservation).
  fileprivate var freeOrder: UInt8 = noOrder
  /// Large-page reservation record, live only at the first frame of a
  /// partially populated reservation: its order, the entry index of the
  /// extent's first object page, the frames of the block now in use, and
  /// the links of the key hash chain and of the age list.
  fileprivate var reservationOrder: UInt8 = noOrder
  fileprivate var reservationKey = -1
  fileprivate var reservationPopulated = 0
  fileprivate var reservationHashNext = -1
  fileprivate var reservationOlder = -1
  fileprivate var reservationNewer = -1
  /// Head of the reservation hash bucket this slot stands for. Index
  /// storage, valid whatever state the frame itself is in.
  fileprivate var reservationBucketHead = -1
  /// Length of a free contiguous-reserve run, duplicated at its first and
  /// last frame so release can merge both neighbours in constant time.
  fileprivate var contiguousRunLength = 0
  /// AVL links used only at the first frame of a free contiguous run. The
  /// tree is keyed by run length and then address, so allocation lower-bounds
  /// the required length instead of scanning unrelated holes.
  fileprivate var contiguousLeft = -1
  fileprivate var contiguousRight = -1
  fileprivate var contiguousHeight: UInt8 = 0
  /// Head entry index of the reverse share list for this resident frame.
  /// The list length is exactly `references` while entries own the frame.
  fileprivate var frameShareHead = -1
  /// Firmware memory node owning this frame slot, or `memoryNodeUnowned`
  /// when no topology range owns the whole frame. With no topology installed
  /// every frame carries node zero, which is also the single untopologized
  /// allocation class.
  fileprivate var memoryNode: UInt8 = 0
  /// Permanently withdrawn after memory-health evacuation. A retired frame
  /// is outside every free list and reservation and is never reused, even
  /// though its slot remains in the caller-owned physical frame array.
  fileprivate var healthRetired = false
  /// Intrusive links in this frame's fixed access-age list. They are live
  /// exactly while `references` is nonzero, so aging walks resident frames
  /// rather than provisioned physical-memory capacity.
  fileprivate var residentAgeLinked = false
  fileprivate var residentAgeBucket: UInt8 = 0
  fileprivate var residentAgePrevious = -1
  fileprivate var residentAgeNext = -1
  fileprivate var tags = InlineArray<512, UInt8>(repeating: 0)
  public init() {}
}

/// Physical-memory allocator index in caller-owned storage. The space owns
/// no heap memory, so even the free-list head and count live outside the
/// noncopyable space value. Initialization builds the index once; allocation
/// and release then update it with each page operation.
public struct MemoryObjectSpaceIndex {
  /// Heads of the ordinary pool's free buddy blocks by memory class and
  /// order. The index is `memoryClass * 19 + order`; without node topology
  /// class zero is the whole pool, preserving the original one-list-per-order
  /// layout at the same positions. There are 1235 entries: the 64 section-32
  /// nodes plus the unowned-memory class, times orders 0 through 18.
  public fileprivate(set) var ordinaryFreeHeads = InlineArray<1235, Int>(repeating: -1)
  /// Per-memory-class masks of nonempty free orders. The class count is
  /// fixed by section 32, so selection never scans memory-sized state.
  public fileprivate(set) var ordinaryFreeNodeOrders = InlineArray<65, UInt32>(repeating: 0)
  /// Number of memory classes whose list is nonempty at each order. This is
  /// the aggregate-mask reference count: setting and clearing
  /// `ordinaryFreeOrders` stays constant time while free blocks move.
  public fileprivate(set) var ordinaryFreeOrderClassCounts = InlineArray<19, UInt8>(repeating: 0)
  /// Mask of orders with a free block in at least one memory class.
  public fileprivate(set) var ordinaryFreeOrders: UInt32 = 0
  /// Serialized allocation placement hint: a firmware memory node number,
  /// or -1 while no thread-local first-touch placement is active. It lives
  /// in the caller-owned index because `MemoryObjectSpace` operations are
  /// borrowing even though backing state is mutable under memory
  /// serialization.
  public fileprivate(set) var allocationNode = -1
  /// Ordinary frames not in use: free buddy blocks plus the frames of
  /// large-page reservations nobody has touched yet.
  public fileprivate(set) var ordinaryFreeCount = 0
  /// Ordinary frames permanently withdrawn by memory-health evacuation.
  /// They are neither free nor resident; the total ordinary supply is the
  /// architecture's frames minus this count.
  public fileprivate(set) var healthRetiredFrameCount = 0
  /// Partially populated large-page reservations, oldest first, and the
  /// unused frames they hold. Those frames stay counted as free: a
  /// reservation is broken the moment the buddy lists cannot serve a frame.
  public fileprivate(set) var reservationOldest = -1
  public fileprivate(set) var reservationNewest = -1
  public fileprivate(set) var reservationCount = 0
  public fileprivate(set) var reservedFreeFrames = 0
  /// Reservations broken by the most recent frame allocation, and hash
  /// chain nodes its reservation lookup visited.
  public fileprivate(set) var lastReservationsBroken = 0
  /// Buddy list insertions and removals made by the most recent frame
  /// allocation or release: the evidence that neither grows with the pool.
  public fileprivate(set) var lastFrameListSteps = 0
  public fileprivate(set) var lastReservationLookupVisits = 0
  public fileprivate(set) var objectFreeHead = -1
  public fileprivate(set) var objectFreeCount = 0
  /// Root of the contiguous-reserve free-run AVL; nodes are run-head page
  /// slots. -1 means no reserve run is free.
  public fileprivate(set) var contiguousFreeRoot = -1
  /// Head, tail and cardinality of live unsealed volatile objects. Reclaim
  /// scans this exact class rather than every object in the space; the tail
  /// makes rotation of a refused victim constant-time.
  public fileprivate(set) var volatileObjectHead = -1
  public fileprivate(set) var volatileObjectTail = -1
  public fileprivate(set) var volatileObjectCount = 0
  /// Number of volatile-list objects inspected by the last candidate or
  /// reclaim-step scan. This is conformance evidence, not reclaimed state.
  public fileprivate(set) var lastVolatileObjectVisits = 0
  /// Owner plus live shared views inspected by the last cache-policy domain
  /// update. Because membership is intrusive, this count is independent of
  /// unrelated objects and views in the space.
  public fileprivate(set) var lastCachePolicyObjectVisits = 0
  /// Reverse-share entries inspected by the last contiguous copy-on-write
  /// retargeting operation. This is conformance evidence that the operation
  /// is proportional to sharers of the written frame, not object history.
  public fileprivate(set) var lastContiguousCowShareVisits = 0
  /// Cardinality of entries that own compressed-block references. Exact
  /// compressed-block hash bucket heads are distributed through the fixed
  /// entry records themselves, so lookup needs no side allocation.
  public fileprivate(set) var compressedEntryCount = 0
  /// Hash-chain entries inspected by the most recent candidate owner lookup.
  /// Pool cold-block selection is indexed separately by compressed access age.
  public fileprivate(set) var lastCompressedCandidateVisits = 0
  /// Cursor candidates examined by the most recent compressed owner or swap
  /// retry scan. The count is capped by the fixed retry quantum and, for a
  /// pool-wide scan, the fixed segment population; it never grows with
  /// compressed-storage capacity or history.
  public fileprivate(set) var lastCompressedCandidateAttempts = 0
  /// Exact compressed-owner references migrated by the most recent swap-out,
  /// and hash-chain nodes inspected while validating and retargeting them.
  /// These are conformance evidence that shared swap-out is proportional to
  /// the block's owners, never to unrelated compressed blocks or objects.
  public fileprivate(set) var lastSwapOutCompressedOwners = 0
  public fileprivate(set) var lastSwapOutCompressedOwnerVisits = 0
  /// Cardinality of entries that own file-cache leases. Exact lease bucket
  /// heads are distributed through the fixed entry records themselves, so
  /// reverse physical-frame lookup needs no side allocation.
  public fileprivate(set) var fileLeaseEntryCount = 0
  /// Hash-chain entries inspected by the most recent lease-owner lookup.
  public fileprivate(set) var lastFileLeaseOwnerVisits = 0
  /// Heads of the 256 fixed access-age lists for resident compression
  /// candidates. Age is architecturally a UInt8 in this memory manager, so
  /// candidate selection is bounded by the age domain rather than memory or
  /// object cardinality.
  public fileprivate(set) var compressionAgeHeads = InlineArray<256, Int>(repeating: -1)
  /// Cardinality of entries currently linked in `compressionAgeHeads` or
  /// in the first-in-line list.
  public fileprivate(set) var compressionCandidateCount = 0
  /// Head and cardinality of the first-in-line candidate list: exclusively
  /// owned resident pages of frozen processes, compressed before any page
  /// of the access-age lists whatever its age (§11.1, MM-189).
  public fileprivate(set) var firstInLineCandidateHead = -1
  public fileprivate(set) var firstInLineCandidateCount = 0
  /// Indexed entries inspected by the most recent resident compression
  /// candidate search. This is conformance evidence, not backing state.
  public fileprivate(set) var lastCompressionCandidateVisits = 0
  /// Head, tail and cardinality of clean unpinned file-cache lease entries
  /// eligible for reclamation. The tail lets one refused translation
  /// revocation rotate behind the other candidates instead of blocking them.
  public fileprivate(set) var cleanFileEvictHead = -1
  public fileprivate(set) var cleanFileEvictTail = -1
  public fileprivate(set) var cleanFileEvictCount = 0
  /// Indexed entries inspected by the most recent clean-file eviction scan.
  public fileprivate(set) var lastCleanFileEvictVisits = 0
  /// Heads and cardinality of the 256 fixed access-age lists for resident
  /// frames. Aging therefore costs in live frames, never in provisioned but
  /// free physical-memory slots.
  public fileprivate(set) var residentAgeHeads = InlineArray<256, Int>(repeating: -1)
  public fileprivate(set) var residentAgeCount = 0
  /// Frames inspected by the most recent aging epoch. This is conformance
  /// evidence, not backing state.
  public fileprivate(set) var lastResidentAgeVisits = 0
  /// Entries whose backing state differs from what the footprint summary
  /// charges for them, and how many: the whole work of the next drain.
  public fileprivate(set) var footprintPendingHead = -1
  public fileprivate(set) var footprintPendingCount = 0
  public init() {}
}

/// Maximum volatile objects one legacy reclaim step or purge batch may
/// select. The bound belongs to the memory owner because it is also the
/// rotation discipline of the intrusive volatile class: every mechanism using
/// that class agrees on the same fixed object quantum rather than scanning a
/// machine-scale population while holding memory serialization.
public func volatileReclaimObjectQuantum() -> UInt32 { 32 }

/// Copy-on-write memory-object storage over caller-owned physical page slots.
/// Object records, per-object page entries and page bytes are separate, so a
/// dangling payload pointer never carries object metadata or a reference count.
/// The object capacity is fixed when the space is constructed; resize changes
/// only the visible length inside that capacity. The contiguous-reserve bitmap
/// is fixed at boot and borrowed read-only for the space's lifetime.
@safe
public struct MemoryObjectSpace: ~Copyable {
  private let objects: RecordTable<MemoryObjectRecord>
  private let entries: RecordTable<MemoryObjectPage>
  private let pages: RecordTable<MemoryPageSlot>
  private let bytes: UnsafeMutableRawBufferPointer
  private let index: RecordCell<MemoryObjectSpaceIndex>
  private let contiguousReserve: UnsafeBufferPointer<UInt64>?
  private let physicalMemory: UnsafeBufferPointer<UInt64>?
  /// Firmware memory-node topology and the physical address of frame slot
  /// zero. The topology is a value whose record tables are caller-pinned for
  /// the machine lifetime; installation at construction is what lets free
  /// blocks start out node-uniform without a later memory-sized rebuild.
  private let nodeTopology: MemoryNodeTopology?
  private let frameBase: UInt64
  public let pageCapacity: Int
  public let pageSize: Int

  /// Construct the fixed object space over caller-owned records and frame
  /// bytes. `frameBase` is the physical address translations and memory
  /// topology assign to frame slot zero; it is not the host or direct-map
  /// address of `bytes`. With `nodeTopology`, every frame's node is classified
  /// once at construction and the ordinary buddy pool is built node-uniform:
  /// allocation can choose the faulting thread's local node and fall back by
  /// firmware distance without scanning memory. The topology value borrows
  /// the same caller-pinned tables it was validated over, so those tables
  /// must live at least as long as this space, exactly like the object and
  /// frame storage. Without topology the pool keeps one deterministic
  /// machine-wide allocator and every placement hint is absent.
  ///
  /// A topology is refused when `frameBase` is not frame-aligned or the whole
  /// frame extent leaves the architectural physical-address range. Memory a
  /// topology range does not wholly cover remains allocatable, but only after
  /// every node in distance order because it has no honest local affinity.
  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init?(
    objects: UnsafeMutableBufferPointer<MemoryObjectRecord>,
    entries: UnsafeMutableBufferPointer<MemoryObjectPage>,
    pages: UnsafeMutableBufferPointer<MemoryPageSlot>,
    bytes: UnsafeMutableRawBufferPointer,
    index: UnsafeMutablePointer<MemoryObjectSpaceIndex>,
    pageCapacity: Int, pageSize: Int,
    contiguousReserve: UnsafeBufferPointer<UInt64>? = nil,
    physicalMemory: UnsafeBufferPointer<UInt64>? = nil,
    nodeTopology: MemoryNodeTopology? = nil, frameBase: UInt64 = 0
  ) {
    guard let pageLimit = memoryObjectPageLimit(pageSize: pageSize),
      objects.count > 0, pageCapacity > 0, pageCapacity <= pageLimit,
      pages.count > 0, pageSize == 4096 || pageSize == 16384
    else { return nil }
    let (requiredEntries, entriesOverflow) = objects.count.multipliedReportingOverflow(by: pageCapacity)
    let (requiredBytes, bytesOverflow) = pages.count.multipliedReportingOverflow(by: pageSize)
    guard !entriesOverflow, entries.count == requiredEntries,
      !bytesOverflow, bytes.count == requiredBytes,
      UInt(bitPattern: bytes.baseAddress) % UInt(pageSize) == 0
    else { return nil }
    if let contiguousReserve = unsafe contiguousReserve {
      guard unsafe Self.validPageBitmap(contiguousReserve, pages: pages.count) else { return nil }
    }
    if let physicalMemory = unsafe physicalMemory {
      guard unsafe Self.validPageBitmap(physicalMemory, pages: pages.count) else { return nil }
    }
    if let contiguousReserve = unsafe contiguousReserve, let physicalMemory = unsafe physicalMemory {
      for word in contiguousReserve.indices {
        guard unsafe contiguousReserve[word] & physicalMemory[word] == 0 else { return nil }
      }
    }
    if nodeTopology != nil {
      let physicalBytes = UInt64(requiredBytes)
      guard alignedTo(frameBase, alignment: UInt64(pageSize)),
        validExtent(frameBase, length: physicalBytes),
        frameBase + physicalBytes <= physicalMemoryAddressLimit
      else { return nil }
    }
    for i in objects.indices { unsafe objects[i] = MemoryObjectRecord() }
    for i in entries.indices { unsafe entries[i] = MemoryObjectPage() }
    for i in pages.indices {
      unsafe pages[i] = MemoryPageSlot()
      if let nodeTopology {
        let physical = frameBase + UInt64(i * pageSize)
        if let node = nodeTopology.node(forMemoryBase: physical, length: UInt64(pageSize)) {
          unsafe pages[i].memoryNode = UInt8(node)
        } else {
          unsafe pages[i].memoryNode = memoryNodeUnowned
        }
      }
    }
    unsafe index.pointee = MemoryObjectSpaceIndex()
    var objectFreeHead = -1
    for object in stride(from: objects.count - 1, through: 0, by: -1) {
      unsafe objects[object].freeNext = objectFreeHead
      objectFreeHead = object
    }
    unsafe index.pointee.objectFreeHead = objectFreeHead
    unsafe index.pointee.objectFreeCount = objects.count
    unsafe index.pointee.volatileObjectHead = -1
    unsafe index.pointee.volatileObjectCount = 0
    unsafe index.pointee.lastVolatileObjectVisits = 0
    unsafe index.pointee.lastCachePolicyObjectVisits = 0
    unsafe index.pointee.lastContiguousCowShareVisits = 0
    unsafe index.pointee.compressedEntryCount = 0
    unsafe index.pointee.lastCompressedCandidateVisits = 0
    unsafe index.pointee.fileLeaseEntryCount = 0
    unsafe index.pointee.lastFileLeaseOwnerVisits = 0
    unsafe index.pointee.residentAgeHeads = InlineArray<256, Int>(repeating: -1)
    unsafe index.pointee.residentAgeCount = 0
    unsafe index.pointee.lastResidentAgeVisits = 0
    for age in 0..<256 { unsafe index.pointee.compressionAgeHeads[age] = -1 }
    unsafe index.pointee.compressionCandidateCount = 0
    unsafe index.pointee.firstInLineCandidateHead = -1
    unsafe index.pointee.firstInLineCandidateCount = 0
    unsafe index.pointee.lastCompressionCandidateVisits = 0
    unsafe index.pointee.cleanFileEvictHead = -1
    unsafe index.pointee.cleanFileEvictTail = -1
    unsafe index.pointee.cleanFileEvictCount = 0
    unsafe index.pointee.lastCleanFileEvictVisits = 0
    self.objects = unsafe RecordTable(objects)
    self.entries = unsafe RecordTable(entries)
    self.pages = unsafe RecordTable(pages)
    unsafe self.bytes = bytes
    self.index = unsafe RecordCell(index)
    unsafe self.contiguousReserve = contiguousReserve
    unsafe self.physicalMemory = physicalMemory
    self.nodeTopology = nodeTopology
    self.frameBase = frameBase
    self.pageCapacity = pageCapacity
    self.pageSize = pageSize

    // Ordinary frames enter the buddy lists as the largest aligned blocks
    // each run of them holds, highest address first so the lists hand out
    // the lowest addresses first. A node transition ends the run even when
    // the frames are physically contiguous: free blocks are node-uniform,
    // so later buddy merges never manufacture a local block that crosses
    // into remote memory.
    var runEnd = -1
    var runNode: UInt8 = 0
    for page in stride(from: pages.count - 1, through: -1, by: -1) {
      let ordinary = page >= 0 && pageOrdinary(page)
      let node = ordinary ? pages[page].memoryNode : memoryNodeUnowned
      if ordinary && runEnd < 0 {
        runEnd = page + 1
        runNode = node
      }
      if (!ordinary || node != runNode) && runEnd >= 0 {
        var end = runEnd
        let start = page + 1
        unsafe index.pointee.ordinaryFreeCount += end - start
        while end > start {
          var order = min(end.trailingZeroBitCount, ordinaryFrameMaximumOrder)
          while 1 << order > end - start { order -= 1 }
          end -= 1 << order
          linkFreeBlock(end, order: order)
        }
        runEnd = -1
        if ordinary {
          runEnd = page + 1
          runNode = node
        }
      }
    }

    unsafe index.pointee.contiguousFreeRoot = -1
    var runStart = -1
    for page in 0...pages.count {
      let freeRunFrame = page < pages.count && pageReserved(page) && !pagePhysical(page)
      if freeRunFrame && runStart < 0 { runStart = page }
      if !freeRunFrame && runStart >= 0 {
        insertContiguousRun(start: runStart, length: page - runStart)
        runStart = -1
      }
    }
  }

  // Invariant: the bitmap is the caller's, valid for its count during the
  // call. Its count was just checked to equal `words`, and a page count with
  // a remainder makes `words` at least one, so `words - 1` is inside it.
  private static func validPageBitmap(_ bitmap: UnsafeBufferPointer<UInt64>, pages: Int) -> Bool {
    let words = (pages + 63) / 64
    guard bitmap.count == words else { return false }
    let used = pages % 64
    if used != 0 {
      let valid = (UInt64(1) << UInt64(used)) - 1
      guard unsafe bitmap[words - 1] & ~valid == 0 else { return false }
    }
    return true
  }

  private func objectIndex(_ handle: MemoryObjectHandle) -> Int? {
    guard objects.indices.contains(handle.slot),
      objects[handle.slot].generation == handle.generation,
      objects[handle.slot].kind != .empty
    else { return nil }
    return handle.slot
  }

  private func entryIndex(_ object: Int, page: Int) -> Int {
    object * pageCapacity + page
  }

  /// First empty object record from the caller-owned index. The slot is not
  /// claimed until creation can no longer fail, so validation never has to
  /// roll allocator metadata back.
  private func emptyObjectSlot() -> Int? {
    let slot = index.pointee.objectFreeHead
    guard slot >= 0, objects.indices.contains(slot), objects[slot].kind == .empty,
      index.pointee.objectFreeCount != 0, objects[slot].generation != .max
    else { return nil }
    return slot
  }

  /// Claim a previously validated empty object record in constant time.
  private func claimEmptyObject(_ slot: Int) {
    index.pointee.objectFreeHead = objects[slot].freeNext
    index.pointee.objectFreeCount -= 1
    objects[slot].freeNext = -1
  }

  private func volatileKindEligible(_ object: Int) -> Bool {
    objects[object].kind == .anonymous || objects[object].kind == .clone
      || objects[object].kind == .file || objects[object].kind == .contiguous
  }

  /// Link one marked object into the exact volatile reclaim class. Membership
  /// is a state transition, so pressure reclamation never scans nonvolatile
  /// object history. The links live in the caller-owned object record.
  private func linkVolatileObject(_ object: Int) {
    guard objects.indices.contains(object), !objects[object].volatileLinked,
      volatileKindEligible(object), objects[object].purge.isVolatile, !objects[object].sealed
    else { return }
    let old = index.pointee.volatileObjectHead
    objects[object].volatilePrevious = -1
    objects[object].volatileNext = old
    if old >= 0 {
      objects[old].volatilePrevious = object
    } else {
      index.pointee.volatileObjectTail = object
    }
    index.pointee.volatileObjectHead = object
    index.pointee.volatileObjectCount += 1
    objects[object].volatileLinked = true
  }

  private func unlinkVolatileObject(_ object: Int) {
    guard objects.indices.contains(object), objects[object].volatileLinked else { return }
    let previous = objects[object].volatilePrevious
    let next = objects[object].volatileNext
    if previous >= 0 {
      objects[previous].volatileNext = next
    } else {
      index.pointee.volatileObjectHead = next
    }
    if next >= 0 {
      objects[next].volatilePrevious = previous
    } else {
      index.pointee.volatileObjectTail = previous
    }
    if index.pointee.volatileObjectCount == 1 {
      index.pointee.volatileObjectHead = -1
      index.pointee.volatileObjectTail = -1
    }
    objects[object].volatilePrevious = -1
    objects[object].volatileNext = -1
    objects[object].volatileLinked = false
    index.pointee.volatileObjectCount -= 1
  }

  /// Link one flattened shared window into its backing owner's cache-policy
  /// domain. Creation is the only entrance and destruction the only exit, so
  /// policy updates never rediscover views by scanning the object table.
  private func linkCachePolicySharedView(owner: Int, view: Int) {
    guard objects.indices.contains(owner), objects.indices.contains(view), owner != view,
      objects[view].kind == .shared, !objects[view].cachePolicySharedLinked
    else { return }
    let old = objects[owner].cachePolicySharedHead
    objects[view].cachePolicySharedOwner = owner
    objects[view].cachePolicySharedPrevious = -1
    objects[view].cachePolicySharedNext = old
    if old >= 0 { objects[old].cachePolicySharedPrevious = view }
    objects[owner].cachePolicySharedHead = view
    objects[view].cachePolicySharedLinked = true
  }

  /// Remove one shared window from its cache-policy domain before its record
  /// can be reused. The stored owner is immutable while the window lives:
  /// slices are flattened at creation and the owner cannot be finalized while
  /// any slice reference remains.
  private func unlinkCachePolicySharedView(_ view: Int) {
    guard objects.indices.contains(view), objects[view].cachePolicySharedLinked else { return }
    let owner = objects[view].cachePolicySharedOwner
    precondition(objects.indices.contains(owner), "shared cache-policy view owner missing")
    let previous = objects[view].cachePolicySharedPrevious
    let next = objects[view].cachePolicySharedNext
    if previous >= 0 {
      objects[previous].cachePolicySharedNext = next
    } else {
      objects[owner].cachePolicySharedHead = next
    }
    if next >= 0 { objects[next].cachePolicySharedPrevious = previous }
    objects[view].cachePolicySharedOwner = -1
    objects[view].cachePolicySharedPrevious = -1
    objects[view].cachePolicySharedNext = -1
    objects[view].cachePolicySharedLinked = false
  }

  /// Resolve a possibly aliased object page to the object entry that owns its
  /// backing state. Shared slices are flattened at creation, so the loop is
  /// an invariant check rather than the expected representation.
  private func backingLocation(_ object: Int, page: Int) -> (object: Int, page: Int, index: Int)? {
    var currentObject = object
    var currentPage = page
    for _ in 0...objects.count {
      guard objects.indices.contains(currentObject), currentPage >= 0,
        currentPage < objects[currentObject].pages
      else { return nil }
      let index = entryIndex(currentObject, page: currentPage)
      let aliasObject = entries[index].aliasObject
      if aliasObject < 0 { return (currentObject, currentPage, index) }
      guard objects.indices.contains(aliasObject), entries[index].aliasPage >= 0 else { return nil }
      currentObject = aliasObject
      currentPage = entries[index].aliasPage
    }
    return nil
  }

  /// Whether every page in the view can be modified, including through a
  /// shared slice whose backing object has since been sealed.
  public borrowing func permitsWriting(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        !objects[location.object].sealed, entries[location.index].writeSealReferences == 0
      else { return false }
    }
    return true
  }

  /// Whether a file-cache lease is pinned by its owner or a shared slice.
  /// Alias pins are reverse ownership metadata on this backing entry, so the
  /// check is proportional to the page being examined rather than to every
  /// object in the space.
  private func fileLeaseIsPinned(_ object: Int, page: Int) -> Bool {
    let entry = entries[entryIndex(object, page: page)]
    return entry.filePins != 0 || entry.aliasFilePins != 0
  }

  /// Whether shrinking `object` to `newCount` would cut underneath any shared
  /// slice. Aliased pages stay live windows, so the resize is Busy rather
  /// than silently changing them into holes.
  private func aliasBlocksResize(_ object: Int, newCount: Int) -> Bool {
    // Reverse alias ownership lives on the backing entries themselves. The
    // check is therefore proportional to the portion of this object being
    // removed, never to unrelated objects or their pages.
    guard newCount < objects[object].pages else { return false }
    for page in newCount..<objects[object].pages {
      if entries[entryIndex(object, page: page)].aliasReferences != 0 { return true }
    }
    return false
  }

  /// SplitMix-style finalizer. Segment serials are monotonic, so avalanche
  /// mixing keeps sequential compressed blocks from collecting in one fixed
  /// bucket. There is one bucket per entry slot, making collisions independent
  /// of fixed table capacity rather than proportional to object history.
  private static func avalanche(_ input: UInt64) -> UInt64 {
    var value = input
    value ^= value >> 30
    value = value &* 0xbf58_476d_1ce4_e5b9
    value ^= value >> 27
    value = value &* 0x94d0_49bb_1331_11eb
    value ^= value >> 31
    return value
  }

  private func compressedBucket(_ compressed: CompressedPage) -> Int {
    let mixed = compressed.segment ^ (compressed.serial &* 0x9e37_79b9_7f4a_7c15)
      ^ UInt64(UInt(bitPattern: compressed.slot))
    return Int(Self.avalanche(mixed) % UInt64(entries.count))
  }

  /// Remove one entry from its exact compressed-block hash chain. Entry
  /// indexes are global into caller-owned entry storage, so both neighbours
  /// are direct memory references and unlinking never scans the chain.
  private func unlinkCompressedEntry(_ index: Int) {
    guard entries[index].compressedLinked else { return }
    precondition(entries[index].compressed != nil, "linked compressed entry has no block")
    let bucket = compressedBucket(entries[index].compressed!)
    let previous = entries[index].compressedPrevious
    let next = entries[index].compressedNext
    if previous >= 0 {
      entries[previous].compressedNext = next
    } else {
      entries[bucket].compressedBucketHead = next
    }
    if next >= 0 { entries[next].compressedPrevious = previous }
    entries[index].compressedLinked = false
    entries[index].compressedPrevious = -1
    entries[index].compressedNext = -1
    self.index.pointee.compressedEntryCount -= 1
  }

  /// Publish one entry as an owner of its exact compressed block. Clone
  /// entries join the same block chain independently because each object
  /// entry holds one explicit pool reference; write-through aliases never
  /// join because they resolve to that backing entry instead.
  private func linkCompressedEntry(_ index: Int) {
    guard let compressed = entries[index].compressed, entries[index].aliasObject < 0,
      !entries[index].compressedLinked
    else { return }
    let bucket = compressedBucket(compressed)
    let old = entries[bucket].compressedBucketHead
    entries[index].compressedPrevious = -1
    entries[index].compressedNext = old
    if old >= 0 { entries[old].compressedPrevious = index }
    entries[bucket].compressedBucketHead = index
    self.index.pointee.compressedEntryCount += 1
    entries[index].compressedLinked = true
  }

  /// Resolve one compressed block to a live owning object page. Duplicate
  /// entries are exact clone references to the same block; the first live one
  /// is sufficient because recompression converts one reference at a time and
  /// swap-out uses the same chain to retarget every owner exactly.
  // Invariant: the pointer names a record its supplier keeps allocated and
  // initialized for as long as this value is used (the supplier's contract);
  // it is reached only for the duration of this call.
  private func compressedOwner(
    _ compressed: CompressedPage, probes: UnsafeMutablePointer<Int>
  ) -> (object: Int, page: Int)? {
    var entry = entries[compressedBucket(compressed)].compressedBucketHead
    while entry >= 0 {
      unsafe probes.pointee += 1
      let next = entries[entry].compressedNext
      if entries[entry].compressed == compressed {
        let object = entry / pageCapacity
        let page = entry % pageCapacity
        if objects.indices.contains(object), objects[object].kind != .empty,
          page >= 0, page < objects[object].pages
        {
          return (object, page)
        }
      }
      entry = next
    }
    return nil
  }

  /// One live object entry owning `compressed`, generation-qualified for
  /// backing coordination. Clone-shared blocks have several equivalent owners;
  /// any one is a valid representative because backing identity and reverse
  /// translation indexing are keyed by the compressed storage itself. Nil means
  /// the block has no live owner in this object space. The scan visits only
  /// the block's exact owner hash chain, never unrelated compressed history.
  public borrowing func compressedOwnerReference(
    _ compressed: CompressedPage
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    var probes = 0
    guard let owner = unsafe compressedOwner(compressed, probes: &probes),  // Invariant: the scan only reads object storage owned by this object space, and `probes` is a local borrowed for the call.
      objects.indices.contains(owner.object)
    else { return nil }
    return (
      MemoryObjectHandle(
        slot: owner.object, generation: objects[owner.object].generation),
      owner.page)
  }

  private func fileLeaseBucket(_ physical: UInt64) -> Int {
    let frame = physical / UInt64(pageSize)
    return Int(Self.avalanche(frame) % UInt64(entries.count))
  }

  /// Remove one entry from the exact physical-frame hash chain of its
  /// file-cache lease. Entry indexes are global, so unlinking is constant
  /// time and never scans unrelated leases.
  private func unlinkFileLeaseEntry(_ index: Int) {
    guard entries[index].fileLeaseLinked else { return }
    precondition(entries[index].fileLease != 0, "linked file lease entry has no lease")
    let bucket = fileLeaseBucket(entries[index].leasePhysical)
    let previous = entries[index].fileLeasePrevious
    let next = entries[index].fileLeaseNext
    if previous >= 0 {
      entries[previous].fileLeaseNext = next
    } else {
      entries[bucket].fileLeaseBucketHead = next
    }
    if next >= 0 { entries[next].fileLeasePrevious = previous }
    entries[index].fileLeaseLinked = false
    entries[index].fileLeasePrevious = -1
    entries[index].fileLeaseNext = -1
    self.index.pointee.fileLeaseEntryCount -= 1
  }

  /// Publish one backing entry as an owner of its file-cache lease's exact
  /// physical frame. The pager may give the same cache frame independent
  /// leases through unrelated file objects; those entries share one chain,
  /// while write-through aliases never join because they resolve to the
  /// backing entry instead.
  private func linkFileLeaseEntry(_ index: Int) {
    guard entries[index].fileLease != 0, entries[index].aliasObject < 0,
      !entries[index].fileLeaseLinked,
      alignedTo(entries[index].leasePhysical, alignment: UInt64(pageSize))
    else { return }
    let bucket = fileLeaseBucket(entries[index].leasePhysical)
    let old = entries[bucket].fileLeaseBucketHead
    entries[index].fileLeasePrevious = -1
    entries[index].fileLeaseNext = old
    if old >= 0 { entries[old].fileLeasePrevious = index }
    entries[bucket].fileLeaseBucketHead = index
    self.index.pointee.fileLeaseEntryCount += 1
    entries[index].fileLeaseLinked = true
  }

  /// Number of file-cache leases currently owned by backing entries. This is
  /// maintained with lease installation and release rather than by scanning
  /// file-backed memory.
  public borrowing func fileLeaseOwnerCount() -> Int {
    index.pointee.fileLeaseEntryCount
  }

  /// Hash-chain entries inspected by the most recent physical lease-owner
  /// lookup. This is scale evidence for the reverse index: unrelated objects
  /// and holes never enter the count.
  public borrowing func lastFileLeaseOwnerVisitCount() -> Int {
    index.pointee.lastFileLeaseOwnerVisits
  }

  /// Visit every backing object kind that owns a live file-cache lease of the
  /// physical frame `physical`, in reverse-chain order. Independent leases of
  /// one cache frame can have several owners; callers needing one security
  /// role must combine every visited owner rather than trusting the chain
  /// head. False means no live lease of the frame is owned here or the reverse
  /// metadata is inconsistent; callers must treat that as fail-closed
  /// evidence, never as ordinary memory. The walk is bounded by the number of
  /// linked lease entries, never by object or memory size.
  public borrowing func forEachFileLeaseOwner(
    _ physical: UInt64, _ visit: (MemoryObjectKind, PhysicalMemoryUse?) -> Void
  ) -> Bool {
    var entry = entries[fileLeaseBucket(physical)].fileLeaseBucketHead
    var visited = 0
    var matched = false
    while entry >= 0 {
      guard visited < index.pointee.fileLeaseEntryCount,
        entries.indices.contains(entry), entries[entry].fileLeaseLinked,
        entries[entry].fileLease != 0, entries[entry].aliasObject < 0
      else {
        index.pointee.lastFileLeaseOwnerVisits = visited
        return false
      }
      let owner = entry / pageCapacity
      let page = entry % pageCapacity
      guard objects.indices.contains(owner), objects[owner].kind != .empty,
        page >= 0, page < objects[owner].pages, entryIndex(owner, page: page) == entry
      else {
        index.pointee.lastFileLeaseOwnerVisits = visited
        return false
      }
      visited += 1
      if entries[entry].leasePhysical == physical {
        visit(objects[owner].kind, objects[owner].physicalUse)
        matched = true
      }
      entry = entries[entry].fileLeaseNext
    }
    index.pointee.lastFileLeaseOwnerVisits = visited
    return matched
  }

  /// Whether one backing entry currently holds a clean file-cache lease the
  /// reclamation ladder may drop. A lease written through or pinned for DMA is
  /// not clean cache memory; a write-through alias never owns the lease it
  /// resolves to, so only the backing entry joins the class.
  private func fileEvictEligible(_ index: Int) -> Bool {
    guard entries.indices.contains(index), entries[index].aliasObject < 0,
      entries[index].fileLease != 0, !entries[index].leaseDirty,
      entries[index].filePins == 0, entries[index].aliasFilePins == 0
    else { return false }
    let object = index / pageCapacity
    let page = index % pageCapacity
    guard objects.indices.contains(object), objects[object].kind != .empty,
      page >= 0, page < objects[object].pages, fileBacked(object)
    else { return false }
    return true
  }

  /// Remove one entry from the clean-file eviction list in constant time.
  private func unlinkFileEvict(_ index: Int) {
    guard entries.indices.contains(index), entries[index].fileEvictLinked else { return }
    let previous = entries[index].fileEvictPrevious
    let next = entries[index].fileEvictNext
    if previous >= 0 {
      entries[previous].fileEvictNext = next
    } else {
      self.index.pointee.cleanFileEvictHead = next
    }
    if next >= 0 {
      entries[next].fileEvictPrevious = previous
    } else {
      self.index.pointee.cleanFileEvictTail = previous
    }
    entries[index].fileEvictLinked = false
    entries[index].fileEvictPrevious = -1
    entries[index].fileEvictNext = -1
    self.index.pointee.cleanFileEvictCount -= 1
  }

  /// Publish one eligible lease in the clean-file eviction list. New entries
  /// arrive at the head; entries whose translation revocation is refused are
  /// rotated to the tail, so one device-bound page cannot starve the rest.
  private func linkFileEvict(_ index: Int) {
    guard entries.indices.contains(index), !entries[index].fileEvictLinked,
      fileEvictEligible(index)
    else { return }
    let old = self.index.pointee.cleanFileEvictHead
    entries[index].fileEvictPrevious = -1
    entries[index].fileEvictNext = old
    if old >= 0 {
      entries[old].fileEvictPrevious = index
    } else {
      self.index.pointee.cleanFileEvictTail = index
    }
    self.index.pointee.cleanFileEvictHead = index
    self.index.pointee.cleanFileEvictCount += 1
    entries[index].fileEvictLinked = true
  }

  /// Reconcile membership after any lease, dirty or pin state transition.
  private func refreshFileEvictCandidate(_ index: Int) {
    if fileEvictEligible(index) {
      linkFileEvict(index)
    } else {
      unlinkFileEvict(index)
    }
  }

  /// Move a live candidate whose translation revocation was refused behind
  /// every other candidate. The entry remains in the exact candidate class:
  /// refusal is a property of this reclamation attempt, not of lease backing.
  private func rotateFileEvictToTail(_ index: Int) {
    guard entries.indices.contains(index), entries[index].fileEvictLinked,
      self.index.pointee.cleanFileEvictTail != index
    else { return }
    unlinkFileEvict(index)
    let tail = self.index.pointee.cleanFileEvictTail
    entries[index].fileEvictPrevious = tail
    entries[index].fileEvictNext = -1
    if tail >= 0 {
      entries[tail].fileEvictNext = index
    } else {
      self.index.pointee.cleanFileEvictHead = index
    }
    self.index.pointee.cleanFileEvictTail = index
    self.index.pointee.cleanFileEvictCount += 1
    entries[index].fileEvictLinked = true
  }

  /// Mark a lease dirty and remove it from the clean-cache class. Dirty state
  /// is monotone for the lease's lifetime because the pager learns whether
  /// writeback is needed only when the lease is released.
  private func markFileLeaseDirty(_ index: Int) {
    entries[index].leaseDirty = true
    unlinkFileEvict(index)
  }

  /// Whether one backing entry is currently in the resident-compression
  /// candidate class. This is exactly the predicate used by `compressPage`:
  /// anonymous/clone backing, exclusive unpinned resident frame ownership,
  /// and no compressed or swap representation. It deliberately does not scan
  /// the object; the entry index encodes its fixed owner position.
  private func compressionCandidateEligible(_ index: Int) -> Bool {
    guard entries.indices.contains(index), entries[index].aliasObject < 0 else { return false }
    let frame = entries[index].page
    guard frame >= 0, pages.indices.contains(frame), !entries[index].backingFailed,
      entries[index].compressed == nil,
      entries[index].swapSlot < 0, pages[frame].references == 1, pages[frame].pins == 0
    else { return false }
    let object = index / pageCapacity
    let page = index % pageCapacity
    guard objects.indices.contains(object), objects[object].kind == .anonymous
      || objects[object].kind == .clone,
      page >= 0, page < objects[object].pages,
      entryIndex(object, page: page) == index
    else { return false }
    return true
  }

  /// Remove one entry from its access-age candidate list in constant time.
  private func unlinkCompressionCandidate(_ index: Int) {
    guard entries.indices.contains(index), entries[index].compressionCandidateLinked else { return }
    let age = Int(entries[index].compressionCandidateAge)
    let previous = entries[index].compressionCandidatePrevious
    let next = entries[index].compressionCandidateNext
    if previous >= 0 {
      entries[previous].compressionCandidateNext = next
    } else if entries[index].compressionCandidateFirst {
      self.index.pointee.firstInLineCandidateHead = next
    } else {
      self.index.pointee.compressionAgeHeads[age] = next
    }
    if next >= 0 { entries[next].compressionCandidatePrevious = previous }
    if entries[index].compressionCandidateFirst,
      self.index.pointee.firstInLineCandidateCount > 0
    {
      self.index.pointee.firstInLineCandidateCount -= 1
    }
    entries[index].compressionCandidateLinked = false
    entries[index].compressionCandidateFirst = false
    entries[index].compressionCandidateAge = 0
    entries[index].compressionCandidatePrevious = -1
    entries[index].compressionCandidateNext = -1
    if self.index.pointee.compressionCandidateCount > 0 {
      self.index.pointee.compressionCandidateCount -= 1
    }
  }

  /// Link one eligible backing entry at its frame's current access age. The
  /// age domain is fixed at 256 buckets, so both insertion and later ordered
  /// selection are independent of memory size and object history.
  private func linkCompressionCandidate(_ index: Int) {
    unlinkCompressionCandidate(index)
    guard compressionCandidateEligible(index) else { return }
    let frame = entries[index].page
    let age = pages[frame].accessAge
    let bucket = Int(age)
    let first = pages[frame].reclaimFirst
    let old = first
      ? self.index.pointee.firstInLineCandidateHead
      : self.index.pointee.compressionAgeHeads[bucket]
    entries[index].compressionCandidateAge = age
    entries[index].compressionCandidateFirst = first
    entries[index].compressionCandidatePrevious = -1
    entries[index].compressionCandidateNext = old
    if old >= 0 { entries[old].compressionCandidatePrevious = index }
    if first {
      self.index.pointee.firstInLineCandidateHead = index
      self.index.pointee.firstInLineCandidateCount += 1
    } else {
      self.index.pointee.compressionAgeHeads[bucket] = index
    }
    entries[index].compressionCandidateLinked = true
    self.index.pointee.compressionCandidateCount += 1
  }

  /// Recompute candidate membership for one frame in constant time. The
  /// reverse-share list's head is the only possible candidate when the frame
  /// has exactly one owner; shared frames have no candidate at all. Because
  /// every mutation maintains that invariant eagerly, independent frames,
  /// objects, pages and even unrelated sharers are never inspected.
  private func refreshCompressionCandidatesForFrame(_ frame: Int) {
    guard pages.indices.contains(frame) else { return }
    let head = pages[frame].frameShareHead
    guard head >= 0 else { return }
    // The owner count decides whether the frame is private: the one entry
    // that can gain or lose the charge is the head.
    noteFootprint(head)
    if pages[frame].references == 1 && entries[head].frameShareNext < 0 {
      linkCompressionCandidate(head)
    } else {
      unlinkCompressionCandidate(head)
    }
  }

  /// Remove one backing entry from its resident frame's reverse share list.
  /// The entry index is global, so both neighbours are reached directly and
  /// unlinking never scans the list.
  private func unlinkFrameShare(_ index: Int) {
    guard entries[index].frameShareLinked else { return }
    let frame = entries[index].page
    precondition(pages.indices.contains(frame), "frame-share entry names no frame")
    // A resident compression candidate cannot outlive its membership in the
    // frame's ownership class, even transiently.
    unlinkCompressionCandidate(index)
    let previous = entries[index].frameSharePrevious
    let next = entries[index].frameShareNext
    if previous >= 0 {
      entries[previous].frameShareNext = next
    } else {
      pages[frame].frameShareHead = next
    }
    if next >= 0 { entries[next].frameSharePrevious = previous }
    entries[index].frameShareLinked = false
    entries[index].frameSharePrevious = -1
    entries[index].frameShareNext = -1
    refreshCompressionCandidatesForFrame(frame)
  }

  /// Publish one backing entry as an owner of its resident frame. Aliased
  /// shared-window entries deliberately never join: they resolve to the
  /// backing entry, and counting them here would confuse them with COW
  /// sharers whose references must be retargeted independently.
  private func linkFrameShare(_ index: Int) {
    guard entries[index].aliasObject < 0, entries[index].page >= 0,
      !entries[index].frameShareLinked
    else { return }
    let frame = entries[index].page
    precondition(pages.indices.contains(frame), "resident entry names no frame")
    let old = pages[frame].frameShareHead
    entries[index].frameSharePrevious = -1
    entries[index].frameShareNext = old
    if old >= 0 { entries[old].frameSharePrevious = index }
    pages[frame].frameShareHead = index
    entries[index].frameShareLinked = true
    refreshCompressionCandidatesForFrame(frame)
  }

  /// Change the resident frame owned by one backing entry while keeping the
  /// reverse share list exact.
  private func setEntryFrame(_ index: Int, _ frame: Int) {
    unlinkFrameShare(index)
    entries[index].page = frame
    if frame >= 0 { linkFrameShare(index) }
    noteFootprint(index)
  }

  /// What section 13.13 charges for one backing entry now: whether it holds
  /// a resident frame no other entry owns (the test of
  /// `claimPrivateResidentPageForFootprint`), and the stored size of its
  /// compressed block. A shared-slice window entry holds neither; its
  /// backing entry does.
  private func footprintState(_ index: Int) -> (resident: Bool, compressedBytes: UInt32) {
    let entry = entries[index]
    guard entry.aliasObject < 0, !entry.backingFailed else { return (false, 0) }
    if let compressed = entry.compressed {
      return (false, UInt32(min(compressed.storedBytes, UInt64(UInt32.max))))
    }
    return (
      entry.fileLease == 0 && entry.swapSlot < 0 && entry.page >= 0
        && pages[entry.page].references == 1, 0
    )
  }

  /// Queue one entry for the footprint drain when its backing state has
  /// left what the summary charges for it. Every change of an entry's
  /// frame, compressed block, swap slot or file lease, and every change of
  /// a frame's owner count, ends here for the entries it can affect, so the
  /// pending list is exactly the entries a drain has to look at.
  private func noteFootprint(_ index: Int) {
    guard !entries[index].footprintPending else { return }
    let state = footprintState(index)
    guard state.resident != entries[index].footprintResident
      || state.compressedBytes != entries[index].footprintCompressedBytes
    else { return }
    entries[index].footprintPending = true
    entries[index].footprintPendingNext = self.index.pointee.footprintPendingHead
    self.index.pointee.footprintPendingHead = index
    self.index.pointee.footprintPendingCount += 1
  }

  /// Whether a backing entry's state has left what the footprint summary
  /// charges for it: whether `drainFootprintChanges` has anything to do.
  public var footprintChangesPending: Bool { index.pointee.footprintPendingHead >= 0 }

  /// Bring the footprint summary up to date with the backing state: each
  /// entry whose charge changed since the last drain is visited once, with
  /// the object and page that hold it (nil when that object is gone) and
  /// the change in resident private pages and in compressed bytes. The
  /// work is the entries that changed, never the objects or their sizes.
  /// `visit` may read this space; it must not change backing state.
  public borrowing func drainFootprintChanges(
    _ visit: (
      _ object: MemoryObjectHandle?, _ page: Int, _ residentPages: Int, _ compressedBytes: Int64
    ) -> Void
  ) {
    while true {
      let index = self.index.pointee.footprintPendingHead
      guard index >= 0 else { return }
      self.index.pointee.footprintPendingHead = entries[index].footprintPendingNext
      self.index.pointee.footprintPendingCount -= 1
      entries[index].footprintPending = false
      entries[index].footprintPendingNext = -1
      let state = footprintState(index)
      let wasResident = entries[index].footprintResident
      let wasBytes = entries[index].footprintCompressedBytes
      guard state.resident != wasResident || state.compressedBytes != wasBytes else { continue }
      entries[index].footprintResident = state.resident
      entries[index].footprintCompressedBytes = state.compressedBytes
      let object = index / pageCapacity
      let page = index % pageCapacity
      let charged = state.resident || state.compressedBytes != 0
      if charged != (wasResident || wasBytes != 0) {
        objects[object].footprintEntries += charged ? 1 : -1
      }
      let live = objects[object].kind != .empty && page < objects[object].pages
      visit(
        live ? MemoryObjectHandle(slot: object, generation: objects[object].generation) : nil,
        page, (state.resident ? 1 : 0) - (wasResident ? 1 : 0),
        Int64(state.compressedBytes) - Int64(wasBytes))
    }
  }

  /// Visit each page of `pageRange` of `handle` the footprint summary
  /// charges, with the object and page whose entry holds the charge (the
  /// owner, for a shared slice), whether it is a resident private frame,
  /// and its compressed bytes. An object nothing is charged for costs
  /// nothing; otherwise the work is the pages of the range.
  public borrowing func forEachFootprintPage(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    _ visit: (
      _ owner: MemoryObjectHandle, _ page: Int, _ resident: Bool, _ compressedBytes: UInt64
    ) -> Void
  ) {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0 else { return }
    let upper = min(pageRange.upperBound, objects[object].pages)
    guard pageRange.lowerBound < upper else { return }
    if objects[object].kind == .shared {
      // A shared slice is a window of one owner's pages.
      guard let first = backingLocation(object, page: pageRange.lowerBound),
        objects[first.object].footprintEntries != 0
      else { return }
    } else if objects[object].footprintEntries == 0 {
      return
    }
    for page in pageRange.lowerBound..<upper {
      guard let location = backingLocation(object, page: page) else { continue }
      let entry = entries[location.index]
      guard entry.footprintResident || entry.footprintCompressedBytes != 0 else { continue }
      visit(
        MemoryObjectHandle(slot: location.object, generation: objects[location.object].generation),
        location.page, entry.footprintResident, UInt64(entry.footprintCompressedBytes))
    }
  }

  /// Replace backing state while preserving shape ownership. Shared-slice
  /// reverse references are not data backing: decommit, volatile discard and
  /// file-lease release may empty the page, but they must not make a live
  /// window invisible to resize. The replacement's share links are always
  /// derived from its installed frame; copied source metadata is never
  /// allowed to alias list nodes.
  private func replaceBackingEntry(_ index: Int, with replacement: MemoryObjectPage) {
    unlinkFrameShare(index)
    unlinkCompressedEntry(index)
    unlinkFileLeaseEntry(index)
    unlinkCompressionCandidate(index)
    unlinkFileEvict(index)
    // The slots' compressed and file-lease bucket heads are index storage
    // rather than payload. Preserve them after unlinking: if this slot was
    // itself a bucket head, unlinking may just have advanced that head to the
    // next live chain entry.
    let compressedBucketHead = entries[index].compressedBucketHead
    let fileLeaseBucketHead = entries[index].fileLeaseBucketHead
    var entry = replacement
    entry.aliasReferences = entries[index].aliasReferences
    entry.frameShareLinked = false
    entry.frameSharePrevious = -1
    entry.frameShareNext = -1
    entry.compressedLinked = false
    entry.compressedPrevious = -1
    entry.compressedNext = -1
    entry.compressedBucketHead = -1
    entry.fileLeaseLinked = false
    entry.fileLeasePrevious = -1
    entry.fileLeaseNext = -1
    entry.fileLeaseBucketHead = -1
    entry.compressionCandidateLinked = false
    entry.compressionCandidateAge = 0
    entry.compressionCandidatePrevious = -1
    entry.compressionCandidateNext = -1
    entry.fileEvictLinked = false
    entry.fileEvictPrevious = -1
    entry.fileEvictNext = -1
    // What the footprint summary charged for the slot is the summary's, not
    // the payload's: it changes only when the drain has told its reader.
    entry.footprintResident = entries[index].footprintResident
    entry.footprintCompressedBytes = entries[index].footprintCompressedBytes
    entry.footprintPending = entries[index].footprintPending
    entry.footprintPendingNext = entries[index].footprintPendingNext
    entries[index] = entry
    entries[index].compressedBucketHead = compressedBucketHead
    entries[index].fileLeaseBucketHead = fileLeaseBucketHead
    if entry.page >= 0 { linkFrameShare(index) }
    if entry.compressed != nil { linkCompressedEntry(index) }
    if entry.fileLease != 0 { linkFileLeaseEntry(index) }
    refreshFileEvictCandidate(index)
    noteFootprint(index)
  }

  /// Whether shrinking the object would cut off pages used by shared slices.
  public borrowing func sharedSliceBlocksResize(
    _ handle: MemoryObjectHandle, pages count: Int
  ) -> Bool {
    guard count >= 0, let object = objectIndex(handle) else { return false }
    return aliasBlocksResize(object, newCount: count)
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func pagePointer(_ page: Int) -> UnsafeMutableRawPointer {
    unsafe bytes.baseAddress! + page * pageSize
  }

  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  /// Erase a frame exactly when it becomes object backing. Free-frame bytes
  /// are unreachable storage, so neither boot-time pool construction nor the
  /// release path pays an erase the next allocation would repeat.
  private func zeroPage(_ page: Int) {
    unsafe pagePointer(page).initializeMemory(as: UInt8.self, repeating: 0, count: pageSize)
  }

  private func clearTags(_ page: Int) {
    for byte in 0..<(pageSize / 32) { pages[page].tags[byte] = 0 }
  }

  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  private func copyTagsToScratch(_ page: Int, scratch: UnsafeMutableBufferPointer<UInt8>) {
    for byte in 0..<(pageSize / 32) {
      unsafe scratch[pageSize + byte] = pages[page].tags[byte]
    }
  }

  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  private func copyTagsFromScratch(_ page: Int, scratch: UnsafeMutableBufferPointer<UInt8>) {
    for byte in 0..<(pageSize / 32) {
      pages[page].tags[byte] = unsafe scratch[pageSize + byte]
    }
  }

  private func tagsZero(_ page: Int) -> Bool {
    for byte in 0..<(pageSize / 32) where pages[page].tags[byte] != 0 { return false }
    return true
  }

  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  private func pageReserved(_ page: Int) -> Bool {
    guard let contiguousReserve = unsafe contiguousReserve else { return false }
    return unsafe contiguousReserve[page / 64] & (UInt64(1) << UInt64(page % 64)) != 0
  }

  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  private func pagePhysical(_ page: Int) -> Bool {
    guard let physicalMemory = unsafe physicalMemory else { return false }
    return unsafe physicalMemory[page / 64] & (UInt64(1) << UInt64(page % 64)) != 0
  }

  private func pageOrdinary(_ page: Int) -> Bool {
    !pageReserved(page) && !pagePhysical(page)
  }

  /// Ordinary frames free right now, from the maintained free-list count.
  /// The fault entry uses it to tell "no frame was available" (wait for
  /// reclamation and retry) from a fault that can never be resolved.
  public borrowing func freeOrdinaryPages() -> Int {
    index.pointee.ordinaryFreeCount
  }

  /// Physical address assigned to frame slot zero when topology is
  /// installed, nil otherwise. Translation and physical-page-role composition
  /// use this as a consistency proof: they may not publish one physical
  /// object extent while node placement classifies another.
  @_semantics("tarwin.context.any")
  public borrowing func framePhysicalBase() -> UInt64? {
    nodeTopology == nil ? nil : frameBase
  }

  /// Firmware memory node used for first-touch allocation by the thread on
  /// `cpu`, or nil without topology or for a CPU outside the topology.
  /// The scheduler/machine owner supplies the CPU; the memory owner keeps
  /// the CPU-to-node rule in exactly the validated firmware topology.
  @_semantics("tarwin.context.any")
  public borrowing func allocationNode(forCPU cpu: Int) -> Int? {
    nodeTopology?.node(ofCPU: cpu)
  }

  /// The firmware node wholly owning frame `frame`, or nil when the frame
  /// is outside the slots, no topology is installed, or memory no range owns
  /// the whole frame. This is placement evidence, not permission to access
  /// the frame's bytes.
  @_semantics("tarwin.context.any")
  public borrowing func frameMemoryNode(_ frame: Int) -> Int? {
    guard nodeTopology != nil, pages.indices.contains(frame) else { return nil }
    let node = pages[frame].memoryNode
    return node == memoryNodeUnowned ? nil : Int(node)
  }

  /// Replace the serialized allocation placement hint and return the old
  /// one. The hint is validated against installed topology; invalid input is
  /// no hint rather than a quiet remote-memory claim. It governs ordinary
  /// frame allocation; physically contiguous reserve placement remains a
  /// contiguity contract first. Memory serialization
  /// makes this thread-local in effect even though the index cell is shared:
  /// a memory operation installs it only while that operation can allocate.
  @_semantics("tarwin.context.any")
  @discardableResult
  public borrowing func exchangeAllocationNode(_ node: Int?) -> Int? {
    let previous = index.pointee.allocationNode
    if let node, let topology = nodeTopology, node >= 0, node < topology.nodeCount {
      index.pointee.allocationNode = node
    } else {
      index.pointee.allocationNode = -1
    }
    return previous >= 0 ? previous : nil
  }

  /// Run `body` with a first-touch allocation node installed, restoring the
  /// previous hint on every exit. The scope must be inside memory
  /// serialization; backing operations supplied by other subsystems need no
  /// signature change because restoration reads the object space's scoped
  /// placement state when it allocates.
  @_semantics("tarwin.context.any")
  public borrowing func withAllocationNode<R>(_ node: Int?, _ body: () -> R) -> R {
    let previous = exchangeAllocationNode(node)
    defer { exchangeAllocationNode(previous) }
    return body()
  }

  /// Ordinary frames permanently withdrawn by memory-health evacuation.
  /// This is accounting evidence for the platform health monitor and memory
  /// reporter: a retired frame is neither free nor resident and can never
  /// return to either class.
  public borrowing func healthRetiredFrames() -> Int {
    index.pointee.healthRetiredFrameCount
  }

  /// Remove one frame from its resident access-age list in constant time.
  private func unlinkResidentAge(_ page: Int) {
    guard pages.indices.contains(page), pages[page].residentAgeLinked else { return }
    let bucket = Int(pages[page].residentAgeBucket)
    let previous = pages[page].residentAgePrevious
    let next = pages[page].residentAgeNext
    if previous >= 0 {
      pages[previous].residentAgeNext = next
    } else {
      index.pointee.residentAgeHeads[bucket] = next
    }
    if next >= 0 { pages[next].residentAgePrevious = previous }
    pages[page].residentAgeLinked = false
    pages[page].residentAgeBucket = 0
    pages[page].residentAgePrevious = -1
    pages[page].residentAgeNext = -1
    if index.pointee.residentAgeCount > 0 { index.pointee.residentAgeCount -= 1 }
  }

  /// Link one resident frame at its current age bucket. The age domain is
  /// fixed at 256 buckets, so membership maintenance is constant time.
  private func linkResidentAge(_ page: Int) {
    guard pages.indices.contains(page) else { return }
    unlinkResidentAge(page)
    guard pages[page].references != 0, !pages[page].healthRetired else { return }
    let bucket = Int(pages[page].accessAge)
    let old = index.pointee.residentAgeHeads[bucket]
    pages[page].residentAgePrevious = -1
    pages[page].residentAgeNext = old
    if old >= 0 { pages[old].residentAgePrevious = page }
    index.pointee.residentAgeHeads[bucket] = page
    pages[page].residentAgeLinked = true
    pages[page].residentAgeBucket = UInt8(bucket)
    index.pointee.residentAgeCount += 1
  }

  // MARK: Ordinary frame pool (§14.4 buddy, §13.2 large-page reservations)

  /// Number of free-list memory classes: one without topology, otherwise
  /// every firmware node plus the class of memory no node owns wholly.
  private func memoryClassCount() -> Int {
    guard let topology = nodeTopology else { return 1 }
    return topology.nodeCount + 1
  }

  /// Free-list class of the block headed by `frame`. Class `nodeCount` is
  /// memory unowned by every firmware range; valid nodes keep their firmware
  /// number so distance-ranked fallback needs no second numbering.
  private func memoryClass(ofFrame frame: Int) -> Int {
    guard let topology = nodeTopology else { return 0 }
    let node = pages[frame].memoryNode
    guard node != memoryNodeUnowned, Int(node) < topology.nodeCount else {
      return topology.nodeCount
    }
    return Int(node)
  }

  private func ordinaryFreeHeadIndex(order: Int, memoryClass: Int) -> Int {
    memoryClass * ordinaryMemoryOrderCount + order
  }

  private func linkFreeBlock(_ head: Int, order: Int) {
    let memoryClass = memoryClass(ofFrame: head)
    let headIndex = ordinaryFreeHeadIndex(order: order, memoryClass: memoryClass)
    let old = index.pointee.ordinaryFreeHeads[headIndex]
    index.pointee.lastFrameListSteps += 1
    pages[head].freeOrder = UInt8(order)
    pages[head].ordinaryFreePrevious = -1
    pages[head].ordinaryFreeNext = old
    if old >= 0 { pages[old].ordinaryFreePrevious = head }
    index.pointee.ordinaryFreeHeads[headIndex] = head
    let bit = UInt32(1) << UInt32(order)
    if old < 0 {
      index.pointee.ordinaryFreeNodeOrders[memoryClass] |= bit
      index.pointee.ordinaryFreeOrderClassCounts[order] += 1
    }
    index.pointee.ordinaryFreeOrders |= bit
  }

  private func unlinkFreeBlock(_ head: Int) -> Int {
    let order = Int(pages[head].freeOrder)
    let memoryClass = memoryClass(ofFrame: head)
    let headIndex = ordinaryFreeHeadIndex(order: order, memoryClass: memoryClass)
    index.pointee.lastFrameListSteps += 1
    let previous = pages[head].ordinaryFreePrevious
    let next = pages[head].ordinaryFreeNext
    if previous >= 0 {
      pages[previous].ordinaryFreeNext = next
    } else {
      index.pointee.ordinaryFreeHeads[headIndex] = next
      if next < 0 {
        let bit = UInt32(1) << UInt32(order)
        index.pointee.ordinaryFreeNodeOrders[memoryClass] &= ~bit
        if index.pointee.ordinaryFreeOrderClassCounts[order] != 0 {
          index.pointee.ordinaryFreeOrderClassCounts[order] -= 1
        }
        if index.pointee.ordinaryFreeOrderClassCounts[order] == 0 {
          index.pointee.ordinaryFreeOrders &= ~bit
        }
      }
    }
    if next >= 0 { pages[next].ordinaryFreePrevious = previous }
    pages[head].freeOrder = noOrder
    pages[head].ordinaryFreePrevious = -1
    pages[head].ordinaryFreeNext = -1
    return order
  }

  /// Return an aligned block to the buddy lists, merging it with its buddy
  /// for as long as that buddy is itself a whole free block. A free block
  /// holds ordinary frames only, so a merge never crosses into the
  /// contiguous reserve or device memory. With topology installed it also
  /// never crosses a node boundary: a node-local allocation must not inherit
  /// frames whose memory is farther away than the block head suggests.
  private func freeBlock(_ frame: Int, order: Int) {
    var head = frame
    var order = order
    while order < ordinaryFrameMaximumOrder {
      let buddy = head ^ (1 << order)
      guard buddy < pages.count, pages[buddy].freeOrder == UInt8(order),
        memoryClass(ofFrame: buddy) == memoryClass(ofFrame: head)
      else { break }
      _ = unlinkFreeBlock(buddy)
      head = min(head, buddy)
      order += 1
    }
    linkFreeBlock(head, order: order)
  }

  /// Lowest block of exactly `order` from the smallest free block of one
  /// memory class that holds one, so large blocks are split only when
  /// nothing smaller serves.
  private func takeBlock(order: Int, memoryClass: Int) -> Int? {
    guard order >= 0, order <= ordinaryFrameMaximumOrder,
      memoryClass >= 0, memoryClass < memoryClassCount()
    else { return nil }
    let candidates = index.pointee.ordinaryFreeNodeOrders[memoryClass]
      & ~((UInt32(1) << UInt32(order)) - 1)
    guard candidates != 0 else { return nil }
    var from = candidates.trailingZeroBitCount
    let head = index.pointee.ordinaryFreeHeads[
      ordinaryFreeHeadIndex(order: from, memoryClass: memoryClass)]
    guard pages.indices.contains(head), pages[head].freeOrder == UInt8(from) else { return nil }
    _ = unlinkFreeBlock(head)
    while from > order {
      from -= 1
      linkFreeBlock(head + (1 << from), order: from)
    }
    return head
  }

  /// Lowest block of exactly `order`, preferring `preferredNode` and then
  /// falling back through firmware's distance ordering. Nodes are examined
  /// by rank, never by scanning memory or free-list contents; unowned memory
  /// is the final fallback because no node can claim it as local. Without a
  /// stated node the deterministic machine-wide order is node number order,
  /// which preserves bounded cost while making no false locality claim.
  private func takeBlock(order: Int, preferredNode: Int? = nil) -> Int? {
    guard let topology = nodeTopology else { return takeBlock(order: order, memoryClass: 0) }
    if let preferredNode, preferredNode >= 0, preferredNode < topology.nodeCount {
      for position in 0..<topology.nodeCount {
        let node = topology.rankedNode(preferredNode, position: position)
        if let head = takeBlock(order: order, memoryClass: node) { return head }
      }
      return takeBlock(order: order, memoryClass: topology.nodeCount)
    }
    for memoryClass in 0..<memoryClassCount() {
      if let head = takeBlock(order: order, memoryClass: memoryClass) { return head }
    }
    return nil
  }

  /// Take one named frame out of the free block that holds it. At most one
  /// probe per order finds that block; nothing else is visited.
  private func takeFrame(_ frame: Int) -> Bool {
    guard pages.indices.contains(frame), pages[frame].references == 0 else { return false }
    for order in 0...ordinaryFrameMaximumOrder {
      var head = frame & ~((1 << order) - 1)
      guard pages[head].freeOrder == UInt8(order) else { continue }
      _ = unlinkFreeBlock(head)
      var size = order
      while size > 0 {
        size -= 1
        let upper = head + (1 << size)
        if frame >= upper {
          linkFreeBlock(head, order: size)
          head = upper
        } else {
          linkFreeBlock(upper, order: size)
        }
      }
      return true
    }
    return false
  }

  private func reservationBucket(key: Int, order: Int) -> Int {
    Int(Self.avalanche(UInt64(key) << 4 | UInt64(order)) % UInt64(pages.count))
  }

  private func findReservation(key: Int, order: Int) -> Int? {
    var cursor = pages[reservationBucket(key: key, order: order)].reservationBucketHead
    var visits = 0
    defer { index.pointee.lastReservationLookupVisits = visits }
    while cursor >= 0 {
      visits += 1
      if pages[cursor].reservationKey == key, pages[cursor].reservationOrder == UInt8(order) {
        return cursor
      }
      cursor = pages[cursor].reservationHashNext
    }
    return nil
  }

  /// First frame of the reservation `frame` lies in, if any. Reservations
  /// are aligned and disjoint, so one probe per order decides it.
  private func reservationContaining(_ frame: Int) -> Int? {
    guard index.pointee.reservationCount != 0 else { return nil }
    for order in 1...largePageReservationMaximumOrder {
      let head = frame & ~((1 << order) - 1)
      if pages[head].reservationOrder == UInt8(order) { return head }
    }
    return nil
  }

  private func recordReservation(_ head: Int, key: Int, order: Int) {
    pages[head].reservationOrder = UInt8(order)
    pages[head].reservationKey = key
    pages[head].reservationPopulated = 0
    let bucket = reservationBucket(key: key, order: order)
    pages[head].reservationHashNext = pages[bucket].reservationBucketHead
    pages[bucket].reservationBucketHead = head
    pages[head].reservationNewer = -1
    pages[head].reservationOlder = index.pointee.reservationNewest
    if index.pointee.reservationNewest >= 0 {
      pages[index.pointee.reservationNewest].reservationNewer = head
    } else {
      index.pointee.reservationOldest = head
    }
    index.pointee.reservationNewest = head
    index.pointee.reservationCount += 1
    index.pointee.reservedFreeFrames += 1 << order
  }

  /// Forget a reservation without touching its frames; returns its order.
  /// The caller accounts for the frames still unused.
  private func forgetReservation(_ head: Int) -> Int {
    let order = Int(pages[head].reservationOrder)
    let bucket = reservationBucket(key: pages[head].reservationKey, order: order)
    var cursor = pages[bucket].reservationBucketHead
    if cursor == head {
      pages[bucket].reservationBucketHead = pages[head].reservationHashNext
    } else {
      while cursor >= 0 {
        let next = pages[cursor].reservationHashNext
        if next == head {
          pages[cursor].reservationHashNext = pages[head].reservationHashNext
          break
        }
        cursor = next
      }
    }
    let older = pages[head].reservationOlder
    let newer = pages[head].reservationNewer
    if older >= 0 { pages[older].reservationNewer = newer } else { index.pointee.reservationOldest = newer }
    if newer >= 0 { pages[newer].reservationOlder = older } else { index.pointee.reservationNewest = older }
    index.pointee.reservedFreeFrames -= (1 << order) - pages[head].reservationPopulated
    pages[head].reservationOrder = noOrder
    pages[head].reservationKey = -1
    pages[head].reservationPopulated = 0
    pages[head].reservationHashNext = -1
    pages[head].reservationOlder = -1
    pages[head].reservationNewer = -1
    index.pointee.reservationCount -= 1
    return order
  }

  /// Give the oldest reservation's unused frames back to the buddy lists.
  /// Its frames in use stay where they are; the extent simply no longer
  /// has the rest set aside. Work is the reservation's size, at most
  /// 2^`largePageReservationMaximumOrder` frames.
  private func breakOldestReservation() -> Bool {
    let head = index.pointee.reservationOldest
    guard head >= 0 else { return false }
    let order = forgetReservation(head)
    for frame in head..<head + (1 << order) where pages[frame].references == 0 {
      freeBlock(frame, order: 0)
    }
    index.pointee.lastReservationsBroken += 1
    return true
  }

  /// Break the exact reservation containing `frame`, returning its unused
  /// frames to order-zero buddy blocks. Evacuation uses this rather than
  /// carrying retired-frame exceptions through reservation accounting: a
  /// frame about to be withdrawn must first stand outside every large-page
  /// reservation. The work is bounded by the reservation's fixed maximum
  /// size and is independent of memory size.
  private func breakReservation(containing frame: Int) -> Bool {
    guard let head = reservationContaining(frame) else { return false }
    let order = forgetReservation(head)
    for free in head..<head + (1 << order) where pages[free].references == 0 {
      precondition(!pages[free].healthRetired,
        "retired frame remained inside a large-page reservation")
      freeBlock(free, order: 0)
    }
    index.pointee.lastReservationsBroken += 1
    return true
  }

  /// The frame that keeps `placing`'s extent able to become one large page:
  /// its slot in the extent's reservation; else, when a neighbouring page
  /// of the extent is resident, the free frame beside that neighbour's;
  /// else its slot in a new reservation, when an aligned block is free.
  /// Nil means place it anywhere.
  private func placedFrame(
    _ placing: (key: Int, offset: Int, order: Int), preferredNode: Int?
  ) -> Int? {
    let size = 1 << placing.order
    if let head = findReservation(key: placing.key, order: placing.order) {
      let frame = head + placing.offset
      guard pages[frame].references == 0 else { return nil }
      populateReservation(head)
      return frame
    }
    let neighbourOffset = placing.offset > 0 ? placing.offset - 1 : placing.offset + 1
    let neighbour = entries[placing.key + neighbourOffset]
    if neighbour.aliasObject < 0, neighbour.page >= 0 {
      let frame = neighbour.page + placing.offset - neighbourOffset
      guard frame >= placing.offset, (frame - placing.offset) % size == 0,
        frame < pages.count, pages[frame].references == 0
      else { return nil }
      if takeFrame(frame) { return frame }
      // Not on the buddy lists: the frame may be set aside in a
      // reservation made for an extent of another size around this page.
      guard let head = reservationContaining(frame) else { return nil }
      populateReservation(head)
      return frame
    }
    guard let head = takeBlock(order: placing.order, preferredNode: preferredNode) else { return nil }
    recordReservation(head, key: placing.key, order: placing.order)
    populateReservation(head)
    return head + placing.offset
  }

  /// Count one more frame of a reservation as in use; a reservation with
  /// every frame in use has done its work and is forgotten.
  private func populateReservation(_ head: Int) {
    pages[head].reservationPopulated += 1
    index.pointee.reservedFreeFrames -= 1
    if pages[head].reservationPopulated == 1 << Int(pages[head].reservationOrder) {
      _ = forgetReservation(head)
    }
  }

  /// Allocate one ordinary frame. Cost is the number of buddy orders and
  /// firmware nodes, both fixed by architecture and section 32, never the
  /// amount of memory; when only reservations hold free frames the oldest
  /// is broken first, which costs that one reservation's size. With memory
  /// topology installed the first choice is `preferredNode`, then the
  /// firmware distance ranking, then memory no node owns. Migration of
  /// already-resident ownership passes `useScopedNode` false: a caller's
  /// first-touch evidence must not pull old backing away from the locality
  /// it already had.
  private func allocatePage(
    placing: (key: Int, offset: Int, order: Int)? = nil, preferredNode: Int? = nil,
    useScopedNode: Bool = true
  ) -> Int? {
    index.pointee.lastReservationsBroken = 0
    index.pointee.lastReservationLookupVisits = 0
    index.pointee.lastFrameListSteps = 0
    guard index.pointee.ordinaryFreeCount != 0 else { return nil }
    let scopedNode = useScopedNode && index.pointee.allocationNode >= 0
      ? index.pointee.allocationNode : nil
    let effectiveNode = preferredNode ?? scopedNode
    var page = -1
    if let placing, let placed = placedFrame(placing, preferredNode: effectiveNode) { page = placed }
    if page < 0 {
      while index.pointee.ordinaryFreeOrders == 0, breakOldestReservation() {}
      guard let taken = takeBlock(order: 0, preferredNode: effectiveNode) else { return nil }
      page = taken
    }
    guard pages.indices.contains(page), pages[page].references == 0, pageOrdinary(page),
      !pages[page].healthRetired
    else { return nil }
    index.pointee.ordinaryFreeCount -= 1
    pages[page].references = 1
    pages[page].pins = 0
    pages[page].dirty = false
    pages[page].accessAge = 255
    pages[page].reclaimFirst = false
    linkResidentAge(page)
    clearTags(page)
    zeroPage(page)
    return page
  }

  /// Translate a placement into the pool's terms. A fault states the extent
  /// its mapping gives the page. Every other path that makes a page
  /// resident (commit, a kernel write, a pin) has no mapping in hand and
  /// uses the largest extent aligned in the object's own page numbering
  /// that lies inside the object, which is the extent an aligned mapping of
  /// the object from its start will ask for. Nil when no extent of two or
  /// more pages around the page lies inside the object.
  private func framePlacement(
    _ placement: LargePagePlacement?, object: Int, page: Int
  ) -> (key: Int, offset: Int, order: Int)? {
    guard let placement else {
      var order = largePageReservationMaximumOrder
      while order >= 1 {
        let first = page & ~((1 << order) - 1)
        if first + (1 << order) <= objects[object].pages {
          return (entryIndex(object, page: first), page - first, order)
        }
        order -= 1
      }
      return nil
    }
    guard placement.order >= 1,
      Int(placement.order) <= largePageReservationMaximumOrder,
      placement.firstPage >= 0, page >= placement.firstPage,
      page - placement.firstPage < 1 << Int(placement.order),
      placement.firstPage + (1 << Int(placement.order)) <= objects[object].pages
    else { return nil }
    return (
      entryIndex(object, page: placement.firstPage), page - placement.firstPage,
      Int(placement.order)
    )
  }

  /// Partially populated large-page reservations and the unused frames
  /// they hold (those frames are also counted by `freeOrdinaryPages`).
  public borrowing func largePageReservations() -> (count: Int, unusedFrames: Int) {
    (index.pointee.reservationCount, index.pointee.reservedFreeFrames)
  }

  /// Largest order of aligned free block the buddy lists hold now, or nil
  /// when no frame is on them.
  /// Evidence from the most recent ordinary frame allocation or release:
  /// buddy list operations, reservation hash nodes visited, reservations
  /// broken to find a frame.
  public borrowing func lastFrameWork() -> (listSteps: Int, lookupVisits: Int, broken: Int) {
    (
      index.pointee.lastFrameListSteps, index.pointee.lastReservationLookupVisits,
      index.pointee.lastReservationsBroken
    )
  }

  public borrowing func largestFreeOrdinaryOrder() -> Int? {
    let orders = index.pointee.ordinaryFreeOrders
    return orders == 0 ? nil : 31 - orders.leadingZeroBitCount
  }

  private func contiguousHeight(_ node: Int) -> Int {
    node < 0 ? 0 : Int(pages[node].contiguousHeight)
  }

  private func updateContiguousHeight(_ node: Int) {
    pages[node].contiguousHeight = UInt8(
      1 + max(
        contiguousHeight(pages[node].contiguousLeft),
        contiguousHeight(pages[node].contiguousRight)))
  }

  private func contiguousBefore(_ first: Int, _ second: Int) -> Bool {
    let firstLength = pages[first].contiguousRunLength
    let secondLength = pages[second].contiguousRunLength
    if firstLength != secondLength { return firstLength < secondLength }
    return first < second
  }

  private func rotateContiguousLeft(_ root: Int) -> Int {
    let right = pages[root].contiguousRight
    let transferred = pages[right].contiguousLeft
    pages[root].contiguousRight = transferred
    pages[right].contiguousLeft = root
    updateContiguousHeight(root)
    updateContiguousHeight(right)
    return right
  }

  private func rotateContiguousRight(_ root: Int) -> Int {
    let left = pages[root].contiguousLeft
    let transferred = pages[left].contiguousRight
    pages[root].contiguousLeft = transferred
    pages[left].contiguousRight = root
    updateContiguousHeight(root)
    updateContiguousHeight(left)
    return left
  }

  private func rebalancedContiguous(_ root: Int) -> Int {
    updateContiguousHeight(root)
    let balance = contiguousHeight(pages[root].contiguousLeft)
      - contiguousHeight(pages[root].contiguousRight)
    if balance > 1 {
      let left = pages[root].contiguousLeft
      if contiguousHeight(pages[left].contiguousLeft)
        < contiguousHeight(pages[left].contiguousRight) {
        pages[root].contiguousLeft = rotateContiguousLeft(left)
      }
      return rotateContiguousRight(root)
    }
    if balance < -1 {
      let right = pages[root].contiguousRight
      if contiguousHeight(pages[right].contiguousRight)
        < contiguousHeight(pages[right].contiguousLeft) {
        pages[root].contiguousRight = rotateContiguousRight(right)
      }
      return rotateContiguousLeft(root)
    }
    return root
  }

  /// Insert one free-run head ordered by length and then address. Insertion,
  /// removal and the allocation split keep their way down in a `TreePath`
  /// and do not recurse, even for a maximally fragmented contiguous reserve.
  private func insertContiguousNode(_ root: Int, node inserted: Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      path.push(node)
      node = contiguousBefore(inserted, node) ? pages[node].contiguousLeft : pages[node].contiguousRight
    }
    var subtree = inserted
    while let parent = path.pop() {
      if contiguousBefore(inserted, parent) {
        pages[parent].contiguousLeft = subtree
      } else {
        pages[parent].contiguousRight = subtree
      }
      subtree = rebalancedContiguous(parent)
    }
    return subtree
  }

  private func removeMinimumContiguous(
    _ root: Int, path: inout TreePath
  ) -> (minimum: Int, root: Int) {
    let floor = path.count
    var minimum = root
    while pages[minimum].contiguousLeft >= 0 {
      path.push(minimum)
      minimum = pages[minimum].contiguousLeft
    }
    var subtree = pages[minimum].contiguousRight
    while path.count > floor, let parent = path.pop() {
      pages[parent].contiguousLeft = subtree
      subtree = rebalancedContiguous(parent)
    }
    return (minimum, subtree)
  }

  private func removeContiguousNode(_ root: Int, start: Int) -> Int {
    var path = TreePath()
    var node = root
    while node >= 0 {
      let ordering = start == node ? 0 : (contiguousBefore(start, node) ? -1 : 1)
      if ordering == 0 { break }
      path.push(node)
      node = ordering < 0 ? pages[node].contiguousLeft : pages[node].contiguousRight
    }
    guard node >= 0 else { return root }
    let left = pages[node].contiguousLeft
    let right = pages[node].contiguousRight
    var subtree: Int
    if left < 0 {
      subtree = right
    } else if right < 0 {
      subtree = left
    } else {
      let successor = removeMinimumContiguous(right, path: &path)
      pages[successor.minimum].contiguousLeft = left
      pages[successor.minimum].contiguousRight = successor.root
      subtree = rebalancedContiguous(successor.minimum)
    }
    while let parent = path.pop() {
      if (start == parent ? 0 : (contiguousBefore(start, parent) ? -1 : 1)) < 0 {
        pages[parent].contiguousLeft = subtree
      } else {
        pages[parent].contiguousRight = subtree
      }
      subtree = rebalancedContiguous(parent)
    }
    return subtree
  }

  /// Publish one maximal free run. Its length lives at both edges; only the
  /// head occupies the size-ordered AVL. Interior frames carry no index work.
  private func insertContiguousRun(start: Int, length: Int) {
    guard length > 0, start >= 0, start <= pages.count - length else { return }
    let end = start + length - 1
    pages[start].contiguousRunLength = length
    pages[end].contiguousRunLength = length
    pages[start].contiguousLeft = -1
    pages[start].contiguousRight = -1
    pages[start].contiguousHeight = 1
    index.pointee.contiguousFreeRoot = insertContiguousNode(
      index.pointee.contiguousFreeRoot, node: start)
  }

  private func removeContiguousRun(start: Int) -> Int? {
    guard pages.indices.contains(start) else { return nil }
    let length = pages[start].contiguousRunLength
    guard length > 0, start <= pages.count - length,
      pages[start + length - 1].contiguousRunLength == length
    else { return nil }
    index.pointee.contiguousFreeRoot = removeContiguousNode(
      index.pointee.contiguousFreeRoot, start: start)
    let end = start + length - 1
    pages[start].contiguousRunLength = 0
    pages[end].contiguousRunLength = 0
    pages[start].contiguousLeft = -1
    pages[start].contiguousRight = -1
    pages[start].contiguousHeight = 0
    return length
  }

  /// First run in length/address order whose length is at least `count`.
  /// The probe count is diagnostic evidence that allocation cost is tree
  /// depth, never the number of unrelated holes elsewhere in the reserve.
  private func contiguousCandidate(
    _ count: Int
  ) -> Int? {
    var probes = 0
    return contiguousCandidate(count, probes: &probes)
  }

  private func contiguousCandidate(
    _ count: Int, probes: inout Int
  ) -> Int? {
    var node = index.pointee.contiguousFreeRoot
    var candidate = -1
    while node >= 0 {
      probes += 1
      if pages[node].contiguousRunLength >= count {
        candidate = node
        node = pages[node].contiguousLeft
      } else {
        node = pages[node].contiguousRight
      }
    }
    return candidate >= 0 ? candidate : nil
  }

  /// Claim the head of one indexed free run, leaving any tail indexed as a
  /// shorter run. Validation and index removal happen before the first frame
  /// is marked owned, so failure cannot strand a half-claimed run.
  private func claimContiguousRunAt(_ start: Int, count: Int) -> Bool {
    guard count > 0, pages.indices.contains(start), start <= pages.count - count,
      pages[start].references == 0, pageReserved(start), !pagePhysical(start),
      pages[start].contiguousRunLength >= count,
      let length = removeContiguousRun(start: start)
    else { return false }
    for page in start..<start + count { claimContiguousPage(page) }
    if length > count {
      insertContiguousRun(start: start + count, length: length - count)
    }
    return true
  }

  /// Diagnostic evidence that contiguous allocation follows the AVL lower
  /// bound rather than scanning unrelated reserve holes. Production code does
  /// not expose or depend on this count.
  borrowing func contiguousAllocationProbeCount(_ count: Int) -> Int {
    var probes = 0
    _ = contiguousCandidate(count, probes: &probes)
    return probes
  }

  /// Allocate a contiguous reserve extent through the length-indexed free-run
  /// tree. This is a best-fit-by-length policy rather than a scan for the
  /// lowest address; either satisfies the reserve contract, and the indexed
  /// choice keeps cost logarithmic as fragmentation grows.
  private func allocateContiguousPages(_ count: Int) -> Int? {
    guard count > 0, count <= pages.count,
      let start = contiguousCandidate(count),
      claimContiguousRunAt(start, count: count)
    else { return nil }
    return start
  }

  /// Return one reserve frame, merging constant-time with the maximal free
  /// runs immediately before and after it. Edge duplication means neither
  /// merge nor a later split walks the run it changes.
  private func releaseContiguousPage(_ page: Int) {
    var start = page
    var length = 1
    if page > 0, pages[page - 1].references == 0, pageReserved(page - 1),
      !pagePhysical(page - 1), !pages[page - 1].healthRetired {
      let leftLength = pages[page - 1].contiguousRunLength
      guard leftLength > 0, leftLength <= page,
        let removedLeft = removeContiguousRun(start: page - leftLength)
      else { return }
      start = page - leftLength
      length += removedLeft
    }
    if page + 1 < pages.count, pages[page + 1].references == 0, pageReserved(page + 1),
      !pagePhysical(page + 1), !pages[page + 1].healthRetired {
      let rightStart = page + 1
      let rightLength = pages[rightStart].contiguousRunLength
      guard rightLength > 0, rightStart <= pages.count - rightLength,
        let removedRight = removeContiguousRun(start: rightStart)
      else { return }
      length += removedRight
    }
    insertContiguousRun(start: start, length: length)
  }

  private func claimContiguousPage(_ page: Int) {
    pages[page].references = 1
    pages[page].accessAge = 255
    pages[page].reclaimFirst = false
    linkResidentAge(page)
    pages[page].pins = 0
    pages[page].dirty = false
    clearTags(page)
    zeroPage(page)
  }

  /// Resize a physically contiguous object without moving its existing base.
  /// Shrinking releases exactly the removed tail back to the reserve. Growth
  /// is in-place: a DMA object cannot silently change physical addresses, so
  /// it succeeds only while the adjacent reserve frames are free. A zero-page
  /// object has no base to preserve and allocates a fresh run if grown again.
  private func resizeContiguous(_ object: Int, pages count: Int) -> Bool {
    let oldCount = objects[object].pages
    if count == oldCount { return true }
    // Sequence predicates materialize a protocol witness table containing
    // allocating array entry points; use the same bounded scan explicitly.
    var allZeroPages = true
    if objects[object].physicalBase == 0 {
      for page in 0..<oldCount {
        if entries[entryIndex(object, page: page)].page >= 0 {
          allZeroPages = false
          break
        }
      }
    }
    if objects[object].physicalBase == 0 && allZeroPages {
      if count < oldCount {
        for page in count..<oldCount { replaceBackingEntry(entryIndex(object, page: page), with: MemoryObjectPage()) }
        objects[object].pages = count
        return true
      }
      guard let start = allocateContiguousPages(count) else { return false }
      for page in 0..<count { setEntryFrame(entryIndex(object, page: page), start + page) }
      objects[object].physicalBase = UInt64(start) * UInt64(pageSize)
      objects[object].pages = count
      return true
    }
    if count < oldCount {
      for page in count..<oldCount {
        let entry = entries[entryIndex(object, page: page)]
        guard entry.aliasObject < 0, entry.compressed == nil, entry.swapSlot < 0,
          entry.fileLease == 0, entry.framePins == 0, entry.filePins == 0,
          entry.page >= 0, pages[entry.page].pins == 0
        else { return false }
      }
      for page in count..<oldCount {
        let index = entryIndex(object, page: page)
        releasePage(entries[index].page)
        replaceBackingEntry(index, with: MemoryObjectPage())
      }
      objects[object].pages = count
      if count == 0 { objects[object].physicalBase = 0 }
      return true
    }

    let additional = count - oldCount
    if oldCount == 0 {
      guard let start = allocateContiguousPages(count) else { return false }
      for page in 0..<count {
        setEntryFrame(entryIndex(object, page: page), start + page)
      }
      objects[object].physicalBase = UInt64(start * pageSize)
      objects[object].pages = count
      return true
    }

    guard objects[object].physicalBase % UInt64(pageSize) == 0 else { return false }
    let first = Int(objects[object].physicalBase / UInt64(pageSize))
    guard first <= pages.count - oldCount else { return false }
    for page in 0..<oldCount {
      let entry = entries[entryIndex(object, page: page)]
      guard entry.aliasObject < 0, entry.page == first + page else { return false }
    }
    let extensionStart = first + oldCount
    guard extensionStart <= pages.count - additional else { return false }
    guard claimContiguousRunAt(extensionStart, count: additional) else { return false }
    for page in oldCount..<count {
      setEntryFrame(entryIndex(object, page: page), first + page)
    }
    objects[object].pages = count
    return true
  }

  private func releasePage(_ page: Int) {
    guard pages.indices.contains(page), pages[page].references != 0 else { return }
    pages[page].references -= 1
    refreshCompressionCandidatesForFrame(page)
    if pages[page].references == 0 {
      unlinkResidentAge(page)
      pages[page].pins = 0
      pages[page].dirty = false
      // A frame retired for memory health never returns to any allocator,
      // even when the last object reference is later destroyed. It remains
      // outside buddy blocks, large-page reservations and contiguous runs.
      if pages[page].healthRetired { return }
      if pageOrdinary(page) {
        index.pointee.ordinaryFreeCount += 1
        index.pointee.lastFrameListSteps = 0
        if let head = reservationContaining(page) {
          // The frame goes back to its reservation; a reservation with no
          // frame left in use returns to the buddy lists whole.
          pages[head].reservationPopulated -= 1
          index.pointee.reservedFreeFrames += 1
          if pages[head].reservationPopulated == 0 {
            freeBlock(head, order: forgetReservation(head))
          }
        } else {
          freeBlock(page, order: 0)
        }
      } else if pageReserved(page) && !pagePhysical(page) {
        releaseContiguousPage(page)
      }
    }
  }

  public borrowing func create(
    kind: MemoryObjectKind, pages count: Int, physicalBase: UInt64? = nil,
    physicalUse: PhysicalMemoryUse? = nil, fileObject: UInt64 = 0, fileSize: UInt64 = 0
  ) -> MemoryObjectHandle? {
    // File objects must bind the TRFS pager object identity and byte size at
    // creation: a file object without its binding would silently serve
    // demand-zero pages as file content. The page count is exactly the size
    // rounding; the pager zeroes the final partial page tail.
    guard kind != .empty && kind != .clone, count >= 0, count <= pageCapacity,
      let slot = emptyObjectSlot()
    else { return nil }
    if kind == .file {
      guard fileObject != 0, fileSize != 0, physicalBase == nil, physicalUse == nil,
        count != 0, fileSize <= UInt64(count) * UInt64(pageSize),
        fileSize > UInt64(count - 1) * UInt64(pageSize)
      else { return nil }
    } else {
      guard fileObject == 0, fileSize == 0 else { return nil }
    }
    var physicalFirstPage = -1
    var contiguousFirstPage = -1
    if kind == .physical {
      guard let physicalBase, alignedTo(physicalBase, alignment: UInt64(pageSize)),
        physicalUse != nil, count != 0
      else { return nil }
      let first = physicalBase / UInt64(pageSize)
      guard first <= UInt64(Int.max), count <= pages.count else { return nil }
      physicalFirstPage = Int(first)
      guard physicalFirstPage <= pages.count - count else { return nil }
      for page in physicalFirstPage..<physicalFirstPage + count {
        guard pagePhysical(page), pages[page].references == 0 else { return nil }
      }
    } else if kind == .contiguous {
      // A contiguous object is the owner of whatever free reserve run the
      // object space selects. User creation cannot choose a physical base:
      // the base is derived from that run after allocation, never supplied
      // through the syscall surface.
      guard physicalBase == nil, physicalUse == nil, count != 0,
        let base = allocateContiguousPages(count)
      else { return nil }
      contiguousFirstPage = base
    } else if physicalBase != nil || physicalUse != nil { return nil }
    claimEmptyObject(slot)
    objects[slot].kind = kind
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = kind == .contiguous
      ? UInt64(contiguousFirstPage) * UInt64(pageSize) : physicalBase ?? 0
    objects[slot].physicalUse = physicalUse
    objects[slot].cachePolicy = kind == .physical && physicalUse == .mmioRange ? .device : .writeBack
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    objects[slot].fileObject = kind == .file ? fileObject : 0
    objects[slot].fileSize = kind == .file ? fileSize : 0
    objects[slot].fileOffset = 0
    objects[slot].fileLastAccess = -1
    objects[slot].fileAccessStride = 0
    objects[slot].fileAccessPattern = .random
    if kind == .contiguous {
      for page in 0..<count {
        setEntryFrame(entryIndex(slot, page: page), contiguousFirstPage + page)
      }
    } else if kind == .physical {
      for page in 0..<count {
        let backing = physicalFirstPage + page
        pages[backing].references = 1
        pages[backing].accessAge = 255
        pages[backing].reclaimFirst = false
        linkResidentAge(backing)
        pages[backing].pins = 0
        pages[backing].dirty = false
        setEntryFrame(entryIndex(slot, page: page), backing)
      }
    }
    return MemoryObjectHandle(slot: slot, generation: objects[slot].generation)
  }

  private func destroyInternal(
    _ handle: MemoryObjectHandle,
    validateCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    validateSwap: (Int, UInt64) -> Bool,
    dropSwap: (Int) -> Bool,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), objects[object].kind != .empty else { return false }
    // Shared slices are object-lifetime references. Finalizing the parent
    // while one exists would leave the child aliasing reused object storage,
    // so destruction is fail-closed until every window is destroyed first.
    guard objects[object].sliceReferences == 0 else { return false }
    for page in 0..<objects[object].pages {
      let entry = entries[entryIndex(object, page: page)]
      if entry.framePins != 0 || entry.filePins != 0 { return false }
      if entry.aliasObject >= 0 {
        guard let location = backingLocation(object, page: page),
          entries[location.index].aliasReferences != 0
        else { return false }
        if objects[object].sealed {
          guard entries[location.index].writeSealReferences != 0
          else { return false }
        }
        continue
      }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      if let compressed = entry.compressed, !validateCompressed(compressed) { return false }
      if entry.swapSlot >= 0, !validateSwap(entry.swapSlot, entry.swapNonce) { return false }
    }
    if objects[object].kind != .shared {
      if leaseBlocking(object, pageRange: 0..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: 0..<objects[object].pages, unpinFilePage: unpinFilePage)
      }
    }
    if objects[object].kind == .shared { unlinkCachePolicySharedView(object) }
    for page in 0..<objects[object].pages {
      let index = entryIndex(object, page: page)
      let entry = entries[index]
      if entry.aliasObject >= 0 {
        let backing = entryIndex(entry.aliasObject, page: entry.aliasPage)
        if objects[object].sealed {
          entries[backing].writeSealReferences -= 1
        }
        entries[backing].aliasReferences -= 1
        objects[entry.aliasObject].sliceReferences -= 1
      } else {
        if entry.page >= 0 { releasePage(entry.page) }
        if let compressed = entry.compressed { _ = dropCompressed(compressed) }
        if entry.swapSlot >= 0 { _ = dropSwap(entry.swapSlot) }
      }
      replaceBackingEntry(index, with: MemoryObjectPage())
    }
    unlinkVolatileObject(object)
    objects[object].kind = .empty
    objects[object].pages = 0
    objects[object].physicalBase = 0
    objects[object].sealed = false
    objects[object].sliceReferences = 0
    objects[object].freeNext = index.pointee.objectFreeHead
    index.pointee.objectFreeHead = object
    index.pointee.objectFreeCount += 1
    return true
  }

  /// Destroy an object that does not reference compressed storage. Compressed
  /// objects must use the pool-aware overload so their final block reference
  /// is dropped rather than leaked.
  public borrowing func destroy(
    _ handle: MemoryObjectHandle, unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    destroyInternal(
      handle, validateCompressed: { _ in false }, dropCompressed: { _ in false },
      validateSwap: { _, _ in false }, dropSwap: { _ in false }, unpinFilePage: unpinFilePage)
  }

  public borrowing func destroy(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    destroyInternal(
      handle,
      validateCompressed: { compressed in
        compressedReferenceValid(compressed, primary: &pool, population: population)
      },
      dropCompressed: { compressed in
        discardCompressedReference(compressed, primary: &pool, population: population)
      },
      validateSwap: { _, _ in false },
      dropSwap: { _ in false },
      unpinFilePage: unpinFilePage
    )
  }

  /// Destroy an object whose pages may be compressed, swapped, or both. Swap
  /// references are validated against their publication nonce before anything
  /// is dropped, so a stale or reused slot can never be retired by mistake.
  public borrowing func destroy(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger, unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    destroyInternal(
      handle,
      validateCompressed: { compressed in
        compressedReferenceValid(compressed, primary: &pool, population: population)
      },
      dropCompressed: { compressed in
        discardCompressedReference(compressed, primary: &pool, population: population)
      },
      validateSwap: { slot, nonce in
        ledger.nonce(slot) == nonce && ledger.metadata(slot) != nil
      },
      dropSwap: { ledger.retire($0) },
      unpinFilePage: unpinFilePage
    )
  }

  public borrowing func info(_ handle: MemoryObjectHandle) -> (
    kind: MemoryObjectKind, pages: Int, cachePolicy: MemoryCachePolicy, sealed: Bool,
    volatile: Bool, physicalBase: UInt64
  )? {
    guard let object = objectIndex(handle) else { return nil }
    return (
      objects[object].kind, objects[object].pages, objects[object].cachePolicy,
      objects[object].sealed, objects[object].purge.isVolatile, objects[object].physicalBase
    )
  }

  /// Whether the object's holes are filled from a file: a file object, or a
  /// clone or slice of one. Such an object needs its file kept open for as
  /// long as it lives.
  public borrowing func namesFile(_ handle: MemoryObjectHandle) -> Bool {
    guard let object = objectIndex(handle) else { return false }
    return fileBacked(object)
  }

  public borrowing func physicalUse(_ handle: MemoryObjectHandle) -> PhysicalMemoryUse? {
    guard let object = objectIndex(handle), objects[object].kind == .physical else { return nil }
    return objects[object].physicalUse
  }

  private func rollbackClone(
    _ slot: Int, before limit: Int, dropCompressed: (CompressedPage) -> Bool,
    dropSwap: (Int) -> Bool
  ) {
    for page in 0..<limit {
      let index = entryIndex(slot, page: page)
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = dropCompressed(compressed) }
      if entry.swapSlot >= 0 { _ = dropSwap(entry.swapSlot) }
      replaceBackingEntry(index, with: MemoryObjectPage())
    }
  }

  private func cloneInternal(
    _ parent: MemoryObjectHandle,
    retainCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    retainSwap: (Int) -> Bool,
    dropSwap: (Int) -> Bool
  ) -> MemoryObjectHandle? {
    cloneWindow(
      parent, offset: 0, count: nil,
      retainCompressed: retainCompressed, dropCompressed: dropCompressed,
      retainSwap: retainSwap, dropSwap: dropSwap)
  }

  /// Copy-on-write snapshot of the page window [offset, offset+count) of the
  /// parent. The clone's page i aliases the parent's page offset+i under the
  /// same copy-on-write discipline as a full clone: write faults and object
  /// writes snapshot into private frames, shared frames are never dirtied
  /// through either object. A nil count clones to the parent's end.
  private func cloneWindow(
    _ parent: MemoryObjectHandle, offset: Int, count requestedCount: Int?,
    retainCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    retainSwap: (Int) -> Bool,
    dropSwap: (Int) -> Bool
  ) -> MemoryObjectHandle? {
    // File-backed clones are private file mappings. Cache leases themselves
    // are not copied: doing so would hand two owners one lease token. A hole
    // in the clone names the same immutable file object and faults back
    // through the pager, while write faults snapshot the cache page into a
    // private anonymous frame.
    guard let source = objectIndex(parent),
      objects[source].kind != .physical,
      offset >= 0, offset <= objects[source].pages,
      let slot = emptyObjectSlot()
    else { return nil }
    let count = requestedCount ?? (objects[source].pages - offset)
    guard count >= 0, count <= objects[source].pages - offset, count <= pageCapacity
    else { return nil }
    // Shared slices resolve to their backing entries first. File windows
    // retain the corresponding absolute offset for later pager faults.
    let firstBacking = count == 0 ? nil : backingLocation(source, page: offset)
    var fileOffset: UInt64 = 0
    if count != 0 {
      guard let firstBacking else { return nil }
      if fileBacked(firstBacking.object) {
        guard let firstOffset = filePageOffset(firstBacking.object, page: firstBacking.page)
        else { return nil }
        fileOffset = firstOffset
        for page in 0..<count {
          guard let location = backingLocation(source, page: offset + page),
            location.object == firstBacking.object,
            location.page == firstBacking.page + page
          else { return nil }
        }
      }
    } else if fileBacked(source) {
      fileOffset = objects[source].fileOffset
    }
    for page in 0..<count {
      guard let location = backingLocation(source, page: offset + page),
        objects[location.object].kind != .physical
      else {
        rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
        return nil
      }
      var sourceEntry = entries[location.index]
      let destination = entryIndex(slot, page: page)
      replaceBackingEntry(destination, with: MemoryObjectPage())
      if sourceEntry.filePins != 0
        || (sourceEntry.fileLease != 0 && fileLeaseIsPinned(location.object, page: location.page)) {
        rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
        return nil
      }
      var retainedCompressed: CompressedPage?
      if let compressed = sourceEntry.compressed {
        guard retainCompressed(compressed) else {
          rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
          return nil
        }
        retainedCompressed = compressed
      }
      var retainedSwap = false
      if sourceEntry.swapSlot >= 0 {
        guard retainSwap(sourceEntry.swapSlot) else {
          if let compressed = retainedCompressed { _ = dropCompressed(compressed) }
          rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
          return nil
        }
        retainedSwap = true
      }
      if sourceEntry.page >= 0 {
        // A pinned frame is wired for DMA by its owner. Cloning it would
        // share the pin count with an object that never took the pin, and
        // the clone unpin path could then drop the owner wiring while the
        // device is still using the frame. Clone fails closed instead.
        guard pages[sourceEntry.page].references != .max,
          pages[sourceEntry.page].pins == 0
        else {
          if let compressed = retainedCompressed { _ = dropCompressed(compressed) }
          if retainedSwap { _ = dropSwap(sourceEntry.swapSlot) }
          rollbackClone(slot, before: page, dropCompressed: dropCompressed, dropSwap: dropSwap)
          return nil
        }
        pages[sourceEntry.page].references += 1
        refreshCompressionCandidatesForFrame(sourceEntry.page)
      }
      sourceEntry.fileLease = 0
      sourceEntry.leasePhysical = 0
      sourceEntry.leaseDirty = false
      sourceEntry.leaseWritable = false
      sourceEntry.filePins = 0
      sourceEntry.framePins = 0
      sourceEntry.writeSealReferences = 0
      sourceEntry.aliasFilePins = 0
      sourceEntry.aliasReferences = 0
      replaceBackingEntry(destination, with: sourceEntry)
    }
    claimEmptyObject(slot)
    objects[slot].kind = .clone
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = 0
    let metadataSource = firstBacking?.object ?? source
    objects[slot].fileObject = fileBacked(metadataSource) ? objects[metadataSource].fileObject : 0
    objects[slot].fileSize = fileBacked(metadataSource) ? objects[metadataSource].fileSize : 0
    objects[slot].fileOffset = fileOffset
    objects[slot].fileLastAccess = -1
    objects[slot].fileAccessStride = 0
    objects[slot].fileAccessPattern = .random
    objects[slot].cachePolicy = objects[source].cachePolicy
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    return MemoryObjectHandle(slot: slot, generation: objects[slot].generation)
  }

  /// Clone an object without compressed pages. The pool-aware overload is the
  /// general operation; this entry point deliberately fails rather than
  /// silently aliasing or dropping compressed-block ownership.
  public borrowing func clone(_ parent: MemoryObjectHandle) -> MemoryObjectHandle? {
    cloneInternal(
      parent, retainCompressed: { _ in false }, dropCompressed: { _ in false },
      retainSwap: { _ in false }, dropSwap: { _ in false })
  }

  public borrowing func clone(
    _ parent: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> MemoryObjectHandle? {
    cloneInternal(
      parent,
      retainCompressed: { compressed in
        retainCompressedReference(compressed, primary: &pool, population: population)
      },
      dropCompressed: { compressed in
        discardCompressedReference(compressed, primary: &pool, population: population)
      },
      retainSwap: { _ in false },
      dropSwap: { _ in false }
    )
  }

  /// Clone an object whose pages may be compressed, swapped, or both. Shared
  /// swap slots are retained exactly like shared compressed blocks.
  public borrowing func clone(
    _ parent: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> MemoryObjectHandle? {
    cloneInternal(
      parent,
      retainCompressed: { compressed in
        retainCompressedReference(compressed, primary: &pool, population: population)
      },
      dropCompressed: { compressed in
        discardCompressedReference(compressed, primary: &pool, population: population)
      },
      retainSwap: { ledger.retainSlot($0) },
      dropSwap: { ledger.retire($0) }
    )
  }

  /// Copy-on-write slice of the page window [offset, offset+count): the
  /// LibTessera SliceOptions.CopyOnWrite snapshot. Shared-window slices are
  /// not this operation — they alias without copy-on-write and the write
  /// path never silently drops that discipline. This entry point fails
  /// closed on compressed or swapped pages exactly like plain clone.
  public borrowing func sliceCopyOnWrite(
    _ parent: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    cloneWindow(
      parent, offset: offset, count: count,
      retainCompressed: { _ in false }, dropCompressed: { _ in false },
      retainSwap: { _ in false }, dropSwap: { _ in false })
  }

  /// Snapshot a page window while retaining compressed and swapped backing.
  public borrowing func sliceCopyOnWrite(
    _ parent: MemoryObjectHandle, offset: Int, count: Int,
    compressedPool pool: inout CompressedSegment, swapLedger ledger: inout SwapLedger,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> MemoryObjectHandle? {
    cloneWindow(
      parent, offset: offset, count: count,
      retainCompressed: { compressed in
        retainCompressedReference(compressed, primary: &pool, population: population)
      },
      dropCompressed: { compressed in
        discardCompressedReference(compressed, primary: &pool, population: population)
      },
      retainSwap: { ledger.retainSlot($0) }, dropSwap: { ledger.retire($0) })
  }


  /// Shared slice of the page window [offset, offset+count): every entry is
  /// a write-through alias of the ultimate parent entry. Unlike a clone this
  /// copies no backing reference, so holes materialized later through either
  /// object are the same backing. The alias references pin the parent object
  /// finalization, not the individual frames; DMA pins remain per object
  /// entry so one view can never release another view's wiring.
  public borrowing func sliceShared(
    _ parent: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    guard let source = objectIndex(parent), count > 0,
      offset >= 0, offset <= objects[source].pages,
      count <= objects[source].pages - offset, count <= pageCapacity,
      let slot = emptyObjectSlot(),
      let firstBacking = backingLocation(source, page: offset)
    else { return nil }
    let cachePolicyOwner = firstBacking.object
    var physicalBase = objects[source].physicalBase
    if physicalBase != 0 {
      let byteOffset = UInt64(offset) * UInt64(pageSize)
      guard physicalBase <= UInt64.max - byteOffset else { return nil }
      physicalBase += byteOffset
    }
    var created = 0
    for page in 0..<count {
      guard let location = backingLocation(source, page: offset + page),
        location.object == cachePolicyOwner,
        objects[location.object].sliceReferences != .max
      else {
        for prior in 0..<created {
          let index = entryIndex(slot, page: prior)
          let target = entries[index].aliasObject
          if target >= 0 {
            objects[target].sliceReferences -= 1
            let backing = entryIndex(target, page: entries[index].aliasPage)
            entries[backing].aliasReferences -= 1
          }
          replaceBackingEntry(index, with: MemoryObjectPage())
        }
        return nil
      }
      var entry = MemoryObjectPage()
      entry.aliasObject = location.object
      entry.aliasPage = location.page
      guard entries[location.index].aliasReferences != .max else {
        for prior in 0..<created {
          let index = entryIndex(slot, page: prior)
          let target = entries[index].aliasObject
          if target >= 0 {
            objects[target].sliceReferences -= 1
            let backing = entryIndex(target, page: entries[index].aliasPage)
            entries[backing].aliasReferences -= 1
          }
          replaceBackingEntry(index, with: MemoryObjectPage())
        }
        return nil
      }
      objects[location.object].sliceReferences += 1
      entries[location.index].aliasReferences += 1
      replaceBackingEntry(entryIndex(slot, page: page), with: entry)
      created += 1
    }
    claimEmptyObject(slot)
    objects[slot].kind = .shared
    objects[slot].pages = count
    objects[slot].generation += 1
    objects[slot].physicalBase = physicalBase
    objects[slot].physicalUse = nil
    objects[slot].cachePolicy = objects[source].cachePolicy
    objects[slot].purge = PurgeState(isVolatile: false, lost: false)
    objects[slot].sealed = false
    objects[slot].fileObject = 0
    objects[slot].fileSize = 0
    objects[slot].fileOffset = 0
    objects[slot].fileLastAccess = -1
    objects[slot].fileAccessStride = 0
    objects[slot].fileAccessPattern = .random
    objects[slot].sliceReferences = 0
    linkCachePolicySharedView(owner: cachePolicyOwner, view: slot)
    return MemoryObjectHandle(slot: slot, generation: objects[slot].generation)
  }

  private func touch(_ page: Int) {
    guard page >= 0 else { return }
    pages[page].accessAge = 255
    // A frame somebody uses is no longer first in line, whoever froze.
    pages[page].reclaimFirst = false
    linkResidentAge(page)
    refreshCompressionCandidatesForFrame(page)
  }

  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  private func materialize(
    _ object: Int, page: Int, placement: LargePagePlacement? = nil,
    preferredNode: Int? = nil
  ) -> Int? {
    guard let location = backingLocation(object, page: page) else { return nil }
    let backingObject = location.object
    let entry = location.index
    guard !entries[entry].backingFailed else { return nil }
    let old = entries[entry].page
    if old < 0 {
      guard entries[entry].compressed == nil, entries[entry].swapSlot < 0 else { return nil }
      // File holes are file-cache content; zero-filling one would fabricate
      // file data. They become resident only through a pager lease.
      guard (!fileBacked(backingObject) || entries[entry].privateZero),
        entries[entry].fileLease == 0
      else { return nil }
      if objects[backingObject].kind == .contiguous {
        // Volatile contiguous discard is whole-object. Rematerialization must
        // therefore allocate one fresh run; partially filling holes would
        // silently break the object's physical contiguity.
        for residentPage in 0..<objects[backingObject].pages {
          let index = entryIndex(backingObject, page: residentPage)
          guard entries[index].page < 0, entries[index].compressed == nil,
            entries[index].swapSlot < 0, entries[index].fileLease == 0
          else { return nil }
        }
        guard let start = allocateContiguousPages(objects[backingObject].pages) else { return nil }
        for residentPage in 0..<objects[backingObject].pages {
          setEntryFrame(entryIndex(backingObject, page: residentPage), start + residentPage)
        }
        objects[backingObject].physicalBase = UInt64(start) * UInt64(pageSize)
        linkVolatileObject(backingObject)
        return entries[entry].page
      }
      guard
        let allocated = allocatePage(
          placing: framePlacement(placement, object: backingObject, page: location.page),
          preferredNode: preferredNode)
      else { return nil }
      setEntryFrame(entry, allocated)
      linkVolatileObject(backingObject)
      return allocated
    }
    if pages[old].references == 1 {
      touch(old)
      linkVolatileObject(backingObject)
      return old
    }
    if objects[backingObject].kind == .contiguous {
      // A write through the contiguous parent cannot move that parent to an
      // ordinary copy: every frame in the object must preserve its externally
      // meaningful contiguous placement. Preserve the snapshot instead by
      // retargeting every clone entry sharing this frame to one ordinary copy.
      var shareEntries = 0
      var ownerSeen = false
      var malformedShareList = false
      var share = pages[old].frameShareHead
      while share >= 0 {
        shareEntries += 1
        if share == entry { ownerSeen = true }
        guard entries.indices.contains(share), entries[share].frameShareLinked,
          entries[share].aliasObject < 0, entries[share].page == old
        else {
          malformedShareList = true
          break
        }
        share = entries[share].frameShareNext
      }
      index.pointee.lastContiguousCowShareVisits = shareEntries
      guard !malformedShareList, ownerSeen, shareEntries > 1,
        pages[old].references == shareEntries,
        let copy = allocatePage(
          preferredNode: frameMemoryNode(old), useScopedNode: false)
      else { return nil }
      unsafe pagePointer(copy).copyMemory(from: pagePointer(old), byteCount: pageSize)
      pages[copy].tags = pages[old].tags
      pages[copy].pins = 0
      pages[copy].dirty = false
      pages[copy].references = shareEntries - 1
      share = pages[old].frameShareHead
      while share >= 0 {
        let next = entries[share].frameShareNext
        if share != entry { setEntryFrame(share, copy) }
        share = next
      }
      pages[old].references = 1
      refreshCompressionCandidatesForFrame(old)
      touch(old)
      linkVolatileObject(backingObject)
      return old
    }
    guard
      let copy = allocatePage(
        placing: framePlacement(placement, object: backingObject, page: location.page),
        preferredNode: preferredNode)
    else { return nil }
    unsafe pagePointer(copy).copyMemory(from: pagePointer(old), byteCount: pageSize)
    pages[copy].tags = pages[old].tags
    pages[copy].pins = 0
    pages[copy].dirty = false
    pages[old].references -= 1
    setEntryFrame(entry, copy)
    linkVolatileObject(backingObject)
    return copy
  }

  /// Restore every compressed or swapped page in a range to residency.
  /// Demand-zero holes stay holes: restoration never materializes zero pages
  /// the caller did not ask for. Frame scratch is sliced per page because tag
  /// state — and therefore exact logical frame size — varies across entries.
  /// File-cache frame memory of a leased entry. In the host representation
  /// the lease's physical identity is the frame address itself: the kernel
  /// reads and writes frame memory directly, exactly like the hardware it
  /// models. The pager owns the frame and never reuses it while leased.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func leasePointer(_ physical: UInt64) -> UnsafeMutableRawPointer {
    unsafe UnsafeMutableRawPointer(bitPattern: UInt(physical))!
  }

  /// Lease validation for lifecycle operations: an entry holding a file-cache
  /// lease can only be released through the pager's unpin, so the operation
  /// fails closed when the caller supplies none. Unpinning cannot fail, so
  /// validation is the only gate.
  private func leaseBlocking(_ object: Int, pageRange: Range<Int>, unpinFilePage: FilePageUnpin?) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      let entry = entries[location.index]
      if entry.fileLease != 0 {
        if fileLeaseIsPinned(location.object, page: location.page) { return true }
        if case .none = unpinFilePage { return true }
      }
    }
    return false
  }

  private func releaseLeases(_ object: Int, pageRange: Range<Int>, unpinFilePage: FilePageUnpin) {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { continue }
      let index = location.index
      if entries[index].fileLease != 0 {
        unpinFilePage(entries[index].fileLease, entries[index].leaseDirty)
        unlinkFileLeaseEntry(index)
        entries[index].fileLease = 0
        entries[index].leasePhysical = 0
        entries[index].leaseDirty = false
        entries[index].leaseWritable = false
        entries[index].filePins = 0
        entries[index].framePins = 0
        unlinkFileEvict(index)
        noteFootprint(index)
      }
    }
  }

  private func fileBacked(_ object: Int) -> Bool {
    objects[object].kind == .file || objects[object].fileObject != 0
  }

  private func filePageOffset(_ object: Int, page: Int) -> UInt64? {
    let (relative, multiplied) = UInt64(page).multipliedReportingOverflow(by: UInt64(pageSize))
    let (offset, added) = objects[object].fileOffset.addingReportingOverflow(relative)
    return multiplied || added ? nil : offset
  }

  private func fileValidBytes(_ object: Int, offset: UInt64) -> UInt64 {
    return min(UInt64(pageSize), objects[object].fileSize - offset)
  }

  /// Install or upgrade the lease for a shared file-cache page. A read lease
  /// is never written through; write access atomically upgrades it in the pager.
  /// The lease token and frame stay owned across the write-fault gate; they
  /// are never release-plus-repinned before unmapping or TLB invalidation.
  private func installFileLease(
    _ object: Int, page: Int, write: Bool,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?,
    upgradeFilePage: FilePageUpgrade?
  ) -> Bool {
    let index = entryIndex(object, page: page)
    if entries[index].fileLease != 0 {
      guard !write || entries[index].leaseWritable else {
        guard let upgradeFilePage else { return false }
        let token = entries[index].fileLease
        let physical = entries[index].leasePhysical
        let upgraded = upgradeFilePage(token)
        guard upgraded.token == token, upgraded.physical == physical,
          alignedTo(upgraded.physical, alignment: UInt64(pageSize)),
          validExtent(upgraded.physical, length: UInt64(pageSize))
        else { return false }
        entries[index].leaseWritable = true
        return true
      }
      return true
    }
    guard let pinFilePage, let unpinFilePage else { return false }
    guard let offset = filePageOffset(object, page: page), offset < objects[object].fileSize
    else { return false }
    let validBytes = fileValidBytes(object, offset: offset)
    let lease = pinFilePage(
      objects[object].fileObject, offset, validBytes, UInt64(pageSize), write)
    guard lease.token != 0 else { return false }
    guard alignedTo(lease.physical, alignment: UInt64(pageSize)),
      validExtent(lease.physical, length: UInt64(pageSize))
    else {
      unpinFilePage(lease.token, false)
      return false
    }
    entries[index].fileLease = lease.token
    entries[index].leasePhysical = lease.physical
    entries[index].leaseDirty = false
    entries[index].leaseWritable = write
    linkFileLeaseEntry(index)
    refreshFileEvictCandidate(index)
    noteFootprint(index)
    linkVolatileObject(object)
    return true
  }

  /// A write to a private file mapping snapshots the cache page into an
  /// anonymous frame and drops the cache lease. The cache frame itself is
  /// never made writable for a clone.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  private func privatizeFilePage(
    _ object: Int, page: Int,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?,
    upgradeFilePage: FilePageUpgrade?, preferredNode: Int? = nil
  ) -> Bool {
    let index = entryIndex(object, page: page)
    guard entries[index].page < 0, entries[index].compressed == nil,
      entries[index].swapSlot < 0
    else { return entries[index].fileLease == 0 }
    if entries[index].fileLease == 0 {
      guard installFileLease(
        object, page: page, write: false, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
      else { return false }
    }
    guard let unpinFilePage,
      let copy = allocatePage(
        placing: framePlacement(nil, object: object, page: page), preferredNode: preferredNode)
    else { return false }
    unsafe pagePointer(copy).copyMemory(
      from: UnsafeRawPointer(leasePointer(entries[index].leasePhysical)), byteCount: pageSize)
    unpinFilePage(entries[index].fileLease, entries[index].leaseDirty)
    unlinkFileLeaseEntry(index)
    entries[index].fileLease = 0
    entries[index].leasePhysical = 0
    entries[index].leaseDirty = false
    entries[index].leaseWritable = false
    unlinkFileEvict(index)
    setEntryFrame(index, copy)
    return true
  }

  /// Track file-fault locality. One forward adjacent move is sequential;
  /// a repeated forward stride larger than one is strided; backward or
  /// changing movement is random. Readahead is forward-only because prefetching
  /// before the current fault would be speculation unsupported by the access.
  private func noteFileFault(_ object: Int, page: Int) {
    let last = objects[object].fileLastAccess
    guard last != page else { return }
    if last < 0 {
      objects[object].fileAccessPattern = .random
      objects[object].fileAccessStride = 0
    } else if page == last + 1 {
      objects[object].fileAccessPattern = .sequential
      objects[object].fileAccessStride = 1
    } else if page > last {
      let delta = UInt64(page - last)
      if delta == objects[object].fileAccessStride && delta > 1 {
        objects[object].fileAccessPattern = .strided
      } else {
        objects[object].fileAccessPattern = .random
        objects[object].fileAccessStride = delta
      }
    } else {
      objects[object].fileAccessPattern = .random
      objects[object].fileAccessStride = 0
    }
    objects[object].fileLastAccess = page
  }

  /// Opportunistically warm the file cache at predicted forward positions.
  /// The prefetched lease is released immediately: readahead must never become
  /// demand-resident memory or transfer a second lease owner into the object.
  /// Pin failure stops the opportunistic scan without affecting the real fault.
  private func prefetchFileReadAhead(
    _ object: Int, page: Int, context: FileReadAheadContext?,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?
  ) {
    guard let context, let pinFilePage, let unpinFilePage else { return }
    let pattern = objects[object].fileAccessPattern
    let stride = objects[object].fileAccessStride
    let wanted = readAheadPages(
      pattern: pattern, qos: context.qos, stridePages: stride,
      freePages: UInt64(freeOrdinaryPages()), reservePages: context.reservePages)
    guard wanted != 0 else { return }
    for step in UInt64(1)...wanted {
      var ahead = step
      if pattern == .strided {
        guard stride != 0, step <= UInt64.max / stride else { break }
        ahead = stride * step
      }
      guard UInt64(page) <= UInt64.max - ahead else { break }
      let target64 = UInt64(page) + ahead
      guard target64 < UInt64(objects[object].pages), target64 <= UInt64(Int.max) else { break }
      let target = Int(target64)
      let entry = entries[entryIndex(object, page: target)]
      if entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0
        || entry.fileLease != 0 || entry.privateZero
      {
        continue
      }
      guard let offset = filePageOffset(object, page: target), offset < objects[object].fileSize
      else { break }
      let lease = pinFilePage(
        objects[object].fileObject, offset, fileValidBytes(object, offset: offset),
        UInt64(pageSize), false)
      guard lease.token != 0 else { break }
      unpinFilePage(lease.token, false)
    }
  }

  private func noteFileFaultAndReadAhead(
    _ object: Int, page: Int, context: FileReadAheadContext?,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?
  ) {
    noteFileFault(object, page: page)
    prefetchFileReadAhead(
      object, page: page, context: context, pinFilePage: pinFilePage,
      unpinFilePage: unpinFilePage)
  }

  /// Prepare file-backed access. Shared file objects use the pager lease for
  /// both reads and writes; clones pin read-only for reads and copy on write.
  private func prepareFileAccess(
    _ object: Int, page: Int, write: Bool,
    pinFilePage: FilePagePin?, unpinFilePage: FilePageUnpin?,
    upgradeFilePage: FilePageUpgrade?, preferredNode: Int? = nil
  ) -> Bool {
    guard fileBacked(object) else { return false }
    if objects[object].kind == .clone, write {
      return privatizeFilePage(
        object, page: page, pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage, preferredNode: preferredNode)
    }
    return installFileLease(
      object, page: page, write: write, pinFilePage: pinFilePage,
      unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
  }

  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the word is only handed back to it.
  private func resolveBackingPages(
    _ object: Int, pageRange: Range<Int>,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    writable: Bool = false,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let backingObject = location.object
      let backingPage = location.page
      let handle = MemoryObjectHandle(slot: backingObject, generation: objects[backingObject].generation)
      let entry = entries[location.index]
      if let compressed = entry.compressed {
        let logical = Int(frameBytes(UInt64(pageSize), tagged: entry.compressedTagged))
        guard frameScratch.count >= logical else { return false }
        let frame = unsafe UnsafeMutableBufferPointer(start: frameScratch.baseAddress, count: logical)
        let decompressed: Bool
        if compressed.segmentIdentity == pool.identity {
          decompressed = unsafe decompressPage(handle, page: backingPage, scratch: frame, pool: &pool)
        } else if let segment = unsafe population?.pool(forIdentity: compressed.segmentIdentity) {
          decompressed = unsafe decompressPage(
            handle, page: backingPage, scratch: frame,
            pool: &segment.pointee)  // Invariant: population lookup returns composition-pinned segment storage valid for this serialized restoration.
        } else {
          return false
        }
        guard decompressed else { return false }
      } else if entry.swapSlot >= 0 {
        guard let backing = unsafe swapInput(entry.swapSlot) else { return false }
        guard unsafe swapInPage(
          handle, page: backingPage, ledger: &ledger, key: key, swapInput: backing,
          frameScratch: frameScratch, compressedScratch: compressedScratch,
          nonceScratch: nonceScratch)
        else { return false }
      } else if entry.fileLease != 0
        || (entry.page < 0 && fileBacked(backingObject) && !entry.privateZero) {
        // File holes restore through the pager, never through zero-fill. A
        // clone write restores into a private copy rather than the cache.
        guard prepareFileAccess(
          backingObject, page: backingPage, write: writable, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
        else { return false }
      }
    }
    return true
  }

  private func validRange(_ object: Int, offset: Int, count: Int) -> Bool {
    count >= 0 && offset >= 0 && offset <= objects[object].pages * pageSize
      && count <= objects[object].pages * pageSize - offset
  }

  private func compressedInRange(_ object: Int, pageRange: Range<Int>) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      if entries[location.index].compressed != nil { return true }
    }
    return false
  }

  private func compressedInByteRange(_ object: Int, offset: Int, count: Int) -> Bool {
    if count == 0 { return false }
    let first = offset / pageSize
    let last = (offset + count - 1) / pageSize
    return compressedInRange(object, pageRange: first..<(last + 1))
  }

  private func hasCompressed(_ object: Int) -> Bool {
    compressedInRange(object, pageRange: 0..<objects[object].pages)
  }

  private func swappedInRange(_ object: Int, pageRange: Range<Int>) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      if entries[location.index].swapSlot >= 0 { return true }
    }
    return false
  }

  private func swappedInByteRange(_ object: Int, offset: Int, count: Int) -> Bool {
    if count == 0 { return false }
    let first = offset / pageSize
    let last = (offset + count - 1) / pageSize
    return swappedInRange(object, pageRange: first..<(last + 1))
  }

  private func hasSwapped(_ object: Int) -> Bool {
    swappedInRange(object, pageRange: 0..<objects[object].pages)
  }

  /// File-backed holes that have no lease yet. Their content lives in the
  /// file cache; reading them as zero or zero-filling them on write would
  /// fabricate file data, so every kernel operation must either restore them
  /// through the pager or fail.
  private func unrestoredFileHoleInRange(_ object: Int, pageRange: Range<Int>) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return true }
      guard fileBacked(location.object) else { continue }
      let entry = entries[location.index]
      if entry.page < 0, entry.compressed == nil, entry.swapSlot < 0,
        entry.fileLease == 0, !entry.privateZero
      {
        return true
      }
    }
    return false
  }

  private func unrestoredFileHoleInByteRange(_ object: Int, offset: Int, count: Int) -> Bool {
    if count == 0 { return false }
    let first = offset / pageSize
    let last = (offset + count - 1) / pageSize
    return unrestoredFileHoleInRange(object, pageRange: first..<(last + 1))
  }

  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func resolveCompressedPages(
    _ object: Int, pageRange: Range<Int>, scratch: UnsafeMutableBufferPointer<UInt8>,
    pool: inout CompressedSegment,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      guard let compressed = entries[location.index].compressed else { continue }
      let handle = MemoryObjectHandle(
        slot: location.object, generation: objects[location.object].generation)
      let decompressed: Bool
      if compressed.segmentIdentity == pool.identity {
        decompressed = unsafe decompressPage(handle, page: location.page, scratch: scratch, pool: &pool)
      } else if let segment = unsafe population?.pool(forIdentity: compressed.segmentIdentity) {
        decompressed = unsafe decompressPage(
          handle, page: location.page, scratch: scratch,
          pool: &segment.pointee)  // Invariant: population lookup returns composition-pinned segment storage valid for this serialized restoration.
      } else {
        return false
      }
      guard decompressed else { return false }
    }
    return true
  }

  /// Compress one private, unpinned anonymous/clone page into the reclaim
  /// pool. The caller owns scratch for the logical frame. Tagged frames carry
  /// the complete packed granule-tag area immediately after the page bytes.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func compressPage<H: MatchTable>(
    _ handle: MemoryObjectHandle, page: Int, tagged: Bool,
    scratch: UnsafeMutableBufferPointer<UInt8>, pool: inout CompressedSegment,
    table: inout H
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      objects[object].kind == .anonymous || objects[object].kind == .clone,
      scratch.count == Int(frameBytes(UInt64(pageSize), tagged: tagged))
    else { return false }
    let entry = entryIndex(object, page: page)
    let resident = entries[entry].page
    guard resident >= 0, !entries[entry].backingFailed, entries[entry].compressed == nil,
      pages[resident].references == 1, pages[resident].pins == 0,
      tagged || tagsZero(resident)
    else { return false }
    unsafe UnsafeMutableRawPointer(scratch.baseAddress!).copyMemory(from: pagePointer(resident), byteCount: pageSize)
    if tagged { unsafe copyTagsToScratch(resident, scratch: scratch) }
    let frame = unsafe ScratchFrameBuffer(bytes: scratch)
    guard let compressed = pool.store(frame, tagged: tagged, table: &table) else { return false }
    entries[entry].compressed = compressed
    entries[entry].compressedTagged = tagged
    linkCompressedEntry(entry)
    setEntryFrame(entry, -1)
    noteFootprint(entry)
    releasePage(resident)
    return true
  }

  /// Restore one compressed page to residency and drop this object's reference
  /// to the compressed block. Failure leaves the compressed representation
  /// intact and does not publish a partially restored page.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func decompressPage(
    _ handle: MemoryObjectHandle, page: Int,
    scratch: UnsafeMutableBufferPointer<UInt8>, pool: inout CompressedSegment,
    placement: LargePagePlacement? = nil, preferredNode: Int? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    guard let compressed = entries[entry].compressed, entries[entry].page < 0 else { return false }
    let tagged = entries[entry].compressedTagged
    guard scratch.count == Int(frameBytes(UInt64(pageSize), tagged: tagged)),
      let resident = allocatePage(
        placing: framePlacement(placement, object: object, page: page),
        preferredNode: preferredNode)
    else { return false }
    var frame = unsafe ScratchFrameBuffer(bytes: scratch)
    guard pool.restore(compressed, into: &frame, tagged: tagged) else {
      releasePage(resident)
      return false
    }
    unsafe pagePointer(resident).copyMemory(from: UnsafeRawPointer(scratch.baseAddress!), byteCount: pageSize)
    if tagged { unsafe copyTagsFromScratch(resident, scratch: scratch) }
    guard pool.discard(compressed) else {
      releasePage(resident)
      return false
    }
    setEntryFrame(entry, resident)
    unlinkCompressedEntry(entry)
    entries[entry].compressed = nil
    entries[entry].compressedTagged = false
    noteFootprint(entry)
    refreshCompressionCandidatesForFrame(resident)
    linkVolatileObject(object)
    return true
  }

  /// Validate the exact live owner set of one compressed block for swap
  /// migration. Reference cardinality is part of the object/pool invariant:
  /// every explicit pool reference must be linked from its live backing
  /// entry, every linked reference must be live, and every reference must
  /// carry the same logical tag state because the compressed bytes contain
  /// that one representation.
  private func validatedCompressedSwapOwners(
    _ compressed: CompressedPage, tagged: Bool, referenceCount: UInt32
  ) -> Int? {
    index.pointee.lastSwapOutCompressedOwners = 0
    index.pointee.lastSwapOutCompressedOwnerVisits = 0
    var owners = 0
    var scan = entries[compressedBucket(compressed)].compressedBucketHead
    while scan >= 0 {
      index.pointee.lastSwapOutCompressedOwnerVisits += 1
      let next = entries[scan].compressedNext
      if entries[scan].compressed == compressed {
        let ownerObject = scan / pageCapacity
        let ownerPage = scan % pageCapacity
        guard objects.indices.contains(ownerObject), objects[ownerObject].kind != .empty,
          ownerPage >= 0, ownerPage < objects[ownerObject].pages,
          entries[scan].compressedTagged == tagged, entries[scan].swapSlot < 0
        else { return nil }
        owners += 1
      }
      scan = next
    }
    guard owners == Int(referenceCount) else { return nil }
    return owners
  }

  /// Retain `slot` for every compressed owner after the first. Publication
  /// starts with the transaction's one reference; adoption converts that
  /// reference into the first object owner rather than adding a spurious one.
  /// Failure rolls every partial retain back and leaves the publication's
  /// initial reference exactly intact.
  private func retainSwapReferencesForAdoption(
    _ slot: Int, owners: Int, ledger: inout SwapLedger
  ) -> Bool {
    var extraOwners = 1
    while extraOwners < owners {
      guard ledger.retainSlot(slot) else {
        while extraOwners > 1 {
          _ = ledger.retire(slot)
          extraOwners -= 1
        }
        return false
      }
      extraOwners += 1
    }
    return true
  }

  /// Move every previously validated owner of `compressed` to `slot` and
  /// release its compressed reference. The scan saves each successor before
  /// unlinking so colliding chain nodes are not lost. Correct serialized use
  /// after `validatedCompressedSwapOwners` makes the operation infallible;
  /// the returned count is retained as invariant evidence.
  private func migrateCompressedOwnersToSwap(
    _ compressed: CompressedPage, slot: Int, nonce: UInt64,
    pool: inout CompressedSegment
  ) -> Int {
    var migrated = 0
    var cursor = entries[compressedBucket(compressed)].compressedBucketHead
    while cursor >= 0 {
      index.pointee.lastSwapOutCompressedOwnerVisits += 1
      let next = entries[cursor].compressedNext
      if entries[cursor].compressed == compressed {
        unlinkCompressedEntry(cursor)
        entries[cursor].compressed = nil
        entries[cursor].compressedTagged = false
        entries[cursor].swapSlot = slot
        entries[cursor].swapNonce = nonce
        noteFootprint(cursor)
        let discarded = pool.discard(compressed)
        precondition(discarded, "validated compressed owner reference must discard")
        migrated += 1
      }
      cursor = next
    }
    return migrated
  }

  /// Attach every owner of one live compressed block to a swap publication
  /// already written non-destructively by the composition. This is the
  /// second half of the section 13.7 publication transaction: ciphertext and
  /// authenticated ledger metadata exist before the first compressed
  /// reference is dropped, and either every exact owner moves in this
  /// serialized operation or no owner does.
  ///
  /// The publication must still carry only the initial reference created by
  /// `SwapLedger.publish`. Adoption converts that reference into the first
  /// object owner and explicitly retains the slot for every other clone
  /// owner, so shared compressed storage becomes shared swap storage without
  /// duplicating ciphertext. A metadata mismatch, a wrong owner chain or a
  /// publication already carrying object references is refused before
  /// mutation. `.invalidCompressedBacking` and `.referenceCapacity` leave a
  /// valid unconsumed publication safe for the caller's
  /// `abandonSwapPublication` transaction abort; invalid publication evidence
  /// and an already consumed publication are not safe abort operations.
  // Invariant: pool and ledger are the memory owner's serialized storage for
  // this call. No buffer is formed here; migration touches only fixed object,
  // compressed-pool and ledger records.
  public borrowing func adoptCompressedSwapPublication(
    _ compressed: CompressedPage,
    slot: Int,
    nonce: UInt64,
    compressedBytes: Int,
    logicalBytes: Int,
    tagged: Bool,
    codec: CompressedCodec,
    pool: inout CompressedSegment,
    ledger: inout SwapLedger
  ) -> CompressedSwapAdoption {
    guard let metadata = ledger.metadata(slot),
      ledger.nonce(slot) == nonce,
      metadata.compressedBytes == compressedBytes,
      metadata.logicalBytes == logicalBytes,
      metadata.tagged == tagged,
      metadata.codec == codec
    else { return .invalidPublication }
    guard let publicationReferences = ledger.referenceCount(slot)
    else { return .invalidPublication }
    guard publicationReferences == 1 else { return .publicationAlreadyConsumed }

    guard compressedBytes > 0,
      compressed.storedBytes == UInt64(compressedBytes),
      logicalBytes == Int(frameBytes(UInt64(pageSize), tagged: tagged)),
      let referenceCount = pool.references(compressed), referenceCount != 0,
      pool.codec(compressed) == codec,
      let owners = validatedCompressedSwapOwners(
        compressed, tagged: tagged, referenceCount: referenceCount)
    else { return .invalidCompressedBacking }

    guard retainSwapReferencesForAdoption(slot, owners: owners, ledger: &ledger)
    else { return .referenceCapacity }
    let migrated = migrateCompressedOwnersToSwap(
      compressed, slot: slot, nonce: nonce, pool: &pool)
    precondition(migrated == owners, "compressed owner chain changed during serialized swap-out")
    index.pointee.lastSwapOutCompressedOwners = owners
    return .adopted(owners: owners)
  }

  /// §13.7: migrate one compressed page's immutable block into the encrypted
  /// swap file. Clone-shared blocks migrate as shared swap publications: the
  /// exact compressed-owner reverse index retargets every reference in the
  /// same serialized operation, so no clone can be left naming a reclaimed
  /// compressed block. The swap image is written and the ledger published
  /// before any compressed reference is dropped; every failure before that
  /// point leaves the compressed representation untouched. Publication and
  /// retargeting are proportional to the block's owners, never to unrelated
  /// objects or compressed-pool history.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func swapOutCompressedPage(
    _ handle: MemoryObjectHandle, page: Int,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    pool: inout CompressedSegment,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    swapOutput: SwapFrameSink,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    guard let compressed = entries[entry].compressed, entries[entry].swapSlot < 0,
      let referenceCount = pool.references(compressed), let codec = pool.codec(compressed)
    else { return false }
    let stored = Int(compressed.storedBytes)
    let tagged = entries[entry].compressedTagged
    let logical = Int(frameBytes(UInt64(pageSize), tagged: tagged))

    // Validate the exact owner set before publishing or mutating anything.
    guard let owners = validatedCompressedSwapOwners(
      compressed, tagged: tagged, referenceCount: referenceCount)
    else { return false }

    guard compressedScratch.count >= stored else { return false }
    let source = unsafe UnsafeMutableBufferPointer(start: compressedScratch.baseAddress, count: stored)
    guard unsafe pool.copyStoredBytes(compressed, into: source) else { return false }
    guard let slot = unsafe swapWriteFrame(
      ledger: &ledger, key: key, compressed: UnsafeRawBufferPointer(source),
      logicalBytes: logical, tagged: tagged, codec: codec,
      swapOutput: swapOutput, nonceScratch: nonceScratch),
      let nonce = ledger.nonce(slot)
    else { return false }

    // Publication starts with the transaction's one reference. Failure of
    // the theoretically impossible retain path retires that reference too:
    // this synchronous caller is the publication writer and therefore owns
    // its abort, unlike the split adoption entry point above.
    guard retainSwapReferencesForAdoption(slot, owners: owners, ledger: &ledger)
    else {
      _ = ledger.retire(slot)
      return false
    }

    // Retargeting is infallible after the validation above.
    let migrated = migrateCompressedOwnersToSwap(
      compressed, slot: slot, nonce: nonce, pool: &pool)
    precondition(migrated == owners, "compressed owner chain changed during serialized swap-out")
    index.pointee.lastSwapOutCompressedOwners = owners
    return true
  }

  /// §13.5/13.7 swap-in: decrypt the compressed frame, decompress it directly
  /// to a resident page and drop this object's swap reference only after the
  /// page is fully installed. Frame and compressed scratch must be disjoint;
  /// decryption writes the compressed scratch before decompression reads it.
  /// Every failure leaves the swap publication
  /// intact; the only copy of the page is never lost.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func swapInPage(
    _ handle: MemoryObjectHandle, page: Int,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: UnsafeRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    placement: LargePagePlacement? = nil, preferredNode: Int? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    let slot = entries[entry].swapSlot
    guard slot >= 0, entries[entry].page < 0, entries[entry].compressed == nil,
      ledger.nonce(slot) == entries[entry].swapNonce,
      let metadata = ledger.metadata(slot),
      compressedScratch.count >= metadata.compressedBytes,
      swapInput.count >= metadata.compressedBytes
    else { return false }
    let tagged = metadata.tagged
    guard metadata.logicalBytes == Int(frameBytes(UInt64(pageSize), tagged: tagged)),
      frameScratch.count >= metadata.logicalBytes
    else { return false }
    let cipherOut = unsafe UnsafeMutableBufferPointer(
      start: compressedScratch.baseAddress, count: metadata.compressedBytes)
    let cipherIn = unsafe UnsafeRawBufferPointer(
      start: swapInput.baseAddress, count: metadata.compressedBytes)
    guard unsafe swapReadFrame(
      ledger: ledger, key: key, slot: slot, swapInput: cipherIn,
      output: cipherOut, nonceScratch: nonceScratch) != nil
    else { return false }
    guard
      let resident = allocatePage(
        placing: framePlacement(placement, object: object, page: page),
        preferredNode: preferredNode)
    else { return false }
    let source = unsafe ScratchFrameBuffer(bytes: cipherOut)
    let logical = UInt64(metadata.logicalBytes)
    let frame = unsafe UnsafeMutableBufferPointer(
      start: frameScratch.baseAddress, count: metadata.logicalBytes)
    var frameBuffer = unsafe ScratchFrameBuffer(bytes: frame)
    let decompressed: Bool
    if metadata.codec == .lz4Reclaim {
      decompressed = TarwinMM.decompressPage(
        source, stored: UInt64(metadata.compressedBytes), output: &frameBuffer, logical: logical)
    } else {
      decompressed = zstdDecompress(
        source, stored: UInt64(metadata.compressedBytes), output: &frameBuffer, logical: logical)
    }
    guard decompressed else {
      releasePage(resident)
      return false
    }
    unsafe pagePointer(resident).copyMemory(from: UnsafeRawPointer(frameScratch.baseAddress!), byteCount: pageSize)
    if tagged { unsafe copyTagsFromScratch(resident, scratch: frame) }
    setEntryFrame(entry, resident)
    entries[entry].swapSlot = -1
    entries[entry].swapNonce = 0
    noteFootprint(entry)
    refreshCompressionCandidatesForFrame(resident)
    linkVolatileObject(object)
    _ = ledger.retire(slot)
    return true
  }

  public borrowing func pageSwapped(_ handle: MemoryObjectHandle, page: Int) -> Bool? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    return entries[location.index].swapSlot >= 0
  }

  public borrowing func pageCompressed(_ handle: MemoryObjectHandle, page: Int) -> Bool? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    return entries[location.index].compressed != nil
  }

  /// §13.6 coldness aging. The pressure monitor runs this scan on its aging
  /// epoch; every access saturates a frame's age to 255 and each scan halves
  /// it, so a frame turns cold after a bounded number of epochs without
  /// access. Physical frames are never aged out of their fixed backing.
  /// Intrusive age lists make the epoch proportional to live resident frames,
  /// never to provisioned free physical-memory capacity.
  public borrowing func ageResidentPages() {
    var visits = 0
    for bucket in 0..<256 {
      var frame = index.pointee.residentAgeHeads[bucket]
      while frame >= 0 {
        let next = pages[frame].residentAgeNext
        visits += 1
        pages[frame].accessAge >>= 1
        linkResidentAge(frame)
        refreshCompressionCandidatesForFrame(frame)
        frame = next
      }
    }
    index.pointee.lastResidentAgeVisits = visits
  }

  /// The fault handler and mapping installation paths report accesses the
  /// kernel copy routines do not see.
  public borrowing func noteAccess(_ handle: MemoryObjectHandle, page: Int) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    guard let location = backingLocation(object, page: page) else { return false }
    let resident = entries[location.index].page
    guard resident >= 0 else { return false }
    touch(resident)
    return true
  }

  /// Report write evidence hardware or its exact accounting fault observed
  /// for one logical page. The evidence belongs to the backing owner: a
  /// writable pager lease becomes dirty so release can never drop writeback,
  /// while a resident frame carries the object space's ordinary dirty fact.
  /// False means the logical entry does not currently have writable backing a
  /// user translation could name; callers must treat that as composition
  /// corruption rather than discarding the evidence.
  public borrowing func noteWrite(_ handle: MemoryObjectHandle, page: Int) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    guard let location = backingLocation(object, page: page) else { return false }
    let entry = entries[location.index]
    if entry.fileLease != 0 {
      guard entry.leaseWritable else { return false }
      markFileLeaseDirty(location.index)
      return true
    }
    guard entry.page >= 0 else { return false }
    pages[entry.page].dirty = true
    return true
  }

  /// Number of clean unpinned file-cache leases currently eligible for
  /// reclamation. The count is maintained incrementally with lease, dirty and
  /// pin state, so the pressure thread's availability snapshot is constant
  /// time rather than a scan of file-backed memory.
  public borrowing func cleanFileReclaimCandidateCount() -> Int {
    index.pointee.cleanFileEvictCount
  }

  /// Number of resident pages currently eligible for compression: privately
  /// owned, unpinned anonymous or clone frames, first-in-line frozen pages
  /// included. The count is maintained incrementally with backing, sharing,
  /// pin and frozen-state transitions — every mutation reclassifies its
  /// frame's candidate in the same serialized operation — so the pressure
  /// thread's availability snapshot is constant time rather than a scan of
  /// resident memory. Compression and swap remove a page from the class;
  /// decompression, copy-on-write unsharing, unpinning and fault-in restore
  /// it exactly when the frame again meets the candidate rule.
  public borrowing func compressionReclaimCandidateCount() -> Int {
    index.pointee.compressionCandidateCount
  }

  /// Entries inspected by the most recent clean-file eviction attempt. This
  /// is scale evidence for the indexed mechanism: unrelated objects, holes
  /// and noncandidate backing never enter the count.
  public borrowing func lastCleanFileEvictVisitCount() -> Int {
    index.pointee.lastCleanFileEvictVisits
  }

  /// Evict one clean file-cache page for the second rung of the reclamation
  /// ladder (RC-001): drop its lease back to the pager, clean, after every
  /// translation of the page has been revoked. The object entry becomes the
  /// file-backed hole a later fault repins; no data is copied or fabricated.
  /// A pinned or dirty lease is not cache-clean memory and is passed over.
  /// Entries whose translation revocation is refused rotate to the tail, so
  /// one unavailable revocation cannot starve every other clean page. The
  /// scan is bounded by the candidate class present when the call began.
  public borrowing func evictCleanFilePage(
    unpinFilePage: FilePageUnpin?,
    revokeTranslations: PageTranslationRevoke
  ) -> Bool {
    guard let unpinFilePage else {
      index.pointee.lastCleanFileEvictVisits = 0
      return false
    }
    var remaining = index.pointee.cleanFileEvictCount
    var visits = 0
    while remaining > 0 {
      let entryPosition = index.pointee.cleanFileEvictHead
      guard entryPosition >= 0 else { break }
      remaining -= 1
      visits += 1
      if !fileEvictEligible(entryPosition) {
        unlinkFileEvict(entryPosition)
        continue
      }
      let object = entryPosition / pageCapacity
      let page = entryPosition % pageCapacity
      let handle = MemoryObjectHandle(slot: object, generation: objects[object].generation)
      guard revokeTranslations(handle, page..<(page + 1)) else {
        rotateFileEvictToTail(entryPosition)
        continue
      }
      let token = entries[entryPosition].fileLease
      unpinFilePage(token, false)
      unlinkFileLeaseEntry(entryPosition)
      entries[entryPosition].fileLease = 0
      entries[entryPosition].leasePhysical = 0
      entries[entryPosition].leaseDirty = false
      entries[entryPosition].leaseWritable = false
      entries[entryPosition].filePins = 0
      entries[entryPosition].framePins = 0
      unlinkFileEvict(entryPosition)
      noteFootprint(entryPosition)
      index.pointee.lastCleanFileEvictVisits = visits
      return true
    }
    index.pointee.lastCleanFileEvictVisits = visits
    return false
  }


  /// Head of the exact volatile reclaim class. Membership is maintained when
  /// backing and volatile state change, so a nonempty list already proves that
  /// the head owns backing in some state. Pin, write-seal and file-lease
  /// blockers are deliberately not filtered here: filtering them would scan
  /// pages and object history in every availability query, while the pressure
  /// ladder needs constant-time means evidence. Bounded purge execution reports
  /// and rotates blocked heads instead of scanning pages merely to choose a
  /// victim.
  public borrowing func volatileReclaimCandidate() -> MemoryObjectHandle? {
    let object = index.pointee.volatileObjectHead
    index.pointee.lastVolatileObjectVisits = object >= 0 ? 1 : 0
    guard object >= 0 else { return nil }
    return MemoryObjectHandle(slot: object, generation: objects[object].generation)
  }

  /// Number of indexed volatile objects that still own backing. This count is
  /// exact means evidence for availability snapshots and is maintained with
  /// backing, purge-state, seal and destruction transitions rather than by
  /// scanning the object table.
  public borrowing func volatileReclaimCandidateCount() -> Int {
    index.pointee.volatileObjectCount
  }

  /// Rotate the volatile-list head behind every other indexed volatile object
  /// in constant time. Reclaim uses this after a pinned, sealed-at-the-edges
  /// or otherwise refused candidate so one blocked object cannot starve the
  /// rest of the class, while the caller's fixed attempt quantum still bounds
  /// the scan. Rotation changes only victim order; it does not make memory
  /// volatile or discardable.
  @discardableResult
  public borrowing func rotateVolatileReclaimCandidate() -> Bool {
    let head = index.pointee.volatileObjectHead
    guard head >= 0, index.pointee.volatileObjectCount > 1,
      objects.indices.contains(head), objects[head].volatileLinked
    else { return false }
    let next = objects[head].volatileNext
    let tail = index.pointee.volatileObjectTail
    guard next >= 0, tail >= 0, objects.indices.contains(next),
      objects.indices.contains(tail), objects[tail].volatileLinked
    else { return false }

    objects[next].volatilePrevious = -1
    objects[tail].volatileNext = head
    objects[head].volatilePrevious = tail
    objects[head].volatileNext = -1
    index.pointee.volatileObjectHead = next
    index.pointee.volatileObjectTail = head
    return true
  }

  /// Coldest compressed page eligible for swap-out: compressed blocks whose
  /// access age is at most `coldThreshold`, matching `swapOutCompressedPage`.
  /// Clone-shared blocks are eligible because swap-out retargets every exact
  /// owner in one serialized operation. §13.7 swaps the compressed pool's
  /// coldest segments, so warm blocks are never swap candidates.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func swapCandidate(
    pool: borrowing CompressedSegment, coldThreshold: UInt8
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    var ownerProbes = 0
    var compressed = pool.swapCandidate(coldThreshold: coldThreshold)
    var candidateAttempts = 0
    index.pointee.lastCompressedCandidateAttempts = 0
    while let candidate = compressed, candidateAttempts < 64 {
      candidateAttempts += 1
      index.pointee.lastCompressedCandidateAttempts = candidateAttempts
      var probes = 0
      let owner = unsafe compressedOwner(candidate, probes: &probes)
      ownerProbes += probes
      if let owner,
        objects[owner.object].kind == .anonymous || objects[owner.object].kind == .clone
      {
        index.pointee.lastCompressedCandidateVisits = ownerProbes
        return (MemoryObjectHandle(
          slot: owner.object, generation: objects[owner.object].generation), owner.page)
      }
      compressed = pool.swapCandidate(coldThreshold: coldThreshold, after: candidate)
    }
    index.pointee.lastCompressedCandidateVisits = ownerProbes
    return nil
  }

  /// Recompress one compressed page's block with the background zstd codec.
  /// The object's reference converts in place: the pool atomically drops the
  /// old lz4 reference only after publishing the replacement, so a failure
  /// keeps the original compressed representation intact. Clone-shared blocks
  /// convert only this object's reference; other sharers keep valid
  /// references to the old block.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func recompressCompressedPage<H: MatchTable>(
    _ handle: MemoryObjectHandle, page: Int,
    pool: inout CompressedSegment, scratch: UnsafeMutableBufferPointer<UInt8>, table: inout H,
    workspace: inout ZstdWorkspace
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return false
    }
    let entry = entryIndex(object, page: page)
    let logical = Int(frameBytes(UInt64(pageSize), tagged: entries[entry].compressedTagged))
    guard entries[entry].compressed != nil, scratch.count >= logical, unsafe scratch.baseAddress != nil
    else { return false }
    let scratchPrefix = unsafe UnsafeMutableBufferPointer(start: scratch.baseAddress, count: logical)
    var frame = unsafe ScratchFrameBuffer(bytes: scratchPrefix)
    guard let compressed = entries[entry].compressed,
      let replacement = pool.recompressZstd(
        compressed, scratch: &frame, table: &table, workspace: &workspace)
    else { return false }
    unlinkCompressedEntry(entry)
    entries[entry].compressed = replacement
    linkCompressedEntry(entry)
    noteFootprint(entry)
    return true
  }

  /// Coldest zstd recompression candidate across the space: a compressed page
  /// whose block is a cold reclaim-path block in the caller's pool. Returns
  /// the object handle and page index so the background compactor can call
  /// `recompressCompressedPage`.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func zstdRecompressionCandidate(
    pool: borrowing CompressedSegment, coldThreshold: UInt8
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    var ownerProbes = 0
    var compressed = pool.recompressCandidate(coldThreshold: coldThreshold)
    var candidateAttempts = 0
    index.pointee.lastCompressedCandidateAttempts = 0
    while let candidate = compressed, candidateAttempts < 64 {
      candidateAttempts += 1
      index.pointee.lastCompressedCandidateAttempts = candidateAttempts
      var probes = 0
      let owner = unsafe compressedOwner(candidate, probes: &probes)
      ownerProbes += probes
      if let owner,
        objects[owner.object].kind == .anonymous || objects[owner.object].kind == .clone
      {
        index.pointee.lastCompressedCandidateVisits = ownerProbes
        return (MemoryObjectHandle(
          slot: owner.object, generation: objects[owner.object].generation), owner.page)
      }
      compressed = pool.recompressCandidate(coldThreshold: coldThreshold, after: candidate)
    }
    index.pointee.lastCompressedCandidateVisits = ownerProbes
    return nil
  }

  /// Coldest zstd recompression candidate across a fixed multi-segment
  /// compressed-pool population. `pool` remains the primary fast path, while
  /// every other population segment is queried exactly once; candidate ages
  /// are the segments' maintained coldness values, so the result is globally
  /// coldest-first rather than wiring-order-first. The scan is over the fixed
  /// segment population and the fixed per-segment candidate retry quantum,
  /// never compressed-block or object history.
  // Invariant: as for the single-segment candidate query above; population
  // pointers name composition-pinned segment storage for this serialized
  // query.
  public borrowing func zstdRecompressionCandidateAcrossPool(
    pool: borrowing CompressedSegment,
    compressedPools population: CompressedPoolReferences,
    coldThreshold: UInt8
  ) -> (handle: MemoryObjectHandle, page: Int)? {
    var best: (handle: MemoryObjectHandle, page: Int)?
    var bestAge = 256
    if let candidate = zstdRecompressionCandidate(pool: pool, coldThreshold: coldThreshold),
      let backing = backingIdentity(of: candidate.handle, page: candidate.page),
      let compressed = backing.compressed,
      let age = pool.accessAge(compressed)
    {
      best = candidate
      bestAge = Int(age)
    }
    let primaryIdentity = pool.identity
    for index in population.indices {
      guard let reference = population.reference(index) else { continue }
      let segment = unsafe reference.segment  // Invariant: population wiring pins this segment for the composition lifetime.
      let identity = unsafe segment.pointee.identity  // Invariant: population wiring pins this segment for the composition lifetime.
      if identity == primaryIdentity { continue }
      guard let candidate = unsafe zstdRecompressionCandidate(
        pool: segment.pointee, coldThreshold: coldThreshold),
        let backing = backingIdentity(of: candidate.handle, page: candidate.page),
        let compressed = backing.compressed,
        let age = unsafe segment.pointee.accessAge(compressed)
      else { continue }
      if best == nil || Int(age) < bestAge {
        best = candidate
        bestAge = Int(age)
      }
    }
    return best
  }

  /// Coldest compression candidate across the space: an exclusively owned,
  /// unpinned resident page of an anonymous or clone object whose access age
  /// is at most `coldThreshold`. The 256 age lists contain exactly that
  /// candidate class, so selection never scans unrelated objects, holes,
  /// shared frames or noncandidate memory. Returns the object handle and page
  /// index so the reclaim path can call `compressPage`.
  public borrowing func compressionCandidate(coldThreshold: UInt8) -> (
    handle: MemoryObjectHandle, page: Int
  )? {
    var visits = 0
    var first = index.pointee.firstInLineCandidateHead
    while first >= 0 {
      visits += 1
      let next = entries[first].compressionCandidateNext
      if entries[first].compressionCandidateLinked && entries[first].compressionCandidateFirst
        && compressionCandidateEligible(first) {
        let object = first / pageCapacity
        index.pointee.lastCompressionCandidateVisits = visits
        return (
          MemoryObjectHandle(slot: object, generation: objects[object].generation),
          first % pageCapacity
        )
      }
      if entries[first].compressionCandidateLinked { unlinkCompressionCandidate(first) }
      first = next
    }
    var age = 0
    while age <= Int(coldThreshold) {
      var entry = index.pointee.compressionAgeHeads[age]
      while entry >= 0 {
        visits += 1
        let next = entries[entry].compressionCandidateNext
        let exact = entries[entry].compressionCandidateLinked
          && !entries[entry].compressionCandidateFirst
          && Int(entries[entry].compressionCandidateAge) == age
          && compressionCandidateEligible(entry)
        if exact {
          let object = entry / pageCapacity
          let page = entry % pageCapacity
          index.pointee.lastCompressionCandidateVisits = visits
          return (MemoryObjectHandle(slot: object, generation: objects[object].generation), page)
        }
        if entries[entry].compressionCandidateLinked {
          // Membership is maintained at every state transition; removing a
          // stale node here is fail-closed index repair rather than a scan of
          // memory outside the candidate class.
          unlinkCompressionCandidate(entry)
        }
        entry = next
      }
      age += 1
    }
    index.pointee.lastCompressionCandidateVisits = visits
    return nil
  }

  private func faultTranslation(_ object: Int, writable: Bool) -> ObjectFaultResolution {
    let base: ObjectFaultResolution = writable ? .mapWritable : .mapReadOnly
    return base.withCachePolicy(objects[object].cachePolicy)
  }

  /// §13.5 fault driver: resolve one logical page and report the translation
  /// the architecture layer may publish. Backing state determines the
  /// mechanism through `faultAction`: demand-zero and copy-on-write writes
  /// materialize an exclusively owned frame, compressed pages decompress,
  /// swapped pages decrypt and decompress through the ledger, and a read on
  /// a clone-shared frame resolves read-only without copying. Restoration
  /// failure is an exception, never a fallback to zero-filled data. Scratch
  /// buffers are consumed only by the backing states that need them; an
  /// undersized scratch fails the fault instead of corrupting the object.
  // Invariant: the callback and the context word were supplied together by
  // the composition, which keeps the context valid for as long as the
  // callback can run; the word is only handed back to it.
  public borrowing func resolveFault(
    _ handle: MemoryObjectHandle, page: Int, writable: Bool,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    fileReadAhead: FileReadAheadContext? = nil,
    placement: LargePagePlacement? = nil, preferredNode: Int? = nil,
    writableTranslationsTrackDirty: Bool = false,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> ObjectFaultResolution {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      let backing = faultBacking(handle, page: page),
      let location = backingLocation(object, page: page)
    else { return .exception }
    let backingObject = location.object
    let backingPage = location.page
    let backingIndex = location.index
    // A placement is stated in the faulting object's pages. A page that
    // resolves into another object's entries (a shared slice) keeps the
    // extent only when the two page numberings agree.
    let placement = backingObject == object && backingPage == page ? placement : nil
    guard !writable || (!objects[object].sealed && !objects[backingObject].sealed
      && entries[backingIndex].writeSealReferences == 0)
    else { return .exception }
    let backingHandle = MemoryObjectHandle(
      slot: backingObject, generation: objects[backingObject].generation)
    switch faultAction(backing, writable: writable, executable: false) {
    case .exception:
      return .exception
    case .filePage:
      // §13.3/§20.3: a file page faults through the pager, never through
      // fabricated zero-filled memory. Shared file objects publish the
      // pager lease with exactly the fault's access; a private file mapping
      // reads through a shared lease but copies it into an anonymous frame
      // before a writable translation may be published.
      guard prepareFileAccess(
        backingObject, page: backingPage, write: writable, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage,
        preferredNode: preferredNode)
      else { return .exception }
      noteFileFaultAndReadAhead(
        backingObject, page: backingPage, context: fileReadAhead, pinFilePage: pinFilePage,
        unpinFilePage: unpinFilePage)
      if writable && !writableTranslationsTrackDirty {
        let index = backingIndex
        if entries[index].fileLease != 0 {
          // Without machine write evidence, writable publication means the
          // user may write without another kernel observation. Conservatively
          // carry dirty state from the write fault itself so lease release
          // can never drop a writeback.
          markFileLeaseDirty(index)
        } else if entries[index].page >= 0 {
          pages[entries[index].page].dirty = true
        }
      }
      return faultTranslation(object, writable: writable)
    case .zeroFill, .privateCopy:
      // Publication matches the fault: a read fault never publishes a
      // writable translation, or a later write would bypass the write fault
      // and its dirty accounting even though the frame is privately owned.
      guard materialize(
        backingObject, page: backingPage, placement: placement, preferredNode: preferredNode) != nil
      else { return .exception }
      return faultTranslation(object, writable: writable)
    case .mapResident:
      let entryPosition = backingIndex
      let entry = entries[entryPosition]
      if entry.fileLease != 0 {
        // A present read lease is still only read-only backing. Writable
        // publication must be gated by a new write fault: shared mappings
        // upgrade through the pager's exclusive write lease, while private
        // file mappings copy the cache page first.
        guard prepareFileAccess(
          backingObject, page: backingPage, write: writable, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage,
          preferredNode: preferredNode)
        else { return .exception }
        noteFileFaultAndReadAhead(
          backingObject, page: backingPage, context: fileReadAhead, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage)
        if writable && !writableTranslationsTrackDirty {
          let current = entries[backingIndex]
          if current.fileLease != 0 {
            markFileLeaseDirty(backingIndex)
          } else if current.page >= 0 {
            pages[current.page].dirty = true
          }
        }
        return faultTranslation(object, writable: writable)
      }
      guard entry.page >= 0 else { return .exception }
      touch(entry.page)
      if backing == .copyOnWrite || !writable {
        return faultTranslation(object, writable: false)
      }
      return faultTranslation(object, writable: true)
    case .decompress:
      // The exact logical-frame size depends on the entry tag state, which
      // the caller cannot know before resolving; slice the scratch here.
      let tagged = entries[backingIndex].compressedTagged
      let logical = Int(frameBytes(UInt64(pageSize), tagged: tagged))
      guard frameScratch.count >= logical else { return .exception }
      let frame = unsafe UnsafeMutableBufferPointer(start: frameScratch.baseAddress, count: logical)
      guard let compressed = entries[backingIndex].compressed else { return .exception }
      let decompressed: Bool
      if compressed.segmentIdentity == pool.identity {
        decompressed = unsafe decompressPage(
          backingHandle, page: backingPage, scratch: frame, pool: &pool, placement: placement,
          preferredNode: preferredNode)
      } else if let segment = unsafe population?.pool(forIdentity: compressed.segmentIdentity) {
        decompressed = unsafe decompressPage(
          backingHandle, page: backingPage, scratch: frame,
          pool: &segment.pointee, placement: placement,
          preferredNode: preferredNode)  // Invariant: population lookup returns composition-pinned segment storage valid for this serialized fault.
      } else {
        return .exception
      }
      guard decompressed else { return .exception }
      return faultTranslation(object, writable: writable)
    case .swapIn:
      let slot = entries[backingIndex].swapSlot
      guard slot >= 0, let backing = unsafe swapInput(slot) else { return .exception }
      guard unsafe swapInPage(
        backingHandle, page: backingPage, ledger: &ledger, key: key, swapInput: backing,
        frameScratch: frameScratch, compressedScratch: compressedScratch,
        nonceScratch: nonceScratch, placement: placement, preferredNode: preferredNode)
      else { return .exception }
      return faultTranslation(object, writable: writable)
    }
  }

  /// Compress the page of one validated candidate entry into the reclaim
  /// pool, using as much of `frameScratch` as its logical frame needs.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  private func compressCandidateEntry<H: MatchTable>(
    _ candidate: Int, frameScratch: UnsafeMutableBufferPointer<UInt8>,
    pool: inout CompressedSegment, table: inout H,
    revokeTranslations: PageTranslationRevoke
  ) -> Bool {
    let object = candidate / pageCapacity
    let page = candidate % pageCapacity
    let tagged = !tagsZero(entries[candidate].page)
    let logical = Int(frameBytes(UInt64(pageSize), tagged: tagged))
    guard frameScratch.count >= logical else { return false }
    let frame = unsafe UnsafeMutableBufferPointer(start: frameScratch.baseAddress, count: logical)
    let handle = MemoryObjectHandle(slot: object, generation: objects[object].generation)
    // The frame is copied and then given away: a translation left in place
    // would let its owner write between the two, or into the next owner's
    // memory. Revoked first, the next access faults and decompresses.
    if !revokeTranslations(handle, page..<page + 1) { return false }
    return unsafe compressPage(
      handle, page: page, tagged: tagged, scratch: frame, pool: &pool, table: &table)
  }

  /// Put the resident pages of one object range first in line for
  /// reclamation, or take them out of that line (§11.1: frozen processes
  /// "are first in line for memory reclamation"). The address space of a
  /// process being frozen or thawed calls this for each of its mappings.
  /// The mark is on the frame and any access clears it, so a page a running
  /// process shares and uses leaves the line by itself. Frames that are not
  /// compression candidates (shared copy-on-write, pinned, file-backed) keep
  /// the mark without joining the line and join when they become
  /// candidates. Returns the number of resident frames whose mark changed;
  /// the work is the pages of the range, nothing else.
  @discardableResult
  public borrowing func setReclaimFirst(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>, _ first: Bool
  ) -> Int {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages
    else { return 0 }
    var changed = 0
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { continue }
      let frame = entries[location.index].page
      guard frame >= 0, pages.indices.contains(frame), pageOrdinary(frame),
        pages[frame].reclaimFirst != first
      else { continue }
      pages[frame].reclaimFirst = first
      refreshCompressionCandidatesForFrame(frame)
      changed += 1
    }
    return changed
  }

  /// Whether the resident frame behind one object page is marked first in
  /// line for reclamation.
  public borrowing func isReclaimFirst(_ handle: MemoryObjectHandle, page: Int) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      let location = backingLocation(object, page: page)
    else { return false }
    let frame = entries[location.index].page
    return frame >= 0 && pages.indices.contains(frame) && pages[frame].reclaimFirst
  }

  /// A reclamation step where no page of the space is published in any
  /// translation table (the tests of the mechanisms, and a kernel before its
  /// first user address space). With translations live, the step is given
  /// the revoker below.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract; they are handed on unchanged.
  public borrowing func reclaimStep<H: MatchTable>(
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    device: SwapDeviceClass, coldThreshold: UInt8,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    swapOutput: SwapFrameSink,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    table: inout H,
    compressedPools population: CompressedPoolReferences? = nil,
    unpinFilePage: FilePageUnpin? = nil
  ) -> ReclaimMechanism {
    unsafe reclaimStep(
      compressedPool: &pool, ledger: &ledger, key: key, device: device,
      compressionColdThreshold: coldThreshold, swapColdThreshold: coldThreshold,
      frameScratch: frameScratch,
      compressedScratch: compressedScratch, swapOutput: swapOutput, nonceScratch: nonceScratch,
      table: &table, compressedPools: population, unpinFilePage: unpinFilePage,
      revokeTranslations: { _, _ in true })
  }

  /// The translation-free step with the exact policy ages of its two cold
  /// mechanisms: resident compression candidacy and compressed-block swap
  /// candidacy. They are not one threshold: section 13.6 compresses a cold
  /// resident page, while section 13.7 writes out only the coldest
  /// compressed segments.
  // Invariant: as for the uniform-threshold step above.
  public borrowing func reclaimStep<H: MatchTable>(
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    device: SwapDeviceClass, compressionColdThreshold: UInt8, swapColdThreshold: UInt8,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    swapOutput: SwapFrameSink,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    table: inout H,
    compressedPools population: CompressedPoolReferences? = nil,
    unpinFilePage: FilePageUnpin? = nil
  ) -> ReclaimMechanism {
    unsafe reclaimStep(
      compressedPool: &pool, ledger: &ledger, key: key, device: device,
      compressionColdThreshold: compressionColdThreshold, swapColdThreshold: swapColdThreshold,
      frameScratch: frameScratch,
      compressedScratch: compressedScratch, swapOutput: swapOutput, nonceScratch: nonceScratch,
      table: &table, compressedPools: population, unpinFilePage: unpinFilePage,
      revokeTranslations: { _, _ in true })
  }

  /// One owner-backed compressed swap candidate retained for one bounded
  /// reclaim step. Fixed inline storage is deliberate: selecting across a
  /// multi-segment pool cannot allocate or leave mutable cursor state in the
  /// segments while the memory lock is held.
  private struct CompressedSwapOwnerCandidate {
    var compressed: CompressedPage
    var object: Int
    var page: Int
    var age: UInt8
  }

  /// Insert one owner candidate into the fixed coldest-first candidate set.
  /// At most 64 candidates are retained because the reclaim rung itself can
  /// attempt no more than 64 owners. Equal ages keep scan order; a candidate
  /// warmer than the current 64th candidate cannot affect this bounded step.
  private static func insertCompressedSwapOwnerCandidate(
    _ candidate: CompressedSwapOwnerCandidate,
    into candidates: inout InlineArray<64, CompressedSwapOwnerCandidate?>,
    count: inout Int
  ) {
    if count < 64 {
      var at = count
      count += 1
      while at > 0, let prior = candidates[at - 1], candidate.age < prior.age {
        candidates[at] = candidates[at - 1]
        at -= 1
      }
      candidates[at] = candidate
      return
    }
    guard let last = candidates[63], candidate.age < last.age else { return }
    var at = 63
    while at > 0, let prior = candidates[at - 1], candidate.age < prior.age {
      candidates[at] = candidates[at - 1]
      at -= 1
    }
    candidates[at] = candidate
  }

  /// Collect owner-backed swap candidates of one segment into the fixed
  /// coldest-first set. The segment's own age index supplies candidates
  /// coldest-first and the scan keeps the original fixed 64-probe bound; it
  /// never walks free compressed slots, object history or unrelated memory.
  private borrowing func collectCompressedSwapOwnerCandidates(
    segment: borrowing CompressedSegment,
    coldThreshold: UInt8,
    candidates: inout InlineArray<64, CompressedSwapOwnerCandidate?>,
    count: inout Int,
    candidateAttempts: inout Int,
    ownerProbes: inout Int
  ) {
    var compressed = segment.swapCandidate(coldThreshold: coldThreshold)
    var probesInSegment = 0
    while let candidate = compressed, probesInSegment < 64 {
      probesInSegment += 1
      var probes = 0
      let owner = unsafe compressedOwner(candidate, probes: &probes)  // Invariant: the compressed reference is live pool evidence in this serialized scan; owner lookup uses its fixed hash probes.
      ownerProbes += probes
      if let owner,
        objects[owner.object].kind == .anonymous || objects[owner.object].kind == .clone,
        let age = segment.accessAge(candidate)
      {
        Self.insertCompressedSwapOwnerCandidate(
          CompressedSwapOwnerCandidate(
            compressed: candidate, object: owner.object, page: owner.page, age: age),
          into: &candidates, count: &count)
      }
      compressed = segment.swapCandidate(coldThreshold: coldThreshold, after: candidate)
    }
    candidateAttempts += probesInSegment
  }

  /// §13.10.3 one reclamation step in mechanism order: purge volatile pages
  /// first, evict a clean file-cache lease second, compress the coldest
  /// resident candidate third, then swap the coldest compressed candidate
  /// where the device class allows. A mechanism
  /// whose operation fails within its bounded indexed quantum — pinned
  /// volatile pages, a full compressed pool — falls through to the next;
  /// refused volatile victims rotate so later steps do not starve behind one
  /// blocked object. The order is never skipped while an earlier mechanism
  /// actually reclaims. `exhausted` is the exact precondition for
  /// jetsam escalation. Scratch buffers follow the backing operations;
  /// `frameScratch` must fit a full tagged logical frame.
  /// `revokeTranslations` is asked before a frame is taken from a page that
  /// may be mapped: for the one page about to be compressed, and for the
  /// whole of a volatile object about to be discarded. A page it refuses is
  /// passed over. This bounded legacy mechanism still uses `compressedPool`
  /// as the producer for new compressed blocks; `compressedPools` is the
  /// fixed population used to validate/drop existing compressed references
  /// and to select compressed swap victims globally coldest-first, always in
  /// their exact issuing segments.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func reclaimStep<H: MatchTable>(
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    device: SwapDeviceClass, coldThreshold: UInt8,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    swapOutput: SwapFrameSink,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    table: inout H,
    compressedPools population: CompressedPoolReferences? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    revokeTranslations: PageTranslationRevoke
  ) -> ReclaimMechanism {
    unsafe reclaimStep(
      compressedPool: &pool, ledger: &ledger, key: key, device: device,
      compressionColdThreshold: coldThreshold, swapColdThreshold: coldThreshold,
      frameScratch: frameScratch,
      compressedScratch: compressedScratch, swapOutput: swapOutput, nonceScratch: nonceScratch,
      table: &table, compressedPools: population, unpinFilePage: unpinFilePage,
      revokeTranslations: revokeTranslations)
  }

  /// The translating kernel's step with the exact policy ages of resident
  /// compression and compressed-block swap. See the translation-free form
  /// above for why the two mechanisms never share one coldness boundary.
  // Invariant: as for the uniform-threshold step above.
  public borrowing func reclaimStep<H: MatchTable>(
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    device: SwapDeviceClass, compressionColdThreshold: UInt8, swapColdThreshold: UInt8,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    swapOutput: SwapFrameSink,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    table: inout H,
    compressedPools population: CompressedPoolReferences? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    revokeTranslations: PageTranslationRevoke
  ) -> ReclaimMechanism {
    var volatileVisits = 0
    var volatileAttempts = index.pointee.volatileObjectCount
    let volatileLimit = Int(volatileReclaimObjectQuantum())
    if volatileAttempts > volatileLimit { volatileAttempts = volatileLimit }
    while volatileAttempts > 0 {
      volatileAttempts -= 1
      guard let victim = volatileReclaimCandidate() else { break }
      volatileVisits += 1
      // A volatile object's frames are given away with their bytes: no
      // translation may still name them. A refusal rotates behind the rest of
      // the exact class; the fixed object quantum bounds that starvation
      // avoidance independently of the machine's volatile population.
      if revokeTranslations(victim, 0..<objects[victim.slot].pages),
        discardVolatile(
          victim, compressedPool: &pool, swapLedger: &ledger,
          unpinFilePage: unpinFilePage, compressedPools: population) > 0
      {
        index.pointee.lastVolatileObjectVisits = volatileVisits
        return .purgeVolatile
      }
      if index.pointee.volatileObjectCount > 1, !rotateVolatileReclaimCandidate() { break }
    }
    index.pointee.lastVolatileObjectVisits = volatileVisits
    // Clean file-cache pages are the second rung (RC-001): dropping one costs
    // the pager a re-read, while compressing an anonymous page costs a
    // decompression at every later touch. The eviction itself revokes the
    // page's translations before the lease is released.
    if evictCleanFilePage(
      unpinFilePage: unpinFilePage, revokeTranslations: revokeTranslations)
    {
      return .evictCleanFile
    }
    // Try indexed resident candidates from coldest to warmest. The scan cost
    // is the number of candidates actually tested (plus the fixed 256 age
    // domain), never the number of unrelated objects, holes or noncandidate
    // pages. A failed compression attempt must not hide another candidate, so
    // the next node is captured before `compressPage` unlinks a success.
    var compressionVisits = 0
    // Pages of frozen processes are first in line (§11.1): they go before
    // every access-age list and are not held to the cold threshold.
    var first = index.pointee.firstInLineCandidateHead
    while first >= 0 {
      compressionVisits += 1
      let next = entries[first].compressionCandidateNext
      let exact = entries[first].compressionCandidateLinked
        && entries[first].compressionCandidateFirst && compressionCandidateEligible(first)
      if !exact {
        if entries[first].compressionCandidateLinked { unlinkCompressionCandidate(first) }
      } else if unsafe compressCandidateEntry(
        first, frameScratch: frameScratch, pool: &pool, table: &table,
        revokeTranslations: revokeTranslations) {
        index.pointee.lastCompressionCandidateVisits = compressionVisits
        return .compress
      }
      first = next
    }
    var age = 0
    while age <= Int(compressionColdThreshold) {
      var candidate = index.pointee.compressionAgeHeads[age]
      while candidate >= 0 {
        compressionVisits += 1
        let next = entries[candidate].compressionCandidateNext
        let exact = entries[candidate].compressionCandidateLinked
          && !entries[candidate].compressionCandidateFirst
          && Int(entries[candidate].compressionCandidateAge) == age
          && compressionCandidateEligible(candidate)
        if !exact {
          if entries[candidate].compressionCandidateLinked {
            unlinkCompressionCandidate(candidate)
          }
          candidate = next
          continue
        }
        if unsafe compressCandidateEntry(
          candidate, frameScratch: frameScratch, pool: &pool, table: &table,
          revokeTranslations: revokeTranslations) {
          index.pointee.lastCompressionCandidateVisits = compressionVisits
          return .compress
        }
        candidate = next
      }
      age += 1
    }
    index.pointee.lastCompressionCandidateVisits = compressionVisits
    if swapAllowed(device) {
      // Every compressed segment orders live blocks coldest-first through its
      // own age indexes; object memory contributes only exact owner-hash
      // probes. The fixed inline merge below keeps the original 64-owner
      // attempt bound while making the ordering global across the fixed pool
      // population. Scanning never walks free compressed slots, object
      // history or unrelated memory, and conversion is always submitted to
      // the exact segment identity that issued the candidate.
      var ownerProbes = 0
      var compressedCandidates = InlineArray<64, CompressedSwapOwnerCandidate?>(repeating: nil)
      var compressedCandidateCount = 0
      var candidateAttempts = 0
      collectCompressedSwapOwnerCandidates(
        segment: pool, coldThreshold: swapColdThreshold,
        candidates: &compressedCandidates, count: &compressedCandidateCount,
        candidateAttempts: &candidateAttempts, ownerProbes: &ownerProbes)
      if let population {
        let primaryIdentity = pool.identity
        for populationIndex in population.indices {
          guard let reference = population.reference(populationIndex) else { continue }
          let segment = unsafe reference.segment  // Invariant: population wiring pins this segment for the composition lifetime.
          if unsafe segment.pointee.identity == primaryIdentity { continue }  // Invariant: population wiring pins this segment for the composition lifetime.
          unsafe collectCompressedSwapOwnerCandidates(
            segment: segment.pointee, coldThreshold: swapColdThreshold,
            candidates: &compressedCandidates, count: &compressedCandidateCount,
            candidateAttempts: &candidateAttempts, ownerProbes: &ownerProbes)  // Invariant: population wiring pins this segment for the composition lifetime.
        }
      }
      index.pointee.lastCompressedCandidateAttempts = candidateAttempts
      var candidateIndex = 0
      while candidateIndex < compressedCandidateCount {
        guard let candidate = compressedCandidates[candidateIndex] else { break }
        candidateIndex += 1
        let handle = MemoryObjectHandle(
          slot: candidate.object, generation: objects[candidate.object].generation)
        let swapped: Bool
        if candidate.compressed.segmentIdentity == pool.identity {
          swapped = unsafe swapOutCompressedPage(
            handle, page: candidate.page, ledger: &ledger, key: key, pool: &pool,
            compressedScratch: compressedScratch, swapOutput: swapOutput,
            nonceScratch: nonceScratch)
        } else if let population,
          let segment = unsafe population.pool(forIdentity: candidate.compressed.segmentIdentity)
        {
          swapped = unsafe swapOutCompressedPage(
            handle, page: candidate.page, ledger: &ledger, key: key,
            pool: &segment.pointee, compressedScratch: compressedScratch,
            swapOutput: swapOutput, nonceScratch: nonceScratch)  // Invariant: exact population lookup returns composition-pinned segment storage for this serialized swap.
        } else {
          swapped = false
        }
        if swapped {
          index.pointee.lastCompressedCandidateVisits = ownerProbes
          return .swap
        }
      }
      index.pointee.lastCompressedCandidateVisits = ownerProbes
    }
    return .exhausted
  }

  /// Opaque identity of one compressed entry, for §13.13 footprint
  /// accounting. A process integrator deduplicates these references across
  /// every object it owns and sums each distinct block's `storedBytes` once.
  /// The reference is valid only while the object entry continues to hold it.
  public borrowing func compressedReference(
    _ handle: MemoryObjectHandle, page: Int
  ) -> CompressedPage? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    return entries[location.index].compressed
  }

  /// Opaque identity of one resident anonymous frame, including copy-on-write
  /// shared frames. File leases, compressed entries, swapped entries and
  /// nonresident entries have no resident-process frame identity. Shared
  /// slices resolve to the backing entry, so aliases produce equal identities.
  public borrowing func residentReference(
    _ handle: MemoryObjectHandle, page: Int
  ) -> ResidentPage? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    let entry = entries[location.index]
    guard entry.fileLease == 0, entry.compressed == nil, entry.swapSlot < 0, entry.page >= 0
    else { return nil }
    return ResidentPage(frame: entry.page)
  }

  /// Resident private bytes of one object: only exclusively owned resident
  /// frames count. Clone-shared frames are not private memory; swapped and
  /// compressed pages are not resident.
  public borrowing func residentPrivateBytes(_ handle: MemoryObjectHandle) -> UInt64? {
    guard let object = objectIndex(handle), objects[object].kind != .empty else { return nil }
    return residentPrivateBytes(handle, pageRange: 0..<objects[object].pages)
  }

  /// Resident private bytes in one logical page window. Only an exclusively
  /// owned resident frame counts: clone/shared frames have references above
  /// one, file leases are cache ownership rather than private memory, and
  /// compressed or swapped pages are not resident. Shared slices resolve to
  /// the backing entry so aliasing the view cannot manufacture private bytes.
  public borrowing func residentPrivateBytes(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) -> UInt64? {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound >= pageRange.lowerBound,
      pageRange.upperBound <= objects[object].pages
    else { return nil }
    var total: UInt64 = 0
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return nil }
      let entry = entries[location.index]
      if entry.fileLease == 0, entry.compressed == nil, entry.swapSlot < 0,
        entry.page >= 0, pages[entry.page].references == 1
      {
        total = addCharge(total, b: UInt64(pageSize))
      }
    }
    return total
  }


  /// Claim one resident, exclusively owned backing page for the caller's
  /// serialized footprint pass. The backing entry, rather than its virtual
  /// mapping, carries the mark; because an exclusive frame cannot have a
  /// second backing entry, that is sufficient deduplication for every alias
  /// in one process. File leases, clone-shared frames, compressed blocks,
  /// swap slots and holes deliberately have no private-footprint claim.
  public borrowing func claimPrivateResidentPageForFootprint(
    _ handle: MemoryObjectHandle, page: Int
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      let location = backingLocation(object, page: page)
    else { return false }
    let entry = entries[location.index]
    guard entry.fileLease == 0, entry.compressed == nil, entry.swapSlot < 0,
      entry.page >= 0, pages[entry.page].references == 1,
      !entries[location.index].footprintMarked
    else { return false }
    entries[location.index].footprintMarked = true
    return true
  }

  /// Clear footprint-pass marks in one object-page range. The caller clears
  /// exactly the ranges it scanned; the bit is transient pass state and must
  /// never alter backing ownership or survive the accounting operation.
  public borrowing func clearFootprintMarks(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages
    else { return }
    for page in pageRange {
      if let location = backingLocation(object, page: page) {
        entries[location.index].footprintMarked = false
      }
    }
  }

  /// §13.5 backing state for one logical page. The fault handler uses this
  /// classification with `faultAction`; a compressed page must be restored
  /// with `decompressPage` before its translation can be published, and a
  /// copy-on-write page requires the private-copy materialization path on
  /// write faults.
  public borrowing func faultBacking(_ handle: MemoryObjectHandle, page: Int) -> FaultBacking? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    let entry = entries[location.index]
    if entry.backingFailed { return nil }
    if entry.compressed != nil { return .compressed }
    if entry.swapSlot >= 0 { return .swapped }
    if entry.fileLease != 0 { return .resident }
    guard entry.page >= 0 else {
      return fileBacked(location.object) && !entry.privateZero ? .file : .demandZero
    }
    return pages[entry.page].references > 1 ? .copyOnWrite : .resident
  }

  /// Exact backing-storage identity of one logical object page, as the
  /// fault-path coordination of section 13.5 needs it (MM-245). Where
  /// `faultBacking` is the instantaneous classification the fault action
  /// is chosen from, this is the storage evidence behind it: which frame,
  /// compressed block, swap generation or pager lease the entry's bytes are,
  /// exact enough that two object entries sharing one storage generation
  /// report equal identities and two generations of one slot never do.
  /// Shared-slice aliases resolve to the backing entry that owns the
  /// storage, so the answer is backing truth rather than view shape.
  public borrowing func backingIdentity(of handle: MemoryObjectHandle, page: Int)
    -> MemoryBackingIdentity?
  {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    let entry = entries[location.index]
    if entry.backingFailed { return nil }
    if let compressed = entry.compressed {
      return MemoryBackingIdentity(
        storage: .compressedBlock, frame: -1, exclusive: false,
        compressed: compressed, swapSlot: -1, swapNonce: 0,
        leaseToken: 0, leasePhysical: 0, leaseWritable: false, leaseDirty: false,
        tagged: entry.compressedTagged)
    }
    if entry.swapSlot >= 0 {
      return MemoryBackingIdentity(
        storage: .swapSlot, frame: -1, exclusive: false,
        compressed: nil, swapSlot: entry.swapSlot, swapNonce: entry.swapNonce,
        leaseToken: 0, leasePhysical: 0, leaseWritable: false, leaseDirty: false,
        tagged: entry.compressedTagged)
    }
    if entry.fileLease != 0 {
      return MemoryBackingIdentity(
        storage: .fileLease, frame: -1, exclusive: false,
        compressed: nil, swapSlot: -1, swapNonce: 0,
        leaseToken: entry.fileLease, leasePhysical: entry.leasePhysical,
        leaseWritable: entry.leaseWritable, leaseDirty: entry.leaseDirty,
        tagged: false)
    }
    guard entry.page >= 0 else {
      let fileHole = fileBacked(location.object) && !entry.privateZero
      return MemoryBackingIdentity(
        storage: fileHole ? .fileHole : .demandZero, frame: -1, exclusive: false,
        compressed: nil, swapSlot: -1, swapNonce: 0,
        leaseToken: 0, leasePhysical: 0, leaseWritable: false, leaseDirty: false,
        tagged: false)
    }
    return MemoryBackingIdentity(
      storage: .residentFrame, frame: entry.page, exclusive: pages[entry.page].references == 1,
      compressed: nil, swapSlot: -1, swapNonce: 0,
      leaseToken: 0, leasePhysical: 0, leaseWritable: false, leaseDirty: false,
      tagged: false)
  }

  /// Whether every page in the range is resident in one aligned, consecutive
  /// physical frame extent. Copy-on-write frames count because they are
  /// resident now. A pinned file-cache lease also counts through the exact
  /// physical address supplied when the pager pinned it: that lease is the
  /// pager's stability proof, so the frame cannot move or be reused while the
  /// entry holds it. Shared slices resolve to the backing entries that own
  /// their frames or leases. Large-page extents are powers of two on every
  /// Tarwin architecture, so the physical frame number modulo the page count
  /// exactly models the architected physical-address alignment.
  public borrowing func residentPhysicallyContiguous(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>
  ) -> Bool {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound > pageRange.lowerBound,
      pageRange.upperBound <= objects[object].pages
    else { return false }
    let count = pageRange.count
    guard count & (count - 1) == 0 else { return false }
    var expected = -1
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      guard entry.compressed == nil, entry.swapSlot < 0 else { return false }
      let frame: Int
      if entry.fileLease != 0 {
        let lease = entry.leasePhysical
        guard alignedTo(lease, alignment: UInt64(pageSize)) else { return false }
        let frameNumber = lease / UInt64(pageSize)
        guard frameNumber <= UInt64(Int.max) else { return false }
        frame = Int(frameNumber)
      } else {
        guard entry.page >= 0 else { return false }
        frame = entry.page
      }
      if expected < 0 {
        guard frame % count == 0 else { return false }
        expected = frame
      } else {
        guard frame == expected else { return false }
      }
      expected += 1
    }
    return true
  }

  /// Bytes in the range whose current backing is a resident physical frame.
  /// File leases and copy-on-write frames count because their bytes are in
  /// RAM now; file holes, demand-zero holes, compressed blocks and swap slots
  /// do not. Shared slices resolve to their backing entries through
  /// faultBacking, so the result is the caller-visible window exactly.
  public borrowing func committedBytes(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> UInt64? {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound >= pageRange.lowerBound,
      pageRange.upperBound <= objects[object].pages
    else { return nil }
    var total: UInt64 = 0
    for page in pageRange {
      guard let backing = faultBacking(handle, page: page) else { return nil }
      if backing == .resident || backing == .copyOnWrite {
        total = addCharge(total, b: UInt64(pageSize))
      }
    }
    return total
  }

  /// Read object bytes without installing a user mapping. Missing pages read
  /// as zero. Compressed or swapped pages must be made resident by the fault
  /// path before the kernel copy routine reaches this operation. Each extent
  /// of backing is copied in bulk: the backing lookup cost follows page
  /// transitions rather than bytes, so large object reads do not spend kernel
  /// time on per-byte control flow.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func read(
    _ handle: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count),
      !compressedInByteRange(object, offset: offset, count: output.count),
      !swappedInByteRange(object, offset: offset, count: output.count),
      !unrestoredFileHoleInByteRange(object, offset: offset, count: output.count)
    else { return false }
    var index = 0
    while index < output.count {
      let position = offset + index
      let page = position / pageSize
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      if entry.backingFailed { return false }
      let interior = position % pageSize
      let amount = min(pageSize - interior, output.count - index)
      let destination = unsafe output.baseAddress!.advanced(by: index)
      if entry.fileLease != 0 {
        unsafe destination.copyMemory(
          from: leasePointer(entry.leasePhysical).advanced(by: interior), byteCount: amount)
      } else if entry.page >= 0 {
        touch(entry.page)
        unsafe destination.copyMemory(
          from: pagePointer(entry.page).advanced(by: interior), byteCount: amount)
      } else {
        unsafe destination.initializeMemory(as: UInt8.self, repeating: 0, count: amount)
      }
      index += amount
    }
    return true
  }

  /// Write object bytes without installing a user mapping. Writes are private
  /// copy-on-write for clones, zero-fill holes and are refused after sealing.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func write(
    _ handle: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      validRange(object, offset: offset, count: input.count)
    else { return false }
    if input.count != 0 {
      let first = offset / pageSize
      let last = (offset + input.count - 1) / pageSize
      guard permitsWriting(handle, pageRange: first..<(last + 1)) else { return false }
    }
    var index = 0
    while index < input.count {
      let position = offset + index
      let pageNumber = position / pageSize
      guard let location = backingLocation(object, page: pageNumber) else { return false }
      let entryIndex = location.index
      guard !entries[entryIndex].backingFailed else { return false }
      let backingObject = location.object
      let backingPage = location.page
      let interior = position % pageSize
      let amount = min(pageSize - interior, input.count - index)
      if entries[entryIndex].fileLease != 0 {
        // Shared file mapping writes require the pager's writable lease. A
        // read lease is never silently dirtied; the backing-transparent write
        // or a write fault must upgrade it first.
        guard entries[entryIndex].leaseWritable else { return false }
        unsafe leasePointer(entries[entryIndex].leasePhysical).advanced(by: interior)
          .copyMemory(from: input.baseAddress! + index, byteCount: amount)
        if amount != 0 { markFileLeaseDirty(entryIndex) }
        index += amount
        continue
      }
      // A file hole without a lease is file content, not a demand-zero hole;
      // materializing it would silently fabricate zeros over the file.
      if fileBacked(backingObject), entries[entryIndex].page < 0,
        !entries[entryIndex].privateZero
      { return false }
      guard let page = materialize(backingObject, page: backingPage) else { return false }
      unsafe pagePointer(page).advanced(by: interior).copyMemory(from: input.baseAddress! + index, byteCount: amount)
      if amount != 0 { pages[page].dirty = true }
      index += amount
    }
    return true
  }

  /// Fully backing-transparent kernel read: compressed and swapped pages in
  /// the byte range are restored to residency first, then the ordinary copy
  /// runs. Demand-zero holes still read as zero without materializing. Any
  /// restoration failure copies nothing.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func read(
    _ handle: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count)
    else { return false }
    if output.count != 0 {
      let first = offset / pageSize
      let last = (offset + output.count - 1) / pageSize
      guard unsafe resolveBackingPages(
        object, pageRange: first..<(last + 1), frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage, compressedPools: population)
      else { return false }
    }
    return unsafe read(handle, offset: offset, into: output)
  }

  /// Fully backing-transparent kernel write. Compressed and swapped pages
  /// are restored before copy-on-write materialization, so no backing state
  /// is ever mistaken for a demand-zero hole.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func write(
    _ handle: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: input.count)
    else { return false }
    if input.count != 0 {
      let first = offset / pageSize
      let last = (offset + input.count - 1) / pageSize
      guard permitsWriting(handle, pageRange: first..<(last + 1)),
        unsafe resolveBackingPages(
        object, pageRange: first..<(last + 1), frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        writable: true, pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage, compressedPools: population)
      else { return false }
    }
    return unsafe write(handle, offset: offset, from: input)
  }

  /// Fully backing-transparent tagged kernel read. Compressed, swapped and
  /// file backing in the byte range is restored first; only then are the
  /// resident allocation tags checked. Every touched granule must match
  /// before the first byte is copied, so a restoration failure or tag
  /// mismatch copies nothing. Demand-zero holes have no resident allocation
  /// tags and fail closed rather than being materialized merely to answer a
  /// tagged read.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func readTagged(
    _ handle: MemoryObjectHandle, offset: Int, tag: UInt8,
    into output: UnsafeMutableRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count)
    else { return false }
    if output.count != 0 {
      let first = offset / pageSize
      let last = (offset + output.count - 1) / pageSize
      guard unsafe resolveBackingPages(
        object, pageRange: first..<(last + 1), frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage, compressedPools: population)
      else { return false }
    }
    guard memoryTagsValid(object, offset: offset, count: output.count, tag: tag)
    else { return false }
    return unsafe read(handle, offset: offset, into: output)
  }

  /// Fully backing-transparent tagged kernel write. Backing is restored with
  /// write intent before copy-on-write materialization, then every touched
  /// resident granule is checked before the first byte is written. A
  /// permission failure, restoration failure or tag mismatch writes nothing;
  /// file backing whose allocation tags are not logically resident fails
  /// closed rather than inventing tag state for pager-owned cache frames.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func writeTagged(
    _ handle: MemoryObjectHandle, offset: Int, tag: UInt8,
    from input: UnsafeRawBufferPointer,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: input.count)
    else { return false }
    if input.count != 0 {
      let first = offset / pageSize
      let last = (offset + input.count - 1) / pageSize
      guard permitsWriting(handle, pageRange: first..<(last + 1)),
        unsafe resolveBackingPages(
          object, pageRange: first..<(last + 1), frameScratch: frameScratch, pool: &pool,
          ledger: &ledger, key: key, swapInput: swapInput,
          compressedScratch: compressedScratch, nonceScratch: nonceScratch,
          writable: true, pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
          upgradeFilePage: upgradeFilePage, compressedPools: population)
      else { return false }
    }
    guard memoryTagsValid(object, offset: offset, count: input.count, tag: tag)
    else { return false }
    return unsafe write(handle, offset: offset, from: input)
  }

  /// Fully backing-transparent pin: compressed, swapped and file pages in
  /// the range are restored before pinning, so a DMA pin never fails on
  /// backing state the caller cannot observe. File restoration is writable
  /// because DMA may write: shared file pages upgrade to the pager's
  /// writable lease, and private file mappings copy into anonymous memory.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func pin(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound,
      unsafe resolveBackingPages(
        object, pageRange: pageRange, frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        writable: true, pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage, compressedPools: population)
    else { return false }
    return pin(handle, pageRange: pageRange)
  }

  /// Fault-transparent kernel read: restore compressed pages in the byte
  /// range first, then perform the ordinary resident-page copy. Restoration
  /// itself is representation-only; failure copies nothing.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func read(
    _ handle: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer,
    scratch: UnsafeMutableBufferPointer<UInt8>, compressedPool pool: inout CompressedSegment,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: output.count)
    else { return false }
    if output.count != 0 {
      let first = offset / pageSize
      let last = (offset + output.count - 1) / pageSize
      guard unsafe resolveCompressedPages(
          object, pageRange: first..<(last + 1), scratch: scratch, pool: &pool,
          compressedPools: population)
      else { return false }
    }
    return unsafe read(handle, offset: offset, into: output)
  }

  /// Fault-transparent kernel write. Compressed pages are restored before
  /// copy-on-write materialization, so compressed data is never mistaken for
  /// a demand-zero hole.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func write(
    _ handle: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer,
    scratch: UnsafeMutableBufferPointer<UInt8>, compressedPool pool: inout CompressedSegment,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), validRange(object, offset: offset, count: input.count)
    else { return false }
    if input.count != 0 {
      let first = offset / pageSize
      let last = (offset + input.count - 1) / pageSize
      guard permitsWriting(handle, pageRange: first..<(last + 1)),
        unsafe resolveCompressedPages(
          object, pageRange: first..<(last + 1), scratch: scratch, pool: &pool,
          compressedPools: population)
      else { return false }
    }
    return unsafe write(handle, offset: offset, from: input)
  }

  public borrowing func resize(
    _ handle: MemoryObjectHandle, pages count: Int, unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      count >= 0, count <= pageCapacity, !fileBacked(object),
      objects[object].kind != .physical,
      objects[object].kind != .shared,
      count >= objects[object].pages || !aliasBlocksResize(object, newCount: count)
    else { return false }
    if objects[object].kind == .contiguous {
      let resized = resizeContiguous(object, pages: count)
      if resized { reconcileVolatileMembership(object) }
      return resized
    }
    if count < objects[object].pages {
      for page in count..<objects[object].pages {
        let entry = entryIndex(object, page: page)
        if entries[entry].compressed != nil || entries[entry].swapSlot >= 0 { return false }
        if entries[entry].page >= 0 {
          if pages[entries[entry].page].pins != 0 { return false }
        }
      }
      if leaseBlocking(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage)
      }
      for page in count..<objects[object].pages {
        let entry = entryIndex(object, page: page)
        if entries[entry].page >= 0 { releasePage(entries[entry].page) }
        replaceBackingEntry(entry, with: MemoryObjectPage())
      }
    }
    objects[object].pages = count
    reconcileVolatileMembership(object)
    return true
  }

  /// Resize an object that may own compressed pages. Compressed references in
  /// the truncated tail are validated before any resident page is released,
  /// then dropped exactly once.
  public borrowing func resize(
    _ handle: MemoryObjectHandle, pages count: Int, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      count >= 0, count <= pageCapacity, !fileBacked(object),
      objects[object].kind != .physical,
      objects[object].kind != .shared,
      count >= objects[object].pages || !aliasBlocksResize(object, newCount: count)
    else { return false }
    if objects[object].kind == .contiguous {
      let resized = resizeContiguous(object, pages: count)
      if resized { reconcileVolatileMembership(object) }
      return resized
    }
    if count < objects[object].pages {
      for page in count..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        if entry.swapSlot >= 0 { return false }
        if let compressed = entry.compressed, !compressedReferenceValid(compressed, primary: &pool, population: population) { return false }
        if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      }
      if leaseBlocking(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage)
      }
      for page in count..<objects[object].pages {
        let index = entryIndex(object, page: page)
        let entry = entries[index]
        if entry.page >= 0 { releasePage(entry.page) }
        if let compressed = entry.compressed { _ = discardCompressedReference(compressed, primary: &pool, population: population) }
        replaceBackingEntry(index, with: MemoryObjectPage())
      }
    }
    objects[object].pages = count
    reconcileVolatileMembership(object)
    return true
  }

  /// Resize an object that may reference compressed blocks and swap slots.
  /// Truncated compressed and swap references are validated before any
  /// resident page is released and dropped exactly once.
  public borrowing func resize(
    _ handle: MemoryObjectHandle, pages count: Int, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger, unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), !objects[object].sealed,
      count >= 0, count <= pageCapacity, !fileBacked(object),
      objects[object].kind != .physical,
      objects[object].kind != .shared,
      count >= objects[object].pages || !aliasBlocksResize(object, newCount: count)
    else { return false }
    if objects[object].kind == .contiguous {
      let resized = resizeContiguous(object, pages: count)
      if resized { reconcileVolatileMembership(object) }
      return resized
    }
    if count < objects[object].pages {
      for page in count..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        if let compressed = entry.compressed, !compressedReferenceValid(compressed, primary: &pool, population: population) { return false }
        if entry.swapSlot >= 0,
          ledger.nonce(entry.swapSlot) != entry.swapNonce || ledger.metadata(entry.swapSlot) == nil
        { return false }
        if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      }
      if leaseBlocking(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage) {
        return false
      }
      if let unpinFilePage {
        releaseLeases(object, pageRange: count..<objects[object].pages, unpinFilePage: unpinFilePage)
      }
      for page in count..<objects[object].pages {
        let index = entryIndex(object, page: page)
        let entry = entries[index]
        if entry.page >= 0 { releasePage(entry.page) }
        if let compressed = entry.compressed { _ = discardCompressedReference(compressed, primary: &pool, population: population) }
        if entry.swapSlot >= 0 { _ = ledger.retire(entry.swapSlot) }
        replaceBackingEntry(index, with: MemoryObjectPage())
      }
    }
    objects[object].pages = count
    reconcileVolatileMembership(object)
    return true
  }

  public borrowing func commit(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    // File holes need a pager, which this entry point does not have. A
    // resident file lease or private file copy already satisfies commitment.
    guard let object = objectIndex(handle),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    var needed = 0
    var contiguousOwner: Int?
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      // This entry point has no pool or swap provider with which to restore
      // nonresident data; claiming success would violate commit's guarantee.
      // Failed backing is not resident backing either: the uncorrectable
      // memory error already destroyed the contents commit would guarantee.
      guard !entry.backingFailed, entry.compressed == nil, entry.swapSlot < 0 else { return false }
      if fileBacked(location.object) && !entry.privateZero {
        guard entry.page >= 0 || entry.fileLease != 0 else { return false }
        continue
      }
      if entry.page < 0 && objects[location.object].kind == .contiguous {
        if let owner = contiguousOwner, owner != location.object { return false }
        if contiguousOwner == nil {
          for index in 0..<objects[location.object].pages {
            let backing = entries[entryIndex(location.object, page: index)]
            guard backing.page < 0, backing.compressed == nil, backing.swapSlot < 0,
              backing.fileLease == 0
            else { return false }
          }
          guard contiguousCandidate(objects[location.object].pages) != nil else { return false }
          contiguousOwner = location.object
        }
      } else if entry.page < 0 && entry.fileLease == 0 {
        needed += 1
      }
    }
    let free = freeOrdinaryPages()
    guard free >= needed else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if entries[location.index].page < 0 && entries[location.index].compressed == nil
        && entries[location.index].swapSlot < 0 && entries[location.index].fileLease == 0
      {
        if objects[location.object].kind == .contiguous {
          guard materialize(location.object, page: location.page) != nil else { return false }
        } else {
          guard
            let allocated = allocatePage(
              placing: framePlacement(nil, object: location.object, page: location.page))
          else { return false }
          setEntryFrame(location.index, allocated)
          linkVolatileObject(location.object)
        }
      }
    }
    return true
  }

  /// Restore nonresident file, compressed and swapped backing before
  /// guaranteeing physical residency for every page in the range.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func commit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    frameScratch: UnsafeMutableBufferPointer<UInt8>,
    compressedPool pool: inout CompressedSegment,
    ledger: inout SwapLedger, key: borrowing BootSwapKey,
    swapInput: SwapFrameSource,
    compressedScratch: UnsafeMutableBufferPointer<UInt8>,
    nonceScratch: UnsafeMutableBufferPointer<UInt8>,
    pinFilePage: FilePagePin? = nil,
    unpinFilePage: FilePageUnpin? = nil,
    upgradeFilePage: FilePageUpgrade? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle),
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound,
      unsafe resolveBackingPages(
        object, pageRange: pageRange, frameScratch: frameScratch, pool: &pool,
        ledger: &ledger, key: key, swapInput: swapInput,
        compressedScratch: compressedScratch, nonceScratch: nonceScratch,
        pinFilePage: pinFilePage, unpinFilePage: unpinFilePage,
        upgradeFilePage: upgradeFilePage, compressedPools: population)
    else { return false }
    return commit(handle, pageRange: pageRange)
  }

  private func decommittedPage(_ object: Int) -> MemoryObjectPage {
    var entry = MemoryObjectPage()
    entry.privateZero = objects[object].kind == .clone && fileBacked(object)
    return entry
  }

  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      objects[object].kind != .contiguous, objects[object].kind != .physical,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical,
        objects[location.object].kind != .file
      else { return false }
      let entry = location.index
      if entries[entry].compressed != nil || entries[entry].swapSlot >= 0 { return false }
      if entries[entry].page >= 0 && pages[entries[entry].page].pins != 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    if let unpinFilePage { releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage) }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = location.index
      if entries[entry].page >= 0 { releasePage(entries[entry].page) }
      replaceBackingEntry(entry, with: decommittedPage(location.object))
    }
    if let backing = backingLocation(object, page: pageRange.lowerBound) {
      reconcileVolatileMembership(backing.object)
    }
    return true
  }

  /// Decommit with a pager capable of obtaining and releasing writable file
  /// leases. Shared file pages are zeroed through those leases before they
  /// are released; private pages become anonymous zero holes. The caller
  /// must first revoke published translations to the affected backing.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    pinFilePage: @escaping FilePagePin, unpinFilePage: @escaping FilePageUnpin,
    upgradeFilePage: @escaping FilePageUpgrade
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical
      else { return false }
      let entry = entries[location.index]
      guard entry.compressed == nil, entry.swapSlot < 0,
        entry.page < 0 || pages[entry.page].pins == 0
      else { return false }
      if objects[location.object].kind == .file && entry.page >= 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    // Acquire all exclusive file leases before changing any contents.
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        guard prepareFileAccess(
          location.object, page: location.page, write: true, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
        else { return false }
      }
    }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        let index = location.index
        unsafe leasePointer(entries[index].leasePhysical).initializeMemory(
          as: UInt8.self, repeating: 0, count: pageSize)
        markFileLeaseDirty(index)
      }
    }
    releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage)
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      if entries[index].page >= 0 { releasePage(entries[index].page) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    if let backing = backingLocation(object, page: pageRange.lowerBound) {
      reconcileVolatileMembership(backing.object)
    }
    return true
  }

  /// Decommit a range that may contain compressed pages. Every compressed
  /// reference is first validated; only after validation are resident pages
  /// and compressed references released.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      objects[object].kind != .contiguous, objects[object].kind != .physical,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical,
        objects[location.object].kind != .file
      else { return false }
      let entry = entries[location.index]
      if entry.swapSlot >= 0 { return false }
      if let compressed = entry.compressed, !compressedReferenceValid(compressed, primary: &pool, population: population) { return false }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    if let unpinFilePage { releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage) }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = discardCompressedReference(compressed, primary: &pool, population: population) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    if let backing = backingLocation(object, page: pageRange.lowerBound) {
      reconcileVolatileMembership(backing.object)
    }
    return true
  }

  /// Decommit a range that may reference compressed blocks and swap slots.
  /// All references are validated before anything is released; each is then
  /// dropped exactly once.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    compressedPool pool: inout CompressedSegment, swapLedger ledger: inout SwapLedger,
    unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      objects[object].kind != .contiguous, objects[object].kind != .physical,
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical,
        objects[location.object].kind != .file
      else { return false }
      let entry = entries[location.index]
      if let compressed = entry.compressed, !compressedReferenceValid(compressed, primary: &pool, population: population) { return false }
      if entry.swapSlot >= 0,
        ledger.nonce(entry.swapSlot) != entry.swapNonce || ledger.metadata(entry.swapSlot) == nil
      { return false }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    if let unpinFilePage { releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage) }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = discardCompressedReference(compressed, primary: &pool, population: population) }
      if entry.swapSlot >= 0 { _ = ledger.retire(entry.swapSlot) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    if let backing = backingLocation(object, page: pageRange.lowerBound) {
      reconcileVolatileMembership(backing.object)
    }
    return true
  }

  /// Decommit with the composition's complete backing ownership. Shared file
  /// pages are zeroed through exclusive pager leases; private file copies and
  /// anonymous pages become zero holes; compressed and swap references are
  /// validated before any resident backing is released and dropped exactly
  /// once. Validation of the whole range precedes all mutation.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func decommit(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    compressedPool pool: inout CompressedSegment, swapLedger ledger: inout SwapLedger,
    pinFilePage: @escaping FilePagePin, unpinFilePage: @escaping FilePageUnpin,
    upgradeFilePage: @escaping FilePageUpgrade,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0, pageRange.upperBound <= objects[object].pages,
      pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page),
        objects[location.object].kind != .contiguous, objects[location.object].kind != .physical
      else { return false }
      let entry = entries[location.index]
      if let compressed = entry.compressed, !compressedReferenceValid(compressed, primary: &pool, population: population) { return false }
      if entry.swapSlot >= 0,
        ledger.nonce(entry.swapSlot) != entry.swapNonce || ledger.metadata(entry.swapSlot) == nil
      { return false }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      if objects[location.object].kind == .file && entry.page >= 0 { return false }
    }
    if leaseBlocking(object, pageRange: pageRange, unpinFilePage: unpinFilePage) { return false }
    // Acquire every exclusive file lease before changing any contents or
    // dropping backing references. A failed acquisition leaves the range and
    // already-owned leases unchanged.
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        guard prepareFileAccess(
          location.object, page: location.page, write: true, pinFilePage: pinFilePage,
          unpinFilePage: unpinFilePage, upgradeFilePage: upgradeFilePage)
        else { return false }
      }
    }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      if objects[location.object].kind == .file {
        let index = location.index
        unsafe leasePointer(entries[index].leasePhysical).initializeMemory(
          as: UInt8.self, repeating: 0, count: pageSize)
        markFileLeaseDirty(index)
      }
    }
    releaseLeases(object, pageRange: pageRange, unpinFilePage: unpinFilePage)
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let index = location.index
      let entry = entries[index]
      if entry.page >= 0 { releasePage(entry.page) }
      if let compressed = entry.compressed { _ = discardCompressedReference(compressed, primary: &pool, population: population) }
      if entry.swapSlot >= 0 { _ = ledger.retire(entry.swapSlot) }
      replaceBackingEntry(index, with: decommittedPage(location.object))
    }
    if let backing = backingLocation(object, page: pageRange.lowerBound) {
      reconcileVolatileMembership(backing.object)
    }
    return true
  }

  public borrowing func pin(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    // DMA may write the pinned memory. File-backed pages therefore pin only
    // writable backing: shared file pages need the pager's writable lease and
    // are conservatively dirty, while private file mappings pin their
    // anonymous copy. Holes and read leases require the backing-transparent
    // pin path so the pager can supply or upgrade writable backing first.
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    if compressedInRange(object, pageRange: pageRange) || swappedInRange(object, pageRange: pageRange) {
      return false
    }
    var needed = 0
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerIndex = entryIndex(object, page: page)
      let entry = entries[location.index]
      // A pin is a promise that a device may use the backing bytes. Failed
      // backing cannot make that promise even though the retired frame slot
      // remains pin metadata until the object is dismantled.
      if entry.backingFailed { return false }
      if entry.fileLease != 0 {
        let alias = entries[ownerIndex].aliasObject >= 0
        guard entry.leaseWritable, entries[ownerIndex].filePins != .max,
          !alias || entry.aliasFilePins != .max
        else { return false }
      } else if entry.page >= 0 {
        if entries[ownerIndex].framePins == .max || pages[entry.page].pins == .max { return false }
        if pages[entry.page].references > 1 { needed += 1 }
      } else {
        if fileBacked(location.object) && !entry.privateZero { return false }
        if objects[location.object].kind != .contiguous { needed += 1 }
      }
    }
    let free = freeOrdinaryPages()
    guard free >= needed else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerIndex = entryIndex(object, page: page)
      if entries[location.index].fileLease != 0 {
        entries[ownerIndex].filePins += 1
        if entries[ownerIndex].aliasObject >= 0 {
          entries[location.index].aliasFilePins += 1
        }
        markFileLeaseDirty(location.index)
      } else {
        guard let slot = materialize(location.object, page: location.page), pages[slot].pins != .max,
          entries[ownerIndex].framePins != .max
        else { return false }
        pages[slot].pins += 1
        refreshCompressionCandidatesForFrame(slot)
        entries[ownerIndex].framePins += 1
      }
    }
    return true
  }

  /// Pinning requires DMA-visible resident frames. Restore compressed pages
  /// in the range before applying the ordinary atomic pin accounting.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func pin(
    _ handle: MemoryObjectHandle, pageRange: Range<Int>,
    scratch: UnsafeMutableBufferPointer<UInt8>, compressedPool pool: inout CompressedSegment,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Bool {
    guard let object = objectIndex(handle), permitsWriting(handle, pageRange: pageRange),
      pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound,
      unsafe resolveCompressedPages(
        object, pageRange: pageRange, scratch: scratch, pool: &pool,
        compressedPools: population)
    else { return false }
    return pin(handle, pageRange: pageRange)
  }

  public borrowing func unpin(_ handle: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages, pageRange.lowerBound < pageRange.upperBound
    else { return false }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerEntry = entries[entryIndex(object, page: page)]
      let entry = entries[location.index]
      if entry.fileLease != 0 {
        if ownerEntry.filePins == 0 { return false }
        if ownerEntry.aliasObject >= 0 && entry.aliasFilePins == 0 { return false }
      } else if ownerEntry.framePins == 0 || entry.page < 0 || pages[entry.page].pins == 0 {
        return false
      }
    }
    for page in pageRange {
      guard let location = backingLocation(object, page: page) else { return false }
      let ownerIndex = entryIndex(object, page: page)
      let entry = entries[location.index]
      if entry.fileLease != 0 {
        entries[ownerIndex].filePins -= 1
        if entries[ownerIndex].aliasObject >= 0 {
          entries[location.index].aliasFilePins -= 1
        }
      } else {
        entries[ownerIndex].framePins -= 1
        pages[entry.page].pins -= 1
        refreshCompressionCandidatesForFrame(entry.page)
      }
    }
    return true
  }

  private func cachePolicyOwner(_ object: Int) -> Int? {
    guard objects[object].kind == .shared else { return object }
    guard objects[object].pages > 0, let location = backingLocation(object, page: 0) else {
      return nil
    }
    return location.object
  }

  /// Whether the object or its shared backing is device MMIO rather than RAM.
  public borrowing func isDeviceMemory(_ handle: MemoryObjectHandle) -> Bool {
    guard let object = objectIndex(handle), let owner = cachePolicyOwner(object) else { return false }
    return objects[owner].kind == .physical && objects[owner].physicalUse == .mmioRange
  }

  /// The exact backing object and page extent whose cache-policy domain a
  /// mutation of `handle` changes. For an owner this is the object itself;
  /// for a shared window it is the whole backing object, never merely the
  /// window, because every frame in the domain must carry one caching
  /// attribute. nil when the handle or its backing shape is invalid.
  public borrowing func cachePolicyDomain(
    _ handle: MemoryObjectHandle
  ) -> (object: MemoryObjectHandle, pages: Int)? {
    guard let object = objectIndex(handle), let owner = cachePolicyOwner(object) else { return nil }
    return (
      MemoryObjectHandle(slot: owner, generation: objects[owner].generation),
      objects[owner].pages)
  }

  /// Change the caching attribute of the exact backing domain named by
  /// `handle`. A shared window changes the whole backing object and every
  /// live shared view with it. Copy-on-write frames are privately separated
  /// before the attribute changes so two independent objects never carry
  /// different attributes for one frame. The caller must already have revoked
  /// every processor and device consumer of the domain; this serialized
  /// object operation owns backing metadata, not translation shootdown.
  /// False refuses sealed, file-backed, pinned, generation-exhausted,
  /// misplaced or otherwise inseparable backing without changing policy.
  ///
  /// Invariant: each buffer is the caller's, valid for its count for the
  /// duration of the call, or this structure's own storage, fixed for its
  /// life. Every position and byte count used comes from those counts or from
  /// the structure's page geometry, so no access leaves them.
  public borrowing func setCachePolicy(
    _ handle: MemoryObjectHandle, policy: MemoryCachePolicy
  ) -> Bool {
    guard let object = objectIndex(handle), let owner = cachePolicyOwner(object)
    else { return false }
    var domainVisits = 1
    guard !objects[owner].sealed, objects[owner].cachePolicyGeneration != .max else {
      index.pointee.lastCachePolicyObjectVisits = domainVisits
      return false
    }
    if objects[owner].kind == .physical && objects[owner].physicalUse == .mmioRange
      && policy == .writeBack
    {
      index.pointee.lastCachePolicyObjectVisits = domainVisits
      return false
    }
    var sharedView = objects[owner].cachePolicySharedHead
    while sharedView >= 0 {
      domainVisits += 1
      guard objects.indices.contains(sharedView), objects[sharedView].cachePolicySharedLinked,
        objects[sharedView].cachePolicySharedOwner == owner,
        objects[sharedView].kind == .shared
      else {
        index.pointee.lastCachePolicyObjectVisits = domainVisits
        return false
      }
      guard !objects[sharedView].sealed, objects[sharedView].cachePolicyGeneration != .max else {
        index.pointee.lastCachePolicyObjectVisits = domainVisits
        return false
      }
      sharedView = objects[sharedView].cachePolicySharedNext
    }
    index.pointee.lastCachePolicyObjectVisits = domainVisits
    if objects[owner].cachePolicy != policy {
      // Independent COW snapshots must not map one frame with different
      // attributes. The caller has already revoked every published processor
      // and device consumer of this domain before invoking the mutation.
      guard !fileBacked(owner) else { return false }
      var copies = 0
      for page in 0..<objects[owner].pages {
        let entry = entries[entryIndex(owner, page: page)]
        if entry.fileLease != 0 || (entry.page >= 0 && pages[entry.page].pins != 0) { return false }
        guard entry.page >= 0, pages[entry.page].references > 1 else { continue }
        // Cache-policy separation copies bytes, so failed backing cannot use
        // it as another path for manufacturing valid contents.
        guard !entry.backingFailed else { return false }
        guard objects[owner].kind != .contiguous, objects[owner].kind != .physical
        else { return false }
        copies += 1
      }
      guard copies <= freeOrdinaryPages() else { return false }
      for page in 0..<objects[owner].pages {
        let index = entryIndex(owner, page: page)
        let old = entries[index].page
        guard old >= 0, pages[old].references > 1 else { continue }
        guard !entries[index].backingFailed else { return false }
        guard let copy = allocatePage(
          placing: framePlacement(nil, object: owner, page: page),
          preferredNode: frameMemoryNode(old), useScopedNode: false)
        else { return false }
        unsafe pagePointer(copy).copyMemory(from: pagePointer(old), byteCount: pageSize)
        pages[copy].tags = pages[old].tags
        pages[copy].dirty = pages[old].dirty
        pages[copy].accessAge = pages[old].accessAge
        pages[copy].reclaimFirst = pages[old].reclaimFirst
        setEntryFrame(index, copy)
        releasePage(old)
      }
    }
    objects[owner].cachePolicy = policy
    objects[owner].cachePolicyGeneration += 1
    sharedView = objects[owner].cachePolicySharedHead
    while sharedView >= 0 {
      let next = objects[sharedView].cachePolicySharedNext
      objects[sharedView].cachePolicy = policy
      objects[sharedView].cachePolicyGeneration += 1
      sharedView = next
    }
    return true
  }

  /// Monotonic change evidence for diagnostics and architecture integration:
  /// every successful policy mutation increments the generation. Production
  /// memory ownership does not rely on lazy architecture invalidation for
  /// safety; it revokes all CPU and device consumers before invoking the
  /// mutation. The generation remains exact evidence when an architecture or
  /// test needs to prove that two publications came from different policy
  /// epochs.
  public borrowing func cachePolicyGeneration(_ handle: MemoryObjectHandle) -> UInt64? {
    guard let object = objectIndex(handle) else { return nil }
    return objects[object].cachePolicyGeneration
  }

  public borrowing func markPurgeable(_ handle: MemoryObjectHandle, volatile: Bool) -> Bool? {
    guard let object = objectIndex(handle),
      objects[object].kind == .anonymous || objects[object].kind == .clone
        || objects[object].kind == .file || objects[object].kind == .contiguous
    else { return nil }
    if volatile {
      objects[object].purge.isVolatile = true
      if hasAnyBacking(object) { linkVolatileObject(object) }
      return true
    }
    unlinkVolatileObject(object)
    return makeNonvolatile(&objects[object].purge)
  }

  /// Whether any entry still owns memory in resident, compressed, swapped or
  /// file-cache backing. Shape ownership through shared-slice aliases is not
  /// memory backing and does not keep an empty volatile object in the reclaim
  /// class.
  private func hasAnyBacking(_ object: Int) -> Bool {
    for page in 0..<objects[object].pages {
      let entry = entries[entryIndex(object, page: page)]
      if entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0 || entry.fileLease != 0 {
        return true
      }
    }
    return false
  }

  /// Resynchronize membership after an operation that may have removed the
  /// last backing page. Backing addition uses the cheaper direct link at the
  /// materialization point; this scan is only for removal paths, where the
  /// object is already being mutated under pressure or shape changes.
  private func reconcileVolatileMembership(_ object: Int) {
    guard objects.indices.contains(object), objects[object].kind != .empty else { return }
    if objects[object].purge.isVolatile && volatileKindEligible(object)
      && !objects[object].sealed && hasAnyBacking(object) {
      linkVolatileObject(object)
    } else {
      unlinkVolatileObject(object)
    }
  }

  private func canDiscardWholeObject(_ object: Int) -> Bool {
    for page in 0..<objects[object].pages {
      let entry = entries[entryIndex(object, page: page)]
      let backed = entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0
      if entry.writeSealReferences != 0 && (backed || objects[object].kind == .contiguous) {
        return false
      }
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
    }
    return true
  }

  private func discardVolatileInternal(
    _ handle: MemoryObjectHandle,
    validateCompressed: (CompressedPage) -> Bool,
    dropCompressed: (CompressedPage) -> Bool,
    validateSwap: (Int, UInt64) -> Bool,
    dropSwap: (Int) -> Bool,
    unpinFilePage: FilePageUnpin? = nil
  ) -> Int {
    guard let object = objectIndex(handle), !objects[object].sealed,
      mayDiscard(objects[object].purge, pinCount: 0)
    else {
      return 0
    }
    if objects[object].kind == .contiguous {
      // Contiguous backing cannot be discarded page-by-page without destroying
      // the object's defining layout. The only coherent volatile discard is
      // all-or-nothing; any wired page vetoes the entire discard.
      for page in 0..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        guard entry.compressed == nil, entry.swapSlot < 0, entry.fileLease == 0,
          entry.framePins == 0, entry.filePins == 0, entry.writeSealReferences == 0,
          entry.page < 0 || pages[entry.page].pins == 0
        else { return 0 }
      }
      var discarded = 0
      for page in 0..<objects[object].pages {
        let index = entryIndex(object, page: page)
        if entries[index].page >= 0 {
          releasePage(entries[index].page)
          discarded += 1
        }
        replaceBackingEntry(index, with: MemoryObjectPage())
      }
      objects[object].physicalBase = 0
      if discarded != 0 { noteDiscard(&objects[object].purge) }
      if !hasAnyBacking(object) { unlinkVolatileObject(object) }
      return discarded
    }
    // A Range `contains(where:)` witness table contains the stdlib's
    // allocating contiguous-array entry points even when this call never uses
    // them. Keep the scan explicit in no-allocation kernel code.
    var cloneHasPrivateBacking = false
    if objects[object].kind == .clone && fileBacked(object) {
      for page in 0..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        if entry.page >= 0 || entry.compressed != nil || entry.swapSlot >= 0 {
          cloneHasPrivateBacking = true
          break
        }
      }
    }
    if objects[object].kind == .clone && fileBacked(object) && cloneHasPrivateBacking {
      // Losing any private contents makes the whole object's survival result
      // false, so every page must become zero, including untouched file holes.
      for page in 0..<objects[object].pages {
        let entry = entries[entryIndex(object, page: page)]
        guard entry.writeSealReferences == 0,
          entry.page < 0 || pages[entry.page].pins == 0
        else { return 0 }
        if entry.fileLease != 0 {
          if fileLeaseIsPinned(object, page: page) { return 0 }
          if case .none = unpinFilePage { return 0 }
        }
        if let compressed = entry.compressed, !validateCompressed(compressed) { return 0 }
        if entry.swapSlot >= 0, !validateSwap(entry.swapSlot, entry.swapNonce) { return 0 }
      }
      var discarded = 0
      for page in 0..<objects[object].pages {
        let index = entryIndex(object, page: page)
        let entry = entries[index]
        if entry.fileLease != 0, let unpinFilePage {
          unpinFilePage(entry.fileLease, entry.leaseDirty)
          discarded += 1
        } else if entry.page >= 0 {
          releasePage(entry.page)
          discarded += 1
        } else if let compressed = entry.compressed {
          _ = dropCompressed(compressed)
          discarded += 1
        } else if entry.swapSlot >= 0 {
          _ = dropSwap(entry.swapSlot)
          discarded += 1
        }
        replaceBackingEntry(index, with: decommittedPage(object))
      }
      noteDiscard(&objects[object].purge)
      if !hasAnyBacking(object) { unlinkVolatileObject(object) }
      return discarded
    }
    // Discardable anonymous contents have one survival result: a loss must
    // leave the entire object zero, not only its unpinned pages.
    if !fileBacked(object) && !canDiscardWholeObject(object) { return 0 }
    for page in 0..<objects[object].pages {
      let entry = entries[entryIndex(object, page: page)]
      if entry.writeSealReferences != 0 { continue }
      if entry.fileLease != 0 && !fileLeaseIsPinned(object, page: page) {
        if case .none = unpinFilePage { return 0 }
      }
      if let compressed = entry.compressed, !validateCompressed(compressed) { return 0 }
      if entry.swapSlot >= 0, !validateSwap(entry.swapSlot, entry.swapNonce) { return 0 }
    }
    var discarded = 0
    var dataLost = false
    for page in 0..<objects[object].pages {
      let index = entryIndex(object, page: page)
      let entry = entries[index]
      if entry.writeSealReferences != 0 { continue }
      if entry.fileLease != 0 && !fileLeaseIsPinned(object, page: page), let unpinFilePage {
        unpinFilePage(entry.fileLease, entry.leaseDirty)
        replaceBackingEntry(index, with: MemoryObjectPage())
        discarded += 1
      } else if entry.page >= 0 && pages[entry.page].pins == 0 {
        releasePage(entry.page)
        replaceBackingEntry(index, with: decommittedPage(object))
        discarded += 1
        dataLost = true
      } else if entry.page < 0, let compressed = entry.compressed {
        _ = dropCompressed(compressed)
        replaceBackingEntry(index, with: decommittedPage(object))
        discarded += 1
        dataLost = true
      } else if entry.page < 0, entry.swapSlot >= 0 {
        _ = dropSwap(entry.swapSlot)
        replaceBackingEntry(index, with: decommittedPage(object))
        discarded += 1
        dataLost = true
      }
    }
    if dataLost { noteDiscard(&objects[object].purge) }
    if !hasAnyBacking(object) { unlinkVolatileObject(object) }
    return discarded
  }

  /// Discard every unpinned volatile backing reference. Objects containing
  /// compressed pages require the pool-aware overload; this conservative entry
  /// point does nothing rather than discarding only part of the volatile data.
  public borrowing func discardVolatile(
    _ handle: MemoryObjectHandle, unpinFilePage: FilePageUnpin? = nil
  ) -> Int {
    guard let object = objectIndex(handle), !hasCompressed(object), !hasSwapped(object) else { return 0 }
    return discardVolatileInternal(
      handle, validateCompressed: { _ in false }, dropCompressed: { _ in false },
      validateSwap: { _, _ in false }, dropSwap: { _ in false }, unpinFilePage: unpinFilePage)
  }

  public borrowing func discardVolatile(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Int {
    discardVolatileInternal(
      handle,
      validateCompressed: { compressed in
        compressedReferenceValid(compressed, primary: &pool, population: population)
      },
      dropCompressed: { compressed in
        discardCompressedReference(compressed, primary: &pool, population: population)
      },
      validateSwap: { _, _ in false },
      dropSwap: { _ in false },
      unpinFilePage: unpinFilePage
    )
  }

  public borrowing func discardVolatile(
    _ handle: MemoryObjectHandle, compressedPool pool: inout CompressedSegment,
    swapLedger ledger: inout SwapLedger, unpinFilePage: FilePageUnpin? = nil,
    compressedPools population: CompressedPoolReferences? = nil
  ) -> Int {
    discardVolatileInternal(
      handle,
      validateCompressed: { compressed in
        compressedReferenceValid(compressed, primary: &pool, population: population)
      },
      dropCompressed: { compressed in
        discardCompressedReference(compressed, primary: &pool, population: population)
      },
      validateSwap: { slot, nonce in
        ledger.nonce(slot) == nonce && ledger.metadata(slot) != nil
      },
      dropSwap: { ledger.retire($0) },
      unpinFilePage: unpinFilePage
    )
  }


  private func memoryTagsValid(_ object: Int, offset: Int, count: Int, tag: UInt8) -> Bool {
    guard validRange(object, offset: offset, count: count) else { return false }
    if count == 0 { return true }
    let end = offset + count
    var position = offset
    while position < end {
      let page = position / pageSize
      guard let location = backingLocation(object, page: page) else { return false }
      let slot = entries[location.index].page
      guard slot >= 0 else { return false }
      let granule = (position % pageSize) / 16
      let byte = pages[slot].tags[granule / 2]
      let actual = granule % 2 == 0 ? byte & 15 : byte >> 4
      guard actual == tag & 15 else { return false }
      let next = (position & ~15) + 16
      position = min(next, end)
    }
    return true
  }

  /// Kernel copy from a user-tagged object. Every touched granule is checked
  /// before any byte is copied; a mismatch copies nothing.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func readTagged(
    _ handle: MemoryObjectHandle, offset: Int, tag: UInt8,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle),
      memoryTagsValid(object, offset: offset, count: output.count, tag: tag)
    else { return false }
    return unsafe read(handle, offset: offset, into: output)
  }

  /// Kernel copy to a user-tagged object. Every touched granule is checked
  /// before any byte is written; a mismatch writes nothing.
  // Invariant: the unsafe values are the caller's pointers and buffers, valid
  // for this call by its contract, or this structure's own storage and
  // addresses inside it. They are formed, compared or handed on here, with
  // any count attached no larger than the storage it describes; the callees
  // answer for their own accesses.
  public borrowing func writeTagged(
    _ handle: MemoryObjectHandle, offset: Int, tag: UInt8,
    from input: UnsafeRawBufferPointer
  ) -> Bool {
    guard let object = objectIndex(handle),
      memoryTagsValid(object, offset: offset, count: input.count, tag: tag)
    else { return false }
    return unsafe write(handle, offset: offset, from: input)
  }

  /// Seal the object's contents and shape. Code objects must be sealed before
  /// any execute mapping; sealing never makes non-code memory executable.
  public borrowing func seal(_ handle: MemoryObjectHandle) -> Bool {
    guard let object = objectIndex(handle) else { return false }
    if objects[object].sealed { return true }
    for page in 0..<objects[object].pages {
      guard let location = backingLocation(object, page: page) else { return false }
      let entry = entries[location.index]
      if entry.page >= 0 && pages[entry.page].pins != 0 { return false }
      if entry.fileLease != 0 && fileLeaseIsPinned(location.object, page: location.page) {
        return false
      }
      if objects[object].kind == .shared && entry.writeSealReferences == .max { return false }
    }
    if objects[object].kind == .shared {
      for page in 0..<objects[object].pages {
        guard let location = backingLocation(object, page: page) else { return false }
        entries[location.index].writeSealReferences += 1
      }
    }
    unlinkVolatileObject(object)
    objects[object].sealed = true
    return true
  }

  /// Architecture memory tags belong to the resident backing page, not to an
  /// object entry. They are packed four bits per 16-byte granule, even granule
  /// low nibble first; only the first `pageSize / 32` bytes are meaningful.
  /// Retagging follows the same seal and copy-on-write rules as byte writes.
  public borrowing func setMemoryTag(
    _ handle: MemoryObjectHandle, page: Int, granule: Int, tag: UInt8
  ) -> Bool {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      granule >= 0, granule < pageSize / 16
    else { return false }
    guard permitsWriting(handle, pageRange: page..<(page + 1)),
      let location = backingLocation(object, page: page),
      entries[location.index].page >= 0,
      let slot = materialize(location.object, page: location.page)
    else { return false }
    let byte = granule / 2
    let low = granule % 2 == 0
    let masked = tag & 15
    if low {
      pages[slot].tags[byte] = (pages[slot].tags[byte] & 0xf0) | masked
    } else {
      pages[slot].tags[byte] = (pages[slot].tags[byte] & 0x0f) | (masked << 4)
    }
    return true
  }

  public borrowing func memoryTag(_ handle: MemoryObjectHandle, page: Int, granule: Int) -> UInt8? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      granule >= 0, granule < pageSize / 16
    else { return nil }
    guard let location = backingLocation(object, page: page) else { return nil }
    let slot = entries[location.index].page
    guard slot >= 0, !entries[location.index].backingFailed else { return nil }
    let byte = pages[slot].tags[granule / 2]
    return granule % 2 == 0 ? byte & 15 : byte >> 4
  }

  public borrowing func pageDebugState(_ handle: MemoryObjectHandle, page: Int) -> (
    resident: Bool, shared: Bool, pinned: Bool, dirty: Bool
  )? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages else {
      return nil
    }
    guard let location = backingLocation(object, page: page) else { return nil }
    let slot = entries[location.index].page
    if slot < 0 { return (false, false, false, false) }
    return (true, pages[slot].references > 1, pages[slot].pins != 0, pages[slot].dirty)
  }

  // MARK: Translations

  /// Number of physical frame slots this space indexes. Together with
  /// `pageSize` and the composition's frame base this is the exact physical
  /// extent the object space can name to translation tables.
  public var frameCount: Int { pages.count }

  /// Visit every backing object kind that owns resident frame `frame`, in
  /// reverse-share-list order. Shared copy-on-write frames have more than
  /// one owner; callers that need one security role must combine every
  /// visited owner rather than trusting whichever entry happens to be the
  /// head. False means the frame is free, unknown, or its ownership metadata
  /// is inconsistent; every caller must treat that as fail-closed evidence,
  /// never as ordinary memory. The walk is exactly the frame's owner count,
  /// never the object table or memory size.
  public borrowing func forEachResidentFrameOwner(
    _ frame: Int, _ visit: (MemoryObjectKind, PhysicalMemoryUse?) -> Void
  ) -> Bool {
    guard pages.indices.contains(frame), pages[frame].references != 0 else { return false }
    var share = pages[frame].frameShareHead
    var visited = 0
    while share >= 0 {
      // A valid list has exactly references entries. If corruption makes it
      // cyclic or longer, stop at the first impossible extra entry and fail
      // closed instead of walking it forever.
      guard visited < pages[frame].references,
        entries.indices.contains(share), entries[share].page == frame,
        entries[share].aliasObject < 0, entries[share].frameShareLinked
      else { return false }
      let owner = share / pageCapacity
      guard objects.indices.contains(owner), objects[owner].kind != .empty else { return false }
      visit(objects[owner].kind, objects[owner].physicalUse)
      visited += 1
      share = entries[share].frameShareNext
    }
    return visited != 0 && visited == pages[frame].references
  }

  /// Mark every object reference owned by RAM frame slot `frame` failed after
  /// an uncorrectable memory error, without moving or reusing the frame.
  /// This is the memory-object half of section 18.5's user-page rule: the
  /// logical entries keep their shape, pins and shared-window ownership so
  /// teardown, unpinning and destruction remain exact, but every access class
  /// that could interpret the bytes — faults, reads, writes, commits,
  /// compression, pinning and translation publication — fails closed.
  ///
  /// Unlike correctable-error evacuation there is no data-preserving copy:
  /// the bytes are already gone. The frame is therefore retired in place and
  /// never returns to the ordinary buddy pool, a large-page reservation or a
  /// contiguous reserve even after the last object entry is destroyed.
  /// Reserved contiguous RAM is accepted because retirement does not move it;
  /// physical/device-frame slots are refused because they are not failing RAM
  /// owned by this memory health mechanism.
  ///
  /// `visitOwner` runs after ownership validation and before the first
  /// revocation, once for every backing entry that names the frame. The
  /// kernel composition uses it to enumerate exactly the processes mapping
  /// those logical pages; it must not mutate memory state. Translation
  /// revocation then follows the same all-consumer protocol as compression
  /// or evacuation. A refusal leaves backing ownership unchanged, although
  /// translations already revoked remain absent until a later fault.
  ///
  /// The operation is exactly proportional to the frame's owner count. It
  /// never scans objects, pages or memory history.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage and addresses
  // inside it. The frame byte range is never read or written here: the error
  // means those bytes cannot be trusted or safely reinterpreted.
  public borrowing func failResidentFrameForUncorrectableError(
    _ frame: Int, revokeTranslations: PageTranslationRevoke,
    visitOwner: (MemoryObjectHandle, Int) -> Void
  ) -> ResidentFrameFailure {
    guard pages.indices.contains(frame), !pagePhysical(frame), pages[frame].references != 0
    else { return .notResident }

    if pages[frame].healthRetired {
      // A repeated report of a frame this operation has already retired is
      // exact idempotent evidence only when every owner still carries the
      // failed-backing bit. Anything else means the reverse ownership state
      // is inconsistent and must fail closed rather than be treated as a
      // successful second retirement.
      var owners = 0
      var failedOwners = 0
      var share = pages[frame].frameShareHead
      while share >= 0 {
        guard owners < pages[frame].references,
          entries.indices.contains(share), entries[share].page == frame,
          entries[share].aliasObject < 0, entries[share].frameShareLinked
        else { return .inconsistentOwnership }
        owners += 1
        if entries[share].backingFailed { failedOwners += 1 }
        share = entries[share].frameShareNext
      }
      guard owners != 0, owners == pages[frame].references, failedOwners == owners
      else { return .inconsistentOwnership }
      return .alreadyFailed(owners: owners)
    }

    // Validate the complete reverse-ownership chain before any revocation or
    // mutation. Unlike correctable evacuation, pins cannot refuse the
    // operation: the memory has already failed, and retirement in place is
    // the only way to keep the frame from reuse while pin teardown remains
    // exact. Device owners observe their own DMA error or termination
    // aftermath; the memory manager must not keep serving the page.
    var owners = 0
    var share = pages[frame].frameShareHead
    while share >= 0 {
      guard owners < pages[frame].references,
        entries.indices.contains(share), entries[share].page == frame,
        entries[share].aliasObject < 0, entries[share].frameShareLinked,
        !entries[share].backingFailed
      else { return .inconsistentOwnership }
      let ownerObject = share / pageCapacity
      let ownerPage = share % pageCapacity
      guard objects.indices.contains(ownerObject), objects[ownerObject].kind != .empty,
        ownerPage < objects[ownerObject].pages
      else { return .inconsistentOwnership }
      owners += 1
      share = entries[share].frameShareNext
    }
    guard owners != 0, owners == pages[frame].references
    else { return .inconsistentOwnership }

    // Victim enumeration precedes revocation and mutation. This order is
    // important: termination is for processes that mapped the page when the
    // error was reported, not merely for processes that still have a live
    // translation after the shootdown.
    share = pages[frame].frameShareHead
    while share >= 0 {
      let ownerObject = share / pageCapacity
      let ownerPage = share % pageCapacity
      visitOwner(
        MemoryObjectHandle(slot: ownerObject, generation: objects[ownerObject].generation),
        ownerPage)
      share = entries[share].frameShareNext
    }

    share = pages[frame].frameShareHead
    while share >= 0 {
      let ownerObject = share / pageCapacity
      let ownerPage = share % pageCapacity
      let handle = MemoryObjectHandle(
        slot: ownerObject, generation: objects[ownerObject].generation)
      guard revokeTranslations(handle, ownerPage..<(ownerPage + 1))
      else { return .revocationRefused }
      share = entries[share].frameShareNext
    }

    // An in-use frame of a partially populated large-page reservation is
    // already outside the buddy lists. Break that reservation before placing
    // the permanent retirement bit so no later reservation release path has
    // to carry a hole for unusable memory.
    if reservationContaining(frame) != nil {
      precondition(breakReservation(containing: frame),
        "failed frame could not leave its large-page reservation")
    }

    unlinkResidentAge(frame)
    pages[frame].accessAge = 0
    pages[frame].reclaimFirst = false
    // A contiguous-reserve frame is a permanent hole, never mergeable free
    // space. Keep its free-run metadata explicitly empty even though the
    // health bit is the authoritative exclusion.
    pages[frame].contiguousRunLength = 0
    pages[frame].contiguousLeft = -1
    pages[frame].contiguousRight = -1
    pages[frame].contiguousHeight = 0
    pages[frame].healthRetired = true
    index.pointee.healthRetiredFrameCount += 1

    share = pages[frame].frameShareHead
    var failed = 0
    while share >= 0 {
      entries[share].backingFailed = true
      unlinkCompressionCandidate(share)
      noteFootprint(share)
      failed += 1
      share = entries[share].frameShareNext
    }
    precondition(failed == owners, "memory-error retirement lost exact reverse ownership")
    return .failed(owners: owners)
  }

  /// Move every object reference owned by evacuable resident frame slot
  /// `frame` (a slot in this space's frame array, not a physical address) to one
  /// replacement frame, preserving bytes, memory tags, dirty state,
  /// access age and frozen-reclaim priority. This is the memory-object half
  /// of correctable-memory-error evacuation: after it succeeds the health
  /// monitor may retire the source frame because no object entry or future
  /// translation can name it, while a fault after the revocations republishes
  /// the replacement through the ordinary frame lookup.
  ///
  /// Translation removal is deliberately the caller's operation, exactly as
  /// in compression and purge. `revokeTranslations` is asked once for every
  /// object entry sharing the frame before the first byte or metadata moves.
  /// A refusal leaves backing ownership unchanged; translations already
  /// revoked remain absent and are restored only by later faults. The frame
  /// is also left unchanged when it is pinned for DMA, when its reverse
  /// ownership list is inconsistent, or when no ordinary replacement frame
  /// exists. Physical/device frames are refused because their position is
  /// externally meaningful. A contiguous-reserve frame still owned by its
  /// contiguous object is refused for the same reason; once that object is
  /// gone and only copy-on-write clones own the frame, position is no longer
  /// part of the backing contract and the frame evacuates like ordinary RAM.
  ///
  /// The operation cost is a fixed number of walks over exactly the frame's
  /// owner chain plus one buddy allocation. It never allocates proportionally
  /// to that count or scans objects, pages or frame history.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public borrowing func evacuateResidentFrameForRetirement(
    _ frame: Int, revokeTranslations: PageTranslationRevoke
  ) -> ResidentFrameEvacuation {
    guard pages.indices.contains(frame), !pagePhysical(frame), pages[frame].references != 0,
      !pages[frame].healthRetired
    else { return .notResident }
    guard pages[frame].pins == 0 else { return .pinned }

    // Validation is a complete pass before revocation or mutation. A cyclic
    // or overlong reverse list is corruption evidence, never something
    // evacuation may repair by moving only a prefix of the owners. The same
    // pass proves whether reserve memory still has a live contiguous owner:
    // that owner makes physical position part of the backing contract, while
    // copy-on-write clones left behind after its destruction do not.
    var owners = 0
    var contiguousOwner = false
    var share = pages[frame].frameShareHead
    while share >= 0 {
      guard owners < pages[frame].references,
        entries.indices.contains(share), entries[share].page == frame,
        entries[share].aliasObject < 0, entries[share].frameShareLinked,
        entries[share].framePins == 0
      else { return .inconsistentOwnership }
      let ownerObject = share / pageCapacity
      let ownerPage = share % pageCapacity
      guard objects.indices.contains(ownerObject), objects[ownerObject].kind != .empty,
        ownerPage < objects[ownerObject].pages
      else { return .inconsistentOwnership }
      if objects[ownerObject].kind == .contiguous {
        // Contiguous backing is reserve memory by construction. A contiguous
        // owner of an ordinary frame is not an evacuation case; it is evidence
        // that backing ownership has already been corrupted.
        guard pageReserved(frame) else { return .inconsistentOwnership }
        contiguousOwner = true
      }
      owners += 1
      share = entries[share].frameShareNext
    }
    guard owners != 0, owners == pages[frame].references
    else { return .inconsistentOwnership }
    if contiguousOwner { return .notResident }

    // Only the exact validated owner set is asked to revoke. Keeping this as
    // a second fixed walk avoids unbounded owner storage while ensuring a
    // contiguous-placement refusal or corruption result never follows a
    // partial shootdown of a frame the operation then refuses to move.
    share = pages[frame].frameShareHead
    while share >= 0 {
      let ownerObject = share / pageCapacity
      let ownerPage = share % pageCapacity
      let handle = MemoryObjectHandle(
        slot: ownerObject, generation: objects[ownerObject].generation)
      guard revokeTranslations(handle, ownerPage..<(ownerPage + 1))
      else { return .revocationRefused }
      share = entries[share].frameShareNext
    }

    // Evacuation is migration of existing ownership, not first touch, so
    // preserve the source frame's locality before falling back outward.
    guard let replacement = allocatePage(
      preferredNode: frameMemoryNode(frame), useScopedNode: false)
    else { return .noMemory }
    unsafe pagePointer(replacement).copyMemory(from: pagePointer(frame), byteCount: pageSize)
    pages[replacement].tags = pages[frame].tags
    pages[replacement].pins = 0
    pages[replacement].dirty = pages[frame].dirty
    pages[replacement].accessAge = pages[frame].accessAge
    pages[replacement].reclaimFirst = pages[frame].reclaimFirst
    linkResidentAge(replacement)
    pages[replacement].references = owners

    var moved = 0
    share = pages[frame].frameShareHead
    while share >= 0 {
      let next = entries[share].frameShareNext
      setEntryFrame(share, replacement)
      moved += 1
      share = next
    }
    // The first pass proved the exact owner count under the caller's
    // serialization. Anything else is memory-owner corruption; moving back
    // would compound it, so stop rather than manufacture consistency.
    precondition(moved == owners && pages[frame].frameShareHead == -1,
      "resident-frame evacuation lost exact reverse ownership")
    precondition(pages[replacement].frameShareHead >= 0,
      "resident-frame evacuation produced an ownerless replacement")

    // A frame inside a partially populated large-page reservation cannot be
    // retired in place: reservation accounting has no hole for unusable
    // memory. Break exactly that reservation first. This loses one future
    // coalescing opportunity but preserves the correctness rule that retired
    // memory is never in a free block or reservation again.
    if reservationContaining(frame) != nil {
      precondition(breakReservation(containing: frame),
        "resident-frame evacuation could not leave its reservation")
    }

    // Retirement is not release: the source must never enter a buddy list,
    // a contiguous reserve or another reservation. It remains a physical slot
    // with no references and no ownership list, permanently withdrawn by
    // `healthRetired`. Erasing it after the copy is defense in depth; nothing
    // may ever allocate it again, but retirement must not leave secrets in a
    // frame later firmware or diagnostics could inspect.
    unlinkResidentAge(frame)
    zeroPage(frame)
    clearTags(frame)
    pages[frame].references = 0
    pages[frame].pins = 0
    pages[frame].dirty = false
    pages[frame].accessAge = 0
    pages[frame].reclaimFirst = false
    pages[frame].frameShareHead = -1
    pages[frame].healthRetired = true
    index.pointee.healthRetiredFrameCount += 1
    refreshCompressionCandidatesForFrame(replacement)
    return .moved(replacement: replacement, owners: owners)
  }

  /// The frame a translation of one resolved page names (§13.5): what the
  /// address space's tables are given once `resolveFault` has said the page
  /// may be published. Nil when the page has no frame now (a hole, a
  /// compressed or swapped page): there is nothing to publish and the access
  /// faults again.
  public borrowing func translationFrame(
    _ handle: MemoryObjectHandle, page: Int
  ) -> TranslationFrame? {
    guard let object = objectIndex(handle), page >= 0, page < objects[object].pages,
      let location = backingLocation(object, page: page)
    else { return nil }
    let entry = entries[location.index]
    guard !entry.backingFailed else { return nil }
    if entry.fileLease != 0 {
      return TranslationFrame(location: .lease(physical: entry.leasePhysical), taggable: false)
    }
    guard entry.compressed == nil, entry.swapSlot < 0, entry.page >= 0 else { return nil }
    let kind = objects[location.object].kind
    return TranslationFrame(
      location: .frame(entry.page), taggable: kind == .anonymous || kind == .clone)
  }

  /// Every object through which the frames behind `pageRange` of `handle`
  /// can be mapped: the object that holds them and each shared slice over
  /// it that overlaps the range, each with the pages of its own that name
  /// those frames. A translation owner revokes through all of them before
  /// the frames change hands (reclamation) or stop being writable (a
  /// copy-on-write snapshot). The work is the shared slices of that one
  /// object, never the object table. False: the range is not the object's.
  @discardableResult
  public borrowing func forEachFrameSharer(
    of handle: MemoryObjectHandle, pageRange: Range<Int>,
    _ visit: (MemoryObjectHandle, Range<Int>) -> Void
  ) -> Bool {
    guard let object = objectIndex(handle), pageRange.lowerBound >= 0,
      pageRange.upperBound <= objects[object].pages
    else { return false }
    if pageRange.isEmpty { return true }
    // A shared slice is a window of consecutive pages of its owner, so the
    // range maps to one run of the owner's pages.
    var owner = object
    var ownerRange = pageRange
    if objects[object].kind == .shared {
      guard let first = backingLocation(object, page: pageRange.lowerBound) else { return false }
      owner = first.object
      ownerRange = first.page..<first.page + pageRange.count
    }
    visit(MemoryObjectHandle(slot: owner, generation: objects[owner].generation), ownerRange)
    var view = objects[owner].cachePolicySharedHead
    while view >= 0 {
      let next = objects[view].cachePolicySharedNext
      if objects[view].pages > 0 {
        let window = entryIndex(view, page: 0)
        let start = entries[window].aliasPage
        if entries[window].aliasObject == owner, start >= 0 {
          let lower = max(ownerRange.lowerBound, start)
          let upper = min(ownerRange.upperBound, start + objects[view].pages)
          if lower < upper {
            visit(
              MemoryObjectHandle(slot: view, generation: objects[view].generation),
              lower - start..<upper - start)
          }
        }
      }
      view = next
    }
    return true
  }
}

/// Result of failing one resident RAM frame after an uncorrectable memory
/// error. `failed` and `alreadyFailed` both mean the frame is permanently
/// retired; the first carries the exact backing-owner count changed by this
/// operation, while the second is idempotent evidence of an earlier failure.
public enum ResidentFrameFailure: Equatable, Sendable {
  /// The slot is free, unknown, or physical/device memory rather than RAM
  /// backing of this object space.
  case notResident
  /// Reverse frame ownership does not agree with the frame reference count,
  /// or only part of it carries failed-backing evidence after retirement.
  case inconsistentOwnership
  /// Translation revocation refused before backing mutation. Ownership is
  /// unchanged; already revoked translations fault again before publication.
  case revocationRefused
  /// Every owner was marked failed and the frame was permanently withdrawn
  /// from reuse by this operation.
  case failed(owners: Int)
  /// A repeated report found the complete owner set already failed. No
  /// process victim is reported twice by this result.
  case alreadyFailed(owners: Int)
}

/// Result of evacuating one resident RAM frame before health retirement.
/// `moved` names the replacement frame slot and the exact number of object
/// references retargeted; every refusal leaves object backing ownership as it
/// was, although translations already revoked remain fault-restorable.
public enum ResidentFrameEvacuation: Equatable, Sendable {
  /// The frame slot is free, unknown, physical/device memory, or contiguous
  /// reserve memory whose live contiguous owner still makes its position
  /// externally meaningful.
  case notResident
  /// DMA wiring still owns the frame, so moving it would desynchronize a
  /// device-visible physical address.
  case pinned
  /// Reverse frame ownership does not agree with the frame reference count.
  /// This is fail-closed corruption evidence rather than an empty frame.
  case inconsistentOwnership
  /// Translation revocation refused for one owner before backing mutation.
  case revocationRefused
  /// No ordinary replacement frame is currently available. Reclamation may
  /// produce one; the source remains owned exactly as before.
  case noMemory
  /// Every owner now names `replacement`; the source frame was permanently
  /// withdrawn from allocation and may be reported retired to the health
  /// monitor without any later reuse race.
  case moved(replacement: Int, owners: Int)
}

/// Where the frame of a published page is. `frame` is a position in the
/// object space's frame memory: the composition that gave the space that
/// memory knows the physical address of position 0. `lease` is a file-cache
/// frame, named by the physical address its pager leased.
public enum TranslationFrameLocation: Equatable, Sendable {
  case frame(Int)
  case lease(physical: UInt64)
}

public struct TranslationFrame: Equatable, Sendable {
  public let location: TranslationFrameLocation
  /// Anonymous or clone memory: the frame carries memory tags where the
  /// processor has them (§13.11).
  public let taggable: Bool
}

/// Called by reclamation before a frame is taken from a page that may be
/// mapped (§13.6, §13.8): remove every published translation of these pages
/// of this object, in every address space and through every sharer
/// (`forEachFrameSharer`), and return once no processor holds one. False:
/// they could not be removed, and the pages stay as they are.
public typealias PageTranslationRevoke = (_ object: MemoryObjectHandle, _ pages: Range<Int>) -> Bool
