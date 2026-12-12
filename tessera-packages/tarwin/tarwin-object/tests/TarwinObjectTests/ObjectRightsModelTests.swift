import XCTest
@testable import TarwinObject

final class ObjectRightsModelTests: XCTestCase {
  func testNaturalCreationExtrasMatchLibTesseraExactly() {
    XCTAssertEqual(TarwinObjectRights.naturalCreatedExtras(kind: TarwinKind.memory), TarwinRights.map)
    XCTAssertEqual(
      TarwinObjectRights.naturalCreatedExtras(kind: TarwinKind.node),
      TarwinRights.enumerate | TarwinRights.create | TarwinRights.delete
        | TarwinRights.traverse)
    for kind in [TarwinKind.event, TarwinKind.port, TarwinKind.process, TarwinKind.presence] {
      XCTAssertEqual(TarwinObjectRights.naturalCreatedExtras(kind: kind), 0)
    }
  }

  func testDefaultCreatedRightsApplyKindExtrasAndEntitlementEvidence() {
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.memory, nodeFilesystemRightsAllowed: false),
      TarwinRights.defaultCreated | TarwinRights.map)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.node, nodeFilesystemRightsAllowed: true),
      TarwinRights.defaultCreated | TarwinRights.enumerate | TarwinRights.create
        | TarwinRights.delete | TarwinRights.traverse)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.node, nodeFilesystemRightsAllowed: false),
      TarwinRights.defaultCreated)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.event, nodeFilesystemRightsAllowed: true),
      TarwinRights.defaultCreated)
  }

  func testThreadCreationRightsAreTheExactSpawnGrant() {
    let expected =
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
      | TarwinRights.setProperty | TarwinRights.duplicate
    XCTAssertEqual(TarwinObjectRights.threadCreated, expected)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.thread, nodeFilesystemRightsAllowed: true),
      expected)
    XCTAssertEqual(expected & TarwinRights.transfer, 0)
    XCTAssertEqual(expected & (TarwinRights.read | TarwinRights.write | TarwinRights.signal), 0)
    XCTAssertEqual(
      TarwinObjectRights.threadCurrent,
      TarwinRights.inspect | TarwinRights.setProperty | TarwinRights.manage)
    XCTAssertEqual(expected & TarwinObjectRights.threadCurrent, TarwinObjectRights.threadCurrent)
  }

  func testProcessCreationAndLaunchRightsAreTheExactCapabilityChain() {
    let created =
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
      | TarwinRights.duplicate | TarwinRights.transfer
    XCTAssertEqual(TarwinObjectRights.processCreated, created)
    XCTAssertEqual(
      TarwinObjectRights.processLaunched,
      TarwinRights.wait | TarwinRights.inspect | TarwinRights.manage
        | TarwinRights.duplicate)
    XCTAssertEqual(TarwinObjectRights.processLaunched, created & ~TarwinRights.transfer)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.process, nodeFilesystemRightsAllowed: true),
      created)
    XCTAssertEqual(
      created & (TarwinRights.read | TarwinRights.write | TarwinRights.signal
        | TarwinRights.setProperty), 0)
    XCTAssertEqual(TarwinObjectRights.processObjectCeiling, created | TarwinRights.setProperty)
    XCTAssertEqual(
      TarwinObjectRights.processCurrent, TarwinRights.inspect | TarwinRights.setProperty)
    XCTAssertEqual(
      TarwinObjectRights.processObjectCeiling & TarwinObjectRights.processCurrent,
      TarwinObjectRights.processCurrent)
    XCTAssertEqual(
      TarwinObjectRights.processObjectCeiling
        & (TarwinRights.read | TarwinRights.write | TarwinRights.signal), 0)
  }

  func testJobCreationRightsUseTheGenericDefaultExactly() {
    XCTAssertEqual(TarwinObjectRights.jobCreated, TarwinRights.defaultCreated)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.job, nodeFilesystemRightsAllowed: false),
      TarwinObjectRights.jobCreated)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.job, nodeFilesystemRightsAllowed: true),
      TarwinObjectRights.jobCreated)
  }

  func testWorkIntervalCreationRightsAreTheExactSchedulingGrant() {
    let expected =
      TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.write
      | TarwinRights.manage | TarwinRights.inspect
    XCTAssertEqual(TarwinObjectRights.workIntervalCreated, expected)
    XCTAssertEqual(
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.workInterval, nodeFilesystemRightsAllowed: true),
      expected)
    XCTAssertEqual(
      expected & (TarwinRights.wait | TarwinRights.read | TarwinRights.signal
        | TarwinRights.setProperty), 0)
  }

  func testPresenceDefaultRightsNeverIncludeDuplicateOrTransfer() {
    let rights = TarwinObjectRights.defaultCreatedRights(
      kind: TarwinKind.presence, nodeFilesystemRightsAllowed: true)
    XCTAssertEqual(rights & (TarwinRights.duplicate | TarwinRights.transfer), 0)
    XCTAssertEqual(
      rights,
      TarwinRights.defaultCreated & ~(TarwinRights.duplicate | TarwinRights.transfer))
  }

  func testMaximumRightsValidationIsExactAboutReservedAndPresenceBits() {
    XCTAssertTrue(TarwinObjectRights.maximumRightsValid(kind: TarwinKind.channel, rights: 1 << 16))
    XCTAssertFalse(TarwinObjectRights.maximumRightsValid(kind: TarwinKind.channel, rights: 1 << 32))
    XCTAssertTrue(TarwinObjectRights.maximumRightsValid(kind: TarwinKind.presence, rights: TarwinRights.read))
    XCTAssertFalse(
      TarwinObjectRights.maximumRightsValid(kind: TarwinKind.presence, rights: TarwinRights.duplicate))
    XCTAssertFalse(
      TarwinObjectRights.maximumRightsValid(kind: TarwinKind.presence, rights: TarwinRights.transfer))
  }

  func testHeaderConstructionUsesTheCentralRightsValidator() {
    let ids = KoidSource()
    if case .some = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.presence,
      maximumRights: TarwinRights.duplicate)
    { XCTFail("presence duplication ceiling accepted") }
    if case .some = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.port,
      maximumRights: UInt64(1) << 32)
    { XCTFail("reserved rights bit accepted") }
    guard let object = ObjectHeader(
      source: ids, ownerJob: 1, kind: TarwinKind.channel,
      maximumRights: UInt64(1) << 16)
    else { return XCTFail("type-specific right refused") }
    XCTAssertEqual(object.maximumRights, UInt64(1) << 16)
    _ = object.release()
  }

  func testEventEndpointInitialRightsUseTheSharedCreationModel() {
    XCTAssertEqual(
      EventEndpoints.initialRights,
      TarwinObjectRights.defaultCreatedRights(
        kind: TarwinKind.event, nodeFilesystemRightsAllowed: false))
  }

  func testCreationRightsBenchmarkAtScale() {
    measureKernelOperations {
      var total: UInt64 = 0
      for iteration in 0..<4096 {
        let kind = UInt32(iteration % 64)
        let rights = TarwinObjectRights.defaultCreatedRights(
          kind: kind, nodeFilesystemRightsAllowed: iteration & 1 == 0)
        if TarwinObjectRights.maximumRightsValid(kind: kind, rights: rights) {
          total &+= rights
        }
      }
      XCTAssertNotEqual(total, 0)
    }
  }
}
