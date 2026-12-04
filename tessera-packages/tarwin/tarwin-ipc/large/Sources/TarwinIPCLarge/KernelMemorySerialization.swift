import TarwinMemoryKernel

/// Copyable access to one pinned kernel memory space's serialization. The
/// space itself is noncopyable kernel storage; call providers and callers
/// carry this pointer value instead. `space` must be the pinned memory space
/// of the kernel for the whole life of the value.
@safe
public struct KernelLargeMessageSerialization<M: MemoryCallMachine>: LargeMessageSerialization {
  public let space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>

  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(space: UnsafePointer<KernelMemorySpace<M.MemoryLock>>) {
    unsafe self.space = space
  }

  @_semantics("tarwin.context.sleepable")
  public func largeMessageSerialized<R: ~Copyable>(_ body: () -> R) -> R? {
    // Invariant: `space` is the pinned memory space the initializer was
    // promised; `serialized` owns the lock discipline and re-entry.
    unsafe space.pointee.serialized(body)
  }
}

extension KernelMemorySpace: LargeMessageSerialization {
  /// The production memory serialization edge. `KernelMemorySpace.serialized`
  /// is reentrant for a user copy that faults while the call already holds
  /// the memory mutex; the first acquisition happens before any IPC spin
  /// lock in the callers this package supplies.
  @_semantics("tarwin.context.sleepable")
  public func largeMessageSerialized<R: ~Copyable>(_ body: () -> R) -> R? {
    serialized(body)
  }
}
