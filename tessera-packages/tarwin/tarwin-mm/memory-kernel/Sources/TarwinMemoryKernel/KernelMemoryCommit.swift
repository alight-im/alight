import TarwinMM
import TarwinMMCalls
import TarwinMMVirt
import TarwinObject

// The memory space's own backing-commitment paths for live address spaces
// (decisions MM-252 and MM-253). `Memory.commit` and `Memory.decommit` are
// calls a process makes on addresses it can name; the kernel subsystems
// that prepare or dismantle process memory — the loader committing the
// pages an entry image must not fault for, or a process operation
// releasing backing while the process remains live — own no such call.
// They may nevertheless never edit object backing through the object
// space directly: decommit must first withdraw every processor and device
// consumer of the frames through every object that shares them, or a
// cached translation would keep observing storage the object has released
// and later reissued.

extension LiveSpaceCallContext {
  /// Object-scoped decommit for the composition-direct paths, routed to
  /// the same frame-sharer revocation edge as the caller-backed memory
  /// context. The caller-range revocation that `Memory.decommit` performs
  /// first is not sufficient here or there: a shared slice or a second
  /// address space can publish the same frame, and releasing backing while
  /// either consumer retains it would reissue storage underneath a live
  /// translation.
  // Invariant: `space` is the pinned kernel memory space, alive for the
  // kernel lifetime; the access is of its live state under the memory lock.
  func decommitMemoryObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    guard
      unsafe space.pointee.revokeTranslations(
        .all, of: object, pageRange: pageRange, translations: machine.translations,
        director: machine.virtFaultDirector,
        invalidateDevice: { device, pasid, base, size in
          machine.invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
        })
    else { return false }
    return memory.decommitObject(object, pageRange: pageRange)
  }
}

extension KernelMemorySpace {
  /// Commit the backing of exactly `[base, base + size)` of the live
  /// address space `map` names (decision MM-252), for a kernel subsystem
  /// that owns no Memory call of its own. The contract is
  /// `Memory.commit`'s own (Tarwin sections 13.2 and 13.5), executed by
  /// the call layer's own commit operation over the live space: the range
  /// is whole pages, a hole refuses the operation before backing changes,
  /// memory whose creation or mapping forbids commit refuses it, and every
  /// page the operation reports committed is resident when it returns.
  /// Resource exhaustion can leave earlier fragments committed, exactly as
  /// the caller operation can; the composition path deliberately preserves
  /// that accounting rather than inventing a second backing transaction
  /// the Memory call contract does not have.
  ///
  /// This is the one path composition code may commit a user mapping
  /// through. Committing object pages directly would bypass the range's
  /// mapping validation and the no-commit ownership the object record
  /// carries, so memory a caller or the loader explicitly left
  /// demand-paged could silently become wired resident memory.
  ///
  /// The result is nil when the caller is not a thread that may sleep,
  /// false when `map` names no live address space or `Memory.commit`
  /// refuses the range — an empty, misaligned or overflowing extent, a
  /// hole, forbidden memory, missing object state or exhausted backing —
  /// and true when every page of the range is resident.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func commitRange<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    base: UInt64, size: UInt64, in map: UInt64, machine: M
  ) -> Bool? {
    let committed: Bool? = unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else { return false }
      let commit = unsafe MemorySyncCalls(  // Invariant: `space` is the pinned memory space, alive for the kernel lifetime as for the function.
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      let allocationNode = unsafe firstTouchAllocationNode(  // Invariant: as above; topology is immutable composition state read under the memory lock.
        of: machine, in: space.pointee.memory.objects)
      // Explicit commitment is first touch by the thread that asked for it,
      // exactly as a fault or caller write is. Keep the node hint scoped to
      // this serialized backing operation rather than inventing a second
      // placement contract for composition-owned commit.
      return unsafe space.pointee.memory.objects.withAllocationNode(allocationNode) {  // Invariant: as above; the scoped hint lives only inside this memory serialization.
        unsafe commit.commitRangeInCaller(base: base, length: size)  // Invariant: as above; the context only names pinned state under the memory lock.
      }
    }
    // Even a refused commit can have restored backing for an earlier fragment
    // before the refusal; the threshold sample belongs to the completed
    // serialized attempt rather than to success alone.
    if committed != nil { sampleFreeMemoryPressure(machine) }
    return committed
  }

  /// Decommit the backing of exactly `[base, base + size)` of the live
  /// address space `map` names (decision MM-253), for a kernel subsystem
  /// that owns no Memory call of its own. The contract is
  /// `Memory.decommit`'s own (Tarwin sections 13.2, 13.5 and 13.6),
  /// executed by the call layer's own decommit operation over the live
  /// space: the range is whole pages, a hole or a mapping without write
  /// authority refuses before backing changes, the caller's published
  /// translations leave first, and before any backing is released every
  /// remaining consumer of those frames leaves every processor and every
  /// bound device through every object that shares them. When the machine
  /// carries a virt fault director the directed reverse-index consumers
  /// are retired in the same serialization, so no in-flight fault can
  /// republish storage the operation is about to release. A successful
  /// decommit makes a later read fault produce zeroes rather than the
  /// released bytes.
  ///
  /// The malformed-range, hole and write-authority refusals are before any
  /// backing mutation. A translation owner or device refusing revocation
  /// releases no backing of the fragment it refuses, and backing ownership
  /// of that fragment is unchanged so a later fault republishes exactly
  /// its old contents; earlier fragments can already have been released,
  /// exactly as the caller operation's fragment accounting permits.
  /// Translations already withdrawn stay withdrawn, which only costs their
  /// owners a fault.
  ///
  /// This is the one path composition code may decommit a user mapping
  /// through. Releasing object backing directly would bypass both the
  /// write-authority rule and the cross-object translation withdrawal, so
  /// a processor or device could keep reading — or a shared writable
  /// consumer keep changing — storage after the object had freed and
  /// reissued it.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false for every refusal above. True means every page in the range has
  /// been decommitted under `Memory.decommit`'s accounting.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func decommitRange<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    base: UInt64, size: UInt64, in map: UInt64, machine: M
  ) -> Bool? {
    let decommitted: Bool? = unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else { return false }
      let decommit = unsafe MemorySyncCalls(  // Invariant: as for `commitRange`.
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      return unsafe decommit.decommitRangeInCaller(base: base, length: size)  // Invariant: as above; the context only names pinned state under the memory lock.
    }
    // Released backing is the upward half of the same threshold edge. A
    // fragment refusal can also follow earlier released fragments, so every
    // completed serialized attempt is sampled.
    if decommitted != nil { sampleFreeMemoryPressure(machine) }
    return decommitted
  }
}
