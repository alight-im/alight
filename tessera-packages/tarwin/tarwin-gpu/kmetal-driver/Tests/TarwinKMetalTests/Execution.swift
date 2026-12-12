import TarwinKMetal
import XCTest

private let executionRead = KMetalBufferAccess.deviceRead
private let executionWrite = KMetalBufferAccess.deviceWrite
private let executionCommands: UInt64 = 0x3FFFF

private func executionOperations(
  _ operations: [KMetalTimelineOperation],
  _ body: (UnsafeBufferPointer<KMetalTimelineOperation>) -> Void
) {
  operations.withUnsafeBufferPointer { body($0) }
}

private func executionCommandSlice(
  _ slots: UnsafeMutableBufferPointer<KMetalCommandSlot>, index: Int, count: Int
) -> UnsafeMutableBufferPointer<KMetalCommandSlot> {
  UnsafeMutableBufferPointer(
    start: slots.baseAddress!.advanced(by: index * count), count: count)
}

private func withExecutionEngine(
  submissionCapacity: Int = 8,
  commandsPerSubmission: Int = 4,
  operationsPerSubmission: Int = 4,
  timelineCapacity: Int = 16,
  queueWorkInterval: UInt64 = 91,
  _ body: (
    inout KMetalExecutionEngine, inout KMetalCommandQueueTable, inout KMetalBufferTable,
    inout KMetalAddressAllocator, inout KMetalContext, KMetalCommandQueue,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var submissionSlots = [KMetalExecutionSlot](
    repeating: KMetalExecutionSlot(), count: submissionCapacity)
  var commandStates = [KMetalExecutionCommandSlot](
    repeating: KMetalExecutionCommandSlot(), count: submissionCapacity * commandsPerSubmission)
  var operationStates = [KMetalExecutionOperationSlot](
    repeating: KMetalExecutionOperationSlot(), count: submissionCapacity * operationsPerSubmission)
  var timelineStates = [KMetalExecutionTimelineState](
    repeating: KMetalExecutionTimelineState(), count: timelineCapacity)
  var queueStates = [KMetalExecutionQueueState](
    repeating: KMetalExecutionQueueState(), count: 8)
  var queueSlots = [KMetalCommandQueueSlot](repeating: KMetalCommandQueueSlot(), count: 8)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 8)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 12)
  var commandSlots = [KMetalCommandSlot](
    repeating: KMetalCommandSlot(), count: submissionCapacity * commandsPerSubmission)

  submissionSlots.withUnsafeMutableBufferPointer { submissions in
    commandStates.withUnsafeMutableBufferPointer { commandStates in
      operationStates.withUnsafeMutableBufferPointer { operationStates in
        timelineStates.withUnsafeMutableBufferPointer { timelineStates in
          queueStates.withUnsafeMutableBufferPointer { queueStates in
            queueSlots.withUnsafeMutableBufferPointer { queueSlots in
              bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
                addressSlots.withUnsafeMutableBufferPointer { addressSlots in
                  commandSlots.withUnsafeMutableBufferPointer { commandSlots in
                    guard
                      var engine = KMetalExecutionEngine(
                        facts: KMetalExecutionFacts(
                          adapter: 31, engine: 3, epoch: 7, supportedCommands: executionCommands),
                        submissions: submissions, commands: commandStates,
                        timelineOperations: operationStates, timelineStates: timelineStates,
                        queueStates: queueStates),
                      var queues = KMetalCommandQueueTable(
                        slots: queueSlots, adapter: 31, admissionEpoch: 7001,
                        realtimeCapacity: 8, lowLatencyPresentationCapacity: 8),
                      var buffers = KMetalBufferTable(slots: bufferSlots),
                      var space = KMetalAddressAllocator(
                        base: 0x5000_0000_0000, bytes: 1 << 22, granuleBytes: 0x1000,
                        slots: addressSlots),
                      var context = KMetalContext(
                        process: 5, adapter: 31, id: 44, epoch: 7,
                        operations: KMetalOperation.render | KMetalOperation.compute),
                      let queue = queues.create(
                        context: context, engine: 3,
                        operations: KMetalOperation.render | KMetalOperation.compute,
                        priority: .default, realtimeAuthority: false,
                        workInterval: queueWorkInterval)
                    else { return XCTFail("execution setup refused") }
                    body(&engine, &queues, &buffers, &space, &context, queue, commandSlots)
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

/// Execution ownership: validated private commands, ordered waits, exact
/// completion evidence, exactly-once signals and drain-gated retirement.
final class KMetalExecutionTests: XCTestCase {
  func testValidatedExecutionPublishesOnlyAfterWaitsAndFinishesExactlyOnce() {
    withExecutionEngine { engine, queues, buffers, space, context, queue, commandSlots in
      guard
        let source = buffers.create(
          context: context, space: &space, binding: 21, bytes: 0x1000, access: executionRead),
        let destination = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: executionWrite),
        var batch = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 0, count: 4))
      else { return XCTFail() }
      XCTAssertNil(batch.fill(
        destination, offset: 0, bytes: 8, value: 7, context: context, buffers: buffers))
      XCTAssertNil(batch.copy(
        from: source, sourceOffset: 0, to: destination, destinationOffset: 0x100, bytes: 8,
        context: context, buffers: buffers))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))

      var admitted: [(KMetalTimelinePoint, KMetalExecutionTimelineUse)] = []
      var ticket: UInt64?
      executionOperations([
        .wait(KMetalTimelinePoint(timeline: 71, value: 4)),
        .signal(KMetalTimelinePoint(timeline: 71, value: 9)),
      ]) { operations in
        ticket = engine.submit(
          queue: queue, serial: 1, buffer: &batch, timelineOperations: operations,
          schedule: KMetalExecutionSchedule(deadline: 100, workInterval: 91),
          context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { point, use, _ in
            admitted.append((point, use))
            return true
          },
          validateCommand: { _, _ in true })
      }
      guard let ticket else { return XCTFail("valid execution refused") }
      XCTAssertEqual(admitted.map(\.0.value), [4, 9])
      XCTAssertEqual(admitted.map(\.1), [.wait, .signal])
      XCTAssertTrue(queues.inUse(queue))
      XCTAssertEqual(engine.count, 1)
      XCTAssertEqual(engine.state(of: ticket)?.phase, .formed)
      XCTAssertEqual(engine.state(of: ticket)?.operations, KMetalOperation.render)

      var publications: [KMetalExecutionPublication] = []
      XCTAssertEqual(
        engine.service(
          reached: { _ in false }, publish: { publications.append($0) }), .waiting(ticket))
      XCTAssertTrue(publications.isEmpty)
      XCTAssertEqual(engine.state(of: ticket)?.phase, .waiting)
      XCTAssertEqual(
        engine.service(
          reached: { $0.timeline == 71 && $0.value == 4 },
          publish: { publications.append($0) }), .started(ticket))
      XCTAssertEqual(publications.count, 1)
      XCTAssertEqual(publications[0].queueSerial, 1)
      XCTAssertEqual(publications[0].commandCount, 2)
      XCTAssertEqual(publications[0].deadline, 100)
      XCTAssertEqual(publications[0].workInterval, 91)
      XCTAssertEqual(engine.state(of: ticket)?.phase, .executing)

      var signals: [(KMetalTimelinePoint, KMetalExecutionOutcome)] = []
      var events: [KMetalExecutionEvent] = []
      XCTAssertEqual(
        engine.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 0, terminal: .finished),
          queues: &queues,
          deliverSignal: { point, outcome in signals.append((point, outcome)) },
          publishEvent: { events.append($0) }), .accepted)
      XCTAssertTrue(events.isEmpty)
      XCTAssertEqual(
        engine.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 1, terminal: .finished),
          queues: &queues,
          deliverSignal: { point, outcome in signals.append((point, outcome)) },
          publishEvent: { events.append($0) }), .finished)
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(events[0].outcome, .finished)
      XCTAssertEqual(events[0].finishedCommands, 2)
      XCTAssertEqual(events[0].failedCommands, 0)
      XCTAssertEqual(signals.count, 1)
      XCTAssertEqual(signals[0].0, KMetalTimelinePoint(timeline: 71, value: 9))
      XCTAssertEqual(signals[0].1, .finished)
      XCTAssertFalse(queues.inUse(queue))
      XCTAssertEqual(engine.state(of: ticket)?.phase, .drained)

      var prematureRetirePolls = 0
      let leasedRetire = engine.retire(ticket) {
        prematureRetirePolls += 1
        return true
      }
      XCTAssertFalse(batch.finish(buffers: &buffers), "the execution lease blocks early finish")
      XCTAssertTrue(engine.releaseExecution(ticket, buffer: &batch))
      XCTAssertFalse(engine.releaseExecution(ticket, buffer: &batch))
      XCTAssertTrue(batch.finish(buffers: &buffers))
      var malformedRetirePolls = 0
      let malformedRetire = engine.retire(0) {
        malformedRetirePolls += 1
        return true
      }
      XCTAssertEqual(
        [prematureRetirePolls, leasedRetire ? 1 : 0, malformedRetirePolls,
          malformedRetire ? 1 : 0],
        [0, 0, 0, 0],
        "drain evidence was polled for leased or malformed execution tickets")
      XCTAssertFalse(engine.retire(ticket, referencesDrained: { false }))
      XCTAssertTrue(engine.retire(ticket, referencesDrained: { true }))
      XCTAssertNil(engine.state(of: ticket))
      XCTAssertTrue(engine.releaseTimeline(71))
      XCTAssertTrue(engine.retireQueue(queue))
    }
  }

  func testSubmissionRevalidatesQueueOperationsSerialDeadlineAndMonotonicSignals() {
    withExecutionEngine { engine, queues, buffers, space, context, queue, commandSlots in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: executionWrite)
      else { return XCTFail() }

      guard
        var first = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 0, count: 4))
      else { return XCTFail() }
      XCTAssertNil(first.fill(
        writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertTrue(first.commit(context: context, buffers: &buffers))
      let noOperations: [KMetalTimelineOperation] = []
      let firstTicket = noOperations.withUnsafeBufferPointer { operations in
        engine.submit(
          queue: queue, serial: 1, buffer: &first, timelineOperations: operations,
          schedule: KMetalExecutionSchedule(deadline: 100, workInterval: 91),
          context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
      }
      XCTAssertNotNil(firstTicket)
      // Neither a repeated serial nor a repeated deadline can reorder a
      // following publication of the same exact queue generation.
      guard
        var second = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 1, count: 4))
      else { return XCTFail() }
      XCTAssertNil(second.fill(
        writer, offset: 0, bytes: 8, value: 2, context: context, buffers: buffers))
      XCTAssertTrue(second.commit(context: context, buffers: &buffers))
      XCTAssertNil(noOperations.withUnsafeBufferPointer { operations in
        engine.submit(
          queue: queue, serial: 1, buffer: &second, timelineOperations: operations,
          schedule: KMetalExecutionSchedule(deadline: 101, workInterval: 91),
          context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
      })
      XCTAssertNil(noOperations.withUnsafeBufferPointer { operations in
        engine.submit(
          queue: queue, serial: 2, buffer: &second, timelineOperations: operations,
          schedule: KMetalExecutionSchedule(deadline: 100, workInterval: 91),
          context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
      })
      XCTAssertNil(noOperations.withUnsafeBufferPointer { operations in
        engine.submit(
          queue: queue, serial: 2, buffer: &second, timelineOperations: operations,
          schedule: KMetalExecutionSchedule(deadline: 101, workInterval: 92),
          context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
      })
      XCTAssertFalse(second.discard(), "a committed batch cannot be discarded")

      // Family validation is mandatory even for an otherwise valid private copy.
      XCTAssertNil(noOperations.withUnsafeBufferPointer { operations in
        engine.submit(
          queue: queue, serial: 2, buffer: &second, timelineOperations: operations,
          schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in false })
      })
      // A signal equal to the value already reserved in formation order is a
      // regression, not a harmless duplicate.
      guard
        var regression = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 2, count: 4))
      else { return XCTFail() }
      XCTAssertNil(regression.fill(
        writer, offset: 0, bytes: 8, value: 3, context: context, buffers: buffers))
      XCTAssertTrue(regression.commit(context: context, buffers: &buffers))
      let refused = [
        KMetalTimelineOperation.signal(KMetalTimelinePoint(timeline: 72, value: 5)),
        .signal(KMetalTimelinePoint(timeline: 72, value: 5)),
      ].withUnsafeBufferPointer { operations in
        engine.submit(
          queue: queue, serial: 2, buffer: &regression, timelineOperations: operations,
          schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
      }
      XCTAssertNil(refused)
      XCTAssertTrue(regression.finish(buffers: &buffers), "a refused admission counted no use")

      guard let firstTicket else { return XCTFail() }
      XCTAssertTrue(engine.drainForReset(
        ticket: firstTicket, queues: &queues,
        deliverSignal: { _, _ in }, publishEvent: { _ in }))
      XCTAssertFalse(first.finish(buffers: &buffers), "terminal ownership is not lease release")
      XCTAssertTrue(engine.releaseExecution(firstTicket, buffer: &first))
      XCTAssertTrue(first.finish(buffers: &buffers))
      XCTAssertTrue(engine.retire(firstTicket, referencesDrained: { true }))
      XCTAssertTrue(second.finish(buffers: &buffers), "rejected admissions never counted uses")
    }
  }

  func testForeignOrDuplicateEvidenceFaultsOnlyItsExecution() {
    withExecutionEngine { engine, queues, buffers, space, context, queue, commandSlots in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: executionWrite),
        var batch = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 0, count: 4))
      else { return XCTFail() }
      XCTAssertNil(batch.fill(
        writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
      let noOperations: [KMetalTimelineOperation] = []
      guard
        let ticket = noOperations.withUnsafeBufferPointer({ operations in
          engine.submit(
            queue: queue, serial: 1, buffer: &batch, timelineOperations: operations,
            schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
            admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
        })
      else { return XCTFail() }
      XCTAssertEqual(engine.service(reached: { _ in true }, publish: { _ in }), .started(ticket))
      XCTAssertEqual(
        engine.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 2, commandIndex: 0, terminal: .finished),
          queues: &queues, deliverSignal: { _, _ in }, publishEvent: { _ in }), .faulted)
      XCTAssertEqual(engine.state(of: ticket)?.faulted, true)
      XCTAssertEqual(engine.state(of: ticket)?.terminals, 0)
      var events: [KMetalExecutionEvent] = []
      XCTAssertEqual(
        engine.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 0, terminal: .finished),
          queues: &queues, deliverSignal: { _, _ in }, publishEvent: { events.append($0) }),
        .finished)
      XCTAssertEqual(events.last?.outcome, .faulted)
      XCTAssertEqual(events.last?.finishedCommands, 1)
      XCTAssertTrue(engine.releaseExecution(ticket, buffer: &batch))
      XCTAssertTrue(batch.finish(buffers: &buffers))
      XCTAssertTrue(engine.retire(ticket, referencesDrained: { true }))
      XCTAssertEqual(
        engine.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 0, terminal: .finished),
          queues: &queues, deliverSignal: { _, _ in }, publishEvent: { _ in }), .unknown)
    }
  }

  func testResetAndPowerLossFailOwnershipExactlyOnceInOrder() {
    withExecutionEngine { engine, queues, buffers, space, context, queue, commandSlots in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: executionWrite)
      else { return XCTFail() }
      let firstOperations: [KMetalTimelineOperation] = [
        .signal(KMetalTimelinePoint(timeline: 73, value: 1))
      ]
      let secondOperations: [KMetalTimelineOperation] = [
        .signal(KMetalTimelinePoint(timeline: 73, value: 2))
      ]
      guard
        var first = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 0, count: 4)),
        var second = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 1, count: 4))
      else { return XCTFail() }
      XCTAssertNil(first.fill(
        writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertTrue(first.commit(context: context, buffers: &buffers))
      XCTAssertNil(second.fill(
        writer, offset: 0, bytes: 8, value: 2, context: context, buffers: buffers))
      XCTAssertTrue(second.commit(context: context, buffers: &buffers))
      guard
        let firstTicket = firstOperations.withUnsafeBufferPointer({ operations in
          engine.submit(
            queue: queue, serial: 1, buffer: &first, timelineOperations: operations,
            schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
            admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
        }),
        let secondTicket = secondOperations.withUnsafeBufferPointer({ operations in
          engine.submit(
            queue: queue, serial: 2, buffer: &second, timelineOperations: operations,
            schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
            admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
        })
      else { return XCTFail() }
      XCTAssertEqual(
        engine.service(reached: { _ in true }, publish: { _ in }), .started(firstTicket))
      var events: [KMetalExecutionEvent] = []
      var signals: [(KMetalTimelinePoint, KMetalExecutionOutcome)] = []
      XCTAssertTrue(engine.drainForReset(
        ticket: firstTicket, queues: &queues,
        deliverSignal: { point, outcome in signals.append((point, outcome)) },
        publishEvent: { events.append($0) }))
      XCTAssertEqual(events.last?.outcome, .reset)
      XCTAssertFalse(engine.drainForReset(
        ticket: firstTicket, queues: &queues,
        deliverSignal: { _, _ in }, publishEvent: { events.append($0) }))
      XCTAssertEqual(events.count, 1)
      XCTAssertEqual(signals.count, 1)
      XCTAssertEqual(signals[0].0, KMetalTimelinePoint(timeline: 73, value: 1))
      XCTAssertEqual(signals[0].1, .reset)
      XCTAssertTrue(engine.releaseExecution(firstTicket, buffer: &first))
      XCTAssertTrue(first.finish(buffers: &buffers))
      XCTAssertTrue(engine.retire(firstTicket, referencesDrained: { true }))

      engine.powerLost(
        queues: &queues,
        deliverSignal: { point, outcome in signals.append((point, outcome)) },
        publishEvent: { events.append($0) })
      XCTAssertEqual(events.count, 2)
      XCTAssertEqual(events[1].ticket, secondTicket)
      XCTAssertEqual(events[1].outcome, .powerLost)
      XCTAssertEqual(signals.count, 2)
      XCTAssertEqual(signals[1].0, KMetalTimelinePoint(timeline: 73, value: 2))
      XCTAssertEqual(signals[1].1, .powerLost)
      XCTAssertEqual(engine.power, .lost)
      XCTAssertEqual(engine.service(reached: { _ in true }, publish: { _ in }), .lost)
      XCTAssertTrue(engine.releaseExecution(secondTicket, buffer: &second))
      XCTAssertTrue(second.finish(buffers: &buffers))
      XCTAssertTrue(engine.retire(secondTicket, referencesDrained: { true }))
    }
  }

  func testQuiesceSuspendAndResumeKeepExactEpochAndEvidenceRules() {
    withExecutionEngine { engine, queues, buffers, space, context, queue, commandSlots in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: executionWrite),
        var activeBatch = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 0, count: 4)),
        var waitingBatch = KMetalCommandBuffer(
          context: context, slots: executionCommandSlice(commandSlots, index: 1, count: 4))
      else { return XCTFail() }
      XCTAssertNil(activeBatch.fill(
        writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertTrue(activeBatch.commit(context: context, buffers: &buffers))
      XCTAssertNil(waitingBatch.fill(
        writer, offset: 0, bytes: 8, value: 2, context: context, buffers: buffers))
      XCTAssertTrue(waitingBatch.commit(context: context, buffers: &buffers))
      let noOperations: [KMetalTimelineOperation] = []
      guard
        let ticket = noOperations.withUnsafeBufferPointer({ operations in
          engine.submit(
            queue: queue, serial: 1, buffer: &activeBatch, timelineOperations: operations,
            schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
            admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
        })
      else { return XCTFail() }
      XCTAssertEqual(engine.service(reached: { _ in true }, publish: { _ in }), .started(ticket))
      engine.beginQuiesce()
      XCTAssertNil(noOperations.withUnsafeBufferPointer { operations in
        engine.submit(
          queue: queue, serial: 2, buffer: &waitingBatch, timelineOperations: operations,
          schedule: nil, context: context, queues: &queues, realtimeAuthority: false,
          admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
      }, "quiescing closed admission")
      XCTAssertTrue(engine.finishQuiesce(target: .suspended, executionStatePreserved: true))
      XCTAssertEqual(
        engine.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 0, terminal: .finished),
          queues: &queues, deliverSignal: { _, _ in }, publishEvent: { _ in }), .powerClosed)
      XCTAssertFalse(engine.resume(slotEpoch: 8))
      XCTAssertTrue(engine.resume(slotEpoch: 7))
      var events: [KMetalExecutionEvent] = []
      XCTAssertEqual(
        engine.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 0, terminal: .finished),
          queues: &queues, deliverSignal: { _, _ in }, publishEvent: { events.append($0) }),
        .finished)
      XCTAssertEqual(events.last?.outcome, .finished)
      XCTAssertTrue(engine.releaseExecution(ticket, buffer: &activeBatch))
      XCTAssertTrue(activeBatch.finish(buffers: &buffers))
      XCTAssertTrue(engine.retire(ticket, referencesDrained: { true }))
      XCTAssertTrue(waitingBatch.finish(buffers: &buffers), "refused admission held no lease")
    }
  }

  func testExecutionSubmissionCompletionAndRetirementCostIsFlat() {
    withExecutionEngine(
      submissionCapacity: 8, commandsPerSubmission: 1, operationsPerSubmission: 1
    ) { engine, queues, buffers, space, context, queue, commandSlots in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000, access: executionWrite)
      else { return XCTFail() }
      let noOperations: [KMetalTimelineOperation] = []
      flat("kmetal execution submit+publish+complete+retire", iterations: 24_000, batch: 3000) {
        iteration in
        guard var batch = KMetalCommandBuffer(context: context, slots: commandSlots),
          batch.fill(
            writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers) == nil,
          batch.commit(context: context, buffers: &buffers),
          let ticket = noOperations.withUnsafeBufferPointer({ operations in
            engine.submit(
              queue: queue, serial: UInt64(iteration + 1), buffer: &batch,
              timelineOperations: operations, schedule: nil, context: context,
              queues: &queues, realtimeAuthority: false,
              admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
          }),
          engine.service(reached: { _ in true }, publish: { _ in }) == .started(ticket),
          engine.complete(
            ticket: ticket,
            evidence: KMetalExecutionCommandEvidence(
              queueSerial: UInt64(iteration + 1), commandIndex: 0, terminal: .finished),
            queues: &queues, deliverSignal: { _, _ in }, publishEvent: { _ in }) == .finished,
          engine.releaseExecution(ticket, buffer: &batch),
          batch.finish(buffers: &buffers),
          engine.retire(ticket, referencesDrained: { true })
        else { return false }
        return true
      }
    }
  }
}
