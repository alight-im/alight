/// Firmware scheduling capabilities of one accelerator engine in one device
/// epoch (Tarwin.md section 22.11 rule 2). These are exact hardware or
/// firmware facts, never policy preferences. Without concurrent-work
/// isolation a batch may contain lanes of only one process/context ownership
/// boundary; without exact execution-state preservation a managed power
/// transition may not carry live execution across power removal.
public struct KMetalAcceleratorFacts: Equatable {
  public let adapter: UInt64
  public let engine: UInt64
  public let epoch: UInt64
  public let isolatesConcurrentWork: Bool
  public let preservesExecutionState: Bool

  public init?(
    adapter: UInt64, engine: UInt64, epoch: UInt64,
    isolatesConcurrentWork: Bool, preservesExecutionState: Bool
  ) {
    guard adapter != 0, epoch != 0, engine != 0,
      engine & (engine - 1) == 0
    else { return nil }
    self.adapter = adapter
    self.engine = engine
    self.epoch = epoch
    self.isolatesConcurrentWork = isolatesConcurrentWork
    self.preservesExecutionState = preservesExecutionState
  }
}

/// One accelerator lane admitted for firmware batching. The execution
/// publication is the executor's validated private-copy evidence; the program
/// description is the verified-program table's current resolution. Pairing
/// them here is what prevents a numeric program reference, a queue number or
/// shared-memory bytes from becoming authority. The pair is valid only for
/// one operation class, one engine and one context epoch.
public struct KMetalAcceleratorWork: Equatable {
  public let publication: KMetalExecutionPublication
  public let program: KMetalProgramDescription

  public init?(
    publication: KMetalExecutionPublication,
    program: KMetalProgramDescription
  ) {
    guard publication.ticket != 0, publication.queueSerial != 0,
      publication.process != 0, publication.context != 0,
      publication.epoch != 0, publication.adapter != 0,
      publication.engine != 0, publication.engine & (publication.engine - 1) == 0,
      publication.operations != 0,
      publication.operations & ~KMetalOperation.all == 0,
      publication.operations & (publication.operations - 1) == 0,
      program.bytes != 0, !program.digest.isZero,
      program.operation == publication.operations,
      program.engine == publication.engine
    else { return nil }
    if publication.deadline != 0 {
      guard publication.workInterval != 0 else { return nil }
    }
    self.publication = publication
    self.program = program
  }
}

/// Firmware completion evidence for one accelerator lane. Queue numbers are
/// local object identities, so queue and serial alone are not attribution:
/// the exact owning process and context must accompany them. This record is a
/// claim to validate, never proof merely because its fields are nonzero.
public struct KMetalAcceleratorCompletionEvidence: Equatable {
  public let process: UInt64
  public let context: UInt64
  public let queue: KMetalCommandQueue
  public let queueSerial: UInt64

  public init(
    process: UInt64, context: UInt64, queue: KMetalCommandQueue, queueSerial: UInt64
  ) {
    self.process = process
    self.context = context
    self.queue = queue
    self.queueSerial = queueSerial
  }
}

/// Terminal ownership of one lane. Reset and power loss are distinct from an
/// honest device-reported command failure so the driver can give its timelines
/// the exact failure transition rather than inventing execution evidence.
public enum KMetalAcceleratorTerminal: UInt8, Equatable {
  case finished = 1
  case failed = 2
  case faulted = 3
  case reset = 4
  case powerLost = 5
}

/// Exactly-once terminal ownership of one accelerator lane. The event copies
/// the validated publication and frozen program identity out of fixed storage
/// before publication, so re-entrant completion handling cannot observe the
/// lane as unfinished and a replacement batch cannot inherit its ownership.
public struct KMetalAcceleratorEvent: Equatable {
  public let batch: UInt64
  public let publication: KMetalExecutionPublication
  public let program: KMetalProgramDescription
  public let terminal: KMetalAcceleratorTerminal
}

/// Fixed caller-owned storage of one batch generation.
public struct KMetalAcceleratorBatchSlot {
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

/// Fixed caller-owned storage of one accelerator lane inside a batch. Lane
/// slots are hash-indexed inside their batch; occupied slots remain in place
/// until batch retirement so open-addressed probes never move.
public struct KMetalAcceleratorLaneSlot {
  internal var occupied = false
  internal var publication: KMetalExecutionPublication?
  internal var program: KMetalProgramDescription?
  internal var terminal: UInt8 = 0
  internal var nextLive: Int32 = -1

  public init() {}
}

/// Fixed caller-owned ordering state for one command-queue table index. The
/// driver is expected to size this storage to the queue table it executes
/// from. State exists only while lanes of the queue are live; queue creation
/// and execution admission remain the queue table's own lifetime rules.
public struct KMetalAcceleratorQueueSlot {
  internal var occupied = false
  internal var context: UInt64 = 0
  internal var queueRaw: UInt64 = 0
  internal var highestSerial: UInt64 = 0
  internal var lanes: Int32 = 0

  public init() {}
}

/// Lifecycle state of one accelerator batch generation.
public enum KMetalAcceleratorBatchState: UInt8, Equatable {
  case formed = 1
  case executing = 2
  case suspended = 3
  case drained = 4
}

private let kmetalAcceleratorFormed: UInt8 = 1
private let kmetalAcceleratorExecuting: UInt8 = 2
private let kmetalAcceleratorSuspended: UInt8 = 3
private let kmetalAcceleratorDrained: UInt8 = 4

/// Power state of the accelerator scheduling composition. `.quiescing` closes
/// admission while executing work finishes. `.suspended` and `.off` may hold
/// live execution only with positive state-preservation evidence. `.lost` is
/// terminal for the device epoch.
public enum KMetalAcceleratorPowerState: UInt8, Equatable {
  case running = 1
  case quiescing = 2
  case suspended = 3
  case off = 4
  case lost = 5
}

/// The result of presenting firmware completion evidence to a batch.
public enum KMetalAcceleratorCompletionStatus: Equatable {
  /// One exact unfinished lane was completed and its event published.
  case published
  /// The evidence was stale, duplicate, foreign or otherwise ambiguous. The
  /// batch is faulted and must be drained rather than retried in place.
  case invalid
  /// The batch was already faulted.
  case faulted
  /// The ticket did not name a live batch generation.
  case unknownBatch
  /// The batch is not executing in a power state that can honestly complete.
  case notExecuting
  /// The device epoch is lost.
  case lost
}

/// Firmware batching for GPU compute, NPU and other accelerator lanes
/// (Tarwin.md section 22.11 rule 2).
///
/// The scheduler is deliberately small and exact: it does not parse tensor
/// programs, firmware messages or family opcodes. It composes the already
/// validated execution publication with the already admitted verified-program
/// description, decides whether firmware may place lanes in one batch, keeps
/// serial queue order across live batches, and turns firmware completion
/// evidence into exactly-once ownership events. Every operation is a direct
/// index or an open-addressed probe inside fixed storage; neither admission
/// nor completion scans unrelated scheduler history.
///
/// Batching is not a license to merge clients. If trusted family facts do not
/// prove concurrent-work isolation, one batch may contain only one
/// process/context ownership boundary. Even with isolation evidence, each
/// terminal event carries the lane's own process, context, queue, serial,
/// allocation-containing publication and program digest, so firmware batching
/// cannot turn one client's completion into another client's timeline.
public struct KMetalAcceleratorScheduler: ~Copyable {
  private static let indexMask: UInt64 = (1 << 20) - 1
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  public let facts: KMetalAcceleratorFacts
  private let batches: UnsafeMutableBufferPointer<KMetalAcceleratorBatchSlot>
  private let lanes: UnsafeMutableBufferPointer<KMetalAcceleratorLaneSlot>
  private let queues: UnsafeMutableBufferPointer<KMetalAcceleratorQueueSlot>
  /// Fixed lanes of every batch. The lane storage count must be an exact
  /// multiple of the batch count so a batch's probe storage is contiguous.
  public let lanesPerBatch: Int
  public private(set) var liveBatchCount = 0
  public private(set) var power = KMetalAcceleratorPowerState.running
  private var freeHead: Int32 = -1
  private var formedHead: Int32 = -1
  private var formedTail: Int32 = -1
  private var activeExecution: Int32 = -1

  public init?(
    batches: UnsafeMutableBufferPointer<KMetalAcceleratorBatchSlot>,
    lanes: UnsafeMutableBufferPointer<KMetalAcceleratorLaneSlot>,
    queues: UnsafeMutableBufferPointer<KMetalAcceleratorQueueSlot>,
    lanesPerBatch: Int,
    facts: KMetalAcceleratorFacts
  ) {
    guard !batches.isEmpty, batches.count <= 1 << 20,
      lanesPerBatch > 0, lanes.count == batches.count * lanesPerBatch,
      !queues.isEmpty
    else { return nil }
    for index in batches.indices
    where batches[index].live || batches[index].generation != 0
      || batches[index].phase != 0 || batches[index].itemCount != 0 {
      return nil
    }
    for lane in lanes where lane.occupied || lane.publication != nil || lane.program != nil {
      return nil
    }
    for queue in queues where queue.occupied || queue.lanes != 0 {
      return nil
    }
    for index in batches.indices {
      batches[index].generation = 1
      batches[index].nextFree = index + 1 == batches.count ? -1 : Int32(index + 1)
    }
    self.batches = batches
    self.lanes = lanes
    self.queues = queues
    self.lanesPerBatch = lanesPerBatch
    self.facts = facts
    freeHead = 0
  }

  private static func ticket(generation: UInt64, index: Int) -> UInt64 {
    generation << 20 | UInt64(index)
  }

  private func unpack(_ ticket: UInt64) -> (generation: UInt64, index: Int)? {
    let index = Int(ticket & Self.indexMask)
    guard index < batches.count else { return nil }
    return (ticket >> 20, index)
  }

  private func laneStorage(for batchIndex: Int) -> UnsafeMutableBufferPointer<KMetalAcceleratorLaneSlot> {
    let start = batchIndex * lanesPerBatch
    return UnsafeMutableBufferPointer(
      start: lanes.baseAddress!.advanced(by: start), count: lanesPerBatch)
  }

  private func hashIndex(context: UInt64, queueRaw: UInt64) -> Int {
    var word = context ^ (queueRaw &* UInt64(0x9e37_79b9_7f4a_7c15))
    word ^= word >> 29
    word &*= UInt64(0xbf58_476d_1ce4_e5b9)
    word ^= word >> 32
    return Int(word % UInt64(lanesPerBatch))
  }

  private func queueIndex(_ queue: KMetalCommandQueue) -> Int {
    Int(queue.raw & KMetalCommandQueueTable.indexMask)
  }

  private func lane(
    in batchIndex: Int, evidence: KMetalAcceleratorCompletionEvidence
  ) -> Int? {
    let storage = laneStorage(for: batchIndex)
    var index = hashIndex(context: evidence.context, queueRaw: evidence.queue.raw)
    for _ in 0..<lanesPerBatch {
      guard storage[index].occupied else { return nil }
      if let publication = storage[index].publication,
        publication.context == evidence.context,
        publication.process == evidence.process,
        publication.queue.raw == evidence.queue.raw {
        return index
      }
      index = index + 1 == lanesPerBatch ? 0 : index + 1
    }
    return nil
  }

  private mutating func appendFormed(_ index: Int) {
    batches[index].previousFormed = formedTail
    batches[index].nextFormed = -1
    if formedTail >= 0 { batches[Int(formedTail)].nextFormed = Int32(index) }
    if formedHead < 0 { formedHead = Int32(index) }
    formedTail = Int32(index)
  }

  private mutating func removeFormed(_ index: Int) {
    let previous = batches[index].previousFormed
    let next = batches[index].nextFormed
    if previous >= 0 { batches[Int(previous)].nextFormed = next } else { formedHead = next }
    if next >= 0 { batches[Int(next)].previousFormed = previous } else { formedTail = previous }
    batches[index].previousFormed = -1
    batches[index].nextFormed = -1
  }

  private mutating func releaseQueueReference(raw: UInt64) {
    let index = Int(raw & KMetalCommandQueueTable.indexMask)
    guard index < queues.count, queues[index].occupied, queues[index].queueRaw == raw,
      queues[index].lanes > 0
    else { return }
    queues[index].lanes -= 1
    if queues[index].lanes == 0 {
      queues[index] = KMetalAcceleratorQueueSlot()
    }
  }

  private mutating func clearLanes(in batchIndex: Int, releaseQueueReferences: Bool) {
    let storage = laneStorage(for: batchIndex)
    var cursor = batches[batchIndex].liveHead
    while cursor >= 0 {
      let index = Int(cursor)
      cursor = storage[index].nextLive
      if releaseQueueReferences, let publication = storage[index].publication {
        releaseQueueReference(raw: publication.queue.raw)
      }
      storage[index] = KMetalAcceleratorLaneSlot()
    }
    batches[batchIndex].liveHead = -1
  }

  /// Form one firmware batch from validated accelerator lanes. Every lane is
  /// checked against this engine and device epoch, the current entitlement
  /// query, one operation class and the frozen verified-program resolution.
  /// A serial queue contributes at most one lane to a batch, and a lane whose
  /// serial is not newer than the newest still-live admitted serial of its
  /// queue is refused before any ownership is taken. Refusal forms no partial
  /// batch and consumes no generation.
  public mutating func form(
    _ admissions: UnsafeBufferPointer<KMetalAcceleratorWork>,
    entitled: (UInt64, UInt64) -> Bool
  ) -> UInt64? {
    guard power == .running, !admissions.isEmpty, admissions.count <= lanesPerBatch,
      freeHead >= 0, let first = admissions.first
    else { return nil }
    let firstPublication = first.publication
    guard firstPublication.adapter == facts.adapter,
      firstPublication.engine == facts.engine,
      firstPublication.epoch == facts.epoch
    else { return nil }
    var mixedOwnership = false
    for admission in admissions {
      let publication = admission.publication
      guard publication.adapter == facts.adapter,
        publication.engine == facts.engine,
        publication.epoch == facts.epoch,
        publication.operations == firstPublication.operations,
        entitled(publication.process, publication.operations)
      else { return nil }
      if publication.process != firstPublication.process
        || publication.context != firstPublication.context {
        mixedOwnership = true
      }
      let queueIndex = self.queueIndex(publication.queue)
      guard queueIndex < queues.count else { return nil }
      let state = queues[queueIndex]
      if state.occupied {
        guard state.queueRaw == publication.queue.raw,
          state.context == publication.context,
          publication.queueSerial > state.highestSerial
        else { return nil }
      }
    }
    guard !mixedOwnership || facts.isolatesConcurrentWork else { return nil }

    let batchIndex = Int(freeHead)
    guard batches[batchIndex].generation < Self.maximumGeneration else { return nil }
    let storage = laneStorage(for: batchIndex)
    for admission in admissions {
      let publication = admission.publication
      var index = hashIndex(context: publication.context, queueRaw: publication.queue.raw)
      var target: Int?
      for _ in 0..<lanesPerBatch {
        if storage[index].occupied {
          if storage[index].publication?.context == publication.context,
            storage[index].publication?.queue.raw == publication.queue.raw {
            break
          }
        } else {
          target = index
          break
        }
        index = index + 1 == lanesPerBatch ? 0 : index + 1
      }
      guard let slot = target, !storage[slot].occupied else {
        clearLanes(in: batchIndex, releaseQueueReferences: false)
        return nil
      }
      storage[slot].occupied = true
      storage[slot].publication = publication
      storage[slot].program = admission.program
      storage[slot].terminal = 0
      storage[slot].nextLive = batches[batchIndex].liveHead
      batches[batchIndex].liveHead = Int32(slot)
    }

    for admission in admissions {
      let publication = admission.publication
      let index = queueIndex(publication.queue)
      if queues[index].occupied {
        queues[index].highestSerial = publication.queueSerial
        queues[index].lanes += 1
      } else {
        queues[index].occupied = true
        queues[index].context = publication.context
        queues[index].queueRaw = publication.queue.raw
        queues[index].highestSerial = publication.queueSerial
        queues[index].lanes = 1
      }
    }

    freeHead = batches[batchIndex].nextFree
    batches[batchIndex].live = true
    batches[batchIndex].phase = kmetalAcceleratorFormed
    batches[batchIndex].faulted = false
    batches[batchIndex].itemCount = admissions.count
    batches[batchIndex].outstanding = admissions.count
    appendFormed(batchIndex)
    liveBatchCount += 1
    return Self.ticket(generation: batches[batchIndex].generation, index: batchIndex)
  }

  /// The current lifecycle state of one exact batch ticket.
  public func state(of ticket: UInt64) -> KMetalAcceleratorBatchState? {
    guard let unpacked = unpack(ticket), batches[unpacked.index].live,
      batches[unpacked.index].generation == unpacked.generation,
      let state = KMetalAcceleratorBatchState(rawValue: batches[unpacked.index].phase)
    else { return nil }
    return state
  }

  /// Execute the oldest formed batch. Firmware may run independent lanes of a
  /// batch concurrently, but batches themselves do not overtake one another;
  /// this is what keeps portions of one serial queue in order even when a
  /// queue appears in several live batches.
  public mutating func execute(_ ticket: UInt64) -> Bool {
    guard power == .running, activeExecution < 0, let unpacked = unpack(ticket)
    else { return false }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation,
      batches[index].phase == kmetalAcceleratorFormed,
      !batches[index].faulted, formedHead == Int32(index)
    else { return false }
    removeFormed(index)
    batches[index].phase = kmetalAcceleratorExecuting
    activeExecution = Int32(index)
    return true
  }

  private func event(
    batch ticket: UInt64, lane: KMetalAcceleratorLaneSlot,
    terminal: KMetalAcceleratorTerminal
  ) -> KMetalAcceleratorEvent? {
    guard let publication = lane.publication, let program = lane.program else { return nil }
    return KMetalAcceleratorEvent(
      batch: ticket, publication: publication, program: program, terminal: terminal)
  }

  /// Complete one exact lane of the executing batch. Evidence names the
  /// owning process, context, queue and serial because queue numbers are
  /// local object identities. Evidence that names no live unfinished lane is
  /// never retried or coalesced: it faults the batch, since firmware has lost
  /// the attribution needed to preserve memory and timeline isolation. The
  /// lane's terminal state is recorded before its event is published.
  public mutating func complete(
    batch ticket: UInt64, evidence: KMetalAcceleratorCompletionEvidence,
    terminal: KMetalAcceleratorTerminal,
    publish: (KMetalAcceleratorEvent) -> Void
  ) -> KMetalAcceleratorCompletionStatus {
    guard power != .lost else { return .lost }
    guard terminal == .finished || terminal == .failed,
      let unpacked = unpack(ticket)
    else { return .unknownBatch }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation
    else { return .unknownBatch }
    guard !batches[index].faulted else { return .faulted }
    guard batches[index].phase == kmetalAcceleratorExecuting,
      power == .running || power == .quiescing
    else { return .notExecuting }
    guard evidence.process != 0, evidence.context != 0, evidence.queueSerial != 0,
      let laneIndex = lane(in: index, evidence: evidence),
      batches[index].outstanding != 0
    else {
      batches[index].faulted = true
      return .invalid
    }
    let storage = laneStorage(for: index)
    guard storage[laneIndex].publication?.queueSerial == evidence.queueSerial,
      storage[laneIndex].terminal == 0,
      let output = event(batch: ticket, lane: storage[laneIndex], terminal: terminal)
    else {
      batches[index].faulted = true
      return .invalid
    }
    storage[laneIndex].terminal = terminal.rawValue
    batches[index].outstanding -= 1
    if batches[index].outstanding == 0 {
      batches[index].phase = kmetalAcceleratorDrained
      if activeExecution == Int32(index) { activeExecution = -1 }
    }
    publish(output)
    return .published
  }

  private mutating func retireBatch(_ index: Int) {
    if batches[index].phase == kmetalAcceleratorFormed { removeFormed(index) }
    if activeExecution == Int32(index) { activeExecution = -1 }
    let generation = batches[index].generation
    batches[index] = KMetalAcceleratorBatchSlot()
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

  /// Fail every still-unfinished lane exactly once. Positive terminal evidence
  /// already published is not rewritten; exact lane ownership still decides
  /// every failure event.
  private mutating func failLanes(
    batchIndex index: Int, terminal: KMetalAcceleratorTerminal,
    publish: (KMetalAcceleratorEvent) -> Void
  ) -> Int {
    let ticket = Self.ticket(generation: batches[index].generation, index: index)
    let storage = laneStorage(for: index)
    var published = 0
    var cursor = batches[index].liveHead
    while cursor >= 0 {
      let laneIndex = Int(cursor)
      cursor = storage[laneIndex].nextLive
      guard storage[laneIndex].terminal == 0 else { continue }
      storage[laneIndex].terminal = terminal.rawValue
      if batches[index].outstanding != 0 { batches[index].outstanding -= 1 }
      if let output = event(batch: ticket, lane: storage[laneIndex], terminal: terminal) {
        published += 1
        publish(output)
      }
    }
    return published
  }

  private mutating func failLanesAndRetire(
    batchIndex index: Int, publish: (KMetalAcceleratorEvent) -> Void
  ) -> Int {
    let published = failLanes(batchIndex: index, terminal: .powerLost, publish: publish)
    clearLanes(in: index, releaseQueueReferences: true)
    retireBatch(index)
    return published
  }

  /// Drain one batch for reset. Unfinished lanes receive `.reset` unless the
  /// batch had already faulted on ambiguous completion evidence, in which
  /// case they receive `.faulted`. The batch remains live in `.drained` until
  /// `retire` proves that non-execution references are gone.
  @discardableResult
  public mutating func drainForReset(
    _ ticket: UInt64, publish: (KMetalAcceleratorEvent) -> Void
  ) -> Int {
    guard let unpacked = unpack(ticket) else { return 0 }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation,
      batches[index].phase == kmetalAcceleratorFormed
        || batches[index].phase == kmetalAcceleratorExecuting
        || batches[index].phase == kmetalAcceleratorSuspended
    else { return 0 }
    if batches[index].phase == kmetalAcceleratorFormed { removeFormed(index) }
    if activeExecution == Int32(index) { activeExecution = -1 }
    let terminal: KMetalAcceleratorTerminal = batches[index].faulted ? .faulted : .reset
    let published = failLanes(batchIndex: index, terminal: terminal, publish: publish)
    batches[index].phase = kmetalAcceleratorDrained
    return published
  }

  /// Retire a fully drained batch after every non-execution reference the
  /// driver attached to it has drained. The callback guards family command
  /// storage, firmware bookkeeping, capture references and translations; this
  /// scheduler owns execution ordering, not those lifetimes. The callback is
  /// polled only after the ticket resolves to a live drained batch with no
  /// outstanding execution lanes, never for malformed, stale or active work.
  public mutating func retire(_ ticket: UInt64, referencesDrained: () -> Bool) -> Bool {
    guard let unpacked = unpack(ticket) else { return false }
    let index = unpacked.index
    guard batches[index].live, batches[index].generation == unpacked.generation,
      batches[index].phase == kmetalAcceleratorDrained,
      batches[index].outstanding == 0,
      referencesDrained()
    else { return false }
    clearLanes(in: index, releaseQueueReferences: true)
    retireBatch(index)
    return true
  }

  /// Close admission for a managed power transition. Already executing work
  /// may finish; formed batches remain owned queueing evidence.
  public mutating func beginQuiesce() -> Bool {
    guard power == .running else { return false }
    power = .quiescing
    return true
  }

  /// Enter a low-power state. Live execution can cross the transition only
  /// into `.suspended`, and only when trusted family capabilities and current
  /// firmware evidence both say its execution state was frozen bit-exactly.
  /// `.off` has no preserved execution context, so live work must drain or be
  /// explicitly failed before power removal; otherwise the driver must keep
  /// the transition open rather than silently dropping execution ownership.
  public mutating func finishQuiesce(
    target: KMetalAcceleratorPowerState, executionStatePreserved: Bool
  ) -> Bool {
    guard power == .quiescing, target == .suspended || target == .off else { return false }
    if activeExecution >= 0 {
      let index = Int(activeExecution)
      guard target == .suspended,
        facts.preservesExecutionState, executionStatePreserved,
        batches[index].phase == kmetalAcceleratorExecuting
      else { return false }
      batches[index].phase = kmetalAcceleratorSuspended
    }
    power = target
    return true
  }

  /// Resume the same device epoch after managed power removal. An epoch
  /// change is recovery, not power resumption, and must use reset draining.
  public mutating func resume(epoch currentEpoch: UInt64) -> Bool {
    guard power == .suspended || power == .off, currentEpoch == facts.epoch
    else { return false }
    if activeExecution >= 0 {
      let index = Int(activeExecution)
      guard batches[index].phase == kmetalAcceleratorSuspended else { return false }
      batches[index].phase = kmetalAcceleratorExecuting
    }
    power = .running
    return true
  }

  /// Terminal unexpected power loss for this device epoch. The active batch
  /// is failed first, then formed batches in formation order. Because batches
  /// execute in formation order and a serial queue contributes at most one
  /// lane to a batch, this order never publishes a later queue serial before
  /// its earlier owned work. No lane is retried in place; replacement work is
  /// admitted only under a fresh device epoch.
  @discardableResult
  public mutating func powerLost(_ publish: (KMetalAcceleratorEvent) -> Void) -> Int {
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
