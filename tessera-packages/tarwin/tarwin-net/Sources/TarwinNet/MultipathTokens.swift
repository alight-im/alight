/// Pump-wide MP_CAPABLE receiver-token reservations. Tokens come from three
/// independently owned kinds of state — live connections, half-open listener
/// exchanges and sessions — so the index is reference-counted: adoption can
/// legitimately make a connection and its session reserve the same token,
/// and removing one must not expose the other to collision.
///
/// Allocation-free (decision NET-036): the counts live in a `WordMap` in
/// words the owner supplies, so copies of this value name one registry.
/// The key-draw closure of a listener can therefore read it without
/// re-entering the listener or scanning unrelated state.
public struct MultipathTokenCounts {
  private let counts: WordMap

  /// Words of storage a registry of `capacity` distinct tokens needs.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 1)
  }

  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let counts = WordMap(formatting: storage, capacity: capacity, valueWords: 1) else {
      return nil
    }
    self.counts = counts
  }

  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let counts = WordMap(attaching: storage), counts.valueWords == 1 else { return nil }
    self.counts = counts
  }

  /// Distinct tokens reserved.
  public var count: Int { counts.count }
  public var capacity: Int { counts.capacity }

  /// Add one reservation of `token`. False, changing nothing, when the
  /// token is new and the registry is full.
  public func reserve(_ token: UInt32) -> Bool {
    guard let position = counts.insert(UInt64(token)) else { return false }
    counts[position, 0] += 1
    return true
  }

  /// Drop one reservation of `token`.
  public func release(_ token: UInt32) {
    // Owner lifecycles are paired exactly once with reservations. A missing
    // count is a kernel accounting bug, not untrusted-input behavior.
    guard let position = counts.position(of: UInt64(token)) else {
      preconditionFailure("unpaired multipath token release")
    }
    if counts[position, 0] == 1 {
      _ = counts.remove(UInt64(token))
    } else {
      counts[position, 0] -= 1
    }
  }

  public func contains(_ token: UInt32) -> Bool { counts.contains(UInt64(token)) }

  /// Move every reservation into `other`, which must be empty and hold at
  /// least `count` tokens. False, changing nothing, otherwise.
  public func move(into other: MultipathTokenCounts) -> Bool { counts.move(into: other.counts) }
}
