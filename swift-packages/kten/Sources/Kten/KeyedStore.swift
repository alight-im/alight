/// A key-value store that keeps "no entry" and "an entry with no content" apart.
///
/// `[Key: Value?]` cannot hold both meanings safely: `dict[key] = nil` removes
/// the key instead of storing "no content", so an explicit empty state silently
/// vanishes. `KtenKeyedStore` splits the two verbs — `store(_:forKey:)` records
/// content or the explicit absence of content, `remove(_:)` deletes the entry —
/// and its subscript is read-only, so the ambiguous assignment does not compile.
public struct KtenKeyedStore<Key: Hashable, Value> {
  private var backing: [Key: Value?] = [:]

  /// An empty store.
  public init() {}

  /// The entry for `key`: `nil` when nothing was ever stored, `.some(content)`
  /// when it was, with `content` itself `nil` for an entry stored without
  /// content. Read-only on purpose: storing is `store(_:forKey:)`, deleting is
  /// `remove(_:)`, and neither can be written by accident through the subscript.
  public subscript(key: Key) -> Value?? {
    backing[key]
  }

  /// Records `content` for `key`. A `nil` content is an entry that explicitly
  /// holds nothing — it is stored, not removed.
  public mutating func store(_ content: Value?, forKey key: Key) {
    backing[key] = .some(content)
  }

  /// Deletes the entry for `key`, with or without content.
  public mutating func remove(_ key: Key) {
    backing[key] = nil
  }

  /// Whether `key` has an entry at all, with or without content.
  public func contains(_ key: Key) -> Bool {
    backing[key] != nil
  }

  /// How many entries the store holds.
  public var count: Int { backing.count }

  /// Whether the store holds no entries.
  public var isEmpty: Bool { backing.isEmpty }

  /// Every key with an entry, in no particular order.
  public var keys: Dictionary<Key, Value?>.Keys { backing.keys }
}

extension KtenKeyedStore: Sequence {
  /// One entry: its key and the stored content, `nil` when the entry
  /// explicitly holds nothing.
  public typealias Element = (key: Key, content: Value?)

  public struct Iterator: IteratorProtocol {
    var base: Dictionary<Key, Value?>.Iterator

    public mutating func next() -> Element? {
      base.next().map { (key: $0.key, content: $0.value) }
    }
  }

  public func makeIterator() -> Iterator {
    Iterator(base: backing.makeIterator())
  }
}

extension KtenKeyedStore: Equatable where Value: Equatable {}
extension KtenKeyedStore: Sendable where Key: Sendable, Value: Sendable {}
