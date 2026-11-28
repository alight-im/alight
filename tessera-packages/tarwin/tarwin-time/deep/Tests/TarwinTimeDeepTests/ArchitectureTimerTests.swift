import TarwinTimeDeep
import XCTest

private struct ModelCompareHardware: DeepCompareTimerHardware {
  enum Event: Equatable {
    case disarm, read, program(UInt64)
  }

  let rule: DeepArchitecturalCompareRule
  var now: UInt64
  var events: [Event] = []

  var compareRule: DeepArchitecturalCompareRule { rule }

  mutating func readArchitecturalCounter() -> UInt64 {
    events.append(.read)
    return now
  }

  mutating func programArchitecturalCompare(_ word: UInt64) {
    events.append(.program(word))
  }

  mutating func disarmArchitecturalCompare() {
    events.append(.disarm)
  }
}

final class DeepArchitectureTimerTests: XCTestCase {
  func testSignedWraparoundAcceptsTheArchitecturalHorizonAndRefusesBeyondIt() {
    var hardware = ModelCompareHardware(rule: .signedWraparound, now: 100)
    let horizon = 100 + UInt64(Int64.max)
    XCTAssertTrue(hardware.programDeadline(horizon))
    XCTAssertEqual(hardware.events, [.read, .disarm, .program(horizon)])

    hardware.events.removeAll()
    XCTAssertFalse(hardware.programDeadline(horizon + 1))
    XCTAssertEqual(hardware.events, [.read])
  }

  func testSignedWraparoundClampsACompareThatPassedDuringProgramming() {
    var hardware = ModelCompareHardware(rule: .signedWraparound, now: 100)
    XCTAssertTrue(hardware.programDeadline(90))
    XCTAssertEqual(hardware.events, [.read, .disarm, .program(100)])
  }

  func testTscDeadlineRejectsOnlyTheArchitecturalDisarmWord() {
    var hardware = ModelCompareHardware(rule: .nonzeroWord, now: 100)
    XCTAssertFalse(hardware.programDeadline(0))
    XCTAssertEqual(hardware.events, [.read])

    hardware.events.removeAll()
    XCTAssertTrue(hardware.programDeadline(.max))
    XCTAssertEqual(hardware.events, [.read, .disarm, .program(.max)])
  }

  func testSstcAcceptsTheWholeCompareWord() {
    var hardware = ModelCompareHardware(rule: .exactWord, now: 100)
    XCTAssertTrue(hardware.programDeadline(0))
    XCTAssertEqual(hardware.events, [.read, .disarm, .program(0)])

    hardware.events.removeAll()
    XCTAssertTrue(hardware.programDeadline(.max))
    XCTAssertEqual(hardware.events, [.read, .disarm, .program(.max)])
  }

  func testCancelAndCounterReadAreTheArchitecturalOperations() {
    var hardware = ModelCompareHardware(rule: .exactWord, now: 123)
    XCTAssertEqual(hardware.readCounter(), 123)
    hardware.cancelDeadline()
    XCTAssertEqual(hardware.events, [.read, .disarm])
  }

  /// Compare validation is on every timer reprogram. It is integer edge
  /// logic only: no scan, division or dependence on the number of timers.
  func testCompareValidationBenchmark() {
    var accepted = 0
    measure {
      for i in 0..<1_024 {
        let target = UInt64(i) * 97
        if DeepArchitecturalCompareRule.signedWraparound.compareWord(target, at: 500) != nil {
          accepted &+= 1
        }
        if DeepArchitecturalCompareRule.nonzeroWord.compareWord(target, at: 500) != nil {
          accepted &+= 1
        }
        if DeepArchitecturalCompareRule.exactWord.compareWord(target, at: 500) != nil {
          accepted &+= 1
        }
      }
    }
    XCTAssertNotEqual(accepted, 0)
  }
}
