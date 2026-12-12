import TarwinNetIPv6
import TarwinDevice
import TarwinIPC
import TarwinNet
import TarwinNetWire
import XCTest

/// The receive queue against a plain model, and its cost as the number of
/// posted buffers grows.
final class InterfaceRxQueueScaleTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  /// A queue of `capacity` slots over a ring the body drains through `next`.
  private func withQueue(
    capacity: Int,
    _ body: (inout InterfaceRxQueue, inout RingEndpoint, _ next: () -> NetFrame?) -> Void
  ) {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    let slots = UnsafeMutableBufferPointer<RxSlot>.allocate(capacity: capacity)
    slots.initialize(repeating: RxSlot())
    defer {
      slots.deinitialize()
      slots.deallocate()
      raw.deallocate()
    }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    var producer = mapping.endpoint(completion: false, producer: true)!
    var consumer = mapping.endpoint(completion: false, producer: false)!
    var queue = InterfaceRxQueue(queue: 2, maximum: 1514, slots: slots)!
    body(&queue, &producer) {
      var record = RingRecord()
      guard case .transferred = consumer.pop(into: &record) else { return nil }
      return NetFrame(record: record)
    }
  }

  private func done(_ id: UInt64, epoch: UInt64 = 1, bytes: UInt32 = 60) -> RingRecord {
    NetFrameDone(direction: .receive, queue: 2, id: id, epoch: epoch, bytes: bytes)!.record()
  }

  func testRandomPostsCompletionsAndDeliveriesMatchAModel() {
    var random = SystemRandomNumberGenerator()
    for capacity in [1, 2, 7, 64] {
      withQueue(capacity: capacity) { queue, ring, next in
        var posted: [UInt64: UInt64] = [:]  // frame id → pin
        var received: Set<UInt64> = []
        for step in 0..<6_000 {
          switch Int.random(in: 0..<4, using: &random) {
          case 0, 1:
            let pin = UInt64.random(in: 1...UInt64(capacity * 2), using: &random)
            let fits = posted.count < capacity && !posted.values.contains(pin)
            let result = queue.post(pin: pin, iova: pin << 12, ring: &ring)
            XCTAssertEqual(result != .wait, fits, "step \(step)")
            if fits, let frame = next() {
              XCTAssertEqual(frame.iova, pin << 12)
              XCTAssertNil(posted[frame.id], "step \(step)")
              posted[frame.id] = pin
            }
          case 2:
            // A completion in any order, for a frame posted or not.
            let id = posted.keys.randomElement(using: &random) ?? 99_999
            let known = posted[id] != nil && !received.contains(id)
            XCTAssertEqual(queue.receive(done(id)) == id, known, "step \(step)")
            if known { received.insert(id) }
          default:
            let id = posted.keys.randomElement(using: &random) ?? 99_999
            var got: UInt64?
            let delivered = queue.deliver(id: id, sync: { _ in true }) { pin, iova, bytes, _, _ in
              got = pin
              XCTAssertEqual(iova, pin << 12)
              XCTAssertEqual(bytes, 60)
            }
            XCTAssertEqual(delivered, received.contains(id), "step \(step)")
            if delivered {
              XCTAssertEqual(got, posted[id])
              posted[id] = nil
              received.remove(id)
            }
          }
        }
        // Recovery hands back exactly the buffers still posted, and the
        // queue is whole again afterwards.
        var reclaimed: [UInt64] = []
        queue.stop()
        XCTAssertTrue(queue.recover(removed: false, drain: { true }) { reclaimed.append($0) })
        XCTAssertEqual(reclaimed.sorted(), posted.values.sorted())
        for pin in 1...UInt64(capacity) {
          XCTAssertNotEqual(queue.post(pin: pin, iova: 0, ring: &ring), .wait)
          XCTAssertNotNil(next())
        }
        XCTAssertEqual(queue.post(pin: 900, iova: 0, ring: &ring), .wait)
      }
    }
  }

  /// One buffer's whole passage (post, completion, delivery) while `held`
  /// other buffers stay posted.
  private func passage(capacity: Int, held: Int, rounds: Int) -> Double {
    var elapsed: UInt64 = 0
    withQueue(capacity: capacity) { queue, ring, next in
      var failures = 0
      for pin in 0..<held {
        if queue.post(pin: UInt64(1_000_000 + pin), iova: 0, ring: &ring) == .wait { failures += 1 }
        if next() == nil { failures += 1 }
      }
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        guard queue.post(pin: 1 + UInt64(round % 32), iova: 4096, ring: &ring) != .wait,
          let frame = next(), queue.receive(done(frame.id)) == frame.id,
          queue.deliver(id: frame.id, sync: { _ in true }, consume: { _, _, _, _, _ in })
        else {
          failures += 1
          continue
        }
      }
      elapsed = Self.nanoseconds() - start
      XCTAssertEqual(failures, 0)
    }
    return Double(elapsed) / Double(rounds)
  }

  func testBufferCostDoesNotGrowWithTheBuffersPosted() {
    _ = passage(capacity: 64, held: 16, rounds: 20_000)
    let small = passage(capacity: 64, held: 16, rounds: 200_000)
    let large = passage(capacity: 131_072, held: 100_000, rounds: 200_000)
    print("interface receive queue: \(small) ns per buffer with 16 posted, \(large) ns with 100000")
    XCTAssertLessThanOrEqual(
      large, small * 8 + 1_000,
      "a buffer's passage grew from \(small) to \(large) ns as the queue filled")
  }
}
