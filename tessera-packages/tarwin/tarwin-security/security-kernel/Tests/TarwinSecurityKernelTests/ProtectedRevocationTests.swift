import Foundation
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

/// Canonical TRV1 members for protected-storage tests. Build identifiers
/// increase in their first little-endian 64-bit lane; serials use role zero,
/// length four and an increasing first serial byte, so both inputs already
/// satisfy the wire writer's strict canonical-order proof.
private func revocationTestWire(
  week: UInt8, buildCount: Int, serialValues: [UInt8]
) -> [UInt8]? {
  guard let train = TarwinTrainVersion(year: 26, month: 1, week: week),
    let byteCount = revocationWireListByteCount(
      buildIdentifierCount: buildCount, serialCount: serialValues.count)
  else { return nil }
  var builds = [UInt8](repeating: 0, count: buildCount * RevocationWireList.buildIdentifierBytes)
  for index in 0..<buildCount {
    for lane in 0..<8 {
      builds[index * RevocationWireList.buildIdentifierBytes + lane] =
        UInt8(truncatingIfNeeded: UInt64(index + 1) >> UInt64(lane * 8))
    }
  }
  var serials = [UInt8](
    repeating: 0, count: serialValues.count * RevocationWireList.serialRecordBytes)
  for (index, value) in serialValues.enumerated() {
    let at = index * RevocationWireList.serialRecordBytes
    serials[at] = 0
    serials[at + 1] = 4
    serials[at + 4] = value
  }
  var output = [UInt8](repeating: 0, count: byteCount)
  let written = builds.withUnsafeBytes { buildBytes in
    serials.withUnsafeBytes { serialBytes in
      output.withUnsafeMutableBytes { outputBytes in
        writeRevocationWireList(
          train: train, buildIdentifiers: buildBytes, serialRecords: serialBytes,
          into: outputBytes)
      }
    }
  }
  return written ? output : nil
}

private func buildIdentifier(_ number: UInt64) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: RevocationWireList.buildIdentifierBytes)
  for lane in 0..<8 {
    bytes[lane] = UInt8(truncatingIfNeeded: number >> UInt64(lane * 8))
  }
  return bytes
}

/// Sections 25.2 and 25.3: train revocations are protected mutable state,
/// but readers binary-search the complete canonical bytes without taking the
/// mutation lock or copying them into heap tables.
final class ProtectedRevocationTests: XCTestCase {
  func testInstallPacksCanonicalBytesAcrossPagesAndBinarySearchesThem() throws {
    let fixture = try XCTUnwrap(Fixture(pageWordCount: 48, revocationPages: 2))
    let wire = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 16, serialValues: [3, 9]))
    XCTAssertGreaterThan(wire.count, 48 * 8 - 8)
    try fixture.port.run(cpu: 0) {
      wire.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes),
          .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 1)!))
      }
      XCTAssertEqual(
        fixture.data.installedRevocationTrain, TarwinTrainVersion(year: 26, month: 1, week: 1))
      buildIdentifier(7).withUnsafeBytes { identifier in
        XCTAssertTrue(fixture.data.revocationBuildIdentifierRevoked(identifier))
      }
      buildIdentifier(17).withUnsafeBytes { identifier in
        XCTAssertFalse(fixture.data.revocationBuildIdentifierRevoked(identifier))
      }
      [UInt8]([9, 0, 0, 0]).withUnsafeBytes { serial in
        XCTAssertTrue(fixture.data.revocationSerialRevoked(role: .release, serial: serial))
      }
      [UInt8]([4, 0, 0, 0]).withUnsafeBytes { serial in
        XCTAssertFalse(fixture.data.revocationSerialRevoked(role: .release, serial: serial))
      }
      XCTAssertFalse(fixture.port.interruptsMasked)
      XCTAssertFalse(fixture.port.aliasOpen)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  func testUpdatesMustBeSameOrLaterTrainMonotoneSupersets() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    let initial = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 2, serialValues: [3, 9]))
    let missing = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 1, serialValues: [3]))
    let superset = try XCTUnwrap(revocationTestWire(week: 2, buildCount: 3, serialValues: [3, 9, 11]))
    try fixture.port.run(cpu: 0) {
      initial.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes),
          .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 1)!))
      }
      missing.withUnsafeBytes { bytes in
        XCTAssertEqual(fixture.data.installRevocations(bytes), .rollbackOrNotMonotone)
      }
      XCTAssertEqual(
        fixture.data.installedRevocationTrain, TarwinTrainVersion(year: 26, month: 1, week: 1))
      buildIdentifier(2).withUnsafeBytes { identifier in
        XCTAssertTrue(fixture.data.revocationBuildIdentifierRevoked(identifier))
      }
      superset.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes),
          .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 2)!))
      }
      buildIdentifier(3).withUnsafeBytes { identifier in
        XCTAssertTrue(fixture.data.revocationBuildIdentifierRevoked(identifier))
      }
      [UInt8]([11, 0, 0, 0]).withUnsafeBytes { serial in
        XCTAssertTrue(fixture.data.revocationSerialRevoked(role: .release, serial: serial))
      }
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  func testInputValidationFailuresWriteNoProtectedBytes() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    var malformed = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 1, serialValues: []))
    malformed[0] = 0
    try fixture.port.run(cpu: 0) {
      malformed.withUnsafeBytes { bytes in
        XCTAssertEqual(fixture.data.installRevocations(bytes), .malformedUpdate)
      }
      XCTAssertNil(fixture.data.installedRevocationTrain)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  func testNoStorageAndTooLargeUpdateAreRefusedBeforeMutation() throws {
    let noStorage = try XCTUnwrap(Fixture())
    let wire = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 1, serialValues: []))
    try noStorage.port.run(cpu: 0) {
      wire.withUnsafeBytes { bytes in
        XCTAssertEqual(noStorage.data.installRevocations(bytes), .noStorage)
      }
    }

    let small = try XCTUnwrap(Fixture(pageWordCount: 48, revocationPages: 1))
    let large = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 20, serialValues: []))
    XCTAssertGreaterThan(large.count, small.data.revocationByteCapacity)
    try small.port.run(cpu: 0) {
      large.withUnsafeBytes { bytes in
        XCTAssertEqual(small.data.installRevocations(bytes), .updateTooLarge)
      }
      XCTAssertNil(small.data.installedRevocationTrain)
    }
    XCTAssertEqual(small.port.refusedStores, 0)
  }

  /// Once replacement has opened the validity word, a gate failure is fatal
  /// update evidence: neither the old nor new member may be presented as
  /// intact, and lookups close rather than forget.
  func testGateFailureAfterValidityClearsFailsClosed() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    let initial = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 1, serialValues: []))
    let update = try XCTUnwrap(revocationTestWire(week: 2, buildCount: 2, serialValues: []))
    try fixture.port.run(cpu: 0) {
      initial.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes),
          .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 1)!))
      }
      fixture.port.whileAliasOpens = {
        fixture.port.whileAliasOpens = nil
        fixture.port.closeFails = true
      }
      update.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes), .storeFailed(.aliasCloseFailed))
      }
      XCTAssertNil(fixture.data.installedRevocationTrain)
      buildIdentifier(1).withUnsafeBytes { identifier in
        XCTAssertTrue(fixture.data.revocationBuildIdentifierRevoked(identifier))
      }
    }
  }

  /// Compose the dangerous interleaving exactly: the lookup has already read
  /// the validity word when a complete monotone replacement lands underneath
  /// its search. The epoch revalidation is what keeps mixed old-and-new body
  /// bytes from answering for either member, and the retry then answers from
  /// one complete member.
  func testLookupRevalidatesEpochWhenReplacementInterleavesSearch() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    let initial = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 2, serialValues: [3]))
    let update = try XCTUnwrap(revocationTestWire(week: 2, buildCount: 3, serialValues: [3, 9]))
    try fixture.port.run(cpu: 0) {
      initial.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes),
          .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 1)!))
      }
    }
    var replaced = false
    fixture.port.whileLoading = { _ in
      fixture.port.whileLoading = nil
      fixture.port.run(cpu: 0) {
        update.withUnsafeBytes { bytes in
          XCTAssertEqual(
            fixture.data.installRevocations(bytes),
            .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 2)!))
        }
      }
      replaced = true
    }
    // The entry is revoked in both members, so every correct answer is true;
    // a reader that trusted mixed bytes could answer either way.
    buildIdentifier(1).withUnsafeBytes { identifier in
      XCTAssertTrue(fixture.data.revocationBuildIdentifierRevoked(identifier))
    }
    XCTAssertTrue(replaced)
    [UInt8]([9, 0, 0, 0]).withUnsafeBytes { serial in
      XCTAssertTrue(fixture.data.revocationSerialRevoked(role: .release, serial: serial))
    }
    XCTAssertEqual(
      fixture.data.installedRevocationTrain, TarwinTrainVersion(year: 26, month: 1, week: 2))
  }

  /// The validity word is exactly zero only before the first installation.
  /// Once a member completes, the count and even epoch publication make a
  /// mutation in flight distinguishable from the never-installed empty
  /// state, which alone may answer not-revoked.
  func testNeverInstalledEmptyAnswersNotRevoked() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    buildIdentifier(1).withUnsafeBytes { identifier in
      XCTAssertFalse(fixture.data.revocationBuildIdentifierRevoked(identifier))
    }
    [UInt8]([3, 0, 0, 0]).withUnsafeBytes { serial in
      XCTAssertFalse(fixture.data.revocationSerialRevoked(role: .release, serial: serial))
    }
    XCTAssertNil(fixture.data.installedRevocationTrain)
  }

  /// The epoch field is publication namespace, not an operational estimate.
  /// At its terminal even value a replacement is refused before mutation:
  /// wrapping the field could make mixed old-and-new evidence validate, so
  /// the complete member remains exactly as it was.
  func testEpochExhaustionRefusesReplacementBeforeMutation() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    let initial = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 1, serialValues: []))
    let update = try XCTUnwrap(revocationTestWire(week: 2, buildCount: 1, serialValues: []))
    try fixture.port.run(cpu: 0) {
      initial.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes),
          .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 1)!))
      }
      let terminalValidity = UInt64(initial.count) | (UInt64(0xFFFF_FFFE) << 32)
      fixture.port.forceStore(fixture.data.layout.revocationFirstWord, terminalValidity)
      update.withUnsafeBytes { bytes in
        XCTAssertEqual(fixture.data.installRevocations(bytes), .epochExhausted)
      }
      XCTAssertEqual(
        fixture.port.load(fixture.data.layout.revocationFirstWord), terminalValidity)
      XCTAssertEqual(
        fixture.data.installedRevocationTrain, TarwinTrainVersion(year: 26, month: 1, week: 1))
      buildIdentifier(1).withUnsafeBytes { identifier in
        XCTAssertTrue(fixture.data.revocationBuildIdentifierRevoked(identifier))
      }
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }

  func testUpdateInputOverlappingTheProtectedRunIsRefused() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    let wire = try XCTUnwrap(revocationTestWire(week: 1, buildCount: 1, serialValues: [3]))
    try fixture.port.run(cpu: 0) {
      wire.withUnsafeBytes { bytes in
        XCTAssertEqual(
          fixture.data.installRevocations(bytes),
          .installed(train: TarwinTrainVersion(year: 26, month: 1, week: 1)!))
      }
      let run = try XCTUnwrap(fixture.port.protectedRunBytes)
      let base = try XCTUnwrap(run.baseAddress)
      let firstByte = fixture.data.layout.revocationFirstWord * 8 + 8
      let protectedInput = UnsafeRawBufferPointer(start: base + firstByte, count: wire.count)
      XCTAssertEqual(
        fixture.data.installRevocations(protectedInput), .inputOverlapsProtectedRun)
      XCTAssertEqual(
        fixture.data.installedRevocationTrain, TarwinTrainVersion(year: 26, month: 1, week: 1))
    }
  }

  /// Input overlapping the lock state is condemned before it is parsed:
  /// entering the store would overwrite those bytes before validation.
  func testUpdateInputOverlappingControlMemoryIsRefused() throws {
    let fixture = try XCTUnwrap(Fixture(revocationPages: 1))
    try fixture.port.run(cpu: 0) {
      XCTAssertEqual(
        fixture.data.installRevocations(fixture.inputOverlappingControlMemory),
        .inputOverlapsControlMemory)
      XCTAssertNil(fixture.data.installedRevocationTrain)
      XCTAssertFalse(fixture.port.interruptsMasked)
      XCTAssertFalse(fixture.port.aliasOpen)
    }
    XCTAssertEqual(fixture.port.refusedStores, 0)
  }
}
