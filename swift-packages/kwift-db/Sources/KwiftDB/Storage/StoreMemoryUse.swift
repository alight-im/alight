/// What a store holds in memory outside the shared block cache: its memory
/// table, the full ones waiting to be written out, and its open tables'
/// filters and indexes.
public struct StoreMemoryUse: Sendable, Equatable {
  /// The measured bytes of the memory table taking writes.
  public var memoryTableBytes: Int
  /// The measured bytes of the full memory tables not yet written out.
  public var frozenBytes: Int
  /// How many full memory tables wait to be written out.
  public var frozenTables: Int
  /// About how many bytes the open sorted tables hold in memory for as long
  /// as they are open (Bloom filters and block indexes), retired tables
  /// still pinned by readers included. It grows with the store's size.
  public var tableIndexBytes: Int = 0
  /// How many sorted tables are open, retired ones still pinned included.
  public var openTables: Int = 0
}

extension Store {
  /// The store's memory tables as they stand (``StoreMemoryUse``).
  func memoryUse() -> StoreMemoryUse {
    StoreMemoryUse(
      memoryTableBytes: memory.bytes,
      frozenBytes: frozen.reduce(0) { $0 + $1.memory.bytes },
      frozenTables: frozen.count,
      tableIndexBytes: (tables + retiringTables).reduce(0) { $0 + $1.heldBytes },
      openTables: tables.count + retiringTables.count)
  }
}
