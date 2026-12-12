import TarwinKMetal
import XCTest

private let meshRead = KMetalBufferAccess.deviceRead
private let meshExecute = KMetalBufferAccess.deviceExecute

private func meshSize(_ width: UInt64, _ height: UInt64, _ depth: UInt64) -> KMetalDispatchSize {
  KMetalDispatchSize(width, height, depth)
}

private func meshEvidence(
  engine: UInt64 = 4, digest: KMetalProgramDigest = KMetalProgramDigest(7, 8, 9, 10)
) -> KMetalProgramEvidence {
  KMetalProgramEvidence(
    form: .verifiedBinary, verifier: 17, family: 9, revision: 3, engine: engine,
    digest: digest, bytes: 0x1800)
}

private func withMesh(
  operations: UInt64 = KMetalOperation.render | KMetalOperation.compute,
  commandSlots: Int = 8,
  _ body: (
    inout KMetalPipelineTable, inout KMetalProgramTable, inout KMetalBufferTable,
    inout KMetalAddressAllocator, inout KMetalContext, KMetalProgramAdapter,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: 32)
  var programSlots = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: 16)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 12)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 16)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: commandSlots)
  pipelineSlots.withUnsafeMutableBufferPointer { pipelineSlots in
    programSlots.withUnsafeMutableBufferPointer { programSlots in
      bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
        addressSlots.withUnsafeMutableBufferPointer { addressSlots in
          commands.withUnsafeMutableBufferPointer { commands in
            guard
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
            body(&pipelines, &programs, &buffers, &space, &context, adapter, commands)
          }
        }
      }
    }
  }
}

private func meshRenderPipeline(
  _ pipelines: inout KMetalPipelineTable, _ programs: inout KMetalProgramTable,
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, adapter: KMetalProgramAdapter,
  operation: UInt64 = KMetalOperation.render, engine: UInt64 = 4, binding: UInt64 = 71,
  classic: Bool = false
) -> KMetalPipeline? {
  guard
    let binary = buffers.create(
      context: context, space: &space, binding: binding, bytes: 0x2000,
      access: meshRead | meshExecute)
  else { return nil }
  guard
    let program = programs.create(
      context: context, buffers: &buffers, buffer: binary, offset: 0, adapter: adapter,
      evidence: meshEvidence(engine: engine), operation: operation)
  else { return nil }
  var list = KMetalPipelineProgramList()
  guard list.append(program) else { return nil }
  return pipelines.create(
    context: context, programs: &programs,
    kind: operation == KMetalOperation.compute ? .compute : (classic ? .render : .mesh),
    state: 0x5eed, list: list)
}

/// Mesh draws: exact thread-space geometry, exact indirect memory, private
/// pipeline evidence, capture fidelity, execution classification and
/// drain-gated object lifetime.
final class KMetalMeshDrawTests: XCTestCase {
  func testDirectMeshDrawsRecordExactGridsAndFrozenPipelineFacts() {
    withMesh { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: meshSize(7, 3, 2),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 2, 1),
          context: context, pipelines: pipelines))
      XCTAssertNil(
        batch.drawMeshThreads(
          pipeline: pipeline, threadsPerGrid: meshSize(192, 48, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 2, 1),
          context: context, pipelines: pipelines))

      guard
        let groups = batch.command(0)?.meshDraw,
        let threads = batch.command(1)?.meshDraw
      else { return XCTFail("mesh draw facts missing") }
      XCTAssertEqual(batch.command(0)?.kind, .meshDraw)
      XCTAssertEqual(groups.shape, .threadgroups)
      XCTAssertEqual(groups.grid, meshSize(7, 3, 2))
      XCTAssertEqual(groups.threadsPerObjectThreadgroup, meshSize(64, 1, 1))
      XCTAssertEqual(groups.threadsPerMeshThreadgroup, meshSize(32, 2, 1))
      XCTAssertEqual(groups.pipeline.ticket, pipeline)
      XCTAssertEqual(groups.pipeline.operation, KMetalOperation.render)
      XCTAssertEqual(groups.pipeline.engine, 4)
      XCTAssertEqual(groups.pipeline.state, 0x5eed)
      XCTAssertEqual(groups.pipeline.programCount, 1)
      XCTAssertEqual(groups.pipeline.stage0?.digest, KMetalProgramDigest(7, 8, 9, 10))
      XCTAssertEqual(threads.shape, .threads)
      XCTAssertEqual(threads.grid, meshSize(192, 48, 1))
      XCTAssertNil(batch.command(0)?.draw)
      XCTAssertNil(batch.command(1)?.indirectMeshDraw)

      // A zero grid axis is valid empty work and remains exact in the record.
      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: meshSize(7, 0, 2),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 2, 1),
          context: context, pipelines: pipelines))
      XCTAssertEqual(batch.command(2)?.meshDraw?.grid, meshSize(7, 0, 2))
      XCTAssertNil(
        batch.drawMeshThreads(
          pipeline: pipeline, threadsPerGrid: meshSize(0, 48, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 2, 1),
          context: context, pipelines: pipelines))
      XCTAssertEqual(batch.command(3)?.meshDraw?.grid, meshSize(0, 48, 1))

      // Both object and mesh threadgroup dimensions are positive even though
      // a particular family pipeline may not have object work.
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: meshSize(1, 1, 1),
          threadsPerObjectThreadgroup: meshSize(0, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, pipelines: pipelines),
        .invalidDraw)
      XCTAssertEqual(
        batch.drawMeshThreads(
          pipeline: pipeline, threadsPerGrid: meshSize(1, 1, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 0),
          context: context, pipelines: pipelines),
        .invalidDraw)
      XCTAssertEqual(batch.commandCount, 4)
    }
  }

  func testMeshDrawsRefuseWrongPipelinesContextsAndOperationClasses() {
    withMesh { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let compute = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter,
          operation: KMetalOperation.compute, engine: 8, binding: 74),
        let classic = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, binding: 76, classic: true),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: compute, threadgroupsPerGrid: meshSize(1, 1, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, pipelines: pipelines),
        .invalidPipeline)
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: classic, threadgroupsPerGrid: meshSize(1, 1, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, pipelines: pipelines),
        .invalidPipeline)

      guard
        let stranger = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let foreign = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: stranger,
          adapter: adapter, binding: 75)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: foreign, threadgroupsPerGrid: meshSize(1, 1, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, pipelines: pipelines),
        .invalidPipeline)

      guard let ended = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 8,
        operations: KMetalOperation.render | KMetalOperation.compute)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: meshSize(1, 1, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: ended, pipelines: pipelines),
        .wrongContext)
      XCTAssertEqual(batch.commandCount, 0)
    }

    withMesh(operations: KMetalOperation.compute) {
      pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let renderContext = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: renderContext,
          adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: meshSize(1, 1, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, pipelines: pipelines),
        .missingOperationClass)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testIndirectMeshDrawsRecordExactMemoryAndResolveGPUAddresses() {
    withMesh { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 73, bytes: 0x1000, access: meshRead),
        let writeOnly = buffers.create(
          context: context, space: &space, binding: 74, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite),
        let base = buffers.resolve(arguments, context: context)?.address,
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x24,
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 2, 1),
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectAddress: base + 0x80,
          threadsPerObjectThreadgroup: meshSize(16, 2, 1),
          threadsPerMeshThreadgroup: meshSize(8, 4, 1),
          context: context, buffers: buffers, space: space, pipelines: pipelines))

      guard
        let byBuffer = batch.command(0)?.indirectMeshDraw,
        let byAddress = batch.command(1)?.indirectMeshDraw
      else { return XCTFail("indirect mesh facts missing") }
      XCTAssertEqual(batch.command(0)?.kind, .indirectMeshDraw)
      XCTAssertEqual(byBuffer.arguments.buffer, arguments)
      XCTAssertEqual(byBuffer.arguments.binding, 73)
      XCTAssertEqual(byBuffer.arguments.offset, 0x24)
      XCTAssertEqual(byBuffer.arguments.address, base + 0x24)
      XCTAssertEqual(byBuffer.arguments.bytes, 12)
      XCTAssertEqual(byBuffer.threadsPerObjectThreadgroup, meshSize(64, 1, 1))
      XCTAssertEqual(byBuffer.threadsPerMeshThreadgroup, meshSize(32, 2, 1))
      XCTAssertEqual(byBuffer.pipeline.ticket, pipeline)
      XCTAssertEqual(byBuffer.pipeline.operation, KMetalOperation.render)
      XCTAssertEqual(byBuffer.pipeline.stage0?.digest, KMetalProgramDigest(7, 8, 9, 10))
      XCTAssertEqual(byAddress.arguments.buffer, arguments)
      XCTAssertEqual(byAddress.arguments.address, base + 0x80)
      XCTAssertEqual(byAddress.threadsPerObjectThreadgroup, meshSize(16, 2, 1))
      XCTAssertEqual(byAddress.threadsPerMeshThreadgroup, meshSize(8, 4, 1))

      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: writeOnly, indirectOffset: 0,
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 2,
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDraw)
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0xffc,
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectAddress: base + 0x8000,
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, buffers: buffers, space: space, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0,
          threadsPerObjectThreadgroup: meshSize(0, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDraw)
      XCTAssertEqual(batch.commandCount, 2)
    }
  }

  func testIndirectMeshMemoryAndPipelineDrainExactlyBehindCommittedWork() {
    withMesh { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 76, bytes: 0x1000, access: meshRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x20,
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(buffers.inUse(arguments))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertTrue(buffers.inUse(arguments))
      XCTAssertTrue(pipelines.inUse(pipeline))

      XCTAssertEqual(
        buffers.close(arguments, space: &space, drained: { true }, invalidated: { true }),
        .draining)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .draining)
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertTrue(buffers.inUse(arguments))
      XCTAssertTrue(pipelines.inUse(pipeline))
      XCTAssertTrue(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(buffers.inUse(arguments))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertEqual(
        buffers.close(arguments, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
      XCTAssertFalse(batch.finish(buffers: &buffers, pipelines: &pipelines))
    }
  }

  func testClosingIndirectMeshMemoryBeforeSubmissionRefusesTheWholeBatch() {
    withMesh { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 77, bytes: 0x1000, access: meshRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0,
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertEqual(
        buffers.close(arguments, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(buffers.inUse(arguments))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertFalse(batch.committed)
    }
  }

  func testCaptureReconstructsMeshCommandsExactly() {
    withMesh { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 78, bytes: 0x1000, access: meshRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: meshSize(5, 2, 1),
          threadsPerObjectThreadgroup: meshSize(64, 1, 1),
          threadsPerMeshThreadgroup: meshSize(32, 1, 1),
          context: context, pipelines: pipelines))
      XCTAssertNil(
        batch.drawMeshThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x40,
          threadsPerObjectThreadgroup: meshSize(16, 1, 1),
          threadsPerMeshThreadgroup: meshSize(8, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))

      var session = KMetalCaptureSlot()
      var captureSlots = [KMetalCaptureRecordSlot](repeating: KMetalCaptureRecordSlot(), count: 8)
      var byteSlots = [UInt8](repeating: 0, count: 0x100)
      withUnsafeMutablePointer(to: &session) { sessionStorage in
        captureSlots.withUnsafeMutableBufferPointer { captureSlots in
          byteSlots.withUnsafeMutableBytes { byteStorage in
            guard
              var capture = KMetalCaptureTable(
                slot: sessionStorage, records: captureSlots, bytes: byteStorage),
              let ticket = capture.begin(context: context)
            else { return XCTFail("capture setup refused") }
            XCTAssertNil(capture.record(batch: batch, capture: ticket, context: context))
            XCTAssertEqual(capture.recordCount(ticket), 2)
            guard
              let direct = capture.record(ticket, at: 0)?.recordedCommand,
              let indirect = capture.record(ticket, at: 1)?.recordedCommand
            else { return XCTFail("capture records missing") }
            XCTAssertEqual(direct.kind, .meshDraw)
            XCTAssertEqual(direct.meshDraw, batch.command(0)?.meshDraw)
            XCTAssertNil(direct.indirectMeshDraw)
            XCTAssertEqual(indirect.kind, .indirectMeshDraw)
            XCTAssertEqual(indirect.indirectMeshDraw, batch.command(1)?.indirectMeshDraw)
            XCTAssertNil(indirect.meshDraw)
            XCTAssertTrue(capture.end(ticket))
          }
        }
      }
    }
  }
}

private func meshExecutionCommandSlice(
  _ slots: UnsafeMutableBufferPointer<KMetalCommandSlot>, index: Int, count: Int
) -> UnsafeMutableBufferPointer<KMetalCommandSlot> {
  UnsafeMutableBufferPointer(
    start: slots.baseAddress!.advanced(by: index * count), count: count)
}

private func withMeshExecution(
  _ body: (
    inout KMetalExecutionEngine, inout KMetalCommandQueueTable, inout KMetalBufferTable,
    inout KMetalAddressAllocator, inout KMetalContext, KMetalCommandQueue,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var submissionSlots = [KMetalExecutionSlot](repeating: KMetalExecutionSlot(), count: 2)
  var commandStates = [KMetalExecutionCommandSlot](
    repeating: KMetalExecutionCommandSlot(), count: 8)
  var operationStates = [KMetalExecutionOperationSlot](
    repeating: KMetalExecutionOperationSlot(), count: 8)
  var timelineStates = [KMetalExecutionTimelineState](
    repeating: KMetalExecutionTimelineState(), count: 8)
  var queueStates = [KMetalExecutionQueueState](repeating: KMetalExecutionQueueState(), count: 8)
  var queueSlots = [KMetalCommandQueueSlot](repeating: KMetalCommandQueueSlot(), count: 8)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 8)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 12)
  var commandSlots = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: 8)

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
                          adapter: 31, engine: 3, epoch: 7, supportedCommands: 0x3ffff),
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
                        workInterval: 91)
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

final class KMetalMeshExecutionTests: XCTestCase {
  func testDirectAndIndirectMeshCommandsClassifyAsRenderWork() {
    withMeshExecution { engine, queues, buffers, space, context, queue, commandSlots in
      var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: 8)
      var programSlots = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: 8)
      pipelineSlots.withUnsafeMutableBufferPointer { pipelineSlots in
        programSlots.withUnsafeMutableBufferPointer { programSlots in
          guard
            var pipelines = KMetalPipelineTable(slots: pipelineSlots),
            var programs = KMetalProgramTable(slots: programSlots),
            let adapter = KMetalProgramAdapter(
              adapter: 31, family: 9, revision: 3, engines: 0b1100),
            let pipeline = meshRenderPipeline(
              &pipelines, &programs, &buffers, space: &space, context: context,
              adapter: adapter),
            let arguments = buffers.create(
              context: context, space: &space, binding: 79, bytes: 0x1000, access: meshRead),
            var batch = KMetalCommandBuffer(
              context: context, slots: meshExecutionCommandSlice(commandSlots, index: 0, count: 4))
          else { return XCTFail() }
          XCTAssertNil(
            batch.drawMeshThreadgroups(
              pipeline: pipeline, threadgroupsPerGrid: meshSize(2, 1, 1),
              threadsPerObjectThreadgroup: meshSize(64, 1, 1),
              threadsPerMeshThreadgroup: meshSize(32, 1, 1),
              context: context, pipelines: pipelines))
          XCTAssertNil(
            batch.drawMeshThreadgroups(
              pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0,
              threadsPerObjectThreadgroup: meshSize(64, 1, 1),
              threadsPerMeshThreadgroup: meshSize(32, 1, 1),
              context: context, buffers: buffers, pipelines: pipelines))
          XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))

          let noOperations: [KMetalTimelineOperation] = []
          let ticket = noOperations.withUnsafeBufferPointer { operations in
            engine.submit(
              queue: queue, serial: 1, buffer: &batch, timelineOperations: operations,
              schedule: KMetalExecutionSchedule(deadline: 100, workInterval: 91),
              context: context, queues: &queues, realtimeAuthority: false,
              admitTimeline: { _, _, _ in true }, validateCommand: { _, _ in true })
          }
          guard let ticket else { return XCTFail("mesh execution refused") }
          XCTAssertEqual(engine.state(of: ticket)?.operations, KMetalOperation.render)
          XCTAssertEqual(engine.state(of: ticket)?.commandCount, 2)
        }
      }
    }
  }
}

/// Mesh encoding, submission accounting and completion stay direct-indexed
/// beside thousands of retired batches.
final class KMetalMeshDrawScaleBenchmarkTests: XCTestCase {
  func testMeshDrawLifecycleCostDoesNotGrowWithHistory() {
    withMesh(commandSlots: 2) { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = meshRenderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 80, bytes: 0x1000, access: meshRead)
      else { return XCTFail() }
      flat("kmetal mesh draw encode+commit+finish", iterations: 18_000, batch: 3000) { _ in
        guard var batch = KMetalCommandBuffer(context: context, slots: commands),
          batch.drawMeshThreadgroups(
            pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x20,
            threadsPerObjectThreadgroup: meshSize(64, 1, 1),
            threadsPerMeshThreadgroup: meshSize(32, 1, 1),
            context: context, buffers: buffers, pipelines: pipelines) == nil,
          batch.commit(context: context, buffers: &buffers, pipelines: &pipelines),
          batch.finish(buffers: &buffers, pipelines: &pipelines)
        else { return false }
        return true
      }
    }
  }
}
