import TarwinKMetal
import XCTest

private let dispatchRead = KMetalBufferAccess.deviceRead
private let dispatchExecute = KMetalBufferAccess.deviceExecute

private func dispatchEvidence(
  engine: UInt64 = 4, digest: KMetalProgramDigest = KMetalProgramDigest(7, 8, 9, 10)
) -> KMetalProgramEvidence {
  KMetalProgramEvidence(
    form: .verifiedBinary, verifier: 17, family: 9, revision: 3, engine: engine,
    digest: digest, bytes: 0x1800)
}

private func withComputeDispatch(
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

private func computePipeline(
  _ pipelines: inout KMetalPipelineTable, _ programs: inout KMetalProgramTable,
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, adapter: KMetalProgramAdapter,
  operation: UInt64 = KMetalOperation.compute, engine: UInt64 = 4
) -> KMetalPipeline? {
  guard
    let binary = buffers.create(
      context: context, space: &space, binding: 71, bytes: 0x2000,
      access: dispatchRead | dispatchExecute)
  else { return nil }
  guard
    let program = programs.create(
      context: context, buffers: &buffers, buffer: binary, offset: 0, adapter: adapter,
      evidence: dispatchEvidence(engine: engine), operation: operation)
  else { return nil }
  var list = KMetalPipelineProgramList()
  guard list.append(program) else { return nil }
  return pipelines.create(
    context: context, programs: &programs,
    kind: operation == KMetalOperation.compute ? .compute : .render,
    state: 0x5eed, list: list)
}

/// Compute dispatch: validated pipeline copies, exact geometry, explicit
/// submission and drain-gated pipeline destruction (Tarwin.md sections 22.5,
/// 22.6 and 22.8).
final class KMetalComputeDispatchTests: XCTestCase {
  func testDispatchesRecordExactGeometryAndFrozenPipelineFacts() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.dispatchThreads(
          pipeline: pipeline, threadsPerGrid: KMetalDispatchSize(17, 9, 3),
          threadsPerThreadgroup: KMetalDispatchSize(8, 4, 2),
          context: context, pipelines: pipelines))
      XCTAssertNil(
        batch.dispatchThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: KMetalDispatchSize(3, 2, 1),
          threadsPerThreadgroup: KMetalDispatchSize(8, 4, 2),
          context: context, pipelines: pipelines))
      XCTAssertEqual(batch.commandCount, 2)

      guard let threads = batch.command(0)?.dispatch, let groups = batch.command(1)?.dispatch
      else { return XCTFail("dispatch facts missing") }
      XCTAssertEqual(threads.shape, .threads)
      XCTAssertEqual(threads.threadgroupsPerGrid, KMetalDispatchSize(3, 3, 2))
      XCTAssertEqual(threads.threadsPerGrid, KMetalDispatchSize(17, 9, 3))
      XCTAssertEqual(threads.threadsPerThreadgroup, KMetalDispatchSize(8, 4, 2))
      XCTAssertEqual(threads.pipeline.ticket, pipeline)
      XCTAssertEqual(threads.pipeline.operation, KMetalOperation.compute)
      XCTAssertEqual(threads.pipeline.engine, 4)
      XCTAssertEqual(threads.pipeline.state, 0x5eed)
      XCTAssertEqual(threads.pipeline.programCount, 1)
      XCTAssertEqual(threads.pipeline.stage0?.digest, KMetalProgramDigest(7, 8, 9, 10))
      XCTAssertNil(threads.pipeline.stage1)

      XCTAssertEqual(groups.shape, .threadgroups)
      XCTAssertEqual(groups.threadgroupsPerGrid, KMetalDispatchSize(3, 2, 1))
      XCTAssertEqual(groups.threadsPerGrid, KMetalDispatchSize(24, 8, 2))

      // A zero grid axis is a valid empty dispatch; the threadgroup size is
      // still exact and positive.
      XCTAssertNil(
        batch.dispatchThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: KMetalDispatchSize(0, 2, 1),
          threadsPerThreadgroup: KMetalDispatchSize(8, 4, 2),
          context: context, pipelines: pipelines))
      XCTAssertEqual(
        batch.command(2)?.dispatch?.threadgroupsPerGrid, KMetalDispatchSize(0, 2, 1))
      XCTAssertEqual(batch.command(2)?.dispatch?.threadsPerGrid, KMetalDispatchSize(0, 8, 2))
    }
  }

  func testUnrepresentableGeometryAndWrongPipelinesAreRefused() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: pipeline, threadsPerGrid: KMetalDispatchSize(1, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(1, 0, 1),
          context: context, pipelines: pipelines),
        .invalidDispatch)
      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: pipeline, threadsPerGrid: KMetalDispatchSize(.max, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(2, 1, 1),
          context: context, pipelines: pipelines),
        .invalidDispatch)
      XCTAssertEqual(
        batch.dispatchThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: KMetalDispatchSize(.max, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(2, 1, 1),
          context: context, pipelines: pipelines),
        .invalidDispatch)

      // A render pipeline of the same context is not compute work.
      guard
        let renderPipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter,
          operation: KMetalOperation.render, engine: 8)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.dispatchThreadgroups(
          pipeline: renderPipeline, threadgroupsPerGrid: KMetalDispatchSize(1, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(1, 1, 1),
          context: context, pipelines: pipelines),
        .invalidPipeline)

      // A pipeline of another context is never a capability here.
      guard
        let stranger = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let foreign = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: stranger, adapter: adapter)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.dispatchThreadgroups(
          pipeline: foreign, threadgroupsPerGrid: KMetalDispatchSize(1, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(1, 1, 1),
          context: context, pipelines: pipelines),
        .invalidPipeline)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testDispatchNeedsTheComputeClassEvenWhenThePipelineIsValidSomewhere() {
    withComputeDispatch(operations: KMetalOperation.render) {
      pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let computeContext = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: computeContext,
          adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.dispatchThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: KMetalDispatchSize(1, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(1, 1, 1),
          context: context, pipelines: pipelines),
        .missingOperationClass)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testMixedBatchesRequirePipelineAccountingAndDrainExactly() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let writer = buffers.create(
          context: context, space: &space, binding: 72, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.fill(
        writer, offset: 0, bytes: 8, value: 0x5a, context: context, buffers: buffers))
      XCTAssertNil(
        batch.dispatchThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: KMetalDispatchSize(2, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(8, 1, 1),
          context: context, pipelines: pipelines))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertFalse(buffers.inUse(writer))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertTrue(pipelines.inUse(pipeline))
      XCTAssertTrue(buffers.inUse(writer))

      XCTAssertEqual(
        buffers.close(writer, space: &space, drained: { true }, invalidated: { true }), .draining)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .draining)
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertTrue(pipelines.inUse(pipeline), "a pipeline use ended without its table")
      XCTAssertTrue(buffers.inUse(writer), "a buffer use ended without finishing the batch")
      XCTAssertTrue(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertFalse(buffers.inUse(writer))
      XCTAssertEqual(
        buffers.close(writer, space: &space, drained: { true }, invalidated: { true }), .released)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
      XCTAssertFalse(batch.finish(buffers: &buffers, pipelines: &pipelines))
    }
  }

  func testAClosedPipelineDrainsBehindACommittedDispatch() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.dispatchThreads(
          pipeline: pipeline, threadsPerGrid: KMetalDispatchSize(16, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(8, 1, 1),
          context: context, pipelines: pipelines))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))

      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .draining)
      XCTAssertNil(pipelines.resolve(pipeline, context: context))
      XCTAssertTrue(pipelines.inUse(pipeline))
      XCTAssertTrue(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
    }
  }

  func testClosingAPipelineBeforeSubmissionRefusesTheWholeBatch() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.dispatchThreadgroups(
          pipeline: pipeline, threadgroupsPerGrid: KMetalDispatchSize(1, 1, 1),
          threadsPerThreadgroup: KMetalDispatchSize(1, 1, 1),
          context: context, pipelines: pipelines))
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertFalse(batch.committed)
    }
  }

  func testIndirectDispatchesRecordExactArgumentsAndFrozenPipelineFacts() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 73, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        let base = buffers.resolve(arguments, context: context)?.address,
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.dispatchThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x20,
          threadsPerThreadgroup: KMetalDispatchSize(8, 4, 2),
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertNil(
        batch.dispatchThreads(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x40,
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertEqual(batch.commandCount, 2)

      guard
        let groups = batch.command(0)?.indirectDispatch,
        let threads = batch.command(1)?.indirectDispatch
      else { return XCTFail("indirect dispatch facts missing") }
      XCTAssertEqual(batch.command(0)?.kind, .indirectDispatch)
      XCTAssertEqual(groups.form, .threadgroups)
      XCTAssertEqual(groups.arguments.buffer, arguments)
      XCTAssertEqual(groups.arguments.binding, 73)
      XCTAssertEqual(groups.arguments.offset, 0x20)
      XCTAssertEqual(groups.arguments.address, base + 0x20)
      XCTAssertEqual(groups.arguments.bytes, 12)
      XCTAssertEqual(groups.threadsPerThreadgroup, KMetalDispatchSize(8, 4, 2))
      XCTAssertEqual(groups.pipeline.ticket, pipeline)
      XCTAssertEqual(groups.pipeline.operation, KMetalOperation.compute)
      XCTAssertEqual(groups.pipeline.engine, 4)
      XCTAssertEqual(groups.pipeline.state, 0x5eed)
      XCTAssertEqual(groups.pipeline.stage0?.digest, KMetalProgramDigest(7, 8, 9, 10))

      XCTAssertEqual(threads.form, .threads)
      XCTAssertEqual(threads.arguments.address, base + 0x40)
      XCTAssertEqual(threads.arguments.bytes, 24)
      XCTAssertNil(threads.threadsPerThreadgroup)
      XCTAssertEqual(threads.pipeline.ticket, pipeline)
      XCTAssertNil(batch.command(0)?.dispatch)
    }
  }

  func testIndirectDispatchesResolveGPUAddressesIntoTheOneBufferTheyName() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 74, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        let base = buffers.resolve(arguments, context: context)?.address,
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.dispatchThreadgroups(
          pipeline: pipeline, indirectAddress: base + 0x60,
          threadsPerThreadgroup: KMetalDispatchSize(4, 1, 1),
          context: context, buffers: buffers, space: space, pipelines: pipelines))
      XCTAssertNil(
        batch.dispatchThreads(
          pipeline: pipeline, indirectAddress: base + 0x80,
          context: context, buffers: buffers, space: space, pipelines: pipelines))

      XCTAssertEqual(batch.command(0)?.indirectDispatch?.arguments.buffer, arguments)
      XCTAssertEqual(batch.command(0)?.indirectDispatch?.arguments.address, base + 0x60)
      XCTAssertEqual(batch.command(0)?.indirectDispatch?.arguments.bytes, 12)
      XCTAssertEqual(batch.command(1)?.indirectDispatch?.arguments.buffer, arguments)
      XCTAssertEqual(batch.command(1)?.indirectDispatch?.arguments.address, base + 0x80)
      XCTAssertEqual(batch.command(1)?.indirectDispatch?.arguments.bytes, 24)

      // An address outside every admitted buffer, or one whose bytes cross
      // out of the one holding its start, is not command evidence.
      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: pipeline, indirectAddress: base + 0x1000,
          context: context, buffers: buffers, space: space, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: pipeline, indirectAddress: base + 0xff8,
          context: context, buffers: buffers, space: space, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: pipeline, indirectAddress: base + 2,
          context: context, buffers: buffers, space: space, pipelines: pipelines),
        .invalidDispatch)
    }
  }

  func testIndirectDispatchRefusesBadMemoryGeometryAndAuthority() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 75, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        let writeOnly = buffers.create(
          context: context, space: &space, binding: 76, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        batch.dispatchThreadgroups(
          pipeline: pipeline, indirectBuffer: writeOnly, indirectOffset: 0,
          threadsPerThreadgroup: KMetalDispatchSize(1, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0xff0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.dispatchThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 2,
          threadsPerThreadgroup: KMetalDispatchSize(1, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDispatch)
      XCTAssertEqual(
        batch.dispatchThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0,
          threadsPerThreadgroup: KMetalDispatchSize(1, 0, 1),
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDispatch)

      guard
        let renderPipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter,
          operation: KMetalOperation.render, engine: 8)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: renderPipeline, indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidPipeline)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testIndirectDispatchNeedsComputeAuthority() {
    withComputeDispatch(operations: KMetalOperation.render) {
      pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let computeContext = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: computeContext,
          adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 77, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.dispatchThreads(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .missingOperationClass)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testAnIndirectArgumentsBufferDrainsBehindACommittedDispatch() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 78, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.dispatchThreadgroups(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x20,
          threadsPerThreadgroup: KMetalDispatchSize(8, 1, 1),
          context: context, buffers: buffers, pipelines: pipelines))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(buffers.inUse(arguments))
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
    }
  }

  func testClosingIndirectArgumentsBeforeSubmissionRefusesTheWholeBatch() {
    withComputeDispatch { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 79, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.dispatchThreads(
          pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0,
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
}

/// Dispatch encoding, submission and completion stay direct-indexed beside
/// thousands of retired batches.
final class KMetalComputeDispatchScaleBenchmarkTests: XCTestCase {
  func testComputeDispatchLifecycleCostDoesNotGrowWithHistory() {
    withComputeDispatch(commandSlots: 2) { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter)
      else { return XCTFail() }
      flat("kmetal compute dispatch encode+commit+finish", iterations: 18_000, batch: 3000) { _ in
        guard var batch = KMetalCommandBuffer(context: context, slots: commands),
          batch.dispatchThreadgroups(
            pipeline: pipeline, threadgroupsPerGrid: KMetalDispatchSize(2, 1, 1),
            threadsPerThreadgroup: KMetalDispatchSize(8, 1, 1),
            context: context, pipelines: pipelines) == nil,
          batch.commit(context: context, buffers: &buffers, pipelines: &pipelines),
          batch.finish(buffers: &buffers, pipelines: &pipelines)
        else { return false }
        return true
      }
    }
  }

  func testIndirectComputeDispatchLifecycleCostDoesNotGrowWithHistory() {
    withComputeDispatch(commandSlots: 2) { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = computePipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 80, bytes: 0x1000,
          access: KMetalBufferAccess.deviceRead)
      else { return XCTFail() }
      flat("kmetal indirect compute dispatch encode+commit+finish", iterations: 18_000, batch: 3000) { _ in
        guard var batch = KMetalCommandBuffer(context: context, slots: commands),
          batch.dispatchThreadgroups(
            pipeline: pipeline, indirectBuffer: arguments, indirectOffset: 0x20,
            threadsPerThreadgroup: KMetalDispatchSize(8, 1, 1),
            context: context, buffers: buffers, pipelines: pipelines) == nil,
          batch.commit(context: context, buffers: &buffers, pipelines: &pipelines),
          batch.finish(buffers: &buffers, pipelines: &pipelines)
        else { return false }
        return true
      }
    }
  }
}
