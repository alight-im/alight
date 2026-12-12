import Synchronization
import TarwinObject
import TarwinSync

/// The task space's bookkeeping for one job object; its header is in the
/// parallel slab at the same index.
public struct JobSlot: ~Copyable {
  // Handed to the epoch reclaimer when the job object is destroyed.
  fileprivate var node = EpochRetired()
  // Under the space's gate.
  fileprivate var nextFree = -1
  // Under the job-tree lock: the job's place in the tree, from the moment it
  // is registered there until its object is destroyed.
  fileprivate var key: JobKey? = nil
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The task space's bookkeeping for one process; its header and its call
/// state are in the parallel slabs at the same index.
@safe
public struct ProcessSlot: ~Copyable {
  // Handed to the epoch reclaimer when the process object is destroyed.
  fileprivate var node = EpochRetired()
  // Under the space's gate: the free chain, then the released chain.
  fileprivate var nextFree = -1
  // The job slot whose header this process holds a reference to.
  fileprivate var job = -1
  // Invariant: Empty; no pointer is formed or followed.
  fileprivate var threads = unsafe UnsafeMutableBufferPointer<ThreadSlot>(start: nil, count: 0)
  // Invariant: Empty; no pointer is formed or followed.
  fileprivate var cells = unsafe UnsafeMutableBufferPointer<HandleCell>(start: nil, count: 0)
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The per-process storage a kernel handed to `createProcess`, given back
/// once nothing can reach it any more.
@safe
public struct ProcessStorage {
  public let threads: UnsafeMutableBufferPointer<ThreadSlot>
  public let cells: UnsafeMutableBufferPointer<HandleCell>

  // Invariant: The buffers are the caller's pinned storage, held, not followed.
  @_semantics("tarwin.context.any")
  public init(
    threads: UnsafeMutableBufferPointer<ThreadSlot>, cells: UnsafeMutableBufferPointer<HandleCell>
  ) {
    unsafe self.threads = threads
    unsafe self.cells = cells
  }
}

/// Finds a process's call state from its membership in the job tree.
@safe
struct ProcessDirectory {
  fileprivate let states: PinnedSlab<ProcessCallState>
  fileprivate let ofMember: PinnedSlab<Int>
  // Invariant: The member is attached (the caller got the key from the tree
  // under its lock), so its entry names the slot `createProcess` filled.
  @_semantics("tarwin.context.any")
  func state(_ member: ProcessKey) -> UnsafeMutablePointer<ProcessCallState> {
    unsafe states.address(ofMember[member.index])
  }
}

/// The kernel's jobs and processes (Tarwin §11): the job tree, the job and
/// process objects, and each process's call state.
///
/// Nothing is allocated. Job and process objects come from fixed pools the
/// composition sizes at boot; the per-process thread and handle storage is
/// handed in when a process is created and handed back by `takeReleased`.
/// A destroyed object's slot waits out the object space's read epoch before
/// it is reused (Tarwin §9.3). An object is found from its header address by
/// arithmetic and from a tree key through a parallel array, so no
/// operation's cost grows with the number of jobs or processes; killing,
/// freezing and thawing a job visit the processes below that job and nothing
/// else.
///
/// A job object is kept by its handles, by each child job and by each
/// process in it, so it leaves the tree only when it is empty; the root job
/// is the kernel's and is never destroyed. A process object is kept by its
/// handles and, until the process has terminated, by the kernel.
///
/// Locks, outermost first: a process's lock (its lifecycle and handle
/// table), the job-tree lock, then the object space's locks. No process's
/// lock is taken under the tree lock or under another process's lock, and
/// no object reference is dropped under the tree lock. Diagnostic channel
/// lookup and pair locks are inner to a process lock and are never held
/// while acquiring one, which lets memory-error termination exclude process
/// settlement while it writes the crash report (Tarwin §18.5).
@safe
public struct KernelTaskSpace: ~Copyable, @unchecked Sendable {
  public let space: UnsafePointer<KernelObjectSpace>
  var tree: JobTree
  let treeLock = KernelSpinLock(class: .callJobTree)
  // Raised whenever a job's policy is tightened; a process narrows its
  // handle table when it sees a value it has not applied.
  let policyGeneration = Atomic<UInt64>(1)

  private let jobSlots: PinnedSlab<JobSlot>
  private let jobHeaders: PinnedSlab<ObjectHeader>
  private let jobOfNode: PinnedSlab<Int>
  private let processSlots: PinnedSlab<ProcessSlot>
  private let processHeaders: PinnedSlab<ObjectHeader>
  let directory: ProcessDirectory
  private let gate = KernelSpinLock(class: .callTaskGate)
  // The leaf serialization of the job tree's realtime-reservation totals.
  // It shares the task accounting class because it never nests with the pool
  // gate: scheduler mutation validation enters it below the scheduler lock,
  // while job registration, removal and policy stores enter it below the
  // tree lock only for bounded ledger maintenance. That shared edge makes
  // even stale-key refusal serialized with generation slot reuse.
  private let realtimeLock = KernelSpinLock(class: .callTaskGate)
  private let jobFree = Atomic<Int>(-1)
  private let processFree = Atomic<Int>(-1)
  private let released = Atomic<Int>(-1)
  private let liveJobs = Atomic<Int>(1)
  private let liveProcesses = Atomic<Int>(0)
  // The address of the kernel's thread space once `bind` has stored it, else 0.
  private let threadSpace = Atomic<UInt>(0)
  private let resourceDirectory = Atomic<UInt>(0)
  private let exceptionSpace = Atomic<UInt>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it. `jobNodes` and `jobMembers` are the job tree's
  /// (`JobTree.init`), initialized empty; `jobOfNode` has one entry per job
  /// node and `processOfMember` one per member. `jobSlots` and `jobHeaders`
  /// have equal counts, as do `processSlots`, `processHeaders` and
  /// `processStates`; these and the two maps may be uninitialized. A pool
  /// wider than the tree's storage lets creation go on while destroyed
  /// objects wait out the read epoch. `space` outlives this value and is
  /// told of it with `KernelObjectSpace.bind`.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    space: UnsafePointer<KernelObjectSpace>, rootLimits: JobLimits,
    jobNodes: UnsafeMutableBufferPointer<JobNode>,
    jobMembers: UnsafeMutableBufferPointer<JobMember>,
    jobSlots: UnsafeMutableBufferPointer<JobSlot>,
    jobHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    jobOfNode: UnsafeMutableBufferPointer<Int>,
    processSlots: UnsafeMutableBufferPointer<ProcessSlot>,
    processHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    processStates: UnsafeMutableBufferPointer<ProcessCallState>,
    processOfMember: UnsafeMutableBufferPointer<Int>
  ) {
    guard let jobs = unsafe PinnedSlab(jobSlots), let headers = unsafe PinnedSlab(jobHeaders),
      let ofNode = unsafe PinnedSlab(jobOfNode), let processes = unsafe PinnedSlab(processSlots),
      let processObjects = unsafe PinnedSlab(processHeaders),
      let states = unsafe PinnedSlab(processStates),
      let ofMember = unsafe PinnedSlab(processOfMember),
      headers.count == jobs.count, ofNode.count == jobNodes.count,
      processObjects.count == processes.count, states.count == processes.count,
      ofMember.count == jobMembers.count,
      let root = unsafe ObjectHeader(
        source: space.pointee.koids.pointee, ownerJob: 0, kind: TarwinKind.job,
        maximumRights: TarwinObjectRights.jobCreated)
    else { return nil }
    headers.initialize(0, to: root)
    guard
      let tree = unsafe JobTree(
        jobs: jobNodes, members: jobMembers, root: headers[0], limits: rootLimits)
    else { return nil }
    let rootKey = tree.root
    unsafe self.space = space
    self.tree = tree
    self.jobSlots = jobs
    self.jobHeaders = headers
    self.jobOfNode = ofNode
    self.processSlots = processes
    self.processHeaders = processObjects
    self.directory = ProcessDirectory(states: states, ofMember: ofMember)
    for slot in 0..<jobs.count {
      jobs.initialize(slot, to: JobSlot())
      jobs[slot].nextFree = slot + 1 < jobs.count ? slot + 1 : -1
    }
    jobs[0].key = rootKey
    jobs[0].nextFree = -1
    jobFree.store(jobs.count > 1 ? 1 : -1, ordering: .relaxed)
    for node in 0..<ofNode.count { ofNode.initialize(node, to: -1) }
    ofNode[rootKey.index] = 0
    for slot in 0..<processes.count {
      processes.initialize(slot, to: ProcessSlot())
      processes[slot].nextFree = slot + 1 < processes.count ? slot + 1 : -1
    }
    processFree.store(0, ordering: .relaxed)
    for member in 0..<ofMember.count { ofMember.initialize(member, to: -1) }
  }

  /// Give the space the kernel's thread objects (Tarwin §11.3), once, before
  /// any thread is created. Without it `Thread.create` finds no storage.
  // Invariant: The caller's promise: `threads` is pinned and outlives the
  // space. Its address is stored, not followed.
  @_semantics("tarwin.context.any")
  public func bind(threads: UnsafeMutablePointer<KernelThreadSpace>) {
    threadSpace.store(UInt(bitPattern: threads), ordering: .releasing)
  }

  var threads: UnsafeMutablePointer<KernelThreadSpace>? {
    // Invariant: The word is zero or the address `bind` was promised stays
    // pinned for the life of the space.
    @_semantics("tarwin.context.any")
    get { unsafe UnsafeMutablePointer(bitPattern: threadSpace.load(ordering: .acquiring)) }
  }

  /// Give the space the kernel's exception lanes (Tarwin §11.4), once, before
  /// any thread runs. Without it no lane has a handler, and every exception
  /// ends its process.
  // Invariant: The caller's promise: `exceptions` is pinned and outlives the
  // space. Its address is stored, not followed.
  @_semantics("tarwin.context.any")
  public func bind(exceptions: UnsafePointer<KernelExceptionSpace>) {
    exceptionSpace.store(UInt(bitPattern: exceptions), ordering: .releasing)
  }

  public var exceptions: UnsafePointer<KernelExceptionSpace>? {
    // Invariant: The word is zero or the address `bind` was promised stays
    // pinned for the life of the space.
    @_semantics("tarwin.context.any")
    get { unsafe UnsafePointer(bitPattern: exceptionSpace.load(ordering: .acquiring)) }
  }

  /// Give the space the kernel's resource registry (Tarwin §9.4), once, after
  /// boot sealed it. Without it no handle proves the `Launch` resource and
  /// `Process.create` is refused.
  // Invariant: The caller's promise: `resources` is pinned, sealed and
  // outlives the space. Its address is stored, not followed.
  @_semantics("tarwin.context.any")
  public func bind(resources: UnsafePointer<ResourceDirectory>) {
    resourceDirectory.store(UInt(bitPattern: resources), ordering: .releasing)
  }

  var resources: UnsafePointer<ResourceDirectory>? {
    // Invariant: The word is zero or the address `bind` was promised stays
    // pinned for the life of the space.
    @_semantics("tarwin.context.any")
    get { unsafe UnsafePointer(bitPattern: resourceDirectory.load(ordering: .acquiring)) }
  }

  /// The root job's object (Tarwin §11.1). The kernel holds its reference.
  public var rootJob: UnsafePointer<ObjectHeader> {
    // Invariant: Slot 0 is the root, initialized by `init` and never retired.
    @_semantics("tarwin.context.any") get { unsafe UnsafePointer(jobHeaders.address(0)) }
  }
  /// Job objects that exist, the root included.
  public var jobCount: Int {
    @_semantics("tarwin.context.any") get { liveJobs.load(ordering: .acquiring) }
  }
  /// Process objects that exist, terminated ones still referenced included.
  public var processCount: Int {
    @_semantics("tarwin.context.any") get { liveProcesses.load(ordering: .acquiring) }
  }

  /// Fixed task-space registration storage occupied by one process object:
  /// its object header, parallel process slot and call state, and the member-
  /// directory entry that resolves the job-tree membership back to that state.
  /// The process's thread/handle backing arrays have image-dependent widths
  /// and are added by `ProcessExecution`; this constant term is supplied there
  /// so admission charges the complete fixed registration footprint atomically
  /// (Tarwin §13.13).
  private static var occupiedProcessRegistrationMemory: UInt64 {
    @_semantics("tarwin.context.any")
    get {
      UInt64(
        MemoryLayout<ObjectHeader>.stride + MemoryLayout<ProcessSlot>.stride
          + MemoryLayout<ProcessCallState>.stride + MemoryLayout<Int>.stride)
    }
  }

  /// Create an object header whose complete fixed memory charge has already
  /// been admitted by its owning job and every ancestor. A terminating owner
  /// is distinguished from memory or identity exhaustion before charging is
  /// attempted: a killed job refuses new kernel memory for lifecycle reasons,
  /// and answering that refusal as out-of-memory would invert the task-state
  /// error the caller is required to see. The caller owns the unpublished
  /// object reference and must reverse the charge through
  /// `reclaimObjectMemory` only after the final object-reference transition,
  /// either immediately for an unpublished rollback or at the storage-
  /// reclamation edge for a published object (Tarwin §§9.1, 9.3, 13.13).
  // Invariant: `additionalBytes` is the exact fixed storage beside the header
  // that exists for the object's lifetime; the tree lock serializes the
  // lifecycle check, accounting admission and rollback inside one edge.
  @_semantics("tarwin.context.any")
  func createAccountedObjectHeader(
    for process: ProcessKey, ownerJob: UInt64, kind: UInt32, maximumRights: UInt64,
    additionalBytes: UInt64, ownerTerminated: inout Bool
  ) -> ObjectHeader? {
    treeLock.lock()
    defer { treeLock.unlock() }
    ownerTerminated = tree.returnGate(process) == .terminate
    guard !ownerTerminated else { return nil }
    return unsafe ObjectLifetime.createAccountedHeader(
      source: space.pointee.koids.pointee, tree: tree, ownerJob: ownerJob, kind: kind,
      maximumRights: maximumRights, additionalBytes: additionalBytes)
  }

  /// Create an accounted object header whose owner is already known by koid
  /// rather than through a process lifecycle gate. Boot Resource objects use
  /// this edge: they are kernel-made before any call can run, so there is no
  /// calling process whose return gate could be the distinguishing evidence,
  /// while the owner job's killed-subtree and memory-ceiling rules are the
  /// same as for every other object (Tarwin §§9.1, 9.4, 13.13).
  // Invariant: as `createAccountedObjectHeader(for:)`, with `additionalBytes`
  // naming the fixed registration storage beside the header.
  @_semantics("tarwin.context.any")
  func createAccountedObjectHeader(
    ownerJob: UInt64, kind: UInt32, maximumRights: UInt64, additionalBytes: UInt64
  ) -> ObjectHeader? {
    treeLock.lock()
    defer { treeLock.unlock() }
    return unsafe ObjectLifetime.createAccountedHeader(
      source: space.pointee.koids.pointee, tree: tree, ownerJob: ownerJob, kind: kind,
      maximumRights: maximumRights, additionalBytes: additionalBytes)
  }

  /// Reverse the exact memory charge carried by a released object header.
  /// Job removal is refused while the charge stands, so the owner key still
  /// resolves here in every non-corrupt kernel. The result is evidence for
  /// diagnostics; object memory accounting has no retryable failure.
  // Invariant: `header` is pinned storage whose final object reference has
  // already been released; the tree lock is the mutation-serialization edge
  // `ObjectLifetime.reclaimMemory` requires.
  @_semantics("tarwin.context.any")
  @discardableResult
  func reclaimObjectMemory(of header: borrowing ObjectHeader) -> ObjectMemoryReclamation {
    treeLock.lock()
    let result = ObjectLifetime.reclaimMemory(of: header, in: tree)
    treeLock.unlock()
    return result
  }

  /// Charge fixed kernel memory owned by the job object whose koid is
  /// `ownerJob`, for object registrations whose lifetime is not the lifetime
  /// of exactly one header. Shared event endpoints are the example: one slot
  /// and record can survive the end whose destruction edge object accounting
  /// otherwise uses. Resolution, the killed-subtree refusal and the recursive
  /// ceiling check happen in the same tree serialization edge, so a published
  /// registration never appears with only part of its ancestry charged
  /// (Tarwin §§9.1, 13.13).
  // Invariant: `bytes` is the complete fixed occupied registration memory of
  // the object edge being admitted; callers pair one success with exactly one
  // `unchargeObjectMemory` at the matching storage-reclamation edge.
  @_semantics("tarwin.context.any")
  func chargeObjectMemory(ownerJob: UInt64, bytes: UInt64) -> Bool {
    treeLock.lock()
    defer { treeLock.unlock() }
    guard let owner = tree.key(ofKoid: ownerJob) else { return false }
    return tree.chargeKernelMemory(owner, bytes: bytes)
  }

  /// Reverse one successful `chargeObjectMemory` of the same owner and size.
  /// As with per-header object memory, job removal is impossible while the
  /// charge stands, so failure here is fixed-registry corruption evidence and
  /// never a retryable teardown outcome.
  // Invariant: the caller is at the exact storage-reclamation edge whose
  // charge this reverses; the tree lock is the registry mutation edge.
  @_semantics("tarwin.context.any")
  @discardableResult
  func unchargeObjectMemory(ownerJob: UInt64, bytes: UInt64) -> Bool {
    treeLock.lock()
    defer { treeLock.unlock() }
    guard let owner = tree.key(ofKoid: ownerJob) else { return false }
    return tree.unchargeKernelMemory(owner, bytes: bytes)
  }

  // MARK: Pools

  @_semantics("tarwin.context.any")
  private func take(_ head: borrowing Atomic<Int>, next: (Int) -> Int) -> Int? {
    gate.lock()
    defer { gate.unlock() }
    let slot = head.load(ordering: .relaxed)
    guard slot != -1 else { return nil }
    head.store(next(slot), ordering: .relaxed)
    return slot
  }

  // A pool that is empty may only be waiting for readers to leave.
  // Invariant: `space` is the pinned object space the initializer was given.
  @_semantics("tarwin.context.any")
  private func takeJob() -> Int? {
    if let slot = take(jobFree, next: { jobSlots[$0].nextFree }) { return slot }
    return unsafe space.pointee.afterReaders { take(jobFree, next: { jobSlots[$0].nextFree }) }
  }

  // Invariant: `space` is the pinned object space the initializer was given.
  @_semantics("tarwin.context.any")
  private func takeProcess() -> Int? {
    if let slot = take(processFree, next: { processSlots[$0].nextFree }) { return slot }
    return unsafe space.pointee.afterReaders { take(processFree, next: { processSlots[$0].nextFree }) }
  }

  @_semantics("tarwin.context.any")
  private func freeJob(_ slot: Int) {
    gate.lock()
    jobSlots[slot].nextFree = jobFree.load(ordering: .relaxed)
    jobFree.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  @_semantics("tarwin.context.any")
  private func freeProcess(_ slot: Int) {
    gate.lock()
    processSlots[slot].nextFree = processFree.load(ordering: .relaxed)
    processFree.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  /// The object space's reclaimer hands back a node that is not an event's:
  /// a job's slot returns to its pool, a process's joins the released chain
  /// until the kernel has taken its storage back.
  // Invariant: The address is only located in the slabs, never followed.
  @_semantics("tarwin.context.any")
  func reclaimed(_ node: UnsafeRawPointer) {
    if let slot = unsafe jobSlots.slot(of: node) {
      liveJobs.wrappingSubtract(1, ordering: .relaxed)
      freeJob(slot)
    } else if let slot = unsafe processSlots.slot(of: node) {
      gate.lock()
      processSlots[slot].nextFree = released.load(ordering: .relaxed)
      released.store(slot, ordering: .relaxed)
      gate.unlock()
    } else if let threads = unsafe threads {
      unsafe threads.pointee.reclaimed(node)
    }
  }

  /// The thread and handle storage of one destroyed process that no lookup
  /// can reach any more, or nil when there is none. The kernel calls this
  /// after `KernelObjectSpace.reclaim` and frees what it is given; constant
  /// work per process.
  // Invariant: The buffers are the ones `createProcess` was handed; they are
  // returned, not followed.
  @_semantics("tarwin.context.any")
  public func takeReleased() -> ProcessStorage? {
    guard let slot = take(released, next: { processSlots[$0].nextFree }) else { return nil }
    let storage = unsafe ProcessStorage(
      threads: processSlots[slot].threads, cells: processSlots[slot].cells)
    liveProcesses.wrappingSubtract(1, ordering: .relaxed)
    freeProcess(slot)
    return storage
  }

  // MARK: Jobs

  /// The slot of a job object, or nil when the header is not one of the
  /// space's jobs. The address is only located, never followed.
  // Invariant: The header's address is compared with the slab's bounds only.
  @_semantics("tarwin.context.any")
  func jobSlot(of header: UnsafePointer<ObjectHeader>) -> Int? {
    unsafe jobHeaders.slot(of: UnsafeRawPointer(header))
  }

  /// Under the tree lock: the job's place in the tree, or nil when it was
  /// never registered.
  @_semantics("tarwin.context.any")
  func key(ofJob slot: Int) -> JobKey? { jobSlots[slot].key }

  // Invariant: `slot` is a job slot whose header is initialized.
  @_semantics("tarwin.context.any")
  func jobHeader(_ slot: Int) -> UnsafePointer<ObjectHeader> {
    unsafe UnsafePointer(jobHeaders.address(slot))
  }

  /// A fresh job object charged to `ownerJob`, in no tree and no table yet.
  /// The caller owns its one reference. Nil when the pool or the koids are
  /// exhausted.
  // Invariant: `space` is the pinned object space the initializer was given,
  // and its koid source outlives it.
  @_semantics("tarwin.context.any")
  func mintJob(ownerJob: UInt64) -> Int? {
    guard let slot = takeJob() else { return nil }
    guard
      let header = unsafe ObjectHeader(
        source: space.pointee.koids.pointee, ownerJob: ownerJob, kind: TarwinKind.job,
        maximumRights: TarwinObjectRights.jobCreated)
    else {
      freeJob(slot)
      return nil
    }
    jobHeaders.initialize(slot, to: header)
    jobSlots[slot].key = nil
    liveJobs.wrappingAdd(1, ordering: .relaxed)
    return slot
  }

  /// A minted job that was never published goes straight back to the pool:
  /// no lookup has seen it.
  @_semantics("tarwin.context.any")
  func unmintJob(_ slot: Int) {
    guard jobHeaders[slot].release() == .destroy else { return }
    liveJobs.wrappingSubtract(1, ordering: .relaxed)
    freeJob(slot)
  }

  /// Under the tree lock: the minted job `slot` is in the tree at `key`,
  /// under the job of slot `parent`, which the caller holds a reference to.
  /// The child keeps its parent's object from here on.
  @_semantics("tarwin.context.any")
  func registered(_ slot: Int, at key: JobKey, under parent: Int) -> Bool {
    guard jobHeaders[parent].retainIfLive() else { return false }
    jobSlots[slot].key = key
    jobOfNode[key.index] = slot
    return true
  }

  /// Under the tree lock: a job has no process left and can have none again
  /// (Tarwin §11.5). Publish `TERMINATED` on its object.
  // Invariant: `space` is the pinned object space; the job found through the
  // tree is registered, so its header is initialized and not yet reclaimed.
  @_semantics("tarwin.context.any")
  func jobTerminated<M: CallMachine>(_ koid: UInt64, machine: M) {
    guard let key = tree.key(ofKoid: koid) else { return }
    let slot = jobOfNode[key.index]
    _ = jobHeaders[slot].updateSignals(clear: 0, set: TarwinSignal.terminated)
    unsafe publishSignals(space, machine, jobHeader(slot))
  }

  /// The last handle to the job with this koid was closed: a job whose
  /// policy says so is killed, and its processes are kicked (Tarwin §11.1).
  /// The work is the job's subtree. Never call this under the tree lock.
  // Invariant: A member the tree visits is attached, so the directory holds
  // its pinned state.
  @_semantics("tarwin.context.any")
  func jobClosed<M: CallMachine>(koid: UInt64, machine: M) {
    let directory = self.directory
    treeLock.lock()
    defer { treeLock.unlock() }
    guard let key = tree.key(ofKoid: koid) else { return }
    tree.lastHandleClosed(
      key, kick: { unsafe machine.kick(process: directory.state($0)) },
      terminationReady: { jobTerminated($0, machine: machine) })
  }

  /// The last reference to `header` has gone. True when it was one of the
  /// space's jobs or processes, or one of the bound thread space's threads. A job leaves the tree and lets go of its
  /// parent, which may be destroyed in turn; the walk is that job's
  /// ancestry. Never call this under the tree lock.
  // Invariant: The address is only located in the slabs. A slot's node is
  // handed to the reclaimer exactly once, here, when its object's reference
  // count reached zero, and is not touched again until `reclaimed`.
  @_semantics("tarwin.context.any")
  func retire<M: CallMachine>(_ header: UnsafePointer<ObjectHeader>, machine: M) -> Bool {
    let exceptions = unsafe self.exceptions
    if let slot = unsafe processHeaders.slot(of: UnsafeRawPointer(header)) {
      unsafe exceptions?.pointee.forget(
        .process(processKoid: processHeaders[slot].koid), machine: machine)
      // The node is the slot's first stored property, at offset zero.
      unsafe space.pointee.reclaimer.retire(
        UnsafeMutableRawPointer(processSlots.address(slot)).assumingMemoryBound(
          to: EpochRetired.self))
      return true
    }
    guard var slot = unsafe jobHeaders.slot(of: UnsafeRawPointer(header)) else {
      guard let threads = unsafe threads, unsafe threads.pointee.owns(header) else { return false }
      unsafe exceptions?.pointee.forget(.thread(threadKoid: header.pointee.koid), machine: machine)
      return unsafe threads.pointee.retire(header)
    }
    while slot != 0 {
      // The lane of a job that is gone has nothing to deliver (Tarwin §11.4).
      unsafe exceptions?.pointee.forget(.job(jobKoid: jobHeaders[slot].koid), machine: machine)
      var parent = -1
      treeLock.lock()
      if let key = jobSlots[slot].key {
        if let above = tree.parent(of: key) { parent = jobOfNode[above.index] }
        // Children and processes hold references, so the job is empty. The
        // realtime leaf makes the empty-reservation proof and generation
        // retirement atomic with any scheduler admission transaction.
        realtimeLock.lock()
        _ = tree.remove(key)
        realtimeLock.unlock()
        jobOfNode[key.index] = -1
        jobSlots[slot].key = nil
      }
      treeLock.unlock()
      unsafe space.pointee.reclaimer.retire(
        UnsafeMutableRawPointer(jobSlots.address(slot)).assumingMemoryBound(
          to: EpochRetired.self))
      guard parent != -1, jobHeaders[parent].release() == .destroy else { break }
      slot = parent
    }
    return true
  }

  // MARK: Processes

  /// The call state of a process object, or nil when the header is not one
  /// of the space's processes. The caller holds a reference to the object.
  // Invariant: The address is only located in the slab; the reference keeps
  // the slot, whose state `createProcess` initialized, from being recycled.
  @_semantics("tarwin.context.any")
  public func process(of header: UnsafePointer<ObjectHeader>)
    -> UnsafeMutablePointer<ProcessCallState>?
  {
    guard let slot = unsafe processHeaders.slot(of: UnsafeRawPointer(header)) else { return nil }
    return unsafe directory.states.address(slot)
  }

  /// Create a process in `job` (Tarwin §11.2 step 1), with no thread and an
  /// empty handle table over `cells`, whose names carry `salt`: a value the
  /// kernel draws from its entropy source for each process (Tarwin §9.3).
  /// `threads` (initialized empty) and `cells` are pinned storage that stays
  /// the process's until `takeReleased` returns it. Nil when the job is not
  /// one of the space's, is killed or forbids new processes, its process or
  /// handle limits do not admit the process, a pool is exhausted, or the
  /// object space was not bound to this space; the storage is then still the
  /// caller's. The caller holds a reference to `job`.
  // Invariant: The caller's promises above. The new slot's header and state
  // are this caller's alone until the tree lock is released with the member
  // recorded.
  @_semantics("tarwin.context.any")
  public func createProcess<M: CallMachine>(
    in job: UnsafePointer<ObjectHeader>, threads: UnsafeMutableBufferPointer<ThreadSlot>,
    cells: UnsafeMutableBufferPointer<HandleCell>, salt: UInt8, initialMap: UInt64? = nil,
    executableEntitlements: UInt64 = 0, machine: M
  ) -> UnsafeMutablePointer<ProcessCallState>? {
    unsafe makeProcess(
      in: job, threads: threads, cells: cells, salt: salt, initialMap: initialMap,
      executableEntitlements: executableEntitlements, machine: machine
    ).process
  }

  /// `createProcess`, also saying why there is no process: `exhausted` when
  /// the kernel ran out of process slots or koids, otherwise the job refused.
  // Invariant: As `createProcess`.
  @_semantics("tarwin.context.any")
  func makeProcess<M: CallMachine>(
    in job: UnsafePointer<ObjectHeader>, threads: UnsafeMutableBufferPointer<ThreadSlot>,
    cells: UnsafeMutableBufferPointer<HandleCell>, salt: UInt8, initialMap: UInt64?,
    executableEntitlements: UInt64, machine: M
  ) -> (process: UnsafeMutablePointer<ProcessCallState>?, exhausted: Bool) {
    guard let jobSlot = unsafe jobSlot(of: job), jobHeaders[jobSlot].retainIfLive() else {
      return (nil, false)
    }
    var exhausted = true
    let space = unsafe self.space
    // The process is given the address the object space was bound to.
    let tasks = unsafe space.pointee.tasks
    var made: UnsafeMutablePointer<ProcessCallState>? = nil
    if let tasks = unsafe tasks, let slot = takeProcess() {
      if let header = unsafe ObjectHeader(
        source: space.pointee.koids.pointee, ownerJob: jobHeaders[jobSlot].koid,
        kind: TarwinKind.process, maximumRights: TarwinObjectRights.processObjectCeiling)
      {
        processHeaders.initialize(slot, to: header)
        treeLock.lock()
        exhausted = false
        if let key = jobSlots[jobSlot].key,
          let execution = unsafe ProcessExecution(
            header: UnsafePointer(processHeaders.address(slot)), job: key, tree: tree,
            slots: threads, cells: cells, salt: salt, initialMap: initialMap,
            executableEntitlements: executableEntitlements,
            registrationFootprint: Self.occupiedProcessRegistrationMemory)
        {
          directory.ofMember[execution.member.index] = slot
          unsafe directory.states.initialize(
            slot, to: ProcessCallState(execution: execution, tasks: tasks))
          unsafe processSlots[slot].threads = threads
          unsafe processSlots[slot].cells = cells
          processSlots[slot].job = jobSlot
          unsafe made = directory.states.address(slot)
        }
        treeLock.unlock()
      }
      if unsafe made == nil { freeProcess(slot) } else {
        liveProcesses.wrappingAdd(1, ordering: .relaxed)
      }
    }
    if unsafe made == nil, jobHeaders[jobSlot].release() == .destroy {
      unsafe destroyObject(space, machine, jobHeader(jobSlot))
    }
    return unsafe (made, made == nil && exhausted)
  }

  /// Admit a created thread to `process` (Tarwin §11.3). The record is
  /// pinned beside its thread object, made with the process's `member` and
  /// `jobKey`; the process keeps the object until the thread has stopped.
  /// Admission does not make the thread runnable.
  // Invariant: `process` is one of the space's pinned process states and
  // `thread` the caller's pinned record, both alive for the call.
  @_semantics("tarwin.context.any")
  public func join(
    _ thread: UnsafeMutablePointer<ThreadExecution>,
    to process: UnsafeMutablePointer<ProcessCallState>, qos: UInt8, realtimeEntitled: Bool
  ) -> ThreadAdmission {
    unsafe process.pointee.lock.lock()
    treeLock.lock()
    defer {
      treeLock.unlock()
      unsafe process.pointee.lock.unlock()
    }
    return unsafe process.pointee.execution.join(
      thread, qos: qos, realtimeEntitled: realtimeEntitled, tree: tree)
  }

  /// Undo the admission of a thread that was never started.
  // Invariant: `process` is one of the space's pinned process states.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func cancelJoin<M: CallMachine>(
    thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>, machine: M
  ) -> Bool {
    let space = unsafe self.space
    unsafe process.pointee.lock.lock()
    defer { unsafe process.pointee.lock.unlock() }
    return unsafe process.pointee.execution.cancelJoin(
      thread, retire: { unsafe destroyObject(space, machine, $0) })
  }

  /// Make an admitted thread with a launch record runnable (`Thread.start`).
  // Invariant: `process` is one of the space's pinned process states.
  @_semantics("tarwin.context.any")
  public func start(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe process.pointee.lock.lock()
    treeLock.lock()
    defer {
      treeLock.unlock()
      unsafe process.pointee.lock.unlock()
    }
    return unsafe process.pointee.execution.start(thread, tree: tree)
  }

  /// What the scheduler does with `thread` before it runs user code: let it
  /// run, hold it (its job is frozen, its process suspended or it is not
  /// runnable), or stop it for good (Tarwin §11.1, §11.5). The cost is the
  /// depth of the process's job.
  // Invariant: `process` is one of the space's pinned process states.
  @_semantics("tarwin.context.any")
  public func gate(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>)
    -> ThreadGate
  {
    // Invariant: `process` is one of the space's pinned process states.
    unsafe process.pointee.lock.lock()
    treeLock.lock()
    // Invariant: As above.
    let gate = unsafe process.pointee.execution.gate(thread, tree: tree)
    treeLock.unlock()
    // Invariant: As above.
    unsafe process.pointee.lock.unlock()
    return gate
  }

  /// The standing of `process` in the job tree (Tarwin §11.1): run, frozen
  /// or to terminate, with its job's jetsam band, I/O ceiling, CPU share, QoS
  /// ceiling and footprint limit as narrowed by every ancestor. This is what
  /// the work `CallMachine.kick` queues reads, outside the locks the kick ran
  /// under, to tell the memory package that a process is frozen or thawed
  /// (first in line for reclamation, §13.10), move it between jetsam bands,
  /// and give the scheduler and the request queues its share and ceiling.
  /// Nil once the process has left its job. The cost is the depth of the
  /// process's job.
  // Invariant: `process` is one of the space's pinned process states.
  @_semantics("tarwin.context.any")
  public func standing(of process: UnsafeMutablePointer<ProcessCallState>) -> ProcessStanding? {
    // The membership key is set once, when the process is made.
    let member = unsafe process.pointee.member
    treeLock.lock()
    let standing = tree.standing(member)
    treeLock.unlock()
    return standing
  }

  /// The acquire half of realtime-policy serialization, exposed only so a
  /// nonescaping call-layer composition can pass the bracket through a
  /// provider boundary without allocation. The caller already holds the tree
  /// lock; this leaf is taken beneath it only around the bounded mutation,
  /// never around a scheduler kick or object publication. Every acquire must
  /// have the exact paired release below in the same critical section, whose
  /// body mutates JobTree policy storage only and does not sleep, allocate or
  /// re-enter this space.
  @_semantics("tarwin.context.any")
  public func lockRealtimePolicySerialization() { realtimeLock.lock() }

  /// The exact paired release of `lockRealtimePolicySerialization`.
  @_semantics("tarwin.context.any")
  public func unlockRealtimePolicySerialization() { realtimeLock.unlock() }

  /// The job-side admission terms of a realtime reservation in `job`
  /// (Tarwin §12.3 rule 3), serialized against every replacement committed
  /// through this space. A scheduler platform calls this under its scheduler
  /// lock while forming `SchedulerThreadPlacement`; `realtimeLock` is the
  /// leaf job-accounting serialization inside that lock, so no lock-order
  /// inversion reaches the job tree or a process. Nil means the job key is
  /// stale or the old-reservation evidence cannot be true.
  // Invariant: `job` is the live membership key of the process whose thread
  // the scheduler is admitting or migrating, captured while that process is
  // alive. The tree lock is never taken here.
  @_semantics("tarwin.context.any")
  public func realtimeTerms(for job: JobKey, replacing old: UInt64 = 0) -> JobRealtimeTerms? {
    realtimeLock.lock()
    defer { realtimeLock.unlock() }
    return tree.realtimeTerms(for: job, replacing: old)
  }

  /// Run the scheduler's realtime-reservation mutation inside the job
  /// object's exact accounting transaction. The caller is the platform hook
  /// entered under the scheduler lock; this method's leaf lock serializes the
  /// validation, foreign mutation and commit as one cross-package edge.
  /// `mutation` must therefore perform only the already serialized scheduler
  /// mutation and must not re-enter this space or sleep. Its `commit` bit is
  /// the exact truth of whether scheduler state changed.
  // Invariant: as `realtimeTerms`; the closure is nonescaping and runs once
  // only after validation, beneath the leaf lock.
  @_semantics("tarwin.context.any")
  public func transactRealtimeReservation<Result>(
    in job: JobKey, replacing old: UInt64, with request: UInt64,
    mutation: () -> (result: Result, commit: Bool)
  ) -> Result? {
    realtimeLock.lock()
    defer { realtimeLock.unlock() }
    return tree.transactRealtimeReservation(old, with: request, in: job, mutation: mutation)
  }

  /// Direct exact replacement for compositions whose scheduler mutation and
  /// job accounting cannot fail independently. Cross-object realtime
  /// admission, replacement and teardown use `transactRealtimeReservation`.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func replaceRealtimeReservation(
    in job: JobKey, replacing old: UInt64, with request: UInt64
  ) -> Bool {
    realtimeLock.lock()
    defer { realtimeLock.unlock() }
    return tree.replaceRealtimeReservation(old, with: request, in: job)
  }

  /// Resolve the immutable job-accounting key of the scheduler thread object
  /// `thread`. This is the lookup half of the scheduler platform's deadline
  /// hooks: the thread pool's koid index makes resolution proportional to one
  /// fixed bucket chain rather than to thread population. The thread gate is
  /// released before any realtime accounting lock is taken.
  // Invariant: The caller uses the result only for a scheduler thread whose
  // lifetime it serializes; a stale or unknown thread has no job terms.
  @_semantics("tarwin.context.any")
  public func jobKey(ofThread thread: UInt64) -> JobKey? {
    guard let threads = unsafe threads else { return nil }
    return unsafe threads.pointee.jobKey(ofKoid: thread)
  }

  /// `realtimeTerms`, resolving the scheduler's thread koid to the exact job
  /// key its thread object was created with. Nil covers either an unknown or
  /// dead thread object and stale job-accounting evidence.
  @_semantics("tarwin.context.any")
  public func realtimeTerms(forThread thread: UInt64, replacing old: UInt64 = 0) -> JobRealtimeTerms? {
    guard let job = jobKey(ofThread: thread) else { return nil }
    return realtimeTerms(for: job, replacing: old)
  }

  /// `transactRealtimeReservation`, resolving the scheduler's thread koid at
  /// the same accounting boundary. The job key copy and the transaction are
  /// separately serialized; exactness comes from the platform hook's promise
  /// that the scheduler thread cannot complete its terminal reservation
  /// release concurrently with this replacement.
  @_semantics("tarwin.context.any")
  public func transactRealtimeReservation<Result>(
    forThread thread: UInt64, replacing old: UInt64, with request: UInt64,
    mutation: () -> (result: Result, commit: Bool)
  ) -> Result? {
    guard let job = jobKey(ofThread: thread) else { return nil }
    return transactRealtimeReservation(
      in: job, replacing: old, with: request, mutation: mutation)
  }

  /// `replaceRealtimeReservation`, resolving the scheduler's thread koid.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func replaceRealtimeReservation(
    forThread thread: UInt64, replacing old: UInt64, with request: UInt64
  ) -> Bool {
    guard let job = jobKey(ofThread: thread) else { return false }
    return replaceRealtimeReservation(in: job, replacing: old, with: request)
  }

  /// `thread` of `process` has stopped for good and nothing uses its stacks:
  /// its object signals `TERMINATED` and the process lets go of it. When it
  /// was the last thread, the process terminates (Tarwin §11.5). False when
  /// the process has no such thread. Nothing here sleeps: the packages that own
  /// the objects it closes are told and queue their own work.
  // Invariant: `process` is one of the space's pinned process states; the
  // kernel's reference keeps it until `settle` has finished it.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func threadStopped<M: CallMachine>(
    _ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>, code: Int64, machine: M
  ) -> Bool {
    let space = unsafe self.space
    unsafe process.pointee.lock.lock()
    treeLock.lock()
    // A thread object is not the task space's, so its destruction does not
    // come back for the tree lock.
    let stopped = unsafe process.pointee.execution.stopped(
      thread, code: code, tree: tree,
      notify: { unsafe publishSignals(space, machine, $0) },
      retire: { unsafe destroyObject(space, machine, $0) })
    treeLock.unlock()
    unsafe process.pointee.lock.unlock()
    if stopped {
      unsafe exceptions?.pointee.forget(.thread(threadKoid: thread), machine: machine)
      unsafe settle(process, machine: machine)
    }
    return stopped
  }

  /// The kernel ends `process` for `cause` (a crash nobody handled, memory
  /// exhaustion, a launch that failed; Tarwin §11.4, §11.5): its threads are
  /// told to stop, and a process with none terminates here. False when it
  /// was already exiting.
  // Invariant: `process` is one of the space's pinned process states, which
  // the caller keeps with a reference to its object.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func terminate<M: CallMachine>(
    _ process: UnsafeMutablePointer<ProcessCallState>, cause: TaskExit, machine: M
  ) -> Bool {
    unsafe process.pointee.lock.lock()
    treeLock.lock()
    let accepted = unsafe process.pointee.execution.requestExit(
      cause, tree: tree, stop: { unsafe machine.stop(thread: $0, of: process) })
    treeLock.unlock()
    unsafe process.pointee.lock.unlock()
    unsafe settle(process, machine: machine)
    return accepted
  }

  /// Terminate `process` if it is exiting and its last thread has stopped
  /// (Tarwin §11.5): every handle is closed, which cancels the operations
  /// made through them; the machine releases the process memory exactly
  /// once; its object signals `TERMINATED`; the process leaves its job,
  /// whose accounting is then updated, and so does each job this emptied
  /// for good; then the kernel's reference to the process and the process's
  /// reference to its job go. It happens once; the cost is the handles the
  /// process still held plus the depth of its job.
  // Invariant: `process` is one of the space's pinned process states, kept
  // by the kernel's reference, which is only released at the end here, once.
  @_semantics("tarwin.context.any")
  func settle<M: CallMachine>(_ process: UnsafeMutablePointer<ProcessCallState>, machine: M) {
    let space = unsafe self.space
    unsafe process.pointee.lock.lock()
    var retirement = unsafe KernelRetirement(
      space: space, process: process.pointee.koid, machine: machine)
    // The drain runs without the tree lock: a job it closes or destroys
    // takes that lock itself.
    let draining = unsafe process.pointee.execution.beginCleanup(
      invalidate: { retirement.invalidate($0) },
      retire: { unsafe destroyObject(space, machine, $0) },
      lastHandle: { retirement.lastHandleClosed(koid: $0, kind: $1) })
    guard draining else {
      unsafe process.pointee.lock.unlock()
      return
    }
    // Release the process memory after the handle drain and before the
    // object may publish TERMINATED. Claim the object cleanup edge while the
    // process lock still orders lifecycle state, then drop that lock across
    // the machine hook as its composition contract requires. The object
    // state stays `releasing` throughout the hook, so a nested or concurrent
    // settlement cannot claim the edge again; committing after the hook keeps
    // the once-only transition outside the memory owner's reentrant access.
    guard unsafe process.pointee.execution.beginCleanupMemory() else {
      unsafe process.pointee.lock.unlock()
      return
    }
    unsafe process.pointee.lock.unlock()
    unsafe machine.terminated(process: process)
    unsafe process.pointee.lock.lock()
    precondition(
      unsafe process.pointee.execution.commitCleanupMemory(),
      "process cleanup memory edge disappeared while its sole owner ran")
    treeLock.lock()
    let finished = unsafe process.pointee.execution.finishCleanupAfterMemory(
      tree: tree, notify: { unsafe publishSignals(space, machine, $0) },
      jobTerminated: { jobTerminated($0, machine: machine) })
    treeLock.unlock()
    unsafe process.pointee.lock.unlock()
    guard finished, let slot = unsafe processHeaders.slot(of: UnsafeRawPointer(process.pointee.header))
    else { return }
    // Its object and storage stay until the last handle does; memory release
    // has already committed in the cleanup order above.
    unsafe exceptions?.pointee.forget(
      .process(processKoid: processHeaders[slot].koid), machine: machine)
    let job = processSlots[slot].job
    if jobHeaders[job].release() == .destroy {
      unsafe destroyObject(space, machine, jobHeader(job))
    }
    if processHeaders[slot].release() == .destroy {
      unsafe destroyObject(space, machine, UnsafePointer(processHeaders.address(slot)))
    }
  }
}
