#if !hasFeature(Embedded) || arch(x86_64)
  import KCore
  import TarwinArchX64
  import TarwinMM

  /// x64's user translation for `UserPageTable`: four or five levels of
  /// 4 KiB tables over the lower half, with 2 MiB and (where the processor
  /// has them) 1 GiB pages (Tarwin.md sections 13.1 and 13.2). Every entry
  /// is the architecture package's own encoding. Untracked writable leaves
  /// keep the conservative already-dirty form because publication is the last
  /// certain write observation. With dirty tracking enabled they are instead
  /// published writable-clean; the processor's locked dirty update is then the
  /// exact first-write evidence, which the memory manager consumes before it
  /// re-arms the leaf or withdraws its write authority. Software bit 11 marks
  /// that ownership: x64 hardware implements the dirty bit for every writable
  /// leaf, tracked or not, so the mark is what keeps an already-dirty
  /// conservative leaf from being reinterpreted as exact clean evidence.
  /// Access aging uses the same scan's accessed bit in either mode (decision
  /// MM-233).
  private let x64DirtyTrackingOwnershipBit = UInt64(1) << 11

  public struct X64TranslationFormat: TranslationFormat {
    public let la57: Bool
    /// Physical address bits of the machine.
    public let paBits: UInt8
    public let page1GiB: Bool
    /// Publish writable ordinary data leaves with clean machine dirty
    /// evidence rather than the conservative already-dirty form.
    public let dirtyTracking: Bool

    public init(la57: Bool, paBits: UInt8, page1GiB: Bool, dirtyTracking: Bool = false) {
      self.la57 = la57
      self.paBits = paBits
      self.page1GiB = page1GiB
      self.dirtyTracking = dirtyTracking
    }

    public var architecture: MemoryArchitecture { .x64 }
    public var pageShift: Int { 12 }
    public var indexBits: Int { 9 }
    public var levels: Int { la57 ? 5 : 4 }
    public var userBits: Int { la57 ? 56 : 47 }
    public var newEntryNeedsInvalidation: Bool { false }

    public func groupEntries(depth: Int) -> Int { 0 }

    public func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? {
      switch kind {
      case .x64Page2MiB: (1, false)
      case .x64Page1GiB: page1GiB ? (2, false) : nil
      default: nil
      }
    }

    public func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
      guard depth >= 0, depth < levels else { return nil }
      switch x64EntryKind(entry, level: UInt8(depth), la57: la57) {
      case .notPresent: return .invalid
      case .table: return .table
      case .leaf: return .leaf
      case nil: return nil
      }
    }

    // Present, writable, user: what a table entry allows is the union its
    // leaves then narrow.
    public func table(physical: UInt64) -> UInt64 { physical | 7 }
    public func tablePhysical(_ entry: UInt64) -> UInt64 { entry & 0x000f_ffff_ffff_f000 }

    public func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
      guard !grouped, !leaf.tagged else { return 0 }
      let tracked = dirtyTracking && leaf.writable && !leaf.executable
        && leaf.cachePolicy != .device
      guard leaf.dirtyState == .untracked || tracked else { return 0 }
      if tracked {
        var entry: UInt64
        switch depth {
        case 0:
          entry = x64UserDirtyTrackedPageCached(
            leaf.physical, paBits: paBits, cachePolicy: leaf.cachePolicy)
        case 1:
          entry = x64UserDirtyTrackedLargePageCached(
            leaf.physical, paBits: paBits, cachePolicy: leaf.cachePolicy, level: .page2MiB)
        case 2 where page1GiB:
          entry = x64UserDirtyTrackedLargePageCached(
            leaf.physical, paBits: paBits, cachePolicy: leaf.cachePolicy, level: .page1GiB)
        default: return 0
        }
        guard entry != 0 else { return 0 }
        // Bit 11 is x64 software ownership: the leaf's dirty bit is memory
        // management's exact write evidence. Its absence keeps conservative
        // untracked writable memory (whose constructor starts dirty) from
        // being silently reclassified as clean exact evidence later.
        entry |= x64DirtyTrackingOwnershipBit
        if leaf.dirtyState == .dirty {
          entry = x64DirtyAfterWriteEntry(entry, level: UInt8(depth), la57: la57, paBits: paBits)
        }
        return entry
      }
      let entry: UInt64
      switch depth {
      case 0:
        entry = x64UserPageCached(
          leaf.physical, paBits: paBits, write: leaf.writable, execute: leaf.executable,
          cachePolicy: leaf.cachePolicy)
      case 1:
        entry = x64UserLargePageCached(
          leaf.physical, paBits: paBits, write: leaf.writable, execute: leaf.executable,
          cachePolicy: leaf.cachePolicy, level: .page2MiB)
      case 2 where page1GiB:
        entry = x64UserLargePageCached(
          leaf.physical, paBits: paBits, write: leaf.writable, execute: leaf.executable,
          cachePolicy: leaf.cachePolicy, level: .page1GiB)
      default: return 0
      }
      guard entry != 0 else { return 0 }
      // Dirty only with write: a read-only dirty leaf is a shadow-stack page.
      return entry | 0x20 | (leaf.writable ? 0x40 : 0)
    }

    public func decode(_ entry: UInt64, depth: Int, index: Int)
      -> (leaf: TranslationLeaf, grouped: Bool)?
    {
      guard kind(entry, depth: depth) == .leaf, entry & 4 != 0 else { return nil }
      let patBit: UInt64 = depth == 0 ? 0x80 : 0x1000
      let pat =
        (entry & patBit != 0 ? 4 : 0) | (entry & 0x10 != 0 ? 2 : 0) | (entry & 8 != 0 ? 1 : 0)
        as UInt64
      let policy: MemoryCachePolicy
      switch pat {
      case x64CachePatIndex(.writeBack): policy = .writeBack
      case x64CachePatIndex(.writeCombining): policy = .writeCombining
      // Device memory has the same memory type.
      case x64CachePatIndex(.uncached): policy = .uncached
      default: return nil
      }
      let extent = (UInt64(1) << UInt64(12 + 9 * depth)) - 1
      let writable = entry & 2 != 0
      let executable = entry >> 63 == 0
      var dirtyState = TranslationDirtyState.untracked
      if dirtyTracking && writable && !executable && policy != .device && entry & x64DirtyTrackingOwnershipBit != 0 {
        switch x64LeafDirtyState(of: entry, level: UInt8(depth), la57: la57, paBits: paBits) {
        case .writableClean: dirtyState = .clean
        case .writableDirty: dirtyState = .dirty
        default: return nil
        }
      }
      return (
        TranslationLeaf(
          physical: entry & 0x000f_ffff_ffff_f000 & ~extent, writable: writable,
          executable: executable, cachePolicy: policy, dirtyState: dirtyState),
        false
      )
    }

    public func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x20 != 0 }

    public func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x20) }

    public func clearingLeafDirty(_ entry: UInt64, depth: Int) -> UInt64 {
      guard entry & x64DirtyTrackingOwnershipBit != 0 else { return 0 }
      return x64DirtyRearmedEntry(entry, level: UInt8(depth), la57: la57, paBits: paBits)
    }

    public func accessDirtyFaultTransition(
      _ entry: UInt64, depth: Int, access: PageFaultAccess, cause: PageFaultCause
    ) -> UInt64 {
      // The x64 walker performs the locked accessed/dirty update itself; a
      // valid write never needs a software accounting transition.
      0
    }

    public func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
      guard depth >= 0, depth < levels else { return true }
      switch x64LiveEdit(old: old, new: new, level: UInt8(depth), la57: la57) {
      case .unchanged, .store, .storeThenInvalidate: return false
      case .breakBeforeMake, nil: return true
      }
    }
  }
#endif
