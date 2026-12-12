import TarwinMM
import TarwinMMCalls
import TarwinMMVirt
import TarwinObject

extension KernelMemorySpace {
  /// Map `size` whole pages of the already-owned memory object `object`
  /// from byte `offset` into the live address space `map` names (decision
  /// MM-249), for a kernel subsystem that owns no Memory call of its own —
  /// the loader placing an image segment into the process it is building,
  /// or a process operation installing part of an address space outside the
  /// call layer. The contract is `Memory.map`'s own (Tarwin sections 13.2
  /// and 13.9), executed by the call layer's own map operation over the
  /// live space: write and execute never combine, the range is whole pages
  /// inside the object, the object allows the protection, the address is
  /// exactly `address` when one is given and otherwise drawn with the
  /// entropy rules of a hintless Memory map, ownership of the object range
  /// is announced before the mapping is placed and rolled back exactly when
  /// the placement fails, and a successful map moves the object into the
  /// internal ownership record, so a later unmap — the composition's own or
  /// the call layer's — destroys it when it is the last mapping.
  ///
  /// `rights` is the TarwinRights authority the mapping record carries:
  /// the most a later protection change may ever raise the range to,
  /// exactly as `Memory.map` derives it from the creator's handle.
  /// `guardBelow` and `guardAbove` are the whole-page guard intervals of
  /// the mapping extent, the form a thread stack or thread-control area
  /// needs; fixed placement must reserve the guards as part of the exact
  /// occupied extent, and dynamic placement excludes them from every later
  /// allocation exactly as the call layer's guard flags do. `noCommit` is
  /// recorded in the mapping-owned object record, so the backing
  /// commitment path refuses the memory exactly as it refuses a Memory
  /// object created NoCommit. The object is never consumed on failure —
  /// nil leaves ownership exactly where the caller had it and no mapping
  /// metadata changed — so a subsystem that fails to place a segment can
  /// destroy or reuse the object by its own rules.
  ///
  /// This is the one path composition code may map through. Inserting into
  /// `UserAddressSpace` directly bypasses the object-ownership record, the
  /// internal-object destruction the unmap paths rely on, the stored
  /// footprint of section 13.13 and the placement entropy of section 13.9,
  /// so the composition would leak objects nobody can destroy and place
  /// mappings predictably.
  ///
  /// The result is the base address of the placed mapping. The outer nil is
  /// a caller that may not sleep; the inner nil is every refusal
  /// `Memory.map` answers — a dead address-space name, a write-execute
  /// combination, an empty or misaligned range, a range outside the object,
  /// a protection the object disallows, an occupied fixed address or a
  /// full ownership record.
  // Invariant: `space` is the pinned memory space, the caller's promise, as
  // for `settle`; `machine` is composition-pinned for the kernel lifetime
  // by its own contract.
  @_semantics("tarwin.context.sleepable")
  public static func mapObject<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    object: MemoryObjectHandle, offset: UInt64, size: UInt64,
    protection: UInt64, rights: UInt64,
    guardBelow: UInt64 = 0, guardAbove: UInt64 = 0, noCommit: Bool = false,
    at address: UInt64? = nil, in map: UInt64, machine: M
  ) -> UInt64?? {
    return unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else { return nil }
      let calls = unsafe MemorySyncCalls(  // Invariant: `space` is the pinned memory space, alive for the kernel lifetime as for the function.
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      return calls.mapOwnedObjectInCaller(
        object, backing: nil, queryKoid: 0,
        objectOffset: offset, length: size, protectionBits: protection, rights: rights,
        fixed: address, hint: address ?? 0,
        guardBelow: guardBelow, guardAbove: guardAbove, noCommit: noCommit)
    }
  }
}
