#if !hasFeature(Embedded) || arch(riscv64)
  import KCore
  import TarwinArchRv64
  import TarwinMM

  /// rv64's user translation for `UserPageTable`: Sv48 or Sv57 over the
  /// lower half, 2 MiB and 1 GiB leaves, and Svnapot 64 KiB runs where the
  /// harts have them (Tarwin.md sections 13.1 and 13.2). Every entry is the
  /// architecture package's own encoding. Untracked writable leaves keep the
  /// conservative already-dirty form because publication is the last certain
  /// write observation. With dirty tracking enabled they instead carry the
  /// RSW marker, accessed set and dirty clear: a Svade hart reports the first
  /// write as a page fault whose software transition sets dirty, while an
  /// Svadu hart updates it in the walker. Either way the memory manager
  /// consumes exact write evidence before re-arming the leaf or withdrawing
  /// its write authority. Access aging uses the same scan in either mode
  /// (decision MM-233).
  public struct Rv64TranslationFormat: TranslationFormat {
    public let sv57: Bool
    /// A valid entry stored over an invalid one is seen without a fence.
    public let svvptc: Bool
    public let svnapot: Bool
    /// Leaves may override the memory type. Without it the platform's
    /// attributes of the physical range are the memory type of every
    /// mapping of it, and the override bits stay zero.
    public let svpbmt: Bool
    /// Publish writable ordinary data leaves with the RSW dirty-tracking
    /// marker, accessed set and dirty clear rather than the conservative
    /// already-dirty form.
    public let dirtyTracking: Bool

    public init(
      sv57: Bool, svvptc: Bool, svnapot: Bool, svpbmt: Bool,
      dirtyTracking: Bool = false
    ) {
      self.sv57 = sv57
      self.svvptc = svvptc
      self.svnapot = svnapot
      self.svpbmt = svpbmt
      self.dirtyTracking = dirtyTracking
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
      let tracked = dirtyTracking && leaf.writable && !leaf.executable && policy != .device
      guard leaf.dirtyState == .untracked || tracked else { return 0 }
      var entry: UInt64
      if tracked {
        switch depth {
        case 0 where grouped:
          entry = rvUserDirtyTrackedNapot64KiBPageCached(
            leaf.physical & ~UInt64(0xffff), cachePolicy: policy, sv57: sv57)
        case 0:
          entry = rvUserDirtyTrackedPageCached(leaf.physical, cachePolicy: policy, sv57: sv57)
        case 1:
          entry = rvUserDirtyTrackedLargePageCached(
            leaf.physical, cachePolicy: policy, level: .page2MiB, sv57: sv57)
        case 2:
          entry = rvUserDirtyTrackedLargePageCached(
            leaf.physical, cachePolicy: policy, level: .page1GiB, sv57: sv57)
        default: return 0
        }
        guard entry != 0 else { return 0 }
        if leaf.dirtyState == .dirty {
          entry = rvDirtyAfterWriteEntry(entry, level: UInt8(depth), sv57: sv57)
        }
        return entry
      }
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
      let writable = entry & 4 != 0
      let executable = entry & 8 != 0
      var dirtyState = TranslationDirtyState.untracked
      if dirtyTracking && writable && !executable && policy != .device {
        switch rvDirtyTrackingState(of: entry, level: UInt8(depth), sv57: sv57) {
        case .writableClean: dirtyState = .clean
        case .writableDirty: dirtyState = .dirty
        default: return nil
        }
      }
      return (
        TranslationLeaf(
          physical: number << 12, writable: writable, executable: executable,
          cachePolicy: policy, dirtyState: dirtyState),
        grouped
      )
    }

    public func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x40 != 0 }

    public func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x40) }

    public func clearingLeafDirty(_ entry: UInt64, depth: Int) -> UInt64 {
      rvDirtyRearmedEntry(entry, level: UInt8(depth), sv57: sv57)
    }

    public func accessDirtyFaultTransition(
      _ entry: UInt64, depth: Int, access: PageFaultAccess, cause: PageFaultCause
    ) -> UInt64 {
      let rvAccess: RvMemoryFaultAccess
      switch access {
      case .read: rvAccess = .read
      case .write: rvAccess = .write
      case .execute: rvAccess = .execute
      }
      let rvCause: RvMemoryFaultCause = cause == .translation ? .translation : .permission
      return rvAccessDirtyFaultTransition(
        access: rvAccess, cause: rvCause, leaf: entry, level: UInt8(depth), sv57: sv57)
    }

    public func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
      guard depth >= 0, depth < levels else { return true }
      switch rvLiveEdit(old: old, new: new, level: UInt8(depth), sv57: sv57, svvptc: svvptc) {
      case .unchanged, .store, .storeThenInvalidate: return false
      case .breakBeforeMake, nil: return true
      }
    }
  }
#endif
