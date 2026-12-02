import Synchronization

public enum ExitReason: UInt32, Sendable { case exited, killed, crashed, jobKilled, outOfMemory }
public struct TaskExit: Equatable, Sendable {
  public let reason: ExitReason
  public let code: Int64
  public init(_ reason: ExitReason, code: Int64) {
    self.reason = reason
    self.code = code
  }
}
public enum ThreadPhase: UInt32 { case created, runnable, blocked, terminated }
public enum ThreadGate: Equatable { case dispatch, hold, stop }

public struct ThreadLaunch: Equatable, Sendable {
  /// User instruction pointer of the first frame. The composition validates
  /// that it is executable user code before installing it in a machine context.
  public let entry: UInt64
  public let argument: UInt64
  /// Inclusive low address and byte size of the user stack mapping. The first
  /// user stack pointer is derived by the architecture layer from the top;
  /// Tarwin never treats the low base as the initial sp.
  public let stackBase: UInt64
  public let stackSize: UInt64
  /// Architectural thread-pointer value, preserved per thread by the switch path.
  public let threadControlBlock: UInt64
  /// Required user shadow-stack payload before page rounding. Tarwin §11.3:
  /// one eighth of the user stack, rounded up to a byte, at least 16 KiB.
  public let shadowBytes: UInt64
  /// The mapping below stackBase must be an inaccessible guard of at least
  /// this many bytes. The memory layer proves this before creation is joined.
  public static let minimumGuardBytes: UInt64 = 64 * 1024
  public static let minimumShadowBytes: UInt64 = 16 * 1024

  public init?(
    entry: UInt64, argument: UInt64, stackBase: UInt64, stackSize: UInt64,
    threadControlBlock: UInt64
  ) {
    guard entry != 0, stackBase != 0, stackSize != 0, threadControlBlock != 0,
      stackBase <= UInt64.max - stackSize
    else { return nil }
    self.entry = entry
    self.argument = argument
    self.stackBase = stackBase
    self.stackSize = stackSize
    self.threadControlBlock = threadControlBlock
    let eighth = (stackSize - 1) / 8 + 1
    shadowBytes = max(Self.minimumShadowBytes, eighth)
  }
}

/// Store beside the thread object at a stable kernel address. The object
/// owns its header and this state for the entire lifetime of its handles.
public struct ThreadExecution: ~Copyable {
  public let process: ProcessKey
  public let header: UnsafePointer<ObjectHeader>
  public private(set) var phase: ThreadPhase = .created
  public private(set) var exitCode: Int64 = 0
  public private(set) var requestedQos: UInt8 = 0
  /// Suspended-entry state installed exactly once before Thread.start. The
  /// architecture context owns register encoding; this value is the object
  /// lifetime proof that a created thread has a complete entry, stack, TCB
  /// and shadow-stack reservation.
  public private(set) var launch: ThreadLaunch?
  fileprivate var selfName: UInt64 = 0
  fileprivate var attached = false
  // Intrusive koid treap links used while the thread is admitted to its
  // process. Mixed koids are heap priorities, so lookup/removal does not scan
  // unrelated thread capacity in the process slot table.
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  public init?(header: UnsafePointer<ObjectHeader>, process: ProcessKey, job: JobKey) {
    guard header.pointee.kind == TarwinKind.thread, header.pointee.ownerJob == job.id else {
      return nil
    }
    self.header = header
    self.process = process
  }

  /// Serialize this thread's Object.info Thread record. The scheduler owns
  /// CPU time; the thread object owns identity, lifecycle state, requested
  /// QoS and the terminal code.
  public func writeInfo(
    version: UInt32, into output: UnsafeMutableRawBufferPointer, cpuTime: UInt64
  ) -> Bool {
    ObjectInfoWire.writeThreadV1(
      into: output, version: version, threadId: header.pointee.koid,
      processId: process.id, phase: phase, qos: requestedQos, exitCode: exitCode,
      cpuTime: cpuTime)
  }
  /// Bind creation parameters before admission can make the thread startable.
  /// The composition calls this after validating the user mapping, its guard,
  /// the TCB and the machine context allocation, all before publication.
  @discardableResult
  public mutating func armLaunch(_ launch: ThreadLaunch) -> Bool {
    guard phase == .created, self.launch == nil else { return false }
    self.launch = launch
    return true
  }

  fileprivate mutating func join(qos: UInt8) {
    attached = true
    requestedQos = qos
  }
  fileprivate mutating func set(_ state: ThreadPhase) { phase = state }
  fileprivate mutating func cancelJoin() { attached = false }
  fileprivate mutating func finish(_ code: Int64) {
    phase = .terminated
    exitCode = code
    attached = false
  }
}

public struct ThreadSlot {
  fileprivate var thread: UnsafeMutablePointer<ThreadExecution>?
  // Free-chain link while empty. This fixed word is the price of avoiding a
  // capacity scan on every admission; active slots do not use it.
  fileprivate var nextFree: Int32 = -1
  public init() { thread = nil }
}
public enum ThreadAdmission: Equatable { case added, invalid, denied, quota, noSpace }
public enum ProcessPhase: Equatable {
  case created, running, suspended, stopping, cleaning, terminated
}

/// Task lifecycle under the kernel task lock. Take the tree lock before the
/// task lock when an operation needs both. The caller keeps the process
/// record, header and slot array stable until completion. A joined thread
/// is independently pinned until the switch path acknowledges it has stopped.
public struct ProcessExecution: ~Copyable {
  public let member: ProcessKey
  public let job: JobKey
  /// Kernel-private identity of the pinned, unpublished initial address
  /// space. Never exported by Handle.info or confused with a local name.
  public let initialMap: UInt64?
  public let header: UnsafePointer<ObjectHeader>
  /// Entitlements decoded from the executable's signed note. Effective use is
  /// always intersected with the job ceiling; this value alone is not authority.
  public let executableEntitlements: UInt64
  private let slots: UnsafeMutableBufferPointer<ThreadSlot>
  // High half: free-chain head plus one. Low half: koid-index root plus one.
  // Interior publication keeps read-only lookups nonmutating; the process task
  // lock remains the ordering boundary for the slot records themselves.
  private let registry = Atomic<UInt64>(0)
  private var handles: HandleTable
  private var selfName: UInt64 = 0
  private var issuedArmKeys = false
  public private(set) var threadCount: UInt32 = 0
  public private(set) var exit: TaskExit?
  private var started = false, suspended = false, cleaning = false, finished = false
  public init?(
    header: UnsafePointer<ObjectHeader>, job: JobKey, tree: borrowing JobTree,
    slots: UnsafeMutableBufferPointer<ThreadSlot>, cells: UnsafeMutableBufferPointer<HandleCell>,
    salt: UInt8, initialMap: UInt64? = nil, executableEntitlements: UInt64 = 0
  ) {
    guard initialMap != 0, !slots.isEmpty, slots.count <= Int(Int32.max),
      let policy = tree.policy(job), cells.count > 0,
      cells.count <= Int(policy.handlesPerProcess)
    else { return nil }
    for i in slots.indices where slots[i].thread != nil { return nil }
    guard let member = tree.attach(header.pointee, to: job) else { return nil }
    guard let table = HandleTable(storage: cells, salt: salt) else {
      _ = tree.detach(member)
      return nil
    }
    for i in slots.indices {
      slots[i].nextFree = i + 1 == slots.count ? -1 : Int32(i + 1)
    }
    registry.store(Self.packed(freeHead: 0, indexRoot: -1), ordering: .releasing)
    handles = table
    self.header = header
    self.job = job
    self.member = member
    self.initialMap = initialMap
    self.executableEntitlements = executableEntitlements
    self.slots = slots
  }
  public var phase: ProcessPhase {
    if finished { return .terminated }
    if cleaning { return .cleaning }
    if exit != nil { return .stopping }
    if suspended { return .suspended }
    return started ? .running : .created
  }

  /// Serialize this process's Object.info Process record. Scheduler, memory
  /// and launcher state remain inputs; the object record supplies identity,
  /// lifecycle state, exact live thread/handle counts and terminal status.
  public func writeInfo(
    version: UInt32, into output: UnsafeMutableRawBufferPointer, appId: UInt64,
    isMain: Bool, startTime: UInt64, cpuTime: UInt64, residentBytes: UInt64,
    mappedBytes: UInt64
  ) -> Bool {
    let terminal = exit ?? TaskExit(.exited, code: 0)
    return ObjectInfoWire.writeProcessV1(
      into: output, version: version, processId: header.pointee.koid, jobId: job.id,
      appId: appId, phase: phase, isMain: isMain, exitCode: terminal.code,
      startTime: startTime, cpuTime: cpuTime, threadCount: threadCount,
      handleCount: UInt32(handles.count), residentBytes: residentBytes,
      mappedBytes: mappedBytes, terminationReason: terminal.reason)
  }

  /// Tarwin §9.5: a process may use only the entitlement bits present in both
  /// its signed executable note and every applicable job ceiling.
  public func effectiveEntitlements(tree: borrowing JobTree) -> UInt64? {
    guard let policy = tree.policy(job) else { return nil }
    return TarwinEntitlement.effective(
      executable: executableEntitlements,
      jobCeiling: TarwinEntitlement.jobCeiling(policy.entitlements, denials: policy.denials))
  }
  public func permitsEntitlement(_ required: UInt64, tree: borrowing JobTree) -> Bool {
    guard let effective = effectiveEntitlements(tree: tree) else { return false }
    return required != 0 && effective & required == required
  }
  private static func packed(freeHead: Int, indexRoot: Int) -> UInt64 {
    UInt64(UInt32(freeHead + 1)) << 32 | UInt64(UInt32(indexRoot + 1))
  }
  private static func unpackedHead(_ bits: UInt32) -> Int {
    bits == 0 ? -1 : Int(bits) - 1
  }
  private static func indexPriority(_ id: UInt64) -> UInt64 {
    var h = id &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }
  private func registryHeads() -> (free: Int, root: Int) {
    let packed = registry.load(ordering: .acquiring)
    return (
      Self.unpackedHead(UInt32(truncatingIfNeeded: packed >> 32)),
      Self.unpackedHead(UInt32(truncatingIfNeeded: packed))
    )
  }
  private func setRegistry(freeHead: Int, indexRoot: Int) {
    registry.store(Self.packed(freeHead: freeHead, indexRoot: indexRoot), ordering: .releasing)
  }
  private func setThreadIndexRoot(_ root: Int) {
    let heads = registryHeads()
    setRegistry(freeHead: heads.free, indexRoot: root)
  }
  private func takeFreeSlot() -> Int? {
    let heads = registryHeads()
    let slot = heads.free
    guard slot != -1 else { return nil }
    let next = Int(slots[slot].nextFree)
    slots[slot].nextFree = -1
    setRegistry(freeHead: next, indexRoot: heads.root)
    return slot
  }
  private func retireSlot(_ slot: Int) {
    let heads = registryHeads()
    slots[slot].nextFree = Int32(heads.free)
    setRegistry(freeHead: slot, indexRoot: heads.root)
  }

  private func threadRotateUp(_ slot: Int) {
    let node = slots[slot].thread!
    let parent = node.pointee.indexParent
    guard parent != -1, let parentNode = slots[parent].thread else {
      setThreadIndexRoot(slot)
      return
    }
    let grandparent = parentNode.pointee.indexParent
    if parentNode.pointee.indexLeft == slot {
      let middle = node.pointee.indexRight
      node.pointee.indexRight = parent
      parentNode.pointee.indexLeft = middle
      if middle != -1, let middleNode = slots[middle].thread {
        middleNode.pointee.indexParent = parent
      }
    } else {
      let middle = node.pointee.indexLeft
      node.pointee.indexLeft = parent
      parentNode.pointee.indexRight = middle
      if middle != -1, let middleNode = slots[middle].thread {
        middleNode.pointee.indexParent = parent
      }
    }
    parentNode.pointee.indexParent = slot
    node.pointee.indexParent = grandparent
    if grandparent == -1 {
      setThreadIndexRoot(slot)
    } else if let grandparentNode = slots[grandparent].thread {
      if grandparentNode.pointee.indexLeft == parent {
        grandparentNode.pointee.indexLeft = slot
      } else {
        grandparentNode.pointee.indexRight = slot
      }
    }
  }

  private func threadIndexInsert(_ slot: Int, id: UInt64) {
    let node = slots[slot].thread!
    node.pointee.indexLeft = -1
    node.pointee.indexRight = -1
    node.pointee.indexParent = -1
    node.pointee.indexPriority = Self.indexPriority(id)
    var parent = -1
    var cursor = registryHeads().root
    while cursor != -1, let current = slots[cursor].thread {
      parent = cursor
      cursor = id < current.pointee.header.pointee.koid
        ? current.pointee.indexLeft : current.pointee.indexRight
    }
    node.pointee.indexParent = parent
    if parent == -1 {
      setThreadIndexRoot(slot)
    } else if let parentNode = slots[parent].thread {
      if id < parentNode.pointee.header.pointee.koid {
        parentNode.pointee.indexLeft = slot
      } else {
        parentNode.pointee.indexRight = slot
      }
    }
    while node.pointee.indexParent != -1,
      let parentNode = slots[node.pointee.indexParent].thread,
      node.pointee.indexPriority > parentNode.pointee.indexPriority
    {
      threadRotateUp(slot)
    }
  }

  private func threadIndexRemove(_ slot: Int) {
    guard let node = slots[slot].thread else { return }
    while node.pointee.indexLeft != -1 || node.pointee.indexRight != -1 {
      let left = node.pointee.indexLeft
      let right = node.pointee.indexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1 {
        child = left
      } else {
        let leftPriority = slots[left].thread!.pointee.indexPriority
        let rightPriority = slots[right].thread!.pointee.indexPriority
        child = leftPriority >= rightPriority ? left : right
      }
      threadRotateUp(child)
    }
    let parent = node.pointee.indexParent
    if parent == -1 {
      setThreadIndexRoot(-1)
    } else if let parentNode = slots[parent].thread {
      if parentNode.pointee.indexLeft == slot {
        parentNode.pointee.indexLeft = -1
      } else {
        parentNode.pointee.indexRight = -1
      }
    }
    node.pointee.indexLeft = -1
    node.pointee.indexRight = -1
    node.pointee.indexParent = -1
    node.pointee.indexPriority = 0
  }

  private func threadWithSlot(_ id: UInt64) -> (Int, UnsafeMutablePointer<ThreadExecution>)? {
    var slot = registryHeads().root
    while slot != -1, let node = slots[slot].thread {
      let koid = node.pointee.header.pointee.koid
      if koid == id { return (slot, node) }
      slot = id < koid ? node.pointee.indexLeft : node.pointee.indexRight
    }
    return nil
  }
  private func thread(_ id: UInt64) -> UnsafeMutablePointer<ThreadExecution>? {
    threadWithSlot(id)?.1
  }
  /// Call under the process handle writer lock. At exit this gate closes to
  /// all writers; epoch-pinned readers may finish independently.
  public mutating func withHandles<R>(tree: borrowing JobTree, _ body: (inout HandleTable) -> R)
    -> R?
  {
    guard exit == nil, tree.returnGate(member) != .terminate, let policy = tree.policy(job) else {
      return nil
    }
    handles.tighten(to: policy.handlesPerProcess)
    return body(&handles)
  }
  /// Unconditional access for a composition that already authenticates the
  /// caller and holds the process handle writer lock. Cleanup and launch-time
  /// installation use this when the lifecycle gate itself would be circular.
  public mutating func withHandlesWriter<R>(_ body: (inout HandleTable) -> R) -> R {
    body(&handles)
  }
  public var handleReader: HandleReadView { handles.reader }
  /// Under tree and task locks, permit exactly one successful generation
  /// against the pinned initial root. Neither suspend nor teardown resets it.
  public mutating func issueArmKeys(
    root: UInt64, tree: borrowing JobTree, generate: () -> Bool
  ) -> Bool {
    guard !issuedArmKeys, phase == .created, initialMap == root, root != 0,
      tree.returnGate(member) == .run, generate()
    else { return false }
    issuedArmKeys = true
    return true
  }
  /// Requires the table writer lock.
  public func soleStartupHandle(_ name: UInt64, channel: UnsafePointer<ObjectHeader>) -> Bool {
    phase == .created && channel.pointee.kind == TarwinKind.channel
      && handles.soleHandle(name, matches: channel, rights: 1 << 2)
  }
  /// Process.current borrows a name, not a KOID. Hold the job, process and
  /// table writer locks just as for withHandles. Never reuse a closed name.
  public mutating func currentHandle(tree: borrowing JobTree) -> HandleMutation {
    guard exit == nil, tree.returnGate(member) != .terminate, let limits = tree.policy(job)
    else { return .invalidHandle }
    if handles.contains(selfName) { return .installed(selfName) }
    handles.tighten(to: limits.handlesPerProcess)
    let result = handles.installCloseableBorrowed(
      header, rights: TarwinRights.inspect | TarwinRights.setProperty)
    if case .installed(let name) = result { selfName = name }
    return result
  }
  /// Thread.current borrows one permanent cached name per attached thread.
  /// The caller supplies the scheduler's current thread identity and holds the
  /// same locks as currentHandle.
  public mutating func currentThreadHandle(_ id: UInt64, tree: borrowing JobTree) -> HandleMutation {
    guard exit == nil, tree.returnGate(member) != .terminate, let limits = tree.policy(job),
      let t = thread(id), t.pointee.attached, t.pointee.phase != .terminated
    else { return .invalidHandle }
    if handles.contains(t.pointee.selfName) { return .installed(t.pointee.selfName) }
    handles.tighten(to: limits.handlesPerProcess)
    let rights = TarwinRights.inspect | TarwinRights.setProperty | TarwinRights.manage
    let result = handles.installBorrowed(t.pointee.header, rights: rights)
    if case .installed(let name) = result { t.pointee.selfName = name }
    return result
  }

  /// Privilege/stack/TLS validation and private stack allocation must succeed
  /// before join. A successful join never makes the thread runnable on its own.
  public mutating func join(
    _ thread: UnsafeMutablePointer<ThreadExecution>, qos: UInt8,
    realtimeEntitled: Bool, tree: borrowing JobTree
  ) -> ThreadAdmission {
    guard exit == nil, tree.returnGate(member) != .terminate, let policy = tree.policy(job),
      thread.pointee.process == member, thread.pointee.header.pointee.ownerJob == job.id,
      !thread.pointee.attached, thread.pointee.phase == .created, qos <= 5
    else { return .invalid }
    guard qos <= policy.maxQos, qos != 5 || realtimeEntitled else { return .denied }
    guard threadCount < policy.threadsPerProcess else { return .quota }
    guard let free = takeFreeSlot() else { return .noSpace }
    let header = thread.pointee.header
    guard header.pointee.retainIfLive() else {
      retireSlot(free)
      return .invalid
    }
    slots[free].thread = thread
    threadIndexInsert(free, id: header.pointee.koid)
    thread.pointee.join(qos: qos)
    threadCount += 1
    return .added
  }
  /// Reverse admission of a thread that was never started. This is rollback,
  /// not termination: no TERMINATED signal is published and a failed first
  /// spawn cannot accidentally exit the process.
  @discardableResult
  public mutating func cancelJoin(
    _ id: UInt64, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard let (slot, t) = threadWithSlot(id), t.pointee.phase == .created else { return false }
    let h = t.pointee.header
    threadIndexRemove(slot)
    slots[slot].thread = nil
    retireSlot(slot)
    t.pointee.cancelJoin()
    threadCount -= 1
    if h.pointee.release() == .destroy { retire(h) }
    return true
  }

  public mutating func start(_ id: UInt64, tree: borrowing JobTree) -> Bool {
    guard exit == nil, tree.returnGate(member) != .terminate, let t = thread(id),
      t.pointee.phase == .created, t.pointee.launch != nil
    else { return false }
    t.pointee.set(.runnable)
    started = true
    return true
  }
  public mutating func setBlocked(_ blocked: Bool, id: UInt64) -> Bool {
    guard exit == nil, let t = thread(id), t.pointee.phase == (blocked ? .runnable : .blocked)
    else { return false }
    t.pointee.set(blocked ? .blocked : .runnable)
    return true
  }
  public mutating func setSuspended(_ flag: Bool) -> Bool {
    guard exit == nil else { return false }
    suspended = flag
    return true
  }
  /// Recheck on every runnable transition and immediately before user return;
  /// thaw/resume never erase an unrelated block or start a newly created thread.
  /// Read-only phase lookup for info production: the lane owns thread state
  /// truth, and Object.info must report it rather than a kernel-side proxy.
  public func threadPhase(_ id: UInt64) -> ThreadPhase? {
    thread(id)?.pointee.phase
  }

  /// Visit every admitted thread's koid in koid-index order. Iterative in-order
  /// treap traversal costs the live thread population, never the fixed slot
  /// capacity. Call under the process task lock; the visitor is nonmutating and
  /// must not sleep, fault, allocate or reenter this process registry.
  public func visitActiveThreads(_ visit: (UInt64) -> Void) {
    var slot = registryHeads().root
    guard slot != -1 else { return }
    while slot != -1, let node = slots[slot].thread, node.pointee.indexLeft != -1 {
      slot = node.pointee.indexLeft
    }
    while slot != -1 {
      guard let node = slots[slot].thread else { return }
      visit(node.pointee.header.pointee.koid)
      if node.pointee.indexRight != -1 {
        slot = node.pointee.indexRight
        while slot != -1, let down = slots[slot].thread, down.pointee.indexLeft != -1 {
          slot = down.pointee.indexLeft
        }
      } else {
        var child = slot
        slot = node.pointee.indexParent
        while slot != -1, let parent = slots[slot].thread,
          parent.pointee.indexRight == child
        {
          child = slot
          slot = parent.pointee.indexParent
        }
      }
    }
  }

  public func gate(_ id: UInt64, tree: borrowing JobTree) -> ThreadGate {
    guard exit == nil, let t = thread(id) else { return .stop }
    switch tree.returnGate(member) {
    case .terminate: return .stop
    case .frozen: return .hold
    case .run: return !suspended && t.pointee.phase == .runnable ? .dispatch : .hold
    }
  }
  public mutating func requestExit(
    _ cause: TaskExit, tree: borrowing JobTree, stop: (UInt64) -> Void
  ) -> Bool {
    guard exit == nil else { return false }
    exit = tree.returnGate(member) == .terminate ? TaskExit(.jobKilled, code: 0) : cause
    visitActiveThreads(stop)
    return true
  }
  /// Call after the outgoing CPU stopped using the thread's stacks. Hold
  /// the thread observer lock across publication and non-reentrant notify.
  public mutating func stopped(
    _ id: UInt64, code: Int64, tree: borrowing JobTree,
    notify: (UnsafePointer<ObjectHeader>) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard let (slot, t) = threadWithSlot(id) else { return false }
    let h = t.pointee.header
    t.pointee.finish(code)
    threadIndexRemove(slot)
    slots[slot].thread = nil
    retireSlot(slot)
    threadCount -= 1
    _ = h.pointee.updateSignals(clear: 0, set: TarwinSignal.terminated)
    notify(h)
    if h.pointee.release() == .destroy { retire(h) }
    if threadCount == 0 && exit == nil {
      exit =
        tree.returnGate(member) == .terminate
        ? TaskExit(.jobKilled, code: 0) : TaskExit(.exited, code: code)
    }
    return true
  }
  /// Hold the table writer lock. Callbacks enqueue cancellation/retirement
  /// without sleeping. One worker then waits for operations and read epochs
  /// outside locks before freeing table storage and releasing the address space.
  public mutating func beginCleanup(
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    lastHandle: (UInt64, UInt32) -> Void = { _, _ in }
  ) -> Bool {
    guard threadCount == 0, exit != nil, !cleaning, !finished else { return false }
    cleaning = true
    handles.drainDetailed(invalidate: invalidate, retire: retire, lastHandle: lastHandle)
    return true
  }
  /// Kernel cleanup composition entry: resolve final-close job identities
  /// through the live job index and apply kill-on-close while the drained
  /// object reference itself may already be retiring. The caller holds the
  /// same job-tree lock used for every other ProcessExecution tree operation.
  public mutating func beginCleanup(
    tree: borrowing JobTree,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    kick: (ProcessKey) -> Void,
    jobTerminated: (UInt64) -> Void = { _ in }
  ) -> Bool {
    beginCleanup(
      invalidate: invalidate, retire: retire,
      lastHandle: { koid, kind in
        guard kind == TarwinKind.job, let job = tree.key(ofKoid: koid) else { return }
        tree.lastHandleClosed(job, kick: kick, terminationReady: jobTerminated)
      })
  }
  /// As in stopped(), hold the process observer lock across this call.
  public mutating func finishCleanup(
    tree: borrowing JobTree, notify: (UnsafePointer<ObjectHeader>) -> Void,
    jobTerminated: (UInt64) -> Void = { _ in }
  ) -> Bool {
    guard cleaning, !finished, tree.detach(member, terminationReady: jobTerminated) else {
      return false
    }
    finished = true
    cleaning = false
    _ = header.pointee.updateSignals(clear: 0, set: TarwinSignal.terminated)
    notify(header)
    return true
  }
}
