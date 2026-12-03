/// Streams whose handshake completed and that no accept has taken yet, for
/// every listener of one worker. Each entry is linked into two orders, its
/// listener's and the worker's, so taking the oldest stream of one
/// listener, asking whether a listener has one, and finding the listener
/// of a stream are all constant work however many streams other listeners
/// are holding (decision NET-033).
struct AcceptQueue {
  private struct Entry {
    let connection: UInt64
    let listener: UInt64
    var before: UInt64?, after: UInt64?
    var listenerBefore: UInt64?, listenerAfter: UInt64?
  }
  private struct Ends {
    var head: UInt64, tail: UInt64
    var count: Int
  }

  /// Entry by arrival ordinal.
  private var entries: [UInt64: Entry] = [:]
  private var head: UInt64?, tail: UInt64?
  private var ends: [UInt64: Ends] = [:]
  private var ordinalOfConnection: [UInt64: UInt64] = [:]
  private var nextOrdinal: UInt64 = 0

  var count: Int { entries.count }

  /// Streams waiting on one listener.
  func count(listener: UInt64) -> Int { ends[listener]?.count ?? 0 }

  /// The listener whose accept queue holds `connection`.
  func listener(of connection: UInt64) -> UInt64? {
    guard let ordinal = ordinalOfConnection[connection] else { return nil }
    return entries[ordinal]?.listener
  }

  /// Every waiting stream, oldest first. Diagnostic: linear in the queue.
  var ordered: [(connection: UInt64, listener: UInt64)] {
    var result: [(connection: UInt64, listener: UInt64)] = []
    result.reserveCapacity(entries.count)
    var cursor = head
    while let ordinal = cursor, let entry = entries[ordinal] {
      result.append((connection: entry.connection, listener: entry.listener))
      cursor = entry.after
    }
    return result
  }

  mutating func append(connection: UInt64, listener: UInt64) {
    guard ordinalOfConnection[connection] == nil else { return }
    let ordinal = nextOrdinal
    nextOrdinal &+= 1
    var entry = Entry(connection: connection, listener: listener)
    entry.before = tail
    if let tail { entries[tail]?.after = ordinal } else { head = ordinal }
    tail = ordinal
    if var end = ends[listener] {
      entry.listenerBefore = end.tail
      entries[end.tail]?.listenerAfter = ordinal
      end.tail = ordinal
      end.count += 1
      ends[listener] = end
    } else {
      ends[listener] = Ends(head: ordinal, tail: ordinal, count: 1)
    }
    entries[ordinal] = entry
    ordinalOfConnection[connection] = ordinal
  }

  /// Oldest stream of one listener.
  mutating func take(listener: UInt64) -> UInt64? {
    guard let end = ends[listener] else { return nil }
    return unlink(end.head)?.connection
  }

  /// Oldest stream of any listener.
  mutating func take() -> (connection: UInt64, listener: UInt64)? {
    guard let head, let entry = unlink(head) else { return nil }
    return (connection: entry.connection, listener: entry.listener)
  }

  /// Remove one stream wherever it stands (it died before any accept).
  @discardableResult
  mutating func remove(connection: UInt64) -> Bool {
    guard let ordinal = ordinalOfConnection[connection] else { return false }
    return unlink(ordinal) != nil
  }

  /// Every stream of one listener, oldest first, removed from the queue.
  mutating func takeAll(listener: UInt64) -> [UInt64] {
    var connections: [UInt64] = []
    while let connection = take(listener: listener) { connections.append(connection) }
    return connections
  }

  private mutating func unlink(_ ordinal: UInt64) -> Entry? {
    guard let entry = entries.removeValue(forKey: ordinal) else { return nil }
    ordinalOfConnection[entry.connection] = nil
    if let before = entry.before { entries[before]?.after = entry.after } else { head = entry.after }
    if let after = entry.after { entries[after]?.before = entry.before } else { tail = entry.before }
    if let before = entry.listenerBefore { entries[before]?.listenerAfter = entry.listenerAfter }
    if let after = entry.listenerAfter { entries[after]?.listenerBefore = entry.listenerBefore }
    if var end = ends[entry.listener] {
      end.count -= 1
      if end.count == 0 {
        ends[entry.listener] = nil
      } else {
        if end.head == ordinal, let after = entry.listenerAfter { end.head = after }
        if end.tail == ordinal, let before = entry.listenerBefore { end.tail = before }
        ends[entry.listener] = end
      }
    }
    return entry
  }
}
