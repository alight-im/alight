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
  /// exactly `address` when one is given, dynamic placement treats a nonzero
  /// `hint` as the lowest byte the mapping accepts exactly as `Memory.map`
  /// does (decision MM-263), and a zero hint uses the entropy rules of a
  /// hintless Memory map. Ownership of the object range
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
  /// allocation exactly as the call layer's guard flags do. `hugePages` is
  /// `Memory.map`'s advisory large-page preference: it is preserved in the
  /// mapping record and query answer without changing backing, protection,
  /// or placement contract (decision MM-262). `noCommit` is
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
    guardBelow: UInt64 = 0, guardAbove: UInt64 = 0,
    hugePages: Bool = false, noCommit: Bool = false,
    hint: UInt64 = 0, at address: UInt64? = nil, in map: UInt64, machine: M
  ) -> UInt64?? {
    return unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else { return nil }
      let calls = unsafe MemorySyncCalls(  // Invariant: `space` is the pinned memory space, alive for the kernel lifetime as for the function.
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      return calls.mapOwnedObjectInCaller(
        object, backing: nil, queryKoid: 0,
        objectOffset: offset, length: size, protectionBits: protection, rights: rights,
        fixed: address, hint: address ?? hint,
        guardBelow: guardBelow, guardAbove: guardAbove,
        hugePages: hugePages, noCommit: noCommit)
    }
  }

  /// Map `size` whole pages of the already-acquired stable file backing
  /// `backing` from byte `offset` into the live address space `map` names
  /// (decision MM-261), for a kernel subsystem that owns no File handle or
  /// Memory call of its own. The storage owner has already pinned the file's
  /// stable pager snapshot; this operation turns that acquisition into the
  /// size-rounded file memory object and mapping ownership `Memory.map`
  /// creates, without inventing a user handle, a user pointer, or a second
  /// storage reference.
  ///
  /// The contract is the file branch of `Memory.map`, executed by the call
  /// layer over the live space: write and execute never combine, every range
  /// is whole pages inside the file object's rounded extent, shared writable
  /// mappings require write authority while a private copy does not, a
  /// private mapping clones the whole file object so pager-hole offsets stay
  /// object-relative, `hugePages` is the same advisory large-page preference
  /// the mapping record and query answer preserve, fixed placement still
  /// requires the composition reservation, dynamic placement treats `hint`
  /// as only a lowest
  /// acceptable byte and uses the entropy draw of section 13.9 when it is
  /// zero (`hint` is meaningless once `address` makes placement fixed), and
  /// rollback destroys or retains every unpublished object
  /// through the same internal cleanup ownership as the caller operation.
  /// `rights` is the TarwinRights authority the mapping record carries, not
  /// a handle revalidation: read, write and execute are the maximum
  /// authorities later protection changes may use. `queryKoid` is the File
  /// koid `Memory.query` should report when the composition has one, or zero
  /// when the backing is purely internal.
  ///
  /// Once the operation executes it consumes the backing acquisition on
  /// every success or refusal, exactly as a File-backed `Memory.map` consumes
  /// the acquisition it made: the caller must not release it afterwards. On
  /// success the internal mapping-owned record carries it until the final
  /// mapped byte is unmapped; on failure it is either released immediately or
  /// retained only by a zero-byte cleanup record that later serialized
  /// cleanup drains. If the outer result is nil because the caller may not
  /// sleep, the operation never executed and the caller still owns the
  /// acquisition. The inner nil is every refusal of the file-backed map:
  /// a dead address-space name, invalid geometry or authority, unavailable
  /// placement entropy, object or internal-record exhaustion, an occupied
  /// fixed address, or a mapping ownership refusal.
  // Invariant: as for `mapObject`; `backing` is one live acquisition the
  // caller transfers to this operation when it executes.
  @_semantics("tarwin.context.sleepable")
  public static func mapFile<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    backing: MemoryFileBacking, offset: UInt64, size: UInt64,
    protection: UInt64, rights: UInt64, privateMapping: Bool = false,
    queryKoid: UInt64 = 0, guardBelow: UInt64 = 0, guardAbove: UInt64 = 0,
    hugePages: Bool = false, hint: UInt64 = 0, at address: UInt64? = nil,
    in map: UInt64, machine: M
  ) -> UInt64?? {
    return unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else {
        machine.releaseFileBacking(backing)
        return nil
      }
      let calls = unsafe MemorySyncCalls(  // Invariant: `space` is the pinned memory space, alive for the kernel lifetime as for the function.
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      return calls.mapFileBackingInCaller(
        backing: backing, queryKoid: queryKoid,
        objectOffset: offset, length: size, protectionBits: protection, rights: rights,
        privateMapping: privateMapping, fixed: address, hint: address ?? hint,
        guardBelow: guardBelow, guardAbove: guardAbove, hugePages: hugePages)
    }
  }
}
