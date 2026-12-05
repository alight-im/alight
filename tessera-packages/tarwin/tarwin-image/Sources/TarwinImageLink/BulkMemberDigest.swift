import KCore
import Tarboot

/// Compare the BLAKE3-256 of one archive member extent with the digest its
/// TIRA directory carries, using bounded bulk reads when the hosted source
/// supports them.
///
/// tarboot's byte-source digest is the firmware proof and is retained as the
/// exact fallback for sources that can only answer one byte at a time. A
/// hosted artifact file can instead copy a bounded extent in one operation;
/// hashing those copied extents through tarboot's incremental BLAKE3 stream
/// keeps the same digest semantics without turning every byte of a large
/// member into a separate source call. A short or failed bulk read is a
/// mismatch: mutation or truncation means the member cannot be shown to be
/// the extent the directory digest authenticates.
public func bootSetMemberDigestMatches<S: ByteSource>(
  _ archive: S, offset: UInt64, length: UInt64,
  expected: UnsafeRawBufferPointer,
  scratch: inout BootBlake3Scratch
) -> Bool {
  guard expected.count == 32, expected.baseAddress != nil,
    offset <= archive.byteCount(), length <= archive.byteCount() - offset
  else { return false }
  guard let bulk = archive as? any BulkByteSource else {
    return bootMemberDigestMatches(
      archive, offset: offset, length: length, expected: expected, scratch: &scratch)
  }
  guard let digest = bulkStreamedBootBLAKE3(bulk, offset: offset, length: length)
  else { return false }

  var difference: UInt8 = 0
  for index in 0..<32 { difference |= digest[index] ^ expected[index] }
  return difference == 0
}

/// The BLAKE3-256 of one exact extent of a bulk byte source, streamed in
/// bounded 1 MiB copies through tarboot's incremental proof.
///
/// This is the same digest tarboot's byte-at-a-time composition produces —
/// both are tarboot's one BLAKE3 construction over identical bytes, this form
/// merely supplies them in bulk — so an artifact identity or member digest
/// computed here is interchangeable with the firmware proof's. Nil means the
/// source could not supply the whole admitted extent: mutation or truncation
/// mid-stream, which is never digested as substitute evidence.
func bulkStreamedBootBLAKE3(
  _ bulk: any BulkByteSource, offset: UInt64, length: UInt64
) -> InlineArray<32, UInt8>? {
  guard offset <= bulk.byteCount(), length <= bulk.byteCount() - offset else { return nil }
  var stream = BootBlake3Stream()
  var position: UInt64 = 0
  while position < length {
    let amount64 = min(UInt64(1 << 20), length - position)
    let amount = Int(amount64)
    guard let chunk = bulk.bytesAt(offset + position, count: amount),
      chunk.count == amount
    else { return nil }
    let appended = chunk.withUnsafeBytes { bytes in
      stream.append(bytes)
    }
    guard appended else { return nil }
    position += amount64
  }
  return stream.finish()
}
