// Host backing access behind the §24.4 migration storage stream. The wire
// and receiver own sequence, coverage and ownership positions; this boundary
// owns only exact object identity, bounded frame I/O and durability evidence.
// Keeping the dispatch host-independent lets every backend implement the same
// contract once rather than embedding object-ordering decisions in a socket
// loop.

/// One local non-RAM backing object in a migration storage plan. Object
/// identity includes kind, index and exact byte count. Implementations must
/// answer whole bounded reads and must report false before accepting a whole
/// write or zero operation; retry writes the same bytes, so positional host
/// I/O may be restarted without inventing a second ownership edge.
public protocol MigrationStorageBacking: AnyObject, Sendable {
  var object: MigrationStorageObject { get }
  /// Canonical host data extents, or nil when they cannot be established.
  /// Holes not present in the result migrate as zero coverage.
  func extents() -> [MigrationStorageExtent]?
  /// Exactly `count` bytes at `offset`, bounded by the wire quantum.
  func read(offset: UInt64, count: Int) -> [UInt8]?
  /// Accept one complete bounded data-frame payload.
  func write(offset: UInt64, bytes: [UInt8]) -> Bool
  /// Make one complete bounded zero-frame coverage read as zero.
  func zero(offset: UInt64, length: UInt64) -> Bool
  /// Every byte already accepted into this object is durable on return.
  func synchronize() -> Bool
}

/// The exact immutable set of backing objects one migration plan names.
/// Lookup is by the whole object identity, including byte count, so a
/// same-index object of another size cannot receive bytes intended for the
/// admitted object. Ordering is canonical plan order; at the reference
/// machine's 65-object bound linear dispatch remains constant-cost evidence
/// rather than a table whose ownership could diverge from the plan.
public struct MigrationStorageBackingSet: Sendable {
  public let plan: MigrationStoragePlan
  private let objects: [any MigrationStorageBacking]

  public init?(objects input: [any MigrationStorageBacking]) {
    let ordered = input.sorted {
      ($0.object.kind.rawValue, $0.object.index) < ($1.object.kind.rawValue, $1.object.index)
    }
    for index in ordered.indices where index > 0 {
      let before = ordered[index - 1].object
      let after = ordered[index].object
      if before.kind == after.kind && before.index == after.index { return nil }
    }
    guard let plan = MigrationStoragePlan(objects: ordered.map { $0.object }) else { return nil }
    self.plan = plan
    objects = ordered
  }

  private func backing(for object: MigrationStorageObject) -> (any MigrationStorageBacking)? {
    objects.first { $0.object == object }
  }

  private func validRange(object: MigrationStorageObject, offset: UInt64, count: UInt64) -> Bool {
    count != 0 && count <= MigrationStorageWireLimit.bytes
      && offset <= object.byteCount && count <= object.byteCount - offset
  }

  public func extents(for object: MigrationStorageObject) -> [MigrationStorageExtent]? {
    guard let raw = backing(for: object)?.extents(),
      canonicalMigrationStorageExtents(raw, object: object) == raw
    else { return nil }
    return raw
  }

  public func read(object: MigrationStorageObject, offset: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, validRange(object: object, offset: offset, count: UInt64(count)),
      let bytes = backing(for: object)?.read(offset: offset, count: count),
      bytes.count == count
    else { return nil }
    return bytes
  }

  public func write(object: MigrationStorageObject, offset: UInt64, bytes: [UInt8]) -> Bool {
    guard validRange(object: object, offset: offset, count: UInt64(bytes.count)) else {
      return false
    }
    return backing(for: object)?.write(offset: offset, bytes: bytes) ?? false
  }

  public func zero(object: MigrationStorageObject, offset: UInt64, length: UInt64) -> Bool {
    guard validRange(object: object, offset: offset, count: length) else { return false }
    return backing(for: object)?.zero(offset: offset, length: length) ?? false
  }

  /// Synchronize every object in canonical plan order. False means at least
  /// one object did not report its accepted bytes durable; objects after the
  /// failure are not claimed durable either, so the control plane cannot
  /// mistake the partial answer for whole-plan evidence.
  public func synchronize() -> Bool {
    for object in objects {
      guard object.synchronize() else { return false }
    }
    return true
  }
}
