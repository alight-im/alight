import TarwinObject

/// Trusted scheduling capabilities of one accelerator engine in one device
/// epoch (Tarwin.md section 22.11). The family and revision still come from
/// `GpuAdapterFamily`; this record adds only the two properties firmware may
/// claim for batching and power management. Both are exact hardware or
/// firmware facts, never preferences: without concurrent-work isolation a
/// batch may contain work of only one process/context ownership boundary, and
/// without exact execution-state preservation a power transition may not
/// suspend live execution.
public struct GpuAcceleratorScheduleFacts: Equatable {
  public let family: GpuAdapterFamily
  /// Exactly one engine bit, present in the family engine set.
  public let engine: UInt64
  /// Whether concurrent lanes keep per-process memory attribution and exact
  /// per-lane timeline completion attribution when ownership differs inside
  /// one firmware batch.
  public let isolatesConcurrentWork: Bool
  /// Whether firmware can freeze and restore executing work bit-exactly across
  /// a low-power state. Absence of this fact is not a defect; the driver then
  /// drains or explicitly fails work before power is removed.
  public let preservesExecutionState: Bool

  public init?(
    family: GpuAdapterFamily, engine: UInt64,
    isolatesConcurrentWork: Bool, preservesExecutionState: Bool
  ) {
    guard engine != 0, engine & (engine - 1) == 0, family.engines & engine == engine
    else { return nil }
    self.family = family
    self.engine = engine
    self.isolatesConcurrentWork = isolatesConcurrentWork
    self.preservesExecutionState = preservesExecutionState
  }
}

/// One item of accelerator work whose queue ownership and verified-program
/// ownership name the same live context. The queue, sequence and allocation
/// values are local ownership evidence copied from the queue that accepted the
/// command; they are not capabilities. The program proof is the verified
/// execution evidence. A malformed pairing never reaches firmware batching.
public struct GpuAcceleratorWorkProof: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let queue: UInt64
  public let sequence: UInt64
  public let operation: UInt64
  public let queueAllocation: UInt64
  public let priority: GpuQueuePriority
  public let program: UInt64
  public let programAllocation: UInt64
  public let engine: UInt64

  public init?(
    process: ProcessKey, context: UInt64, device: UInt64, slotEpoch: UInt64,
    queue: UInt64, sequence: UInt64, operation: UInt64, queueAllocation: UInt64,
    priority: GpuQueuePriority, program proof: GpuProgramProof
  ) {
    guard context != 0, device != 0, slotEpoch != 0, queue != 0, sequence != 0,
      queueAllocation != 0, operation != 0,
      operation & ~GpuOperationClass.validMask == 0,
      operation & (operation - 1) == 0,
      proof.process == process, proof.context == context, proof.device == device,
      proof.slotEpoch == slotEpoch, proof.operation == operation,
      proof.engine != 0, proof.engine & (proof.engine - 1) == 0
    else { return nil }
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.queue = queue
    self.sequence = sequence
    self.operation = operation
    self.queueAllocation = queueAllocation
    self.priority = priority
    program = proof.program
    programAllocation = proof.allocation
    engine = proof.engine
  }

  /// Pair one exact mediated-queue submission with the verified program the
  /// already validated private command bytes name. The private command bytes
  /// remain family evidence; this composition is the ownership evidence that
  /// firmware batching must not merge across a boundary it cannot isolate.
  public init?(submission: GpuMediatedSubmission, program proof: GpuProgramProof) {
    self.init(
      process: submission.process, context: submission.context,
      device: submission.device, slotEpoch: submission.slotEpoch,
      queue: submission.queue, sequence: submission.sequence,
      operation: submission.operation, queueAllocation: submission.allocation,
      priority: submission.priority, program: proof)
  }
}

/// Firmware completion evidence for one lane. Queue numbers are local object
/// identities, so queue and sequence alone are not attribution: the exact
/// owning process and context must accompany them. The batch ticket supplies
/// device and epoch identity; this record is a claim to validate, never proof
/// merely because its fields are nonzero.
public struct GpuAcceleratorCompletionEvidence: Equatable {
  public let process: ProcessKey
  public let context: UInt64
  public let queue: UInt64
  public let sequence: UInt64

  public init(process: ProcessKey, context: UInt64, queue: UInt64, sequence: UInt64) {
    self.process = process
    self.context = context
    self.queue = queue
    self.sequence = sequence
  }
}

/// Terminal ownership of one accelerator work item. The driver uses this exact
/// process/context/queue/sequence identity to complete or fail the timeline it
/// owns. A batch completion can therefore never become a successful timeline
/// transition for another client merely because both executed in firmware at
/// the same time.
public struct GpuAcceleratorWorkEvent: Equatable {
  public let batch: UInt64
  public let process: ProcessKey
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let queue: UInt64
  public let sequence: UInt64
  public let operation: UInt64
  public let queueAllocation: UInt64
  public let priority: GpuQueuePriority
  public let program: UInt64
  public let programAllocation: UInt64
  public let engine: UInt64
  public let terminal: GpuWorkTerminal
}

/// Fixed caller-owned storage of one batch slot. The registry owns the free
/// link and generation; all other fields are meaningful only while live.
public struct GpuAcceleratorBatchSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var phase: UInt8 = 0
  internal var faulted = false
  internal var itemCount = 0
  internal var outstanding = 0
  internal var liveHead: Int32 = -1
  internal var previousFormed: Int32 = -1
  internal var nextFormed: Int32 = -1

  public init() {}
}

/// Fixed caller-owned storage of one work lane inside a batch. Work slots are
/// hash-indexed by exact context/queue identity inside their batch, so
/// admitting, completing and faulting a lane do not scan other lanes or
/// unrelated scheduler history.
public struct GpuAcceleratorWorkSlot {
  internal var occupied = false
  internal var process: ProcessKey?
  internal var context: UInt64 = 0
  internal var device: UInt64 = 0
  internal var slotEpoch: UInt64 = 0
  internal var queue: UInt64 = 0
  internal var sequence: UInt64 = 0
  internal var operation: UInt64 = 0
  internal var queueAllocation: UInt64 = 0
  internal var priority = GpuQueuePriority.default
  internal var program: UInt64 = 0
  internal var programAllocation: UInt64 = 0
  internal var engine: UInt64 = 0
  internal var terminal: UInt8 = 0
  /// Intrusive link through exactly the occupied lanes of this batch. The
  /// link lets retirement visit live lanes without scanning the batch's whole
  /// fixed hash storage, most of which is empty for a small batch.
  internal var nextLive: Int32 = -1

  public init() {}
}

/// Fixed caller-owned ordering state for one serial queue with live
/// accelerator work. Live records form an intrusive AVL tree keyed by exact
/// context/queue identity because queue numbers are local object identities;
/// neither the tree links nor the free-list link are client input.
/// `highestSequence` is the newest queue-local sequence the scheduler has
/// admitted and not yet retired. It is ordering evidence, not completion
/// evidence.
public struct GpuAcceleratorQueueSlot {
  internal var occupied = false
  internal var context: UInt64 = 0
  internal var queue: UInt64 = 0
  internal var highestSequence: UInt64 = 0
  internal var lanes: Int32 = 0
  internal var left: Int32 = -1
  internal var right: Int32 = -1
  internal var parent: Int32 = -1
  internal var height: Int32 = 0
  internal var nextFree: Int32 = -1

  public init() {}

  internal var pristine: Bool {
    !occupied && context == 0 && queue == 0 && highestSequence == 0 && lanes == 0
      && left == -1 && right == -1 && parent == -1 && height == 0 && nextFree == -1
  }
}

/// Lifecycle state of one accelerator batch generation. `drained` means every
/// lane has published terminal ownership; non-execution references may still
/// be draining before `retire`.
public enum GpuAcceleratorBatchState: UInt8, Equatable {
  case formed = 1
  case executing = 2
  case suspended = 3
  case drained = 4
}

private let gpuAcceleratorBatchFormed: UInt8 = 1
private let gpuAcceleratorBatchExecuting: UInt8 = 2
private let gpuAcceleratorBatchSuspended: UInt8 = 3
private let gpuAcceleratorBatchDrained: UInt8 = 4

/// Power state of the accelerator scheduling composition. `quiescing` closes
/// admission while already executing work is allowed to finish. `suspended` and
/// `off` are entered only with positive preservation evidence for live
/// execution, or after execution drained or failed. `lost` is terminal for the
/// device epoch: every owned item receives failure exactly once.
public enum GpuAcceleratorPowerState: UInt8, Equatable {
  case running = 1
  case quiescing = 2
  case suspended = 3
  case off = 4
  case lost = 5
}

/// The result of presenting one piece of firmware completion evidence to an
/// accelerator batch. Evidence is accepted only while it can be attributed to
/// one exact unfinished lane of the live executing generation.
public enum GpuAcceleratorCompletionStatus: Equatable {
  /// The exact live item was found and its terminal event was published once.
  case published
  /// The batch is not executing, so no honest device completion can exist.
  case notExecuting
  /// The completion named no live item of the batch. The batch is faulted and
  /// must be drained for reset rather than accepting further evidence.
  case invalid
  /// The batch was already faulted.
  case faulted
  /// The ticket names no live batch generation.
  case unknownBatch
  /// The device epoch has already been lost.
  case lost
}

/// Firmware batching and power-management ownership for GPU, NPU and other
/// accelerator work (Tarwin.md section 22.11). This fixed-memory scheduler is
/// deliberately conservative about ordering: batches execute in formation
/// order and only one batch executes at a time on the engine. A batch may hold
/// at most one item from a serial queue, so firmware batching can parallelise
/// independent queues without reordering any queue. Family implementations
/// with hardware-ordered concurrent batching may build a wider family policy
/// above the same work proofs, but may not weaken these ownership checks.
///
/// The isolation rule is exact. When every item has the same process/context
/// ownership, their validated memory and timeline identities already share the
/// boundary. As soon as ownership differs, admission requires trusted
/// concurrent-work isolation facts. Completion evidence names exact queue and
/// sequence ownership; unmatched evidence faults the batch rather than
/// completing a neighbouring lane. Power loss publishes failure for every
/// unfinished item exactly once, so no client timeline is left indeterminate.
/// The composition forms lanes in the order it consumes their serial queues;
/// formation order is therefore queue order for every queue present in more
/// than one batch.
public struct GpuAcceleratorScheduler: ~Copyable {
  private static let indexMask: UInt64 = 0xfff
  private static let maximumGeneration: UInt64 = (1 << 48) - 1
  private static let tag: UInt64 = 0x4000_0000_0000_0000

  /// Trusted engine isolation and preservation facts supplied at construction.
  public let facts: GpuAcceleratorScheduleFacts
  private let batches: UnsafeMutableBufferPointer<GpuAcceleratorBatchSlot>
  private let items: UnsafeMutableBufferPointer<GpuAcceleratorWorkSlot>
  private let queues: UnsafeMutableBufferPointer<GpuAcceleratorQueueSlot>
  private let itemsPerBatch: Int
  private var freeHead: Int32 = -1
  private var queueRoot: Int32 = -1
  private var queueFreeHead: Int32 = -1
  /// Distinct serial queues with ordering state held by live batches.
  public private(set) var liveQueueCount = 0
  private var formedHead: Int32 = -1
  private var formedTail: Int32 = -1
  private var activeExecution: Int32 = -1
  /// Number of batch generations whose ownership has not retired.
  public private(set) var liveBatchCount = 0
  /// Current power state of this scheduling composition.
  public private(set) var power = GpuAcceleratorPowerState.running

  /// Empty fixed storage is mandatory. `items.count` is divided equally
  /// between batch slots, so the caller chooses both batch concurrency and the
  /// maximum lanes of one batch without a growing allocation. The item memory
  /// is hash storage inside each batch and is zeroed before a batch retires.
  /// `queues` bounds how many distinct serial queues may have live admitted
  /// work; queue lookup, admission and removal are logarithmic in that live
  /// set, never scans of retired scheduler history.
  public init?(
    batches: UnsafeMutableBufferPointer<GpuAcceleratorBatchSlot>,
    items: UnsafeMutableBufferPointer<GpuAcceleratorWorkSlot>,
    queues: UnsafeMutableBufferPointer<GpuAcceleratorQueueSlot>,
    facts: GpuAcceleratorScheduleFacts
  ) {
    guard !batches.isEmpty, batches.count <= 4096, !items.isEmpty,
      !queues.isEmpty, queues.count <= 4096,
      items.count % batches.count == 0, items.baseAddress != nil
    else { return nil }
    let lanes = items.count / batches.count
    guard lanes != 0 else { return nil }
    for index in batches.indices {
      let slot = batches[index]
      guard !slot.live, slot.generation == 0, slot.phase == 0, !slot.faulted,
        slot.itemCount == 0, slot.outstanding == 0, slot.liveHead == -1
      else { return nil }
    }
    for item in items where item.occupied || item.process != nil || item.context != 0
      || item.device != 0 || item.slotEpoch != 0 || item.queue != 0 || item.sequence != 0
      || item.operation != 0 || item.queueAllocation != 0 || item.program != 0
      || item.programAllocation != 0 || item.engine != 0 || item.terminal != 0
      || item.nextLive != -1 {
      return nil
    }
    for queue in queues where !queue.pristine { return nil }
    for index in batches.indices {
      batches[index].generation = 1
      batches[index].nextFree = index + 1 == batches.count ? -1 : Int32(index + 1)
    }
    self.batches = batches
    self.items = items
    self.queues = queues
    itemsPerBatch = lanes
    self.facts = facts
    freeHead = 0
    var queueIndex = queues.count
    while queueIndex != 0 {
      queueIndex -= 1
      queues[queueIndex].nextFree = Int32(queueIndex + 1 == queues.count ? -1 : queueIndex + 1)
    }
    queueFreeHead = 0
    if queues.count == 1 { queues[0].nextFree = -1 }
  }

  private static func ticket(generation: UInt64, index: Int) -> UInt64 {
    Self.tag | generation << 12 | UInt64(index)
  }

  private func unpack(_ ticket: UInt64) -> (index: Int, generation: UInt64)? {
    guard ticket != 0, ticket & 0xf000_0000_0000_0000 == Self.tag else { return nil }
    let index = Int(ticket & Self.indexMask)
    guard index < batches.count else { return nil }
    return (index, (ticket >> 12) & Self.maximumGeneration)
  }

  private func itemStorage(for batchIndex: Int) -> UnsafeMutableBufferPointer<GpuAcceleratorWorkSlot> {
    UnsafeMutableBufferPointer(
      start: items.baseAddress?.advanced(by: batchIndex * itemsPerBatch),
      count: itemsPerBatch)
  }

  private static func mixedHash(_ queue: UInt64) -> UInt64 {
    var value = queue
    value ^= value >> 33
    value &*= 0xff51_afd7_ed55_8ccd
    value ^= value >> 33
    value &*= 0xc4ce_b9fe_1a85_ec53
    value ^= value >> 33
    return value
  }

  private func hashIndex(context: UInt64, queue: UInt64) -> Int {
    let mixed = queue &* 0x9e37_79b9_7f4a_7c15
      ^ context &* 0xc2b2_ae3d_27d4_eb4f
    return Int(Self.mixedHash(mixed) % UInt64(itemsPerBatch))
  }

  private func lane(
    in batchIndex: Int, evidence: GpuAcceleratorCompletionEvidence
  ) -> Int? {
    let lanes = itemStorage(for: batchIndex)
    var index = hashIndex(context: evidence.context, queue: evidence.queue)
    for _ in 0..<itemsPerBatch {
      if !lanes[index].occupied { return nil }
      if lanes[index].process == evidence.process,
        lanes[index].context == evidence.context,
        lanes[index].queue == evidence.queue
      { return index }
      index = index + 1 == itemsPerBatch ? 0 : index + 1
    }
    return nil
  }

  private static func queueKeyBefore(
    context: UInt64, queue: UInt64, otherContext: UInt64, otherQueue: UInt64
  ) -> Bool {
    context != otherContext ? context < otherContext : queue < otherQueue
  }

  private func queueIndex(context: UInt64, queue: UInt64) -> Int? {
    var index = queueRoot
    while index >= 0 {
      let currentContext = queues[Int(index)].context
      let currentQueue = queues[Int(index)].queue
      if currentContext == context && currentQueue == queue { return Int(index) }
      index = Self.queueKeyBefore(
        context: context, queue: queue,
        otherContext: currentContext, otherQueue: currentQueue)
        ? queues[Int(index)].left : queues[Int(index)].right
    }
    return nil
  }

  private func queueHeight(_ index: Int32) -> Int32 {
    index >= 0 ? queues[Int(index)].height : 0
  }

  private mutating func updateQueueHeight(_ index: Int32) {
    queues[Int(index)].height = 1 + max(
      queueHeight(queues[Int(index)].left), queueHeight(queues[Int(index)].right))
  }

  private mutating func replaceQueueChild(of parent: Int32, old: Int32, new: Int32) {
    if parent == -1 {
      queueRoot = new
    } else if queues[Int(parent)].left == old {
      queues[Int(parent)].left = new
    } else {
      queues[Int(parent)].right = new
    }
  }

  private mutating func rotateQueueLeft(_ index: Int32) -> Int32 {
    let pivot = queues[Int(index)].right
    let moved = queues[Int(pivot)].left
    let parent = queues[Int(index)].parent
    queues[Int(pivot)].left = index
    queues[Int(pivot)].parent = parent
    queues[Int(index)].parent = pivot
    queues[Int(index)].right = moved
    if moved >= 0 { queues[Int(moved)].parent = index }
    replaceQueueChild(of: parent, old: index, new: pivot)
    updateQueueHeight(index)
    updateQueueHeight(pivot)
    return pivot
  }

  private mutating func rotateQueueRight(_ index: Int32) -> Int32 {
    let pivot = queues[Int(index)].left
    let moved = queues[Int(pivot)].right
    let parent = queues[Int(index)].parent
    queues[Int(pivot)].right = index
    queues[Int(pivot)].parent = parent
    queues[Int(index)].parent = pivot
    queues[Int(index)].left = moved
    if moved >= 0 { queues[Int(moved)].parent = index }
    replaceQueueChild(of: parent, old: index, new: pivot)
    updateQueueHeight(index)
    updateQueueHeight(pivot)
    return pivot
  }

  private mutating func rebalancedQueue(_ index: Int32) -> Int32 {
    updateQueueHeight(index)
    let balance = queueHeight(queues[Int(index)].left) - queueHeight(queues[Int(index)].right)
    if balance > 1 {
      let left = queues[Int(index)].left
      if queueHeight(queues[Int(left)].left) < queueHeight(queues[Int(left)].right) {
        _ = rotateQueueLeft(left)
      }
      return rotateQueueRight(index)
    }
    if balance < -1 {
      let right = queues[Int(index)].right
      if queueHeight(queues[Int(right)].left) > queueHeight(queues[Int(right)].right) {
        _ = rotateQueueRight(right)
      }
      return rotateQueueLeft(index)
    }
    return index
  }

  private mutating func rebalanceQueuesUpward(from start: Int32) {
    var index = start
    while index >= 0 {
      let repaired = rebalancedQueue(index)
      index = queues[Int(repaired)].parent
    }
  }

  /// Insert ordering state for a queue already proved absent, with capacity
  /// reserved by batch admission validation. The tree never allocates or
  /// rebuilds; its height stays logarithmic in live queues.
  private mutating func insertQueue(
    context: UInt64, queue: UInt64, sequence: UInt64
  ) -> Int {
    let index = Int(queueFreeHead)
    let next = queues[index].nextFree
    queues[index].occupied = true
    queues[index].context = context
    queues[index].queue = queue
    queues[index].highestSequence = sequence
    queues[index].lanes = 0
    queues[index].left = -1
    queues[index].right = -1
    queues[index].height = 1
    queues[index].nextFree = -1
    if queueRoot < 0 {
      queues[index].parent = -1
      queueRoot = Int32(index)
    } else {
      var parent: Int32 = -1
      var cursor = queueRoot
      while cursor >= 0 {
        parent = cursor
        cursor = Self.queueKeyBefore(
          context: context, queue: queue,
          otherContext: queues[Int(cursor)].context,
          otherQueue: queues[Int(cursor)].queue)
          ? queues[Int(cursor)].left : queues[Int(cursor)].right
      }
      queues[index].parent = parent
      if Self.queueKeyBefore(
        context: context, queue: queue,
        otherContext: queues[Int(parent)].context,
        otherQueue: queues[Int(parent)].queue)
      {
        queues[Int(parent)].left = Int32(index)
      } else {
        queues[Int(parent)].right = Int32(index)
      }
      rebalanceQueuesUpward(from: parent)
    }
    queueFreeHead = next
    liveQueueCount += 1
    return index
  }

  private func lowestQueue(from start: Int32) -> Int32 {
    var index = start
    while queues[Int(index)].left >= 0 { index = queues[Int(index)].left }
    return index
  }

  private mutating func transplantQueue(_ old: Int32, _ new: Int32) {
    let parent = queues[Int(old)].parent
    if new >= 0 { queues[Int(new)].parent = parent }
    replaceQueueChild(of: parent, old: old, new: new)
  }

  private mutating func removeQueueNode(_ index: Int) {
    let node = Int32(index)
    var repair: Int32 = -1
    let left = queues[index].left
    let right = queues[index].right
    if left < 0 || right < 0 {
      let child = left >= 0 ? left : right
      repair = queues[index].parent
      transplantQueue(node, child)
    } else {
      let successor = lowestQueue(from: right)
      if queues[Int(successor)].parent != node {
        repair = queues[Int(successor)].parent
        transplantQueue(successor, queues[Int(successor)].right)
        queues[Int(successor)].right = right
        queues[Int(right)].parent = successor
      } else {
        repair = successor
      }
      transplantQueue(node, successor)
      queues[Int(successor)].left = left
      queues[Int(left)].parent = successor
      queues[Int(successor)].height = queues[index].height
    }
    queues[index] = GpuAcceleratorQueueSlot()
    queues[index].nextFree = queueFreeHead
    queueFreeHead = node
    liveQueueCount -= 1
    if repair >= 0 { rebalanceQueuesUpward(from: repair) }
  }

  /// Drop one batch lane's queue-ordering reference. The high-water mark
  /// remains while any lane of that queue is still owned by a live batch;
  /// when the last reference leaves, completed ordering state leaves with it.
  /// A later admission can then never reorder work of this scheduler because
  /// none remains.
  private mutating func releaseQueueReference(context: UInt64, queue: UInt64) {
    guard let index = queueIndex(context: context, queue: queue) else { return }
    if queues[index].lanes > 1 {
      queues[index].lanes -= 1
    } else {
      removeQueueNode(index)
    }
  }

  /// Clear exactly the occupied lanes linked from one batch. Small batches do
  /// not scan the rest of their fixed hash storage, so lifecycle cost does not
  /// grow merely because the caller sized storage for a wide batch.
  private mutating func clearLanes(
    in batchIndex: Int, releaseQueueReferences: Bool
  ) {
    let lanes = itemStorage(for: batchIndex)
    var cursor = batches[batchIndex].liveHead
    while cursor >= 0 {
      let index = Int(cursor)
      let next = lanes[index].nextLive
      if releaseQueueReferences {
        releaseQueueReference(context: lanes[index].context, queue: lanes[index].queue)
      }
      lanes[index] = GpuAcceleratorWorkSlot()
      cursor = next
    }
    batches[batchIndex].liveHead = -1
  }

  private mutating func appendFormed(_ index: Int) {
    batches[index].previousFormed = formedTail
    batches[index].nextFormed = -1
    if formedTail >= 0 {
      batches[Int(formedTail)].nextFormed = Int32(index)
    } else {
      formedHead = Int32(index)
    }
    formedTail = Int32(index)
  }

  private mutating func removeFormed(_ index: Int) {
    let previous = batches[index].previousFormed
    let next = batches[index].nextFormed
    if previous >= 0 {
      batches[Int(previous)].nextFormed = next
    } else if formedHead == Int32(index) {
      formedHead = next
    }
    if next >= 0 {
      batches[Int(next)].previousFormed = previous
    } else if formedTail == Int32(index) {
      formedTail = previous
    }
    batches[index].previousFormed = -1
    batches[index].nextFormed = -1
  }

  /// Form one firmware batch from validated work proofs. Formation repeats the
  /// current entitlement query for every owning process through `entitled`;
  /// the callback is part of the kernel/driver composition and must resolve
  /// the process's current executable/job intersection, not creation-time
  /// proof state. All items must be one operation class on the same device,
  /// epoch and engine. Mixed process/context ownership is admitted only when
  /// the trusted facts prove concurrent-work isolation.
  ///
  /// One queue contributes at most one lane to a batch. This is what lets the
  /// scheduler execute batches in formation order without ever running two
  /// serially queued commands of that queue at once. The queue ordering index
  /// also refuses a sequence at or below the newest still-live admitted
  /// sequence of that queue, so a caller cannot silently form queue sequence
  /// two in one batch and queue sequence one in a later batch. Duplicate queue
  /// lanes, regressed sequences, stale epochs, foreign engines, mixed operation
  /// classes and unentitled owners publish no batch and leave no partial
  /// admission.
  public mutating func form(
    _ admissions: UnsafeBufferPointer<GpuAcceleratorWorkProof>,
    entitled: (ProcessKey, UInt64) -> Bool
  ) -> UInt64? {
    guard power == .running, !admissions.isEmpty, admissions.count <= itemsPerBatch,
      freeHead >= 0
    else { return nil }
    guard let first = admissions.first,
      first.device == facts.family.device, first.slotEpoch == facts.family.slotEpoch,
      first.engine == facts.engine,
      first.program != 0, first.programAllocation != 0
    else { return nil }
    var mixedOwnership = false
    for admission in admissions {
      guard admission.device == first.device, admission.slotEpoch == first.slotEpoch,
        admission.operation == first.operation, admission.engine == facts.engine,
        admission.program != 0, admission.programAllocation != 0,
        entitled(admission.process, admission.operation)
      else { return nil }
      if admission.process != first.process || admission.context != first.context {
        mixedOwnership = true
      }
    }
    guard !mixedOwnership || facts.isolatesConcurrentWork else { return nil }

    var absentQueues = 0
    for admission in admissions {
      if let index = queueIndex(context: admission.context, queue: admission.queue) {
        guard admission.sequence > queues[index].highestSequence else { return nil }
      } else {
        absentQueues += 1
      }
    }
    guard liveQueueCount + absentQueues <= queues.count else { return nil }

    let batchIndex = Int(freeHead)
    guard batches[batchIndex].generation < Self.maximumGeneration else { return nil }
    let lanes = itemStorage(for: batchIndex)
    var inserted = 0
    for admission in admissions {
      var index = hashIndex(context: admission.context, queue: admission.queue)
      var position: Int?
      for _ in 0..<itemsPerBatch {
        if lanes[index].occupied {
          if lanes[index].context == admission.context,
            lanes[index].queue == admission.queue
          { break }
        } else {
          position = index
          break
        }
        index = index + 1 == itemsPerBatch ? 0 : index + 1
      }
      guard let target = position, !lanes[target].occupied else {
        clearLanes(in: batchIndex, releaseQueueReferences: false)
        return nil
      }
      lanes[target].occupied = true
      lanes[target].process = admission.process
      lanes[target].context = admission.context
      lanes[target].device = admission.device
      lanes[target].slotEpoch = admission.slotEpoch
      lanes[target].queue = admission.queue
      lanes[target].sequence = admission.sequence
      lanes[target].operation = admission.operation
      lanes[target].queueAllocation = admission.queueAllocation
      lanes[target].priority = admission.priority
      lanes[target].program = admission.program
      lanes[target].programAllocation = admission.programAllocation
      lanes[target].engine = admission.engine
      lanes[target].nextLive = batches[batchIndex].liveHead
      batches[batchIndex].liveHead = Int32(target)
      inserted += 1
    }
    guard inserted == admissions.count else {
      clearLanes(in: batchIndex, releaseQueueReferences: false)
      return nil
    }
    for admission in admissions {
      if let index = queueIndex(context: admission.context, queue: admission.queue) {
        queues[index].highestSequence = admission.sequence
        queues[index].lanes += 1
      } else {
        let index = insertQueue(
          context: admission.context, queue: admission.queue,
          sequence: admission.sequence)
        queues[index].lanes = 1
      }
    }

    freeHead = batches[batchIndex].nextFree
    batches[batchIndex].live = true
    batches[batchIndex].phase = gpuAcceleratorBatchFormed
    batches[batchIndex].faulted = false
    batches[batchIndex].itemCount = admissions.count
    batches[batchIndex].outstanding = admissions.count
    appendFormed(batchIndex)
    liveBatchCount += 1
    return Self.ticket(generation: batches[batchIndex].generation, index: batchIndex)
  }

  /// The current lifecycle state of one exact batch ticket.
  public func state(of ticket: UInt64) -> GpuAcceleratorBatchState? {
    guard let unpacked = unpack(ticket), batches[unpacked.index].live,
      batches[unpacked.index].generation == unpacked.generation,
      let state = GpuAcceleratorBatchState(rawValue: batches[unpacked.index].phase)
    else { return nil }
    return state
  }

  /// Execute the oldest formed batch. Formation order is the scheduler's
  /// serialisation evidence: firmware may batch independent queues together,
  /// but may not overtake an older batch and thereby run two portions of one
  /// serial queue out of order. Only one batch is active on the engine.
  public mutating func execute(_ ticket: UInt64) -> Bool {
    guard power == .running, activeExecution < 0,
      let unpacked = unpack(ticket)
    else { return false }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation,
      batches[index].phase == gpuAcceleratorBatchFormed,
      !batches[index].faulted, formedHead == Int32(index)
    else { return false }
    removeFormed(index)
    batches[index].phase = gpuAcceleratorBatchExecuting
    activeExecution = Int32(index)
    return true
  }

  private func event(
    batch ticket: UInt64, lane: GpuAcceleratorWorkSlot, terminal: GpuWorkTerminal
  ) -> GpuAcceleratorWorkEvent? {
    guard let process = lane.process else { return nil }
    return GpuAcceleratorWorkEvent(
      batch: ticket, process: process, context: lane.context, device: lane.device,
      slotEpoch: lane.slotEpoch, queue: lane.queue, sequence: lane.sequence,
      operation: lane.operation, queueAllocation: lane.queueAllocation,
      priority: lane.priority, program: lane.program,
      programAllocation: lane.programAllocation, engine: lane.engine,
      terminal: terminal)
  }

  /// Complete one exact lane of the executing batch. Completion evidence must
  /// name the owning process, context, queue and sequence because queue numbers
  /// are local object identities. Evidence that names no live lane is never
  /// retried or coalesced: it faults the batch because firmware has lost the
  /// attribution needed to preserve timeline isolation. A successful completion
  /// is published only after the lane's
  /// ownership has been copied out and its terminal state recorded, so
  /// re-entrant driver completion handling cannot observe it as unfinished.
  /// The occupied slot remains until batch retirement; clearing it immediately
  /// would break open-addressed probes for lanes that hash behind it.
  public mutating func complete(
    batch ticket: UInt64, evidence: GpuAcceleratorCompletionEvidence,
    terminal: GpuWorkTerminal,
    publish: (GpuAcceleratorWorkEvent) -> Void
  ) -> GpuAcceleratorCompletionStatus {
    guard power != .lost else { return .lost }
    guard let unpacked = unpack(ticket) else { return .unknownBatch }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation
    else { return .unknownBatch }
    guard !batches[index].faulted else { return .faulted }
    guard batches[index].phase == gpuAcceleratorBatchExecuting,
      power == .running || power == .quiescing
    else { return .notExecuting }
    guard evidence.context != 0, evidence.queue != 0, evidence.sequence != 0,
      let laneIndex = lane(in: index, evidence: evidence),
      batches[index].outstanding != 0
    else {
      batches[index].faulted = true
      return .invalid
    }
    let lanes = itemStorage(for: index)
    guard lanes[laneIndex].sequence == evidence.sequence, lanes[laneIndex].terminal == 0,
      let output = event(batch: ticket, lane: lanes[laneIndex], terminal: terminal)
    else {
      batches[index].faulted = true
      return .invalid
    }
    lanes[laneIndex].terminal = terminal == .finished ? 1 : 2
    batches[index].outstanding -= 1
    if batches[index].outstanding == 0 {
      batches[index].phase = gpuAcceleratorBatchDrained
      if activeExecution == Int32(index) { activeExecution = -1 }
    }
    publish(output)
    return .published
  }

  private mutating func retireBatch(_ index: Int) {
    if batches[index].phase == gpuAcceleratorBatchFormed { removeFormed(index) }
    if activeExecution == Int32(index) { activeExecution = -1 }
    let generation = batches[index].generation
    batches[index] = GpuAcceleratorBatchSlot()
    batches[index].generation = generation
    liveBatchCount -= 1
    if generation < Self.maximumGeneration {
      batches[index].generation = generation + 1
      batches[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      batches[index].nextFree = -1
    }
  }

  /// Fail every still-unfinished lane of one batch exactly once. Positive
  /// terminal evidence already published is not rewritten. Lanes carry exact
  /// validated ownership, so failure attribution is independent of the order
  /// in which firmware evidence may have faulted the batch.
  private mutating func failLanes(
    batchIndex index: Int, publish: (GpuAcceleratorWorkEvent) -> Void
  ) -> Int {
    let ticket = Self.ticket(generation: batches[index].generation, index: index)
    let lanes = itemStorage(for: index)
    var published = 0
    var cursor = batches[index].liveHead
    while cursor >= 0 {
      let laneIndex = Int(cursor)
      cursor = lanes[laneIndex].nextLive
      guard lanes[laneIndex].terminal == 0 else { continue }
      lanes[laneIndex].terminal = 2
      if batches[index].outstanding != 0 { batches[index].outstanding -= 1 }
      if let output = event(batch: ticket, lane: lanes[laneIndex], terminal: .failed) {
        published += 1
        publish(output)
      }
    }
    return published
  }

  /// Fail every still-unfinished lane of one batch exactly once, clear its
  /// fixed lanes and retire its generation. This is used only by terminal
  /// power loss, after which no batch reference can execute again.
  private mutating func failLanesAndRetire(
    batchIndex index: Int, publish: (GpuAcceleratorWorkEvent) -> Void
  ) -> Int {
    let published = failLanes(batchIndex: index, publish: publish)
    clearLanes(in: index, releaseQueueReferences: true)
    retireBatch(index)
    return published
  }

  /// Fail every unfinished lane of one batch exactly once and remove its
  /// scheduling ownership. Positive terminal evidence already published is
  /// not rewritten; lanes still owned by the batch receive `.failed`. The
  /// drained batch remains live until `retire` proves that non-execution
  /// references have drained, preserving the same removal discipline as a
  /// normally completed batch. The callback performs the driver's exact
  /// timeline failure transition for each owning client.
  @discardableResult
  public mutating func drainForReset(
    _ ticket: UInt64, publish: (GpuAcceleratorWorkEvent) -> Void
  ) -> Int {
    guard let unpacked = unpack(ticket) else { return 0 }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation,
      batches[index].phase == gpuAcceleratorBatchFormed
        || batches[index].phase == gpuAcceleratorBatchExecuting
        || batches[index].phase == gpuAcceleratorBatchSuspended
    else { return 0 }
    if batches[index].phase == gpuAcceleratorBatchFormed { removeFormed(index) }
    if activeExecution == Int32(index) { activeExecution = -1 }
    let published = failLanes(batchIndex: index, publish: publish)
    batches[index].phase = gpuAcceleratorBatchDrained
    return published
  }

  /// Retire a fully drained batch after every non-execution reference the
  /// driver attached to it has drained. Execution ownership is already gone
  /// when the batch reaches this point; the callback guards scanout, capture,
  /// family bookkeeping and any other lifetime the surrounding composition
  /// attached to the batch. It is polled only after the ticket has resolved
  /// to a live drained batch with no execution lanes outstanding, never for
  /// a malformed, stale or still executing ticket.
  public mutating func retire(_ ticket: UInt64, referencesDrained: () -> Bool) -> Bool {
    guard let unpacked = unpack(ticket) else { return false }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation,
      batches[index].phase == gpuAcceleratorBatchDrained,
      batches[index].outstanding == 0,
      referencesDrained()
    else { return false }
    clearLanes(in: index, releaseQueueReferences: true)
    retireBatch(index)
    return true
  }

  /// Close admission for a managed power transition. Already executing work
  /// may still complete; formed batches remain owned queueing evidence.
  public mutating func beginQuiesce() -> Bool {
    guard power == .running else { return false }
    power = .quiescing
    return true
  }

  /// Enter a low-power state. A live executing batch can cross the transition
  /// only into `.suspended`, and only when the trusted family facts and the
  /// current firmware evidence both say execution state was frozen exactly.
  /// `.off` has no execution context to resume, so live work must drain or be
  /// explicitly failed before power removal. Formed but unexecuted batches are
  /// not device state and remain isolated ownership records across the transition.
  public mutating func finishQuiesce(
    target: GpuAcceleratorPowerState, executionStatePreserved: Bool
  ) -> Bool {
    guard power == .quiescing, target == .suspended || target == .off else { return false }
    if activeExecution >= 0 {
      let index = Int(activeExecution)
      guard target == .suspended,
        facts.preservesExecutionState, executionStatePreserved,
        batches[index].phase == gpuAcceleratorBatchExecuting
      else { return false }
      batches[index].phase = gpuAcceleratorBatchSuspended
    }
    power = target
    return true
  }

  /// Resume the same device epoch after a managed power state. An epoch change
  /// is recovery, not power resumption, and must use reset draining instead.
  public mutating func resume(slotEpoch currentEpoch: UInt64) -> Bool {
    guard power == .suspended || power == .off,
      currentEpoch == facts.family.slotEpoch
    else { return false }
    if activeExecution >= 0 {
      let index = Int(activeExecution)
      guard batches[index].phase == gpuAcceleratorBatchSuspended else { return false }
      batches[index].phase = gpuAcceleratorBatchExecuting
    }
    power = .running
    return true
  }

  /// Terminal unexpected power loss for this device epoch. The active batch is
  /// drained first, then formed batches in the same formation order in which
  /// they would have executed. Since a serial queue can have only one lane in
  /// a batch and batches execute in formation order, this failure order never
  /// publishes a later queue sequence before its earlier owned work. Positive
  /// completion evidence already published is not rewritten. Every batch
  /// generation retires; the scheduler never attempts in-place retry after
  /// power loss, and a driver reconstructs replacement work only under a fresh
  /// device epoch.
  @discardableResult
  public mutating func powerLost(_ publish: (GpuAcceleratorWorkEvent) -> Void) -> Int {
    guard power != .lost else { return 0 }
    power = .lost
    var published = 0
    if activeExecution >= 0 {
      published += failLanesAndRetire(batchIndex: Int(activeExecution), publish: publish)
    }
    while formedHead >= 0 {
      published += failLanesAndRetire(batchIndex: Int(formedHead), publish: publish)
    }
    for index in batches.indices where batches[index].live {
      clearLanes(in: index, releaseQueueReferences: true)
      retireBatch(index)
    }
    formedHead = -1
    formedTail = -1
    activeExecution = -1
    return published
  }
}
