import VirtioGuest
import XCTest

final class BalloonTests: XCTestCase {
  private func makeOwner(
    queue: VirtioBalloonQueue, features: UInt64, count: Int
  ) -> VirtioBalloonQueueOwner {
    VirtioBalloonQueueOwner(queue: queue, features: features, count: count)!
  }

  private func ownerExists(
    queue: VirtioBalloonQueue, features: UInt64, count: Int
  ) -> Bool {
    if case .some = VirtioBalloonQueueOwner(queue: queue, features: features, count: count) {
      return true
    }
    return false
  }

  private func postPFN(
    owner: inout VirtioBalloonQueueOwner, cookie: UInt64, heads: inout [UInt64: UInt16]
  ) -> Bool {
    owner.submit(
      cookie: cookie,
      segments: [Segment(iova: 0x80_0000, length: 4, deviceWrites: false)],
      descriptor: { _, _, _, _, _ in },
      available: { _, head in heads[cookie] = head }, publish: { _ in })
  }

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

  func testPagePoisonGatesDeflatedPageReuseUntilExplicitWrite() {
    var ledger = VirtioBalloonLedger(mustTellHost: true, pagePoison: true)
    guard
      let inflate = ledger.submitInflate(physicalAddresses: [0x20_0000], publish: { _ in true }),
      ledger.acknowledgeInflate(inflate),
      let deflate = ledger.submitDeflate(physicalAddresses: [0x20_0000], publish: { _ in true }),
      ledger.acknowledgeDeflate(deflate)
    else { return XCTFail("balloon deflate setup failed") }

    XCTAssertEqual(ledger.actual, 0)
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x20_0000))
    XCTAssertFalse(ledger.prepareDeflatedPageForReuse(physicalAddress: 0x21_0000, writePoison: { _ in true }))
    var written: [UInt64] = []
    XCTAssertFalse(
      ledger.prepareDeflatedPageForReuse(physicalAddress: 0x20_0000, writePoison: { _ in false }))
    XCTAssertTrue(
      ledger.prepareDeflatedPageForReuse(physicalAddress: 0x20_0000, writePoison: { address in
        written.append(address)
        return true
      }))
    XCTAssertEqual(written, [0x20_0000])
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x20_0000))
  }

  func testPagePoisonAllowsPreparedEarlyReuseWithoutMustTellHost() {
    var ledger = VirtioBalloonLedger(mustTellHost: false, pagePoison: true)
    guard
      let inflate = ledger.submitInflate(physicalAddresses: [0x22_0000], publish: { _ in true }),
      ledger.acknowledgeInflate(inflate),
      let deflate = ledger.submitDeflate(physicalAddresses: [0x22_0000], publish: { _ in true })
    else { return XCTFail("balloon deflate setup failed") }

    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x22_0000))
    XCTAssertTrue(
      ledger.prepareDeflatedPageForReuse(physicalAddress: 0x22_0000, writePoison: { _ in true }))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x22_0000))
    XCTAssertTrue(ledger.acknowledgeDeflate(deflate))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x22_0000))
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

  func testPageReportingOwnershipAcknowledgementAndHighAddresses() {
    var ledger = VirtioBalloonLedger(mustTellHost: true, pageReporting: true)
    let high = UInt64(1) << 38
    var published = 0

    guard
      let report = ledger.submitPageReport(
        physicalAddresses: [0xa000, high],
        publish: { submission in
          published += 1
          XCTAssertEqual(submission.physicalAddresses, [0xa000, high])
          XCTAssertEqual(submission.byteCount, 8192)
          return true
        })
    else { return XCTFail("valid page report was rejected") }

    XCTAssertEqual(published, 1)
    XCTAssertEqual(ledger.actual, 0)
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0xa000))
    XCTAssertFalse(ledger.mayUse(physicalAddress: high))
    XCTAssertFalse(ledger.acknowledgeDeflate(report))
    XCTAssertTrue(ledger.acknowledgePageReport(report))
    XCTAssertFalse(ledger.acknowledgePageReport(report))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0xa000))
    XCTAssertTrue(ledger.mayUse(physicalAddress: high))
    XCTAssertEqual(ledger.actual, 0)
  }

  func testPageReportingRequiresFeatureAndExactUntrackedPages() {
    var disabled = VirtioBalloonLedger(mustTellHost: true)
    var invoked = false
    XCTAssertNil(
      disabled.submitPageReport(physicalAddresses: [0xb000], publish: { _ in
        invoked = true
        return true
      }))
    XCTAssertFalse(invoked)

    var ledger = VirtioBalloonLedger(mustTellHost: true, pageReporting: true)
    guard
      let inflate = ledger.submitInflate(physicalAddresses: [0xc000], publish: { _ in true }),
      ledger.acknowledgeInflate(inflate)
    else { return XCTFail("inflate setup failed") }

    for addresses in [
      [UInt64](),
      [0xc000],
      [0xd001],
      [0xd000, 0xd000],
    ] {
      invoked = false
      XCTAssertNil(
        ledger.submitPageReport(physicalAddresses: addresses, publish: { _ in
          invoked = true
          return true
        }))
      XCTAssertFalse(invoked)
    }
    XCTAssertEqual(ledger.actual, 1)
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0xc000))
  }

  func testFailedPageReportPublicationRollsBackOwnership() {
    var ledger = VirtioBalloonLedger(mustTellHost: true, pageReporting: true)
    var failedOperation: VirtioBalloonOperation?
    XCTAssertNil(
      ledger.submitPageReport(physicalAddresses: [0xe000], publish: { submission in
        failedOperation = submission.operation
        return false
      }))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0xe000))
    if let failedOperation { XCTAssertFalse(ledger.acknowledgePageReport(failedOperation)) }
    XCTAssertNotNil(ledger.submitPageReport(physicalAddresses: [0xe000], publish: { _ in true }))
  }

  func testPagePoisonRequiresPreparationBeforeReportPublication() {
    var ledger = VirtioBalloonLedger(mustTellHost: true, pageReporting: true, pagePoison: true)
    var published = false
    XCTAssertNil(
      ledger.submitPageReport(physicalAddresses: [0xf000], publish: { _ in
        published = true
        return true
      }))
    XCTAssertFalse(published)

    var prepared: [UInt64] = []
    guard
      let report = ledger.submitPageReport(
        physicalAddresses: [0xf000, 0x10_0000],
        prepareForReport: { address in
          XCTAssertFalse(published)
          prepared.append(address)
          return true
        },
        publish: { _ in
          published = true
          return true
        })
    else { return XCTFail("poisoned report with preparation was rejected") }
    XCTAssertEqual(prepared, [0xf000, 0x10_0000])
    XCTAssertTrue(published)
    XCTAssertTrue(ledger.acknowledgePageReport(report))

    published = false
    XCTAssertNil(
      ledger.submitPageReport(
        physicalAddresses: [0x11_0000],
        prepareForReport: { _ in false },
        publish: { _ in
          published = true
          return true
        }))
    XCTAssertFalse(published)
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x11_0000))
  }

  func testFreePageHintingLifecycleOwnershipAndCommandWireEncoding() {
    var disabled = VirtioBalloonLedger(mustTellHost: true)
    XCTAssertNil(disabled.updateFreePageHintCommand(2))
    XCTAssertNil(disabled.submitFreePageHints(physicalAddresses: [0x12_0000], publish: { _ in true }))
    XCTAssertNil(disabled.finishFreePageHinting(publish: { _ in true }))

    var ledger = VirtioBalloonLedger(mustTellHost: true, pageReporting: true, freePageHinting: true)
    let high = UInt64(1) << 39
    XCTAssertEqual(ledger.updateFreePageHintCommand(2), .start(2))
    XCTAssertEqual(ledger.updateFreePageHintCommand(2), .some(.none))
    XCTAssertNil(ledger.submitFreePageHints(physicalAddresses: [0x12_0000], publish: { _ in true }))
    guard
      let begin = ledger.beginFreePageHinting(publish: { submission in
        XCTAssertEqual(submission.outputCommands, [2])
        XCTAssertEqual(submission.outputByteCount, 4)
        XCTAssertEqual(submission.inputByteCount, 0)
        return true
      })
    else { return XCTFail("free-page hint command marker was rejected") }
    XCTAssertEqual(begin.physicalAddresses, [])
    XCTAssertNil(ledger.beginFreePageHinting(publish: { _ in true }))

    var encoded = [UInt8](repeating: 0, count: 4)
    VirtioBalloonHintSubmission.encodeCommand(0x0102_0304) { encoded[$0] = $1 }
    XCTAssertEqual(encoded, [4, 3, 2, 1])

    guard
      let first = ledger.submitFreePageHints(
        physicalAddresses: [0x12_0000, high],
        publish: { submission in
          XCTAssertEqual(submission.outputCommands, [])
          XCTAssertEqual(submission.outputByteCount, 0)
          XCTAssertEqual(submission.inputByteCount, 8192)
          return true
        })
    else { return XCTFail("first free-page hint batch was rejected") }
    XCTAssertEqual(first.physicalAddresses, [0x12_0000, high])
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x12_0000))
    XCTAssertFalse(ledger.mayUse(physicalAddress: high))
    XCTAssertNil(ledger.submitInflate(physicalAddresses: [0x12_0000], publish: { _ in true }))
    XCTAssertNil(ledger.submitPageReport(physicalAddresses: [high], publish: { _ in true }))

    guard
      let continuation = ledger.submitFreePageHints(physicalAddresses: [0x13_0000], publish: { submission in
        XCTAssertEqual(submission.outputCommands, [])
        XCTAssertEqual(submission.outputByteCount, 0)
        return true
      })
    else { return XCTFail("input-only continuation batch was rejected") }
    XCTAssertEqual(continuation.physicalAddresses, [0x13_0000])

    guard
      let stop = ledger.finishFreePageHinting(publish: { submission in
        XCTAssertEqual(submission.outputCommands, [VirtioBalloonHintSubmission.stopCommand])
        XCTAssertEqual(submission.outputByteCount, 4)
        XCTAssertEqual(submission.inputByteCount, 0)
        return true
      })
    else { return XCTFail("hint completion output was rejected") }
    XCTAssertEqual(stop.physicalAddresses, [])
    XCTAssertNil(ledger.submitFreePageHints(physicalAddresses: [0x14_0000], publish: { _ in true }))
    XCTAssertEqual(ledger.updateFreePageHintCommand(2), .some(.none))

    XCTAssertEqual(ledger.updateFreePageHintCommand(3), .start(3))
    XCTAssertNotNil(ledger.beginFreePageHinting(publish: { _ in true }))
    XCTAssertNotNil(ledger.submitFreePageHints(physicalAddresses: [0x14_0000], publish: { _ in true }))
    XCTAssertNotNil(ledger.finishFreePageHinting(publish: { _ in true }))
    XCTAssertEqual(ledger.updateFreePageHintCommand(0), .stop)
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x12_0000))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x13_0000))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x14_0000))

    guard case .done(let released) = ledger.updateFreePageHintCommand(1) else {
      return XCTFail("DONE did not release hinted pages")
    }
    XCTAssertEqual(released, [0x12_0000, high, 0x13_0000, 0x14_0000])
    for address in released { XCTAssertTrue(ledger.mayUse(physicalAddress: address)) }
  }

  func testFreePageHintValidationAndPublicationRollback() {
    var ledger = VirtioBalloonLedger(mustTellHost: true, freePageHinting: true)
    guard
      let inflate = ledger.submitInflate(physicalAddresses: [0x15_0000], publish: { _ in true }),
      ledger.acknowledgeInflate(inflate)
    else { return XCTFail("inflate setup failed") }
    XCTAssertEqual(ledger.updateFreePageHintCommand(4), .start(4))
    XCTAssertNil(ledger.beginFreePageHinting(publish: { _ in false }))
    XCTAssertNil(ledger.submitFreePageHints(physicalAddresses: [0x16_0000], publish: { _ in true }))
    XCTAssertNotNil(ledger.beginFreePageHinting(publish: { _ in true }))

    for addresses in [
      [UInt64](),
      [0x15_0000],
      [0x16_0001],
      [0x16_0000, 0x16_0000],
    ] {
      var invoked = false
      XCTAssertNil(
        ledger.submitFreePageHints(physicalAddresses: addresses, publish: { _ in
          invoked = true
          return true
        }))
      XCTAssertFalse(invoked)
    }

    XCTAssertNil(ledger.updateFreePageHintCommand(5))
    XCTAssertNil(
      ledger.submitFreePageHints(physicalAddresses: [0x16_0000], publish: { submission in
        XCTAssertEqual(submission.outputCommands, [])
        return false
      }))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x16_0000))

    guard
      let retry = ledger.submitFreePageHints(physicalAddresses: [0x16_0000], publish: { submission in
        XCTAssertEqual(submission.outputCommands, [], "page chains never carry command bytes")
        return true
      })
    else { return XCTFail("rolled-back hint batch could not be retried") }
    XCTAssertEqual(retry.physicalAddresses, [0x16_0000])

    XCTAssertNil(ledger.finishFreePageHinting(publish: { _ in false }))
    guard
      let finish = ledger.finishFreePageHinting(publish: { submission in
        XCTAssertEqual(submission.outputCommands, [VirtioBalloonHintSubmission.stopCommand])
        return true
      })
    else { return XCTFail("failed completion publication could not be retried") }
    XCTAssertEqual(finish.inputByteCount, 0)
  }

  func testDeviceStopInvalidatesActiveHintRoundWithoutReleasingPages() {
    var ledger = VirtioBalloonLedger(mustTellHost: true, freePageHinting: true)
    XCTAssertEqual(ledger.updateFreePageHintCommand(9), .start(9))
    XCTAssertNotNil(ledger.beginFreePageHinting(publish: { _ in true }))
    XCTAssertNotNil(ledger.submitFreePageHints(physicalAddresses: [0x17_0000], publish: { _ in true }))

    XCTAssertEqual(ledger.updateFreePageHintCommand(0), .stop)
    XCTAssertNil(ledger.submitFreePageHints(physicalAddresses: [0x18_0000], publish: { _ in true }))
    XCTAssertNil(ledger.finishFreePageHinting(publish: { _ in true }))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x17_0000))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x18_0000))

    guard case .done(let released) = ledger.updateFreePageHintCommand(1) else {
      return XCTFail("DONE did not release a stopped round's pages")
    }
    XCTAssertEqual(released, [0x17_0000])
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x17_0000))
  }

  func testHintedPageEarlyReleaseRequiresSuccessfulWholePageInitialization() {
    var disabled = VirtioBalloonLedger(mustTellHost: true)
    XCTAssertFalse(disabled.releaseHintedPageForReuse(physicalAddress: 0x19_0000, initialize: { _ in true }))

    var ledger = VirtioBalloonLedger(mustTellHost: true, freePageHinting: true)
    XCTAssertEqual(ledger.updateFreePageHintCommand(10), .start(10))
    XCTAssertNotNil(ledger.beginFreePageHinting(publish: { _ in true }))
    XCTAssertNotNil(
      ledger.submitFreePageHints(
        physicalAddresses: [0x19_0000, 0x1a_0000, 0x1c_0000, 0x1d_0000], publish: { _ in true }))

    var invoked = false
    XCTAssertFalse(ledger.releaseHintedPageForReuse(physicalAddress: 0x1b_0000, initialize: { _ in
      invoked = true
      return true
    }))
    XCTAssertFalse(invoked)
    XCTAssertFalse(ledger.releaseHintedPageForReuse(physicalAddress: 0x19_0000, initialize: { _ in false }))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x19_0000))

    var initialized: [UInt64] = []
    XCTAssertTrue(ledger.releaseHintedPageForReuse(physicalAddress: 0x19_0000, initialize: { address in
      initialized.append(address)
      return true
    }))
    XCTAssertTrue(ledger.releaseHintedPageForReuse(physicalAddress: 0x1c_0000, initialize: { address in
      initialized.append(address)
      return true
    }))
    XCTAssertTrue(ledger.releaseHintedPageForReuse(physicalAddress: 0x1d_0000, initialize: { address in
      initialized.append(address)
      return true
    }))
    XCTAssertEqual(initialized, [0x19_0000, 0x1c_0000, 0x1d_0000])
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x19_0000))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x1c_0000))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x1d_0000))
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x1a_0000))
    XCTAssertFalse(ledger.releaseHintedPageForReuse(physicalAddress: 0x19_0000, initialize: { _ in true }))

    guard case .done(let released) = ledger.updateFreePageHintCommand(1) else {
      return XCTFail("DONE did not release the remaining hinted page")
    }
    XCTAssertEqual(released, [0x1a_0000])
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x1a_0000))
  }

  /// Early hinted-page release is indexed per page. It must stay independent
  /// of unrelated balloon ownership and of other outstanding hints when
  /// memory pressure forces reuse.
  func testHintedPageEarlyReleaseBenchmarkAtBalloonScale() {
    func populated(_ count: Int) -> VirtioBalloonLedger {
      var ledger = VirtioBalloonLedger(mustTellHost: true, freePageHinting: true)
      for index in 0..<count {
        let address = UInt64(0x30_0000 + index * 0x1000)
        guard
          let operation = ledger.submitInflate(physicalAddresses: [address], publish: { _ in true }),
          ledger.acknowledgeInflate(operation)
        else {
          XCTFail("benchmark balloon population was rejected")
          return ledger
        }
      }
      return ledger
    }
    func measure(_ input: VirtioBalloonLedger, hintedCount: Int, releaseCount: Int) -> UInt64 {
      var ledger = input
      let hinted = (0..<hintedCount).map { UInt64(0x3000_0000 + $0 * 0x1000) }
      guard
        ledger.updateFreePageHintCommand(11) == .start(11),
        ledger.beginFreePageHinting(publish: { _ in true }) != nil,
        ledger.submitFreePageHints(physicalAddresses: hinted, publish: { _ in true }) != nil
      else {
        XCTFail("benchmark hint population was rejected")
        return 0
      }
      var released = 0
      let start = Self.nanoseconds()
      for address in hinted.prefix(releaseCount) {
        guard ledger.releaseHintedPageForReuse(physicalAddress: address, initialize: { _ in true }) else {
          XCTFail("benchmark early release was rejected")
          return 0
        }
        released += 1
      }
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(released, releaseCount)
      return elapsed
    }

    let releaseCount = 64
    let small = measure(populated(512), hintedCount: 64, releaseCount: releaseCount)
    let large = measure(populated(4096), hintedCount: 4096, releaseCount: releaseCount)
    print(
      "virtio-balloon hint early-release benchmark: \(small) ns small, \(large) ns large for \(releaseCount) releases")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "early hinted-page release cost grew toward a scan of unrelated balloon or other hinted pages")
  }

  func testEmptyFreePageHintRoundPublishesCommandAndStopAsSeparateOutputs() {
    var ledger = VirtioBalloonLedger(mustTellHost: true, freePageHinting: true)
    XCTAssertEqual(ledger.updateFreePageHintCommand(7), .start(7))
    XCTAssertNil(ledger.finishFreePageHinting(publish: { _ in true }))
    guard
      let begin = ledger.beginFreePageHinting(publish: { submission in
        XCTAssertEqual(submission.outputCommands, [7])
        XCTAssertEqual(submission.outputByteCount, 4)
        return true
      })
    else { return XCTFail("empty round command marker was rejected") }
    XCTAssertEqual(begin.physicalAddresses, [])
    guard
      let finish = ledger.finishFreePageHinting(publish: { submission in
        XCTAssertEqual(submission.outputCommands, [VirtioBalloonHintSubmission.stopCommand])
        XCTAssertEqual(submission.outputByteCount, 4)
        return true
      })
    else { return XCTFail("empty hint round was rejected") }
    XCTAssertEqual(finish.physicalAddresses, [])
    XCTAssertNil(ledger.finishFreePageHinting(publish: { _ in true }))
    XCTAssertEqual(ledger.updateFreePageHintCommand(8), .start(8))
  }

  /// DONE completion is indexed by hinted pages. It must not scan unrelated
  /// balloon ownership as the managed memory population grows.
  func testFreePageHintDoneBenchmarkAtBalloonScale() {
    func populated(_ count: Int) -> VirtioBalloonLedger {
      var ledger = VirtioBalloonLedger(mustTellHost: true, freePageHinting: true)
      for index in 0..<count {
        let address = UInt64(0x20_0000 + index * 0x1000)
        guard
          let operation = ledger.submitInflate(physicalAddresses: [address], publish: { _ in true }),
          ledger.acknowledgeInflate(operation)
        else {
          XCTFail("benchmark balloon population was rejected")
          return ledger
        }
      }
      return ledger
    }
    func measure(_ input: VirtioBalloonLedger, iterations: Int) -> UInt64 {
      var ledger = input
      var completed = 0
      let start = Self.nanoseconds()
      for iteration in 0..<iterations {
        let hinted = UInt64(0x2000_0000 + iteration * 0x1000)
        guard
          ledger.updateFreePageHintCommand(UInt32(2 + iteration)) == .start(UInt32(2 + iteration)),
          ledger.beginFreePageHinting(publish: { _ in true }) != nil,
          ledger.submitFreePageHints(physicalAddresses: [hinted], publish: { _ in true }) != nil,
          ledger.finishFreePageHinting(publish: { _ in true }) != nil,
          case .done = ledger.updateFreePageHintCommand(1)
        else {
          XCTFail("benchmark hint cycle was rejected")
          return 0
        }
        completed += 1
      }
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(completed, iterations)
      return elapsed
    }

    let iterations = 1_024
    let small = measure(populated(512), iterations: iterations)
    let large = measure(populated(4096), iterations: iterations)
    print(
      "virtio-balloon hint completion benchmark: \(small) ns small, \(large) ns large for \(iterations) cycles")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "hint DONE completion cost grew toward a scan of unrelated balloon pages")
  }

  /// A report-batch validation touches only its own pages. Cost must not grow
  /// with unrelated balloon ownership: the ledger is consulted on memory
  /// pressure and can sit beside a large ballooned population.
  func testPageReportValidationBenchmarkAtBalloonScale() {
    func populated(_ count: Int) -> VirtioBalloonLedger {
      var ledger = VirtioBalloonLedger(mustTellHost: true, pageReporting: true)
      for index in 0..<count {
        let address = UInt64(0x10_0000 + index * 0x1000)
        guard
          let operation = ledger.submitInflate(physicalAddresses: [address], publish: { _ in true }),
          ledger.acknowledgeInflate(operation)
        else {
          XCTFail("benchmark balloon population was rejected")
          return ledger
        }
      }
      return ledger
    }
    func measure(_ input: VirtioBalloonLedger, iterations: Int) -> UInt64 {
      var ledger = input
      var completed = 0
      let reportPages = (0..<16).map { UInt64(0x1000_0000 + $0 * 0x1000) }
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        guard
          let operation = ledger.submitPageReport(physicalAddresses: reportPages, publish: { _ in true }),
          ledger.acknowledgePageReport(operation)
        else {
          XCTFail("benchmark report cycle was rejected")
          return 0
        }
        completed += 1
      }
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(completed, iterations)
      return elapsed
    }

    let iterations = 2_048
    let small = measure(populated(512), iterations: iterations)
    let large = measure(populated(4096), iterations: iterations)
    print(
      "virtio-balloon report validation benchmark: \(small) ns small, \(large) ns large for \(iterations) cycles")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "page-report validation cost grew toward a scan of unrelated balloon pages")
  }

  func testBalloonFeatureMaskAndQueuePresenceFollowNegotiation() {
    XCTAssertEqual(VirtioBalloonFeature.deviceBits, 0x3f)
    XCTAssertEqual(VirtioBalloonFeature.deviceBits(writesPoison: true), 0x3f)
    XCTAssertEqual(VirtioBalloonFeature.deviceBits(writesPoison: false), 0x2f)

    XCTAssertEqual(VirtioBalloonQueue.present(features: 0), [.inflate, .deflate])
    let features = VirtioBalloonFeature.statisticsQueue | VirtioBalloonFeature.freePageHinting
      | VirtioBalloonFeature.pageReporting
    XCTAssertEqual(
      VirtioBalloonQueue.present(features: features),
      [.inflate, .deflate, .statistics, .freePageHinting, .freePageReporting])
    XCTAssertTrue(VirtioBalloonQueue.statistics.exists(features: features))
    XCTAssertFalse(VirtioBalloonQueue.freePageHinting.exists(
      features: VirtioBalloonFeature.statisticsQueue))
    XCTAssertFalse(VirtioBalloonQueue.freePageReporting.exists(
      features: VirtioBalloonFeature.pagePoison))
  }

  func testBalloonConfigurationSnapshotAndDriverWritableEncoding() throws {
    var config = [UInt8](repeating: 0, count: 16)
    config[0] = 99
    config[4] = 71
    config[8] = 7
    config[12] = 0xce
    config[13] = 0xfa
    config[14] = 0xed
    config[15] = 0xfe
    let features = VirtioBalloonFeature.freePageHinting | VirtioBalloonFeature.pagePoison
    var generationValue: UInt32 = 10
    let snapshot = try XCTUnwrap(
      VirtioBalloonConfiguration.snapshot(
        features: features, configBytes: 16,
        generation: { generationValue }, read: { config[$0] }))
    XCTAssertEqual(
      snapshot,
      VirtioBalloonConfiguration(
        targetPageCount: 99, actualPageCount: 71,
        freePageHintCommandID: 7, poisonValue: 0xfeedface))

    let plain = try XCTUnwrap(
      VirtioBalloonConfiguration.snapshot(
        features: 0, configBytes: 8,
        generation: { generationValue }, read: { config[$0] }))
    XCTAssertEqual(plain.targetPageCount, 99)
    XCTAssertEqual(plain.actualPageCount, 71)
    XCTAssertNil(plain.freePageHintCommandID)
    XCTAssertNil(plain.poisonValue)

    // poison_val remains at its fixed offset 12 even when free-page hinting
    // was not negotiated; feature presence changes validity, not layout.
    let poisonOnly = try XCTUnwrap(
      VirtioBalloonConfiguration.snapshot(
        features: VirtioBalloonFeature.pagePoison, configBytes: 16,
        generation: { generationValue }, read: { config[$0] }))
    XCTAssertNil(poisonOnly.freePageHintCommandID)
    XCTAssertEqual(poisonOnly.poisonValue, 0xfeedface)

    XCTAssertNil(
      VirtioBalloonConfiguration.snapshot(
        features: VirtioBalloonFeature.freePageHinting, configBytes: 11,
        generation: { generationValue }, read: { config[$0] }))
    XCTAssertNil(
      VirtioBalloonConfiguration.snapshot(
        features: VirtioBalloonFeature.pagePoison, configBytes: 15,
        generation: { generationValue }, read: { config[$0] }))

    generationValue = 0
    XCTAssertNil(
      VirtioBalloonConfiguration.snapshot(
        features: 0, configBytes: 8,
        generation: {
          generationValue &+= 1
          return generationValue
        },
        read: { config[$0] }),
      "a generation that never repeats is not consistent configuration evidence")

    var written = [UInt8](repeating: 0, count: 16)
    VirtioBalloonConfiguration.encodeActualPageCount(0x12345678) { written[$0] = $1 }
    VirtioBalloonConfiguration.encodePoisonValue(0xfeedface) { written[$0] = $1 }
    XCTAssertEqual(Array(written[4...7]), [0x78, 0x56, 0x34, 0x12])
    XCTAssertEqual(Array(written[12...15]), [0xce, 0xfa, 0xed, 0xfe])
    XCTAssertEqual(Array(written[0...3]), [0, 0, 0, 0])
    XCTAssertEqual(Array(written[8...11]), [0, 0, 0, 0])
  }

  func testStatisticsReporterPreservesWireOrderAndOneBufferDiscipline() throws {
    let statistics = [
      VirtioBalloonStatistic(tag: VirtioBalloonStatisticTag.freeMemory, value: 0x0102_0304_0506_0708),
      VirtioBalloonStatistic(tag: 777, value: UInt64.max - 1),
    ]
    var reporter = try XCTUnwrap(VirtioBalloonStatisticsReporter(statistics))
    XCTAssertEqual(reporter.byteCount, 20)
    XCTAssertNil(VirtioBalloonStatisticsReporter([]))
    XCTAssertNil(VirtioBalloonStatisticsReporter([statistics[0], statistics[0]]))

    var bytes = [UInt8](repeating: 0, count: 20)
    var submissions: [Int] = []
    XCTAssertTrue(
      reporter.publish(
        writeByte: { bytes[$0] = $1 },
        submit: {
          submissions.append($0)
          return true
        }))
    XCTAssertEqual(submissions, [20])
    XCTAssertTrue(reporter.outputOutstanding)
    var expected: [UInt8] = [4, 0, 8, 7, 6, 5, 4, 3, 2, 1]
    expected += [0x09, 0x03] + [0xfe] + [UInt8](repeating: 0xff, count: 7)
    XCTAssertEqual(bytes, expected)

    XCTAssertFalse(
      reporter.publish(
        writeByte: { bytes[$0] = $1 },
        submit: { _ in
          XCTFail("a second statistics buffer reached publication")
          return true
        }))
    XCTAssertEqual(submissions, [20])

    XCTAssertTrue(
      reporter.acknowledgeAndRepublish(
        writeByte: { bytes[$0] = $1 },
        submit: {
          submissions.append($0)
          return true
        }))
    XCTAssertEqual(submissions, [20, 20])
    XCTAssertTrue(reporter.outputOutstanding)

    XCTAssertFalse(
      reporter.acknowledgeAndRepublish(
        writeByte: { bytes[$0] = $1 },
        submit: { _ in false }))
    XCTAssertFalse(
      reporter.outputOutstanding,
      "a consumed buffer cannot remain outstanding when its replacement is refused")
    XCTAssertTrue(
      reporter.publish(
        writeByte: { bytes[$0] = $1 },
        submit: { _ in true }))
    reporter.reset()
    XCTAssertFalse(reporter.outputOutstanding)
  }

  func testNumPagesAdjustmentAccountsForInFlightInflateAndDeflate() throws {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    XCTAssertEqual(ledger.adjustmentTowardTarget(5), .inflate(5))

    let firstInflate = try XCTUnwrap(
      ledger.submitInflate(physicalAddresses: [0x10_0000, 0x11_0000, 0x12_0000], publish: { _ in true }))
    XCTAssertEqual(
      ledger.adjustmentTowardTarget(5), .inflate(2),
      "the outstanding inflate is already memory on its way into the balloon")
    XCTAssertTrue(ledger.acknowledgeInflate(firstInflate))
    XCTAssertEqual(ledger.adjustmentTowardTarget(2), .deflate(1))

    let moreInflate = try XCTUnwrap(
      ledger.submitInflate(physicalAddresses: [0x13_0000, 0x14_0000, 0x15_0000], publish: { _ in true }))
    XCTAssertEqual(
      ledger.adjustmentTowardTarget(0), .deflate(3),
      "only acknowledged balloon pages can deflate immediately; inflating pages wait")
    XCTAssertTrue(ledger.acknowledgeInflate(moreInflate))
    XCTAssertEqual(ledger.adjustmentTowardTarget(0), .deflate(6))

    let deflate = try XCTUnwrap(
      ledger.submitDeflate(physicalAddresses: [0x10_0000, 0x11_0000], publish: { _ in true }))
    XCTAssertEqual(
      ledger.adjustmentTowardTarget(4), .none,
      "the outstanding deflate already brings the projected count down to the target")
    XCTAssertTrue(ledger.acknowledgeDeflate(deflate))
    XCTAssertEqual(ledger.adjustmentTowardTarget(4), .none)
    XCTAssertEqual(ledger.adjustmentTowardTarget(3), .deflate(1))
  }

  func testDescriptorTranslationPreservesDirectionOrderAndPinnedOwnership() throws {
    var ledger = VirtioBalloonLedger(
      mustTellHost: true, pageReporting: true, freePageHinting: true)
    let inflate = try XCTUnwrap(
      ledger.submitInflate(physicalAddresses: [0x20_0000, 0x21_0000], publish: { _ in true }))
    _ = inflate
    var captured: VirtioBalloonSubmission?
    let inflateOperation = try XCTUnwrap(
      ledger.submitInflate(physicalAddresses: [0x22_0000], publish: { submission in
        captured = submission
        return true
      }))
    _ = inflateOperation
    let pageArray = try XCTUnwrap(captured)
    XCTAssertEqual(
      pageArray.outputSegment(iova: 0x80_0000),
      Segment(iova: 0x80_0000, length: 4, deviceWrites: false))
    XCTAssertNil(pageArray.outputSegment(iova: UInt64.max - 1))

    guard ledger.acknowledgeInflate(inflate), ledger.acknowledgeInflate(inflateOperation) else {
      return XCTFail("descriptor translation setup inflation was rejected")
    }
    var reportSubmission: VirtioBalloonPageReportSubmission?
    _ = ledger.submitPageReport(physicalAddresses: [0x30_0000, 0x31_0000], publish: { submission in
      reportSubmission = submission
      return true
    })
    XCTAssertEqual(
      try XCTUnwrap(reportSubmission).pageSegments(),
      [
        Segment(iova: 0x30_0000, length: 4096, deviceWrites: true),
        Segment(iova: 0x31_0000, length: 4096, deviceWrites: true),
      ])

    XCTAssertEqual(ledger.updateFreePageHintCommand(7), .start(7))
    var beginSubmission: VirtioBalloonHintSubmission?
    _ = ledger.beginFreePageHinting(publish: { submission in
      beginSubmission = submission
      return true
    })
    let begin = try XCTUnwrap(beginSubmission)
    XCTAssertEqual(begin.outputCommands, [7])
    XCTAssertEqual(
      begin.segments(commandIOVAs: [0x90_0000]),
      [Segment(iova: 0x90_0000, length: 4, deviceWrites: false)])
    XCTAssertNil(begin.segments(commandIOVAs: []))

    var hintSubmission: VirtioBalloonHintSubmission?
    _ = ledger.submitFreePageHints(physicalAddresses: [0x40_0000, 0x41_0000], publish: { submission in
      hintSubmission = submission
      return true
    })
    let hint = try XCTUnwrap(hintSubmission)
    XCTAssertEqual(hint.outputCommands, [])
    XCTAssertEqual(
      hint.segments(commandIOVAs: []),
      [
        Segment(iova: 0x40_0000, length: 4096, deviceWrites: true),
        Segment(iova: 0x41_0000, length: 4096, deviceWrites: true),
      ])
    XCTAssertNil(hint.segments(commandIOVAs: [0x90_0000]), "page chains carry no command storage")

    var finishSubmission: VirtioBalloonHintSubmission?
    _ = ledger.finishFreePageHinting(publish: { submission in
      finishSubmission = submission
      return true
    })
    let finish = try XCTUnwrap(finishSubmission)
    XCTAssertEqual(finish.outputCommands, [VirtioBalloonHintSubmission.stopCommand])
    XCTAssertEqual(
      finish.segments(commandIOVAs: [0x90_0000]),
      [Segment(iova: 0x90_0000, length: 4, deviceWrites: false)])

    var reporter = try XCTUnwrap(
      VirtioBalloonStatisticsReporter([
        VirtioBalloonStatistic(tag: VirtioBalloonStatisticTag.freeMemory, value: 1)
      ]))
    XCTAssertEqual(
      reporter.outputSegment(iova: 0xa0_0000),
      Segment(iova: 0xa0_0000, length: 10, deviceWrites: false))
    reporter.reset()
  }

  func testBalloonQueueOwnerIsFeatureGatedAndShapeChecked() throws {
    let features = VirtioBalloonFeature.mustTellHost | VirtioBalloonFeature.statisticsQueue
      | VirtioBalloonFeature.freePageHinting | VirtioBalloonFeature.pageReporting
    XCTAssertTrue(ownerExists(queue: .inflate, features: features, count: 8))
    XCTAssertTrue(ownerExists(queue: .statistics, features: features, count: 8))
    XCTAssertFalse(
      ownerExists(queue: .statistics, features: VirtioBalloonFeature.mustTellHost, count: 8))
    XCTAssertFalse(ownerExists(queue: .inflate, features: features, count: 3))

    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .inflate,
        segments: [Segment(iova: 0x10_0000, length: 8, deviceWrites: false)]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .inflate,
        segments: [Segment(iova: 0x10_0000, length: 6, deviceWrites: false)]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .statistics,
        segments: [Segment(iova: 0x10_0000, length: 20, deviceWrites: false)]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .statistics,
        segments: [Segment(iova: 0x10_0000, length: 10, deviceWrites: true)]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageReporting,
        segments: [Segment(iova: 0x20_0000, length: 4096, deviceWrites: true)]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageReporting,
        segments: [Segment(iova: 0x20_0000, length: 2048, deviceWrites: true)]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [Segment(iova: 0x30_0000, length: 4, deviceWrites: false)]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [
          Segment(iova: 0x30_0000, length: 1, deviceWrites: false),
          Segment(iova: 0x30_0001, length: 3, deviceWrites: false),
        ]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [
          Segment(iova: 0x30_0000, length: 1, deviceWrites: false),
          Segment(iova: 0x30_0001, length: 2, deviceWrites: false),
        ]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [Segment(iova: 0x40_0000, length: 8192, deviceWrites: true)]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [
          Segment(iova: 0x30_0000, length: 4, deviceWrites: false),
          Segment(iova: 0x40_0000, length: 4096, deviceWrites: true),
        ]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [Segment(iova: 0x40_0001, length: 4096, deviceWrites: true)]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [
          Segment(iova: 0x40_0000, length: 4096, deviceWrites: true),
          Segment(iova: 0x40_1000, length: 4096, deviceWrites: true),
        ]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageHinting,
        segments: [
          Segment(iova: 0x40_0000, length: 8192, deviceWrites: true),
          Segment(iova: 0x40_1000, length: 4096, deviceWrites: true),
        ]))
    XCTAssertFalse(
      VirtioBalloonQueueOwner.accepts(
        queue: .freePageReporting,
        segments: [
          Segment(iova: 0x40_0000, length: 8192, deviceWrites: true),
          Segment(iova: 0x40_1000, length: 4096, deviceWrites: true),
        ]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .inflate,
        segments: [
          Segment(iova: 0x10_0000, length: 2, deviceWrites: false),
          Segment(iova: 0x10_0002, length: 2, deviceWrites: false),
        ]))
    XCTAssertTrue(
      VirtioBalloonQueueOwner.accepts(
        queue: .statistics,
        segments: [
          Segment(iova: 0x10_0000, length: 4, deviceWrites: false),
          Segment(iova: 0x10_0004, length: 6, deviceWrites: false),
        ]))
  }

  func testInflatePublicationCompletionAcknowledgementAndPinRelease() throws {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    var owner = makeOwner(
      queue: .inflate, features: VirtioBalloonFeature.mustTellHost, count: 8)
    var output = [UInt8](repeating: 0, count: 8)
    var descriptors: [Segment] = []
    var descriptorFlags: [UInt16] = []
    var heads: [UInt16] = []
    var publishedIndex: UInt16 = 0

    let operation = try XCTUnwrap(
      publishBalloonInflate(
        ledger: &ledger, queue: &owner,
        physicalAddresses: [0x1_0000, 0x2_4000], outputIOVA: 0x80_0000,
        writeByte: { output[$0] = $1 },
        descriptor: { _, iova, length, flags, _ in
          descriptors.append(Segment(iova: iova, length: length, deviceWrites: flags & 2 != 0))
          descriptorFlags.append(flags)
        },
        available: { _, head in heads.append(head) },
        publish: { publishedIndex = $0 }))

    XCTAssertEqual(output, [0x10, 0, 0, 0, 0x24, 0, 0, 0])
    XCTAssertEqual(
      descriptors, [Segment(iova: 0x80_0000, length: 8, deviceWrites: false)])
    XCTAssertEqual(descriptorFlags, [0])
    XCTAssertEqual(publishedIndex, 1)
    XCTAssertEqual(owner.livePinGroupCount, 1)

    XCTAssertNil(owner.release(cookie: operation.rawValue) { true })
    let head = try XCTUnwrap(heads.first)
    XCTAssertEqual(
      owner.poll(
        acquire: { publishedIndex }, head: { _ in UInt32(head) }, written: { _ in 0 }),
      VirtioBalloonQueueCompletion(cookie: operation.rawValue, written: 0))
    XCTAssertTrue(
      acknowledgeBalloonOperation(
        ledger: &ledger, queue: .inflate, cookie: operation.rawValue))
    XCTAssertEqual(ledger.actual, 2)
    XCTAssertNil(owner.release(cookie: operation.rawValue) { false })
    XCTAssertEqual(owner.release(cookie: operation.rawValue) { true }, 0)
    XCTAssertEqual(owner.livePinGroupCount, 0)
  }

  func testDeflatePublicationUsesDeflateQueueAndExactOperation() throws {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    var inflateOwner = makeOwner(
      queue: .inflate, features: VirtioBalloonFeature.mustTellHost, count: 8)
    var deflateOwner = makeOwner(
      queue: .deflate, features: VirtioBalloonFeature.mustTellHost, count: 8)
    var bytes = [UInt8](repeating: 0, count: 4)
    let inflate = try XCTUnwrap(
      publishBalloonInflate(
        ledger: &ledger, queue: &inflateOwner, physicalAddresses: [0x30_0000],
        outputIOVA: 0x80_0000, writeByte: { bytes[$0] = $1 },
        descriptor: { _, _, _, _, _ in }, available: { _, _ in }, publish: { _ in }))
    XCTAssertTrue(ledger.acknowledgeInflate(inflate))

    var deflateHead: UInt16?
    var deflateIndex: UInt16 = 0
    var length: UInt32?
    let deflate = try XCTUnwrap(
      publishBalloonDeflate(
        ledger: &ledger, queue: &deflateOwner, physicalAddresses: [0x30_0000],
        outputIOVA: 0x81_0000, writeByte: { bytes[$0] = $1 },
        descriptor: { _, iova, bytes, flags, _ in
          XCTAssertEqual(iova, 0x81_0000)
          XCTAssertEqual(flags, 0)
          length = bytes
        },
        available: { _, head in deflateHead = head }, publish: { deflateIndex = $0 }))
    XCTAssertEqual(length, 4)
    XCTAssertEqual(bytes, [0, 3, 0, 0])
    XCTAssertFalse(ledger.mayUse(physicalAddress: 0x30_0000))

    let head = try XCTUnwrap(deflateHead)
    XCTAssertEqual(
      deflateOwner.poll(
        acquire: { deflateIndex }, head: { _ in UInt32(head) }, written: { _ in 0 }),
      VirtioBalloonQueueCompletion(cookie: deflate.rawValue, written: 0))
    XCTAssertFalse(
      acknowledgeBalloonOperation(
        ledger: &ledger, queue: .inflate, cookie: deflate.rawValue))
    XCTAssertTrue(
      acknowledgeBalloonOperation(
        ledger: &ledger, queue: .deflate, cookie: deflate.rawValue))
    XCTAssertEqual(ledger.actual, 0)
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x30_0000))
    XCTAssertEqual(deflateOwner.release(cookie: deflate.rawValue) { true }, 0)
  }

  func testFailedQueuePublicationRollsInflateBackWithoutCookie() throws {
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    var owner = makeOwner(
      queue: .inflate, features: VirtioBalloonFeature.mustTellHost, count: 1)
    XCTAssertNotNil(
      publishBalloonInflate(
        ledger: &ledger, queue: &owner, physicalAddresses: [0x40_0000],
        outputIOVA: 0x80_0000, writeByte: { _, _ in },
        descriptor: { _, _, _, _, _ in }, available: { _, _ in }, publish: { _ in }))
    XCTAssertEqual(owner.livePinGroupCount, 1)

    XCTAssertNil(
      publishBalloonInflate(
        ledger: &ledger, queue: &owner, physicalAddresses: [0x41_0000],
        outputIOVA: 0x81_0000, writeByte: { _, _ in },
        descriptor: { _, _, _, _, _ in }, available: { _, _ in }, publish: { _ in }))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x41_0000))
    XCTAssertEqual(ledger.adjustmentTowardTarget(2), .inflate(1))
    XCTAssertEqual(owner.livePinGroupCount, 1)
  }

  func testReportPublicationRetiresWholePagePinGroupAfterDrain() throws {
    var ledger = VirtioBalloonLedger(mustTellHost: true, pageReporting: true)
    var owner = makeOwner(
      queue: .freePageReporting,
      features: VirtioBalloonFeature.mustTellHost | VirtioBalloonFeature.pageReporting,
      count: 8)
    var descriptorShapes: [(length: UInt32, flags: UInt16)] = []
    var heads: [UInt16] = []
    var usedIndex: UInt16 = 0

    let report = try XCTUnwrap(
      publishBalloonPageReport(
        ledger: &ledger, queue: &owner,
        physicalAddresses: [0x50_0000, 0x51_0000],
        descriptor: { _, _, length, flags, _ in descriptorShapes.append((length, flags)) },
        available: { _, head in heads.append(head) },
        publish: { usedIndex = $0 }))
    XCTAssertEqual(descriptorShapes.map { "\($0.length):\($0.flags)" }, ["4096:3", "4096:2"])
    XCTAssertEqual(owner.livePinGroupCount, 1)

    let head = try XCTUnwrap(heads.first)
    XCTAssertEqual(
      owner.poll(
        acquire: { usedIndex }, head: { _ in UInt32(head) }, written: { _ in 8192 }),
      VirtioBalloonQueueCompletion(cookie: report.rawValue, written: 8192))
    XCTAssertTrue(
      acknowledgeBalloonOperation(
        ledger: &ledger, queue: .freePageReporting, cookie: report.rawValue))
    XCTAssertNil(owner.release(cookie: report.rawValue) { false })
    XCTAssertEqual(owner.release(cookie: report.rawValue) { true }, 8192)
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x50_0000))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x51_0000))
  }

  func testHintPublicationSeparatesCommandsAndPagesAndStopsDrainFirst() throws {
    var ledger = VirtioBalloonLedger(mustTellHost: true, freePageHinting: true)
    var owner = makeOwner(
      queue: .freePageHinting,
      features: VirtioBalloonFeature.mustTellHost | VirtioBalloonFeature.freePageHinting,
      count: 8)
    XCTAssertEqual(ledger.updateFreePageHintCommand(7), .start(7))
    var commandBytes = [UInt8](repeating: 0xff, count: 8)
    var shapes: [(length: UInt32, flags: UInt16)] = []
    var submissions = 0

    XCTAssertNil(
      publishBalloonFreePageHints(
        ledger: &ledger, queue: &owner,
        physicalAddresses: [0x60_0000], cookie: 44,
        descriptor: { _, _, _, _, _ in }, available: { _, _ in }, publish: { _ in }),
      "a page chain before the round marker is not part of the hint stream")

    let begin = try XCTUnwrap(
      beginBalloonFreePageHinting(
        ledger: &ledger, queue: &owner,
        commandIOVA: 0x90_0000, cookie: 43,
        writeByte: { commandBytes[$0] = $1 },
        descriptor: { _, _, length, flags, _ in shapes.append((length, flags)) },
        available: { _, _ in }, publish: { _ in submissions += 1 }))
    XCTAssertEqual(begin.outputCommands, [7])
    XCTAssertEqual(Array(commandBytes.prefix(4)), [7, 0, 0, 0])
    XCTAssertEqual(shapes.map { "\($0.length):\($0.flags)" }, ["4:0"])
    XCTAssertEqual(submissions, 1)

    shapes.removeAll()
    let batch = try XCTUnwrap(
      publishBalloonFreePageHints(
        ledger: &ledger, queue: &owner,
        physicalAddresses: [0x60_0000, 0x61_0000], cookie: 44,
        descriptor: { _, _, length, flags, _ in shapes.append((length, flags)) },
        available: { _, _ in }, publish: { _ in submissions += 1 }))
    XCTAssertEqual(batch.outputCommands, [])
    XCTAssertEqual(shapes.map { "\($0.length):\($0.flags)" }, ["4096:3", "4096:2"])
    XCTAssertEqual(submissions, 2)

    shapes.removeAll()
    let finish = try XCTUnwrap(
      finishBalloonFreePageHinting(
        ledger: &ledger, queue: &owner, commandIOVA: 0x90_1000, cookie: 45,
        writeByte: { commandBytes[4 + $0] = $1 },
        descriptor: { _, _, length, flags, _ in shapes.append((length, flags)) },
        available: { _, _ in }, publish: { _ in submissions += 1 }))
    XCTAssertEqual(finish.outputCommands, [VirtioBalloonHintSubmission.stopCommand])
    XCTAssertEqual(Array(commandBytes[4..<8]), [0, 0, 0, 0])
    XCTAssertEqual(shapes.map { "\($0.length):\($0.flags)" }, ["4:0"])
    XCTAssertEqual(submissions, 3)
    XCTAssertEqual(owner.livePinGroupCount, 3)
    XCTAssertFalse(
      acknowledgeBalloonOperation(ledger: &ledger, queue: .freePageHinting, cookie: 44))

    owner.stop()
    XCTAssertNil(owner.release(cookie: 44) { false })
    XCTAssertEqual(owner.release(cookie: 43) { true }, 0)
    XCTAssertEqual(owner.release(cookie: 44) { true }, 0)
    XCTAssertEqual(owner.release(cookie: 45) { true }, 0)
    XCTAssertEqual(owner.livePinGroupCount, 0)
  }

  func testStatisticsPublicationAndReplacementUseDistinctPinCookies() throws {
    var reporter = try XCTUnwrap(
      VirtioBalloonStatisticsReporter([
        VirtioBalloonStatistic(tag: VirtioBalloonStatisticTag.freeMemory, value: 123)
      ]))
    var owner = makeOwner(
      queue: .statistics,
      features: VirtioBalloonFeature.mustTellHost | VirtioBalloonFeature.statisticsQueue,
      count: 8)
    var ledger = VirtioBalloonLedger(mustTellHost: true)
    var output = [UInt8](repeating: 0, count: 10)
    var shapes: [(length: UInt32, flags: UInt16)] = []
    var heads: [UInt16] = []
    var usedIndex: UInt16 = 0

    XCTAssertTrue(
      publishBalloonStatistics(
        reporter: &reporter, queue: &owner, outputIOVA: 0xa0_0000, cookie: 91,
        writeByte: { output[$0] = $1 },
        descriptor: { _, _, length, flags, _ in shapes.append((length, flags)) },
        available: { _, head in heads.append(head) }, publish: { usedIndex = $0 }))
    XCTAssertEqual(shapes.map { "\($0.length):\($0.flags)" }, ["10:0"])
    XCTAssertEqual(output[0], UInt8(VirtioBalloonStatisticTag.freeMemory & 0xff))
    XCTAssertEqual(output[2], 123)

    let head = try XCTUnwrap(heads.first)
    XCTAssertEqual(
      owner.poll(acquire: { usedIndex }, head: { _ in UInt32(head) }, written: { _ in 0 }),
      VirtioBalloonQueueCompletion(cookie: 91, written: 0))
    XCTAssertTrue(
      republishBalloonStatistics(
        reporter: &reporter, queue: &owner, outputIOVA: 0xa1_0000, cookie: 92,
        writeByte: { output[$0] = $1 },
        descriptor: { _, iova, length, flags, _ in
          XCTAssertEqual(iova, 0xa1_0000)
          shapes.append((length, flags))
        },
        available: { _, _ in }, publish: { _ in }))
    XCTAssertEqual(shapes.map { "\($0.length):\($0.flags)" }, ["10:0", "10:0"])
    XCTAssertFalse(
      acknowledgeBalloonOperation(ledger: &ledger, queue: .statistics, cookie: 91))
    XCTAssertEqual(owner.release(cookie: 91) { true }, 0)
    owner.stop()
    XCTAssertEqual(owner.release(cookie: 92) { true }, 0)
  }

  func testBalloonCompletionsMayRetirePinsOutOfOrder() throws {
    var owner = makeOwner(
      queue: .inflate, features: VirtioBalloonFeature.mustTellHost, count: 8)
    var heads: [UInt64: UInt16] = [:]
    XCTAssertFalse(postPFN(owner: &owner, cookie: 0, heads: &heads), "zero is not a pin-group identity")
    XCTAssertTrue(postPFN(owner: &owner, cookie: 1, heads: &heads))
    XCTAssertTrue(postPFN(owner: &owner, cookie: 2, heads: &heads))
    XCTAssertFalse(
      postPFN(owner: &owner, cookie: 2, heads: &heads),
      "a live pin-group cookie cannot identify two grants")
    let first = try XCTUnwrap(heads[1])
    let second = try XCTUnwrap(heads[2])
    var usedHeads = [UInt32](repeating: 0, count: 8)
    var usedIndex: UInt16 = 0

    usedHeads[0] = UInt32(second)
    usedIndex = 1
    XCTAssertEqual(
      owner.poll(acquire: { usedIndex }, head: { usedHeads[$0] }, written: { _ in 0 }),
      VirtioBalloonQueueCompletion(cookie: 2, written: 0))
    XCTAssertNil(owner.release(cookie: 1) { true })
    XCTAssertEqual(owner.release(cookie: 2) { true }, 0)

    usedHeads[1] = UInt32(first)
    usedIndex = 2
    XCTAssertEqual(
      owner.poll(acquire: { usedIndex }, head: { usedHeads[$0] }, written: { _ in 0 }),
      VirtioBalloonQueueCompletion(cookie: 1, written: 0))
    XCTAssertEqual(owner.release(cookie: 1) { true }, 0)
    XCTAssertEqual(owner.livePinGroupCount, 0)
    XCTAssertTrue(
      postPFN(owner: &owner, cookie: 2, heads: &heads),
      "a drained and retired cookie may name a later distinct pin group")
    owner.stop()
    XCTAssertEqual(owner.release(cookie: 2) { true }, 0)
  }

  func testUnknownBalloonCompletionPoisonsQueueButRetainsPins() throws {
    var owner = makeOwner(
      queue: .inflate, features: VirtioBalloonFeature.mustTellHost, count: 8)
    var heads: [UInt64: UInt16] = [:]
    XCTAssertTrue(postPFN(owner: &owner, cookie: 1, heads: &heads))
    XCTAssertTrue(postPFN(owner: &owner, cookie: 2, heads: &heads))
    let first = try XCTUnwrap(heads[1])
    var usedIndex: UInt16 = 1
    XCTAssertEqual(
      owner.poll(acquire: { usedIndex }, head: { _ in UInt32(first) }, written: { _ in 0 }),
      VirtioBalloonQueueCompletion(cookie: 1, written: 0))
    XCTAssertEqual(owner.release(cookie: 1) { true }, 0)

    usedIndex &+= 1
    XCTAssertNil(
      owner.poll(acquire: { usedIndex }, head: { _ in UInt32(first) }, written: { _ in 0 }))
    XCTAssertTrue(owner.broken)
    XCTAssertNil(owner.release(cookie: 2) { false })
    XCTAssertEqual(owner.release(cookie: 2) { true }, 0)
    XCTAssertEqual(owner.livePinGroupCount, 0)
  }

  private static func nanoseconds() -> UInt64 {
    var timespec = timespec()
    clock_gettime(CLOCK_MONOTONIC, &timespec)
    return UInt64(timespec.tv_sec) * 1_000_000_000 + UInt64(timespec.tv_nsec)
  }
}
