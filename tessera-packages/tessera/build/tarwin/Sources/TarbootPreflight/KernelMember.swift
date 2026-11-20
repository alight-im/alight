import KCore
import Tarboot

private struct ArchiveBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// Caller-owned scratch for tarboot's streaming BLAKE3 implementation.
/// Reuse between members is safe; each verification resets the frontier.
public typealias DigestScratch = BootBlake3Scratch

/// Compares content against the TIRA directory, not against a platform trust anchor.
/// Inputs are pinned immutable memory for the duration of this call.
public func memberDigestMatches(
  _ bytes: UnsafeRawBufferPointer, digest: UnsafeRawBufferPointer,
  scratch: inout DigestScratch
) -> Bool {
  bootMemberDigestMatches(
    ArchiveBytes(bytes: bytes), offset: 0, length: UInt64(bytes.count),
    expected: digest, scratch: &scratch)
}

public enum RawBootMember {
  case invalidArchive, notFound, compressed, digestMismatch
  case intact(Range<Int>)
}

public enum KernelPreflight {
  case invalidArchive, notFound, compressed, digestMismatch, invalidELF
  /// Directory range is archive-relative; all image ranges are member-relative.
  /// Does not authorize loading, relocation, mapping or branching to the entry.
  case inspected(member: Range<Int>, image: InspectedImage)
}

/// Inspect a raw member of the same immutable archive throughout.
/// The caller still must authenticate the manifest, signer, notes and rollback
/// counter, and keep exactly these bytes pinned through subsequent policy checks.
public func inspectRawMember(
  _ archive: UnsafeRawBufferPointer, path: UnsafeRawBufferPointer,
  scratch: inout DigestScratch
)
  -> RawBootMember
{
  let member = findBootMember(ArchiveBytes(bytes: archive), name: ArchiveBytes(bytes: path))
  guard member.validArchive else { return .invalidArchive }
  guard member.found else { return .notFound }
  guard member.compression == 0 else { return .compressed }
  // findBootMember validated the complete directory and bounded both extents
  // by archive.count. A raw member's stored and uncompressed sizes are equal.
  let extent = Int(member.offset)..<Int(member.offset + member.size)
  let bytes = UnsafeRawBufferPointer(rebasing: archive[extent])
  let digest = UnsafeRawBufferPointer(
    rebasing: archive[Int(member.digestAt)..<Int(member.digestAt + 32)])
  guard memberDigestMatches(bytes, digest: digest, scratch: &scratch) else {
    return .digestMismatch
  }
  return .intact(extent)
}

public func inspectBootKernel(
  _ archive: UnsafeRawBufferPointer, path: UnsafeRawBufferPointer,
  target: UInt16, addressLimit: UInt64, scratch: inout DigestScratch
) -> KernelPreflight {
  let extent: Range<Int>
  switch inspectRawMember(archive, path: path, scratch: &scratch) {
  case .invalidArchive: return .invalidArchive
  case .notFound: return .notFound
  case .compressed: return .compressed
  case .digestMismatch: return .digestMismatch
  case .intact(let range): extent = range
  }
  let bytes = UnsafeRawBufferPointer(rebasing: archive[extent])
  guard
    let image = inspectELF(
      bytes, target: target, addressLimit: addressLimit,
      finalized: false, requiresEntry: true)
  else { return .invalidELF }
  return .inspected(member: extent, image: image)
}
