import TarwinKernelCalls
import TarwinObject

/// What `Debug.break` asks of the rest of the kernel (LibTessera 20.2).
public protocol DebugBreakMachine: ExceptionMachine {
  /// The calling thread's user state as it entered the kernel for this
  /// call: the address of the instruction after the call, the architectural
  /// register snapshot and the frame-pointer backtrace, what a breakpoint
  /// instruction at that place would have reported (Tarwin §11.4 rule 2).
  /// The buffers are the thread's pinned exception storage and are valid
  /// for `body` only. Called by the thread itself with no lock held.
  func withCallerState(
    _ body: (
      _ address: UInt64, _ registers: UnsafeBufferPointer<UInt64>,
      _ backtrace: UnsafeBufferPointer<UInt64>
    ) -> Void)
}

extension KernelTaskContext: DebugCallContext where M: DebugBreakMachine {
  /// `Debug.isAttached`: on Tarwin a debugger is the handler of the calling
  /// thread's exception lane or of its process's (section 11.4 rule 1), the
  /// two lanes that see a breakpoint before anything outside the process
  /// does. A job's handler and the system crash handler are not debuggers
  /// of the process: they take what it could not handle.
  ///
  /// One load when no lane is bound in the kernel, else two hashed lookups;
  /// the cost does not grow with the lanes other processes hold.
  // Invariant: `tasks` and `process` are the pinned spaces the context was
  // built over.
  public func debuggerAttached() -> Bool {
    guard let exceptions = unsafe tasks.pointee.exceptions else { return false }
    return unsafe exceptions.pointee.isBound(.thread(threadKoid: thread))
      || exceptions.pointee.isBound(.process(processKoid: process.pointee.koid))
  }

  /// `Debug.break`: with a debugger attached, a breakpoint exception at the
  /// instruction after the call is offered to the thread's handler, then
  /// the process's, and the thread sleeps until one answers, exactly as for
  /// a breakpoint instruction. It goes no further: with no debugger, or
  /// when the debugger leaves the exception unhandled or detaches while the
  /// thread waits, the call does nothing, so it can never end a process
  /// that a breakpoint instruction would have crashed. A handler that
  /// answers "terminate" stops the thread at its return to user mode.
  // Invariant: The message borrows the buffers of `withCallerState` and is
  // gone before `body` returns.
  public mutating func breakIntoDebugger() {
    guard debuggerAttached() else { return }
    let machine = self.machine
    let thread = self.thread
    let process = unsafe self.process.pointee.koid
    var context = unsafe self
    unsafe machine.withCallerState { address, registers, backtrace in
      guard
        let message = unsafe ExceptionMessage(
          cause: .breakpoint, threadKoid: thread, processKoid: process,
          faultingAddress: address, registers: registers, backtrace: backtrace)
      else { return }
      _ = context.deliver(message, toOwnLanesOnly: true)
    }
  }
}
