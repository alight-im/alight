import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The allocation-free MPTCP data planes (decision NET-054) over storage
/// the test owns. `MptcpData.swift` covers the protocol rules through the
/// growing forms; these cover what fixed storage adds: wrapping, refusal
/// when full, moving, and cost.
final class MpStreamTests: XCTestCase {
  /// A send stream with its storage.
  private final class Sender {
    var core: MpSendStream
    let ring: UnsafeMutableRawBufferPointer
    let words: UnsafeMutableBufferPointer<UInt64>
    init(idsn: UInt64 = 1000, capacity: Int, maxChunks: Int) {
      core = MpSendStream(idsn: idsn, capacity: capacity, maxChunks: maxChunks)!
      ring = .allocate(byteCount: capacity, alignment: 1)
      words = .allocate(capacity: MpSendStream.storageWords(maxChunks: maxChunks)!)
      words.initialize(repeating: 0)
    }
    deinit {
      ring.deallocate()
      words.deallocate()
    }
    func write(_ bytes: [UInt8]) -> Bool {
      bytes.withUnsafeBytes { core.write(PacketBytes($0), ring: ring, words: words) }
    }
    func schedule(_ subflow: UInt64, _ limit: Int) -> (MpMapping, [UInt8])? {
      core.schedule(subflow: subflow, limit: limit, ring: ring, words: words).map {
        ($0.0, Self.bytes($0.1))
      }
    }
    /// Subflow and data acknowledgment of one mapping.
    func settle(_ mapping: MpMapping) {
      core.chunkSubflowAcknowledged(dsn: mapping.dsn, subflow: mapping.subflow, words: words)
      core.dataAck(mapping.end, words: words)
    }
    static func bytes(_ view: PacketBytes) -> [UInt8] { (0..<view.count).map { view[$0] } }
    /// Schedule everything owed on one subflow, in order.
    func drain(_ subflow: UInt64, limit: Int = 1 << 20) -> (dsn: UInt64, bytes: [UInt8])? {
      var first: UInt64?
      var all: [UInt8] = []
      while let (mapping, bytes) = schedule(subflow, limit) {
        if first == nil { first = mapping.dsn }
        XCTAssertEqual(mapping.dsn, first! &+ UInt64(all.count))
        all += bytes
        if mapping.payloadBytes == 0 { break }
      }
      return first.map { ($0, all) }
    }
  }

  /// A receive stream with its storage.
  private final class Receiver {
    var core: MpReceiveStream
    var ring: UnsafeMutableRawBufferPointer
    let runs: UnsafeMutableBufferPointer<UInt64>
    var delivered: [UInt8] = []
    init(idsn: UInt64 = 1000, capacity: Int, maxRuns: Int = 16) {
      core = MpReceiveStream(idsn: idsn, capacity: capacity, maxRuns: maxRuns)!
      ring = .allocate(byteCount: capacity, alignment: 1)
      runs = .allocate(capacity: maxRuns)
      runs.initialize(repeating: 0)
    }
    deinit {
      ring.deallocate()
      runs.deallocate()
    }
    @discardableResult
    func receive(_ dsn: UInt64, _ bytes: [UInt8], fin: Bool = false) -> Bool {
      bytes.withUnsafeBytes {
        core.receive(dsn: dsn, payload: PacketBytes($0), dataFin: fin, ring: ring, runs: runs) {
          delivered += Sender.bytes($0)
        }
      }
    }
    func grow(to capacity: Int) -> Bool {
      let larger = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 1)
      guard core.move(from: ring, into: larger, capacity: capacity, runs: runs) else {
        larger.deallocate()
        return false
      }
      ring.deallocate()
      ring = larger
      return true
    }
  }

  private func pattern(_ from: Int, _ count: Int) -> [UInt8] {
    (from..<from + count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 3) }
  }

  // MARK: Send

  func testSizesOutsideTheBoundsAreRefused() {
    XCTAssertNil(MpSendStream(idsn: 0, capacity: 0, maxChunks: 4))
    XCTAssertNil(MpSendStream(idsn: 0, capacity: 64, maxChunks: 0))
    XCTAssertNil(MpSendStream(idsn: 0, capacity: MpSendStream.capacityLimit + 1, maxChunks: 4))
    XCTAssertNil(MpSendStream(idsn: 0, capacity: 64, maxChunks: MpSendStream.chunkLimit + 1))
    XCTAssertNil(MpSendStream.storageWords(maxChunks: MpSendStream.chunkLimit + 1))
    XCTAssertNil(MpReceiveStream(idsn: 0, capacity: MpReceiveStream.capacityLimit + 1))
    XCTAssertNil(MpReceiveStream(idsn: 0, capacity: 64, maxRuns: MpReceiveStream.runLimit + 1))
    XCTAssertNil(MpReceiveStream(idsn: 0, capacity: 64, maxRuns: 0))
  }

  func testWriteIsAllOrNoneAndRoomReturnsWithAcknowledgment() {
    let sender = Sender(capacity: 8, maxChunks: 4)
    XCTAssertTrue(sender.write(pattern(0, 6)))
    XCTAssertFalse(sender.write(pattern(6, 3)))
    XCTAssertEqual(sender.core.bufferedBytes, 6)
    XCTAssertTrue(sender.write(pattern(6, 2)))
    XCTAssertFalse(sender.write([1]))
    let (mapping, bytes) = sender.schedule(1, 5)!
    XCTAssertEqual(bytes, pattern(0, 5))
    // Scheduled data still occupies the ring until it is acknowledged.
    XCTAssertFalse(sender.write([1]))
    sender.settle(mapping)
    XCTAssertEqual(sender.core.bufferedBytes, 3)
    XCTAssertTrue(sender.write(pattern(8, 5)))
    XCTAssertFalse(sender.write([1]))
  }

  func testDataWrittenAcrossTheRingEndIsSentInOrder() {
    let sender = Sender(capacity: 8, maxChunks: 4)
    var sent: [UInt8] = []
    var written = 0
    // Many laps of a small ring with writes that straddle its end.
    for round in 0..<40 {
      let count = 3 + round % 4
      XCTAssertTrue(sender.write(pattern(written, count)))
      written += count
      while let (mapping, bytes) = sender.schedule(UInt64(round % 2), 5) {
        XCTAssertEqual(mapping.dsn, 1000 + UInt64(sent.count))
        XCTAssertEqual(mapping.payloadBytes, bytes.count)
        sent += bytes
        sender.settle(mapping)
      }
      XCTAssertEqual(sender.core.bufferedBytes, 0)
    }
    XCTAssertEqual(sent, pattern(0, written))
  }

  func testScheduleStopsAtTheChunkBoundAndResumesWhenOneSettles() {
    let sender = Sender(capacity: 64, maxChunks: 3)
    XCTAssertTrue(sender.write(pattern(0, 40)))
    var issued: [MpMapping] = []
    while let (mapping, _) = sender.schedule(1, 4) { issued.append(mapping) }
    XCTAssertEqual(issued.count, sender.core.maxChunks)
    XCTAssertEqual(sender.core.issuedChunks, sender.core.maxChunks)
    sender.settle(issued[0])
    let next = sender.schedule(1, 4)
    XCTAssertEqual(next?.0.dsn, issued.last!.end)
    XCTAssertEqual(next?.1, pattern(12, 4))
    XCTAssertNil(sender.schedule(1, 4))
  }

  func testAFailedSubflowsDataIsSentAgainInOrderAcrossTheRingEnd() {
    let sender = Sender(capacity: 16, maxChunks: 8)
    // Advance the ring so the next data straddles its end.
    XCTAssertTrue(sender.write(pattern(0, 10)))
    sender.settle(sender.schedule(1, 10)!.0)
    XCTAssertTrue(sender.write(pattern(10, 14)))
    var onTwo: [MpMapping] = []
    for index in 0..<4 {
      let (mapping, _) = sender.schedule(UInt64(1 + index % 2), 3)!
      if mapping.subflow == 2 { onTwo.append(mapping) }
    }
    // Subflow 2's TCP acknowledgment does not keep its data from returning.
    sender.core.chunkSubflowAcknowledged(dsn: onTwo[0].dsn, subflow: 2, words: sender.words)
    sender.core.subflowFailed(2, words: sender.words)
    var resent: [(UInt64, [UInt8])] = []
    while resent.count < onTwo.count, let (mapping, bytes) = sender.schedule(3, 3) {
      resent.append((mapping.dsn, bytes))
    }
    XCTAssertEqual(resent.map(\.0), onTwo.map(\.dsn))
    for (dsn, bytes) in resent {
      XCTAssertEqual(bytes, pattern(Int(dsn - 1000), bytes.count))
    }
    // Never-sent data follows the returned data.
    let rest = sender.drain(3)
    XCTAssertEqual(rest?.dsn, 1000 + 10 + 12)
    XCTAssertEqual(rest?.bytes, pattern(22, 2))
  }

  func testMovingToLargerStorageKeepsDataChunksAndFin() {
    let sender = Sender(capacity: 16, maxChunks: 2)
    XCTAssertTrue(sender.write(pattern(0, 12)))
    sender.settle(sender.schedule(1, 12)!.0)
    XCTAssertTrue(sender.write(pattern(12, 14)))
    let first = sender.schedule(1, 2)!.0
    let second = sender.schedule(2, 2)!.0
    XCTAssertNil(sender.schedule(1, 2))
    XCTAssertTrue(sender.core.writeFin())

    let ring = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 1)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: MpSendStream.storageWords(maxChunks: 8)!)
    defer {
      ring.deallocate()
      words.deallocate()
    }
    var core = sender.core
    // Storage too small for what is held changes nothing.
    XCTAssertFalse(
      core.move(from: sender.ring, sender.words, into: ring, words, capacity: 8, maxChunks: 8))
    XCTAssertFalse(
      core.move(from: sender.ring, sender.words, into: ring, words, capacity: 64, maxChunks: 1))
    XCTAssertTrue(
      core.move(from: sender.ring, sender.words, into: ring, words, capacity: 64, maxChunks: 8))
    XCTAssertEqual(core.bufferedBytes, 14)
    XCTAssertEqual(core.issuedChunks, 2)

    var sent: [UInt8] = []
    var sawFin = false
    var end = second.end
    while let (mapping, bytes) = core.schedule(subflow: 1, limit: 100, ring: ring, words: words) {
      XCTAssertEqual(mapping.dsn, 1000 + 16 + UInt64(sent.count))
      sent += Sender.bytes(bytes)
      sawFin = sawFin || mapping.dataFin
      end = mapping.end
      core.chunkSubflowAcknowledged(dsn: mapping.dsn, subflow: 1, words: words)
    }
    XCTAssertEqual(sent, pattern(16, 10))
    XCTAssertTrue(sawFin)
    // The chunks issued before the move still settle.
    XCTAssertEqual(core.chunkSubflowAcknowledged(dsn: first.dsn, subflow: 1, words: words), 2)
    XCTAssertEqual(core.chunkSubflowAcknowledged(dsn: second.dsn, subflow: 2, words: words), 2)
    XCTAssertNil(core.chunkSubflowAcknowledged(dsn: second.dsn, subflow: 2, words: words))
    XCTAssertTrue(core.dataAck(end, words: words))
    XCTAssertEqual(core.bufferedBytes, 0)
    XCTAssertNil(core.unacknowledgedTip)
  }

  // MARK: Receive

  func testAdjacentPiecesOfOneMappingKeepPositionsAndTheFinCompletesOnce() {
    let receiver = Receiver(capacity: 16, maxRuns: 4)
    XCTAssertFalse(receiver.receive(1000, [1, 2, 3]))
    XCTAssertTrue(receiver.receive(1003, [4, 5], fin: true))
    XCTAssertEqual(receiver.delivered, [1, 2, 3, 4, 5])
    XCTAssertEqual(receiver.core.dataAck, 1006)
  }

  func testHeldDataAcrossTheRingEndDeliversInOrder() {
    let receiver = Receiver(capacity: 8)
    var next = 0
    // Each round holds a piece ahead, then fills the gap; the held piece
    // straddles the ring's end on most rounds.
    for round in 0..<50 {
      let gap = 1 + round % 3
      let held = 2 + round % 4
      receiver.receive(1000 + UInt64(next + gap), pattern(next + gap, held))
      XCTAssertEqual(receiver.core.dataAck, 1000 + UInt64(next))
      receiver.receive(1000 + UInt64(next), pattern(next, gap))
      next += gap + held
      XCTAssertEqual(receiver.core.dataAck, 1000 + UInt64(next))
    }
    XCTAssertEqual(receiver.delivered, pattern(0, next))
  }

  func testDataBeyondTheRingIsDroppedWholeAndTakenWhenResent() {
    let receiver = Receiver(capacity: 8)
    // Reaches one position past the ring: none of it is held.
    receiver.receive(1004, pattern(4, 5))
    receiver.receive(1000, pattern(0, 4))
    XCTAssertEqual(receiver.core.dataAck, 1004)
    XCTAssertEqual(receiver.delivered, pattern(0, 4))
    receiver.receive(1006, pattern(6, 5))
    receiver.receive(1004, pattern(4, 2))
    XCTAssertEqual(receiver.core.dataAck, 1011)
    XCTAssertEqual(receiver.delivered, pattern(0, 11))
  }

  func testInOrderDataLargerThanTheRingIsDelivered() {
    let receiver = Receiver(capacity: 4)
    receiver.receive(1000, pattern(0, 100))
    XCTAssertEqual(receiver.delivered, pattern(0, 100))
    let none = Receiver(capacity: 0)
    none.receive(1001, [9])
    XCTAssertTrue(none.receive(1000, pattern(0, 3), fin: true))
    XCTAssertEqual(none.delivered, pattern(0, 3))
    XCTAssertEqual(none.core.dataAck, 1004)
  }

  func testAPieceNeedingMoreRunsThanThereAreIsDroppedAndLaterTaken() {
    let receiver = Receiver(capacity: 64, maxRuns: 2)
    receiver.receive(1002, pattern(2, 1))
    receiver.receive(1006, pattern(6, 1))
    receiver.receive(1010, pattern(10, 1))  // No run free.
    // A piece joining held runs needs no new run.
    receiver.receive(1003, pattern(3, 3))
    receiver.receive(1000, pattern(0, 2))
    XCTAssertEqual(receiver.core.dataAck, 1007)
    receiver.receive(1007, pattern(7, 4))
    XCTAssertEqual(receiver.core.dataAck, 1011)
    XCTAssertEqual(receiver.delivered, pattern(0, 11))
  }

  func testGrowingTheRingKeepsHeldData() {
    let receiver = Receiver(capacity: 8)
    // Move the ring's origin so held data wraps.
    receiver.receive(1000, pattern(0, 6))
    receiver.receive(1008, pattern(8, 5))
    receiver.receive(1020, pattern(20, 2))  // Outside the small ring.
    XCTAssertTrue(receiver.grow(to: 32))
    XCTAssertFalse(receiver.grow(to: 16))
    receiver.receive(1020, pattern(20, 2))
    receiver.receive(1013, pattern(13, 7))
    receiver.receive(1006, pattern(6, 2))
    XCTAssertEqual(receiver.core.dataAck, 1022)
    XCTAssertEqual(receiver.delivered, pattern(0, 22))
  }

  func testNothingIsDeliveredAfterTheFin() {
    let receiver = Receiver(capacity: 16)
    receiver.receive(1004, pattern(4, 2))
    XCTAssertFalse(receiver.receive(1002, pattern(2, 2), fin: true))  // Held data lies past it.
    XCTAssertFalse(receiver.receive(1006, [], fin: true))
    receiver.receive(1008, pattern(8, 2))  // Past the fin.
    XCTAssertTrue(receiver.receive(1000, pattern(0, 4)))
    XCTAssertEqual(receiver.delivered, pattern(0, 6))
    XCTAssertEqual(receiver.core.dataAck, 1007)
    XCTAssertFalse(receiver.receive(1007, pattern(7, 3)))
    XCTAssertEqual(receiver.delivered, pattern(0, 6))
    XCTAssertEqual(receiver.core.dataAck, 1007)
  }

  // MARK: Benchmarks

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
  }

  /// Benchmark: writing, scheduling and settling one segment costs the
  /// same with tens of thousands of chunks outstanding as with a few.
  func testSendCostDoesNotGrowWithOutstandingChunks() {
    func measure(outstanding: Int) -> Double {
      let segment = 64
      let sender = Sender(capacity: (outstanding + 2) * segment, maxChunks: outstanding + 2)
      let data = pattern(0, segment)
      var oldest: UInt64 = 1000
      for _ in 0..<outstanding {
        XCTAssertTrue(sender.write(data))
        XCTAssertNotNil(sender.schedule(1, segment))
      }
      let iterations = 200_000
      var settled = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        let issued = data.withUnsafeBytes {
          sender.core.write(PacketBytes($0), ring: sender.ring, words: sender.words)
            && sender.core.schedule(
              subflow: 1, limit: segment, ring: sender.ring, words: sender.words) != nil
        }
        guard issued else { continue }
        // The newest chunk's subflow acknowledgment, then the oldest's
        // with the data acknowledgment that frees it.
        if let bytes = sender.core.chunkSubflowAcknowledged(
          dsn: oldest, subflow: 1, words: sender.words)
        {
          settled += bytes
        }
        oldest &+= UInt64(segment)
        sender.core.dataAck(oldest, words: sender.words)
      }
      let elapsed = Self.nanoseconds() - start
      // A chunk clipped at the ring's end settles as its first part.
      XCTAssertGreaterThan(settled, iterations * segment / 2)
      XCTAssertLessThanOrEqual(sender.core.issuedChunks, outstanding + 2)
      return Double(elapsed) / Double(iterations)
    }
    let small = measure(outstanding: 8)
    let large = measure(outstanding: 60_000)
    print("mptcp send write + schedule + settle: \(small) ns at 8 chunks outstanding, \(large) ns at 60000")
    // A scan of the chunks would be thousands of times slower; the
    // allowance is for the search, cache misses and a noisy shared machine.
    XCTAssertLessThan(large, small * 20 + 2_000)
  }

  /// Benchmark: a failed subflow's chunks return in one pass, so the cost
  /// per chunk does not grow with their number.
  func testSubflowFailureCostPerChunkDoesNotGrow() {
    func measure(chunks: Int) -> Double {
      let rounds = max(1, 20_000 / chunks)
      var total: UInt64 = 0
      for _ in 0..<rounds {
        let sender = Sender(capacity: chunks * 8, maxChunks: chunks)
        XCTAssertTrue(sender.write(pattern(0, chunks * 8)))
        for index in 0..<chunks { XCTAssertNotNil(sender.schedule(UInt64(index % 2), 8)) }
        let start = Self.nanoseconds()
        sender.core.subflowFailed(1, words: sender.words)
        total += Self.nanoseconds() - start
        XCTAssertEqual(sender.core.issuedChunks, chunks / 2)
      }
      return Double(total) / Double(rounds * chunks)
    }
    let small = measure(chunks: 64)
    let large = measure(chunks: 32_768)
    print("mptcp subflow failure: \(small) ns per chunk at 64 chunks, \(large) ns at 32768")
    XCTAssertLessThan(large, small * 20 + 200)
  }

  /// Benchmark: holding a piece ahead and filling its gap costs the same
  /// in a large window as in a small one.
  func testReceiveCostDoesNotGrowWithTheWindow() {
    func measure(capacity: Int) -> Double {
      let receiver = Receiver(capacity: capacity)
      let piece = pattern(0, 32)
      let iterations = 200_000
      var delivered = 0
      var tip: UInt64 = 1000
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        piece.withUnsafeBytes {
          let bytes = PacketBytes($0)
          receiver.core.receive(
            dsn: tip &+ 32, payload: bytes, dataFin: false, ring: receiver.ring,
            runs: receiver.runs
          ) { delivered += $0.count }
          receiver.core.receive(
            dsn: tip, payload: bytes, dataFin: false, ring: receiver.ring, runs: receiver.runs
          ) { delivered += $0.count }
        }
        tip &+= 64
      }
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(delivered, iterations * 64)
      XCTAssertEqual(receiver.core.dataAck, tip)
      return Double(elapsed) / Double(iterations)
    }
    let small = measure(capacity: 64)
    let large = measure(capacity: 1 << 22)
    print("mptcp receive hold + fill: \(small) ns in a 64-byte window, \(large) ns in a 4 MiB window")
    XCTAssertLessThan(large, small * 20 + 2_000)
  }
}
