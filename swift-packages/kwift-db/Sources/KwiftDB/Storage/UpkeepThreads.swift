#if !os(WASI)
import Foundation
import Synchronization

/// The threads a store's own upkeep (``Store/startAutomaticUpkeep()``) runs
/// on, in place of Swift's cooperative pool.
///
/// A flush or compaction is synchronous file work, seconds of it for a large
/// level, and a cooperative thread is never preempted while a job runs: on a
/// one-core machine one compaction held the only cooperative thread and every
/// other task in the process, every store's writes included, waited behind
/// it. Here upkeep jobs (only the jobs: the store actor's turns stay where
/// they were, so no write waits for one of these threads) run on ordinary
/// threads the operating system time-slices, so a compaction
/// costs CPU in proportion and blocks nothing else.
///
/// Shared by every store in the process, flushes and compactions on threads
/// of their own (``flushes``, ``compactions``). A caller that wants upkeep on
/// threads of its own runs ``Store/maintain()`` under its own executor.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
final class UpkeepThreads: TaskExecutor, Sendable {
  /// The threads that write frozen memory tables out. Writes wait for these
  /// when upkeep falls behind (``Store/waitForFrozenRoom()``), so they never
  /// queue behind a compaction, of this store or another.
  static let flushes = UpkeepThreads(threads: max(2, ProcessInfo.processInfo.activeProcessorCount / 2), name: "kwiftdb-flush")

  /// The threads that compact: one per two cores, at least two, so one
  /// store's long compaction leaves another store a thread and compactions
  /// never take every core from the work they serve.
  static let compactions = UpkeepThreads(threads: max(2, ProcessInfo.processInfo.activeProcessorCount / 2), name: "kwiftdb-compact")

  /// Jobs waiting for a thread, oldest first.
  private let queue = Mutex(UpkeepJobQueue())
  /// Signalled once per job enqueued.
  private let available = DispatchSemaphore(value: 0)

  /// Starts `threads` threads that live as long as the process.
  init(threads: Int, name: String) {
    for index in 0..<max(threads, 1) {
      let thread = Thread { [self] in work() }
      thread.name = "\(name)-\(index)"
      thread.start()
    }
  }

  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    queue.withLock { $0.append(job) }
    available.signal()
  }

  private func work() {
    let executor = asUnownedTaskExecutor()
    while true {
      available.wait()
      guard let job = queue.withLock({ $0.popFirst() }) else { continue }
      job.runSynchronously(on: executor)
    }
  }
}

/// Jobs in arrival order: an array read from a moving head, compacted when
/// the consumed part dominates, so each push and pop is constant time.
private struct UpkeepJobQueue {
  private var jobs: [UnownedJob] = []
  private var head = 0

  mutating func append(_ job: UnownedJob) { jobs.append(job) }

  mutating func popFirst() -> UnownedJob? {
    guard head < jobs.count else { return nil }
    let job = jobs[head]
    head += 1
    if head >= 1_024, head * 2 >= jobs.count {
      jobs.removeFirst(head)
      head = 0
    }
    return job
  }
}
#endif
