import TarwinKMetal
import XCTest

private let pipelineRead = KMetalBufferAccess.deviceRead
private let pipelineExecute = KMetalBufferAccess.deviceExecute

private func pipelineEvidence(
  engine: UInt64 = 4, digest: KMetalProgramDigest = KMetalProgramDigest(1, 2, 3, 4),
  bytes: UInt64 = 0x1800
) -> KMetalProgramEvidence {
  KMetalProgramEvidence(
    form: .verifiedBinary, verifier: 17, family: 9, revision: 3, engine: engine,
    digest: digest, bytes: bytes)
}

private func withPipelines(
  capacity: Int = 16, operations: UInt64 = KMetalOperation.render | KMetalOperation.compute,
  _ body: (
    inout KMetalPipelineTable, inout KMetalProgramTable, inout KMetalBufferTable,
    inout KMetalAddressAllocator, inout KMetalContext, KMetalProgramAdapter
  ) -> Void
) {
  var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: capacity)
  var programSlots = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: 16)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 8)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 12)
  pipelineSlots.withUnsafeMutableBufferPointer { pipelineSlots in
    programSlots.withUnsafeMutableBufferPointer { programSlots in
      bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
        addressSlots.withUnsafeMutableBufferPointer { addressSlots in
          guard
            var pipelines = KMetalPipelineTable(slots: pipelineSlots),
            var programs = KMetalProgramTable(slots: programSlots),
            var buffers = KMetalBufferTable(slots: bufferSlots),
            var space = KMetalAddressAllocator(
              base: 0x4000_0000_0000, bytes: 1 << 24, granuleBytes: 0x1000, slots: addressSlots),
            var context = KMetalContext(
              process: 5, adapter: 31, id: 44, epoch: 7, operations: operations),
            let adapter = KMetalProgramAdapter(adapter: 31, family: 9, revision: 3, engines: 0b1100)
          else { return XCTFail("setup refused") }
          body(&pipelines, &programs, &buffers, &space, &context, adapter)
        }
      }
    }
  }
}

private func pipelineProgram(
  _ programs: inout KMetalProgramTable, _ buffers: inout KMetalBufferTable,
  space: inout KMetalAddressAllocator, context: borrowing KMetalContext,
  adapter: KMetalProgramAdapter, engine: UInt64 = 4,
  operation: UInt64 = KMetalOperation.compute,
  digest: KMetalProgramDigest = KMetalProgramDigest(1, 2, 3, 4)
) -> KMetalProgram? {
  guard
    let binary = buffers.create(
      context: context, space: &space, binding: 71, bytes: 0x2000,
      access: pipelineRead | pipelineExecute)
  else { return nil }
  return programs.create(
    context: context, buffers: &buffers, buffer: binary, offset: 0, adapter: adapter,
    evidence: pipelineEvidence(engine: engine, digest: digest), operation: operation)
}

/// Pipeline admission, exactness and drain-gated destruction (Tarwin.md
/// sections 22.5, 22.6 and 22.7).
final class KMetalPipelineTests: XCTestCase {
  func testAComputePipelineAdmitsAsItsProgramStateAndEngineExactly() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let program = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter)
      else { return XCTFail() }
      var list = KMetalPipelineProgramList()
      XCTAssertTrue(list.append(program))
      guard
        let pipeline = pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 0xfeed, list: list),
        let resolved = pipelines.resolve(pipeline, context: context)
      else { return XCTFail("valid pipeline refused") }

      XCTAssertEqual(resolved.kind, .compute)
      XCTAssertEqual(resolved.operation, KMetalOperation.compute)
      XCTAssertEqual(resolved.engine, 4)
      XCTAssertEqual(resolved.state, 0xfeed)
      XCTAssertEqual(resolved.programCount, 1)
      guard let stage = resolved.stages.0 else { return XCTFail("stage missing") }
      XCTAssertEqual(stage.binding, 71)
      XCTAssertEqual(stage.bytes, 0x1800)
      XCTAssertEqual(stage.digest, KMetalProgramDigest(1, 2, 3, 4))
      XCTAssertNil(resolved.stages.1)
      XCTAssertEqual(pipelines.count, 1)
    }
  }

  func testARenderPipelineBindsSeveralProgramsOfOneEngine() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let vertex = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render, digest: KMetalProgramDigest(1, 1, 1, 1)),
        let fragment = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render, digest: KMetalProgramDigest(2, 2, 2, 2))
      else { return XCTFail() }
      var list = KMetalPipelineProgramList()
      XCTAssertTrue(list.append(vertex))
      XCTAssertTrue(list.append(fragment))
      guard
        let pipeline = pipelines.create(
          context: context, programs: &programs, kind: .render, state: 9, list: list),
        let resolved = pipelines.resolve(pipeline, context: context)
      else { return XCTFail("valid render pipeline refused") }
      XCTAssertEqual(resolved.kind, .render)
      XCTAssertEqual(resolved.programCount, 2)
      XCTAssertEqual(resolved.stages.0?.digest, KMetalProgramDigest(1, 1, 1, 1))
      XCTAssertEqual(resolved.stages.1?.digest, KMetalProgramDigest(2, 2, 2, 2))
    }
  }

  func testAMeshPipelineBindsAtMostObjectMeshAndFragmentPrograms() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let object = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render, digest: KMetalProgramDigest(3, 0, 0, 0)),
        let mesh = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render, digest: KMetalProgramDigest(3, 1, 0, 0)),
        let fragment = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render, digest: KMetalProgramDigest(3, 2, 0, 0)),
        let extra = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render, digest: KMetalProgramDigest(3, 3, 0, 0))
      else { return XCTFail() }

      var meshList = KMetalPipelineProgramList()
      XCTAssertTrue(meshList.append(object))
      XCTAssertTrue(meshList.append(mesh))
      XCTAssertTrue(meshList.append(fragment))
      guard
        let pipeline = pipelines.create(
          context: context, programs: &programs, kind: .mesh, state: 10, list: meshList),
        let resolved = pipelines.resolve(pipeline, context: context)
      else { return XCTFail("valid mesh pipeline refused") }
      XCTAssertEqual(resolved.kind, .mesh)
      XCTAssertEqual(resolved.operation, KMetalOperation.render)
      XCTAssertEqual(resolved.programCount, 3)
      XCTAssertEqual(resolved.stages.0?.digest, KMetalProgramDigest(3, 0, 0, 0))
      XCTAssertEqual(resolved.stages.1?.digest, KMetalProgramDigest(3, 1, 0, 0))
      XCTAssertEqual(resolved.stages.2?.digest, KMetalProgramDigest(3, 2, 0, 0))
      XCTAssertNil(resolved.stages.3)

      var tooMany = meshList
      XCTAssertTrue(tooMany.append(extra))
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .mesh, state: 11, list: tooMany))
      XCTAssertTrue(programs.inUse(object))
      XCTAssertTrue(programs.inUse(mesh))
      XCTAssertTrue(programs.inUse(fragment))
      XCTAssertFalse(programs.inUse(extra), "the rejected fourth mesh program was held")
    }
  }

  func testMismatchedCompositionIsRefusedWithoutHoldingAProgram() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let computeProgram = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 4, operation: KMetalOperation.compute),
        let otherEngine = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.compute),
        let renderProgram = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render)
      else { return XCTFail() }

      func one(_ program: KMetalProgram) -> KMetalPipelineProgramList {
        var list = KMetalPipelineProgramList()
        _ = list.append(program)
        return list
      }

      // A zero state token, a compute pipeline of two programs, a render
      // pipeline of a compute program and mixed engines all refuse.
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 0, list: one(computeProgram)))
      var two = one(computeProgram)
      XCTAssertTrue(two.append(otherEngine))
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 1, list: two))
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .render, state: 1, list: one(computeProgram)))
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 1, list: two))
      XCTAssertEqual(pipelines.count, 0)
      XCTAssertFalse(programs.inUse(computeProgram))
      XCTAssertFalse(programs.inUse(otherEngine))
      XCTAssertFalse(programs.inUse(renderProgram))

      // The same mixed-engine list is refused as a render pipeline too.
      var mixedRender = one(renderProgram)
      guard
        let secondRender = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 4, operation: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertTrue(mixedRender.append(secondRender))
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .render, state: 1, list: mixedRender))
      XCTAssertFalse(programs.inUse(renderProgram))
      XCTAssertFalse(programs.inUse(secondRender))
    }
  }

  func testAPipelineNeedsProgramsOfItsOwnLiveContextAndClass() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let stranger = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.compute),
        let foreign = pipelineProgram(
          &programs, &buffers, space: &space, context: stranger, adapter: adapter),
        let own = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter)
      else { return XCTFail() }

      var foreignList = KMetalPipelineProgramList()
      _ = foreignList.append(foreign)
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 1, list: foreignList))

      var list = KMetalPipelineProgramList()
      _ = list.append(own)
      guard
        let pipeline = pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 1, list: list)
      else { return XCTFail("valid pipeline refused") }

      XCTAssertNil(pipelines.resolve(pipeline, context: stranger))
      guard
        let successor = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 8, operations: KMetalOperation.compute)
      else { return XCTFail() }
      XCTAssertNil(pipelines.resolve(pipeline, context: successor))
      context.indicate(.reset)
      XCTAssertNil(pipelines.resolve(pipeline, context: context))
      XCTAssertFalse(pipelines.beginUse(pipeline, context: context))
    }
  }

  func testAContextWithoutTheClassAdmitsNoPipelineOfIt() {
    withPipelines(operations: KMetalOperation.compute) {
      pipelines, programs, buffers, space, context, adapter in
      guard
        let renderProgram = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.compute)
      else { return XCTFail() }
      var list = KMetalPipelineProgramList()
      _ = list.append(renderProgram)
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .render, state: 1, list: list))
    }
  }

  func testClosingAPipelineNamesNothingBeforeItsUsesAndTranslationsDrain() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let program = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter)
      else { return XCTFail() }
      var list = KMetalPipelineProgramList()
      _ = list.append(program)
      guard
        let pipeline = pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 1, list: list)
      else { return XCTFail() }
      XCTAssertTrue(pipelines.beginUse(pipeline, context: context))
      XCTAssertTrue(pipelines.beginUse(pipeline, context: context))

      var asked = 0
      var drained = false
      func close() -> KMetalPipelineRelease {
        pipelines.close(pipeline, programs: &programs, translationDrained: {
          asked += 1
          return drained
        })
      }

      XCTAssertEqual(close(), .draining)
      XCTAssertEqual(asked, 0)
      XCTAssertNil(pipelines.resolve(pipeline, context: context))
      XCTAssertFalse(pipelines.beginUse(pipeline, context: context))
      XCTAssertEqual(pipelines.count, 1)

      pipelines.endUse(pipeline)
      XCTAssertEqual(close(), .draining)
      pipelines.endUse(pipeline)
      XCTAssertFalse(pipelines.inUse(pipeline))
      XCTAssertEqual(close(), .draining)
      XCTAssertEqual(asked, 1)
      drained = true
      XCTAssertEqual(close(), .released)
      XCTAssertEqual(pipelines.count, 0)
      XCTAssertEqual(close(), .refused)

      guard
        let replacement = pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 1, list: list)
      else { return XCTFail() }
      XCTAssertNotEqual(replacement, pipeline)
      XCTAssertNil(pipelines.resolve(pipeline, context: context))
      XCTAssertNotNil(pipelines.resolve(replacement, context: context))
    }
  }

  func testAPipelineHoldsItsProgramsPastTheClientReferencesClose() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let program = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter)
      else { return XCTFail() }
      var list = KMetalPipelineProgramList()
      _ = list.append(program)
      guard
        let pipeline = pipelines.create(
          context: context, programs: &programs, kind: .compute, state: 1, list: list)
      else { return XCTFail() }

      // Closing the client's program reference cannot retire the program
      // while the pipeline holds it.
      XCTAssertEqual(
        programs.close(program, buffers: &buffers, translationDrained: { true }), .draining)
      XCTAssertTrue(programs.inUse(program))
      // The pipeline's captured stage facts stay exact.
      XCTAssertEqual(
        pipelines.resolve(pipeline, context: context)?.stages.0?.digest,
        KMetalProgramDigest(1, 2, 3, 4))
      // Releasing the pipeline ends the program hold, and the already-closed
      // program can then retire.
      XCTAssertEqual(
        pipelines.close(pipeline, programs: &programs, translationDrained: { true }), .released)
      XCTAssertEqual(
        programs.close(program, buffers: &buffers, translationDrained: { true }), .released)
    }
  }

  func testAFailedCreationLeavesNoProgramHeld() {
    withPipelines { pipelines, programs, buffers, space, context, adapter in
      guard
        let renderOnly = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render),
        let good = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.render, digest: KMetalProgramDigest(5, 5, 5, 5))
      else { return XCTFail() }
      // The first program holds, the second mismatches the kind's class
      // rules because it is compute-class work in nothing: use a compute
      // program in a render list after a valid render one.
      guard
        let computeProgram = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          engine: 8, operation: KMetalOperation.compute, digest: KMetalProgramDigest(6, 6, 6, 6))
      else { return XCTFail() }
      var list = KMetalPipelineProgramList()
      _ = list.append(renderOnly)
      _ = list.append(computeProgram)
      XCTAssertNil(
        pipelines.create(
          context: context, programs: &programs, kind: .render, state: 1, list: list))
      XCTAssertFalse(programs.inUse(renderOnly), "the first program stayed held after the refusal")
      XCTAssertFalse(programs.inUse(computeProgram))
      _ = good
    }
  }
}

/// Pipeline admission sits on material creation and replacement paths; it
/// may not scan unrelated live pipelines.
final class KMetalPipelineScaleBenchmarkTests: XCTestCase {
  func testPipelineLifecycleCostDoesNotGrowWithHistory() {
    withPipelines(capacity: 4096) { pipelines, programs, buffers, space, context, adapter in
      guard
        let program = pipelineProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter)
      else { return XCTFail() }
      var list = KMetalPipelineProgramList()
      _ = list.append(program)
      var live: [KMetalPipeline] = []
      for _ in 0..<4095 {
        guard
          let pipeline = pipelines.create(
            context: context, programs: &programs, kind: .compute, state: 1, list: list)
        else { return XCTFail() }
        live.append(pipeline)
      }
      flat("kmetal pipeline close+create+resolve", iterations: 24_000, batch: 3000) { iteration in
        let victim = iteration % live.count
        guard
          pipelines.close(live[victim], programs: &programs, translationDrained: { true })
            == .released,
          let pipeline = pipelines.create(
            context: context, programs: &programs, kind: .compute, state: 1, list: list),
          pipelines.resolve(pipeline, context: context) != nil
        else { return false }
        live[victim] = pipeline
        return true
      }
    }
  }
}
