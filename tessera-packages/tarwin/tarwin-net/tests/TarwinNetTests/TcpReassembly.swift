import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// `TcpReassembly` over storage the test owns, as the kernel will hold it.
private struct Stream {
  var core: TcpReassembly
  var ring: [UInt8]
  var runs: [UInt64]

  init(next: UInt32, capacity: Int, maxGaps: Int = 16, sack: Bool = true) {
    core = TcpReassembly(next: next, capacity: capacity, maxGaps: maxGaps, sackNegotiated: sack)!
    ring = [UInt8](repeating: 0xee, count: capacity)
    runs = [UInt64](repeating: 0, count: maxGaps)
  }

  mutating func receive(_ sequence: UInt32, _ payload: [UInt8], flags: UInt8 = 0x10) -> Bool {
    payload.withUnsafeBytes { payload in
      ring.withUnsafeMutableBytes { ring in
        runs.withUnsafeMutableBufferPointer {
          core.receive(
            sequence: sequence, flags: flags, payload: PacketBytes(payload), ring: ring, runs: $0)
        }
      }
    }
  }

  var ack: TcpReceiveAck { runs.withUnsafeBufferPointer { core.acknowledgement(runs: $0) } }

  mutating func read(_ limit: Int) -> [UInt8] {
    var out: [UInt8] = []
    _ = ring.withUnsafeBytes { ring in
      runs.withUnsafeMutableBufferPointer {
        core.read(upTo: limit, ring: ring, runs: $0) { piece in
          for i in 0..<piece.count { out.append(piece[i]) }
          return true
        }
      }
    }
    return out
  }
}

final class TcpReassemblyTests: XCTestCase {
  func testOutOfOrderRunsAreReportedMostRecentFirstAndJoinWhenTheGapFills() {
    var s = Stream(next: 1000, capacity: 64)
    XCTAssertTrue(s.receive(1010, [10, 11]))
    XCTAssertTrue(s.receive(1020, [20, 21, 22]))
    XCTAssertEqual(s.ack.next, 1000)
    XCTAssertEqual(s.ack.sackCount, 2)
    XCTAssertEqual(s.ack.sack(0), SackBlock(left: 1020, right: 1023))
    XCTAssertEqual(s.ack.sack(1), SackBlock(left: 1010, right: 1012))
    // Touching the older run makes it the most recent one.
    XCTAssertTrue(s.receive(1012, [12]))
    XCTAssertEqual(s.ack.sack(0), SackBlock(left: 1010, right: 1013))
    XCTAssertEqual(s.read(8), [])
    // Filling from the front joins everything up to the next hole.
    XCTAssertTrue(s.receive(1000, Array(0..<10)))
    XCTAssertEqual(s.ack.next, 1013)
    XCTAssertEqual(s.ack.sackCount, 1)
    XCTAssertEqual(s.read(64), Array(0..<13))
    XCTAssertEqual(s.ack.sack(0), SackBlock(left: 1020, right: 1023))
  }

  func testTheFirstCopyOfAByteWinsAcrossTheRingSeam() {
    var s = Stream(next: 0xffff_fff0, capacity: 16)
    XCTAssertTrue(s.receive(0xffff_fff0, Array(0..<12)))
    XCTAssertEqual(s.read(12), Array(0..<12))
    // The next 16 bytes straddle both the ring's end and sequence zero.
    XCTAssertTrue(s.receive(0xffff_fffc &+ 6, [106, 107, 108]))
    XCTAssertTrue(s.receive(0xffff_fffc, (0..<16).map { UInt8(200 + $0) }))
    XCTAssertEqual(
      s.read(16), [200, 201, 202, 203, 204, 205, 106, 107, 108, 209, 210, 211, 212, 213, 214, 215])
    XCTAssertEqual(s.ack.next, 12)
  }

  func testARunBeyondTheGapBudgetIsNotRetainedOrAcknowledged() {
    var s = Stream(next: 0, capacity: 64, maxGaps: 2)
    XCTAssertTrue(s.receive(10, [1]))
    XCTAssertTrue(s.receive(20, [2]))
    XCTAssertTrue(s.receive(30, [3]))
    XCTAssertEqual(s.ack.sackCount, 2)
    XCTAssertTrue(s.receive(0, Array(repeating: 9, count: 30)))
    // Byte 30 was refused, so the stream ends where the fill ended.
    XCTAssertEqual(s.ack.next, 30)
    XCTAssertEqual(s.ack.sackCount, 0)
  }

  func testControlSegmentsAreLeftToTheOwner() {
    var s = Stream(next: 0, capacity: 8)
    XCTAssertFalse(s.receive(0, [1], flags: 0x12))  // SYN
    XCTAssertFalse(s.receive(0, [1], flags: 0x14))  // RST
    XCTAssertFalse(s.receive(0, [1], flags: 0x08))  // no ACK
    XCTAssertEqual(s.ack.next, 0)
    XCTAssertTrue(s.receive(0, [1], flags: 0x11))
    XCTAssertTrue(s.ack.finished)
    XCTAssertEqual(s.ack.next, 2)
  }

  func testSackOptionWriterEmitsOnlyWholeBlocksThatFit() {
    var s = Stream(next: 0, capacity: 64)
    for at in [10, 20, 30, 40] as [UInt32] { XCTAssertTrue(s.receive(at, [1])) }
    let ack = s.ack
    func option(room: Int, available: Int) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: room)
      let n = out.withUnsafeMutableBytes { raw -> Int in
        var writer = PacketWriter(raw)
        let n = ack.writeSackOption(to: &writer, available: available)
        XCTAssertEqual(n, writer.count)
        return n
      }
      return Array(out[..<n])
    }
    XCTAssertEqual(option(room: 40, available: 9), [])
    XCTAssertEqual(option(room: 9, available: 40), [])
    let two = option(room: 40, available: 25)
    XCTAssertEqual(two.count, 18)
    XCTAssertEqual(Int(two[1]), two.count)
    XCTAssertEqual(Array(two[2..<10]), [0, 0, 0, 40, 0, 0, 0, 41])
    XCTAssertEqual(option(room: 40, available: 40), ack.sackOption(available: 40))
    XCTAssertEqual(ack.sacks.count, 4)
  }

  func testRefusesSizesOutsideItsLimits() {
    XCTAssertNil(TcpReassembly(next: 0, capacity: 0, sackNegotiated: true))
    XCTAssertNil(
      TcpReassembly(next: 0, capacity: TcpReassembly.capacityLimit + 1, sackNegotiated: true))
    XCTAssertNil(TcpReassembly(next: 0, capacity: 8, maxGaps: 0, sackNegotiated: true))
    XCTAssertNil(
      TcpReassembly(
        next: 0, capacity: 8, maxGaps: TcpReassembly.gapLimit + 1, sackNegotiated: true))
    XCTAssertNil(TcpReassembly(next: 0, capacity: 8, sackNegotiated: true, swsMss: 0))
  }
}

/// Taking a segment and handing it to the reader touch only that segment's
/// bytes: the cost must not grow with the size of the receive buffer.
final class TcpReassemblyBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testSegmentCostDoesNotGrowWithTheReceiveBuffer() {
    let segment = [UInt8](repeating: 7, count: 1448)
    func measure(capacity: Int) -> UInt64 {
      var s = Stream(next: 0, capacity: capacity)
      let rounds = 20_000
      var best = UInt64.max
      var sequence: UInt32 = 0
      var taken = 0
      for _ in 0..<5 {
        let start = Self.nanoseconds()
        for _ in 0..<rounds {
          // Second segment first, then the first: one run is made, joined
          // and read each round, crossing the ring's seam as it goes.
          _ = s.receive(sequence &+ 1448, segment)
          _ = s.receive(sequence, segment)
          sequence = sequence &+ 2896
          taken += s.ring.withUnsafeBytes { ring in
            s.runs.withUnsafeMutableBufferPointer {
              s.core.read(upTo: 2896, ring: ring, runs: $0) { _ in true }
            }
          }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertEqual(taken, rounds * 5 * 2896)
      return best
    }
    let small = measure(capacity: 8 * 1448)
    let large = measure(capacity: TcpReassembly.capacityLimit)
    print("tcp-reassembly small=\(small)ns large=\(large)ns per-round=\(large / 20_000)ns")
    XCTAssertLessThanOrEqual(
      large, small * 6, "reassembly grew from \(small) to \(large) ns with the receive buffer")
  }
}
