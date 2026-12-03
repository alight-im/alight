import SerialPort
import UsbSerial
import UsbSerialSimulation
import XCTest

/// Benchmarks: a byte costs the same however many have gone before, in
/// both directions, and a line request costs the same however many were
/// answered. The cost that is checked is counted in turns of the driver's
/// loop, which the simulation makes exact; the time is printed.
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
      let sentBefore = rig.adapter.sent.count
      rig.client.received.removeAll(keepingCapacity: true)
      var next = 0
      var fed = 0
      var turns = 0
      let time = try clock.measure {
        try rig.run(turns: 400_000) {
          turns += 1
          // The line delivers no faster than the host takes.
          if fed < count, rig.adapter.bytesWaiting < 8192 {
            let end = min(count, fed + 8192)
            rig.adapter.receive(Array(incoming[fed..<end]))
            fed = end
          }
          while next < count {
            let end = min(count, next + SerialStreamLimits.recordBytes)
            guard rig.client.request(.data(Array(outgoing[next..<end]))) else { break }
            next = end
          }
          return rig.client.received.count == count
            && rig.adapter.sent.count - sentBefore == count
        }
      }
      matched = matched && rig.client.received == incoming
        && Array(rig.adapter.sent[sentBefore...]) == outgoing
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
    XCTAssertEqual(counters.bytesLost + counters.receiveErrors + counters.recordsRefused, 0)
    rig.assertClean()
    print(
      "CDC ACM: 200000 bytes each way in \(late.turns) turns, \(late.time / 400) a kilobyte",
      "(\(early.turns) turns, \(early.time / 400) early) after \(sentTotal) bytes each way")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }

  func testLineRequestCostStaysFlat() throws {
    let rig = try Rig()
    rig.keepsEvents = false
    XCTAssertNotNil(try rig.start())
    let clock = ContinuousClock()
    var tag: UInt32 = 0

    /// `count` requests, each between bytes, each answered.
    func batch(_ count: Int) throws -> (turns: Int, time: Duration) {
      rig.client.replies.removeAll(keepingCapacity: true)
      var asked = 0
      var turns = 0
      let time = try clock.measure {
        try rig.run(turns: 400_000) {
          turns += 1
          while asked < count, rig.client.request(.data([UInt8(truncatingIfNeeded: asked)])) {
            tag += 1
            let lines: SerialControlLines = asked % 2 == 0 ? .dataTerminalReady : []
            guard rig.client.request(.setControlLines(lines, tag: tag)) else { break }
            asked += 1
          }
          return rig.client.replies.count == count
        }
      }
      XCTAssertEqual(rig.client.replies.values.filter { $0 == .done }.count, count)
      return (turns, time)
    }

    _ = try batch(200)
    let early = try batch(1000)
    _ = try batch(10_000)
    let late = try batch(1000)
    rig.assertClean()
    print(
      "CDC ACM: 1000 line requests in \(late.turns) turns, \(late.time / 1000) each",
      "(\(early.turns) turns, \(early.time / 1000) early) after \(tag) requests")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }
}
