import XCTest

@testable import TarwinSecurity

func revocationTrain(_ year: UInt8, _ month: UInt8, _ week: UInt8) -> TarwinTrainVersion {
  TarwinTrainVersion(year: year, month: month, week: week)!
}

final class RevocationTests: XCTestCase {
  private func id(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) -> RevokedBuildIdentifier {
    RevokedBuildIdentifier(w0: a, w1: b, w2: c, w3: d)
  }

  func testSortedLookupFindsOnlyListedIdentifiers() {
    let entries = [id(1, 0, 0, 0), id(2, 0, 0, 0), id(3, 0, 0, 0), id(4, 0, 0, 0)]
    let list = RevocationList(train: revocationTrain(26, 11, 1), buildIdentifiers: entries, serials: [])
    XCTAssertNotNil(list)
    XCTAssertTrue(list!.buildIdentifierRevoked(id(1, 0, 0, 0)))
    XCTAssertTrue(list!.buildIdentifierRevoked(id(4, 0, 0, 0)))
    XCTAssertFalse(list!.buildIdentifierRevoked(id(5, 0, 0, 0)))
    XCTAssertFalse(list!.buildIdentifierRevoked(id(0, 0, 0, 0)))
  }

  func testMalformedOrderOrDuplicatesRejected() {
    XCTAssertNil(
      RevocationList(
        train: revocationTrain(26, 11, 1), buildIdentifiers: [id(2, 0, 0, 0), id(1, 0, 0, 0)], serials: []))
    XCTAssertNil(
      RevocationList(
        train: revocationTrain(26, 11, 1), buildIdentifiers: [id(1, 0, 0, 0), id(1, 0, 0, 0)], serials: []))
  }

  func testSerialLookupIsNamespacedByRole() {
    let dev = RevokedSerial(role: .developer, bytes: [1, 2, 3])!
    let rel = RevokedSerial(role: .release, bytes: [1, 2, 3])!
    let list = RevocationList(train: revocationTrain(26, 11, 1), buildIdentifiers: [], serials: [rel])!
    XCTAssertTrue(list.serialRevoked(rel))
    XCTAssertFalse(list.serialRevoked(dev))
    XCTAssertNil(RevokedSerial(role: .device, bytes: [UInt8](repeating: 0, count: 21)))
    XCTAssertNil(RevokedSerial(role: .device, bytes: []))
  }

  func testDirectSerialLookupFollowsCanonicalLengthAndByteOrder() {
    let serials = [
      RevokedSerial(role: .release, bytes: [2])!,
      RevokedSerial(role: .release, bytes: [1, 0])!,
      RevokedSerial(role: .device, bytes: [1])!,
      RevokedSerial(role: .device, bytes: [0xff])!,
    ]
    let list = RevocationList(train: revocationTrain(26, 11, 1), buildIdentifiers: [], serials: serials)!
    func lookup(_ role: SigningRole, _ bytes: [UInt8]) -> Bool {
      bytes.withUnsafeBytes { list.serialRevoked(role: role, serialBytes: $0) }
    }
    XCTAssertTrue(lookup(.release, [2]))
    XCTAssertTrue(lookup(.release, [1, 0]))
    XCTAssertTrue(lookup(.device, [1]))
    XCTAssertTrue(lookup(.device, [0xff]))
    XCTAssertFalse(lookup(.release, [1]))
    XCTAssertFalse(lookup(.release, [2, 0]))
    XCTAssertFalse(lookup(.developer, [1]))
    XCTAssertFalse(lookup(.device, []))
    XCTAssertFalse(lookup(.device, [UInt8](repeating: 0, count: 21)))
  }

  func testInstallRequiresMonotoneSuperset() {
    let base = RevocationList(train: revocationTrain(26, 11, 1), buildIdentifiers: [id(1, 0, 0, 0)], serials: [])!
    var installed = InstalledRevocations(initial: base)
    // A growth update for a later train installs.
    let grown = RevocationList(
      train: revocationTrain(26, 11, 2), buildIdentifiers: [id(1, 0, 0, 0), id(2, 0, 0, 0)], serials: [])!
    XCTAssertTrue(installed.install(update: grown))
    XCTAssertEqual(installed.current.train, revocationTrain(26, 11, 2))
    // A shrink never installs, even on a later train.
    let shrunk = RevocationList(train: revocationTrain(26, 11, 3), buildIdentifiers: [id(2, 0, 0, 0)], serials: [])!
    XCTAssertFalse(installed.install(update: shrunk))
    XCTAssertEqual(installed.current.train, revocationTrain(26, 11, 2))
    // An older train never installs.
    let older = RevocationList(
      train: revocationTrain(26, 11, 1), buildIdentifiers: [id(1, 0, 0, 0), id(2, 0, 0, 0)], serials: [])!
    XCTAssertFalse(installed.install(update: older))
  }

  func testAdmissionRevokedByImageOrAnyChainSerial() {
    let serial = RevokedSerial(role: .release, bytes: [9])!
    let list = RevocationList(
      train: revocationTrain(26, 11, 1), buildIdentifiers: [id(7, 0, 0, 0)], serials: [serial])!
    // Image build identifier hit.
    XCTAssertTrue(
      admissionRevoked(buildIdentifier: id(7, 0, 0, 0), chainSerials: [], revocations: list))
    // Any chain certificate hit, not just the leaf.
    let leaf = RevokedSerial(role: .release, bytes: [1])!
    XCTAssertTrue(
      admissionRevoked(
        buildIdentifier: id(1, 0, 0, 0), chainSerials: [leaf, serial], revocations: list))
    // Clean image passes.
    XCTAssertFalse(
      admissionRevoked(
        buildIdentifier: id(1, 0, 0, 0), chainSerials: [leaf], revocations: list))
  }

  func testBuildIdentifierFromBytesRequiresExactLength() {
    var bytes = [UInt8](repeating: 0xAB, count: 32)
    bytes.withUnsafeBytes { buf in
      XCTAssertNotNil(RevokedBuildIdentifier(bytes: buf))
    }
    var short = [UInt8](repeating: 0, count: 31)
    short.withUnsafeBytes { buf in
      XCTAssertNil(RevokedBuildIdentifier(bytes: buf))
    }
  }
}
