/// Bounded user-copy helpers for the rv64 §10.3 syscall boundary.
/// The actual accesses must be the privileged sstatus.SUM primitives with
/// exact fault fixups; these helpers own only span validation, iteration and
/// result shape.

/// Validation shared by the syscall composition and the rv64 user-copy
/// assembly. A zero-length byte copy performs no access and therefore cannot
/// fault, even when its address operand is zero. When the calling thread has
/// user pointer masking, `pointerMask` is that thread's exact mode: hardware
/// does not apply the user mode's mask to a supervisor SUM copy, so the
/// architectural ignore transformation is applied here before the low-half
/// canonical-span proof.
@_semantics("tarwin.context.any")
public func rvUserByteSpanValid(
  address: UInt64, count: UInt64, in range: Range<UInt64>,
  pointerMask: Rv64PointerMaskLength = .disabled
) -> Bool {
  rv64PointerMaskedUserByteSpanValid(
    address: address, count: count, in: range, mask: pointerMask)
}

/// The assembly can use doubleword user accesses only when both sides can be
/// aligned by the same number of leading bytes. Otherwise it remains byte
/// granular because unaligned rv64 accesses may trap or be emulated.
@_semantics("tarwin.context.any")
public func rvUserCopyMayUseDoublewords(kernelAddress: UInt64, userAddress: UInt64) -> Bool {
  (kernelAddress ^ userAddress) & 7 == 0
}

/// Number of leading bytes needed to align the user-side address to eight.
@_semantics("tarwin.context.any")
public func rvUserCopyHeadByteCount(userAddress: UInt64) -> Int {
  (8 - Int(userAddress & 7)) & 7
}

/// Exact trap access/fixup pairs for every rv64 user-copy primitive.
/// These are link addresses, not arbitrary entry points: redirecting sepc to a
/// fixup is valid only when the faulting sepc was exactly one access symbol.
/// A zero-filled table matches nothing, which keeps boot code before trap
/// installation fail-closed.
public struct RvExpectedUserCopyFaults: Equatable, Sendable {
  public var load8Access: UInt64
  public var load8Fixup: UInt64
  public var store8Access: UInt64
  public var store8Fixup: UInt64

  public var copyinHeadAccess: UInt64
  public var copyinChunkAccess: UInt64
  public var copyinTailAccess: UInt64
  public var copyinByteAccess: UInt64
  public var copyinFixup: UInt64

  public var copyoutHeadAccess: UInt64
  public var copyoutChunkAccess: UInt64
  public var copyoutTailAccess: UInt64
  public var copyoutByteAccess: UInt64
  public var copyoutFixup: UInt64

  @_semantics("tarwin.context.any")
  public init(
    load8Access: UInt64 = 0, load8Fixup: UInt64 = 0,
    store8Access: UInt64 = 0, store8Fixup: UInt64 = 0,
    copyinHeadAccess: UInt64 = 0, copyinChunkAccess: UInt64 = 0,
    copyinTailAccess: UInt64 = 0, copyinByteAccess: UInt64 = 0,
    copyinFixup: UInt64 = 0,
    copyoutHeadAccess: UInt64 = 0, copyoutChunkAccess: UInt64 = 0,
    copyoutTailAccess: UInt64 = 0, copyoutByteAccess: UInt64 = 0,
    copyoutFixup: UInt64 = 0
  ) {
    self.load8Access = load8Access
    self.load8Fixup = load8Fixup
    self.store8Access = store8Access
    self.store8Fixup = store8Fixup
    self.copyinHeadAccess = copyinHeadAccess
    self.copyinChunkAccess = copyinChunkAccess
    self.copyinTailAccess = copyinTailAccess
    self.copyinByteAccess = copyinByteAccess
    self.copyinFixup = copyinFixup
    self.copyoutHeadAccess = copyoutHeadAccess
    self.copyoutChunkAccess = copyoutChunkAccess
    self.copyoutTailAccess = copyoutTailAccess
    self.copyoutByteAccess = copyoutByteAccess
    self.copyoutFixup = copyoutFixup
  }

  public static let empty = Self()
  public static let populatedWordCount = 14

  /// Decode the fourteen machine-word stream written by the linked assembly
  /// publisher. The stream—not Swift field layout—is the cross-language
  /// boundary, and an incomplete result fails closed rather than making only
  /// some copy shapes recoverable.
  // Invariant: The guard proved at least `populatedWordCount` words at a non-
  // nil base, and indices 0...13 are read.
  @_semantics("tarwin.context.any")
  public init?(populatedWords words: UnsafeBufferPointer<UInt64>) {
    guard words.count >= Self.populatedWordCount, let base = words.baseAddress else { return nil }
    unsafe self.init(
      load8Access: base[0], load8Fixup: base[1],
      store8Access: base[2], store8Fixup: base[3],
      copyinHeadAccess: base[4], copyinChunkAccess: base[5],
      copyinTailAccess: base[6], copyinByteAccess: base[7], copyinFixup: base[8],
      copyoutHeadAccess: base[9], copyoutChunkAccess: base[10],
      copyoutTailAccess: base[11], copyoutByteAccess: base[12], copyoutFixup: base[13]
    )
    guard isComplete else { return nil }
  }

  @_semantics("tarwin.context.any")
  private func completePair(access: UInt64, fixup: UInt64) -> Bool {
    access != 0 && fixup != 0
  }

  /// The complete boundary is intentionally all-or-nothing. A partial table
  /// would make one copy shape recoverable and another a kernel panic merely
  /// because composition forgot a symbol.
  @_semantics("tarwin.context.any")
  public var isComplete: Bool {
    completePair(access: load8Access, fixup: load8Fixup)
      && completePair(access: store8Access, fixup: store8Fixup)
      && copyinHeadAccess != 0 && copyinChunkAccess != 0 && copyinTailAccess != 0
      && copyinByteAccess != 0 && copyinFixup != 0
      && copyoutHeadAccess != 0 && copyoutChunkAccess != 0 && copyoutTailAccess != 0
      && copyoutByteAccess != 0 && copyoutFixup != 0
  }

  /// Return the exact continuation for one faulting access address. Bulk-copy
  /// head, chunk, tail and byte forms share their function's fixup because
  /// each fixup independently returns the copy failure result after clearing
  /// sstatus.SUM.
  @_semantics("tarwin.context.any")
  public func fixup(for access: UInt64) -> UInt64? {
    guard access != 0 else { return nil }
    if access == load8Access { return load8Fixup == 0 ? nil : load8Fixup }
    if access == store8Access { return store8Fixup == 0 ? nil : store8Fixup }
    if access == copyinHeadAccess || access == copyinChunkAccess || access == copyinTailAccess
      || access == copyinByteAccess
    {
      return copyinFixup == 0 ? nil : copyinFixup
    }
    if access == copyoutHeadAccess || access == copyoutChunkAccess || access == copyoutTailAccess
      || access == copyoutByteAccess
    {
      return copyoutFixup == 0 ? nil : copyoutFixup
    }
    return nil
  }
}

@_semantics("tarwin.context.any")
private func rvUserWordSpan(
  _ address: UInt64, _ range: Range<UInt64>, _ count: Int, sv57: Bool,
  pointerMask: Rv64PointerMaskLength
) -> Bool {
  let limit = UInt64(1) << (sv57 ? 56 : 47)
  let transformed = rv64UserPointerForKernelAccess(address, mask: pointerMask)
  return count > 0 && transformed & 7 == 0 && range.lowerBound >= UInt64(1) << 32
    && range.upperBound <= limit && range.contains(transformed)
    && UInt64(count) <= (range.upperBound - transformed) / 8
}

/// Read `words.count` aligned user words inside `range`.  A fault anywhere
/// zeroes the complete destination before reporting failure, so a caller can
/// never publish a partial kernel-object or syscall result as a complete one.
// Invariant: `out` is the non-nil base of `words`, and both loops index it
// only with `words.indices`. `load` receives a pointer to one such element
// for the duration of its call.
@_semantics("tarwin.context.any")
@unsafe public func copyRvUserWords(
  from address: UInt64, range: Range<UInt64>, sv57: Bool = false,
  pointerMask: Rv64PointerMaskLength = .disabled,
  into words: UnsafeMutableBufferPointer<UInt64>,
  load: (UInt64, UnsafeMutablePointer<UInt64>) -> Bool
) -> Bool {
  // A zero-length copy performs no access and therefore cannot fault,
  // exactly like the byte-copy contract, even when its address operand is
  // invalid or outside the user range.
  if words.isEmpty { return true }
  guard let out = words.baseAddress,
    rvUserWordSpan(address, range, words.count, sv57: sv57, pointerMask: pointerMask)
  else { return false }
  let transformed = rv64UserPointerForKernelAccess(address, mask: pointerMask)
  for index in words.indices {
    if unsafe !load(transformed + UInt64(index) * 8, out + index) {
      for zero in words.indices { unsafe out[zero] = 0 }
      return false
    }
  }
  return true
}

/// Write aligned user words inside `range`.  A completed user store is not
/// rolled back after a later fault; the caller reports failure rather than a
/// complete write, matching the copy-routine contract.
// Invariant: The base is only compared with nil, and `words` is read only at
// `words.indices`.
@_semantics("tarwin.context.any")
@unsafe public func writeRvUserWords(
  to address: UInt64, range: Range<UInt64>, sv57: Bool = false,
  pointerMask: Rv64PointerMaskLength = .disabled,
  from words: UnsafeBufferPointer<UInt64>,
  store: (UInt64, UInt64) -> Bool
) -> Bool {
  // No word is written for an empty input, so the user address is never
  // evaluated. This is the same architectural no-access case as copyin.
  if words.isEmpty { return true }
  guard unsafe words.baseAddress != nil,
    rvUserWordSpan(address, range, words.count, sv57: sv57, pointerMask: pointerMask)
  else { return false }
  let transformed = rv64UserPointerForKernelAccess(address, mask: pointerMask)
  for index in words.indices {
    guard unsafe store(transformed + UInt64(index) * 8, words[index]) else { return false }
  }
  return true
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_user_load8") private func rvUserLoad8Assembly(
    _ address: UInt64, _ out: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_user_store8") private func rvUserStore8Assembly(
    _ address: UInt64, _ value: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_copyin") private func rvCopyinAssembly(
    _ kernelDestination: UInt64, _ userSource: UInt64, _ count: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_copyout") private func rvCopyoutAssembly(
    _ userDestination: UInt64, _ kernelSource: UInt64, _ count: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_populate_user_copy_faults") private func rvPopulateFaultWords(_ out: UInt64)

  /// Populate caller-owned words with the linked access/fixup addresses. The
  /// composition then constructs `RvExpectedUserCopyFaults(populatedWords:)`;
  /// doing both steps here would hide allocation in a kernel primitive.
  @_semantics("tarwin.context.any")
  @unsafe public func rvPopulateExpectedUserCopyFaults(
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard words.count >= RvExpectedUserCopyFaults.populatedWordCount,
      let base = words.baseAddress
    else { return false }
    rvPopulateFaultWords(UInt64(UInt(bitPattern: base)))
    return true
  }

  /// Load one aligned user word through user permissions. Range validation is
  /// performed by `copyRvUserWords`; this primitive deliberately represents
  /// only the exact fault-recoverable architectural access.
  @_semantics("tarwin.context.any")
  @unsafe public func rvLoadUserWordUnprivileged(
    address: UInt64, into out: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard address & 7 == 0 else { return false }
    return rvUserLoad8Assembly(address, UInt64(UInt(bitPattern: out))) == 1
  }

  /// Store one aligned user word through user permissions.
  @_semantics("tarwin.context.any")
  @unsafe public func rvStoreUserWordUnprivileged(address: UInt64, value: UInt64) -> Bool {
    guard address & 7 == 0 else { return false }
    return rvUserStore8Assembly(address, value) == 1
  }

  /// Copy bytes from the current process into pinned kernel memory. The user
  /// source span must lie entirely inside the caller-supplied current-process
  /// range; on any user fault the assembly returns failure rather than
  /// trapping the kernel. A fault may have copied an earlier prefix, so a
  /// false result means the whole destination is unspecified to the caller.
  @_semantics("tarwin.context.any")
  @unsafe public func rvCopyFromUser(
    userSource: UInt64, range: Range<UInt64>,
    pointerMask: Rv64PointerMaskLength = .disabled,
    into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let base = destination.baseAddress else { return destination.count == 0 }
    let count = UInt64(destination.count)
    guard rvUserByteSpanValid(
      address: userSource, count: count, in: range, pointerMask: pointerMask)
    else { return false }
    let transformed = rv64UserPointerForKernelAccess(userSource, mask: pointerMask)
    return rvCopyinAssembly(UInt64(UInt(bitPattern: base)), transformed, count) == 1
  }

  /// Copy bytes from pinned kernel memory to the current process through user
  /// permissions. A false result can leave a prefix written; the syscall layer
  /// reports InvalidArgument and must not treat the user buffer as complete.
  @_semantics("tarwin.context.any")
  @unsafe public func rvCopyToUser(
    userDestination: UInt64, range: Range<UInt64>,
    pointerMask: Rv64PointerMaskLength = .disabled,
    from source: UnsafeRawBufferPointer
  ) -> Bool {
    guard let base = source.baseAddress else { return source.count == 0 }
    let count = UInt64(source.count)
    guard rvUserByteSpanValid(
      address: userDestination, count: count, in: range, pointerMask: pointerMask)
    else { return false }
    let transformed = rv64UserPointerForKernelAccess(userDestination, mask: pointerMask)
    return rvCopyoutAssembly(transformed, UInt64(UInt(bitPattern: base)), count) == 1
  }
#endif
