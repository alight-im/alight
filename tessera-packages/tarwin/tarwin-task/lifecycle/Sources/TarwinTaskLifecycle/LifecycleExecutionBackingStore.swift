import TarwinSync
import TarwinTaskCore

/// Fixed backing slot of `LifecycleTaskExecutionBackingStorage`. The storage
/// uses the slot intrusively; the composition only allocates stable storage
/// and never reads or mutates its fields directly.
///
/// The slot holds a pointer to one pinned `ProcessExecutionLifecycle` rather
/// than the value: the lifecycle is noncopyable machine backing owned by the
/// composition, so the store cannot carry it inline without taking over an
/// ownership and pinning decision that belongs to the composition. A nil
/// pointer in a live slot is composition corruption and resolves as absent
/// backing rather than dereferenced.
public struct LifecycleTaskExecutionBackingSlot {
  fileprivate var lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>?
  fileprivate var objectKoid: UInt64 = 0
  fileprivate var live = false
  fileprivate var nextFree = -1

  public init() {}
}

/// Process admission result for the execution backing store. The admitted
/// owner token is the fixed slot index backing the process; it remains the
/// process's execution-owner evidence for the whole association and may back
/// another process only after exact withdrawal.
public enum LifecycleBackingProcessAdmission: Equatable, Sendable {
  case admitted(owner: UInt32)
  /// A process object identity of zero cannot name an object.
  case invalidObject
  /// The object identity already has a live association. Kernel object
  /// identities are not reused, so this is composition corruption.
  case duplicateObject
  /// The lifecycle pointer does not name the object identity being admitted.
  /// The directory and the execution backing would otherwise disagree about
  /// which object the pinned lifecycle serves.
  case lifecycleObjectMismatch
  case capacityExhausted
}

/// Thread admission result for the execution backing store. Thread backing is
/// always its process's owner slot, so admission carries no independent owner
/// token.
public enum LifecycleBackingThreadAdmission: Equatable, Sendable {
  case admitted
  case invalidObject
  case duplicateObject
  /// The thread was offered before the process association that owns it, or
  /// the named process association is not live backing of this store.
  case unknownProcessOwner
  case capacityExhausted
}

/// Pinned machine storage backing lifecycle task-object information
/// resolution: fixed process-execution owner slots, the object/execution-owner
/// directory and the serialization both are accessed under.
///
/// The composition owns and pins the noncopyable `ProcessExecutionLifecycle`
/// values, the `JobTable` and every storage buffer; this store owns the
/// association between them. One `KernelSpinLock` serializes owner lookup,
/// slot admission and withdrawal and the job table. The critical sections are
/// exactly the bounded operations the resolution contract permits: index
/// walks, fixed-slot reads and canonical serialization into fixed kernel
/// scratch. No closure entered under this lock copies to user memory, waits
/// or faults intentionally, so a non-sleeping gate is the correct primitive —
/// the same choice `TaskLifecycleRegistry` makes for its own fixed-section
/// evidence.
///
/// Owner tokens are fixed slot indexes. Admission copies the never-reused
/// process object koid into both the slot and the directory, and withdrawal
/// removes the directory association before the slot is recycled inside the
/// same critical section, so no lookup can observe an owner token whose
/// association is already gone and a recycled token can never resolve a stale
/// association. Lookup cost is one object-treap walk plus one indexed slot
/// read; it never scans live population.
public struct LifecycleTaskExecutionBackingStorage: ~Copyable {
  private var slots: UnsafeMutableBufferPointer<LifecycleTaskExecutionBackingSlot>
  private let directory: UnsafeMutablePointer<TaskExecutionObjectDirectory>
  private let jobs: UnsafeMutablePointer<JobTable>
  private let gate = KernelSpinLock()
  private var freeHead = -1

  /// Initialize the store over caller-pinned fixed backing. `slotStorage`
  /// bounds the number of simultaneously live process backing slots.
  /// `directory` and `jobs` name the object/execution-owner directory and the
  /// job table the composition pins for the machine's whole lifetime. The
  /// directory stays composition-pinned rather than store-owned because
  /// object-information resolution consumes it as a separate borrowing
  /// parameter beside the backing capability; the store mutates it only
  /// inside its own gate, so the association and the slot state remain one
  /// atomic piece of machine evidence.
  @unsafe public init(
    slotStorage: UnsafeMutableBufferPointer<LifecycleTaskExecutionBackingSlot>,
    directory: UnsafeMutablePointer<TaskExecutionObjectDirectory>,
    jobs: UnsafeMutablePointer<JobTable>
  ) {
    slots = slotStorage
    for index in unsafe slots.indices {
      unsafe slots[index] = LifecycleTaskExecutionBackingSlot()
      unsafe slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
    self.directory = directory
    self.jobs = jobs
  }

  public var processCapacity: Int { unsafe slots.count }

  /// Admit one process execution lifecycle beneath its never-reused process
  /// object koid. The lifecycle must already carry that exact koid: the store
  /// refuses a mismatch rather than admitting association evidence that would
  /// later resolve to the wrong object. Admission is atomic with the slot
  /// allocation, so a concurrent lookup never observes a live slot whose
  /// directory association is missing nor an association without backing.
  @discardableResult
  public mutating func admitProcess(
    objectKoid: UInt64,
    lifecycle: UnsafeMutablePointer<ProcessExecutionLifecycle>
  ) -> LifecycleBackingProcessAdmission {
    gate.lock()
    defer { gate.unlock() }
    guard objectKoid != 0 else { return .invalidObject }
    guard unsafe lifecycle.pointee.processObjectKoid == objectKoid else {
      return .lifecycleObjectMismatch
    }
    let slotIndex = freeHead
    guard slotIndex != -1 else { return .capacityExhausted }
    let owner = UInt32(slotIndex)
    switch unsafe directory.pointee.associateProcess(objectKoid: objectKoid, owner: owner) {
    case .associated:
      break
    case .invalidObject:
      return .invalidObject
    case .duplicateObject, .duplicateOwner, .unknownProcessOwner:
      return .duplicateObject
    case .capacityExhausted:
      return .capacityExhausted
    }
    freeHead = unsafe slots[slotIndex].nextFree
    unsafe slots[slotIndex].nextFree = -1
    unsafe slots[slotIndex].lifecycle = lifecycle
    unsafe slots[slotIndex].objectKoid = objectKoid
    unsafe slots[slotIndex].live = true
    return .admitted(owner: owner)
  }

  /// Admit one thread object beneath its already admitted owning process.
  /// Thread associations copy the process owner inside the directory, so a
  /// later lookup by thread object alone resolves the exact process backing
  /// without scanning either the slot table or the process's thread
  /// population.
  @discardableResult
  public mutating func admitThread(
    objectKoid: UInt64,
    ownerProcessKoid: UInt64
  ) -> LifecycleBackingThreadAdmission {
    gate.lock()
    defer { gate.unlock() }
    switch unsafe directory.pointee.associateThread(objectKoid: objectKoid, ownerProcessKoid: ownerProcessKoid) {
    case .associated:
      return .admitted
    case .invalidObject:
      return .invalidObject
    case .duplicateObject, .duplicateOwner:
      return .duplicateObject
    case .unknownProcessOwner:
      return .unknownProcessOwner
    case .capacityExhausted:
      return .capacityExhausted
    }
  }

  /// Withdraw the exact thread association before its machine teardown
  /// completes. The exact directory outcome is preserved because withdrawal
  /// mismatches are composition corruption with machine remediation, never
  /// user-input or object-lifetime evidence.
  @discardableResult
  public mutating func withdrawThread(
    objectKoid: UInt64,
    ownerProcessKoid: UInt64
  ) -> TaskExecutionObjectDisassociationOutcome {
    gate.lock()
    defer { gate.unlock() }
    return unsafe directory.pointee.dissociateThread(objectKoid: objectKoid, ownerProcessKoid: ownerProcessKoid)
  }

  /// Withdraw the exact process association and recycle its owner slot. The
  /// directory withdrawal is ordered before the slot recycle inside one
  /// critical section, so no lookup can observe the owner token backing a
  /// process whose association is already gone; the token cannot back another
  /// process until every thread association beneath it has been withdrawn and
  /// this withdrawal has completed.
  @discardableResult
  public mutating func withdrawProcess(
    objectKoid: UInt64,
    owner: UInt32
  ) -> TaskExecutionObjectDisassociationOutcome {
    gate.lock()
    defer { gate.unlock() }
    let outcome = unsafe directory.pointee.dissociateProcess(objectKoid: objectKoid, owner: owner)
    guard outcome == .removed else { return outcome }
    let slotIndex = Int(owner)
    guard unsafe slotIndex < slots.count, unsafe slots[slotIndex].live,
      unsafe slots[slotIndex].objectKoid == objectKoid
    else { return .ownerMismatch }
    unsafe slots[slotIndex] = LifecycleTaskExecutionBackingSlot()
    unsafe slots[slotIndex].nextFree = freeHead
    freeHead = slotIndex
    return .removed
  }

  /// Serialized access to one live process lifecycle by owner token. Nil
  /// means the token is outside the fixed table, names a free slot or names a
  /// slot whose pinned lifecycle is absent — all missing live backing rather
  /// than malformed input.
  fileprivate func withProcessLifecycle<R>(
    owner: UInt32,
    _ body: (borrowing ProcessExecutionLifecycle) -> R
  ) -> R? {
    gate.lock()
    defer { gate.unlock() }
    let index = Int(owner)
    guard unsafe index < slots.count, unsafe slots[index].live,
      let lifecycle = unsafe slots[index].lifecycle
    else { return nil }
    return unsafe body(lifecycle.pointee)
  }

  /// Serialized access to the pinned job table.
  fileprivate func withJobTable<R>(
    _ body: (borrowing JobTable) -> R
  ) -> R {
    gate.lock()
    defer { gate.unlock() }
    return unsafe body(jobs.pointee)
  }

  /// Serialized mutable access to the live process lifecycle owning one
  /// thread object and the job table whose accounting it composes. Directory
  /// lookup, owner-slot validation, exact generation validation,
  /// execution-state staging, job ceiling or ledger mutation and the
  /// caller-supplied scheduler transaction all remain beneath this one gate,
  /// so withdrawal cannot interpose between association lookup and mutation.
  /// Unlike the read capability used by object-information staging, this
  /// edge is for owner-composed control mutations. The supplied scheduler
  /// mutation is the scheduler owner's inner serialized state change. The
  /// caller enters scheduler serialization before this backing edge; the
  /// mutation is forbidden from re-entering that public scheduler edge or
  /// lifecycle/job ownership. Lifecycle/job backing therefore always nests beneath
  /// scheduler serialization in one machine-wide lock order. The closure
  /// still never copies to user memory, waits, faults intentionally or
  /// mutates object authority.
  fileprivate func withMutatingProcessLifecycle<R>(
    forThreadObjectKoid objectKoid: UInt64,
    _ body: (inout ProcessExecutionLifecycle, inout JobTable, UInt64) -> R
  ) -> R? {
    gate.lock()
    defer { gate.unlock() }
    guard let evidence = unsafe directory.pointee.ownerEvidence(forThreadObjectKoid: objectKoid)
    else { return nil }
    let index = Int(evidence.owner)
    guard unsafe index < slots.count, unsafe slots[index].live,
      let lifecycle = unsafe slots[index].lifecycle
    else { return nil }
    return unsafe body(&lifecycle.pointee, &jobs.pointee, evidence.processObjectKoid)
  }

  /// Serialized mutable access to the live process lifecycle named directly
  /// by one process object. The directory lookup and indexed owner-slot check
  /// are the same atomic association evidence as thread-object lookup; the
  /// only difference is that a process association already names its exact
  /// object identity, so no separate owning-process proof needs to be carried
  /// into the closure.
  fileprivate func withMutatingProcessLifecycle<R>(
    forProcessObjectKoid objectKoid: UInt64,
    _ body: (inout ProcessExecutionLifecycle, inout JobTable) -> R
  ) -> R? {
    gate.lock()
    defer { gate.unlock() }
    guard let owner = unsafe directory.pointee.owner(forProcessObjectKoid: objectKoid)
    else { return nil }
    let index = Int(owner)
    guard unsafe index < slots.count, unsafe slots[index].live,
      unsafe slots[index].objectKoid == objectKoid,
      let lifecycle = unsafe slots[index].lifecycle
    else { return nil }
    return unsafe body(&lifecycle.pointee, &jobs.pointee)
  }
}

/// Copyable machine capability to one pinned
/// `LifecycleTaskExecutionBackingStorage`. This is the production conformance
/// of `LifecycleTaskExecutionBacking`: synchronization is the storage's gate,
/// so the closure runs with owner serialization held and returns before any
/// fault-recoverable user copy begins. The capability is plain machine
/// evidence; it allocates nothing, scans nothing and outlives the pinned
/// storage never.
public struct LifecycleTaskExecutionBackingStore: LifecycleTaskExecutionBacking,
  LifecycleTaskProcessMutationBacking
{
  private let storage: UnsafeMutablePointer<LifecycleTaskExecutionBackingStorage>

  @unsafe public init(
    storage: UnsafeMutablePointer<LifecycleTaskExecutionBackingStorage>
  ) {
    self.storage = storage
  }

  @_semantics("tarwin.context.any")
  public func withProcessLifecycle<R>(
    owner: UInt32,
    _ body: (borrowing ProcessExecutionLifecycle) -> R
  ) -> R? {
    unsafe storage.pointee.withProcessLifecycle(owner: owner, body)
  }

  @_semantics("tarwin.context.any")
  public func withJobTable<R>(
    _ body: (borrowing JobTable) -> R
  ) -> R {
    unsafe storage.pointee.withJobTable(body)
  }

  @_semantics("tarwin.context.any")
  public func withMutatingProcessLifecycle<R>(
    forThreadObjectKoid objectKoid: UInt64,
    _ body: (inout ProcessExecutionLifecycle, inout JobTable, UInt64) -> R
  ) -> R? {
    unsafe storage.pointee.withMutatingProcessLifecycle(
      forThreadObjectKoid: objectKoid, body)
  }

  @_semantics("tarwin.context.any")
  public func withMutatingProcessLifecycle<R>(
    forProcessObjectKoid objectKoid: UInt64,
    _ body: (inout ProcessExecutionLifecycle, inout JobTable) -> R
  ) -> R? {
    unsafe storage.pointee.withMutatingProcessLifecycle(
      forProcessObjectKoid: objectKoid, body)
  }
}
