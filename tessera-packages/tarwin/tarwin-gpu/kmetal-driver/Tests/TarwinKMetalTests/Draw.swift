import TarwinKMetal
import XCTest

private let drawRead = KMetalBufferAccess.deviceRead
private let drawExecute = KMetalBufferAccess.deviceExecute

private func drawEvidence(
  engine: UInt64 = 4, digest: KMetalProgramDigest = KMetalProgramDigest(7, 8, 9, 10)
) -> KMetalProgramEvidence {
  KMetalProgramEvidence(
    form: .verifiedBinary, verifier: 17, family: 9, revision: 3, engine: engine,
    digest: digest, bytes: 0x1800)
}

private func withDraw(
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

private func renderPipeline(
  _ pipelines: inout KMetalPipelineTable, _ programs: inout KMetalProgramTable,
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, adapter: KMetalProgramAdapter,
  operation: UInt64 = KMetalOperation.render, engine: UInt64 = 4, binding: UInt64 = 71
) -> KMetalPipeline? {
  guard
    let binary = buffers.create(
      context: context, space: &space, binding: binding, bytes: 0x2000,
      access: drawRead | drawExecute)
  else { return nil }
  guard
    let program = programs.create(
      context: context, buffers: &buffers, buffer: binary, offset: 0, adapter: adapter,
      evidence: drawEvidence(engine: engine), operation: operation)
  else { return nil }
  var list = KMetalPipelineProgramList()
  guard list.append(program) else { return nil }
  return pipelines.create(
    context: context, programs: &programs,
    kind: operation == KMetalOperation.compute ? .compute : .render,
    state: 0x5eed, list: list)
}

/// Render draws: validated pipeline copies, exact geometry, exact index
/// memory, explicit submission and drain-gated destruction (Tarwin.md
/// sections 22.5, 22.6 and 22.8).
final class KMetalDrawTests: XCTestCase {
  func testDrawsRecordExactGeometryAndFrozenPipelineFacts() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          vertexStart: 6, vertexCount: 300, instanceCount: 4, baseInstance: 2,
          context: context, pipelines: pipelines))

      guard let draw = batch.command(0)?.draw else { return XCTFail("draw facts missing") }
      XCTAssertEqual(batch.command(0)?.kind, .draw)
      XCTAssertEqual(draw.primitive, .triangle)
      XCTAssertEqual(draw.vertexStart, 6)
      XCTAssertEqual(draw.vertexCount, 300)
      XCTAssertEqual(draw.instanceCount, 4)
      XCTAssertEqual(draw.baseInstance, 2)
      XCTAssertEqual(draw.pipeline.ticket, pipeline)
      XCTAssertEqual(draw.pipeline.operation, KMetalOperation.render)
      XCTAssertEqual(draw.pipeline.engine, 4)
      XCTAssertEqual(draw.pipeline.state, 0x5eed)
      XCTAssertEqual(draw.pipeline.programCount, 1)
      XCTAssertEqual(draw.pipeline.stage0?.digest, KMetalProgramDigest(7, 8, 9, 10))

      // A zero vertex or instance count is a valid empty draw, recorded
      // exactly rather than refused or dropped.
      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .lineStrip,
          vertexStart: 0, vertexCount: 0, instanceCount: 1, baseInstance: 0,
          context: context, pipelines: pipelines))
      XCTAssertEqual(batch.command(1)?.draw?.vertexCount, 0)
      XCTAssertEqual(batch.command(1)?.draw?.primitive, .lineStrip)
      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .point,
          vertexStart: 0, vertexCount: 9, instanceCount: 0, baseInstance: 0,
          context: context, pipelines: pipelines))
      XCTAssertEqual(batch.command(2)?.draw?.instanceCount, 0)
    }
  }

  func testIndexedDrawsRecordExactGeometryAndIndexMemory() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let indices = buffers.create(
          context: context, space: &space, binding: 73, bytes: 0x1000, access: drawRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indexCount: 96, index: .uint16,
          indexBuffer: indices, indexBufferOffset: 0x40, baseVertex: -12,
          instanceCount: 3, baseInstance: 1,
          context: context, buffers: buffers, pipelines: pipelines))

      guard let draw = batch.command(0)?.indexedDraw else { return XCTFail("indexed draw missing") }
      XCTAssertEqual(batch.command(0)?.kind, .indexedDraw)
      XCTAssertEqual(draw.primitive, .triangle)
      XCTAssertEqual(draw.indexCount, 96)
      XCTAssertEqual(draw.index, .uint16)
      XCTAssertEqual(draw.indices.buffer, indices)
      XCTAssertEqual(draw.indices.offset, 0x40)
      XCTAssertEqual(draw.indices.bytes, 192)
      XCTAssertNotEqual(draw.indices.address, 0)
      XCTAssertEqual(draw.baseVertex, -12)
      XCTAssertEqual(draw.instanceCount, 3)
      XCTAssertEqual(draw.baseInstance, 1)
      XCTAssertEqual(draw.pipeline.ticket, pipeline)

      // A zero index count is an empty draw the device reads no index
      // memory for; nothing is resolved and the record says so.
      XCTAssertNil(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangleStrip,
          indexCount: 0, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertEqual(batch.command(1)?.indexedDraw?.indexCount, 0)
      XCTAssertEqual(batch.command(1)?.indexedDraw?.indices.bytes, 0)
    }
  }

  func testUnrepresentableIndexMemoryAndWrongPipelinesAreRefused() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let indices = buffers.create(
          context: context, space: &space, binding: 73, bytes: 0x1000, access: drawRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      // The exact index byte count must be representable.
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indexCount: .max, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDraw)
      // The offset is naturally aligned to the index width.
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indexCount: 8, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 2, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDraw)
      // The range must resolve inside the buffer with device-read access.
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indexCount: 8, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0xfe4, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      // A closed buffer never resolves again.
      guard
        let closed = buffers.create(
          context: context, space: &space, binding: 77, bytes: 0x1000, access: drawRead)
      else { return XCTFail() }
      XCTAssertEqual(
        buffers.close(closed, space: &space, drained: { true }, invalidated: { true }), .released)
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indexCount: 8, index: .uint16,
          indexBuffer: closed, indexBufferOffset: 0, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)

      // A compute pipeline of the same context is not render work.
      guard
        let compute = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter,
          operation: KMetalOperation.compute, engine: 8, binding: 74)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: compute, primitive: .triangle,
          vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0,
          context: context, pipelines: pipelines),
        .invalidPipeline)
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: compute, primitive: .triangle,
          indexCount: 3, index: .uint16,
          indexBuffer: indices, indexBufferOffset: 0, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidPipeline)

      // A pipeline of another context is never a capability here.
      guard
        let stranger = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let foreign = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: stranger, adapter: adapter,
          binding: 75)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: foreign, primitive: .triangle,
          vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0,
          context: context, pipelines: pipelines),
        .invalidPipeline)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testDrawsNeedTheRenderClassEvenWhenThePipelineIsValidSomewhere() {
    withDraw(operations: KMetalOperation.compute) {
      pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let renderContext = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: renderContext,
          adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0,
          context: context, pipelines: pipelines),
        .missingOperationClass)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testDrawBatchesRequirePipelineAccountingAndDrainExactly() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let indices = buffers.create(
          context: context, space: &space, binding: 73, bytes: 0x1000, access: drawRead),
        let writer = buffers.create(
          context: context, space: &space, binding: 76, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.fill(writer, offset: 0, bytes: 8, value: 0x5a, context: context, buffers: buffers))
      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          vertexStart: 0, vertexCount: 9, instanceCount: 1, baseInstance: 0,
          context: context, pipelines: pipelines))
      XCTAssertNil(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indexCount: 12, index: .uint16,
          indexBuffer: indices, indexBufferOffset: 0, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertFalse(buffers.inUse(indices))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertTrue(pipelines.inUse(pipeline))
      XCTAssertTrue(buffers.inUse(indices))
      XCTAssertTrue(buffers.inUse(writer))

      XCTAssertEqual(
        buffers.close(indices, space: &space, drained: { true }, invalidated: { true }), .draining)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .draining)
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertTrue(pipelines.inUse(pipeline), "a pipeline use ended without its table")
      XCTAssertTrue(buffers.inUse(indices), "an index buffer use ended without finishing")
      XCTAssertTrue(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertFalse(buffers.inUse(indices))
      XCTAssertFalse(buffers.inUse(writer))
      XCTAssertEqual(
        buffers.close(indices, space: &space, drained: { true }, invalidated: { true }), .released)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
      XCTAssertFalse(batch.finish(buffers: &buffers, pipelines: &pipelines))
    }
  }

  func testClosingObjectsBeforeSubmissionRefusesTheWholeBatch() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let indices = buffers.create(
          context: context, space: &space, binding: 73, bytes: 0x1000, access: drawRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indexCount: 6, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0, baseVertex: 0,
          instanceCount: 1, baseInstance: 0,
          context: context, buffers: buffers, pipelines: pipelines))

      // A closed index buffer refuses the whole batch with nothing counted.
      XCTAssertEqual(
        buffers.close(indices, space: &space, drained: { true }, invalidated: { true }), .released)
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertFalse(batch.committed)
    }
  }

  func testClosingThePipelineBeforeSubmissionRefusesTheWholeBatch() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .line,
          vertexStart: 0, vertexCount: 2, instanceCount: 1, baseInstance: 0,
          context: context, pipelines: pipelines))
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(batch.committed)
    }
  }

  func testAClosedPipelineDrainsBehindACommittedDraw() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          vertexStart: 0, vertexCount: 3, instanceCount: 1, baseInstance: 0,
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

  func testIndirectDrawsRecordExactMemoryAndFrozenPipelineFacts() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 73, bytes: 0x1000, access: drawRead),
        let indices = buffers.create(
          context: context, space: &space, binding: 74, bytes: 0x1000, access: drawRead),
        let argumentBase = buffers.resolve(arguments, context: context)?.address,
        let indexBase = buffers.resolve(indices, context: context)?.address,
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indirectBuffer: arguments, indirectOffset: 0x20,
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertNil(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangleStrip, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0x40, indexBufferBytes: 0x300,
          indirectBuffer: arguments, indirectOffset: 0x60,
          context: context, buffers: buffers, pipelines: pipelines))
      XCTAssertEqual(batch.commandCount, 2)

      guard
        let draw = batch.command(0)?.indirectDraw,
        let indexed = batch.command(1)?.indirectIndexedDraw
      else { return XCTFail("indirect draw facts missing") }
      XCTAssertEqual(batch.command(0)?.kind, .indirectDraw)
      XCTAssertEqual(draw.primitive, .triangle)
      XCTAssertEqual(draw.arguments.buffer, arguments)
      XCTAssertEqual(draw.arguments.binding, 73)
      XCTAssertEqual(draw.arguments.offset, 0x20)
      XCTAssertEqual(draw.arguments.address, argumentBase + 0x20)
      XCTAssertEqual(draw.arguments.bytes, 16)
      XCTAssertEqual(draw.pipeline.ticket, pipeline)
      XCTAssertEqual(draw.pipeline.operation, KMetalOperation.render)
      XCTAssertEqual(draw.pipeline.engine, 4)
      XCTAssertEqual(draw.pipeline.state, 0x5eed)
      XCTAssertEqual(draw.pipeline.stage0?.digest, KMetalProgramDigest(7, 8, 9, 10))

      XCTAssertEqual(batch.command(1)?.kind, .indirectIndexedDraw)
      XCTAssertEqual(indexed.primitive, .triangleStrip)
      XCTAssertEqual(indexed.index, .uint32)
      XCTAssertEqual(indexed.indices.buffer, indices)
      XCTAssertEqual(indexed.indices.offset, 0x40)
      XCTAssertEqual(indexed.indices.address, indexBase + 0x40)
      XCTAssertEqual(indexed.indices.bytes, 0x300)
      XCTAssertEqual(indexed.arguments.buffer, arguments)
      XCTAssertEqual(indexed.arguments.address, argumentBase + 0x60)
      XCTAssertEqual(indexed.arguments.bytes, 20)
      XCTAssertEqual(indexed.pipeline.ticket, pipeline)
      XCTAssertNil(batch.command(0)?.draw)
      XCTAssertNil(batch.command(1)?.indexedDraw)
    }
  }

  func testIndirectDrawsResolveGPUAddressesIntoTheBuffersTheyName() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 75, bytes: 0x1000, access: drawRead),
        let indices = buffers.create(
          context: context, space: &space, binding: 76, bytes: 0x1000, access: drawRead),
        let argumentBase = buffers.resolve(arguments, context: context)?.address,
        let indexBase = buffers.resolve(indices, context: context)?.address,
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .line, indirectAddress: argumentBase + 0x80,
          context: context, buffers: buffers, space: space, pipelines: pipelines))
      XCTAssertNil(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle, index: .uint16,
          indexAddress: indexBase + 0x80, indexBufferBytes: 0x200,
          indirectAddress: argumentBase + 0xa0,
          context: context, buffers: buffers, space: space, pipelines: pipelines))

      XCTAssertEqual(batch.command(0)?.indirectDraw?.arguments.buffer, arguments)
      XCTAssertEqual(batch.command(0)?.indirectDraw?.arguments.address, argumentBase + 0x80)
      XCTAssertEqual(batch.command(1)?.indirectIndexedDraw?.indices.buffer, indices)
      XCTAssertEqual(
        batch.command(1)?.indirectIndexedDraw?.indices.address, indexBase + 0x80)
      XCTAssertEqual(batch.command(1)?.indirectIndexedDraw?.arguments.buffer, arguments)
      XCTAssertEqual(
        batch.command(1)?.indirectIndexedDraw?.arguments.address, argumentBase + 0xa0)

      // An address outside every admitted buffer, bytes crossing out of the
      // one holding their start, or a misaligned execution-time structure is
      // not command evidence.
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .line, indirectAddress: argumentBase + 0x8000,
          context: context, buffers: buffers, space: space, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .line, indirectAddress: argumentBase + 0xff8,
          context: context, buffers: buffers, space: space, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .line, indirectAddress: argumentBase + 2,
          context: context, buffers: buffers, space: space, pipelines: pipelines),
        .invalidDraw)
      XCTAssertEqual(batch.commandCount, 2)
    }
  }

  func testIndirectDrawRefusesBadMemoryGeometryAndAuthority() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 77, bytes: 0x1000, access: drawRead),
        let indices = buffers.create(
          context: context, space: &space, binding: 78, bytes: 0x1000, access: drawRead),
        let writeOnly = buffers.create(
          context: context, space: &space, binding: 79, bytes: 0x1000,
          access: KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indirectBuffer: writeOnly, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indirectBuffer: arguments, indirectOffset: 2,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDraw)
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 2, indexBufferBytes: 0x100,
          indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidDraw)
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0, indexBufferBytes: 0,
          indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0, indexBufferBytes: 0x1001,
          indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)
      XCTAssertEqual(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle, index: .uint16,
          indexBuffer: writeOnly, indexBufferOffset: 0, indexBufferBytes: 0x100,
          indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidRange)

      guard
        let compute = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter,
          operation: KMetalOperation.compute, engine: 8, binding: 80)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: compute, primitive: .triangle,
          indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .invalidPipeline)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testIndirectDrawNeedsTheRenderClassEvenWhenThePipelineIsValidSomewhere() {
    withDraw(operations: KMetalOperation.compute) {
      pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let renderContext = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7,
          operations: KMetalOperation.render | KMetalOperation.compute),
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: renderContext,
          adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 81, bytes: 0x1000, access: drawRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indirectBuffer: arguments, indirectOffset: 0,
          context: context, buffers: buffers, pipelines: pipelines),
        .missingOperationClass)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testIndirectDrawMemoryDrainsBehindACommittedIndexedDraw() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 82, bytes: 0x1000, access: drawRead),
        let indices = buffers.create(
          context: context, space: &space, binding: 83, bytes: 0x1000, access: drawRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawIndexedPrimitives(
          pipeline: pipeline, primitive: .triangle, index: .uint32,
          indexBuffer: indices, indexBufferOffset: 0, indexBufferBytes: 0x200,
          indirectBuffer: arguments, indirectOffset: 0x20,
          context: context, buffers: buffers, pipelines: pipelines))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(buffers.inUse(arguments))
      XCTAssertFalse(buffers.inUse(indices))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertTrue(buffers.inUse(arguments))
      XCTAssertTrue(buffers.inUse(indices))
      XCTAssertTrue(pipelines.inUse(pipeline))

      XCTAssertEqual(
        buffers.close(arguments, space: &space, drained: { true }, invalidated: { true }),
        .draining)
      XCTAssertEqual(
        buffers.close(indices, space: &space, drained: { true }, invalidated: { true }),
        .draining)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .draining)
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertTrue(buffers.inUse(arguments))
      XCTAssertTrue(buffers.inUse(indices))
      XCTAssertTrue(pipelines.inUse(pipeline))
      XCTAssertTrue(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(buffers.inUse(arguments))
      XCTAssertFalse(buffers.inUse(indices))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertEqual(
        buffers.close(arguments, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertEqual(
        buffers.close(indices, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
    }
  }

  func testClosingIndirectDrawMemoryBeforeSubmissionRefusesTheWholeBatch() {
    withDraw { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 84, bytes: 0x1000, access: drawRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(
        batch.drawPrimitives(
          pipeline: pipeline, primitive: .triangle,
          indirectBuffer: arguments, indirectOffset: 0,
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

/// Indirect draw encoding, submission and completion stay direct-indexed
/// beside thousands of retired batches.
final class KMetalIndirectDrawScaleBenchmarkTests: XCTestCase {
  func testIndirectDrawLifecycleCostDoesNotGrowWithHistory() {
    withDraw(commandSlots: 2) { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = renderPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let arguments = buffers.create(
          context: context, space: &space, binding: 85, bytes: 0x1000, access: drawRead),
        let indices = buffers.create(
          context: context, space: &space, binding: 86, bytes: 0x1000, access: drawRead)
      else { return XCTFail() }
      flat("kmetal indirect draw encode+commit+finish", iterations: 18_000, batch: 3000) { _ in
        guard var batch = KMetalCommandBuffer(context: context, slots: commands),
          batch.drawIndexedPrimitives(
            pipeline: pipeline, primitive: .triangle, index: .uint32,
            indexBuffer: indices, indexBufferOffset: 0, indexBufferBytes: 0x200,
            indirectBuffer: arguments, indirectOffset: 0x20,
            context: context, buffers: buffers, pipelines: pipelines) == nil,
          batch.commit(context: context, buffers: &buffers, pipelines: &pipelines),
          batch.finish(buffers: &buffers, pipelines: &pipelines)
        else { return false }
        return true
      }
    }
  }
}
