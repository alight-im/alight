#if !hasFeature(Embedded) || arch(x86_64)
  import KCore
  import TarwinArchX64
  import TarwinMM

  /// x64's user translation for `UserPageTable`: four or five levels of
  /// 4 KiB tables over the lower half, with 2 MiB and (where the processor
  /// has them) 1 GiB pages (Tarwin.md sections 13.1 and 13.2). Every entry
  /// is the architecture package's own encoding, with accessed set and, on a
  /// writable leaf, dirty: a leaf is published by the fault that is the
  /// access, and the memory manager counts a page as written from the
  /// moment it is published writable, so the processor's locked update of
  /// those bits on first use would tell it nothing. Later uses are the
  /// aging scan's evidence: it clears accessed once an epoch and hardware
  /// sets it again (decision MM-233).
  public struct X64TranslationFormat: TranslationFormat {
    public let la57: Bool
    /// Physical address bits of the machine.
    public let paBits: UInt8
    public let page1GiB: Bool

    public init(la57: Bool, paBits: UInt8, page1GiB: Bool) {
      self.la57 = la57
      self.paBits = paBits
      self.page1GiB = page1GiB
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
      return (
        TranslationLeaf(
          physical: entry & 0x000f_ffff_ffff_f000 & ~extent, writable: entry & 2 != 0,
          executable: entry >> 63 == 0, cachePolicy: policy),
        false
      )
    }

    public func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x20 != 0 }

    public func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x20) }

    public func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
      guard depth >= 0, depth < levels else { return true }
      switch x64LiveEdit(old: old, new: new, level: UInt8(depth), la57: la57) {
      case .unchanged, .store, .storeThenInvalidate: return false
      case .breakBeforeMake, nil: return true
      }
    }
  }
#endif
