import SmartCardDevice
import UsbCcid
import UsbCcidSimulation
import XCTest

/// The cost of an operation does not grow with what came before it, with
/// the length of the APDU more than in proportion, or with the number of
/// slots that have nothing to do with it.
final class ScaleTests: XCTestCase {
  private func time(_ work: () throws -> Void) rethrows -> Double {
    let clock = ContinuousClock()
    let start = clock.now
    try work()
    let elapsed = clock.now - start
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  }

  func testAnExchangeCostsTheSameAfterManyThousands() throws {
    var options = SimulatedCardReader.Options()
    options.slots = 2
    let cards = [SimulatedSmartCard(), SimulatedSmartCard()]
    let rig = try Rig(options, cards: cards)
    XCTAssertTrue(try rig.start())
    try rig.powerOn(0)
    try rig.powerOn(1)
    let data = pattern(100, seed: 1)
    let apdu = command(0xa0, data: data, expects: 0)
    let rounds = 12
    let each = 1000
    var seconds: [Double] = []
    var turns: [Int] = []
    for _ in 0..<rounds {
      var used = 0
      seconds.append(
        try time {
          for index in 0..<each {
            let slot = UInt8(index & 1)
            try rig.call { $0.transmit(slot: slot, apdu: apdu, &$1) }.get()
            while try rig.state(slot).activity != .idle {
              try rig.turn()
              used += 1
              XCTAssertLessThan(used, each * 200)
            }
            XCTAssertEqual(try rig.driver.takeResponse(slot: slot).get(), data + [0x90, 0x00])
          }
        })
      turns.append(used)
    }
    XCTAssertEqual(rig.driver.counters.commandsLost, 0)
    XCTAssertEqual(cards[0].commands + cards[1].commands, rounds * each)
    // The same number of turns each round, whatever came before, and no
    // more time: the second round against the best of the last three.
    XCTAssertEqual(turns.last, turns[1])
    let late = seconds.suffix(3).min()!
    XCTAssertLessThanOrEqual(late, seconds[1] * 1.5 + 0.02)
    print("ccid exchange: \(rounds * each) exchanges, \(turns[1] / each) turns each, "
      + "\(Int(seconds[1] / Double(each) * 1e6)) us early, \(Int(late / Double(each) * 1e6)) us late")
    rig.assertClean(cards)
  }

  func testTheCostOfAnApduIsInProportionToItsLength() throws {
    for level in [SimulatedCardReader.Level.tpdu, .extendedAPDU] {
      var options = SimulatedCardReader.Options()
      options.level = level
      func cost(_ bytes: Int) throws -> (seconds: Double, turns: Int) {
        let inserted = SimulatedSmartCard()
        let rig = try Rig(options, cards: [inserted])
        XCTAssertTrue(try rig.start())
        try rig.powerOn()
        let data = pattern(bytes, seed: bytes)
        var turns = 0
        let seconds = try time {
          for _ in 0..<4 {
            try rig.call {
              $0.transmit(slot: 0, apdu: extendedCommand(0xa0, data: data, expects: 0), &$1)
            }.get()
            while try rig.state().activity != .idle {
              try rig.turn()
              turns += 1
              XCTAssertLessThan(turns, 4_000_000)
            }
            XCTAssertEqual(try rig.driver.takeResponse(slot: 0).get(), data + [0x90, 0x00])
          }
        }
        rig.assertClean([inserted])
        return (seconds, turns)
      }
      let small = try cost(4000)
      let large = try cost(64000)
      // Sixteen times the bytes: sixteen times the blocks, and not the
      // square of it in time.
      XCTAssertLessThanOrEqual(large.turns, small.turns * 17)
      XCTAssertLessThan(large.seconds, small.seconds * 48 + 0.5)
      print("ccid apdu (\(level)): 4000 bytes \(small.turns / 4) turns \(Int(small.seconds * 250_000)) us, "
        + "64000 bytes \(large.turns / 4) turns \(Int(large.seconds * 250_000)) us")
    }
  }

  func testIdleSlotsCostAnExchangeNothing() throws {
    func cost(slots: Int) throws -> Int {
      var options = SimulatedCardReader.Options()
      options.slots = slots
      let inserted = SimulatedSmartCard()
      var cards = [SimulatedSmartCard?](repeating: nil, count: slots)
      cards[slots - 1] = inserted
      let rig = try Rig(options, cards: cards)
      XCTAssertTrue(try rig.start())
      let slot = UInt8(slots - 1)
      try rig.powerOn(slot)
      let apdu = command(0xa0, data: pattern(200, seed: 2), expects: 0)
      var turns = 0
      for _ in 0..<50 {
        try rig.call { $0.transmit(slot: slot, apdu: apdu, &$1) }.get()
        while try rig.state(slot).activity != .idle {
          try rig.turn()
          turns += 1
          XCTAssertLessThan(turns, 100_000)
        }
        XCTAssertNotNil(try rig.driver.takeResponse(slot: slot).get())
      }
      rig.assertClean([inserted])
      return turns
    }
    XCTAssertEqual(try cost(slots: 16), try cost(slots: 1))
  }
}
