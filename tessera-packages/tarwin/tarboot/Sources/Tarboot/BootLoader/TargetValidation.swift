// Wire-format validators for the Tessera target and entitlement notes,
// extracted for the boot profile's no-allocation image inspection.
extension ELFReader {
  func entitlementList(_ ext: Range<Int>) -> Bool {
    guard ext.count >= 2, bytes[ext.lowerBound] == 91, bytes[ext.upperBound - 1] == 93 else {
      return false
    }
    let end = ext.upperBound - 1
    var pos = ext.lowerBound + 1
    if pos == end { return true }
    var previous: Range<Int>?
    while pos < end {
      guard bytes[pos] == 34 else { return false }
      let start = pos + 1
      var scan = JSONNameBytes(r: self, pos: start, end: end)
      while scan.pos < end && bytes[scan.pos] != 34 {
        guard scan.next() != nil else { return false }
      }
      let name = start..<scan.pos
      guard scan.pos < end, wireText(name) else { return false }
      if let old = previous {
        var a = JSONNameBytes(r: self, pos: old.lowerBound, end: old.upperBound)
        var b = JSONNameBytes(r: self, pos: start, end: scan.pos)
        var less = false
        while let bv = b.next() {
          guard let av = a.next() else {
            less = true
            break
          }
          if av != bv {
            less = av < bv
            break
          }
        }
        guard less else { return false }
      }
      previous = name
      pos = scan.pos + 1
      if pos == end { return true }
      guard bytes[pos] == 44 else { return false }
      pos += 1
    }
    return false
  }

  func wireVersion(_ at: Int) -> Bool {
    (1...99).contains(bytes[at]) && (1...12).contains(bytes[at + 1])
      && (1...5).contains(bytes[at + 2])
  }

  func validTarget(_ extent: Range<Int>, machine: UInt16) -> Bool {
    var c = WireCursor(reader: self, pos: extent.lowerBound, end: extent.upperBound)
    guard let name = c.text(), c.features(), let at = c.take(2), c.pos == c.end else {
      return false
    }
    var split = name.lowerBound
    while split < name.upperBound && bytes[split] != 43 && bytes[split] != 58 { split += 1 }
    let base = name.lowerBound..<split
    if name == base
      && (nameEquals(base, "aarch64.base") || nameEquals(base, "x64.v3")
        || nameEquals(base, "rv64.base"))
    {
      return matchesW0Baseline(.init(rebasing: bytes[extent]), machine: machine)
    }
    // Full modifier and feature support must be checked against the CPU at launch.
    var scale: UInt8
    switch machine {
    case ElfMachine.aarch64:
      if nameEquals(base, "aarch64.v9") {
        scale = 0
      } else if nameEquals(base, "aarch64.base") || nameEquals(base, "aarch64.v86") {
        scale = 1
      } else {
        return false
      }
    case ElfMachine.x64:
      if nameEquals(base, "x64.v3") {
        scale = 2
      } else if nameEquals(base, "x64.v4") || nameEquals(base, "x64.avx10_2")
        || nameEquals(base, "x64.apx")
      {
        scale = 4
      } else {
        return false
      }
    case ElfMachine.rv64:
      guard nameEquals(base, "rv64.base") || nameEquals(base, "rv64.zvk") else { return false }
      scale = 0
    default: return false
    }
    return bytes[at] == (scale == 0 ? 0 : 1) && bytes[at + 1] == scale
      && targetFeatureClosureMatches(.init(rebasing: bytes[extent]), machine: machine)
  }
}

/// Size the caller's hash/relocation-validation workspace in BlakeCv elements. This
/// checks the directory's bounds, not the file's ID or semantic validity.

func loaderRecordsPermitted(profile: UInt8, records: LoaderDirectory, gpuEntries: UInt32) -> Bool {
  guard profile == 3 else { return true }
  return records[.authenticated].count == 0 && records[.imports].count == 0
    && records[.runtime].count == 0 && !records.hasDispatch && records[.tls].count == 0
    && records[.features].count == 0 && gpuEntries == 0
}

struct JSONNameBytes {
  let r: ELFReader
  var pos: Int
  let end: Int

  private func hex(_ byte: UInt8) -> UInt8? {
    if (48...57).contains(byte) { return byte - 48 }
    if (97...102).contains(byte) { return byte - 87 }
    return nil
  }

  // Read one decoded byte of a canonical RFC 8785 string. The caller
  // identifies the end quote and validates UTF-8 over the encoded span.
  mutating func next() -> UInt8? {
    guard pos < end else { return nil }
    let c = r.bytes[pos]
    pos += 1
    if c != 92 { return c >= 32 && c != 34 ? c : nil }
    guard pos < end else { return nil }
    let escape = r.bytes[pos]
    pos += 1
    switch escape {
    case 34, 92: return escape
    case 98: return 8
    case 116: return 9
    case 110: return 10
    case 102: return 12
    case 114: return 13
    case 117:
      guard end - pos >= 4, r.bytes[pos] == 48, r.bytes[pos + 1] == 48,
        let hi = hex(r.bytes[pos + 2]), let lo = hex(r.bytes[pos + 3])
      else { return nil }
      let v = hi << 4 | lo
      pos += 4
      switch v {
      case 0...7, 11, 14...31: return v
      default: return nil
      }
    default: return nil
    }
  }
}


/// Whether TVISA 26.11.1 assigns a runtime-entry identifier.
///
/// Development identifiers are part of the published range but remain useful
/// only when trusted runtime policy resolves them; this predicate recognizes
/// the identifier space, it does not authorize development hooks in a build.
public func knownRuntimeIdentifier(_ identifier: UInt16) -> Bool {
  if (0x0001...0x0012).contains(identifier) || (0x0020...0x0021).contains(identifier)
    || (0x0030...0x0033).contains(identifier) || (0x0040...0x0041).contains(identifier)
    || (0x0050...0x0053).contains(identifier) || (0x0060...0x0065).contains(identifier)
    || (0x0070...0x0082).contains(identifier) || (0x0170...0x0182).contains(identifier)
    || (0x0088...0x0097).contains(identifier) || identifier == 0x00a0 || identifier == 0x00a8 || identifier == 0x00b0
    || (0xf000...0xffff).contains(identifier)
  {
    return true
  }
  if (0x0800...0x0862).contains(identifier) || (0x0880...0x08e2).contains(identifier) {
    return identifier & 3 != 3
  }
  return false
}

