/// Caller-owned association storage for one execution slot of
/// ``KMetalExecutionLane``. The lane publishes only buffer pointers it was
/// given here; the pointed-to command-buffer value and its record storage
/// must remain pinned until ``KMetalExecutionLane/retire`` succeeds.
public struct KMetalExecutionLaneSlot {
  internal var live = false
  internal var ticket: UInt64 = 0
  internal var buffer: UnsafeMutablePointer<KMetalCommandBuffer>? = nil
  internal var finished = false

  public init() {}
}

/// Caller-owned journal cell used while a power-loss drain can produce
/// several terminal events in one serialized engine operation.
public struct KMetalExecutionLaneEventSlot {
  internal var event: KMetalExecutionEvent? = nil
  internal var signalBase = 0
  internal var signalCount = 0

  public init() {}
}

/// Caller-owned journal cell for one timeline signal whose delivery is held
/// behind the exact object-aware finish of its terminal execution.
public struct KMetalExecutionLaneSignalSlot {
  internal var live = false
  internal var point = KMetalTimelinePoint(timeline: 0, value: 0)
  internal var outcome = KMetalExecutionOutcome.finished

  public init() {}
}

/// The result of trying to publish the oldest lane execution.
public struct KMetalExecutionLaneServiceResult: Equatable {
  public let status: KMetalExecutionService
  /// True when engine state and lane association state disagree. That is a
  /// composition fault: the execution was not published as device work, must
  /// be failed through reset ownership, and the driver lane must not admit
  /// more work until ownership is reconstructed.
  public let compositionFault: Bool
}

/// The result of consuming one command-completion report through the lane.
public struct KMetalExecutionLaneCompletionResult: Equatable {
  /// The engine's answer, or nil when lane composition evidence was already
  /// malformed and the evidence was not consumed at all. A composition fault
  /// never borrows an engine status as though the engine had reached that
  /// conclusion.
  public let status: KMetalExecutionCompletionStatus?
  /// The terminal event after the exact command buffer and every object use
  /// it owned were finished. It is nil for partial, refused or faulting
  /// evidence and for a composition fault.
  public let event: KMetalExecutionEvent?
  public let compositionFault: Bool
}

/// The result of failing one execution through the lane.
public struct KMetalExecutionLaneDrainResult: Equatable {
  public let drained: Bool
  public let event: KMetalExecutionEvent?
  public let compositionFault: Bool
}

/// The result of a terminal power-loss drain.
public struct KMetalExecutionLanePowerResult: Equatable {
  /// Terminal events finished and published, in the engine's ownership order.
  public let eventsPublished: Int
  public let compositionFault: Bool
}

/// Serialized composition of a ``KMetalExecutionEngine`` with the exact
/// caller-owned command buffers whose records it publishes.
///
/// The engine intentionally owns execution attribution but not object-table
/// lifetime policy, while the command buffer intentionally cannot finish
/// until its execution lease ends. Without one composition boundary a family
/// can easily publish completion evidence before ending those leases, retire
/// an execution slot before object uses drain, or lose the association
/// between a generation ticket and its pinned buffer. This lane encodes the
/// order once:
///
/// 1. admission validates the parallel association slot for the exact engine
///    submission slot and records the pinned buffer atomically with a
///    successful engine admission;
/// 2. publication receives both the immutable publication facts and the same
///    pinned command buffer admitted for that ticket;
/// 3. terminal ownership first ends the execution lease, then finishes the
///    buffer through the complete object-aware form, and only then delivers
///    timeline signals and publishes the terminal event in their engine
///    order;
/// 4. the parallel association cannot be removed, and therefore the engine
///    slot cannot be reused, until retirement proof succeeds after that
///    finish.
///
/// The lane is a veneer over caller-pinned storage. `slots` and
/// `terminalEvents` must have one cell for every submission slot of the
/// engine, while `signals` must have one cell for every fixed timeline
/// operation slot of the engine. All use is serialized with use of the engine
/// and object tables;
/// the engine must not be submitted to directly, since doing so would create
/// execution ownership without the lane's buffer association. Buffer pointers
/// name pinned caller-owned noncopyable values, not client memory, and remain
/// valid until retirement. Nothing here allocates, scans retired history or
/// copies command bytes.
public struct KMetalExecutionLane {
  private let slots: UnsafeMutableBufferPointer<KMetalExecutionLaneSlot>
  private let terminalEvents: UnsafeMutableBufferPointer<KMetalExecutionLaneEventSlot>
  private let signals: UnsafeMutableBufferPointer<KMetalExecutionLaneSignalSlot>

  /// Construct the lane over pristine fixed storage. The event journal has
  /// the same capacity because power loss can terminalize every live engine
  /// submission in one operation. The signal journal is dimensioned by the
  /// engine's total fixed timeline-operation storage for the same reason.
  public init?(
    slots: UnsafeMutableBufferPointer<KMetalExecutionLaneSlot>,
    terminalEvents: UnsafeMutableBufferPointer<KMetalExecutionLaneEventSlot>,
    signals: UnsafeMutableBufferPointer<KMetalExecutionLaneSignalSlot>
  ) {
    guard !slots.isEmpty, slots.count == terminalEvents.count, !signals.isEmpty
    else { return nil }
    for index in slots.indices {
      guard !slots[index].live, !slots[index].finished, slots[index].ticket == 0,
        slots[index].buffer == nil, terminalEvents[index].event == nil,
        terminalEvents[index].signalBase == 0, terminalEvents[index].signalCount == 0
      else { return nil }
    }
    for index in signals.indices where signals[index].live { return nil }
    self.slots = slots
    self.terminalEvents = terminalEvents
    self.signals = signals
  }

  private func association(
    _ index: Int, ticket: UInt64
  ) -> UnsafeMutablePointer<KMetalCommandBuffer>? {
    guard index >= 0, index < slots.count, slots[index].live,
      slots[index].ticket == ticket, let buffer = slots[index].buffer
    else { return nil }
    return buffer
  }

  private func signalJournalMatches(_ engine: borrowing KMetalExecutionEngine) -> Bool {
    signals.count == engine.laneTimelineOperationCapacity
  }

  private func recordSignal(
    at position: Int, point: KMetalTimelinePoint, outcome: KMetalExecutionOutcome
  ) -> Bool {
    guard position >= 0, position < signals.count, !signals[position].live
    else { return false }
    signals[position].live = true
    signals[position].point = point
    signals[position].outcome = outcome
    return true
  }

  /// Deliver and clear a contiguous signal journal range. The callbacks are
  /// made only after the owning buffer finish has succeeded; malformed or
  /// overlapping journal evidence is a composition fault, never a partial
  /// success silently treated as exact delivery.
  private func publishSignals(
    base: Int, count: Int,
    deliver: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void
  ) -> Bool {
    guard base >= 0, count >= 0, count <= signals.count, base <= signals.count - count
    else { return false }
    for offset in 0..<count {
      let position = base + offset
      guard signals[position].live else { return false }
    }
    for offset in 0..<count {
      let position = base + offset
      deliver(signals[position].point, signals[position].outcome)
      signals[position] = KMetalExecutionLaneSignalSlot()
    }
    return true
  }

  /// Validate and admit an already committed pinned command buffer.
  ///
  /// Committing is deliberately not folded into this operation: the correct
  /// commit form depends on the object tables the family owns, and a later
  /// execution-admission refusal cannot honestly be rewritten as completion.
  /// The caller therefore commits first and keeps ownership of a refused
  /// committed buffer. A nonzero returned ticket means the engine and lane
  /// both took ownership. `serial`, timeline admission and command validation
  /// have exactly the meanings of ``KMetalExecutionEngine/submit``. This
  /// overload is for timeline objects whose owner keeps lifetime outside the
  /// executor; use the full overload when admission itself must pin them.
  public func submit(
    queue: KMetalCommandQueue,
    serial: UInt64,
    buffer: UnsafeMutablePointer<KMetalCommandBuffer>,
    timelineOperations operations: UnsafeBufferPointer<KMetalTimelineOperation>,
    schedule: KMetalExecutionSchedule?,
    context: borrowing KMetalContext,
    engine: inout KMetalExecutionEngine,
    queues: inout KMetalCommandQueueTable,
    realtimeAuthority: Bool,
    admitTimeline: (KMetalTimelinePoint, KMetalExecutionTimelineUse, KMetalCommandQueueDescription) -> Bool,
    validateCommand: (KMetalRecordedCommand, KMetalCommandQueueDescription) -> Bool
  ) -> UInt64? {
    submit(
      queue: queue, serial: serial, buffer: buffer, timelineOperations: operations,
      schedule: schedule, context: context, engine: &engine, queues: &queues,
      realtimeAuthority: realtimeAuthority, admitTimeline: admitTimeline,
      validateCommand: validateCommand,
      beginTimelineUse: { _ in true }, endTimelineUse: { _ in })
  }

  /// Admit through the lane and pin every timeline object operation storage
  /// will continue to name. The callbacks have the exact rollback and
  /// retirement contract of ``KMetalExecutionEngine/submit``.
  public func submit(
    queue: KMetalCommandQueue,
    serial: UInt64,
    buffer: UnsafeMutablePointer<KMetalCommandBuffer>,
    timelineOperations operations: UnsafeBufferPointer<KMetalTimelineOperation>,
    schedule: KMetalExecutionSchedule?,
    context: borrowing KMetalContext,
    engine: inout KMetalExecutionEngine,
    queues: inout KMetalCommandQueueTable,
    realtimeAuthority: Bool,
    admitTimeline: (KMetalTimelinePoint, KMetalExecutionTimelineUse, KMetalCommandQueueDescription) -> Bool,
    validateCommand: (KMetalRecordedCommand, KMetalCommandQueueDescription) -> Bool,
    beginTimelineUse: (UInt64) -> Bool,
    endTimelineUse: (UInt64) -> Void
  ) -> UInt64? {
    guard slots.count == engine.laneSubmissionCapacity,
      signals.count == engine.laneTimelineOperationCapacity,
      let position = engine.laneNextSubmissionIndex,
      position >= 0, position < slots.count, !slots[position].live
    else { return nil }
    guard
      let ticket = engine.submit(
        queue: queue, serial: serial, buffer: &buffer.pointee,
        timelineOperations: operations, schedule: schedule, context: context,
        queues: &queues, realtimeAuthority: realtimeAuthority,
        admitTimeline: admitTimeline, validateCommand: validateCommand,
        beginTimelineUse: beginTimelineUse, endTimelineUse: endTimelineUse)
    else { return nil }
    slots[position].live = true
    slots[position].ticket = ticket
    slots[position].buffer = buffer
    slots[position].finished = false
    return ticket
  }

  /// Try to publish the oldest owned execution. The family publication
  /// callback receives the exact pinned buffer admitted under the ticket, so
  /// it can encode the frozen private records without resolving ticket,
  /// process or context numbers through client-visible state.
  public func service(
    engine: inout KMetalExecutionEngine,
    reached: (KMetalTimelinePoint) -> Bool,
    publish: (KMetalExecutionPublication, UnsafeMutablePointer<KMetalCommandBuffer>) -> Void
  ) -> KMetalExecutionLaneServiceResult {
    var compositionFault = false
    let capacity = slots.count
    let status = engine.service(
      reached: reached,
      publish: { publication in
        guard
          let index = KMetalExecutionEngine.laneTicketIndex(
            publication.ticket, capacity: capacity),
          let buffer = association(index, ticket: publication.ticket)
        else {
          compositionFault = true
          return
        }
        publish(publication, buffer)
      })
    return KMetalExecutionLaneServiceResult(
      status: status, compositionFault: compositionFault)
  }

  /// End the execution lease and finish the exact buffer of a terminal
  /// ticket. False means a composition invariant was violated; no terminal
  /// event may be published as though object lifetime had drained.
  private func finishTerminal(
    _ event: KMetalExecutionEvent,
    engine: inout KMetalExecutionEngine,
    buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable,
    pipelines: inout KMetalPipelineTable,
    sessions: inout KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable
  ) -> Bool {
    guard slots.count == engine.laneSubmissionCapacity,
      let index = engine.laneIndex(of: event.ticket),
      index >= 0, index < slots.count,
      slots[index].live, slots[index].ticket == event.ticket,
      !slots[index].finished,
      let buffer = slots[index].buffer,
      engine.releaseExecution(event.ticket, buffer: &buffer.pointee),
      buffer.pointee.finish(
        buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions, objects: &objects)
    else { return false }
    slots[index].finished = true
    return true
  }

  /// Consume exact device command-completion evidence. When it makes the
  /// execution terminal, the lane ends the buffer execution lease and every
  /// object use before invoking `publishEvent`; the event therefore means the
  /// device ownership and the command buffer's object accounting both ended,
  /// never merely that a completion-shaped value was observed.
  public func complete(
    ticket: UInt64,
    evidence: KMetalExecutionCommandEvidence,
    engine: inout KMetalExecutionEngine,
    queues: inout KMetalCommandQueueTable,
    buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable,
    pipelines: inout KMetalPipelineTable,
    sessions: inout KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) -> KMetalExecutionLaneCompletionResult {
    guard signalJournalMatches(engine) else {
      return KMetalExecutionLaneCompletionResult(
        status: nil, event: nil, compositionFault: true)
    }
    var terminal: KMetalExecutionEvent? = nil
    var signalCount = 0
    var signalFault = false
    let status = engine.complete(
      ticket: ticket, evidence: evidence, queues: &queues,
      deliverSignal: { point, outcome in
        if !recordSignal(at: signalCount, point: point, outcome: outcome) {
          signalFault = true
        }
        signalCount += 1
      },
      publishEvent: { event in terminal = event })
    guard status == .finished else {
      return KMetalExecutionLaneCompletionResult(
        status: status, event: nil, compositionFault: signalFault)
    }
    guard let event = terminal, !signalFault,
      finishTerminal(
        event, engine: &engine, buffers: &buffers, textures: &textures,
        pipelines: &pipelines, sessions: &sessions, objects: &objects),
      publishSignals(base: 0, count: signalCount, deliver: deliverSignal)
    else {
      return KMetalExecutionLaneCompletionResult(
        status: status, event: nil, compositionFault: true)
    }
    publishEvent(event)
    return KMetalExecutionLaneCompletionResult(
      status: status, event: event, compositionFault: false)
  }

  /// Fail one owned execution exactly once, preserving positive command
  /// evidence. As with completion, the terminal event is published only after
  /// the exact command buffer and all object uses finish.
  public func drainForReset(
    ticket: UInt64,
    engine: inout KMetalExecutionEngine,
    queues: inout KMetalCommandQueueTable,
    buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable,
    pipelines: inout KMetalPipelineTable,
    sessions: inout KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) -> KMetalExecutionLaneDrainResult {
    guard signalJournalMatches(engine) else {
      return KMetalExecutionLaneDrainResult(
        drained: false, event: nil, compositionFault: true)
    }
    var terminal: KMetalExecutionEvent? = nil
    var signalCount = 0
    var signalFault = false
    let drained = engine.drainForReset(
      ticket: ticket, queues: &queues,
      deliverSignal: { point, outcome in
        if !recordSignal(at: signalCount, point: point, outcome: outcome) {
          signalFault = true
        }
        signalCount += 1
      },
      publishEvent: { event in terminal = event })
    guard drained else {
      return KMetalExecutionLaneDrainResult(
        drained: false, event: nil, compositionFault: signalFault)
    }
    guard let event = terminal, !signalFault,
      finishTerminal(
        event, engine: &engine, buffers: &buffers, textures: &textures,
        pipelines: &pipelines, sessions: &sessions, objects: &objects),
      publishSignals(base: 0, count: signalCount, deliver: deliverSignal)
    else {
      return KMetalExecutionLaneDrainResult(
        drained: true, event: nil, compositionFault: true)
    }
    publishEvent(event)
    return KMetalExecutionLaneDrainResult(
      drained: true, event: event, compositionFault: false)
  }

  /// Lose device power and terminally fail every formed, waiting or executing
  /// submission in the engine's ownership order. Events are journalled inside
  /// fixed storage while the engine terminalizes them, then each exact buffer
  /// is finished before its event is published. This preserves both the
  /// engine's ordering and the rule that client-visible terminal evidence is
  /// not ahead of object lifetime accounting.
  public func powerLost(
    engine: inout KMetalExecutionEngine,
    queues: inout KMetalCommandQueueTable,
    buffers: inout KMetalBufferTable,
    textures: inout KMetalTextureTable,
    pipelines: inout KMetalPipelineTable,
    sessions: inout KMetalVideoSessionTable,
    objects: inout KMetalVideoObjectTable,
    deliverSignal: (KMetalTimelinePoint, KMetalExecutionOutcome) -> Void,
    publishEvent: (KMetalExecutionEvent) -> Void
  ) -> KMetalExecutionLanePowerResult {
    guard signalJournalMatches(engine) else {
      return KMetalExecutionLanePowerResult(eventsPublished: 0, compositionFault: true)
    }
    for index in terminalEvents.indices where terminalEvents[index].event != nil {
      return KMetalExecutionLanePowerResult(eventsPublished: 0, compositionFault: true)
    }
    let journal = terminalEvents
    var journalCount = 0
    var signalWrite = 0
    var pendingSignalBase = 0
    var pendingSignalCount = 0
    var overflow = false
    engine.powerLost(
      queues: &queues,
      deliverSignal: { point, outcome in
        if pendingSignalCount == 0 { pendingSignalBase = signalWrite }
        if !recordSignal(at: signalWrite, point: point, outcome: outcome) {
          overflow = true
        }
        signalWrite += 1
        pendingSignalCount += 1
      },
      publishEvent: { event in
        guard journalCount < journal.count else {
          overflow = true
          return
        }
        journal[journalCount].event = event
        journal[journalCount].signalBase = pendingSignalBase
        journal[journalCount].signalCount = pendingSignalCount
        journalCount += 1
        pendingSignalBase = signalWrite
        pendingSignalCount = 0
      })

    var published = 0
    var compositionFault = overflow
    for position in 0..<journalCount {
      guard let event = journal[position].event else {
        compositionFault = true
        continue
      }
      let signalBase = journal[position].signalBase
      let signalCount = journal[position].signalCount
      journal[position] = KMetalExecutionLaneEventSlot()
      guard finishTerminal(
        event, engine: &engine, buffers: &buffers, textures: &textures,
        pipelines: &pipelines, sessions: &sessions, objects: &objects),
        publishSignals(base: signalBase, count: signalCount, deliver: deliverSignal)
      else {
        compositionFault = true
        continue
      }
      publishEvent(event)
      published += 1
    }
    return KMetalExecutionLanePowerResult(
      eventsPublished: published, compositionFault: compositionFault)
  }

  /// Retire one drained execution after software, diagnostic, tracing and
  /// completion-ring references are gone. The lane refuses retirement until
  /// its exact buffer finish has completed, so an engine slot cannot be reused
  /// while object memory is still drain-gated by the execution lease. The
  /// caller's proof is not polled for malformed, live or unfinished tickets.
  /// This overload is for timeline objects whose owner keeps lifetime outside
  /// the executor.
  public func retire(
    _ ticket: UInt64,
    engine: inout KMetalExecutionEngine,
    referencesDrained: () -> Bool
  ) -> Bool {
    retire(
      ticket, engine: &engine, referencesDrained: referencesDrained,
      endTimelineUse: { _ in })
  }

  /// Retire through the lane with the exact inverse of the admission pin.
  /// `endTimelineUse` runs only after the engine's positive drain proof
  /// succeeds.
  public func retire(
    _ ticket: UInt64,
    engine: inout KMetalExecutionEngine,
    referencesDrained: () -> Bool,
    endTimelineUse: (UInt64) -> Void
  ) -> Bool {
    guard slots.count == engine.laneSubmissionCapacity,
      let index = engine.laneIndex(of: ticket),
      index >= 0, index < slots.count,
      slots[index].live, slots[index].ticket == ticket,
      slots[index].finished,
      engine.retire(
        ticket, referencesDrained: referencesDrained, endTimelineUse: endTimelineUse)
    else { return false }
    slots[index] = KMetalExecutionLaneSlot()
    return true
  }

  /// The pinned buffer associated with a live ticket, for family diagnostics
  /// that already hold the ticket. This is identity evidence only; ownership
  /// and finish ordering remain the lane operations above.
  public func buffer(
    for ticket: UInt64, engine: borrowing KMetalExecutionEngine
  ) -> UnsafeMutablePointer<KMetalCommandBuffer>? {
    guard slots.count == engine.laneSubmissionCapacity,
      let index = engine.laneIndex(of: ticket)
    else { return nil }
    return association(index, ticket: ticket)
  }
}
