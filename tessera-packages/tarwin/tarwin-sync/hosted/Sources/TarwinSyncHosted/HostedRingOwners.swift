import TarwinSyncAdvanced

/// Initialized cell storage pinned by one hosted multi-producer ring owner.
/// Cells contain noncopyable atomics, so they are initialized one at a time
/// rather than through a repeating-value buffer initialization.
final class HostedRingCellStorage {
  let cells: UnsafeMutableBufferPointer<KernelMpmcCell>

  init(capacity: Int) {
    cells = .allocate(capacity: capacity)
    if let base = cells.baseAddress {
      for index in 0..<capacity {
        base.advanced(by: index).initialize(to: KernelMpmcCell())
      }
    }
  }

  deinit {
    if let base = cells.baseAddress {
      for index in cells.indices {
        base.advanced(by: index).deinitialize(count: 1)
      }
    }
    cells.deallocate()
  }
}

/// Hosted fixed-storage owner of one single-producer/single-consumer word
/// ring.
///
/// The primitive is wait-free fixed storage, but its value slab still has the
/// same caller-pinned lifetime rule as the blocking synchronization
/// primitives. This owner allocates and initializes that slab before adopting
/// it and keeps it pinned until the object is released. The upstream role
/// contract remains exact: at most one publication context and at most one
/// consumption context may use the ring, and neither role may still be inside
/// an operation when the owner is released.
public final class HostedSpscWordRing: @unchecked Sendable {
  public let capacity: Int
  private let values: HostedStorageBuffer<UInt64>
  public let ring: KernelSpscWordRing

  /// Create a ring owner. `capacity` is the complete fixed value count and
  /// must be a power of two greater than one, exactly as the primitive's
  /// full/empty position encoding requires.
  public init?(capacity: Int) {
    guard Self.validCapacity(capacity) else { return nil }
    let values = HostedStorageBuffer(repeating: UInt64(0), capacity: capacity)
    guard let ring = KernelSpscWordRing(values: values.buffer) else { return nil }
    self.capacity = capacity
    self.values = values
    self.ring = ring
  }

  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }
}

/// Hosted fixed-storage owner of one multi-producer/single-consumer word
/// ring.
///
/// Cell storage is initialized once, pinned for exactly this object's
/// lifetime and never exposed for mutable access outside the primitive. The
/// owner does not weaken the ring's role contract: any number of producers
/// may publish, but exactly one consumption context may dequeue or drain.
/// Destruction follows the upstream rule that no publication or consumption
/// operation is still in flight.
public final class HostedMpscWordRing: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedRingCellStorage
  public let ring: KernelMpscWordRing

  /// Create a ring owner. `capacity` is the complete fixed cell count and
  /// must be a power of two greater than one.
  public init?(capacity: Int) {
    guard Self.validCapacity(capacity) else { return nil }
    let storage = HostedRingCellStorage(capacity: capacity)
    guard let ring = KernelMpscWordRing(cells: storage.cells) else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.ring = ring
  }

  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }
}

/// Hosted fixed-storage owner of one multi-producer/multi-consumer word
/// ring.
///
/// The owner supplies exactly the missing pinned cell lifetime for the
/// lock-free primitive. It does not add fairness, blocking or retry policy:
/// producers and consumers still receive exact non-destructive full and empty
/// evidence, while contention retries remain lock-free position admission
/// inside the primitive. No operation may still be in flight when the owner
/// is released.
public final class HostedMpmcWordRing: @unchecked Sendable {
  public let capacity: Int
  private let storage: HostedRingCellStorage
  public let ring: KernelMpmcWordRing

  /// Create a ring owner. `capacity` is the complete fixed cell count and
  /// must be a power of two greater than one.
  public init?(capacity: Int) {
    guard Self.validCapacity(capacity) else { return nil }
    let storage = HostedRingCellStorage(capacity: capacity)
    guard let ring = KernelMpmcWordRing(cells: storage.cells) else { return nil }
    self.capacity = capacity
    self.storage = storage
    self.ring = ring
  }

  private static func validCapacity(_ capacity: Int) -> Bool {
    capacity > 1 && (capacity & (capacity - 1)) == 0
  }
}
