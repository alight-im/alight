import TarwinNetIPv6
/// Fixed Background-traffic membership for one network pump.
///
/// Allocation-free (decisions NET-036 and NET-145). Connection and listener
/// ids are disjoint pump namespaces, so one exact ordered-id set bounded by
/// the sum of their object capacities carries every mark. Presence and
/// removal probe only the exact id; the set never scans unrelated traffic,
/// however many connections or listeners exist.
public struct PumpTrafficMarks {
  private let marks: PumpOrderedIdSet

  /// Words needed when at most `connectionCapacity` connection ids and
  /// `listenerCapacity` listener ids can be marked. Nil outside the exact
  /// configuration bound or when their sum cannot be represented.
  public static func storageWords(
    connections connectionCapacity: Int, listeners listenerCapacity: Int
  ) -> Int? {
    guard connectionCapacity > 0, connectionCapacity <= WordMap.capacityLimit,
      listenerCapacity > 0, listenerCapacity <= WordMap.capacityLimit,
      connectionCapacity <= WordMap.capacityLimit - listenerCapacity
    else { return nil }
    return PumpOrderedIdSet.storageWords(capacity: connectionCapacity + listenerCapacity)
  }

  /// Formats empty marks in owner storage, erasing any prior bytes as every
  /// fixed-memory formatting operation does. Nil means the geometry or
  /// storage is too small.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>,
    connections connectionCapacity: Int, listeners listenerCapacity: Int
  ) {
    guard let words = Self.storageWords(connections: connectionCapacity, listeners: listenerCapacity),
      storage.count >= words
    else { return nil }
    guard let marks = PumpOrderedIdSet(
      formatting: storage, capacity: connectionCapacity + listenerCapacity)
    else { return nil }
    self.marks = marks
  }

  /// Attaches to a formatted image after owner restart or handoff.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let marks = PumpOrderedIdSet(attaching: storage) else { return nil }
    self.marks = marks
  }

  /// Total distinct connection and listener ids this image admits.
  public var capacity: Int { marks.capacity }
  /// Live membership facts currently held.
  public var count: Int { marks.count }

  /// Whether `id` is marked Background.
  public func contains(_ id: UInt64) -> Bool { marks.contains(id) }

  /// Adds one exact pump id. False means owner capacity or image corruption
  /// refused the fact; callers with valid object geometry therefore treat it
  /// as fatal rather than silently losing QoS inheritance.
  @discardableResult
  public func insert(_ id: UInt64) -> Bool { marks.insert(id) }

  /// Removes one exact pump id. False means the id was not marked.
  @discardableResult
  public func remove(_ id: UInt64) -> Bool { marks.remove(id) }

  /// Moves all marks into empty destination memory. Like the underlying
  /// ordered-id set, this operation refuses populated or aliased destination
  /// images rather than losing QoS attribution.
  @discardableResult
  public func move(into other: PumpTrafficMarks) -> Bool { marks.move(into: other.marks) }
}
