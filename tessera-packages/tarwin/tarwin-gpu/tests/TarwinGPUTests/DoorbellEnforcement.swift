import TarwinGPU
import XCTest

final class DoorbellEnforcementTests: XCTestCase {
  private let trapping = DoorbellBacking.trapped(loadsFault: true, fetchesFault: true)

  private func withPage(_ body: (borrowing DoorbellPageSet, DoorbellGrant) -> Void) {
    let offsets = [UInt64(4096)]
    offsets.withUnsafeBufferPointer { storage in
      guard let designated = DoorbellPageSet(
        storage: storage, apertureBytes: 8192, pageBytes: 4096)
      else { return XCTFail("valid doorbell set rejected") }
      body(designated, DoorbellGrant(process: 9, page: 4096, slotEpoch: 3))
    }
  }

  /// A native process cannot be given a store-only page by its own
  /// translation, so ordinary device memory is never granted and the mapping
  /// hook never runs.
  func testNativeProcessOverDeviceMemoryIsRefusedBeforeAnyMapping() {
    let decision = DoorbellEnforcement.decide(
      translation: .nativeStageOne, backing: .memoryMapped)
    XCTAssertEqual(decision, .refused(.readable))
    XCTAssertFalse(decision.granted)
    withPage { designated, grant in
      var mapped = 0
      XCTAssertFalse(
        grantDoorbell(designated, grant, 3, enforcement: decision) { _, _, _, _ in
          mapped += 1
          return true
        })
      XCTAssertEqual(mapped, 0)
    }
  }

  /// The same process over a page whose device model faults loads and
  /// fetches is granted, and the hook sees exactly the designated page.
  func testTrappedPageThatFaultsLoadsAndFetchesIsGranted() {
    let decision = DoorbellEnforcement.decide(
      translation: .nativeStageOne, backing: trapping)
    XCTAssertEqual(decision, .deviceModel)
    withPage { designated, grant in
      var seen: [UInt64] = []
      XCTAssertTrue(
        grantDoorbell(designated, grant, 3, enforcement: decision) { process, page, bytes, epoch in
          seen = [process, page, bytes, epoch]
          return true
        })
      XCTAssertEqual(seen, [9, 4096, 4096, 3])
    }
  }

  /// A device model that lets either loads or fetches through is no
  /// enforcement.
  func testDeviceModelMustFaultBothLoadsAndFetches() {
    XCTAssertEqual(
      DoorbellEnforcement.decide(
        translation: .nativeStageOne,
        backing: .trapped(loadsFault: false, fetchesFault: true)),
      .refused(.readable))
    XCTAssertEqual(
      DoorbellEnforcement.decide(
        translation: .nativeStageOne,
        backing: .trapped(loadsFault: true, fetchesFault: false)),
      .refused(.executable))
  }

  /// The leaf's own attributes are required whatever stands behind the
  /// page: every combination missing one is refused, for both backings and
  /// with or without a store-only leaf.
  func testUncachedAndNeverExecutableAreRequiredOfEveryLeaf() {
    for storeOnly in [false, true] {
      for backing in [DoorbellBacking.memoryMapped, trapping] {
        XCTAssertEqual(
          DoorbellEnforcement.decide(
            translation: DoorbellTranslationFacts(
              writeWithoutRead: storeOnly, uncached: false, neverExecutable: true),
            backing: backing),
          .refused(.cached))
        XCTAssertEqual(
          DoorbellEnforcement.decide(
            translation: DoorbellTranslationFacts(
              writeWithoutRead: storeOnly, uncached: true, neverExecutable: false),
            backing: backing),
          .refused(.executable))
      }
    }
  }

  /// A translation with a kernel-controlled store-only leaf needs nothing
  /// from the device.
  func testStoreOnlyTranslationEnforcesByItself() {
    let facts = DoorbellTranslationFacts(
      writeWithoutRead: true, uncached: true, neverExecutable: true)
    XCTAssertEqual(
      DoorbellEnforcement.decide(translation: facts, backing: .memoryMapped), .translation)
    XCTAssertEqual(
      DoorbellEnforcement.decide(
        translation: facts, backing: .trapped(loadsFault: false, fetchesFault: false)),
      .translation)
  }

  /// A positive decision does not replace the slot checks: a stale epoch, a
  /// page that is not designated and a failing mapping hook still refuse.
  func testEnforcementDoesNotBypassSlotChecks() {
    withPage { designated, grant in
      let yes: (UInt64, UInt64, UInt64, UInt64) -> Bool = { _, _, _, _ in true }
      XCTAssertFalse(grantDoorbell(designated, grant, 4, enforcement: .translation, yes))
      XCTAssertFalse(
        grantDoorbell(
          designated, DoorbellGrant(process: 9, page: 0, slotEpoch: 3), 3,
          enforcement: .translation, yes))
      XCTAssertFalse(
        grantDoorbell(designated, grant, 3, enforcement: .deviceModel) { _, _, _, _ in false })
    }
  }
}
