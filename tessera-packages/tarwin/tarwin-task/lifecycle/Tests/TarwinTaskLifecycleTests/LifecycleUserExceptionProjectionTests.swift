import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinLoader
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

final class LifecycleUserExceptionProjectionTests: XCTestCase {
  private func syndrome(_ exceptionClass: ArmExceptionClass) -> ArmExceptionSyndrome {
    ArmExceptionSyndrome(rawValue: UInt64(exceptionClass.rawValue) << 26)
  }

  private func memoryAbortSyndrome(
    _ exceptionClass: ArmExceptionClass,
    status: UInt64 = 0x04
  ) -> ArmExceptionSyndrome {
    ArmExceptionSyndrome(rawValue: UInt64(exceptionClass.rawValue) << 26 | status)
  }

  private func noTrap(_: UInt64) -> UInt16? { nil }

  func testMemoryAbortsRemainMemoryOwnerEvidenceOnEveryISA() {
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .instructionAbort, syndrome: memoryAbortSyndrome(.instructionAbortLower),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort, syndrome: memoryAbortSyndrome(.dataAbortLower),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .instructionAbort, vector: .pageFault,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .dataAbort, vector: .pageFault,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .instructionAbort, cause: .instructionPageFault,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .dataAbort, cause: .loadPageFault,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
  }

  func testAarch64MemoryOwnerAbortStatusDomainIsExact() {
    for status in [UInt64(0x04), 0x08, 0x0c, 0x2b] {
      XCTAssertEqual(
        LifecycleUserExceptionProjection.projectAarch64(
          kind: .instructionAbort,
          syndrome: memoryAbortSyndrome(.instructionAbortLower, status: status),
          interruptedPC: 0x1000, trapCodeAt: noTrap),
        .memoryOwnerRequired)
      XCTAssertEqual(
        LifecycleUserExceptionProjection.projectAarch64(
          kind: .dataAbort,
          syndrome: memoryAbortSyndrome(.dataAbortLower, status: status),
          interruptedPC: 0x1000, trapCodeAt: noTrap),
        .memoryOwnerRequired)
    }
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort,
        syndrome: memoryAbortSyndrome(.dataAbortLower, status: 0x11),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    let guardedAbort = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x0c
        | UInt64(1) << 40)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort, syndrome: guardedAbort,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .instructionAbort,
        syndrome: memoryAbortSyndrome(.instructionAbortLower, status: 0x11),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .invalidMachineEvidence)

    for status in [UInt64(0x00), 0x30, 0x35, 0x3f] {
      XCTAssertEqual(
        LifecycleUserExceptionProjection.projectAarch64(
          kind: .dataAbort,
          syndrome: memoryAbortSyndrome(.dataAbortLower, status: status),
          interruptedPC: 0x1000, trapCodeAt: noTrap),
        .invalidMachineEvidence)
    }

    let external = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x04 | (1 << 9))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort, syndrome: external,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
  }

  func testAarch64DataAbortAlignmentFaultProjectsDirectly() {
    let alignment = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x21)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort, syndrome: alignment,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.alignment))

    let invalidAddress = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x21 | (1 << 10))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort, syndrome: invalidAddress,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .invalidMachineEvidence)

    let tableWalk = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x21 | (1 << 7))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort, syndrome: tableWalk,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .invalidMachineEvidence)

    let guardedControlStack = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x21
        | UInt64(1) << 40)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .dataAbort, syndrome: guardedControlStack,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
  }

  func testArchitecturalKindsProjectToExactSection11FaultMeanings() {
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .controlFlow, syndrome: syndrome(.branchTarget),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.forwardEdgeIntegrity))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .controlFlow, syndrome: syndrome(.pointerAuthentication),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.pointerAuthentication))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .shadowStack, syndrome: syndrome(.guardedControlStack),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.shadowStack))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .tagCheck, syndrome: memoryAbortSyndrome(.dataAbortLower, status: 0x11),
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
    let guardedDataAbort = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x0c
        | UInt64(1) << 40)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .shadowStack, syndrome: guardedDataAbort,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)

    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .controlFlow, vector: .controlProtection,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.forwardEdgeIntegrity))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .shadowStack, vector: .controlProtection,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.shadowStack))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .shadowStack, vector: .pageFault,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .memoryOwnerRequired)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .controlFlow, cause: .softwareCheck,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.forwardEdgeIntegrity))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .shadowStack, cause: .softwareCheck,
        interruptedPC: 0x1000, trapCodeAt: noTrap),
      .synchronousFault(.shadowStack))
  }

  func testTrapTableCodeWinsOnlyForTheArchitectureTrapInstructionEvidence() {
    let pc: UInt64 = 0x1_0000_2000
    let table: (UInt64) -> UInt16? = { $0 == pc ? 0x123 : nil }

    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .debug, syndrome: syndrome(.breakpointInstruction64),
        interruptedPC: pc, trapCodeAt: table),
      .synchronousFault(.tirTrap(code: 0x123)))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .debug, cause: .breakpoint,
        interruptedPC: pc, trapCodeAt: table),
      .synchronousFault(.tirTrap(code: 0x123)))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .undefinedInstruction, vector: .invalidOpcode,
        interruptedPC: pc, trapCodeAt: table),
      .synchronousFault(.tirTrap(code: 0x123)))

    // A trap-table hit is exact for the interrupted program counter, never
    // for an adjacent byte or for a different architectural fault at that PC.
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .undefinedInstruction, vector: .invalidOpcode,
        interruptedPC: pc + 1, trapCodeAt: table),
      .synchronousFault(.undefinedInstruction))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .debug, vector: .breakpoint,
        interruptedPC: pc, trapCodeAt: table),
      .synchronousFault(.breakpoint))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .undefinedInstruction, syndrome: syndrome(.systemInstruction64),
        interruptedPC: pc, trapCodeAt: table),
      .synchronousFault(.undefinedInstruction))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .controlFlow, syndrome: syndrome(.branchTarget),
        interruptedPC: pc, trapCodeAt: table),
      .synchronousFault(.forwardEdgeIntegrity))
  }

  func testOrdinaryBreakpointsAndUndefinedInstructionsRemainDistinctWithoutSites() {
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .debug, syndrome: syndrome(.breakpointInstruction64),
        interruptedPC: 0x4000, trapCodeAt: noTrap),
      .synchronousFault(.breakpoint))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .debug, cause: .breakpoint,
        interruptedPC: 0x4000, trapCodeAt: noTrap),
      .synchronousFault(.breakpoint))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .undefinedInstruction, vector: .invalidOpcode,
        interruptedPC: 0x4000, trapCodeAt: noTrap),
      .synchronousFault(.undefinedInstruction))
  }

  func testMalformedOrUnsupportedMachineEvidenceFailsClosed() {
    let zeroTable: (UInt64) -> UInt16? = { _ in 0 }
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .undefinedInstruction, vector: .invalidOpcode,
        interruptedPC: 0x5000, trapCodeAt: zeroTable),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .controlFlow, syndrome: syndrome(.dataAbortLower),
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .controlFlow,
        syndrome: ArmExceptionSyndrome(
          rawValue: (UInt64(ArmExceptionClass.branchTarget.rawValue) << 26) | (UInt64(1) << 63)),
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .debug, syndrome: syndrome(.breakpointLower),
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .tagCheck, syndrome: memoryAbortSyndrome(.dataAbortLower, status: 0x0c),
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .shadowStack, syndrome: memoryAbortSyndrome(.dataAbortLower, status: 0x0c),
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    let mixedTagAndGuard = ArmExceptionSyndrome(
      rawValue: UInt64(ArmExceptionClass.dataAbortLower.rawValue) << 26 | 0x11
        | UInt64(1) << 40)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .shadowStack, syndrome: mixedTagAndGuard,
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .debug, vector: .debug,
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .undefinedInstruction, vector: .pageFault,
        interruptedPC: 0x5000, trapCodeAt: { _ in 7 }),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .undefinedInstruction, cause: .breakpoint,
        interruptedPC: 0x5000, trapCodeAt: { _ in 7 }),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .floatingPointAccess, vector: .deviceNotAvailable,
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .memoryAccess, cause: .loadAccessFault,
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .unknown, cause: .hardwareError,
        interruptedPC: 0x5000, trapCodeAt: noTrap),
      .invalidMachineEvidence)
  }

  func testLoaderTableCompositionSpellingUsesTheRegisteredProcessTable() {
    let record = UnsafeMutableBufferPointer<ProcessImageRecord>.allocate(capacity: 1)
    record.initialize(repeating: ProcessImageRecord())
    defer { record.deallocate() }
    let images = ProcessImageTables(records: record)

    // An empty registered-image table is absence evidence, not a trap hit.
    // This exercises the production borrowing spelling consumed by trap
    // composition; loader package tests cover populated table lookup itself.
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectX64(
        kind: .undefinedInstruction, vector: .invalidOpcode,
        interruptedPC: 0x6000, images: images),
      .synchronousFault(.undefinedInstruction))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectRv64(
        kind: .debug, cause: .breakpoint,
        interruptedPC: 0x6000, images: images),
      .synchronousFault(.breakpoint))
    XCTAssertEqual(
      LifecycleUserExceptionProjection.projectAarch64(
        kind: .controlFlow, syndrome: syndrome(.branchTarget),
        interruptedPC: 0x6000, images: images),
      .synchronousFault(.forwardEdgeIntegrity))
  }

  func testProjectionAndTrapLookupStayBoundedAtScale() {
    let sitePC: UInt64 = 0x1_0000_0000
    let table: (UInt64) -> UInt16? = { pc in
      pc == sitePC ? 0x321 : nil
    }
    var traps = 0
    var forwards = 0
    var memory = 0
    measureKernelOperations {
      for iteration in 0..<4_096 {
        let pc = sitePC + UInt64(iteration & 1)
        switch LifecycleUserExceptionProjection.projectX64(
          kind: .undefinedInstruction, vector: .invalidOpcode,
          interruptedPC: pc, trapCodeAt: table)
        {
        case .synchronousFault(.tirTrap(code: 0x321)): traps += 1
        case .synchronousFault(.undefinedInstruction): break
        default: XCTFail("x64 trap projection drifted at scale")
        }
        switch LifecycleUserExceptionProjection.projectAarch64(
          kind: .controlFlow, syndrome: syndrome(.branchTarget),
          interruptedPC: pc, trapCodeAt: table)
        {
        case .synchronousFault(.forwardEdgeIntegrity): forwards += 1
        default: XCTFail("aarch64 control-flow projection drifted at scale")
        }
        switch LifecycleUserExceptionProjection.projectRv64(
          kind: .dataAbort, cause: .loadPageFault,
          interruptedPC: pc, trapCodeAt: table)
        {
        case .memoryOwnerRequired: memory += 1
        default: XCTFail("rv64 memory-owner boundary drifted at scale")
        }
      }
    }
    XCTAssertEqual(traps, 20_480)
    XCTAssertEqual(forwards, 40_960)
    XCTAssertEqual(memory, 40_960)
  }
}
