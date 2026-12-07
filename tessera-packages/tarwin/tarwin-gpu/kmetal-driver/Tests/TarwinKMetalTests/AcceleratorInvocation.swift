import TarwinKMetal
import XCTest

private let acceleratorRead = KMetalBufferAccess.deviceRead
private let acceleratorWrite = KMetalBufferAccess.deviceWrite
private let acceleratorExecute = KMetalBufferAccess.deviceExecute

private func acceleratorEvidence() -> KMetalProgramEvidence {
  KMetalProgramEvidence(
    form: .verifiedBinary, verifier: 23, family: 9, revision: 3, engine: 4,
    digest: KMetalProgramDigest(31, 32, 33, 34), bytes: 0x1800)
}

private func withAcceleratorInvocation(
  commandSlots: Int = 8,
  operations: UInt64 = KMetalOperation.compute,
  _ body: (
    inout KMetalPipelineTable, inout KMetalProgramTable, inout KMetalBufferTable,
    inout KMetalAddressAllocator, inout KMetalContext, KMetalProgramAdapter,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: 16)
  var programSlots = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: 8)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 24)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 32)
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
                base: 0x4100_0000_0000, bytes: 1 << 24, granuleBytes: 0x1000,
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

private func acceleratorPipeline(
  _ pipelines: inout KMetalPipelineTable, _ programs: inout KMetalProgramTable,
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, adapter: KMetalProgramAdapter
) -> KMetalPipeline? {
  guard
    let binary = buffers.create(
      context: context, space: &space, binding: 71, bytes: 0x2000,
      access: acceleratorRead | acceleratorExecute),
    let program = programs.create(
      context: context, buffers: &buffers, buffer: binary, offset: 0, adapter: adapter,
      evidence: acceleratorEvidence(), operation: KMetalOperation.compute)
  else { return nil }
  var list = KMetalPipelineProgramList()
  guard list.append(program) else { return nil }
  return pipelines.create(
    context: context, programs: &programs, kind: .compute, state: 0xacce1, list: list)
}

private func makeBuffer(
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, binding: UInt64, bytes: UInt64 = 0x1000,
  access: UInt64
) -> KMetalBuffer? {
  buffers.create(context: context, space: &space, binding: binding, bytes: bytes, access: access)
}

/// Explicit accelerator invocation: verified-program ownership, exact memory
/// direction, overlap refusal, explicit submission and drain-gated lifetime.
final class KMetalAcceleratorInvocationTests: XCTestCase {
  func testInvocationRecordsExactValidatedRangesAndFrozenPipelineFacts() {
    withAcceleratorInvocation { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = acceleratorPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let parameterBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 81, access: acceleratorRead),
        let inputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 82, access: acceleratorRead),
        let outputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 83, access: acceleratorWrite),
        let scratchBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 84,
          access: acceleratorRead | acceleratorWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      let inputs = [KMetalAcceleratorMemorySlice(buffer: inputBuffer, offset: 0x40, bytes: 0x180)]
      let outputs = [KMetalAcceleratorMemorySlice(buffer: outputBuffer, offset: 0x20, bytes: 0x200)]
      let refusal = inputs.withUnsafeBufferPointer { inputSlices in
        outputs.withUnsafeBufferPointer { outputSlices in
          batch.invokeAccelerator(
            pipeline: pipeline,
            parameters: KMetalAcceleratorMemorySlice(
              buffer: parameterBuffer, offset: 0x30, bytes: 0x60),
            inputs: inputSlices, outputs: outputSlices,
            scratch: KMetalAcceleratorMemorySlice(buffer: scratchBuffer, offset: 0, bytes: 0x400),
            context: context, buffers: buffers, pipelines: pipelines)
        }
      }
      XCTAssertNil(refusal)
      XCTAssertEqual(batch.commandCount, 1)
      guard
        let command = batch.command(0),
        let invocation = command.acceleratorInvocation
      else { return XCTFail("invocation facts missing") }
      XCTAssertEqual(command.kind, .acceleratorInvoke)
      XCTAssertEqual(invocation.pipeline.ticket, pipeline)
      XCTAssertEqual(invocation.pipeline.operation, KMetalOperation.compute)
      XCTAssertEqual(invocation.pipeline.engine, 4)
      XCTAssertEqual(invocation.pipeline.programCount, 1)
      XCTAssertEqual(invocation.parameters.binding, 81)
      XCTAssertEqual(invocation.parameters.offset, 0x30)
      XCTAssertEqual(invocation.parameters.bytes, 0x60)
      XCTAssertEqual(invocation.inputs.count, 1)
      XCTAssertEqual(invocation.inputs.range(0)?.binding, 82)
      XCTAssertEqual(invocation.inputs.range(0)?.offset, 0x40)
      XCTAssertEqual(invocation.outputs.count, 1)
      XCTAssertEqual(invocation.outputs.range(0)?.binding, 83)
      XCTAssertEqual(invocation.outputs.range(0)?.bytes, 0x200)
      XCTAssertEqual(invocation.scratch?.binding, 84)
      XCTAssertNil(invocation.inputs.range(1))
    }
  }

  func testInvocationRefusesWrongAccessOverlappingWritesAndMissingTensors() {
    withAcceleratorInvocation { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = acceleratorPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let parameterBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 85, access: acceleratorRead),
        let readBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 86, access: acceleratorRead),
        let ioBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 87,
          access: acceleratorRead | acceleratorWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      let parameters = KMetalAcceleratorMemorySlice(buffer: parameterBuffer, bytes: 0x40)
      var emptyInputs: [KMetalAcceleratorMemorySlice] = []
      var emptyOutputs: [KMetalAcceleratorMemorySlice] = []
      emptyInputs.withUnsafeBufferPointer { inputSlices in
        emptyOutputs.withUnsafeBufferPointer { outputSlices in
          XCTAssertEqual(
            batch.invokeAccelerator(
              pipeline: pipeline, parameters: parameters,
              inputs: inputSlices, outputs: outputSlices,
              context: context, buffers: buffers, pipelines: pipelines),
            .invalidAcceleratorInvocation)
        }
      }

      // An output whose translation is read-only is not writable tensor memory.
      let inputs = [KMetalAcceleratorMemorySlice(buffer: readBuffer, bytes: 0x80)]
      var readOnlyOutput = [KMetalAcceleratorMemorySlice(buffer: readBuffer, offset: 0x100, bytes: 0x80)]
      inputs.withUnsafeBufferPointer { inputSlices in
        readOnlyOutput.withUnsafeBufferPointer { outputSlices in
          XCTAssertEqual(
            batch.invokeAccelerator(
              pipeline: pipeline, parameters: parameters,
              inputs: inputSlices, outputs: outputSlices,
              context: context, buffers: buffers, pipelines: pipelines),
            .invalidRange)
        }
      }

      // An output overlapping an input of the same binding would be a
      // write-after-read hazard the generic contract cannot order.
      var overlappingOutput = [KMetalAcceleratorMemorySlice(buffer: ioBuffer, offset: 0x40, bytes: 0x80)]
      var overlappingInput = [KMetalAcceleratorMemorySlice(buffer: ioBuffer, offset: 0, bytes: 0x80)]
      overlappingInput.withUnsafeBufferPointer { inputSlices in
        overlappingOutput.withUnsafeBufferPointer { outputSlices in
          XCTAssertEqual(
            batch.invokeAccelerator(
              pipeline: pipeline, parameters: parameters,
              inputs: inputSlices, outputs: outputSlices,
              context: context, buffers: buffers, pipelines: pipelines),
            .overlapping)
        }
      }
      // The direct list is fixed storage, never a scan of unbounded client
      // memory; larger models use a family descriptor array indirectly.
      let tooManyInputs = Array(
        repeating: KMetalAcceleratorMemorySlice(buffer: readBuffer, bytes: 1), count: 9)
      tooManyInputs.withUnsafeBufferPointer { inputSlices in
        emptyOutputs.withUnsafeBufferPointer { outputSlices in
          XCTAssertEqual(
            batch.invokeAccelerator(
              pipeline: pipeline, parameters: parameters,
              inputs: inputSlices, outputs: outputSlices,
              context: context, buffers: buffers, pipelines: pipelines),
            .invalidAcceleratorInvocation)
        }
      }
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testCommitCountsEveryTensorAndFinishDrainsClosedObjectsExactly() {
    withAcceleratorInvocation { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = acceleratorPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let parameterBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 88, access: acceleratorRead),
        let inputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 89, access: acceleratorRead),
        let outputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 90, access: acceleratorWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      let inputs = [KMetalAcceleratorMemorySlice(buffer: inputBuffer, bytes: 0x100)]
      let outputs = [KMetalAcceleratorMemorySlice(buffer: outputBuffer, bytes: 0x100)]
      let encoded = inputs.withUnsafeBufferPointer { inputSlices in
        outputs.withUnsafeBufferPointer { outputSlices in
          batch.invokeAccelerator(
            pipeline: pipeline,
            parameters: KMetalAcceleratorMemorySlice(buffer: parameterBuffer, bytes: 0x40),
            inputs: inputSlices, outputs: outputSlices,
            context: context, buffers: buffers, pipelines: pipelines)
        }
      }
      XCTAssertNil(encoded)
      XCTAssertFalse(buffers.inUse(parameterBuffer))
      XCTAssertFalse(buffers.inUse(inputBuffer))
      XCTAssertFalse(buffers.inUse(outputBuffer))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertTrue(buffers.inUse(parameterBuffer))
      XCTAssertTrue(buffers.inUse(inputBuffer))
      XCTAssertTrue(buffers.inUse(outputBuffer))
      XCTAssertTrue(pipelines.inUse(pipeline))

      XCTAssertEqual(
        buffers.close(inputBuffer, space: &space, drained: { true }, invalidated: { true }),
        .draining)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .draining)
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertTrue(buffers.inUse(inputBuffer))
      XCTAssertTrue(pipelines.inUse(pipeline))
      XCTAssertTrue(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(buffers.inUse(parameterBuffer))
      XCTAssertFalse(buffers.inUse(inputBuffer))
      XCTAssertFalse(buffers.inUse(outputBuffer))
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertEqual(
        buffers.close(inputBuffer, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
    }
  }

  func testClosingTensorMemoryBeforeSubmissionRefusesTheWholeBatch() {
    withAcceleratorInvocation { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = acceleratorPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let parameterBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 91, access: acceleratorRead),
        let inputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 92, access: acceleratorRead),
        let outputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 93, access: acceleratorWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      let inputs = [KMetalAcceleratorMemorySlice(buffer: inputBuffer, bytes: 0x100)]
      let outputs = [KMetalAcceleratorMemorySlice(buffer: outputBuffer, bytes: 0x100)]
      let encoded = inputs.withUnsafeBufferPointer { inputSlices in
        outputs.withUnsafeBufferPointer { outputSlices in
          batch.invokeAccelerator(
            pipeline: pipeline,
            parameters: KMetalAcceleratorMemorySlice(buffer: parameterBuffer, bytes: 0x40),
            inputs: inputSlices, outputs: outputSlices,
            context: context, buffers: buffers, pipelines: pipelines)
        }
      }
      XCTAssertNil(encoded)
      XCTAssertEqual(
        buffers.close(inputBuffer, space: &space, drained: { true }, invalidated: { true }),
        .released)
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(batch.committed)
      XCTAssertFalse(buffers.inUse(parameterBuffer))
      XCTAssertFalse(buffers.inUse(outputBuffer))
      XCTAssertFalse(pipelines.inUse(pipeline))
    }
  }
}

/// Accelerator invocation encoding, submission and completion stay
/// direct-indexed beside thousands of retired batches.
final class KMetalAcceleratorInvocationScaleBenchmarkTests: XCTestCase {
  func testInvocationLifecycleCostDoesNotGrowWithHistory() {
    withAcceleratorInvocation(commandSlots: 2) { pipelines, programs, buffers, space, context, adapter, commands in
      guard
        let pipeline = acceleratorPipeline(
          &pipelines, &programs, &buffers, space: &space, context: context, adapter: adapter),
        let parameterBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 94, access: acceleratorRead),
        let inputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 95, access: acceleratorRead),
        let outputBuffer = makeBuffer(
          &buffers, space: &space, context: context, binding: 96, access: acceleratorWrite)
      else { return XCTFail() }
      let inputs = [KMetalAcceleratorMemorySlice(buffer: inputBuffer, bytes: 0x100)]
      let outputs = [KMetalAcceleratorMemorySlice(buffer: outputBuffer, bytes: 0x100)]
      inputs.withUnsafeBufferPointer { inputSlices in
        outputs.withUnsafeBufferPointer { outputSlices in
          flat("kmetal accelerator invocation encode+commit+finish", iterations: 12_000, batch: 3000) { _ in
            guard var batch = KMetalCommandBuffer(context: context, slots: commands),
              batch.invokeAccelerator(
                pipeline: pipeline,
                parameters: KMetalAcceleratorMemorySlice(buffer: parameterBuffer, bytes: 0x40),
                inputs: inputSlices, outputs: outputSlices,
                context: context, buffers: buffers, pipelines: pipelines) == nil,
              batch.commit(context: context, buffers: &buffers, pipelines: &pipelines),
              batch.finish(buffers: &buffers, pipelines: &pipelines)
            else { return false }
            return true
          }
        }
      }
    }
  }
}
