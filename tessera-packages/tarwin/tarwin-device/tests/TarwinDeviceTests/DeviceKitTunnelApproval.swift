import TarwinDeviceKit
import XCTest

final class DeviceKitTunnelApprovalTests: XCTestCase {
  private let identity = TunneledDeviceIdentity(bytes: [0x01, 0x02, 0x03])

  func testIdentityRejectsEmptyAndOversized() {
    XCTAssertNil(TunneledDeviceIdentity(bytes: []))
    XCTAssertNil(TunneledDeviceIdentity(bytes: [UInt8](repeating: 0, count: 257)))
    XCTAssertNotNil(TunneledDeviceIdentity(bytes: [0]))
    XCTAssertNotNil(TunneledDeviceIdentity(bytes: [UInt8](repeating: 0, count: 256)))
  }

  func testPreviouslySeenDeviceEstablishesWithoutPrompt() {
    // Even locked and without any approval answer, a seen device is
    // established: the approval was given when it was first seen.
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: identity, previouslySeen: true, systemUnlocked: false, userApproved: false),
      .establish)
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: identity, previouslySeen: true, systemUnlocked: true, userApproved: false),
      .establish)
  }

  func testNewDeviceRequiresUnlockedApproval() {
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: identity, previouslySeen: false, systemUnlocked: true, userApproved: true),
      .establish)
    // Locked-session answers establish nothing.
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: identity, previouslySeen: false, systemUnlocked: false, userApproved: true),
      .awaitUserApproval)
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: identity, previouslySeen: false, systemUnlocked: true, userApproved: false),
      .awaitUserApproval)
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: identity, previouslySeen: false, systemUnlocked: false, userApproved: false),
      .awaitUserApproval)
  }

  func testUnidentifiableDeviceIsRefused() {
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: nil, previouslySeen: false, systemUnlocked: true, userApproved: true),
      .refuseUnidentifiableDevice)
    XCTAssertEqual(
      evaluateTunnelRequest(
        identity: nil, previouslySeen: true, systemUnlocked: true, userApproved: true),
      .refuseUnidentifiableDevice)
  }

  func testOnlyUnlockedApprovalIsRecorded() {
    XCTAssertTrue(recordTunnelApproval(systemUnlocked: true, userApproved: true))
    XCTAssertFalse(recordTunnelApproval(systemUnlocked: false, userApproved: true))
    XCTAssertFalse(recordTunnelApproval(systemUnlocked: true, userApproved: false))
    XCTAssertFalse(recordTunnelApproval(systemUnlocked: false, userApproved: false))
  }
}
