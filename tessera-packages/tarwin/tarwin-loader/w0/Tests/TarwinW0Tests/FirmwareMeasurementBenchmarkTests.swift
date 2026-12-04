import Foundation
import TarwinBoot
import XCTest

@testable import TarwinW0Verify

// Scale benchmark for W1 firmware-measurement verification (Tarwin.md
// measured boot): the handed-off event log grows with the machine's boot
// history, so admitting one boot set must stay a constant number of linear
// passes over the log — one ordered scan plus one replay per compared
// register — never a rescan of the log per event or per digest. Bounds are
// measured as the best of several repetitions and set orders of magnitude
// above linear cost yet far below any per-event rescan.

private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

private func le32(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func specHeader() -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + le32(0) + [0, 2, 0, 2] + le32(1)
    + [11, 0, 32, 0, 0]
  return le32(0) + le32(3) + [UInt8](repeating: 0, count: 20)
    + le32(UInt32(spec.count)) + spec
}

private func event(
  _ pcr: UInt32, _ label: String, digest: [UInt8], type: UInt32 = 13
) -> [UInt8] {
  le32(pcr) + le32(type) + le32(1) + [11, 0] + digest
    + le32(UInt32(label.utf8.count)) + label.utf8
}

/// A valid crypto-agile log carrying `filler` firmware events ahead of the
/// exact ordered boot-set and boot-configuration measurements. The filler
/// spreads over banks 5, 8, 9 and 10 — as real firmware history does — so
/// each compared and replayed register extends hundreds of distinct digests
/// and a register replay is real hashing work over the log's events. Only
/// the two labelled measurements carry their banks' exact evidence digests.
private func scaledLog(
  filler: Int, archiveDigest: [UInt8], configurationDigest: [UInt8]
) -> [UInt8] {
  var log = specHeader()
  let banks: [UInt32] = [5, 8, 9, 10]
  for index in 0..<filler {
    var digest = [UInt8](repeating: 0, count: 32)
    for byte in 0..<4 {
      digest[byte] = UInt8(truncatingIfNeeded: index >> (byte * 8))
      digest[31 - byte] = UInt8(truncatingIfNeeded: (index &* 31 &+ byte) >> (byte * 2))
    }
    log += event(banks[index % banks.count], "firmware", digest: digest)
  }
  return log
    + event(8, "Tarwin boot set", digest: archiveDigest)
    + event(9, "Tarwin boot configuration", digest: configurationDigest)
}

private func livePCRReader(for log: [UInt8]) -> (UInt8) -> InlineArray<32, UInt8>? {
  let zero = InlineArray<32, UInt8>(repeating: 0)
  var values: [UInt8: InlineArray<32, UInt8>] = [:]
  for index in [UInt8(8), UInt8(9)] {
    log.withUnsafeBytes { bytes in
      if let replayed = replayMeasuredPCR(bytes, index: index, initial: zero) {
        values[index] = replayed
      }
    }
  }
  return { values[$0] }
}

final class FirmwareMeasurementBenchmarkTests: XCTestCase {
  private func verify(_ log: [UInt8], archive: InlineArray<32, UInt8>,
    configuration: InlineArray<32, UInt8>) -> Bool
  {
    log.withUnsafeBytes { bytes in
      guard case .success = verifyW1FirmwareMeasurements(
        log: bytes, archiveSHA256: archive, configurationSHA256: configuration,
        readPCR: livePCRReader(for: log))
      else { return false }
      return true
    }
  }

  func testVerificationIsLinearAtLargeLogScale() throws {
    let archive = InlineArray<32, UInt8>(repeating: 1)
    let configuration = InlineArray<32, UInt8>(repeating: 2)
    let archiveBytes = withUnsafeBytes(of: archive) { Array($0) }
    let configurationBytes = withUnsafeBytes(of: configuration) { Array($0) }

    // 8,192 filler events make the log close to half a megabyte. A verifier
    // that rescans the log for every event or re-replays it per digest
    // hashes gigabytes here; the exact single scan plus three register
    // replays is a few linear passes.
    let small = scaledLog(
      filler: 64, archiveDigest: archiveBytes, configurationDigest: configurationBytes)
    let large = scaledLog(
      filler: 8_192, archiveDigest: archiveBytes, configurationDigest: configurationBytes)

    XCTAssertTrue(verify(small, archive: archive, configuration: configuration))
    XCTAssertTrue(verify(large, archive: archive, configuration: configuration))

    let largeBest = bestOf(2) {
      XCTAssertTrue(verify(large, archive: archive, configuration: configuration))
    }
    // Even in an unoptimized shared-machine test run the linear passes are
    // milliseconds. Two seconds is the gate; a per-event rescanning
    // implementation re-hashes the whole log for every event — gigabytes
    // here — and is orders of magnitude beyond it.
    XCTAssertLessThan(largeBest, 2_000_000_000, "8k-event firmware measurement verification")
  }
}
