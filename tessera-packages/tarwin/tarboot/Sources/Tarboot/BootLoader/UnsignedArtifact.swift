import KCore

private struct ZeroedDescriptorBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  let zeros: Range<Int>

  func byteCount() -> UInt64 { UInt64(bytes.count) }

  func byteAt(_ offset: UInt64) -> UInt8 {
    let index = Int(offset)
    return zeros.contains(index) ? 0 : bytes[index]
  }
}

/// Hash the complete unsigned image with exactly its 32-byte build-ID
/// descriptor zeroed, then compare all 32 original descriptor bytes. The ID
/// is integrity evidence for debugging only; it is not a launch credential.
public func bootUnsignedBuildIDMatches(
  _ bytes: UnsafeRawBufferPointer, descriptor: Range<Int>,
  scratch: inout BootBlake3Scratch
) -> Bool {
  guard descriptor.lowerBound >= 0, descriptor.upperBound <= bytes.count,
    descriptor.count == 32,
    let digest = bootBlake3(
      ZeroedDescriptorBytes(bytes: bytes, zeros: descriptor), offset: 0,
      length: UInt64(bytes.count), scratch: &scratch)
  else { return false }
  for index in 0..<32 where bytes[descriptor.lowerBound + index] != digest[index] {
    return false
  }
  return true
}

/// Structural inspection of an intentionally unsigned Tessera image. Unlike
/// `inspectELF`, this admits only the absence of a signature note and requires
/// the self-contained unsigned build ID. The result is diagnostic evidence;
/// it never authorizes mapping or branching to the image.
public func inspectUnsignedELF(
  _ bytes: UnsafeRawBufferPointer, target: UInt16, addressLimit: UInt64,
  finalized: Bool, requiresEntry: Bool, requiresLoaderRecords: Bool = false,
  scratch: inout BootBlake3Scratch
) -> InspectedImage? {
  guard
    let parsed = inspectLayout(
      bytes, target: target, addressLimit: addressLimit,
      finalized: finalized, requiresEntry: requiresEntry,
      requiresLoaderRecords: requiresLoaderRecords),
    parsed.notes.signature == nil,
    let descriptor = parsed.notes.buildID,
    bootUnsignedBuildIDMatches(bytes, descriptor: descriptor, scratch: &scratch)
  else { return nil }
  return parsed
}
