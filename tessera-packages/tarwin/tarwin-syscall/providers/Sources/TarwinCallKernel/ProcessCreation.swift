import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

/// What the machine made for a process that is about to exist (Tarwin §11.2
/// step 1): its address space with the executable and its dependencies
/// loaded (§7.2) and the main thread's stack mapped, and the storage the
/// process's threads and handles live in.
public struct ProcessImage {
  /// The address space, as `createProcess` records it; `terminated(process:)`
  /// releases it with the process.
  public var map: UInt64
  /// Where the main thread starts: the image's entry, its stack and its
  /// thread control block.
  public var launch: ThreadLaunch
  /// The entitlements the executable's signed note declares.
  public var executableEntitlements: UInt64
  /// The handle-name salt, drawn from the kernel's entropy source (§9.3).
  public var salt: UInt8
  /// The address range of LibTessera's executable code in the process's
  /// address space, the one interval a system-call instruction may be
  /// issued from (Tarwin §10.1): the range the loader recorded for the
  /// image (`ImageLoadRegistration.systemCallRange`). Nil when the machine
  /// did not record one; the call layer stores it with the process, and the
  /// composition's trap entry passes it to `dispatchCall` as `libraryCode`,
  /// treating nil as an empty range, so a process with no recorded range
  /// has no system call at all.
  public var systemCallRange: Range<UInt64>?
  /// Pinned storage, `threads` initialized empty; the task space returns it
  /// through `takeReleased` once the process is gone.
  public var storage: ProcessStorage

  @_semantics("tarwin.context.any")
  public init(
    map: UInt64, launch: ThreadLaunch, executableEntitlements: UInt64, salt: UInt8,
    systemCallRange: Range<UInt64>? = nil,
    storage: ProcessStorage
  ) {
    self.map = map
    self.launch = launch
    self.executableEntitlements = executableEntitlements
    self.salt = salt
    self.systemCallRange = systemCallRange
    self.storage = storage
  }
}

public enum ProcessPreparation {
  case ready(ProcessImage)
  /// The options ask for something no image can have (a stack size the
  /// machine cannot map).
  case invalidArgument
  /// The node is not a loadable executable, or a dependency is missing.
  case notFound
  /// The image's signature or format was refused.
  case accessDenied
  case outOfMemory
}

/// The machine under process creation: memory management and the
/// architecture, which own the address space and what is set in it.
public protocol ProcessLaunchMachine: CallMachine {
  /// Make the address space of a new process and load `executable` and its
  /// dependencies into it (Tarwin §7.2); give the space fresh random
  /// pointer-authentication keys shared by its threads, its memory-tagging
  /// mode, `vscale`, shadow-stack configuration and system-call range
  /// (§11.2 steps 1 and 3), for a process of `identity`; and take the
  /// storage of its threads and handles. Nothing of it is reachable by user
  /// code yet. The caller holds a reference to `executable` for the call.
  func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation
  /// Undo `prepareProcess` for an image no process was made over: the
  /// address space and the storage go back.
  func discardProcess(_ image: ProcessImage)
}

extension KernelTaskContext: ProcessCreationContext where M: ProcessLaunchMachine {
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised; the lookup runs in the object space's read epoch.
  @_semantics("tarwin.context.any")
  private func pin(_ name: UInt64, kind: UInt32, need: UInt64) -> PinResult {
    let reader = unsafe process.pointee.reader
    return unsafe tasks.pointee.space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: kind, need: need)
    }
  }

  /// Nil when `name` is the registered `Launch` resource (Tarwin §9.4): the
  /// object's identity is the authority, so another resource, or any
  /// resource before the registry is bound, is `accessDenied`.
  @_semantics("tarwin.context.any")
  private func proveLaunch(_ name: UInt64) -> ProcessCreateOutcome? {
    switch proveResource(name, kind: .launch) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .proven: return nil
    }
  }

  // Invariant: `tasks` is the pinned task space; grants are dropped before
  // returning.
  public mutating func preflight(launch: UInt64, job: UInt64) -> ProcessCreateOutcome? {
    if let failure = proveLaunch(launch) { return failure }
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    switch pin(job, kind: TarwinKind.job, need: TarwinRights.manage) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return nil
    }
  }

  /// The order is: prove every handle; let the machine build the image;
  /// make the process and its suspended main thread; give the child its
  /// bootstrap channel; and only then, in one step under the caller's table
  /// lock, name the process in the caller's table and take the caller's
  /// bootstrap handle away. Until that step nothing of the caller changed,
  /// and a failure ends the child, which closes whatever it was given.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. Every header is read while its grant holds a reference;
  // the child's state is this call's alone until the caller's table names
  // it, and is kept by the kernel's reference to the process throughout.
  public mutating func createProcess(_ request: ProcessCreateRequest) -> ProcessCreateOutcome {
    if let failure = proveLaunch(request.launch) { return failure }
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { unsafe destroyObject(space, machine, $0) }

    switch pin(request.job, kind: TarwinKind.job, need: TarwinRights.manage) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let job):
      let outcome = unsafe create(request, in: job.header)
      unsafe job.drop(retire: retire)
      return outcome
    }
  }

  // Invariant: As `createProcess`; the caller holds a reference to `job`.
  private func create(
    _ request: ProcessCreateRequest, in job: UnsafePointer<ObjectHeader>
  ) -> ProcessCreateOutcome {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { unsafe destroyObject(space, machine, $0) }
    switch pin(request.bootstrap, kind: TarwinKind.channel, need: TarwinRights.transfer) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let channel):
      let header = unsafe channel.header
      let rights = channel.rights
      let outcome = unsafe create(request, in: job, bootstrap: header, rights: rights)
      unsafe channel.drop(retire: retire)
      return outcome
    }
  }

  // Invariant: As `createProcess`; the caller holds references to `job` and
  // `bootstrap`.
  private func create(
    _ request: ProcessCreateRequest, in job: UnsafePointer<ObjectHeader>,
    bootstrap: UnsafePointer<ObjectHeader>, rights: UInt64
  ) -> ProcessCreateOutcome {
    let machine = self.machine
    let tasks = unsafe self.tasks
    let caller = unsafe self.process
    let space = unsafe tasks.pointee.space
    let retire: (UnsafePointer<ObjectHeader>) -> Void = { unsafe destroyObject(space, machine, $0) }
    guard let threads = unsafe tasks.pointee.threads else { return .outOfMemory }

    let image: ProcessImage
    switch pin(
      request.executable, kind: TarwinKind.node, need: TarwinRights.read | TarwinRights.execute)
    {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let executable):
      let prepared = unsafe machine.prepareProcess(
        executable: executable.header, identity: request.identity, stackSize: request.stackSize)
      unsafe executable.drop(retire: retire)
      switch prepared {
      case .ready(let made): image = made
      case .invalidArgument: return .invalidArgument
      case .notFound: return .notFound
      case .accessDenied: return .accessDenied
      case .outOfMemory: return .outOfMemory
      }
    }

    let made = unsafe tasks.pointee.makeProcess(
      in: job, threads: image.storage.threads, cells: image.storage.cells, salt: image.salt,
      initialMap: image.map,
      executableEntitlements: image.executableEntitlements & request.entitlements,
      machine: machine)
    guard let child = unsafe made.process else {
      machine.discardProcess(image)
      return unsafe made.exhausted ? .outOfMemory : .quotaExceeded
    }
    // From here the address space and the storage are the process's: ending
    // it releases them (`terminated(process:)`, `takeReleased`).
    let failed: (ProcessCreateOutcome) -> ProcessCreateOutcome = { outcome in
      unsafe tasks.pointee.terminate(child, cause: TaskExit(.killed, code: 0), machine: machine)
      return outcome
    }

    // The main thread, admitted and not started.
    let slot: Int
    switch unsafe threads.pointee.mint(for: child) {
    case .minted(let minted): slot = minted
    case .ownerTerminated: return failed(.badState)
    case .unavailable: return failed(.outOfMemory)
    }
    let thread = unsafe threads.pointee.header(slot)
    let record = unsafe threads.pointee.record(slot)
    unsafe record.pointee.armLaunch(image.launch)
    let prepared = unsafe machine.prepareThread(thread, launch: image.launch, of: child)
    guard prepared == .ready else {
      unsafe threads.pointee.unmint(slot)
      return failed(prepared == .invalidArgument ? .invalidArgument : .outOfMemory)
    }
    let main = unsafe thread.pointee.koid

    unsafe child.pointee.lock.lock()
    unsafe tasks.pointee.treeLock.lock()
    unsafe child.pointee.identity = request.identity
    if let range = image.systemCallRange {
      unsafe child.pointee.recordSystemCallRange(range)
    }
    var admitted: ProcessCreateOutcome? = nil
    var qos: UInt8 = 2
    if let policy = unsafe tasks.pointee.tree.policy(child.pointee.execution.job),
      qos > policy.maxQos
    {
      qos = policy.maxQos
    }
    switch unsafe child.pointee.execution.join(
      record, qos: qos, realtimeEntitled: false, tree: tasks.pointee.tree)
    {
    case .added: unsafe child.pointee.mainThread = main
    case .quota: admitted = .quotaExceeded
    case .noSpace: admitted = .outOfMemory
    case .invalid, .denied: admitted = .badState
    }
    // The bootstrap channel is the process's initial handle, and its only
    // one (Tarwin §11.2 step 1).
    if admitted == nil {
      unsafe child.pointee.execution.applyHandlePolicy(tree: tasks.pointee.tree)
      let installed = unsafe child.pointee.execution.withHandlesWriter {
        unsafe $0.install(bootstrap, rights: rights)
      }
      if case .installed = installed {} else {
        _ = unsafe child.pointee.execution.cancelJoin(main, retire: { _ in })
        admitted = .quotaExceeded
      }
    }
    unsafe tasks.pointee.treeLock.unlock()
    unsafe child.pointee.lock.unlock()
    // The creator's reference to the thread ends: the process keeps a thread
    // it admitted, and nothing keeps one it did not.
    let release = {
      if unsafe thread.pointee.release() == .destroy { unsafe retire(thread) }
    }
    if let failure = admitted {
      unsafe machine.discardThread(main, of: child)
      release()
      return failed(failure)
    }

    // The commit: the caller's table gains the process and loses the
    // bootstrap handle together, or keeps what it had.
    let granted =
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage | TarwinRights.duplicate
      | TarwinRights.transfer
    let object = unsafe child.pointee.header
    let name = request.bootstrap
    unsafe caller.pointee.lock.lock()
    unsafe tasks.pointee.treeLock.lock()
    unsafe caller.pointee.execution.applyHandlePolicy(tree: tasks.pointee.tree)
    unsafe tasks.pointee.treeLock.unlock()
    let committed: ProcessCreateOutcome = unsafe caller.pointee.execution.withHandlesWriter {
      table in
      guard case .installed(let handle) = unsafe table.install(object, rights: granted) else {
        return .quotaExceeded
      }
      guard
        let moved = unsafe table.takeForKernel(
          name, object: bootstrap, need: TarwinRights.transfer)
      else {
        // The caller closed or replaced the name while the call ran.
        _ = unsafe table.close(handle, retire: { _ in })
        return .invalidHandle
      }
      // The child's table holds the channel now; this was the caller's.
      unsafe moved.drop(retire: { _ in })
      return unsafe .created(handle: handle, id: object.pointee.koid)
    }
    unsafe caller.pointee.lock.unlock()
    guard case .created = committed else {
      if unsafe tasks.pointee.cancelJoin(thread: main, of: child, machine: machine) {
        unsafe machine.discardThread(main, of: child)
      }
      release()
      return failed(committed)
    }
    release()
    return committed
  }

  /// Only a process the Launcher created and has not started runs here; the
  /// kernel's own processes and one already started are `badState`.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. The target's state is reached from a header the grant
  // holds a reference to until the call returns.
  public mutating func startProcess(named name: UInt64) -> ProcessStartOutcome {
    let machine = self.machine
    let tasks = unsafe self.tasks
    let space = unsafe tasks.pointee.space
    switch pin(name, kind: TarwinKind.process, need: TarwinRights.manage) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      var outcome = ProcessStartOutcome.wrongType
      if let target = unsafe tasks.pointee.process(of: grant.header) {
        unsafe target.pointee.lock.lock()
        unsafe tasks.pointee.treeLock.lock()
        let main = unsafe target.pointee.mainThread
        let started =
          unsafe main != 0 && target.pointee.execution.phase == .created
          && target.pointee.execution.start(main, tree: tasks.pointee.tree)
        unsafe tasks.pointee.treeLock.unlock()
        unsafe target.pointee.lock.unlock()
        if started { unsafe machine.started(thread: main, of: target) }
        outcome = started ? .started : .badState
      }
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return outcome
    }
  }
}
