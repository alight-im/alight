extension Store {
  /// Reads every key of `keys` from one read snapshot, in order (``get(_:)``
  /// for each), so all of them see the same committed state.
  public nonisolated func getAll(_ keys: [[UInt8]]) async throws -> [[UInt8]?] {
    try await currentReadSnapshot().getAll(keys)
  }
}
