/// Independent final page-protection bits for a loaded image reservation.
///
/// These bits are an implementation representation, not ELF or wire data.
/// `present` distinguishes a no-access PT_LOAD page from a hole. Write and
/// execute never appear together because segment validation rejects that
/// combination. RELRO sealing can remove `write` after relocation; it never
/// adds access.
public struct ImagePageProtection: OptionSet, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let read = ImagePageProtection(rawValue: 1)
  public static let write = ImagePageProtection(rawValue: 2)
  public static let execute = ImagePageProtection(rawValue: 4)
  public static let present = ImagePageProtection(rawValue: 8)
}

/// Combine validated PT_LOAD flags with the exact RELRO seal plan.
///
/// `relroPlan` must be the successful output of `planImageRelroSealing` for
/// the same image and reservation. `output` receives one protection byte per
/// page: zero for holes, otherwise `present` plus the segment's read/write/
/// execute bits with write removed on `sealReadOnly` pages. The function does
/// not create or alter mappings; it only computes the protection the caller
/// must apply after all loader writes complete.
///
/// Complete segment geometry and plan values are validated before output is
/// written. A seal plan entry on a non-writable segment is inconsistent with
/// `planImageRelroSealing` and fails closed. False leaves output unchanged.
public func planImageFinalProtections(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  reservationBytes: Int, relroPlan: UnsafeBufferPointer<UInt8>,
  output: UnsafeMutableBufferPointer<UInt8>
) -> Bool {
  let page64 = imagePage(machine)
  guard page64 != 0, reservationBytes > 0, reservationBytes % Int(page64) == 0 else {
    return false
  }
  let pages = reservationBytes / Int(page64)
  let headers = image.programHeaders
  guard relroPlan.count == pages, output.count == pages, file.count >= 64,
    headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0,
    let fileRange = relocationExtent(file.baseAddress, file.count),
    let planRange = relocationExtent(UnsafeRawPointer(relroPlan.baseAddress), relroPlan.count),
    let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
    !outputRange.overlaps(fileRange), !outputRange.overlaps(planRange)
  else { return false }
  for byte in relroPlan {
    guard byte == ImageRelroPagePlan.unchanged.rawValue
      || byte == ImageRelroPagePlan.sealReadOnly.rawValue
    else { return false }
  }

  let reader = ELFReader(bytes: file)
  let page = UInt64(page64)
  var order = LoadOrder(afterLastPage: 0, seen: false)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    guard order.append(segment, machine, UInt64(file.count), UInt64(reservationBytes)) else {
      return false
    }
  }
  guard order.seen else { return false }

  order = LoadOrder(afterLastPage: 0, seen: false)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    _ = order.append(segment, machine, UInt64(file.count), UInt64(reservationBytes))
    if segment.memoryBytes == 0 { continue }
    let first = segment.virtualAddress / page
    let last = (segment.virtualAddress + segment.memoryBytes - 1) / page
    for index in Int(first)...Int(last)
    where relroPlan[index] == ImageRelroPagePlan.sealReadOnly.rawValue {
      guard segment.flags & 2 != 0 else { return false }
    }
  }

  for i in output.indices { output[i] = 0 }
  order = LoadOrder(afterLastPage: 0, seen: false)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    _ = order.append(segment, machine, UInt64(file.count), UInt64(reservationBytes))
    if segment.memoryBytes == 0 { continue }
    var protection = ImagePageProtection.present
    if segment.flags & 4 != 0 { protection.insert(.read) }
    if segment.flags & 2 != 0 { protection.insert(.write) }
    if segment.flags & 1 != 0 { protection.insert(.execute) }
    let first = segment.virtualAddress / page
    let last = (segment.virtualAddress + segment.memoryBytes - 1) / page
    for index in Int(first)...Int(last) {
      var pageProtection = protection
      if relroPlan[index] == ImageRelroPagePlan.sealReadOnly.rawValue {
        pageProtection.remove(.write)
      }
      output[index] = pageProtection.rawValue
    }
  }
  return true
}
