#if !hasFeature(Embedded) || arch(riscv64)
  import KCore
  import TarwinArchRv64
  import TarwinMM

  /// rv64's user translation for `UserPageTable`: Sv48 or Sv57 over the
  /// lower half, 2 MiB and 1 GiB leaves, and Svnapot 64 KiB runs where the
  /// harts have them (Tarwin.md sections 13.1 and 13.2). Every entry is the
  /// architecture package's own encoding, with accessed set and, on a
  /// writable leaf, dirty: a hart without hardware updating faults on a
  /// leaf that has them clear, the fault that publishes a leaf is the
  /// access, and the memory manager counts a page as written from the
  /// moment it is published writable. Later uses are the aging scan's
  /// evidence: it clears accessed once an epoch, and hardware or the
  /// access-fault republication path sets it again (decision MM-233).
  public struct Rv64TranslationFormat: TranslationFormat {
    public let sv57: Bool
    /// A valid entry stored over an invalid one is seen without a fence.
    public let svvptc: Bool
    public let svnapot: Bool
    /// Leaves may override the memory type. Without it the platform's
    /// attributes of the physical range are the memory type of every
    /// mapping of it, and the override bits stay zero.
    public let svpbmt: Bool

    public init(sv57: Bool, svvptc: Bool, svnapot: Bool, svpbmt: Bool) {
      self.sv57 = sv57
      self.svvptc = svvptc
      self.svnapot = svnapot
      self.svpbmt = svpbmt
    }

    public var architecture: MemoryArchitecture { .rv64 }
    public var pageShift: Int { 12 }
    public var indexBits: Int { 9 }
    public var levels: Int { sv57 ? 5 : 4 }
    public var userBits: Int { sv57 ? 56 : 47 }
    public var newEntryNeedsInvalidation: Bool { !svvptc }

    public func groupEntries(depth: Int) -> Int { depth == 0 && svnapot ? 16 : 0 }

    public func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? {
      switch kind {
      case .rv64Napot64KiB: svnapot ? (0, true) : nil
      case .rv64Page2MiB: (1, false)
      case .rv64Page1GiB: (2, false)
      default: nil
      }
    }

    public func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
      guard depth >= 0, depth < levels else { return nil }
      switch rvEntryKind(entry, level: UInt8(depth), sv57: sv57) {
      case .invalid: return .invalid
      case .table: return .table
      case .leaf: return .leaf
      case nil: return nil
      }
    }

    public func table(physical: UInt64) -> UInt64 { ((physical >> 12) << 10) | 1 }
    public func tablePhysical(_ entry: UInt64) -> UInt64 {
      ((entry >> 10) & ((UInt64(1) << 44) - 1)) << 12
    }

    public func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
      guard !leaf.tagged, !grouped || (depth == 0 && svnapot) else { return 0 }
      let policy = svpbmt ? leaf.cachePolicy : .writeBack
      let entry: UInt64
      switch depth {
      case 0 where grouped:
        // Every entry of a run holds the run's address; an entry's own page
        // follows from its place in the table.
        entry = rvUserNapot64KiBPageCached(
          leaf.physical & ~UInt64(0xffff), write: leaf.writable, execute: leaf.executable,
          cachePolicy: policy)
      case 0:
        entry = rvUserPageCached(
          leaf.physical, write: leaf.writable, execute: leaf.executable, cachePolicy: policy)
      case 1:
        entry = rvUserLargePageCached(
          leaf.physical, write: leaf.writable, execute: leaf.executable, cachePolicy: policy,
          level: .page2MiB)
      case 2:
        entry = rvUserLargePageCached(
          leaf.physical, write: leaf.writable, execute: leaf.executable, cachePolicy: policy,
          level: .page1GiB)
      default: return 0
      }
      guard entry != 0 else { return 0 }
      return entry | 0x40 | (leaf.writable ? 0x80 : 0)
    }

    public func decode(_ entry: UInt64, depth: Int, index: Int)
      -> (leaf: TranslationLeaf, grouped: Bool)?
    {
      // User and readable: every leaf this format writes is both.
      guard kind(entry, depth: depth) == .leaf, entry & 0x12 == 0x12 else { return nil }
      let policy: MemoryCachePolicy
      switch (entry >> 61) & 3 {
      case rvCachePbmt(.writeBack): policy = .writeBack
      // Write combining has the same override.
      case rvCachePbmt(.uncached): policy = .uncached
      case rvCachePbmt(.device): policy = .device
      default: return nil
      }
      let grouped = entry >> 63 != 0
      var number = (entry >> 10) & ((UInt64(1) << 44) - 1)
      if grouped { number = (number & ~UInt64(0xf)) | UInt64(index & 0xf) }
      return (
        TranslationLeaf(
          physical: number << 12, writable: entry & 4 != 0, executable: entry & 8 != 0,
          cachePolicy: policy),
        grouped
      )
    }

    public func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x40 != 0 }

    public func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x40) }

    public func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
      guard depth >= 0, depth < levels else { return true }
      switch rvLiveEdit(old: old, new: new, level: UInt8(depth), sv57: sv57, svvptc: svvptc) {
      case .unchanged, .store, .storeThenInvalidate: return false
      case .breakBeforeMake, nil: return true
      }
    }
  }
#endif
