import TarwinSched

// Lazy SVE, SME and AMX first-use traps (section 12.10 rule 3). The
// architecture's trap handler calls these operations with the unit its
// exception decoded and the architectural thread whose user instruction
// trapped. They take the scheduler lock through `enter`, as every thread
// operation does: a reschedule already sent to this processor is taken
// first, so the machine never enables a unit for a thread its run queue no
// longer has running.
extension KernelScheduler {
  /// Handle the first-use trap of `unit` by `thread` on the caller's
  /// processor. The run queue and machine together decide the result:
  /// `.enabled` only after the machine enabled the unit and the thread's
  /// permanent switch mask gained it, `.alreadyEnabled` when the mask
  /// already had it, `.refused` when the machine cannot give it, and
  /// `.notRunning` when the thread is not the one this processor is running
  /// (or a kernel floating-point bracket is open). A `.notRunning` or
  /// `.refused` trap leaves the mask unchanged, so the instruction traps
  /// again or the architecture can raise the synchronous failure it uses
  /// for an unavailable unit.
  // Invariant: The storage and processor indices are as Threads.swift's
  // header states. `enter` and `leave` bracket every use of the run queue;
  // the machine hook runs under the same lock, on the trap's processor.
  @_semantics("tarwin.context.any")
  public func extendedVectorFirstUse(
    _ unit: ExtendedVectorUnit, thread: UInt64
  ) -> SchedulerExtendedVectorTrap {
    let mask = enter()
    let cpu = Platform.currentCPU()
    let answer = unsafe heart(cpu).pointee.extendedVectorFirstUse(
      unit, thread: thread, now: monotonic())
    leave(mask)
    return answer
  }
}
