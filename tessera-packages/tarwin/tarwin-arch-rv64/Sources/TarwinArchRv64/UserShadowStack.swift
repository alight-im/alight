/// Final 4 KiB user shadow-stack leaf.  Zicfiss assigns the otherwise
/// reserved write-only leaf encoding R=0/W=1/X=0 to shadow-stack memory.
/// Ordinary stores fault; only shadow-stack instructions may write it, while
/// ordinary loads remain readable for backtracing.  A/D start clear exactly
/// like ordinary leaves so first-access accounting remains explicit.
@_semantics("tarwin.context.any")
public func rvUserShadowStackPage(_ pa: UInt64) -> UInt64 {
  if pa == 0 || pa & 4095 != 0 || pa >= UInt64(1) << 56 { return 0 }
  return ((pa >> 12) << 10) | 0x15
}

/// Final 4 KiB supervisor shadow-stack leaf.  The Zicfiss write-only
/// encoding is the same architectural memory type as the user leaf, with U
/// clear so only supervisor shadow-stack instructions may use it. PBMT is
/// PMA write-back memory and the page remains non-executable. Like the user
/// encoder this is a dedicated leaf shape rather than a writability bit a
/// caller can select through the ordinary kernel insertion interface.
/// Accessed and dirty are set, as on every kernel leaf: kernel mappings are
/// published complete, and on a hart that does not update the bits itself
/// (no Svadu, or firmware that leaves menvcfg.ADUE clear) a push through a
/// leaf without them is a page fault nothing in the kernel resolves.
@_semantics("tarwin.context.any")
public func rvSupervisorShadowStackPage(_ pa: UInt64) -> UInt64 {
  if pa == 0 || pa & 4095 != 0 || pa >= UInt64(1) << 56 { return 0 }
  return ((pa >> 12) << 10) | 0xc5
}

/// Initial supervisor shadow stack of one kernel thread. The empty stack
/// starts at `shadow.upperBound`; the final qword holds the one return
/// continuation, which machine-context initialization writes there with
/// `ssamoswap.d` (an ordinary store faults on shadow memory). The pointer
/// is the SSP given to that initialization: the first switch to the context
/// pops the word and checks it against the context's return address.
@_semantics("tarwin.context.any")
public func rvInitialSupervisorShadowStackPointer(shadow: Range<UInt64>, sv57: Bool) -> UInt64? {
  let bytes = shadow.upperBound - shadow.lowerBound
  guard bytes >= 4096, bytes & 4095 == 0, bytes <= UInt64(1) << 20,
    (shadow.lowerBound | shadow.upperBound) & 4095 == 0,
    shadow.lowerBound < shadow.upperBound,
    rvCanonicalKernelAddress(shadow.lowerBound, sv57: sv57),
    rvCanonicalKernelAddress(shadow.upperBound - 1, sv57: sv57)
  else { return nil }
  return shadow.upperBound - 8
}

@_semantics("tarwin.context.any")
private func rvUserPageUnmapped(tables: borrowing RvUserTranslation, _ va: UInt64) -> Bool {
  let base2MiB = va & ~(RvLargePageLevel.page2MiB.bytes - 1)
  let base1GiB = va & ~(RvLargePageLevel.page1GiB.bytes - 1)
  return tables.leaf(va) == nil
    && tables.largeLeaf(base2MiB, level: .page2MiB) == nil
    && tables.largeLeaf(base1GiB, level: .page1GiB) == nil
}

/// First thread only: validate the private, unpublished user shadow-stack
/// mapping.  rv64 starts it empty at the page-aligned end; the first `sspush`
/// decrements SSP before storing its return address.  The composition owns
/// zeroing the memory, pinning it, and excluding aliases, DMA and reuse.
public struct RvInitialControlStack {
  public let root, pointer: UInt64
  /// The exact shadow-stack virtual extent the proof validated. Keeping it
  /// in the proof lets the first-thread binder compare the ordinary stack's
  /// size with the sizing input instead of trusting a raw SSP value.
  public let shadow: Range<UInt64>
  /// Bytes of the ordinary user stack this shadow stack was sized for.
  public let threadStackBytes: UInt64

  @_semantics("tarwin.context.any")
  private static func validatedBytes(
    tables: borrowing RvUserTranslation, shadow: Range<UInt64>, stackBytes: UInt64
  ) -> UInt64? {
    let page: UInt64 = 4096
    let limit: UInt64 = UInt64(1) << (tables.sv57 ? 56 : 47)
    let bytes = shadow.upperBound - shadow.lowerBound
    guard let required = rvUserShadowStackBytes(stackBytes: stackBytes),
      bytes == required, shadow.lowerBound >= (UInt64(1) << 32) + page,
      shadow.upperBound <= limit - page,
      (shadow.lowerBound | shadow.upperBound) & (page - 1) == 0,
      rvUserPageUnmapped(tables: tables, shadow.lowerBound - page),
      rvUserPageUnmapped(tables: tables, shadow.upperBound)
    else { return nil }
    return bytes
  }

  /// Validate backing supplied as one exact physical page for each virtual
  /// page, in virtual-address order. Shadow memory is ordinary 4 KiB physical
  /// memory to the allocator; requiring one contiguous extent can make a
  /// first-thread allocation fail under routine physical fragmentation even
  /// though the page tables already carry the exact independent backing.
  // Invariant: `physicalPages.count` is checked against the validated virtual
  // page count before indexing. The caller of this safe initializer owns the
  // pinned backing list for the call; only indices below that count are read.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing RvUserTranslation, shadow: Range<UInt64>,
    physicalPages: UnsafeBufferPointer<UInt64>, stackBytes: UInt64
  ) {
    let page: UInt64 = 4096
    let physicalLimit = UInt64(1) << 56
    guard let bytes = Self.validatedBytes(tables: tables, shadow: shadow, stackBytes: stackBytes),
      UInt64(physicalPages.count) == bytes / page
    else { return nil }
    var offset: UInt64 = 0
    var index = 0
    while offset < bytes {
      let physical = unsafe physicalPages[index]
      guard physical != 0, physical & (page - 1) == 0, physical < physicalLimit,
        tables.leaf(shadow.lowerBound + offset) == rvUserShadowStackPage(physical)
      else { return nil }
      offset += page
      index += 1
    }
    root = tables.physicalRoot
    pointer = shadow.upperBound
    self.shadow = shadow
    threadStackBytes = stackBytes
  }

  /// Contiguous-backing form of the exact per-page proof. This remains the
  /// compact form for early boot memory, which is physically contiguous; the
  /// general memory composition uses `physicalPages` so fragmented backing is
  /// admissible without weakening any leaf validation.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing RvUserTranslation, shadow: Range<UInt64>, physical: UInt64,
    stackBytes: UInt64
  ) {
    let page: UInt64 = 4096
    let physicalLimit = UInt64(1) << 56
    guard let bytes = Self.validatedBytes(tables: tables, shadow: shadow, stackBytes: stackBytes),
      physical & (page - 1) == 0,
      bytes <= physicalLimit, physical != 0, physical <= physicalLimit - bytes
    else { return nil }
    var offset: UInt64 = 0
    while offset < bytes {
      guard tables.leaf(shadow.lowerBound + offset) == rvUserShadowStackPage(physical + offset)
      else { return nil }
      offset += page
    }
    root = tables.physicalRoot
    pointer = shadow.upperBound
    self.shadow = shadow
    threadStackBytes = stackBytes
  }
}
