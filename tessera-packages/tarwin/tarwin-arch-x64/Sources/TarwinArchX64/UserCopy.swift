/// Bounded user-copy helpers for the x64 §10.3 syscall boundary.
/// The actual accesses must be the privileged STAC/CLAC primitives with exact
/// fault fixups; these helpers own only span validation, iteration and result
/// shape.

/// Validation shared by the syscall composition and the x64 user-copy
/// assembly. LAM metadata is removed before range arithmetic because the
/// hardware translates the untagged address and the privileged copy primitive
/// is not a user-mode execution context. A zero-length byte copy performs no
/// access and therefore cannot fault, even when its address operand is zero.
@_semantics("tarwin.context.any")
public func x64UserByteSpanValid(
  address: UInt64, count: UInt64, in range: Range<UInt64>,
  lam: X64LinearAddressMaskingMode = .disabled
) -> Bool {
  guard count != 0 else { return true }
  let untagged = lam.untagged(address)
  guard untagged >= range.lowerBound, untagged < range.upperBound else { return false }
  return count <= range.upperBound - untagged
}

@_semantics("tarwin.context.any")
private func x64UserWordSpan(
  _ address: UInt64, _ range: Range<UInt64>, _ count: Int, la57: Bool,
  lam: X64LinearAddressMaskingMode
) -> Bool {
  let limit = UInt64(1) << (la57 ? 56 : 47)
  let untagged = lam.untagged(address)
  return count > 0 && untagged & 7 == 0 && range.lowerBound >= UInt64(1) << 32
    && range.upperBound <= limit && range.contains(untagged)
    && UInt64(count) <= (range.upperBound - untagged) / 8
}

/// Exact page-fault access/fixup pairs for every x64 user-copy primitive.
/// These are link addresses, not arbitrary entry points: redirecting RIP to a
/// fixup is valid only when the faulting RIP was exactly one access symbol.
/// x64 has no byte-granular misalignment fallback table entries because
/// ordinary supervisor MOV is architecturally unaligned-capable; its bulk
/// shapes are head, chunk and tail accesses (decision AX-028).
public struct X64ExpectedUserCopyFaults: Equatable, Sendable {
  public var load8Access: UInt64
  public var load8Fixup: UInt64
  public var store8Access: UInt64
  public var store8Fixup: UInt64

  public var copyinHeadAccess: UInt64
  public var copyinChunkAccess: UInt64
  public var copyinTailAccess: UInt64
  public var copyinFixup: UInt64

  public var copyoutHeadAccess: UInt64
  public var copyoutChunkAccess: UInt64
  public var copyoutTailAccess: UInt64
  public var copyoutFixup: UInt64

  @_semantics("tarwin.context.any")
  public init(
    load8Access: UInt64 = 0, load8Fixup: UInt64 = 0,
    store8Access: UInt64 = 0, store8Fixup: UInt64 = 0,
    copyinHeadAccess: UInt64 = 0, copyinChunkAccess: UInt64 = 0,
    copyinTailAccess: UInt64 = 0, copyinFixup: UInt64 = 0,
    copyoutHeadAccess: UInt64 = 0, copyoutChunkAccess: UInt64 = 0,
    copyoutTailAccess: UInt64 = 0, copyoutFixup: UInt64 = 0
  ) {
    self.load8Access = load8Access
    self.load8Fixup = load8Fixup
    self.store8Access = store8Access
    self.store8Fixup = store8Fixup
    self.copyinHeadAccess = copyinHeadAccess
    self.copyinChunkAccess = copyinChunkAccess
    self.copyinTailAccess = copyinTailAccess
    self.copyinFixup = copyinFixup
    self.copyoutHeadAccess = copyoutHeadAccess
    self.copyoutChunkAccess = copyoutChunkAccess
    self.copyoutTailAccess = copyoutTailAccess
    self.copyoutFixup = copyoutFixup
  }

  public static let empty = Self()
  public static let populatedWordCount = 12

  /// Decode the twelve machine-word stream written by the linked assembly
  /// publisher. The stream—not Swift field layout—is the cross-language
  /// boundary, and an incomplete result fails closed rather than making only
  /// some copy shapes recoverable.
  // Invariant: The guard proved at least `populatedWordCount` (12) words at a
  // non-nil base, and indices 0...11 are read.
  @_semantics("tarwin.context.any")
  public init?(populatedWords words: UnsafeBufferPointer<UInt64>) {
    guard words.count >= Self.populatedWordCount, let base = words.baseAddress else { return nil }
    unsafe self.init(
      load8Access: base[0], load8Fixup: base[1],
      store8Access: base[2], store8Fixup: base[3],
      copyinHeadAccess: base[4], copyinChunkAccess: base[5],
      copyinTailAccess: base[6], copyinFixup: base[7],
      copyoutHeadAccess: base[8], copyoutChunkAccess: base[9],
      copyoutTailAccess: base[10], copyoutFixup: base[11]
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
      && copyinFixup != 0
      && copyoutHeadAccess != 0 && copyoutChunkAccess != 0 && copyoutTailAccess != 0
      && copyoutFixup != 0
  }

  /// Return the exact continuation for one faulting access address. Bulk-copy
  /// head, chunk and tail forms share their function's fixup because each
  /// fixup independently returns the copy failure result after clearing AC.
  @_semantics("tarwin.context.any")
  public func fixup(for access: UInt64) -> UInt64? {
    guard access != 0 else { return nil }
    if access == load8Access { return load8Fixup == 0 ? nil : load8Fixup }
    if access == store8Access { return store8Fixup == 0 ? nil : store8Fixup }
    if access == copyinHeadAccess || access == copyinChunkAccess || access == copyinTailAccess {
      return copyinFixup == 0 ? nil : copyinFixup
    }
    if access == copyoutHeadAccess || access == copyoutChunkAccess || access == copyoutTailAccess {
      return copyoutFixup == 0 ? nil : copyoutFixup
    }
    return nil
  }
}

/// Read `words.count` aligned user words inside `range`. With a nonzero LAM
/// mode the tagged input is validated by its untagged architectural address,
/// and every `load` receives that untagged address. A fault anywhere zeroes
/// the complete destination before reporting failure, so a caller can never
/// publish a partial kernel-object or syscall result as a complete one.
// Invariant: `out` is the non-nil base of `words`, and both loops index it
// only with `words.indices`. `load` receives a pointer to one such element
// for the duration of its call.
@_semantics("tarwin.context.any")
@unsafe public func copyX64UserWords(
  from address: UInt64, range: Range<UInt64>, la57: Bool = false,
  into words: UnsafeMutableBufferPointer<UInt64>,
  lam: X64LinearAddressMaskingMode = .disabled,
  load: (UInt64, UnsafeMutablePointer<UInt64>) -> Bool
) -> Bool {
  let untagged = lam.untagged(address)
  guard let out = words.baseAddress,
    x64UserWordSpan(address, range, words.count, la57: la57, lam: lam)
  else { return false }
  for index in words.indices {
    if unsafe !load(untagged + UInt64(index) * 8, out + index) {
      for zero in words.indices { unsafe out[zero] = 0 }
      return false
    }
  }
  return true
}

/// Write aligned user words inside `range`. As with the read side, metadata
/// bits are validation input only and every architectural store is made to
/// the untagged address. A completed user store is not rolled back after a
/// later fault; the caller reports failure rather than a complete write,
/// matching the copy-routine contract.
// Invariant: The base is only compared with nil, and `words` is read only at
// `words.indices`.
@_semantics("tarwin.context.any")
@unsafe public func writeX64UserWords(
  to address: UInt64, range: Range<UInt64>, la57: Bool = false,
  from words: UnsafeBufferPointer<UInt64>,
  lam: X64LinearAddressMaskingMode = .disabled,
  store: (UInt64, UInt64) -> Bool
) -> Bool {
  let untagged = lam.untagged(address)
  guard unsafe words.baseAddress != nil,
    x64UserWordSpan(address, range, words.count, la57: la57, lam: lam)
  else { return false }
  for index in words.indices {
    guard unsafe store(untagged + UInt64(index) * 8, words[index]) else { return false }
  }
  return true
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_user_load8") private func x64UserLoad8Assembly(
    _ address: UInt64, _ out: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_user_store8") private func x64UserStore8Assembly(
    _ address: UInt64, _ value: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_copyin") private func x64CopyinAssembly(
    _ kernelDestination: UInt64, _ userSource: UInt64, _ count: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_copyout") private func x64CopyoutAssembly(
    _ userDestination: UInt64, _ kernelSource: UInt64, _ count: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_populate_user_copy_faults") private func x64PopulateFaultWords(_ out: UInt64)

  /// Populate caller-owned words with the linked access/fixup addresses. The
  /// composition then constructs `X64ExpectedUserCopyFaults(populatedWords:)`;
  /// doing both steps here would hide allocation in a kernel primitive.
  @_semantics("tarwin.context.any")
  @unsafe public func x64PopulateExpectedUserCopyFaults(
    into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard words.count >= X64ExpectedUserCopyFaults.populatedWordCount,
      let base = words.baseAddress
    else { return false }
    x64PopulateFaultWords(UInt64(UInt(bitPattern: base)))
    return true
  }

  /// Load one aligned user word through user permissions. Range validation is
  /// performed by `copyX64UserWords`; this primitive deliberately represents
  /// only the exact fault-recoverable architectural access.
  @_semantics("tarwin.context.any")
  @unsafe public func x64LoadUserWordUnprivileged(
    address: UInt64, into out: UnsafeMutablePointer<UInt64>
  ) -> Bool {
    guard address & 7 == 0 else { return false }
    return x64UserLoad8Assembly(address, UInt64(UInt(bitPattern: out))) == 1
  }

  /// Store one aligned user word through user permissions.
  @_semantics("tarwin.context.any")
  @unsafe public func x64StoreUserWordUnprivileged(address: UInt64, value: UInt64) -> Bool {
    guard address & 7 == 0 else { return false }
    return x64UserStore8Assembly(address, value) == 1
  }

  /// Copy bytes from the current process into pinned kernel memory. The user
  /// source span must lie entirely inside the caller-supplied current-process
  /// range after `lam` metadata is removed; on any user fault the assembly
  /// returns failure rather than trapping the kernel. A fault may have
  /// copied an earlier prefix, so a false result means the whole destination
  /// is unspecified to the caller.
  @_semantics("tarwin.context.any")
  @unsafe public func x64CopyFromUser(
    userSource: UInt64, range: Range<UInt64>, into destination: UnsafeMutableRawBufferPointer,
    lam: X64LinearAddressMaskingMode = .disabled
  ) -> Bool {
    guard let base = destination.baseAddress else { return destination.count == 0 }
    let count = UInt64(destination.count)
    guard x64UserByteSpanValid(address: userSource, count: count, in: range, lam: lam)
    else { return false }
    return x64CopyinAssembly(UInt64(UInt(bitPattern: base)), lam.untagged(userSource), count) == 1
  }

  /// Copy bytes from pinned kernel memory to the current process through user
  /// permissions. A false result can leave a prefix written; the syscall layer
  /// reports InvalidArgument and must not treat the user buffer as complete.
  @_semantics("tarwin.context.any")
  @unsafe public func x64CopyToUser(
    userDestination: UInt64, range: Range<UInt64>, from source: UnsafeRawBufferPointer,
    lam: X64LinearAddressMaskingMode = .disabled
  ) -> Bool {
    guard let base = source.baseAddress else { return source.count == 0 }
    let count = UInt64(source.count)
    guard x64UserByteSpanValid(address: userDestination, count: count, in: range, lam: lam)
    else { return false }
    return x64CopyoutAssembly(lam.untagged(userDestination), UInt64(UInt(bitPattern: base)), count) == 1
  }
#endif
