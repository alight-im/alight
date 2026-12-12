import Synchronization

public enum ExitReason: UInt32, Sendable { case exited, killed, crashed, jobKilled, outOfMemory }
public struct TaskExit: Equatable, Sendable {
  public let reason: ExitReason
  public let code: Int64
  @_semantics("tarwin.context.any")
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

  @_semantics("tarwin.context.any")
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
@safe
public struct ThreadExecution: ~Copyable {
  public let process: ProcessKey
  /// The exact live-job identity admitted with the thread. Scheduler realtime
  /// accounting uses this immutable evidence rather than rediscovering job
  /// membership after the process may already be tearing the thread down.
  public let job: JobKey
  public let header: UnsafePointer<ObjectHeader>
  /// The object this value was created for.
  var object: ObjectHeader {
    // Invariant: The header is pinned and alive for as long as this value
    // exists (the initializer's contract), and all of its mutable state is
    // atomic.
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe header }
  }
  public private(set) var phase: ThreadPhase = .created
  public private(set) var exitCode: Int64 = 0
  public private(set) var requestedQos: UInt8 = 0
  /// Suspended-entry state installed exactly once before Thread.start. The
  /// architecture context owns register encoding; this value is the object
  /// lifetime proof that a created thread has a complete entry, stack, TCB
  /// and shadow-stack reservation.
  public private(set) var launch: ThreadLaunch?
  /// `Thread.kill` was accepted: the thread runs no user code again and
  /// stops at its next safe point (Tarwin §11.3).
  public private(set) var stopRequested = false
  fileprivate var selfName: UInt64 = 0
  fileprivate var attached = false
  // Intrusive koid treap links used while the thread is admitted to its
  // process. Mixed koids are heap priorities, so lookup/removal does not scan
  // unrelated thread capacity in the process slot table.
  fileprivate var indexLeft = -1
  fileprivate var indexRight = -1
  fileprivate var indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public init?(header: UnsafePointer<ObjectHeader>, process: ProcessKey, job: JobKey) {
    // The execution object cannot admit capabilities outside the thread
    // rights vocabulary: Transfer can never exist because threads do not
    // cross processes, and Read/Write/Signal have no thread operation. A
    // narrower ceiling is valid for a kernel-internal thread object; a
    // caller-created one uses `TarwinObjectRights.threadCreated` exactly.
    guard unsafe header.pointee.kind == TarwinKind.thread,
      unsafe header.pointee.ownerJob == job.id,
      unsafe header.pointee.maximumRights & ~TarwinObjectRights.threadCreated == 0
    else {
      return nil
    }
    unsafe self.header = header
    self.process = process
    self.job = job
  }

  /// Serialize this thread's Object.info Thread record. The scheduler owns
  /// CPU time; the thread object owns identity, lifecycle state, requested
  /// QoS and the terminal code.
  // Invariant: `output` is the caller's writable buffer, passed on unchanged;
  // the writer checks its size before storing.
  @_semantics("tarwin.context.any")
  public func writeInfo(
    version: UInt32, into output: UnsafeMutableRawBufferPointer, cpuTime: UInt64
  ) -> Bool {
    unsafe ObjectInfoWire.writeThreadV1(
      into: output, version: version, threadId: object.koid,
      processId: process.id, phase: phase, qos: requestedQos, exitCode: exitCode,
      cpuTime: cpuTime)
  }
  /// Bind creation parameters before admission can make the thread startable.
  /// The composition calls this after validating the user mapping, its guard,
  /// the TCB and the machine context allocation, all before publication.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func armLaunch(_ launch: ThreadLaunch) -> Bool {
    guard phase == .created, self.launch == nil else { return false }
    self.launch = launch
    return true
  }

  @_semantics("tarwin.context.any")
  fileprivate mutating func join(qos: UInt8) {
    attached = true
    requestedQos = qos
  }
  @_semantics("tarwin.context.any")
  fileprivate mutating func set(_ state: ThreadPhase) { phase = state }
  @_semantics("tarwin.context.any")
  fileprivate mutating func requestStop() { stopRequested = true }
  @_semantics("tarwin.context.any")
  fileprivate mutating func request(qos: UInt8) { requestedQos = qos }
  @_semantics("tarwin.context.any")
  fileprivate mutating func cancelJoin() { attached = false }
  @_semantics("tarwin.context.any")
  fileprivate mutating func finish(_ code: Int64) {
    phase = .terminated
    exitCode = code
    attached = false
  }
}

public struct ThreadSlot {
  fileprivate var thread: PinnedCell<ThreadExecution>?
  // Free-chain link while empty. This fixed word is the price of avoiding a
  // capacity scan on every admission; active slots do not use it.
  fileprivate var nextFree: Int32 = -1
  @_semantics("tarwin.context.any")
  public init() { thread = nil }
}
public enum ThreadAdmission: Equatable { case added, invalid, denied, quota, noSpace }
public enum ProcessPhase: Equatable {
  case created, running, suspended, stopping, cleaning, terminated
}

/// Task lifecycle under the kernel task lock. An operation that needs the
/// tree lock and the task lock takes them in the one order its composition
/// fixed for every such operation. The caller keeps the process
/// record, header and slot array stable until completion. A joined thread
/// is independently pinned until the switch path acknowledges it has stopped.
@safe
public struct ProcessExecution: ~Copyable {
  public let member: ProcessKey
  public let job: JobKey
  /// Kernel-private identity of the pinned, unpublished initial address
  /// space. Never exported by Handle.info or confused with a local name.
  public let initialMap: UInt64?
  public let header: UnsafePointer<ObjectHeader>
  /// The object this value was created for.
  var object: ObjectHeader {
    // Invariant: The header is pinned and alive for as long as this value
    // exists (the initializer's contract), and all of its mutable state is
    // atomic.
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe header }
  }
  /// Entitlements decoded from the executable's signed note. Effective use is
  /// always intersected with the job ceiling; this value alone is not authority.
  public let executableEntitlements: UInt64
  private let slots: PinnedSlab<ThreadSlot>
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
  private enum CleanupMemoryState: Equatable { case pending, releasing, committed }
  // §11.5 orders memory release after handle closing and before observer or
  // job-accounting publication. This is object cleanup state rather than
  // memory-manager state: the in-progress edge excludes every retry while a
  // composition drops its own locks around the memory owner, and once that
  // edge commits a retry can never issue a second release even if job
  // accounting later refuses and is resumed.
  private var cleanupMemoryState: CleanupMemoryState = .pending
  /// Nonmutating backing validation shared by the entropy-taking production
  /// edge and the explicit-salt low-level initializer. Running it before the
  /// entropy draw keeps malformed backing from consuming randomness for a
  /// process that can never exist; successful creation still performs the
  /// ordinary total validation in the designated initializer.
  // Invariant: `slots` and `cells` are only read here. The caller's backing
  // storage is already stable by the construction contract of the type.
  @_semantics("tarwin.context.any")
  private static func backingShapeValid(
    initialMap: UInt64?, job: JobKey, tree: borrowing JobTree,
    slots: UnsafeMutableBufferPointer<ThreadSlot>, cells: UnsafeMutableBufferPointer<HandleCell>
  ) -> Bool {
    guard initialMap != 0, !slots.isEmpty, slots.count <= Int(Int32.max),
      unsafe slots.baseAddress != nil,
      let policy = tree.policy(job), cells.count > 0,
      cells.count <= Int(policy.handlesPerProcess),
      cells.count <= Int(HandleLayout.maximumSlots),
      unsafe cells.baseAddress != nil
    else { return false }
    for i in slots.indices where unsafe slots[i].thread != nil { return false }
    return true
  }

  /// Construct the process with its handle-table salt drawn from the
  /// composition's cryptographic entropy source. This is the production
  /// process-creation edge of Tarwin §9.3 rule 1: passing a process counter or
  /// another predictable byte as `salt` bypasses the required namespace
  /// randomization, so new compositions use this entropy-taking form. Malformed
  /// process backing consumes no entropy; unavailable entropy fails the whole
  /// creation closed before a process or handle table exists rather than
  /// substituting predictable namespace bits. `registrationFootprint` is the
  /// composition's complete fixed task-registration memory for this process,
  /// in bytes; it is charged with the backing arrays as one immutable process
  /// footprint term. Object-layer harnesses that have no such registry use the
  /// zero default.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists.
  @_semantics("tarwin.context.any")
  public init?<Source: HandleSaltEntropySource>(
    header: UnsafePointer<ObjectHeader>, job: JobKey, tree: borrowing JobTree,
    slots: UnsafeMutableBufferPointer<ThreadSlot>, cells: UnsafeMutableBufferPointer<HandleCell>,
    entropy: inout Source, initialMap: UInt64? = nil, executableEntitlements: UInt64 = 0,
    registrationFootprint: UInt64 = 0
  ) {
    guard unsafe Self.backingShapeValid(
      initialMap: initialMap, job: job, tree: tree, slots: slots, cells: cells),
      let salt = HandleNamespaceRandomness.drawSalt(from: &entropy)
    else { return nil }
    unsafe self.init(
      header: header, job: job, tree: tree, slots: slots, cells: cells,
      salt: salt, initialMap: initialMap, executableEntitlements: executableEntitlements,
      registrationFootprint: registrationFootprint)
  }

  /// Low-level construction with an externally selected salt. This form is
  /// retained for deterministic object-layer tests and bring-up harnesses that
  /// must reproduce exact handle values; production process creation uses the
  /// entropy-taking initializer above. Callers must never pass a counter,
  /// process identifier or another predictable byte here as a substitute for
  /// Tarwin §9.3's random process namespace. `registrationFootprint` has the
  /// same complete fixed-registration meaning as in the production initializer.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    header: UnsafePointer<ObjectHeader>, job: JobKey, tree: borrowing JobTree,
    slots: UnsafeMutableBufferPointer<ThreadSlot>, cells: UnsafeMutableBufferPointer<HandleCell>,
    salt: UInt8, initialMap: UInt64? = nil, executableEntitlements: UInt64 = 0,
    registrationFootprint: UInt64 = 0
  ) {
    guard unsafe Self.backingShapeValid(
      initialMap: initialMap, job: job, tree: tree, slots: slots, cells: cells)
    else { return nil }
    let slots = unsafe PinnedSlab(slots)
    // Every failure edge runs before attachment: a rollback detach after
    // attach could be the final population decrement of a job an ancestor
    // kill condemned while the table was being built, and an observerless
    // rollback has no way to deliver that Dead transition. Constructing the
    // table first leaves nothing failable after attach, so the tree never
    // sees the population of a process that does not exist.
    // The complete preallocated per-process backing arrays are resident for
    // exactly the process's lifetime, whether or not every slot is occupied.
    // `registrationFootprint` is the composition's exact fixed task-space
    // registration term (object header, process slot/state and directory
    // entry where those exist); both are process footprint rather than
    // movable object memory. Computing the total before constructing the
    // handle table means arithmetic exhaustion cannot leave initialized
    // backing behind for a process that never existed (Tarwin §13.13).
    let (slotBytes, slotOverflow) = UInt64(slots.count).multipliedReportingOverflow(
      by: UInt64(MemoryLayout<ThreadSlot>.stride))
    let (cellBytes, cellOverflow) = UInt64(cells.count).multipliedReportingOverflow(
      by: UInt64(MemoryLayout<HandleCell>.stride))
    let (arrayBytes, arrayOverflow) = slotBytes.addingReportingOverflow(cellBytes)
    let (backingFootprint, backingOverflow) = arrayBytes.addingReportingOverflow(
      registrationFootprint)
    guard !slotOverflow, !cellOverflow, !arrayOverflow, !backingOverflow,
      let table = unsafe HandleTable(storage: cells, salt: salt)
    else { return nil }
    guard
      let member = unsafe tree.attach(
        header.pointee, to: job, fixedFootprint: backingFootprint)
    else {
      // The table constructor initialized the caller-pinned cells before the
      // only remaining failable edge. Leaving them initialized after a refused
      // process would make a later construction attempt with the same backing
      // reuse live Swift memory; end the table value and the cell lifetimes
      // before reporting that no process exists.
      _ = consume table
      unsafe cells.baseAddress!.deinitialize(count: cells.count)
      return nil
    }
    for i in slots.indices {
      slots[i].nextFree = i + 1 == slots.count ? -1 : Int32(i + 1)
    }
    registry.store(Self.packed(freeHead: 0, indexRoot: -1), ordering: .releasing)
    handles = table
    unsafe self.header = header
    self.job = job
    self.member = member
    self.initialMap = initialMap
    self.executableEntitlements = executableEntitlements
    self.slots = slots
  }
  public var phase: ProcessPhase {
    @_semantics("tarwin.context.any")
    get {
      if finished { return .terminated }
      if cleaning { return .cleaning }
      if exit != nil { return .stopping }
      if suspended { return .suspended }
      return started ? .running : .created
    }
  }

  /// Serialize this process's Object.info Process record. Scheduler, memory
  /// and launcher state remain inputs; the object record supplies identity,
  /// lifecycle state, exact live thread/handle counts and terminal status.
  // Invariant: `output` is the caller's writable buffer, passed on unchanged;
  // the writer checks its size before storing.
  @_semantics("tarwin.context.any")
  public func writeInfo(
    version: UInt32, into output: UnsafeMutableRawBufferPointer, appId: UInt64,
    isMain: Bool, startTime: UInt64, cpuTime: UInt64, residentBytes: UInt64,
    mappedBytes: UInt64
  ) -> Bool {
    let terminal = exit ?? TaskExit(.exited, code: 0)
    return unsafe ObjectInfoWire.writeProcessV1(
      into: output, version: version, processId: object.koid, jobId: job.id,
      appId: appId, phase: phase, isMain: isMain, exitCode: terminal.code,
      startTime: startTime, cpuTime: cpuTime, threadCount: threadCount,
      handleCount: UInt32(handles.count), residentBytes: residentBytes,
      mappedBytes: mappedBytes, terminationReason: terminal.reason)
  }

  /// Tarwin §9.5: a process may use only the entitlement bits present in both
  /// its signed executable note and every applicable job ceiling.
  @_semantics("tarwin.context.any")
  public func effectiveEntitlements(tree: borrowing JobTree) -> UInt64? {
    guard let policy = tree.policy(job) else { return nil }
    return TarwinEntitlement.effective(
      executable: executableEntitlements,
      jobCeiling: TarwinEntitlement.jobCeiling(policy.entitlements, denials: policy.denials))
  }
  @_semantics("tarwin.context.any")
  public func permitsEntitlement(_ required: UInt64, tree: borrowing JobTree) -> Bool {
    guard let effective = effectiveEntitlements(tree: tree) else { return false }
    return required != 0 && effective & required == required
  }
  @_semantics("tarwin.context.any")
  private static func packed(freeHead: Int, indexRoot: Int) -> UInt64 {
    UInt64(UInt32(freeHead + 1)) << 32 | UInt64(UInt32(indexRoot + 1))
  }
  @_semantics("tarwin.context.any")
  private static func unpackedHead(_ bits: UInt32) -> Int {
    bits == 0 ? -1 : Int(bits) - 1
  }
  @_semantics("tarwin.context.any")
  private static func indexPriority(_ id: UInt64) -> UInt64 {
    var h = id &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }
  @_semantics("tarwin.context.any")
  private func registryHeads() -> (free: Int, root: Int) {
    let packed = registry.load(ordering: .acquiring)
    return (
      Self.unpackedHead(UInt32(truncatingIfNeeded: packed >> 32)),
      Self.unpackedHead(UInt32(truncatingIfNeeded: packed))
    )
  }
  @_semantics("tarwin.context.any")
  private func setRegistry(freeHead: Int, indexRoot: Int) {
    registry.store(Self.packed(freeHead: freeHead, indexRoot: indexRoot), ordering: .releasing)
  }
  @_semantics("tarwin.context.any")
  private func setThreadIndexRoot(_ root: Int) {
    let heads = registryHeads()
    setRegistry(freeHead: heads.free, indexRoot: root)
  }
  @_semantics("tarwin.context.any")
  private func takeFreeSlot() -> Int? {
    let heads = registryHeads()
    let slot = heads.free
    guard slot != -1 else { return nil }
    let next = Int(slots[slot].nextFree)
    slots[slot].nextFree = -1
    setRegistry(freeHead: next, indexRoot: heads.root)
    return slot
  }
  @_semantics("tarwin.context.any")
  private func retireSlot(_ slot: Int) {
    let heads = registryHeads()
    slots[slot].nextFree = Int32(heads.free)
    setRegistry(freeHead: slot, indexRoot: heads.root)
  }

  @_semantics("tarwin.context.any")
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

  @_semantics("tarwin.context.any")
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
      cursor = id < current.pointee.object.koid
        ? current.pointee.indexLeft : current.pointee.indexRight
    }
    node.pointee.indexParent = parent
    if parent == -1 {
      setThreadIndexRoot(slot)
    } else if let parentNode = slots[parent].thread {
      if id < parentNode.pointee.object.koid {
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

  @_semantics("tarwin.context.any")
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

  @_semantics("tarwin.context.any")
  private func threadWithSlot(_ id: UInt64) -> (Int, PinnedCell<ThreadExecution>)? {
    var slot = registryHeads().root
    while slot != -1, let node = slots[slot].thread {
      let koid = node.pointee.object.koid
      if koid == id { return (slot, node) }
      slot = id < koid ? node.pointee.indexLeft : node.pointee.indexRight
    }
    return nil
  }
  @_semantics("tarwin.context.any")
  private func thread(_ id: UInt64) -> PinnedCell<ThreadExecution>? {
    threadWithSlot(id)?.1
  }

  /// Serialize one admitted thread's Object.info record through the shared
  /// generic-call admission plane. The process koid treap resolves the object
  /// identity in the pinned handle; a header that is not an admitted thread of
  /// this process is unavailable rather than being serialized from foreign or
  /// stale state. The composition calls this while the process thread-registry
  /// lock is held, exactly as for the mutating thread operations above.
  // Invariant: `output` is passed only to the info writer, which checks its
  // capacity before storing; `retire` is the table epoch's retirement lane.
  @_semantics("tarwin.context.any")
  public func threadInfo(
    in view: HandleReadView, name: UInt64, topic: UInt32, version: UInt32,
    into output: UnsafeMutableRawBufferPointer, cpuTime: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ObjectGenericCalls.Info {
    unsafe ObjectGenericCalls.info(
      in: view, name: name, topic: topic, version: version, output: output,
      retire: retire
    ) { header, version, output in
      let koid = unsafe header.pointee.koid
      guard unsafe header.pointee.kind == TarwinKind.thread,
        let execution = thread(koid),
        unsafe execution.pointee.header == header
      else { return .unavailable }
      return unsafe ObjectGenericCalls.infoWrite(
        version: version, supportedVersion: 1, output: output,
        requiredBytes: ObjectInfoWire.threadV1Bytes
      ) {
        unsafe execution.pointee.writeInfo(version: version, into: output, cpuTime: cpuTime)
      }
    }
  }

  /// Serialize this process's Object.info record through the shared generic
  /// admission plane. The callback compares exact object identity because the
  /// topic check proves only that some process was named; this instance must
  /// be that process before its live state may be read. The composition holds
  /// the process state lock while invoking the writer.
  // Invariant: `output` is passed only to the info writer, which checks its
  // capacity before storing; `retire` is the table epoch's retirement lane.
  @_semantics("tarwin.context.any")
  public func processInfo(
    in view: HandleReadView, name: UInt64, topic: UInt32, version: UInt32,
    into output: UnsafeMutableRawBufferPointer, appId: UInt64, isMain: Bool,
    startTime: UInt64, cpuTime: UInt64, residentBytes: UInt64, mappedBytes: UInt64,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ObjectGenericCalls.Info {
    unsafe ObjectGenericCalls.info(
      in: view, name: name, topic: topic, version: version, output: output,
      retire: retire
    ) { header, version, output in
      guard unsafe header == self.header else { return .unavailable }
      return unsafe ObjectGenericCalls.infoWrite(
        version: version, supportedVersion: 1, output: output,
        requiredBytes: ObjectInfoWire.processV1Bytes
      ) {
        unsafe writeInfo(
          version: version, into: output, appId: appId, isMain: isMain,
          startTime: startTime, cpuTime: cpuTime, residentBytes: residentBytes,
          mappedBytes: mappedBytes)
      }
    }
  }

  /// Call under the process handle writer lock. At exit this gate closes to
  /// all writers; epoch-pinned readers may finish independently.
  @_semantics("tarwin.context.any")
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
  @_semantics("tarwin.context.any")
  public mutating func withHandlesWriter<R>(_ body: (inout HandleTable) -> R) -> R {
    body(&handles)
  }
  /// Narrow the table to the job's present handle limit (Tarwin §11.1). A
  /// composition whose handle writers do not go through `withHandles` calls
  /// this under the table writer lock after a policy changed.
  @_semantics("tarwin.context.any")
  public mutating func applyHandlePolicy(tree: borrowing JobTree) {
    guard let policy = tree.policy(job) else { return }
    handles.tighten(to: policy.handlesPerProcess)
  }
  public var handleReader: HandleReadView {
    @_semantics("tarwin.context.any") get { handles.reader }
  }
  /// Under tree and task locks, permit exactly one successful generation
  /// against the pinned initial root. Neither suspend nor teardown resets it.
  @_semantics("tarwin.context.any")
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
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public func soleStartupHandle(_ name: UInt64, channel: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe phase == .created && channel.pointee.kind == TarwinKind.channel
      && handles.soleHandle(name, matches: channel, rights: 1 << 2)
  }
  /// Process.current borrows a name, not a KOID. Hold the job, process and
  /// table writer locks just as for withHandles. Never reuse a closed name.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func currentHandle(tree: borrowing JobTree) -> HandleMutation {
    guard exit == nil, tree.returnGate(member) != .terminate, let limits = tree.policy(job)
    else { return .invalidHandle }
    if handles.contains(selfName) { return .installed(selfName) }
    handles.tighten(to: limits.handlesPerProcess)
    let result = unsafe handles.installCloseableBorrowed(
      header, rights: TarwinRights.inspect | TarwinRights.setProperty)
    if case .installed(let name) = result { selfName = name }
    return result
  }
  /// Thread.current borrows one permanent cached name per attached thread.
  /// The caller supplies the scheduler's current thread identity and holds the
  /// same locks as currentHandle.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func currentThreadHandle(_ id: UInt64, tree: borrowing JobTree) -> HandleMutation {
    guard exit == nil, tree.returnGate(member) != .terminate, let limits = tree.policy(job),
      let t = thread(id), t.pointee.attached, t.pointee.phase != .terminated
    else { return .invalidHandle }
    if handles.contains(t.pointee.selfName) { return .installed(t.pointee.selfName) }
    handles.tighten(to: limits.handlesPerProcess)
    let rights = TarwinRights.inspect | TarwinRights.setProperty | TarwinRights.manage
    let result = unsafe handles.installBorrowed(t.pointee.header, rights: rights)
    if case .installed(let name) = result { t.pointee.selfName = name }
    return result
  }

  /// Privilege/stack/TLS validation and private stack allocation must succeed
  /// before join. A successful join never makes the thread runnable on its own.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic. The thread record is pinned beside its thread object, which this
  // process retains from here until the thread leaves it.
  @_semantics("tarwin.context.any")
  public mutating func join(
    _ thread: UnsafeMutablePointer<ThreadExecution>, qos: UInt8,
    realtimeEntitled: Bool, tree: borrowing JobTree
  ) -> ThreadAdmission {
    let thread = unsafe PinnedCell(thread)
    guard exit == nil, tree.returnGate(member) != .terminate, let policy = tree.policy(job),
      thread.pointee.process == member, thread.pointee.object.ownerJob == job.id,
      !thread.pointee.attached, thread.pointee.phase == .created, qos <= 5
    else { return .invalid }
    guard qos <= policy.maxQos, qos != 5 || realtimeEntitled else { return .denied }
    guard threadCount < policy.threadsPerProcess else { return .quota }
    guard let free = takeFreeSlot() else { return .noSpace }
    let header = unsafe thread.pointee.header
    guard unsafe header.pointee.retainIfLive() else {
      retireSlot(free)
      return .invalid
    }
    slots[free].thread = thread
    unsafe threadIndexInsert(free, id: header.pointee.koid)
    thread.pointee.join(qos: qos)
    threadCount += 1
    return .added
  }
  /// Reverse admission of a thread that was never started. This is rollback,
  /// not termination: no TERMINATED signal is published and a failed first
  /// spawn cannot accidentally exit the process.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancelJoin(
    _ id: UInt64, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard let (slot, t) = threadWithSlot(id), t.pointee.phase == .created else { return false }
    let h = unsafe t.pointee.header
    threadIndexRemove(slot)
    slots[slot].thread = nil
    retireSlot(slot)
    t.pointee.cancelJoin()
    threadCount -= 1
    if unsafe h.pointee.release() == .destroy { unsafe retire(h) }
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func start(_ id: UInt64, tree: borrowing JobTree) -> Bool {
    guard exit == nil, tree.returnGate(member) != .terminate, let t = thread(id),
      t.pointee.phase == .created, t.pointee.launch != nil
    else { return false }
    t.pointee.set(.runnable)
    started = true
    return true
  }
  @_semantics("tarwin.context.any")
  public mutating func setBlocked(_ blocked: Bool, id: UInt64) -> Bool {
    guard exit == nil, let t = thread(id), t.pointee.phase == (blocked ? .runnable : .blocked)
    else { return false }
    t.pointee.set(blocked ? .blocked : .runnable)
    return true
  }
  /// `Thread.kill`: mark a started thread so that `gate` stops it. False
  /// when the process is exiting, has no such thread, the thread never
  /// started, or it was already told to stop.
  @_semantics("tarwin.context.any")
  public mutating func requestStop(_ id: UInt64) -> Bool {
    guard exit == nil, let t = thread(id), t.pointee.phase != .created, !t.pointee.stopRequested
    else { return false }
    t.pointee.requestStop()
    return true
  }
  /// Whether a scheduling policy may still be applied to the thread: the
  /// process is not exiting, the thread is admitted and was not told to stop.
  @_semantics("tarwin.context.any")
  public func acceptsPolicy(_ id: UInt64) -> Bool {
    guard exit == nil, let t = thread(id) else { return false }
    return !t.pointee.stopRequested
  }
  /// The QoS last requested for an admitted thread.
  @_semantics("tarwin.context.any")
  public func threadQos(_ id: UInt64) -> UInt8? {
    thread(id)?.pointee.requestedQos
  }
  /// Record the QoS the scheduler now runs a live thread at, so that
  /// `Object.info` reports it. False when the process has no such thread.
  @_semantics("tarwin.context.any")
  public mutating func setRequestedQos(_ qos: UInt8, id: UInt64) -> Bool {
    guard exit == nil, qos <= 5, let t = thread(id), !t.pointee.stopRequested else { return false }
    t.pointee.request(qos: qos)
    return true
  }
  @_semantics("tarwin.context.any")
  public mutating func setSuspended(_ flag: Bool) -> Bool {
    guard exit == nil else { return false }
    suspended = flag
    return true
  }
  /// Recheck on every runnable transition and immediately before user return;
  /// thaw/resume never erase an unrelated block or start a newly created thread.
  /// Read-only phase lookup for info production: the lane owns thread state
  /// truth, and Object.info must report it rather than a kernel-side proxy.
  @_semantics("tarwin.context.any")
  public func threadPhase(_ id: UInt64) -> ThreadPhase? {
    thread(id)?.pointee.phase
  }

  /// Visit every admitted thread's koid in koid-index order. Iterative in-order
  /// treap traversal costs the live thread population, never the fixed slot
  /// capacity. Call under the process task lock; the visitor is nonmutating and
  /// must not sleep, fault, allocate or reenter this process registry.
  @_semantics("tarwin.context.any")
  public func visitActiveThreads(_ visit: (UInt64) -> Void) {
    var slot = registryHeads().root
    guard slot != -1 else { return }
    while slot != -1, let node = slots[slot].thread, node.pointee.indexLeft != -1 {
      slot = node.pointee.indexLeft
    }
    while slot != -1 {
      guard let node = slots[slot].thread else { return }
      visit(node.pointee.object.koid)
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

  @_semantics("tarwin.context.any")
  public func gate(_ id: UInt64, tree: borrowing JobTree) -> ThreadGate {
    guard exit == nil, let t = thread(id) else { return .stop }
    switch tree.returnGate(member) {
    case .terminate: return .stop
    case .frozen: return .hold
    case .run:
      if t.pointee.stopRequested { return .stop }
      return !suspended && t.pointee.phase == .runnable ? .dispatch : .hold
    }
  }
  @_semantics("tarwin.context.any")
  public mutating func requestExit(
    _ cause: TaskExit, tree: borrowing JobTree, stop: (UInt64) -> Void
  ) -> Bool {
    guard exit == nil else { return false }
    // The cause presented here is the claimant. A terminal job gate still
    // stops every thread and prevents further user dispatch, but it does not
    // rewrite a racing exit, kill, crash or jetsam claim into `.jobKilled`:
    // section 11.5 has no priority order beyond the first accepted claimant.
    exit = cause
    visitActiveThreads(stop)
    return true
  }
  /// Call after the outgoing CPU stopped using the thread's stacks. Hold
  /// the thread observer lock across publication and non-reentrant notify.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func stopped(
    _ id: UInt64, code: Int64, tree: borrowing JobTree,
    notify: (UnsafePointer<ObjectHeader>) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    guard let (slot, t) = threadWithSlot(id) else { return false }
    let h = unsafe t.pointee.header
    t.pointee.finish(code)
    threadIndexRemove(slot)
    slots[slot].thread = nil
    retireSlot(slot)
    threadCount -= 1
    _ = unsafe h.pointee.updateSignals(clear: 0, set: TarwinSignal.terminated)
    unsafe notify(h)
    if unsafe h.pointee.release() == .destroy { unsafe retire(h) }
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
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func beginCleanup(
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    lastHandle: (UInt64, UInt32) -> Void = { _, _ in }
  ) -> Bool {
    guard threadCount == 0, exit != nil, !cleaning, !finished else { return false }
    cleaning = true
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    unsafe handles.drainDetailed(invalidate: invalidate, retire: retire, lastHandle: lastHandle)
    return true
  }
  /// Kernel cleanup composition entry: resolve final-close job identities
  /// through the live job index and apply kill-on-close while the drained
  /// object reference itself may already be retiring. The caller holds the
  /// same job-tree lock used for every other ProcessExecution tree operation.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func beginCleanup(
    tree: borrowing JobTree,
    invalidate: (UInt64) -> Void, retire: (UnsafePointer<ObjectHeader>) -> Void,
    kick: (ProcessKey) -> Void,
    jobTerminated: (UInt64) -> Void = { _ in }
  ) -> Bool {
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    unsafe beginCleanup(
      invalidate: invalidate, retire: retire,
      lastHandle: { koid, kind in
        guard kind == TarwinKind.job, let job = tree.key(ofKoid: koid) else { return }
        tree.lastHandleClosed(job, kick: kick, terminationReady: jobTerminated)
      })
  }
  /// Claim the memory-release effect of cleanup before the memory owner runs.
  /// This is the split form for a composition that must drop and reacquire its
  /// own lifecycle locks around the memory owner: the claim is made here while
  /// cleanup's sole owner still holds that lifecycle state, the owner runs
  /// outside it, and `commitCleanupMemory()` completes the object edge after
  /// the owner returns. While the state is releasing, neither another cleanup
  /// entry nor a retry of this one can claim the edge again. The split owner
  /// must be total: because it runs outside the object operation that can
  /// roll the claim back, abandoning a claimed release would leave cleanup
  /// with no later effect able to run.
  @_semantics("tarwin.context.any")
  public mutating func beginCleanupMemory() -> Bool {
    guard cleaning, !finished, cleanupMemoryState == .pending else { return false }
    cleanupMemoryState = .releasing
    return true
  }

  /// Commit a claimed memory-release effect after the memory owner has run.
  /// It is valid only for the cleanup owner that claimed the edge with
  /// `beginCleanupMemory`; a repeated claim, a retry after commitment and any
  /// terminal cleanup state are refused rather than releasing memory again.
  @_semantics("tarwin.context.any")
  public mutating func commitCleanupMemory() -> Bool {
    guard cleaning, !finished, cleanupMemoryState == .releasing else { return false }
    cleanupMemoryState = .committed
    return true
  }

  @_semantics("tarwin.context.any")
  private mutating func rollBackCleanupMemory() {
    if cleanupMemoryState == .releasing { cleanupMemoryState = .pending }
  }

  /// Commit the memory-release effect of cleanup exactly once. This runs
  /// after `beginCleanup` has closed the handle table and before the strict
  /// finish publishes `TERMINATED` or changes job accounting. A false release
  /// commits nothing and may be retried; a true one is never repeated even if
  /// a later cleanup effect refuses and the operation resumes after it.
  ///
  /// The closure is the composition's memory-owner edge for this process's
  /// initial address space. For a process with no such space it is the empty
  /// successful edge. It runs outside the job-tree lock so the memory owner
  /// can take its own lock in the composition's order. Compositions whose
  /// memory owner must run outside their own process lifecycle lock use the
  /// split claim/commit pair above rather than dropping that lock inside this
  /// mutating object-state operation.
  @_semantics("tarwin.context.any")
  public mutating func commitCleanupMemory(_ release: () -> Bool) -> Bool {
    guard beginCleanupMemory() else { return false }
    guard release() else {
      rollBackCleanupMemory()
      return false
    }
    return commitCleanupMemory()
  }

  /// Strict §11.5 cleanup finish: refuse until the memory-release effect has
  /// committed, then publish the process's terminal signal and update job
  /// accounting through the same validated detach as `finishCleanup`. The
  /// compatibility finish remains for compositions whose memory edge is still
  /// owned by their caller; new kernel compositions must use this ordering.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func finishCleanupAfterMemory(
    tree: borrowing JobTree, notify: (UnsafePointer<ObjectHeader>) -> Void,
    jobTerminated: (UInt64) -> Void = { _ in }
  ) -> Bool {
    guard cleanupMemoryState == .committed else { return false }
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    return unsafe finishCleanup(tree: tree, notify: notify, jobTerminated: jobTerminated)
  }

  /// As in stopped(), hold the process observer lock across this call.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func finishCleanup(
    tree: borrowing JobTree, notify: (UnsafePointer<ObjectHeader>) -> Void,
    jobTerminated: (UInt64) -> Void = { _ in }
  ) -> Bool {
    guard cleaning, !finished else { return false }
    let header = unsafe header
    var processTerminationPublished = false
    // Validate and detach in one tree operation. Once the member key is
    // proved, the process's TERMINATED publication happens before the detach
    // moves population or footprint accounting; there is no failure edge left
    // between those two effects. Job-death callbacks still run after that
    // accounting inside the same locking domain.
    guard
      tree.detachPublishingBeforeAccounting(
        member,
        publish: {
          _ = object.updateSignals(clear: 0, set: TarwinSignal.terminated)
          // Invariant: The headers and callbacks are this function's own
          // arguments, handed on under the contract stated above it.
          unsafe notify(header)
          processTerminationPublished = true
        },
        terminationReady: jobTerminated), processTerminationPublished
    else { return false }
    finished = true
    cleaning = false
    return true
  }
}
