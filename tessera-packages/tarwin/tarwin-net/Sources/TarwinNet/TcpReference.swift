import TarwinNetIPv6
/// Where a connection reports the sources it no longer needs. `delivered`
/// is true when every byte was acknowledged and false when the connection
/// gave the bytes up. The owner drains it and releases each source.
///
/// This is the hosted owner of a `TcpReferenceReleaseTable` (decision
/// NET-080): the reports themselves live in the table's owner-supplied
/// words, while this class sizes and grows those words for the hosted
/// worker. A kernel composition sizes the table once and uses it directly.
public final class TcpReferenceSink {
  private var words: [UInt64]

  public init() {
    words = Self.formatted(capacity: 16)
  }

  private static func formatted(capacity: Int) -> [UInt64] {
    guard let needed = TcpReferenceReleaseTable.storageWords(capacity: capacity)
    else { preconditionFailure("reference release capacity out of range") }
    var fresh = [UInt64](repeating: 0, count: needed)
    fresh.withUnsafeMutableBufferPointer {
      _ = TcpReferenceReleaseTable(formatting: $0, capacity: capacity)!
    }
    return fresh
  }

  private func withTable<R>(_ body: (TcpReferenceReleaseTable) -> R) -> R {
    words.withUnsafeMutableBufferPointer { body(TcpReferenceReleaseTable(attaching: $0)!) }
  }

  private func grow() {
    let capacity = withTable { $0.capacity * 2 }
    var larger = Self.formatted(capacity: capacity)
    let moved = withTable { table in
      larger.withUnsafeMutableBufferPointer { table.move(into: TcpReferenceReleaseTable(attaching: $0)!) }
    }
    precondition(moved, "reference releases did not fit their larger storage")
    words = larger
  }

  /// Reports not yet drained.
  public var count: Int { withTable { $0.count } }
  public var isEmpty: Bool { count == 0 }

  /// Report that a connection no longer needs `source`.
  func report(source: UInt64, delivered: Bool) {
    while true {
      let inserted = withTable { $0.append(source: source, delivered: delivered) != nil }
      if inserted { return }
      grow()
    }
  }

  /// Whether the report held for `source` says its bytes were delivered;
  /// nil when no report is held.
  func report(for source: UInt64) -> Bool? {
    withTable { table in
      guard let name = table.number(of: source) else { return nil }
      return table.entry(name)?.delivered
    }
  }

  /// Retire a report not yet drained, used when the source itself is
  /// withdrawn before that report is delivered to its owner.
  @discardableResult
  func discardReport(source: UInt64) -> Bool {
    withTable { table in
      guard let name = table.number(of: source) else { return false }
      return table.remove(name) != nil
    }
  }

  /// Take every report in the order connections made it. The array is the
  /// hosted handoff; the kernel table exposes the same walk without one.
  public func drain() -> [(source: UInt64, delivered: Bool)] {
    withTable { table in
      var out: [(source: UInt64, delivered: Bool)] = []
      while let current = table.first {
        if let entry = table.remove(current) { out.append((entry.source, entry.delivered)) }
      }
      return out
    }
  }
}
