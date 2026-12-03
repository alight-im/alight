import BluetoothTransport
import UsbBluetooth
import UsbBluetoothSimulation
import XCTest

/// Benchmarks: a packet costs the same however many have gone before, in
/// every direction. The cost that is checked is counted in turns of the
/// driver's loop, which the simulation makes exact; the time is printed.
final class ScaleTests: XCTestCase {
  func testDataPacketCostStaysFlat() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    try rig.send(.command, command(0x1802, [1]))
    XCTAssertTrue(try rig.run { rig.client.events.count == 1 })
    let clock = ContinuousClock()
    var total = 0
    var matched = true

    /// `count` data packets through the controller and back, each with
    /// its Number Of Completed Packets event.
    func batch(_ count: Int, seed: Int) throws -> (turns: Int, time: Duration) {
      rig.client.packets.removeAll(keepingCapacity: true)
      let takenBefore = rig.adapter.dataTaken.count
      var next = 0
      var turns = 0
      var received = 0
      var events = 0
      let time = try clock.measure {
        try rig.run(turns: 2_000_000) {
          turns += 1
          while next < count, rig.client.send(.data, dataPacket(1 + next % 1000, seed: seed + next)) {
            next += 1
          }
          for packet in rig.client.packets {
            if packet.kind == .event {
              events += 1
            } else {
              matched = matched && packet.bytes == dataPacket(1 + received % 1000, seed: seed + received)
              received += 1
            }
          }
          rig.client.packets.removeAll(keepingCapacity: true)
          return received == count && events == count
        }
      }
      XCTAssertEqual(rig.adapter.dataTaken.count - takenBefore, count)
      total += count
      return (turns, time)
    }

    _ = try batch(200, seed: 1)
    let early = try batch(1000, seed: 10_000)
    _ = try batch(10_000, seed: 100_000)
    let late = try batch(1000, seed: 10_000)
    XCTAssertTrue(matched, "packets differ from what was sent")
    try rig.run { rig.driver.counters.dataPacketsSent == UInt64(total) }
    let counters = rig.driver.counters
    XCTAssertEqual(counters.dataPacketsSent, UInt64(total))
    XCTAssertEqual(counters.dataPacketsReceived, UInt64(total))
    XCTAssertEqual(counters.eventsReceived, UInt64(total) + 1)
    XCTAssertEqual(counters.packetsLost + counters.receiveErrors + counters.recordsRefused, 0)
    rig.assertClean()
    print(
      "Bluetooth USB: 1000 data packets each way in \(late.turns) turns, \(late.time / 1000) each",
      "(\(early.turns) turns, \(early.time / 1000) early) after \(total) packets")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }

  func testCommandCostStaysFlat() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    let clock = ContinuousClock()
    var total = 0

    /// `count` commands, each answered.
    func batch(_ count: Int) throws -> (turns: Int, time: Duration) {
      rig.client.packets.removeAll(keepingCapacity: true)
      var next = 0
      var answered = 0
      var turns = 0
      let time = try clock.measure {
        try rig.run(turns: 2_000_000) {
          turns += 1
          while next < count, rig.client.send(.command, command(0x1009)) { next += 1 }
          answered += rig.client.packets.count
          rig.client.packets.removeAll(keepingCapacity: true)
          return answered == count
        }
      }
      total += count
      return (turns, time)
    }

    _ = try batch(200)
    let early = try batch(1000)
    _ = try batch(10_000)
    let late = try batch(1000)
    XCTAssertEqual(rig.driver.counters.commandsSent, UInt64(total))
    XCTAssertEqual(rig.driver.counters.eventsReceived, UInt64(total))
    XCTAssertEqual(rig.adapter.commands.count, total)
    rig.assertClean()
    print(
      "Bluetooth USB: 1000 commands in \(late.turns) turns, \(late.time / 1000) each",
      "(\(early.turns) turns, \(early.time / 1000) early) after \(total) commands")
    XCTAssertLessThanOrEqual(late.turns * 10, early.turns * 11)
  }
}
