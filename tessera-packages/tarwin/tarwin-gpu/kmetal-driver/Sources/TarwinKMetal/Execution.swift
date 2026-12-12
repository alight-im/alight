/// Power of the device execution engine an executor schedules for.
///
/// Admission is open only in `.running`. `.quiescing` closes new admission
/// while already admitted work keeps exact terminal ownership. An engine in
/// `.suspended` or `.off` is not executing, so completion evidence is not
/// honest there and is refused. `.lost` is terminal for the device epoch.
public enum KMetalExecutionPowerState: UInt8, Equatable {
  case running = 1
  case quiescing = 2
  case suspended = 3
  case off = 4
  case lost = 5
}

/// The fixed capabilities of one device execution engine.
///
/// `supportedCommands` is a bit mask indexed by ``KMetalCommandKind/rawValue``.
/// The executor is bound to one adapter, engine and device epoch so evidence
/// from another engine or a post-reset epoch cannot complete its work even if
/// a numeric queue ticket or serial collides.
public struct KMetalExecutionFacts: Equatable {
  public let adapter: UInt64
  public let engine: UInt64
  public let epoch: UInt64
  public let supportedCommands: UInt64

  public init(adapter: UInt64, engine: UInt64, epoch: UInt64, supportedCommands: UInt64) {
    self.adapter = adapter
    self.engine = engine
    self.epoch = epoch
    self.supportedCommands = supportedCommands
  }
}

/// Ownership phase of one admitted command-buffer execution.
public enum KMetalExecutionPhase: UInt8, Equatable {
  /// Validated and owned by the executor, not yet published to the engine.
  case formed = 1
  /// The oldest owned execution is waiting for a timeline point.
  case waiting = 2
  /// Published to the engine; only exact command evidence may finish it.
  case executing = 3
  /// Exactly one terminal event was published. The slot remains occupied
  /// until the caller proves that no software or hardware reference remains.
  case drained = 4
}

/// Whether a timeline point is a wait or a signal admission.
public enum KMetalExecutionTimelineUse: UInt8, Equatable {
  case wait = 1
  case signal = 2
}

/// Device-reported terminal state of one recorded command.
public enum KMetalExecutionCommandTerminal: UInt8, Equatable {
  case finished = 1
  case failed = 2
}

/// Terminal ownership of a whole command-buffer execution.
public enum KMetalExecutionOutcome: UInt8, Equatable {
  /// Every command completed positively.
  case finished = 1
  /// At least one honestly attributed command failed.
  case failed = 2
  /// Completion evidence became ambiguous or hostile; positive evidence was
  /// preserved but the execution cannot be reported successful.
  case faulted = 3
  /// Reset or drain discarded the work that had not already finished.
  case reset = 4
  /// Device power was lost before exact completion.
  case powerLost = 5

  /// Timelines carry completion or failure, never an indeterminate state.
  public var completed: Bool { self == .finished }
}

/// A deadline/work-interval pair carried by one execution.
///
/// Deadline zero is not representable: an absent schedule is represented by
/// nil, while a present deadline is positive evidence and is validated against
/// the queue's nonzero work-interval identity.
public struct KMetalExecutionSchedule: Equatable {
  public let deadline: UInt64
  public let workInterval: UInt64

  public init?(deadline: UInt64, workInterval: UInt64) {
    guard deadline != 0, workInterval != 0 else { return nil }
    self.deadline = deadline
    self.workInterval = workInterval
  }
}

/// The exact publication the family backend writes to its device.
///
/// The backend uses `ticket` to correlate later completion evidence. It reads
/// the frozen command records from the command buffer it associated with the
/// ticket at submission; this executor never copies device-specific encodings
/// into speculative shared memory.
public struct KMetalExecutionPublication: Equatable {
  public let ticket: UInt64
  public let queue: KMetalCommandQueue
  public let queueSerial: UInt64
  public let process: UInt64
  public let context: UInt64
  public let epoch: UInt64
  public let adapter: UInt64
  public let engine: UInt64
  public let operations: UInt64
  public let commandCount: Int
  public let deadline: UInt64
  public let workInterval: UInt64

  /// Construct publication evidence. This initializer is for the execution
  /// engine at the moment it publishes validated private commands to a family
  /// backend; the value is ownership evidence to compose and recheck, never
  /// authority merely because a caller constructed it.
  public init(
    ticket: UInt64, queue: KMetalCommandQueue, queueSerial: UInt64,
    process: UInt64, context: UInt64, epoch: UInt64, adapter: UInt64,
    engine: UInt64, operations: UInt64, commandCount: Int,
    deadline: UInt64, workInterval: UInt64
  ) {
    self.ticket = ticket
    self.queue = queue
    self.queueSerial = queueSerial
    self.process = process
    self.context = context
    self.epoch = epoch
    self.adapter = adapter
    self.engine = engine
    self.operations = operations
    self.commandCount = commandCount
    self.deadline = deadline
    self.workInterval = workInterval
  }
}

/// Exact terminal evidence for one command of one published execution.
public struct KMetalExecutionCommandEvidence: Equatable {
  public let queueSerial: UInt64
  public let commandIndex: Int
  public let terminal: KMetalExecutionCommandTerminal

  public init(
    queueSerial: UInt64, commandIndex: Int, terminal: KMetalExecutionCommandTerminal
  ) {
    self.queueSerial = queueSerial
    self.commandIndex = commandIndex
    self.terminal = terminal
  }
}

/// The exactly-once terminal event of one execution.
public struct KMetalExecutionEvent: Equatable {
  public let ticket: UInt64
  public let queue: KMetalCommandQueue
  public let queueSerial: UInt64
  public let process: UInt64
  public let context: UInt64
  public let epoch: UInt64
  public let adapter: UInt64
  public let engine: UInt64
  public let outcome: KMetalExecutionOutcome
  public let commandCount: Int
  public let finishedCommands: Int
  public let failedCommands: Int
}

/// Observable state of one submission ticket.
public struct KMetalExecutionState: Equatable {
  public let phase: KMetalExecutionPhase
  public let queue: KMetalCommandQueue
  public let queueSerial: UInt64
  public let operations: UInt64
  public let commandCount: Int
  public let terminals: Int
  public let faulted: Bool
}

/// Result of trying to make the oldest owned execution executable.
public enum KMetalExecutionService: Equatable {
  case idle
  case started(UInt64)
  case waiting(UInt64)
  case suspended
  case lost
}

/// Result of consuming command completion evidence.
public enum KMetalExecutionCompletionStatus: Equatable {
  /// The evidence attributed one previously unfinished command.
  case accepted
  /// That evidence completed the final unfinished command and published the
  /// execution's terminal event.
  case finished
  /// The evidence was stale, duplicate, foreign or otherwise ambiguous. It
  /// was not used as completion evidence and the execution was faulted.
  case faulted
  /// The ticket did not name a live submission of this executor generation.
  case unknown
  /// The submission is not published to the engine, so no device evidence can
  /// honestly exist for it.
  case notExecuting
  /// The engine power state cannot receive honest execution evidence.
  case powerClosed
}

/// Caller-owned execution slot.
public struct KMetalExecutionSlot {
  internal var occupied = false
  internal var generation: UInt64 = 1
  internal var phase: KMetalExecutionPhase = .formed
  internal var queue = KMetalCommandQueue(raw: 0)
  internal var queueSerial: UInt64 = 0
  internal var process: UInt64 = 0
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var adapter: UInt64 = 0
  internal var engine: UInt64 = 0
  internal var operations: UInt64 = 0
  internal var commandCount = 0
  internal var operationCount = 0
  internal var deadline: UInt64 = 0
  internal var workInterval: UInt64 = 0
  internal var terminals = 0
  internal var finishedCommands = 0
  internal var failedCommands = 0
  internal var faulted = false
  internal var useEnded = false
  internal var bufferIdentity: UInt64 = 0
  internal var executionUseEnded = false
  internal var nextFree: Int32 = -1
  internal var previousFormed: Int32 = -1
  internal var nextFormed: Int32 = -1

  public init() {}
}

/// Caller-owned per-command terminal storage. The executor owns only command
/// attribution; the validated command bytes remain in the command buffer.
public struct KMetalExecutionCommandSlot {
  internal var live = false
  internal var terminal: UInt8 = 0

  public init() {}
}

/// Caller-owned storage of one copied timeline operation. The rollback fields
/// are private admission evidence and have no public meaning.
public struct KMetalExecutionOperationSlot {
  internal var live = false
  internal var signal = false
  internal var timeline: UInt64 = 0
  internal var value: UInt64 = 0
  internal var previousHigh: UInt64 = 0
  internal var insertedState = false
  internal var usePinned = false

  public init() {}
}

/// Caller-owned monotonic signal state of one timeline identity.
public struct KMetalExecutionTimelineState {
  internal var occupied = false
  internal var identity: UInt64 = 0
  internal var highSignal: UInt64 = 0
  internal var uses = 0

  public init() {}
}

/// Caller-owned ordering state of one queue-table index.
public struct KMetalExecutionQueueState {
  internal var occupied = false
  internal var raw: UInt64 = 0
  internal var highSerial: UInt64 = 0
  internal var highDeadline: UInt64 = 0
  internal var liveSubmissions = 0

  public init() {}
}

/// A validated command execution owner for one KMetal device engine.
///
/// This is the missing executor side of ``KMetalCommandBuffer``'s contract.
/// Submission is explicit and happens only after the frozen private command
/// records are revalidated against the live context, exact queue generation,
/// queue operation mask, engine, family opcode mask, timeline rights and
/// monotonic timeline values. Nothing executes because bytes appeared in
/// client memory or because an object with the right numeric shape exists.
///
/// The executor is deliberately conservative: one execution is published at
/// a time, in admission order. That makes serial queue evidence unambiguous
/// even for a family whose firmware completion ring is unordered or shared.
/// Completion is exact: evidence must carry the publication ticket, queue
/// serial and command index. Duplicate, stale or foreign evidence faults only
/// that execution; it never completes neighbouring work. When every command
/// has terminal evidence, signal operations are delivered once in submission
/// order and exactly one terminal event is published. Reset and power loss
/// fail unfinished commands exactly once while preserving positive evidence.
///
/// Storage is caller-owned and fixed. Submission slots are direct-index
/// generation tickets; queue ordering is direct-indexed by the queue table's
/// ticket index; timeline signal ordering uses bounded open addressing. No
/// allocation occurs after initialization and no retired-history list is
/// scanned on the submission, completion or retirement path.
public struct KMetalExecutionEngine: ~Copyable {
  private static let ticketTag: UInt64 = 0x7 << 61
  private static let maximumGeneration: UInt64 = (1 << 49) - 1
  private static let hashMultiplier: UInt64 = 0x9E37_79B9_7F4A_7C15

  private let slots: UnsafeMutableBufferPointer<KMetalExecutionSlot>
  private let commands: UnsafeMutableBufferPointer<KMetalExecutionCommandSlot>
  private let operations: UnsafeMutableBufferPointer<KMetalExecutionOperationSlot>
  private let timelines: UnsafeMutableBufferPointer<KMetalExecutionTimelineState>
  private let queueStates: UnsafeMutableBufferPointer<KMetalExecutionQueueState>
  private let commandsPerSubmission: Int
  private let operationsPerSubmission: Int
  private var freeHead: Int32 = -1
  private var formedHead: Int32 = -1
  private var formedTail: Int32 = -1
  private var active: Int32 = -1
  /// Number of occupied submission slots.
  public private(set) var count = 0
  /// Current power ownership.
  public private(set) var power: KMetalExecutionPowerState = .running
  /// Whether executing state survives a suspended transition.
  public private(set) var executionStatePreserved = false
  public let facts: KMetalExecutionFacts

  /// Construct an executor over fixed pristine storage.
  ///
  /// `commands` and `timelineOperations` are partitioned equally across the
  /// submission slots, so the per-submission command and timeline-operation
  /// limits are both exact and allocation-free. `queueStateStorage` is indexed
  /// by the low index bits of ``KMetalCommandQueue`` tickets; it must cover
  /// the queue-table indices that can submit here. `timelineStates` bounds the
  /// number of distinct timeline identities with simultaneously live work.
  public init?(
    facts: KMetalExecutionFacts,
    submissions: UnsafeMutableBufferPointer<KMetalExecutionSlot>,
    commands: UnsafeMutableBufferPointer<KMetalExecutionCommandSlot>,
    timelineOperations: UnsafeMutableBufferPointer<KMetalExecutionOperationSlot>,
    timelineStates: UnsafeMutableBufferPointer<KMetalExecutionTimelineState>,
    queueStates: UnsafeMutableBufferPointer<KMetalExecutionQueueState>
  ) {
    guard !submissions.isEmpty, submissions.count <= 4096,
      !timelineStates.isEmpty, !queueStates.isEmpty,
      facts.adapter != 0, facts.engine != 0, facts.epoch != 0,
      commands.count % submissions.count == 0,
      timelineOperations.count % submissions.count == 0,
      commands.count / submissions.count != 0,
      timelineOperations.count / submissions.count != 0
    else { return nil }
    for index in submissions.indices where submissions[index].occupied { return nil }
    for index in commands.indices where commands[index].live { return nil }
    for index in timelineOperations.indices where timelineOperations[index].live { return nil }
    for index in timelineStates.indices where timelineStates[index].occupied { return nil }
    for index in queueStates.indices where queueStates[index].occupied { return nil }

    self.slots = submissions
    self.commands = commands
    operations = timelineOperations
    timelines = timelineStates
    self.queueStates = queueStates
    commandsPerSubmission = commands.count / submissions.count
    operationsPerSubmission = timelineOperations.count / submissions.count
    self.facts = facts
    for index in submissions.indices {
      submissions[index].generation = 1
      submissions[index].nextFree = Int32(index + 1)
    }
    submissions[submissions.count - 1].nextFree = -1
    freeHead = 0
  }

  private func ticket(index: Int) -> UInt64 {
    Self.ticketTag | slots[index].generation << 12 | UInt64(index)
  }

  /// Number of parallel submission slots. ``KMetalExecutionLane`` uses the
  /// same index space for its exact buffer associations; the value remains
  /// module-internal because ticket layout is not family API.
  internal var laneSubmissionCapacity: Int { slots.count }

  /// The submission slot the next successful admission will occupy in this
  /// serialized executor, or nil when admission is impossible for want of a
  /// slot. Other refusal causes are still validated by ``submit``.
  internal var laneNextSubmissionIndex: Int? {
    freeHead >= 0 ? Int(freeHead) : nil
  }

  /// Total fixed timeline-operation storage. A power-loss drain can publish
  /// signals for every live submission, so the lane's fixed signal journal is
  /// dimensioned by this count rather than by a client-visible execution
  /// count.
  internal var laneTimelineOperationCapacity: Int { operations.count }

  /// Decode only the direct index bits of a ticket for lane association
  /// storage. This performs no generation or occupancy proof by itself; the
  /// caller uses it after accepting a ticket from this serialized engine.
  internal static func laneTicketIndex(_ ticket: UInt64, capacity: Int) -> Int? {
    guard ticket & (0x7 << 61) == ticketTag else { return nil }
    let index = Int(ticket & 0xFFF)
    return index >= 0 && index < capacity ? index : nil
  }

  /// Resolve a live or drained generation ticket to its direct slot index
  /// for the lane's parallel association storage.
  internal func laneIndex(of ticket: UInt64) -> Int? { index(of: ticket) }

  private func index(of ticket: UInt64) -> Int? {
    guard ticket & (0x7 << 61) == Self.ticketTag else { return nil }
    let index = Int(ticket & 0xFFF)
    guard index >= 0, index < slots.count,
      slots[index].occupied,
      slots[index].generation == (ticket >> 12) & Self.maximumGeneration
    else { return nil }
    return index
  }

  private func commandPosition(_ submission: Int, _ command: Int) -> Int {
    submission * commandsPerSubmission + command
  }

  private func operationPosition(_ submission: Int, _ operation: Int) -> Int {
    submission * operationsPerSubmission + operation
  }

  private func timelineIndex(_ identity: UInt64) -> Int? {
    guard !timelines.isEmpty else { return nil }
    let home = Int((identity &* Self.hashMultiplier) % UInt64(timelines.count))
    var probe = home
    while true {
      if !timelines[probe].occupied { return nil }
      if timelines[probe].identity == identity { return probe }
      probe = (probe + 1) % timelines.count
      if probe == home { return nil }
    }
  }

  private func timelineInsertIndex(_ identity: UInt64) -> Int? {
    guard !timelines.isEmpty else { return nil }
    let home = Int((identity &* Self.hashMultiplier) % UInt64(timelines.count))
    var probe = home
    while true {
      if !timelines[probe].occupied { return probe }
      if timelines[probe].identity == identity { return probe }
      probe = (probe + 1) % timelines.count
      if probe == home { return nil }
    }
  }

  private static func probePasses(home: Int, cursor: Int, hole: Int) -> Bool {
    if home < cursor { return hole >= home && hole < cursor }
    if home > cursor { return hole >= home || hole < cursor }
    return false
  }

  /// Release monotonic state for a timeline object whose driver object has
  /// been destroyed. It is refused while any admitted operation still names
  /// the identity; object identities must therefore be generation-unique.
  public mutating func releaseTimeline(_ identity: UInt64) -> Bool {
    guard let start = timelineIndex(identity), timelines[start].uses == 0 else { return false }
    var hole = start
    var cursor = (hole + 1) % timelines.count
    // Open-address deletion ordinarily stops at the first empty cell. A full
    // table has no such cell before the probe returns to the deleted home, so
    // bound the backward-shift scan by the table's exact occupancy. Counting
    // the deleted home also makes a one-entry table terminate before it can
    // treat that home as a movable successor.
    var examined = 1
    while examined < timelines.count, timelines[cursor].occupied {
      let movedIdentity = timelines[cursor].identity
      let home = Int((movedIdentity &* Self.hashMultiplier) % UInt64(timelines.count))
      if Self.probePasses(home: home, cursor: cursor, hole: hole) {
        timelines[hole] = timelines[cursor]
        hole = cursor
        timelines[hole].occupied = false
      }
      cursor = (cursor + 1) % timelines.count
      examined += 1
    }
    timelines[hole] = KMetalExecutionTimelineState()
    return true
  }

  private func operationMask(for command: KMetalRecordedCommand) -> UInt64 {
    switch command.kind {
    case .fill, .copy, .textureCopy, .bufferTextureCopy, .mipmapGeneration,
      .draw, .indexedDraw, .indirectDraw, .indirectIndexedDraw, .meshDraw,
      .indirectMeshDraw:
      return KMetalOperation.render
    case .dispatch, .indirectDispatch, .acceleratorInvoke:
      return KMetalOperation.compute
    case .videoDecode:
      return KMetalOperation.videoDecode
    case .videoEncode:
      return KMetalOperation.videoEncode
    case .barrier:
      guard let barrier = command.barrier else { return 0 }
      let stages = barrier.afterStages | barrier.beforeStages
      var mask: UInt64 = 0
      if stages & (KMetalStage.dispatch | KMetalStage.machineLearning) != 0 {
        mask |= KMetalOperation.compute
      }
      if stages & ~(KMetalStage.dispatch | KMetalStage.machineLearning) != 0 {
        mask |= KMetalOperation.render
      }
      return mask
    }
  }

  private func pipeline(of command: KMetalRecordedCommand) -> KMetalRecordedPipeline? {
    if let dispatch = command.dispatch { return dispatch.pipeline }
    if let dispatch = command.indirectDispatch { return dispatch.pipeline }
    if let draw = command.draw { return draw.pipeline }
    if let draw = command.indexedDraw { return draw.pipeline }
    if let draw = command.indirectDraw { return draw.pipeline }
    if let draw = command.indirectIndexedDraw { return draw.pipeline }
    if let draw = command.meshDraw { return draw.pipeline }
    if let draw = command.indirectMeshDraw { return draw.pipeline }
    if let invocation = command.acceleratorInvocation { return invocation.pipeline }
    return nil
  }

  private func queueStateIndex(_ queue: KMetalCommandQueue) -> Int {
    Int(queue.raw & KMetalCommandQueueTable.indexMask)
  }

  private mutating func rollbackTimelineAdmission(
    submission index: Int, through count: Int,
    endTimelineUse: (UInt64) -> Void
  ) {
    guard count != 0 else { return }
    var position = count - 1
    while position >= 0 {
      let operationIndex = operationPosition(index, position)
      let operation = operations[operationIndex]
      if operation.live, let stateIndex = timelineIndex(operation.timeline) {
        if operation.insertedState {
          timelines[stateIndex] = KMetalExecutionTimelineState()
        } else {
          timelines[stateIndex].highSignal = operation.previousHigh
          timelines[stateIndex].uses -= 1
        }
      }
      let endTimeline = operation.live && operation.usePinned ? operation.timeline : nil
      operations[operationIndex] = KMetalExecutionOperationSlot()
      if let endTimeline { endTimelineUse(endTimeline) }
      if position == 0 { break }
      position -= 1
    }
  }

  /// Reverse the exactly unpublished admission of `index` after its
  /// recovery-tracking enrollment was refused. This is not terminal failure:
  /// the ticket never became visible to the caller or the device, so no
  /// signal, completion event or failure ownership may be published. Every
  /// object, timeline, queue and fixed-storage effect of admission therefore
  /// returns bit-for-bit to the state it had before the attempt.
  private mutating func rollbackUnpublishedAdmission(
    submission index: Int, queue: KMetalCommandQueue, queueIndex: Int,
    queueWasOccupied: Bool, previousHighSerial: UInt64, previousHighDeadline: UInt64,
    nextFree: Int32,
    buffer: inout KMetalCommandBuffer, queues: inout KMetalCommandQueueTable,
    endTimelineUse: (UInt64) -> Void
  ) {
    for commandIndex in 0..<slots[index].commandCount {
      commands[commandPosition(index, commandIndex)] = KMetalExecutionCommandSlot()
    }
    buffer.endExecutionUse()
    rollbackTimelineAdmission(
      submission: index, through: slots[index].operationCount, endTimelineUse: endTimelineUse)
    queues.endUse(queue)
    if queueWasOccupied {
      queueStates[queueIndex].highSerial = previousHighSerial
      queueStates[queueIndex].highDeadline = previousHighDeadline
      if queueStates[queueIndex].liveSubmissions != 0 {
        queueStates[queueIndex].liveSubmissions -= 1
      }
    } else {
      queueStates[queueIndex] = KMetalExecutionQueueState()
    }
    let generation = slots[index].generation
    slots[index] = KMetalExecutionSlot()
    slots[index].generation = generation
    slots[index].nextFree = nextFree
    freeHead = Int32(index)
  }

  private mutating func appendFormed(index: Int) {
    slots[index].previousFormed = formedTail
    slots[index].nextFormed = -1
    if formedTail >= 0 {
      slots[Int(formedTail)].nextFormed = Int32(index)
    } else {
      formedHead = Int32(index)
    }
    formedTail = Int32(index)
  }

  private mutating func removeFormed(index: Int) {
    let previous = slots[index].previousFormed
    let next = slots[index].nextFormed
    if previous >= 0 {
      slots[Int(previous)].nextFormed = next
    } else if formedHead == Int32(index) {
      formedHead = next
    }
    if next >= 0 {
      slots[Int(next)].previousFormed = previous
    } else if formedTail == Int32(index) {
      formedTail = previous
    }
    slots[index].previousFormed = -1
    slots[index].nextFormed = -1
  }

  /// Validate and take ownership of one committed command buffer.
  ///
  /// `serial` is the queue's publication order and must be nonzero and strictly
  /// increasing for that exact queue generation. Every wait and signal is
  /// resolved by `admitTimeline`, which must validate the live object and its
  /// wait or signal right without mutating it. This overload is for timeline
  /// objects whose owner keeps lifetime outside the executor; use the full
  /// overload when admission itself must pin the object. The executor itself
  /// validates and reserves monotonic signal ordering in formation order.
  /// `validateCommand` is the family opcode/range validator and receives only
  /// the frozen private command copy. Nothing is published here; after
  /// admission the family calls ``service(reached:publish:)`` and publishes
  /// exactly the returned ticket.
  ///
  /// A nonzero ticket means one queue use and one exact command-buffer
  /// execution lease are counted. The queue use ends when the execution reaches
  /// terminal ownership; the buffer lease ends only through
  /// ``releaseExecution(_:buffer:)`` after that terminal ownership. Until then
  /// neither the queue nor the objects named by the buffer can drain behind
  /// the device.
  ///
  /// This overload is only for a composition whose timeline identities are
  /// not destructible objects. Shared-event objects must use the full
  /// overload so admission, rollback and retirement pin them exactly.
  public mutating func submit(
    queue: KMetalCommandQueue,
    serial: UInt64,
    buffer: inout KMetalCommandBuffer,
    timelineOperations operationsInput: UnsafeBufferPointer<KMetalTimelineOperation>,
    schedule: KMetalExecutionSchedule?,
    context: borrowing KMetalContext,
    queues: inout KMetalCommandQueueTable,
    realtimeAuthority: Bool,
    admitTimeline: (KMetalTimelinePoint, KMetalExecutionTimelineUse, KMetalCommandQueueDescription) -> Bool,
    validateCommand: (KMetalRecordedCommand, KMetalCommandQueueDescription) -> Bool
  ) -> UInt64? {
    submit(
      queue: queue, serial: serial, buffer: &buffer, timelineOperations: operationsInput,
      schedule: schedule, context: context, queues: &queues,
      realtimeAuthority: realtimeAuthority, admitTimeline: admitTimeline,
      validateCommand: validateCommand,
      beginTimelineUse: { _ in true }, endTimelineUse: { _ in })
  }

  /// Validate and take ownership of one committed command buffer, pinning
  /// every timeline object its operations name.
  ///
  /// `beginTimelineUse` runs only after `admitTimeline` has validated the
  /// object and right. If any later admission check fails, every pin already
  /// taken is rolled back through `endTimelineUse`; a successful admission
  /// keeps each pin until retirement, never merely until publication or
  /// terminal evidence. Pinning is per operation because operation storage is
  /// what continues to name the identity.
  public mutating func submit(
    queue: KMetalCommandQueue,
    serial: UInt64,
    buffer: inout KMetalCommandBuffer,
    timelineOperations operationsInput: UnsafeBufferPointer<KMetalTimelineOperation>,
    schedule: KMetalExecutionSchedule?,
    context: borrowing KMetalContext,
    queues: inout KMetalCommandQueueTable,
    realtimeAuthority: Bool,
    admitTimeline: (KMetalTimelinePoint, KMetalExecutionTimelineUse, KMetalCommandQueueDescription) -> Bool,
    validateCommand: (KMetalRecordedCommand, KMetalCommandQueueDescription) -> Bool,
    beginTimelineUse: (UInt64) -> Bool,
    endTimelineUse: (UInt64) -> Void
  ) -> UInt64? {
    submit(
      queue: queue, serial: serial, buffer: &buffer, timelineOperations: operationsInput,
      schedule: schedule, context: context, queues: &queues,
      realtimeAuthority: realtimeAuthority, admitTimeline: admitTimeline,
      validateCommand: validateCommand, beginTimelineUse: beginTimelineUse,
      endTimelineUse: endTimelineUse, enrollExecution: { _ in true })
  }

  /// Validate and take ownership of one committed command buffer only when
  /// its recovery-tracking enrollment also succeeds.
  ///
  /// `enrollExecution` is called exactly once, after every validation,
  /// object pin and lifetime reference of admission has succeeded and before
  /// the ticket is linked into the formed-work queue or returned. Its false
  /// answer refuses the submission as a whole: because nothing was published
  /// or returned, the engine rolls back those references exactly instead of
  /// manufacturing a reset failure or leaving execution recovery unable to
  /// find live work. A true answer makes enrollment and admission one
  /// serialized outcome. The hook is for fixed recovery bookkeeping only; it
  /// must not reenter this engine, publish the ticket itself or retain it
  /// after answering false.
  public mutating func submit(
    queue: KMetalCommandQueue,
    serial: UInt64,
    buffer: inout KMetalCommandBuffer,
    timelineOperations operationsInput: UnsafeBufferPointer<KMetalTimelineOperation>,
    schedule: KMetalExecutionSchedule?,
    context: borrowing KMetalContext,
    queues: inout KMetalCommandQueueTable,
    realtimeAuthority: Bool,
    admitTimeline: (KMetalTimelinePoint, KMetalExecutionTimelineUse, KMetalCommandQueueDescription) -> Bool,
    validateCommand: (KMetalRecordedCommand, KMetalCommandQueueDescription) -> Bool,
    beginTimelineUse: (UInt64) -> Bool,
    endTimelineUse: (UInt64) -> Void,
    enrollExecution: (UInt64) -> Bool
  ) -> UInt64? {
    guard power == .running, serial != 0, freeHead >= 0,
      buffer.committed, !buffer.finished, buffer.commandCount != 0,
      buffer.commandCount <= commandsPerSubmission,
      operationsInput.count <= operationsPerSubmission,
      buffer.process == context.process, buffer.context == context.id,
      buffer.epoch == context.epoch, context.epoch == facts.epoch, context.acceptsWork,
      let queueDescription = queues.resolve(queue, context: context),
      queueDescription.adapter == facts.adapter, queueDescription.engine == facts.engine
    else { return nil }

    let queueIndex = queueStateIndex(queue)
    guard queueIndex < queueStates.count else { return nil }
    if queueStates[queueIndex].occupied {
      guard queueStates[queueIndex].raw == queue.raw,
        serial > queueStates[queueIndex].highSerial
      else { return nil }
    }
    if let schedule {
      guard queueDescription.workInterval != 0,
        schedule.workInterval == queueDescription.workInterval
      else { return nil }
      if queueStates[queueIndex].occupied,
        schedule.deadline <= queueStates[queueIndex].highDeadline
      { return nil }
    }

    var requiredOperations: UInt64 = 0
    for commandIndex in 0..<buffer.commandCount {
      guard let command = buffer.command(commandIndex),
        facts.supportedCommands & (UInt64(1) << UInt64(command.kind.rawValue)) != 0,
        validateCommand(command, queueDescription)
      else { return nil }
      var mask = operationMask(for: command)
      if let pipeline = pipeline(of: command) {
        guard pipeline.engine == facts.engine, pipeline.programCount != 0 else { return nil }
        mask |= pipeline.operation
      }
      requiredOperations |= mask
    }
    guard requiredOperations != 0,
      requiredOperations & ~queueDescription.operations == 0,
      context.permits(requiredOperations)
    else { return nil }

    let queueWasOccupied = queueStates[queueIndex].occupied
    let previousQueueHighSerial = queueStates[queueIndex].highSerial
    let previousQueueHighDeadline = queueStates[queueIndex].highDeadline
    guard queues.beginUse(
      queue, context: context, operations: requiredOperations,
      realtimeAuthority: realtimeAuthority)
    else { return nil }

    let index = Int(freeHead)
    var admittedOperations = 0
    for operation in operationsInput {
      let point: KMetalTimelinePoint
      let isSignal: Bool
      switch operation {
      case .wait(let wait):
        point = wait
        isSignal = false
      case .signal(let signal):
        point = signal
        isSignal = true
      }
      guard point.timeline != 0, point.value != 0,
        admitTimeline(point, isSignal ? .signal : .wait, queueDescription)
      else {
        rollbackTimelineAdmission(submission: index, through: admittedOperations, endTimelineUse: endTimelineUse)
        queues.endUse(queue)
        return nil
      }
      guard let timelineIndex = timelineInsertIndex(point.timeline),
        beginTimelineUse(point.timeline)
      else {
        rollbackTimelineAdmission(submission: index, through: admittedOperations, endTimelineUse: endTimelineUse)
        queues.endUse(queue)
        return nil
      }
      let operationIndex = operationPosition(index, admittedOperations)
      operations[operationIndex].live = true
      operations[operationIndex].usePinned = true
      operations[operationIndex].signal = isSignal
      operations[operationIndex].timeline = point.timeline
      operations[operationIndex].value = point.value
      operations[operationIndex].insertedState = !timelines[timelineIndex].occupied
      operations[operationIndex].previousHigh = timelines[timelineIndex].occupied
        ? timelines[timelineIndex].highSignal : 0
      if operations[operationIndex].insertedState {
        timelines[timelineIndex].occupied = true
        timelines[timelineIndex].identity = point.timeline
        timelines[timelineIndex].highSignal = 0
        timelines[timelineIndex].uses = 1
      } else {
        timelines[timelineIndex].uses += 1
      }
      if isSignal {
        guard point.value > timelines[timelineIndex].highSignal else {
          rollbackTimelineAdmission(submission: index, through: admittedOperations + 1, endTimelineUse: endTimelineUse)
          queues.endUse(queue)
          return nil
        }
        timelines[timelineIndex].highSignal = point.value
      }
      admittedOperations += 1
    }

    guard buffer.beginExecutionUse() else {
      rollbackTimelineAdmission(submission: index, through: admittedOperations, endTimelineUse: endTimelineUse)
      queues.endUse(queue)
      return nil
    }
    let nextFree = slots[index].nextFree
    freeHead = nextFree
    slots[index].occupied = true
    slots[index].phase = .formed
    slots[index].queue = queue
    slots[index].queueSerial = serial
    slots[index].process = context.process
    slots[index].context = context.id
    slots[index].epoch = context.epoch
    slots[index].adapter = facts.adapter
    slots[index].engine = facts.engine
    slots[index].operations = requiredOperations
    slots[index].commandCount = buffer.commandCount
    slots[index].operationCount = operationsInput.count
    slots[index].deadline = schedule?.deadline ?? 0
    slots[index].workInterval = schedule?.workInterval ?? 0
    slots[index].terminals = 0
    slots[index].finishedCommands = 0
    slots[index].failedCommands = 0
    slots[index].faulted = false
    slots[index].useEnded = false
    slots[index].bufferIdentity = buffer.storageIdentity
    slots[index].executionUseEnded = false
    for commandIndex in 0..<buffer.commandCount {
      let position = commandPosition(index, commandIndex)
      commands[position].live = true
      commands[position].terminal = 0
    }

    if queueStates[queueIndex].occupied {
      queueStates[queueIndex].highSerial = serial
      if let schedule { queueStates[queueIndex].highDeadline = schedule.deadline }
    } else {
      queueStates[queueIndex].occupied = true
      queueStates[queueIndex].raw = queue.raw
      queueStates[queueIndex].highSerial = serial
      queueStates[queueIndex].highDeadline = schedule?.deadline ?? 0
      queueStates[queueIndex].liveSubmissions = 0
    }
    queueStates[queueIndex].liveSubmissions += 1
    let admissionTicket = ticket(index: index)
    guard enrollExecution(admissionTicket) else {
      rollbackUnpublishedAdmission(
        submission: index, queue: queue, queueIndex: queueIndex,
        queueWasOccupied: queueWasOccupied,
        previousHighSerial: previousQueueHighSerial,
        previousHighDeadline: previousQueueHighDeadline,
        nextFree: nextFree,
        buffer: &buffer, queues: &queues, endTimelineUse: endTimelineUse)
      return nil
    }
    appendFormed(index: index)
    count += 1
    return admissionTicket
  }

  /// The state of one live or drained submission ticket.
  public func state(of ticket: UInt64) -> KMetalExecutionState? {
    guard let index = index(of: ticket) else { return nil }
    return KMetalExecutionState(
      phase: slots[index].phase, queue: slots[index].queue,
      queueSerial: slots[index].queueSerial, operations: slots[index].operations,
      commandCount: slots[index].commandCount, terminals: slots[index].terminals,
      faulted: slots[index].faulted)
  }

  /// Try to publish the oldest owned execution.
  ///
  /// Waits are interrogated in their recorded order. If any wait is not
  /// reached the execution remains exactly where it is and blocks later work;
  /// this conservative ordering is what makes serial queue evidence portable
  /// across family firmware. `publish` runs only after every wait is reached,
  /// and is passed the immutable publication facts of the exact ticket that
  /// transitions to `.executing`.
  public mutating func service(
    reached: (KMetalTimelinePoint) -> Bool,
    publish: (KMetalExecutionPublication) -> Void
  ) -> KMetalExecutionService {
    switch power {
    case .lost: return .lost
    case .suspended, .off: return .suspended
    case .running, .quiescing: break
    }
    guard active < 0, power == .running, formedHead >= 0 else { return .idle }
    let index = Int(formedHead)
    for operationIndex in 0..<slots[index].operationCount {
      let position = operationPosition(index, operationIndex)
      let operation = operations[position]
      guard operation.live else { continue }
      if !operation.signal,
        !reached(KMetalTimelinePoint(timeline: operation.timeline, value: operation.value))
      {
        slots[index].phase = .waiting
        return .waiting(ticket(index: index))
      }
    }
    removeFormed(index: index)
    slots[index].phase = .executing
    active = Int32(index)
    publish(
      KMetalExecutionPublication(
        ticket: ticket(index: index), queue: slots[index].queue,
        queueSerial: slots[index].queueSerial, process: slots[index].process,
        context: slots[index].context, epoch: slots[index].epoch,
        adapter: slots[index].adapter, engine: slots[index].engine,
        operations: slots[index].operations, commandCount: slots[index].commandCount,
        deadline: slots[index].deadline, workInterval: slots[index].workInterval))
    return .started(ticket(index: index))
  }

  private mutating func endQueueUse(index: Int, queues: inout KMetalCommandQueueTable) {
    guard !slots[index].useEnded else { return }
    queues.endUse(slots[index].queue)
    slots[index].useEnded = true
    let queueIndex = queueStateIndex(slots[index].queue)
    if queueIndex < queueStates.count, queueStates[queueIndex].occupied,
      queueStates[queueIndex].raw == slots[index].queue.raw,
      queueStates[queueIndex].liveSubmissions != 0
    {
      queueStates[queueIndex].liveSubmissions -= 1
    }
  }

  private mutating func terminalize(
    index: Int, outcome: KMetalExecutionOutcome,
    queues: inout KMetalCommandQueueTable,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) {
    guard slots[index].phase != .drained else { return }
    if slots[index].phase == .formed || slots[index].phase == .waiting {
      removeFormed(index: index)
    }
    if active == Int32(index) { active = -1 }
    slots[index].phase = .drained
    for operationIndex in 0..<slots[index].operationCount {
      let position = operationPosition(index, operationIndex)
      let operation = operations[position]
      if operation.live && operation.signal {
        deliverSignal(
          KMetalTimelinePoint(timeline: operation.timeline, value: operation.value), outcome)
      }
    }
    endQueueUse(index: index, queues: &queues)
    publishEvent(
      KMetalExecutionEvent(
        ticket: ticket(index: index), queue: slots[index].queue,
        queueSerial: slots[index].queueSerial, process: slots[index].process,
        context: slots[index].context, epoch: slots[index].epoch,
        adapter: slots[index].adapter, engine: slots[index].engine,
        outcome: outcome, commandCount: slots[index].commandCount,
        finishedCommands: slots[index].finishedCommands,
        failedCommands: slots[index].failedCommands))
  }

  /// Consume exact device completion evidence for one command.
  ///
  /// The evidence is accepted only for the active publication of `ticket`, in
  /// the running or quiescing engine states, with the published queue serial
  /// and a previously unfinished in-range command index. Positive evidence is
  /// never rewritten: a later duplicate or out-of-order foreign report faults
  /// the execution rather than replacing or extending completion. When the
  /// final command becomes terminal, the terminal event and all signals are
  /// published exactly once before this call returns `.finished`.
  public mutating func complete(
    ticket: UInt64, evidence: KMetalExecutionCommandEvidence,
    queues: inout KMetalCommandQueueTable,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) -> KMetalExecutionCompletionStatus {
    guard power == .running || power == .quiescing else { return .powerClosed }
    guard let index = index(of: ticket) else { return .unknown }
    guard slots[index].phase == .executing, active == Int32(index) else { return .notExecuting }
    guard evidence.queueSerial == slots[index].queueSerial,
      evidence.commandIndex >= 0, evidence.commandIndex < slots[index].commandCount
    else {
      slots[index].faulted = true
      return .faulted
    }
    let position = commandPosition(index, evidence.commandIndex)
    guard commands[position].live, commands[position].terminal == 0 else {
      slots[index].faulted = true
      return .faulted
    }
    commands[position].terminal = evidence.terminal.rawValue
    slots[index].terminals += 1
    if evidence.terminal == .finished {
      slots[index].finishedCommands += 1
    } else {
      slots[index].failedCommands += 1
    }
    guard slots[index].terminals == slots[index].commandCount else { return .accepted }
    let outcome: KMetalExecutionOutcome = slots[index].faulted
      ? .faulted
      : (slots[index].failedCommands == 0 ? .finished : .failed)
    terminalize(
      index: index, outcome: outcome, queues: &queues,
      deliverSignal: deliverSignal, publishEvent: publishEvent)
    return .finished
  }

  /// Fail one owned execution exactly once, preserving positive evidence.
  ///
  /// This is the reset/discard path for a command execution the device will
  /// not finish. Positive command evidence remains counted; unfinished slots
  /// are not rewritten as successful because neither reset nor a deadline is
  /// completion evidence.
  public mutating func drainForReset(
    ticket: UInt64, queues: inout KMetalCommandQueueTable,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) -> Bool {
    guard let index = index(of: ticket), slots[index].phase != .drained else { return false }
    let outcome: KMetalExecutionOutcome = slots[index].faulted ? .faulted : .reset
    terminalize(
      index: index, outcome: outcome, queues: &queues,
      deliverSignal: deliverSignal, publishEvent: publishEvent)
    return true
  }

  /// End the exact command-buffer execution reference after terminal ownership.
  ///
  /// The buffer must be the same caller-owned record storage admitted for
  /// `ticket`; process, context and command-count similarity is not identity.
  /// While this reference exists every ``KMetalCommandBuffer/finish`` overload
  /// refuses to end object uses. After this call the family finishes the buffer
  /// through the overload matching the objects its commands name, then retires
  /// the execution slot. Ending is exactly-once and is valid only in `.drained`
  /// ownership, never merely because work was published or a deadline passed.
  public mutating func releaseExecution(
    _ ticket: UInt64, buffer: inout KMetalCommandBuffer
  ) -> Bool {
    guard let index = index(of: ticket), slots[index].phase == .drained,
      !slots[index].executionUseEnded,
      slots[index].bufferIdentity == buffer.storageIdentity
    else { return false }
    buffer.endExecutionUse()
    slots[index].executionUseEnded = true
    return true
  }

  /// Retire a drained execution after every nonexecution reference is gone.
  ///
  /// The exact command-buffer execution lease must already have ended through
  /// ``releaseExecution(_:buffer:)``. The caller's proof covers software
  /// publication references, completion-ring references, tracing and diagnostic
  /// references. It is polled only after the ticket resolves to that exact
  /// drained execution whose buffer lease ended, never for malformed, stale,
  /// active or still leased work. Retirement releases the fixed command and
  /// timeline-operation storage and the generation ticket; it does not finish
  /// the command buffer or its objects because only the family knows which
  /// finish overload applies. This overload is for timeline objects whose
  /// owner keeps lifetime outside the executor; use the full overload when
  /// admission pinned object identities through the executor.
  public mutating func retire(_ ticket: UInt64, referencesDrained: () -> Bool) -> Bool {
    retire(ticket, referencesDrained: referencesDrained, endTimelineUse: { _ in })
  }

  /// Retire with the exact inverse of the admission pin callback.
  /// `endTimelineUse` runs once for every operation still held by the slot,
  /// after the operation storage can no longer publish or signal that
  /// identity.
  public mutating func retire(
    _ ticket: UInt64, referencesDrained: () -> Bool,
    endTimelineUse: (UInt64) -> Void
  ) -> Bool {
    guard let index = index(of: ticket),
      slots[index].phase == .drained, slots[index].executionUseEnded,
      referencesDrained()
    else { return false }
    for operationIndex in 0..<slots[index].operationCount {
      let position = operationPosition(index, operationIndex)
      if operations[position].live,
        let timelineIndex = timelineIndex(operations[position].timeline),
        timelines[timelineIndex].uses != 0
      {
        timelines[timelineIndex].uses -= 1
      }
      let endTimeline =
        operations[position].live && operations[position].usePinned
        ? operations[position].timeline : nil
      operations[position] = KMetalExecutionOperationSlot()
      if let endTimeline { endTimelineUse(endTimeline) }
    }
    for commandIndex in 0..<slots[index].commandCount {
      commands[commandPosition(index, commandIndex)] = KMetalExecutionCommandSlot()
    }
    let generation = slots[index].generation
    slots[index] = KMetalExecutionSlot()
    if generation < Self.maximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].generation = generation
      slots[index].nextFree = -1
    }
    count -= 1
    return true
  }

  /// Release ordering state after the queue generation itself has drained.
  /// It is refused while this executor still owns formed, waiting or executing
  /// work for that exact generation.
  public mutating func retireQueue(_ queue: KMetalCommandQueue) -> Bool {
    let index = queueStateIndex(queue)
    guard index < queueStates.count, queueStates[index].occupied,
      queueStates[index].raw == queue.raw, queueStates[index].liveSubmissions == 0
    else { return false }
    queueStates[index] = KMetalExecutionQueueState()
    return true
  }

  /// Begin closing the engine to new work.
  public mutating func beginQuiesce() {
    if power == .running { power = .quiescing }
  }

  /// Finish a quiesce into `.suspended` or `.off` only when executing work is
  /// either absent or positively preserved. `.off` never preserves execution.
  public mutating func finishQuiesce(
    target: KMetalExecutionPowerState, executionStatePreserved: Bool
  ) -> Bool {
    guard power == .quiescing, target == .suspended || target == .off else { return false }
    if active >= 0 && (!executionStatePreserved || target == .off) { return false }
    power = target
    self.executionStatePreserved = executionStatePreserved && target == .suspended
    return true
  }

  /// Resume a suspended or powered-off engine in the same device epoch. A
  /// suspended active execution must have positive preservation evidence; an
  /// off transition was already refused while active execution existed.
  public mutating func resume(slotEpoch currentEpoch: UInt64) -> Bool {
    guard power == .suspended || power == .off, currentEpoch == facts.epoch else { return false }
    if active >= 0, !executionStatePreserved { return false }
    power = .running
    executionStatePreserved = false
    return true
  }

  /// Lose device power. Every formed, waiting and executing execution is
  /// failed exactly once in ownership order; already drained submissions are
  /// not scanned or failed again. Queue ordering state of the lost epoch is
  /// cleared after ownership has ended.
  public mutating func powerLost(
    queues: inout KMetalCommandQueueTable,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) {
    guard power != .lost else { return }
    power = .lost
    executionStatePreserved = false
    if active >= 0 {
      let index = Int(active)
      terminalize(
        index: index, outcome: slots[index].faulted ? .faulted : .powerLost,
        queues: &queues, deliverSignal: deliverSignal, publishEvent: publishEvent)
    }
    while formedHead >= 0 {
      let index = Int(formedHead)
      terminalize(
        index: index, outcome: slots[index].faulted ? .faulted : .powerLost,
        queues: &queues, deliverSignal: deliverSignal, publishEvent: publishEvent)
    }
    for index in queueStates.indices where queueStates[index].occupied {
      queueStates[index] = KMetalExecutionQueueState()
    }
  }
}
