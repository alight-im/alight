import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// What the call context needs from the rest of the kernel: the
/// architecture's unprivileged accessors, the address space's view of a wait
/// word, the scheduler's side of sleeping, and the owners of the objects the
/// call layer does not implement itself. A value is made for one system call
/// of one thread and is cheap to copy; it holds no state of its own.
///
/// These are the interfaces Tarwin sections 10.3, 12 and 15.2 put between the
/// system-call layer and the address-space, scheduler and object packages, so
/// composing a kernel is supplying this one type.
public protocol CallMachine {
  associatedtype Copy: UserCopyPrimitive
  associatedtype Word: PinnedWaitWord

  /// The unprivileged load and store instructions (Tarwin §10.3).
  var copy: Copy { get }
  /// The addresses user mappings of the calling process may occupy.
  var userRange: Range<UInt64> { get }
  /// The CPU the call runs on, for the read epoch's per-CPU counters.
  @_semantics("tarwin.context.any") var cpuSlot: Int { get }
  /// The calling thread's slot in the wait tables.
  var threadSlot: Int { get }

  /// Pin the page under a wait word of the calling process and name it by
  /// physical page and offset (Tarwin §15.2), or nil when it is not readable.
  func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R?
  /// Run `body` with preemption and same-CPU interrupt re-entry disabled.
  func critical<R>(_ body: () -> R) -> R
  @_semantics("tarwin.context.any") func monotonic() -> UInt64
  /// The live thread a priority-inheritance word names, or zero.
  @_semantics("tarwin.context.any") func liveOwner32(encodedWord: UInt32) -> UInt64
  /// A thread's wait state changed: mark it blocked (arming its deadline),
  /// moved or ready, and apply priority donation. Runs under a wait table's
  /// bucket lock; it must not sleep, fault or re-enter the table.
  @_semantics("tarwin.context.any") func schedule(_ event: AddressChange, deadline: UInt64)
  /// Switch away from the calling thread until its ticket completes. When
  /// the ticket's deadline passes first, the timer completes it with
  /// `KernelObjectSpace.expire`. A thread `stop` has named does not sleep:
  /// before switching away, with the scheduler's lock held, a thread that is
  /// to stop has its own sleep ended with `KernelObjectSpace.interrupt`.
  func park(_ ticket: SleepTicket) -> WaitEnd

  /// The last reference to an object the call layer does not implement has
  /// gone: its owning package cancels its operations and retires its storage
  /// through the read epoch.
  @_semantics("tarwin.context.any") func destroy(_ header: UnsafePointer<ObjectHeader>)
  /// Produce one version of the info topic of `object`'s own type and copy
  /// it to the caller's buffer through the unprivileged accessors (Tarwin
  /// §9.5). The call layer has resolved the handle with `Inspect`, holds a
  /// reference for the whole call, and has checked that the topic is the
  /// object's type; the object's owning package knows the record. Jobs,
  /// processes and threads are the task space's:
  /// `KernelTaskSpace.objectInfo` answers them and leaves the rest.
  func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome
  /// The last closeable handle to such an object has gone. Only the koid is
  /// given: the storage may already be retired. It runs under the closing
  /// process's lock, also while a terminated process's table is drained, so
  /// the owning package only queues what it does about it.
  @_semantics("tarwin.context.any") func lastHandleClosed(koid: UInt64, kind: UInt32)
  /// A handle name of `process` stopped naming its object: cancel the
  /// asynchronous operations started through it (Tarwin §9.1).
  @_semantics("tarwin.context.any") func invalidated(process: UInt64, name: UInt64)
  /// An object's signal word changed and its synchronous waiters have been
  /// woken: deliver its asynchronous observers in arming order (Tarwin
  /// §9.6). May run under an event's lock; it must not drop the last
  /// reference to an event.
  @_semantics("tarwin.context.any") func signalsChanged(_ object: UnsafePointer<ObjectHeader>)

  /// The standing of `process` changed (its job was killed, frozen, thawed
  /// or given a narrower policy, or it was suspended or resumed): make each
  /// of its threads take `KernelTaskSpace.gate` again before it next runs
  /// user code, interrupting the running ones and waking the held ones, and
  /// read `KernelTaskSpace.standing(of:)` for what the memory package, the
  /// scheduler and the request queues hold about the process: frozen or not,
  /// jetsam band, CPU share, QoS and I/O ceilings, footprint limit (Tarwin
  /// §11.1). May run under the job-tree lock; it only queues that work and
  /// takes none of the call layer's locks, so the standing is read by the
  /// queued work, not here.
  @_semantics("tarwin.context.any") func kick(process: UnsafeMutablePointer<ProcessCallState>)
  /// `thread` of `process` must not run user code again: take it off its CPU
  /// and, once nothing uses its stacks, call `KernelTaskSpace.threadStopped`
  /// (Tarwin §11.5). Runs under the process's lock and the job-tree lock; it
  /// only queues that work. A thread killed and then caught by its process's
  /// exit is named twice: the second request changes nothing. A thread
  /// asleep in a wait table would never reach its return to user mode: the
  /// queued work marks it under the scheduler's lock and then calls
  /// `KernelObjectSpace.interrupt` with its wait slot, and `park` reads the
  /// mark, so one of the two always ends the sleep.
  @_semantics("tarwin.context.any")
  func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>)
  /// The calling thread asked to exit with `code`: it does not return to user
  /// mode, and once nothing uses its stacks the switch path calls
  /// `KernelTaskSpace.threadStopped` with that code (Tarwin §11.3).
  func exitCurrentThread(code: Int64)
  /// `process` is at its memory-release cleanup edge: every thread has
  /// stopped and every handle is closed, while its object has not yet
  /// signalled `TERMINATED` and job accounting has not yet moved (Tarwin
  /// §11.5). The address space named by its `initialMap` is released here,
  /// once, before that terminal publication; the memory package queues the
  /// teardown, this must not sleep. The edge is total: cleanup has no later
  /// owner that can retry a refused release. It runs outside the process and
  /// job-tree locks, so a composition may settle object references and port
  /// reservations through the ordinary kernel interfaces.
  @_semantics("tarwin.context.any")
  func terminated(process: UnsafeMutablePointer<ProcessCallState>)

  /// `Thread.create` (Tarwin §11.3): prove that the stack of `launch` is a
  /// writable mapping of `process` with an inaccessible guard of at least
  /// `ThreadLaunch.minimumGuardBytes` below it and that its thread control
  /// block is 64 bytes of readable and writable user data. The call provider
  /// has already proved alignment, user-range containment and disjointness;
  /// this memory proof owns access permissions and the possibility of a
  /// larger real guard. Then give the thread its user shadow stack
  /// (`launch.shadowBytes`, with guard pages), its kernel stack and its
  /// first machine context, with the thread pointer set to the block. The
  /// thread is known to nothing else yet and is not runnable. No lock of the
  /// call layer is held; this may sleep. Whatever it made for a thread it
  /// refuses is released before it returns.
  func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation
  /// A prepared thread was not admitted to its process: release what
  /// `prepareThread` made for it. No lock of the call layer is held.
  func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>)
  /// `Thread.start` made `thread` runnable: the scheduler enqueues it, and
  /// it takes `KernelTaskSpace.gate` before its first instruction. Runs
  /// under the process's lock and the job-tree lock; it only queues.
  @_semantics("tarwin.context.any")
  func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>)
  /// Run `thread` under `policy` from now on (Tarwin §12.1, §12.3). The call
  /// layer has checked the job's QoS ceiling and the realtime entitlement;
  /// the scheduler admits a deadline reservation or refuses it, and refuses
  /// the realtime class for a thread that holds no reservation, with
  /// `unsupported`. Reservation accounting is not pre-charged here: the
  /// scheduler platform's admission and replacement hooks resolve `thread`
  /// through `KernelTaskSpace.realtimeTerms(forThread:)` or
  /// `transactRealtimeReservation(forThread:)` under the scheduler lock, so
  /// validation, scheduler mutation and job commit are one atomic edge.
  /// This runs under the process's lock and the job-tree lock: it takes only
  /// the scheduler's own locks and the realtime-accounting leaf beneath them,
  /// and does not sleep.
  @_semantics("tarwin.context.any")
  func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult
}

/// What `Thread.yield`, `Thread.sleep`, `Thread.tlsBase` and
/// `Thread.setTlsBase` need beyond `CallMachine`: the scheduler's yield and
/// the calling thread's saved thread-pointer register. `KernelTaskContext`
/// conforms to `ThreadControlContext` over a machine that has them.
public protocol ThreadControlMachine: CallMachine {
  /// Let the other runnable threads of the calling thread's class run
  /// before it runs again (Tarwin §12); returns at once when there is none.
  func yield()
  /// The thread-pointer register the calling thread returns to user mode
  /// with (`TPIDR_EL0`, the FS base, `tp`): set to the thread control block
  /// at creation and preserved per thread (Tarwin §11.3 rule 4).
  var threadPointer: UInt64 { get }
  /// Replace it, in the saved frame and for every later switch to the
  /// thread. The value is the program's own and is not interpreted; an
  /// address the register cannot hold never reaches this (the call layer
  /// refuses one outside `userRange`).
  func setThreadPointer(_ value: UInt64)
}
