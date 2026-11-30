/// Per-page action after relocation for one image reservation page.
public enum ImageRelroPagePlan: UInt8 {
  /// RELRO does not cover the complete page; retain the segment's ordinary
  /// final protection.
  case unchanged = 0
  /// Every byte of the page is RELRO coverage in a writable load. After all
  /// relocation and binding writes complete, seal the page read-only.
  case sealReadOnly = 1
}

/// Plan exact RELRO page sealing without inventing byte-range rounding.
///
/// `sharing` must be the successful output of `classifyImageSharing` for the
/// same image and reservation. `coverage` is private caller scratch, one word
/// per page, and is discarded after the call. `output` receives one
/// `ImageRelroPagePlan` raw value per page. Neither output nor coverage may
/// overlap the immutable file or sharing plan.
///
/// PT_GNU_RELRO byte ranges are first validated by `ImageRelroCursor`.
/// Overlapping ranges are malformed. A page is sealable only when disjoint
/// ranges cover every byte of that page and the sharing plan proves the page
/// is writable/loader-mutable. Partial coverage cannot be represented in page
/// permissions without sealing unrelated bytes or leaving RELRO writable, so
/// it fails closed. `output` is not written unless the complete plan succeeds;
/// coverage may be modified on failure.
public func planImageRelroSealing(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  reservationBytes: Int, sharing: UnsafeBufferPointer<UInt8>,
  output: UnsafeMutableBufferPointer<UInt8>, coverage: UnsafeMutableBufferPointer<UInt16>
) -> Bool {
  let page64 = imagePage(machine)
  guard page64 != 0, page64 <= UInt64(UInt16.max), reservationBytes > 0,
    reservationBytes % Int(page64) == 0
  else { return false }
  let pages = reservationBytes / Int(page64)
  guard sharing.count == pages, output.count == pages, coverage.count == pages,
    let fileRange = relocationExtent(file.baseAddress, file.count),
    let sharingRange = relocationExtent(UnsafeRawPointer(sharing.baseAddress), sharing.count),
    let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
    let coverageRange = relocationExtent(
      UnsafeRawPointer(coverage.baseAddress), coverage.count * MemoryLayout<UInt16>.stride),
    !outputRange.overlaps(fileRange), !outputRange.overlaps(sharingRange),
    !coverageRange.overlaps(fileRange), !coverageRange.overlaps(sharingRange),
    !outputRange.overlaps(coverageRange),
    let cursor = ImageRelroCursor(image, file: file, addressLimit: UInt64(reservationBytes))
  else { return false }

  var outer = cursor
  while let left = outer.next() {
    if left.memoryBytes == 0 { continue }
    var inner = outer
    while let right = inner.next() {
      if right.memoryBytes == 0 { continue }
      let leftEnd = left.address + left.memoryBytes
      let rightEnd = right.address + right.memoryBytes
      guard leftEnd <= right.address || rightEnd <= left.address else { return false }
    }
  }

  for i in coverage.indices { coverage[i] = 0 }
  let page = UInt64(page64)
  var scan = cursor
  while let range = scan.next() {
    if range.memoryBytes == 0 { continue }
    let first = range.address / page
    let last = (range.address + range.memoryBytes - 1) / page
    for index in Int(first)...Int(last) {
      let pageStart = UInt64(index) * page
      let pageEnd = pageStart + page
      let start = max(range.address, pageStart)
      let end = min(range.address + range.memoryBytes, pageEnd)
      guard sharing[index] == ImagePageSharing.copyOnWrite.rawValue,
        coverage[index] <= UInt16(page)
      else { return false }
      let bytes = UInt16(end - start)
      guard bytes <= UInt16(page) - coverage[index] else { return false }
      coverage[index] += bytes
    }
  }

  for i in coverage.indices {
    guard coverage[i] == 0 || coverage[i] == UInt16(page) else { return false }
  }
  for i in output.indices {
    output[i] = coverage[i] == 0
      ? ImageRelroPagePlan.unchanged.rawValue : ImageRelroPagePlan.sealReadOnly.rawValue
  }
  return true
}
