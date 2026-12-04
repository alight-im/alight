import XCTest
@testable import TarwinLoader

final class BootSecurityStateTests: XCTestCase {
  func testEveryDefinedBitIsReadAsItsOwnBootFact() {
    let state = LoaderBootSecurityState(byte: 0x1f)
    XCTAssertNotNil(state)
    XCTAssertEqual(state?.secureBoot, true)
    XCTAssertEqual(state?.debugImage, true)
    XCTAssertEqual(state?.developerMode, true)
    XCTAssertEqual(state?.installationKind, .standard)
    XCTAssertEqual(state?.softReboot, true)

    let clear = LoaderBootSecurityState(byte: 0)
    XCTAssertNotNil(clear)
    XCTAssertEqual(clear?.secureBoot, false)
    XCTAssertEqual(clear?.debugImage, false)
    XCTAssertEqual(clear?.developerMode, false)
    XCTAssertEqual(clear?.installationKind, .certified)
    XCTAssertEqual(clear?.softReboot, false)
  }

  func testOneBitDoesNotImplyAnother() {
    let developer = LoaderBootSecurityState(byte: 4)
    XCTAssertEqual(developer?.developerMode, true)
    XCTAssertEqual(developer?.debugImage, false)
    XCTAssertEqual(developer?.installationKind, .certified)

    let standard = LoaderBootSecurityState(byte: 8)
    XCTAssertEqual(standard?.developerMode, false)
    XCTAssertEqual(standard?.installationKind, .standard)
  }

  func testReservedBitsRefuseTheState() {
    for bit in [UInt8(0x20), 0x40, 0x80, 0xe0] {
      XCTAssertNil(LoaderBootSecurityState(byte: bit))
      XCTAssertNil(LoaderBootSecurityState(byte: 0x1f | bit))
    }
  }

  func testSignerAdmissionUsesTheModeOfTheBootStateItWasGiven() {
    let developerOff = LoaderSignerContext(
      bootSecurity: LoaderBootSecurityState(byte: 8)!, deviceKeyIsThisDevice: true)
    let developerOn = LoaderSignerContext(
      bootSecurity: LoaderBootSecurityState(byte: 8 | 4)!, deviceKeyIsThisDevice: true)

    XCTAssertFalse(
      nativeImageSignerAdmission(
        profile: 0, validatedFinalization: false, signerClass: .developer,
        context: developerOff))
    XCTAssertTrue(
      nativeImageSignerAdmission(
        profile: 0, validatedFinalization: false, signerClass: .developer,
        context: developerOn))
    XCTAssertTrue(
      nativeImageSignerAdmission(
        profile: 1, validatedFinalization: false, signerClass: .userPlatform,
        context: developerOff))

    let certified = LoaderSignerContext(
      bootSecurity: LoaderBootSecurityState(byte: 4)!, deviceKeyIsThisDevice: true)
    XCTAssertFalse(
      nativeImageSignerAdmission(
        profile: 1, validatedFinalization: false, signerClass: .userPlatform,
        context: certified))
  }
}
