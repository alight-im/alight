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
}
