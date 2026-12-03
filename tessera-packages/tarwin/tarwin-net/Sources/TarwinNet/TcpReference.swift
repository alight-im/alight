/// Bytes of a pinned source that a stream sends without holding a copy
/// (Tarwin §21.2). The source is named by the owner's token; the stream
/// keeps only the range, and every transmission and retransmission of it
/// reads the pinned memory again.
public struct TcpReference: Equatable, Sendable {
  public var source: UInt64
  public var offset: Int
  public var count: Int
  public init(source: UInt64, offset: Int, count: Int) {
    self.source = source
    self.offset = offset
    self.count = count
  }
  func prefix(_ bytes: Int) -> TcpReference {
    TcpReference(source: source, offset: offset, count: min(bytes, count))
  }
  func dropFirst(_ bytes: Int) -> TcpReference {
    let n = min(bytes, count)
    return TcpReference(source: source, offset: offset + n, count: count - n)
  }
}

/// Where a connection reports the sources it no longer needs. `delivered`
/// is true when every byte was acknowledged and false when the connection
/// gave the bytes up. The owner drains it and releases each source.
public final class TcpReferenceSink {
  public var released: [(source: UInt64, delivered: Bool)] = []
  public init() {}
  public func drain() -> [(source: UInt64, delivered: Bool)] {
    let out = released
    released = []
    return out
  }
}

/// A stream's not yet transmitted payload in order: bytes the kernel owns
/// and ranges of pinned sources. The head run is homogeneous, so one
/// segment is either owned bytes or one source range.
struct TcpOutputQueue {
  private var bytes: ArraySlice<UInt8> = []
  private var references: ArraySlice<(start: UInt64, range: TcpReference)> = []
  /// Logical stream positions: bytes ever appended and ever removed.
  private var appended: UInt64 = 0
  private var consumed: UInt64 = 0

  var count: Int { Int(appended - consumed) }
  var isEmpty: Bool { appended == consumed }
  /// The head is a source range, not owned bytes.
  var headReference: TcpReference? {
    guard let head = references.first, head.start == consumed else { return nil }
    return head.range
  }
  /// Length of the homogeneous run at the head.
  var headRun: Int {
    if let head = headReference { return head.count }
    return Int((references.first?.start ?? appended) - consumed)
  }
  /// First owned byte when the head is owned bytes.
  var firstByte: UInt8? { headReference == nil && !isEmpty ? bytes.first : nil }

  mutating func append<C: Collection>(contentsOf more: C) where C.Element == UInt8 {
    bytes.append(contentsOf: more)
    appended += UInt64(more.count)
  }
  mutating func append(_ range: TcpReference) {
    guard range.count > 0 else { return }
    references.append((appended, range))
    appended += UInt64(range.count)
  }
  /// The first `n` owned bytes; `n` is within the head run of owned bytes.
  func prefixBytes(_ n: Int) -> [UInt8] { Array(bytes.prefix(n)) }

  /// Remove `n` bytes of the head run.
  mutating func removeFirst(_ n: Int) {
    precondition(n <= headRun)
    if let head = headReference {
      let rest = head.dropFirst(n)
      if rest.count == 0 {
        references.removeFirst()
        if references.isEmpty { references = [] }
      } else {
        references[references.startIndex] = (consumed + UInt64(n), rest)
      }
    } else {
      bytes.removeFirst(n)
      if bytes.isEmpty {
        bytes = []
      } else if bytes.startIndex >= 4096 && bytes.startIndex >= bytes.count {
        // ArraySlice removal does not release the backing prefix. Compact at
        // the half-drained point; the geometric trigger keeps the copy
        // amortized rather than turning every segment into an O(buffer) move.
        bytes = Array(bytes)[...]
      }
    }
    consumed += UInt64(n)
  }
  /// Replace every queued range of `source` with owned copies of its bytes.
  /// False when a range could not be read; the queue is then unchanged.
  mutating func adopt(_ source: UInt64, read: (Int, Int) -> [UInt8]?) -> Bool {
    guard references.contains(where: { $0.range.source == source }) else { return true }
    var merged: [UInt8] = []
    var kept: [(start: UInt64, range: TcpReference)] = []
    var position = consumed
    var owned = bytes.startIndex
    for entry in references {
      let gap = Int(entry.start - position)
      merged.append(contentsOf: bytes[owned..<owned + gap])
      owned += gap
      if entry.range.source == source {
        guard let copy = read(entry.range.offset, entry.range.count),
          copy.count == entry.range.count
        else { return false }
        merged.append(contentsOf: copy)
      } else {
        kept.append(entry)
      }
      position = entry.start + UInt64(entry.range.count)
    }
    merged.append(contentsOf: bytes[owned...])
    bytes = merged[...]
    references = kept[...]
    return true
  }
  mutating func removeAll() {
    bytes = []
    references = []
    consumed = appended
  }
}
