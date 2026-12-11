import TarwinGPUDonation
import TarwinGPUKernel
import TarwinMM
import TarwinObject
import TarwinWaitDonation

/// The kernel-machine surface through which the GPU memory and donation
/// packages answer the fence machine hooks (Tarwin.md sections 22.2 and
/// 22.4).
///
/// A composing kernel already has one move-only `WaitDonation` graph and one
/// move-only `MemoryComposition`; neither can be a stored requirement of a
/// copyable call-machine value. The two `with` requirements therefore lend
/// those pinned values only for the immediate operation. The table values
/// are copyable references to caller-pinned fixed storage, exactly as their
/// own initializers define.
///
/// `gpuFenceWorkerThread` is the calling thread in the scheduler identity
/// namespace used by `DonationScheduler` and `WaitDonation` (the same
/// namespace as `CallMachine.liveOwner32`), not merely its wait-table slot.
/// The table and graph operation itself does not sleep or allocate.
public protocol GpuFenceServiceMachine: FenceCallMachine {
  associatedtype GpuFenceScheduler: DonationScheduler

  /// The fixed fence-donation table shared by every call-machine value of
  /// the kernel composition.
  var gpuFenceDonation: FenceDonation { get }
  /// The scheduler the wait-donation graph uses.
  var gpuFenceScheduler: GpuFenceScheduler { get }
  /// The fixed fence-word pin table shared by the memory composition.
  var gpuFenceWordPins: FenceWordPins { get }
  /// The calling thread in the donation graph's thread identity namespace.
  var gpuFenceWorkerThread: UInt64 { get }

  /// Run `body` with the kernel's one wait-donation graph. The body is
  /// synchronous and nonescaping; the graph remains pinned by the caller.
  @_semantics("tarwin.context.any")
  func withGpuFenceWaitDonation<R>(_ body: (borrowing WaitDonation) -> R) -> R

  /// Run `body` with the memory composition that owns the Memory objects
  /// fence words are pinned from. Unlike the donation hook this may be the
  /// memory worker's serialized, sleeping operation.
  func withGpuFenceMemoryComposition<R>(_ body: (borrowing MemoryComposition) -> R) -> R
}

extension GpuFenceServiceMachine {
  /// The scheduler view every wait-donation operation of the composed kernel
  /// must use. It carries the fence floor as the worker's own class, so a
  /// completion thread blocked on a lock lends that floor through the lock
  /// handover exactly as `gpu-donation` requires.
  @_semantics("tarwin.context.any")
  public var gpuFenceLendingScheduler: FenceLending<GpuFenceScheduler> {
    gpuFenceDonation.lending(gpuFenceScheduler)
  }

  /// Report the highest remaining waiter class of one fence to the donation
  /// table. The table is updated under its own leaf gate; scheduler updates
  /// are made only after that gate is released, preserving the lock order of
  /// `FenceDonation` and the kernel's one wait-donation graph.
  @_semantics("tarwin.context.any")
  public func donate(fence koid: UInt64, group: UInt64, priority: UInt32) {
    withGpuFenceWaitDonation { graph in
      gpuFenceDonation.donate(
        fence: koid, group: group, priority: priority,
        graph: graph, scheduler: gpuFenceScheduler)
    }
  }

  /// Register or unregister the calling thread as a completion worker.
  /// Registration keeps the exact table outcome as the status contract of
  /// `FenceCallMachine`: 22 when the worker already belongs to another
  /// group and 30 when fixed worker storage is full. Unregistration names
  /// only the thread, so teardown with no live lease still drops it.
  @_semantics("tarwin.context.any")
  public func completionThread(group: UInt64, register: Bool) -> UInt32 {
    withGpuFenceWaitDonation { graph in
      if register {
        switch gpuFenceDonation.addWorker(
          thread: gpuFenceWorkerThread, group: group,
          graph: graph, scheduler: gpuFenceScheduler)
        {
        case .registered: return 0
        case .elsewhere: return 22
        case .full: return 30
        }
      }
      _ = gpuFenceDonation.removeWorker(
        thread: gpuFenceWorkerThread, graph: graph, scheduler: gpuFenceScheduler)
      return 0
    }
  }

  /// Remove an exiting thread from completion handling before the scheduler
  /// forgets it. The kernel's thread-stopped and process-termination paths
  /// use this hook for the exact thread identity they retire; it is
  /// deliberately independent of `gpuFenceWorkerThread`, which names only
  /// the thread that made a registration call. The donation table answers
  /// false for a thread that was never registered, so exit paths can call it
  /// unconditionally.
  @_semantics("tarwin.context.any")
  public func gpuFenceWorkerExiting(_ thread: UInt64) {
    withGpuFenceWaitDonation { graph in
      _ = gpuFenceDonation.removeWorker(thread: thread, graph: graph, scheduler: gpuFenceScheduler)
    }
  }

  /// Remove every completion worker of a device group. `KernelFenceSpace`
  /// invokes this witness only after it has revoked that group's fences, so
  /// waits first receive their terminal device-lost transition and then the
  /// group's worker floors are withdrawn through the one wait-donation
  /// graph, exactly as `FenceDonation.removeGroup` requires.
  /// Group teardown may retry mapping or DMA steps after this point; worker
  /// removal itself is idempotent.
  @_semantics("tarwin.context.any")
  public func fenceGroupTerminated(group: UInt64) {
    withGpuFenceWaitDonation { graph in
      gpuFenceDonation.removeGroup(group, graph: graph, scheduler: gpuFenceScheduler)
    }
  }

  /// Pin a fence timeline word through the real memory composition. The
  /// object header supplies only the koid; writability, backing kind,
  /// residency and frame pinning remain `FenceWordPins`' exact checks, so a
  /// handle-shaped proof cannot substitute for memory-manager evidence.
  public func pinFenceWord(memory: UnsafePointer<ObjectHeader>, offset: UInt64) -> FenceWordPin {
    let koid = unsafe memory.pointee.koid
    return withGpuFenceMemoryComposition { composition in
      gpuFenceWordPins.pin(koid: koid, offset: offset, memory: composition)
    }
  }

  /// Queue a fence-word pin for the memory worker's next drain. Release is
  /// deliberately only the lock-free token transition; the memory manager is
  /// not touched in the arbitrary destruction context that drops a fence.
  @_semantics("tarwin.context.any")
  public func unpinFenceWord(_ pin: UInt64) {
    gpuFenceWordPins.release(pin)
  }
}
