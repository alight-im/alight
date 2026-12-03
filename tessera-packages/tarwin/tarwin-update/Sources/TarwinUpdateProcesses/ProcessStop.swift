// Tarwin §29.3 step 3, "the kernel stops every process": the soft-reboot
// sequence's process step over the kernel's job tree and its
// stop-at-user-return rule (§11.1, `Job.freeze`) (UP-044). Embedded-Swift
// compatible: nothing allocates and nothing is walked to stop.

import TarwinTaskCore
import TarwinUpdate

/// What a resume did.
public enum SoftRebootProcessResume: Equatable, Sendable {
  /// Processes run: every thread the stop held was released to the
  /// scheduler, or this value had stopped nothing.
  case running(released: Int)
  /// The scheduler did not take back `unreleased` threads; asking again
  /// releases them.
  case pending(released: Int, unreleased: Int)
  /// Processes were stopped before this value stopped them, by whoever
  /// froze the root job; they stay stopped until that is undone.
  case heldByAnother
}

/// The kernel's processes as soft reboot stops them: the root job is frozen,
/// so every thread of every job stops where it would next run user code and
/// a thread created meanwhile never reaches it.
///
/// The stop is one mark on the root job, whatever the number of jobs,
/// processes and threads. Threads in user space on another CPU are stopped
/// by that CPU's entry to the kernel, at the latest when it is parked, which
/// the sequence does next.
public struct SoftRebootJobStop: ~Copyable, SoftRebootProcesses {
  /// The kernel's job tree and thread stops, which outlive this value and
  /// are used only under the lock the kernel keeps them under.
  let jobs: UnsafeMutablePointer<JobTable>
  let threads: UnsafeMutablePointer<JobFreezeController>
  /// The job every other job is below.
  public let root: UInt64
  /// Whether this value froze the root job and has not thawed it.
  private var froze = false

  /// Nil when `root` is not a job of `jobs`.
  public init?(
    jobs: UnsafeMutablePointer<JobTable>, threads: UnsafeMutablePointer<JobFreezeController>,
    root: UInt64
  ) {
    guard jobs.pointee.contains(root) else { return nil }
    self.jobs = jobs
    self.threads = threads
    self.root = root
  }

  /// Whether no thread can run user code until a resume: the root job is
  /// frozen.
  public var stopped: Bool { jobs.pointee.isFrozen(root) }

  public mutating func stopProcesses() {
    guard !jobs.pointee.isFrozen(root) else { return }
    froze = threads.pointee.freeze(root, in: &jobs.pointee)
  }

  /// Let processes run again after a soft reboot that did not jump, so the
  /// system can shut down in order for the full reboot. `releaseStop` gives
  /// a stopped thread back to the scheduler and is false when it could not.
  public mutating func resumeProcesses(
    releaseStop: (UInt64) -> Bool
  ) -> SoftRebootProcessResume {
    guard froze else { return stopped ? .heldByAnother : .running(released: 0) }
    switch threads.pointee.thaw(root, in: &jobs.pointee, releaseStop: releaseStop) {
    case .complete(let released):
      froze = false
      return .running(released: released)
    case .pending(let released, let unreleased):
      return .pending(released: released, unreleased: unreleased)
    case nil:
      // The root job is gone, and every job with it.
      froze = false
      return .running(released: 0)
    }
  }
}
