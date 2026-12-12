import TarwinMM
import TarwinMMCalls

// The memory space's own fixed-address reservations (decision MM-254).
// `Memory.reserve` is a call a process makes when it wants the kernel to
// choose a free extent; the kernel subsystems that build or roll back an
// address space — the loader fixing an image's segments where the image
// format places them, then unwinding that layout when a later load step
// refuses — own no such call and cannot use a hint anyway. A fixed
// mapping is valid only inside a reservation, so without this path the
// composition-direct map operation would depend on a caller operation the
// composition by definition does not have.

extension KernelMemorySpace {
  /// Reserve exactly `[base, base + size)` in the live address space `map`
  /// names (decision MM-254), for a kernel subsystem that owns no Memory
  /// call of its own. The reservation itself owns no object and publishes
  /// no translation: it only authorizes later fixed mappings inside it
  /// and excludes the range from dynamic placement, exactly as the
  /// fixed-address interval primitive `Memory.reserve` uses after
  /// placement. The range is whole pages inside the user region, neither
  /// occupied nor already reserved, and bounded by the address space's
  /// reservation storage.
  ///
  /// This is the one path composition code may make a fixed reservation
  /// through. Writing reservation records directly would bypass the
  /// interval index that fixed mapping validation and dynamic placement
  /// share, so a later mapping could be admitted over memory the index
  /// excludes, or dynamic placement could choose memory the composition
  /// believes it reserved.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false when `map` names no live address space, the range is empty,
  /// misaligned, overflowing or outside the user region, any part is
  /// occupied or reserved, or reservation storage is full. True means the
  /// exact interval is reserved until mappings consume parts of it or
  /// `unreserveRange` releases it empty.
  // Invariant: the memory lock makes the address-space slot and its
  // reservation storage exclusive, as for every memory-space mutation.
  @_semantics("tarwin.context.sleepable")
  public func reserveRange(base: UInt64, size: UInt64, in map: UInt64) -> Bool? {
    return serialized {
      guard let slot = slot(ofAddressSpace: map) else { return false }
      return withAddressSpace(slot) { $0.reserve(base: base, size: size) }
    }
  }

  /// Release the empty reservation whose exact base is `base` in the live
  /// address space `map` names (decision MM-254). This is the rollback
  /// edge of `reserveRange`: the loader or process operation uses it when
  /// the layout step that needed the reservation fails before any mapping
  /// consumes it. A reservation with any mapping left is not released,
  /// because unmapping owns the transformation and eventual release of
  /// reservation fragments once mappings exist.
  ///
  /// The result is nil when the caller is not a thread that may sleep and
  /// false when `map` names no live address space, no reservation starts
  /// exactly at `base`, or that reservation still contains a mapping.
  /// True means the interval is neither reserved nor excluded from
  /// dynamic placement any more.
  // Invariant: as for `reserveRange`.
  @_semantics("tarwin.context.sleepable")
  public func unreserveRange(base: UInt64, in map: UInt64) -> Bool? {
    return serialized {
      guard let slot = slot(ofAddressSpace: map) else { return false }
      return withAddressSpace(slot) { $0.unreserve(base: base) }
    }
  }

  /// Reserve `size` whole pages of the live address space `map` names at an
  /// address the kernel chooses (decision MM-260), for a kernel subsystem
  /// that owns no Memory reserve call of its own. This is the dynamic half
  /// of the composition reservation primitive: fixed image and layout work
  /// uses `reserveRange`, while a loader or process operation that needs an
  /// empty extent before it knows where the extent may live uses this path.
  /// `alignment` is `Memory.reserve`'s exact power-of-two byte alignment and
  /// `hint` its exact lowest acceptable byte; a zero hint uses the
  /// entropy-backed ordinary-region draw of section 13.9 through `machine`.
  ///
  /// Placement and validation are the call layer's own rather than a second
  /// search: the length is nonzero and whole pages, the alignment is a
  /// nonzero power-of-two multiple of the architecture page size, a nonzero
  /// hint is only a floor, the ordinary mapping region is the only region
  /// considered, and the result is installed as one reservation record. The
  /// reservation itself owns no object and publishes no translation; it
  /// authorizes later fixed mappings and excludes dynamic placement exactly
  /// as a caller-made reservation does.
  ///
  /// The outer result is nil when the caller is not a thread that may
  /// sleep. The inner result is nil when `map` names no live address space,
  /// entropy needed for a zero hint is unavailable, validation refuses the
  /// extent, no gap satisfies it, or reservation storage is full. Nothing is
  /// reserved then. A success is the exact base to pass to fixed mappings or
  /// to `unreserveRange` while the reservation remains empty.
  // Invariant: the memory lock makes the address-space slot, placement
  // entropy request and reservation storage exclusive, as for every
  // memory-space mutation.
  @_semantics("tarwin.context.sleepable")
  public static func reserveDynamicRange<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>,
    size: UInt64, alignment: UInt64, hint: UInt64 = 0,
    in map: UInt64, machine: M
  ) -> UInt64?? {
    return unsafe space.pointee.serialized {
      guard let slot = unsafe space.pointee.slot(ofAddressSpace: map) else { return nil }
      let calls = unsafe MemorySyncCalls(
        LiveSpaceCallContext(space: space, slot: slot, machine: machine))
      return calls.reserveDynamicallyInCaller(length: size, alignment: alignment, hint: hint)
    }
  }
}
