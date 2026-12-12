import Synchronization
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

/// The kernel's context for the job, process and thread-exit calls of one
/// thread (Tarwin §11): the task space, the calling process and thread, and
/// the machine under them. It conforms to the provider contexts, so
/// `JobControlCalls`, `ProcessControlCalls`, `ProcessCurrentCalls`,
/// `ProcessExitCalls`, `ThreadCurrentCalls` and `ThreadExitCalls` compose
/// over it directly.
@safe
public struct KernelTaskContext<M: CallMachine> {
  public let tasks: UnsafeMutablePointer<KernelTaskSpace>
  public let process: UnsafeMutablePointer<ProcessCallState>
  /// The calling thread's koid.
  public let thread: UInt64
  public let machine: M
  // The job slot `mintJob` took for the `Job.create` in progress, or -1.
  var minted = -1

  /// `tasks` and `process` are pinned kernel storage that outlives the call;
  /// `process` is the calling thread's, made by `tasks`.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    tasks: UnsafeMutablePointer<KernelTaskSpace>,
    process: UnsafeMutablePointer<ProcessCallState>, thread: UInt64, machine: M
  ) {
    unsafe self.tasks = tasks
    unsafe self.process = process
    self.thread = thread
    self.machine = machine
  }

  /// Run `body` on the calling process under its lock and the tree lock,
  /// then terminate it if the body left it exiting with no thread.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised.
  @_semantics("tarwin.context.any")
  func withCallerLocked<R>(_ body: (inout ProcessExecution, borrowing JobTree) -> R) -> R {
    unsafe process.pointee.lock.lock()
    unsafe tasks.pointee.treeLock.lock()
    let value = unsafe body(&process.pointee.execution, tasks.pointee.tree)
    unsafe tasks.pointee.treeLock.unlock()
    unsafe process.pointee.lock.unlock()
    return value
  }
}

extension KernelTaskContext {
  /// Copy user input through the calling machine's fault-recoverable
  /// accessor. Several provider boundaries use byte input; keeping the copy
  /// here ties every one to the same user range and architecture primitive.
  // Invariant: `destination` is the provider's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  @_semantics("tarwin.context.any")
  public mutating func readBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe copyBytesFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }
}

extension KernelTaskContext: CurrentProcessContext {
  public mutating func withCaller<R>(
    _ body: (inout ProcessExecution, borrowing JobTree) -> R
  ) -> R? {
    withCallerLocked(body)
  }
}

extension KernelTaskContext: CurrentThreadContext {
  public mutating func withCaller<R>(
    _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
  ) -> R? {
    let thread = self.thread
    return withCallerLocked { body(&$0, $1, thread) }
  }
}

extension KernelTaskContext: ExitingProcessContext {
  /// Each thread of the process, the caller included, is told to stop; the
  /// process terminates when the last of them has (Tarwin §11.5).
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised.
  public mutating func withExitingCaller(
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> Bool
  ) -> Bool? {
    let machine = self.machine
    let process = unsafe self.process
    let accepted = withCallerLocked {
      body(&$0, $1, { unsafe machine.stop(thread: $0, of: process) })
    }
    if accepted { unsafe tasks.pointee.settle(process, machine: machine) }
    return accepted
  }
}

extension KernelTaskContext: ThreadExitContext {
  public mutating func exitCurrentThread(code: Int64) { machine.exitCurrentThread(code: code) }
}

extension KernelTaskContext: ProcessControlContext {
  /// The named process may be the caller's or another: only its own lock is
  /// taken. A process the body suspended or resumed is kicked; one it left
  /// exiting with no thread terminates here.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. The target's state is reached from a header the grant
  // holds a reference to until the body and the settling have returned.
  public mutating func withProcess<R>(
    named name: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, (UInt64) -> Void) -> R
  ) -> ObjectLookup<R> {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let reader = unsafe process.pointee.reader
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: TarwinKind.process, need: need)
    }
    switch consume found {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      guard let target = unsafe tasks.pointee.process(of: grant.header) else {
        unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
        return .wrongType
      }
      unsafe target.pointee.lock.lock()
      unsafe tasks.pointee.treeLock.lock()
      let before = unsafe target.pointee.execution.phase
      let value = unsafe body(
        &target.pointee.execution, tasks.pointee.tree,
        { unsafe machine.stop(thread: $0, of: target) })
      let after = unsafe target.pointee.execution.phase
      if (before == .suspended) != (after == .suspended) { unsafe machine.kick(process: target) }
      unsafe tasks.pointee.treeLock.unlock()
      unsafe target.pointee.lock.unlock()
      unsafe tasks.pointee.settle(target, machine: machine)
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return .value(value)
    }
  }
}

extension KernelTaskContext: JobControlContext {
  public var additionalOccupiedJobMemory: UInt64 {
    UInt64(MemoryLayout<JobSlot>.stride + MemoryLayout<Int>.stride)
  }

  public var userRange: Range<UInt64> { machine.userRange }

  // Invariant: `destination` is the provider's kernel scratch; the user address
  // goes only to the machine's fault-recoverable accessors.
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe copyWordsFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }

  // Invariant: `tasks` is the pinned task space; the header is the fresh
  // slot's, alive until it is unminted or destroyed.
  public mutating func mintJob(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard minted == -1, let slot = unsafe tasks.pointee.mintJob(ownerJob: ownerJob) else {
      return nil
    }
    minted = slot
    return unsafe tasks.pointee.jobHeader(slot)
  }

  // Invariant: `tasks` is the pinned task space; the header is only located.
  public mutating func unmint(_ header: UnsafePointer<ObjectHeader>) {
    guard let slot = unsafe tasks.pointee.jobSlot(of: header), slot == minted else { return }
    minted = -1
    unsafe tasks.pointee.unmintJob(slot)
  }

  /// Original job-control access remains available to contexts and callers
  /// whose operations have no realtime-accounting write; the provider's
  /// registration and policy operations use the serializing overload below.
  public mutating func withJob<R>(
    named name: UInt64, need: UInt64,
    _ body: (JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void) -> R
  ) -> ObjectLookup<R> {
    withJobAndRealtimeSerialization(named: name, need: need) { key, tree, table, kick, _ in
      withoutActuallyEscaping(kick) { forwardingKick in
        body(key, &tree, &table, forwardingKick)
      }
    }
  }

  /// The caller's lock, then the tree lock, are held across `body`. What the
  /// body did to the tree is completed before they are released: a child it
  /// registered is recorded and keeps its parent, a kill publishes
  /// `TERMINATED` on the jobs it emptied for good, and a tightened policy is
  /// announced to the processes it narrows (Tarwin §11.1). This overload is
  /// the production implementation of the realtime serialization surface: the
  /// brackets it passes are the task space's leaf, not the empty compatibility
  /// brackets.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. The job is reached from a header the grant holds a
  // reference to until the body has returned.
  public mutating func withJobAndRealtimeSerialization<R>(
    named name: UInt64, need: UInt64,
    _ body: (
      JobKey, inout JobTree, inout HandleTable, (ProcessKey) -> Void,
      (lock: () -> Void, unlock: () -> Void)
    ) -> R
  ) -> ObjectLookup<R> {
    let machine = self.machine
    let tasks = unsafe self.tasks
    let space = unsafe tasks.pointee.space
    let reader = unsafe process.pointee.reader
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: TarwinKind.job, need: need)
    }
    switch consume found {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      guard let slot = unsafe tasks.pointee.jobSlot(of: grant.header) else {
        unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
        return .wrongType
      }
      let directory = unsafe tasks.pointee.directory
      unsafe process.pointee.lock.lock()
      unsafe tasks.pointee.treeLock.lock()
      guard let key = unsafe tasks.pointee.key(ofJob: slot) else {
        unsafe tasks.pointee.treeLock.unlock()
        unsafe process.pointee.lock.unlock()
        unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
        return .invalidHandle
      }
      let policy = unsafe tasks.pointee.tree.policy(key)
      let wasKilled = unsafe tasks.pointee.tree.killed(key)
      unsafe process.pointee.execution.applyHandlePolicy(tree: tasks.pointee.tree)
      let value = unsafe process.pointee.execution.withHandlesWriter { table in
        unsafe body(
          key, &tasks.pointee.tree, &table,
          { unsafe machine.kick(process: directory.state($0)) },
          (
            lock: { unsafe tasks.pointee.lockRealtimePolicySerialization() },
            unlock: { unsafe tasks.pointee.unlockRealtimePolicySerialization() }))
      }
      // The creator's reference to a child the body registered and named in
      // the table ends here; the handle and the tree's records keep it.
      var published = -1
      if minted != -1,
        let child = unsafe tasks.pointee.tree.key(ofKoid: tasks.pointee.jobHeader(minted).pointee.koid),
        unsafe tasks.pointee.registered(minted, at: child, under: slot)
      {
        published = minted
        minted = -1
      }
      if unsafe !wasKilled && tasks.pointee.tree.killed(key) {
        _ = unsafe tasks.pointee.tree.kill(
          key, terminationReady: { unsafe tasks.pointee.jobTerminated($0, machine: machine) })
      }
      if unsafe tasks.pointee.tree.policy(key) != policy {
        unsafe tasks.pointee.policyGeneration.wrappingAdd(1, ordering: .releasing)
      }
      unsafe tasks.pointee.treeLock.unlock()
      unsafe process.pointee.lock.unlock()
      if published != -1 {
        let header = unsafe tasks.pointee.jobHeader(published)
        if unsafe header.pointee.release() == .destroy {
          unsafe destroyObject(space, machine, header)
        }
      }
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return .value(value)
    }
  }
}
