import KCore
import TarwinABI
import TarwinObject
import TarwinSyscall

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

/// Composition context for the synchronous memory call surface (LibTessera
/// §6.3, all synchronous). The kernel supplies handle-table access, caller
/// entitlements, fault-recoverable user-memory copies (§10.3 — never a
/// directly constructed pointer), object minting and the caller's address
/// space. Everything runs inside the memory composition's serialization;
/// nothing here locks.
public protocol MemoryCallContext: AnyObject {
  /// Hold the caller's handle read epoch and pin within it.
  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult
  /// The caller's effective entitlement bits (TarwinEntitlement.effective).
  func callerEntitlements() -> UInt64
  /// Copy bytes in from user memory into caller-owned kernel storage; false
  /// on fault. The fixed destination is the complete requested extent.
  func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool
  /// Copy bytes out to user memory from caller-owned kernel storage; false on fault.
  func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool
  /// Mint a memory kernel object and install a handle for the caller; nil when
  /// the object allocator or caller's handle table is full.
  func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)?
  /// Roll back a freshly minted handle that was never returned to the caller.
  func discardMintedMemory(_ handle: UInt64) -> Bool
  /// Acquire the stable file backing named by a pinned File kernel object.
  /// Acquisition is a retention handoff: the backing remains valid after the
  /// handle pin drops until releaseFileBacking exactly once. nil means the
  /// file is unmounted or has no stable pager snapshot; the call fails closed.
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking?
  /// Release one backing acquisition. The storage composition matches these
  /// exactly once per successful acquire, independent of File handle close.
  func releaseFileBacking(_ backing: MemoryFileBacking)
  /// Clone an object for a private mapping with the full compressed-pool and
  /// swap-ledger ownership of the memory composition. Returning nil is
  /// resource exhaustion or a pinned-frame clone exclusion, never silent
  /// aliasing or dropped compressed/swap references.
  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle?
  /// Snapshot a page window, retaining compressed and swapped backing.
  func sliceMemoryObjectCopyOnWrite(_ object: MemoryObjectHandle, offset: Int, count: Int) -> MemoryObjectHandle?
  /// Resize using the composition's compressed, swap and pager ownership.
  func resizeMemoryObject(_ object: MemoryObjectHandle, pages: Int) -> Bool
  /// Destroy an internally owned mapping object with the full compressed,
  /// swap and file-pager resource ownership of the memory composition. These
  /// objects have no user handle; false leaves the internal record live so a
  /// later serialized cleanup can retry rather than leaking it silently.
  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool
  /// Commit using the composition's backing providers where available.
  /// Success guarantees that every page in the range is resident.
  func commitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool
  /// Copy object bytes, restoring any backing owned by the composition.
  func readMemoryObject(_ object: MemoryObjectHandle, offset: Int, into: UnsafeMutableRawBufferPointer) -> Bool
  /// Copy into object bytes, restoring and privately materializing backing as needed.
  func writeMemoryObject(_ object: MemoryObjectHandle, offset: Int, from: UnsafeRawBufferPointer) -> Bool
  /// Decommit with the composition's pager and backing ownership, when
  /// available. The composition must revoke published translations before
  /// releasing backing. A failure must not silently substitute file
  /// contents for the required zeroed pages.
  func decommitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool
  /// Retire a pinned object after use.
  func retire(_ object: UnsafePointer<ObjectHeader>)
  /// Run body with the caller's user address space. The space is owned by
  /// the caller's process composition; only the serialized memory worker
  /// may mutate it, which is exactly where these calls execute.
  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R
  /// Check every process address space, not only the caller's, before
  /// truncating an object that may have been shared.
  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool
  /// Revoke every published caller translation in the exact page-aligned
  /// range and complete the corresponding TLB shootdown before returning.
  /// The implementation owns the architecture page-table edit and the
  /// MemoryTranslationRevocation composition; this call surface never emits
  /// ISA instructions. Returning false leaves metadata and backing ownership
  /// unchanged. The default below is correct only for compositions such as
  /// the hosted harness where no guest translations are ever published.
  func revokeCallerTranslations(base: UInt64, size: UInt64) -> Bool
  /// Draw 64 bits from the kernel's random generator for the placement of
  /// one mapping or reservation the caller gave no address for (§13.9).
  /// nil when the composition has no generator; such a call then fails
  /// instead of being placed predictably.
  func drawPlacementEntropy() -> UInt64?
  /// The serialized memory composition state. Class-bound contexts mutate
  /// the composition in place through this property; the value itself is
  /// noncopyable fixed-composition state, never a copied snapshot.
  var memory: MemoryComposition { get set }
}

extension MemoryCallContext {
  public func drawPlacementEntropy() -> UInt64? { nil }

  public func revokeCallerTranslations(base: UInt64, size: UInt64) -> Bool {
    validExtent(base, length: size) && alignedTo(base, alignment: UInt64(memory.objects.pageSize))
      && alignedTo(size, alignment: UInt64(memory.objects.pageSize))
  }

  public func resizeMemoryObject(_ object: MemoryObjectHandle, pages: Int) -> Bool {
    memory.resizeObject(object, pages: pages)
  }

  public func sliceMemoryObjectCopyOnWrite(
    _ object: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    memory.sliceObjectCopyOnWrite(object, offset: offset, count: count)
  }

  public func commitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    memory.commitObject(object, pageRange: pageRange)
  }

  public func readMemoryObject(
    _ object: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    memory.readObject(object, offset: offset, into: output)
  }

  public func writeMemoryObject(
    _ object: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    memory.writeObject(object, offset: offset, from: input)
  }

  public func decommitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    memory.decommitObject(object, pageRange: pageRange)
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
  private let bindings: UnsafeMutableBufferPointer<Binding>
  private let internalObjects: UnsafeMutableBufferPointer<InternalObject>
  private var bindingFreeHead = -1
  private var bindingFreeCount = 0
  private var bindingRetiredZeroHead = -1
  private var internalFreeHead = -1
  private var internalFreeCount = 0
  private var internalActiveHead = -1
  private var internalActiveCount = 0
  private var internalCleanupHead = -1

  public init(
    objects: consuming MemoryObjectSpace, bindings: UnsafeMutableBufferPointer<Binding>,
    internalObjects: UnsafeMutableBufferPointer<InternalObject>,
    backingProviders: MemoryBackingProviders? = nil
  ) {
    for i in bindings.indices {
      bindings[i] = Binding()
      bindings[i].freeNext = i + 1 == bindings.count ? -1 : i + 1
    }
    for i in internalObjects.indices {
      internalObjects[i] = InternalObject()
      internalObjects[i].freeNext = i + 1 == internalObjects.count ? -1 : i + 1
    }
    self.objects = objects
    self.backingProviders = backingProviders
    self.bindings = bindings
    self.internalObjects = internalObjects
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
    forKoid koid: UInt64, probes: UnsafeMutablePointer<Int>? = nil
  ) -> Int? {
    guard koid != 0, let bucket = bindingKoidBucket(koid) else { return nil }
    var cursor = bindings[bucket].koidBucketHead
    var seen = 0
    while cursor >= 0, seen < bindings.count {
      seen += 1
      probes?.pointee += 1
      if bindings[cursor].koid == koid { return cursor }
      cursor = bindings[cursor].koidNext
    }
    return nil
  }

  private func bindingSlot(
    forObject object: MemoryObjectHandle, probes: UnsafeMutablePointer<Int>? = nil
  ) -> Int? {
    guard let bucket = bindingObjectBucket(object) else { return nil }
    var cursor = bindings[bucket].objectBucketHead
    var seen = 0
    while cursor >= 0, seen < bindings.count {
      seen += 1
      probes?.pointee += 1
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
  fileprivate mutating func reserveBinding(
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

  fileprivate func attachReservedObject(_ slot: Int, object: MemoryObjectHandle) {
    bindings[slot].object = object
  }

  fileprivate mutating func cancelEmptyReservation(_ slot: Int) {
    guard bindings.indices.contains(slot), bindings[slot].reserved,
      bindings[slot].koid == 0, !bindings[slot].retired
    else { return }
    freeBindingSlot(slot)
  }

  fileprivate func publishBinding(_ slot: Int, koid: UInt64) -> Bool {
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

  fileprivate mutating func abandonBinding(_ slot: Int) {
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
  public func writeMemoryInfo(_ koid: UInt64, into output: UnsafeMutableBufferPointer<UInt8>)
    -> Bool
  {
    guard output.count == 48, let slot = binding(forKoid: koid), let object = object(forKoid: koid),
      let info = objects.info(object),
      let committed = objects.committedBytes(object, pageRange: 0..<info.pages)
    else { return false }
    for i in output.indices { output[i] = 0 }
    func put32(_ value: UInt32, _ at: Int) {
      for i in 0..<4 { output[at + i] = UInt8((value >> UInt32(8 * i)) & 0xff) }
    }
    func put64(_ value: UInt64, _ at: Int) {
      for i in 0..<8 { output[at + i] = UInt8((value >> UInt64(8 * i)) & 0xff) }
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
    forObject object: MemoryObjectHandle, probes: UnsafeMutablePointer<Int>? = nil
  ) -> Int? {
    guard let bucket = internalObjectBucket(object) else { return nil }
    var cursor = internalObjects[bucket].objectBucketHead
    var seen = 0
    while cursor >= 0, seen < internalObjects.count {
      seen += 1
      probes?.pointee += 1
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

func memoryCallError(_ code: UInt32) -> CallResult {
  CallResult(status: syscallStatus(code, 1))
}

/// Fixed copy scratch for user-memory round trips. `InlineArray` keeps the
/// storage in the caller frame; chunking bounds object-lock hold time and
/// never grows with the user copy length.
private let memoryCopyChunkBytes = 512

private func withMemoryCopyChunk<R>(
  count: Int, _ body: (UnsafeMutableRawBufferPointer) -> R
) -> R {
  var chunk = InlineArray<512, UInt8>(repeating: 0)
  return withUnsafeMutableBytes(of: &chunk) { storage in
    body(UnsafeMutableRawBufferPointer(start: storage.baseAddress, count: count))
  }
}

private func putWire32(_ output: UnsafeMutableRawBufferPointer, _ value: UInt32, _ at: Int) {
  for i in 0..<4 { output[at + i] = UInt8((value >> UInt32(8 * i)) & 0xff) }
}

private func putWire64(_ output: UnsafeMutableRawBufferPointer, _ value: UInt64, _ at: Int) {
  for i in 0..<8 { output[at + i] = UInt8((value >> UInt64(8 * i)) & 0xff) }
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
/// protect/commit/decommit/reserve/query/lock/unlock/setCachePolicy.
/// Register layouts follow the spec parameter order with buffers as
/// (address, length) pairs:
///   create:        size, options                      first = handle
///   resize:        memory, size
///   slice:         parent, offset, length, options    first = handle
///   read:          memory, offset, address, length
///   write:         memory, offset, address, length
///   map:           source, offset, length, protection, options, hint
///                                                     first = address
///   unmap:         base, length
///   protect:       base, length, protection
///   commit:        base, length
///   decommit:      base, length
///   reserve:       length, alignment, hint            first = address
///   query:         address, out, outLength
///   lock:          memory                             first = survived
///   unlock:        memory
///   setCachePolicy: memory, policy (0 write-back, 1 write-combining,
///                                  2 uncached, 3 device)
/// Subsystem 1 (Kernel) in every error status.
public struct MemorySyncCalls<C: MemoryCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.memoryCreate: return 2
    case TarwinCall.memoryResize, TarwinCall.memoryUnmap, TarwinCall.memoryCommit,
      TarwinCall.memoryDecommit:
      return 2
    case TarwinCall.memorySlice, TarwinCall.memoryRead, TarwinCall.memoryWrite: return 4
    case TarwinCall.memoryMap: return 6
    case TarwinCall.memoryProtect: return 3
    case TarwinCall.memoryReserve: return 3
    case TarwinCall.memoryQuery: return 3
    case TarwinCall.memoryLock, TarwinCall.memoryUnlock: return 1
    case TarwinCall.memorySetCachePolicy: return 2
    default: return nil
    }
  }

  public mutating func copyUserWords(
    from address: UInt64, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard let base = words.baseAddress else { return words.isEmpty }
    let output = UnsafeMutableRawBufferPointer(start: base, count: words.count * 8)
    return context.copyIn(address: address, into: output)
  }

  /// Pin the memory object of words[0] with the needed rights, run the body
  /// against its MM object identity and koid, drop the pin.
  private func withMemory(
    _ name: UInt64, need: UInt64,
    _ body: (UInt64, MemoryObjectHandle, UInt64) -> CallResult
  ) -> CallResult {
    switch context.pinCaller({ $0.pinWithinEpoch(name, kind: TarwinKind.memory, need: need) }) {
    case .invalidHandle: return memoryCallError(2)
    case .wrongType: return memoryCallError(3)
    case .accessDenied: return memoryCallError(4)
    case .found(let grant):
      let koid = grant.header.pointee.koid
      guard let object = context.memory.object(forKoid: koid) else {
        grant.drop { context.retire($0) }
        return memoryCallError(90)
      }
      let result = body(koid, object, grant.rights)
      grant.drop { context.retire($0) }
      return result
    }
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let n = argumentCount(for: number), words.count == Int(n) else {
      return memoryCallError(1)
    }
    switch number {
    case TarwinCall.memoryCreate: return create(words)
    case TarwinCall.memoryResize: return resize(words)
    case TarwinCall.memorySlice: return slice(words)
    case TarwinCall.memoryRead: return readObject(words)
    case TarwinCall.memoryWrite: return writeObject(words)
    case TarwinCall.memoryMap: return map(words)
    case TarwinCall.memoryUnmap: return unmap(words)
    case TarwinCall.memoryProtect: return protect(words)
    case TarwinCall.memoryCommit: return commit(words, commit: true)
    case TarwinCall.memoryDecommit: return commit(words, commit: false)
    case TarwinCall.memoryReserve: return reserve(words)
    case TarwinCall.memoryQuery: return query(words)
    case TarwinCall.memoryLock: return lock(words)
    case TarwinCall.memoryUnlock: return unlock(words)
    case TarwinCall.memorySetCachePolicy: return setCachePolicy(words)
    default: return memoryCallError(1)
    }
  }

  private func protection(_ bits: UInt64) -> MemoryProtection? {
    switch bits {
    case 0: return MemoryProtection.none
    case MemoryCallConstants.protectionRead: return .read
    case MemoryCallConstants.protectionRead | MemoryCallConstants.protectionWrite:
      return .readWrite
    case MemoryCallConstants.protectionRead | MemoryCallConstants.protectionExecute:
      return .readExecute
    default: return nil
    }
  }

  private func abandonUnpublishedBinding(_ slot: Int) {
    context.memory.abandonBinding(slot)
    context.memory.reclaimRetiredBindings { context.destroyMemoryObject($0) }
  }

  private func create(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let size = words[0], options = words[1]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard size != 0, size % pageSize == 0,
      options & ~(MemoryCallConstants.optionResizable | MemoryCallConstants.optionContiguous
        | MemoryCallConstants.optionDeviceShareable | MemoryCallConstants.optionDiscardable
        | MemoryCallConstants.optionNoCommit) == 0
    else { return memoryCallError(1) }
    let contiguous = options & MemoryCallConstants.optionContiguous != 0
    if contiguous && context.callerEntitlements() & TarwinEntitlement.driver == 0 { return memoryCallError(5) }
    let pages = size / pageSize
    guard pages <= UInt64(Int.max) else { return memoryCallError(1) }
    context.memory.reclaimRetiredBindings { context.destroyMemoryObject($0) }
    guard let binding = context.memory.reserveBinding(options: options) else { return memoryCallError(32) }
    guard let object = context.memory.objects.create(
      kind: contiguous ? .contiguous : .anonymous, pages: Int(pages))
    else {
      context.memory.cancelEmptyReservation(binding)
      return memoryCallError(30)
    }
    context.memory.attachReservedObject(binding, object: object)
    if options & MemoryCallConstants.optionDiscardable != 0 {
      guard context.memory.objects.markPurgeable(object, volatile: true) != nil else {
        abandonUnpublishedBinding(binding)
        return memoryCallError(90)
      }
    }
    guard let minted = context.mintMemory(rights: TarwinRights.defaultCreated | TarwinRights.map) else {
      abandonUnpublishedBinding(binding)
      return memoryCallError(32)
    }
    guard context.memory.publishBinding(binding, koid: minted.koid) else {
      let removed = context.discardMintedMemory(minted.handle)
      if removed { abandonUnpublishedBinding(binding) }
      return memoryCallError(90)
    }
    return CallResult(status: 0, first: minted.handle)
  }

  private func resize(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let size = words[1]
    return withMemory(words[0], need: TarwinRights.manage) { koid, object, _ in
      let pageSize = UInt64(self.context.memory.objects.pageSize)
      guard size % pageSize == 0, self.context.memory.resizable(koid) else {
        return memoryCallError(1)
      }
      let pages = size / pageSize
      guard pages <= UInt64(Int.max), let info = self.context.memory.objects.info(object)
      else { return memoryCallError(1) }
      let oldBytes = UInt64(info.pages) * pageSize
      if size < oldBytes {
        let busy = self.context.objectRangeIsMapped(object, offset: size, length: oldBytes - size)
        guard !busy, !self.context.memory.objects.sharedSliceBlocksResize(object, pages: Int(pages))
        else { return memoryCallError(22) }
      }
      return self.context.resizeMemoryObject(object, pages: Int(pages))
        ? CallResult(status: 0) : memoryCallError(30)
    }
  }

  private func slice(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let offset = words[1], length = words[2], options = words[3]
    guard options == 0 || options == 1 else { return memoryCallError(1) }
    return withMemory(words[0], need: TarwinRights.duplicate) { parentKoid, parent, parentRights in
      let pageSize = UInt64(self.context.memory.objects.pageSize)
      guard length != 0, offset % pageSize == 0, length % pageSize == 0,
        offset <= UInt64(Int.max), length <= UInt64(Int.max)
      else { return memoryCallError(1) }
      guard let info = self.context.memory.objects.info(parent),
        offset <= UInt64(info.pages) * pageSize,
        length <= UInt64(info.pages) * pageSize - offset
      else { return memoryCallError(6) }
      self.context.memory.reclaimRetiredBindings { self.context.destroyMemoryObject($0) }
      var inheritedOptions = (self.context.memory.options(forKoid: parentKoid) ?? 0)
        & (MemoryCallConstants.optionDeviceShareable | MemoryCallConstants.optionNoCommit)
      if options == 0 {
        inheritedOptions |= (self.context.memory.options(forKoid: parentKoid) ?? 0)
          & MemoryCallConstants.optionContiguous
      }
      guard let binding = self.context.memory.reserveBinding(
        options: inheritedOptions, parentKoid: parentKoid)
      else { return memoryCallError(32) }
      let child = options == 0
        ? self.context.memory.objects.sliceShared(
          parent, offset: Int(offset / pageSize), count: Int(length / pageSize))
        : self.context.sliceMemoryObjectCopyOnWrite(
          parent, offset: Int(offset / pageSize), count: Int(length / pageSize))
      guard let child else {
        self.context.memory.cancelEmptyReservation(binding)
        return memoryCallError(30)
      }
      self.context.memory.attachReservedObject(binding, object: child)
      let sliceRights = parentRights & (TarwinRights.defaultCreated | TarwinRights.map)
      guard let minted = self.context.mintMemory(rights: sliceRights)
      else {
        self.abandonUnpublishedBinding(binding)
        return memoryCallError(32)
      }
      guard self.context.memory.publishBinding(binding, koid: minted.koid) else {
        let removed = self.context.discardMintedMemory(minted.handle)
        if removed { self.abandonUnpublishedBinding(binding) }
        return memoryCallError(90)
      }
      return CallResult(status: 0, first: minted.handle)
    }
  }

  private func readObject(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    readWrite(words, need: TarwinRights.read, isWrite: false)
  }

  private func writeObject(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    readWrite(words, need: TarwinRights.write, isWrite: true)
  }

  private func readWrite(
    _ words: UnsafeBufferPointer<UInt64>, need: UInt64, isWrite: Bool
  ) -> CallResult {
    let offset = words[1], address = words[2], length = words[3]
    guard offset <= UInt64(Int.max), length <= UInt64(Int.max),
      offset <= UInt64(Int.max) - length
    else { return memoryCallError(6) }
    guard length == 0 || address <= UInt64.max - (length - 1) else { return memoryCallError(1) }
    return withMemory(words[0], need: need) { _, object, _ in
      guard self.extentContains(object, offset: offset, length: length) else {
        return memoryCallError(6)
      }
      if isWrite && length != 0 {
        let pageSize = UInt64(self.context.memory.objects.pageSize)
        let first = Int(offset / pageSize)
        let last = Int((offset + length - 1) / pageSize)
        guard self.context.memory.objects.permitsWriting(object, pageRange: first..<(last + 1))
        else { return memoryCallError(4) }
      }
      var copied: UInt64 = 0
      while copied < length {
        let count = Int(min(length - copied, UInt64(memoryCopyChunkBytes)))
        let objectOffset = Int(offset + copied)
        let userAddress = address + copied
        if isWrite {
          let failure = withMemoryCopyChunk(count: count) { chunk -> UInt32 in
            guard self.context.copyIn(address: userAddress, into: chunk) else { return 1 }
            guard self.context.writeMemoryObject(
              object, offset: objectOffset, from: UnsafeRawBufferPointer(chunk))
            else { return 10 }
            return 0
          }
          guard failure == 0 else { return memoryCallError(failure) }
        } else {
          let failure = withMemoryCopyChunk(count: count) { chunk -> UInt32 in
            guard self.context.readMemoryObject(object, offset: objectOffset, into: chunk)
            else { return 10 }
            guard self.context.copyOut(
              address: userAddress, from: UnsafeRawBufferPointer(chunk))
            else { return 1 }
            return 0
          }
          guard failure == 0 else { return memoryCallError(failure) }
        }
        copied += UInt64(count)
      }
      return CallResult(status: 0)
    }
  }

  /// Resolve and use a Memory.map source. A Memory grant stays pinned for the
  /// whole memory body, exactly like every other memory call, so close cannot
  /// retire the kernel object while composition is deriving or mapping its MM
  /// object. A File pin is needed only across acquisition: the backing itself
  /// is the retained storage snapshot and is independent of handle close.
  private func withMapSource(
    _ name: UInt64, need: UInt64,
    memoryBody: (UInt64, MemoryObjectHandle, UInt64) -> CallResult,
    fileBody: (UInt64, MemoryFileBacking, UInt64) -> CallResult
  ) -> CallResult {
    switch context.pinCaller({ $0.pinWithinEpoch(name, kind: TarwinKind.memory, need: need) }) {
    case .invalidHandle: return memoryCallError(2)
    case .accessDenied: return memoryCallError(4)
    case .found(let grant):
      let koid = grant.header.pointee.koid
      guard let object = context.memory.object(forKoid: koid) else {
        grant.drop { context.retire($0) }
        return memoryCallError(90)
      }
      let result = memoryBody(koid, object, grant.rights)
      grant.drop { context.retire($0) }
      return result
    case .wrongType:
      switch context.pinCaller({ $0.pinWithinEpoch(name, kind: TarwinKind.file, need: need) }) {
      case .invalidHandle: return memoryCallError(2)
      case .wrongType: return memoryCallError(3)
      case .accessDenied: return memoryCallError(4)
      case .found(let grant):
        let fileKoid = grant.header.pointee.koid
        let fileRights = grant.rights
        guard let backing = context.acquireFileBacking(grant.header) else {
          grant.drop { context.retire($0) }
          return memoryCallError(90)
        }
        grant.drop { context.retire($0) }
        return fileBody(fileKoid, backing, fileRights)
      }
    }
  }

  private func cleanupInternalObjects() {
    var madeProgress = true
    while madeProgress {
      madeProgress = false
      context.memory.forEachInternalCleanupCandidate { object, backing in
        guard context.destroyMemoryObject(object) else { return }
        if let backing { context.releaseFileBacking(backing) }
        context.memory.clearInternalObject(object)
        madeProgress = true
      }
    }
    context.memory.reclaimRetiredBindings { context.destroyMemoryObject($0) }
  }

  /// Discard an object created for a map that never completed. The backing is
  /// released only after destruction succeeds. If destruction fails, keep a
  /// zero-byte internal record so later serialized cleanup retries instead of
  /// losing the only owner of compressed, swap or pager references.
  private func discardNewMapObject(
    _ object: MemoryObjectHandle, backing: MemoryFileBacking?, queryKoid: UInt64 = 0
  ) {
    guard context.destroyMemoryObject(object) else {
      _ = context.memory.addInternalObject(
        object, backing: backing, queryKoid: queryKoid, mappedBytes: 0)
      return
    }
    if let backing { context.releaseFileBacking(backing) }
  }

  private func extentContains(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    guard let info = context.memory.objects.info(object) else { return false }
    let pageSize = UInt64(context.memory.objects.pageSize)
    let bytes = UInt64(info.pages) * pageSize
    return offset <= bytes && length <= bytes - offset
  }

  private func objectAllowsProtection(
    _ object: MemoryObjectHandle, offset: UInt64, length: UInt64, protection: MemoryProtection
  ) -> Bool? {
    guard let info = context.memory.objects.info(object) else { return nil }
    switch protection {
    case .none, .read: return true
    case .readWrite:
      let pageSize = UInt64(context.memory.objects.pageSize)
      return context.memory.objects.permitsWriting(
        object, pageRange: Int(offset / pageSize)..<Int((offset + length) / pageSize))
    case .readExecute: return info.kind == .code && info.sealed
    }
  }

  private func placeMapping(
    object: MemoryObjectHandle, objectOffset: UInt64, length: UInt64,
    protection: MemoryProtection, readRight: Bool, writeRight: Bool, executeRight: Bool,
    fixed: UInt64?, dynamicBase: UInt64,
    guardBelow: UInt64, guardAbove: UInt64, options: UInt32
  ) -> UInt64? {
    context.withCallerSpace {
      $0.map(
        space: self.context.memory.objects, object: object, objectOffset: objectOffset,
        size: length, fixedBase: fixed, dynamicBase: dynamicBase, protection: protection,
        writeRight: writeRight, executeRight: executeRight, readRight: readRight,
        guardBefore: guardBelow, guardAfter: guardAbove, options: options)
    }
  }

  private func dynamicMappingBase(
    fixed: UInt64?, hint: UInt64, length: UInt64, guardBelow: UInt64, guardAbove: UInt64
  ) -> UInt64? {
    if fixed != nil { return 0 }
    return placeDynamically(hint: hint) { space, floor, ceiling in
      space.firstFit(
        size: length, floor: floor, guardBefore: guardBelow, guardAfter: guardAbove,
        ceiling: ceiling)
    }
  }

  /// Where a mapping or reservation without a fixed address goes (§13.9,
  /// MM-191). A caller that names an address gets the first gap at or above
  /// it. A caller that names none (`hint` 0) gets the first gap at or above
  /// a point the kernel draws in the ordinary mapping region with the
  /// entropy of stacks and heap spans, and, when nothing is free from there
  /// to the end of the region, the first gap of the region. A drawn
  /// placement never leaves that region; `fit` takes the lowest address and
  /// the end it may reach.
  private func placeDynamically(
    hint: UInt64, fit: (borrowing UserAddressSpace, UInt64, UInt64) -> UInt64?
  ) -> UInt64? {
    if hint != 0 { return context.withCallerSpace { fit($0, hint, .max) } }
    guard let draw = context.drawPlacementEntropy(),
      let slide = randomSlide(
        requiredRandomEntropy(.heapSpan), pageSize: UInt64(context.memory.objects.pageSize),
        random: draw)
    else { return nil }
    return context.withCallerSpace { space in
      fit(space, ordinaryMappingRegionBase + slide, ordinaryMappingRegionEnd)
        ?? fit(space, ordinaryMappingRegionBase, ordinaryMappingRegionEnd)
    }
  }

  /// Roll back the exact fresh mapping when internal bookkeeping cannot be
  /// published. The range cannot overlap another record: placement required it
  /// to be empty apart from guard metadata.
  private func rollbackMapping(base: UInt64, length: UInt64) {
    _ = context.withCallerSpace { $0.unmapRange(base: base, size: length) }
  }

  private func mapInternalObject(
    _ object: MemoryObjectHandle, backing: MemoryFileBacking?, queryKoid: UInt64,
    objectOffset: UInt64,
    length: UInt64, protection: MemoryProtection, readRight: Bool, writeRight: Bool, executeRight: Bool,
    fixed: UInt64?,
    dynamicBase: UInt64, guardBelow: UInt64, guardAbove: UInt64, options: UInt32,
    noCommit: Bool = false
  ) -> CallResult {
    guard let allowed = objectAllowsProtection(
      object, offset: objectOffset, length: length, protection: protection)
    else {
      discardNewMapObject(object, backing: backing, queryKoid: queryKoid)
      return memoryCallError(90)
    }
    guard allowed else {
      discardNewMapObject(object, backing: backing, queryKoid: queryKoid)
      return memoryCallError(4)
    }
    guard let base = placeMapping(
      object: object, objectOffset: objectOffset, length: length, protection: protection, readRight: readRight,
      writeRight: writeRight, executeRight: executeRight, fixed: fixed,
      dynamicBase: dynamicBase, guardBelow: guardBelow, guardAbove: guardAbove, options: options)
    else {
      discardNewMapObject(object, backing: backing, queryKoid: queryKoid)
      return memoryCallError(fixed != nil ? 21 : 30)
    }
    guard context.memory.addInternalObject(
      object, backing: backing, queryKoid: queryKoid, mappedBytes: length, noCommit: noCommit)
    else {
      rollbackMapping(base: base, length: length)
      discardNewMapObject(object, backing: backing, queryKoid: queryKoid)
      return memoryCallError(90)
    }
    return CallResult(status: 0, first: base)
  }

  private func map(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let offset = words[1], length = words[2], protectionBits = words[3],
      options = words[4], hint = words[5]
    // Write|Execute requires the JIT entitlement; the entitlement does not
    // exist in the kernel table and the mechanism layer never expresses a
    // writable-executable leaf, so the combination is never satisfiable.
    if protectionBits & MemoryCallConstants.protectionWrite != 0
      && protectionBits & MemoryCallConstants.protectionExecute != 0
    {
      return memoryCallError(5)
    }
    guard let protection = protection(protectionBits) else { return memoryCallError(1) }
    guard options & ~(MemoryCallConstants.mapFixed | MemoryCallConstants.mapPrivate
      | MemoryCallConstants.mapGuardBelow | MemoryCallConstants.mapGuardAbove
      | MemoryCallConstants.mapHugePages) == 0
    else { return memoryCallError(1) }
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, length % pageSize == 0, offset % pageSize == 0 else {
      return memoryCallError(1)
    }
    var need: UInt64 = TarwinRights.map
    if protectionBits & MemoryCallConstants.protectionRead != 0 { need |= TarwinRights.read }
    if protectionBits & MemoryCallConstants.protectionWrite != 0
      && options & MemoryCallConstants.mapPrivate == 0
    {
      need |= TarwinRights.write
    }
    if protectionBits & MemoryCallConstants.protectionExecute != 0 { need |= TarwinRights.execute }
    cleanupInternalObjects()
    let isPrivate = options & MemoryCallConstants.mapPrivate != 0
    let guardBelow = options & MemoryCallConstants.mapGuardBelow != 0 ? pageSize : 0
    let guardAbove = options & MemoryCallConstants.mapGuardAbove != 0 ? pageSize : 0
    let fixed = options & MemoryCallConstants.mapFixed != 0 ? hint : nil
    return withMapSource(words[0], need: need, memoryBody: { koid, object, rights in
      let readRight = rights & TarwinRights.read != 0
      let writeRight = isPrivate || rights & TarwinRights.write != 0
      let executeRight = rights & TarwinRights.execute != 0
      guard extentContains(object, offset: offset, length: length) else {
        return memoryCallError(6)
      }
      if !isPrivate {
        guard let allowed = objectAllowsProtection(
          object, offset: offset, length: length, protection: protection)
        else {
          return memoryCallError(90)
        }
        guard allowed else { return memoryCallError(4) }
      }
      guard let dynamicBase = dynamicMappingBase(
        fixed: fixed, hint: hint, length: length, guardBelow: guardBelow, guardAbove: guardAbove)
      else { return memoryCallError(30) }
      if !isPrivate {
        guard let base = placeMapping(
          object: object, objectOffset: offset, length: length, protection: protection, readRight: readRight,
          writeRight: writeRight, executeRight: executeRight, fixed: fixed,
          dynamicBase: dynamicBase,
          guardBelow: guardBelow, guardAbove: guardAbove, options: UInt32(options))
        else { return memoryCallError(fixed != nil ? 21 : 30) }
        context.memory.noteMapped(koid, bytes: length)
        return CallResult(status: 0, first: base)
      }
      // A private view is an internally owned copy-on-write clone. Cloning
      // the whole object keeps objectOffset meaning exact for faults and
      // Memory.query; entries share frames copy-on-write rather than copying
      // their contents eagerly.
      guard context.memory.hasInternalObjectSlot(),
        let clone = context.cloneMemoryObject(object)
      else { return memoryCallError(30) }
      let result = mapInternalObject(
        clone, backing: nil, queryKoid: koid, objectOffset: offset, length: length,
        protection: protection, readRight: readRight, writeRight: writeRight,
        executeRight: executeRight, fixed: fixed, dynamicBase: dynamicBase,
        guardBelow: guardBelow, guardAbove: guardAbove, options: UInt32(options),
        noCommit: context.memory.noCommit(koid))
      if result.status == 0 { context.memory.notePrivateMapping(koid) }
      return result
    }, fileBody: { fileKoid, backing, rights in
      let readRight = rights & TarwinRights.read != 0
      let writeRight = isPrivate || rights & TarwinRights.write != 0
      let executeRight = rights & TarwinRights.execute != 0
      guard backing.size <= UInt64.max - (pageSize - 1) else {
        context.releaseFileBacking(backing)
        return memoryCallError(6)
      }
      let pages = backing.size / pageSize + (backing.size % pageSize == 0 ? 0 : 1)
      guard pages <= UInt64(Int.max) else {
        context.releaseFileBacking(backing)
        return memoryCallError(6)
      }
      let objectBytes = pages * pageSize
      guard offset <= objectBytes, length <= objectBytes - offset else {
        context.releaseFileBacking(backing)
        return memoryCallError(6)
      }
      guard let dynamicBase = dynamicMappingBase(
        fixed: fixed, hint: hint, length: length, guardBelow: guardBelow, guardAbove: guardAbove)
      else {
        context.releaseFileBacking(backing)
        return memoryCallError(30)
      }
      guard context.memory.hasInternalObjectSlots(isPrivate ? 2 : 1) else {
        context.releaseFileBacking(backing)
        return memoryCallError(30)
      }
      guard let fileObject = context.memory.objects.create(
        kind: .file, pages: Int(pages), fileObject: backing.object, fileSize: backing.size)
      else {
        context.releaseFileBacking(backing)
        return memoryCallError(30)
      }
      let mappedObject: MemoryObjectHandle
      if isPrivate {
        // File clone windows must cover the whole object because pager holes
        // carry object-relative offsets and no file base. The syscall offset
        // remains the mapping offset, so the clone is exact for any window.
        guard let clone = context.cloneMemoryObject(fileObject) else {
          discardNewMapObject(fileObject, backing: backing, queryKoid: fileKoid)
          return memoryCallError(30)
        }
        guard context.destroyMemoryObject(fileObject) else {
          // Both objects can still name the same file backing. Keep the
          // acquisition with the parent until the clone is destroyed too.
          guard context.memory.addInternalObject(
            fileObject, backing: backing, queryKoid: fileKoid, mappedBytes: 0, cleanupAfter: clone),
            context.memory.addInternalObject(
              clone, backing: nil, queryKoid: fileKoid, mappedBytes: 0)
          else { return memoryCallError(90) }
          cleanupInternalObjects()
          return memoryCallError(90)
        }
        mappedObject = clone
      } else {
        mappedObject = fileObject
      }
      return mapInternalObject(
        mappedObject, backing: backing, queryKoid: fileKoid, objectOffset: offset,
        length: length,
        protection: protection, readRight: readRight, writeRight: writeRight, executeRight: executeRight,
        fixed: fixed,
        dynamicBase: dynamicBase, guardBelow: guardBelow, guardAbove: guardAbove, options: UInt32(options))
    })
  }

  private func unmap(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let base = words[0], length = words[1]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, base % pageSize == 0, length % pageSize == 0,
      base <= UInt64.max - length
    else { return memoryCallError(1) }
    // Translations are revoked before metadata changes. The address space
    // reports each removed fragment as it publishes the successful unmap, so
    // ownership accounting stays exact without a heap-allocated prewalk list.
    guard context.revokeCallerTranslations(base: base, size: length) else {
      return memoryCallError(30)
    }
    let unmapped = context.withCallerSpace {
      $0.unmapAndReleaseRange(base: base, size: length) { object, removed in
        if self.context.memory.isInternalObject(object) {
          self.context.memory.noteInternalUnmapped(object, bytes: removed)
        } else if let koid = self.context.memory.koid(forObject: object) {
          self.context.memory.noteUnmapped(koid, bytes: removed)
        }
      }
    }
    guard unmapped else { return memoryCallError(1) }
    cleanupInternalObjects()
    return CallResult(status: 0)
  }

  private func protect(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let base = words[0], length = words[1], protectionBits = words[2]
    if protectionBits & MemoryCallConstants.protectionWrite != 0
      && protectionBits & MemoryCallConstants.protectionExecute != 0
    {
      return memoryCallError(5)
    }
    guard let protection = protection(protectionBits) else { return memoryCallError(1) }
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, base % pageSize == 0, length % pageSize == 0 else {
      return memoryCallError(1)
    }
    // The right check of map applies per underlying mapping record. Handles
    // are not re-resolved here because protect names an address range, not a
    // handle; map stores the effective write/execute authority it validated.
    guard base <= UInt64.max - length else { return memoryCallError(1) }
    let end = base + length
    var failure: UInt32 = 0
    context.withCallerSpace { space in
      var cursor = base
      while cursor < end && failure == 0 {
        guard let info = space.queryMapping(cursor) else {
          failure = 20
          return
        }
        if (protection != .none && !info.readRight)
          || (protection == .readWrite && !info.writeRight)
          || (protection == .readExecute && !info.executeRight)
        {
          failure = 4
          return
        }
        let overlapEnd = min(end, info.base + info.size)
        let offset = info.objectOffset + cursor - info.base
        guard let allowed = self.objectAllowsProtection(
          info.object, offset: offset, length: overlapEnd - cursor, protection: protection)
        else {
          failure = 90
          return
        }
        guard allowed else {
          failure = 4
          return
        }
        cursor = overlapEnd
      }
    }
    if failure != 0 { return memoryCallError(failure) }
    guard context.revokeCallerTranslations(base: base, size: length) else {
      return memoryCallError(30)
    }
    let changed = context.withCallerSpace {
      $0.protectRange(
        base: base, size: length, protection: protection,
        space: self.context.memory.objects)
    }
    return changed ? CallResult(status: 0) : memoryCallError(30)
  }

  private func commit(_ words: UnsafeBufferPointer<UInt64>, commit: Bool) -> CallResult {
    let base = words[0], length = words[1]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, base % pageSize == 0, length % pageSize == 0,
      base <= UInt64.max - length
    else {
      return memoryCallError(1)
    }
    // Validate the complete range before any backing is changed. Resource
    // failures during the subsequent walk can still leave earlier work done.
    var failure: UInt32 = 0
    let end = base + length
    context.withCallerSpace { space in
      var cursor = base
      while cursor < end && failure == 0 {
        guard let info = space.queryMapping(cursor) else {
          failure = 20
          return
        }
        let overlapEnd = min(end, info.base + info.size)
        let firstPage = Int((cursor - info.base + info.objectOffset) / pageSize)
        let lastPage = Int((overlapEnd - info.base + info.objectOffset) / pageSize)
        let object = info.object
        if !commit && !info.writeRight {
          failure = 4
          return
        }
        if commit && self.context.memory.forbidsCommit(object) {
          failure = 23
          return
        }
        guard self.context.memory.objects.info(object) != nil else {
          failure = 90
          return
        }
        if !commit {
          guard self.context.memory.objects.permitsWriting(object, pageRange: firstPage..<lastPage)
          else {
            failure = 4
            return
          }
        }
        cursor = overlapEnd
      }
    }
    if failure != 0 { return memoryCallError(failure) }
    if !commit {
      guard context.revokeCallerTranslations(base: base, size: length) else {
        return memoryCallError(30)
      }
    }
    context.withCallerSpace { space in
      var cursor = base
      while cursor < end && failure == 0 {
        guard let info = space.queryMapping(cursor) else {
          failure = 90
          return
        }
        let overlapEnd = min(end, info.base + info.size)
        let firstPage = Int((cursor - info.base + info.objectOffset) / pageSize)
        let lastPage = Int((overlapEnd - info.base + info.objectOffset) / pageSize)
        let object = info.object
        let ok: Bool
        if commit {
          ok = self.context.commitMemoryObject(object, pageRange: firstPage..<lastPage)
        } else {
          ok = self.context.decommitMemoryObject(object, pageRange: firstPage..<lastPage)
        }
        if !ok { failure = commit ? 30 : 10 }
        cursor = overlapEnd
      }
    }
    return failure == 0 ? CallResult(status: 0) : memoryCallError(failure)
  }

  private func reserve(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let length = words[0], alignment = words[1], hint = words[2]
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, length % pageSize == 0, alignment != 0,
      alignment % pageSize == 0, alignment & (alignment - 1) == 0
    else { return memoryCallError(1) }
    guard hint <= UInt64.max - (alignment - 1) else { return memoryCallError(1) }
    guard let fit = placeDynamically(hint: hint, fit: { space, start, ceiling in
      let remainder = start % alignment
      let floor = remainder == 0 ? start : start + (alignment - remainder)
      return space.firstFit(size: length, floor: floor, alignment: alignment, ceiling: ceiling)
    })
    else { return memoryCallError(30) }
    let reserved = context.withCallerSpace { $0.reserve(base: fit, size: length) }
    guard reserved else { return memoryCallError(30) }
    return CallResult(status: 0, first: fit)
  }

  private func query(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let address = words[0], out = words[1], outLength = words[2]
    guard outLength >= 56 else { return CallResult(status: syscallStatus(7, 1), detail: 56) }
    guard out <= UInt64.max - 55 else { return memoryCallError(1) }
    var wire = InlineArray<56, UInt8>(repeating: 0)
    let outcome = withUnsafeMutableBytes(of: &wire) { storage -> UInt32 in
      guard let base = storage.baseAddress else { return 90 }
      let output = UnsafeMutableRawBufferPointer(start: base, count: 56)
      let found = context.withCallerSpace { space -> Bool in
        if let info = space.queryMapping(address) {
          putWire64(output, info.base, 0)
          putWire64(output, info.size, 8)
          let protectionBits: UInt32
          switch info.protection {
          case .none: protectionBits = 0
          case .read: protectionBits = 1
          case .readWrite: protectionBits = 3
          case .readExecute: protectionBits = 5
          }
          putWire32(output, protectionBits, 16)
          putWire32(output, info.options, 20)
          putWire64(output, self.context.memory.queryKoid(forObject: info.object) ?? 0, 24)
          putWire64(output, info.objectOffset, 32)
          let firstPage = Int(info.objectOffset / UInt64(self.context.memory.objects.pageSize))
          let lastPage = Int((info.objectOffset + info.size) / UInt64(self.context.memory.objects.pageSize))
          putWire64(
            output,
            self.context.memory.objects.committedBytes(info.object, pageRange: firstPage..<lastPage) ?? 0,
            40)
          return true
        }
        if let reservation = space.queryReservation(address) {
          putWire64(output, reservation.base, 0)
          putWire64(output, reservation.size, 8)
          return true
        }
        return false
      }
      guard found else { return 20 }
      guard context.copyOut(address: out, from: UnsafeRawBufferPointer(output)) else { return 1 }
      return 0
    }
    guard outcome == 0 else { return memoryCallError(outcome) }
    return CallResult(status: 0)
  }

  private func lock(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    withMemory(words[0], need: TarwinRights.manage) { koid, object, _ in
      guard self.context.memory.discardable(koid) else { return memoryCallError(23) }
      guard let survived = self.context.memory.objects.markPurgeable(object, volatile: false)
      else { return memoryCallError(23) }
      return CallResult(status: 0, first: survived ? 1 : 0)
    }
  }

  private func unlock(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    withMemory(words[0], need: TarwinRights.manage) { koid, object, _ in
      guard self.context.memory.discardable(koid) else { return memoryCallError(23) }
      guard let marked = self.context.memory.objects.markPurgeable(object, volatile: true)
      else { return memoryCallError(23) }
      return marked ? CallResult(status: 0) : memoryCallError(90)
    }
  }

  private func setCachePolicy(_ words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let policy = words[1]
    guard policy <= 3 else { return memoryCallError(1) }
    if context.callerEntitlements() & TarwinEntitlement.driver == 0 { return memoryCallError(5) }
    return withMemory(words[0], need: TarwinRights.manage) { koid, object, _ in
      // Unmapping does not undo the first publication of the object.
      guard !self.context.memory.hasEverBeenMapped(koid) else { return memoryCallError(22) }
      guard policy < 2 || self.context.memory.objects.isDeviceMemory(object)
      else { return memoryCallError(23) }
      let cachePolicy: MemoryCachePolicy
      switch policy {
      case 0: cachePolicy = .writeBack
      case 1: cachePolicy = .writeCombining
      case 2: cachePolicy = .uncached
      default: cachePolicy = .device
      }
      return self.context.memory.objects.setCachePolicy(object, policy: cachePolicy)
        ? CallResult(status: 0) : memoryCallError(23)
    }
  }
}
