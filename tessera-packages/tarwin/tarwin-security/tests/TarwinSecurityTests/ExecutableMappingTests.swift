import XCTest

@testable import TarwinSecurity

final class ExecutableMappingTests: XCTestCase {
  private let userRX = MappingRights(writable: false, executable: true, user: true)
  private let userRWX = MappingRights(writable: true, executable: true, user: true)
  private let kernelRX = MappingRights(writable: false, executable: true, user: false)

  func testOnlyAuthorizedCodeProducersCanMakeUserExecutableMappings() {
    XCTAssertTrue(
      userExecutableMappingAllowed(
        role: .signedImageCode, wanted: userRX, source: .kernelLoaderAuthenticatedImage))
    XCTAssertTrue(
      userExecutableMappingAllowed(
        role: .sealedCompileCode, wanted: userRX, source: .compileServiceSealedObject))

    XCTAssertFalse(
      userExecutableMappingAllowed(role: .anonymous, wanted: userRX, source: .ordinaryMemory))
    XCTAssertFalse(
      userExecutableMappingAllowed(role: .guestRam, wanted: userRX, source: .hypervisorGuestMemory))
    XCTAssertFalse(
      userExecutableMappingAllowed(
        role: .signedImageCode, wanted: userRX, source: .compileServiceSealedObject))
    XCTAssertFalse(
      userExecutableMappingAllowed(
        role: .sealedCompileCode, wanted: userRX, source: .kernelLoaderAuthenticatedImage))
  }

  func testProducerAuthorityNeverOverridesWXOrUserBoundary() {
    XCTAssertFalse(
      userExecutableMappingAllowed(
        role: .signedImageCode, wanted: userRWX, source: .kernelLoaderAuthenticatedImage))
    XCTAssertFalse(
      userExecutableMappingAllowed(
        role: .signedImageCode, wanted: kernelRX, source: .kernelLoaderAuthenticatedImage))
    XCTAssertFalse(
      userExecutableMappingAllowed(
        role: .kernelCode, wanted: userRX, source: .kernelLoaderAuthenticatedImage))
  }

  func testProtectionChangeNeverMakesDataExecutableOrCodeWritable() {
    let userRW = MappingRights(writable: true, executable: false, user: true)
    let userReadOnly = MappingRights(writable: false, executable: false, user: true)

    XCTAssertFalse(
      userMappingProtectionChangeAllowed(
        role: .anonymous, current: userRW, requested: userRX, source: .ordinaryMemory),
      "writable data cannot become executable")
    XCTAssertFalse(
      userMappingProtectionChangeAllowed(
        role: .signedImageCode, current: userRX, requested: userRW,
        source: .kernelLoaderAuthenticatedImage),
      "executable image memory cannot become writable")
    XCTAssertFalse(
      userMappingProtectionChangeAllowed(
        role: .anonymous, current: userReadOnly, requested: userRX,
        source: .compileServiceSealedObject),
      "even producer evidence does not make a protection change a code producer")
  }

  func testProtectionChangeCanNarrowWithoutDroppingProducerInvariant() {
    let userRW = MappingRights(writable: true, executable: false, user: true)
    let userReadOnly = MappingRights(writable: false, executable: false, user: true)

    XCTAssertTrue(
      userMappingProtectionChangeAllowed(
        role: .anonymous, current: userRW, requested: userReadOnly, source: .ordinaryMemory))
    XCTAssertTrue(
      userMappingProtectionChangeAllowed(
        role: .signedImageCode, current: userRX, requested: userReadOnly,
        source: .kernelLoaderAuthenticatedImage))
    XCTAssertTrue(
      userMappingProtectionChangeAllowed(
        role: .signedImageCode, current: userRX, requested: userRX,
        source: .kernelLoaderAuthenticatedImage))
    XCTAssertFalse(
      userMappingProtectionChangeAllowed(
        role: .signedImageCode, current: userRX, requested: userRX,
        source: .compileServiceSealedObject))
    XCTAssertFalse(
      userMappingProtectionChangeAllowed(
        role: .signedImageCode, current: kernelRX, requested: userReadOnly,
        source: .kernelLoaderAuthenticatedImage),
      "a process cannot change a kernel-only mapping through the user boundary")
  }
}
