import TarwinSync

/// The lock classes of the call kernel (Tarwin §15.1), 16 to 31 of the
/// image's class space. A process's lock is outermost and the pool gates
/// and the wait pins are leaves (decisions EX-134, EX-136). A debug image's
/// validator records the order as it happens and stops the kernel on the
/// first acquisition that contradicts it.
extension LockClass {
  /// `ProcessCallState.lock`: a process's handle table and execution state.
  public static var callProcess: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(16) }
  }
  /// `KernelTaskSpace.treeLock`.
  public static var callJobTree: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(17) }
  }
  /// `EventSlot.lock`.
  public static var callEventSlot: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(18) }
  }
  /// The job and process pools' gate and the task space's realtime-accounting
  /// leaf. The two locks are never nested; sharing the class keeps both in the
  /// same leaf position of the task lock order.
  public static var callTaskGate: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(19) }
  }
  /// The thread pool's gate.
  public static var callThreadGate: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(20) }
  }
  /// The event pool's gate.
  public static var callObjectGate: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(21) }
  }
  /// The wait pins' gate.
  public static var callWaitPins: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(22) }
  }
  /// `KernelExceptionSpace.lock`: exception lanes and exchanges. Class 23 is
  /// the wait donation graph's.
  public static var callExceptions: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(24) }
  }
  /// `KernelCrashReportSpace.lock`: bounded system crash-report slots.
  public static var callCrashReports: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(30) }
  }
  /// `ChannelCaptureSpace.leaseLock` and `ChannelOutputSpace.leaseLock`: a
  /// leaf held only to take or release one calling-context scratch or
  /// pin-window lease, never across the leased body.
  public static var callChannelCapture: LockClass {
    @_semantics("tarwin.context.any") get { LockClass(31) }
  }
}
