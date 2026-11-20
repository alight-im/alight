
/// Identity of a verified image in the per-train sharing cache. The digest is
/// the already-verified image identity; the train triple is separate because
/// section 7.2 scopes sharing by train even though the bytes are also inside
/// the signed image.
public struct ImageSharingKey {
  public let trainYear: UInt8
  public let trainMonth: UInt8
  public let trainWeek: UInt8
  public let image: BlakeCv

  public init?(buildID: BlakeCv, trainNote: Range<Int>?, file: UnsafeRawBufferPointer) {
    guard let train = trainNote, train.count == 9,
      train.lowerBound >= 0, train.upperBound <= file.count
    else { return nil }
    let year = file[train.lowerBound + 3]
    let month = file[train.lowerBound + 4]
    let week = file[train.lowerBound + 5]
    guard (1...99).contains(year), (1...12).contains(month), (1...5).contains(week)
    else { return nil }
    trainYear = year
    trainMonth = month
    trainWeek = week
    image = buildID
  }

  public func matches(_ other: ImageSharingKey) -> Bool {
    trainYear == other.trainYear && trainMonth == other.trainMonth && trainWeek == other.trainWeek
      && image.matches(other.image)
  }
}

/// How one page of a loaded image may share backing across processes.
public enum ImagePageSharing: UInt8 {
  /// No PT_LOAD byte or protection-page tail occupies this page.
  case unmapped = 0
  /// Immutable throughout load and execution; the same physical page may be
  /// mapped read-only into every process using the image.
  case sharedReadOnly = 1
  /// Writable during load or execution; share only under copy-on-write.
  case copyOnWrite = 2
}

/// Classify every page of a page-aligned image reservation for section 7.2
/// sharing. `output` receives one `ImagePageSharing` raw value per page and
/// must not overlap `file`.
///
/// Loader validation confines relocation, import, runtime, dispatch, TLS and
/// feature writes to file-backed writable PT_LOAD data. Consequently the
/// segment write bit is the exact page-level boundary the format permits:
/// writable/loader-mutable pages are copy-on-write, while read-only and
/// executable pages can share one physical page without copying. Pages
/// outside every load remain unmapped. False leaves `output`'s prefix
/// possibly partially written; callers must discard it.
public func classifyImageSharing(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
  reservationBytes: Int, output: UnsafeMutableBufferPointer<UInt8>
) -> Bool {
  let page64 = imagePage(machine)
  guard page64 != 0, reservationBytes > 0, reservationBytes % Int(page64) == 0,
    output.count == reservationBytes / Int(page64), file.count >= 64,
    let fileRange = relocationExtent(file.baseAddress, file.count),
    let outputRange = relocationExtent(UnsafeRawPointer(output.baseAddress), output.count),
    !fileRange.overlaps(outputRange)
  else { return false }
  let headers = image.programHeaders
  guard headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return false }
  let reader = ELFReader(bytes: file)
  let page = UInt64(page64)
  let reservation = UInt64(reservationBytes)
  for i in output.indices { output[i] = ImagePageSharing.unmapped.rawValue }
  var order = LoadOrder(afterLastPage: 0, seen: false)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    guard order.append(segment, machine, UInt64(file.count), reservation) else { return false }
    guard segment.memoryBytes != 0 else { continue }
    let first = segment.virtualAddress / page
    let last = (segment.virtualAddress + segment.memoryBytes - 1) / page
    let kind = segment.flags & 2 != 0
      ? ImagePageSharing.copyOnWrite.rawValue : ImagePageSharing.sharedReadOnly.rawValue
    for index in Int(first)...Int(last) {
      guard output[index] == ImagePageSharing.unmapped.rawValue else { return false }
      output[index] = kind
    }
  }
  return order.seen
}
