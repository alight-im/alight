import TarwinObject
import TarwinSync

/// What exception delivery asks of the rest of the kernel (Tarwin §11.4):
/// the channel package, which writes the message, and the crash reporter.
public protocol ExceptionMachine: CallMachine {
  /// Write `message` into the handler object of `lane` as an exception
  /// message that carries `exchange`, the identifier the handler answers
  /// with. False when the handler cannot take it (its peer is closed, its
  /// queue is full): the exception then goes on to the next lane. Called by
  /// the faulting thread with no lock held; it must not sleep for the
  /// handler. The handler is kept by the caller's reference for the call.
  func offerException(
    _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool

  /// Nothing handled `message`: the crash handler records its report
  /// (Tarwin §11.4 rule 3, §28.4). This one-argument requirement remains for
  /// source compatibility with existing machine implementations; kernel code
  /// invokes the process-state overload below, whose default implementation
  /// delegates here.
  func recordCrash(_ message: borrowing ExceptionMessage)

  /// Nothing handled `message`: the crash handler records its report using
  /// the crashing process's exact pinned state. `process` supplies the signing
  /// identity recorded at creation; implementations that can use it must not
  /// guess the identity from mutable user-controlled evidence.
  func recordCrash(
    _ message: borrowing ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  )

  /// Nothing handled `message` and its process registered `reporter` with
  /// `Crash.setReporter` (LibTessera 20.2): write the process's crash report
  /// into that channel. Called once per unhandled exception, by the faulting
  /// thread with no lock held, before `recordCrash` and before the process
  /// is told to terminate; it must not sleep for the channel's reader. False
  /// when the channel cannot take it (its peer is closed, its queue is
  /// full); the crash is recorded and the process ends either way. The
  /// reporter is kept by the caller's reference for the call.
  func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool
}


extension ExceptionMachine {
  /// Compatibility default for machine implementations written before crash
  /// recording took exact process state. Production machines that implement
  /// `KernelCrashReportMachine` use the overload itself, so this delegation is
  /// only the legacy path.
  @_semantics("tarwin.context.any")
  public func recordCrash(
    _ message: borrowing ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    recordCrash(message)
  }
}

extension KernelTaskContext where M: ExceptionMachine {
  /// The calling thread took a synchronous fault (Tarwin §11.4). Its message
  /// is offered to the thread's handler, then the process's, then each
  /// ancestor job's, nearest first, then the system crash handler's, and the
  /// thread sleeps on each offer until that handler answers. The first
  /// answer that resumes or terminates the thread ends the route; a lane
  /// with no handler, a handler that cannot take the message, one that
  /// answers "unhandled" and one that goes away pass it on. At the end of
  /// the route the process's crash reporter, when it registered one, is
  /// written its report, the crash is recorded and the process terminates.
  ///
  /// The thread stays admitted to its process throughout. When it is told to
  /// stop while it waits (`Thread.kill`, its process exiting, its job
  /// killed), delivery ends with `threadTerminated` for the lane it waited
  /// on: the thread stops at its return to user mode like any other.
  ///
  /// The cost is the route: one step per lane, each a hashed lookup, plus
  /// the depth of the process's job.
  // Invariant: `tasks` and `process` are the pinned spaces the context was
  // built over; a handler is followed only while the reference taken for it
  // is held.
  public mutating func raise(_ message: borrowing ExceptionMessage) -> ExceptionDeliveryOutcome {
    if let ended = deliver(message, toOwnLanesOnly: false) { return ended }
    let machine = self.machine
    let tasks = unsafe self.tasks
    let process = unsafe self.process
    // The process's own reporter first: the system writes the report, the
    // crashing process runs nothing more (LibTessera 20.2).
    if let exceptions = unsafe tasks.pointee.exceptions,
      let reporter = unsafe exceptions.pointee.reporter(ofProcess: process.pointee.koid)
    {
      _ = unsafe machine.sendCrashReport(message, to: reporter)
      if unsafe reporter.pointee.release() == .destroy {
        unsafe destroyObject(exceptions.pointee.space, machine, reporter)
      }
    }
    unsafe machine.recordCrash(message, of: process)
    unsafe tasks.pointee.terminate(
      process, cause: TaskExit(.crashed, code: Int64(message.tirRuntimeCode ?? 0)),
      machine: machine)
    return .processTerminatedUnhandled
  }

  /// Offer `message` along the calling thread's route and sleep on each
  /// offer. Nil when no lane ended it. With `toOwnLanesOnly` the route stops
  /// after the thread's and the process's lanes: the job lanes and the
  /// system crash handler are not asked.
  // Invariant: As `raise`.
  mutating func deliver(
    _ message: borrowing ExceptionMessage, toOwnLanesOnly: Bool
  ) -> ExceptionDeliveryOutcome? {
    let machine = self.machine
    let tasks = unsafe self.tasks
    let process = unsafe self.process
    let thread = self.thread
    let slot = machine.threadSlot
    if let exceptions = unsafe tasks.pointee.exceptions {
      let space = unsafe exceptions.pointee.space
      var cursor = unsafe ExceptionRouteCursor(
        process: process.pointee.member, threadKoid: thread, processKoid: process.pointee.koid)
      while true {
        unsafe tasks.pointee.treeLock.lock()
        let step = unsafe cursor.next(tree: tasks.pointee.tree)
        unsafe tasks.pointee.treeLock.unlock()
        guard let lane = step else { break }
        if toOwnLanesOnly {
          switch lane {
          case .thread, .process: break
          case .job, .systemCrashHandler: return nil
          }
        }
        guard let handler = unsafe exceptions.pointee.handler(for: lane) else { continue }
        let opened = unsafe exceptions.pointee.open(
          slot: slot, thread: thread, handler: handler.pointee.koid)
        let offered =
          if let opened {
            unsafe machine.offerException(message, exchange: opened, lane: lane, to: handler)
          } else { false }
        if unsafe handler.pointee.release() == .destroy {
          unsafe destroyObject(space, machine, handler)
        }
        guard opened != nil else { continue }
        if offered { _ = unsafe exceptions.pointee.await(slot: slot, machine: machine) }
        let ended = unsafe exceptions.pointee.close(slot: slot)
        guard offered else { continue }
        switch ended {
        case .resume: return .resumed(lane)
        case .terminate:
          unsafe process.pointee.lock.lock()
          let told = unsafe process.pointee.execution.requestStop(thread)
          unsafe process.pointee.lock.unlock()
          if told { unsafe machine.stop(thread: thread, of: process) }
          return .threadTerminated(lane)
        case .stopping: return .threadTerminated(lane)
        case .unhandled, .pending, .idle: continue
        }
      }
    }
    return nil
  }
}
