#if !os(WASI)
import Dispatch

/// The serial executor a ``Store`` runs on, in place of Swift's cooperative
/// pool.
///
/// The store's turns do synchronous file work: a write's log `fsync`, a
/// memory table's rotation, a flush when no upkeep runs. A cooperative
/// thread is never preempted while a job runs, so a slow `fsync` on one held
/// a thread every task in the process needed; with every core's thread
/// busy that way, unrelated tasks waited seconds to run at all. Here each
/// store's turns run in order on a dispatch queue, whose threads the system
/// adds when one blocks and time-slices with the rest, so a store's file
/// work costs its own callers time and nobody else's.
///
/// A caller's task executor preference does not move the store's turns: the
/// store's own executor runs them wherever the caller runs.
final class StoreExecutor: SerialExecutor, Sendable {
  private let queue = DispatchQueue(label: "kwiftdb.store", qos: .userInitiated)

  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    let executor = asUnownedSerialExecutor()
    queue.async { job.runSynchronously(on: executor) }
  }
}
#endif
