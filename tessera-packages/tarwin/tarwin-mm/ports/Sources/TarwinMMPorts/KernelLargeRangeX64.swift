#if !hasFeature(Embedded) || arch(x86_64)
  import KCore
  import TarwinArchX64
  import TarwinMM

  /// x64's kernel page leaf for the heap's large range (section 14.4): a
  /// 4 KiB entry of a page table. A withdrawn page is the same entry with
  /// the present bit clear and its address bits inverted: a processor that
  /// speculates through a not-present entry (L1TF) then reads no frame the
  /// machine has, and `exposed` restores the entry exactly.
  public struct X64KernelLeafFormat: KernelLeafFormat {
    public let la57: Bool

    public init(la57: Bool) { self.la57 = la57 }

    private var addressBits: UInt64 { 0x000f_ffff_ffff_f000 }

    public var pageShift: Int { 12 }
    public var indexBits: Int { 9 }
    public var rootIndexBits: Int { 9 }
    public var levels: Int { la57 ? 5 : 4 }

    @_semantics("tarwin.context.any")
    public func tablePhysical(_ entry: UInt64, depth: Int) -> UInt64? {
      guard depth >= 1, depth < levels,
        x64EntryKind(entry, level: UInt8(depth), la57: la57) == .table
      else { return nil }
      return entry & addressBits
    }

    @_semantics("tarwin.context.any")
    public func pageReachable(_ entry: UInt64) -> Bool? {
      if entry & 1 == 1 { return true }
      return entry == 0 ? nil : false
    }

    @_semantics("tarwin.context.any")
    public func exposed(_ entry: UInt64) -> UInt64 { (entry ^ addressBits) | 1 }
    @_semantics("tarwin.context.any")
    public func withdrawn(_ entry: UInt64) -> UInt64 { (entry ^ addressBits) & ~1 }
  }

  /// What every processor runs to remove the cached translations of the
  /// kernel addresses `[start, end)`: the pages one by one where one
  /// shootdown may name them, every translation otherwise and for an empty
  /// range, which is how the port asks for everything. A composition's
  /// `KernelRangeCarrier` runs this on each CPU (`x64InvalidateLocally`).
  @_semantics("tarwin.context.any")
  public func x64KernelRangeShootdown(start: UInt64, end: UInt64, la57: Bool) -> X64Shootdown? {
    if start != end,
      let pages = X64Shootdown(
        .pages(start: start, end: end, stride: 4096, leafOnly: true), addressSpace: nil, la57: la57)
    {
      return pages
    }
    return X64Shootdown(.everything, addressSpace: nil, la57: la57)
  }
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The heap's large range on x64. The composition keeps one at a fixed
  /// address and gives the heap `x64LargeMappingPlatform` over it.
  ///
  /// INVLPG acts on the processor that runs it: `withdraw` removes the
  /// calling processor's translations and notes the pages, and `settle`
  /// has the carrier remove them on every processor.
  public struct X64KernelLargeRange: ~Copyable {
    public var tables: KernelLargeRangeTables<X64KernelLeafFormat>
    private let carrier: KernelRangeCarrier?
    private let invpcid: Bool
    private let pending = KernelRangePending()
    private let failed = KernelAtomicUInt32(0)

    /// `carrier` is nil on a machine with one processor. `invpcid` says
    /// the processors have INVPCID.
    public init(
      tables: KernelLargeRangeTables<X64KernelLeafFormat>, carrier: KernelRangeCarrier?,
      invpcid: Bool
    ) {
      self.tables = tables
      self.carrier = carrier
      self.invpcid = invpcid
    }

    /// False once a `settle` could not be completed: a withdrawn page may
    /// then stay reachable on another processor.
    public var intact: Bool { failed.loadRelaxed() == 0 }

    /// No processor caches that a page was not present.
    @_semantics("tarwin.context.any")
    public mutating func expose(address: UInt64, length: UInt64) {
      _ = tables.change(address: address, length: length, reachable: true)
    }

    /// Runs with interrupts masked (the heap's lock), as the local
    /// invalidation requires.
    @_semantics("tarwin.context.any")
    public mutating func withdraw(address: UInt64, length: UInt64) {
      guard tables.change(address: address, length: length, reachable: false) != 0,
        let shootdown = x64KernelRangeShootdown(
          start: address, end: address &+ length, la57: tables.format.la57)
      else { return }
      _ = x64InvalidateLocally(shootdown, invpcid: invpcid)
      if carrier != nil {
        let first = (address - tables.base) >> 12
        pending.note(
          first: UInt32(truncatingIfNeeded: first),
          end: UInt32(truncatingIfNeeded: first + length >> 12))
      }
    }

    @_semantics("tarwin.context.any")
    public borrowing func settle() {
      guard let carrier, let extent = pending.take() else { return }
      let start = tables.base + UInt64(extent.first) << 12
      let end = tables.base + UInt64(extent.end) << 12
      if case .pages? = x64KernelRangeShootdown(start: start, end: end, la57: tables.format.la57)?
        .invalidation, carrier.run(start: start, end: end)
      {
        return
      }
      // More than was asked, never less.
      if !carrier.run(start: 0, end: 0) { failed.storeRelaxed(1) }
    }
  }

  /// The `LargeMappingPlatform` of `range` (MM-218), for `KernelHeap`'s
  /// `largeMapping:`.
  // Invariant: The caller of this `@unsafe` function passes an initialized
  // `X64KernelLargeRange` at an address that stays valid, and is reached
  // through nothing but the platform returned, for as long as the heap
  // given that platform is used. The heap calls `expose` and `withdraw`
  // under its lock, so the two never run at once; `settle` touches only
  // the range's atomic words.
  @_semantics("tarwin.context.any")
  @unsafe public func x64LargeMappingPlatform(
    _ range: UnsafeMutablePointer<X64KernelLargeRange>
  ) -> LargeMappingPlatform {
    // Invariant: the context word is the pointer given above, under the
    // contract stated there.
    unsafe LargeMappingPlatform(
      context: UnsafeRawPointer(range),
      expose: { context, address, length in
        guard let context = unsafe context else { return }
        unsafe UnsafeMutablePointer(
          mutating: context.assumingMemoryBound(to: X64KernelLargeRange.self)
        ).pointee.expose(address: UInt64(address), length: UInt64(length))
      },
      withdraw: { context, address, length in
        guard let context = unsafe context else { return }
        unsafe UnsafeMutablePointer(
          mutating: context.assumingMemoryBound(to: X64KernelLargeRange.self)
        ).pointee.withdraw(address: UInt64(address), length: UInt64(length))
      },
      settle: { context in
        guard let context = unsafe context else { return }
        unsafe context.assumingMemoryBound(to: X64KernelLargeRange.self).pointee.settle()
      })
  }
#endif
