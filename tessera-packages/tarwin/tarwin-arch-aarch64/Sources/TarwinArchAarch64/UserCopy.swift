/// Validation shared by the syscall composition and the aarch64 user-copy
/// assembly. The assembly performs the unprivileged accesses; it deliberately
/// does not decide which addresses belong to the current process.
@_semantics("tarwin.context.any")
public func armUserByteSpanValid(address: UInt64, count: UInt64, in range: Range<UInt64>) -> Bool {
  // A zero-length byte copy performs no access. Rejecting address zero would
  // invent a failure for an operation that cannot fault (Tarwin §10.3).
  guard count != 0 else { return true }
  guard address >= range.lowerBound, address < range.upperBound else { return false }
  return count <= range.upperBound - address
}

/// The assembly can use doubleword user accesses only when both sides can be
/// aligned by the same number of leading bytes. Otherwise it remains byte
/// granular rather than depending on unaligned-access policy.
@_semantics("tarwin.context.any")
public func armUserCopyMayUseDoublewords(kernelAddress: UInt64, userAddress: UInt64) -> Bool {
  (kernelAddress ^ userAddress) & 7 == 0
}

/// Number of leading bytes needed to align the user-side address to eight.
@_semantics("tarwin.context.any")
public func armUserCopyHeadByteCount(userAddress: UInt64) -> Int {
  (8 - Int(userAddress & 7)) & 7
}

/// Exact synchronous-abort access/fixup pairs for every user-copy primitive.
/// These are link addresses, not arbitrary entry points: redirecting ELR to a
/// fixup is valid only when the faulting ELR was exactly one access symbol.
/// A zero-filled table matches nothing, which keeps boot code before vector
/// installation fail-closed.
public struct ArmExpectedUserCopyFaults: Equatable, Sendable {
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
  // Invariant: `words.count >= populatedWordCount` (14) is checked first, so
  // `base[0]` through `base[13]` exist.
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
  /// each fixup independently returns the copy failure result.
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

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_ldtr8") private func armLDTR8(_ address: UInt64, _ out: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_sttr8") private func armSTTR8(_ address: UInt64, _ value: UInt64) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_copyin") private func armCopyinAssembly(
    _ kernelDestination: UInt64, _ userSource: UInt64, _ count: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_copyout") private func armCopyoutAssembly(
    _ userDestination: UInt64, _ kernelSource: UInt64, _ count: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_populate_user_copy_faults") private func armPopulateFaultWords(_ out: UInt64)

  /// Populate caller-owned words with the linked access/fixup addresses. The
  /// composition then constructs `ArmExpectedUserCopyFaults(populatedWords:)`;
  /// doing both steps here would hide allocation in a kernel primitive.
  @_semantics("tarwin.context.any")
  @unsafe public func armPopulateExpectedUserCopyFaults(
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard words.count >= ArmExpectedUserCopyFaults.populatedWordCount,
      let base = words.baseAddress
    else { return false }
    armPopulateFaultWords(UInt64(UInt(bitPattern: base)))
    return true
  }

  /// Load one aligned user word through user permissions. Range validation is
  /// performed by `copyArmUserWords`; this primitive deliberately represents
  /// only the exact fault-recoverable architectural access.
  @_semantics("tarwin.context.any")
  @unsafe public func armLoadUserWordUnprivileged(
    address: UInt64, into out: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard address & 7 == 0 else { return false }
    return armLDTR8(address, UInt64(UInt(bitPattern: out))) == 1
  }

  /// Store one aligned user word through user permissions.
  @_semantics("tarwin.context.any")
  @unsafe public func armStoreUserWordUnprivileged(address: UInt64, value: UInt64) -> Bool {
    guard address & 7 == 0 else { return false }
    return armSTTR8(address, value) == 1
  }

  /// Copy bytes from the current process into pinned kernel memory. The user
  /// source span must lie entirely inside the caller-supplied current-process
  /// range; on any user fault the assembly returns failure rather than
  /// trapping the kernel. A fault may have copied an earlier prefix, so a
  /// false result means the whole destination is unspecified to the caller.
  @_semantics("tarwin.context.any")
  @unsafe public func armCopyFromUser(
    userSource: UInt64, range: Range<UInt64>, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let base = destination.baseAddress else { return destination.count == 0 }
    let count = UInt64(destination.count)
    guard armUserByteSpanValid(address: userSource, count: count, in: range) else { return false }
    return armCopyinAssembly(UInt64(UInt(bitPattern: base)), userSource, count) == 1
  }

  /// Copy bytes from pinned kernel memory to the current process through user
  /// permissions. A false result can leave a prefix written; the syscall layer
  /// reports InvalidArgument and must not treat the user buffer as complete.
  @_semantics("tarwin.context.any")
  @unsafe public func armCopyToUser(
    userDestination: UInt64, range: Range<UInt64>, from source: UnsafeRawBufferPointer
  ) -> Bool {
    guard let base = source.baseAddress else { return source.count == 0 }
    let count = UInt64(source.count)
    guard armUserByteSpanValid(address: userDestination, count: count, in: range) else { return false }
    return armCopyoutAssembly(userDestination, UInt64(UInt(bitPattern: base)), count) == 1
  }
#endif
