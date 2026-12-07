import TarwinKMetal
import XCTest

private func withCapture(
  operations: UInt64 = KMetalOperation.render | KMetalOperation.compute,
  recordSlots: Int = 32, byteStorage: Int = 0x1000, commandSlots: Int = 8,
  _ body: (
    inout KMetalCaptureTable, inout KMetalPipelineTable, inout KMetalProgramTable,
    inout KMetalBufferTable, inout KMetalAddressAllocator, inout KMetalContext,
    KMetalProgramAdapter, UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var session = KMetalCaptureSlot()
  var recordSlots = [KMetalCaptureRecordSlot](repeating: KMetalCaptureRecordSlot(), count: recordSlots)
  var byteSlots = [UInt8](repeating: 0, count: byteStorage)
  var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: 32)
  var programSlots = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: 16)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 12)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 16)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: commandSlots)
  withUnsafeMutablePointer(to: &session) { session in
    recordSlots.withUnsafeMutableBufferPointer { recordSlots in
      byteSlots.withUnsafeMutableBytes { byteStorage in
        pipelineSlots.withUnsafeMutableBufferPointer { pipelineSlots in
          programSlots.withUnsafeMutableBufferPointer { programSlots in
            bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
              addressSlots.withUnsafeMutableBufferPointer { addressSlots in
                commands.withUnsafeMutableBufferPointer { commands in
                  guard
                    var capture = KMetalCaptureTable(
                      slot: session, records: recordSlots, bytes: byteStorage),
                    var pipelines = KMetalPipelineTable(slots: pipelineSlots),
                    var programs = KMetalProgramTable(slots: programSlots),
                    var buffers = KMetalBufferTable(slots: bufferSlots),
                    var space = KMetalAddressAllocator(
                      base: 0x4000_0000_0000, bytes: 1 << 24, granuleBytes: 0x1000,
                      slots: addressSlots),
                    var context = KMetalContext(
                      process: 5, adapter: 31, id: 44, epoch: 7, operations: operations),
                    let adapter = KMetalProgramAdapter(
                      adapter: 31, family: 9, revision: 3, engines: 0b1100)
                  else { return XCTFail("setup refused") }
                  body(
                    &capture, &pipelines, &programs, &buffers, &space, &context, adapter,
                    commands)
                }
              }
            }
          }
        }
      }
    }
  }
}

private func capturePipeline(
  _ pipelines: inout KMetalPipelineTable, _ programs: inout KMetalProgramTable,
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, adapter: KMetalProgramAdapter,
  operation: UInt64 = KMetalOperation.compute, binding: UInt64 = 71
) -> KMetalPipeline? {
  guard
    let binary = buffers.create(
      context: context, space: &space, binding: binding, bytes: 0x2000,
      access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceExecute),
    let program = programs.create(
      context: context, buffers: &buffers, buffer: binary, offset: 0, adapter: adapter,
      evidence: KMetalProgramEvidence(
        form: .verifiedBinary, verifier: 17, family: 9, revision: 3, engine: 4,
        digest: KMetalProgramDigest(7, 8, 9, 10), bytes: 0x1800),
      operation: operation)
  else { return nil }
  var list = KMetalPipelineProgramList()
  guard list.append(program) else { return nil }
  return pipelines.create(
    context: context, programs: &programs,
    kind: operation == KMetalOperation.compute ? .compute : .render, state: 0x5eed, list: list)
}

/// Frame capture: the capturing context's own commands, metadata and
/// unprotected bytes, exactly as submitted, and nothing else (Tarwin.md
/// section 22.10 rules 4 and 5).
final class KMetalCaptureTests: XCTestCase {
  func testCaptureRecordsACommittedBatchExactlyAsSubmitted() {
    withCapture { capture, pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let session = capture.begin(context: context),
        let pipeline = capturePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let renderPipeline = capturePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter,
          operation: KMetalOperation.render, binding: 73),
        let data = buffers.create(
          context: context, space: &space, binding: 72, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite),
        let arguments = buffers.create(
          context: context, space: &space, binding: 74, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        let acceleratorParameters = buffers.create(
          context: context, space: &space, binding: 75, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        let acceleratorInput = buffers.create(
          context: context, space: &space, binding: 76, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        let acceleratorOutput = buffers.create(
          context: context, space: &space, binding: 77, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.fill(data, offset: 0x10, bytes: 0x30, value: 0xA5, context: context, buffers: buffers))
      XCTAssertNil(
        batch.dispatchThreads(
          pipeline: pipeline, threadsPerGrid: KMetalDispatchSize(17, 9, 3),
          threadsPerThreadgroup: KMetalDispatchSize(8, 4, 2),
          context: context, pipelines: pipelines))
      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: renderPipeline, primitive: .triangle,
          indirectBuffer: arguments, indirectOffset: 0x20,
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertNil(
        batch.barrier(
          afterStages: KMetalStage.vertex, beforeStages: KMetalStage.fragment,
          visibility: KMetalVisibility.device | KMetalVisibility.resourceAlias,
          context: context))
      let acceleratorInputs = [
        KMetalAcceleratorMemorySlice(buffer: acceleratorInput, offset: 0x80, bytes: 0x100)
      ]
      let acceleratorOutputs = [
        KMetalAcceleratorMemorySlice(buffer: acceleratorOutput, offset: 0x40, bytes: 0x180)
      ]
      let invocationRefusal = acceleratorInputs.withUnsafeBufferPointer { inputs in
        acceleratorOutputs.withUnsafeBufferPointer { outputs in
          batch.invokeAccelerator(
            pipeline: pipeline,
            parameters: KMetalAcceleratorMemorySlice(
              buffer: acceleratorParameters, offset: 0x20, bytes: 0x60),
            inputs: inputs, outputs: outputs,
            context: context, buffers: buffers, pipelines: pipelines)
        }
      }
      XCTAssertNil(invocationRefusal)
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))

      XCTAssertNil(capture.record(batch: batch, capture: session, context: context))
      XCTAssertEqual(capture.recordCount(session), 5)
      guard
        let first = capture.record(session, at: 0),
        let second = capture.record(session, at: 1),
        let third = capture.record(session, at: 2),
        let fourth = capture.record(session, at: 3),
        let fifth = capture.record(session, at: 4)
      else { return XCTFail("records missing") }
      XCTAssertEqual(first.kind, .command)
      XCTAssertEqual(first.batch, 1)
      XCTAssertEqual(first.command, 0)
      XCTAssertEqual(first.recordedCommand?.kind, .fill)
      XCTAssertEqual(first.recordedCommand?.destination.binding, 72)
      XCTAssertEqual(first.recordedCommand?.destination.offset, 0x10)
      XCTAssertEqual(first.recordedCommand?.destination.bytes, 0x30)
      XCTAssertEqual(first.recordedCommand?.value, 0xA5)
      XCTAssertEqual(second.batch, 1)
      XCTAssertEqual(second.command, 1)
      XCTAssertEqual(second.recordedCommand?.dispatch?.threadsPerGrid, KMetalDispatchSize(17, 9, 3))
      XCTAssertEqual(second.recordedCommand?.dispatch?.pipeline.state, 0x5eed)
      XCTAssertEqual(
        second.recordedCommand?.dispatch?.pipeline.stage0?.digest, KMetalProgramDigest(7, 8, 9, 10))
      XCTAssertEqual(third.batch, 1)
      XCTAssertEqual(third.command, 2)
      XCTAssertEqual(third.recordedCommand?.kind, .indirectDraw)
      XCTAssertEqual(third.recordedCommand?.indirectDraw?.arguments.buffer, arguments)
      XCTAssertEqual(third.recordedCommand?.indirectDraw?.arguments.offset, 0x20)
      XCTAssertEqual(third.recordedCommand?.indirectDraw?.arguments.bytes, 16)
      XCTAssertEqual(third.recordedCommand?.indirectDraw?.pipeline.ticket, renderPipeline)
      XCTAssertEqual(fourth.batch, 1)
      XCTAssertEqual(fourth.command, 3)
      XCTAssertEqual(fourth.recordedCommand?.kind, .barrier)
      XCTAssertEqual(fifth.batch, 1)
      XCTAssertEqual(fifth.command, 4)
      XCTAssertEqual(fifth.recordedCommand?.kind, .acceleratorInvoke)
      XCTAssertEqual(
        fifth.recordedCommand?.acceleratorInvocation?.parameters.binding, 75)
      XCTAssertEqual(
        fifth.recordedCommand?.acceleratorInvocation?.inputs.range(0)?.binding, 76)
      XCTAssertEqual(
        fifth.recordedCommand?.acceleratorInvocation?.outputs.range(0)?.binding, 77)
      XCTAssertEqual(
        fifth.recordedCommand?.acceleratorInvocation?.pipeline.ticket, pipeline)
      XCTAssertEqual(fourth.recordedCommand?.barrier?.afterStages, KMetalStage.vertex)
      XCTAssertEqual(fourth.recordedCommand?.barrier?.beforeStages, KMetalStage.fragment)
      XCTAssertEqual(
        fourth.recordedCommand?.barrier?.visibility,
        KMetalVisibility.device | KMetalVisibility.resourceAlias)
      XCTAssertNil(capture.record(session, at: 4))
      XCTAssertEqual(capture.facts(of: session)?.batches, 1)
      XCTAssertEqual(capture.facts(of: session)?.saturated, false)
    }
  }

  func testCaptureRefusesUnsubmittedForeignAndFinishedWork() {
    withCapture { capture, pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let session = capture.begin(context: context),
        let data = buffers.create(
          context: context, space: &space, binding: 72, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands),
        var other = KMetalContext(process: 6, adapter: 31, id: 45, epoch: 7, operations: 0b11)
      else { return XCTFail() }

      XCTAssertNil(
        batch.fill(data, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertEqual(
        capture.record(batch: batch, capture: session, context: context), .uncommittedBatch)
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
      XCTAssertEqual(capture.record(batch: batch, capture: session, context: other), .wrongContext)
      XCTAssertTrue(batch.finish(buffers: &buffers))
      XCTAssertEqual(
        capture.record(batch: batch, capture: session, context: context), .finishedBatch)
      XCTAssertEqual(capture.recordCount(session), 0)
    }
  }

  func testOneCaptureAtATimeAndEndingReleasesStorageAndKillsTheTicket() {
    withCapture { capture, pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let first = capture.begin(context: context),
        let data = buffers.create(
          context: context, space: &space, binding: 72, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(capture.begin(context: context))
      XCTAssertNil(
        batch.fill(data, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
      XCTAssertNil(capture.record(batch: batch, capture: first, context: context))
      XCTAssertEqual(capture.recordCount(first), 1)
      XCTAssertTrue(capture.end(first))
      XCTAssertFalse(capture.end(first))
      XCTAssertEqual(capture.recordCount(first), 0)
      XCTAssertNil(capture.record(first, at: 0))

      guard let second = capture.begin(context: context) else { return XCTFail() }
      XCTAssertEqual(capture.recordCount(second), 0)
      XCTAssertNil(capture.record(second, at: 0))
    }
  }

  func testPayloadCopiesOnlyUnprotectedMemoryOfTheCapturingContext() {
    withCapture { capture, pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let session = capture.begin(context: context),
        let data = buffers.create(
          context: context, space: &space, binding: 72, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        let range = buffers.range(
          of: data, offset: 0x20, bytes: 4, access: KMetalBufferAccess.deviceRead,
          context: context)
      else { return XCTFail() }

      var source: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
      source.withUnsafeBytes { payload in
        XCTAssertEqual(
          capture.recordPayload(
            of: range, bytes: payload, unprotected: false, capture: session,
            context: context, buffers: buffers),
          .protectedMemory)
        XCTAssertNil(
          capture.recordPayload(
            of: range, bytes: payload, unprotected: true, capture: session,
            context: context, buffers: buffers))
      }
      XCTAssertEqual(capture.recordCount(session), 1)
      guard let record = capture.record(session, at: 0) else { return XCTFail("record missing") }
      XCTAssertEqual(record.kind, .payload)
      XCTAssertNil(record.recordedCommand)
      XCTAssertEqual(record.payloadRange.binding, 72)
      XCTAssertEqual(record.payloadBytes, 4)
      guard let readback = capture.payload(session, offset: 0, bytes: 4)
      else { return XCTFail("payload missing") }
      XCTAssertEqual(Array(readback), [0xDE, 0xAD, 0xBE, 0xEF])

      // A byte count that is not the range's exact extent is no payload.
      var short: [UInt8] = [1, 2, 3]
      short.withUnsafeBytes { payload in
        XCTAssertEqual(
          capture.recordPayload(
            of: range, bytes: payload, unprotected: true, capture: session,
            context: context, buffers: buffers),
          .invalidRange)
      }
    }
  }

  func testSaturationIsHonestAndRecordingStopsWithTheEpoch() {
    withCapture(recordSlots: 1, byteStorage: 4) {
      capture, pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let session = capture.begin(context: context),
        let data = buffers.create(
          context: context, space: &space, binding: 72, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.fill(data, offset: 0, bytes: 8, value: 1, context: context, buffers: buffers))
      XCTAssertNil(
        batch.fill(data, offset: 8, bytes: 8, value: 2, context: context, buffers: buffers))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers))
      // One record slot: the batch cannot be silently partial.
      XCTAssertEqual(capture.record(batch: batch, capture: session, context: context), .saturated)
      XCTAssertEqual(capture.facts(of: session)?.saturated, true)

      capture.contextEnded(context: 44, epoch: 7)
      context.indicate(.deviceLost)
      XCTAssertFalse(capture.isRecording(session))
      XCTAssertEqual(capture.record(batch: batch, capture: session, context: context), .notRecording)
      // What was captured before the epoch ended is still the client's own
      // evidence.
      XCTAssertEqual(capture.recordCount(session), 1)
      XCTAssertEqual(capture.record(session, at: 0)?.recordedCommand?.value, 1)
    }
  }
}
