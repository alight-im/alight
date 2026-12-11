import TarwinArchAarch64
import TarwinArchRv64
import TarwinArchX64
import TarwinMM
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

private func memoryFault(
  address: UInt64 = 0x6000,
  access: PageFaultAccess = .write,
  origin: PageFaultOrigin = .user,
  cause: PageFaultCause = .permission,
  shadowStackAccess: Bool = false,
  copyFixup: UInt64 = 0,
  protectionKeyDenied: Bool = false
) -> LifecycleMemoryFaultTranslation.Fault? {
  LifecycleMemoryFaultTranslation.Fault(
    pageFault: PageFault(address: address, access: access, origin: origin, cause: cause),
    shadowStackAccess: shadowStackAccess,
    copyFixup: copyFixup,
    protectionKeyDenied: protectionKeyDenied)
}

final class LifecycleMemoryFaultTranslationTests: XCTestCase {
  func testArchitectureFaultsConvertToOneMemoryOwnerInput() throws {
    let arm = try XCTUnwrap(
      LifecycleMemoryFaultTranslation.Fault(
        ArmMemoryFault(
          address: 0x6100, access: .write, origin: .user, cause: .permission,
          guardedControlStack: true)))
    XCTAssertEqual(
      arm.pageFault,
      PageFault(address: 0x6100, access: .write, origin: .user, cause: .permission))
    XCTAssertTrue(arm.shadowStackAccess)

    let x64 = try XCTUnwrap(
      LifecycleMemoryFaultTranslation.Fault(
        X64MemoryFault(
          address: 0x6200, access: .read, origin: .kernelUserCopy,
          cause: .permission, protectionKey: true, copyFixup: 0xffff_8000_1234)))
    XCTAssertEqual(
      x64.pageFault,
      PageFault(
        address: 0x6200, access: .read, origin: .kernelUserCopy,
        cause: .permission))
    XCTAssertEqual(x64.copyFixup, 0xffff_8000_1234)
    XCTAssertTrue(x64.protectionKeyDenied)

    let rv64 = try XCTUnwrap(
      LifecycleMemoryFaultTranslation.Fault(
        RvMemoryFault(
          address: 0x6300, access: .execute, origin: .user,
          cause: .translation)))
    XCTAssertEqual(
      rv64.pageFault,
      PageFault(address: 0x6300, access: .execute, origin: .user, cause: .translation))
    XCTAssertFalse(rv64.shadowStackAccess)
  }

  func testContradictoryCopyAndShadowEvidenceIsRefusedBeforeMemoryOwner() {
    XCTAssertNil(memoryFault(origin: .kernelUserCopy, copyFixup: 0))
    XCTAssertNil(memoryFault(origin: .user, copyFixup: 0xffff_8000_1234))
    XCTAssertNil(memoryFault(access: .execute, shadowStackAccess: true))
    XCTAssertNil(memoryFault(cause: .translation, protectionKeyDenied: true))
    XCTAssertNil(memoryFault(access: .execute, protectionKeyDenied: true))
    XCTAssertNil(
      memoryFault(
        access: .execute, origin: .kernelUserCopy, copyFixup: 0xffff_8000_1234))
    XCTAssertNotNil(memoryFault(origin: .kernelUserCopy, copyFixup: 0xffff_8000_1234))
  }

  func testShadowStackMemoryExceptionOverridesMemoryAccessKind() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let fault = try XCTUnwrap(memoryFault(shadowStackAccess: true))
      let outcome = PageFaultOutcome.exception(
        PageFaultException(kind: .permission, address: 0x6000))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: outcome, fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .synchronousFault(.shadowStack))
    }
  }

  func testGuardOutcomeKeepsExactUserStackMeaningWhenNotShadowStack() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let stackBase = projectionThread().userStackBase
      let fault = try XCTUnwrap(memoryFault(address: stackBase - 8, cause: .translation))
      let ownGuard = PageFaultOutcome.exception(
        PageFaultException(
          kind: .guardBelow, address: stackBase - 8, guardedMappingBase: stackBase))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: ownGuard, fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .synchronousFault(.stackOverflowGuard))

      let foreignGuard = PageFaultOutcome.exception(
        PageFaultException(
          kind: .guardAbove, address: stackBase - 8,
          guardedMappingBase: stackBase + 4096))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: foreignGuard, fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .synchronousFault(.unmappedPage))
    }
  }

  func testBackingFailureRemainsTerminalMemoryEvidence() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let fault = try XCTUnwrap(memoryFault())
      let outcome = PageFaultOutcome.exception(
        PageFaultException(kind: .backingFailure, address: 0x6000))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: outcome, fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .backingFailure)
    }
  }

  func testCopyFaultResumesAtTheArchitectureFixup() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let fault = try XCTUnwrap(
        memoryFault(
          access: .read, origin: .kernelUserCopy, cause: .translation,
          copyFixup: 0xffff_8000_1234))
      let exception = PageFaultException(kind: .pageNotMapped, address: 0x6000)
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: .copyFault(exception), fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .copyFault(resumePC: 0xffff_8000_1234, exception: exception))
    }
  }

  func testContradictoryOutcomeEvidenceFailsClosed() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let userFault = try XCTUnwrap(memoryFault())
      let wrongAddress = PageFaultOutcome.exception(
        PageFaultException(kind: .permission, address: 0x6008))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: wrongAddress, fault: userFault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .invalidMachineEvidence)

      let copyOrigin = try XCTUnwrap(
        memoryFault(origin: .kernelUserCopy, copyFixup: 0xffff_8000_1234))
      let userOnlyException = PageFaultOutcome.exception(
        PageFaultException(kind: .permission, address: 0x6000))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: userOnlyException, fault: copyOrigin,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .invalidMachineEvidence)

      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: .kernelPanic(.kernelAddress), fault: userFault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .invalidMachineEvidence)

      let kernelFault = try XCTUnwrap(memoryFault(origin: .kernel))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: .waitForMemory, fault: kernelFault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .invalidMachineEvidence)

      let tagFault = try XCTUnwrap(memoryFault(cause: .tagCheck))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: userOnlyException, fault: tagFault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .invalidMachineEvidence)
    }
  }

  func testProtectionKeyTerminalOutcomeBypassesDemandPagingExactlyOnce() throws {
    let user = try XCTUnwrap(memoryFault(protectionKeyDenied: true))
    XCTAssertEqual(
      user.terminalOutcomeIfProtectionKeyDenied(),
      .exception(PageFaultException(kind: .permission, address: 0x6000)))

    let copy = try XCTUnwrap(
      memoryFault(
        origin: .kernelUserCopy, copyFixup: 0xffff_8000_1234,
        protectionKeyDenied: true))
    XCTAssertEqual(
      copy.terminalOutcomeIfProtectionKeyDenied(),
      .copyFault(PageFaultException(kind: .permission, address: 0x6000)))

    let kernel = try XCTUnwrap(memoryFault(origin: .kernel, protectionKeyDenied: true))
    XCTAssertNil(kernel.terminalOutcomeIfProtectionKeyDenied())
    let ordinary = try XCTUnwrap(memoryFault())
    XCTAssertNil(ordinary.terminalOutcomeIfProtectionKeyDenied())
  }

  func testProtectionKeyDenialIsPermissionAndNeverDemandPageWork() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let fault = try XCTUnwrap(memoryFault(protectionKeyDenied: true))
      let permission = PageFaultOutcome.exception(
        PageFaultException(kind: .permission, address: 0x6000))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: permission, fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .synchronousFault(.permission))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: .waitForMemory, fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .invalidMachineEvidence)
    }
  }

  func testNonExceptionMemoryOutcomesPassThroughUnchanged() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let fault = try XCTUnwrap(memoryFault())
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: .waitForMemory, fault: fault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .waitForMemory)
      let kernelFault = try XCTUnwrap(memoryFault(origin: .kernel))
      XCTAssertEqual(
        LifecycleMemoryFaultOutcomeProjection.project(
          outcome: .kernelPanic(.kernelAddress), fault: kernelFault,
          faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .kernelPanic(.kernelAddress))
    }
  }
}
