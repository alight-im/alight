/// Exact aggregate access state of one 16 KiB stage-one table page whose
/// entries are expected to be empty or links to lower tables. This operation
/// applies to levels zero, one and two. It is not a leaf-table scan: present
/// leaves, blocks and foreign table encodings are all nonempty non-links and
/// therefore part of `nonLinkEntries`.
public struct ArmTableAccessScan: Equatable, Sendable {
  /// Entries that are architecturally invalid because they are zero.
  public let emptyEntries: Int
  /// Valid Tarwin table links whose FEAT_HAFT access bit is clear.
  public let cleanLinks: Int
  /// Valid Tarwin table links whose FEAT_HAFT access bit is set.
  public let accessedLinks: Int
  /// Nonempty entries that are not exact Tarwin table links. Any nonzero
  /// count makes a whole-table aging update refuse closed: it may be a leaf,
  /// a block, or corruption, but it is not something this operation may
  /// reinterpret as link-aging state.
  public let nonLinkEntries: Int

  @_semantics("tarwin.context.any")
  public init(emptyEntries: Int, cleanLinks: Int, accessedLinks: Int, nonLinkEntries: Int) {
    self.emptyEntries = emptyEntries
    self.cleanLinks = cleanLinks
    self.accessedLinks = accessedLinks
    self.nonLinkEntries = nonLinkEntries
  }

  /// Every link whose aging evidence is currently observable.
  @_semantics("tarwin.context.any")
  public var links: Int { cleanLinks + accessedLinks }
}

/// The fixed number of 64-bit descriptors in one 16 KiB granule table.
public let armTableDescriptorCount = 2048

/// Scan one complete stage-one table page for FEAT_HAFT link-aging evidence
/// without allocation. nil refuses a partial table: silently accepting a
/// prefix would let an owner treat memory outside the architectural table as
/// scanned evidence. Nonempty non-links are reported rather than modified or
/// skipped; this scan is exact evidence, not a recursive walker.
// Invariant: `table.count == armTableDescriptorCount` is checked first, so
// every index in `0..<armTableDescriptorCount` is inside the caller-provided
// buffer when it is non-nil. `base` exists for a nonempty buffer.
@_semantics("tarwin.context.any")
@unsafe public func armScanTableAccess(
  in table: UnsafeBufferPointer<UInt64>, format: ArmDescriptorFormat = .bits48
) -> ArmTableAccessScan? {
  guard table.count == armTableDescriptorCount, let base = table.baseAddress else { return nil }
  var empty = 0
  var clean = 0
  var accessed = 0
  var nonLink = 0
  for index in 0..<armTableDescriptorCount {
    let entry = unsafe base[index]
    if entry == 0 {
      empty += 1
    } else if armTableDescriptorValid(entry, format: format) {
      if entry & armTableAccessFlagBit == 0 { clean += 1 } else { accessed += 1 }
    } else {
      nonLink += 1
    }
  }
  return ArmTableAccessScan(
    emptyEntries: empty, cleanLinks: clean, accessedLinks: accessed,
    nonLinkEntries: nonLink)
}

/// Clear the FEAT_HAFT access bit of every exact table link in one complete
/// table page and return how many links were rearmed. Empty entries remain
/// empty. The operation is all-or-nothing with respect to foreign state: if
/// any nonempty entry is not an exact table link, nothing is written and nil
/// is returned, because the caller may have supplied the wrong level or a
/// corrupt table. Hardware may set an access bit again concurrently with the
/// rearm store; losing that one sample is ordinary aging raciness, while no
/// permission or address bit is ever rewritten.
// Invariant: `table.count == armTableDescriptorCount` is checked first, so
// every index in `0..<armTableDescriptorCount` is inside the caller-provided
// mutable buffer when it is non-nil. The preflight proves every write index
// valid and the entry exact before any mutation.
@_semantics("tarwin.context.any")
@unsafe public func armRearmTableAccess(
  in table: UnsafeMutableBufferPointer<UInt64>, format: ArmDescriptorFormat = .bits48
) -> Int? {
  guard table.count == armTableDescriptorCount, let base = table.baseAddress else { return nil }
  var count = 0
  for index in 0..<armTableDescriptorCount {
    let entry = unsafe base[index]
    if entry == 0 { continue }
    guard armTableDescriptorValid(entry, format: format) else { return nil }
    if entry & armTableAccessFlagBit != 0 { count += 1 }
  }
  for index in 0..<armTableDescriptorCount {
    let entry = unsafe base[index]
    if entry != 0 { unsafe base[index] = entry & ~armTableAccessFlagBit }
  }
  return count
}
