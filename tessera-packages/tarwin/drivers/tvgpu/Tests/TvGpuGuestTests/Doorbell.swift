import XCTest

@testable import TvGpuGuest

import Synchronization

final class TvGpuDoorbellPageTests: XCTestCase {
  private func page(_ pageBytes: UInt64 = 4096) -> TvGpuDoorbellPage? {
    guard let negotiation = tvGpuTestNegotiation() else { return nil }
    return TvGpuDoorbellPage(negotiation: negotiation, pageBytes: pageBytes)
  }

  private var edge: (UInt64, Int) { (TvGpuDoorbellPage.edgeOffset, TvGpuDoorbellPage.edgeBytes) }

  /// A user-mode lane exists only over a device that traps its doorbell:
  /// without the contract nothing is negotiated, so no client can be handed
  /// a readable page instead.
  func testNoLaneWithoutTheTrappedDoorbellContract() {
    let without =
      TvGpuParavirtualFeature.validMask & ~TvGpuParavirtualFeature.trappedDoorbell
    XCTAssertNil(tvGpuTestNegotiation(features: without))
    XCTAssertNotNil(tvGpuTestNegotiation())
  }

  func testNotificationStoreIsTheOnlyAccessThatCompletes() {
    guard var page = page() else { return XCTFail("page rejected") }
    XCTAssertFalse(page.takeEdge())
    XCTAssertEqual(page.access(.store, offset: edge.0, bytes: edge.1), .edge)
    XCTAssertTrue(page.takeEdge())
    XCTAssertFalse(page.takeEdge(), "one store delivered two edges")
  }

  /// Loads and fetches fault at every offset and width, deliver no edge and
  /// leave the page working: a client that reads its doorbell only hurts
  /// that access.
  func testLoadsAndFetchesFaultWithoutEffect() {
    guard var page = page() else { return XCTFail("page rejected") }
    for kind in [TvGpuDoorbellAccess.load, .fetch] {
      for offset in [UInt64(0), 4, 8, 4092] {
        for bytes in [1, 2, 4, 8] {
          XCTAssertEqual(page.access(kind, offset: offset, bytes: bytes), .fault)
        }
      }
    }
    XCTAssertFalse(page.takeEdge())
    XCTAssertTrue(page.isOpen)
    XCTAssertEqual(page.access(.store, offset: edge.0, bytes: edge.1), .edge)
  }

  func testStoresCoalesceIntoOneEdge() {
    guard var page = page() else { return XCTFail("page rejected") }
    for _ in 0..<5 {
      XCTAssertEqual(page.access(.store, offset: edge.0, bytes: edge.1), .edge)
    }
    XCTAssertTrue(page.takeEdge())
    XCTAssertFalse(page.takeEdge())
  }

  /// A store anywhere but the notification bytes is a violation that closes
  /// the page and discards an edge not yet consumed.
  func testStoreOutsideTheNotificationBytesClosesThePage() {
    let stores: [(UInt64, Int)] = [
      (edge.0 + UInt64(edge.1), edge.1), (edge.0, edge.1 * 2), (edge.0, 1), (edge.0 + 1, 1),
      (4096 - 4, 4),
    ]
    for (offset, bytes) in stores {
      guard var page = page() else { return XCTFail("page rejected") }
      XCTAssertEqual(page.access(.store, offset: edge.0, bytes: edge.1), .edge)
      XCTAssertEqual(page.access(.store, offset: offset, bytes: bytes), .violation)
      XCTAssertFalse(page.isOpen)
      XCTAssertFalse(page.takeEdge())
      XCTAssertEqual(page.access(.store, offset: edge.0, bytes: edge.1), .fault)
    }
  }

  /// Stopping is the device half of revocation: afterwards the notification
  /// store faults like any other access and a pending edge is gone.
  func testStopRevokesTheDoorbell() {
    guard var page = page() else { return XCTFail("page rejected") }
    XCTAssertEqual(page.access(.store, offset: edge.0, bytes: edge.1), .edge)
    XCTAssertTrue(page.stop())
    XCTAssertFalse(page.takeEdge())
    XCTAssertEqual(page.access(.store, offset: edge.0, bytes: edge.1), .fault)
    XCTAssertEqual(page.access(.load, offset: edge.0, bytes: edge.1), .fault)
    XCTAssertFalse(page.takeEdge())
    XCTAssertTrue(page.stop())
  }

  func testClientDoorbellStoreWritesOnlyTheNotificationWord() {
    let raw = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    defer { raw.deallocate() }
    let word = raw.assumingMemoryBound(to: Atomic<UInt32>.self)
    word.initialize(to: Atomic(0xffff_ffff))
    defer { word.deinitialize(count: 1) }
    raw.advanced(by: 4).initializeMemory(as: UInt8.self, repeating: 0xa5, count: 60)
    guard var store = TvGpuDoorbellStore(page: raw) else {
      return XCTFail("aligned doorbell page rejected")
    }
    store.ring()
    XCTAssertEqual(word.pointee.load(ordering: .acquiring), 0)
    for index in 4..<64 {
      XCTAssertEqual(raw.load(fromByteOffset: index, as: UInt8.self), 0xa5)
    }
    if let _ = TvGpuDoorbellStore(page: raw.advanced(by: 1)) {
      XCTFail("an unaligned doorbell page was accepted")
    }
  }

  func testPageSizeMustBeAPowerOfTwoPage() {
    func accepted(_ bytes: UInt64) -> Bool {
      if case .some = page(bytes) { return true }
      return false
    }
    XCTAssertFalse(accepted(0))
    XCTAssertFalse(accepted(2048))
    XCTAssertFalse(accepted(12288))
    XCTAssertTrue(accepted(16384))
  }
}
