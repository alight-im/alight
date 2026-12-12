import TarwinSync

/// Initialized execution-context node storage pinned by one hosted MCS
/// spinlock owner. Nodes contain noncopyable atomics, so they are initialized
/// one at a time rather than through a repeating-value buffer initialization.
final class HostedMcsNodeStorage {
  let nodes: UnsafeMutableBufferPointer<KernelMcsNode>

  init(capacity: Int) {
    nodes = .allocate(capacity: capacity)
    if let base = nodes.baseAddress {
      for index in 0..<capacity {
        base.advanced(by: index).initialize(to: KernelMcsNode())
      }
    }
  }

  deinit {
    if let base = nodes.baseAddress {
      for index in nodes.indices {
        base.advanced(by: index).deinitialize(count: 1)
      }
    }
    nodes.deallocate()
  }
}

/// Hosted fixed-storage owner of one `KernelMcsSpinLock`.
///
/// The lock's queue scalability comes from waiting on caller-owned per-
/// execution-context nodes rather than on one shared word. Those nodes are
/// therefore part of the primitive's lifetime contract, not independent
/// scratch memory. This owner allocates and initializes the complete node
/// slab before lock construction, pins it for exactly the object's lifetime
/// and exposes the primitive without exposing mutable access to the nodes.
///
/// Node-role discipline remains the upstream contract: one node names one
/// execution context, overlapping use of a node is typed `.contextBusy`
/// evidence rather than reentrant ownership, every acquired ticket must be
/// released exactly once and no acquisition or release may still be in flight
/// when the owner is released.
public final class HostedMcsSpinLock: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedMcsNodeStorage
  public let lock: KernelMcsSpinLock

  /// Create an owner whose node slab has room for exactly `capacity`
  /// execution contexts. Zero is refused because no context could ever
  /// acquire the lock. `lockClass` has the same debug lock-order meaning as
  /// the primitive constructor.
  public init?(capacity: Int, class lockClass: LockClass = .none) {
    guard capacity > 0 else { return nil }
    let storage = HostedMcsNodeStorage(capacity: capacity)
    guard let lock = KernelMcsSpinLock(nodes: storage.nodes, class: lockClass)
    else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.lock = lock
  }
}
