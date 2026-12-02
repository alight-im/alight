import TarwinDeviceKit
import XCTest

final class DeviceKitFirmwareTests: XCTestCase {
  private func digest(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) -> FirmwareDigest {
    FirmwareDigest(words: (a, b, c, d))
  }

  private var evidence: [FirmwareResourceEvidence] {
    [
      FirmwareResourceEvidence(path: "firmware/nic.bin", expected: digest(1, 2, 3, 4)),
      FirmwareResourceEvidence(path: "firmware/nic-patch.bin", expected: digest(5, 6, 7, 8)),
    ]
  }

  func testDigestInitRequiresExactly32Bytes() {
    XCTAssertNil(FirmwareDigest(bytes: []))
    XCTAssertNil(FirmwareDigest(bytes: [UInt8](repeating: 0, count: 31)))
    XCTAssertNil(FirmwareDigest(bytes: [UInt8](repeating: 0, count: 33)))
    let bytes = [UInt8](repeating: 0xab, count: 32)
    XCTAssertEqual(FirmwareDigest(bytes: bytes), FirmwareDigest(words: (
      0xabababababababab, 0xabababababababab, 0xabababababababab, 0xabababababababab)))
  }

  func testMatchingMeasurementGrantsSealedReadOnlyMemory() {
    let measurement = FirmwareMeasurement(measured: digest(1, 2, 3, 4), byteCount: 4096)
    guard case .grant(let grant) = evaluateFirmwareRequest(
      name: "firmware/nic.bin", evidence: evidence, measurement: measurement)
    else {
      return XCTFail("matching firmware must be granted")
    }
    XCTAssertEqual(grant.shape, .sealedReadOnly)
    XCTAssertEqual(grant.digest, digest(1, 2, 3, 4))
    XCTAssertEqual(grant.byteCount, 4096)
  }

  func testUndeclaredNameIsRefused() {
    let measurement = FirmwareMeasurement(measured: digest(1, 2, 3, 4), byteCount: 4096)
    XCTAssertEqual(
      evaluateFirmwareRequest(name: "firmware/other.bin", evidence: evidence, measurement: measurement),
      .refuse(.undeclared))
    // A prefix or superstring of a declared path is not that resource: paths
    // are opaque exact keys, never interpreted.
    XCTAssertEqual(
      evaluateFirmwareRequest(name: "firmware/nic", evidence: evidence, measurement: measurement),
      .refuse(.undeclared))
    XCTAssertEqual(
      evaluateFirmwareRequest(name: "firmware/nic.bin/..", evidence: evidence, measurement: measurement),
      .refuse(.undeclared))
  }

  func testMissingBytesAreRefusedAsMissing() {
    XCTAssertEqual(
      evaluateFirmwareRequest(name: "firmware/nic.bin", evidence: evidence, measurement: nil),
      .refuse(.missing))
  }

  func testHashMismatchIsRefused() {
    let measurement = FirmwareMeasurement(measured: digest(9, 9, 9, 9), byteCount: 4096)
    XCTAssertEqual(
      evaluateFirmwareRequest(name: "firmware/nic.bin", evidence: evidence, measurement: measurement),
      .refuse(.hashMismatch))
  }

  func testDigestOfSiblingResourceDoesNotMatch() {
    // The bytes of nic-patch.bin must not be handed out under nic.bin's
    // name even though both live in the same package.
    let measurement = FirmwareMeasurement(measured: digest(5, 6, 7, 8), byteCount: 128)
    XCTAssertEqual(
      evaluateFirmwareRequest(name: "firmware/nic.bin", evidence: evidence, measurement: measurement),
      .refuse(.hashMismatch))
    guard case .grant = evaluateFirmwareRequest(
      name: "firmware/nic-patch.bin", evidence: evidence, measurement: measurement)
    else {
      return XCTFail("the patch image matches its own declaration")
    }
  }

  func testEmptyImageIsRefused() {
    let measurement = FirmwareMeasurement(measured: digest(1, 2, 3, 4), byteCount: 0)
    XCTAssertEqual(
      evaluateFirmwareRequest(name: "firmware/nic.bin", evidence: evidence, measurement: measurement),
      .refuse(.empty))
  }
}
