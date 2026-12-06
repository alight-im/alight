import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls

/// A `LaunchCallMachine` whose process-termination edge also settles the
/// terminating process's unanswered launches.
///
/// `KernelTaskSpace` cannot know about the launch package: the dependency is
/// the other way around. Composition therefore wraps the kernel machine in
/// this adapter and uses the wrapper as the machine of the task and launch
/// contexts:
///
///     let machine = LaunchTerminationMachine(
///       base: machine, space: objects, tasks: tasks, launches: launches)
///
/// Every other operation is the base machine's operation, unchanged. When
/// the task space reports that a process has terminated, the wrapper first
/// runs the launch space's ownership-arbitrated cancellation walk. Queued
/// startup capabilities close, outstanding completions receive `Cancelled`
/// when the port can still take them, and the records' parent references go
/// back before the base machine releases the process's address space. A
/// request concurrently being delivered or answered remains owned by that
/// Launcher call and is finished there; a request cancellation owns can no
/// longer be claimed by id.
///
/// The value is as cheap as the base machine value: it adds three pinned
/// kernel-space pointers and holds no mutable state of its own.
@safe
public struct LaunchTerminationMachine<Base: LaunchCallMachine>: LaunchCallMachine {
  public typealias Copy = Base.Copy
  public typealias Word = Base.Word
  public typealias Ports = Base.Ports

  public let base: Base
  public let space: UnsafePointer<KernelObjectSpace>
  public let tasks: UnsafeMutablePointer<KernelTaskSpace>
  public let launches: UnsafeMutablePointer<KernelLaunchSpace>

  /// `space`, `tasks` and `launches` are pinned kernel storage that outlive
  /// every call made through the machine. `tasks` is the task space bound to
  /// `space`, and `launches` is the launch space used by the launch contexts
  /// composed over this same wrapper.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    base: Base, space: UnsafePointer<KernelObjectSpace>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>,
    launches: UnsafeMutablePointer<KernelLaunchSpace>
  ) {
    self.base = base
    unsafe self.space = space
    unsafe self.tasks = tasks
    unsafe self.launches = launches
  }

  public var copy: Copy { base.copy }
  public var userRange: Range<UInt64> { base.userRange }
  @_semantics("tarwin.context.any") public var cpuSlot: Int { base.cpuSlot }
  public var threadSlot: Int { base.threadSlot }

  public func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    base.withWaitWord(address, width: width, body)
  }

  public func critical<R>(_ body: () -> R) -> R { base.critical(body) }
  @_semantics("tarwin.context.any") public func monotonic() -> UInt64 { base.monotonic() }
  @_semantics("tarwin.context.any")
  public func liveOwner32(encodedWord: UInt32) -> UInt64 {
    base.liveOwner32(encodedWord: encodedWord)
  }

  @_semantics("tarwin.context.any")
  public func schedule(_ event: AddressChange, deadline: UInt64) {
    base.schedule(event, deadline: deadline)
  }

  public func park(_ ticket: SleepTicket) -> WaitEnd { base.park(ticket) }

  @_semantics("tarwin.context.any")
  // Invariant: `base` is the machine value this adapter wraps, stored at
  // construction; the arguments reach it unchanged, which is exactly the
  // contract its own implementation states.
  public func destroy(_ header: UnsafePointer<ObjectHeader>) { unsafe base.destroy(header) }

  public func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    // Invariant: As every forwarding method of this adapter: `base` is the
    // wrapped machine and the arguments reach it unchanged.
    unsafe base.objectInfo(object, version: version, address: address, bytesAvailable: bytesAvailable)
  }

  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64, kind: UInt32) {
    base.lastHandleClosed(koid: koid, kind: kind)
  }

  @_semantics("tarwin.context.any")
  public func invalidated(process: UInt64, name: UInt64) {
    base.invalidated(process: process, name: name)
  }

  @_semantics("tarwin.context.any")
  public func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.signalsChanged(object)
  }

  @_semantics("tarwin.context.any")
  public func kick(process: UnsafeMutablePointer<ProcessCallState>) {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.kick(process: process)
  }

  @_semantics("tarwin.context.any")
  public func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.stop(thread: thread, of: process)
  }

  public func exitCurrentThread(code: Int64) { base.exitCurrentThread(code: code) }

  /// Settle the process's unanswered launches before the base machine tears
  /// down what the process owned. `terminated` is called once, after handle
  /// draining and outside the process and job-tree locks, so the walk can
  /// retire object references and finish port reservations through the same
  /// kernel interfaces a system call uses. It still must not sleep.
  // Invariant: The launch context is made over this machine value itself, so
  // recursive destruction caused by a dropped capability sees the same
  // spaces but cannot re-enter cancellation: only `terminated` starts it,
  // and the task space makes this edge exactly once.
  @_semantics("tarwin.context.any")
  public func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
    var launch = unsafe KernelLaunchContext(
      calls: KernelCallContext(space: space, process: process, machine: self),
      tasks: tasks, launches: launches)
    _ = unsafe launch.cancelLaunches(of: process)
    unsafe base.terminated(process: process)
  }

  public func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.prepareThread(thread, launch: launch, of: process)
  }

  public func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.discardThread(thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.started(thread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.apply(policy, toThread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func ports() -> Ports { base.ports() }

  public func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    // Invariant: As every forwarding method of this adapter.
    unsafe base.permitsLaunch(of: process)
  }

  public func launchRequested() { base.launchRequested() }
}
