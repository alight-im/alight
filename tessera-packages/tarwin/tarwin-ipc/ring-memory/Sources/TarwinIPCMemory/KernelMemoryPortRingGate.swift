import KCore
import TarwinIPCKernel
import TarwinMM
import TarwinMemoryKernel

/// The production memory serialization edge of `MemoryPortRings`: the pinned
/// kernel memory space of Tarwin MM, joined to the fixed port-ring pin table.
///
/// `withMemory` and `withMemoryDrain` enter `KernelMemorySpace.serialized`, so
/// the pin table mutates Memory object backing only under the same sleeping
/// memory lock as the rest of the memory manager. A pin therefore cannot race
/// decommit, destruction, compression or swap of the pages it commits. The
/// drain runs in the memory worker and unmaps/settles window translations
/// before unpinning their frames, preserving the release ordering of
/// `PortRingPins.drain`.
///
/// `memoryNeedsDrain` is the only part that may run in an arbitrary object
/// destruction context. It cannot enter the memory manager there, so it only
/// invokes the composition's worker-wake callback. The callback and its
/// context word are supplied together by the kernel composition and must stay
/// valid for every release the pins can still report.
@safe
public struct KernelMemoryPortRingGate<Lock: KernelSleepLockBackend>: PortRingMemoryGate {
  public typealias WakeMemoryWorker = @convention(c) (UnsafeRawPointer?) -> Void

  /// The kernel's pinned memory space. It must outlive every pin table this
  /// gate serves and every callback the worker wake can still perform.
  public let space: UnsafePointer<KernelMemorySpace<Lock>>
  private let wakeContext: UnsafeRawPointer?
  private let wakeOperation: WakeMemoryWorker

  /// `wake` is the memory worker's wake operation. It may run in any context,
  /// including object destruction with a scheduler or object lock held, so it
  /// must do no memory-manager work itself.
  // Invariant: the caller's pinning promise above is taken once. The wake
  // callback/context pair is stored only, never used to access memory here.
  @_semantics("tarwin.context.any")
  public init(
    space: UnsafePointer<KernelMemorySpace<Lock>>, wakeContext: UnsafeRawPointer?,
    wake: WakeMemoryWorker
  ) {
    unsafe self.space = space
    unsafe self.wakeContext = wakeContext
    unsafe self.wakeOperation = wake
  }

  /// Pin through the memory serialization. If the caller is not a sleepable
  /// kernel thread and cannot enter the memory manager, the operation is
  /// refused as resource exhaustion rather than touching memory state outside
  /// its serialization.
  // Invariant: `space` is the pinned space the initializer was promised;
  // `serialized` owns the lock discipline and re-entry.
  @_semantics("tarwin.context.sleepable")
  public func withMemory(_ body: (borrowing MemoryComposition) -> PortRingPin) -> PortRingPin {
    let space = unsafe self.space
    guard
      let answer = unsafe space.pointee.serialized({
        body(unsafe space.pointee.memory)
      })
    else {
      return .refused(PortRingPins.exhausted)
    }
    return answer
  }

  /// Drain through the same serialization. The memory worker is sleepable by
  /// contract; failure to enter it is composition corruption, not a quiet
  /// empty drain, because released frames must never remain pinned while the
  /// worker believes they were reclaimed.
  // Invariant: as for `withMemory`.
  @_semantics("tarwin.context.sleepable")
  public func withMemoryDrain(
    _ body: (borrowing MemoryComposition) -> PortRingDrainBatch
  ) -> PortRingDrainBatch {
    let space = unsafe self.space
    guard
      let drained = unsafe space.pointee.serialized({
        body(unsafe space.pointee.memory)
      })
    else {
      preconditionFailure("memory worker cannot enter the memory serialization")
    }
    return drained
  }

  @_semantics("tarwin.context.any")
  public func memoryNeedsDrain() {
    unsafe wakeOperation(wakeContext)
  }
}
