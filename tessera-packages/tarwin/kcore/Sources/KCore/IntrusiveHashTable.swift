/// A link embedded in a caller-owned record for one intrusive hash table.
/// -2 in `next` is detached; -1 ends a bucket chain. The key is copied into
/// the link at insertion so lookup cannot observe a mutable payload field and
/// so removal uses exactly the key under which the node was published.
public struct IntrusiveHashLink {
  fileprivate var next = -2
  fileprivate var key: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

public protocol IntrusiveHashNode {
  @_semantics("tarwin.context.any")
  var hashLink: IntrusiveHashLink { get set }
}

public enum IntrusiveHashInsertResult: Equatable, Sendable {
  case inserted
  case duplicate(existing: Int)
  case invalidIndex
  case alreadyLinked
}

/// One node/key pair detached by `IntrusiveHashTable.drain(into:)`. The
/// index is meaningful only in the node pool that owned the table; the key is
/// the exact copied key under which that node was linked.
public struct IntrusiveHashDrainEntry: Equatable, Sendable {
  public let index: Int
  public let key: UInt64

  @_semantics("tarwin.context.any")
  public init(index: Int, key: UInt64) {
    self.index = index
    self.key = key
  }
}

/// A fixed-capacity separate-chaining hash table from UInt64 keys or facts to
/// indices in a caller-owned node pool. Storage is pinned and supplied by the
/// caller; no operation allocates, rehashes or sleeps. Insert, lookup and
/// single-node removal scan only one bucket chain. Explicit teardown walks the
/// bucket chains once; `drain(into:)` additionally transfers the exact index
/// and key of every detached node into caller-owned output so composition
/// teardown can destroy or reuse exactly the nodes that had been linked. Keys
/// are unique. The node key must be stable for the entire linked lifetime,
/// which the copied link key enforces even if the surrounding payload later
/// changes.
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
@safe
public struct IntrusiveHashTable<Node: IntrusiveHashNode>: ~Copyable {
  private let nodes: UnsafeMutableBufferPointer<Node>
  private let buckets: UnsafeMutableBufferPointer<Int>
  public let seed: UInt64
  public private(set) var count = 0

  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var capacity: Int { unsafe nodes.count }
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var bucketCount: Int { unsafe buckets.count }
  @_semantics("tarwin.context.any")
  public var isEmpty: Bool { count == 0 }
  // Invariant: Reads only a buffer's count, never the memory behind it.
  @_semantics("tarwin.context.any")
  public var isFull: Bool { unsafe count == nodes.count }

  /// Pin the node pool and bucket heads for the table's lifetime. Every node
  /// must start detached. Initialization rewrites only the bucket-head array;
  /// payload storage is otherwise untouched.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are initialized, pinned for the collection's lifetime and used by
  // nothing else; here they are read and written only over their own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    nodes: UnsafeMutableBufferPointer<Node>,
    buckets: UnsafeMutableBufferPointer<Int>,
    seed: UInt64 = 0
  ) {
    guard !buckets.isEmpty, buckets.count & (buckets.count - 1) == 0 else { return nil }
    for unsafe node in unsafe nodes where node.hashLink.next != -2 { return nil }
    for index in buckets.indices { unsafe buckets[index] = -1 }
    unsafe self.nodes = unsafe nodes
    unsafe self.buckets = unsafe buckets
    self.seed = seed
  }

  /// The bucket selected for `key`. This is public so capacity planning,
  /// diagnostics and distribution tests can prove that scale is handled by
  /// fixed buckets rather than a whole-table scan.
  // Invariant: Reads only the bucket array's count, never its memory.
  @_semantics("tarwin.context.any")
  public func bucketIndex(for key: UInt64) -> Int {
    unsafe Int(kernelMix64(key ^ seed) & UInt64(buckets.count - 1))
  }

  /// Return the index of the unique node inserted under `key`, if present.
  /// Lookup walks only that key's bucket chain.
  // Invariant: `bucketIndex(for:)` masks with `buckets.count - 1`, a power of
  // two checked at initialization, so it indexes `buckets`; a chain holds only
  // indices range-checked at insertion and ends in -1, tested before each use.
  @_semantics("tarwin.context.any")
  public func find(_ key: UInt64) -> Int? {
    var current = unsafe buckets[bucketIndex(for: key)]
    while current != -1 {
      if unsafe nodes[current].hashLink.key == key { return current }
      current = unsafe nodes[current].hashLink.next
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  public func contains(_ key: UInt64) -> Bool {
    find(key) != nil
  }

  /// Key of one attached node, for diagnostics and removal composition. The
  /// index itself is intentionally not a stable cross-table identity.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public func key(at index: Int) -> UInt64? {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].hashLink.next != -2 else {
      return nil
    }
    return unsafe nodes[index].hashLink.key
  }

  /// Insert one detached node under a unique key. Insertion first validates
  /// uniqueness in the target chain, then publishes the node at the chain
  /// head; on duplicate or invalid input every link and bucket is unchanged.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ index: Int, key: UInt64) -> IntrusiveHashInsertResult {
    guard unsafe nodes.indices.contains(index) else { return .invalidIndex }
    guard unsafe nodes[index].hashLink.next == -2 else { return .alreadyLinked }
    let bucket = bucketIndex(for: key)
    var current = unsafe buckets[bucket]
    while current != -1 {
      if unsafe nodes[current].hashLink.key == key { return .duplicate(existing: current) }
      current = unsafe nodes[current].hashLink.next
    }
    unsafe nodes[index].hashLink.key = key
    unsafe nodes[index].hashLink.next = unsafe buckets[bucket]
    unsafe buckets[bucket] = index
    count += 1
    return .inserted
  }

  /// Remove one attached node from its own bucket chain. False leaves every
  /// link unchanged; in particular, an index whose link belongs to another
  /// owner cannot be detached by guessing it here.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. An index argument is range-checked before the pool is read;
  // an index read from a link, head, bucket or position slot was range-checked
  // when its node was attached, and the negative detached and end sentinels are
  // tested before any use as an index.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func remove(_ index: Int) -> Bool {
    guard unsafe nodes.indices.contains(index), unsafe nodes[index].hashLink.next != -2 else {
      return false
    }
    let key = unsafe nodes[index].hashLink.key
    let bucket = bucketIndex(for: key)
    var previous = -1
    var current = unsafe buckets[bucket]
    while current != -1 {
      let next = unsafe nodes[current].hashLink.next
      if current == index {
        if previous == -1 {
          unsafe buckets[bucket] = next
        } else {
          unsafe nodes[previous].hashLink.next = next
        }
        unsafe nodes[index].hashLink = IntrusiveHashLink()
        count -= 1
        return true
      }
      previous = current
      current = next
    }
    return false
  }

  /// Remove and return the unique node for `key` in one pass over its bucket
  /// chain. The chain is not walked once to find the node and again to unlink
  /// it: an absent key costs exactly one chain walk, and a present key is
  /// unlinked at the position that walk reaches it.
  // Invariant: `bucketIndex(for:)` masks with `buckets.count - 1`, a power of
  // two checked at initialization, so it indexes `buckets`. Every chain index
  // was range-checked when inserted; the negative end sentinel is tested
  // before use, and the removed node's link is reset before ownership returns.
  @_semantics("tarwin.context.any")
  public mutating func removeFirst(_ key: UInt64) -> Int? {
    let bucket = bucketIndex(for: key)
    var previous = -1
    var current = unsafe buckets[bucket]
    while current != -1 {
      let next = unsafe nodes[current].hashLink.next
      if unsafe nodes[current].hashLink.key == key {
        if previous == -1 {
          unsafe buckets[bucket] = next
        } else {
          unsafe nodes[previous].hashLink.next = next
        }
        unsafe nodes[current].hashLink = IntrusiveHashLink()
        count -= 1
        return current
      }
      previous = current
      current = next
    }
    return nil
  }

  /// Detach every node into caller-owned output. `nil` means the output
  /// cannot hold the exact live population; in that case the table is left
  /// completely unchanged. Otherwise every returned entry names a node whose
  /// link was reset before the entry became visible, so controlled teardown
  /// can consume or reuse the node without a second membership scan. Entries
  /// are emitted by ascending bucket and then chain order; the hash table has
  /// no key ordering, so this is only the exact order of the mechanical scan.
  ///
  /// The output buffer is borrowed for the duration of the call and nothing
  /// retains it. Elements past the returned count are not written. This is
  /// linear in the fixed bucket count plus the live population, which is the
  /// honest cost of visiting every chain without scanning detached node-pool
  /// slots. It is intended for controlled teardown or re-keying, not for
  /// ordinary removal-heavy operation.
  // Invariant: The caller of this `@unsafe` method vouches that `output`
  // names initialized, exclusive storage for the duration of the call. The
  // capacity check happens before any mutation and `written` never exceeds
  // the live population, so every output write is inside the buffer. Chain
  // indices were range-checked when inserted; `next` is copied before its
  // node's link is reset, and buckets or links are written only inside the
  // pinned storage the initializer admitted.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func drain(
    into output: UnsafeMutableBufferPointer<IntrusiveHashDrainEntry>
  ) -> Int? {
    guard output.count >= count else { return nil }
    var written = 0
    for bucket in unsafe buckets.indices {
      var current = unsafe buckets[bucket]
      unsafe buckets[bucket] = -1
      while current != -1 {
        let next = unsafe nodes[current].hashLink.next
        let key = unsafe nodes[current].hashLink.key
        unsafe nodes[current].hashLink = IntrusiveHashLink()
        unsafe output[written] = IntrusiveHashDrainEntry(index: current, key: key)
        written += 1
        count -= 1
        current = next
      }
    }
    return written
  }

  /// Detach every node and reset every bucket head. This is linear in the
  /// fixed bucket count plus the live population and is intended for
  /// controlled teardown or re-keying, not for ordinary removal-heavy
  /// operation. Unlike `drain(into:)`, it transfers no membership evidence:
  /// callers that must destroy exactly the previously attached objects use
  /// the draining form.
  // Invariant: `nodes` (with its side arrays) is the pool the initializer's
  // caller pinned for this collection's lifetime and gave it exclusive use of,
  // links included. Every chain index was range-checked when inserted; the
  // negative end sentinel is tested before use, and buckets or links are
  // written only inside the pinned storage the initializer admitted.
  @_semantics("tarwin.context.any")
  public mutating func removeAll() {
    for bucket in unsafe buckets.indices {
      var current = unsafe buckets[bucket]
      unsafe buckets[bucket] = -1
      while current != -1 {
        let next = unsafe nodes[current].hashLink.next
        unsafe nodes[current].hashLink = IntrusiveHashLink()
        count -= 1
        current = next
      }
    }
  }
}
