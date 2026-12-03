import TarwinNetWire
import UsbNetwork
import UsbNetworkSimulation
import XCTest

/// Benchmarks: a frame costs the same however many have gone before, in
/// both directions and under both models. The cost that is checked is
/// counted in turns of the driver's loop, which the simulation makes
/// exact; the time is printed.
final class ScaleTests: XCTestCase {
  private func measure(_ model: SimulatedNetworkAdapter.Model, name: String) throws {
    var options = SimulatedNetworkAdapter.Options()
    options.model = model
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    let clock = ContinuousClock()
    let sizes = [60, 590, 1514, 128, 1024, 342]
    // Buffers the driver holds, which stay lent from one batch to the next.
    var lent = 0

    /// Sends and receives `count` frames each way at once.
    func batch(_ count: Int, seed: Int) throws -> (turns: Int, time: Duration) {
      let outgoing = (0..<count).map { frame(sizes[$0 % sizes.count], seed: seed + $0) }
      let incoming = (0..<count).map { frame(sizes[($0 + 3) % sizes.count], seed: seed - $0) }
      let sentBefore = rig.adapter.sent.count
      var next = 0
      var fed = 0
      var seen = rig.done.count
      var got = 0
      var matched = true
      var turns = 0
      let time = try clock.measure {
        try rig.run(turns: 200_000) {
          turns += 1
          while seen < rig.done.count {
            if rig.done[seen].direction == .receive {
              matched = matched && got < count && rig.received(rig.done[seen]) == incoming[got]
              got += 1
              lent -= 1
            }
            seen += 1
          }
          rig.recycle()
          rig.done.removeAll(keepingCapacity: true)
          seen = 0
          // The network delivers no faster than the host takes.
          while fed < count, rig.adapter.framesWaiting < 64 {
            rig.adapter.receive(incoming[fed])
            fed += 1
          }
          while lent < 64, (try? rig.post()) ?? nil != nil { lent += 1 }
          while next < count, next - (rig.adapter.sent.count - sentBefore) < 64,
            (try? rig.send(outgoing[next])) ?? nil != nil
          { next += 1 }
          return got == count && rig.adapter.sent.count - sentBefore == count
        }
      }
      XCTAssertTrue(matched, "received frames differ from what the network delivered")
      XCTAssertEqual(got, count)
      XCTAssertEqual(Array(rig.adapter.sent[sentBefore...]), outgoing)
      return (turns, time)
    }

    _ = try batch(500, seed: 1)
    let early = try batch(2000, seed: 10_000)
    _ = try batch(20_000, seed: 100_000)
    let late = try batch(2000, seed: 1_000_000)
    let statistics = rig.driver.statistics
    XCTAssertEqual(statistics.framesSent, 24_500)
    XCTAssertEqual(statistics.framesReceived, 24_500)
    XCTAssertEqual(statistics.transmitErrors + statistics.receiveErrors + statistics.recordsRefused, 0)
    rig.assertClean()
    print(
      "\(name): 2000 frames each way in \(late.turns) turns, \(late.time / 4000) a frame",
      "(\(early.turns) turns, \(early.time / 4000) early) after 24500 frames each way")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }

  func testNetworkControlFrameCostStaysFlat() throws {
    try measure(.networkControl, name: "CDC NCM")
  }

  func testEthernetControlFrameCostStaysFlat() throws {
    try measure(.ethernetControl, name: "CDC ECM")
  }
}
