import VirtioGuest
import XCTest

final class BalloonTests: XCTestCase {
  func testInflateDeflateOwnershipActualAndWireEncoding() {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    var bytes = [UInt8](repeating: 0, count: 8)
    var published = 0

    guard
      let inflate = ledger.submitInflate(physicalAddresses: [0x1_0000, 0x2_4000], publish: { submission in
        published += 1
        XCTAssertEqual(submission.pageFrameNumbers, [0x10, 0x24])
        XCTAssertEqual(submission.byteCount, 8)
        XCTAssertEqual(
          VirtioBalloonLedger.encodePageFrames(
            physicalAddresses: [0x1_0000, 0x2_4000],
            writeByte: { bytes[$0] = $1 }),
          [0x10, 0x24])
        return true
      })
    else { return XCTFail("valid inflate was rejected") }

    XCTAssertEqual(published, 1)
    XCTAssertEqual(bytes, [0x10, 0, 0, 0, 0x24, 0, 0, 0])
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x1_0000))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x2_4000))
    XCTAssertEqual(ledger.actual, 0)

    XCTAssertFalse(ledger.acknowledgeDeflate(inflate))
    XCTAssertTrue(ledger.acknowledgeInflate(inflate))
    XCTAssertEqual(ledger.actual, 2)
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x1_0000))

    guard
      let deflate = ledger.submitDeflate(physicalAddresses: [0x1_0000], publish: { submission in
        XCTAssertEqual(submission.pageFrameNumbers, [0x10])
        XCTAssertEqual(submission.byteCount, 4)
        return true
      })
    else { return XCTFail("acknowledged balloon page could not deflate") }

    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x1_0000))
    XCTAssertEqual(ledger.actual, 2)
    XCTAssertTrue(ledger.acknowledgeDeflate(deflate))
    XCTAssertEqual(ledger.actual, 1)
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x1_0000))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x2_4000))
  }

  func testWithoutMustTellHostDeflatingPageIsUsableAtPublication() {
    var ledger = VirtioBalloonLedger(mustTellHost: false)
    guard
      let inflate = ledger.submitInflate(physicalAddresses: [0x3000], publish: { _ in true }),
      ledger.acknowledgeInflate(inflate)
    else { return XCTFail("inflate setup failed") }

    guard let deflate = ledger.submitDeflate(physicalAddresses: [0x3000], publish: { _ in true })
    else { return XCTFail("deflate was rejected") }
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x3000))
    XCTAssertEqual(ledger.actual, 1)
    XCTAssertTrue(ledger.acknowledgeDeflate(deflate))
    XCTAssertEqual(ledger.actual, 0)
  }

  func testMalformedDuplicateAndBusyPagesNeverReachPublication() {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    guard
      let first = ledger.submitInflate(physicalAddresses: [0x5000], publish: { _ in true })
    else { return XCTFail("inflate setup failed") }

    for addresses in [
      [UInt64](),
      [0x5001],
      [0x5000, 0x5000],
      [0x5000],
      [(UInt64(UInt32.max) << 12) + 0x1000],
    ] {
      var invoked = false
      XCTAssertNil(
        ledger.submitInflate(physicalAddresses: addresses, publish: { _ in
          invoked = true
          return true
        }))
      XCTAssertFalse(invoked)
    }

    XCTAssertNil(ledger.submitDeflate(physicalAddresses: [0x5000], publish: { _ in true }))
    XCTAssertTrue(ledger.acknowledgeInflate(first))
    XCTAssertNil(ledger.submitDeflate(physicalAddresses: [0x6000], publish: { _ in true }))
    XCTAssertEqual(ledger.actual, 1)
  }

  func testFailedPublicationRollsBackInflateAndDeflateOwnership() {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    var failedInflate: VirtioBalloonOperation?
    XCTAssertNil(
      ledger.submitInflate(physicalAddresses: [0x7000], publish: { submission in
        failedInflate = submission.operation
        return false
      }))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x7000))
    if let failedInflate { XCTAssertFalse(ledger.acknowledgeInflate(failedInflate)) }

    guard
      let inflate = ledger.submitInflate(physicalAddresses: [0x7000], publish: { _ in true }),
      ledger.acknowledgeInflate(inflate)
    else { return XCTFail("rolled-back page could not be reused for inflate") }

    var failedDeflate: VirtioBalloonOperation?
    XCTAssertNil(
      ledger.submitDeflate(physicalAddresses: [0x7000], publish: { submission in
        failedDeflate = submission.operation
        return false
      }))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x7000))
    if let failedDeflate { XCTAssertFalse(ledger.acknowledgeDeflate(failedDeflate)) }
    XCTAssertNotNil(ledger.submitDeflate(physicalAddresses: [0x7000], publish: { _ in true }))
  }

  func testAcknowledgementMustMatchTheExactLiveOperation() {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    guard
      let first = ledger.submitInflate(physicalAddresses: [0x8000], publish: { _ in true }),
      let second = ledger.submitInflate(physicalAddresses: [0x9000], publish: { _ in true })
    else { return XCTFail("independent inflates were rejected") }

    XCTAssertTrue(ledger.acknowledgeInflate(first))
    XCTAssertFalse(ledger.acknowledgeInflate(first))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x9000))
    XCTAssertTrue(ledger.acknowledgeInflate(second))
    XCTAssertEqual(ledger.actual, 2)
  }
}
