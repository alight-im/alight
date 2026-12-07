import XCTest

@testable import TarwinObject

private func resourceObject(
  _ source: borrowing KoidSource, kind: UInt32 = TarwinKind.resource,
  rights: UInt64 = ResourceDirectory.maximumRights
) -> UnsafeMutablePointer<ObjectHeader> {
  let p = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  p.initialize(to: ObjectHeader(source: source, ownerJob: 1, kind: kind, maximumRights: rights)!)
  return p
}

final class ResourceAndEntitlementTests: XCTestCase {
  func testBootResourcesAreSingletonsAndCloseAfterSealing() {
    let ids = KoidSource()
    let launch = resourceObject(ids)
    let second = resourceObject(ids)
    let wrong = resourceObject(ids, kind: TarwinKind.port)
    defer {
      for p in [launch, second, wrong] {
        XCTAssertEqual(p.pointee.release(), .destroy)
        p.deinitialize(count: 1)
        p.deallocate()
      }
    }
    let storage = UnsafeMutableBufferPointer<ResourceSlot>.allocate(
      capacity: TarwinResourceKind.kindCount)
    storage.initialize(repeating: ResourceSlot())
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var directory = ResourceDirectory(slots: storage) else { return XCTFail() }
    XCTAssertEqual(directory.register(launch.pointee, kind: .launch), .created)
    XCTAssertEqual(directory.register(second.pointee, kind: .launch), .duplicate)
    XCTAssertEqual(directory.register(launch.pointee, kind: .debug), .duplicate)
    XCTAssertEqual(directory.register(wrong.pointee, kind: .debug), .wrongType)
    XCTAssertTrue(directory.authorizes(launch.pointee, kind: .launch))
    XCTAssertFalse(directory.authorizes(launch.pointee, kind: .debug))
    directory.seal()
    let clock = resourceObject(ids)
    defer {
      XCTAssertEqual(clock.pointee.release(), .destroy)
      clock.deinitialize(count: 1)
      clock.deallocate()
    }
    XCTAssertEqual(directory.register(clock.pointee, kind: .clock), .sealed)
    XCTAssertTrue(directory.remove(launch.pointee, kind: .launch))
    XCTAssertFalse(directory.authorizes(launch.pointee, kind: .launch))
  }

  func testResourceRightsAreMinimalAndEntitlementsIntersect() {
    XCTAssertEqual(
      ResourceDirectory.maximumRights, TarwinRights.transfer | TarwinRights.inspect)
    let executable = TarwinEntitlement.networkClient | TarwinEntitlement.hypervisor
      | TarwinEntitlement.schedulingRealtime
    let ceiling = TarwinEntitlement.networkClient | TarwinEntitlement.schedulingRealtime
    XCTAssertEqual(
      TarwinEntitlement.effective(executable: executable, jobCeiling: ceiling), ceiling)
    XCTAssertTrue(
      TarwinEntitlement.permits(
        required: TarwinEntitlement.schedulingRealtime, executable: executable,
        jobCeiling: ceiling))
    XCTAssertFalse(
      TarwinEntitlement.permits(
        required: TarwinEntitlement.hypervisor, executable: executable, jobCeiling: ceiling))
    XCTAssertTrue(
      TarwinEntitlement.permits(
        required: TarwinEntitlement.driver, executable: TarwinEntitlement.driver,
        jobCeiling: .max))
    XCTAssertFalse(
      TarwinEntitlement.permits(
        required: TarwinEntitlement.driver, executable: TarwinEntitlement.networkClient,
        jobCeiling: .max))
    XCTAssertFalse(
      TarwinEntitlement.permits(required: 0, executable: .max, jobCeiling: .max))
    XCTAssertTrue(
      TarwinEntitlement.permits(required: TarwinEntitlement.networkRaw, executable: .max, jobCeiling: .max))
    XCTAssertFalse(
      TarwinEntitlement.permits(
        required: (TarwinEntitlement.specifiedMask + 1) & ~TarwinEntitlement.specifiedMask,
        executable: .max, jobCeiling: .max))
    XCTAssertFalse(
      TarwinEntitlement.permits(required: 1 << 31, executable: .max, jobCeiling: .max))
    XCTAssertEqual(
      TarwinEntitlement.effective(executable: .max, jobCeiling: .max),
      TarwinEntitlement.validMask)
  }

  func testKMetalOperationsAreSevenIndependentEntitlementsWithReservedBoundary() {
    for index in UInt32(0)..<7 {
      guard let operation = TarwinEntitlement.kmetal(index),
        let other = TarwinEntitlement.kmetal((index + 1) % 7)
      else { return XCTFail("the seven defined operations must exist") }
      XCTAssertTrue(
        TarwinEntitlement.permits(required: operation, executable: operation, jobCeiling: operation))
      XCTAssertFalse(
        TarwinEntitlement.permits(required: other, executable: operation, jobCeiling: operation))
    }
    XCTAssertNil(TarwinEntitlement.kmetal(7))
    XCTAssertFalse(
      TarwinEntitlement.permits(
        required: UInt64(1) << 39, executable: .max, jobCeiling: .max))
    XCTAssertFalse(
      TarwinEntitlement.permits(
        required: UInt64(1) << 63, executable: .max, jobCeiling: .max))
  }
}
