import KCore


/// The storage boundary's stable file backing for one Memory.map acquisition.
/// `object` is the pager's immutable snapshot/version identity, not the
/// caller-visible File koid; `size` is that snapshot's byte size. The storage
/// composition owns whatever mount, epoch and node identity stands behind it.
public struct MemoryFileBacking: Equatable {
  public let object: UInt64
  public let size: UInt64
  public init?(object: UInt64, size: UInt64) {
    // Zero is a valid file size: every nonzero mapping of it is OutOfRange
    // before a memory object is created, but the identity itself is real.
    guard object != 0 else { return nil }
    self.object = object
    self.size = size
  }
}

/// The memory worker's composition state: the object space, the koid→object
/// binding table, caller-visible mapped-byte counts and mapping-owned internal
/// objects. Bindings are fixed-capacity caller-owned records, one per minted
/// memory kernel object; mapped bytes gate resize-shrinking and cache-policy
/// changes exactly as LibTessera requires. The value is noncopyable because
/// the serialized worker IS its identity: there is never a meaningful copy of
/// live composition state, and fixed storage prohibits class allocation.
public struct MemoryComposition: ~Copyable {
  public struct Binding {
    fileprivate var koid: UInt64 = 0
    fileprivate var reserved = false
    fileprivate var object = MemoryObjectHandle(slot: -1, generation: 0)
    fileprivate var options: UInt64 = 0
    fileprivate var parentKoid: UInt64 = 0
    fileprivate var mappedBytes: UInt64 = 0
    fileprivate var everMapped = false
    fileprivate var retired = false
    /// Intrusive free-list membership while unpublished. Reservation pops one
    /// known-free binding rather than scanning bindings that belong to live
    /// memory objects.
    fileprivate var freeNext = -1
    /// Exact-koid hash chain membership while published, including retired
    /// bindings whose mappings still own bytes. Bucket heads live in the fixed
    /// records themselves and survive record state transitions.
    fileprivate var koidLinked = false
    fileprivate var koidPrevious = -1
    fileprivate var koidNext = -1
    fileprivate var koidBucketHead = -1
    /// Exact object-handle hash chain membership while published. Reverse
    /// lookup is needed by every unmap fragment and must not scan bindings
    /// for unrelated objects.
    fileprivate var objectLinked = false
    fileprivate var objectPrevious = -1
    fileprivate var objectNext = -1
    fileprivate var objectBucketHead = -1
    /// Retired bindings whose mapped byte count is zero. Destruction retries
    /// walk only this ownership-cleanup list, never the whole binding table.
    fileprivate var retiredZeroLinked = false
    fileprivate var retiredZeroPrevious = -1
    fileprivate var retiredZeroNext = -1
    public init() {}
  }

  /// One mapping-owned object: a private clone or a file object created by
  /// Memory.map itself. Because no user handle names it, the composition
  /// tracks the still-mapped byte count and destroys it when that reaches
  /// zero. Splits do not matter: bytes, not record count, are ownership.
  public struct InternalObject {
    fileprivate var active = false
    fileprivate var object = MemoryObjectHandle(slot: -1, generation: 0)
    fileprivate var backing: MemoryFileBacking?
    fileprivate var queryKoid: UInt64 = 0
    fileprivate var mappedBytes: UInt64 = 0
    fileprivate var noCommit = false
    fileprivate var cleanupAfter: MemoryObjectHandle?
    /// Intrusive free-list membership while inactive.
    fileprivate var freeNext = -1
    /// Exact object-handle hash chain membership while active. Bucket heads
    /// live in fixed records and survive record state transitions.
    fileprivate var objectLinked = false
    fileprivate var objectPrevious = -1
    fileprivate var objectNext = -1
    fileprivate var objectBucketHead = -1
    /// Active-record enumeration membership. Audits visit live records only,
    /// independent of how much spare capacity the fixed table carries.
    fileprivate var activeLinked = false
    fileprivate var activePrevious = -1
    fileprivate var activeNext = -1
    /// Zero-mapped-byte destruction retry membership. A record joins when its
    /// ownership first becomes collectable and leaves only when cleared.
    fileprivate var cleanupLinked = false
    fileprivate var cleanupPrevious = -1
    fileprivate var cleanupNext = -1
    public init() {}
  }

  public let objects: MemoryObjectSpace
  public let backingProviders: MemoryBackingProviders?
  private let bindings: RecordTable<Binding>
  private let internalObjects: RecordTable<InternalObject>
  private var bindingFreeHead = -1
  private var bindingFreeCount = 0
  private var bindingRetiredZeroHead = -1
  private var internalFreeHead = -1
  private var internalFreeCount = 0
  private var internalActiveHead = -1
  private var internalActiveCount = 0
  private var internalCleanupHead = -1

  // Invariant: the storage passed in is the caller's: initialized for its
  // whole count, kept allocated and reached through nothing else while this
  // structure is used (the initializer's contract). It is kept as given, and
  // anything written to it here is at positions inside its own count.
  public init(
    objects: consuming MemoryObjectSpace, bindings: UnsafeMutableBufferPointer<Binding>,
    internalObjects: UnsafeMutableBufferPointer<InternalObject>,
    backingProviders: MemoryBackingProviders? = nil
  ) {
    for i in bindings.indices {
      unsafe bindings[i] = Binding()
      unsafe bindings[i].freeNext = i + 1 == bindings.count ? -1 : i + 1
    }
    for i in internalObjects.indices {
      unsafe internalObjects[i] = InternalObject()
      unsafe internalObjects[i].freeNext = i + 1 == internalObjects.count ? -1 : i + 1
    }
    self.objects = objects
    self.backingProviders = backingProviders
    self.bindings = unsafe RecordTable(bindings)
    self.internalObjects = unsafe RecordTable(internalObjects)
    self.bindingFreeHead = bindings.isEmpty ? -1 : 0
    self.bindingFreeCount = bindings.count
    self.internalFreeHead = internalObjects.isEmpty ? -1 : 0
    self.internalFreeCount = internalObjects.count
  }

  private static func avalanche(_ input: UInt64) -> UInt64 {
    var value = input
    value ^= value >> 30
    value = value &* 0xbf58_476d_1ce4_e5b9
    value ^= value >> 27
    value = value &* 0x94d0_49bb_1331_11eb
    value ^= value >> 31
    return value
  }

  /// Object handles are already generation-checked identities. Mixing slot
  /// and generation together keeps reverse lookup exact across slot reuse.
  private static func objectKey(_ object: MemoryObjectHandle) -> UInt64 {
    let slot = UInt64(UInt(bitPattern: object.slot))
    return avalanche(slot ^ (object.generation &* 0x9e37_79b9_7f4a_7c15))
  }

  private func bindingKoidBucket(_ koid: UInt64) -> Int? {
    guard !bindings.isEmpty else { return nil }
    return Int(Self.avalanche(koid) % UInt64(bindings.count))
  }

  private func bindingObjectBucket(_ object: MemoryObjectHandle) -> Int? {
    guard !bindings.isEmpty else { return nil }
    return Int(Self.objectKey(object) % UInt64(bindings.count))
  }

  private func internalObjectBucket(_ object: MemoryObjectHandle) -> Int? {
    guard !internalObjects.isEmpty else { return nil }
    return Int(Self.objectKey(object) % UInt64(internalObjects.count))
  }

  private func linkBindingKoid(_ slot: Int) {
    guard bindings.indices.contains(slot), bindings[slot].koid != 0,
      !bindings[slot].koidLinked, let bucket = bindingKoidBucket(bindings[slot].koid)
    else { return }
    let old = bindings[bucket].koidBucketHead
    bindings[slot].koidPrevious = -1
    bindings[slot].koidNext = old
    if old >= 0 { bindings[old].koidPrevious = slot }
    bindings[bucket].koidBucketHead = slot
    bindings[slot].koidLinked = true
  }

  private func unlinkBindingKoid(_ slot: Int) {
    guard bindings.indices.contains(slot), bindings[slot].koidLinked,
      let bucket = bindingKoidBucket(bindings[slot].koid)
    else { return }
    let previous = bindings[slot].koidPrevious
    let next = bindings[slot].koidNext
    if previous >= 0 {
      bindings[previous].koidNext = next
    } else {
      bindings[bucket].koidBucketHead = next
    }
    if next >= 0 { bindings[next].koidPrevious = previous }
    bindings[slot].koidPrevious = -1
    bindings[slot].koidNext = -1
    bindings[slot].koidLinked = false
  }

  private func linkBindingObject(_ slot: Int) {
    guard bindings.indices.contains(slot),
      !bindings[slot].objectLinked, let bucket = bindingObjectBucket(bindings[slot].object)
    else { return }
    let old = bindings[bucket].objectBucketHead
    bindings[slot].objectPrevious = -1
    bindings[slot].objectNext = old
    if old >= 0 { bindings[old].objectPrevious = slot }
    bindings[bucket].objectBucketHead = slot
    bindings[slot].objectLinked = true
  }

  private func unlinkBindingObject(_ slot: Int) {
    guard bindings.indices.contains(slot), bindings[slot].objectLinked,
      let bucket = bindingObjectBucket(bindings[slot].object)
    else { return }
    let previous = bindings[slot].objectPrevious
    let next = bindings[slot].objectNext
    if previous >= 0 {
      bindings[previous].objectNext = next
    } else {
      bindings[bucket].objectBucketHead = next
    }
    if next >= 0 { bindings[next].objectPrevious = previous }
    bindings[slot].objectPrevious = -1
    bindings[slot].objectNext = -1
    bindings[slot].objectLinked = false
  }

  private func bindingSlot(
    forKoid koid: UInt64
  ) -> Int? {
    var probes = 0
    return bindingSlot(forKoid: koid, probes: &probes)
  }

  private func bindingSlot(
    forKoid koid: UInt64, probes: inout Int
  ) -> Int? {
    guard koid != 0, let bucket = bindingKoidBucket(koid) else { return nil }
    var cursor = bindings[bucket].koidBucketHead
    var seen = 0
    while cursor >= 0, seen < bindings.count {
      seen += 1
      probes += 1
      if bindings[cursor].koid == koid { return cursor }
      cursor = bindings[cursor].koidNext
    }
    return nil
  }

  private func bindingSlot(
    forObject object: MemoryObjectHandle
  ) -> Int? {
    var probes = 0
    return bindingSlot(forObject: object, probes: &probes)
  }

  private func bindingSlot(
    forObject object: MemoryObjectHandle, probes: inout Int
  ) -> Int? {
    guard let bucket = bindingObjectBucket(object) else { return nil }
    var cursor = bindings[bucket].objectBucketHead
    var seen = 0
    while cursor >= 0, seen < bindings.count {
      seen += 1
      probes += 1
      if bindings[cursor].object == object { return cursor }
      cursor = bindings[cursor].objectNext
    }
    return nil
  }

  /// Diagnostic chain length for exact koid lookup, used by scale
  /// conformance tests. Production lookup does not depend on the count.
  func bindingKoidLookupProbeCount(_ koid: UInt64) -> Int {
    var probes = 0
    _ = bindingSlot(forKoid: koid, probes: &probes)
    return probes
  }

  /// Diagnostic chain length for exact object reverse lookup.
  func bindingObjectLookupProbeCount(_ object: MemoryObjectHandle) -> Int {
    var probes = 0
    _ = bindingSlot(forObject: object, probes: &probes)
    return probes
  }

  private mutating func linkRetiredZeroBinding(_ slot: Int) {
    guard bindings.indices.contains(slot), !bindings[slot].retiredZeroLinked else { return }
    bindings[slot].retiredZeroPrevious = -1
    bindings[slot].retiredZeroNext = bindingRetiredZeroHead
    if bindingRetiredZeroHead >= 0 {
      bindings[bindingRetiredZeroHead].retiredZeroPrevious = slot
    }
    bindingRetiredZeroHead = slot
    bindings[slot].retiredZeroLinked = true
  }

  private mutating func unlinkRetiredZeroBinding(_ slot: Int) {
    guard bindings.indices.contains(slot), bindings[slot].retiredZeroLinked else { return }
    let previous = bindings[slot].retiredZeroPrevious
    let next = bindings[slot].retiredZeroNext
    if previous >= 0 {
      bindings[previous].retiredZeroNext = next
    } else {
      bindingRetiredZeroHead = next
    }
    if next >= 0 { bindings[next].retiredZeroPrevious = previous }
    bindings[slot].retiredZeroPrevious = -1
    bindings[slot].retiredZeroNext = -1
    bindings[slot].retiredZeroLinked = false
  }

  private mutating func updateRetiredZeroBinding(_ slot: Int) {
    guard bindings.indices.contains(slot) else { return }
    if bindings[slot].retired && bindings[slot].mappedBytes == 0 {
      linkRetiredZeroBinding(slot)
    } else {
      unlinkRetiredZeroBinding(slot)
    }
  }

  /// Return a binding record to the free list. Hash bucket heads are fixed
  /// table metadata shared by every slot and must survive the reset.
  private mutating func freeBindingSlot(_ slot: Int) {
    let koidBucketHead = bindings[slot].koidBucketHead
    let objectBucketHead = bindings[slot].objectBucketHead
    bindings[slot] = Binding()
    bindings[slot].koidBucketHead = koidBucketHead
    bindings[slot].objectBucketHead = objectBucketHead
    bindings[slot].freeNext = bindingFreeHead
    bindingFreeHead = slot
    bindingFreeCount += 1
  }

  /// Reserve ownership before minting a handle. An abandoned reservation
  /// remains retryable if destruction cannot complete immediately.
  public mutating func reserveBinding(
    options: UInt64, parentKoid: UInt64 = 0
  ) -> Int? {
    let valid = MemoryCallConstants.optionResizable | MemoryCallConstants.optionContiguous
      | MemoryCallConstants.optionDeviceShareable | MemoryCallConstants.optionDiscardable
      | MemoryCallConstants.optionNoCommit
    guard options & ~valid == 0, bindingFreeCount != 0,
      bindingFreeHead >= 0, bindings.indices.contains(bindingFreeHead)
    else { return nil }
    let slot = bindingFreeHead
    bindingFreeHead = bindings[slot].freeNext
    bindingFreeCount -= 1
    bindings[slot].freeNext = -1
    bindings[slot].reserved = true
    bindings[slot].options = options
    bindings[slot].parentKoid = parentKoid
    return slot
  }

  /// Record the object a reserved binding will name once it is published.
  public func attachReservedObject(_ slot: Int, object: MemoryObjectHandle) {
    bindings[slot].object = object
  }

  /// Give back a reservation that never received an object or a koid.
  public mutating func cancelEmptyReservation(_ slot: Int) {
    guard bindings.indices.contains(slot), bindings[slot].reserved,
      bindings[slot].koid == 0, !bindings[slot].retired
    else { return }
    freeBindingSlot(slot)
  }

  /// Publish a reserved binding under its kernel object identity. False
  /// means the koid or the object is already bound and nothing changed.
  public func publishBinding(_ slot: Int, koid: UInt64) -> Bool {
    guard bindings.indices.contains(slot), bindings[slot].reserved, !bindings[slot].retired,
      koid != 0, bindingSlot(forKoid: koid) == nil,
      bindingSlot(forObject: bindings[slot].object) == nil
    else { return false }
    bindings[slot].koid = koid
    bindings[slot].reserved = false
    linkBindingKoid(slot)
    linkBindingObject(slot)
    return true
  }

  /// Retire a reservation whose object exists but whose handle could not be
  /// minted; the retired-binding cleanup destroys the object.
  public mutating func abandonBinding(_ slot: Int) {
    guard bindings.indices.contains(slot), bindings[slot].reserved else { return }
    bindings[slot].retired = true
    updateRetiredZeroBinding(slot)
  }

  /// Bind a fresh MM object to its kernel object identity. False means no
  /// binding was published.
  public mutating func bind(
    koid: UInt64, object: MemoryObjectHandle, options: UInt64, parentKoid: UInt64 = 0
  ) -> Bool {
    guard koid != 0, bindingSlot(forKoid: koid) == nil,
      bindingSlot(forObject: object) == nil,
      let slot = reserveBinding(options: options, parentKoid: parentKoid)
    else { return false }
    attachReservedObject(slot, object: object)
    return publishBinding(slot, koid: koid)
  }

  /// Whether the object was created NoCommit: pre-committing its pages is
  /// forbidden exactly as LibTessera specifies.
  public func noCommit(_ koid: UInt64) -> Bool {
    guard let slot = binding(forKoid: koid) else { return false }
    return bindings[slot].options & MemoryCallConstants.optionNoCommit != 0
  }

  /// The backing's precommit restriction, including mapping-owned clones
  /// whose source binding may already have retired.
  public func forbidsCommit(_ object: MemoryObjectHandle) -> Bool {
    if let koid = koid(forObject: object) { return noCommit(koid) }
    guard let slot = internalObjectSlot(forObject: object) else { return false }
    return internalObjects[slot].noCommit
  }

  /// Whether the object was created Discardable: lock/unlock are valid only
  /// for that object state, never as a way to make ordinary memory purgeable.
  public func discardable(_ koid: UInt64) -> Bool {
    guard let slot = binding(forKoid: koid) else { return false }
    return bindings[slot].options & MemoryCallConstants.optionDiscardable != 0
  }

  /// The MemoryOptions state visible through MemoryInfo. Slices inherit only
  /// the backing properties that remain true for the window; resizability and
  /// discardable creation state do not.
  public func options(forKoid koid: UInt64) -> UInt64? {
    guard let slot = binding(forKoid: koid) else { return nil }
    return bindings[slot].options
  }

  /// The koid binding one MM object, for commit-path option lookup.
  public func bindingKoid(forObject object: MemoryObjectHandle) -> UInt64? {
    koid(forObject: object)
  }

  public func object(forKoid koid: UInt64) -> MemoryObjectHandle? {
    guard let slot = bindingSlot(forKoid: koid) else { return nil }
    return bindings[slot].object
  }

  public func koid(forObject object: MemoryObjectHandle) -> UInt64? {
    guard let slot = bindingSlot(forObject: object), bindings[slot].koid != 0 else { return nil }
    return bindings[slot].koid
  }

  /// The user-visible kernel object identity to report for a mapping. File
  /// and private-clone backing objects are internal, but MappingInfo still
  /// names the source object the caller mapped; zero remains reserved-only.
  public func queryKoid(forObject object: MemoryObjectHandle) -> UInt64? {
    if let koid = koid(forObject: object) { return koid }
    guard let slot = internalObjectSlot(forObject: object) else { return nil }
    return internalObjects[slot].queryKoid
  }

  public func binding(forKoid koid: UInt64) -> Int? {
    bindingSlot(forKoid: koid)
  }

  public func resizable(_ koid: UInt64) -> Bool {
    guard let slot = binding(forKoid: koid) else { return false }
    return bindings[slot].options & MemoryCallConstants.optionResizable != 0
  }

  /// The §6.2 MemoryInfo v1 topic, 48 bytes little-endian. Production belongs
  /// with the serialized memory composition because size, backing residency,
  /// cache policy and option state all change only here. The generic object
  /// provider remains responsible for Inspect rights, version negotiation and
  /// the user copy.
  // Invariant: each buffer is the caller's, valid for its count for the
  // duration of the call, or this structure's own storage, fixed for its
  // life. Every position and byte count used comes from those counts or from
  // the structure's page geometry, so no access leaves them.
  public func writeMemoryInfo(_ koid: UInt64, into output: UnsafeMutableBufferPointer<UInt8>)
    -> Bool {
    guard output.count == 48, let slot = binding(forKoid: koid), let object = object(forKoid: koid),
      let info = objects.info(object),
      let committed = objects.committedBytes(object, pageRange: 0..<info.pages)
    else { return false }
    for i in output.indices { unsafe output[i] = 0 }
    // Invariant: each buffer is the caller's, valid for its count for the
    // duration of the call, or this structure's own storage, fixed for its
    // life. Every position and byte count used comes from those counts or
    // from the structure's page geometry, so no access leaves them.
    func put32(_ value: UInt32, _ at: Int) {
      for i in 0..<4 { unsafe output[at + i] = UInt8((value >> UInt32(8 * i)) & 0xff) }
    }
    // Invariant: each buffer is the caller's, valid for its count for the
    // duration of the call, or this structure's own storage, fixed for its
    // life. Every position and byte count used comes from those counts or
    // from the structure's page geometry, so no access leaves them.
    func put64(_ value: UInt64, _ at: Int) {
      for i in 0..<8 { unsafe output[at + i] = UInt8((value >> UInt64(8 * i)) & 0xff) }
    }
    put64(UInt64(info.pages) * UInt64(objects.pageSize), 0)
    put64(committed, 8)
    put32(UInt32(bindings[slot].options), 16)
    let cachePolicy: UInt32 = switch info.cachePolicy {
    case .writeBack: 0
    case .writeCombining: 1
    case .uncached: 2
    case .device: 3
    }
    put32(cachePolicy, 20)
    put64(koid, 24)
    put64(bindings[slot].parentKoid, 32)
    return true
  }

  /// Whether any byte of the object is still mapped. Bytes are exact under
  /// partial unmap and mapping splits; counting records is not.
  public func hasMappings(_ koid: UInt64) -> Bool {
    guard let slot = binding(forKoid: koid) else { return false }
    return bindings[slot].mappedBytes != 0
  }

  public mutating func noteMapped(_ koid: UInt64, bytes: UInt64) {
    guard let slot = binding(forKoid: koid) else { return }
    bindings[slot].everMapped = true
    objects.noteMapping(bindings[slot].object)
    bindings[slot].mappedBytes = bindings[slot].mappedBytes > UInt64.max - bytes
      ? UInt64.max : bindings[slot].mappedBytes + bytes
    updateRetiredZeroBinding(slot)
  }

  /// Record a successful private mapping without claiming the clone's bytes.
  public func notePrivateMapping(_ koid: UInt64) {
    guard let slot = binding(forKoid: koid) else { return }
    bindings[slot].everMapped = true
    objects.noteMapping(bindings[slot].object)
  }

  /// Whether a mapping of this source has ever been published.
  public func hasEverBeenMapped(_ koid: UInt64) -> Bool {
    guard let slot = binding(forKoid: koid) else { return false }
    return bindings[slot].everMapped || objects.hasEverBeenMapped(bindings[slot].object)
  }

  public mutating func noteUnmapped(_ koid: UInt64, bytes: UInt64) {
    guard let slot = binding(forKoid: koid) else { return }
    bindings[slot].mappedBytes = bytes >= bindings[slot].mappedBytes
      ? 0 : bindings[slot].mappedBytes - bytes
    updateRetiredZeroBinding(slot)
  }

  /// A dead kernel header cannot accept new handles, but mappings and shared
  /// slices may still need its backing. Keep the binding until they are gone.
  public mutating func retireBinding(_ koid: UInt64) {
    guard let slot = binding(forKoid: koid) else { return }
    bindings[slot].retired = true
    updateRetiredZeroBinding(slot)
  }

  /// Retry retired objects until no destruction makes progress. Destroying a
  /// shared slice can unblock a parent visited later in the same pass. The
  /// walk touches only zero-byte retired bindings, never live bindings for
  /// unrelated memory objects.
  public mutating func reclaimRetiredBindings(destroy: (MemoryObjectHandle) -> Bool) {
    var madeProgress = true
    while madeProgress {
      madeProgress = false
      var cursor = bindingRetiredZeroHead
      while cursor >= 0 {
        guard bindings.indices.contains(cursor), bindings[cursor].retiredZeroLinked else {
          cursor = -1
          continue
        }
        let next = bindings[cursor].retiredZeroNext
        if destroy(bindings[cursor].object) {
          unlinkRetiredZeroBinding(cursor)
          unlinkBindingKoid(cursor)
          unlinkBindingObject(cursor)
          freeBindingSlot(cursor)
          madeProgress = true
        }
        cursor = next
      }
    }
  }

  private func linkInternalObjectIndex(_ slot: Int) {
    guard internalObjects.indices.contains(slot),
      !internalObjects[slot].objectLinked,
      let bucket = internalObjectBucket(internalObjects[slot].object)
    else { return }
    let old = internalObjects[bucket].objectBucketHead
    internalObjects[slot].objectPrevious = -1
    internalObjects[slot].objectNext = old
    if old >= 0 { internalObjects[old].objectPrevious = slot }
    internalObjects[bucket].objectBucketHead = slot
    internalObjects[slot].objectLinked = true
  }

  private func unlinkInternalObjectIndex(_ slot: Int) {
    guard internalObjects.indices.contains(slot), internalObjects[slot].objectLinked,
      let bucket = internalObjectBucket(internalObjects[slot].object)
    else { return }
    let previous = internalObjects[slot].objectPrevious
    let next = internalObjects[slot].objectNext
    if previous >= 0 {
      internalObjects[previous].objectNext = next
    } else {
      internalObjects[bucket].objectBucketHead = next
    }
    if next >= 0 { internalObjects[next].objectPrevious = previous }
    internalObjects[slot].objectPrevious = -1
    internalObjects[slot].objectNext = -1
    internalObjects[slot].objectLinked = false
  }

  private mutating func linkInternalActive(_ slot: Int) {
    guard internalObjects.indices.contains(slot), !internalObjects[slot].activeLinked else { return }
    internalObjects[slot].activePrevious = -1
    internalObjects[slot].activeNext = internalActiveHead
    if internalActiveHead >= 0 { internalObjects[internalActiveHead].activePrevious = slot }
    internalActiveHead = slot
    internalObjects[slot].activeLinked = true
    internalActiveCount += 1
  }

  private mutating func unlinkInternalActive(_ slot: Int) {
    guard internalObjects.indices.contains(slot), internalObjects[slot].activeLinked else { return }
    let previous = internalObjects[slot].activePrevious
    let next = internalObjects[slot].activeNext
    if previous >= 0 {
      internalObjects[previous].activeNext = next
    } else {
      internalActiveHead = next
    }
    if next >= 0 { internalObjects[next].activePrevious = previous }
    internalObjects[slot].activePrevious = -1
    internalObjects[slot].activeNext = -1
    internalObjects[slot].activeLinked = false
    internalActiveCount -= 1
  }

  private mutating func linkInternalCleanup(_ slot: Int) {
    guard internalObjects.indices.contains(slot), !internalObjects[slot].cleanupLinked else { return }
    internalObjects[slot].cleanupPrevious = -1
    internalObjects[slot].cleanupNext = internalCleanupHead
    if internalCleanupHead >= 0 { internalObjects[internalCleanupHead].cleanupPrevious = slot }
    internalCleanupHead = slot
    internalObjects[slot].cleanupLinked = true
  }

  private mutating func unlinkInternalCleanup(_ slot: Int) {
    guard internalObjects.indices.contains(slot), internalObjects[slot].cleanupLinked else { return }
    let previous = internalObjects[slot].cleanupPrevious
    let next = internalObjects[slot].cleanupNext
    if previous >= 0 {
      internalObjects[previous].cleanupNext = next
    } else {
      internalCleanupHead = next
    }
    if next >= 0 { internalObjects[next].cleanupPrevious = previous }
    internalObjects[slot].cleanupPrevious = -1
    internalObjects[slot].cleanupNext = -1
    internalObjects[slot].cleanupLinked = false
  }

  private mutating func updateInternalCleanup(_ slot: Int) {
    guard internalObjects.indices.contains(slot) else { return }
    if internalObjects[slot].active && internalObjects[slot].mappedBytes == 0 {
      linkInternalCleanup(slot)
    } else {
      unlinkInternalCleanup(slot)
    }
  }

  private func internalObjectSlot(
    forObject object: MemoryObjectHandle
  ) -> Int? {
    var probes = 0
    return internalObjectSlot(forObject: object, probes: &probes)
  }

  private func internalObjectSlot(
    forObject object: MemoryObjectHandle, probes: inout Int
  ) -> Int? {
    guard let bucket = internalObjectBucket(object) else { return nil }
    var cursor = internalObjects[bucket].objectBucketHead
    var seen = 0
    while cursor >= 0, seen < internalObjects.count {
      seen += 1
      probes += 1
      if internalObjects[cursor].object == object { return cursor }
      cursor = internalObjects[cursor].objectNext
    }
    return nil
  }

  /// Diagnostic exact-chain length for internal object lookup, used by scale
  /// conformance tests rather than production behavior.
  func internalObjectLookupProbeCount(_ object: MemoryObjectHandle) -> Int {
    var probes = 0
    _ = internalObjectSlot(forObject: object, probes: &probes)
    return probes
  }

  /// Return an internal record to the free list. Its hash bucket-head field is
  /// fixed table metadata and survives the reset.
  private mutating func freeInternalObjectSlot(_ slot: Int) {
    let objectBucketHead = internalObjects[slot].objectBucketHead
    internalObjects[slot] = InternalObject()
    internalObjects[slot].objectBucketHead = objectBucketHead
    internalObjects[slot].freeNext = internalFreeHead
    internalFreeHead = slot
    internalFreeCount += 1
  }

  public func hasInternalObjectSlot() -> Bool {
    hasInternalObjectSlots(1)
  }

  public func hasInternalObjectSlots(_ count: Int) -> Bool {
    guard count >= 0 else { return false }
    return count <= internalFreeCount
  }

  /// Record ownership of one internal object. The caller has already checked
  /// capacity; false is failure of that contract, never a partial record. A
  /// zero byte count is an unpublished zombie whose destruction is retried by
  /// cleanup before its backing can be released.
  public mutating func addInternalObject(
    _ object: MemoryObjectHandle, backing: MemoryFileBacking?, queryKoid: UInt64,
    mappedBytes: UInt64, noCommit: Bool = false, cleanupAfter: MemoryObjectHandle? = nil
  ) -> Bool {
    guard internalObjectSlot(forObject: object) == nil,
      internalFreeCount != 0, internalFreeHead >= 0,
      internalObjects.indices.contains(internalFreeHead)
    else { return false }
    let slot = internalFreeHead
    internalFreeHead = internalObjects[slot].freeNext
    internalFreeCount -= 1
    internalObjects[slot].freeNext = -1
    internalObjects[slot].active = true
    internalObjects[slot].object = object
    internalObjects[slot].backing = backing
    internalObjects[slot].queryKoid = queryKoid
    internalObjects[slot].mappedBytes = mappedBytes
    internalObjects[slot].noCommit = noCommit
    internalObjects[slot].cleanupAfter = cleanupAfter
    linkInternalObjectIndex(slot)
    linkInternalActive(slot)
    updateInternalCleanup(slot)
    return true
  }

  public func isInternalObject(_ object: MemoryObjectHandle) -> Bool {
    internalObjectSlot(forObject: object) != nil
  }

  public func internalObjectState(
    _ object: MemoryObjectHandle
  ) -> (backing: MemoryFileBacking?, mappedBytes: UInt64)? {
    guard let slot = internalObjectSlot(forObject: object) else { return nil }
    return (internalObjects[slot].backing, internalObjects[slot].mappedBytes)
  }

  /// Number of live internal object records, for composition audit and tests.
  public func internalObjectCount() -> Int {
    internalActiveCount
  }

  /// First live internal object record in active-list order, for audits that
  /// need a representative without copying the table.
  public func firstInternalObjectState() -> (
    object: MemoryObjectHandle, backing: MemoryFileBacking?, mappedBytes: UInt64
  )? {
    guard internalActiveHead >= 0 else { return nil }
    let slot = internalActiveHead
    return (internalObjects[slot].object, internalObjects[slot].backing,
      internalObjects[slot].mappedBytes)
  }

  /// Visit every live internal object record without copying the fixed table
  /// or inspecting spare capacity.
  public func forEachInternalObjectState(
    _ body: (MemoryObjectHandle, MemoryFileBacking?, UInt64) -> Void
  ) {
    var cursor = internalActiveHead
    while cursor >= 0 {
      guard internalObjects.indices.contains(cursor), internalObjects[cursor].activeLinked else {
        return
      }
      let next = internalObjects[cursor].activeNext
      body(internalObjects[cursor].object, internalObjects[cursor].backing,
        internalObjects[cursor].mappedBytes)
      cursor = next
    }
  }

  /// Subtract bytes removed by one unmap. Saturating subtraction is deliberate:
  /// an overlapping-range walk can only report bytes that were mapped, but a
  /// mismatch must never wrap ownership backwards.
  public mutating func noteInternalUnmapped(_ object: MemoryObjectHandle, bytes: UInt64) {
    guard let slot = internalObjectSlot(forObject: object) else { return }
    internalObjects[slot].mappedBytes = bytes >= internalObjects[slot].mappedBytes
      ? 0 : internalObjects[slot].mappedBytes - bytes
    updateInternalCleanup(slot)
  }

  /// Visit zero-byte records whose destruction previously failed. Dependency
  /// eligibility is evaluated when each record is reached, so a successful
  /// earlier cleanup in the same serialized pass can unblock a later record.
  /// Records skipped for a live dependency remain linked for the next pass.
  public func forEachInternalCleanupCandidate(
    _ body: (MemoryObjectHandle, MemoryFileBacking?) -> Void
  ) {
    var cursor = internalCleanupHead
    while cursor >= 0 {
      guard internalObjects.indices.contains(cursor), internalObjects[cursor].cleanupLinked else {
        return
      }
      let next = internalObjects[cursor].cleanupNext
      if internalObjects[cursor].active && internalObjects[cursor].mappedBytes == 0 {
        let blocked = internalObjects[cursor].cleanupAfter.map { isInternalObject($0) } ?? false
        if !blocked { body(internalObjects[cursor].object, internalObjects[cursor].backing) }
      }
      cursor = next
    }
  }

  public mutating func clearInternalObject(_ object: MemoryObjectHandle) {
    guard let slot = internalObjectSlot(forObject: object) else { return }
    unlinkInternalCleanup(slot)
    unlinkInternalActive(slot)
    unlinkInternalObjectIndex(slot)
    freeInternalObjectSlot(slot)
  }
}

/// LibTessera §6.2/§6.3 constants the syscall layer validates against.
public enum MemoryCallConstants {
  public static let optionResizable: UInt64 = 1
  public static let optionContiguous: UInt64 = 2
  public static let optionDeviceShareable: UInt64 = 4
  public static let optionDiscardable: UInt64 = 8
  public static let optionNoCommit: UInt64 = 16
  public static let protectionRead: UInt64 = 1
  public static let protectionWrite: UInt64 = 2
  public static let protectionExecute: UInt64 = 4
  public static let mapFixed: UInt64 = 1
  public static let mapPrivate: UInt64 = 2
  public static let mapGuardBelow: UInt64 = 4
  public static let mapGuardAbove: UInt64 = 8
  public static let mapHugePages: UInt64 = 16
}

/// Synchronous memory calls: create/resize/slice/read/write/map/unmap/
