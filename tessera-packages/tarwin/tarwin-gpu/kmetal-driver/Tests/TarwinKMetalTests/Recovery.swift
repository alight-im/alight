import TarwinKMetal
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func recoveryNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private let recoveryCommands: UInt64 = 0x3FFFF

/// Consume a noncopyable context resolution as a Boolean. XCTest's generic
/// nil assertions cannot receive a noncopyable optional directly.
private func recoveryProofResolved(_ proof: consuming KMetalContext?) -> Bool {
  if case .some(_) = proof { return true }
  return false
}

/// Recording state the harness closures write and the test reads.
private final class RecoveryRecord {
  var signals: [(KMetalTimelinePoint, KMetalExecutionOutcome)] = []
  var events: [KMetalExecutionEvent] = []
  var drainPolls: [KMetalRecoveryStage] = []
  var drainsOpen: Set<KMetalRecoveryStage> = []
}

/// One recovery harness: a real execution engine, real queues, buffers and
/// address space, and the coordinator over fixed storage. The engine is the
/// package's own, so the failure hook in the tests is the real
/// `drainForReset` and the outcomes are the real exactly-once terminal
/// ownership rather than a restatement of it.
private func withRecoveryHarness(
  _ body: (
    inout KMetalExecutionEngine, inout KMetalCommandQueueTable, inout KMetalBufferTable,
    inout KMetalAddressAllocator, inout KMetalRecoveryCoordinator,
    UnsafeMutableBufferPointer<KMetalCommandSlot>, RecoveryRecord
  ) -> Void
) {
  var submissionSlots = [KMetalExecutionSlot](repeating: KMetalExecutionSlot(), count: 8)
  var commandStates = [KMetalExecutionCommandSlot](
    repeating: KMetalExecutionCommandSlot(), count: 32)
  var operationStates = [KMetalExecutionOperationSlot](
    repeating: KMetalExecutionOperationSlot(), count: 32)
  var timelineStates = [KMetalExecutionTimelineState](
    repeating: KMetalExecutionTimelineState(), count: 16)
  var queueStates = [KMetalExecutionQueueState](repeating: KMetalExecutionQueueState(), count: 8)
  var queueSlots = [KMetalCommandQueueSlot](repeating: KMetalCommandQueueSlot(), count: 8)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 8)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 16)
  var commandSlots = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: 32)
  var recoverySlots = [KMetalRecoveryExecutionSlot](
    repeating: KMetalRecoveryExecutionSlot(), count: 16)
  var hashHeads = [Int32](repeating: -1, count: 16)
  var contextHeads = [Int32](repeating: -1, count: 4)
  var engineHeads = [Int32](repeating: -1, count: 2)
  let record = RecoveryRecord()

  submissionSlots.withUnsafeMutableBufferPointer { submissions in
    commandStates.withUnsafeMutableBufferPointer { commands in
      operationStates.withUnsafeMutableBufferPointer { operations in
        timelineStates.withUnsafeMutableBufferPointer { timelines in
          queueStates.withUnsafeMutableBufferPointer { queueStates in
            queueSlots.withUnsafeMutableBufferPointer { queueSlots in
              bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
                addressSlots.withUnsafeMutableBufferPointer { addressSlots in
                  commandSlots.withUnsafeMutableBufferPointer { commandSlots in
                    recoverySlots.withUnsafeMutableBufferPointer { recoverySlots in
                      hashHeads.withUnsafeMutableBufferPointer { hashHeads in
                        contextHeads.withUnsafeMutableBufferPointer { contextHeads in
                          engineHeads.withUnsafeMutableBufferPointer { engineHeads in
                            guard
                              var engine = KMetalExecutionEngine(
                                facts: KMetalExecutionFacts(
                                  adapter: 31, engine: 3, epoch: 7,
                                  supportedCommands: recoveryCommands),
                                submissions: submissions, commands: commands,
                                timelineOperations: operations, timelineStates: timelines,
                                queueStates: queueStates),
                              var queues = KMetalCommandQueueTable(
                                slots: queueSlots, adapter: 31, admissionEpoch: 7001,
                                realtimeCapacity: 8, lowLatencyPresentationCapacity: 8),
                              var buffers = KMetalBufferTable(slots: bufferSlots),
                              var space = KMetalAddressAllocator(
                                base: 0x5000_0000_0000, bytes: 1 << 22, granuleBytes: 0x1000,
                                slots: addressSlots),
                              var coordinator = KMetalRecoveryCoordinator(
                                slots: recoverySlots, hashHeads: hashHeads,
                                contextHeads: contextHeads, engineHeads: engineHeads)
                            else { return XCTFail("harness setup refused") }
                            body(
                              &engine, &queues, &buffers, &space, &coordinator, commandSlots,
                              record)
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

/// Submit one real one-command execution for `contextIndex` and register it
/// with the coordinator. Answers the execution ticket or nil. The batch is
/// deliberately not finished or released in these tests; execution lease
/// retirement is exercised only through `retireExecution` below.
private func recoverySubmit(
  engine: inout KMetalExecutionEngine, queues: inout KMetalCommandQueueTable,
  buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  coordinator: inout KMetalRecoveryCoordinator,
  commandSlots: UnsafeMutableBufferPointer<KMetalCommandSlot>,
  contextIndex: Int, serial: UInt64, engineIndex: Int = 0,
  timeline: UInt64, value: UInt64
) -> UInt64? {
  guard
    let context = KMetalContext(
      process: UInt64(5 + contextIndex), adapter: 31, id: UInt64(44 + contextIndex),
      epoch: 7, operations: KMetalOperation.render | KMetalOperation.compute),
    let queue = queues.create(
      context: context, engine: 3,
      operations: KMetalOperation.render | KMetalOperation.compute,
      priority: .default, realtimeAuthority: false, workInterval: 91),
    let destination = buffers.create(
      context: context, space: &space, binding: UInt64(100 + contextIndex * 16 + Int(serial)),
      bytes: 0x1000, access: KMetalBufferAccess.deviceWrite)
  else { return nil }
  let slice = UnsafeMutableBufferPointer(
    start: commandSlots.baseAddress!.advanced(by: (Int(serial) - 1) * 4), count: 4)
  guard var batch = KMetalCommandBuffer(context: context, slots: slice),
    batch.fill(
      destination, offset: 0, bytes: 8, value: 7, context: context, buffers: buffers) == nil,
    batch.commit(context: context, buffers: &buffers)
  else { return nil }
  var ticket: UInt64?
  let operations = [KMetalTimelineOperation.signal(KMetalTimelinePoint(
    timeline: timeline, value: value))]
  operations.withUnsafeBufferPointer { buffer in
    ticket = KMetalExecutionRecoveryComposition.submit(
      engine: &engine, coordinator: &coordinator,
      contextIndex: contextIndex, engineIndex: engineIndex,
      queue: queue, serial: serial, buffer: &batch, timelineOperations: buffer,
      schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
      admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
  }
  guard let ticket, coordinator.containsExecution(ticket: ticket) else { return nil }
  return ticket
}

/// Drive one coordinator pass with the real engine behind the failure hook
/// and the test's drain evidence behind the drain hook.
private func recoveryAdvance(
  engine: inout KMetalExecutionEngine, queues: inout KMetalCommandQueueTable,
  coordinator: inout KMetalRecoveryCoordinator, record: RecoveryRecord
) -> KMetalRecoveryStage? {
  coordinator.advance(
    failExecution: { ticket, _, _ in
      KMetalExecutionRecoveryComposition.failureVerdict(
        engine: &engine, queues: &queues, ticket: ticket,
        deliverSignal: { point, outcome in record.signals.append((point, outcome)) },
        publishEvent: { record.events.append($0) })
    },
    drainComplete: { stage in
      record.drainPolls.append(stage)
      return !record.drainsOpen.contains(stage)
    })
}

/// Measure repeated enrollment-refused admissions of one already committed
/// batch. Every attempt must roll back completely for the next one to reach
/// the same enrollment hook; the caller compares the result before and after
/// filling the executor with unrelated live work.
private func recoveryMeasureRefusedAdmissions(
  engine: inout KMetalExecutionEngine,
  batch: inout KMetalCommandBuffer,
  queue: KMetalCommandQueue,
  context: borrowing KMetalContext,
  queues: inout KMetalCommandQueueTable,
  operations: [KMetalTimelineOperation]
) -> [UInt64] {
  var times: [UInt64] = []
  let iterations = 1_200, batchSize = 200
  var start = recoveryNanoseconds()
  for iteration in 0..<iterations {
    let refused: UInt64? = operations.withUnsafeBufferPointer { operationBuffer in
      engine.submit(
        queue: queue, serial: 1, buffer: &batch, timelineOperations: operationBuffer,
        schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
        admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true },
        beginTimelineUse: { _ in true }, endTimelineUse: { _ in },
        enrollExecution: { _ in false })
    }
    if refused != nil { XCTFail("benchmark enrollment unexpectedly succeeded"); return [] }
    if (iteration + 1) % batchSize == 0 {
      let end = recoveryNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  return times
}

private func recoveryReport(
  scope: KMetalFaultScope, context: UInt64 = 0, queue: UInt64 = 0, serial: UInt64 = 0
) -> KMetalFaultReport {
  KMetalFaultReport(
    scope: scope, adapter: 31, context: context, queue: queue, serial: serial,
    kind: .hang, addressClass: .none, recoveryPossible: true)!
}

private func adapterRecoveryFacts(epoch: UInt64) -> KMetalAdapterEpochFacts? {
  KMetalAdapterEpochFacts(
    adapter: 31, device: 41, epoch: epoch,
    supportedOperations: KMetalOperation.all, capabilities: 0b11)
}

/// One adapter epoch, context table and recovery coordinator over fixed
/// storage. This fixture tests the composition itself; execution failure is
/// not needed because no executions are enrolled in it.
private func withAdapterRecoveryComposition(
  _ body: (inout KMetalRecoveryCoordinator, inout KMetalAdapterEpoch, inout KMetalContextTable) -> Void
) {
  var recoverySlots = [KMetalRecoveryExecutionSlot](
    repeating: KMetalRecoveryExecutionSlot(), count: 16)
  var hashHeads = [Int32](repeating: -1, count: 16)
  var contextHeads = [Int32](repeating: -1, count: 4)
  var engineHeads = [Int32](repeating: -1, count: 2)
  var contextSlots = [KMetalContextSlot](repeating: KMetalContextSlot(), count: 4)
  recoverySlots.withUnsafeMutableBufferPointer { recoverySlots in
    hashHeads.withUnsafeMutableBufferPointer { hashHeads in
      contextHeads.withUnsafeMutableBufferPointer { contextHeads in
        engineHeads.withUnsafeMutableBufferPointer { engineHeads in
          contextSlots.withUnsafeMutableBufferPointer { contextSlots in
            guard
              let facts = adapterRecoveryFacts(epoch: 7),
              var coordinator = KMetalRecoveryCoordinator(
                slots: recoverySlots, hashHeads: hashHeads,
                contextHeads: contextHeads, engineHeads: engineHeads),
              var adapter = KMetalAdapterEpoch(facts: facts),
              var contexts = KMetalContextTable(slots: contextSlots)
            else { return XCTFail("adapter recovery fixture refused") }
            body(&coordinator, &adapter, &contexts)
          }
        }
      }
    }
  }
}

/// The section 22.10 rule 1 recovery composition: exact scope selection,
/// the one stage order, exactly-once timeline failure with positive
/// evidence preserved, escalation that only widens, terminal removal and
/// indication before rebind.
final class KMetalRecoveryTests: XCTestCase {
  func testContextRecoveryFailsExactlyTheTargetContextsWorkInOrder() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        let first = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9),
        let second = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 1, serial: 2, timeline: 72, value: 5)
      else { return XCTFail("admission refused") }
      XCTAssertTrue(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .context, context: 44),
        contextIndex: 0, engineIndex: 0, reconstructible: true))
      XCTAssertTrue(coordinator.quarantined(contextIndex: 0, engineIndex: 0))
      XCTAssertFalse(coordinator.quarantined(contextIndex: 1, engineIndex: 0))

      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      // Exactly the target context's execution was failed; the other
      // context's execution was never touched.
      XCTAssertEqual(record.events.count, 1)
      XCTAssertEqual(record.events[0].ticket, first)
      XCTAssertEqual(record.events[0].outcome, .reset)
      XCTAssertEqual(record.signals.count, 1)
      XCTAssertEqual(record.signals[0].0, KMetalTimelinePoint(timeline: 71, value: 9))
      XCTAssertEqual(record.signals[0].1, .reset)
      // The drains were polled in their one order after the failure stage.
      XCTAssertEqual(record.drainPolls, [.drainGpu, .drainCpu, .drainScanout])
      XCTAssertEqual(coordinator.indication, .reset)
      XCTAssertEqual(coordinator.indicationState(), .indicating)

      XCTAssertTrue(coordinator.reconcileIndications())
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .rebind)
      XCTAssertFalse(coordinator.finish(freshEpoch: 7),
        "the failed execution is still registered: its references have not drained")
      XCTAssertTrue(coordinator.retireExecution(ticket: first))
      XCTAssertTrue(coordinator.finish(freshEpoch: 7),
        "a context recovery keeps the device epoch")

      // The surviving context's execution completes positively afterwards,
      // untouched by the recovery.
      _ = engine.service(reached: { _ in true }, publish: { _ in })
      let completed = engine.complete(
        ticket: second,
        evidence: KMetalExecutionCommandEvidence(
          queueSerial: 2, commandIndex: 0, terminal: .finished),
        queues: &queues,
        deliverSignal: { point, outcome in record.signals.append((point, outcome)) },
        publishEvent: { record.events.append($0) })
      XCTAssertEqual(completed, .finished)
      XCTAssertEqual(record.events.count, 2)
      XCTAssertEqual(record.events[1].outcome, .finished)
      XCTAssertEqual(record.signals.count, 2)
      XCTAssertEqual(record.signals[1].1, .finished)
    }
  }

  func testDrainEvidenceIsPolledMonotonicallyAndNeverRepollsAFinishedStage() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9) != nil
      else { return XCTFail() }
      XCTAssertTrue(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .context, context: 44),
        contextIndex: 0, engineIndex: 0, reconstructible: false))
      record.drainsOpen = [.drainGpu]
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .drainGpu)
      XCTAssertEqual(record.drainPolls, [.drainGpu])
      // A still-open drain keeps the stage; scanout is never polled early.
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .drainGpu)
      XCTAssertEqual(record.drainPolls, [.drainGpu, .drainGpu])
      record.drainsOpen = []
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      // drainGpu completed once and is never polled again; cpu and scanout
      // were each polled exactly once, in order.
      XCTAssertEqual(
        record.drainPolls, [.drainGpu, .drainGpu, .drainGpu, .drainCpu, .drainScanout])
      // A non-reconstructible context recovery still tells reset, because a
      // hardware context replacement is not loss of the device.
      XCTAssertEqual(coordinator.indication, .reset)
    }
  }

  func testEngineRecoveryFailsEveryContextOnThatEngineOnly() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        let first = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9),
        let second = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 1, serial: 2, engineIndex: 1, timeline: 72, value: 5)
      else { return XCTFail() }
      XCTAssertTrue(coordinator.begin(
        scope: .engine, report: recoveryReport(scope: .engine),
        engineIndex: 0, reconstructible: false))
      XCTAssertTrue(coordinator.quarantined(contextIndex: 0, engineIndex: 0))
      XCTAssertTrue(coordinator.quarantined(contextIndex: 1, engineIndex: 0))
      XCTAssertFalse(coordinator.quarantined(contextIndex: 0, engineIndex: 1))
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      XCTAssertEqual(record.events.count, 1)
      XCTAssertEqual(record.events[0].ticket, first)
      // An engine recovery that cannot reconstruct device state is loss,
      // not reset.
      XCTAssertEqual(coordinator.indication, .deviceLost)
      _ = second
    }
  }

  func testEscalationOnlyWidensAndNeverRefails() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        let first = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9),
        let second = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 1, serial: 2, timeline: 72, value: 5)
      else { return XCTFail() }
      XCTAssertTrue(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .context, context: 44),
        contextIndex: 0, engineIndex: 0, reconstructible: true))
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      XCTAssertEqual(record.events.count, 1)

      // Containment fails: the recovery widens to the device. The already
      // failed execution is not failed again — exactly-once survives the
      // scope change — and the drains start over for the wider scope.
      XCTAssertTrue(coordinator.escalate(to: .device, reconstructible: false))
      XCTAssertFalse(coordinator.escalate(to: .engine, engineIndex: 0, reconstructible: false),
        "recovery never narrows")
      let pollsBeforeEscalation = record.drainPolls.count
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      XCTAssertEqual(record.events.count, 2)
      XCTAssertEqual(Set(record.events.map(\.ticket)), [first, second])
      XCTAssertEqual(record.events.filter { $0.ticket == first }.count, 1,
        "the context-scoped failure was not repeated")
      XCTAssertEqual(record.drainPolls.count, pollsBeforeEscalation + 3,
        "the drains ran again exactly once each for the wider scope")
      XCTAssertEqual(coordinator.indication, .deviceLost,
        "escalation truthfully widens what clients must be told")
    }
  }

  func testRemovalIsTerminalAndNeverRebinds() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9) != nil
      else { return XCTFail() }
      coordinator.removeDevice()
      XCTAssertEqual(coordinator.indication, .deviceLost)
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      XCTAssertTrue(coordinator.reconcileIndications())
      // A removed device never reaches rebind: the composition is lost.
      XCTAssertNil(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record))
      XCTAssertTrue(coordinator.isLost)
      XCTAssertFalse(coordinator.finish(freshEpoch: 8))
      XCTAssertTrue(coordinator.finishLoss())
    }
  }

  func testAdmissionValidationAndRegistrationExactness() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      // The scope may never be narrower than the report's honest floor.
      XCTAssertFalse(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .engine),
        contextIndex: 0, engineIndex: 0, reconstructible: true))
      XCTAssertFalse(coordinator.begin(
        scope: .engine, report: recoveryReport(scope: .device),
        engineIndex: 0, reconstructible: true))
      XCTAssertFalse(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .context, context: 44),
        contextIndex: 7, engineIndex: 0, reconstructible: true),
        "a context outside the head storage is not a recovery target")
      XCTAssertTrue(coordinator.begin(
        scope: .engine, report: recoveryReport(scope: .engine),
        engineIndex: 0, reconstructible: true))
      XCTAssertFalse(coordinator.begin(
        scope: .device, report: recoveryReport(scope: .device), reconstructible: true),
        "a second recovery cannot begin over the first")

      XCTAssertTrue(coordinator.enrollExecution(ticket: 0xABC0, contextIndex: 2, engineIndex: 1))
      XCTAssertFalse(coordinator.enrollExecution(ticket: 0xABC0, contextIndex: 2, engineIndex: 1),
        "a duplicate registration is refused rather than chained twice")
      XCTAssertFalse(coordinator.retireExecution(ticket: 0xFFFF))
      XCTAssertTrue(coordinator.retireExecution(ticket: 0xABC0))
      XCTAssertFalse(coordinator.retireExecution(ticket: 0xABC0))
    }
  }

  func testRecoveryEnrollmentRefusalRollsBackUnpublishedAdmissionExactly() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, _ in
      guard
        let context = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let queue = queues.create(
          context: context, engine: 3,
          operations: KMetalOperation.render | KMetalOperation.compute,
          priority: .default, realtimeAuthority: false, workInterval: 91),
        let destination = buffers.create(
          context: context, space: &space, binding: 100, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite)
      else { return XCTFail("admission fixture refused") }
      let slice = UnsafeMutableBufferPointer(
        start: commandSlots.baseAddress!, count: 4)
      guard var batch = KMetalCommandBuffer(context: context, slots: slice),
        batch.fill(
          destination, offset: 0, bytes: 8, value: 7, context: context,
          buffers: buffers) == nil,
        batch.commit(context: context, buffers: &buffers)
      else { return XCTFail("command fixture refused") }

      let operations: [KMetalTimelineOperation] = [
        .wait(KMetalTimelinePoint(timeline: 71, value: 1)),
        .signal(KMetalTimelinePoint(timeline: 71, value: 2)),
      ]
      var begins = 0
      var ends = 0
      var enrollments = 0
      let refused: UInt64? = operations.withUnsafeBufferPointer { operationBuffer in
        engine.submit(
          queue: queue, serial: 1, buffer: &batch, timelineOperations: operationBuffer,
          schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true },
          beginTimelineUse: { _ in begins += 1; return true },
          endTimelineUse: { _ in ends += 1 },
          enrollExecution: { _ in enrollments += 1; return false })
      }
      XCTAssertNil(refused)
      XCTAssertEqual(enrollments, 1)
      XCTAssertEqual(begins, 2)
      XCTAssertEqual(ends, 2, "every timeline pin of the refused admission rolled back")
      XCTAssertEqual(engine.count, 0)
      XCTAssertEqual(
        engine.service(reached: { _ in true }, publish: { _ in XCTFail("refused work published") }),
        .idle)

      // Reusing the same serial, signal value and command buffer proves the
      // rollback restored the queue's high-water mark, the timeline's
      // monotonic state and the buffer's execution lease rather than merely
      // hiding the refused ticket.
      let admitted: UInt64? = operations.withUnsafeBufferPointer { operationBuffer in
        engine.submit(
          queue: queue, serial: 1, buffer: &batch, timelineOperations: operationBuffer,
          schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true },
          beginTimelineUse: { _ in begins += 1; return true },
          endTimelineUse: { _ in ends += 1 },
          enrollExecution: { _ in true })
      }
      guard let ticket = admitted else { return XCTFail("exact rollback did not admit the retry") }
      XCTAssertTrue(engine.drainForReset(
        ticket: ticket, queues: &queues,
        deliverSignal: { _, _ in }, publishEvent: { _ in }))
      XCTAssertTrue(engine.releaseExecution(ticket, buffer: &batch))
      XCTAssertTrue(batch.finish(buffers: &buffers))
      XCTAssertTrue(engine.retire(
        ticket, referencesDrained: { true }, endTimelineUse: { _ in ends += 1 }))
      XCTAssertEqual(begins, ends, "timeline pins are balanced across refusal, admission and retirement")
      XCTAssertEqual(engine.count, 0)
      XCTAssertFalse(coordinator.containsExecution(ticket: ticket),
        "the direct engine admission used no recovery registration")
    }
  }

  func testRecoveryCompositionAdmissionAndRetirementAreExactPairs() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, _ in
      guard
        let context = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let queue = queues.create(
          context: context, engine: 3,
          operations: KMetalOperation.render | KMetalOperation.compute,
          priority: .default, realtimeAuthority: false, workInterval: 91),
        let destination = buffers.create(
          context: context, space: &space, binding: 100, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite)
      else { return XCTFail("admission fixture refused") }
      let slice = UnsafeMutableBufferPointer(
        start: commandSlots.baseAddress!, count: 4)
      guard var batch = KMetalCommandBuffer(context: context, slots: slice),
        batch.fill(
          destination, offset: 0, bytes: 8, value: 7, context: context,
          buffers: buffers) == nil,
        batch.commit(context: context, buffers: &buffers)
      else { return XCTFail("command fixture refused") }
      let noOperations: [KMetalTimelineOperation] = []
      guard
        let ticket = noOperations.withUnsafeBufferPointer({ operationBuffer in
          KMetalExecutionRecoveryComposition.submit(
            engine: &engine, coordinator: &coordinator,
            contextIndex: 0, engineIndex: 0,
            queue: queue, serial: 1, buffer: &batch, timelineOperations: operationBuffer,
            schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
            admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
        })
      else { return XCTFail("recovery-composed admission refused") }
      XCTAssertTrue(coordinator.containsExecution(ticket: ticket))

      XCTAssertTrue(engine.drainForReset(
        ticket: ticket, queues: &queues,
        deliverSignal: { _, _ in }, publishEvent: { _ in }))
      XCTAssertTrue(engine.releaseExecution(ticket, buffer: &batch))
      XCTAssertTrue(batch.finish(buffers: &buffers))
      var drainPolls = 0
      XCTAssertFalse(KMetalExecutionRecoveryComposition.retire(
        engine: &engine, coordinator: &coordinator, ticket: ticket,
        referencesDrained: { drainPolls += 1; return false }))
      XCTAssertEqual(drainPolls, 1)
      XCTAssertTrue(coordinator.containsExecution(ticket: ticket),
        "refused drain evidence retired neither half")
      XCTAssertNotNil(engine.state(of: ticket))
      XCTAssertTrue(KMetalExecutionRecoveryComposition.retire(
        engine: &engine, coordinator: &coordinator, ticket: ticket,
        referencesDrained: { drainPolls += 1; return true }))
      XCTAssertFalse(coordinator.containsExecution(ticket: ticket))
      XCTAssertNil(engine.state(of: ticket))
      XCTAssertFalse(KMetalExecutionRecoveryComposition.retire(
        engine: &engine, coordinator: &coordinator, ticket: ticket,
        referencesDrained: { true }), "retirement is exactly once across both owners")
    }
  }

  func testRecoveryCompositionRefusesQuarantinedOrUntrackableAdmission() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, _ in
      XCTAssertTrue(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .context, context: 44),
        contextIndex: 0, engineIndex: 0, reconstructible: true))
      XCTAssertNil(recoverySubmit(
        engine: &engine, queues: &queues, buffers: &buffers, space: &space,
        coordinator: &coordinator, commandSlots: commandSlots,
        contextIndex: 0, serial: 1, timeline: 71, value: 9),
        "a quarantined context cannot admit replacement work")
      XCTAssertEqual(engine.count, 0)
      XCTAssertEqual(coordinator.count, 0)

      // Recovery storage exhaustion is an admission refusal, never an
      // untracked execution. Fill a small fixed registration table with
      // unrelated live work and prove the composed admission leaves the
      // executor empty rather than returning a ticket recovery cannot find.
      var recoverySlots = [KMetalRecoveryExecutionSlot](
        repeating: KMetalRecoveryExecutionSlot(), count: 2)
      var hashHeads = [Int32](repeating: -1, count: 2)
      var contextHeads = [Int32](repeating: -1, count: 4)
      var engineHeads = [Int32](repeating: -1, count: 2)
      recoverySlots.withUnsafeMutableBufferPointer { slots in
        hashHeads.withUnsafeMutableBufferPointer { hashes in
          contextHeads.withUnsafeMutableBufferPointer { contexts in
            engineHeads.withUnsafeMutableBufferPointer { engines in
              guard
                var small = KMetalRecoveryCoordinator(
                  slots: slots, hashHeads: hashes,
                  contextHeads: contexts, engineHeads: engines)
              else { return XCTFail("small coordinator refused") }
              XCTAssertTrue(small.enrollExecution(ticket: 901, contextIndex: 3, engineIndex: 1))
              XCTAssertTrue(small.enrollExecution(ticket: 902, contextIndex: 3, engineIndex: 1))
              XCTAssertEqual(small.count, 2)
              XCTAssertNil(recoverySubmit(
                engine: &engine, queues: &queues, buffers: &buffers, space: &space,
                coordinator: &small, commandSlots: commandSlots,
                contextIndex: 1, serial: 2, timeline: 72, value: 10),
                "recovery-storage exhaustion refuses admission as a whole")
              XCTAssertEqual(engine.count, 0)
              XCTAssertEqual(small.count, 2)
            }
          }
        }
      }
    }
  }

  func testPositiveCommandEvidenceIsPreservedThroughResetFailure() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        let first = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9)
      else { return XCTFail() }
      // Finish the first execution positively through its one command.
      // The later reset must not rewrite it as failed or re-fail it.
      _ = engine.service(reached: { _ in true }, publish: { _ in })
      XCTAssertEqual(
        engine.complete(
          ticket: first,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 0, terminal: .finished),
          queues: &queues,
          deliverSignal: { _, _ in }, publishEvent: { _ in }), .finished)
      guard
        let second = recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 2, timeline: 71, value: 10)
      else { return XCTFail("second serial admission refused") }
      XCTAssertTrue(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .context, context: 44),
        contextIndex: 0, engineIndex: 0, reconstructible: true))
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      // The first execution reached terminal ownership before the recovery
      // began, so drainForReset refuses it: exactly the unfinished second
      // execution is failed.
      let resets = record.events.filter { $0.outcome == .reset || $0.outcome == .faulted }
      XCTAssertEqual(resets.count, 1)
      XCTAssertEqual(resets[0].ticket, second)
      XCTAssertEqual(record.signals.count, 1)
      XCTAssertEqual(record.signals[0].0, KMetalTimelinePoint(timeline: 71, value: 10))
      XCTAssertEqual(record.signals[0].1, .reset,
        "a reset never signals success for work that did not finish")
    }
  }

  func testIndicationReconciliationCannotOvertakeTheDrains() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9) != nil
      else { return XCTFail() }
      XCTAssertTrue(coordinator.begin(
        scope: .context, report: recoveryReport(scope: .context, context: 44),
        contextIndex: 0, engineIndex: 0, reconstructible: true))
      record.drainsOpen = [.drainGpu]
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .drainGpu)
      XCTAssertFalse(
        coordinator.reconcileIndications(),
        "indication evidence was accepted before the GPU drain completed")
      XCTAssertEqual(coordinator.indicationState(), .draining(.drainGpu))
      record.drainsOpen = []
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      XCTAssertTrue(coordinator.reconcileIndications())
      XCTAssertEqual(coordinator.indicationState(), .ready)
    }
  }

  func testContextRecoveryCompositionQuarantinesOnlyTheFaultedContext() {
    withAdapterRecoveryComposition { coordinator, adapter, contexts in
      let operations = KMetalOperation.render
      guard
        let target = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let survivor = contexts.create(
          process: 6, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail("context creation refused") }
      guard
        let targetIdentity = contexts.description(
          of: target, adapter: adapter, process: 5, requiredOperations: operations,
          entitledOperations: operations)
      else { return XCTFail("target description refused") }
      let targetReport = recoveryReport(scope: .context, context: targetIdentity.context)

      XCTAssertFalse(
        KMetalContextRecoveryComposition.begin(
          coordinator: &coordinator, contexts: &contexts, adapter: adapter,
          context: target, report: recoveryReport(scope: .device),
          engineIndex: 0, reconstructible: true),
        "a device-scope fault was narrowed to one context")
      XCTAssertFalse(
        KMetalContextRecoveryComposition.begin(
          coordinator: &coordinator, contexts: &contexts, adapter: adapter,
          context: target, report: recoveryReport(scope: .context, context: 44),
          engineIndex: 0, reconstructible: true),
        "a report naming different context identity recovered this context")
      XCTAssertFalse(
        KMetalContextRecoveryComposition.begin(
          coordinator: &coordinator, contexts: &contexts, adapter: adapter,
          context: target,
          report: KMetalFaultReport(
            scope: .context, adapter: 32, context: targetIdentity.context, kind: .hang,
            addressClass: .none, recoveryPossible: true)!,
          engineIndex: 0, reconstructible: true),
        "a report of another adapter recovered this adapter's context")
      XCTAssertFalse(
        KMetalContextRecoveryComposition.begin(
          coordinator: &coordinator, contexts: &contexts, adapter: adapter,
          context: target, report: targetReport,
          engineIndex: 2, reconstructible: true),
        "an engine outside the recovery composition started the recovery")
      XCTAssertTrue(
        KMetalContextRecoveryComposition.begin(
          coordinator: &coordinator, contexts: &contexts, adapter: adapter,
          context: target, report: targetReport,
          engineIndex: 0, reconstructible: true))
      XCTAssertEqual(adapter.state, .live)
      XCTAssertTrue(coordinator.isRecovering)
      XCTAssertEqual(coordinator.scope, .context)

      XCTAssertFalse(
        recoveryProofResolved(contexts.resolve(
          target, adapter: adapter, process: 5, requiredOperations: operations,
          entitledOperations: operations)),
        "the recovered hardware context continued to admit fresh work")
      XCTAssertFalse(
        recoveryProofResolved(contexts.beginUse(
          target, adapter: adapter, process: 5, requiredOperations: operations,
          entitledOperations: operations)),
        "a recovered context began another exact use")
      XCTAssertTrue(
        recoveryProofResolved(contexts.resolve(
          survivor, adapter: adapter, process: 6, requiredOperations: operations,
          entitledOperations: operations)),
        "an unaffected context of the same live device epoch was quarantined")
      XCTAssertNotNil(
        contexts.create(
          process: 7, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        "the live device epoch stopped admitting unaffected replacement contexts")

      XCTAssertNil(
        KMetalContextRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, context: target),
        "the indication overtook failure and drain evidence")
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true }),
        .indicate)
      XCTAssertFalse(
        KMetalContextRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, contexts: contexts, context: target),
        "rebind evidence overtook the explicit context indication")
      XCTAssertNil(
        KMetalContextRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, context: survivor),
        "the recovery indication was delivered to an unaffected context")
      XCTAssertEqual(
        KMetalContextRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, context: target),
        .reset)
      XCTAssertNil(
        KMetalContextRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, context: target),
        "the same context reset indication was delivered twice")
      XCTAssertTrue(
        KMetalContextRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, contexts: contexts, context: target))
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true }),
        .rebind)
      XCTAssertTrue(
        KMetalContextRecoveryComposition.finish(
          coordinator: &coordinator, adapter: adapter))
      XCTAssertFalse(coordinator.isRecovering)
      XCTAssertEqual(adapter.state, .live)
      XCTAssertEqual(adapter.epoch, 7)
      XCTAssertFalse(
        recoveryProofResolved(contexts.resolve(
          target, adapter: adapter, process: 5, requiredOperations: operations,
          entitledOperations: operations)),
        "finishing the recovery resurrected the replaced hardware context")
      XCTAssertTrue(
        recoveryProofResolved(contexts.resolve(
          survivor, adapter: adapter, process: 6, requiredOperations: operations,
          entitledOperations: operations)))
    }
  }

  func testContextRecoveryCloseBeforeIndicationSettlesTheObligation() {
    withAdapterRecoveryComposition { coordinator, adapter, contexts in
      let operations = KMetalOperation.render
      guard
        let target = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      guard
        let targetIdentity = contexts.description(
          of: target, adapter: adapter, process: 5, requiredOperations: operations,
          entitledOperations: operations)
      else { return XCTFail("target description refused") }
      XCTAssertTrue(
        KMetalContextRecoveryComposition.begin(
          coordinator: &coordinator, contexts: &contexts, adapter: adapter,
          context: target,
          report: recoveryReport(scope: .context, context: targetIdentity.context),
          engineIndex: 0, reconstructible: true))
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true }),
        .indicate)
      XCTAssertEqual(
        contexts.close(target, adapter: &adapter, referencesDrained: { true }),
        .released)
      XCTAssertNil(
        KMetalContextRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, context: target),
        "a closed client was sent an indication it could not receive")
      XCTAssertTrue(
        KMetalContextRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, contexts: contexts, context: target),
        "closing the client reference did not withdraw its indication obligation")
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true }),
        .rebind)
      XCTAssertTrue(
        KMetalContextRecoveryComposition.finish(
          coordinator: &coordinator, adapter: adapter))
    }
  }

  func testContextRecoveryEscalationEndsTheAdapterEpochAndWidensTheTruth() {
    withAdapterRecoveryComposition { coordinator, adapter, contexts in
      let operations = KMetalOperation.render
      guard
        let target = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let survivor = contexts.create(
          process: 6, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      guard
        let targetIdentity = contexts.description(
          of: target, adapter: adapter, process: 5, requiredOperations: operations,
          entitledOperations: operations)
      else { return XCTFail("target description refused") }
      XCTAssertTrue(
        KMetalContextRecoveryComposition.begin(
          coordinator: &coordinator, contexts: &contexts, adapter: adapter,
          context: target,
          report: recoveryReport(scope: .context, context: targetIdentity.context),
          engineIndex: 0, reconstructible: true))
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true }),
        .indicate)
      XCTAssertEqual(
        KMetalContextRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, context: target),
        .reset,
        "the narrow truth was not delivered before containment failed")

      XCTAssertFalse(
        KMetalContextRecoveryComposition.escalate(
          coordinator: &coordinator, adapter: &adapter, to: .context,
          engineIndex: 0, reconstructible: true),
        "escalation narrowed or repeated the same scope")
      XCTAssertTrue(
        KMetalContextRecoveryComposition.escalate(
          coordinator: &coordinator, adapter: &adapter, to: .engine,
          engineIndex: 0, reconstructible: false),
        "containment failure could not widen the context recovery")
      XCTAssertEqual(coordinator.scope, .engine)
      XCTAssertEqual(coordinator.indication, .deviceLost)
      XCTAssertEqual(adapter.state, .ending)
      XCTAssertEqual(adapter.currentIndication, .deviceLost)
      XCTAssertEqual(adapter.pendingIndications, 2)
      XCTAssertFalse(
        recoveryProofResolved(contexts.resolve(
          survivor, adapter: adapter, process: 6, requiredOperations: operations,
          entitledOperations: operations)),
        "unaffected old-epoch work continued after containment widened")

      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true }),
        .indicate)
      XCTAssertEqual(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: target),
        .deviceLost,
        "the client already told the narrow reset was not told the wider loss")
      XCTAssertEqual(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: survivor),
        .deviceLost)
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, adapter: adapter))
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true }),
        .rebind)
      guard let replacement = adapterRecoveryFacts(epoch: 8) else { return XCTFail() }
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.finish(
          coordinator: &coordinator, adapter: &adapter, replacement: replacement))
      XCTAssertEqual(adapter.state, .live)
      XCTAssertEqual(adapter.epoch, 8)
    }
  }

  func testAdapterRecoveryCompositionOrdersEpochEndIndicationAndRebind() {
    withAdapterRecoveryComposition { coordinator, adapter, contexts in
      let operations = KMetalOperation.render
      guard
        let first = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let second = contexts.create(
          process: 6, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail("context creation refused") }

      XCTAssertFalse(
        KMetalAdapterRecoveryComposition.begin(
          coordinator: &coordinator, adapter: &adapter, scope: .context,
          report: recoveryReport(scope: .context, context: 44),
          engineIndex: 0, reconstructible: true),
        "a context recovery incorrectly ended the whole adapter epoch")
      XCTAssertEqual(adapter.state, .live)
      XCTAssertFalse(
        KMetalAdapterRecoveryComposition.begin(
          coordinator: &coordinator, adapter: &adapter, scope: .engine,
          report: recoveryReport(scope: .device),
          engineIndex: 0, reconstructible: true),
        "a scope narrower than the fault report ended the epoch")
      XCTAssertEqual(adapter.state, .live)

      XCTAssertFalse(
        KMetalAdapterRecoveryComposition.begin(
          coordinator: &coordinator, adapter: &adapter, scope: .device,
          report: KMetalFaultReport(
            scope: .device, adapter: 32, kind: .hang, addressClass: .none,
            recoveryPossible: true)!,
          reconstructible: true),
        "a report of another adapter ended this adapter's epoch")
      XCTAssertEqual(adapter.state, .live)

      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.begin(
          coordinator: &coordinator, adapter: &adapter, scope: .device,
          report: recoveryReport(scope: .device), reconstructible: true))
      XCTAssertEqual(adapter.state, .ending)
      XCTAssertEqual(adapter.pendingIndications, 2)
      XCTAssertTrue(coordinator.isRecovering)
      XCTAssertEqual(coordinator.indication, .reset)
      XCTAssertNil(
        contexts.create(
          process: 7, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        "the closing epoch admitted replacement work before recovery")
      XCTAssertNil(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: first),
        "an adapter indication overtook failure and drain evidence")

      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .failed }, drainComplete: { _ in true }),
        .indicate)
      XCTAssertFalse(
        KMetalAdapterRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, adapter: adapter),
        "rebind evidence overtook clients still owed reset indication")
      XCTAssertEqual(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: first),
        .reset)
      XCTAssertEqual(adapter.pendingIndications, 1)
      XCTAssertFalse(
        KMetalAdapterRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, adapter: adapter))
      XCTAssertEqual(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: second),
        .reset)
      XCTAssertEqual(adapter.pendingIndications, 0)
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, adapter: adapter))
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .failed }, drainComplete: { _ in true }),
        .rebind)

      guard let sameEpoch = adapterRecoveryFacts(epoch: 7),
        let replacement = adapterRecoveryFacts(epoch: 8)
      else { return XCTFail("facts fixture refused") }
      XCTAssertFalse(
        KMetalAdapterRecoveryComposition.finish(
          coordinator: &coordinator, adapter: &adapter, replacement: sameEpoch),
        "a non-advancing epoch became the replacement")
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.finish(
          coordinator: &coordinator, adapter: &adapter, replacement: replacement))
      XCTAssertEqual(adapter.state, .live)
      XCTAssertEqual(adapter.epoch, 8)
      XCTAssertFalse(coordinator.isRecovering)
      XCTAssertNotNil(
        contexts.create(
          process: 7, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        "the rebound epoch did not admit a fresh context")
    }
  }

  func testAdapterRecoveryEscalationWidensResetTruthToLossExactlyOnce() {
    withAdapterRecoveryComposition { coordinator, adapter, contexts in
      let operations = KMetalOperation.render
      guard
        let first = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations),
        let second = contexts.create(
          process: 6, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.begin(
          coordinator: &coordinator, adapter: &adapter, scope: .engine,
          report: recoveryReport(scope: .engine), engineIndex: 0,
          reconstructible: true))
      XCTAssertEqual(adapter.currentIndication, .reset)
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.escalate(
          coordinator: &coordinator, adapter: &adapter, to: .device,
          reconstructible: false),
        "containment failure did not widen the engine recovery")
      XCTAssertEqual(coordinator.scope, .device)
      XCTAssertEqual(coordinator.indication, .deviceLost)
      XCTAssertEqual(adapter.currentIndication, .deviceLost)
      XCTAssertEqual(adapter.pendingIndications, 2)

      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .failed }, drainComplete: { _ in true }),
        .indicate)
      XCTAssertEqual(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: first),
        .deviceLost)
      XCTAssertNil(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: first),
        "the same loss indication generation was delivered twice")
      XCTAssertEqual(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: second),
        .deviceLost)
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, adapter: adapter))
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .failed }, drainComplete: { _ in true }),
        .rebind)
      guard let replacement = adapterRecoveryFacts(epoch: 8) else { return XCTFail() }
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.finish(
          coordinator: &coordinator, adapter: &adapter, replacement: replacement))
      XCTAssertEqual(adapter.state, .live)
    }
  }

  func testAdapterRemovalCompositionIsTerminalInBothOwners() {
    withAdapterRecoveryComposition { coordinator, adapter, contexts in
      let operations = KMetalOperation.render
      guard
        let context = contexts.create(
          process: 5, adapter: &adapter, operations: operations,
          entitledOperations: operations)
      else { return XCTFail() }
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.begin(
          coordinator: &coordinator, adapter: &adapter, scope: .engine,
          report: recoveryReport(scope: .engine), engineIndex: 0,
          reconstructible: true))
      KMetalAdapterRecoveryComposition.removeDevice(
        coordinator: &coordinator, adapter: &adapter)
      XCTAssertEqual(adapter.state, .removed)
      XCTAssertEqual(adapter.currentIndication, .deviceLost)
      XCTAssertEqual(coordinator.scope, .device)
      XCTAssertEqual(coordinator.indication, .deviceLost)
      XCTAssertEqual(
        coordinator.advance(
          failExecution: { _, _, _ in .failed }, drainComplete: { _ in true }),
        .indicate)
      XCTAssertEqual(
        KMetalAdapterRecoveryComposition.indicate(
          coordinator: coordinator, contexts: &contexts, adapter: &adapter,
          context: context),
        .deviceLost)
      XCTAssertTrue(
        KMetalAdapterRecoveryComposition.reconcileIndications(
          coordinator: &coordinator, adapter: adapter))
      XCTAssertNil(
        coordinator.advance(
          failExecution: { _, _, _ in .failed }, drainComplete: { _ in true }),
        "removal reached a rebind stage")
      XCTAssertTrue(coordinator.isLost)
      guard let replacement = adapterRecoveryFacts(epoch: 8) else { return XCTFail() }
      XCTAssertFalse(
        KMetalAdapterRecoveryComposition.finish(
          coordinator: &coordinator, adapter: &adapter, replacement: replacement),
        "a replacement epoch rebound the removed device owner")
      XCTAssertEqual(adapter.state, .removed)
      XCTAssertTrue(coordinator.finishLoss())
      XCTAssertTrue(coordinator.isLost)
      XCTAssertEqual(adapter.state, .removed)
    }
  }

  func testFinishedRemovalRemainsTerminal() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, record in
      guard
        recoverySubmit(
          engine: &engine, queues: &queues, buffers: &buffers, space: &space,
          coordinator: &coordinator, commandSlots: commandSlots,
          contextIndex: 0, serial: 1, timeline: 71, value: 9) != nil
      else { return XCTFail() }
      coordinator.removeDevice()
      XCTAssertEqual(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record),
        .indicate)
      XCTAssertTrue(coordinator.reconcileIndications())
      XCTAssertNil(
        recoveryAdvance(
          engine: &engine, queues: &queues, coordinator: &coordinator, record: record))
      XCTAssertTrue(coordinator.finishLoss())
      XCTAssertTrue(coordinator.isLost, "finishing loss reopened the dead device epoch")
      XCTAssertFalse(
        coordinator.begin(
          scope: .device, report: recoveryReport(scope: .device), reconstructible: true),
        "a finished removal accepted a later recovery as though the device could return")
      XCTAssertEqual(coordinator.indication, .deviceLost)
    }
  }
}

/// Recovery lifecycle cost: the composition is on no hot path, but its
/// fixed storage must keep registration, failure and retirement costs
/// independent of retired-history depth, or a long-lived driver would slow
/// under sustained reset rates.
final class KMetalRecoveryScaleBenchmarkTests: XCTestCase {
  func testAdapterRecoveryCompositionCostDoesNotGrowWithEpochDepth() {
    var recoverySlots = [KMetalRecoveryExecutionSlot](
      repeating: KMetalRecoveryExecutionSlot(), count: 8)
    var hashHeads = [Int32](repeating: -1, count: 8)
    var contextHeads = [Int32](repeating: -1, count: 2)
    var engineHeads = [Int32](repeating: -1, count: 1)
    recoverySlots.withUnsafeMutableBufferPointer { recoverySlots in
      hashHeads.withUnsafeMutableBufferPointer { hashHeads in
        contextHeads.withUnsafeMutableBufferPointer { contextHeads in
          engineHeads.withUnsafeMutableBufferPointer { engineHeads in
            guard
              let facts = adapterRecoveryFacts(epoch: 7),
              var coordinator = KMetalRecoveryCoordinator(
                slots: recoverySlots, hashHeads: hashHeads,
                contextHeads: contextHeads, engineHeads: engineHeads),
              var adapter = KMetalAdapterEpoch(facts: facts)
            else { return XCTFail() }
            var times: [UInt64] = []
            let iterations = 4_000, batch = 400
            var start = recoveryNanoseconds()
            for iteration in 0..<iterations {
              let report = KMetalFaultReport(
                scope: .device, adapter: 31, kind: .hang, addressClass: .none,
                recoveryPossible: true)!
              guard
                KMetalAdapterRecoveryComposition.begin(
                  coordinator: &coordinator, adapter: &adapter, scope: .device,
                  report: report, reconstructible: true)
              else { XCTFail("begin"); return }
              var guard_ = 0
              while true {
                guard_ += 1
                if guard_ > 20 { XCTFail("adapter recovery did not converge"); return }
                let stage = coordinator.advance(
                  failExecution: { _, _, _ in .failed }, drainComplete: { _ in true })
                if stage == .indicate {
                  guard
                    KMetalAdapterRecoveryComposition.reconcileIndications(
                      coordinator: &coordinator, adapter: adapter)
                  else { XCTFail("indicate"); return }
                }
                if stage == .rebind { break }
              }
              guard
                let replacement = adapterRecoveryFacts(epoch: UInt64(iteration &+ 8)),
                KMetalAdapterRecoveryComposition.finish(
                  coordinator: &coordinator, adapter: &adapter, replacement: replacement)
              else { XCTFail("finish"); return }
              if (iteration + 1) % batch == 0 {
                let end = recoveryNanoseconds()
                times.append(end - start)
                start = end
              }
            }
            let half = times.count / 2
            guard let first = times[1..<half].min(), let second = times[half...].min() else {
              return XCTFail()
            }
            print(
              "kmetal adapter recovery composition: \(Double(second) / Double(batch)) ns; batches \(times)")
            XCTAssertLessThanOrEqual(
              second, first * 3, "adapter recovery composition grew from \(first) to \(second) ns")
          }
        }
      }
    }
  }

  func testContextRecoveryCompositionCostDoesNotGrowWithHistory() {
    var recoverySlots = [KMetalRecoveryExecutionSlot](
      repeating: KMetalRecoveryExecutionSlot(), count: 8)
    var hashHeads = [Int32](repeating: -1, count: 8)
    var contextHeads = [Int32](repeating: -1, count: 128)
    var engineHeads = [Int32](repeating: -1, count: 1)
    var contextSlots = [KMetalContextSlot](repeating: KMetalContextSlot(), count: 128)
    recoverySlots.withUnsafeMutableBufferPointer { recoverySlots in
      hashHeads.withUnsafeMutableBufferPointer { hashHeads in
        contextHeads.withUnsafeMutableBufferPointer { contextHeads in
          engineHeads.withUnsafeMutableBufferPointer { engineHeads in
            contextSlots.withUnsafeMutableBufferPointer { contextSlots in
              guard
                let facts = adapterRecoveryFacts(epoch: 7),
                var coordinator = KMetalRecoveryCoordinator(
                  slots: recoverySlots, hashHeads: hashHeads,
                  contextHeads: contextHeads, engineHeads: engineHeads),
                var adapter = KMetalAdapterEpoch(facts: facts),
                var contexts = KMetalContextTable(slots: contextSlots)
              else { return XCTFail() }
              let operations = KMetalOperation.render
              var times: [UInt64] = []
              let iterations = 4_000, batch = 400
              var start = recoveryNanoseconds()
              for iteration in 0..<iterations {
                let process = UInt64(5 + iteration % 8)
                guard
                  let context = contexts.create(
                    process: process, adapter: &adapter,
                    operations: operations, entitledOperations: operations),
                  let identity = contexts.description(
                    of: context, adapter: adapter, process: process,
                    requiredOperations: operations, entitledOperations: operations),
                  KMetalContextRecoveryComposition.begin(
                    coordinator: &coordinator, contexts: &contexts, adapter: adapter,
                    context: context,
                    report: KMetalFaultReport(
                      scope: .context, adapter: 31, context: identity.context, kind: .hang,
                      addressClass: .none, recoveryPossible: true)!,
                    engineIndex: 0, reconstructible: true)
                else { XCTFail("begin"); return }
                var guard_ = 0
                while true {
                  guard_ += 1
                  if guard_ > 20 { XCTFail("context recovery did not converge"); return }
                  let stage = coordinator.advance(
                    failExecution: { _, _, _ in .terminal }, drainComplete: { _ in true })
                  if stage == .indicate {
                    guard
                      KMetalContextRecoveryComposition.indicate(
                        coordinator: coordinator, contexts: &contexts, context: context) != nil,
                      KMetalContextRecoveryComposition.reconcileIndications(
                        coordinator: &coordinator, contexts: contexts, context: context)
                    else { XCTFail("indicate"); return }
                  }
                  if stage == .rebind { break }
                }
                guard
                  KMetalContextRecoveryComposition.finish(
                    coordinator: &coordinator, adapter: adapter),
                  contexts.close(context, adapter: &adapter, referencesDrained: { true }) == .released
                else { XCTFail("finish"); return }
                if (iteration + 1) % batch == 0 {
                  let end = recoveryNanoseconds()
                  times.append(end - start)
                  start = end
                }
              }
              let half = times.count / 2
              guard let first = times[1..<half].min(), let second = times[half...].min() else {
                return XCTFail()
              }
              print(
                "kmetal context recovery composition: \(Double(second) / Double(batch)) ns; batches \(times)")
              XCTAssertLessThanOrEqual(
                second, first * 3, "context recovery composition grew from \(first) to \(second) ns")
            }
          }
        }
      }
    }
  }

  func testRecoveryEnrollmentRollbackCostDoesNotGrowWithLiveWork() {
    withRecoveryHarness { engine, queues, buffers, space, coordinator, commandSlots, _ in
      guard
        let context = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let queue = queues.create(
          context: context, engine: 3,
          operations: KMetalOperation.render | KMetalOperation.compute,
          priority: .default, realtimeAuthority: false, workInterval: 91),
        let destination = buffers.create(
          context: context, space: &space, binding: 100, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite)
      else { return XCTFail("benchmark fixture refused") }
      let slice = UnsafeMutableBufferPointer(
        start: commandSlots.baseAddress!, count: 4)
      guard var batch = KMetalCommandBuffer(context: context, slots: slice),
        batch.fill(
          destination, offset: 0, bytes: 8, value: 7, context: context,
          buffers: buffers) == nil,
        batch.commit(context: context, buffers: &buffers)
      else { return XCTFail("benchmark command refused") }
      let operations: [KMetalTimelineOperation] = [
        .wait(KMetalTimelinePoint(timeline: 71, value: 1)),
        .signal(KMetalTimelinePoint(timeline: 71, value: 2)),
      ]

      let emptyTimes = recoveryMeasureRefusedAdmissions(
        engine: &engine, batch: &batch, queue: queue, context: context,
        queues: &queues, operations: operations)
      // Occupy the executor with unrelated formed work. A rollback of the
      // benchmark admission touches only that admission's fixed records and
      // object references, never the other live submissions.
      for serial in UInt64(2)...UInt64(8) {
        guard
          recoverySubmit(
            engine: &engine, queues: &queues, buffers: &buffers, space: &space,
            coordinator: &coordinator, commandSlots: commandSlots,
            contextIndex: Int(serial % 3), serial: serial,
            engineIndex: Int(serial % 2), timeline: 80 + serial, value: serial) != nil
        else { return XCTFail("unrelated live-work fixture refused") }
      }
      XCTAssertEqual(engine.count, 7)
      let populatedTimes = recoveryMeasureRefusedAdmissions(
        engine: &engine, batch: &batch, queue: queue, context: context,
        queues: &queues, operations: operations)
      guard let empty = emptyTimes.min(), let populated = populatedTimes.min() else {
        return XCTFail("missing benchmark batch")
      }
      print(
        "kmetal recovery enrollment rollback: empty \(empty) populated \(populated) ns per 200; batches \(emptyTimes) / \(populatedTimes)")
      XCTAssertLessThanOrEqual(
        populated, empty * 3,
        "unpublished rollback grew from \(empty) to \(populated) ns beside unrelated live work")
    }
  }

  func testRecoveryLifecycleCostDoesNotGrowWithGenerations() {
    var slots = [KMetalRecoveryExecutionSlot](repeating: KMetalRecoveryExecutionSlot(), count: 64)
    var hashHeads = [Int32](repeating: -1, count: 64)
    var contextHeads = [Int32](repeating: -1, count: 8)
    var engineHeads = [Int32](repeating: -1, count: 2)
    slots.withUnsafeMutableBufferPointer { slots in
      hashHeads.withUnsafeMutableBufferPointer { hashHeads in
        contextHeads.withUnsafeMutableBufferPointer { contextHeads in
          engineHeads.withUnsafeMutableBufferPointer { engineHeads in
            guard
              var coordinator = KMetalRecoveryCoordinator(
                slots: slots, hashHeads: hashHeads,
                contextHeads: contextHeads, engineHeads: engineHeads)
            else { return XCTFail() }
            var times: [UInt64] = []
            let iterations = 4_000, batch = 400
            var failures = 0
            var start = recoveryNanoseconds()
            for iteration in 0..<iterations {
              // One full device-recovery generation over eight live
              // executions: enroll, fail through the chains, drain,
              // indicate, retire and finish.
              var tickets: [UInt64] = []
              for index in 0..<8 {
                let ticket = UInt64(iteration &+ 1) &* 16 &+ UInt64(index)
                guard coordinator.enrollExecution(
                  ticket: ticket, contextIndex: index % 8, engineIndex: index % 2)
                else { XCTFail("enroll"); return }
                tickets.append(ticket)
              }
              let report = KMetalFaultReport(
                scope: .device, adapter: 31, kind: .hang, addressClass: .none,
                recoveryPossible: true)!
              guard coordinator.begin(
                scope: .device, report: report, reconstructible: true)
              else { XCTFail("begin"); return }
              failures = 0
              var guard_ = 0
              while true {
                guard_ += 1
                if guard_ > 100 { XCTFail("recovery did not converge"); return }
                let stage = coordinator.advance(
                  failExecution: { _, _, _ in failures &+= 1; return .failed },
                  drainComplete: { _ in true })
                if stage == .indicate {
                  guard coordinator.reconcileIndications() else { XCTFail(); return }
                }
                if stage == .rebind || stage == nil { break }
              }
              XCTAssertEqual(failures, 8)
              for ticket in tickets {
                guard coordinator.retireExecution(ticket: ticket) else { XCTFail(); return }
              }
              guard coordinator.finish(freshEpoch: UInt64(iteration &+ 8))
              else { XCTFail("finish"); return }
              if (iteration + 1) % batch == 0 {
                let end = recoveryNanoseconds()
                times.append(end - start)
                start = end
              }
            }
            let half = times.count / 2
            guard let first = times[1..<half].min(), let second = times[half...].min() else {
              return XCTFail()
            }
            print(
              "kmetal recovery lifecycle: \(Double(second) / Double(batch)) ns; batches \(times)")
            XCTAssertLessThanOrEqual(
              second, first * 3, "recovery lifecycle grew from \(first) to \(second) ns")
          }
        }
      }
    }
  }
}
