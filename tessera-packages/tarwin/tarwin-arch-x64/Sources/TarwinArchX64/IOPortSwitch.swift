/// The x64 per-thread I/O permission switch (Tarwin §19.2's x64 port-facing
/// machine evidence, continued from `IOPermissions.swift`). A thread's port
/// rights are its 8,192-byte permission bitmap in pinned storage the
/// composition owns; the CPU that runs the thread executes user port accesses
/// against the bitmap inside its own complete task-state segment. The context
/// switch therefore has to publish the incoming thread's rights into the
/// CPU's TSS before that thread may return to ring three.
///
/// The naive publication copies 8,192 bytes on every thread switch. That cost
/// is wrong for Tarwin: port-owning threads are rare signed driver services,
/// while the overwhelmingly common thread owns no port at all. The
/// architecture gives the switch a cheaper exact form because the I/O-map
/// base in TSS bytes 102...103 is itself architectural state: when the base
/// is greater than or equal to the TSS descriptor limit the processor
/// consults no bitmap and refuses every user port access at IOPL zero. A
/// thread with no rights is therefore installed by a single two-byte store
/// of the deny-all base, with no copy at all, and only a port-owning thread
/// pays the bitmap copy. The activation write is the last mutation of an
/// install, so the hardware-visible state is always either the complete
/// previous state or the complete new one.
///
/// IOPL is not part of this machinery: Tarwin user frames resume only with
/// IOPL zero (proven by `X64TrapFrame.canResumeUser`), so the bitmap decision
/// is never bypassed by the frame's privilege shape, and no composition
/// publication may depend on a nonzero IOPL.
///
/// What remains composition work: which thread owns which ports (the device
/// slot contract), the per-thread bitmap storage's lifetime and pinning, and
/// the serialization of this operation inside the context switch. This file
/// owns only the architecture-exact TSS state transitions.

/// The only two I/O-map base values a Tarwin TSS may publish. `bitmap`
/// activates the complete in-segment bitmap at its fixed offset; `denyAll`
/// is beyond every legal descriptor limit, so the processor consults no
/// bitmap and refuses every user port access. Intermediate values are
/// deliberately not publishable: a base inside the TSS but outside the
/// bitmap would make the processor permission-check the TSS's own bytes,
/// and a base inside the bitmap's trailing edge would truncate multi-byte
/// accesses into edge semantics no driver policy may depend on.
public enum X64TSSIOMapBase {
  /// The architectural in-segment bitmap offset Tarwin composes.
  public static let bitmap: UInt16 = X64IOPermissionLayout.ioMapBase
  /// The no-bitmap publication: above every architectural descriptor limit,
  /// so no permission bit is ever consulted and every user port access
  /// faults with #GP at IOPL zero. 0xffff is self-evidently outside the
  /// 20-bit architectural limit ceiling rather than minimally past it.
  public static let denyAll: UInt16 = 0xffff

  /// Whether `base` is one of the two publishable Tarwin states.
  @_semantics("tarwin.context.any")
  public static func publishable(_ base: UInt16) -> Bool {
    base == bitmap || base == denyAll
  }
}

/// Read the I/O-map base of a serialized TSS. Nil means the storage cannot
/// hold the architectural base TSS; the composition never reads a partial
/// image. This is evidence about the image, not about the CPU's live TR:
/// publication order (TSS store, descriptor limit, TR reload) is owned by
/// the composition.
// Invariant: The guard proved at least 104 bytes at a non-nil base; both
// loads are at fixed offsets 102 and 103, inside that count. No pointer
// escapes the caller-owned buffer.
@_semantics("tarwin.context.any")
public func x64ReadTSSIOMapBase(
  in tss: UnsafeRawBufferPointer
) -> UInt16? {
  guard tss.count >= X64IOPermissionLayout.tssBytes, let base = tss.baseAddress
  else { return nil }
  let low = unsafe base.loadUnaligned(fromByteOffset: 102, as: UInt8.self)
  let high = unsafe base.loadUnaligned(fromByteOffset: 103, as: UInt8.self)
  return UInt16(low) | UInt16(high) << 8
}

/// Write the TSS's I/O-map base to one of the two publishable Tarwin states.
/// A request for any other value is refused without mutation because it
/// cannot be a Tarwin state. When `base` is the activating bitmap base the
/// storage must cover the complete TSS-plus-bitmap shape: publishing an
/// active bitmap the image does not contain would leave the processor
/// reading permission bits outside the composition's own memory. Writing the
/// deny-all base requires only the 104-byte base TSS.
// Invariant: The guard proved the shape the publication needs (104 bytes
// for the deny-all base, the complete 8,297-byte TSS-plus-bitmap shape for
// the activating base) at a non-nil base; both stores are at fixed offsets
// 102 and 103, inside either count. No pointer escapes the caller-owned
// buffer.
@_semantics("tarwin.context.any")
public func x64PublishTSSIOMapBase(
  in tss: UnsafeMutableRawBufferPointer,
  base newBase: UInt16
) -> Bool {
  guard X64TSSIOMapBase.publishable(newBase) else { return false }
  let required = newBase == X64TSSIOMapBase.bitmap
    ? X64IOPermissionLayout.tssBytesWithBitmap
    : X64IOPermissionLayout.tssBytes
  guard tss.count >= required, let base = tss.baseAddress else { return false }
  unsafe base.storeBytes(of: UInt8(newBase & 0xff), toByteOffset: 102, as: UInt8.self)
  unsafe base.storeBytes(of: UInt8(newBase >> 8), toByteOffset: 103, as: UInt8.self)
  return true
}

/// Whether the serialized TSS currently consults its in-segment bitmap.
/// Nil means the storage is malformed; otherwise the answer is exact because
/// only the two publishable states are written by this package.
@_semantics("tarwin.context.any")
public func x64TSSIOBitmapActive(
  in tss: UnsafeRawBufferPointer
) -> Bool? {
  guard let base = unsafe x64ReadTSSIOMapBase(in: tss) else { return nil }
  return base == X64TSSIOMapBase.bitmap
}

/// Install the incoming thread's I/O port rights into the CPU's complete TSS
/// image as the architecture half of the thread switch. `tss` must be the
/// CPU's whole serialized TSS with its in-segment bitmap storage
/// (`X64IOPermissionLayout.tssBytesWithBitmap` bytes or more).
///
/// `threadBitmap` is the incoming thread's permission bitmap in pinned
/// composition memory, or nil for a thread that owns no ports:
///
/// - Nil installs the deny-all base with one two-byte store and performs no
///   copy. This is the common case and stays a constant minimal-cost switch
///   operation however many ports exist.
/// - A valid bitmap is copied into the TSS's in-segment bitmap area first
///   and the activating base is written last, so the hardware-visible state
///   is never a new base over half-copied permission bits. A bitmap whose
///   shape or terminator is malformed refuses before any mutation: a thread
///   whose rights evidence is corrupt must never run user code with
///   partially applied port permissions, and the TSS keeps the outgoing
///   thread's complete state rather than a torn one.
///
/// The switch itself is serialized by composition: no user code of either
/// thread executes on this CPU while it runs, so the bitmap area is not
/// architecturally live during the copy even when the previous base is the
/// activating one. The operation performs no allocation and touches no state
/// outside the two caller-owned buffers.
// Invariant: The count guard proved the complete TSS-plus-bitmap shape at
// a non-nil base before the bitmap slice is constructed, and the slice
// starts at fixed offset 104 with exactly the bitmap's byte count, ending
// inside the proved shape. The copy and the base publication revalidate
// their own storage shapes. No pointer escapes the caller-owned buffers.
@_semantics("tarwin.context.any")
public func x64SwitchIOPermissions(
  inTSS tss: UnsafeMutableRawBufferPointer,
  copyFrom threadBitmap: UnsafeRawBufferPointer?
) -> Bool {
  guard tss.count >= X64IOPermissionLayout.tssBytesWithBitmap,
    let tssBase = tss.baseAddress
  else { return false }

  guard let threadBitmap = unsafe threadBitmap else {
    return unsafe x64PublishTSSIOMapBase(in: tss, base: X64TSSIOMapBase.denyAll)
  }

  // The copy operation itself is the source validation: it refuses a wrong
  // byte count, a nil base, a corrupted terminator and an overlapping range
  // before its first store, so a malformed rights bitmap never mutates the
  // TSS. Only a proven-complete copy is followed by the activating base.
  let copied = unsafe x64CopyIOPermissionBitmap(
    from: threadBitmap,
    into: unsafe UnsafeMutableRawBufferPointer(
      start: tssBase.advanced(by: X64IOPermissionLayout.tssBytes),
      count: X64IOPermissionLayout.totalBitmapBytes))
  guard copied else { return false }
  return unsafe x64PublishTSSIOMapBase(in: tss, base: X64TSSIOMapBase.bitmap)
}
