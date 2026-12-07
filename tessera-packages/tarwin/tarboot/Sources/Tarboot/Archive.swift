import KCore

// TIR 29.6. The caller pins an immutable archive throughout checking and use.
// Member offsets describe bytes, not trusted images: verify the platform
// signature and each uncompressed BLAKE3 digest before using any payload.
public struct BootMember {
  public internal(set) var validArchive: Bool
  public internal(set) var found: Bool
  public internal(set) var offset: UInt64
  public internal(set) var stored: UInt64
  public internal(set) var size: UInt64
  public internal(set) var compression: UInt8
  public internal(set) var digestAt: UInt64
}

func emptyMember() -> BootMember {
  return BootMember(
    validArchive: false, found: false, offset: 0, stored: 0, size: 0, compression: 0, digestAt: 0)
}

func pathLength<S: ByteSource>(_ src: S, pos: inout UInt64) -> UInt64 {
  var n: UInt64 = 0
  var shift: UInt64 = 0
  while shift <= 63 && pos < src.byteCount() {
    let b = src.byteAt(pos)
    pos += 1
    if shift == 63 && b > 1 { return 0 }
    n = n | (UInt64(b & 127) << shift)
    if b < 128 {
      if shift != 0 && b == 0 { return 0 }
      return n
    }
    shift += 7
  }
  return 0
}

func scalarBytes<S: ByteSource>(_ s: S, at: UInt64, end: UInt64) -> UInt64 {
  let b = s.byteAt(at)
  if b < 128 { return 1 }
  if b < 194 || b > 244 { return 0 }
  var n: UInt64 = 2
  if b >= 240 { n = 4 } else if b >= 224 { n = 3 }
  if n > end - at { return 0 }
  let second = s.byteAt(at + 1)
  if (b == 224 && second < 160) || (b == 237 && second >= 160) || (b == 240 && second < 144)
    || (b == 244 && second >= 144)
  {
    return 0
  }
  var i: UInt64 = 1
  while i < n {
    if (s.byteAt(at + i) & 192) != 128 { return 0 }
    i += 1
  }
  return n
}

func componentAllowed<S: ByteSource>(_ s: S, start: UInt64, length: UInt64) -> Bool {
  if length == 0 { return false }
  if s.byteAt(start) != 46 { return true }
  return length != 1 && (length != 2 || s.byteAt(start + 1) != 46)
}

func archivePath<S: ByteSource>(_ s: S, start: UInt64, length: UInt64) -> Bool {
  let end = start + length
  var p = start
  var component = start
  if length >= 2 && s.byteAt(start + 1) == 58 {
    let first = s.byteAt(start) | 32
    if first >= 97 && first <= 122 { return false }
  }
  while p < end {
    let b = s.byteAt(p)
    if b == 0 || b == 92 { return false }
    if b == 47 {
      if !componentAllowed(s, start: component, length: p - component) { return false }
      component = p + 1
    }
    let n = scalarBytes(s, at: p, end: end)
    if n == 0 { return false }
    p += n
  }
  return componentAllowed(s, start: component, length: end - component)
}

/// Whether one byte string is a valid TIRA member path: UTF-8 scalars only,
/// nonempty components, no NUL or backslash, no drive-letter prefix and no
/// `.` or `..` component. Producers use the same rule the archive scan
/// enforces before writing a member rather than discovering a malformed
/// archive only after its bytes exist.
public func validBootArchivePath<N: ByteSource>(_ name: N) -> Bool {
  name.byteCount() > 0 && archivePath(name, start: 0, length: name.byteCount())
}

func comparePaths<S: ByteSource, T: ByteSource>(
  _ a: S, pa: UInt64, na: UInt64, b: T, pb: UInt64, nb: UInt64
) -> Int32 {
  var i: UInt64 = 0
  while i < na && i < nb {
    let x = a.byteAt(pa + i)
    let y = b.byteAt(pb + i)
    if x < y { return -1 }
    if x > y { return 1 }
    i += 1
  }
  if na < nb { return -1 }
  if na > nb { return 1 }
  return 0
}

struct BootArchiveEntry {
  let pathOffset: UInt64
  let pathLength: UInt64
  let member: BootMember
}

/// Validate the complete archive once, visiting every member in sorted-path
/// order. A visitor must not use a member unless this scan returns true:
/// malformed later bytes invalidate every earlier match.
func scanBootArchive<S: ByteSource>(_ src: S, visit: (BootArchiveEntry) -> Void) -> Bool {
  let end = src.byteCount()
  if end < 24 || little(src, at: 0, bytes: 8) != 0x0000_0001_4152_4954
    || little(src, at: 12, bytes: 4) != 0
  {
    return false
  }
  let count = little(src, at: 8, bytes: 4)
  let table = little(src, at: 16, bytes: 8)
  if table < 24 || table > end || count == 0 || count > (end - table) / 59 { return false }
  var pos = table
  var prev: UInt64 = 0
  var prevBytes: UInt64 = 0
  var payloadEnd: UInt64 = 24
  var i: UInt64 = 0
  while i < count {
    let bytes = pathLength(src, pos: &pos)
    if bytes == 0 || bytes > end - pos || !archivePath(src, start: pos, length: bytes) {
      return false
    }
    if i != 0 && comparePaths(src, pa: prev, na: prevBytes, b: src, pb: pos, nb: bytes) >= 0 {
      return false
    }
    let pathOffset = pos
    prev = pos
    prevBytes = bytes
    pos += bytes
    if end - pos < 57 { return false }
    let offset = little(src, at: pos, bytes: 8)
    let stored = little(src, at: pos + 8, bytes: 8)
    let size = little(src, at: pos + 16, bytes: 8)
    let codec = src.byteAt(pos + 24)
    if offset < 24 || offset > table || stored > table - offset || codec > 1
      || (codec == 0 && stored != size) || (codec == 1 && stored == 0)
    {
      return false
    }
    // TIRA stores member payloads in the same bytewise order as the sorted
    // directory. Holes are inert padding, but moving backwards is not the
    // canonical independent-member layout even when the byte extents happen
    // not to overlap.
    guard offset >= payloadEnd else { return false }
    payloadEnd = offset + stored
    visit(BootArchiveEntry(
      pathOffset: pathOffset, pathLength: bytes,
      member: BootMember(
        validArchive: false, found: true, offset: offset, stored: stored, size: size,
        compression: codec, digestAt: pos + 25)))
    pos += 57
    i += 1
  }
  return pos == end
}

/// Validate the complete TIRA structure and every member's BLAKE3 digest in
/// one sorted archive walk.
///
/// The structural scan still runs to the final byte after a digest mismatch:
/// malformed trailing directory bytes invalidate the whole archive and must
/// not be hidden by an earlier payload result. The digest closure receives
/// the member payload offset, uncompressed size and exact 32 directory digest
/// bytes. It is the caller's constant-time cryptographic comparison boundary.
/// Compressed container members are refusal evidence because boot validation
/// authenticates only the exact uncompressed payload bytes it consumes. A
/// true result means the complete archive is structurally valid and every
/// member digest held; it does not authenticate the archive signature.
public func validateBootArchiveMemberDigests<S: ByteSource>(
  _ archive: S,
  memberDigest: (S, UInt64, UInt64, UnsafeRawBufferPointer) -> Bool
) -> Bool {
  var digestsValid = true
  let structureValid = scanBootArchive(archive) { entry in
    var expected = InlineArray<32, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &expected) { bytes in
      for index in 0..<32 {
        bytes[index] = archive.byteAt(entry.member.digestAt + UInt64(index))
      }
    }
    if entry.member.compression != 0 {
      digestsValid = false
    } else {
      let matches = withUnsafeBytes(of: expected) { digest in
        memberDigest(archive, entry.member.offset, entry.member.size, digest)
      }
      if !matches { digestsValid = false }
    }
  }
  return structureValid && digestsValid
}

/// Validate every member digest with tarboot's streaming BLAKE3 implementation
/// over the ordinary byte-source transport.
public func bootArchiveMemberDigestsMatch<S: ByteSource>(
  _ archive: S, scratch: inout BootBlake3Scratch
) -> Bool {
  validateBootArchiveMemberDigests(archive) { source, offset, size, expected in
    bootMemberDigestMatches(
      source, offset: offset, length: size, expected: expected, scratch: &scratch)
  }
}

/// Validate every member digest with tarboot's streaming BLAKE3 implementation
/// over exact bounded bulk source reads.
public func bootArchiveMemberDigestsMatchBulk<S: BootBulkByteSource>(
  _ archive: S, scratch: inout BootBlake3Scratch
) -> Bool {
  validateBootArchiveMemberDigests(archive) { source, offset, size, expected in
    bootMemberDigestMatchesBulk(
      source, offset: offset, length: size, expected: expected, scratch: &scratch)
  }
}

// A malformed later member invalidates earlier matches. A valid miss is
// distinct from an invalid archive. Paths are compared as unsigned UTF-8.
public func findBootMember<S: ByteSource, N: ByteSource>(_ src: S, name: N) -> BootMember {
  var member = emptyMember()
  guard scanBootArchive(src, visit: { entry in
    if comparePaths(src, pa: entry.pathOffset, na: entry.pathLength,
      b: name, pb: 0, nb: name.byteCount()) == 0
    {
      member = entry.member
    }
  }) else { return emptyMember() }
  member.validArchive = true
  return member
}
