import KCore

/// A value byte source over bytes a test already holds, used to prove the
/// streamed archive boundary and the in-memory convenience form are the same
/// artifact proof.
struct ArchiveArrayBytes: ByteSource {
  var bytes: [UInt8]

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    precondition(offset < UInt64(bytes.count))
    return bytes[Int(offset)]
  }
}
