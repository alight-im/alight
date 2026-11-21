import XCTest

@testable import TvGpuGuest

final class TvGpuLogTests: XCTestCase {
  private func withControl(
    entries entryCount: Int = 4, points pointCount: Int = 4,
    _ body: (inout TvGpuLogControl) -> Void
  ) {
    let entries = UnsafeMutableBufferPointer<TvGpuLogEntrySlot>.allocate(capacity: entryCount)
    let points = UnsafeMutableBufferPointer<TvGpuLogPointSlot>.allocate(capacity: pointCount)
    let decisions = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: pointCount)
    entries.initialize(repeating: TvGpuLogEntrySlot())
    points.initialize(repeating: TvGpuLogPointSlot())
    decisions.initialize(repeating: 0)
    defer {
      entries.deinitialize()
      entries.deallocate()
      points.deinitialize()
      points.deallocate()
      decisions.deinitialize()
      decisions.deallocate()
    }
    guard var control = TvGpuLogControl(entries: entries, points: points, decisions: decisions)
    else {
      XCTFail("empty log control rejected")
      return
    }
    body(&control)
  }

  private func triple(
    _ subsystem: UInt32 = 7, _ category: UInt32 = 11,
    _ level: TvGpuLogLevel = .info
  ) -> TvGpuLogTriple {
    guard let triple = TvGpuLogTriple(subsystem: subsystem, category: category, level: level)
    else {
      XCTFail("valid test triple rejected")
      fatalError("unreachable")
    }
    return triple
  }

  func testExactTripleFirstMatchAndNoMatchDisabled() {
    let a = triple()
    let otherCategory = triple(7, 12, .info)
    let otherLevel = triple(7, 11, .debug)
    guard let enable = TvGpuLogListEntry(triple: a, action: .enable),
      let disable = TvGpuLogListEntry(triple: a, action: .disable)
    else {
      XCTFail("valid log rules rejected")
      return
    }
    withControl { control in
      XCTAssertTrue(control.registerPoint(0, triple: a))
      XCTAssertTrue(control.registerPoint(1, triple: otherCategory))
      XCTAssertTrue(control.registerPoint(2, triple: otherLevel))
      XCTAssertTrue(control.isDisabled(0))
      XCTAssertTrue(control.isDisabled(1))
      XCTAssertTrue(control.isDisabled(2))
      XCTAssertFalse(control.shouldLog(0))

      XCTAssertTrue(control.setEntry(0, entry: enable))
      XCTAssertFalse(control.isDisabled(0))
      XCTAssertTrue(control.shouldLog(0))
      XCTAssertTrue(control.isDisabled(1), "a category wildcard admitted an exact-mismatch point")
      XCTAssertTrue(control.isDisabled(2), "a level wildcard admitted an exact-mismatch point")

      XCTAssertTrue(control.setEntry(1, entry: disable))
      XCTAssertFalse(control.isDisabled(0), "the first enable rule did not win")
      XCTAssertTrue(control.setEntry(0, entry: disable))
      XCTAssertTrue(control.setEntry(1, entry: enable))
      XCTAssertTrue(control.isDisabled(0), "the first disable rule did not win")

      XCTAssertTrue(control.setEntry(0, entry: nil))
      XCTAssertFalse(control.isDisabled(0), "removing the first rule hid the later enable rule")
      XCTAssertTrue(control.setEntry(1, entry: nil))
      XCTAssertTrue(control.isDisabled(0), "a point with no matching rule was enabled")
      XCTAssertTrue(control.unregisterPoint(0))
      XCTAssertTrue(control.isDisabled(0))
      XCTAssertFalse(control.unregisterPoint(0))
    }
  }

  func testSamplingIsDeterministicAndResetByControlChanges() {
    let identity = triple(8, 4, .debug)
    guard let sampled = TvGpuLogListEntry(triple: identity, action: .sample, sampleInterval: 3)
    else {
      XCTFail("valid sample rule rejected")
      return
    }
    XCTAssertNil(TvGpuLogTriple(subsystem: 0, category: 1, level: .info))
    XCTAssertNil(TvGpuLogTriple(subsystem: 1, category: 0, level: .info))
    XCTAssertNil(TvGpuLogListEntry(triple: identity, action: .sample, sampleInterval: 1))
    XCTAssertNil(TvGpuLogListEntry(triple: identity, action: .enable, sampleInterval: 2))

    withControl { control in
      XCTAssertTrue(control.registerPoint(0, triple: identity))
      XCTAssertTrue(control.setEntry(0, entry: sampled))
      XCTAssertFalse(control.shouldLog(0))
      XCTAssertFalse(control.shouldLog(0))
      XCTAssertTrue(control.shouldLog(0))
      XCTAssertFalse(control.shouldLog(0))
      XCTAssertFalse(control.shouldLog(0))
      XCTAssertTrue(control.shouldLog(0))

      XCTAssertTrue(control.setEntry(0, entry: nil))
      XCTAssertTrue(control.isDisabled(0))
      XCTAssertTrue(control.setEntry(0, entry: sampled))
      XCTAssertFalse(control.shouldLog(0), "the sampling cursor survived a control change")
      XCTAssertFalse(control.shouldLog(0))
      XCTAssertTrue(control.shouldLog(0))
    }
  }

  func testRuleStorageRejectsPartiallyInitializedBuffers() {
    let entries = UnsafeMutableBufferPointer<TvGpuLogEntrySlot>.allocate(capacity: 1)
    let points = UnsafeMutableBufferPointer<TvGpuLogPointSlot>.allocate(capacity: 1)
    let decisions = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
    entries.initialize(repeating: TvGpuLogEntrySlot())
    points.initialize(repeating: TvGpuLogPointSlot())
    decisions.initialize(repeating: 0)
    defer {
      entries.deinitialize()
      entries.deallocate()
      points.deinitialize()
      points.deallocate()
      decisions.deinitialize()
      decisions.deallocate()
    }
    let identity = triple()
    entries[0].entry = TvGpuLogListEntry(triple: identity, action: .enable)
    if case .some = TvGpuLogControl(entries: entries, points: points, decisions: decisions) {
      XCTFail("partially initialized rule storage was accepted")
    }
  }
}
