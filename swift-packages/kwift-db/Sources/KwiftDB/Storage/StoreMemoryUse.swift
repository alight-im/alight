/// What a store holds in memory outside the shared block cache: its memory
/// table and the full ones waiting to be written out.
public struct StoreMemoryUse: Sendable, Equatable {
  /// The measured bytes of the memory table taking writes.
  public var memoryTableBytes: Int
  /// The measured bytes of the full memory tables not yet written out.
  public var frozenBytes: Int
  /// How many full memory tables wait to be written out.
  public var frozenTables: Int
}

extension Store {
  /// The store's memory tables as they stand (``StoreMemoryUse``).
  func memoryUse() -> StoreMemoryUse {
    StoreMemoryUse(
      memoryTableBytes: memory.bytes,
      frozenBytes: frozen.reduce(0) { $0 + $1.memory.bytes },
      frozenTables: frozen.count)
  }
}
