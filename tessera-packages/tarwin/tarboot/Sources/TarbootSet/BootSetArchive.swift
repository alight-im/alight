import KCore
import Tarboot

// The producer of the boot-set archive tarboot reads (Tarwin §6.3; decision
// BO-048): members stored uncompressed in bytewise path order, then the
// directory with each member's extent and BLAKE3-256 digest. The archive is
// signed afterwards, as a whole, by the release signer.

public struct BootSetMember: Sendable {
  public var path: String
  public var bytes: [UInt8]
  public init(path: String, bytes: [UInt8]) {
    self.path = path
    self.bytes = bytes
  }
}

public enum BootSetArchiveError: Error, Equatable, Sendable {
  case noMembers
  case emptyMember(String)
  /// A path the archive reader does not accept; the path named is the one
  /// found at fault, or the first member when the reader refused the whole.
  case invalidPath(String)
  case duplicatePath(String)
}

private struct Bytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func little(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
}

/// Pack `members` into one archive. The result depends only on the set of
/// members, not on the order they are given in.
public func packBootSetArchive(_ members: [BootSetMember]) throws(BootSetArchiveError) -> [UInt8] {
  guard !members.isEmpty else { throw .noMembers }
  let ordered = members.sorted {
    $0.path.utf8.lexicographicallyPrecedes($1.path.utf8)
  }
  for (index, member) in ordered.enumerated() {
    let path = Array(member.path.utf8)
    guard !path.isEmpty, path.count < 128, !path.contains(0), path.first != 0x2f,
      path.last != 0x2f
    else { throw .invalidPath(member.path) }
    guard !member.bytes.isEmpty else { throw .emptyMember(member.path) }
    if index > 0, ordered[index - 1].path == member.path { throw .duplicatePath(member.path) }
  }
  var total = 24
  for member in ordered { total += member.bytes.count }
  var out: [UInt8] = []
  out.reserveCapacity(total + ordered.count * 192)
  out += Array("TIRA".utf8) + little(1, 4) + little(UInt64(ordered.count), 8)
  out += little(UInt64(total), 8)
  var directory: [UInt8] = []
  var scratch = BootBlake3Scratch()
  for member in ordered {
    let offset = out.count
    out += member.bytes
    let digest = member.bytes.withUnsafeBytes {
      bootBlake3(Bytes(bytes: $0), offset: 0, length: UInt64($0.count), scratch: &scratch)
    }
    // The extent is the member itself, so the digest always exists.
    guard let digest else { throw .emptyMember(member.path) }
    let path = Array(member.path.utf8)
    directory.append(UInt8(path.count))
    directory += path
    directory += little(UInt64(offset), 8) + little(UInt64(member.bytes.count), 8)
    directory += little(UInt64(member.bytes.count), 8) + [0]
    for index in 0..<32 { directory.append(digest[index]) }
  }
  out += directory
  // The reader is the judge of what an archive is: one lookup scans all of it.
  let first = Array(ordered[0].path.utf8)
  let readable = out.withUnsafeBytes { archive in
    first.withUnsafeBytes { name in
      let member = findBootMember(Bytes(bytes: archive), name: Bytes(bytes: name))
      return member.validArchive && member.found
    }
  }
  guard readable else { throw .invalidPath(ordered[0].path) }
  return out
}
