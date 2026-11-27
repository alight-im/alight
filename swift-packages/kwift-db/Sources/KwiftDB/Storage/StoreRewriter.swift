/// Turns a store's keys into new keys and values in bulk, for
/// ``Store/rewrite(_:with:reportingEvery:progress:)``.
///
/// A rewriter describes its output as a few streams. Each stream sees every
/// visible pair of a range in key order and answers what, if anything, that
/// pair becomes in it; a stream's answers must ascend in key, so the store
/// merges the streams without sorting or buffering. Where streams answer the
/// same key, or wherever one answers at all, ``store(_:candidates:)``
/// decides what the key holds.
///
/// A migration that moves some keys and keeps the rest uses two streams:
/// every pair at its own key, and the moved pairs at their new keys. Its
/// `store` drops a moved pair's old key and judges a new key that lands on
/// one already there.
public protocol StoreRewriter: Sendable {
  /// How many output streams the rewriter has, at least one.
  var streamCount: Int { get }

  /// What `pair` becomes in stream `stream`, or nil for nothing. A stream's
  /// keys must ascend strictly and stay inside the range being rewritten.
  ///
  /// - Throws: To stop the rewrite; the store keeps its tables unchanged.
  mutating func map(_ pair: KeyValue, inStream stream: Int) throws -> KeyValue?

  /// The value `key` holds after the rewrite, given each stream's candidate
  /// for it in stream order, or nil to store nothing.
  ///
  /// - Throws: To stop the rewrite; the store keeps its tables unchanged.
  mutating func store(_ key: [UInt8], candidates: [RewriteCandidate]) throws -> [UInt8]?

  /// Called once every pair has been read, before the new tables are
  /// installed: the last chance to refuse.
  ///
  /// - Throws: To stop the rewrite; the store keeps its tables unchanged.
  mutating func finish() throws
}

extension StoreRewriter {
  public mutating func finish() throws {}
}

/// One stream's answer for a key a rewrite stores.
public struct RewriteCandidate: Sendable, Equatable {
  /// The stream that answered.
  public var stream: Int
  /// The value it gave.
  public var value: [UInt8]

  public init(stream: Int, value: [UInt8]) {
    self.stream = stream
    self.value = value
  }
}

/// How far a bulk rewrite has come.
public struct StoreRewriteProgress: Sendable, Equatable {
  /// Pairs written to the new tables so far.
  public var pairs: Int
  /// Bytes of new tables written so far.
  public var bytes: UInt64
}

/// What a bulk rewrite installed.
public struct StoreRewriteSummary: Sendable, Equatable {
  /// Pairs the new tables hold.
  public var pairs: Int
  /// How many tables they are.
  public var tables: Int
  /// Their total size.
  public var bytes: UInt64
  /// The level they were installed at.
  public var level: Int
}
