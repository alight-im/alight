import TarwinKMetal
import XCTest

private let shaderDebugRead = KMetalBufferAccess.deviceRead
private let shaderDebugExecute = KMetalBufferAccess.deviceExecute

private final class ShaderDebugHarness: KMetalShaderDebugDevice {
  var attached: [KMetalProgramDescription] = []
  var detaches = 0
  var failAttach = false
  var failDetach = false
  var failBreakpoint = false
  var breakpointOffsets: [UInt64] = []
  var words: [UInt64: UInt64] = [:]

  func attachShaderDebugger(program: KMetalProgramDescription) -> Bool {
    if failAttach { return false }
    attached.append(program)
    return true
  }

  func detachShaderDebugger(program: KMetalProgramDescription) -> Bool {
    detaches += 1
    if failDetach { return false }
    attached.removeAll { $0 == program }
    breakpointOffsets = []
    return true
  }

  func setShaderBreakpoint(
    program: KMetalProgramDescription, offset: UInt64, enabled: Bool
  ) -> Bool {
    if failBreakpoint { return false }
    if enabled {
      if !breakpointOffsets.contains(offset) { breakpointOffsets.append(offset) }
    } else {
      breakpointOffsets.removeAll { $0 == offset }
    }
    return true
  }

  func readShaderDebugWord(program: KMetalProgramDescription, index: UInt64) -> UInt64? {
    guard attached.contains(program) else { return nil }
    return words[index]
  }
}

private func shaderDebugEvidence(
  bytes: UInt64 = 0x1000, debugInformation: Bool = true,
  digest: KMetalProgramDigest = KMetalProgramDigest(1, 2, 3, 4)
) -> KMetalProgramEvidence {
  KMetalProgramEvidence(
    form: .verifiedBinary, verifier: 17, family: 9, revision: 3, engine: 4,
    digest: digest, bytes: bytes, debugInformation: debugInformation)
}

private func withShaderDebug(
  sessionCapacity: Int = 8,
  programCapacity: Int = 16,
  facts: KMetalShaderDebugFacts? = KMetalShaderDebugFacts(
    adapter: 31, stateWords: 16, breakpointsPerProgram: 4, instructionAlignment: 4),
  _ body: (
    inout KMetalShaderDebugTable<ShaderDebugHarness>, inout KMetalProgramTable,
    inout KMetalBufferTable, inout KMetalAddressAllocator, inout KMetalContext,
    KMetalProgramAdapter
  ) -> Void
) {
  guard let facts else { return XCTFail("debug facts refused") }
  var sessionSlots = [KMetalShaderDebugSessionSlot](
    repeating: KMetalShaderDebugSessionSlot(), count: sessionCapacity)
  var breakpointSlots = [KMetalShaderBreakpointSlot](
    repeating: KMetalShaderBreakpointSlot(),
    count: sessionCapacity * facts.breakpointsPerProgram)
  var programSlots = [KMetalProgramSlot](repeating: KMetalProgramSlot(), count: programCapacity)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: programCapacity)
  var addressSlots = [KMetalAddressSlot](
    repeating: KMetalAddressSlot(), count: programCapacity * 2)
  let programSessionStorage = UnsafeMutableBufferPointer<Int32>.allocate(
    capacity: programCapacity)
  programSessionStorage.initialize(repeating: -1)
  defer {
    programSessionStorage.deinitialize()
    programSessionStorage.deallocate()
  }

  sessionSlots.withUnsafeMutableBufferPointer { sessionSlots in
    breakpointSlots.withUnsafeMutableBufferPointer { breakpointSlots in
      programSlots.withUnsafeMutableBufferPointer { programSlots in
        bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
          addressSlots.withUnsafeMutableBufferPointer { addressSlots in
            let harness = ShaderDebugHarness()
            guard
              var debug = KMetalShaderDebugTable(
                facts: facts, sessions: sessionSlots, breakpoints: breakpointSlots,
                programSessions: programSessionStorage, device: harness),
              var programs = KMetalProgramTable(slots: programSlots),
              var buffers = KMetalBufferTable(slots: bufferSlots),
              var space = KMetalAddressAllocator(
                base: 0x6000_0000_0000, bytes: UInt64(programCapacity) * 0x2000,
                granuleBytes: 0x1000, slots: addressSlots),
              var context = KMetalContext(
                process: 5, adapter: 31, id: 44, epoch: 7,
                operations: KMetalOperation.compute),
              let adapter = KMetalProgramAdapter(
                adapter: 31, family: 9, revision: 3, engines: 4)
            else { return XCTFail("shader-debug fixture refused") }
            body(&debug, &programs, &buffers, &space, &context, adapter)
          }
        }
      }
    }
  }
}

private func debugProgram(
  _ programs: inout KMetalProgramTable, _ buffers: inout KMetalBufferTable,
  space: inout KMetalAddressAllocator, context: borrowing KMetalContext,
  adapter: KMetalProgramAdapter, binding: UInt64 = 71,
  debugInformation: Bool = true,
  digest: KMetalProgramDigest = KMetalProgramDigest(1, 2, 3, 4)
) -> KMetalProgram? {
  guard
    let binary = buffers.create(
      context: context, space: &space, binding: binding, bytes: 0x1000,
      access: shaderDebugRead | shaderDebugExecute)
  else { return nil }
  return programs.create(
    context: context, buffers: &buffers, buffer: binary, offset: 0,
    adapter: adapter,
    evidence: shaderDebugEvidence(debugInformation: debugInformation, digest: digest),
    operation: KMetalOperation.compute)
}

/// Shader debugging is program-scoped, entitlement-checked at every use and
/// never an arbitrary GPU-memory readback path (Tarwin.md section 22.10 rule 4).
final class KMetalShaderDebugTests: XCTestCase {
  func testSessionAdmissionRequiresDebugInformationAndCurrentInspectionAuthority() {
    withShaderDebug { debug, programs, buffers, space, context, adapter in
      guard
        let program = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter),
        let undebuggable = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          binding: 72, debugInformation: false,
          digest: KMetalProgramDigest(5, 6, 7, 8))
      else { return XCTFail("program fixture refused") }

      XCTAssertNil(debug.open(
        program: program, context: context, programs: &programs,
        inspector: 91, inspectionAuthority: false))
      XCTAssertNil(debug.open(
        program: program, context: context, programs: &programs,
        inspector: 0, inspectionAuthority: true))
      XCTAssertNil(debug.open(
        program: undebuggable, context: context, programs: &programs,
        inspector: 91, inspectionAuthority: true))
      guard let session = debug.open(
        program: program, context: context, programs: &programs,
        inspector: 91, inspectionAuthority: true)
      else { return XCTFail("entitled debuggable program refused") }
      XCTAssertEqual(debug.count, 1)
      XCTAssertNil(debug.open(
        program: program, context: context, programs: &programs,
        inspector: 92, inspectionAuthority: true),
        "a second session attached to one program generation")
      XCTAssertEqual(debug.program(of: session)?.digest, KMetalProgramDigest(1, 2, 3, 4))
    }
  }

  func testScarceHardwareSessionsAreNotRestrictedToLowProgramSlots() {
    withShaderDebug(sessionCapacity: 1, programCapacity: 4) {
      debug, programs, buffers, space, context, adapter in
      for index in 0..<2 {
        guard
          debugProgram(
            &programs, &buffers, space: &space, context: context, adapter: adapter,
            binding: UInt64(80 + index),
            digest: KMetalProgramDigest(UInt64(20 + index), 2, 3, 4)) != nil
        else { return XCTFail("program fixture refused") }
      }
      guard
        let program = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          binding: 82, digest: KMetalProgramDigest(22, 2, 3, 4))
      else { return XCTFail("high-index program fixture refused") }
      guard let session = debug.open(
        program: program, context: context, programs: &programs,
        inspector: 91, inspectionAuthority: true)
      else { return XCTFail("a free hardware session refused a higher program slot") }
      XCTAssertTrue(debug.close(session, programs: &programs))
    }
  }

  func testEveryDebugOperationRechecksTheLiveContextInspectorAndAuthority() {
    withShaderDebug { debug, programs, buffers, space, context, adapter in
      guard
        let program = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter),
        let session = debug.open(
          program: program, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true)
      else { return XCTFail("session refused") }
      debug.withDevice { $0.words[3] = 0xabcd }
      XCTAssertEqual(debug.readState(
        session, index: 3, context: context, inspector: 91, inspectionAuthority: true), 0xabcd)
      XCTAssertNil(debug.readState(
        session, index: 16, context: context, inspector: 91, inspectionAuthority: true))
      XCTAssertNil(debug.readState(
        session, index: 3, context: context, inspector: 92, inspectionAuthority: true))
      XCTAssertNil(debug.readState(
        session, index: 3, context: context, inspector: 91, inspectionAuthority: false))
      guard
        var other = KMetalContext(
          process: 6, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.compute)
      else { return XCTFail() }
      XCTAssertNil(debug.readState(
        session, index: 3, context: other, inspector: 91, inspectionAuthority: true))
      context.indicate(.reset)
      XCTAssertNil(debug.readState(
        session, index: 3, context: context, inspector: 91, inspectionAuthority: true),
        "a stale context epoch continued debugging")
    }
  }

  func testBreakpointsAreExactInstructionOffsetsInsideTheFrozenProgram() {
    withShaderDebug { debug, programs, buffers, space, context, adapter in
      guard
        let program = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter),
        let session = debug.open(
          program: program, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true)
      else { return XCTFail("session refused") }

      for offset: UInt64 in [0, 4, 8, 12] {
        XCTAssertTrue(debug.setBreakpoint(
          session, offset: offset, context: context, inspector: 91,
          inspectionAuthority: true))
        XCTAssertTrue(debug.hasBreakpoint(session, offset: offset))
      }
      XCTAssertFalse(debug.setBreakpoint(
        session, offset: 16, context: context, inspector: 91, inspectionAuthority: true),
        "a fifth breakpoint exceeded the trusted hardware slots")
      XCTAssertFalse(debug.setBreakpoint(
        session, offset: 2, context: context, inspector: 91, inspectionAuthority: true),
        "a misaligned byte offset became an instruction boundary")
      XCTAssertFalse(debug.setBreakpoint(
        session, offset: 0x1000, context: context, inspector: 91, inspectionAuthority: true),
        "a breakpoint escaped the frozen program bytes")
      XCTAssertFalse(debug.setBreakpoint(
        session, offset: 4, context: context, inspector: 91, inspectionAuthority: true),
        "a duplicate consumed a second hardware breakpoint")
      XCTAssertTrue(debug.clearBreakpoint(
        session, offset: 4, context: context, inspector: 91, inspectionAuthority: true))
      XCTAssertFalse(debug.hasBreakpoint(session, offset: 4))
      XCTAssertFalse(debug.clearBreakpoint(
        session, offset: 4, context: context, inspector: 91, inspectionAuthority: true))
    }
  }

  func testFailedBreakpointRemovalIsNotRewrittenAsRemoval() {
    withShaderDebug { debug, programs, buffers, space, context, adapter in
      guard
        let program = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter),
        let session = debug.open(
          program: program, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true)
      else { return XCTFail("session refused") }
      XCTAssertTrue(debug.setBreakpoint(
        session, offset: 8, context: context, inspector: 91, inspectionAuthority: true))
      debug.withDevice { $0.failBreakpoint = true }
      XCTAssertFalse(debug.clearBreakpoint(
        session, offset: 8, context: context, inspector: 91, inspectionAuthority: true))
      XCTAssertTrue(debug.hasBreakpoint(session, offset: 8),
        "uncertain breakpoint evidence was treated as removal")
      debug.withDevice { $0.failBreakpoint = false }
      XCTAssertTrue(debug.clearBreakpoint(
        session, offset: 8, context: context, inspector: 91, inspectionAuthority: true))
    }
  }

  func testProgramBytesCannotDrainWhileADebugSessionHoldsThem() {
    withShaderDebug { debug, programs, buffers, space, context, adapter in
      guard
        let program = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter),
        let session = debug.open(
          program: program, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true)
      else { return XCTFail("session refused") }

      XCTAssertEqual(
        programs.close(program, buffers: &buffers, translationDrained: { true }), .draining,
        "program memory became reusable while shader debugging named it")
      debug.withDevice { $0.words[1] = 77 }
      XCTAssertEqual(debug.readState(
        session, index: 1, context: context, inspector: 91, inspectionAuthority: true), 77,
        "closing the client's program reference ended the already-open debug session")
      XCTAssertTrue(debug.close(session, programs: &programs))
      XCTAssertEqual(
        programs.close(program, buffers: &buffers, translationDrained: { true }), .released,
        "the debug session's program use did not end with exact detach evidence")
    }
  }

  func testUncertainDetachClosesOperationsButNeverReusesTheSessionSlot() {
    withShaderDebug { debug, programs, buffers, space, context, adapter in
      guard
        let program = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter),
        let session = debug.open(
          program: program, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true)
      else { return XCTFail("session refused") }
      debug.withDevice { $0.failDetach = true }
      XCTAssertFalse(debug.close(session, programs: &programs))
      XCTAssertEqual(debug.count, 1)
      XCTAssertNil(debug.readState(
        session, index: 0, context: context, inspector: 91, inspectionAuthority: true),
        "a session with uncertain debug controls stayed usable")
      XCTAssertNil(debug.open(
        program: program, context: context, programs: &programs,
        inspector: 91, inspectionAuthority: true),
        "uncertain detach freed the program for a replacement debugger")
      debug.withDevice { $0.failDetach = false }
      XCTAssertTrue(debug.close(session, programs: &programs),
        "the exact detach was not retried")
      XCTAssertEqual(debug.count, 0)
      XCTAssertNil(debug.program(of: session))
      guard let reopened = debug.open(
        program: program, context: context, programs: &programs,
        inspector: 91, inspectionAuthority: true)
      else { return XCTFail("positive detach did not release the program's debug session") }
      XCTAssertTrue(debug.close(reopened, programs: &programs))
    }
  }

  func testContextEpochEndDetachesEverySessionAndFailedDetachIsNotReused() {
    withShaderDebug { debug, programs, buffers, space, context, adapter in
      guard
        let firstProgram = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter),
        let secondProgram = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          binding: 72, digest: KMetalProgramDigest(5, 6, 7, 8)),
        let first = debug.open(
          program: firstProgram, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true),
        let second = debug.open(
          program: secondProgram, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true)
      else { return XCTFail("sessions refused") }
      debug.contextEnded(context: context.id, epoch: context.epoch, programs: &programs)
      XCTAssertEqual(debug.count, 0)
      XCTAssertNil(debug.program(of: first))
      XCTAssertNil(debug.program(of: second))

      guard
        let thirdProgram = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          binding: 73, digest: KMetalProgramDigest(9, 10, 11, 12)),
        let third = debug.open(
          program: thirdProgram, context: context, programs: &programs,
          inspector: 91, inspectionAuthority: true)
      else { return XCTFail("replacement session refused") }
      debug.withDevice { $0.failDetach = true }
      debug.contextEnded(context: context.id, epoch: context.epoch, programs: &programs)
      XCTAssertEqual(debug.count, 1)
      XCTAssertNotNil(debug.program(of: third),
        "uncertain teardown evidence was forgotten")
      XCTAssertNil(debug.readState(
        third, index: 0, context: context, inspector: 91, inspectionAuthority: true))
    }
  }
}

/// Shader-debug operations sit on a developer-tool hot path; lookup and
/// lifecycle cost must not grow with retired session history.
final class KMetalShaderDebugScaleBenchmarkTests: XCTestCase {
  func testDebugLifecycleAndBreakpointCostStaysFlat() {
    withShaderDebug(sessionCapacity: 256, programCapacity: 256) {
      debug, programs, buffers, space, context, adapter in
      var programsLive: [KMetalProgram] = []
      for index in 0..<255 {
        guard
          let program = debugProgram(
            &programs, &buffers, space: &space, context: context, adapter: adapter,
            binding: UInt64(1000 + index),
            digest: KMetalProgramDigest(UInt64(index + 1), 2, 3, 4))
        else { return XCTFail("program fill refused") }
        programsLive.append(program)
        guard
          debug.open(
            program: program, context: context, programs: &programs,
            inspector: 91, inspectionAuthority: true) != nil
        else { return XCTFail("session fill refused") }
      }
      guard
        let victim = debugProgram(
          &programs, &buffers, space: &space, context: context, adapter: adapter,
          binding: 2000, digest: KMetalProgramDigest(999, 2, 3, 4))
      else { return XCTFail("victim program refused") }
      debug.withDevice { $0.words[0] = 1 }

      flat("kmetal shader-debug open+breakpoint+read+close", iterations: 12_000, batch: 1500) { iteration in
        guard
          let session = debug.open(
            program: victim, context: context, programs: &programs,
            inspector: 91, inspectionAuthority: true),
          debug.setBreakpoint(
            session, offset: UInt64((iteration & 3) * 4), context: context,
            inspector: 91, inspectionAuthority: true),
          debug.hasBreakpoint(session, offset: UInt64((iteration & 3) * 4)),
          debug.readState(
            session, index: 0, context: context, inspector: 91,
            inspectionAuthority: true) != nil,
          debug.close(session, programs: &programs)
        else { return false }
        return true
      }
      XCTAssertEqual(debug.count, 255)
      XCTAssertEqual(programsLive.count, 255)
    }
  }
}
