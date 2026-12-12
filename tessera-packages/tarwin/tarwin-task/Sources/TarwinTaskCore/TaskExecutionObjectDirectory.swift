/// Association-admission result for the fixed object/execution-owner
/// directory. The cases remain distinct because duplicate object evidence,
/// duplicate backing evidence, missing process composition and fixed-capacity
/// exhaustion have different machine remediation.
public enum TaskExecutionObjectAssociationOutcome: Equatable, Sendable {
  case associated
  /// A process or thread object identity of zero cannot name an object.
  case invalidObject
  /// The object identity already has an association. Kernel object identities
  /// are not reused, so this is composition corruption rather than a benign
  /// repeated admission.
  case duplicateObject
  /// The fixed execution-owner token already backs another live process
  /// association. A token may be reused only after that process association
  /// and every thread association beneath it have been withdrawn.
  case duplicateOwner
  /// A thread was offered before the process association that owns it.
  case unknownProcessOwner
  case capacityExhausted
}

/// Exact withdrawal result for one object/execution-owner association.
/// Mismatches are composition corruption, not object-authority or user-input
/// evidence: object kind and lifetime were decided before this directory was
/// consulted.
public enum TaskExecutionObjectDisassociationOutcome: Equatable, Sendable {
  case removed
  case unknownObject
  /// The object identity is associated with the other task object kind.
  case kindMismatch
  /// The process backing token or owning-process evidence does not match the
  /// association being withdrawn.
  case ownerMismatch
  /// A thread association references a process association that is already
  /// missing. The teardown ordering invariant has been broken.
  case ownerMissing
  /// A process still has thread associations naming its execution backing.
  /// The backing cannot retire while those associations would resolve to it.
  case threadsRemain
}

/// Fixed backing slot of `TaskExecutionObjectDirectory`. The directory uses
/// the slot intrusively; callers only allocate stable storage and never read
/// or mutate its fields directly.
public struct TaskExecutionObjectAssociationSlot {
  fileprivate var objectKoid: UInt64 = 0
  fileprivate var processObjectKoid: UInt64 = 0
  fileprivate var owner: UInt32 = 0
  fileprivate var kind: UInt8 = 0
  fileprivate var live = false
  fileprivate var threadAssociationCount: Int = 0
  fileprivate var objectIndexLeft = -1
  fileprivate var objectIndexRight = -1
  fileprivate var objectIndexParent = -1
  fileprivate var objectIndexPriority: UInt64 = 0
  fileprivate var ownerIndexLeft = -1
  fileprivate var ownerIndexRight = -1
  fileprivate var ownerIndexParent = -1
  fileprivate var ownerIndexPriority: UInt64 = 0
  fileprivate var nextFree = -1

  public init() {}
}

/// Fixed-capacity directory from never-reused process and thread object koids
/// to the machine slot that owns the corresponding process execution state.
///
/// The object owner proves object identity, lifetime and kind. This directory
/// owns only the later machine association: which fixed execution-owner slot
/// a pinned process or thread object names. It deliberately stores that slot
/// token rather than a pointer, so the composition can keep noncopyable
/// process execution lifecycles in its own pinned backing and can prove slot
/// retirement ordering independently of object lifetime.
///
/// Object lookup uses one intrusive mixed-identifier treap. A second intrusive
/// owner index admits each owner token to at most one live process without
/// scanning capacity. Thread associations copy the owner token from their
/// already admitted process association and count against it; a process owner
/// cannot retire while a thread association would still resolve to the same
/// backing. Job objects are absent by design: `JobTable` is already indexed by
/// the same never-reused job koids and remains the job-information owner.
///
/// Like the other fixed task-core tables, mutation and lookup are serialized
/// by the composition that pins the backing. The directory itself allocates
/// nothing, scans nothing and does not interpret scheduler, object-handle or
/// user-memory state.
public struct TaskExecutionObjectDirectory: ~Copyable {
  private static let kindProcess: UInt8 = 1
  private static let kindThread: UInt8 = 2

  private var slots: UnsafeMutableBufferPointer<TaskExecutionObjectAssociationSlot>
  private var objectIndexRoot = -1
  private var ownerIndexRoot = -1
  private var freeHead = -1
  public private(set) var occupiedCount = 0
  public private(set) var processCount = 0
  public private(set) var threadCount = 0

  /// Initialize the directory over caller-pinned fixed backing. Every slot is
  /// reset, so the same backing can be reused only when no prior association
  /// remains visible to another machine component.
  public init(storage: UnsafeMutableBufferPointer<TaskExecutionObjectAssociationSlot>) {
    slots = storage
    for index in slots.indices {
      slots[index] = TaskExecutionObjectAssociationSlot()
      slots[index].nextFree = index + 1 == slots.count ? -1 : index + 1
    }
    freeHead = slots.isEmpty ? -1 : 0
  }

  public var capacity: Int { slots.count }

  private static func indexPriority(_ id: UInt64) -> UInt64 {
    var mixed = id &* 0x9E37_79B9_7F4A_7C15
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }

  private func objectIndex(of koid: UInt64) -> Int? {
    guard koid != 0 else { return nil }
    var current = objectIndexRoot
    while current != -1 {
      if slots[current].objectKoid == koid { return current }
      current = koid < slots[current].objectKoid
        ? slots[current].objectIndexLeft : slots[current].objectIndexRight
    }
    return nil
  }

  private func ownerIndex(of owner: UInt32) -> Int? {
    var current = ownerIndexRoot
    while current != -1 {
      if slots[current].owner == owner { return current }
      current = owner < slots[current].owner
        ? slots[current].ownerIndexLeft : slots[current].ownerIndexRight
    }
    return nil
  }

  private mutating func rotateObjectUp(_ slot: Int) {
    let parent = slots[slot].objectIndexParent
    guard parent != -1 else {
      objectIndexRoot = slot
      return
    }
    let grandparent = slots[parent].objectIndexParent
    if slots[parent].objectIndexLeft == slot {
      let middle = slots[slot].objectIndexRight
      slots[slot].objectIndexRight = parent
      slots[parent].objectIndexLeft = middle
      if middle != -1 { slots[middle].objectIndexParent = parent }
    } else {
      let middle = slots[slot].objectIndexLeft
      slots[slot].objectIndexLeft = parent
      slots[parent].objectIndexRight = middle
      if middle != -1 { slots[middle].objectIndexParent = parent }
    }
    slots[parent].objectIndexParent = slot
    slots[slot].objectIndexParent = grandparent
    if grandparent == -1 {
      objectIndexRoot = slot
    } else if slots[grandparent].objectIndexLeft == parent {
      slots[grandparent].objectIndexLeft = slot
    } else {
      slots[grandparent].objectIndexRight = slot
    }
  }

  private mutating func insertObjectIndex(_ slot: Int, koid: UInt64) {
    slots[slot].objectIndexPriority = Self.indexPriority(koid)
    var parent = -1
    var current = objectIndexRoot
    while current != -1 {
      parent = current
      current = koid < slots[current].objectKoid
        ? slots[current].objectIndexLeft : slots[current].objectIndexRight
    }
    slots[slot].objectIndexParent = parent
    if parent == -1 {
      objectIndexRoot = slot
    } else if koid < slots[parent].objectKoid {
      slots[parent].objectIndexLeft = slot
    } else {
      slots[parent].objectIndexRight = slot
    }
    while slots[slot].objectIndexParent != -1,
      slots[slot].objectIndexPriority > slots[slots[slot].objectIndexParent].objectIndexPriority
    {
      rotateObjectUp(slot)
    }
  }

  private mutating func removeObjectIndex(_ slot: Int) {
    while slots[slot].objectIndexLeft != -1 || slots[slot].objectIndexRight != -1 {
      let left = slots[slot].objectIndexLeft
      let right = slots[slot].objectIndexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1
        || slots[left].objectIndexPriority >= slots[right].objectIndexPriority
      {
        child = left
      } else {
        child = right
      }
      rotateObjectUp(child)
    }
    let parent = slots[slot].objectIndexParent
    if parent == -1 {
      if objectIndexRoot == slot { objectIndexRoot = -1 }
    } else if slots[parent].objectIndexLeft == slot {
      slots[parent].objectIndexLeft = -1
    } else {
      slots[parent].objectIndexRight = -1
    }
    slots[slot].objectIndexLeft = -1
    slots[slot].objectIndexRight = -1
    slots[slot].objectIndexParent = -1
    slots[slot].objectIndexPriority = 0
  }

  private mutating func rotateOwnerUp(_ slot: Int) {
    let parent = slots[slot].ownerIndexParent
    guard parent != -1 else {
      ownerIndexRoot = slot
      return
    }
    let grandparent = slots[parent].ownerIndexParent
    if slots[parent].ownerIndexLeft == slot {
      let middle = slots[slot].ownerIndexRight
      slots[slot].ownerIndexRight = parent
      slots[parent].ownerIndexLeft = middle
      if middle != -1 { slots[middle].ownerIndexParent = parent }
    } else {
      let middle = slots[slot].ownerIndexLeft
      slots[slot].ownerIndexLeft = parent
      slots[parent].ownerIndexRight = middle
      if middle != -1 { slots[middle].ownerIndexParent = parent }
    }
    slots[parent].ownerIndexParent = slot
    slots[slot].ownerIndexParent = grandparent
    if grandparent == -1 {
      ownerIndexRoot = slot
    } else if slots[grandparent].ownerIndexLeft == parent {
      slots[grandparent].ownerIndexLeft = slot
    } else {
      slots[grandparent].ownerIndexRight = slot
    }
  }

  private mutating func insertOwnerIndex(_ slot: Int, owner: UInt32) {
    slots[slot].ownerIndexPriority = Self.indexPriority(UInt64(owner))
    var parent = -1
    var current = ownerIndexRoot
    while current != -1 {
      parent = current
      current = owner < slots[current].owner
        ? slots[current].ownerIndexLeft : slots[current].ownerIndexRight
    }
    slots[slot].ownerIndexParent = parent
    if parent == -1 {
      ownerIndexRoot = slot
    } else if owner < slots[parent].owner {
      slots[parent].ownerIndexLeft = slot
    } else {
      slots[parent].ownerIndexRight = slot
    }
    while slots[slot].ownerIndexParent != -1,
      slots[slot].ownerIndexPriority > slots[slots[slot].ownerIndexParent].ownerIndexPriority
    {
      rotateOwnerUp(slot)
    }
  }

  private mutating func removeOwnerIndex(_ slot: Int) {
    while slots[slot].ownerIndexLeft != -1 || slots[slot].ownerIndexRight != -1 {
      let left = slots[slot].ownerIndexLeft
      let right = slots[slot].ownerIndexRight
      let child: Int
      if left == -1 {
        child = right
      } else if right == -1
        || slots[left].ownerIndexPriority >= slots[right].ownerIndexPriority
      {
        child = left
      } else {
        child = right
      }
      rotateOwnerUp(child)
    }
    let parent = slots[slot].ownerIndexParent
    if parent == -1 {
      if ownerIndexRoot == slot { ownerIndexRoot = -1 }
    } else if slots[parent].ownerIndexLeft == slot {
      slots[parent].ownerIndexLeft = -1
    } else {
      slots[parent].ownerIndexRight = -1
    }
    slots[slot].ownerIndexLeft = -1
    slots[slot].ownerIndexRight = -1
    slots[slot].ownerIndexParent = -1
    slots[slot].ownerIndexPriority = 0
  }

  private mutating func takeFreeSlot() -> Int? {
    let slot = freeHead
    guard slot != -1 else { return nil }
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    return slot
  }

  private mutating func recycleSlot(_ slot: Int) {
    slots[slot] = TaskExecutionObjectAssociationSlot()
    slots[slot].nextFree = freeHead
    freeHead = slot
    occupiedCount -= 1
  }

  /// Resolve the execution-owner token of one pinned process object. Nil
  /// means the object has no live task execution association in this machine,
  /// including an object that is present but is a thread association.
  public func owner(forProcessObjectKoid koid: UInt64) -> UInt32? {
    guard let slot = objectIndex(of: koid), slots[slot].live,
      slots[slot].kind == Self.kindProcess
    else { return nil }
    return slots[slot].owner
  }

  /// Resolve the exact execution-owner and owning-process evidence of one
  /// pinned thread object. The owner token is always the owner of the thread's
  /// process, not independent thread backing, because process execution
  /// lifecycle owns every member registry. The process koid remains part of
  /// the result so a machine can prove that the selected lifecycle is the
  /// exact process under which the thread association was admitted.
  public func ownerEvidence(
    forThreadObjectKoid koid: UInt64
  ) -> (owner: UInt32, processObjectKoid: UInt64)? {
    guard let slot = objectIndex(of: koid), slots[slot].live,
      slots[slot].kind == Self.kindThread
    else { return nil }
    return (owner: slots[slot].owner, processObjectKoid: slots[slot].processObjectKoid)
  }

  /// Resolve the execution-owner token of one pinned thread object. Use
  /// `ownerEvidence(forThreadObjectKoid:)` when the machine also needs the
  /// exact owning-process proof for lifecycle validation.
  public func owner(forThreadObjectKoid koid: UInt64) -> UInt32? {
    ownerEvidence(forThreadObjectKoid: koid)?.owner
  }

  /// Admit the association of one process object to the fixed execution-owner
  /// token backing that exact process. `owner` is machine evidence, not an
  /// object or handle namespace value; zero is a valid fixed slot number.
  @discardableResult
  public mutating func associateProcess(
    objectKoid: UInt64, owner: UInt32
  ) -> TaskExecutionObjectAssociationOutcome {
    guard objectKoid != 0 else { return .invalidObject }
    guard objectIndex(of: objectKoid) == nil else { return .duplicateObject }
    guard ownerIndex(of: owner) == nil else { return .duplicateOwner }
    guard let slot = takeFreeSlot() else { return .capacityExhausted }
    slots[slot].objectKoid = objectKoid
    slots[slot].processObjectKoid = objectKoid
    slots[slot].owner = owner
    slots[slot].kind = Self.kindProcess
    slots[slot].live = true
    slots[slot].threadAssociationCount = 0
    insertObjectIndex(slot, koid: objectKoid)
    insertOwnerIndex(slot, owner: owner)
    occupiedCount += 1
    processCount += 1
    return .associated
  }

  /// Admit one thread object beneath the already associated process object
  /// that owns its execution lifecycle. Requiring the process association
  /// here is what makes later thread lookup indexed by object identity alone
  /// without scanning either processes or the threads of one process.
  @discardableResult
  public mutating func associateThread(
    objectKoid: UInt64, ownerProcessKoid: UInt64
  ) -> TaskExecutionObjectAssociationOutcome {
    guard objectKoid != 0, ownerProcessKoid != 0 else { return .invalidObject }
    guard objectIndex(of: objectKoid) == nil else { return .duplicateObject }
    guard let processSlot = objectIndex(of: ownerProcessKoid), slots[processSlot].live,
      slots[processSlot].kind == Self.kindProcess
    else { return .unknownProcessOwner }
    guard let slot = takeFreeSlot() else { return .capacityExhausted }
    slots[slot].objectKoid = objectKoid
    slots[slot].processObjectKoid = ownerProcessKoid
    slots[slot].owner = slots[processSlot].owner
    slots[slot].kind = Self.kindThread
    slots[slot].live = true
    insertObjectIndex(slot, koid: objectKoid)
    slots[processSlot].threadAssociationCount += 1
    occupiedCount += 1
    threadCount += 1
    return .associated
  }

  /// Withdraw the exact process association before its execution-owner token
  /// may back another process. The exact token is required input so teardown
  /// cannot remove a different live association through corruption or an
  /// accidental reuse edge. Every thread association beneath the process must
  /// already have been withdrawn.
  @discardableResult
  public mutating func dissociateProcess(
    objectKoid: UInt64, owner: UInt32
  ) -> TaskExecutionObjectDisassociationOutcome {
    guard let slot = objectIndex(of: objectKoid), slots[slot].live else { return .unknownObject }
    guard slots[slot].kind == Self.kindProcess else { return .kindMismatch }
    guard slots[slot].owner == owner else { return .ownerMismatch }
    guard slots[slot].threadAssociationCount == 0 else { return .threadsRemain }
    removeOwnerIndex(slot)
    removeObjectIndex(slot)
    recycleSlot(slot)
    processCount -= 1
    return .removed
  }

  /// Withdraw the exact thread association. The owning-process koid is part
  /// of the removal proof because object koid uniqueness alone does not prove
  /// that the machine's teardown edge is operating on the intended process
  /// composition.
  @discardableResult
  public mutating func dissociateThread(
    objectKoid: UInt64, ownerProcessKoid: UInt64
  ) -> TaskExecutionObjectDisassociationOutcome {
    guard let slot = objectIndex(of: objectKoid), slots[slot].live else { return .unknownObject }
    guard slots[slot].kind == Self.kindThread else { return .kindMismatch }
    guard slots[slot].processObjectKoid == ownerProcessKoid else { return .ownerMismatch }
    guard let processSlot = objectIndex(of: ownerProcessKoid), slots[processSlot].live,
      slots[processSlot].kind == Self.kindProcess
    else { return .ownerMissing }
    slots[processSlot].threadAssociationCount -= 1
    removeObjectIndex(slot)
    recycleSlot(slot)
    threadCount -= 1
    return .removed
  }
}
