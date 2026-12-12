import TarwinKMetal
import XCTest

private let laneRead = KMetalBufferAccess.deviceRead
private let laneWrite = KMetalBufferAccess.deviceWrite
private let laneCommands: UInt64 = 0x3FFFF

private func laneOperations(
  _ operations: [KMetalTimelineOperation],
  _ body: (UnsafeBufferPointer<KMetalTimelineOperation>) -> Void
) {
  operations.withUnsafeBufferPointer { body($0) }
}

private func laneCommandSlice(
  _ slots: UnsafeMutableBufferPointer<KMetalCommandSlot>, index: Int, count: Int
) -> UnsafeMutableBufferPointer<KMetalCommandSlot> {
  UnsafeMutableBufferPointer(
    start: slots.baseAddress!.advanced(by: index * count), count: count)
}

private func withExecutionLane(
  submissionCapacity: Int = 4,
  commandsPerSubmission: Int = 2,
  operationsPerSubmission: Int = 2,
  _ body: (
    inout KMetalExecutionEngine, inout KMetalCommandQueueTable, inout KMetalBufferTable,
    inout KMetalTextureTable, inout KMetalPipelineTable, inout KMetalVideoSessionTable,
    inout KMetalVideoObjectTable, inout KMetalAddressAllocator, inout KMetalContext,
    KMetalCommandQueue, UnsafeMutableBufferPointer<KMetalCommandSlot>, KMetalExecutionLane
  ) -> Void
) {
  var submissionSlots = [KMetalExecutionSlot](
    repeating: KMetalExecutionSlot(), count: submissionCapacity)
  var commandStates = [KMetalExecutionCommandSlot](
    repeating: KMetalExecutionCommandSlot(), count: submissionCapacity * commandsPerSubmission)
  var operationStates = [KMetalExecutionOperationSlot](
    repeating: KMetalExecutionOperationSlot(), count: submissionCapacity * operationsPerSubmission)
  var timelineStates = [KMetalExecutionTimelineState](
    repeating: KMetalExecutionTimelineState(), count: 8)
  var executionQueueStates = [KMetalExecutionQueueState](
    repeating: KMetalExecutionQueueState(), count: 4)
  var queueSlots = [KMetalCommandQueueSlot](repeating: KMetalCommandQueueSlot(), count: 4)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 4)
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 4)
  var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: 4)
  var sessionSlots = [KMetalVideoSessionSlot](repeating: KMetalVideoSessionSlot(), count: 4)
  var objectSlots = [KMetalVideoObjectSlot](repeating: KMetalVideoObjectSlot(), count: 4)
  var objectSessionSlots = [KMetalVideoObjectSessionSlot](
    repeating: KMetalVideoObjectSessionSlot(), count: 4)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 8)
  var commandSlots = [KMetalCommandSlot](
    repeating: KMetalCommandSlot(), count: submissionCapacity * commandsPerSubmission)
  var laneSlots = [KMetalExecutionLaneSlot](
    repeating: KMetalExecutionLaneSlot(), count: submissionCapacity)
  var laneEvents = [KMetalExecutionLaneEventSlot](
    repeating: KMetalExecutionLaneEventSlot(), count: submissionCapacity)
  var laneSignals = [KMetalExecutionLaneSignalSlot](
    repeating: KMetalExecutionLaneSignalSlot(),
    count: submissionCapacity * operationsPerSubmission)

  submissionSlots.withUnsafeMutableBufferPointer { submissions in
    commandStates.withUnsafeMutableBufferPointer { commandStates in
      operationStates.withUnsafeMutableBufferPointer { operationStates in
        timelineStates.withUnsafeMutableBufferPointer { timelineStates in
          executionQueueStates.withUnsafeMutableBufferPointer { executionQueueStates in
            queueSlots.withUnsafeMutableBufferPointer { queueSlots in
              bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
                textureSlots.withUnsafeMutableBufferPointer { textureSlots in
                  pipelineSlots.withUnsafeMutableBufferPointer { pipelineSlots in
                    sessionSlots.withUnsafeMutableBufferPointer { sessionSlots in
                      objectSlots.withUnsafeMutableBufferPointer { objectSlots in
                        objectSessionSlots.withUnsafeMutableBufferPointer { objectSessionSlots in
                          addressSlots.withUnsafeMutableBufferPointer { addressSlots in
                            commandSlots.withUnsafeMutableBufferPointer { commandSlots in
                              laneSlots.withUnsafeMutableBufferPointer { laneSlots in
                                laneEvents.withUnsafeMutableBufferPointer { laneEvents in
                                  laneSignals.withUnsafeMutableBufferPointer { laneSignals in
                                    guard
                                    var engine = KMetalExecutionEngine(
                                      facts: KMetalExecutionFacts(
                                        adapter: 31, engine: 3, epoch: 7,
                                        supportedCommands: laneCommands),
                                      submissions: submissions, commands: commandStates,
                                      timelineOperations: operationStates,
                                      timelineStates: timelineStates,
                                      queueStates: executionQueueStates),
                                    var queues = KMetalCommandQueueTable(
                                      slots: queueSlots, adapter: 31, admissionEpoch: 7001,
                                      realtimeCapacity: 4, lowLatencyPresentationCapacity: 4),
                                    var buffers = KMetalBufferTable(slots: bufferSlots),
                                    var textures = KMetalTextureTable(slots: textureSlots),
                                    var pipelines = KMetalPipelineTable(slots: pipelineSlots),
                                    var sessions = KMetalVideoSessionTable(slots: sessionSlots),
                                    var objects = KMetalVideoObjectTable(
                                      slots: objectSlots, sessionSlots: objectSessionSlots),
                                    var space = KMetalAddressAllocator(
                                      base: 0x5000_0000_0000, bytes: 1 << 22,
                                      granuleBytes: 0x1000, slots: addressSlots),
                                    var context = KMetalContext(
                                      process: 5, adapter: 31, id: 44, epoch: 7,
                                      operations: KMetalOperation.render | KMetalOperation.compute),
                                    let queue = queues.create(
                                      context: context, engine: 3,
                                      operations: KMetalOperation.render | KMetalOperation.compute,
                                      priority: .default, realtimeAuthority: false,
                                      workInterval: 91),
                                      let lane = KMetalExecutionLane(
                                        slots: laneSlots, terminalEvents: laneEvents,
                                        signals: laneSignals)
                                    else { return XCTFail("execution lane setup refused") }
                                    body(
                                      &engine, &queues, &buffers, &textures, &pipelines,
                                      &sessions, &objects, &space, &context, queue,
                                      commandSlots, lane)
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
      }
    }
  }
}

/// Execution-lane composition: exact buffer publication, lease ending,
/// object-aware finish before the terminal event and drain-gated retirement.
final class KMetalExecutionLaneTests: XCTestCase {
  func testCompletionFinishesExactBufferBeforeEventAndRetirement() {
    withExecutionLane {
      engine, queues, buffers, textures, pipelines, sessions, objects, space, context,
      queue, commandSlots, lane in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000,
          access: laneWrite),
        var batch = KMetalCommandBuffer(
          context: context, slots: laneCommandSlice(commandSlots, index: 0, count: 2))
      else { return XCTFail() }

      withUnsafeMutablePointer(to: &batch) { batchPointer in
        XCTAssertNil(batchPointer.pointee.fill(
          writer, offset: 0, bytes: 8, value: 7, context: context, buffers: buffers))
        XCTAssertTrue(batchPointer.pointee.commit(context: context, buffers: &buffers))

        var ticket: UInt64?
        var begun: [UInt64] = []
        var ended: [UInt64] = []
        laneOperations([
          .signal(KMetalTimelinePoint(timeline: 71, value: 9))
        ]) { operations in
          ticket = lane.submit(
            queue: queue, serial: 1, buffer: batchPointer,
            timelineOperations: operations,
            schedule: KMetalExecutionSchedule(deadline: 100, workInterval: 91),
            context: context, engine: &engine, queues: &queues,
            realtimeAuthority: false,
            admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true },
            beginTimelineUse: {
              begun.append($0)
              return true
            },
            endTimelineUse: { ended.append($0) })
        }
        guard let ticket else { return XCTFail("lane submission refused") }
        XCTAssertEqual(begun, [71])
        XCTAssertTrue(ended.isEmpty)
        XCTAssertTrue(lane.buffer(for: ticket, engine: engine) == batchPointer)

        var publicationBuffers: [UnsafeMutablePointer<KMetalCommandBuffer>] = []
        let service = lane.service(
          engine: &engine, reached: { _ in true },
          publish: { publication, buffer in
            XCTAssertEqual(publication.commandCount, 1)
            publicationBuffers.append(buffer)
          })
        XCTAssertEqual(service.status, .started(ticket))
        XCTAssertFalse(service.compositionFault)
        XCTAssertEqual(publicationBuffers, [batchPointer])

        var prematurePolls = 0
        XCTAssertFalse(lane.retire(ticket, engine: &engine) {
          prematurePolls += 1
          return true
        })
        XCTAssertEqual(prematurePolls, 0)

        var signals: [(KMetalTimelinePoint, KMetalExecutionOutcome)] = []
        var events: [KMetalExecutionEvent] = []
        let completion = lane.complete(
          ticket: ticket,
          evidence: KMetalExecutionCommandEvidence(
            queueSerial: 1, commandIndex: 0, terminal: .finished),
          engine: &engine, queues: &queues, buffers: &buffers, textures: &textures,
          pipelines: &pipelines, sessions: &sessions, objects: &objects,
          deliverSignal: { point, outcome in signals.append((point, outcome)) },
          publishEvent: { events.append($0) })
        XCTAssertEqual(completion.status, .finished)
        XCTAssertFalse(completion.compositionFault)
        XCTAssertEqual(completion.event?.outcome, .finished)
        XCTAssertEqual(events.map(\.outcome), [.finished])
        XCTAssertEqual(signals.map(\.0), [KMetalTimelinePoint(timeline: 71, value: 9)])
        XCTAssertEqual(signals.map(\.1), [.finished])
        XCTAssertFalse(queues.inUse(queue))

        XCTAssertFalse(lane.retire(ticket, engine: &engine, referencesDrained: { false }))
        XCTAssertTrue(ended.isEmpty)
        XCTAssertTrue(
          lane.retire(
            ticket, engine: &engine, referencesDrained: { true },
            endTimelineUse: { ended.append($0) }))
        XCTAssertEqual(ended, [71])
        XCTAssertNil(engine.state(of: ticket))
        XCTAssertNil(lane.buffer(for: ticket, engine: engine))
      }
    }
  }

  func testResetFinishesBufferBeforeResetEvent() {
    withExecutionLane {
      engine, queues, buffers, textures, pipelines, sessions, objects, space, context,
      queue, commandSlots, lane in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000,
          access: laneWrite),
        var batch = KMetalCommandBuffer(
          context: context, slots: laneCommandSlice(commandSlots, index: 0, count: 2))
      else { return XCTFail() }

      withUnsafeMutablePointer(to: &batch) { batchPointer in
        XCTAssertNil(batchPointer.pointee.fill(
          writer, offset: 0, bytes: 8, value: 3, context: context, buffers: buffers))
        XCTAssertTrue(batchPointer.pointee.commit(context: context, buffers: &buffers))
        var ticket: UInt64?
        laneOperations([
          .signal(KMetalTimelinePoint(timeline: 71, value: 9))
        ]) { operations in
          ticket = lane.submit(
            queue: queue, serial: 1, buffer: batchPointer,
            timelineOperations: operations, schedule: nil, context: context,
            engine: &engine, queues: &queues, realtimeAuthority: false,
            admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
        }
        guard let ticket else { return XCTFail("lane submission refused") }

        var signals: [(KMetalTimelinePoint, KMetalExecutionOutcome)] = []
        var events: [KMetalExecutionEvent] = []
        let drained = lane.drainForReset(
          ticket: ticket, engine: &engine, queues: &queues, buffers: &buffers,
          textures: &textures, pipelines: &pipelines, sessions: &sessions,
          objects: &objects,
          deliverSignal: { point, outcome in signals.append((point, outcome)) },
          publishEvent: { events.append($0) })
        XCTAssertTrue(drained.drained)
        XCTAssertFalse(drained.compositionFault)
        XCTAssertEqual(drained.event?.outcome, .reset)
        XCTAssertEqual(events.map(\.outcome), [.reset])
        XCTAssertEqual(signals.count, 1)
        XCTAssertEqual(signals[0].0, KMetalTimelinePoint(timeline: 71, value: 9))
        XCTAssertEqual(signals[0].1, .reset)
        XCTAssertTrue(lane.retire(ticket, engine: &engine, referencesDrained: { true }))
      }
    }
  }

  func testPowerLossFinishesEverySubmissionInOwnershipOrder() {
    withExecutionLane {
      engine, queues, buffers, textures, pipelines, sessions, objects, space, context,
      queue, commandSlots, lane in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000,
          access: laneWrite),
        var first = KMetalCommandBuffer(
          context: context, slots: laneCommandSlice(commandSlots, index: 0, count: 2)),
        var second = KMetalCommandBuffer(
          context: context, slots: laneCommandSlice(commandSlots, index: 1, count: 2))
      else { return XCTFail() }

      withUnsafeMutablePointer(to: &first) { firstPointer in
        withUnsafeMutablePointer(to: &second) { secondPointer in
          XCTAssertNil(firstPointer.pointee.fill(
            writer, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
          XCTAssertNil(secondPointer.pointee.fill(
            writer, offset: 0, bytes: 8, value: 2, context: context, buffers: buffers))
          XCTAssertTrue(firstPointer.pointee.commit(context: context, buffers: &buffers))
          XCTAssertTrue(secondPointer.pointee.commit(context: context, buffers: &buffers))

          var tickets: [UInt64] = []
          laneOperations([.signal(KMetalTimelinePoint(timeline: 71, value: 9))]) {
            operations in
            guard
              let ticket = lane.submit(
                queue: queue, serial: 1, buffer: firstPointer,
                timelineOperations: operations, schedule: nil, context: context,
                engine: &engine, queues: &queues, realtimeAuthority: false,
                admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
            else { return XCTFail("first lane power-loss submission refused") }
            tickets.append(ticket)
          }
          laneOperations([.signal(KMetalTimelinePoint(timeline: 72, value: 5))]) {
            operations in
            guard
              let ticket = lane.submit(
                queue: queue, serial: 2, buffer: secondPointer,
                timelineOperations: operations, schedule: nil, context: context,
                engine: &engine, queues: &queues, realtimeAuthority: false,
                admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
            else { return XCTFail("second lane power-loss submission refused") }
            tickets.append(ticket)
          }
          XCTAssertEqual(tickets.count, 2)

          var signals: [(KMetalTimelinePoint, KMetalExecutionOutcome)] = []
          var events: [KMetalExecutionEvent] = []
          let power = lane.powerLost(
            engine: &engine, queues: &queues, buffers: &buffers, textures: &textures,
            pipelines: &pipelines, sessions: &sessions, objects: &objects,
            deliverSignal: { point, outcome in signals.append((point, outcome)) },
            publishEvent: { events.append($0) })
          XCTAssertEqual(power.eventsPublished, 2)
          XCTAssertFalse(power.compositionFault)
          XCTAssertEqual(signals.map(\.0), [
            KMetalTimelinePoint(timeline: 71, value: 9),
            KMetalTimelinePoint(timeline: 72, value: 5),
          ])
          XCTAssertEqual(signals.map(\.1), [.powerLost, .powerLost])
          XCTAssertEqual(events.map(\.queueSerial), [1, 2])
          XCTAssertEqual(events.map(\.outcome), [.powerLost, .powerLost])
          XCTAssertFalse(queues.inUse(queue))
          for ticket in tickets {
            XCTAssertTrue(lane.retire(ticket, engine: &engine, referencesDrained: { true }))
          }
        }
      }
    }
  }
}

/// Lane admission, publication, object-aware finish and retirement stay
/// direct-indexed beside thousands of retired execution generations.
final class KMetalExecutionLaneScaleBenchmarkTests: XCTestCase {
  func testExecutionLaneLifecycleCostDoesNotGrowWithHistory() {
    withExecutionLane {
      engine, queues, buffers, textures, pipelines, sessions, objects, space, context,
      queue, commandSlots, lane in
      guard
        let writer = buffers.create(
          context: context, space: &space, binding: 22, bytes: 0x1000,
          access: laneWrite)
      else { return XCTFail() }
      flat("kmetal execution lane submit+publish+finish+retire", iterations: 6000, batch: 1000) {
        iteration in
        guard
          var batch = KMetalCommandBuffer(
            context: context, slots: laneCommandSlice(commandSlots, index: 0, count: 2))
        else { return false }
        return withUnsafeMutablePointer(to: &batch) { batchPointer in
          guard
            batchPointer.pointee.fill(
              writer, offset: 0, bytes: 8, value: 7, context: context,
              buffers: buffers) == nil,
            batchPointer.pointee.commit(context: context, buffers: &buffers)
          else { return false }
          var ticket: UInt64?
          laneOperations([]) { operations in
            ticket = lane.submit(
              queue: queue, serial: UInt64(iteration + 1), buffer: batchPointer,
              timelineOperations: operations, schedule: nil, context: context,
              engine: &engine, queues: &queues, realtimeAuthority: false,
              admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
          }
          guard let ticket else { return false }
          let service = lane.service(
            engine: &engine, reached: { _ in true }, publish: { _, _ in })
          guard service.status == .started(ticket), !service.compositionFault
          else { return false }
          let completion = lane.complete(
            ticket: ticket,
            evidence: KMetalExecutionCommandEvidence(
              queueSerial: UInt64(iteration + 1), commandIndex: 0, terminal: .finished),
            engine: &engine, queues: &queues, buffers: &buffers, textures: &textures,
            pipelines: &pipelines, sessions: &sessions, objects: &objects,
            deliverSignal: { _, _ in }, publishEvent: { _ in })
          guard completion.status == .finished, !completion.compositionFault,
            lane.retire(ticket, engine: &engine, referencesDrained: { true })
          else { return false }
          return true
        }
      }
    }
  }
}
