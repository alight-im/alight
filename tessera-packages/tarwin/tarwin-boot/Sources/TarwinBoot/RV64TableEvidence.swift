import KCore

// ACPI's RISC-V Hart Capabilities Table (ACPI 6.6 section 5.2.37): a header,
// then nodes. An ISA string node (type 0) carries one ISA string, an MMU
// node (type 2) the largest paged mode, and each hart info node (type
// 0xffff) names a hart by its ACPI processor UID and points at the nodes
// that describe it.

/// The byte after an optional version (`2`, `2p1`) starting at `at`.
private func afterVersion<S: ByteSource>(_ s: S, _ at: UInt64, _ end: UInt64) -> UInt64 {
  func digit(_ p: UInt64) -> Bool { p < end && s.byteAt(p) >= 0x30 && s.byteAt(p) <= 0x39 }
  var p = at
  while digit(p) { p += 1 }
  if p > at, p < end, s.byteAt(p) == 0x70, digit(p + 1) {
    p += 1
    while digit(p) { p += 1 }
  }
  return p
}

/// Where a trailing version of the multi-letter name `start ..< end` begins,
/// or `end` when it has none.
private func versionStart<S: ByteSource>(_ s: S, _ start: UInt64, _ end: UInt64) -> UInt64 {
  func digit(_ p: UInt64) -> Bool { s.byteAt(p) >= 0x30 && s.byteAt(p) <= 0x39 }
  var p = end
  while p > start, digit(p - 1) { p -= 1 }
  guard p < end else { return end }
  if p > start + 1, s.byteAt(p - 1) == 0x70, digit(p - 2) {
    var q = p - 1
    while q > start, digit(q - 1) { q -= 1 }
    return q
  }
  return p
}

/// Mark every extension an ISA string names (the unprivileged specification's
/// naming conventions, lower case): `rv64`, single-letter extensions each
/// with an optional version, then multi-letter extensions separated by
/// underscores. `g` is IMAFD with Zicsr and Zifencei. Names the snapshot has
/// no position for add nothing. False when the string is not an RV64 string.
private func markISAString<S: ByteSource>(
  _ s: S, at: UInt64, end: UInt64, _ presence: inout (UInt64, UInt64, UInt64)
) -> Bool {
  guard end - at >= 5, matches(s, at: at, length: 4, "rv64") else { return false }
  var p = at + 4
  // Single letters, up to the first multi-letter prefix or underscore.
  while p < end {
    let letter = s.byteAt(p)
    if letter == 0x5f || letter == 0x7a || letter == 0x73 || letter == 0x78 { break }
    guard letter >= 0x61, letter <= 0x7a else { return false }
    if letter == 0x67 {
      var bit: UInt64 = 0
      while bit <= 4 {
        markRV64Extension(&presence, bit)
        bit += 1
      }
      markRV64Extension(&presence, 33)
      markRV64Extension(&presence, 34)
    } else {
      let start = p
      _ = markNamedRV64Extension(&presence) { matches(s, at: start, length: 1, $0) }
    }
    p = afterVersion(s, p + 1, end)
  }
  while p < end {
    if s.byteAt(p) == 0x5f {
      p += 1
      continue
    }
    var stop = p
    while stop < end, s.byteAt(stop) != 0x5f { stop += 1 }
    let start = p
    var length = stop - start
    // A name is first taken whole (`ss1p13` ends in digits of its own), then
    // without a trailing version.
    if !markNamedRV64Extension(&presence, { matches(s, at: start, length: length, $0) }) {
      length = versionStart(s, start, stop) - start
      if length > 0, length < stop - start {
        _ = markNamedRV64Extension(&presence) { matches(s, at: start, length: length, $0) }
      }
    }
    p = stop
  }
  return true
}

/// Reduce what ACPI's RHCT says about one hart to the rv64 discovery
/// snapshot `admitRV64ProcessorEvidence` decodes (decision BO-071).
///
/// The hart is the one hart info node whose ACPI processor UID is
/// `processorUID`. It must point at exactly one ISA string node and exactly
/// one MMU node; the ISA string sets the extension positions and the MMU
/// node the paged modes (Sv39, Sv48 or Sv57, each including the smaller
/// ones, and with them Svbare). `sbiVersion` is the exact
/// `sbi_get_spec_version` value and `vlenb` the CSR read on that hart;
/// neither is in the table.
///
/// Returns false, leaving `words` zero, when the table is malformed or fails
/// its checksum, the hart is absent or named twice, or it lacks either node.
/// The snapshot is only as true as the table: the caller takes the table
/// from verified firmware.
public func tableRV64ProcessorEvidence<S: ByteSource>(
  _ s: S, processorUID: UInt32, sbiVersion: UInt64, vlenb: UInt64,
  into words: UnsafeMutableBufferPointer<UInt64>
) -> Bool {
  guard words.count >= rv64DiscoverySnapshotWords else { return false }
  for index in 0..<words.count { words[index] = 0 }
  guard s.byteCount() >= 56, little(s, at: 0, bytes: 4) == 0x5443_4852 else { return false }
  let length = little(s, at: 4, bytes: 4)
  guard length >= 56, length <= s.byteCount() else { return false }
  var sum: UInt8 = 0
  for index in 0..<length { sum &+= s.byteAt(index) }
  guard sum == 0 else { return false }
  let count = little(s, at: 48, bytes: 4)
  let first = little(s, at: 52, bytes: 4)
  guard first >= 56 else { return false }
  /// Type and size of the node at `at`, when one fits there.
  func node(_ at: UInt64) -> (type: UInt64, size: UInt64)? {
    guard at >= 56, at < length, length - at >= 6 else { return nil }
    let size = little(s, at: at + 2, bytes: 2)
    guard size >= 6, size <= length - at else { return nil }
    return (little(s, at: at, bytes: 2), size)
  }
  /// Whether a node of the array starts at `offset`.
  func starts(_ offset: UInt64) -> Bool {
    var at = first
    for _ in 0..<count {
      guard let n = node(at) else { return false }
      if at == offset { return true }
      at += n.size
    }
    return false
  }
  var presence: (UInt64, UInt64, UInt64) = (0, 0, 0)
  var modes: UInt64?
  var named = false, described = false
  var at = first
  for _ in 0..<count {
    guard let n = node(at) else { return false }
    if n.type == 0xffff {
      guard n.size >= 12 else { return false }
      let offsets = little(s, at: at + 6, bytes: 2)
      guard (n.size - 12) / 4 >= offsets else { return false }
      if little(s, at: at + 8, bytes: 4) == UInt64(processorUID) {
        guard !named else { return false }
        named = true
        for index in 0..<offsets {
          let target = little(s, at: at + 12 + index * 4, bytes: 4)
          guard starts(target), let t = node(target) else { return false }
          if t.type == 0 {
            guard !described, t.size >= 8 else { return false }
            described = true
            let text = little(s, at: target + 6, bytes: 2)
            // The length counts the terminating NUL.
            guard text >= 1, text <= t.size - 8, s.byteAt(target + 8 + text - 1) == 0,
              markISAString(s, at: target + 8, end: target + 8 + text - 1, &presence)
            else { return false }
          } else if t.type == 2 {
            guard modes == nil, t.size >= 8 else { return false }
            switch s.byteAt(target + 7) {
            case 0: modes = 1
            case 1: modes = 3
            case 2: modes = 7
            default: return false
            }
          }
        }
      }
    }
    at += n.size
  }
  guard named, described, let modes else { return false }
  markRV64Extension(&presence, rv64Sv39)
  markRV64Extension(&presence, rv64Svbare)
  words[0] = 1
  words[1] = presence.0
  words[2] = presence.1
  words[3] = presence.2
  words[4] = sbiVersion
  words[5] = modes >> 1
  words[6] = vlenb
  return true
}
