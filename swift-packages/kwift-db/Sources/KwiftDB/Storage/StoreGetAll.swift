extension Store {
  /// Reads every key of `keys` in one actor turn, in order (``get(_:)``
  /// for each), so all of them see the same committed state.
  public func getAll(_ keys: [[UInt8]]) throws -> [[UInt8]?] {
    try keys.map { try get($0) }
  }
}
