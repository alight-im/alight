/// One byte range written by loader relocation metadata. `bytes` is 8 for a
/// word slot or 1 for a CPU feature byte.
public struct LoaderWriteDestination {
  public let start: UInt64
  public let bytes: UInt64

  public init(start: UInt64, bytes: UInt64) {
    self.start = start
    self.bytes = bytes
  }
}

private func before(_ lhs: LoaderWriteDestination, _ rhs: LoaderWriteDestination) -> Bool {
  if lhs.start != rhs.start { return lhs.start < rhs.start }
  return lhs.bytes < rhs.bytes
}

private func siftDown(
  _ writes: UnsafeMutableBufferPointer<LoaderWriteDestination>, _ root: Int, _ count: Int
) {
  var at = root
  while true {
    let left = at * 2 + 1
    if left >= count { return }
    var largest = left
    let right = left + 1
    if right < count && before(writes[left], writes[right]) { largest = right }
    if !before(writes[at], writes[largest]) { return }
    let temporary = writes[at]
    writes[at] = writes[largest]
    writes[largest] = temporary
    at = largest
  }
}

private func sortWrites(_ writes: UnsafeMutableBufferPointer<LoaderWriteDestination>, count: Int) {
  if count < 2 { return }
  var root = count / 2
  while root > 0 {
    root -= 1
    siftDown(writes, root, count)
  }
  var end = count
  while end > 1 {
    end -= 1
    let temporary = writes[0]
    writes[0] = writes[end]
    writes[end] = temporary
    siftDown(writes, 0, end)
  }
}

private func collectWrites(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer, imageSize: UInt64,
  store: Bool, scratch: UnsafeMutableBufferPointer<LoaderWriteDestination>, count: inout Int
) -> Bool {
  guard relocationExtent(section.baseAddress, section.count) != nil else { return false }
  count = 0
  func append(_ start: UInt64, _ bytes: UInt64) -> Bool {
    guard imageContains(imageSize, start, bytes) else { return false }
    if store {
      guard count < scratch.count else { return false }
      scratch[count] = LoaderWriteDestination(start: start, bytes: bytes)
    }
    count += 1
    return true
  }
  let reader = ELFReader(bytes: section)
  func collectKind(_ kind: LoaderTableKind) -> Bool {
    let table = directory[kind]
    guard table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count else { return false }
    var validation = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    guard validation.validate(kind, count: table.count, limit: imageSize) else { return false }
    var cursor = WireCursor(reader: reader, pos: table.bytes.lowerBound, end: table.bytes.upperBound)
    switch kind {
    case .relative:
      var relr = RelativeCursor(anchorSeen: false, nextBase: 0, bits: 0, at: 0, imageSize: imageSize)
      while let encoded = cursor.take(8) {
        guard relr.accept(reader.u64(encoded)) else { return false }
        while relr.bits != 0 {
          guard append(relr.take(), 8) else { return false }
        }
      }
    case .authenticated:
      for _ in 0..<table.count {
        guard let slot = cursor.take(8), cursor.take(4) != nil, append(reader.u64(slot), 8)
        else { return false }
      }
    case .imports:
      for _ in 0..<table.count {
        guard let slot = cursor.take(8), cursor.take(22) != nil, cursor.text() != nil,
          cursor.text() != nil, append(reader.u64(slot), 8)
        else { return false }
      }
    case .runtime:
      for _ in 0..<table.count {
        guard let slot = cursor.take(8), cursor.take(2) != nil, append(reader.u64(slot), 8)
        else { return false }
      }
    case .dispatch:
      for _ in 0..<table.count {
        guard let slot = cursor.take(8), let fixed = cursor.take(6), append(reader.u64(slot), 8)
        else { return false }
        for _ in 0..<Int(reader.u16(fixed + 4)) {
          guard cursor.take(8) != nil, cursor.features() else { return false }
        }
      }
    case .tls:
      for _ in 0..<table.count {
        guard let slot = cursor.take(8), cursor.take(8) != nil, append(reader.u64(slot), 8)
        else { return false }
      }
    case .features:
      for _ in 0..<table.count {
        guard let byte = cursor.take(8), cursor.text() != nil, append(reader.u64(byte), 1)
        else { return false }
      }
    case .dispatchFields:
      for _ in 0..<table.count {
        guard let field = cursor.take(8), cursor.take(8) != nil, append(reader.u64(field), 8)
        else { return false }
      }
    case .gpu:
      return false
    }
    return cursor.pos == cursor.end
  }
  // Enumerate the fixed tables explicitly. A constant array of enum cases is
  // still an allocation in the kernel loader's no-allocation profile.
  return collectKind(.relative) && collectKind(.authenticated) && collectKind(.imports)
    && collectKind(.runtime) && collectKind(.dispatch) && collectKind(.tls)
    && collectKind(.features) && collectKind(.dispatchFields)
}

/// Exact number of destination entries needed by `validateLoaderWriteSet`.
/// The section must be the immutable TLD1 bytes that produced `directory`.
public func loaderWriteSetEntryCount(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer, imageSize: UInt64
) -> Int? {
  var count = 0
  let empty = UnsafeMutableBufferPointer<LoaderWriteDestination>(start: nil, count: 0)
  return collectWrites(
    directory, section: section, imageSize: imageSize, store: false, scratch: empty,
    count: &count) ? count : nil
}

/// Validate that every relocation write destination is inside the image and
/// disjoint from every other write, including decoded RELR slots and single
/// feature bytes. Dispatch-field references to dispatch slots are not writes
/// and therefore do not conflict with the dispatch slot itself.
///
/// `scratch` is caller-owned temporary storage with at least
/// `loaderWriteSetEntryCount` entries. It is overwritten but need not be
/// disjoint from `section`; it must not be part of the validated image memory,
/// which is not represented here. Validate the immutable image and all target
/// and placement rules before applying any relocation.
public func validateLoaderWriteSet(
  _ directory: LoaderDirectory, section: UnsafeRawBufferPointer, imageSize: UInt64,
  scratch: UnsafeMutableBufferPointer<LoaderWriteDestination>
) -> Bool {
  var count = 0
  let empty = UnsafeMutableBufferPointer<LoaderWriteDestination>(start: nil, count: 0)
  guard collectWrites(
    directory, section: section, imageSize: imageSize, store: false, scratch: empty,
    count: &count),
    count <= scratch.count,
    count <= Int.max / MemoryLayout<LoaderWriteDestination>.stride,
    let sectionRange = relocationExtent(section.baseAddress, section.count),
    let scratchRange = relocationExtent(
      UnsafeRawPointer(scratch.baseAddress), count * MemoryLayout<LoaderWriteDestination>.stride),
    !sectionRange.overlaps(scratchRange),
    collectWrites(
      directory, section: section, imageSize: imageSize, store: true, scratch: scratch,
      count: &count)
  else { return false }
  sortWrites(scratch, count: count)
  for i in 1..<count {
    let previous = scratch[i - 1]
    // Bounds checked during collection make this addition non-wrapping.
    if previous.start + previous.bytes > scratch[i].start { return false }
  }
  return true
}
