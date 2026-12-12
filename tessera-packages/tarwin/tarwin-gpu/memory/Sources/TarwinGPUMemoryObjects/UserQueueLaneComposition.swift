import TarwinGPU
import TarwinKMetal

/// Why memory-backed publication of one user-mode command queue lane was
/// refused. These are exact composition failures, not client wire errors.
public enum GpuKMetalUserQueueLaneRefusal: Equatable {
  /// The trusted ring pair, KMetal context, memory admissions, operation
  /// mask or frozen priority do not describe the same queue generation.
  case wrongComposition
  /// The fixed lane table had no free generation slot. The final ticket
  /// generation is usable exactly once and is never recycled into a ticket
  /// whose generation would overflow the lane ticket's high bits.
  case laneCapacity
  /// Memory lifetime publication failed; its exact direction and reason are
  /// preserved. Nothing was visible to the device or command queue table.
  case memory(GpuKMetalQueuePairRefusal)
  /// The command queue table refused admission after the memory references
  /// were published. Those references were consumed again before this answer
  /// became visible.
  case queueAdmission
}

/// The lane and command-queue tickets of one successful publication. The
/// queue ticket is needed by execution admission because the execution engine
/// keys per-queue state by `KMetalCommandQueue`. The lane ticket owns the
/// close and drain boundary: closing the queue directly in
/// `KMetalCommandQueueTable` would bypass the memory lifetime release and is
/// not a valid use of this composition.
public struct GpuKMetalUserQueueLaneAdmission: Equatable {
  public let lane: GpuKMetalUserQueueLane
  public let queue: KMetalCommandQueue

  internal init(lane: GpuKMetalUserQueueLane, queue: KMetalCommandQueue) {
    self.lane = lane
    self.queue = queue
  }
}

/// The result of publishing one memory-backed user-mode command queue lane.
public enum GpuKMetalUserQueueLanePublication: Equatable {
  case published(GpuKMetalUserQueueLaneAdmission)
  case refused(GpuKMetalUserQueueLaneRefusal)

  public var admission: GpuKMetalUserQueueLaneAdmission? {
    guard case .published(let admission) = self else { return nil }
    return admission
  }
}

/// A client reference to one lane of a `GpuKMetalUserQueueLaneTable`. It is
/// local fixed-table evidence, never a kernel capability or cross-epoch
/// identity.
public struct GpuKMetalUserQueueLane: Equatable {
  internal let raw: UInt64
}

/// Caller-owned storage of one user-mode command queue lane generation.
@safe
public struct GpuKMetalUserQueueLaneSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var closed = false
  internal var memoryLeaseInvalid = false
  internal var queue: KMetalCommandQueue? = nil
  internal var lease: GpuKMetalQueuePairLease? = nil

  public init() {}

  internal var pristine: Bool {
    generation == 0 && nextFree == 0 && !live && !closed && !memoryLeaseInvalid
      && queue == nil && lease == nil
  }
}

/// The result of closing a lane's client admission.
public enum GpuKMetalUserQueueLaneClose: Equatable {
  /// Admission ended at once. Ordered queue drain and memory lifetime
  /// release remain outstanding.
  case draining
  /// Not a live open lane of this composition.
  case refused
}

/// Progress of one lane through command queue teardown and memory release.
public enum GpuKMetalUserQueueLaneDrainProgress: Equatable {
  /// The first incomplete command queue teardown step.
  case pending(KMetalCommandQueueDrainStep)
  /// The command queue generation retired and both ring memory references
  /// were consumed in the same serialized boundary. Only now may the ring
  /// allocation bytes be reused.
  case released
  /// Not a closing lane of this composition.
  case refused
  /// The command queue generation retired, but the lane's memory lease no
  /// longer resolved exactly. The lane remains pinned as composition
  /// corruption evidence rather than pretending memory ownership was
  /// released; this answer means the trusted owner consumed or replaced the
  /// accountant tickets outside the lane boundary.
  case memoryLeaseInvalid
}

/// Fixed ownership of user-mode command queue lanes joined to memory
/// lifetime accounting (Tarwin.md section 22.8 rules 5 and 7 with section
/// 22.7 rule 2).
///
/// `GpuUserQueue.validatePair` proves the two ring directions and their
/// context authority; `publishQueuePairMemory` proves and references their
/// charged memory; `KMetalCommandQueueTable` proves queue admission and the
/// ordered device drain. None of those three boundaries can by itself keep
/// all three lifetimes together. This table is that composition point. A
/// lane publishes memory first, creates the command queue generation second
/// and records both in fixed storage before anything can be executed. If
/// queue admission fails, the memory pair lease is consumed before refusal
/// becomes visible. If memory publication fails, no command queue slot is
/// consumed.
///
/// Teardown is the inverse ownership boundary rather than a second memory
/// release path. Closing ends admission at once. `advanceDrain` delegates
/// every ordered device and mapping step to the command queue table; only
/// when that table answers `.released` does the same serialized call consume
/// the submission and completion memory references. An incomplete drain
/// therefore never releases ring backing, and a memory lease refusal never
/// masquerades as successful queue teardown.
///
/// The table is fixed storage owned and serialized by the adapter driver. It
/// is noncopyable because a copied free list or count would split ownership of
/// the shared slots and could retire one memory lease twice. Every operation
/// of one lane must name the same command-queue table and memory accountant
/// that published it; substituting another owner is outside the composition,
/// exactly as substituting another object table would be. Lane lookup,
/// publication, close and use accounting are direct-index or free-list
/// operations; none scans live lanes, allocations or commands.
@safe
public struct GpuKMetalUserQueueLaneTable: ~Copyable {
  private static let indexBits: UInt64 = 20
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<GpuKMetalUserQueueLaneSlot>
  private var freeHead: Int32 = -1
  public private(set) var count = 0

  /// Construct the lane table over unused pinned storage. Every slot begins
  /// at generation one so ticket zero never denotes a valid lane.
  // Invariant: the storage is pinned, does not alias other lane storage and
  // outlives every copy of this value. Access is serialized by the adapter
  // owner; the table itself owns no lock.
  public init?(slots storage: UnsafeMutableBufferPointer<GpuKMetalUserQueueLaneSlot>) {
    guard !storage.isEmpty, storage.count <= 1 << 20 else { return nil }
    for index in storage.indices where unsafe storage[index].pristine == false {
      return nil
    }
    for index in storage.indices {
      unsafe storage[index].generation = 1
      unsafe storage[index].nextFree =
        index + 1 == storage.count ? -1 : Int32(index + 1)
    }
    unsafe slots = storage
    freeHead = 0
  }

  private static func ticket(generation: UInt64, index: Int) -> GpuKMetalUserQueueLane {
    GpuKMetalUserQueueLane(raw: generation << indexBits | UInt64(index))
  }

  private func held(_ lane: GpuKMetalUserQueueLane) -> Int? {
    let index = Int(lane.raw & Self.indexMask)
    let count = unsafe slots.count
    guard index < count, unsafe slots[index].live,
      unsafe slots[index].generation == lane.raw >> Self.indexBits
    else { return nil }
    return index
  }

  private static func compositionMatches(
    pair: GpuUserQueuePair,
    submissionAdmission: GpuKMetalMemoryAllocationAdmission,
    completionAdmission: GpuKMetalMemoryAllocationAdmission,
    context: borrowing KMetalContext,
    operations: UInt64,
    priority: KMetalQueuePriority
  ) -> Bool {
    pair.operations == operations && pair.priority.rawValue == priority.rawValue
      && pair.submission.process == context.process
      && pair.submission.context == context.id
      && pair.submission.slotEpoch == context.epoch
      && pair.completion.process == context.process
      && pair.completion.context == context.id
      && pair.completion.slotEpoch == context.epoch
      && submissionAdmission.charge.process == context.process
      && completionAdmission.charge.process == context.process
      && submissionAdmission.charge.adapter == context.adapter
      && completionAdmission.charge.adapter == context.adapter
      && submissionAdmission.charge.epoch == context.epoch
      && completionAdmission.charge.epoch == context.epoch
  }

  /// Publish one validated user-mode queue pair as an admitted command queue
  /// generation with exact memory lifetime. `pair` is the kernel proof of
  /// the two ring directions; the admissions are the memory ledger proofs of
  /// their charged backing. They may be the same value when disjoint rings
  /// share one allocation. `operations` and `priority` are the command queue
  /// generation's trusted mask and frozen class and must be exactly the pair
  /// proof's values: narrowing one side after the other was admitted would
  /// make the lane no longer one generation.
  ///
  /// The operation takes no intermediate owner lock because the adapter
  /// serializes the three tables already. No callback runs between memory
  /// publication, queue creation and slot publication, so no other client or
  /// execution path can observe a half-published lane.
  public mutating func publish(
    pair: GpuUserQueuePair,
    submissionAdmission: GpuKMetalMemoryAllocationAdmission,
    completionAdmission: GpuKMetalMemoryAllocationAdmission,
    context: borrowing KMetalContext,
    engine: UInt64,
    operations: UInt64,
    priority: KMetalQueuePriority,
    realtimeAuthority: Bool,
    workInterval: UInt64 = 0,
    queues: inout KMetalCommandQueueTable,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalUserQueueLanePublication {
    guard freeHead >= 0,
      unsafe slots[Int(freeHead)].generation <= Self.maximumGeneration
    else { return .refused(.laneCapacity) }
    guard Self.compositionMatches(
      pair: pair,
      submissionAdmission: submissionAdmission,
      completionAdmission: completionAdmission,
      context: context,
      operations: operations,
      priority: priority)
    else { return .refused(.wrongComposition) }

    let memory = GpuKMetalMemoryComposition.publishQueuePairMemory(
      submissionAdmission: submissionAdmission,
      completionAdmission: completionAdmission,
      pair: pair,
      accountant: &accountant)
    guard case .published(let lease) = memory else {
      guard case .refused(let refusal) = memory else { return .refused(.wrongComposition) }
      return .refused(.memory(refusal))
    }

    guard let queue = queues.create(
      context: context,
      engine: engine,
      operations: operations,
      priority: priority,
      realtimeAuthority: realtimeAuthority,
      workInterval: workInterval)
    else {
      // No callback or concurrent owner can have altered the lease since it
      // was published in this serialized operation. Consume it rather than
      // exposing a lane whose command queue never existed.
      _ = GpuKMetalMemoryComposition.endQueuePairLease(lease, accountant: &accountant)
      return .refused(.queueAdmission)
    }

    let index = Int(freeHead)
    freeHead = unsafe slots[index].nextFree
    unsafe slots[index].live = true
    unsafe slots[index].closed = false
    unsafe slots[index].queue = queue
    unsafe slots[index].lease = lease
    count += 1
    return .published(
      GpuKMetalUserQueueLaneAdmission(
        lane: Self.ticket(generation: unsafe slots[index].generation, index: index),
        queue: queue))
  }

  /// Resolve a live lane's command queue description in exactly its owning
  /// context. This is admission evidence for new work; a closing lane and a
  /// stale context resolve to nothing, exactly as the underlying command
  /// queue does.
  public func resolve(
    _ lane: GpuKMetalUserQueueLane,
    context: borrowing KMetalContext,
    queues: inout KMetalCommandQueueTable
  ) -> KMetalCommandQueueDescription? {
    guard let index = held(lane), unsafe slots[index].closed == false,
      let queue = unsafe slots[index].queue
    else { return nil }
    return queues.resolve(queue, context: context)
  }

  /// Count one execution use of the lane's queue. The operation and
  /// realtime-authority rules remain the command queue table's exact
  /// continuing-admission rules.
  public mutating func beginUse(
    _ lane: GpuKMetalUserQueueLane,
    context: borrowing KMetalContext,
    operations: UInt64,
    realtimeAuthority: Bool,
    queues: inout KMetalCommandQueueTable
  ) -> Bool {
    guard let index = held(lane), unsafe slots[index].closed == false,
      let queue = unsafe slots[index].queue
    else { return false }
    return queues.beginUse(
      queue, context: context, operations: operations,
      realtimeAuthority: realtimeAuthority)
  }

  /// End one execution use admitted through ``beginUse``. Ending remains
  /// valid while the lane is closed because work admitted before close still
  /// has to drain.
  public mutating func endUse(
    _ lane: GpuKMetalUserQueueLane,
    queues: inout KMetalCommandQueueTable
  ) {
    guard let index = held(lane), let queue = unsafe slots[index].queue else { return }
    queues.endUse(queue)
  }

  /// Whether submitted work or execution references still need the lane.
  public func inUse(
    _ lane: GpuKMetalUserQueueLane,
    queues: inout KMetalCommandQueueTable
  ) -> Bool {
    guard let index = held(lane), let queue = unsafe slots[index].queue else { return false }
    return queues.inUse(queue)
  }

  /// Close client admission to one lane. The command queue's admission ends
  /// before this answer; its device ownership and the two ring memory
  /// references remain alive until ordered drain completes.
  public mutating func close(
    _ lane: GpuKMetalUserQueueLane,
    queues: inout KMetalCommandQueueTable
  ) -> GpuKMetalUserQueueLaneClose {
    guard let index = held(lane), unsafe slots[index].closed == false,
      let queue = unsafe slots[index].queue
    else { return .refused }
    guard queues.close(queue) == .draining else { return .refused }
    unsafe slots[index].closed = true
    return .draining
  }

  private mutating func release(index: Int) {
    let generation = unsafe slots[index].generation
    unsafe slots[index] = GpuKMetalUserQueueLaneSlot()
    unsafe slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      unsafe slots[index].generation = generation + 1
      unsafe slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      unsafe slots[index].nextFree = -1
    }
  }

  /// Drive one closing lane through the exact teardown order. Family
  /// evidence is still owned by the command queue drain implementation; this
  /// composition adds only the final memory boundary. The pair lease is
  /// consumed after `.invalidateMappings` succeeded and the command queue
  /// generation retired, never at client close, final command completion or
  /// GPU drain alone.
  public mutating func advanceDrain<E: KMetalCommandQueueDrainEvidence & ~Copyable>(
    _ lane: GpuKMetalUserQueueLane,
    queues: inout KMetalCommandQueueTable,
    evidence: inout E,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalUserQueueLaneDrainProgress {
    guard let index = held(lane), unsafe slots[index].closed,
      let queue = unsafe slots[index].queue,
      let lease = unsafe slots[index].lease
    else { return .refused }
    guard unsafe slots[index].memoryLeaseInvalid == false else { return .memoryLeaseInvalid }
    switch queues.advanceDrain(queue, evidence: &evidence) {
    case .pending(let step): return .pending(step)
    case .refused: return .refused
    case .released:
      guard GpuKMetalMemoryComposition.endQueuePairLease(lease, accountant: &accountant)
      else {
        unsafe slots[index].memoryLeaseInvalid = true
        return .memoryLeaseInvalid
      }
      release(index: index)
      return .released
    }
  }

  /// Immutable drain-time facts of the lane's queue. This is not admission
  /// evidence and intentionally does not require a live client context, so
  /// recovery can use the exact process, adapter, engine and epoch after
  /// indication.
  public func drainDescription(
    _ lane: GpuKMetalUserQueueLane,
    queues: inout KMetalCommandQueueTable
  ) -> KMetalCommandQueueDescription? {
    guard let index = held(lane), let queue = unsafe slots[index].queue else { return nil }
    return queues.drainDescription(queue)
  }
}
