import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import XCTest

/// A model `BlockQosThreading`: the machine reports a thread (or none) and
/// a job ceiling, exactly what a kernel composition would read out of its
/// scheduler and job tree at submission time.
struct ModelThreading: BlockQosThreading {
  var effective: UInt8?
  var ceiling: UInt8
  mutating func threadReport() -> BlockQosThreadReport? {
    guard let effective else { return nil }
    return BlockQosThreadReport(effectiveClass: effective, ioCeiling: ceiling)
  }
}

final class IssuerResolutionTests: XCTestCase {
  func testThreadClassPassesThroughUnderGenerousCeiling() {
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&threading), .interactive)
  }

  func testJobCeilingCapsTheIssuedClass() {
    // A thread running interactive inside a job capped at utility issues
    // at utility: the ceiling is applied where the class is chosen, and no
    // boost or thread-level class can climb over it.
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.utility)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&threading), .utility)
  }

  func testBoostedEffectiveClassIssuesAtTheBoost() {
    // Donation and inheritance are already in the effective class a
    // composition reports: work the boosted thread does is the waiter's,
    // so the command carries the boosted class. A background thread
    // boosted to interactive by the waiter it serves issues interactive.
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.deadline)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&threading), .interactive)
  }

  func testBoostNeverExceedsCeilingEither() {
    var threading = ModelThreading(
      effective: BlockThreadClass.interactive, ceiling: BlockThreadClass.background)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&threading), .background)
  }

  func testNoThreadReportsNil() {
    // The boot path before the scheduler runs: the channel then falls back
    // to the volume link's own class, which is the documented nil meaning.
    var threading = ModelThreading(effective: nil, ceiling: BlockThreadClass.deadline)
    XCTAssertNil(BlockQosIssuer.issuerClass(&threading))
  }

  func testOutOfScaleReportsClampRatherThanInvert() {
    // A corrupt or future-scale report must not wrap into a low class
    // (hiding work) or fault the submission path; it reads as the top of
    // the scale the scheduler knows, capped by the ceiling as always.
    var threading = ModelThreading(effective: 200, ceiling: 255)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&threading), .deadline)
    var capped = ModelThreading(effective: 200, ceiling: BlockThreadClass.utility)
    XCTAssertEqual(BlockQosIssuer.issuerClass(&capped), .utility)
  }

  func testEveryThreadClassRespectsEveryCeiling() {
    // Behavioral monotonicity over the whole scale: for any thread class
    // and any ceiling, the issued class is never above either.
    for effective in UInt8(0)...UInt8(5) {
      for ceiling in UInt8(0)...UInt8(5) {
        var threading = ModelThreading(effective: effective, ceiling: ceiling)
        let issued = BlockQosIssuer.issuerClass(&threading)
        XCTAssertNotNil(issued)
        XCTAssertLessThanOrEqual(
          blockClassRank(issued!), blockClassRank(.of(threadClass: effective)))
        XCTAssertLessThanOrEqual(
          blockClassRank(issued!), blockClassRank(.of(threadClass: ceiling)))
      }
    }
  }
}

final class EnforcementTests: XCTestCase {
  func testNoRequestCarriesTheAuthenticatedClass() {
    XCTAssertEqual(
      BlockQosEnforcement.stampedClass(
        requested: nil, effectiveClass: BlockThreadClass.interactive,
        ioCeiling: BlockThreadClass.deadline),
      .interactive)
  }

  func testClientMayLowerItsOwnClass() {
    // The one degree of freedom kept: a server thread doing a background
    // tenant's I/O marks it background, and the throttle still applies.
    XCTAssertEqual(
      BlockQosEnforcement.stampedClass(
        requested: .background, effectiveClass: BlockThreadClass.interactive,
        ioCeiling: BlockThreadClass.deadline),
      .background)
  }

  func testClientCannotRaiseItsOwnClass() {
    XCTAssertEqual(
      BlockQosEnforcement.stampedClass(
        requested: .interactive, effectiveClass: BlockThreadClass.background,
        ioCeiling: BlockThreadClass.deadline),
      .background)
  }

  func testClientCannotExceedTheJobCeiling() {
    // A request for the most urgent class from a thread in a capped job
    // stamps at the ceiling whatever the thread's own class.
    XCTAssertEqual(
      BlockQosEnforcement.stampedClass(
        requested: .deadline, effectiveClass: BlockThreadClass.interactive,
        ioCeiling: BlockThreadClass.utility),
      .utility)
    // The ceiling caps; it never raises. A background thread in the same
    // job still stamps background, however much headroom the ceiling has.
    XCTAssertEqual(
      BlockQosEnforcement.stampedClass(
        requested: .deadline, effectiveClass: BlockThreadClass.background,
        ioCeiling: BlockThreadClass.utility),
      .background)
  }

  func testStampingIsMonotoneInTheAuthenticatedClass() {
    // For every requested class and ceiling, raising the thread's class
    // never lowers the stamp: enforcement composes with donation and
    // boosting without reordering their effects.
    let all: [IoQos] = [.background, .utility, .standard, .initiated, .interactive, .deadline]
    for requested in all {
      for ceiling in UInt8(0)...UInt8(5) {
        var previous: IoQos?
        for effective in UInt8(0)...UInt8(5) {
          let stamped = BlockQosEnforcement.stampedClass(
            requested: requested, effectiveClass: effective, ioCeiling: ceiling)
          if let previous {
            XCTAssertGreaterThanOrEqual(blockClassRank(stamped), blockClassRank(previous))
          }
          previous = stamped
        }
      }
    }
  }

  func testStampingNeverExceedsAuthenticatedForAnyInput() {
    let all: [IoQos] = [.background, .utility, .standard, .initiated, .interactive, .deadline]
    for requested in all {
      for effective in UInt8(0)...UInt8(5) {
        for ceiling in UInt8(0)...UInt8(5) {
          let stamped = BlockQosEnforcement.stampedClass(
            requested: requested, effectiveClass: effective, ioCeiling: ceiling)
          let authenticated = IoQos(threadQos: effective, ioCeiling: ceiling)
          XCTAssertLessThanOrEqual(blockClassRank(stamped), blockClassRank(authenticated))
        }
      }
    }
  }

  func testThreadlessBoundaryStampsNothing() {
    var threading = ModelThreading(effective: nil, ceiling: BlockThreadClass.deadline)
    XCTAssertNil(BlockQosEnforcement.stampedClass(requested: .interactive, threading: &threading))
  }

  func testStampingIsMonotoneAcrossTheWholeByteScale() {
    // Enforcement is a total function of UInt8 reports. Raising either
    // authenticated input — even through out-of-scale values — must never
    // lower the stamp; wrapping a high byte into a low class would be a
    // privilege inversion in the opposite direction.
    let all: [IoQos] = [.background, .utility, .standard, .initiated, .interactive, .deadline]
    for requested in all {
      var byThread: IoQos?
      var byCeiling: IoQos?
      for byteValue in 0...255 {
        let byte = UInt8(byteValue)
        let threadStamp = BlockQosEnforcement.stampedClass(
          requested: requested, effectiveClass: byte, ioCeiling: BlockThreadClass.deadline)
        if let byThread {
          XCTAssertGreaterThanOrEqual(blockClassRank(threadStamp), blockClassRank(byThread))
        }
        byThread = threadStamp

        let ceilingStamp = BlockQosEnforcement.stampedClass(
          requested: requested, effectiveClass: BlockThreadClass.interactive, ioCeiling: byte)
        if let byCeiling {
          XCTAssertGreaterThanOrEqual(blockClassRank(ceilingStamp), blockClassRank(byCeiling))
        }
        byCeiling = ceilingStamp
      }
    }
  }
}
