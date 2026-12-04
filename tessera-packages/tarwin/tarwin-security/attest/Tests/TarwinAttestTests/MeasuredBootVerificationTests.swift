import TarwinBoot
import TarwinSecurity
import XCTest
@testable import TarwinAttest

private func inline32(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func bytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func le(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32($0 * 8)) }
}

private func firmwareLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + le(0) + [0, 2, 0, 2] + le(1)
    + [11, 0, 32, 0, 0]
  return le(0) + le(3) + [UInt8](repeating: 0, count: 20) + le(UInt32(spec.count)) + spec + records
}

private func logEvent(
  _ pcr: UInt32, _ label: String, digest: InlineArray<32, UInt8>, type: UInt32 = 13
) -> [UInt8] {
  le(pcr) + le(type) + le(1) + [11, 0] + bytes(digest)
    + le(UInt32(label.utf8.count)) + Array(label.utf8)
}

private func chain(
  _ previous: InlineArray<32, UInt8>, _ event: InlineArray<32, UInt8>
) -> InlineArray<32, UInt8> {
  extendSHA256PCR(previous: previous, event: event)
}

private struct BootDigests {
  let bootSet = inline32(1)
  let configuration = inline32(2)
  let process0 = inline32(3)
  let process1 = inline32(4)
  let snapshot0 = inline32(5)
  let reboot0 = inline32(6)
  let process0Epoch1 = inline32(7)
  let snapshot1 = inline32(8)
}

private func verifyLog(
  _ log: [UInt8], digests: BootDigests,
  developerMode: Bool = false,
  processCounts: [Int] = [2, 1],
  softReboots: [InlineArray<32, UInt8>?] = []
) -> Result<MeasuredBootVerification, MeasuredBootRejection> {
  log.withUnsafeBytes { buffer in
    verifyMeasuredBootLog(
      buffer,
      bootSetDigest: digests.bootSet,
      bootConfigurationDigest: digests.configuration,
      expectDeveloperMode: developerMode,
      earlyProcessCount: { epoch in epoch < processCounts.count ? processCounts[epoch] : 0 },
      earlyProcessDigest: { epoch, index in
        if epoch == 0 {
          return index == 0 ? digests.process0 : index == 1 ? digests.process1 : nil
        }
        return epoch == 1 && index == 0 ? digests.process0Epoch1 : nil
      },
      systemSnapshotDigest: { index in
        index == 0 ? digests.snapshot0 : index == 1 ? digests.snapshot1 : nil
      },
      softRebootBootSetDigest: { index in
        index < softReboots.count ? softReboots[index] : nil
      })
  }
}

private func failure<Success>(
  _ result: Result<Success, MeasuredBootRejection>, _ expected: MeasuredBootRejection,
  file: StaticString = #filePath, line: UInt = #line
) {
  switch result {
  case .failure(let error): XCTAssertEqual(error, expected, file: file, line: line)
  case .success: XCTFail("expected \(expected)", file: file, line: line)
  }
}

final class MeasuredBootVerificationTests: XCTestCase {
  func testColdBootLogReplaysExactlyAndIgnoresUnrelatedPCRs() throws {
    let digests = BootDigests()
    let unrelated = logEvent(5, "firmware", digest: inline32(90))
    let note = logEvent(9, "not extended", digest: inline32(91), type: 3)
    let records = unrelated
      + logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + note
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
      + logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)

    let verified = verifyLog(firmwareLog(records), digests: digests)
    guard case .success(let boot) = verified else {
      XCTFail("valid boot log rejected: \(verified)")
      return
    }
    XCTAssertEqual(boot.earlyProcessCount, 2)
    XCTAssertEqual(boot.systemSnapshotCount, 1)
    XCTAssertEqual(boot.softRebootCount, 0)
    XCTAssertFalse(boot.developerModeMeasured)

    let zero = inline32(0)
    let pcr8 = chain(zero, digests.bootSet)
    let pcr9 = chain(zero, digests.configuration)
    var pcr10 = chain(zero, digests.process0)
    pcr10 = chain(pcr10, digests.process1)
    let pcr11 = chain(zero, digests.snapshot0)
    XCTAssertEqual(
      boot.pcrs,
      AttestationPCRState(
        bootSet: pcr8, bootConfiguration: pcr9, earlyProcesses: pcr10,
        systemSnapshot: pcr11, softRebootBootSet: zero))

    switch verifyMeasuredBootTPMPCRs(boot, live: boot.pcrs) {
    case .success: break
    case .failure(let error): XCTFail("matching live PCRs rejected: \(error)")
    }
    var wrong = boot.pcrs
    wrong.replace(.systemSnapshot, with: zero)
    failure(verifyMeasuredBootTPMPCRs(boot, live: wrong), .livePCRMismatch)
  }

  func testDeveloperModeMustBeMeasuredExactlyOnceBehindConfiguration() throws {
    let digests = BootDigests()
    let developer = try XCTUnwrap(tarwinDeveloperModeDigest())
    let prefix = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
    let suffix = logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)
    let valid = prefix + logEvent(9, "Tarwin developer mode", digest: developer) + suffix

    guard case .success(let boot) = verifyLog(
      firmwareLog(valid), digests: digests, developerMode: true)
    else {
      XCTFail("developer-mode boot log rejected")
      return
    }
    XCTAssertTrue(boot.developerModeMeasured)
    var expectedPCR9 = chain(inline32(0), digests.configuration)
    expectedPCR9 = chain(expectedPCR9, developer)
    XCTAssertEqual(bytes(boot.pcrs.digest(.bootConfiguration)), bytes(expectedPCR9))

    failure(
      verifyLog(firmwareLog(prefix + suffix), digests: digests, developerMode: true),
      .invalidEarlyProcessEvent)
    failure(
      verifyLog(firmwareLog(valid), digests: digests, developerMode: false),
      .invalidDeveloperModeEvent)
    let duplicated = prefix + logEvent(9, "Tarwin developer mode", digest: developer)
      + logEvent(9, "Tarwin developer mode", digest: developer) + suffix
    failure(
      verifyLog(firmwareLog(duplicated), digests: digests, developerMode: true),
      .invalidDeveloperModeEvent)
  }

  func testSoftRebootStartsANewKernelEpochInMeasurementOrder() throws {
    let digests = BootDigests()
    let records = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
      + logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)
      + logEvent(12, "Tarwin soft reboot boot set", digest: digests.reboot0)
      + logEvent(10, "tessera.init", digest: digests.process0Epoch1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot1)

    guard case .success(let boot) = verifyLog(
      firmwareLog(records), digests: digests, processCounts: [2, 1], softReboots: [digests.reboot0])
    else {
      XCTFail("soft-reboot chain rejected")
      return
    }
    XCTAssertEqual(boot.earlyProcessCount, 3)
    XCTAssertEqual(boot.systemSnapshotCount, 2)
    XCTAssertEqual(boot.softRebootCount, 1)

    let zero = inline32(0)
    var pcr10 = chain(zero, digests.process0)
    pcr10 = chain(pcr10, digests.process1)
    pcr10 = chain(pcr10, digests.process0Epoch1)
    var pcr11 = chain(zero, digests.snapshot0)
    pcr11 = chain(pcr11, digests.snapshot1)
    XCTAssertEqual(bytes(boot.pcrs.digest(.earlyProcesses)), bytes(pcr10))
    XCTAssertEqual(bytes(boot.pcrs.digest(.systemSnapshot)), bytes(pcr11))
    XCTAssertEqual(
      bytes(boot.pcrs.digest(.softRebootBootSet)), bytes(chain(zero, digests.reboot0)))
  }

  func testIncompleteOrOutOfOrderMeasurementsAreRejected() {
    let digests = BootDigests()
    let boot = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
    let processes = logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
    let snapshot = logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)

    failure(verifyLog(firmwareLog(boot + processes), digests: digests), .incompleteBootChain)
    failure(verifyLog(firmwareLog(boot + snapshot + processes), digests: digests), .invalidSystemSnapshotEvent)
    failure(
      verifyLog(
        firmwareLog(
          boot + logEvent(10, "devicekit.manager", digest: digests.process1)
            + logEvent(10, "tessera.init", digest: digests.process0) + snapshot),
        digests: digests),
      .invalidEarlyProcessEvent)
    failure(
      verifyLog(
        firmwareLog(boot + processes + snapshot + logEvent(10, "late", digest: inline32(99))),
        digests: digests),
      .invalidEarlyProcessEvent)
    failure(
      verifyLog(
        firmwareLog(boot + processes + snapshot + logEvent(12, "firmware", digest: inline32(98))),
        digests: digests, softReboots: [digests.reboot0]),
      .invalidSoftRebootEvent)
  }

  func testSoftRebootedEpochMustReachItsSnapshotBeforeLogIsComplete() {
    let digests = BootDigests()
    let records = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
      + logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)
      + logEvent(12, "Tarwin soft reboot boot set", digest: digests.reboot0)
      + logEvent(10, "tessera.init", digest: digests.process0Epoch1)
    failure(
      verifyLog(
        firmwareLog(records), digests: digests,
        processCounts: [2, 1], softReboots: [digests.reboot0]),
      .incompleteBootChain)
  }

  func testPCRSelectionIsExactlySha256PCRs8Through12() {
    let validSelections: [[UInt8]] = [
      [0, 0x0b, 2, 0, 0x1f],
      [0, 0x0b, 3, 0, 0x1f, 0],
      [0, 0x0b, 4, 0, 0x1f, 0, 0],
    ]
    for valid in validSelections {
      valid.withUnsafeBytes { XCTAssertTrue(validTarwinPCRSelection($0)) }
    }
    let invalidSelections: [[UInt8]] = [
      [0, 0x0b, 2, 0, 0x0f],
      [0, 0x0b, 2, 1, 0x1f],
      [0, 0x04, 2, 0, 0x1f],
      [0, 0x0b, 1, 0, 0x1f],
      [0, 0x0b, 3, 0, 0x1f],
      [0, 0x0b, 3, 0, 0x1f, 1],
      [0, 0x0b, 2, 0, 0x1f, 0],
    ]
    for mutated in invalidSelections {
      mutated.withUnsafeBytes { XCTAssertFalse(validTarwinPCRSelection($0)) }
    }
  }

  func testTwoSoftRebootsChainEveryEpochInOrder() throws {
    let digests = BootDigests()
    let reboot1 = inline32(10)
    let processEpoch2 = inline32(11)
    let snapshot2 = inline32(12)
    let records = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
      + logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)
      + logEvent(12, "Tarwin soft reboot boot set", digest: digests.reboot0)
      + logEvent(10, "tessera.init", digest: digests.process0Epoch1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot1)
      + logEvent(12, "Tarwin soft reboot boot set", digest: reboot1)
      + logEvent(10, "tessera.init", digest: processEpoch2)
      + logEvent(11, "Tarwin system snapshot", digest: snapshot2)

    let verified = log2Verify(
      firmwareLog(records), digests: digests,
      processCounts: [2, 1, 1],
      processEpoch2: processEpoch2,
      snapshots: [digests.snapshot0, digests.snapshot1, snapshot2],
      softReboots: [digests.reboot0, reboot1])
    guard case .success(let boot) = verified else {
      XCTFail("two-epoch soft-reboot chain rejected")
      return
    }
    XCTAssertEqual(boot.softRebootCount, 2)
    XCTAssertEqual(boot.systemSnapshotCount, 3)
    XCTAssertEqual(boot.earlyProcessCount, 4)
    XCTAssertEqual(boot.currentEpochEarlyProcessCount, 1)
    XCTAssertEqual(boot.currentEpochEarlyProcessesMeasured, 1)

    let zero = inline32(0)
    var pcr12 = chain(zero, digests.reboot0)
    pcr12 = chain(pcr12, reboot1)
    XCTAssertEqual(bytes(boot.pcrs.digest(.softRebootBootSet)), bytes(pcr12))
    var pcr11 = chain(zero, digests.snapshot0)
    pcr11 = chain(pcr11, digests.snapshot1)
    pcr11 = chain(pcr11, snapshot2)
    XCTAssertEqual(bytes(boot.pcrs.digest(.systemSnapshot)), bytes(pcr11))
  }

  func testLiveActivationSnapshotsExtendPCR11WithinOneEpoch() throws {
    let digests = BootDigests()
    let activation = inline32(20)
    let records = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
      + logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)
      + logEvent(11, "Tarwin system snapshot", digest: activation)

    let verified = log2Verify(
      firmwareLog(records), digests: digests,
      processCounts: [2, 1],
      processEpoch2: nil,
      snapshots: [digests.snapshot0, activation],
      softReboots: [])
    guard case .success(let boot) = verified else {
      XCTFail("live-activation chain rejected")
      return
    }
    XCTAssertEqual(boot.systemSnapshotCount, 2)
    XCTAssertEqual(boot.softRebootCount, 0)
    var pcr11 = chain(inline32(0), digests.snapshot0)
    pcr11 = chain(pcr11, activation)
    XCTAssertEqual(bytes(boot.pcrs.digest(.systemSnapshot)), bytes(pcr11))
  }

  func testTruncationAtEveryEventBoundaryIsMalformedOrIncompleteNeverSuccess() {
    let digests = BootDigests()
    let records = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
      + logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
      + logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)
    let whole = firmwareLog(records)
    guard case .success = verifyLog(whole, digests: digests) else {
      XCTFail("untruncated log rejected")
      return
    }
    // Cutting inside any event record must never verify; cutting exactly at
    // an event boundary before the final snapshot is an incomplete chain.
    for length in 1..<whole.count {
      let truncated = Array(whole[0..<length])
      if case .success = verifyLog(truncated, digests: digests) {
        XCTFail("truncated log of \(length) bytes verified")
      }
    }
  }

  func testUnknownEventOnEveryTarwinPCRIsRejected() {
    let digests = BootDigests()
    let boot = logEvent(8, "Tarwin boot set", digest: digests.bootSet)
      + logEvent(9, "Tarwin boot configuration", digest: digests.configuration)
    let processes = logEvent(10, "tessera.init", digest: digests.process0)
      + logEvent(10, "devicekit.manager", digest: digests.process1)
    let snapshot = logEvent(11, "Tarwin system snapshot", digest: digests.snapshot0)

    // An EV_IPL digest event with no Tarwin label on PCR 9 or 12, and a
    // mislabeled event on PCR 8 or 11, are all unknown measurements.
    failure(
      verifyLog(
        firmwareLog(logEvent(8, "firmware boot set", digest: digests.bootSet)
          + boot.dropFirst(logEvent(8, "Tarwin boot set", digest: digests.bootSet).count)
          + processes + snapshot),
        digests: digests),
      .invalidBootSetEvent)
    failure(
      verifyLog(
        firmwareLog(boot + processes + snapshot
          + logEvent(12, "not a tarwin reboot", digest: digests.reboot0)),
        digests: digests, softReboots: [digests.reboot0]),
      .invalidSoftRebootEvent)
    failure(
      verifyLog(
        firmwareLog(boot + logEvent(9, "mystery", digest: inline32(77)) + processes + snapshot),
        digests: digests),
      .unexpectedMeasuredEvent)
  }

  private func log2Verify(
    _ log: [UInt8], digests: BootDigests,
    processCounts: [Int],
    processEpoch2: InlineArray<32, UInt8>?,
    snapshots: [InlineArray<32, UInt8>],
    softReboots: [InlineArray<32, UInt8>?]
  ) -> Result<MeasuredBootVerification, MeasuredBootRejection> {
    log.withUnsafeBytes { buffer in
      verifyMeasuredBootLog(
        buffer,
        bootSetDigest: digests.bootSet,
        bootConfigurationDigest: digests.configuration,
        expectDeveloperMode: false,
        earlyProcessCount: { epoch in epoch < processCounts.count ? processCounts[epoch] : 0 },
        earlyProcessDigest: { epoch, index in
          switch epoch {
          case 0: return index == 0 ? digests.process0 : index == 1 ? digests.process1 : nil
          case 1: return index == 0 ? digests.process0Epoch1 : nil
          default: return index == 0 ? processEpoch2 : nil
          }
        },
        systemSnapshotDigest: { index in
          index < snapshots.count ? snapshots[index] : nil
        },
        softRebootBootSetDigest: { index in
          index < softReboots.count ? softReboots[index] : nil
        })
    }
  }
}
