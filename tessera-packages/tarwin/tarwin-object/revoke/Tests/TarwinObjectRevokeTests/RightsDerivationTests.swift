import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

final class RightsDerivationTests: XCTestCase {
  private let portMaximum = TarwinRights.defaultCreated | TarwinRights.map

  private func denial(_ result: RightsDerivationResult) -> RightsDenial? {
    if case .denied(let denial) = result { return denial }
    return nil
  }

  private func granted(_ result: RightsDerivationResult) -> RightsDerivation? {
    if case .granted(let derivation) = result { return derivation }
    return nil
  }

  func testDuplicateSameMeansTheSourceMaskAndNeverTheWholeRightsSpace() {
    let source = TarwinRights.duplicate | TarwinRights.read | TarwinRights.transfer
    let result = ObjectRightsAlgebra.duplicate(
      source: source, requested: TarwinRights.same, kind: TarwinKind.port,
      objectMaximum: portMaximum)
    let derivation = granted(result)
    XCTAssertEqual(derivation?.effectiveRights, source)
    XCTAssertEqual(derivation?.addedRights, 0)
    XCTAssertEqual(derivation?.removedRights, 0)
  }

  func testDuplicateRequiresDuplicateAndCannotAmplify() {
    let source = TarwinRights.read | TarwinRights.write
    XCTAssertEqual(
      denial(ObjectRightsAlgebra.duplicate(
        source: source, requested: TarwinRights.read, kind: TarwinKind.port,
        objectMaximum: portMaximum)),
      .missingDuplicate)

    let duplicable = source | TarwinRights.duplicate
    XCTAssertEqual(
      denial(ObjectRightsAlgebra.duplicate(
        source: duplicable, requested: source | TarwinRights.map,
        kind: TarwinKind.port, objectMaximum: portMaximum)),
      .amplification)
  }

  func testReservedRightsNeverEnterThroughAnyEdge() {
    let source = TarwinRights.duplicate | TarwinRights.read
    XCTAssertEqual(
      denial(ObjectRightsAlgebra.duplicate(
        source: source, requested: 1 << 32, kind: TarwinKind.port,
        objectMaximum: portMaximum)),
      .invalidRights)
    XCTAssertEqual(
      denial(ObjectRightsAlgebra.installation(
        requested: 1 << 32, kind: TarwinKind.port, objectMaximum: portMaximum)),
      .invalidRights)
  }

  func testReplacementDoesNotRequireDuplicateButCannotUseSameOrAmplify() {
    let source = TarwinRights.read | TarwinRights.write
    let result = ObjectRightsAlgebra.replacement(
      source: source, requested: TarwinRights.read, kind: TarwinKind.port,
      objectMaximum: portMaximum)
    let derivation = granted(result)
    XCTAssertEqual(derivation?.effectiveRights, TarwinRights.read)
    XCTAssertEqual(derivation?.removedRights, TarwinRights.write)
    XCTAssertEqual(derivation?.addedRights, 0)

    XCTAssertEqual(
      denial(ObjectRightsAlgebra.replacement(
        source: source, requested: TarwinRights.same, kind: TarwinKind.port,
        objectMaximum: portMaximum)),
      .sameOutsideDuplicate)
    XCTAssertEqual(
      denial(ObjectRightsAlgebra.replacement(
        source: source, requested: source | TarwinRights.signal, kind: TarwinKind.port,
        objectMaximum: portMaximum)),
      .amplification)
  }

  func testObjectMaximumAndPresenceAuthorityAreHardCeilings() {
    XCTAssertEqual(
      denial(ObjectRightsAlgebra.installation(
        requested: TarwinRights.execute, kind: TarwinKind.port, objectMaximum: TarwinRights.read)),
      .objectCeiling)

    let presenceMaximum = TarwinRights.grant | TarwinRights.inspect
    XCTAssertEqual(
      denial(ObjectRightsAlgebra.installation(
        requested: presenceMaximum | TarwinRights.transfer, kind: TarwinKind.presence,
        objectMaximum: presenceMaximum | TarwinRights.transfer)),
      .presenceAuthority)
  }

  func testMoveInstallationNarrowsOnlyResourceAuthority() {
    let rights = TarwinRights.inspect | TarwinRights.transfer
    XCTAssertEqual(
      ObjectRightsAlgebra.moveInstalledRights(kind: TarwinKind.resource, rights: rights),
      TarwinRights.inspect)
    XCTAssertEqual(
      ObjectRightsAlgebra.moveInstalledRights(kind: TarwinKind.port, rights: rights), rights)
  }

  func testStartupNarrowingIsIntersectionNeverUnion() {
    let source = TarwinRights.read | TarwinRights.write | TarwinRights.transfer
    let result = ObjectRightsAlgebra.narrowedGrant(
      source: source, mask: TarwinRights.read | TarwinRights.execute,
      kind: TarwinKind.port, objectMaximum: portMaximum)
    let derivation = granted(result)
    XCTAssertEqual(derivation?.effectiveRights, TarwinRights.read)
    XCTAssertEqual(derivation?.addedRights, 0)
  }

  func testRevokedRightsMaskIsExactAndConservativeReplacementMaskCannotAdmitReservedBits() {
    let before = TarwinRights.read | TarwinRights.write | TarwinRights.map
    let after = TarwinRights.read
    XCTAssertEqual(
      ObjectRightsAlgebra.revokedRights(before: before, after: after),
      TarwinRights.write | TarwinRights.map)
    XCTAssertEqual(
      ObjectRightsAlgebra.potentiallyRevokedByReplacement(newRights: after) & ~TarwinRights.validMask,
      0)
    XCTAssertTrue(ObjectRightsAlgebra.isNonAmplifying(source: before, derived: after))
    XCTAssertFalse(ObjectRightsAlgebra.isNonAmplifying(source: after, derived: before))
  }
}
