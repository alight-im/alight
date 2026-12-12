/// Result of `KernelHashMap.update`.
public enum KernelHashMapUpdate<Value> {
  case inserted
  case replaced(Value)
  /// The table had to grow and the allocator refused. The map is unchanged.
  case allocationFailed
}

/// An integer-keyed map whose table is always allocated through a
/// caller-supplied kernel allocator. Use it where the mapped values cannot
/// carry an intrusive link (`IntrusiveHashTable`); no operation uses Swift's
/// implicit heap.
///
/// The table is open-addressed with linear probing over a power-of-two slot
/// count and is kept at most three quarters full. Removal shifts the
/// following run back, so there are no tombstones and a lookup never probes
/// past the first empty slot. Lookup, update and removal are O(1) expected;
/// an update that grows the table moves every entry once, so call
/// `reserveCapacity` first where a bounded worst case is needed, for example
/// before taking a spin lock.
///
/// Keys are mixed with a per-map seed. Give each map a seed an unprivileged
/// caller cannot learn when it can choose the keys, so it cannot build long
/// probe runs.
///
/// Like `KernelVector` the map has no implicit deallocation: call
/// `destroy(allocator:)` with the allocator that supplied the table.
@safe
public struct KernelHashMap<Value>: ~Copyable {
  private var storage: UnsafeMutableRawPointer?
  public private(set) var count: Int
  /// Slot count: zero or a power of two.
  public private(set) var slotCount: Int
  public let typeIdentity: UInt64
  private let seed: UInt64

  // Invariant: Stores nil; nothing is dereferenced.
  @_semantics("tarwin.context.any")
  public init(typeIdentity: UInt64, seed: UInt64) {
    precondition(typeIdentity != 0, "kernel hash map requires a nonzero type identity")
    unsafe self.storage = nil
    self.count = 0
    self.slotCount = 0
    self.typeIdentity = typeIdentity
    self.seed = seed
  }

  // Invariant: Compares the storage pointer with nil; nothing is dereferenced.
  @_semantics("tarwin.context.any")
  deinit {
    unsafe precondition(storage == nil, "KernelHashMap dropped before destroy(allocator:)")
  }

  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }
  /// Entries the current table holds without growing.
  @_semantics("tarwin.context.any")
  public var capacity: Int { slotCount / 4 * 3 }

  @_semantics("tarwin.context.any")
  private static var valueStride: Int { MemoryLayout<Value>.stride }
  @_semantics("tarwin.context.any")
  private static var valueAlignment: Int { MemoryLayout<Value>.alignment }
  @_semantics("tarwin.context.any")
  private static var tableAlignment: Int { max(valueAlignment, MemoryLayout<UInt64>.alignment) }

  /// One allocation holds, in order, `slots` keys, `slots` values and `slots`
  /// occupancy bytes. Returns nil when the size does not fit.
  @_semantics("tarwin.context.any")
  private static func layout(slots: Int) -> (values: Int, flags: Int, bytes: UInt64)? {
    guard slots > 0, valueStride > 0 else { return nil }
    let (keyBytes, o1) = slots.multipliedReportingOverflow(by: 8)
    let (valuesAt, o2) = keyBytes.addingReportingOverflow(valueAlignment - 1)
    let values = valuesAt & ~(valueAlignment - 1)
    let (valueBytes, o3) = slots.multipliedReportingOverflow(by: valueStride)
    let (flags, o4) = values.addingReportingOverflow(valueBytes)
    let (bytes, o5) = flags.addingReportingOverflow(slots)
    guard !o1, !o2, !o3, !o4, !o5 else { return nil }
    return (values, flags, UInt64(bytes))
  }

  @safe
  private struct Table {
    let keys: UnsafeMutablePointer<UInt64>
    let values: UnsafeMutablePointer<Value>
    let flags: UnsafeMutablePointer<UInt8>
    let mask: Int
  }

  // Invariant: `base` is the map's single allocation of `layout(slots:)` bytes;
  // the three arrays are the disjoint key, value and occupancy regions that
  // layout computes, each aligned for its element.
  @_semantics("tarwin.context.any")
  private static func table(_ base: UnsafeMutableRawPointer, slots: Int) -> Table? {
    guard let layout = layout(slots: slots) else { return nil }
    return unsafe Table(
      keys: base.assumingMemoryBound(to: UInt64.self),
      values: base.advanced(by: layout.values).assumingMemoryBound(to: Value.self),
      flags: base.advanced(by: layout.flags).assumingMemoryBound(to: UInt8.self),
      mask: slots - 1)
  }

  // Invariant: `base` is the map's single allocation of `layout(slots:)` bytes;
  // the three arrays are the disjoint key, value and occupancy regions that
  // layout computes, each aligned for its element.
  @_semantics("tarwin.context.any")
  private var table: Table? {
    guard let storage = unsafe storage else { return nil }
    return unsafe Self.table(storage, slots: slotCount)
  }

  @_semantics("tarwin.context.any")
  private func home(_ key: UInt64, mask: Int) -> Int {
    Int(truncatingIfNeeded: kernelMix64(key ^ seed)) & mask
  }

  /// The slot holding `key`, or nil. Probing stops at the first empty slot;
  /// the load bound guarantees one exists.
  // Invariant: `table` describes a live allocation of `mask + 1` slots; every
  // index is masked with `mask`, the table is never full (load is kept at or
  // below three quarters) so probing ends, and a value slot is initialized only
  // where its occupancy byte is 0.
  @_semantics("tarwin.context.any")
  private func slot(of key: UInt64, in table: Table) -> Int? {
    var index = home(key, mask: table.mask)
    while unsafe table.flags[index] != 0 {
      if unsafe table.keys[index] == key { return index }
      index = (index + 1) & table.mask
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  public func contains(_ key: UInt64) -> Bool {
    guard let table else { return false }
    return slot(of: key, in: table) != nil
  }

  /// A copy of the value stored for `key`.
  // Invariant: `table` describes the map's live allocation of `slotCount`
  // slots. Every index used is masked with `slotCount - 1` (a power of two) or
  // bounded by `slotCount`, and a value slot is read or moved only where its
  // occupancy byte is 1, written only where it is 0.
  @_semantics("tarwin.context.any")
  public func value(for key: UInt64) -> Value? {
    guard let table, let index = slot(of: key, in: table) else { return nil }
    return unsafe table.values[index]
  }

  /// Place an entry known to be absent into a table known to have room.
  // Invariant: `table` describes a live allocation of `mask + 1` slots; every
  // index is masked with `mask`, the table is never full (load is kept at or
  // below three quarters) so probing ends, and a value slot is initialized only
  // where its occupancy byte is 0.
  @_semantics("tarwin.context.any")
  private func place(_ key: UInt64, _ value: consuming Value, in table: Table) {
    var index = home(key, mask: table.mask)
    while unsafe table.flags[index] != 0 { index = (index + 1) & table.mask }
    unsafe table.keys[index] = key
    unsafe (table.values + index).initialize(to: value)
    unsafe table.flags[index] = 1
  }

  /// Make room for `minimumCapacity` entries without a later allocation. The
  /// table never shrinks. On failure the map is unchanged.
  // Invariant: `replacement` is a fresh allocation of `layout(slots:)` bytes
  // from `allocator`, freed on every failure path; the old table's occupied
  // values are moved exactly once into it before the old allocation, which came
  // from the same allocator, is freed.
  @_semantics("tarwin.context.any")
  public mutating func reserveCapacity<A: KernelAllocator>(
    _ minimumCapacity: Int, allocator: inout A, context: KernelAllocationContext
  ) -> Bool {
    guard minimumCapacity >= 0 else { return false }
    if minimumCapacity <= capacity { return true }
    var slots = max(slotCount, 8)
    while slots / 4 * 3 < minimumCapacity {
      guard slots <= Int.max / 2 else { return false }
      slots *= 2
    }
    guard let layout = Self.layout(slots: slots),
      let replacement = unsafe allocator.allocate(
        size: layout.bytes, alignment: UInt64(Self.tableAlignment), type: typeIdentity,
        flags: context)
    else { return false }
    guard UInt(bitPattern: replacement) & UInt(Self.tableAlignment - 1) == 0,
      let fresh = unsafe Self.table(replacement, slots: slots)
    else {
      unsafe allocator.free(replacement)
      return false
    }
    // The allocator contract returns zero-filled memory, but an occupancy
    // byte that is not zero would make a slot of uninitialized memory look
    // live, so do not depend on it.
    unsafe fresh.flags.update(repeating: 0, count: slots)
    if let old = table, let oldStorage = unsafe storage {
      for index in 0..<slotCount where unsafe old.flags[index] != 0 {
        unsafe place(old.keys[index], (old.values + index).move(), in: fresh)
      }
      unsafe allocator.free(oldStorage)
    }
    unsafe storage = unsafe replacement
    slotCount = slots
    return true
  }

  /// Store `value` for `key`, replacing and returning any previous value.
  /// Replacing never allocates.
  // Invariant: `table` describes the map's live allocation of `slotCount`
  // slots. Every index used is masked with `slotCount - 1` (a power of two) or
  // bounded by `slotCount`, and a value slot is read or moved only where its
  // occupancy byte is 1, written only where it is 0.
  @_semantics("tarwin.context.any")
  public mutating func update<A: KernelAllocator>(
    _ value: Value, for key: UInt64, allocator: inout A, context: KernelAllocationContext
  ) -> KernelHashMapUpdate<Value> {
    if let table, let index = slot(of: key, in: table) {
      let old = unsafe (table.values + index).move()
      unsafe (table.values + index).initialize(to: value)
      return .replaced(old)
    }
    if count == capacity {
      guard count < Int.max,
        reserveCapacity(count + 1, allocator: &allocator, context: context)
      else { return .allocationFailed }
    }
    guard let table else { return .allocationFailed }
    place(key, value, in: table)
    count += 1
    return .inserted
  }

  /// Remove and return the value stored for `key`.
  // Invariant: `table` describes the map's live allocation of `slotCount`
  // slots. Every index used is masked with `slotCount - 1` (a power of two) or
  // bounded by `slotCount`, and a value slot is read or moved only where its
  // occupancy byte is 1, written only where it is 0.
  @_semantics("tarwin.context.any")
  public mutating func remove(_ key: UInt64) -> Value? {
    guard let table, var hole = slot(of: key, in: table) else { return nil }
    let removed = unsafe (table.values + hole).move()
    // Shift back every later entry of the run whose home slot is not
    // cyclically inside (hole, next], so each stays reachable from its home.
    var next = (hole + 1) & table.mask
    while unsafe table.flags[next] != 0 {
      let ideal = unsafe home(table.keys[next], mask: table.mask)
      let staysPut =
        hole <= next ? (ideal > hole && ideal <= next) : (ideal > hole || ideal <= next)
      if !staysPut {
        unsafe table.keys[hole] = unsafe table.keys[next]
        unsafe (table.values + hole).moveInitialize(from: table.values + next, count: 1)
        hole = next
      }
      next = (next + 1) & table.mask
    }
    unsafe table.flags[hole] = 0
    count -= 1
    return removed
  }

  /// The first entry at or after slot `cursor`, and the cursor that continues
  /// after it. Start at zero. Order is unspecified; the walk is valid only
  /// while the map is not modified.
  // Invariant: `table` describes the map's live allocation of `slotCount`
  // slots. Every index used is masked with `slotCount - 1` (a power of two) or
  // bounded by `slotCount`, and a value slot is read or moved only where its
  // occupancy byte is 1, written only where it is 0.
  @_semantics("tarwin.context.any")
  public func entry(from cursor: Int) -> (key: UInt64, value: Value, next: Int)? {
    guard let table, cursor >= 0 else { return nil }
    var index = cursor
    while index < slotCount {
      if unsafe table.flags[index] != 0 {
        return unsafe (table.keys[index], table.values[index], index + 1)
      }
      index += 1
    }
    return nil
  }

  /// Move every live entry into paired caller-owned uninitialized key and
  /// value output storage, keeping the table allocation for reuse. `nil`
  /// means the outputs cannot hold the live population; in that case the map
  /// is left completely unchanged. Otherwise the returned count names exactly
  /// the initialized prefix of both outputs, with `keys[index]` the key whose
  /// value was moved to `values[index]`.
  ///
  /// Emission follows mechanical slot order. That order is exact teardown
  /// evidence for one table, not a stable ordering contract: reserving or
  /// rebuilding the table can change it. The output storages are borrowed only
  /// for the duration of the call. They must be valid, exclusive, uninitialized
  /// and disjoint from one another and the map allocation for at least
  /// `count` entries.
  /// Entries past the returned prefix are not written. This operation moves
  /// rather than deinitializes values: ownership of every live value is
  /// transferred exactly once. Cost is linear in the fixed table slot count
  /// because occupancy bytes are the only live-entry index; it is a controlled
  /// teardown or migration operation, not an ordinary removal-heavy path.
  // Invariant: The caller of this `@unsafe` method vouches that `keys` and
  // `values` name uninitialized, exclusive storage for `outputCapacity`
  // entries and are disjoint from one another and the map allocation. The
  // capacity check happens before mutation; `written` never exceeds the live population or
  // output capacity. `table` describes the map's live allocation of
  // `slotCount` slots; each table index below `slotCount` is in bounds, a
  // value slot is moved only where its occupancy byte is 1, and clearing the
  // byte after the move leaves no initialized value behind.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func drain(
    keysInto keys: UnsafeMutablePointer<UInt64>,
    valuesInto values: UnsafeMutablePointer<Value>,
    capacity outputCapacity: Int
  ) -> Int? {
    guard outputCapacity >= 0, outputCapacity >= count else { return nil }
    if count == 0 { return 0 }
    guard let table else { return nil }
    var written = 0
    for index in 0..<slotCount where unsafe table.flags[index] != 0 {
      unsafe keys[written] = unsafe table.keys[index]
      unsafe (values + written).initialize(to: (table.values + index).move())
      unsafe table.flags[index] = 0
      written += 1
    }
    count = 0
    return written
  }

  /// Deinitialize every value while keeping the table for reuse.
  // Invariant: `table` describes the map's live allocation of `slotCount`
  // slots. Every index used is masked with `slotCount - 1` (a power of two) or
  // bounded by `slotCount`, and a value slot is read or moved only where its
  // occupancy byte is 1, written only where it is 0.
  @_semantics("tarwin.context.any")
  public mutating func removeAll() {
    guard let table else { return }
    for index in 0..<slotCount where unsafe table.flags[index] != 0 {
      unsafe (table.values + index).deinitialize(count: 1)
      unsafe table.flags[index] = 0
    }
    count = 0
  }

  /// Deinitialize every value and return the table to its allocator.
  /// Idempotent. The allocator must be the one that supplied the table.
  // Invariant: `storage` is the allocation `reserveCapacity` obtained; the
  // caller passes the allocator that made it, `removeAll()` above deinitialized
  // every value, and the pointer is cleared so it is freed once.
  @_semantics("tarwin.context.any")
  public mutating func destroy<A: KernelAllocator>(allocator: inout A) {
    removeAll()
    if let storage = unsafe storage { unsafe allocator.free(storage) }
    unsafe storage = nil
    slotCount = 0
  }
}
