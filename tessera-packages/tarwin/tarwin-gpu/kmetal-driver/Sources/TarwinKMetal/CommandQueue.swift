/// The scheduling class one GPU or accelerator command queue carries
/// (Tarwin.md section 22.8 rule 2). The values are Tarwin's LibTessera QoS
/// ordering. Priority is fixed for one queue generation: changing it means
/// draining and publishing a replacement queue, so work already consumed by
/// the device is never reordered by a later client request.
public enum KMetalQueuePriority: UInt8, Equatable {
  case background = 0
  case utility = 1
  case `default` = 2
  case userInitiated = 3
  case userInteractive = 4
  /// Tarwin's Deadline class. A realtime queue is admitted only with the
  /// driver's current proof of the client's realtime scheduling entitlement
  /// and remains subject to admission control and thermal limits.
  case realtime = 5
}

/// The ordered teardown steps of one command queue (Tarwin.md section 22.8
/// rule 7). Notification and consumption stop before access drains, mappings
/// are invalidated after those drains, and memory may be released or reused
/// only after invalidation succeeds. A step that reports completion is never
/// polled again for the same queue generation.
public enum KMetalCommandQueueDrainStep: UInt8, Equatable {
  /// The doorbell or other client notification edge can no longer cause new
  /// device consumption.
  case stopNotifications = 0
  /// Completion interrupts are stopped or fenced to this queue generation.
  case stopInterrupts = 1
  /// The device or firmware consumes no more commands of this queue.
  case stopDeviceConsumption = 2
  /// GPU execution and device visibility of already consumed work drained.
  case drainGpu = 3
  /// CPU visibility and driver-private command copies drained.
  case drainCpu = 4
  /// Device and IOMMU translations of queue memory are gone. Only after
  /// this step may the memory owner release or reuse the bytes.
  case invalidateMappings = 5
}

/// A client reference to one command queue. It names a slot and generation
/// of one `KMetalCommandQueueTable`; it is a local object reference, never a
/// capability, host pointer, GPU address or cross-epoch identity.
public struct KMetalCommandQueue: Equatable {
  internal let raw: UInt64
}

/// Immutable facts of one admitted queue generation. Process and adapter
/// ownership come from the authenticated context, never from a process number
/// supplied with a command. `workInterval` is zero when the family did not
/// bind one; otherwise it is the nonzero trusted work-interval identity used
/// for scheduling donation. Presentation deadlines remain per-frame values
/// of the presentation queue and are not duplicated here.
public struct KMetalCommandQueueDescription: Equatable {
  public let process: UInt64
  public let adapter: UInt64
  public let context: UInt64
  public let epoch: UInt64
  /// Family engine identity. It is nonzero and immutable for the generation;
  /// its meaning belongs to the hardware family.
  public let engine: UInt64
  /// Every GPU operation class this queue may carry. Unknown bits are never
  /// admitted, and low-latency presentation or protected operation is a
  /// distinct bit rather than something render implies.
  public let operations: UInt64
  public let priority: KMetalQueuePriority
  public let workInterval: UInt64
}

/// A snapshot of the queue admission policy owned by one adapter driver
/// (Tarwin.md section 22.8 rule 2). The capacities bound live realtime and
/// low-latency presentation queue generations, not submissions; tightening a
/// capacity therefore never fabricates drain of work the device still owns.
/// `epoch` is the trusted power or thermal authority generation. Replacing it
/// retires every constrained queue admitted under the older generation even if
/// the numeric epoch is later reused.
public struct KMetalQueueAdmissionDescription: Equatable {
  public let adapter: UInt64
  public let epoch: UInt64
  public let thermalOpen: Bool
  public let realtimeCapacity: UInt32
  public let realtimeActive: UInt32
  public let lowLatencyPresentationCapacity: UInt32
  public let lowLatencyPresentationActive: UInt32
}

/// Caller-owned storage of one command queue.
public struct KMetalCommandQueueSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = 0
  internal var live = false
  internal var closed = false
  internal var drainStage = KMetalCommandQueueDrainStep.stopNotifications
  internal var process: UInt64 = 0
  internal var adapter: UInt64 = 0
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var engine: UInt64 = 0
  internal var operations: UInt64 = 0
  internal var priority = KMetalQueuePriority.default
  internal var workInterval: UInt64 = 0
  /// The table's admission generation under which a constrained queue was
  /// admitted. Zero means the queue is not realtime or low-latency admission
  /// controlled; equality of the table's monotonically replaced generation is
  /// the continuing authority proof.
  internal var admissionGeneration: UInt64 = 0
  internal var realtimeAdmission = false
  internal var lowLatencyPresentationAdmission = false
  /// Submitted units of work or family execution references that still need
  /// this queue's bytes, ordering state or completion ownership. GPU drain
  /// cannot honestly complete while this is nonzero.
  internal var uses: UInt32 = 0

  public init() {}
}

/// The result of closing a queue's client reference.
public enum KMetalCommandQueueClose: Equatable {
  /// The reference is closed. Drain begins or continues; the queue admits
  /// no new work under any answer.
  case draining
  /// Not a live queue of this table.
  case refused
}

/// Progress of queue teardown.
public enum KMetalCommandQueueDrainProgress: Equatable {
  /// This is the first incomplete step. Evidence later than it has not been
  /// consumed, so completion cannot leapfrog a missing ownership transition.
  case pending(KMetalCommandQueueDrainStep)
  /// Every teardown step completed and the table generation retired. The
  /// family may now release or reuse queue memory; before this answer it may
  /// not, even if the client reference was already closed.
  case released
  /// Not a queue whose teardown this table still owns.
  case refused
}

/// Family evidence for one queue drain step. The implementation must answer
/// from device, driver and memory-owner state, not from the passage of time,
/// ring bytes or a client callback. A true answer is exact completion.
public protocol KMetalCommandQueueDrainEvidence: ~Copyable {
  mutating func complete(
    _ step: KMetalCommandQueueDrainStep,
    queue: KMetalCommandQueueDescription
  ) -> Bool
}

/// The explicit command queues of one adapter driver (Tarwin.md sections
/// 22.5, 22.6 and 22.8). The table is the family-independent admission and
/// lifetime boundary; it does not encode commands or choose firmware
/// scheduling order.
///
/// Creation binds one live context, one nonzero family engine, the exact
/// operation classes the queue may carry, process ownership, priority and an
/// optional trusted work interval. A realtime queue requires the driver's
/// current realtime-scheduling authority proof both at creation and whenever
/// a use begins, because admission authority can tighten after queue
/// creation. Priority and engine have no setter: replacement is a new queue
/// generation after drain.
///
/// The table is owned by one adapter and carries the driver composition's
/// trusted admission epoch, thermal openness and separate live capacities for
/// realtime and low-latency presentation queues. Those constrained classes
/// consume capacity at creation, test thermal and epoch authority again on
/// every use, and return capacity only when ordered teardown releases the
/// generation. Ordinary queues neither consume constrained capacity nor stop
/// when thermal admission closes.
///
/// Closing a queue ends admission at once but not device ownership. The
/// table then walks the fixed teardown order of section 22.8 rule 7 through
/// family evidence. GPU drain cannot complete while `uses` is nonzero;
/// family submission paths count one use for every command or execution
/// reference whose completion still needs the queue. Generation release is
/// the only point after which queue memory may leave or be reused.
///
/// Lookup is direct index plus generation. Creation, resolution, use
/// accounting, close and one drain poll are constant work independent of
/// other queues, contexts and retired history.
public struct KMetalCommandQueueTable: ~Copyable {
  internal static let indexBits: UInt64 = 20
  internal static let indexMask: UInt64 = (1 << 20) - 1
  internal static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slots: UnsafeMutableBufferPointer<KMetalCommandQueueSlot>
  private var freeHead: Int32 = -1
  /// Queue generations whose memory or ordering state is not released,
  /// including closed queues still draining.
  public private(set) var count = 0
  private let admissionAdapter: UInt64
  public private(set) var admissionEpoch: UInt64
  public private(set) var admissionThermalOpen: Bool
  public private(set) var realtimeAdmissionCapacity: UInt32
  public private(set) var lowLatencyPresentationAdmissionCapacity: UInt32
  private var admissionGeneration: UInt64 = 1
  private var realtimeAdmissions: UInt32 = 0
  private var lowLatencyPresentationAdmissions: UInt32 = 0

  /// Initialize one adapter-scoped table in caller-owned fixed storage.
  /// `admissionEpoch` is the current nonzero generation of the trusted power
  /// or thermal authority. Realtime and low-latency presentation queues are
  /// admitted only while thermal admission is open and the corresponding live
  /// queue count is below its capacity. Ordinary queues do not consume either
  /// constrained capacity, but every queue is still bound to this one adapter.
  public init?(
    slots: UnsafeMutableBufferPointer<KMetalCommandQueueSlot>,
    adapter: UInt64,
    admissionEpoch: UInt64,
    realtimeCapacity: UInt32,
    lowLatencyPresentationCapacity: UInt32,
    thermalOpen: Bool = true
  ) {
    guard !slots.isEmpty, slots.count <= 1 << 20, adapter != 0, admissionEpoch != 0
    else { return nil }
    for index in slots.indices where slots[index].live || slots[index].generation != 0 {
      return nil
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    admissionAdapter = adapter
    self.admissionEpoch = admissionEpoch
    admissionThermalOpen = thermalOpen
    realtimeAdmissionCapacity = realtimeCapacity
    lowLatencyPresentationAdmissionCapacity = lowLatencyPresentationCapacity
    freeHead = 0
  }

  /// Replace the trusted admission facts without scanning or moving any
  /// queue. A lower capacity is continuing admission policy: no further use
  /// begins while live generations exceed it, but the update never claims that
  /// device work already admitted has drained. A different epoch advances the
  /// internal admission generation, so queues admitted under the old authority
  /// cannot begin new constrained work even if the same epoch number is later
  /// supplied again. Closing thermal admission blocks new constrained work at
  /// once; reopening the same authority generation permits the still-live
  /// queues that survived the closure.
  public mutating func updateAdmission(
    epoch: UInt64,
    thermalOpen: Bool,
    realtimeCapacity: UInt32,
    lowLatencyPresentationCapacity: UInt32
  ) -> Bool {
    guard epoch != 0 else { return false }
    if epoch != admissionEpoch {
      admissionEpoch = epoch
      admissionGeneration = admissionGeneration == .max ? 1 : admissionGeneration + 1
    }
    admissionThermalOpen = thermalOpen
    realtimeAdmissionCapacity = realtimeCapacity
    lowLatencyPresentationAdmissionCapacity = lowLatencyPresentationCapacity
    return true
  }

  /// The table's exact current admission policy and live constrained queue
  /// accounting. This is driver evidence, not a client-supplied hint.
  public var admission: KMetalQueueAdmissionDescription {
    KMetalQueueAdmissionDescription(
      adapter: admissionAdapter,
      epoch: admissionEpoch,
      thermalOpen: admissionThermalOpen,
      realtimeCapacity: realtimeAdmissionCapacity,
      realtimeActive: realtimeAdmissions,
      lowLatencyPresentationCapacity: lowLatencyPresentationAdmissionCapacity,
      lowLatencyPresentationActive: lowLatencyPresentationAdmissions)
  }

  /// Continuing admission evidence of one constrained queue. Capacity is a
  /// current driver policy fact here, not only a creation-time check: when a
  /// tightening makes the live class exceed its capacity, no further use of
  /// that class begins until enough generations really drain. Uses already in
  /// flight are device ownership and still finish through `endUse`; blocking
  /// a new use never rewrites their completion evidence.
  private func admitsConstrainedUse(_ index: Int) -> Bool {
    guard admissionThermalOpen, slots[index].admissionGeneration == admissionGeneration
    else { return false }
    if slots[index].realtimeAdmission, realtimeAdmissions > realtimeAdmissionCapacity {
      return false
    }
    if slots[index].lowLatencyPresentationAdmission,
      lowLatencyPresentationAdmissions > lowLatencyPresentationAdmissionCapacity
    { return false }
    return true
  }

  private func held(_ raw: UInt64) -> Int? {
    let index = Int(raw & Self.indexMask)
    guard index < slots.count, slots[index].live,
      slots[index].generation == raw >> Self.indexBits
    else { return nil }
    return index
  }

  private func open(_ raw: UInt64, context: borrowing KMetalContext) -> Int? {
    guard context.acceptsWork, let index = held(raw), !slots[index].closed,
      slots[index].process == context.process,
      slots[index].adapter == context.adapter,
      slots[index].context == context.id,
      slots[index].epoch == context.epoch
    else { return nil }
    return index
  }

  private func description(_ index: Int) -> KMetalCommandQueueDescription {
    KMetalCommandQueueDescription(
      process: slots[index].process,
      adapter: slots[index].adapter,
      context: slots[index].context,
      epoch: slots[index].epoch,
      engine: slots[index].engine,
      operations: slots[index].operations,
      priority: slots[index].priority,
      workInterval: slots[index].workInterval)
  }

  private static func validOperations(_ operations: UInt64) -> Bool {
    operations != 0 && operations & ~KMetalOperation.all == 0
  }

  /// Publish one queue generation in `context`. `realtimeAuthority` is the
  /// result of the driver's current kernel query for the client's realtime
  /// scheduling entitlement; it is needed only for `.realtime` priority and
  /// is never inferred from a GPU operation bit. `workInterval` is zero when
  /// no work interval applies, otherwise its nonzero trusted identity. nil
  /// publishes nothing and consumes no slot. Realtime and low-latency
  /// presentation creation additionally consumes the table's live admission
  /// capacity while thermal admission is open; that capacity is returned only
  /// by the ordered drain and generation release, never by client close alone.
  public mutating func create(
    context: borrowing KMetalContext,
    engine: UInt64,
    operations: UInt64,
    priority: KMetalQueuePriority,
    realtimeAuthority: Bool,
    workInterval: UInt64 = 0
  ) -> KMetalCommandQueue? {
    let realtimeAdmission = priority == .realtime
    let lowLatencyPresentationAdmission =
      operations & KMetalOperation.lowLatencyPresent != 0
    guard context.acceptsWork, engine != 0, context.adapter == admissionAdapter,
      Self.validOperations(operations), context.permits(operations),
      priority != .realtime || realtimeAuthority,
      freeHead >= 0
    else { return nil }
    if realtimeAdmission || lowLatencyPresentationAdmission {
      guard admissionThermalOpen else { return nil }
      if realtimeAdmission {
        guard realtimeAdmissions < realtimeAdmissionCapacity else { return nil }
      }
      if lowLatencyPresentationAdmission {
        guard lowLatencyPresentationAdmissions < lowLatencyPresentationAdmissionCapacity
        else { return nil }
      }
    }
    let index = Int(freeHead)
    guard slots[index].generation < Self.maximumGeneration else { return nil }
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].drainStage = .stopNotifications
    slots[index].process = context.process
    slots[index].adapter = context.adapter
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].engine = engine
    slots[index].operations = operations
    slots[index].priority = priority
    slots[index].workInterval = workInterval
    slots[index].realtimeAdmission = realtimeAdmission
    slots[index].lowLatencyPresentationAdmission = lowLatencyPresentationAdmission
    if realtimeAdmission || lowLatencyPresentationAdmission {
      slots[index].admissionGeneration = admissionGeneration
      if realtimeAdmission { realtimeAdmissions += 1 }
      if lowLatencyPresentationAdmission { lowLatencyPresentationAdmissions += 1 }
    } else {
      slots[index].admissionGeneration = 0
    }
    slots[index].uses = 0
    count += 1
    return KMetalCommandQueue(
      raw: slots[index].generation << Self.indexBits | UInt64(index))
  }

  /// Resolve a queue for new work in exactly its owning live context. A
  /// copied reference cannot cross process, adapter, context or epoch, and a
  /// closed queue resolves to nothing even while its memory drains. A
  /// constrained queue also resolves to nothing while thermal admission is
  /// closed or its admission authority generation is stale.
  public func resolve(
    _ queue: KMetalCommandQueue, context: borrowing KMetalContext
  ) -> KMetalCommandQueueDescription? {
    guard let index = open(queue.raw, context: context) else { return nil }
    if slots[index].realtimeAdmission || slots[index].lowLatencyPresentationAdmission {
      guard admitsConstrainedUse(index) else { return nil }
    }
    return description(index)
  }

  /// Count one submitted unit of work or family execution reference whose
  /// completion still needs this queue. The operation class must be admitted
  /// on the queue and in the context. For a realtime queue the caller passes
  /// the driver's current realtime authority query again; creation evidence
  /// is not continuing admission after a job ceiling tightens. A constrained
  /// queue also needs open thermal admission and the same admission authority
  /// generation under which it was created.
  public mutating func beginUse(
    _ queue: KMetalCommandQueue, context: borrowing KMetalContext,
    operation: UInt64, realtimeAuthority: Bool
  ) -> Bool {
    guard operation != 0, operation & (operation - 1) == 0 else { return false }
    return beginUse(
      queue, context: context, operations: operation, realtimeAuthority: realtimeAuthority)
  }

  /// Count one execution reference covering a mask of operation classes.
  ///
  /// Execution engines need this form when one validated command stream
  /// contains more than one operation class. Every bit in `operations` must
  /// still be present in both the queue creation mask and the context's
  /// operation mask; the plural form widens the classes covered by one use
  /// without widening either authority. The use is ended exactly once by
  /// ``endUse(_:)``.
  public mutating func beginUse(
    _ queue: KMetalCommandQueue, context: borrowing KMetalContext,
    operations: UInt64, realtimeAuthority: Bool
  ) -> Bool {
    guard operations != 0, Self.validOperations(operations), context.permits(operations),
      let index = open(queue.raw, context: context),
      slots[index].operations & operations == operations,
      slots[index].priority != .realtime || realtimeAuthority,
      slots[index].uses != .max
    else { return false }
    if slots[index].realtimeAdmission || slots[index].lowLatencyPresentationAdmission {
      guard admitsConstrainedUse(index) else { return false }
    }
    slots[index].uses += 1
    return true
  }

  /// One use reached exact completion or failure. Ending is valid for a
  /// closed queue because work admitted before close still has to drain. It
  /// is the family contract that every `beginUse` is answered exactly once;
  /// a stale generation cannot affect a replacement queue.
  public mutating func endUse(_ queue: KMetalCommandQueue) {
    guard let index = held(queue.raw), slots[index].uses != 0 else { return }
    slots[index].uses -= 1
  }

  /// Whether submitted work or execution references still need the queue.
  public func inUse(_ queue: KMetalCommandQueue) -> Bool {
    guard let index = held(queue.raw) else { return false }
    return slots[index].uses != 0
  }

  /// Close the client reference. Admission ends at once, before the answer,
  /// and teardown starts at the first ordered step. The queue generation is
  /// not released here even when no use is active: stopping notification,
  /// stopping consumption, draining access and invalidating mappings are
  /// positive evidence, not consequences of the reference count.
  public mutating func close(_ queue: KMetalCommandQueue) -> KMetalCommandQueueClose {
    guard let index = held(queue.raw), !slots[index].closed else { return .refused }
    slots[index].closed = true
    slots[index].drainStage = .stopNotifications
    return .draining
  }

  private mutating func release(index: Int) {
    let generation = slots[index].generation
    if slots[index].realtimeAdmission { realtimeAdmissions -= 1 }
    if slots[index].lowLatencyPresentationAdmission {
      lowLatencyPresentationAdmissions -= 1
    }
    slots[index] = KMetalCommandQueueSlot()
    slots[index].generation = generation
    count -= 1
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].nextFree = -1
    }
  }

  /// Drive one queue's teardown in the section 22.8 rule 7 order. The first
  /// incomplete step is answered; later evidence is not consumed behind it,
  /// a completed step is never polled again for this generation, and
  /// `.invalidateMappings` must complete before `.released` is answered.
  /// `.drainGpu` remains pending without polling evidence while the table
  /// still counts execution uses, since a family cannot honestly report GPU
  /// drain for references it has not completed.
  public mutating func advanceDrain<E: KMetalCommandQueueDrainEvidence & ~Copyable>(
    _ queue: KMetalCommandQueue, evidence: inout E
  ) -> KMetalCommandQueueDrainProgress {
    guard let index = held(queue.raw), slots[index].closed else { return .refused }
    while slots[index].drainStage != .invalidateMappings {
      let step = slots[index].drainStage
      if step == .drainGpu && slots[index].uses != 0 { return .pending(step) }
      guard evidence.complete(step, queue: description(index)) else { return .pending(step) }
      guard let next = KMetalCommandQueueDrainStep(rawValue: step.rawValue + 1)
      else { return .refused }
      slots[index].drainStage = next
    }
    guard evidence.complete(.invalidateMappings, queue: description(index))
    else { return .pending(.invalidateMappings) }
    release(index: index)
    return .released
  }

  /// Immutable drain-time facts of a live or closed generation. Unlike
  /// `resolve`, this is not admission evidence and does not require a live
  /// client context; recovery and teardown need the identities after the
  /// context epoch has already ended.
  public func drainDescription(
    _ queue: KMetalCommandQueue
  ) -> KMetalCommandQueueDescription? {
    guard let index = held(queue.raw) else { return nil }
    return description(index)
  }
}
