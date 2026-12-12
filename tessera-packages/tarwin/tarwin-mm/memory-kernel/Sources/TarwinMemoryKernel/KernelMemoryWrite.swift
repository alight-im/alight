import TarwinMM
import TarwinMMCalls
import TarwinMMVirt
import TarwinObject

// The memory space's own population path for composition-owned objects
// (decision MM-251). `Memory.write` is a call a process makes on a handle;
// the kernel subsystems that fill memory nobody has yet run — the loader
// copying an image's segment bytes into the object it just placed, exactly
// the copy-in `protectRange`'s contract speaks of — own no such call. What
// they may never do is write through the object space directly: a write
// into a page whose frame a copy-on-write snapshot shares must first take
// every published translation of the old frame off every processor and
// every bound device, because the write separates the frame and a cached
// translation of it would let its owner keep reading — or the snapshot's
// owner keep writing through — storage the object no longer owns. This
// file is the one path composition code may populate through.

extension KernelMemorySpace {
  /// Write `input`'s bytes into the already-owned memory object `object`
  /// at byte `offset` (decision MM-251), for a kernel subsystem that owns
  /// no Memory call of its own. The contract is `Memory.write`'s own
  /// (Tarwin sections 13.2 and 13.5) minus the caller mechanics a
  /// composition has no use for — there is no handle to resolve, no rights
  /// word to check because the composition is the authority they gate, and
  /// no user memory to copy through because the bytes are already the
  /// kernel's. Everything behavioral stands: the range must lie inside the
  /// object, every page written must permit writing, and before any byte
  /// moves, every page whose frame a copy-on-write snapshot shares loses
  /// every published translation of the old frame — through every object
  /// that shares it, on every processor and every bound device, with the
  /// directed reverse-index consumers retired in the same serialization
  /// when the machine carries a virt fault director. A refused translation
  /// or device invalidation fails the operation before any byte is written:
  /// unlike the chunked caller path, which can leave earlier chunks copied,
  /// the composition write is one pre-pass over the whole range followed by
  /// one object write, so revocation refusal never observes partial content.
  /// Backing materialized or restored by the write is first touch by the
  /// thread executing this composition operation: when firmware topology is
  /// installed, the machine's current processor chooses its memory node for
  /// exactly this serialized write, as it already does for the caller-backed
  /// `Memory.write` path.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false for every refusal — a range outside the object, a page that
  /// refuses writing, a translation owner or device refusing a revocation
  /// the separation needed, or the object write's own refusal. True means
  /// exactly `input.count` bytes were written.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract; `input` is the caller's storage, valid for its
  // count for the duration of the call.
  @_semantics("tarwin.context.sleepable")
  public static func writeObject<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    object: MemoryObjectHandle, offset: Int, from input: UnsafeRawBufferPointer, machine: M
  ) -> Bool? {
    let written: Bool? = unsafe space.pointee.serialized {
      let size = unsafe space.pointee.memory.objects.pageSize
      let inputCount = input.count
      if offset >= 0, inputCount != 0, inputCount <= Int.max - offset {
        let first = offset / size
        let last = (offset + inputCount - 1) / size
        // The caller-write validation is the call layer's own: the range is
        // inside the object and every page permits writing before anything
        // is revoked or written.
        guard
          unsafe space.pointee.memory.objects.permitsWriting(object, pageRange: first..<(last + 1))
        else { return false }
        var page = first
        while page <= last {
          if unsafe space.pointee.memory.objects.faultBacking(object, page: page) == .copyOnWrite {
            // Invariant: as for the function; the revocation is of the
            // memory space's own live state under the memory lock.
            let revoked = unsafe space.pointee.revokeTranslations(
              .all, of: object, pageRange: page..<page + 1,
              translations: machine.translations,
              director: machine.virtFaultDirector,
              invalidateDevice: { device, pasid, base, size in
                machine.invalidateDeviceTranslations(
                  device: device, pasid: pasid, base: base, size: size)
              })
            guard revoked else { return false }
          }
          page += 1
        }
      }
      let allocationNode = unsafe firstTouchAllocationNode(  // Invariant: as for the function; topology is immutable composition state read under the memory lock.
        of: machine, in: space.pointee.memory.objects)
      // Invariant: as for the function; the write is of the composition's
      // own live state under the memory lock, and the first-touch node hint
      // is installed only for this serialized backing mutation.
      return unsafe space.pointee.memory.objects.withAllocationNode(allocationNode) {
        unsafe space.pointee.memory.writeObject(object, offset: offset, from: input)  // Invariant: as above; the write is of live object state under the memory lock.
      }
    }
    // Restoration or copy-on-write separation inside the composition write
    // is backing allocation even when the write itself later refuses. Sample
    // every completed serialized attempt, not only success.
    if written != nil { sampleFreeMemoryPressure(machine) }
    return written
  }
}
