import KCore
import TarwinABI
import TarwinObject
import TarwinSyscall
import TarwinMM


/// Composition context for the synchronous memory call surface (LibTessera
/// §6.3, all synchronous). The kernel supplies handle-table access, caller
/// entitlements, fault-recoverable user-memory copies (§10.3 — never a
/// directly constructed pointer), object minting and the caller's address
/// space. Everything runs inside the memory composition's serialization;
/// nothing here locks.
/// A conformer is a class or a value that reaches its state through pinned
/// storage: no requirement is mutating, and `memory` is written through a
/// nonmutating accessor, so a kernel that allocates nothing can conform with
/// a structure of pointers (decision MM-221).
public protocol MemoryCallContext {
  /// Hold the caller's handle read epoch and pin within it.
  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult
  /// The caller's effective entitlement bits (TarwinEntitlement.effective).
  func callerEntitlements() -> UInt64
  /// Copy bytes in from user memory into caller-owned kernel storage; false
  /// on fault. The fixed destination is the complete requested extent. Where
  /// the caller's process has active user memory tagging, implementations
  /// validate every touched granule's logical allocation tag before moving
  /// the first byte of this copy, so a mismatch has the same all-or-nothing
  /// boundary as a memory fault.
  func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool
  /// Copy bytes out to user memory from caller-owned kernel storage; false on
  /// fault. Active user memory tagging validates destination granules with
  /// write permission before the first byte is stored.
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
  /// Revoke only the stated authority in the caller's published
  /// translations. Compositions that publish no translations need no extra
  /// conformance: the default below validates the extent exactly as the
  /// all-access entry does. Implementations with live tables override it so
  /// a protection change does not fault read-only access it never withdrew.
  func revokeCallerTranslations(
    base: UInt64, size: UInt64, revocation: TranslationRevocation
  ) -> Bool
  /// Take the stated authority off every published translation of the
  /// frames behind this page-aligned object range, in every address space
  /// and through every object that shares those frames (the object and its
  /// shared slices), and complete the TLB shootdown before returning. The
  /// all-access form is the cache-policy mutation edge: caching attributes
  /// of one physical frame may never be mixed, so even a read-only consumer
  /// of the old attribute is withdrawn before the object's policy changes.
  /// False leaves backing ownership unchanged; translations already revoked
  /// stay revoked and may be restored only by later faults. The default
  /// below is correct only where no translations are published, as for
  /// `revokeCallerTranslations`.
  func revokeTranslations(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle,
    offset: UInt64, length: UInt64
  ) -> Bool
  /// Take the write permission off every published translation of the
  /// frames behind this page-aligned object range. It runs before a
  /// copy-on-write snapshot of the range is taken: the snapshot shares the
  /// frames, so a translation that stayed writable would let its owner
  /// change the snapshot without the write fault that copies.
  func revokeWritableTranslations(
    of object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool
  /// Draw 64 bits from the kernel's random generator for the placement of
  /// one mapping or reservation the caller gave no address for (§13.9).
  /// nil when the composition has no generator; such a call then fails
  /// instead of being placed predictably.
  func drawPlacementEntropy() -> UInt64?
  /// The validated firmware memory node in which backing first touched by
  /// the thread executing this context should be allocated, or nil when the
  /// machine cannot name the executing processor or no topology is installed.
  /// This is point-in-time placement evidence for one serialized backing
  /// operation, never a durable process or object attribute: migration after
  /// allocation is ordinary NUMA motion, and an operation that retries after
  /// sleeping asks again. The synchronous Memory provider installs this hint
  /// for exactly one decoded call, and the kernel-assisted commit entry does
  /// the same. Channel page capture runs outside those call scopes but still
  /// materializes backing for the sending or receiving thread, so the call
  /// layer reads the same hint here rather than only at the system-call
  /// boundary.
  func firstTouchMemoryNode() -> Int?
  /// The serialized memory composition state. Class-bound contexts mutate
  /// the composition in place through this property; the value itself is
  /// noncopyable fixed-composition state, never a copied snapshot.
  var memory: MemoryComposition { get nonmutating set }
  /// `bytes` of `object` from byte `offset` are about to be mapped into
  /// the caller's address space: a Memory object mapped shared, or the
  /// object a private or file mapping owns. A composition with more than
  /// one address space records here which spaces map an object, so
  /// `objectRangeIsMapped` and the revocation of an object's translations
  /// ask those spaces only, and what the range adds to the caller's
  /// footprint (section 13.13). The mapping is not in the address space
  /// yet. False refuses the mapping (the record is full).
  func mappingAdded(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) -> Bool
  /// `bytes` of a mapping of `object` from byte `offset` left the caller's
  /// address space, or a mapping announced with `mappingAdded` was not
  /// placed. The mapping is no longer in the address space.
  func mappingRemoved(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64)
}

extension MemoryCallContext {
  public func drawPlacementEntropy() -> UInt64? { nil }
  /// Contexts without processor or topology evidence keep the object space's
  /// deterministic unhinted fallback rather than guessing at locality.
  public func firstTouchMemoryNode() -> Int? { nil }

  /// Run one serialized memory operation with this context's first-touch
  /// node installed in the object space. The scope restores any outer hint,
  /// so a Memory call's whole-call placement evidence and a nested channel
  /// transfer operation never overwrite one another.
  public func withFirstTouchMemoryNode<R>(_ body: () -> R) -> R {
    memory.objects.withAllocationNode(firstTouchMemoryNode(), body)
  }

  public func mappingAdded(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) -> Bool { true }
  public func mappingRemoved(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) {}

  public func revokeTranslations(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle,
    offset: UInt64, length: UInt64
  ) -> Bool {
    validExtent(offset, length: length)
      && alignedTo(offset, alignment: UInt64(memory.objects.pageSize))
      && alignedTo(length, alignment: UInt64(memory.objects.pageSize))
  }

  public func revokeWritableTranslations(
    of object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool {
    revokeTranslations(.write, of: object, offset: offset, length: length)
  }

  public func revokeCallerTranslations(base: UInt64, size: UInt64) -> Bool {
    validExtent(base, length: size) && alignedTo(base, alignment: UInt64(memory.objects.pageSize))
      && alignedTo(size, alignment: UInt64(memory.objects.pageSize))
  }

  public func revokeCallerTranslations(
    base: UInt64, size: UInt64, revocation: TranslationRevocation
  ) -> Bool {
    // In a composition without published translations every scoped
    // revocation is already complete. All-access revocation keeps using the
    // original entry so existing conformers remain the compatibility path.
    if revocation == .all { return revokeCallerTranslations(base: base, size: size) }
    return validExtent(base, length: size)
      && alignedTo(base, alignment: UInt64(memory.objects.pageSize))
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

/// The number of argument words of a Memory call, or nil for a number that
/// is not one: what a provider that wraps `MemorySyncCalls` answers before
/// it has a context to make one with.
public func memoryCallArgumentCount(_ number: UInt64) -> UInt32? {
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
///                                  2 uncached, 3 device); mapped objects are
///                                  mutated only after exact all-consumer CPU
///                                  and device translation revocation
/// Subsystem 1 (Kernel) in every error status.
public struct MemorySyncCalls<C: MemoryCallContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? { memoryCallArgumentCount(number) }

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
    // A synchronous Memory call is one thread's first-touch operation even
    // when backing is materialized several layers below the decoder: object
    // writes, reads, commits and backing restoration allocate through the
    // same object space. Install the caller's firmware-node evidence for
    // exactly this serialized call. Scope restoration preserves any outer
    // kernel operation and leaves no durable process or object affinity behind.
    return context.withFirstTouchMemoryNode {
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
      // A snapshot shares the parent's frames, so the parent's writers must
      // fault from here on.
      let child = options == 0
        ? self.context.memory.objects.sliceShared(
          parent, offset: Int(offset / pageSize), count: Int(length / pageSize))
        : self.context.revokeWritableTranslations(of: parent, offset: offset, length: length)
          ? self.context.sliceMemoryObjectCopyOnWrite(
            parent, offset: Int(offset / pageSize), count: Int(length / pageSize))
          : nil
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
    if hint != 0 {
      // Appendix A.2 gives Memory mappings and reservations the ordinary
      // region alone. A hint is only the lowest byte the caller accepts: the
      // floor is the first page at or after it, clamped upward to the
      // ordinary region. A hint at or beyond its end accepts none of it.
      let pageSize = UInt64(context.memory.objects.pageSize)
      guard hint <= UInt64.max - (pageSize - 1) else { return nil }
      let pageFloor = (hint + pageSize - 1) & ~(pageSize - 1)
      guard pageFloor < ordinaryMappingRegionEnd else { return nil }
      return context.withCallerSpace {
        fit($0, max(pageFloor, ordinaryMappingRegionBase), ordinaryMappingRegionEnd)
      }
    }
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
    guard context.mappingAdded(object, offset: objectOffset, bytes: length) else {
      discardNewMapObject(object, backing: backing, queryKoid: queryKoid)
      return memoryCallError(32)
    }
    guard let base = placeMapping(
      object: object, objectOffset: objectOffset, length: length, protection: protection, readRight: readRight,
      writeRight: writeRight, executeRight: executeRight, fixed: fixed,
      dynamicBase: dynamicBase, guardBelow: guardBelow, guardAbove: guardAbove, options: options)
    else {
      context.mappingRemoved(object, offset: objectOffset, bytes: length)
      discardNewMapObject(object, backing: backing, queryKoid: queryKoid)
      return memoryCallError(fixed != nil ? 21 : 30)
    }
    guard context.memory.addInternalObject(
      object, backing: backing, queryKoid: queryKoid, mappedBytes: length, noCommit: noCommit)
    else {
      rollbackMapping(base: base, length: length)
      context.mappingRemoved(object, offset: objectOffset, bytes: length)
      discardNewMapObject(object, backing: backing, queryKoid: queryKoid)
      return memoryCallError(90)
    }
    return CallResult(status: 0, first: base)
  }

  /// Map an acquired file backing whose protection, option bits and basic
  /// byte geometry have already been validated. This is the file branch of
  /// `Memory.map` after source resolution: the acquisition is consumed on
  /// every outcome, whether it is released directly, retained by rollback
  /// cleanup, or transferred to the internal mapping record.
  private func mapValidatedFileBacking(
    backing: MemoryFileBacking, queryKoid: UInt64,
    objectOffset: UInt64, length: UInt64, protection: MemoryProtection, rights: UInt64,
    privateMapping: Bool, fixed: UInt64?, hint: UInt64,
    guardBelow: UInt64, guardAbove: UInt64, options: UInt64
  ) -> CallResult {
    let pageSize = UInt64(context.memory.objects.pageSize)
    let readRight = rights & TarwinRights.read != 0
    let writeRight = privateMapping || rights & TarwinRights.write != 0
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
    guard objectOffset <= objectBytes, length <= objectBytes - objectOffset else {
      context.releaseFileBacking(backing)
      return memoryCallError(6)
    }
    guard let dynamicBase = dynamicMappingBase(
      fixed: fixed, hint: hint, length: length, guardBelow: guardBelow, guardAbove: guardAbove)
    else {
      context.releaseFileBacking(backing)
      return memoryCallError(30)
    }
    guard context.memory.hasInternalObjectSlots(privateMapping ? 2 : 1) else {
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
    if privateMapping {
      // File clone windows must cover the whole object because pager holes
      // carry object-relative offsets and no file base. The syscall offset
      // remains the mapping offset, so the clone is exact for any window.
      guard let clone = context.cloneMemoryObject(fileObject) else {
        discardNewMapObject(fileObject, backing: backing, queryKoid: queryKoid)
        return memoryCallError(30)
      }
      guard context.destroyMemoryObject(fileObject) else {
        // Both objects can still name the same file backing. Keep the
        // acquisition with the parent until the clone is destroyed too.
        guard context.memory.addInternalObject(
          fileObject, backing: backing, queryKoid: queryKoid, mappedBytes: 0, cleanupAfter: clone),
          context.memory.addInternalObject(
            clone, backing: nil, queryKoid: queryKoid, mappedBytes: 0)
        else { return memoryCallError(90) }
        cleanupInternalObjects()
        return memoryCallError(90)
      }
      mappedObject = clone
    } else {
      mappedObject = fileObject
    }
    return mapInternalObject(
      mappedObject, backing: backing, queryKoid: queryKoid, objectOffset: objectOffset,
      length: length,
      protection: protection, readRight: readRight, writeRight: writeRight, executeRight: executeRight,
      fixed: fixed,
      dynamicBase: dynamicBase, guardBelow: guardBelow, guardAbove: guardAbove, options: UInt32(options))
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
        guard context.mappingAdded(object, offset: offset, bytes: length) else { return memoryCallError(32) }
        guard let base = placeMapping(
          object: object, objectOffset: offset, length: length, protection: protection, readRight: readRight,
          writeRight: writeRight, executeRight: executeRight, fixed: fixed,
          dynamicBase: dynamicBase,
          guardBelow: guardBelow, guardAbove: guardAbove, options: UInt32(options))
        else {
          context.mappingRemoved(object, offset: offset, bytes: length)
          return memoryCallError(fixed != nil ? 21 : 30)
        }
        context.memory.noteMapped(koid, bytes: length)
        return CallResult(status: 0, first: base)
      }
      // A private view is an internally owned copy-on-write clone. Cloning
      // the whole object keeps objectOffset meaning exact for faults and
      // Memory.query; entries share frames copy-on-write rather than copying
      // their contents eagerly.
      guard context.memory.hasInternalObjectSlot(),
        let pages = context.memory.objects.info(object)?.pages,
        context.revokeWritableTranslations(
          of: object, offset: 0, length: UInt64(pages) * UInt64(context.memory.objects.pageSize)),
        let clone = context.cloneMemoryObject(object)
      else { return memoryCallError(30) }
      return mapInternalObject(
        clone, backing: nil, queryKoid: koid, objectOffset: offset, length: length,
        protection: protection, readRight: readRight, writeRight: writeRight,
        executeRight: executeRight, fixed: fixed, dynamicBase: dynamicBase,
        guardBelow: guardBelow, guardAbove: guardAbove, options: UInt32(options),
        noCommit: context.memory.noCommit(koid))
    }, fileBody: { fileKoid, backing, rights in
      mapValidatedFileBacking(
        backing: backing, queryKoid: fileKoid, objectOffset: offset,
        length: length, protection: protection, rights: rights,
        privateMapping: isPrivate, fixed: fixed, hint: hint,
        guardBelow: guardBelow, guardAbove: guardAbove, options: options)
    })
  }

  /// Reserve `length` whole pages of the caller's address space at an
  /// address the kernel chooses, exactly as `Memory.reserve` does for a
  /// caller operation. `alignment` is the required power-of-two byte
  /// alignment, itself a nonzero multiple of the architecture page size. A
  /// nonzero `hint` is the lowest byte the operation accepts; a zero hint
  /// uses the entropy-backed ordinary-region draw of §13.9. Nil is any
  /// refusal `Memory.reserve` answers; the reservation storage is unchanged
  /// then. On success the exact interval is reserved and the result is its
  /// base.
  public func reserveDynamicallyInCaller(length: UInt64, alignment: UInt64, hint: UInt64) -> UInt64? {
    var words = InlineArray<3, UInt64>(repeating: 0)
    words[0] = length
    words[1] = alignment
    words[2] = hint
    let result = withUnsafeBytes(of: &words) {
      reserve($0.assumingMemoryBound(to: UInt64.self))
    }
    return result.status == 0 ? result.first : nil
  }

  /// Unmap every mapping of the caller's address space inside
  /// `[base, base + length)`, which is whole pages: what the kernel does
  /// with the address space of a process that has terminated (section 11.5).
  /// The accounting is `Memory.unmap`'s, so objects only the mappings kept
  /// are destroyed. False when translations could not be revoked or the
  /// range is not one `Memory.unmap` accepts; nothing has changed then.
  public func unmapEverything(base: UInt64, length: UInt64) -> Bool {
    var words = InlineArray<2, UInt64>(repeating: 0)
    words[0] = base
    words[1] = length
    return withUnsafeBytes(of: &words) {
      unmap($0.assumingMemoryBound(to: UInt64.self)).status == 0
    }
  }

  /// Change the protection of every mapping of the caller's address space
  /// inside `[base, base + length)` to `protection`, which is the
  /// `Memory.protect` bit set: what the kernel does when it reprotects part
  /// of a live address space outside the Memory calls. The accounting is
  /// `Memory.protect`'s own: the range is whole pages, every mapping record
  /// in it carries the authority the new protection needs, and only the
  /// translations of the authorities actually lost are revoked before the
  /// metadata changes. False on any refusal `Memory.protect` answers;
  /// nothing has changed then.
  public func protectRangeInCaller(base: UInt64, length: UInt64, protection: UInt64) -> Bool {
    var words = InlineArray<3, UInt64>(repeating: 0)
    words[0] = base
    words[1] = length
    words[2] = protection
    return withUnsafeBytes(of: &words) {
      protect($0.assumingMemoryBound(to: UInt64.self)).status == 0
    }
  }

  /// Commit every mapping of the caller's address space inside
  /// `[base, base + length)`, which is whole pages: what the kernel does
  /// when it guarantees backing for part of a live address space outside
  /// the Memory calls. The accounting is `Memory.commit`'s own: the whole
  /// range is validated before backing changes, holes and no-commit memory
  /// refuse, and resource exhaustion can leave earlier fragments committed
  /// exactly as the caller operation can. False on any refusal
  /// `Memory.commit` answers.
  public func commitRangeInCaller(base: UInt64, length: UInt64) -> Bool {
    var words = InlineArray<2, UInt64>(repeating: 0)
    words[0] = base
    words[1] = length
    // Kernel-initiated commit is still backing first touched on behalf of
    // the thread whose address space is being changed, so it uses the same
    // scoped placement evidence as the synchronous Memory.commit surface.
    return context.withFirstTouchMemoryNode {
      withUnsafeBytes(of: &words) {
        commit($0.assumingMemoryBound(to: UInt64.self), commit: true).status == 0
      }
    }
  }

  /// Decommit every mapping of the caller's address space inside
  /// `[base, base + length)`, which is whole pages: what the kernel does
  /// when it releases backing of part of a live address space outside the
  /// Memory calls. The accounting is `Memory.decommit`'s own: the range is
  /// whole pages, holes and read-only mappings refuse, translations leave
  /// before backing is released, and a successful operation makes a later
  /// read fault produce zeroes rather than the released contents. False on
  /// any refusal `Memory.decommit` answers.
  public func decommitRangeInCaller(base: UInt64, length: UInt64) -> Bool {
    var words = InlineArray<2, UInt64>(repeating: 0)
    words[0] = base
    words[1] = length
    return withUnsafeBytes(of: &words) {
      commit($0.assumingMemoryBound(to: UInt64.self), commit: false).status == 0
    }
  }

  /// Map `length` whole pages of the already-owned memory object `object`
  /// from byte `objectOffset` into the caller's address space, the kernel's
  /// own mapping of an object no user handle names — the loader placing an
  /// image segment, or a process operation installing part of an address
  /// space outside the Memory calls. `rights` is the TarwinRights authority
  /// the mapping record carries: the most a later protection change may
  /// ever raise the range to, exactly as map derives it from the creator's
  /// handle. `fixed` is the exact byte address when the placement is fixed;
  /// otherwise the hint rules of `Memory.map` apply, including the drawn
  /// placement of a zero hint.
  ///
  /// The accounting is `Memory.map`'s own: write and execute never combine,
  /// the range is whole pages inside the object, the object allows the
  /// protection, ownership is announced to the object record before the
  /// mapping is placed and rolled back exactly when the placement fails,
  /// and a successful map moves the object into the internal ownership
  /// record so unmapping destroys it when it is the last mapping. Unlike
  /// the clone paths of the Memory calls, the object is never consumed on
  /// failure: nil leaves ownership exactly where the caller had it, with no
  /// mapping metadata changed. `backing` and `queryKoid` are the file
  /// backing and query identity the internal record carries, both nil and
  /// zero for an anonymous object the composition created itself.
  /// `hugePages` is the same advisory large-page preference as
  /// `Memory.map`'s HugePages option: it is preserved in the mapping record
  /// and query answer, never a different backing or protection contract.
  public func mapOwnedObjectInCaller(
    _ object: MemoryObjectHandle, backing: MemoryFileBacking?, queryKoid: UInt64,
    objectOffset: UInt64, length: UInt64, protectionBits: UInt64, rights: UInt64,
    fixed: UInt64?, hint: UInt64, guardBelow: UInt64, guardAbove: UInt64,
    hugePages: Bool = false, noCommit: Bool
  ) -> UInt64? {
    if protectionBits & MemoryCallConstants.protectionWrite != 0
      && protectionBits & MemoryCallConstants.protectionExecute != 0
    {
      return nil
    }
    guard let protection = protection(protectionBits) else { return nil }
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, length % pageSize == 0, objectOffset % pageSize == 0 else {
      return nil
    }
    cleanupInternalObjects()
    guard extentContains(object, offset: objectOffset, length: length) else { return nil }
    guard let allowed = objectAllowsProtection(
      object, offset: objectOffset, length: length, protection: protection),
      allowed
    else { return nil }
    guard let dynamicBase = dynamicMappingBase(
      fixed: fixed, hint: hint, length: length, guardBelow: guardBelow, guardAbove: guardAbove)
    else { return nil }
    guard context.mappingAdded(object, offset: objectOffset, bytes: length) else { return nil }
    let options = UInt32(hugePages ? MemoryCallConstants.mapHugePages : 0)
    guard let base = placeMapping(
      object: object, objectOffset: objectOffset, length: length, protection: protection,
      readRight: rights & TarwinRights.read != 0,
      writeRight: rights & TarwinRights.write != 0,
      executeRight: rights & TarwinRights.execute != 0,
      fixed: fixed, dynamicBase: dynamicBase,
      guardBelow: guardBelow, guardAbove: guardAbove, options: options)
    else {
      context.mappingRemoved(object, offset: objectOffset, bytes: length)
      return nil
    }
    guard context.memory.addInternalObject(
      object, backing: backing, queryKoid: queryKoid, mappedBytes: length, noCommit: noCommit)
    else {
      rollbackMapping(base: base, length: length)
      context.mappingRemoved(object, offset: objectOffset, bytes: length)
      return nil
    }
    return base
  }

  /// Map part of the already-acquired stable file backing `backing` into the
  /// caller's address space for a kernel composition that owns no File
  /// handle. `rights` is the TarwinRights authority the mapping record
  /// carries, exactly as `Memory.map` derives it from the File handle: read,
  /// write and execute are maximum authorities rather than a second handle
  /// acquisition. `privateMapping` is `Memory.map`'s Private choice: a
  /// private mapping clones the whole file object so pager-hole offsets stay
  /// exact, while `objectOffset` still selects the window being mapped.
  ///
  /// This operation consumes the backing acquisition on every outcome, as a
  /// File-backed `Memory.map` consumes the acquisition it made. Validation
  /// and rollback are the file branch's own: write and execute never
  /// combine, every range is whole pages inside the size-rounded file
  /// object, shared writable mappings need write authority while private
  /// writable copies do not, the file object and private clone are destroyed
  /// or kept in internal zero-byte cleanup records when destruction is
  /// refused, and successful ownership reaches the internal record that
  /// unmapping drains. `queryKoid` is the process-visible identity query
  /// reports for the backing's File object, or zero when the composition has
  /// no such object to publish. Nil is any refusal; no base is returned then.
  public func mapFileBackingInCaller(
    backing: MemoryFileBacking, queryKoid: UInt64,
    objectOffset: UInt64, length: UInt64, protectionBits: UInt64, rights: UInt64,
    privateMapping: Bool, fixed: UInt64?, hint: UInt64,
    guardBelow: UInt64, guardAbove: UInt64, hugePages: Bool = false
  ) -> UInt64? {
    if protectionBits & MemoryCallConstants.protectionWrite != 0
      && protectionBits & MemoryCallConstants.protectionExecute != 0
    {
      context.releaseFileBacking(backing)
      return nil
    }
    guard let protection = protection(protectionBits) else {
      context.releaseFileBacking(backing)
      return nil
    }
    let pageSize = UInt64(context.memory.objects.pageSize)
    guard length != 0, length % pageSize == 0, objectOffset % pageSize == 0 else {
      context.releaseFileBacking(backing)
      return nil
    }
    cleanupInternalObjects()
    if protection != .none && rights & TarwinRights.read == 0 {
      context.releaseFileBacking(backing)
      return nil
    }
    if protection == .readWrite && !privateMapping && rights & TarwinRights.write == 0 {
      context.releaseFileBacking(backing)
      return nil
    }
    if protection == .readExecute && rights & TarwinRights.execute == 0 {
      context.releaseFileBacking(backing)
      return nil
    }
    var options: UInt64 = privateMapping ? MemoryCallConstants.mapPrivate : 0
    if guardBelow != 0 { options |= MemoryCallConstants.mapGuardBelow }
    if guardAbove != 0 { options |= MemoryCallConstants.mapGuardAbove }
    if hugePages { options |= MemoryCallConstants.mapHugePages }
    let result = mapValidatedFileBacking(
      backing: backing, queryKoid: queryKoid, objectOffset: objectOffset,
      length: length, protection: protection, rights: rights,
      privateMapping: privateMapping, fixed: fixed, hint: hint,
      guardBelow: guardBelow, guardAbove: guardAbove, options: options)
    return result.status == 0 ? result.first : nil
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
      $0.unmapAndReleaseRange(base: base, size: length) { object, offset, removed in
        self.context.mappingRemoved(object, offset: offset, bytes: removed)
        if self.context.memory.isInternalObject(object) {
          self.context.memory.noteInternalUnmapped(object, bytes: removed)
        } else {
          if let koid = self.context.memory.koid(forObject: object) {
            self.context.memory.noteUnmapped(koid, bytes: removed)
          }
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
    var withdrawWrite = false
    var withdrawExecute = false
    var hadAccess = false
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
        if info.protection != .none { hadAccess = true }
        if info.protection == .readWrite, protection != .readWrite { withdrawWrite = true }
        if info.protection == .readExecute, protection != .readExecute { withdrawExecute = true }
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
    // A none protection withdraws read as well as write or execute, so it
    // is a full removal. Every other target keeps read authority; only the
    // authorities actually lost need a new fault.
    let revocation: TranslationRevocation?
    if protection == .none {
      revocation = hadAccess ? .all : nil
    } else {
      switch (withdrawWrite, withdrawExecute) {
      case (false, false): revocation = nil
      case (true, false): revocation = .write
      case (false, true): revocation = .execute
      case (true, true): revocation = .writeOrExecute
      }
    }
    if let revocation {
      guard context.revokeCallerTranslations(base: base, size: length, revocation: revocation)
      else { return memoryCallError(30) }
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
      // firstFit owns alignment rounding and its overflow proof. Rounding here
      // as well can overflow before the gap search is even asked when a caller
      // supplies a huge power-of-two alignment.
      space.firstFit(size: length, floor: start, alignment: alignment, ceiling: ceiling)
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
    return withMemory(words[0], need: TarwinRights.manage) { _, object, _ in
      guard policy < 2 || self.context.memory.objects.isDeviceMemory(object),
        let domain = self.context.memory.objects.cachePolicyDomain(object)
      else { return memoryCallError(23) }
      let cachePolicy: MemoryCachePolicy
      switch policy {
      case 0: cachePolicy = .writeBack
      case 1: cachePolicy = .writeCombining
      case 2: cachePolicy = .uncached
      default: cachePolicy = .device
      }
      // A successful map is not a permanent semantic boundary: the object
      // operation itself owns cache policy. What is forbidden is mixed
      // caching attributes of one frame. Withdraw every CPU and device
      // consumer of the whole backing domain through the same frame-sharing
      // revocation edge as backing migration before mutating policy or
      // separating copy-on-write frames; publication then runs only after
      // this serialized change and carries the object's live policy. A shared
      // window names its backing object here, not merely the window's pages.
      let pageSize = UInt64(self.context.memory.objects.pageSize)
      let length = UInt64(domain.pages) * pageSize
      guard length == 0
        || self.context.revokeTranslations(.all, of: domain.object, offset: 0, length: length)
      else { return memoryCallError(30) }
      return self.context.memory.objects.setCachePolicy(object, policy: cachePolicy)
        ? CallResult(status: 0) : memoryCallError(23)
    }
  }
}
