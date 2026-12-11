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
/// valid for every release the pins can still report. `PortRingDrainWake` is
/// the production coalescing endpoint for that callback: it represents
/// concurrent releases exactly once, wakes the memory worker only for an
/// unrepresented post, and pairs with `MemoryPortRingDrainWorker`'s bounded
/// turns so a release published during one drain cannot be lost.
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

extension KernelMemoryPortRingGate {
  /// Join this gate to the production coalesced drain endpoint. This is the
  /// exact callback/context pairing a composition otherwise has to repeat by
  /// hand; using any other pairing would split release posting from worker
  /// draining and can lose bounded work.
  // Invariant: `drainWake` is pinned storage that outlives every release the
  // gate can still report; only its address is stored in the callback edge.
  @_semantics("tarwin.context.any")
  public init(
    space: UnsafePointer<KernelMemorySpace<Lock>>, drainWake: UnsafePointer<PortRingDrainWake>
  ) {
    unsafe self.init(
      space: space, wakeContext: unsafe UnsafeRawPointer(drainWake), wake: portRingDrainWakePosted)
  }
}

/// Compose the production ring-memory edge in one exact step: the fixed pin
/// table, the memory-space serialization gate and the bounded worker all
/// post and drain through the same pinned endpoint. The result's `rings` is
/// what the kernel's port machine forwards `pinPortRing` and `unpinPortRing`
/// to; the result itself is what its one memory worker lane calls `turn` on.
///
/// The endpoint must already be initialized with the composition's scheduler
/// wake and must outlive every pin the table can still hold. Nothing here
/// allocates or enters the memory serialization.
// Invariant: the caller's endpoint and memory-space pinning promises are
// passed unchanged to the gate and worker; the same endpoint is used on both
// sides, which is the no-lost-release invariant of the composition.
@_semantics("tarwin.context.any")
public func kernelMemoryPortRingDrainWorker<Lock: KernelSleepLockBackend>(
  pins: PortRingPins, space: UnsafePointer<KernelMemorySpace<Lock>>,
  drainWake: UnsafePointer<PortRingDrainWake>
) -> MemoryPortRingDrainWorker<KernelMemoryPortRingGate<Lock>> {
  let gate = unsafe KernelMemoryPortRingGate(space: space, drainWake: drainWake)
  let rings = MemoryPortRings(pins: pins, gate: gate)
  return unsafe MemoryPortRingDrainWorker(rings: rings, wake: drainWake)
}
