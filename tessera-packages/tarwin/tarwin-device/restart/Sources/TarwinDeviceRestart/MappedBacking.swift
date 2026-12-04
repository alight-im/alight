/// A restart-state backing over the mapped bytes of the Memory object. This is
/// the narrow unsafe boundary a driver uses after mapping its restart-state
/// region; all format validation and crash recovery live in `RestartStateStore`.
///
/// The caller promises that the mapping outlives this value, is at least
/// `byteCount` bytes, and is serialized with every other use of the same
/// memory in this process. The type deliberately does not copy or retain the
/// mapping because Memory object lifetime belongs to the driver context.
public struct MappedRestartStateBacking: RestartStateBacking {
  private let base: UnsafeMutableRawPointer
  public let byteCount: Int

  // Invariant: the caller's lifetime and serialization promise above, taken
  // once. Every access is bounds-checked against byteCount before forming a
  // buffer.
  public init?(bytes: UnsafeMutableRawBufferPointer) {
    guard let base = bytes.baseAddress, bytes.count > 0 else { return nil }
    self.base = base
    self.byteCount = bytes.count
  }

  private func contains(offset: Int, count: Int) -> Bool {
    offset >= 0 && count >= 0 && offset <= byteCount && count <= byteCount - offset
  }

  public func read(offset: Int, count: Int) -> [UInt8]? {
    guard contains(offset: offset, count: count) else { return nil }
    if count == 0 { return [] }
    return Array(UnsafeRawBufferPointer(start: base + offset, count: count))
  }

  public func write(offset: Int, bytes: [UInt8]) -> Bool {
    guard contains(offset: offset, count: bytes.count) else { return false }
    if bytes.isEmpty { return true }
    return bytes.withUnsafeBytes { source in
      guard let sourceBase = source.baseAddress else { return false }
      UnsafeMutableRawBufferPointer(start: base + offset, count: bytes.count)
        .copyMemory(from: UnsafeRawBufferPointer(start: sourceBase, count: bytes.count))
      return true
    }
  }

  public func zero() -> Bool {
    base.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    return true
  }
}
