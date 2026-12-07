import TarwinObject
import TarwinSync

/// The crash evidence of one process terminated by an uncorrectable memory
/// error (Tarwin §18.5). The memory-error owner chooses one thread of the
/// process whose architectural state it can prove — normally the interrupted
/// consumer for the process that consumed the poison, or a stopped thread
/// whose saved user frame the scheduler owns for another process mapping the
/// page — and keeps the register and backtrace storage pinned for the call.
/// `retiredPage` is the system physical address of the page being retired;
/// it is carried in the report's faulting-address field because the error is
/// not a virtual-memory fault of the reported thread.
@safe
public struct MemoryErrorCrashEvidence {
  public let threadKoid: UInt64
  public let processKoid: UInt64
  public let retiredPage: UInt64
  public let registers: UnsafeBufferPointer<UInt64>
  public let backtrace: UnsafeBufferPointer<UInt64>

  /// Nil when the evidence cannot be the report of a live process: thread,
  /// process and page identities are never zero, and §20.2 requires a
  /// nonzero architectural register snapshot. An empty backtrace is valid
  /// only when the architecture proves there are no further frames, so this
  /// boundary accepts it and leaves that proof to the collector.
  // Invariant: the two buffers are stored, not read; the caller keeps them
  // pinned for as long as the evidence value exists.
  @_semantics("tarwin.context.any")
  public init?(
    threadKoid: UInt64, processKoid: UInt64, retiredPage: UInt64,
    registers: UnsafeBufferPointer<UInt64>, backtrace: UnsafeBufferPointer<UInt64>
  ) {
    guard threadKoid != 0, processKoid != 0, retiredPage != 0, !registers.isEmpty
    else { return nil }
    self.threadKoid = threadKoid
    self.processKoid = processKoid
    self.retiredPage = retiredPage
    unsafe self.registers = registers
    unsafe self.backtrace = backtrace
  }
}

/// What memory-error termination asks of the rest of the kernel. It refines
/// the exception machine because the process's reporter channel and the
/// system crash record are the same diagnostic owners used by an unhandled
/// exception, while their memory-error entries must remain distinguishable
/// from exception-caused entries.
public protocol MemoryErrorMachine: ExceptionMachine {
  /// Record the system crash report of `evidence` with cause MemoryError.
  /// Called exactly once for a process this operation terminated, after the
  /// process's own reporter was offered its copy and before the process lock
  /// is released for cleanup. It must not sleep, allocate or acquire a lock
  /// that can be held while a process lock is taken: this is an innermost
  /// bounded diagnostic write made while the victim's process lock excludes
  /// settlement.
  func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  )

  /// Write the process's MemoryError crash report to `reporter`. False means
  /// the channel could not take it (a closed peer or a full bounded queue);
  /// termination and system crash recording continue either way. Called with
  /// the victim's process lock held so a thread that is concurrently stopping
  /// cannot settle the process before the report exists. The implementation
  /// must therefore be bounded, must not sleep for the channel's reader and
  /// must only acquire locks ordered inside a process lock; the production
  /// channel transport satisfies this by using the channel pair's own lock
  /// and a kernel-private handle table rather than a process handle table.
  func sendMemoryErrorReport(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool
}

extension KernelTaskSpace {
  /// Terminate `process` for an uncorrectable memory error in `evidence`'s
  /// retired page (Tarwin §18.5, TW-027) and make its crash evidence exact.
  ///
  /// The operation first takes the process's registered reporter reference,
  /// then claims the process's once-only termination edge with the ordinary
  /// `Crashed` termination reason. Only the winning memory-error termination
  /// reports: a process already exiting for another cause produces neither a
  /// reporter write nor a crash record. After the edge is won, the victim's
  /// process lock remains held across the reporter write and system crash
  /// record. Settlement takes the same lock, so even a concurrently stopping
  /// last thread cannot publish termination or remove the reporter lane first;
  /// a full reporter channel cannot keep the process alive because the write
  /// is bounded and its failure is ignored. `LibTessera` has no
  /// MemoryError termination reason, so the process termination code remains
  /// the `Crashed` reason required by TW-027; the precise cause is carried by
  /// both crash reports.
  ///
  /// False means the evidence names another process or termination was
  /// already owned by another cause. The cost is one hashed reporter lookup,
  /// one bounded channel write, one crash record and the process termination
  /// edge; it never scans unrelated processes or lanes.
  // Invariant: `process` is one of the space's pinned process states, kept
  // by the caller's object reference. The reporter reference taken here is
  // released exactly once; object headers are followed only while the lane
  // reference or that taken reference keeps them live.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func terminateForMemoryError<M: MemoryErrorMachine>(
    _ process: UnsafeMutablePointer<ProcessCallState>,
    evidence: borrowing MemoryErrorCrashEvidence,
    machine: M
  ) -> Bool {
    guard unsafe evidence.processKoid == process.pointee.koid else { return false }
    let space = unsafe self.space
    var reporter: UnsafePointer<ObjectHeader>? = nil
    if let exceptions = unsafe self.exceptions {
      unsafe reporter = exceptions.pointee.reporter(ofProcess: evidence.processKoid)
    }

    unsafe process.pointee.lock.lock()
    treeLock.lock()
    let accepted = unsafe process.pointee.execution.requestExit(
      TaskExit(.crashed, code: 0), tree: tree,
      stop: { unsafe machine.stop(thread: $0, of: process) })
    treeLock.unlock()

    guard accepted else {
      unsafe process.pointee.lock.unlock()
      if let reporter = unsafe reporter {
        if unsafe reporter.pointee.release() == .destroy {
          unsafe destroyObject(space, machine, reporter)
        }
      }
      return false
    }

    // Keep the process lock across the two diagnostic writes. `threadStopped`
    // and cleanup need the same lock, so even a thread that received the stop
    // above and immediately finished cannot publish TERMINATED or drop the
    // reporter lane before the report and system record exist. The machine
    // contract makes both writes bounded inner-lock operations; the object
    // reference is still dropped only after the process lock is released.
    if let reporter = unsafe reporter {
      _ = unsafe machine.sendMemoryErrorReport(evidence, to: reporter)
    }
    unsafe machine.recordMemoryErrorCrash(evidence, of: process)
    unsafe process.pointee.lock.unlock()

    if let reporter = unsafe reporter {
      if unsafe reporter.pointee.release() == .destroy {
        unsafe destroyObject(space, machine, reporter)
      }
    }
    unsafe settle(process, machine: machine)
    return true
  }
}
