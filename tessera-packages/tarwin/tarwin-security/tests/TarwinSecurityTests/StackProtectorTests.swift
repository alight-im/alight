import XCTest

@testable import TarwinSecurity

final class StackProtectorTests: XCTestCase {
  func testGuardStopsStringCopiesAndKeepsTheRestOfTheEntropy() {
    var generator = SystemRandomNumberGenerator()
    for _ in 0..<10_000 {
      let entropy = generator.next()
      guard let value = kernelStackGuard(entropy: entropy) else {
        XCTAssertEqual(entropy >> 8, 0)
        continue
      }
      // The lowest-addressed byte (little-endian targets) terminates a string.
      XCTAssertEqual(withUnsafeBytes(of: value.littleEndian) { $0[0] }, 0)
      XCTAssertEqual(value >> 8, entropy >> 8)
    }
  }

  func testEntropyWithoutSecretBitsIsRefused() {
    XCTAssertNil(kernelStackGuard(entropy: 0))
    XCTAssertNil(kernelStackGuard(entropy: 0xff))
    XCTAssertNotNil(kernelStackGuard(entropy: 0x100))
  }

  func testInstallationRedrawsPastUnusableEntropyAndStoresOnce() {
    var installation = StackGuardInstallation()
    var draws: [UInt64] = [0, 0x7f, 0xdead_beef_0000_1234, 0x1111_0000]
    var stored: [UInt64] = []
    XCTAssertTrue(
      installation.install(
        attempts: 8, drawEntropy: { draws.removeFirst() }, store: { stored.append($0) }))
    XCTAssertEqual(stored, [kernelStackGuard(entropy: 0xdead_beef_0000_1234)!])
    XCTAssertTrue(installation.installed)

    // A live frame compares against the first guard: a second install must
    // neither draw nor store.
    XCTAssertFalse(
      installation.install(
        attempts: 8, drawEntropy: { draws.removeFirst() }, store: { stored.append($0) }))
    XCTAssertEqual(stored.count, 1)
    XCTAssertEqual(draws.count, 1)
  }

  func testFailedEntropySourceLeavesTheBootUnhardened() {
    var installation = StackGuardInstallation()
    var stored = 0
    XCTAssertFalse(
      installation.install(attempts: 8, drawEntropy: { nil }, store: { _ in stored += 1 }))
    var draws = 0
    XCTAssertFalse(
      installation.install(
        attempts: 3, drawEntropy: { draws += 1; return 0 }, store: { _ in stored += 1 }))
    XCTAssertEqual(draws, 3)
    XCTAssertFalse(installation.install(attempts: 0, drawEntropy: { 1 << 20 }, store: { _ in stored += 1 }))
    XCTAssertEqual(stored, 0)
    XCTAssertFalse(installation.installed)
    // The source recovering later still installs.
    XCTAssertTrue(installation.install(attempts: 1, drawEntropy: { 1 << 20 }, store: { _ in stored += 1 }))
    XCTAssertEqual(stored, 1)
  }
}
