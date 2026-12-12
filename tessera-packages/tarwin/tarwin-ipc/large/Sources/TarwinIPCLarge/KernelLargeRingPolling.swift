import TarwinABI
import TarwinChannelCalls
import TarwinCallKernel
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinMemoryKernel
import TarwinMM
import TarwinMMCalls
import TarwinMMChannelTransfers
import TarwinObject
import TarwinSyscall

/// A read-only user-copy primitive for a process whose address space is not
/// active on the polling processor (Tarwin §10.3 and §10.5).
///
/// The architecture's ordinary `UserCopyPrimitive` is defined for the
/// calling thread with that thread's user translation base active. A ring
/// polling thread deliberately has none: it reaches the ring owner's memory
/// by resolving every mapped byte to its backing memory object while the
/// memory-owner serialization is held, then reading the object through the
/// memory composition. This preserves the same visible byte order as a
/// user-mode read of the mapping because private copy-on-write resolution,
/// compression and swap restoration are all properties of the object read,
/// not of the polling processor's translations.
///
/// Logical allocation-tag validation is all-or-nothing before the first byte
/// moves, as the memory-call contract requires. As with the architecture
/// fault-recoverable copies, a later hole, unreadable mapping or invalid
/// object offset answers false and may already have moved a prefix into the
/// caller's kernel scratch; only the false result is represented. Writes are
/// fail-closed. Writable output is not a copy-through-object operation in
/// this composition; it uses the pinning primitive so private writable
/// ownership, translation reversal and frame lifetimes remain explicit.
@safe
public struct LargeRingChannelUserCopy<Memory: LargeChannelOutputMemory>: UserCopyPrimitive {
  /// Serialized access to the target process's memory composition and user
  /// address map.
  public let memory: Memory

  @_semantics("tarwin.context.any")
  public init(memory: Memory) { self.memory = memory }

  // Invariant: `memory` serializes the complete lookup/read walk. Every
  // slice rebases a range inside `destination`; `copied + chunk` cannot
  // overflow because both are nonnegative positions at or below its count.
  // Object offsets are checked representable before the composition call.
  @_semantics("tarwin.context.sleepable")
  public func loadUserBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard destination.count != 0 else { return true }
    let copiedBytes = memory.withOutputMemory { composition, addressSpace in
      guard memory.userCopyTagsValid(pointer: address, length: destination.count, write: false)
      else { return false }
      // Logical allocation tags are validation evidence, never part of the
      // architectural virtual address used for mapping lookup. This is the
      // same split KernelMemoryContext makes before invoking a machine copy.
      let accessBase = UInt64(HeapTags.untag(UInt(address)))
      var copied = 0
      while copied < destination.count {
        let advance = UInt64(copied)
        let (current, addressOverflow) = accessBase.addingReportingOverflow(advance)
        guard !addressOverflow, let mapping = addressSpace.queryMapping(current)
        else { return false }
        // Read authority is the input contract. A none mapping is a hole even
        // when its record still exists, and readRight must survive narrowing:
        // kernel polling copies never widen what user execution could read.
        guard mapping.protection != .none, mapping.readRight else { return false }
        let inMapping = current - mapping.base
        guard inMapping < mapping.size else { return false }
        let mappedLeft = mapping.size - inMapping
        let bytesLeft = destination.count - copied
        let chunkWide = min(mappedLeft, UInt64(bytesLeft))
        guard chunkWide != 0, chunkWide <= UInt64(Int.max), let chunk = Int(exactly: chunkWide)
        else { return false }
        let (objectOffsetWide, objectOffsetOverflow) =
          mapping.objectOffset.addingReportingOverflow(inMapping)
        guard !objectOffsetOverflow, objectOffsetWide <= UInt64(Int.max),
          let objectOffset = Int(exactly: objectOffsetWide)
        else { return false }
        let end = copied + chunk
        let slice = unsafe UnsafeMutableRawBufferPointer(
          rebasing: destination[copied..<end])
        guard unsafe composition.readObject(mapping.object, offset: objectOffset, into: slice)
        else { return false }
        copied = end
      }
      return true
    }
    return copiedBytes ?? false
  }

  // Invariant: the byte slice is exactly the whole local byte storage.
  @_semantics("tarwin.context.sleepable")
  public func loadUserByte(from address: UInt64) -> UInt8? {
    var value: UInt8 = 0
    let loaded = withUnsafeMutableBytes(of: &value) { bytes in
      unsafe loadUserBytes(from: address, into: bytes)
    }
    return loaded ? value : nil
  }

  // Invariant: as for `loadUserByte`. All architectures Tarwin runs on are
  // little-endian, so the in-memory representation is the wire word order.
  @_semantics("tarwin.context.sleepable")
  public func loadUserWord(from address: UInt64) -> UInt64? {
    var value: UInt64 = 0
    let loaded = withUnsafeMutableBytes(of: &value) { bytes in
      unsafe loadUserBytes(from: address, into: bytes)
    }
    return loaded ? value : nil
  }

  /// Mapped input copies never write through backing objects. Writable
  /// output uses `LargeChannelOutputPinning`, whose pin operation resolves
  /// copy-on-write into private writable ownership before a byte moves.
  @_semantics("tarwin.context.any")
  public func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool { false }

  /// As for `storeUserByte`.
  @_semantics("tarwin.context.any")
  public func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool { false }

  /// As for `storeUserByte`.
  @_semantics("tarwin.context.any")
  public func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    false
  }
}

/// Whether the generation-qualified user map of a ring-owner process is
/// still live in the kernel memory space. The check is atomic with the memory
/// space's record gate. When a caller performs it while holding the memory
/// serialization, either the map is already dead and the operation refuses,
/// or the operation is linearized before teardown can mutate the map because
/// teardown's destructive half needs the same serialization.
// Invariant: `calls.process` is pinned by the polling pass and `space` is
// the pinned kernel memory space. No memory-mutating work happens here.
@_semantics("tarwin.context.any")
func kernelLargeRingMemoryLive<M: MemoryCallMachine>(
  calls: KernelCallContext<M>, space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
) -> Bool {
  guard let map = unsafe calls.process.pointee.initialMap else { return false }
  return unsafe space.pointee.slot(ofAddressSpace: map) != nil
}

/// The process memory boundary used by a ring polling thread. Unlike the
/// system-call activation boundary, construction is fail-closed rather than
/// optional: ring dispatch needs one memory value for every operation even
/// when teardown has already removed the target process's address-space slot.
/// Every access of such a process then refuses locally instead of letting a
/// half-valid memory primitive escape into channel machinery.
@safe
public struct KernelLargeRingProcessMemory<M: MemoryCallMachine>: LargeChannelOutputMemory {
  private let activation: KernelLargeChannelOutputMemory<M>?
  private let calls: KernelCallContext<M>
  private let memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>

  /// `calls` must name the ring-owner process even though `machine` is the
  /// dedicated polling machine thread. The memory context uses the process
  /// field for address-space selection; it never uses the machine's active
  /// user translations.
  // Invariant: `space` is the pinned memory space of the kernel. The optional
  // activation is immutable after construction; the generation-qualified
  // liveness edge is rechecked at every operation.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  ) {
    unsafe activation = KernelLargeChannelOutputMemory(calls: calls, space: space)
    self.calls = calls
    unsafe self.memorySpace = space
  }

  // Invariant: the outer serialization is reentered by the activation, so
  // liveness validation and the memory body are one linearized memory-owner
  // operation rather than two observations teardown can cross destructively.
  @_semantics("tarwin.context.sleepable")
  public func withOutputMemory<R>(
    _ body: (borrowing MemoryComposition, borrowing UserAddressSpace) -> R
  ) -> R? {
    let memorySpace = unsafe self.memorySpace
    let calls = self.calls
    let activation = self.activation
    let answer: R?? = unsafe memorySpace.pointee.serialized {
      guard unsafe kernelLargeRingMemoryLive(calls: calls, space: memorySpace) else { return nil }
      return activation?.withOutputMemory(body)
    }
    return answer ?? nil
  }

  // Invariant: teardown is a complete refusal; it must not become the
  // explicit no-tag answer of a live untagged memory implementation.
  @_semantics("tarwin.context.sleepable")
  public func userCopyTagsValid(pointer: UInt64, length: Int, write: Bool) -> Bool {
    guard unsafe kernelLargeRingMemoryLive(calls: calls, space: memorySpace) else { return false }
    return activation?.userCopyTagsValid(pointer: pointer, length: length, write: write) ?? false
  }
}

/// The memory-call context of copy-on-write transfer operations performed
/// for a ring owner by a dedicated polling thread.
///
/// Most of the context is exactly `KernelMemoryContext`: object ownership,
/// copy-on-write slicing, translation revocation, backing restoration and
/// caller-space lookup all belong to the target process named by its calls.
/// The one operation that cannot be inherited is the architecture user-copy
/// primitive. `KernelMemoryContext.copyIn` correctly assumes a system-call
/// activation whose process is active on the current processor; on a polling
/// CPU that assumption is false. This context replaces input copies with the
/// mapped-object primitive above. Output copies fail closed because channel
/// reception never uses `MemoryCallContext.copyOut`: bytes returned to user
/// memory move through the explicit output-pinning path, whose writable
/// ownership and reversal discipline is stronger than copying through object
/// backing.
@safe
public struct KernelLargeRingMemoryContext<M: MemoryCallMachine>: MemoryCallContext {
  private let base: KernelMemoryContext<M>
  private let memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  private let outputMemory: KernelLargeChannelOutputMemory<M>

  /// Nil when the target process has no live memory-manager address space.
  /// `space` is the pinned memory space of the kernel `calls` belongs to.
  // Invariant: `base` and `outputMemory` are made from the same call context
  // before either is stored, so caller-space and memory-composition identity
  // cannot diverge.
  @_semantics("tarwin.context.any")
  public init?(
    calls: KernelCallContext<M>, space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  ) {
    guard let base = unsafe KernelMemoryContext(calls: calls, space: space),
      let outputMemory = unsafe KernelLargeChannelOutputMemory(calls: calls, space: space)
    else { return nil }
    self.base = base
    unsafe self.memorySpace = space
    self.outputMemory = outputMemory
  }

  // Invariant: this is the same pinned composition `KernelMemoryContext`
  // exposes; only the copy primitive is replaced by this wrapper.
  public var memory: MemoryComposition {
    @_semantics("tarwin.context.any")
    _read { yield unsafe memorySpace.pointee.memory }
    @_semantics("tarwin.context.any")
    nonmutating _modify { yield &(unsafe memorySpace).pointee.memory }
  }

  /// Copy target-process user bytes without depending on the polling CPU's
  /// active translations. Validation, boundary splitting and backing reads
  /// are those of `LargeRingChannelUserCopy`.
  @_semantics("tarwin.context.sleepable")
  public func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    let primitive = LargeRingChannelUserCopy(memory: outputMemory)
    return unsafe primitive.loadUserBytes(from: address, into: output)
  }

  /// Transfer capture never writes user memory. Failing closed is exact here:
  /// using the inherited system-call primitive would write whichever user
  /// address space happened to be active on the polling CPU, while writing
  /// through backing objects would bypass the explicit writable-pin discipline
  /// channel output requires.
  @_semantics("tarwin.context.any")
  public func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool { false }

  /// Whether the target process's generation-qualified memory map is still
  /// live. Transfer capture checks this at the start of every serialized
  /// capture; read and release of already published capture objects do not,
  /// because their kernel-owned snapshots intentionally survive user teardown.
  // Invariant: the base context and this method use the same process and
  // memory space; no object or mapping is mutated by the check.
  @_semantics("tarwin.context.any")
  public func callerMemoryLive() -> Bool {
    unsafe kernelLargeRingMemoryLive(calls: base.calls, space: base.space)
  }

  @_semantics("tarwin.context.any")
  public func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    base.pinCaller(visit)
  }

  @_semantics("tarwin.context.any")
  public func callerEntitlements() -> UInt64 { base.callerEntitlements() }

  @_semantics("tarwin.context.sleepable")
  public func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    base.mintMemory(rights: rights)
  }

  @_semantics("tarwin.context.any")
  public func discardMintedMemory(_ handle: UInt64) -> Bool {
    base.discardMintedMemory(handle)
  }

  @_semantics("tarwin.context.sleepable")
  public func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? {
    unsafe base.acquireFileBacking(header)
  }

  @_semantics("tarwin.context.sleepable")
  public func releaseFileBacking(_ backing: MemoryFileBacking) {
    base.releaseFileBacking(backing)
  }

  @_semantics("tarwin.context.sleepable")
  public func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    base.cloneMemoryObject(object)
  }

  @_semantics("tarwin.context.sleepable")
  public func sliceMemoryObjectCopyOnWrite(
    _ object: MemoryObjectHandle, offset: Int, count: Int
  ) -> MemoryObjectHandle? {
    base.sliceMemoryObjectCopyOnWrite(object, offset: offset, count: count)
  }

  @_semantics("tarwin.context.sleepable")
  public func resizeMemoryObject(_ object: MemoryObjectHandle, pages: Int) -> Bool {
    base.resizeMemoryObject(object, pages: pages)
  }

  @_semantics("tarwin.context.sleepable")
  public func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool {
    base.destroyMemoryObject(object)
  }

  @_semantics("tarwin.context.sleepable")
  public func commitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    base.commitMemoryObject(object, pageRange: pageRange)
  }

  @_semantics("tarwin.context.sleepable")
  public func readMemoryObject(
    _ object: MemoryObjectHandle, offset: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe base.readMemoryObject(object, offset: offset, into: output)
  }

  @_semantics("tarwin.context.sleepable")
  public func writeMemoryObject(
    _ object: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    unsafe base.writeMemoryObject(object, offset: offset, from: input)
  }

  @_semantics("tarwin.context.sleepable")
  public func decommitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    base.decommitMemoryObject(object, pageRange: pageRange)
  }

  @_semantics("tarwin.context.any")
  public func retire(_ object: UnsafePointer<ObjectHeader>) {
    unsafe base.retire(object)
  }

  @_semantics("tarwin.context.any")
  public func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    base.withCallerSpace(body)
  }

  @_semantics("tarwin.context.any")
  public func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    base.objectRangeIsMapped(object, offset: offset, length: length)
  }

  @_semantics("tarwin.context.sleepable")
  public func revokeCallerTranslations(base address: UInt64, size: UInt64) -> Bool {
    base.revokeCallerTranslations(base: address, size: size)
  }

  @_semantics("tarwin.context.sleepable")
  public func revokeCallerTranslations(
    base address: UInt64, size: UInt64, revocation: TranslationRevocation
  ) -> Bool {
    base.revokeCallerTranslations(base: address, size: size, revocation: revocation)
  }

  @_semantics("tarwin.context.sleepable")
  public func revokeTranslations(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle,
    offset: UInt64, length: UInt64
  ) -> Bool {
    base.revokeTranslations(revocation, of: object, offset: offset, length: length)
  }

  @_semantics("tarwin.context.sleepable")
  public func revokeWritableTranslations(
    of object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool {
    base.revokeWritableTranslations(of: object, offset: offset, length: length)
  }

  @_semantics("tarwin.context.any")
  public func drawPlacementEntropy() -> UInt64? { base.drawPlacementEntropy() }

  @_semantics("tarwin.context.sleepable")
  public func mappingAdded(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) -> Bool {
    base.mappingAdded(object, offset: offset, bytes: bytes)
  }

  @_semantics("tarwin.context.sleepable")
  public func mappingRemoved(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) {
    base.mappingRemoved(object, offset: offset, bytes: bytes)
  }
}

/// A live ring-owner capture edge over the memory manager's transfer owner.
///
/// The memory context is assembled when a polling pass first retains the
/// process, but process termination can queue address-space teardown while
/// that pass is still draining rings. Capture is the one operation that must
/// not cross that edge: reading or releasing an already published kernel
/// snapshot remains valid, while a new snapshot of user memory does not. The
/// liveness check is inside every capture operation rather than only at
/// owner construction, and the surrounding serialized owner keeps teardown's
/// destructive half from mutating the map after a successful check.
@safe
public struct KernelLargeRingLiveChannelTransfers<M: MemoryCallMachine>: ChannelPageTransfers {
  public var base: MemoryChannelTransfers<KernelLargeRingMemoryContext<M>>

  // Invariant: `table` is the pinned kernel-wide capture table the base
  // owner promise requires.
  @_semantics("tarwin.context.any")
  public init(
    context: KernelLargeRingMemoryContext<M>, table: UnsafeMutablePointer<MessageCaptureTable>
  ) {
    base = unsafe MemoryChannelTransfers(context: context, table: table)
  }

  public var pageSize: UInt64 { base.pageSize }

  /// New captures require a live user map at the capture edge. A map that
  /// died since the polling context was constructed is an internal transfer
  /// failure, not a user fault: the dead process cannot repair the range.
  @_semantics("tarwin.context.sleepable")
  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    guard base.captures.context.callerMemoryLive() else { return .internalFailure }
    return base.captureCopyOnWrite(address: address, byteCount: byteCount)
  }

  /// Existing captures are kernel-owned memory objects, so teardown of the
  /// user map does not invalidate reads.
  @_semantics("tarwin.context.sleepable")
  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe base.readCopyOnWrite(token, byteCount: byteCount, into: output)
  }

  /// As for `readCopyOnWrite`; exactly-once release survives user teardown.
  @_semantics("tarwin.context.sleepable")
  public mutating func releaseCopyOnWrite(_ token: UInt64) {
    base.releaseCopyOnWrite(token)
  }
}

/// The copy-on-write transfer owner of one ring-polling context. Its base
/// memory context differs from a system-call activation only in the source
/// of user input copies; capture tokens, precapture cells, object ownership
/// and serialization have the production large-channel meaning.
public typealias KernelLargeRingMessageTransfers<M: MemoryCallMachine> =
  SerializedLargeMessagePrecapturingTransfers<
    KernelLargeRingLiveChannelTransfers<M>, KernelLargeMessageSerialization<M>
  >

/// Build the ring-polling transfer owner for one target-process calling
/// context. Nil means the target has no live memory-manager address space.
// Invariant: `precapture` is pinned storage assigned to the polling context
// for the owner's life; `memory` and `table` are the kernel's pinned spaces.
@_semantics("tarwin.context.any")
public func kernelLargeRingMessageTransfers<M: MemoryCallMachine>(
  calls: KernelCallContext<M>,
  memory: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  table: UnsafeMutablePointer<MessageCaptureTable>,
  precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>
) -> KernelLargeRingMessageTransfers<M>? {
  guard let context = unsafe KernelLargeRingMemoryContext(calls: calls, space: memory)
  else { return nil }
  return unsafe SerializedLargeMessagePrecapturingTransfers(
    base: KernelLargeRingLiveChannelTransfers(context: context, table: table), state: precapture,
    serialization: KernelLargeMessageSerialization<M>(space: memory))
}

/// Transfer state that remains usable after a ring owner's address space has
/// left the live state while a polling turn is already in flight.
///
/// No new capture can be made then: the memory manager deliberately refuses
/// to resolve a dead address space, and inventing one would violate process
/// teardown. Captures already inside channel queues are different. Their
/// tokens name memory objects in the kernel-wide capture table, so reading
/// and releasing them needs only the serialized memory composition, not the
/// departed user map. This owner keeps that destruction and exact capture
/// lifetime available while refusing every new user-memory operation.
@safe
public struct KernelLargeRingUnavailableTransfers<M: MemoryCallMachine>: ChannelPageTransfers {
  public let memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  public let table: UnsafeMutablePointer<MessageCaptureTable>
  public let serialization: KernelLargeMessageSerialization<M>

  // Invariant: both pointers are pinned kernel storage for the kernel's
  // life; construction copies no composition or capture ownership.
  @_semantics("tarwin.context.any")
  public init(
    memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    table: UnsafeMutablePointer<MessageCaptureTable>
  ) {
    unsafe self.memorySpace = memorySpace
    unsafe self.table = table
    self.serialization = unsafe KernelLargeMessageSerialization(space: memorySpace)
  }

  public var pageSize: UInt64 {
    UInt64(unsafe memorySpace.pointee.memory.objects.pageSize)
  }

  /// A dead user map is an internal transfer-path failure, not a user-memory
  /// fault in an operation the user can still repair. The refusal is still a
  /// useful serialized cleanup edge: as in the live owner, up to two objects
  /// whose earlier destruction was refused are retired before the failure is
  /// returned.
  @_semantics("tarwin.context.sleepable")
  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    let memorySpace = unsafe self.memorySpace
    let table = unsafe self.table
    _ = unsafe memorySpace.pointee.serialized {
      var remaining = 2
      while remaining > 0, let object = unsafe table.pointee.nextRetiring() {
        guard unsafe memorySpace.pointee.memory.destroyObject(object) else { return }
        unsafe table.pointee.finishRetiring()
        remaining -= 1
      }
    }
    return .internalFailure
  }

  /// Reads of existing captures remain exact. They can occur while a channel
  /// is drained or settled after its owner died; the object snapshot is the
  /// authority then, not user memory.
  // Invariant: `byteCount` is bounded by both the capture and the pinned
  // output before the object read, exactly as in MemoryMessageCaptures.
  @_semantics("tarwin.context.sleepable")
  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    let memorySpace = unsafe self.memorySpace
    let table = unsafe self.table
    let answer = unsafe memorySpace.pointee.serialized {
      guard let capture = unsafe table.pointee.capture(token), byteCount >= 0,
        byteCount <= capture.byteCount, byteCount <= output.count
      else { return false }
      if byteCount == 0 { return true }
      let piece = unsafe UnsafeMutableRawBufferPointer(start: output.baseAddress, count: byteCount)
      return unsafe memorySpace.pointee.memory.readObject(
        capture.object, offset: 0, into: piece)
    }
    return answer ?? false
  }

  /// Release remains exactly once and retires the object snapshot through
  /// the same table as the live owner. A destruction refusal leaves the
  /// retiring head in place for a later release pass, as the live capture
  /// implementation does.
  @_semantics("tarwin.context.sleepable")
  public mutating func releaseCopyOnWrite(_ token: UInt64) {
    let memorySpace = unsafe self.memorySpace
    let table = unsafe self.table
    _ = unsafe memorySpace.pointee.serialized {
      guard unsafe table.pointee.release(token) else { return }
      var remaining = 2
      while remaining > 0, let object = unsafe table.pointee.nextRetiring() {
        guard unsafe memorySpace.pointee.memory.destroyObject(object) else { return }
        unsafe table.pointee.finishRetiring()
        remaining -= 1
      }
    }
  }

  /// There is no live user map from which a capture could be prepared. The
  /// operation will fail at capture time with `internalFailure`.
  @_semantics("tarwin.context.any")
  public mutating func prepareChannelCapture(address: UInt64, byteCount: Int) {}

  @_semantics("tarwin.context.any")
  public mutating func finishChannelCapture() {}

  /// Capture settlement still enters memory serialization before channel
  /// locks: releasing an existing capture destroys memory objects and must
  /// obey the same lock order as the live owner.
  @_semantics("tarwin.context.sleepable")
  public mutating func channelSettlementSerialized<R>(_ body: (inout Self) -> R) -> R? {
    let memorySpace = unsafe self.memorySpace
    return unsafe memorySpace.pointee.serialized { body(&self) }
  }
}

/// The transfer owner selected at the start of a polling turn. `live` is the
/// complete copy-on-write implementation backed by the ring owner's live
/// user map. `unavailable` is not a silent copy-only degradation: it refuses
/// new captures while preserving exact reads, releases and settlement of
/// captures already published in the kernel-wide table.
public enum KernelLargeRingTransferOwner<M: MemoryCallMachine>: ChannelPageTransfers {
  case live(KernelLargeRingMessageTransfers<M>)
  case unavailable(KernelLargeRingUnavailableTransfers<M>)

  public var pageSize: UInt64 {
    switch self {
    case .live(let transfers): transfers.pageSize
    case .unavailable(let transfers): transfers.pageSize
    }
  }

  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    switch self {
    case .live(var transfers):
      let answer = transfers.captureCopyOnWrite(address: address, byteCount: byteCount)
      self = .live(transfers)
      return answer
    case .unavailable(var transfers):
      let answer = transfers.captureCopyOnWrite(address: address, byteCount: byteCount)
      self = .unavailable(transfers)
      return answer
    }
  }

  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    switch self {
    case .live(var transfers):
      let answer = unsafe transfers.readCopyOnWrite(token, byteCount: byteCount, into: output)
      self = .live(transfers)
      return answer
    case .unavailable(var transfers):
      let answer = unsafe transfers.readCopyOnWrite(token, byteCount: byteCount, into: output)
      self = .unavailable(transfers)
      return answer
    }
  }

  public mutating func releaseCopyOnWrite(_ token: UInt64) {
    switch self {
    case .live(var transfers):
      transfers.releaseCopyOnWrite(token)
      self = .live(transfers)
    case .unavailable(var transfers):
      transfers.releaseCopyOnWrite(token)
      self = .unavailable(transfers)
    }
  }

  public mutating func prepareChannelCapture(address: UInt64, byteCount: Int) {
    switch self {
    case .live(var transfers):
      transfers.prepareChannelCapture(address: address, byteCount: byteCount)
      self = .live(transfers)
    case .unavailable(var transfers):
      transfers.prepareChannelCapture(address: address, byteCount: byteCount)
      self = .unavailable(transfers)
    }
  }

  public mutating func finishChannelCapture() {
    switch self {
    case .live(var transfers):
      transfers.finishChannelCapture()
      self = .live(transfers)
    case .unavailable(var transfers):
      transfers.finishChannelCapture()
      self = .unavailable(transfers)
    }
  }

  /// Settlement serialization is uniform across the two cases. Existing
  /// captures may have to be released whichever state constructed this turn's
  /// handle, and the memory mutex must still precede channel locks.
  public mutating func channelSettlementSerialized<R>(_ body: (inout Self) -> R) -> R? {
    let serialization: KernelLargeMessageSerialization<M>
    switch self {
    case .live(let transfers): serialization = transfers.serialization
    case .unavailable(let transfers): serialization = transfers.serialization
    }
    return serialization.largeMessageSerialized { body(&self) }
  }
}

/// Build the transfer owner for one polling turn without turning target
/// teardown into a kernel trap. A live map yields the full capture path;
/// otherwise the turn still receives an owner that can drain and release
/// already published captures but refuses new ones.
// Invariant: `precapture` is exclusively this polling context's cell and is
// used only in the live case; `table` and `memory` are pinned shared spaces.
@_semantics("tarwin.context.any")
public func kernelLargeRingTransferOwner<M: MemoryCallMachine>(
  calls: KernelCallContext<M>,
  memory: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
  table: UnsafeMutablePointer<MessageCaptureTable>,
  precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>
) -> KernelLargeRingTransferOwner<M> {
  if let live = unsafe kernelLargeRingMessageTransfers(
    calls: calls, memory: memory, table: table, precapture: precapture)
  {
    return .live(live)
  }
  return .unavailable(unsafe KernelLargeRingUnavailableTransfers(memorySpace: memory, table: table))
}

/// Ring-polling channel memory backed by the memory manager and by the
/// production large-message output window (Tarwin §10.3, §10.5 and §16.1).
///
/// `ChannelCaptureSpace` and `ChannelOutputSpace` leases are intentionally
/// body-scoped. The polling memory value is long-lived, so it holds pinned
/// directories and fixed slot numbers rather than lease values, then takes
/// each lease inside the individual `withCaptured` or `withWritable`
/// operation. That keeps concurrent/nested use of the same polling slot a
/// refusal and never lets either boundary escape the storage discipline the
/// directories enforce.
@safe
public struct LargeRingChannelMemory<Memory: LargeChannelOutputMemory>: ChannelUserInput,
  ChannelUserOutput
{
  /// Addresses user mappings of the ring-owner process may occupy.
  public let userRange: Range<UInt64>
  private let memory: Memory
  private let captureSpace: UnsafePointer<ChannelCaptureSpace>
  private let outputSpace: UnsafePointer<ChannelOutputSpace>
  private let pinSpace: UnsafePointer<LargeChannelOutputPinningSpace>
  private let inputSlot: Int
  private let outputSlot: Int
  private let frameBase: UInt64
  private let mapping: LargeChannelOutputWindowMapping

  /// Make memory for one polling thread's fixed capture and output slots.
  /// Nil means either slot does not exist or the pin record geometry does not
  /// exactly match the output geometry's worst-case payload and name pins. The
  /// spaces, pin frames and mapping callbacks are pinned kernel storage for
  /// the life of every copy of this value.
  // Invariant: the slot checks are the complete division evidence; the lease
  // owners enforce exclusion at every operation. `memory` already names the
  // target process, so no process identity is stored here.
  @_semantics("tarwin.context.any")
  public init?(
    memory: Memory, userRange: Range<UInt64>,
    captureSpace: UnsafePointer<ChannelCaptureSpace>,
    outputSpace: UnsafePointer<ChannelOutputSpace>,
    pinSpace: UnsafePointer<LargeChannelOutputPinningSpace>,
    inputSlot: Int, outputSlot: Int,
    frameBase: UInt64, mapping: LargeChannelOutputWindowMapping
  ) {
    let outputGeometry = unsafe outputSpace.pointee.geometry
    let inputSlots = unsafe captureSpace.pointee.geometry.slots
    let pinSlots = unsafe pinSpace.pointee.slots
    let pinFramesPerSlot = unsafe pinSpace.pointee.framesPerSlot
    guard inputSlot >= 0, inputSlot < inputSlots,
      outputSlot >= 0, outputSlot < outputGeometry.slots,
      pinSlots == outputGeometry.slots,
      pinFramesPerSlot == outputGeometry.byteFramesPerSlot + outputGeometry.nameFramesPerSlot
    else { return nil }
    self.memory = memory
    self.userRange = userRange
    unsafe self.captureSpace = captureSpace
    unsafe self.outputSpace = outputSpace
    unsafe self.pinSpace = pinSpace
    self.inputSlot = inputSlot
    self.outputSlot = outputSlot
    self.frameBase = frameBase
    self.mapping = mapping
  }

  /// Capture handle names and payload bytes from the ring-owner process.
  /// Names and bytes are copied through backing memory objects into the
  /// leased kernel scratch before the channel body runs. The capture input's
  /// own range, alignment and size refusal order is unchanged; only the
  /// primitive used to move bytes is polling-specific.
  // Invariant: the capture lease is taken and released inside this function.
  // The double optional is outer lease refusal containing the capture result;
  // the body never runs when either layer refuses before invocation.
  @_semantics("tarwin.context.sleepable")
  public mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    let primitive = LargeRingChannelUserCopy(memory: memory)
    let answer: CallResult?? = unsafe captureSpace.pointee.withInput(
      slot: inputSlot, primitive: primitive, userRange: userRange
    ) { input in
      unsafe input.withCaptured(names: names, bytes: bytes, body)
    }
    guard let answer else { return nil }
    return answer
  }

  /// Write a received payload and handle names through the fixed kernel
  /// output window. The pin primitive is constructed only inside this
  /// operation, over this slot's fixed reversal records, and is handed to the
  /// output lease body; no pinning value or window access escapes it.
  // Invariant: `pinning(slot:)` revalidates the slot against pinned storage;
  // initializer geometry makes the success path the ordinary case. Optional
  // flattening is as in `withCaptured`.
  @_semantics("tarwin.context.sleepable")
  public mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    let outputSpace = unsafe self.outputSpace
    let pinSpace = unsafe self.pinSpace
    let outputGeometry = unsafe outputSpace.pointee.geometry
    guard let pinning = unsafe pinSpace.pointee.pinning(
      slot: outputSlot, memory: memory,
      frameBytes: UInt64(outputGeometry.frameBytes), frameBase: frameBase,
      mapping: mapping)
    else { return nil }
    let answer: CallResult?? = unsafe outputSpace.pointee.withOutput(
      slot: outputSlot, pinning: pinning, userRange: userRange
    ) { output in
      unsafe output.withWritable(bytes: bytes, names: names, body)
    }
    guard let answer else { return nil }
    return answer
  }
}

/// The pass boundary a channel-aware ring poller exposes when its turn loop
/// can be driven through another `RingPollMachine` value.
///
/// Construction/destruction of the retained process context is deliberately
/// outside the serialized turn loop: construction only selects pinned memory
/// and transfer state, while close settlement carries the transfer owner's
/// own serialization edge. Each individual `withPolledPort` turn is where
/// user memory, capture preparation and channel locks meet the memory-owner
/// mutex.
public protocol KernelLargeRingPollPassMachine: RingPollMachine {
  /// CPU whose assignment this poller follows.
  var cpu: UInt32 { get }
  /// Begin a pass, false when no process is assigned to the CPU.
  mutating func beginRingPollPass() -> Bool
  /// Drop the pass context and perform the poller's bounded close settlement.
  mutating func finishRingPollPass()
}

extension KernelRingChannelPoller: KernelLargeRingPollPassMachine {}

extension SerializedLargeRingPollMachine where M: KernelLargeRingPollPassMachine {
  /// One complete channel-aware polling pass with memory serialization at
  /// the correct edge. Calling the leaf machine's `pass` directly would use
  /// the leaf as the turn machine and bypass this wrapper; calling the leaf's
  /// begin/finish edges around the generic loop instead makes every
  /// `withPolledPort` of the loop pass through the serialized implementation
  /// above. The directory remains outside the memory mutex, exactly as in
  /// the unwrapped poller.
  // Invariant: begin and finish are paired only after begin reports an
  // assignment. `ringPollPass` mutates this wrapper, whose forwarding
  // implementation preserves mutations of the leaf machine.
  @_semantics("tarwin.context.sleepable")
  public mutating func pass(budget: UInt32) -> RingPollPass {
    guard machine.beginRingPollPass() else { return .unassigned }
    let cpu = machine.cpu
    let result = ringPollPass(cpu: cpu, budget: budget, machine: &self)
    machine.finishRingPollPass()
    return result
  }
}

/// How a production ring-polling composition finds the ring-owner process's
/// kernel-memory buffer account. This is deliberately separate from the
/// memory type: service processes may be accounted through a process table,
/// job ledger or fixed bootstrap record depending on the kernel image, while
/// the channel algorithm needs only the account number.
public protocol KernelLargeRingPollAccounting {
  /// The buffer account charged for kernel memory held for `process`.
  @_semantics("tarwin.context.any")
  func bufferAccount(for process: UnsafeMutablePointer<ProcessCallState>) -> UInt64
}

/// Production memory-manager-backed `KernelRingPollComposition` (Tarwin
/// §10.5 and §16.1).
///
/// One value is the composition of one dedicated polling context: its input,
/// output and precapture cells are disjoint fixed slots. A kernel with
/// several polling CPUs constructs one value per polling context rather than
/// sharing those slots. The factory functions make target-process calling
/// contexts whose machine is the polling machine but whose process is the
/// ring owner, satisfying the exact `KernelRingPollComposition` memory
/// contract without ever activating the target user address space on the
/// polling CPU.
///
/// Transfer ownership is the same copy-on-write owner used by direct channel
/// system calls while the owner's user map is live. Capture tokens therefore
/// remain readable, releasable and combinable when messages move between
/// polled rings and ordinary channel activations. If teardown removes the
/// owner's memory-manager slot while a polling pass is in flight, new user
/// memory operations and captures fail closed, while captures already in the
/// kernel-wide table remain readable and exactly once releasable through the
/// serialized memory composition.
@safe
public struct KernelLargeRingPollComposition<
  M: MemoryCallMachine, Accounting: KernelLargeRingPollAccounting
>: KernelRingPollComposition where M: ChannelCallMachine {
  public typealias Memory = LargeRingChannelMemory<KernelLargeRingProcessMemory<M>>
  public typealias Transfers = KernelLargeRingTransferOwner<M>

  public let channels: UnsafePointer<KernelChannelSpace>
  public let routing: KernelCallRouting?

  private let objects: UnsafePointer<KernelObjectSpace>
  private let memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  private let captureSpace: UnsafePointer<ChannelCaptureSpace>
  private let outputSpace: UnsafePointer<ChannelOutputSpace>
  private let pinSpace: UnsafePointer<LargeChannelOutputPinningSpace>
  private let captureTable: UnsafeMutablePointer<MessageCaptureTable>
  private let precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>
  private let inputSlot: Int
  private let outputSlot: Int
  private let frameBase: UInt64
  private let mapping: LargeChannelOutputWindowMapping
  private let accounting: Accounting

  /// Make one polling context composition. All pointed-to spaces and cells
  /// are pinned initialized kernel storage for the kernel's life. `precapture`
  /// is exclusively this polling context's cell. Nil means a fixed slot or
  /// output-pin geometry is not valid for the directories.
  // Invariant: input/output slot and pin geometry validation is performed
  // once here and again by the directories at each lease; pointer pinning is
  // the caller's composition promise and is not inspectable here.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>,
    channels: UnsafePointer<KernelChannelSpace>,
    memorySpace: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    captureSpace: UnsafePointer<ChannelCaptureSpace>,
    outputSpace: UnsafePointer<ChannelOutputSpace>,
    pinSpace: UnsafePointer<LargeChannelOutputPinningSpace>,
    captureTable: UnsafeMutablePointer<MessageCaptureTable>,
    precapture: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>,
    inputSlot: Int, outputSlot: Int,
    frameBase: UInt64, mapping: LargeChannelOutputWindowMapping,
    routing: KernelCallRouting?, accounting: Accounting
  ) {
    let outputGeometry = unsafe outputSpace.pointee.geometry
    let inputSlots = unsafe captureSpace.pointee.geometry.slots
    let pinSlots = unsafe pinSpace.pointee.slots
    let pinFramesPerSlot = unsafe pinSpace.pointee.framesPerSlot
    guard inputSlot >= 0, inputSlot < inputSlots,
      outputSlot >= 0, outputSlot < outputGeometry.slots,
      pinSlots == outputGeometry.slots,
      pinFramesPerSlot == outputGeometry.byteFramesPerSlot + outputGeometry.nameFramesPerSlot
    else { return nil }
    unsafe self.objects = objects
    unsafe self.channels = channels
    unsafe self.memorySpace = memorySpace
    unsafe self.captureSpace = captureSpace
    unsafe self.outputSpace = outputSpace
    unsafe self.pinSpace = pinSpace
    unsafe self.captureTable = captureTable
    unsafe self.precapture = precapture
    self.inputSlot = inputSlot
    self.outputSlot = outputSlot
    self.frameBase = frameBase
    self.mapping = mapping
    self.routing = routing
    self.accounting = accounting
  }

  /// The memory-owner serialization this composition's transfer owner and
  /// memory operations share. Polling work that can touch user memory or
  /// captures must run beneath it; the dedicated-machine helper below is the
  /// production way to establish that order.
  // Invariant: construction only; `memorySpace` is the pinned space promised
  // to the initializer.
  @_semantics("tarwin.context.any")
  public var serialization: KernelLargeMessageSerialization<M> {
    unsafe KernelLargeMessageSerialization(space: memorySpace)
  }

  /// Wrap any polling machine in this composition's memory serialization.
  /// The wrapper's `withPolledPort` covers both the ring turn and the
  /// deferred channel drain it performs, while the leaf polling directory
  /// remains outside the sleeping memory mutex.
  // Invariant: no work happens here; the machine keeps its own ownership
  // promises and this composition supplies only the serialization edge.
  @_semantics("tarwin.context.any")
  public func serializedPollMachine<Machine: RingPollMachine>(
    _ machine: Machine
  ) -> KernelLargeRingPollMachine<M, Machine> {
    SerializedLargeRingPollMachine(machine: machine, serialization: serialization)
  }

  /// Construct the complete channel-aware polling machine of this dedicated
  /// polling context. The result joins the generic kernel ring adapter, the
  /// memory-manager-backed memory/transfer factories of this composition,
  /// and the memory serialization required whenever its turns prepare,
  /// consume or release large-message captures.
  // Invariant: `polling` is pinned kernel storage that outlives the result,
  // exactly as `KernelRingChannelPoller` requires. Construction alone holds
  // no process and consumes no ring record.
  @_semantics("tarwin.context.any")
  public func channelPollMachine(
    polling: UnsafePointer<KernelPollSpace>, cpu: UInt32, machine: M,
    settleLimit: Int = 64
  ) -> KernelLargeRingPollMachine<
    M, KernelRingChannelPoller<KernelRingChannelComposition<Self>>
  > {
    let channels = KernelRingChannelComposition(composition: self)
    let poller = unsafe KernelRingChannelPoller(
      polling: polling, cpu: cpu, machine: machine, channels: channels,
      settleLimit: settleLimit)
    return serializedPollMachine(poller)
  }

  /// Construct the copy-on-write transfer owner for one ring turn. A live
  /// target user map yields the complete capture implementation. If teardown
  /// reaches the map while the turn is in flight, the owner degrades only the
  /// capture edge: existing kernel-owned capture snapshots can still be read
  /// and released exactly once, while new captures fail closed. Teardown is
  /// therefore an ordinary refusal, never a polling-CPU trap.
  // Invariant: `calls` is the ring-turn context supplied by the generic ring
  // composition. `precapture` is this polling context's exclusive cell.
  @_semantics("tarwin.context.sleepable")
  public func transfers(for calls: KernelCallContext<M>) -> KernelLargeRingTransferOwner<M> {
    unsafe kernelLargeRingTransferOwner(
      calls: calls, memory: memorySpace, table: captureTable, precapture: precapture)
  }

  /// Memory for the ring-owner process as reached from this polling thread.
  /// The calling context deliberately pairs the target process with the
  /// polling machine. Input copies resolve mappings to memory objects; output
  /// copies enter the target memory composition and pin writable backing into
  /// the kernel output window. Neither direction depends on the polling CPU's
  /// active user translations.
  // Invariant: `process` is pinned for the ring operation by the generic ring
  // composition. Slot validity was proved by initialization; failure here is
  // therefore impossible unless the pinned directories were mutated outside
  // their ownership discipline.
  @_semantics("tarwin.context.any")
  public func memory(
    for process: UnsafeMutablePointer<ProcessCallState>, machine: M
  ) -> Memory {
    let objects = unsafe self.objects
    let calls = unsafe KernelCallContext(space: objects, process: process, machine: machine)
    let processMemory = unsafe KernelLargeRingProcessMemory<M>(
      calls: calls, space: memorySpace)
    guard let memory = unsafe Memory(
      memory: processMemory, userRange: machine.userRange,
      captureSpace: captureSpace, outputSpace: outputSpace, pinSpace: pinSpace,
      inputSlot: inputSlot, outputSlot: outputSlot,
      frameBase: frameBase, mapping: mapping)
    else {
      preconditionFailure("invalid pinned ring-polling memory geometry")
    }
    return memory
  }

  // Invariant: account selection is entirely the supplied ledger boundary;
  // this composition adds no fallback or mutation.
  @_semantics("tarwin.context.any")
  public func bufferAccount(for process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    unsafe accounting.bufferAccount(for: process)
  }
}
