/// The process image role relevant to kernel system-call entry policy.
///
/// Module identity is established by the process loader's trusted dependency
/// resolution before installation. Image bytes never self-identify as
/// LibTessera; `.libTessera` is composition evidence that the dependency
/// being installed is that exact system library.
public enum ImageLoadRole {
  case ordinary
  case libTessera
}

/// Compute the exact final virtual-address interval in which system-call
/// instructions are legal for one trusted LibTessera installation.
///
/// Section 10.1 makes this interval singular. The Tessera system library
/// therefore must have exactly one executable PT_LOAD segment, must be a
/// system-profile framework (note 7 bytes 1,1), and must fit inside the
/// reservation already proved for its image. The result is exact executable
/// segment memory bytes at the final load bias, not a page-granular guess:
/// the system-call entry path can compare the faulting instruction pointer
/// with the same interval the loader registered for the process.
public func libTesseraSystemCallRange(
  _ image: InspectedImage, file: UnsafeRawBufferPointer,
  machine: UInt16, imageBase: UInt64, reservationBytes: Int
) -> Range<UInt64>? {
  let headers = image.programHeaders
  guard file.count >= 64, reservationBytes > 0,
    headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0,
    let profile = image.notes.profile,
    profile.lowerBound >= 0, profile.upperBound <= file.count, profile.count == 2,
    file[profile.lowerBound] == 1, file[profile.lowerBound + 1] == 1,
    imagePage(machine) != 0,
    imageBase <= UInt64.max - UInt64(reservationBytes)
  else { return nil }
  let reservationEnd = imageBase + UInt64(reservationBytes)
  let reader = ELFReader(bytes: file)
  var result: Range<UInt64>?
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 && (reader.u32(at + 4) & 1) != 0 {
    guard result == nil else { return nil }
    let virtualAddress = reader.u64(at + 16)
    let memoryBytes = reader.u64(at + 40)
    guard memoryBytes != 0,
      virtualAddress < UInt64(reservationBytes),
      memoryBytes <= UInt64(reservationBytes) - virtualAddress,
      imageBase <= UInt64.max - virtualAddress
    else { return nil }
    let start = imageBase + virtualAddress
    guard memoryBytes <= UInt64.max - start else { return nil }
    let end = start + memoryBytes
    guard end <= reservationEnd else { return nil }
    result = start..<end
  }
  return result
}
