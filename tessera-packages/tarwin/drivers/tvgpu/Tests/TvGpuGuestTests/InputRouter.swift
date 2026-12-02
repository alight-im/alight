@testable import TvGpuGuest
import XCTest

private func routerGrant(
  client: UInt64 = 5, context: UInt64 = 44, epoch: UInt64 = 7, surface: UInt64 = 19,
  compositor: UInt64 = 9
) -> MosaicGrant? {
  MosaicGrant(
    client: client, context: context, compositor: compositor, epoch: epoch,
    surface: surface, width: 2, height: 2, chargedBytes: 16)
}

private func withRouter(
  _ body: (inout TvGpuSeatRouter) -> Void
) {
  var storage = [TvGpuInputGrantSlot](repeating: TvGpuInputGrantSlot(), count: 3)
  storage.withUnsafeMutableBufferPointer { slots in
    guard var router = TvGpuSeatRouter(compositor: 9, storage: slots) else {
      XCTFail("pristine router storage rejected")
      return
    }
    body(&router)
  }
}

final class TvGpuInputRouterTests: XCTestCase {
  func testPointerRoutesOnlyWithLiveExactInputGrant() {
    withRouter { router in
      guard let grant = routerGrant(), let proof = router.publishInputGrant(grant) else {
        XCTFail("valid input grant rejected")
        return
      }
      let hit = TvGpuSoftwareHit(
        client: grant.client, context: grant.context, surface: grant.surface,
        epoch: grant.epoch, x: 1, y: 1)
      guard let routed = router.routePointer(hit: hit, inputGrant: proof) else {
        XCTFail("live exact input grant did not route its latched hit")
        return
      }
      XCTAssertEqual(routed.kind, .pointer)
      XCTAssertEqual(routed.target, proof.target)
      XCTAssertEqual(routed.localX, 1)
      XCTAssertEqual(routed.localY, 1)
      XCTAssertTrue(router.validatePending(routed))

      let wrongEpoch = TvGpuSoftwareHit(
        client: grant.client, context: grant.context, surface: grant.surface,
        epoch: grant.epoch + 1, x: 1, y: 1)
      XCTAssertNil(router.routePointer(hit: wrongEpoch, inputGrant: proof))
      guard let otherGrant = routerGrant(surface: 23),
        let otherProof = router.publishInputGrant(otherGrant)
      else {
        XCTFail("second valid input grant rejected")
        return
      }
      XCTAssertNil(
        router.routePointer(hit: hit, inputGrant: otherProof),
        "a live grant for another surface routed this surface's hit")
      XCTAssertNil(router.routeKeyboard(inputGrant: proof))

      XCTAssertTrue(router.revokeInputGrant(proof))
      XCTAssertFalse(router.validatePending(routed))
      XCTAssertNil(router.routePointer(hit: hit, inputGrant: proof))
    }
  }

  func testFocusIsRequiredForKeyboardAndFocusChangesInvalidatePendingRouting() {
    withRouter { router in
      guard let firstGrant = routerGrant(surface: 19),
        let secondGrant = routerGrant(surface: 23),
        let first = router.publishInputGrant(firstGrant),
        let second = router.publishInputGrant(secondGrant)
      else {
        XCTFail("valid input grants rejected")
        return
      }
      XCTAssertNil(router.routeKeyboard(inputGrant: first))
      XCTAssertTrue(router.setFocus(first))
      guard let firstKeys = router.routeKeyboard(inputGrant: first) else {
        XCTFail("focused live input grant did not route keyboard input")
        return
      }
      XCTAssertNil(firstKeys.localX)
      XCTAssertTrue(router.validatePending(firstKeys))

      XCTAssertTrue(router.setFocus(second))
      XCTAssertFalse(router.validatePending(firstKeys), "old focus remained deliverable")
      XCTAssertNil(router.routeKeyboard(inputGrant: first))
      guard let secondKeys = router.routeKeyboard(inputGrant: second) else {
        XCTFail("new focus grant did not route keyboard input")
        return
      }
      XCTAssertTrue(router.validatePending(secondKeys))
      XCTAssertTrue(router.removeFocus())
      XCTAssertFalse(router.validatePending(secondKeys))
      XCTAssertNil(router.routeKeyboard(inputGrant: second))
    }
  }

  func testSurfaceAndOutputRevocationInvalidatePendingRoutingAndSlotReuse() {
    withRouter { router in
      guard let grant = routerGrant(), let proof = router.publishInputGrant(grant) else {
        XCTFail("valid input grant rejected")
        return
      }
      let hit = TvGpuSoftwareHit(
        client: grant.client, context: grant.context, surface: grant.surface,
        epoch: grant.epoch, x: 0, y: 1)
      guard let routed = router.routePointer(hit: hit, inputGrant: proof) else {
        XCTFail("live grant did not route")
        return
      }
      XCTAssertTrue(router.revokeSurface(proof.target))
      XCTAssertFalse(router.validatePending(routed))
      XCTAssertNil(router.routePointer(hit: hit, inputGrant: proof))

      guard let replacement = router.publishInputGrant(grant) else {
        XCTFail("fresh grant after revocation rejected")
        return
      }
      XCTAssertNotEqual(replacement.generation, proof.generation)
      XCTAssertNil(router.routePointer(hit: hit, inputGrant: proof))
      guard let replacementRouted = router.routePointer(hit: hit, inputGrant: replacement) else {
        XCTFail("fresh exact grant did not route")
        return
      }
      XCTAssertTrue(router.validatePending(replacementRouted))
      router.invalidateOutput()
      XCTAssertFalse(router.validatePending(replacementRouted))
    }
  }

  func testForeignCompositorAndDirtyStorageAreRejected() {
    guard let grant = routerGrant(compositor: 10) else {
      XCTFail("test grant rejected")
      return
    }
    var storage = [TvGpuInputGrantSlot](repeating: TvGpuInputGrantSlot(), count: 1)
    storage.withUnsafeMutableBufferPointer { slots in
      guard var router = TvGpuSeatRouter(compositor: 9, storage: slots) else {
        XCTFail("pristine router storage rejected")
        return
      }
      XCTAssertNil(router.publishInputGrant(grant))
    }
  }
}
