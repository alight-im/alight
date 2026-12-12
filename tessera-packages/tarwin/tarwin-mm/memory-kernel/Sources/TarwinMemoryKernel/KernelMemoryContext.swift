import KCore
import TarwinABI
import TarwinCallKernel
import TarwinMM
import TarwinMMCalls
import TarwinObject
import TarwinSync
import TarwinSyscall

/// The Memory calls' view of the kernel for one caller: its handle table
/// and user memory through the native call context, the kernel's Memory
/// objects through the memory space, and the caller's own address space.
/// A value of pointers; every use is inside `KernelMemorySpace.serialized`.
@safe
public struct KernelMemoryContext<M: MemoryCallMachine> {
  public let calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  let map: Int

  /// `space` is the pinned memory space of the kernel `calls` belongs to.
  /// nil when the calling process was not created over a live address space
  /// of that memory space.
  // Invariant: The caller's promise above, taken once; `calls.process` is
  // pinned storage the call context was promised.
  @_semantics("tarwin.context.any")
  public init?(calls: KernelCallContext<M>, space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>) {
    guard let name = unsafe calls.process.pointee.initialMap,
      let slot = unsafe space.pointee.slot(ofAddressSpace: name)
    else { return nil }
    self.calls = calls
    unsafe self.space = space
    self.map = slot
  }
}

extension KernelMemoryContext: MemoryCallContext {
  // Invariant: `space` is the pinned memory space the initializer was
  // promised; the memory lock, held by the call, makes the access exclusive.
  public var memory: MemoryComposition {
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe UnsafePointer(space.pointee.composition) }
    @_semantics("tarwin.context.any")
    nonmutating unsafeMutableAddress { unsafe space.pointee.composition }
  }

  // Invariant: `calls.space` and `calls.process` are pinned storage the call
  // context was promised; the read epoch keeps what the lookup finds mapped,
  // and the grant retains the header before it leaves the epoch.
  public func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
    var calls = calls
    var found = PinResult.invalidHandle
    calls.withRead { reader, _ in found = visit(reader) }
    return found
  }

  // Invariant: `calls.process` is pinned storage the call context was
  // promised.
  public func callerEntitlements() -> UInt64 {
    unsafe calls.machine.entitlements(of: calls.process)
  }

  // Invariant: `output` is the provider's kernel storage; the user address
  // goes only to the machine's fault-recoverable accessors after its logical
  // tag field has been removed, because range validation and the primitive
  // operate on architectural virtual addresses. Logical tag prevalidation
  // runs while this call already owns the memory serialization; backing
  // restoration never leaves that ownership.
  public func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    let count = output.count
    if count != 0, unsafe calls.machine.userMemoryTaggingActive(for: calls.process) {
      guard unsafe space.pointee.userCopyTagsValid(
        slot: map, pointer: address, length: count, write: false)
      else { return false }
    }
    var calls = calls
    let accessAddress = UInt64(HeapTags.untag(UInt(address)))
    return unsafe calls.readBytes(from: accessAddress, into: output)
  }

  // Invariant: As for `copyIn`; validation uses the write permission because
  // the machine primitive stores into user memory.
  public func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
    let count = input.count
    if count != 0, unsafe calls.machine.userMemoryTaggingActive(for: calls.process) {
      guard unsafe space.pointee.userCopyTagsValid(
        slot: map, pointer: address, length: count, write: true)
      else { return false }
    }
    var calls = calls
    let accessAddress = UInt64(HeapTags.untag(UInt(address)))
    return unsafe calls.writeBytes(to: accessAddress, from: input)
  }

  // Invariant: `space` and `calls.process` are pinned storage the
  // initializers were promised; the new header is this call's alone until
  // the handle is installed, and its creation reference is dropped exactly
  // once: the installed handle owns the object.
  public func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
    guard let header = unsafe space.pointee.createHeader(ownerJob: calls.process.pointee.job)
    else { return nil }
    let koid = unsafe header.pointee.koid
    var calls = calls
    let name: UInt64? = calls.withWriter { table, lifecycle in
      var installed: UInt64? = nil
      if case .installed(let name) = unsafe table.install(header, rights: rights) {
        installed = name
      }
      if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
      return installed
    }
    guard let name else { return nil }
    return (koid, name)
  }

  public func discardMintedMemory(_ handle: UInt64) -> Bool {
    var calls = calls
    return calls.withWriter { table, lifecycle in
      unsafe table.close(handle, retire: { unsafe lifecycle.retire($0) })  // Invariant: table and lifecycle are the live object table and lifecycle the writer scope borrowed; the handles closed and retired are live entries of each.
    }
  }

  // Invariant: The header is the pinned one the provider resolved.
  public func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? {
    unsafe calls.machine.acquireFileBacking(header)
  }

  public func releaseFileBacking(_ backing: MemoryFileBacking) {
    calls.machine.releaseFileBacking(backing)
  }

  public func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    memory.cloneObject(object)
  }

  public func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool {
    memory.destroyObject(object)
  }

  // Invariant: The header's last reference was just released by the caller.
  public func retire(_ object: UnsafePointer<ObjectHeader>) {
    var calls = calls
    calls.withRead { _, lifecycle in unsafe lifecycle.retire(object) }
  }

  // Invariant: `space` is the pinned memory space; `map` is the caller's
  // live address space, which stays live while a thread of its process runs.
  public func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    unsafe space.pointee.withAddressSpace(map, body)
  }

  // Invariant: As for `withCallerSpace`.
  public func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64)
    -> Bool
  {
    unsafe space.pointee.objectRangeIsMapped(object, offset: offset, length: length)
  }

  // Invariant: As for `withCallerSpace`.
  public func mappingAdded(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) -> Bool {
    unsafe space.pointee.noteMapping(object, space: map, offset: offset, bytes: bytes)
  }

  // Invariant: As for `withCallerSpace`.
  public func mappingRemoved(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) {
    unsafe space.pointee.noteUnmapping(object, space: map, offset: offset, bytes: bytes)
  }

  // Section 13.6: the tables lose the range and every processor's cached
  // copy is gone before the mapping metadata changes.
  public func revokeCallerTranslations(base: UInt64, size: UInt64) -> Bool {
    revokeCallerTranslations(base: base, size: size, revocation: .all)
  }

  // Section 13.4: only the authority the protection change withdraws is
  // revoked; the read translation it preserves stays usable. Section 13.12's
  // device invalidation still names the same range because device caches are
  // not trusted to enumerate which authority they retained.
  public func revokeCallerTranslations(
    base: UInt64, size: UInt64, revocation: TranslationRevocation
  ) -> Bool {
    let page = UInt64(memory.objects.pageSize)
    guard size != 0, base <= UInt64.max - size, base % page == 0, size % page == 0 else {
      return false
    }
    let revoked = unsafe space.pointee.revokeRangeTranslations(  // Invariant: space is the pinned kernel memory space, alive for the kernel lifetime; the access is of its live state.
      slot: map, base: base, size: size, revocation: revocation,
      translations: calls.machine.translations
    ) { device, pasid, base, size in
      calls.machine.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }
    if revoked, let director = unsafe calls.machine.virtFaultDirector {  // Invariant: calls.machine is the pinned call machine state, alive for the kernel lifetime.
      unsafe space.pointee.noteRangeTranslationsRevoked(  // Invariant: space is the pinned kernel memory space, alive for the kernel lifetime; the access is of its live state.
        slot: map, base: base, size: size, revocation: revocation,
        director: director.pointee)
    }
    return revoked
  }

  /// The object-range revocation edge used before backing copy,
  /// cache-policy mutation and copy-on-write snapshot authority changes. CPU
  /// table removal and shared-virtual device invalidation are one serialized
  /// proof. False means some translation owner refused; authority already
  /// withdrawn remains withdrawn and may be republished only by later faults.
  ///
  /// Invariant: As for `withCallerSpace`.
  public func revokeTranslations(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle,
    offset: UInt64, length: UInt64
  ) -> Bool {
    let page = UInt64(memory.objects.pageSize)
    guard length != 0, offset <= UInt64.max - length, offset % page == 0, length % page == 0,
      (offset + length) / page <= UInt64(Int.max)
    else { return false }
    return unsafe space.pointee.revokeTranslations(
      revocation, of: object, pageRange: Int(offset / page)..<Int((offset + length) / page),
      translations: calls.machine.translations,
      director: calls.machine.virtFaultDirector,
      invalidateDevice: { device, pasid, base, size in
        calls.machine.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      })
  }

  /// Revoke write authority alone through the joint CPU/device object-range
  /// edge, as copy-on-write snapshotting requires.
  ///
  /// Invariant: As for `withCallerSpace`.
  public func revokeWritableTranslations(
    of object: MemoryObjectHandle, offset: UInt64, length: UInt64
  ) -> Bool {
    revokeTranslations(.write, of: object, offset: offset, length: length)
  }

  // The pages lose their frames: no address space keeps a translation of
  // them, through this object or one that shares its frames.
  // Invariant: As for `withCallerSpace`.
  public func decommitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard
      unsafe space.pointee.revokeTranslations(
        .all, of: object, pageRange: pageRange, translations: calls.machine.translations,
        director: calls.machine.virtFaultDirector,
        invalidateDevice: { device, pasid, base, size in
          calls.machine.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
        })
    else { return false }
    return memory.decommitObject(object, pageRange: pageRange)
  }

  // A write through the handle copies a frame the page shares with a
  // snapshot, as a write fault does; translations of the old frame go
  // first. The work is the pages written.
  // Invariant: As for `withCallerSpace`.
  public func writeMemoryObject(
    _ object: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer
  ) -> Bool {
    let size = memory.objects.pageSize
    let inputCount = input.count
    if offset >= 0, inputCount != 0, inputCount <= Int.max - offset {
      var page = offset / size
      let end = (offset + inputCount - 1) / size
      while page <= end {
        if memory.objects.faultBacking(object, page: page) == .copyOnWrite,
          unsafe !space.pointee.revokeTranslations(
            .all, of: object, pageRange: page..<page + 1,
            translations: calls.machine.translations,
            director: calls.machine.virtFaultDirector,
            invalidateDevice: { device, pasid, base, size in
              calls.machine.invalidateDeviceTranslations(
                device: device, pasid: pasid, base: base, size: size)
            })
        {
          return false
        }
        page += 1
      }
    }
    return unsafe memory.writeObject(object, offset: offset, from: input)
  }

  public func drawPlacementEntropy() -> UInt64? { calls.machine.placementEntropy() }

  /// The caller thread's current first-touch node. Channel capture and large
  /// message transfer use the memory context outside the Memory provider's
  /// whole-call placement scope, so the context itself carries exactly the
  /// same machine topology derivation for those backing operations.
  public func firstTouchMemoryNode() -> Int? {
    firstTouchAllocationNode(of: calls.machine, in: memory.objects)
  }
}

/// The context that takes a dead address space down: `Memory.unmap`'s
/// accounting over an address space no process names any more. There is no
/// caller, so nothing here resolves a handle, copies user memory or makes
/// an object; unmapping asks for none of that.
@safe
struct AddressSpaceTeardown<M: MemoryCallMachine>: MemoryCallContext {
  let space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  let slot: Int
  let machine: M

  // Invariant: `space` is the pinned memory space, whose settle pass made
  // this value and holds the memory lock.
  @_semantics("tarwin.context.any")
  init(space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>, slot: Int, machine: M) {
    unsafe self.space = space
    self.slot = slot
    self.machine = machine
  }

  // Invariant: As for the initializer.
  var memory: MemoryComposition {
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe UnsafePointer(space.pointee.composition) }
    @_semantics("tarwin.context.any")
    nonmutating unsafeMutableAddress { unsafe space.pointee.composition }
  }

  func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult { .invalidHandle }
  func callerEntitlements() -> UInt64 { 0 }
  func copyIn(address: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool { false }
  func copyOut(address: UInt64, from input: UnsafeRawBufferPointer) -> Bool { false }
  func mintMemory(rights: UInt64) -> (koid: UInt64, handle: UInt64)? { nil }
  func discardMintedMemory(_ handle: UInt64) -> Bool { false }
  func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? { nil }
  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? { nil }
  func retire(_ object: UnsafePointer<ObjectHeader>) {}
  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool { memory.destroyObject(object) }

  // A file object a mapping owned goes back to the machine it came from.
  func releaseFileBacking(_ backing: MemoryFileBacking) { machine.releaseFileBacking(backing) }

  // Invariant: As for the initializer; the slot is the settle pass's alone.
  func withCallerSpace<R>(_ body: (borrowing UserAddressSpace) -> R) -> R {
    unsafe space.pointee.withAddressSpace(slot, body)
  }
  // Invariant: As for `withCallerSpace`.
  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    unsafe space.pointee.objectRangeIsMapped(object, offset: offset, length: length)
  }
  // Invariant: As for `withCallerSpace`.
  func mappingAdded(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) -> Bool {
    unsafe space.pointee.noteMapping(object, space: slot, offset: offset, bytes: bytes)
  }
  // Invariant: As for `withCallerSpace`.
  func mappingRemoved(_ object: MemoryObjectHandle, offset: UInt64, bytes: UInt64) {
    unsafe space.pointee.noteUnmapping(object, space: slot, offset: offset, bytes: bytes)
  }
}

/// The Memory system calls of a kernel on the native call context: the
/// calls of TarwinMMCalls, each run over the caller's own address space
/// with the memory lock held, after what earlier closes and exits queued
/// has been taken down.
@safe
public struct KernelMemoryCalls<M: MemoryCallMachine>: CallProvider {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>

  /// `space` is the pinned memory space of the kernel `calls` belongs to.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(calls: KernelCallContext<M>, space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>) {
    self.calls = calls
    unsafe self.space = space
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    memoryCallArgumentCount(number)
  }

  // Invariant: `destination` is the dispatcher's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe calls.readWords(from: address, into: destination)
  }

  // Invariant: `space` is the pinned memory space the initializer was
  // promised; `words` is the dispatcher's argument block.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    let machine = calls.machine
    unsafe KernelMemorySpace.settle(space, machine: machine)
    let calls = calls
    let result: CallResult? = unsafe space.pointee.serialized {
      // A process that was not created over an address space of this kernel
      // has nothing a Memory call could act on. The name is resolved under
      // the lock: an address space is taken down only by its holder.
      guard let context = unsafe KernelMemoryContext(calls: calls, space: space) else {
        return CallResult(status: syscallStatus(90, 1))
      }
      let allocationNode = firstTouchAllocationNode(of: machine, in: context.memory.objects)
      // Every ordinary backing allocation made by the synchronous call —
      // eager population, commit, object I/O restoration and private copy
      // materialization — is first touch by this caller. Keep the hint
      // scoped to the serialized call so backing helpers need no placement
      // parameter in their own public contracts.
      let answer = context.memory.objects.withAllocationNode(allocationNode) {
        var provider = MemorySyncCalls(context)
        return unsafe provider.invoke(number: number, words: words)
      }
      // The call's serialized edge is also the memory owner's exact threshold
      // edge. Sampling before this serialization is released means a mutation
      // cannot cross a pressure boundary and then be hidden behind another
      // thread's sample; `sampleFreeMemory` re-enters the lock rather than
      // sleeping because this thread already owns it. Compositions without a
      // pressure object keep the historical manual `kick` contract.
      if let pressure = machine.memoryPressureForFreeMemoryObservation {
        _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: pressure is the machine's pinned pressure object, alive for the kernel lifetime; this thread already holds the memory lock whose serialized state the observation samples.
      }
      return answer
    }
    // A call that dropped the last reference to an object queued it. Settle
    // that teardown before publishing the call's footprint consequences; the
    // settle path itself samples this second memory-mutation edge through
    // the machine's pressure object.
    unsafe KernelMemorySpace.settle(space, machine: machine)
    unsafe space.pointee.takeFootprintChanges { slot, map, bytes in
      machine.memoryFootprintChanged(slot: slot, addressSpace: map, bytes: bytes)
    }
    return result ?? CallResult(status: syscallStatus(90, 1))
  }
}
