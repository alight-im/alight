#if !hasFeature(Embedded) || arch(riscv64)
  import KCore
  import TarwinArchRv64
  import TarwinMM

  /// rv64's kernel page leaf for the heap's large range (section 14.4): a
  /// 4 KiB leaf of the last table. A withdrawn page is the same entry with
  /// V clear, whose other bits the hart ignores.
  public struct Rv64KernelLeafFormat: KernelLeafFormat {
    public let sv57: Bool

    public init(sv57: Bool) { self.sv57 = sv57 }

    public var pageShift: Int { 12 }
    public var indexBits: Int { 9 }
    public var rootIndexBits: Int { 9 }
    public var levels: Int { sv57 ? 5 : 4 }

    @_semantics("tarwin.context.any")
    public func tablePhysical(_ entry: UInt64, depth: Int) -> UInt64? {
      guard depth >= 1, depth < levels,
        rvEntryKind(entry, level: UInt8(depth), sv57: sv57) == .table
      else { return nil }
      return ((entry >> 10) & ((UInt64(1) << 44) - 1)) << 12
    }

    @_semantics("tarwin.context.any")
    public func pageReachable(_ entry: UInt64) -> Bool? {
      guard rvEntryKind(entry | 1, level: 0, sv57: sv57) == .leaf else { return nil }
      return entry & 1 == 1
    }

    @_semantics("tarwin.context.any")
    public func exposed(_ entry: UInt64) -> UInt64 { entry | 1 }
    @_semantics("tarwin.context.any")
    public func withdrawn(_ entry: UInt64) -> UInt64 { entry & ~1 }
  }

  /// Most pages one change fences one by one before the hart drops
  /// everything it has cached instead.
  public let rvKernelRangeMaximumFences: UInt64 = 64

  /// What every hart runs to remove the cached translations of the kernel
  /// addresses `[start, end)`. A fence names one page or everything, and a
  /// fence of a page is a round of every hart: one page is fenced by its
  /// address in every address space, which is what removes a global
  /// translation, and anything larger, and an empty range, by dropping
  /// everything. A composition's `KernelRangeCarrier` runs this on each
  /// hart (`rv64InvalidateLocally`).
  @_semantics("tarwin.context.any")
  public func rvKernelRangeShootdown(
    start: UInt64, end: UInt64, sv57: Bool, svinval: Bool
  ) -> RvShootdown? {
    if end &- start == 4096,
      let page = RvShootdown(
        .page(virtual: start, everyASID: true), addressSpace: nil, sv57: sv57, svinval: svinval)
    {
      return page
    }
    return RvShootdown(.everything, addressSpace: nil, sv57: sv57, svinval: svinval)
  }
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The heap's large range on rv64. The composition keeps one at a fixed
  /// address and gives the heap `rvLargeMappingPlatform` over it.
  ///
  /// A fence acts on the hart that runs it: `withdraw` fences the calling
  /// hart and notes the pages, and `settle` has the carrier fence every
  /// hart. Without Svvptc a hart may also remember that a page was absent:
  /// `expose` fences the calling hart, and another hart that still faults
  /// on an exposed page asks `resolvesFault` from its trap handler.
  public struct RvKernelLargeRange: ~Copyable {
    public var tables: KernelLargeRangeTables<Rv64KernelLeafFormat>
    private let carrier: KernelRangeCarrier?
    private let svinval: Bool
    private let svvptc: Bool
    private let pending = KernelRangePending()
    private let failed = KernelAtomicUInt32(0)

    /// `carrier` is nil on a machine with one hart. `svinval` and `svvptc`
    /// say every hart has the extension.
    public init(
      tables: KernelLargeRangeTables<Rv64KernelLeafFormat>, carrier: KernelRangeCarrier?,
      svinval: Bool, svvptc: Bool
    ) {
      self.tables = tables
      self.carrier = carrier
      self.svinval = svinval
      self.svvptc = svvptc
    }

    /// False once a `settle` could not be completed: a withdrawn page may
    /// then stay reachable on another hart.
    public var intact: Bool { failed.loadRelaxed() == 0 }

    @_semantics("tarwin.context.any")
    private func fenceLocally(address: UInt64, length: UInt64) {
      let sv57 = tables.format.sv57
      if length >> 12 <= rvKernelRangeMaximumFences {
        var page = address
        var remaining = length
        while remaining != 0 {
          guard
            let fence = RvShootdown(
              .page(virtual: page, everyASID: true), addressSpace: nil, sv57: sv57,
              svinval: svinval)
          else { break }
          _ = rv64InvalidateLocally(fence)
          page &+= 4096
          remaining -= 4096
        }
        if remaining == 0 { return }
      }
      if let all = RvShootdown(.everything, addressSpace: nil, sv57: sv57, svinval: svinval) {
        _ = rv64InvalidateLocally(all)
      }
    }

    @_semantics("tarwin.context.any")
    public mutating func expose(address: UInt64, length: UInt64) {
      guard tables.change(address: address, length: length, reachable: true) != 0, !svvptc
      else { return }
      fenceLocally(address: address, length: length)
    }

    @_semantics("tarwin.context.any")
    public mutating func withdraw(address: UInt64, length: UInt64) {
      guard tables.change(address: address, length: length, reachable: false) != 0 else { return }
      fenceLocally(address: address, length: length)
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
      if end - start == 4096, carrier.run(start: start, end: end) { return }
      // More than was asked, never less.
      if !carrier.run(start: 0, end: 0) { failed.storeRelaxed(1) }
    }

    /// For a hart's trap handler: true when a page fault at `address` in
    /// the heap's large range was this hart remembering an absent
    /// translation of a page that is reachable. The memory is fenced on
    /// this hart and the access is to be retried. False is a real fault: a
    /// guard page, a freed payload, or an address outside the range.
    @_semantics("tarwin.context.any")
    public borrowing func resolvesFault(at address: UInt64) -> Bool {
      guard tables.isReachable(address) == true else { return false }
      fenceLocally(address: address & ~4095, length: 4096)
      return true
    }
  }

  /// The `LargeMappingPlatform` of `range` (MM-218), for `KernelHeap`'s
  /// `largeMapping:`.
  // Invariant: The caller of this `@unsafe` function passes an initialized
  // `RvKernelLargeRange` at an address that stays valid, and is reached
  // through nothing but the platform returned and `resolvesFault`, for as
  // long as the heap given that platform is used. The heap calls `expose`
  // and `withdraw` under its lock, so the two never run at once; `settle`
  // touches only the range's atomic words.
  @_semantics("tarwin.context.any")
  @unsafe public func rvLargeMappingPlatform(
    _ range: UnsafeMutablePointer<RvKernelLargeRange>
  ) -> LargeMappingPlatform {
    // Invariant: the context word is the pointer given above, under the
    // contract stated there.
    unsafe LargeMappingPlatform(
      context: UnsafeRawPointer(range),
      expose: { context, address, length in
        guard let context = unsafe context else { return }
        unsafe UnsafeMutablePointer(
          mutating: context.assumingMemoryBound(to: RvKernelLargeRange.self)
        ).pointee.expose(address: UInt64(address), length: UInt64(length))
      },
      withdraw: { context, address, length in
        guard let context = unsafe context else { return }
        unsafe UnsafeMutablePointer(
          mutating: context.assumingMemoryBound(to: RvKernelLargeRange.self)
        ).pointee.withdraw(address: UInt64(address), length: UInt64(length))
      },
      settle: { context in
        guard let context = unsafe context else { return }
        unsafe context.assumingMemoryBound(to: RvKernelLargeRange.self).pointee.settle()
      })
  }
#endif
