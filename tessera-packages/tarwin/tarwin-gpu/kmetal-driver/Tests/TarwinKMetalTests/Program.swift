import TarwinKMetal
import XCTest

private let programRead = KMetalBufferAccess.deviceRead
private let programWrite = KMetalBufferAccess.deviceWrite
private let programExecute = KMetalBufferAccess.deviceExecute

private func programEvidence(
  form: KMetalProgramForm = .verifiedBinary, verifier: UInt64 = 17,
  family: UInt16 = 9, revision: UInt32 = 3, engine: UInt64 = 4,
  digest: KMetalProgramDigest = KMetalProgramDigest(1, 2, 3, 4), bytes: UInt64 = 0x1800,
  debugInformation: Bool = false
) -> KMetalProgramEvidence {
  KMetalProgramEvidence(
    form: form, verifier: verifier, family: family, revision: revision, engine: engine,
    digest: digest, bytes: bytes, debugInformation: debugInformation)
}

private func withPrograms(
  capacity: Int = 16, operations: UInt64 = KMetalOperation.compute,
  _ body: (
    inout KMetalProgramTable, inout KMetalBufferTable, inout KMetalAddressAllocator,
    inout KMetalContext, KMetalProgramAdapter
  ) -> Void
) {
  var programSlots = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: capacity)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 8)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 12)
  programSlots.withUnsafeMutableBufferPointer { programSlots in
    bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
      addressSlots.withUnsafeMutableBufferPointer { addressSlots in
        guard
          var programs = KMetalProgramTable(slots: programSlots),
          var buffers = KMetalBufferTable(slots: bufferSlots),
          var space = KMetalAddressAllocator(
            base: 0x4000_0000_0000, bytes: 1 << 24, granuleBytes: 0x1000, slots: addressSlots),
          var context = KMetalContext(
            process: 5, adapter: 31, id: 44, epoch: 7, operations: operations),
          let adapter = KMetalProgramAdapter(adapter: 31, family: 9, revision: 3, engines: 0b1100)
        else { return XCTFail("setup refused") }
        body(&programs, &buffers, &space, &context, adapter)
      }
    }
  }
}

private func executableBuffer(
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, access: UInt64? = nil, bytes: UInt64 = 0x2000
) -> KMetalBuffer? {
  buffers.create(
    context: context, space: &space, binding: 71, bytes: bytes,
    access: access ?? (programRead | programExecute))
}

/// Verified device-program admission and drain-gated destruction (Tarwin.md
/// sections 22.5, 22.6, 22.7 and 22.11).
final class KMetalProgramTests: XCTestCase {
  func testAVerifiedBinaryAdmitsOnlyAsTheExactExecutableExtentAndIdentity() {
    withPrograms { programs, buffers, space, context, adapter in
      guard
        let binary = executableBuffer(&buffers, space: &space, context: context),
        let buffer = buffers.resolve(binary, context: context),
        let program = programs.create(
          context: context, buffers: &buffers, buffer: binary, offset: 0x800,
          adapter: adapter, evidence: programEvidence(debugInformation: true),
          operation: KMetalOperation.compute),
        let resolved = programs.resolve(program, context: context)
      else { return XCTFail("valid program refused") }

      XCTAssertEqual(resolved.binding, 71)
      XCTAssertEqual(resolved.address, buffer.address + 0x800)
      XCTAssertEqual(resolved.offset, 0x800)
      XCTAssertEqual(resolved.bytes, 0x1800)
      XCTAssertEqual(resolved.operation, KMetalOperation.compute)
      XCTAssertEqual(resolved.engine, 4)
      XCTAssertEqual(resolved.digest, KMetalProgramDigest(1, 2, 3, 4))
      XCTAssertTrue(resolved.debugInformation)
      XCTAssertEqual(programs.count, 1)
    }
  }

  func testUnverifiedFormsAndMismatchedEvidenceAreRefusedWithoutASlot() {
    withPrograms { programs, buffers, space, context, adapter in
      guard let binary = executableBuffer(&buffers, space: &space, context: context)
      else { return XCTFail() }
      func admitted(_ evidence: KMetalProgramEvidence, operation: UInt64 = KMetalOperation.compute)
        -> Bool
      {
        programs.create(
          context: context, buffers: &buffers, buffer: binary, offset: 0,
          adapter: adapter, evidence: evidence, operation: operation) != nil
      }

      XCTAssertFalse(admitted(programEvidence(form: .sourceText)))
      XCTAssertFalse(admitted(programEvidence(form: .intermediate)))
      XCTAssertFalse(admitted(programEvidence(form: .unverifiedMachineCode)))
      XCTAssertFalse(admitted(programEvidence(verifier: 0)))
      XCTAssertFalse(admitted(programEvidence(family: 8)))
      XCTAssertFalse(admitted(programEvidence(revision: 4)))
      XCTAssertFalse(admitted(programEvidence(engine: 0)))
      XCTAssertFalse(admitted(programEvidence(engine: 2)))
      XCTAssertFalse(admitted(programEvidence(engine: 0b1100)))
      XCTAssertFalse(admitted(programEvidence(digest: KMetalProgramDigest(0, 0, 0, 0))))
      XCTAssertFalse(admitted(programEvidence(bytes: 0)))
      XCTAssertFalse(admitted(programEvidence(bytes: 0x2001)))
      XCTAssertFalse(admitted(programEvidence(), operation: KMetalOperation.render))
      XCTAssertFalse(
        admitted(programEvidence(), operation: KMetalOperation.render | KMetalOperation.compute))
      XCTAssertEqual(programs.count, 0)
    }
  }

  func testAProgramNeedsExecutableMemoryOfItsOwnLiveContext() {
    withPrograms { programs, buffers, space, context, adapter in
      guard
        let executable = executableBuffer(&buffers, space: &space, context: context),
        let data = executableBuffer(
          &buffers, space: &space, context: context, access: programRead | programWrite),
        let stranger = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.compute),
        let foreign = executableBuffer(&buffers, space: &space, context: stranger)
      else { return XCTFail() }
      func create(
        _ buffer: KMetalBuffer, offset: UInt64 = 0, adapter candidate: KMetalProgramAdapter? = nil
      ) -> KMetalProgram? {
        programs.create(
          context: context, buffers: &buffers, buffer: buffer, offset: offset,
          adapter: candidate ?? adapter, evidence: programEvidence(),
          operation: KMetalOperation.compute)
      }

      XCTAssertNil(create(data))
      XCTAssertNil(create(foreign))
      XCTAssertNil(create(executable, offset: 0x801))
      guard let otherAdapter = KMetalProgramAdapter(adapter: 32, family: 9, revision: 3, engines: 4)
      else { return XCTFail() }
      XCTAssertNil(create(executable, adapter: otherAdapter))
      XCTAssertEqual(programs.count, 0)

      guard let program = create(executable) else { return XCTFail("valid program refused") }
      XCTAssertNil(programs.resolve(program, context: stranger))
      guard
        let successor = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 8, operations: KMetalOperation.compute)
      else { return XCTFail() }
      XCTAssertNil(programs.resolve(program, context: successor))
      context.indicate(.reset)
      XCTAssertNil(programs.resolve(program, context: context))
      XCTAssertFalse(programs.beginUse(program, context: context))
    }
  }

  func testClosingAProgramNamesNothingBeforeItsUsesAndTranslationsDrain() {
    withPrograms { programs, buffers, space, context, adapter in
      guard
        let binary = executableBuffer(&buffers, space: &space, context: context),
        let program = programs.create(
          context: context, buffers: &buffers, buffer: binary, offset: 0,
          adapter: adapter, evidence: programEvidence(), operation: KMetalOperation.compute)
      else { return XCTFail() }
      XCTAssertTrue(programs.beginUse(program, context: context))
      XCTAssertTrue(programs.beginUse(program, context: context))

      var asked = 0
      var drained = false
      func close() -> KMetalProgramRelease {
        programs.close(program, buffers: &buffers, translationDrained: { asked += 1; return drained })
      }

      XCTAssertEqual(close(), .draining)
      XCTAssertEqual(asked, 0)
      XCTAssertNil(programs.resolve(program, context: context))
      XCTAssertFalse(programs.beginUse(program, context: context))
      XCTAssertEqual(programs.count, 1)

      programs.endUse(program)
      XCTAssertEqual(close(), .draining)
      programs.endUse(program)
      XCTAssertFalse(programs.inUse(program))
      XCTAssertEqual(close(), .draining)
      XCTAssertEqual(asked, 1)
      drained = true
      XCTAssertEqual(close(), .released)
      XCTAssertEqual(programs.count, 0)
      XCTAssertEqual(close(), .refused)

      guard
        let replacement = programs.create(
          context: context, buffers: &buffers, buffer: binary, offset: 0,
          adapter: adapter, evidence: programEvidence(), operation: KMetalOperation.compute)
      else { return XCTFail() }
      XCTAssertNotEqual(replacement, program)
      XCTAssertNil(programs.resolve(program, context: context))
      XCTAssertNotNil(programs.resolve(replacement, context: context))
    }
  }

  func testABinaryBufferCannotReleaseItsMemoryWhileAProgramAdmissionHoldsIt() {
    withPrograms { programs, buffers, space, context, adapter in
      guard
        let binary = executableBuffer(&buffers, space: &space, context: context),
        let program = programs.create(
          context: context, buffers: &buffers, buffer: binary, offset: 0,
          adapter: adapter, evidence: programEvidence(), operation: KMetalOperation.compute)
      else { return XCTFail() }

      XCTAssertEqual(
        buffers.close(binary, space: &space, drained: { true }, invalidated: { true }),
        .draining,
        "binary memory was released while a program admission named it")
      XCTAssertEqual(
        programs.close(program, buffers: &buffers, translationDrained: { true }), .released)
      XCTAssertEqual(
        buffers.close(binary, space: &space, drained: { true }, invalidated: { true }),
        .released,
        "the admission's use was not ended when the program was released")
    }
  }

  func testRenderProgramsRequireTheRenderClass() {
    withPrograms(operations: KMetalOperation.render | KMetalOperation.compute) {
      programs, buffers, space, context, adapter in
      guard
        let binary = executableBuffer(&buffers, space: &space, context: context),
        let program = programs.create(
          context: context, buffers: &buffers, buffer: binary, offset: 0,
          adapter: adapter, evidence: programEvidence(engine: 8), operation: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertEqual(programs.resolve(program, context: context)?.operation, KMetalOperation.render)
    }
  }
}

/// Program admission sits on pipeline creation and replacement paths; it may
/// not scan unrelated live programs.
final class KMetalProgramScaleBenchmarkTests: XCTestCase {
  func testProgramLifecycleCostDoesNotGrowWithHistory() {
    withPrograms(capacity: 4096) { programs, buffers, space, context, adapter in
      guard let binary = executableBuffer(&buffers, space: &space, context: context)
      else { return XCTFail() }
      var live: [KMetalProgram] = []
      for _ in 0..<4095 {
        guard
          let program = programs.create(
            context: context, buffers: &buffers, buffer: binary, offset: 0,
            adapter: adapter, evidence: programEvidence(), operation: KMetalOperation.compute)
        else { return XCTFail() }
        live.append(program)
      }
      flat("kmetal program close+create+resolve", iterations: 24_000, batch: 3000) { iteration in
        let victim = iteration % live.count
        guard
          programs.close(live[victim], buffers: &buffers, translationDrained: { true }) == .released,
          let program = programs.create(
            context: context, buffers: &buffers, buffer: binary, offset: 0,
            adapter: adapter, evidence: programEvidence(), operation: KMetalOperation.compute),
          programs.resolve(program, context: context) != nil
        else { return false }
        live[victim] = program
        return true
      }
    }
  }
}
