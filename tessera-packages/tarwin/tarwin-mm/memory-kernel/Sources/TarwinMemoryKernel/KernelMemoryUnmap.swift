import TarwinMM
import TarwinMMCalls
import TarwinMMVirt
import TarwinObject

/// The context that unmaps or reprotects part of a live address space no
/// Memory call is running for (decisions MM-247 and MM-248). It is
/// `AddressSpaceTeardown`'s shape — there is no caller, so nothing here
/// resolves a handle, copies user memory or makes an object — except the
/// space is alive: translations of the range are genuinely published and
/// must leave the processors and every bound device before the mapping
/// metadata changes, exactly as `Memory.unmap` and `Memory.protect` revoke
/// them for a live caller.
@safe
struct LiveSpaceCallContext<M: MemoryCallMachine>: MemoryCallContext {
  let space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>
  let slot: Int
  let machine: M

  // Invariant: `space` is the pinned memory space the composition unmap was
  // entered on, whose serialized pass made this value and holds the memory
  // lock.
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
  func cloneMemoryObject(_ object: MemoryObjectHandle) -> MemoryObjectHandle? {
    memory.cloneObject(object)
  }
  func retire(_ object: UnsafePointer<ObjectHeader>) {}
  func destroyMemoryObject(_ object: MemoryObjectHandle) -> Bool { memory.destroyObject(object) }

  // A file object a mapping owned goes back to the machine it came from.
  func releaseFileBacking(_ backing: MemoryFileBacking) { machine.releaseFileBacking(backing) }

  // Invariant: As for the initializer; the slot is the unmap's alone.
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

  // Section 13.9's drawn placement entropy is the machine's, exactly as the
  // call context answers: a kernel subsystem mapping without a fixed
  // address gets the same unpredictable placement a Memory caller gets.
  func drawPlacementEntropy() -> UInt64? { machine.placementEntropy() }

  // Composition operations over a live space execute on behalf of the same
  // thread the machine observes. The call layer's placement scope therefore
  // reads the same firmware node as a caller-backed Memory context instead
  // of falling back to machine-wide placement for composition-initiated
  // backing.
  func firstTouchMemoryNode() -> Int? {
    firstTouchAllocationNode(of: machine, in: memory.objects)
  }

  // Section 13.6: the tables lose the range and every processor's cached
  // copy is gone before the mapping metadata changes. The space is alive,
  // so this is the real revocation the teardown context never needs.
  // Invariant: As for the initializer.
  func revokeCallerTranslations(base: UInt64, size: UInt64) -> Bool {
    revokeCallerTranslations(base: base, size: size, revocation: .all)
  }

  // Section 13.12's device invalidation names the same range because device
  // caches are not trusted to enumerate which authority they retained.
  // Invariant: As for the initializer.
  func revokeCallerTranslations(
    base: UInt64, size: UInt64, revocation: TranslationRevocation
  ) -> Bool {
    let page = UInt64(memory.objects.pageSize)
    guard size != 0, base <= UInt64.max - size, base % page == 0, size % page == 0 else {
      return false
    }
    let revoked = unsafe space.pointee.revokeRangeTranslations(  // Invariant: space is the pinned kernel memory space, alive for the kernel lifetime; the access is of its live state under the memory lock.
      slot: slot, base: base, size: size, revocation: revocation,
      translations: machine.translations
    ) { device, pasid, base, size in
      machine.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }
    if revoked, let director = unsafe machine.virtFaultDirector {  // Invariant: machine is composition-pinned, so the director pointer it answers names live pinned storage.
      unsafe space.pointee.noteRangeTranslationsRevoked(  // Invariant: as above; the director is used only under the memory lock.
        slot: slot, base: base, size: size, revocation: revocation,
        director: director.pointee)
    }
    return revoked
  }
}

extension KernelMemorySpace {
  /// Unmap exactly `[base, base + size)` of the live address space `map`
  /// names (decision MM-247), for a kernel subsystem that owns no Memory
  /// call of its own — the loader tearing image mappings down, or a process
  /// operation that releases part of an address space outside the call
  /// layer. The contract is `Memory.unmap`'s own (Tarwin sections 13.2,
  /// 13.5 and 13.6), executed by the call layer's own unmap operation over
  /// the live space: the range is whole pages, processor translations and
  /// every bound device's cached copies of them are revoked before any
  /// mapping metadata changes, each removed fragment is accounted to the
  /// address space's stored footprint and to the object ownership exactly
  /// as the fragments leave the index, reservations the range covers are
  /// released, and objects whose last mapping the unmap released are
  /// destroyed in the same serialization with their file backing released
  /// to the machine.
  ///
  /// This is the one path composition code may unmap through. Unmapping
  /// through `UserAddressSpace` directly bypasses the revocation proof, the
  /// stored footprint of section 13.13 and the retired-binding destruction
  /// the object ownership depends on, so the composition would keep charging
  /// memory nobody can reach and leaking backing nobody can destroy.
  ///
  /// `space` is the kernel's pinned memory space and `machine` its call
  /// machine, exactly as `settle` takes them. The result is nil when the
  /// caller is not a thread that may sleep, false when `map` names no live
  /// address space, the range is empty, misaligned or overflowing, or a
  /// translation owner or device refused the revocation — in the refusal
  /// case translations already withdrawn stay withdrawn, which only costs
  /// their owners a fault, but no mapping metadata has changed. True means
  /// the whole range is unmapped and released; a range over holes is the
  /// vacuous success `Memory.unmap` answers. When the machine carries a
  /// virt fault director, the exact reverse-index consumers of the range
  /// are retired with the same serialization as the table edits, so no
  /// in-flight directed fault can republish what the unmap withdrew.
  /// Footprint changes are queued for `takeFootprintChanges` as after every
  /// memory operation.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func unmapRange<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    base: UInt64, size: UInt64, in map: UInt64, machine: M
  ) -> Bool? {
    let unmapped: Bool? = unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else { return false }
      let unmap = unsafe MemorySyncCalls(  // Invariant: `space` is the pinned memory space, alive for the kernel lifetime as for the function.
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      return unmap.unmapEverything(base: base, length: size)
    }
    // Releasing the range can drop the last ownership of private backing.
    // That upward free-memory edge belongs to the same serialized threshold
    // baseline as allocation through a fault or Memory call.
    if unmapped != nil { sampleFreeMemoryPressure(machine) }
    return unmapped
  }

  /// Change the protection of exactly `[base, base + size)` of the live
  /// address space `map` names (decision MM-248), for a kernel subsystem
  /// that owns no Memory call of its own — the loader applying an image's
  /// segment protections after the copy-in, or a process operation that
  /// narrows part of an address space outside the call layer. The contract
  /// is `Memory.protect`'s own (Tarwin sections 13.2 and 13.5), executed by
  /// the call layer's own protect operation over the live space: the range
  /// is whole pages, write and execute never combine, every mapping record
  /// in the range carries the authority the new protection needs and the
  /// object underneath allows it, a hole in the range is refused rather
  /// than skipped, and only the translations of the authorities actually
  /// lost leave the processors and every bound device before the metadata
  /// changes — a protection that loses nothing publishes no revocation at
  /// all.
  ///
  /// This is the one path composition code may reprotect through, for the
  /// same reason as `unmapRange`: editing the mapping index directly
  /// bypasses the revocation proof, so a processor or device would keep a
  /// cached authority the metadata no longer grants. When the machine
  /// carries a virt fault director, the reverse-index consumers of a lost
  /// authority are narrowed or dropped with the table edits in the same
  /// serialization, so no in-flight directed fault can republish what the
  /// protection change withdrew.
  ///
  /// The result is nil when the caller is not a thread that may sleep,
  /// false when `map` names no live address space or `Memory.protect`
  /// refuses the range — an empty, misaligned or overflowing extent, a
  /// write-execute combination, a hole, a mapping without the authority or
  /// an object that disallows it — and false again, with nothing changed,
  /// when a translation owner or device refused a revocation the change
  /// needed. True means every mapping in the range carries the new
  /// protection.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func protectRange<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    base: UInt64, size: UInt64, protection: UInt64, in map: UInt64, machine: M
  ) -> Bool? {
    return unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else { return false }
      let protect = unsafe MemorySyncCalls(  // Invariant: as for `unmapRange`.
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      return protect.protectRangeInCaller(base: base, length: size, protection: protection)
    }
  }
}
