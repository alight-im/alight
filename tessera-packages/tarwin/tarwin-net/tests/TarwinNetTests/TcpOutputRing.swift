import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// A stream's untransmitted payload over storage the test owns, against a
/// plain model of the stream.
final class TcpOutputRingTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withRing(references: Int, bytes: Int, _ body: (TcpOutputRing) -> Void) {
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpOutputRing.storageWords(references: references)!)
    words.initialize(repeating: 0xdead_beef)
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
    room.initializeMemory(as: UInt8.self, repeating: 0xee)
    defer {
      words.deallocate()
      room.deallocate()
    }
    body(TcpOutputRing(formatting: words, bytes: room, references: references)!)
  }

  private func append(_ ring: TcpOutputRing, _ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { ring.append(PacketBytes($0)) }
  }

  private func head(_ ring: TcpOutputRing, _ n: Int) -> [UInt8]? {
    guard let held = ring.headBytes(n) else { return nil }
    var out = [UInt8](repeating: 0, count: n)
    out.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      XCTAssertTrue(writer.append(held.first) && writer.append(held.second))
    }
    return out
  }

  /// The bytes of source `source` at `offset`: any byte is a function of
  /// where it came from.
  private static func sourceByte(_ source: UInt64, _ offset: Int) -> UInt8 {
    UInt8(truncatingIfNeeded: Int(source) &* 37 &+ offset &* 11 &+ 5)
  }

  /// One stream element: an owned byte, or a byte of a source.
  private enum Element: Equatable {
    case owned(UInt8)
    case referenced(source: UInt64, offset: Int)
  }

  /// Check everything the ring answers about its head against `model`.
  private func check(_ ring: TcpOutputRing, _ model: [Element], _ note: String) {
    XCTAssertEqual(ring.count, model.count, note)
    XCTAssertEqual(ring.isEmpty, model.isEmpty, note)
    guard let first = model.first else {
      XCTAssertNil(ring.headReference, note)
      XCTAssertNil(ring.firstByte, note)
      XCTAssertEqual(ring.headRun, 0, note)
      return
    }
    switch first {
    case .owned(let byte):
      var run = 0
      while run < model.count, case .owned = model[run] { run += 1 }
      XCTAssertNil(ring.headReference, note)
      XCTAssertEqual(ring.firstByte, byte, note)
      XCTAssertEqual(ring.headRun, run, note)
      XCTAssertEqual(
        head(ring, run).map { $0.map(Element.owned) }, Array(model[0..<run]), note)
      XCTAssertNil(ring.headBytes(run + 1), note)
    case .referenced(let source, let offset):
      XCTAssertNil(ring.firstByte, note)
      XCTAssertNil(ring.headBytes(1), note)
      guard let range = ring.headReference else { return XCTFail("no head range: \(note)") }
      XCTAssertEqual(range.source, source, note)
      XCTAssertEqual(range.offset, offset, note)
      XCTAssertEqual(ring.headRun, range.count, note)
      XCTAssertLessThanOrEqual(range.count, model.count, note)
      for i in 0..<min(range.count, model.count) {
        XCTAssertEqual(model[i], .referenced(source: source, offset: offset + i), note)
      }
    }
  }

  func testStorageIsRefusedWhenShortOrOutOfRange() {
    XCTAssertNil(TcpOutputRing.storageWords(references: 0))
    XCTAssertNil(TcpOutputRing.storageWords(references: TcpOutputRing.referenceBound + 1))
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: TcpOutputRing.storageWords(references: 2)!)
    words.initialize(repeating: 0)
    let room = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 8)
    defer {
      words.deallocate()
      room.deallocate()
    }
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<words.count - 1])
    XCTAssertNil(TcpOutputRing(formatting: short, bytes: room, references: 2))
    XCTAssertNil(TcpOutputRing(attaching: words, bytes: room), "unformatted words are no queue")
    let ring = TcpOutputRing(formatting: words, bytes: room, references: 2)!
    XCTAssertTrue(append(ring, [1, 2, 3]))
    XCTAssertNil(TcpOutputRing(attaching: short, bytes: room))
    XCTAssertNil(
      TcpOutputRing(attaching: words, bytes: UnsafeMutableRawBufferPointer(rebasing: room[0..<8])),
      "other bytes than it was formatted in")
    let again = TcpOutputRing(attaching: words, bytes: room)!
    XCTAssertEqual(again.count, 3)
    XCTAssertEqual(head(again, 3), [1, 2, 3])
  }

  func testAFullQueueRefusesAndChangesNothing() {
    withRing(references: 2, bytes: 8) { ring in
      XCTAssertTrue(append(ring, [1, 2, 3, 4, 5]))
      XCTAssertFalse(append(ring, [6, 7, 8, 9]), "one byte too many")
      XCTAssertEqual(ring.count, 5)
      XCTAssertTrue(append(ring, [6, 7, 8]))
      XCTAssertTrue(append(ring, []))
      XCTAssertFalse(append(ring, [9]))
      XCTAssertTrue(ring.append(TcpReference(source: 1, offset: 0, count: 100)))
      XCTAssertTrue(ring.append(TcpReference(source: 2, offset: 0, count: 0)), "nothing to queue")
      XCTAssertTrue(ring.append(TcpReference(source: 2, offset: 4, count: 1)))
      XCTAssertFalse(ring.append(TcpReference(source: 3, offset: 0, count: 1)), "no record free")
      XCTAssertFalse(ring.append(TcpReference(source: 3, offset: -1, count: 1)))
      XCTAssertEqual(ring.count, 109)
      XCTAssertEqual(ring.referenceCount, 2)
      XCTAssertFalse(ring.removeFirst(9), "the head run is the eight owned bytes")
      XCTAssertFalse(ring.removeFirst(-1))
      XCTAssertEqual(head(ring, 8), [1, 2, 3, 4, 5, 6, 7, 8])
      XCTAssertTrue(ring.removeFirst(8))
      XCTAssertFalse(ring.removeFirst(101))
      XCTAssertTrue(ring.removeFirst(40))
      XCTAssertEqual(ring.headReference, TcpReference(source: 1, offset: 40, count: 60))
      // A range that does not fit the bytes is not adopted.
      XCTAssertFalse(ring.adopt(1) { _, _ in XCTFail("nothing may be read"); return true })
      XCTAssertEqual(ring.headReference, TcpReference(source: 1, offset: 40, count: 60))
      XCTAssertTrue(ring.adopt(9) { _, _ in false }, "a source with nothing queued")
      ring.removeAll()
      XCTAssertTrue(ring.isEmpty)
      XCTAssertEqual(ring.referenceCount, 0)
      XCTAssertTrue(append(ring, [UInt8](repeating: 7, count: 8)))
    }
  }

  func testRandomOperationsAgreeWithAModel() {
    var state: UInt64 = 0x2545_f491_4f6c_dd1d
    func random(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 33) % UInt64(bound))
    }
    for (references, capacity) in [(1, 1), (3, 13), (6, 64), (4, 200)] {
      withRing(references: references, bytes: capacity) { ring in
        var model: [Element] = []
        var next: UInt8 = 0
        func owned() -> Int { model.filter { if case .owned = $0 { true } else { false } }.count }
        func ranges() -> Int {
          var n = 0
          for i in model.indices {
            guard case .referenced(let source, let offset) = model[i] else { continue }
            if i == 0 || model[i - 1] != .referenced(source: source, offset: offset - 1) { n += 1 }
          }
          return n
        }
        for step in 0..<4000 {
          let note = "references \(references) bytes \(capacity) step \(step)"
          switch random(10) {
          case 0...2:
            let bytes = (0..<random(capacity + 2)).map { _ -> UInt8 in
              next &+= 1
              return next
            }
            let fits = bytes.count <= capacity - owned()
            XCTAssertEqual(append(ring, bytes), fits, note)
            if fits { model += bytes.map(Element.owned) }
          case 3...4:
            // Sources repeat, and a range never continues the one before it
            // (the model tells ranges apart by a break in the offsets).
            let source = UInt64(1 + random(3))
            let offset = 1000 * (step + 1)
            let count = 1 + random(9)
            let fits = ranges() < references
            XCTAssertEqual(
              ring.append(TcpReference(source: source, offset: offset, count: count)), fits, note)
            if fits {
              model += (0..<count).map { .referenced(source: source, offset: offset + $0) }
            }
          case 5...7:
            let run = ring.headRun
            let n = run == 0 ? 0 : 1 + random(run)
            XCTAssertTrue(ring.removeFirst(n), note)
            model.removeFirst(n)
          case 8:
            let source = UInt64(1 + random(3))
            let wanted = model.filter {
              if case .referenced(source, _) = $0 { true } else { false }
            }.count
            let fits = wanted <= capacity - owned()
            // Some reads fail part of the way through the ranges.
            let failAfter = random(4) == 0 ? random(3) : Int.max
            var reads = 0
            var failed = false
            let adopted = ring.adopt(source) { offset, room in
              if reads >= failAfter {
                failed = true
                return false
              }
              reads += 1
              for i in 0..<room.count { room[i] = Self.sourceByte(source, offset + i) }
              return true
            }
            XCTAssertEqual(adopted, fits && !failed, note)
            if !fits { XCTAssertEqual(reads, 0, note) }
            if adopted {
              model = model.map {
                if case .referenced(source, let offset) = $0 {
                  return .owned(Self.sourceByte(source, offset))
                }
                return $0
              }
            }
          default:
            if random(20) == 0 {
              ring.removeAll()
              model = []
            }
          }
          check(ring, model, note)
          XCTAssertEqual(ring.ownedBytes, owned(), note)
          XCTAssertEqual(ring.referenceCount, ranges(), note)
        }
        // Everything left comes out as the model has it.
        while !model.isEmpty {
          check(ring, model, "draining")
          let run = ring.headRun
          XCTAssertTrue(ring.removeFirst(run))
          model.removeFirst(run)
        }
        XCTAssertTrue(ring.isEmpty)
      }
    }
  }

  func testMovingKeepsTheStream() {
    withRing(references: 3, bytes: 12) { small in
      XCTAssertTrue(append(small, [UInt8](repeating: 0, count: 9)))
      XCTAssertTrue(small.removeFirst(9))
      XCTAssertTrue(append(small, [1, 2, 3, 4, 5]))  // crosses the end
      XCTAssertTrue(small.append(TcpReference(source: 7, offset: 10, count: 4)))
      XCTAssertTrue(append(small, [6, 7]))
      XCTAssertTrue(small.append(TcpReference(source: 8, offset: 0, count: 2)))
      withRing(references: 3, bytes: 6) { tooFewBytes in
        XCTAssertFalse(small.move(into: tooFewBytes))
      }
      withRing(references: 1, bytes: 64) { tooFewRecords in
        XCTAssertFalse(small.move(into: tooFewRecords))
      }
      withRing(references: 4, bytes: 7) { large in
        XCTAssertTrue(small.move(into: large))
        XCTAssertTrue(small.isEmpty)
        XCTAssertEqual(small.ownedBytes, 0)
        XCTAssertTrue(append(small, [9]), "the source is usable")
        XCTAssertEqual(large.count, 13)
        XCTAssertEqual(head(large, 5), [1, 2, 3, 4, 5])
        XCTAssertTrue(large.removeFirst(5))
        XCTAssertEqual(large.headReference, TcpReference(source: 7, offset: 10, count: 4))
        XCTAssertTrue(large.removeFirst(4))
        XCTAssertEqual(head(large, 2), [6, 7])
        XCTAssertTrue(large.removeFirst(2))
        XCTAssertEqual(large.headReference, TcpReference(source: 8, offset: 0, count: 2))
        XCTAssertFalse(small.move(into: large), "the destination must be empty")
      }
    }
  }

  /// Queueing and taking a segment costs the segment, whatever is queued
  /// behind it; adopting a source costs the bytes queued, once.
  func testSegmentCostDoesNotGrowWithTheQueue() {
    let segment = [UInt8](repeating: 0x5a, count: 1448)
    func measure(queued: Int) -> Double {
      var result = 0.0
      withRing(references: 1024, bytes: queued + 4 * segment.count) { ring in
        var filled = 0
        while filled + segment.count <= queued {
          XCTAssertTrue(append(ring, segment))
          filled += segment.count
        }
        var sink = [UInt8](repeating: 0, count: segment.count)
        var best = UInt64.max
        for _ in 0..<12 {
          let start = Self.nanoseconds()
          for _ in 0..<2000 {
            guard append(ring, segment), let held = ring.headBytes(segment.count) else {
              return XCTFail("the queue refused within its bounds")
            }
            sink.withUnsafeMutableBytes {
              var writer = PacketWriter($0)
              _ = writer.append(held.first) && writer.append(held.second)
            }
            _ = ring.removeFirst(segment.count)
          }
          best = min(best, Self.nanoseconds() - start)
        }
        result = Double(best) / 2000
      }
      return result
    }
    let empty = measure(queued: 0)
    let full = measure(queued: 64 << 20)
    print("stream output ns/segment of 1448 bytes, queue empty", empty, "holding 64 MiB", full)
    XCTAssertLessThan(full, empty * 6 + 2000)

    func adopt(ranges: Int) -> Double {
      var best = UInt64.max
      withRing(references: 1024, bytes: 4 << 20) { ring in
        for _ in 0..<6 {
          ring.removeAll()
          for i in 0..<ranges {
            XCTAssertTrue(append(ring, [UInt8](repeating: 1, count: (2 << 20) / ranges)))
            XCTAssertTrue(ring.append(TcpReference(source: 1, offset: i * 4096, count: 1024)))
          }
          let start = Self.nanoseconds()
          XCTAssertTrue(ring.adopt(1) { _, _ in true })
          best = min(best, Self.nanoseconds() - start)
          XCTAssertEqual(ring.referenceCount, 0)
        }
      }
      return Double(best)
    }
    let few = adopt(ranges: 8)
    let many = adopt(ranges: 1024)
    print("stream output adopt ns over 2 MiB queued, 8 ranges", few, "1024 ranges", many)
    XCTAssertLessThan(many, few * 8 + 2_000_000, "each queued byte moves once")
  }
}
