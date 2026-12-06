import KCore
import TarwinMM

/// The hosted machine's user translation format for tarwin-mm's production
/// `UserPageTable` radix walker.
///
/// The hosted machine is not a fourth reference ISA. This format therefore
/// keeps the geometry of the host-page profile it represents — x64's 4 KiB,
/// 9-bit, four-level 47-bit user translation or aarch64's 16 KiB, 11-bit,
/// four-level 47-bit user translation — while using a small hosted encoding
/// whose every control bit is explicit. That separation is deliberate: the
/// reference-ISAs' bit-level encoders are validated in `tarwin-mm/ports`,
/// while this port makes tarwin-mm's production table edits drive the hosted
/// machine's translation cache without copying either encoder into the host
/// machine model.
///
/// Entries are little-endian-independent 64-bit values because they are
/// memory words, not bytes. Bit 0 names a table and bit 1 a leaf. Leaf bit
/// 2 is write, bit 3 execute, bits 4...5 the cache policy, bit 6 tagging,
/// bit 7 the grouped-large-page hint and bit 8 access evidence. The physical
/// address occupies its natural aligned bits below bit 52. Every other bit
/// is reserved. Valid-to-valid replacement always uses the break-before-make
/// form because the hosted table never substitutes one live translation for
/// another as one atomic hardware operation.
public struct HostedTranslationFormat: TranslationFormat, Sendable {
  private static let tableBit: UInt64 = 1
  private static let leafBit: UInt64 = 2
  private static let writeBit: UInt64 = 4
  private static let executeBit: UInt64 = 8
  private static let cacheShift: UInt64 = 4
  private static let taggedBit: UInt64 = 1 << 6
  private static let groupedBit: UInt64 = 1 << 7
  private static let accessedBit: UInt64 = 1 << 8
  private static let physicalBits = 52

  /// log2 of the hosted machine's page and table page.
  public let pageShift: Int
  /// log2 of the entries in one table, matching the host-page profile.
  public let indexBits: Int
  /// The architecture whose user translation geometry this profile follows.
  public let architecture: MemoryArchitecture

  /// The format for a hosted unit whose page size is `1 << pageShift`.
  /// Only the two host-page profiles Tarwin validates are admitted: 4 KiB
  /// pages use x64 geometry and 16 KiB pages use aarch64 geometry.
  public init?(pageShift: Int) {
    switch pageShift {
    case 12:
      self.pageShift = 12
      indexBits = 9
      architecture = .x64
    case 14:
      self.pageShift = 14
      indexBits = 11
      architecture = .aarch64
    default:
      return nil
    }
  }

  /// The format of `unit`'s machine pages.
  public init?(unitPageBytes: Int) {
    guard unitPageBytes > 0, unitPageBytes & (unitPageBytes - 1) == 0 else { return nil }
    self.init(pageShift: unitPageBytes.trailingZeroBitCount)
  }

  public var levels: Int { 4 }
  public var userBits: Int { 47 }
  public var newEntryNeedsInvalidation: Bool { false }

  private var pageMask: UInt64 { (UInt64(1) << UInt64(pageShift)) - 1 }
  private var physicalMask: UInt64 {
    ((UInt64(1) << UInt64(Self.physicalBits)) - 1) & ~pageMask
  }
  private var allowedLeafControl: UInt64 {
    Self.tableBit | Self.leafBit | Self.writeBit | Self.executeBit
      | (3 << Self.cacheShift) | Self.taggedBit | Self.groupedBit | Self.accessedBit
  }

  private func spanMask(depth: Int) -> UInt64 {
    (UInt64(1) << UInt64(pageShift + indexBits * depth)) - 1
  }

  private func physicalIsEncodable(_ physical: UInt64, depth: Int) -> Bool {
    physical & spanMask(depth: depth) == 0 && physical < UInt64(1) << UInt64(Self.physicalBits)
  }

  private func supportsLargeLeaf(depth: Int) -> Bool {
    pageShift == 12 ? depth == 1 || depth == 2 : depth == 1
  }

  public func groupEntries(depth: Int) -> Int {
    // Sixteen KiB pages follow aarch64's 128-entry contiguous 2 MiB form.
    pageShift == 14 && depth == 0 ? 128 : 0
  }

  public func largePage(_ kind: LargePageKind) -> (depth: Int, grouped: Bool)? {
    if pageShift == 12 {
      switch kind {
      case .x64Page2MiB: return (1, false)
      case .x64Page1GiB: return (2, false)
      default: return nil
      }
    }
    switch kind {
    case .aarch64Contiguous2MiB: return (0, true)
    case .aarch64Block32MiB: return (1, false)
    default: return nil
    }
  }

  public func kind(_ entry: UInt64, depth: Int) -> TranslationEntryKind? {
    guard depth >= 0, depth < levels else { return nil }
    if entry == 0 { return .invalid }
    // Bits above the physical field are never implemented by the hosted
    // format. Low bits not belonging to the entry's kind are reserved too.
    guard entry & ~(physicalMask | pageMask) == 0 else { return nil }
    let type = entry & (Self.tableBit | Self.leafBit)
    if type == Self.tableBit {
      guard depth > 0, entry & pageMask & ~Self.tableBit == 0 else { return nil }
      return .table
    }
    guard type == Self.leafBit else { return nil }
    guard entry & pageMask & ~allowedLeafControl == 0 else { return nil }
    if architecture == .x64, entry & Self.taggedBit != 0 { return nil }
    if entry & Self.groupedBit != 0, groupEntries(depth: depth) <= 1 { return nil }
    return .leaf
  }

  public func table(physical: UInt64) -> UInt64 {
    guard physicalIsEncodable(physical, depth: 0) else { return 0 }
    return physical | Self.tableBit
  }

  public func tablePhysical(_ entry: UInt64) -> UInt64 { entry & physicalMask }

  public func leaf(_ leaf: TranslationLeaf, depth: Int, grouped: Bool) -> UInt64 {
    guard depth >= 0, depth < levels, physicalIsEncodable(leaf.physical, depth: depth),
      !(leaf.writable && leaf.executable), (!grouped || groupEntries(depth: depth) > 1),
      depth == 0 || supportsLargeLeaf(depth: depth)
    else { return 0 }
    // The hosted machine has one tagged memory type, ordinary cached memory
    // with allocation tags. A tagged leaf cannot also ask for another type,
    // and the x64 host-page profile has no memory-tagging architecture.
    guard !leaf.tagged || architecture == .aarch64, !leaf.tagged || leaf.cachePolicy == .writeBack
    else { return 0 }
    var entry = leaf.physical | Self.leafBit | Self.accessedBit
    if leaf.writable { entry |= Self.writeBit }
    if leaf.executable { entry |= Self.executeBit }
    if leaf.tagged { entry |= Self.taggedBit }
    if grouped { entry |= Self.groupedBit }
    let cache: UInt64
    switch leaf.cachePolicy {
    case .writeBack: cache = 0
    case .writeCombining: cache = 1
    case .uncached: cache = 2
    case .device: cache = 3
    }
    return entry | cache << Self.cacheShift
  }

  public func decode(_ entry: UInt64, depth: Int, index: Int)
    -> (leaf: TranslationLeaf, grouped: Bool)?
  {
    guard kind(entry, depth: depth) == .leaf else { return nil }
    let physical = entry & physicalMask
    guard physicalIsEncodable(physical, depth: depth) else { return nil }
    let policy: MemoryCachePolicy
    switch (entry >> Self.cacheShift) & 3 {
    case 0: policy = .writeBack
    case 1: policy = .writeCombining
    case 2: policy = .uncached
    default: policy = .device
    }
    return (
      TranslationLeaf(
        physical: physical,
        writable: entry & Self.writeBit != 0,
        executable: entry & Self.executeBit != 0,
        cachePolicy: policy,
        tagged: entry & Self.taggedBit != 0),
      entry & Self.groupedBit != 0
    )
  }

  public func replacementNeedsBreak(old: UInt64, new: UInt64, depth: Int) -> Bool {
    old != new
  }

  public func leafAccessed(_ entry: UInt64, depth: Int) -> Bool {
    entry & Self.accessedBit != 0
  }

  public func clearingLeafAccess(_ entry: UInt64, depth: Int) -> UInt64 {
    entry & ~Self.accessedBit
  }
}
