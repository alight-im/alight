#if !hasFeature(Embedded) || arch(arm64)
  import KCore
  import TarwinArchAarch64
  import TarwinMM

  /// aarch64's kernel page leaf for the heap's large range (section 14.4):
  /// the 16 KiB granule's level-3 page descriptor under TTBR1. A withdrawn
  /// page is the same descriptor with bit 0 clear: bits [1:0] are then
  /// 0b10, which the processor treats as invalid and which no table this
  /// kernel builds holds otherwise (an unmapped entry is zero).
  public struct Aarch64KernelLeafFormat: KernelLeafFormat {
    public let format: ArmDescriptorFormat

    public init(format: ArmDescriptorFormat = .bits48) { self.format = format }

    public var pageShift: Int { 14 }
    public var indexBits: Int { 11 }
    public var levels: Int { 4 }
    /// The upper half is 48 bits, or 52 under FEAT_LPA2 (section 13.1).
    public var rootIndexBits: Int { format == .bits52 ? 5 : 1 }

    @_semantics("tarwin.context.any")
    public func tablePhysical(_ entry: UInt64, depth: Int) -> UInt64? {
      guard depth >= 1, depth <= 3,
        armStageOneDescriptorKind(entry, level: UInt8(3 - depth), format: format) == .table
      else { return nil }
      switch format {
      case .bits48: return entry & 0x0000_ffff_ffff_c000
      case .bits52: return entry & 0x0003_ffff_ffff_c000 | ((entry >> 8) & 3) << 50
      }
    }

    @_semantics("tarwin.context.any")
    public func pageReachable(_ entry: UInt64) -> Bool? {
      switch entry & 3 {
      case 3: return true
      case 2: return false
      default: return nil
      }
    }

    @_semantics("tarwin.context.any")
    public func exposed(_ entry: UInt64) -> UInt64 { entry | 1 }
    @_semantics("tarwin.context.any")
    public func withdrawn(_ entry: UInt64) -> UInt64 { entry & ~1 }
  }
#endif

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The heap's large range on aarch64. The composition keeps one at a
  /// fixed address and gives the heap `armLargeMappingPlatform` over it.
  ///
  /// The kernel half's translations are global, and the inner-shareable
  /// invalidation instructions reach every processor by themselves, so a
  /// withdrawal is complete everywhere when `withdraw` returns and `settle`
  /// has nothing left to do.
  public struct ArmKernelLargeRange {
    public var tables: KernelLargeRangeTables<Aarch64KernelLeafFormat>
    private let asidBits: UInt8
    /// Invalidations the processor refused. Not zero means a withdrawn page
    /// may still be reachable through a cached translation.
    public private(set) var refusedInvalidations: UInt64 = 0

    /// Nil for an ASID width the machine cannot have.
    public init?(tables: KernelLargeRangeTables<Aarch64KernelLeafFormat>, asidBits: UInt8) {
      guard armASIDWidthValid(asidBits) else { return nil }
      self.tables = tables
      self.asidBits = asidBits
    }

    @_semantics("tarwin.context.any")
    private mutating func invalidate(_ operation: ArmTlbiOp, _ address: UInt64) -> Bool {
      // Global translations match whatever ASID the instruction names. The
      // operand still depends on the regime's descriptor format: under
      // FEAT_LPA2 the kernel half is 52 bits wide and the 48-bit operand
      // encoding would name another address.
      if armInvalidateStage1(
        operation, va: address, asid: 0, asidBits: asidBits,
        format: tables.format.format)
      { return true }
      refusedInvalidations &+= 1
      return false
    }

    /// The first access after the stores must see them: the invalidation
    /// primitive ends in the barriers that guarantee it (DSB, ISB), and the
    /// one instruction it issues removes nothing, since no processor caches
    /// an invalid descriptor.
    @_semantics("tarwin.context.any")
    public mutating func expose(address: UInt64, length: UInt64) {
      guard tables.change(address: address, length: length, reachable: true) != 0 else { return }
      _ = invalidate(.vale1is, address)
    }

    /// One last-level instruction per page, or every stage-one translation
    /// once that is more instructions than one edit may issue
    /// (`armLiveEditMaximumInvalidations`): more than was asked, never less.
    @_semantics("tarwin.context.any")
    public mutating func withdraw(address: UInt64, length: UInt64) {
      guard tables.change(address: address, length: length, reachable: false) != 0 else { return }
      if length >> 14 <= armLiveEditMaximumInvalidations {
        var page = address
        var remaining = length
        var complete = true
        while remaining != 0, complete {
          complete = invalidate(.vale1is, page)
          page &+= 16384
          remaining -= 16384
        }
        if complete { return }
      }
      _ = invalidate(.vmalle1is, 0)
    }
  }

  /// The `LargeMappingPlatform` of `range` (MM-218), for `KernelHeap`'s
  /// `largeMapping:`.
  // Invariant: The caller of this `@unsafe` function passes an initialized
  // `ArmKernelLargeRange` at an address that stays valid, and is reached
  // through nothing but the platform returned, for as long as the heap
  // given that platform is used. The heap calls `expose` and `withdraw`
  // under its lock, so the two never run at once.
  @_semantics("tarwin.context.any")
  @unsafe public func armLargeMappingPlatform(
    _ range: UnsafeMutablePointer<ArmKernelLargeRange>
  ) -> LargeMappingPlatform {
    // Invariant: the context word is the pointer given above, under the
    // contract stated there.
    unsafe LargeMappingPlatform(
      context: UnsafeRawPointer(range),
      expose: { context, address, length in
        guard let context = unsafe context else { return }
        unsafe UnsafeMutablePointer(
          mutating: context.assumingMemoryBound(to: ArmKernelLargeRange.self)
        ).pointee.expose(address: UInt64(address), length: UInt64(length))
      },
      withdraw: { context, address, length in
        guard let context = unsafe context else { return }
        unsafe UnsafeMutablePointer(
          mutating: context.assumingMemoryBound(to: ArmKernelLargeRange.self)
        ).pointee.withdraw(address: UInt64(address), length: UInt64(length))
      },
      settle: { _ in })
  }
#endif
