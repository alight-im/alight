import TarwinMM
import TarwinTaskCore
import XCTest

@testable import TarwinTaskLifecycle

final class LifecyclePageFaultExceptionProjectionTests: XCTestCase {
  func testGuardFaultIsStackOverflowOnlyForTheFaultingThreadsOwnStack() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let stackBase = projectionThread().userStackBase
      let ownGuard = PageFaultException(
        kind: .guardBelow, address: stackBase - 8, guardedMappingBase: stackBase)
      XCTAssertEqual(
        LifecyclePageFaultExceptionProjection.project(
          ownGuard, faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .synchronousFault(.stackOverflowGuard))

      let foreignGuard = PageFaultException(
        kind: .guardAbove, address: stackBase - 8, guardedMappingBase: stackBase + 4096)
      XCTAssertEqual(
        LifecyclePageFaultExceptionProjection.project(
          foreignGuard, faulting: lifecycle.mainThread, lifecycle: lifecycle),
        .synchronousFault(.unmappedPage))

      let stale = try XCTUnwrap(ThreadExecutionToken(
        id: lifecycle.mainThread.id, generation: lifecycle.mainThread.generation + 1))
      XCTAssertEqual(
        LifecyclePageFaultExceptionProjection.project(
          ownGuard, faulting: stale, lifecycle: lifecycle),
        .invalidToken)
    }
  }

  func testGuardProjectionCostStaysFixedAcrossRepeatedFaults() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let stackBase = projectionThread().userStackBase
      var overflow = 0
      var unmapped = 0
      for iteration in 0..<4_096 {
        let ownStack = (iteration & 1) == 0
        let exception = PageFaultException(
          kind: (iteration & 2) == 0 ? .guardBelow : .guardAbove,
          address: stackBase - 8,
          guardedMappingBase: ownStack ? stackBase : stackBase + 4096)
        switch LifecyclePageFaultExceptionProjection.project(
          exception, faulting: lifecycle.mainThread, lifecycle: lifecycle)
        {
        case .synchronousFault(.stackOverflowGuard): overflow += 1
        case .synchronousFault(.unmappedPage): unmapped += 1
        default: XCTFail("guard projection changed meaning at scale")
        }
      }
      XCTAssertEqual(overflow, 2_048)
      XCTAssertEqual(unmapped, 2_048)
    }
  }

  func testMemoryOwnerTerminalKindsKeepTheirExactExceptionMeaning() throws {
    try withProjectionLifecycle { lifecycle, _ in
      let token = lifecycle.mainThread
      XCTAssertEqual(
        LifecyclePageFaultExceptionProjection.project(
          PageFaultException(kind: .pageNotMapped, address: 0x1000),
          faulting: token, lifecycle: lifecycle),
        .synchronousFault(.unmappedPage))
      XCTAssertEqual(
        LifecyclePageFaultExceptionProjection.project(
          PageFaultException(kind: .permission, address: 0x1000),
          faulting: token, lifecycle: lifecycle),
        .synchronousFault(.permission))
      XCTAssertEqual(
        LifecyclePageFaultExceptionProjection.project(
          PageFaultException(kind: .tagCheck, address: 0x1000),
          faulting: token, lifecycle: lifecycle),
        .synchronousFault(.tagCheck))
      XCTAssertEqual(
        LifecyclePageFaultExceptionProjection.project(
          PageFaultException(kind: .backingFailure, address: 0x1000),
          faulting: token, lifecycle: lifecycle),
        .backingFailure)
    }
  }
}
