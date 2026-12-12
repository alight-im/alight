import Synchronization
import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

/// The thread space's bookkeeping for one thread object; its header and its
/// record are in the parallel slabs at the same index.
public struct ThreadPoolSlot: ~Copyable {
  // Handed to the epoch reclaimer when the thread object is destroyed.
  fileprivate var node = EpochRetired()
  // Under the space's gate. Besides the free chain, every occupied slot is
  // linked into the koid bucket selected by its immutable object name. The
  // bucket heads live in the fixed slots themselves: bucket count is pool
  // capacity, so lookup follows kernel-issued koid distribution rather than
  // scanning unrelated threads and needs no allocation or separate index
  // array. `indexed` distinguishes a never-published or retired slot whose
  // chain links have already been withdrawn.
  fileprivate var nextFree = -1
  fileprivate var koidHead = -1
  fileprivate var nextKoid = -1
  fileprivate var indexed = false
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The result of minting one unpublished thread object.
enum ThreadMintOutcome {
  case minted(Int)
  case ownerTerminated
  case unavailable
}

/// What `CallMachine.prepareThread` found.
public enum ThreadPreparation: Equatable {
  case ready
  /// The stack, its guard or the thread control block is not what Tarwin
  /// §11.3 requires.
  case invalidArgument
  /// No memory for the shadow stack, the kernel stack or the context.
  case outOfMemory
}

/// The scheduling a thread is asked to run under (Tarwin §12.1, §12.3).
public enum ThreadPolicy: Equatable {
  /// A QoS class, 0 to 5; 5 selects the deadline class for a thread that
  /// already holds a reservation.
  case qos(UInt8)
  /// A deadline reservation, in nanoseconds.
  case realtime(period: UInt64, computation: UInt64, constraint: UInt64)
}

/// The kernel's thread objects (Tarwin §11.3): a fixed pool the composition
/// sizes at boot, each a header with its `ThreadExecution` beside it.
///
/// Nothing is allocated, and no operation's cost grows with the number of
/// threads: a thread is found from its header address by arithmetic, and a
/// scheduler thread is found from its never-reused koid through fixed bucket
/// chains stored in the slots themselves. Kernel-issued monotonic koids are
/// distributed across those buckets rather than chosen adversarially by
/// userspace. A destroyed thread's slot waits out the object space's read
/// epoch before it is reused (Tarwin §9.3). A thread object is kept by its
/// handles and, from admission until the thread has stopped, by its process.
@safe
public struct KernelThreadSpace: ~Copyable, @unchecked Sendable {
  let space: UnsafePointer<KernelObjectSpace>
  private let slots: PinnedSlab<ThreadPoolSlot>
  private let headers: PinnedSlab<ObjectHeader>
  private let records: PinnedSlab<ThreadExecution>
  private let gate = KernelSpinLock(class: .callThreadGate)
  private let freeHead = Atomic<Int>(0)
  private let live = Atomic<Int>(0)

  /// The three slabs are the caller's, of equal counts, pinned for the life
  /// of the space and reached only through it; they may be uninitialized.
  /// `space` outlives this value, which the task space is told of with
  /// `KernelTaskSpace.bind(threads:)`.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    space: UnsafePointer<KernelObjectSpace>,
    threadSlots: UnsafeMutableBufferPointer<ThreadPoolSlot>,
    threadHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    threadRecords: UnsafeMutableBufferPointer<ThreadExecution>
  ) {
    guard let slots = unsafe PinnedSlab(threadSlots), let headers = unsafe PinnedSlab(threadHeaders),
      let records = unsafe PinnedSlab(threadRecords), headers.count == slots.count,
      records.count == slots.count
    else { return nil }
    unsafe self.space = space
    self.slots = slots
    self.headers = headers
    self.records = records
    for slot in 0..<slots.count {
      slots.initialize(slot, to: ThreadPoolSlot())
      slots[slot].nextFree = slot + 1 < slots.count ? slot + 1 : -1
    }
  }

  /// Thread objects that exist: created and not yet handed back to the pool.
  public var threadCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }

  /// Fixed storage beside one thread object's header: its pool slot and the
  /// pinned execution record created with it. The object header itself is
  /// added by `ObjectLifetime.createAccountedHeader`; together they are the
  /// complete memory an admitted thread object charges to its owning job for
  /// exactly the object's lifetime (Tarwin §§9.1, 11.3, 13.13).
  private static var accountedThreadObjectBytes: UInt64 {
    @_semantics("tarwin.context.any")
    get { UInt64(MemoryLayout<ThreadPoolSlot>.stride + MemoryLayout<ThreadExecution>.stride) }
  }

  @_semantics("tarwin.context.any")
  private func take() -> Int? {
    gate.lock()
    defer { gate.unlock() }
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else { return nil }
    freeHead.store(slots[slot].nextFree, ordering: .relaxed)
    return slot
  }

  @_semantics("tarwin.context.any")
  private func free(_ slot: Int) {
    gate.lock()
    slots[slot].nextFree = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
    live.wrappingSubtract(1, ordering: .relaxed)
  }

  /// Publish `slot` in the fixed koid index. The header must already carry
  /// its immutable koid; the slot is still unpublished to userspace, but the
  /// index is object-storage evidence rather than a capability.
  // Invariant: `slot` is occupied, initialized and not already indexed.
  @_semantics("tarwin.context.any")
  private func indexKoid(_ slot: Int) {
    gate.lock()
    let bucket = Int(headers[slot].koid % UInt64(slots.count))
    slots[slot].nextKoid = slots[bucket].koidHead
    slots[bucket].koidHead = slot
    slots[slot].indexed = true
    gate.unlock()
  }

  /// Withdraw `slot` from the fixed koid index, if it was published there.
  /// Missing chain evidence is internal corruption, but destruction remains
  /// fail-closed: the slot is marked unindexed either way so a later lookup
  /// cannot admit it.
  // Invariant: `slot` is one of the fixed pool slots; its header storage is
  // pinned for the life of the space.
  @_semantics("tarwin.context.any")
  private func unindexKoid(_ slot: Int) {
    gate.lock()
    guard slots[slot].indexed else {
      gate.unlock()
      return
    }
    let bucket = Int(headers[slot].koid % UInt64(slots.count))
    if slots[bucket].koidHead == slot {
      slots[bucket].koidHead = slots[slot].nextKoid
    } else {
      var cursor = slots[bucket].koidHead
      while cursor != -1 {
        let next = slots[cursor].nextKoid
        if next == slot {
          slots[cursor].nextKoid = slots[slot].nextKoid
          break
        }
        cursor = next
      }
    }
    slots[slot].nextKoid = -1
    slots[slot].indexed = false
    gate.unlock()
  }

  // Invariant: `slot` is a thread slot whose header is initialized.
  @_semantics("tarwin.context.any")
  func header(_ slot: Int) -> UnsafePointer<ObjectHeader> {
    unsafe UnsafePointer(headers.address(slot))
  }

  // Invariant: `slot` is a thread slot whose record `mint` initialized.
  @_semantics("tarwin.context.any")
  func record(_ slot: Int) -> UnsafeMutablePointer<ThreadExecution> {
    unsafe records.address(slot)
  }

  /// A fresh thread object of `process`, with its record, admitted nowhere
  /// and named by no handle. The caller owns its one reference in `.minted`.
  /// `.ownerTerminated` means the process's job subtree already refuses new
  /// execution for lifecycle reasons; `.unavailable` is fixed pool, koid or
  /// memory-capacity exhaustion.
  // Invariant: `space` is the pinned object space the initializer was given;
  // `process` is a pinned process state the caller keeps alive. The slot is
  // this caller's alone until it publishes the header.
  @_semantics("tarwin.context.any")
  func mint(for process: UnsafeMutablePointer<ProcessCallState>) -> ThreadMintOutcome {
    // A pool that is empty may only be waiting for readers to leave.
    guard let slot = unsafe take() ?? space.pointee.afterReaders({ take() }) else {
      return .unavailable
    }
    live.wrappingAdd(1, ordering: .relaxed)
    guard let tasks = unsafe space.pointee.tasks else {
      free(slot)
      return .unavailable
    }
    var ownerTerminated = false
    guard
      let header = unsafe tasks.pointee.createAccountedObjectHeader(
        for: process.pointee.member, ownerJob: process.pointee.job, kind: TarwinKind.thread,
        maximumRights: TarwinObjectRights.threadCreated,
        additionalBytes: Self.accountedThreadObjectBytes, ownerTerminated: &ownerTerminated)
    else {
      free(slot)
      return ownerTerminated ? .ownerTerminated : .unavailable
    }
    headers.initialize(slot, to: header)
    guard
      let record = unsafe ThreadExecution(
        header: UnsafePointer(headers.address(slot)), process: process.pointee.member,
        job: process.pointee.jobKey)
    else {
      discardUnpublished(slot)
      return .unavailable
    }
    records.initialize(slot, to: record)
    indexKoid(slot)
    return .minted(slot)
  }

  /// Release an unpublished thread object's creator reference and reverse its
  /// accounted memory immediately: no lookup or epoch reader can have seen it.
  // Invariant: `slot` was minted and its header initialized; it has never been
  // published to a handle, process registry or object index.
  @_semantics("tarwin.context.any")
  private func discardUnpublished(_ slot: Int) {
    unindexKoid(slot)
    guard headers[slot].release() == .destroy else { return }
    if let tasks = unsafe space.pointee.tasks {
      unsafe tasks.pointee.reclaimObjectMemory(of: headers[slot])
    }
    free(slot)
  }

  /// A minted thread that nothing else has seen goes straight back to the
  /// pool: no lookup can hold it.
  @_semantics("tarwin.context.any")
  func unmint(_ slot: Int) {
    discardUnpublished(slot)
  }

  /// Whether `header` is one of the space's thread objects.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  /// The record beside a thread object, or nil when the header is not one of
  /// the space's threads. The caller holds a reference to the object.
  // Invariant: The address is only located in the slab; the reference keeps
  // the slot, whose record `mint` initialized, from being recycled.
  @_semantics("tarwin.context.any")
  func record(of header: UnsafePointer<ObjectHeader>) -> UnsafeMutablePointer<ThreadExecution>? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    return unsafe records.address(slot)
  }

  /// The immutable job-accounting key of the live thread object named
  /// `koid`, copied beneath the pool gate. Nil means no live thread object in
  /// this space has that exact never-reused name. Fixed storage remains
  /// pinned after destruction, so a concurrent retire cannot make the copy
  /// unsafe; a caller that uses the key for scheduler accounting must already
  /// serialize the scheduler thread's lifetime against that retire edge.
  // Invariant: The gate is a leaf. No object or process lock is acquired.
  @_semantics("tarwin.context.any")
  func jobKey(ofKoid koid: UInt64) -> JobKey? {
    guard slots.count != 0 else { return nil }
    gate.lock()
    defer { gate.unlock() }
    var cursor = slots[Int(koid % UInt64(slots.count))].koidHead
    while cursor != -1 {
      if slots[cursor].indexed, headers[cursor].koid == koid {
        return unsafe records.address(cursor).pointee.job
      }
      cursor = slots[cursor].nextKoid
    }
    return nil
  }

  /// The last reference to `header` has gone. True when it was one of the
  /// space's threads; its slot waits for the read epoch.
  // Invariant: The address is only located in the slab. A slot's node is
  // handed to the reclaimer exactly once, here, when its object's reference
  // count reached zero, and is not touched again until `reclaimed`.
  @_semantics("tarwin.context.any")
  func retire(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    unindexKoid(slot)
    // The node is the slot's first stored property, at offset zero.
    unsafe space.pointee.reclaimer.retire(
      UnsafeMutableRawPointer(slots.address(slot)).assumingMemoryBound(to: EpochRetired.self))
    return true
  }

  /// The reclaimer hands back a node no reader can reach any more.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  func reclaimed(_ node: UnsafeRawPointer) {
    guard let slot = unsafe slots.slot(of: node) else { return }
    // The final object-reference transition happened before retirement, and
    // this is the exact storage-reclamation edge after every handle reader
    // has left. Reversing the charge here is exactly once: the header's
    // reclamation bit is its own evidence even if the slot cannot yet be
    // reused for another reason.
    if let tasks = unsafe space.pointee.tasks {
      unsafe tasks.pointee.reclaimObjectMemory(of: headers[slot])
    }
    free(slot)
  }
}

extension KernelTaskContext: ThreadCreationContext {
  /// The initial control block is user input, copied once by the provider
  /// before validation. The machine's fault-recoverable primitive is the
  /// only access; a fault is the call's InvalidArgument through the provider.
  // Invariant: `destination` is the provider's 64-byte kernel scratch.
  public mutating func readThreadControlBlock(
    at address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard destination.count == 64 else { return false }
    return unsafe copyBytesFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }

  /// The new thread runs at its creator's QoS, lowered to the job's ceiling
  /// and never realtime: a reservation is not inherited.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised; the thread space is the one bound to `tasks`. The minted
  // header and record are this call's until the handle is installed.
  public mutating func createThread(_ launch: ThreadLaunch) -> ThreadCreateOutcome {
    guard let threads = unsafe tasks.pointee.threads else { return .outOfMemory }
    switch unsafe threads.pointee.mint(for: process) {
    case .minted(let slot): return admit(slot, launch: launch, qos: nil, handle: true, start: false)
    case .ownerTerminated: return .badState
    case .unavailable: return .outOfMemory
    }
  }

  /// Give the minted thread in `slot` its stacks and machine context, admit
  /// it to the calling process and, as asked, name it by a handle and make
  /// it runnable: one step under the process's lock, so no other thread sees
  /// a thread that is admitted and not yet what the call promised. `qos` nil
  /// is the creator's class lowered to the job's ceiling; a given class has
  /// been checked against the ceiling by the caller. The creator's reference
  /// ends here whatever the outcome; a thread that was not created is known
  /// to nothing afterwards. Without a handle the outcome carries name 0.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised; the thread space is the one bound to `tasks`. The minted
  // header and record are this call's until the thread is admitted.
  mutating func admit(
    _ slot: Int, launch: ThreadLaunch, qos asked: UInt8?, handle: Bool, start: Bool
  ) -> ThreadCreateOutcome {
    let machine = self.machine
    let process = unsafe self.process
    let space = unsafe tasks.pointee.space
    guard let threads = unsafe tasks.pointee.threads else { return .outOfMemory }
    let header = unsafe threads.pointee.header(slot)
    let record = unsafe threads.pointee.record(slot)
    unsafe record.pointee.armLaunch(launch)
    let prepared = unsafe machine.prepareThread(header, launch: launch, of: process)
    guard prepared == .ready else {
      unsafe threads.pointee.unmint(slot)
      return prepared == .invalidArgument ? .invalidArgument : .outOfMemory
    }
    let koid = unsafe header.pointee.koid
    let creator = thread
    let rights = TarwinObjectRights.threadCreated
    let outcome: ThreadCreateOutcome = withCallerLocked { execution, tree in
      var qos = asked ?? execution.threadQos(creator) ?? 2
      // An inherited class is never realtime. A class that was asked for was
      // checked against the ceiling by the caller; a ceiling lowered since
      // caps it, as it caps the job's running threads.
      if asked == nil, qos > 4 { qos = 4 }
      if let policy = tree.policy(execution.job), qos > policy.maxQos { qos = policy.maxQos }
      switch unsafe execution.join(record, qos: qos, realtimeEntitled: false, tree: tree) {
      case .added: break
      case .quota: return .quotaExceeded
      case .noSpace: return .outOfMemory
      case .invalid, .denied: return .badState
      }
      var name: UInt64 = 0
      if handle {
        execution.applyHandlePolicy(tree: tree)
        switch execution.withHandlesWriter({ unsafe $0.install(header, rights: rights) }) {
        case .installed(let installed): name = installed
        case .limit:
          // The creator's reference outlives this, so nothing is retired here.
          _ = unsafe execution.cancelJoin(koid, retire: { _ in })
          return .quotaExceeded
        case .invalidHandle, .accessDenied:
          _ = unsafe execution.cancelJoin(koid, retire: { _ in })
          return .badState
        }
      }
      if start {
        // Nothing but this call has seen the thread, so it is still created
        // and starts unless the process began to exit after the join.
        guard execution.start(koid, tree: tree) else {
          if handle {
            // The handle's reference goes to the creator's, which outlives this.
            _ = execution.withHandlesWriter { unsafe $0.close(name) { _ in } }
          }
          _ = unsafe execution.cancelJoin(koid, retire: { _ in })
          return .badState
        }
        unsafe machine.started(thread: koid, of: process)
      }
      return .created(name)
    }
    if case .created = outcome {
    } else {
      unsafe machine.discardThread(koid, of: process)
    }
    // The creator's reference ends: the handle and the process keep a thread
    // that was created, and nothing keeps one that was not.
    if unsafe header.pointee.release() == .destroy {
      unsafe destroyObject(space, machine, header)
    }
    return outcome
  }

  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. The grant holds a reference to the thread object until
  // the body has returned.
  public mutating func startThread(named name: UInt64) -> ThreadStartOutcome {
    let machine = self.machine
    let process = unsafe self.process
    let found: ObjectLookup<Bool> = withOwnThread(named: name, need: TarwinRights.manage) {
      execution, tree, koid in
      guard execution.start(koid, tree: tree) else { return false }
      unsafe machine.started(thread: koid, of: process)
      return true
    }
    switch found {
    case .value(let started): return started ? .started : .badState
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    }
  }

  /// Resolve a thread handle of the caller and run `body` on the caller's
  /// process under its lock and the tree lock. A thread handle cannot leave
  /// its process (it is never given `Transfer`), so the thread is one of
  /// the caller's or is gone; the process's own registry says which.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. The header is read while the grant holds its reference.
  @_semantics("tarwin.context.any")
  func withOwnThread<R>(
    named name: UInt64, need: UInt64,
    _ body: (inout ProcessExecution, borrowing JobTree, UInt64) -> R
  ) -> ObjectLookup<R> {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let reader = unsafe process.pointee.reader
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: TarwinKind.thread, need: need)
    }
    switch consume found {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let koid = unsafe grant.header.pointee.koid
      let value = withCallerLocked { body(&$0, $1, koid) }
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return .value(value)
    }
  }
}

extension KernelTaskContext: ThreadManagementContext {
  /// A thread that has stopped, or that its process no longer holds, is
  /// `badState`; so is killing a thread that never started or was already
  /// killed. The QoS ceiling of the job is checked before the entitlement,
  /// and both before the scheduler is asked.
  // Invariant: `process` is the pinned storage the initializer was promised.
  public mutating func applyThread(
    named name: UInt64, need: UInt64, operation: ThreadOperation
  ) -> ThreadApplyLookup {
    let machine = self.machine
    let process = unsafe self.process
    let found: ObjectLookup<ThreadApplyResult> = withOwnThread(named: name, need: need) {
      execution, tree, koid in
      let policy: ThreadPolicy
      switch operation {
      case .kill:
        guard execution.requestStop(koid) else { return .badState }
        unsafe machine.stop(thread: koid, of: process)
        return .ok
      case .setQos(let qos):
        guard let narrow = UInt8(exactly: qos), narrow <= 5 else { return .denied }
        policy = .qos(narrow)
      case .setRealtime(let period, let computation, let constraint):
        policy = .realtime(period: period, computation: computation, constraint: constraint)
      }
      guard execution.acceptsPolicy(koid), let limits = tree.policy(execution.job) else {
        return .badState
      }
      let qos: UInt8
      if case .qos(let asked) = policy { qos = asked } else { qos = 5 }
      guard qos <= limits.maxQos else { return .denied }
      if qos == 5 {
        guard execution.permitsEntitlement(TarwinEntitlement.schedulingRealtime, tree: tree) else {
          return .notEntitled
        }
      }
      let applied = unsafe machine.apply(policy, toThread: koid, of: process)
      if applied == .ok { _ = execution.setRequestedQos(qos, id: koid) }
      return applied
    }
    switch found {
    case .value(let result): return .applied(result)
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    }
  }
}
