import TarwinMM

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
}
