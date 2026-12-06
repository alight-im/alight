import Foundation
import TarwinUpdate

// Exact artifact comparison is a validation primitive, not a convenience
// digest check. Release containers are deterministic byte objects, so
// validation reproduces the artifact authenticated inputs imply and compares
// both files in bounded chunks. The digest returned with a successful match
// is accumulated in that same comparison pass: callers constructing audit
// evidence therefore bind the byte object comparison itself validated rather
// than reopening the mutable artifact for a second, unbound pass.

private func readComparisonChunk(_ handle: FileHandle, count: Int) -> Data? {
  var result = Data()
  while result.count < count {
    let piece: Data?
    do { piece = try handle.read(upToCount: count - result.count) }
    catch { return nil }
    guard let piece, !piece.isEmpty else { break }
    result.append(piece)
  }
  return result
}

/// Compare two artifact files byte for byte in bounded streaming chunks.
/// The result is nil for a size difference, changed byte, non-file input or
/// read failure. On equality the digest and byte count describe the complete
/// object read during this comparison; because the files are equal, either
/// side is the same digest subject.
func exactPackagingFileBytesAndDigest(
  _ first: URL, _ second: URL
) -> (bytes: UInt64, digest: Digest256)? {
  func regularFile(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else { return false }
    return values.isRegularFile == true && values.isSymbolicLink != true
  }
  guard regularFile(first), regularFile(second),
    let left = try? FileHandle(forReadingFrom: first),
    let right = try? FileHandle(forReadingFrom: second)
  else { return nil }
  defer {
    try? left.close()
    try? right.close()
  }
  var hash = SHA256()
  var total: UInt64 = 0
  while true {
    guard let leftPiece = readComparisonChunk(left, count: 1024 * 1024),
      let rightPiece = readComparisonChunk(right, count: 1024 * 1024),
      leftPiece.count == rightPiece.count
    else { return nil }
    if leftPiece.isEmpty { return (total, hash.finish()) }
    guard leftPiece == rightPiece else { return nil }
    total += UInt64(leftPiece.count)
    leftPiece.withUnsafeBytes { hash.update($0) }
  }
}

/// Boolean form of exact artifact comparison for validation lanes that do
/// not need the digest established by the pass.
func exactPackagingFileBytes(_ first: URL, _ second: URL) -> Bool {
  exactPackagingFileBytesAndDigest(first, second) != nil
}
