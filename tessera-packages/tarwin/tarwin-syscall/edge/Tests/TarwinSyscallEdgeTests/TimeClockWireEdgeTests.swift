import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class TimeClockWireEdgeTests: XCTestCase {

  // MARK: - Time.read / Time.resolution

  func testTimeReadSelectorIsClosedFiveClockVocabulary() {
    for word in [UInt64(5), 100, UInt64(1) << 32] {
      let plan = assessTimeReadWire(selectorWord: word, clockAvailable: false)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateClockSelector])
    }
    for selector in UInt64(0)...4 {
      let plan = assessTimeReadWire(selectorWord: selector, clockAvailable: true)
      XCTAssertEqual(plan.outcome, .value)
      XCTAssertEqual(plan.steps, [.validateClockSelector, .readClockEvidence])
    }
  }

  func testTimeReadUnavailableClockIsBadStateNeverZero() {
    let plan = assessTimeReadWire(selectorWord: 0, clockAvailable: false)
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [.validateClockSelector, .readClockEvidence])
  }

  // MARK: - Time.realtimeDetails

  func testRealtimeDetailsSpanPrecedesStateEvidence() {
    let plan = assessRealtimeDetailsWire(
      spanInUserRange: false, stateAvailable: false, copySucceeds: false)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(plan.steps, [.validateOutputSpan])
  }

  func testRealtimeDetailsUnsetClockIsBadState() {
    let plan = assessRealtimeDetailsWire(
      spanInUserRange: true, stateAvailable: false, copySucceeds: true)
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(plan.steps, [.validateOutputSpan, .readRealtimeState])
  }

  func testRealtimeDetailsCopyFaultFollowsState() {
    let plan = assessRealtimeDetailsWire(
      spanInUserRange: true, stateAvailable: true, copySucceeds: false)
    XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
    XCTAssertEqual(
      plan.steps, [.validateOutputSpan, .readRealtimeState, .copyRecord])
  }

  func testRealtimeDetailsSuccess() {
    let plan = assessRealtimeDetailsWire(
      spanInUserRange: true, stateAvailable: true, copySucceeds: true)
    XCTAssertEqual(plan.outcome, .written)
  }

  func testRealtimeDetailsRecordIsExactLittleEndianThirtyTwoBytes() {
    let wire = realtimeDetailsWireBytes(
      monotonicOffset: -2, synchronised: true, lastSet: 0x0102_0304_0506_0708,
      errorBound: 250)
    XCTAssertEqual(wire.count, 32)
    // -2 as a little-endian signed word.
    XCTAssertEqual(Array(wire[0..<8]), [0xfe, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
    XCTAssertEqual(wire[8], 1)
    // Reserved bytes nine through fifteen are zero.
    XCTAssertEqual(Array(wire[9..<16]), [UInt8](repeating: 0, count: 7))
    XCTAssertEqual(Array(wire[16..<24]), [8, 7, 6, 5, 4, 3, 2, 1])
    XCTAssertEqual(wire[24], 250)
    XCTAssertEqual(Array(wire[25..<32]), [UInt8](repeating: 0, count: 7))

    let unsynchronised = realtimeDetailsWireBytes(
      monotonicOffset: 0, synchronised: false, lastSet: 0, errorBound: 0)
    XCTAssertEqual(unsynchronised, [UInt8](repeating: 0, count: 32))
  }

  // MARK: - Clock.step / Clock.slew / Clock.leap

  private func controlPlan(
    kind: ClockChangeKind = .step,
    selectorWord: UInt64 = 0,
    resource: ClockResourceEvidence = .registeredClock,
    state: ClockStateEvidence = .applicable
  ) -> ClockControlWirePlan {
    assessClockControlWire(
      kind: kind, selectorWord: selectorWord, resource: resource, state: state)
  }

  func testClockControlScalarVocabularyPrecedesResourceEvidence() {
    for kind in [ClockChangeKind.step, .slew, .leap] {
      let plan = controlPlan(
        kind: kind, selectorWord: 2, resource: .missing, state: .badState)
      XCTAssertEqual(plan.outcome, .refused(.invalidArgument))
      XCTAssertEqual(plan.steps, [.validateScalarVocabulary])
    }
  }

  func testClockControlResourceEvidenceOrder() {
    for (evidence, error) in [
      (ClockResourceEvidence.missing, SyscallErrorCode.invalidHandle),
      (.wrongType, .wrongType),
      (.lackingRights, .accessDenied),
    ] {
      let plan = controlPlan(resource: evidence, state: .badState)
      XCTAssertEqual(plan.outcome, .refused(error))
      XCTAssertEqual(
        plan.steps, [.validateScalarVocabulary, .resolveClockResource])
    }
  }

  func testClockControlBadStateFollowsCapability() {
    let plan = controlPlan(state: .badState)
    XCTAssertEqual(plan.outcome, .refused(.badState))
    XCTAssertEqual(
      plan.steps,
      [.validateScalarVocabulary, .resolveClockResource, .applyClockChange])
  }

  func testClockControlAppliedChange() {
    for kind in [ClockChangeKind.step, .slew, .leap] {
      for selector in UInt64(0)...1 {
        let plan = controlPlan(kind: kind, selectorWord: selector)
        XCTAssertEqual(plan.outcome, .applied)
      }
    }
  }
}
