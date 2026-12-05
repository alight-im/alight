import XCTest

@testable import TarwinKMetal

private func logTriple(
  _ subsystem: UInt32 = 7, _ category: UInt32 = 11, _ level: KMetalLogLevel = .info
) -> KMetalLogTriple {
  guard let triple = KMetalLogTriple(subsystem: subsystem, category: category, level: level)
  else {
    XCTFail("valid test triple rejected")
    fatalError("unreachable")
  }
  return triple
}

private func withLogControl(
  rules ruleCount: Int = 4, points pointCount: Int = 4,
  _ body: (inout KMetalLogControl) -> Void
) {
  let rules = UnsafeMutableBufferPointer<KMetalLogRuleSlot>.allocate(capacity: ruleCount)
  let points = UnsafeMutableBufferPointer<KMetalLogPointSlot>.allocate(capacity: pointCount)
  let decisions = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: pointCount)
  rules.initialize(repeating: KMetalLogRuleSlot())
  points.initialize(repeating: KMetalLogPointSlot())
  decisions.initialize(repeating: 0)
  defer {
    rules.deinitialize()
    rules.deallocate()
    points.deinitialize()
    points.deallocate()
    decisions.deinitialize()
    decisions.deallocate()
  }
  guard var control = KMetalLogControl(rules: rules, points: points, decisions: decisions)
  else { return XCTFail("empty log control rejected") }
  body(&control)
}

/// Ordered exact subsystem/category/level rules (Tarwin.md section 22.10 rule 4).
final class KMetalLogTests: XCTestCase {
  func testTheFirstExactRuleWinsAndNoMatchIsDisabled() {
    let identity = logTriple()
    let otherCategory = logTriple(7, 12, .info)
    let otherLevel = logTriple(7, 11, .debug)
    let enable = KMetalLogRule(triple: identity, action: .enable)
    let disable = KMetalLogRule(triple: identity, action: .disable)
    withLogControl { control in
      XCTAssertTrue(control.registerPoint(0, triple: identity))
      XCTAssertTrue(control.registerPoint(1, triple: otherCategory))
      XCTAssertTrue(control.registerPoint(2, triple: otherLevel))
      XCTAssertTrue(control.isDisabled(0))
      XCTAssertFalse(control.shouldLog(0))

      XCTAssertTrue(control.setRule(0, rule: enable))
      XCTAssertFalse(control.isDisabled(0))
      XCTAssertTrue(control.shouldLog(0))
      XCTAssertTrue(control.isDisabled(1), "a category wildcard admitted an exact mismatch")
      XCTAssertTrue(control.isDisabled(2), "a level threshold admitted another level")

      XCTAssertTrue(control.setRule(1, rule: disable))
      XCTAssertFalse(control.isDisabled(0), "the first enable rule did not win")
      XCTAssertTrue(control.setRule(0, rule: disable))
      XCTAssertTrue(control.setRule(1, rule: enable))
      XCTAssertTrue(control.isDisabled(0), "the first disable rule did not win")

      XCTAssertTrue(control.setRule(0, rule: nil))
      XCTAssertFalse(control.isDisabled(0), "removing the first rule hid the later rule")
      XCTAssertTrue(control.setRule(1, rule: nil))
      XCTAssertTrue(control.isDisabled(0), "a point with no matching rule was enabled")
    }
  }

  func testPointRemovalAndInvalidControlInputFailClosed() {
    let identity = logTriple()
    let enable = KMetalLogRule(triple: identity, action: .enable)
    withLogControl { control in
      XCTAssertTrue(control.registerPoint(0, triple: identity))
      XCTAssertTrue(control.setRule(0, rule: enable))
      XCTAssertFalse(control.isDisabled(0))
      XCTAssertTrue(control.unregisterPoint(0))
      XCTAssertTrue(control.isDisabled(0))
      XCTAssertFalse(control.shouldLog(0))
      XCTAssertFalse(control.unregisterPoint(0))
      XCTAssertFalse(control.registerPoint(4, triple: identity))
      XCTAssertFalse(control.setRule(4, rule: enable))
      XCTAssertTrue(control.isDisabled(4))
    }
    XCTAssertNil(KMetalLogTriple(subsystem: 0, category: 1, level: .info))
    XCTAssertNil(KMetalLogTriple(subsystem: 1, category: 0, level: .info))
  }

  func testSamplingAdmitsOneInSixtyFourAndControlChangesRestartIt() {
    let identity = logTriple(8, 4, .debug)
    let sampled = KMetalLogRule(triple: identity, action: .sample)
    withLogControl { control in
      XCTAssertTrue(control.registerPoint(0, triple: identity))
      XCTAssertTrue(control.setRule(0, rule: sampled))
      XCTAssertTrue(control.shouldLog(0), "the first sampled occurrence was filtered")
      for occurrence in 1..<KMetalLogSampling.interval {
        XCTAssertFalse(control.shouldLog(0), "sampled occurrence \(occurrence) was admitted")
      }
      XCTAssertTrue(control.shouldLog(0), "the sixty-fifth sampled occurrence was filtered")

      XCTAssertTrue(control.setRule(0, rule: nil))
      XCTAssertTrue(control.isDisabled(0))
      XCTAssertTrue(control.setRule(0, rule: sampled))
      XCTAssertTrue(control.shouldLog(0), "the sampling cursor survived a control change")
      XCTAssertFalse(control.shouldLog(0))
    }
  }

  func testRuleHolesDoNotReorderLaterRules() {
    let first = logTriple(3, 1, .fault)
    let second = logTriple(3, 2, .fault)
    withLogControl { control in
      XCTAssertTrue(control.registerPoint(0, triple: first))
      XCTAssertTrue(control.registerPoint(1, triple: second))
      XCTAssertTrue(control.setRule(0, rule: KMetalLogRule(triple: first, action: .disable)))
      XCTAssertTrue(control.setRule(1, rule: KMetalLogRule(triple: first, action: .enable)))
      XCTAssertTrue(control.setRule(2, rule: KMetalLogRule(triple: second, action: .enable)))
      XCTAssertTrue(control.isDisabled(0), "the earlier disable rule did not win")
      XCTAssertFalse(control.isDisabled(1))
      XCTAssertTrue(control.setRule(0, rule: nil))
      XCTAssertFalse(control.isDisabled(0), "a hole changed the later rule's ordinal position")
      XCTAssertFalse(control.isDisabled(1))
    }
  }

  func testPartiallyInitializedStorageIsRejected() {
    let rules = UnsafeMutableBufferPointer<KMetalLogRuleSlot>.allocate(capacity: 1)
    let points = UnsafeMutableBufferPointer<KMetalLogPointSlot>.allocate(capacity: 1)
    let decisions = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1)
    rules.initialize(repeating: KMetalLogRuleSlot())
    points.initialize(repeating: KMetalLogPointSlot())
    decisions.initialize(repeating: 0)
    defer {
      rules.deinitialize()
      rules.deallocate()
      points.deinitialize()
      points.deallocate()
      decisions.deinitialize()
      decisions.deallocate()
    }
    rules[0].rule = KMetalLogRule(triple: logTriple(), action: .enable)
    if case .some = KMetalLogControl(rules: rules, points: points, decisions: decisions) {
      XCTFail("partially initialized rule storage was accepted")
    }
  }
}
