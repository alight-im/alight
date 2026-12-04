// Raw page-table-entry validation for the gated writer (Tarwin.md section
// 25.2.1). The gated writer "validates every write against the invariants of
// the data it protects": for page tables that means the 64-bit word about to
// be stored, not a caller's description of it. This file decodes the exact
// hardware encoding of one entry on each kernel architecture, and decides
// the write from the decoded hardware meaning plus the protected role of the
// physical memory the entry names. A caller therefore cannot describe a
// mapping as read-only data and store a writable, executable word.
//
// Decoding is fail-closed: an encoding the architecture reserves, or one
// this kernel never produces, is refused rather than interpreted.

/// Which half of the address space the table being edited translates.
public enum PageTableSpace: Equatable, Sendable {
  /// The lower half: a process's own address space.
  case user
  /// The upper half: the kernel's address space, shared by every process.
  case kernel
}

/// The hardware meaning of one leaf entry. Permissions are those the entry
/// itself grants; enclosing table entries can only restrict them, so a
/// decision made from the leaf alone is sound for every table path.
public struct PageTableLeaf: Equatable, Sendable {
  public let physicalAddress: UInt64
  public let byteCount: UInt64
  /// Some mode can store through this mapping.
  public let writable: Bool
  /// User mode can read (and, when `writable`, store) through this mapping.
  public let userAccessible: Bool
  /// User mode can execute from this mapping.
  public let userExecutable: Bool
  /// Kernel mode can execute from this mapping.
  public let kernelExecutable: Bool

  public init(
    physicalAddress: UInt64, byteCount: UInt64, writable: Bool,
    userAccessible: Bool, userExecutable: Bool, kernelExecutable: Bool
  ) {
    self.physicalAddress = physicalAddress
    self.byteCount = byteCount
    self.writable = writable
    self.userAccessible = userAccessible
    self.userExecutable = userExecutable
    self.kernelExecutable = kernelExecutable
  }
}

public enum DecodedPageTableEntry: Equatable, Sendable {
  /// The entry translates nothing. Storing it only removes authority.
  case notPresent
  /// The entry names the next-level table at this physical address.
  case table(physicalAddress: UInt64)
  case leaf(PageTableLeaf)
}

/// Bytes of one translation table (and of the smallest page) on an
/// architecture: 16 KiB on aarch64, 4 KiB on x64 and rv64 (section 7.1).
public func pageTableByteCount(_ architecture: CpuArchitecture) -> UInt64 {
  switch architecture {
  case .aarch64: return 16_384
  case .x64, .rv64: return 4_096
  }
}

private func bit(_ word: UInt64, _ index: UInt64) -> Bool {
  (word >> index) & 1 != 0
}

/// AArch64 stage-1 descriptor, 16 KiB granule, 48-bit output addresses, in
/// the two-privilege-level regime the kernel runs in. Depth 0 is level 3.
private func decodeAArch64(_ word: UInt64, _ depth: UInt8) -> DecodedPageTableEntry? {
  guard depth <= 3 else { return nil }
  guard bit(word, 0) else { return .notPresent }
  let isTableOrPage = bit(word, 1)
  let addressMask: UInt64 = 0x0000_FFFF_FFFF_C000
  if depth > 0 && isTableOrPage {
    return .table(physicalAddress: word & addressMask)
  }
  let byteCount: UInt64
  switch depth {
  case 0:
    // Level 3 with bit 1 clear is a reserved encoding.
    guard isTableOrPage else { return nil }
    byteCount = 16_384
  case 1:
    // A level 2 block spans 32 MiB. Bit 16 can be FEAT_BBM's translation
    // hint on hardware with that extension, but this decoder is given no
    // feature evidence and the kernel does not produce the bit; it is
    // rejected with the low output-address bits, which are all reserved here.
    guard word & 0x0000_0000_01FF_C000 == 0 else { return nil }
    byteCount = 32 << 20
  default:
    // The 16 KiB granule has no block at levels 0 and 1 without 52-bit
    // addressing, which this kernel does not enable.
    return nil
  }
  let userAccess = bit(word, 6)
  let readOnly = bit(word, 7)
  return .leaf(
    PageTableLeaf(
      physicalAddress: word & addressMask & ~(byteCount - 1), byteCount: byteCount,
      writable: !readOnly, userAccessible: userAccess,
      userExecutable: userAccess && !bit(word, 54), kernelExecutable: !bit(word, 53)))
}

/// x64 four- and five-level paging entry. Depth 0 is the page table, 1 the
/// page directory, 2 the directory-pointer table, 3 and 4 the upper levels.
private func decodeX64(_ word: UInt64, _ depth: UInt8) -> DecodedPageTableEntry? {
  guard depth <= 4 else { return nil }
  guard bit(word, 0) else { return .notPresent }
  let addressMask: UInt64 = 0x000F_FFFF_FFFF_F000
  let large = bit(word, 7)
  let byteCount: UInt64
  switch depth {
  case 0:
    byteCount = 4_096
  case 1, 2:
    guard large else { return .table(physicalAddress: word & addressMask) }
    byteCount = depth == 1 ? 2 << 20 : 1 << 30
    // Bit 12 of a large entry is its memory-type bit; the output-address
    // bits below the page size are reserved and must be zero.
    guard word & addressMask & (byteCount - 1) & ~UInt64(0x1000) == 0 else { return nil }
  default:
    // The page-size bit is reserved in the two upper levels.
    guard !large else { return nil }
    return .table(physicalAddress: word & addressMask)
  }
  let user = bit(word, 2)
  let executable = !bit(word, 63)
  // With SMEP mandatory (section 5.1) the kernel never executes a
  // user-accessible page, and user mode never reaches a supervisor page.
  return .leaf(
    PageTableLeaf(
      physicalAddress: word & addressMask & ~(byteCount - 1), byteCount: byteCount,
      writable: bit(word, 1), userAccessible: user,
      userExecutable: user && executable, kernelExecutable: !user && executable))
}

/// RISC-V Sv48 entry with Svpbmt and Svnapot. Depth 0 is the 4 KiB level.
private func decodeRV64(_ word: UInt64, _ depth: UInt8) -> DecodedPageTableEntry? {
  guard depth <= 3 else { return nil }
  guard bit(word, 0) else { return .notPresent }
  // Bits 60 through 54 are reserved; memory-type value 3 is reserved.
  guard word & 0x1FC0_0000_0000_0000 == 0 else { return nil }
  let memoryType = (word >> 61) & 3
  guard memoryType != 3 else { return nil }
  let contiguous = bit(word, 63)
  let readable = bit(word, 1)
  let writable = bit(word, 2)
  let executable = bit(word, 3)
  let user = bit(word, 4)
  let frame = (word >> 10) & 0x0000_0FFF_FFFF_FFFF
  if !readable && !writable && !executable {
    // A pointer to the next level: the last level cannot hold one, and the
    // user, accessed, dirty, memory-type and contiguous bits are reserved.
    guard depth > 0, !user, !bit(word, 6), !bit(word, 7), memoryType == 0, !contiguous
    else { return nil }
    return .table(physicalAddress: frame << 12)
  }
  // Writable without readable is a reserved combination.
  guard readable || !writable else { return nil }
  var byteCount = UInt64(4_096) << (9 * UInt64(depth))
  var base = frame
  if contiguous {
    // The only defined contiguous range is 64 KiB at the last level.
    guard depth == 0, frame & 0xF == 0x8 else { return nil }
    byteCount = 65_536
    base = frame & ~UInt64(0xF)
  } else {
    guard frame & ((UInt64(1) << (9 * UInt64(depth))) - 1) == 0 else { return nil }
  }
  // Supervisor mode never executes a user page; user mode reaches only
  // user pages.
  return .leaf(
    PageTableLeaf(
      physicalAddress: base << 12, byteCount: byteCount, writable: writable,
      userAccessible: user, userExecutable: user && executable,
      kernelExecutable: !user && executable))
}

/// Decode the word about to be stored into a translation table.
/// `depthFromLeaf` is 0 for the last-level table and grows toward the root.
/// Nil means the encoding is reserved or is one Tarwin never produces.
public func decodePageTableEntry(
  _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8
) -> DecodedPageTableEntry? {
  switch architecture {
  case .aarch64: return decodeAArch64(word, depthFromLeaf)
  case .x64: return decodeX64(word, depthFromLeaf)
  case .rv64: return decodeRV64(word, depthFromLeaf)
  }
}

/// The gated writer's decision for one page-table store.
///
/// `targetRole` reads the protected physical-page metadata for the exact
/// extent the entry names and returns its single role, or nil when the extent
/// is unknown, outside managed memory or not of one role. It is never derived
/// from the entry or from the requester.
///
/// The decision enforces section 25.2.1's invariants on the decoded hardware
/// meaning: no mapping is writable and executable in any combination of
/// modes; a code page is never writable; kernel memory is never reachable
/// from user mode; the kernel executes only kernel code and never a page user
/// mode can reach (section 25.2); a next-level pointer names only a
/// page-table page; and each half of the address space holds only its own
/// kind of mapping.
public func pageTableEntryWriteAllowed(
  _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
  space: PageTableSpace,
  targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?
) -> Bool {
  guard
    let decoded = decodePageTableEntry(
      word, architecture: architecture, depthFromLeaf: depthFromLeaf)
  else { return false }
  switch decoded {
  case .notPresent:
    return true
  case .table(let physicalAddress):
    return targetRole(physicalAddress, pageTableByteCount(architecture)) == .pageTable
  case .leaf(let leaf):
    let user = leaf.userAccessible || leaf.userExecutable
    guard user == (space == .user) else { return false }
    guard !(leaf.writable && (leaf.userExecutable || leaf.kernelExecutable)) else { return false }
    guard let role = targetRole(leaf.physicalAddress, leaf.byteCount) else { return false }
    if leaf.kernelExecutable {
      guard !user, role == .kernelCode else { return false }
    }
    return mappingAllowed(
      role,
      MappingRights(
        writable: leaf.writable,
        executable: user ? leaf.userExecutable : leaf.kernelExecutable,
        user: user))
  }
}

extension GatedWriter {
  /// Store one page-table entry through the gate. The word is validated from
  /// its hardware encoding inside the masked, alias-open window, and `store`
  /// receives exactly the validated word, so the checked value and the
  /// written value cannot differ.
  public mutating func writePageTableEntry<InterruptState>(
    _ word: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?,
    maskInterrupts: () -> InterruptState,
    openAlias: () -> Bool,
    store: (UInt64) -> Bool,
    closeAlias: () -> Bool,
    unmaskInterrupts: (InterruptState) -> Void
  ) -> GatedWriteOutcome {
    write(
      validate: {
        pageTableEntryWriteAllowed(
          word, architecture: architecture, depthFromLeaf: depthFromLeaf,
          space: space, targetRole: targetRole)
      },
      maskInterrupts: maskInterrupts,
      openAlias: openAlias,
      writeBytes: { store(word) },
      closeAlias: closeAlias,
      unmaskInterrupts: unmaskInterrupts)
  }
}
