import TarwinBlockQos
import TarwinCallKernel
import TarwinObject

extension BlockQosProcessThreading {
  /// Publish the I/O part of a job-tree standing. `ioRank` is already the
  /// process's job ceiling as narrowed by every ancestor and is on the same
  /// zero-to-deadline ABI scale as `BlockQosThreadReport`. A terminating gate
  /// unauthenticates new mediated client work immediately; a frozen process
  /// remains projected because freezing is CPU admission policy, not the end
  /// of the process generation, and any kernel work already inside the machine
  /// still needs its exact ceiling until teardown removal.
  ///
  /// `process` is the process object's KOID, not its transient job-tree member
  /// index. The caller serializes this publication with submissions through
  /// the same `BlockQosProcessThreading` owner.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func apply(standing: ProcessStanding, process: UInt64) -> Bool {
    apply(
      ioCeiling: standing.ioRank, process: process,
      terminating: standing.gate == .terminate)
  }

  /// Read the current standing of a live process from the kernel task space
  /// and publish its I/O ceiling. This is the consumer half of the lifecycle
  /// kick contract: the kick itself is only queued under the job-tree lock,
  /// while this read and projection update happen in the queued work outside
  /// that lock. False means the task space no longer has a standing for the
  /// process or the fixed projection refused admission. Exact teardown removal
  /// remains the lifecycle owner's explicit `remove(process:)`, so a detached
  /// process is never confused with a live one whose projection storage is
  /// full.
  // Invariant: `tasks` and `process` are the kernel's pinned task-space and
  // process state, alive for the whole call as the task-space API requires.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func applyStanding(
    of process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
  ) -> Bool {
    guard let standing = unsafe tasks.pointee.standing(of: process) else { return false }
    return apply(standing: standing, process: unsafe process.pointee.koid)
  }
}
