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

    var encoded = [UInt8](repeating: 0, count: 4)
    VirtioBalloonHintSubmission.encodeCommand(0x0102_0304) { encoded[$0] = $1 }
    XCTAssertEqual(encoded, [4, 3, 2, 1])

    guard
      let first = ledger.submitFreePageHints(
        physicalAddresses: [0x12_0000, high],
        publish: { submission in
          XCTAssertEqual(submission.outputCommands, [2])
          XCTAssertEqual(submission.outputByteCount, 4)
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
        XCTAssertEqual(submission.outputCommands, [4])
        return false
      }))
    XCTAssertTrue(ledger.mayUse(physicalAddress: 0x16_0000))

    guard
      let retry = ledger.submitFreePageHints(physicalAddresses: [0x16_0000], publish: { submission in
        XCTAssertEqual(submission.outputCommands, [4], "a failed first publication must not consume the command output")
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
    guard
      let finish = ledger.finishFreePageHinting(publish: { submission in
        XCTAssertEqual(submission.outputCommands, [7, VirtioBalloonHintSubmission.stopCommand])
        XCTAssertEqual(submission.outputByteCount, 8)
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

  private static func nanoseconds() -> UInt64 {
    var timespec = timespec()
    clock_gettime(CLOCK_MONOTONIC, &timespec)
    return UInt64(timespec.tv_sec) * 1_000_000_000 + UInt64(timespec.tv_nsec)
  }
}
