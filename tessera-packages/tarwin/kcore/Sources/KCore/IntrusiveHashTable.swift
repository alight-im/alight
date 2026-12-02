/// A link embedded in a caller-owned record for one intrusive hash table.
/// -2 in `next` is detached; -1 ends a bucket chain. The key is copied into
/// the link at insertion so lookup cannot observe a mutable payload field and
/// so removal uses exactly the key under which the node was published.
public struct IntrusiveHashLink {
  fileprivate var next = -2
  fileprivate var key: UInt64 = 0
  public init() {}
}

public protocol IntrusiveHashNode {
  var hashLink: IntrusiveHashLink { get set }
}

public enum IntrusiveHashInsertResult: Equatable, Sendable {
  case inserted
  case duplicate(existing: Int)
  case invalidIndex
  case alreadyLinked
}

/// A fixed-capacity separate-chaining hash table from UInt64 keys or facts to
/// indices in a caller-owned node pool. Storage is pinned and supplied by the
/// caller; no operation allocates, rehashes or sleeps. Insert, lookup and
/// single-node removal scan only one bucket chain; explicit `removeAll` is the
/// linear teardown operation. Keys are unique. The node key must be stable for
/// the entire linked lifetime, which the copied link key enforces even if the
/// surrounding payload later changes.
///
/// Bucket count is a power of two so lookup uses one mask rather than a
/// division. The caller chooses enough buckets for its fixed node capacity;
/// correctness does not depend on load factor, while the probe-length proof
/// does. `seed` is kernel-private boot/domain entropy. It is not a MAC key —
/// it only makes externally influenced integer keys unable to target one
/// bucket by inspection of the public mixing function.
///
/// Like the other intrusive kcore collections, mutual exclusion is the
/// caller's lock-domain responsibility. One node pool may have only one live
/// table owner for this link at a time; use distinct embedded links when a
/// record belongs to several indexes.
public struct IntrusiveHashTable<Node: IntrusiveHashNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private let buckets: UnsafeMutableBufferPointer<Int>
  public let seed: UInt64
  public private(set) var count = 0

  public var capacity: Int { nodes.count }
  public var bucketCount: Int { buckets.count }
  public var isEmpty: Bool { count == 0 }
  public var isFull: Bool { count == nodes.count }

  /// Pin the node pool and bucket heads for the table's lifetime. Every node
  /// must start detached. Initialization rewrites only the bucket-head array;
  /// payload storage is otherwise untouched.
  @unsafe public init?(
    nodes: UnsafeMutableBufferPointer<Node>,
    buckets: UnsafeMutableBufferPointer<Int>,
    seed: UInt64 = 0
  ) {
    guard !buckets.isEmpty, buckets.count & (buckets.count - 1) == 0 else { return nil }
    for node in nodes where node.hashLink.next != -2 { return nil }
    for index in buckets.indices { buckets[index] = -1 }
    self.nodes = nodes
    self.buckets = buckets
    self.seed = seed
  }

  /// The bucket selected for `key`. This is public so capacity planning,
  /// diagnostics and distribution tests can prove that scale is handled by
  /// fixed buckets rather than a whole-table scan.
  public func bucketIndex(for key: UInt64) -> Int {
    Int(kernelMix64(key ^ seed) & UInt64(buckets.count - 1))
  }

  /// Return the index of the unique node inserted under `key`, if present.
  /// Lookup walks only that key's bucket chain.
  public func find(_ key: UInt64) -> Int? {
    var current = buckets[bucketIndex(for: key)]
    while current != -1 {
      if nodes[current].hashLink.key == key { return current }
      current = nodes[current].hashLink.next
    }
    return nil
  }

  public func contains(_ key: UInt64) -> Bool {
    find(key) != nil
  }

  /// Key of one attached node, for diagnostics and removal composition. The
  /// index itself is intentionally not a stable cross-table identity.
  public func key(at index: Int) -> UInt64? {
    guard nodes.indices.contains(index), nodes[index].hashLink.next != -2 else { return nil }
    return nodes[index].hashLink.key
  }

  /// Insert one detached node under a unique key. Insertion first validates
  /// uniqueness in the target chain, then publishes the node at the chain
  /// head; on duplicate or invalid input every link and bucket is unchanged.
  public mutating func insert(_ index: Int, key: UInt64) -> IntrusiveHashInsertResult {
    guard nodes.indices.contains(index) else { return .invalidIndex }
    guard nodes[index].hashLink.next == -2 else { return .alreadyLinked }
    let bucket = bucketIndex(for: key)
    var current = buckets[bucket]
    while current != -1 {
      if nodes[current].hashLink.key == key { return .duplicate(existing: current) }
      current = nodes[current].hashLink.next
    }
    nodes[index].hashLink.key = key
    nodes[index].hashLink.next = buckets[bucket]
    buckets[bucket] = index
    count += 1
    return .inserted
  }

  /// Remove one attached node from its own bucket chain. False leaves every
  /// link unchanged; in particular, an index whose link belongs to another
  /// owner cannot be detached by guessing it here.
  @discardableResult
  public mutating func remove(_ index: Int) -> Bool {
    guard nodes.indices.contains(index), nodes[index].hashLink.next != -2 else { return false }
    let key = nodes[index].hashLink.key
    let bucket = bucketIndex(for: key)
    var previous = -1
    var current = buckets[bucket]
    while current != -1 {
      let next = nodes[current].hashLink.next
      if current == index {
        if previous == -1 {
          buckets[bucket] = next
        } else {
          nodes[previous].hashLink.next = next
        }
        nodes[index].hashLink = IntrusiveHashLink()
        count -= 1
        return true
      }
      previous = current
      current = next
    }
    return false
  }

  /// Remove and return the unique node for `key` in one lookup/removal pair.
  public mutating func removeFirst(_ key: UInt64) -> Int? {
    guard let index = find(key), remove(index) else { return nil }
    return index
  }

  /// Detach every node and reset every bucket head. This is linear in the
  /// fixed capacity and is intended for controlled teardown or re-keying, not
  /// for ordinary removal-heavy operation.
  public mutating func removeAll() {
    for index in nodes.indices where nodes[index].hashLink.next != -2 {
      nodes[index].hashLink = IntrusiveHashLink()
    }
    for index in buckets.indices { buckets[index] = -1 }
    count = 0
  }
}
