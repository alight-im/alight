import PrinterDevice
import UsbPrinter
import UsbPrinterSimulation
import XCTest

/// Benchmarks: a byte costs the same however many have gone before, in
/// both directions, and an abort or a status costs the same however many
/// were served. The cost that is checked is counted in turns of the
/// driver's loop, which the simulation makes exact; the time is printed.
final class ScaleTests: XCTestCase {
  func testByteCostStaysFlat() throws {
    let rig = try Rig()
    rig.keepsEvents = false
    XCTAssertNotNil(try rig.start())
    let clock = ContinuousClock()
    var sentTotal = 0
    var receivedTotal = 0
    var matched = true

    /// Moves `count` bytes each way at once.
    func batch(_ count: Int, seed: Int) throws -> (turns: Int, time: Duration) {
      let outgoing = pattern(count, seed: seed)
      let incoming = pattern(count, seed: seed + 1)
      let sentBefore = rig.sent.count
      rig.client.received.removeAll(keepingCapacity: true)
      var next = 0
      var fed = 0
      var turns = 0
      let time = try clock.measure {
        try rig.run(turns: 400_000) {
          turns += 1
          if fed < count, rig.bytesWaiting < 8192 {
            let end = min(count, fed + 8192)
            rig.respond(Array(incoming[fed..<end]))
            fed = end
          }
          while next < count {
            let end = min(count, next + PrinterStreamLimits.recordBytes)
            guard rig.client.request(.data(Array(outgoing[next..<end]))) else { break }
            next = end
          }
          return rig.client.received.count == count && rig.sent.count - sentBefore == count
        }
      }
      matched = matched && rig.client.received == incoming
        && Array(rig.sent[sentBefore...]) == outgoing
      sentTotal += count
      receivedTotal += count
      return (turns, time)
    }

    _ = try batch(50_000, seed: 1)
    let early = try batch(200_000, seed: 100)
    _ = try batch(2_000_000, seed: 1000)
    let late = try batch(200_000, seed: 10_000)
    XCTAssertTrue(matched, "bytes differ from what was sent")
    // The last transfers' completions are still on their way.
    try rig.run { rig.driver.counters.bytesSent == UInt64(sentTotal) }
    let counters = rig.driver.counters
    XCTAssertEqual(counters.bytesSent, UInt64(sentTotal))
    XCTAssertEqual(counters.bytesReceived, UInt64(receivedTotal))
    XCTAssertEqual(counters.bytesDiscarded + counters.receiveErrors + counters.recordsRefused, 0)
    rig.assertClean()
    print(
      "IPP over USB: 200000 bytes each way in \(late.turns) turns, \(late.time / 400) a kilobyte",
      "(\(early.turns) turns, \(early.time / 400) early) after \(sentTotal) bytes each way")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }

  func testAbortAndStatusCostStayFlat() throws {
    let rig = try Rig()
    rig.keepsEvents = false
    XCTAssertNotNil(try rig.start())
    let clock = ContinuousClock()
    var total = 0

    /// `count` exchanges given up midway, each with a status read and a
    /// short exchange after it that must arrive whole.
    func batch(_ count: Int) throws -> (turns: Int, time: Duration) {
      var turns = 0
      let time = try clock.measure {
        for round in 0..<count {
          let restarts = rig.client.restarts
          let statuses = rig.client.statuses.count
          rig.adapter.holdsOutput = [0]
          rig.client.send(pattern(2000, seed: round))
          rig.respond(pattern(300, seed: round + 1))
          for _ in 0..<4 {
            try rig.turn()
            turns += 1
          }
          rig.collect(rig.driver.abortExchange())
          rig.collect(rig.driver.requestStatus())
          rig.adapter.holdsOutput = []
          try rig.run(turns: 4000) {
            turns += 1
            return rig.client.restarts == restarts + 1 && !rig.driver.isAborting
              && rig.client.statuses.count == statuses + 1
          }
          let before = rig.sent.count
          rig.client.send([UInt8(truncatingIfNeeded: round), 1, 2])
          try rig.run(turns: 4000) {
            turns += 1
            return rig.sent.count == before + 3
          }
          XCTAssertEqual(Array(rig.sent[before...]), [UInt8(truncatingIfNeeded: round), 1, 2])
        }
      }
      total += count
      return (turns, time)
    }

    _ = try batch(50)
    let early = try batch(300)
    _ = try batch(3000)
    let late = try batch(300)
    XCTAssertEqual(rig.driver.counters.aborts, UInt64(total))
    XCTAssertEqual(rig.adapter.softResets[0], total)
    rig.assertClean()
    print(
      "IPP over USB: 300 aborts in \(late.turns) turns, \(late.time / 300) each",
      "(\(early.turns) turns, \(early.time / 300) early) after \(total) aborts")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }
}
