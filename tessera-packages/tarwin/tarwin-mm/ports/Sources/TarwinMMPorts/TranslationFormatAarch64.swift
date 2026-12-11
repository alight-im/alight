#if !hasFeature(Embedded) || arch(arm64)
  import KCore
  import TarwinArchAarch64
  import TarwinMM

  /// aarch64's user translation for `UserPageTable`: the 16 KiB granule's
  /// four levels over a 47-bit user range, 32 MiB blocks one level up, and
  /// 2 MiB runs of 128 pages with the contiguous hint (Tarwin.md sections
  /// 13.1 and 13.2). Every entry is the architecture package's own encoding
  /// in the descriptor format the machine selected: the user address width
  /// stays 47 bits in either format, while FEAT_LPA2 widens the physical
  /// output a frame or table may name to 52 bits.
  public struct Aarch64TranslationFormat: TranslationFormat {
    /// The permission encoding both roots of the machine use.
    public let layout: ArmPermissionLayout
    /// The machine has memory tagging and its tagged memory type programmed;
    /// without it a tagged leaf cannot be encoded.
    public let tagging: Bool
    /// The descriptor format the regime's TCR_ELx.DS bit selected. Tables of
    /// the two formats are never interchangeable because descriptor bits
    /// [9:8] are shareability in one and physical-output bits in the other.
    public let descriptorFormat: ArmDescriptorFormat
    /// Request dirty-tracked publication of writable ordinary data leaves.
    /// The encoding exists only in the direct permission layout, so the
    /// format's `dirtyTracking` conformance property is false under
    /// permission indirection even when this seed is true.
    public let dirtyTrackingRequested: Bool

    public init(
      layout: ArmPermissionLayout, tagging: Bool,
      descriptorFormat: ArmDescriptorFormat = .bits48,
      dirtyTracking: Bool = false
    ) {
      self.layout = layout
      self.tagging = tagging
      self.descriptorFormat = descriptorFormat
      dirtyTrackingRequested = dirtyTracking
    }

    public var architecture: MemoryArchitecture { .aarch64 }
    public var pageShift: Int { 14 }
    public var indexBits: Int { 11 }
    public var levels: Int { 4 }
    public var userBits: Int { 47 }
    public var newEntryNeedsInvalidation: Bool { false }
    public var dirtyTracking: Bool { dirtyTrackingRequested && layout == .direct }

    public func groupEntries(depth: Int) -> Int {
      depth == 0 ? armContiguous2MiBPageCount : 0
    }

    public func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? {
      switch kind {
      case .aarch64Contiguous2MiB: (0, true)
      case .aarch64Block32MiB: (1, false)
      default: nil
      }
    }

    public func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
      guard depth >= 0, depth <= 3 else { return nil }
      switch armStageOneDescriptorKind(
        entry, level: UInt8(3 - depth), format: descriptorFormat)
      {
      case .invalid: return .invalid
      case .table: return .table
      case .leaf: return .leaf
      case nil: return nil
      }
    }

    public func table(physical: UInt64) -> UInt64 {
      armTableDescriptor(physical, format: descriptorFormat)
    }

    public func tablePhysical(_ entry: UInt64) -> UInt64 {
      descriptorFormat.outputAddress(entry)
    }

    public func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
      guard depth == 0 || (depth == 1 && !grouped) else { return 0 }
      let tracked = dirtyTracking && leaf.writable && !leaf.executable
        && leaf.cachePolicy != .device
      guard leaf.dirtyState == .untracked || tracked else { return 0 }
      var entry: UInt64
      if tracked {
        if leaf.tagged {
          guard tagging, leaf.cachePolicy == .writeBack else { return 0 }
          entry =
            depth == 0
            ? armUserDirtyTrackedTaggedPage(
              leaf.physical, lpa2: descriptorFormat == .bits52, layout: layout)
            : armUserDirtyTrackedTaggedBlock32MiB(
              leaf.physical, lpa2: descriptorFormat == .bits52, layout: layout)
        } else {
          entry =
            depth == 0
            ? armUserDirtyTrackedPageCached(
              leaf.physical, lpa2: descriptorFormat == .bits52,
              cachePolicy: leaf.cachePolicy, layout: layout)
            : armUserDirtyTrackedBlock32MiBCached(
              leaf.physical, lpa2: descriptorFormat == .bits52,
              cachePolicy: leaf.cachePolicy, layout: layout)
        }
        guard entry != 0 else { return 0 }
        if leaf.dirtyState == .dirty {
          entry = armDirectDirtyAfterWriteEntry(
            entry, level: UInt8(3 - depth), layout: layout, format: descriptorFormat)
          guard entry != 0 else { return 0 }
        }
      } else if leaf.tagged {
        // Tagged memory is one memory type: ordinary cached memory with tags.
        guard tagging, leaf.cachePolicy == .writeBack else { return 0 }
        entry =
          depth == 0
          ? armUserTaggedPage(
            leaf.physical, write: leaf.writable, execute: leaf.executable,
            lpa2: descriptorFormat == .bits52)
          : armUserTaggedBlock32MiB(
            leaf.physical, write: leaf.writable, execute: leaf.executable,
            lpa2: descriptorFormat == .bits52)
      } else {
        entry =
          depth == 0
          ? armUserPageCached(
            leaf.physical, write: leaf.writable, execute: leaf.executable,
            lpa2: descriptorFormat == .bits52, cachePolicy: leaf.cachePolicy)
          : armUserBlock32MiBCached(
            leaf.physical, write: leaf.writable, execute: leaf.executable,
            lpa2: descriptorFormat == .bits52, cachePolicy: leaf.cachePolicy)
      }
      guard entry != 0 else { return 0 }
      // Executable user pages are guarded for branch targets; under
      // permission indirection the read-only index is the one with bit 51.
      if leaf.executable { entry |= UInt64(1) << 50 }
      if layout == .guarded && !leaf.writable && !leaf.executable { entry |= UInt64(1) << 51 }
      if grouped { entry |= UInt64(1) << 52 }
      return entry
    }

    public func decode(_ entry: UInt64, depth: Int, index: Int)
      -> (leaf: TranslationLeaf, grouped: Bool)?
    {
      // Bit 6 is what makes a leaf a user one.
      guard kind(entry, depth: depth) == .leaf, entry & 0x40 != 0 else { return nil }
      let policy: MemoryCachePolicy
      var tagged = false
      switch (entry >> 2) & 7 {
      case armCacheAttrIndex(.writeBack): policy = .writeBack
      case armCacheAttrIndex(.device): policy = .device
      case armCacheAttrIndex(.writeCombining): policy = .writeCombining
      case armCacheAttrIndex(.uncached): policy = .uncached
      case armTaggedMemoryAttrIndex:
        policy = .writeBack
        tagged = true
      default: return nil
      }
      var writable = entry & 0x80 == 0
      let executable = entry & (UInt64(1) << 54) == 0
      var dirtyState = TranslationDirtyState.untracked
      if dirtyTracking && !executable && policy != .device {
        switch armDirectDirtyState(
          of: entry, level: UInt8(3 - depth), layout: layout, format: descriptorFormat)
        {
        case .writableClean:
          writable = true
          dirtyState = .clean
        case .writableDirty:
          writable = true
          dirtyState = .dirty
        default:
          break
        }
      }
      return (
        TranslationLeaf(
          physical: descriptorFormat.outputAddress(entry), writable: writable,
          executable: executable, cachePolicy: policy, tagged: tagged,
          dirtyState: dirtyState),
        entry & (UInt64(1) << 52) != 0
      )
    }

    public func leafAccessed(_ entry: UInt64, depth: Int) -> Bool { entry & 0x400 != 0 }

    public func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 { entry & ~UInt64(0x400) }

    public func clearingLeafDirty(_ entry: UInt64, depth: Int) -> UInt64 {
      armDirectDirtyRearmedEntry(
        entry, level: UInt8(3 - depth), layout: layout, format: descriptorFormat)
    }

    public func accessDirtyFaultTransition(
      _ entry: UInt64, depth: Int, access: PageFaultAccess, cause: PageFaultCause
    ) -> UInt64 {
      let armAccess: ArmMemoryFaultAccess
      switch access {
      case .read: armAccess = .read
      case .write: armAccess = .write
      case .execute: armAccess = .execute
      }
      let armCause: ArmMemoryFaultCause
      switch cause {
      case .translation: armCause = .translation
      case .permission: armCause = .permission
      case .tagCheck: armCause = .tagCheck
      }
      if armCause == .translation {
        // The architecture reports an access-flag fault as a translation
        // fault. A present leaf can explain that fault only when its flag is
        // clear; republish exactly that evidence without widening the access
        // the leaf logically permits. A write to a clean DBM leaf may then
        // still take its separate dirty-state permission fault.
        guard entry & 0x400 == 0,
          let decoded = decode(entry, depth: depth, index: 0)
        else { return 0 }
        switch access {
        case .read:
          break
        case .write:
          guard decoded.leaf.writable else { return 0 }
        case .execute:
          guard decoded.leaf.executable else { return 0 }
        }
        return entry | 0x400
      }
      return armDirectDirtyWriteFaultTransition(
        access: armAccess, cause: armCause, leaf: entry, level: UInt8(3 - depth),
        layout: layout, format: descriptorFormat)
    }

    public func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
      guard depth >= 0, depth <= 3 else { return true }
      switch armStageOneLiveEdit(
        old: old, new: new, level: UInt8(3 - depth), format: descriptorFormat)
      {
      case .unchanged, .store, .storeThenInvalidate: return false
      case .breakBeforeMake, nil: return true
      }
    }
  }
#endif
