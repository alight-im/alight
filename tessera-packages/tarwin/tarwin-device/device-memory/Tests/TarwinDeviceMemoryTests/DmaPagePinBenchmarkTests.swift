import Foundation
import TarwinDeviceMemory
import TarwinMM
import XCTest

/// `DmaBuffer.create` pins its pages and the buffer's destruction releases
/// them. A pin, the frame lookups of its mapping, its release and the
/// worker's drain may not cost more when thousands of other buffers are
/// pinned (Tarwin §19.4; nothing walks the pins).
final class DmaPagePinBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one pin of `pages` pages, a lookup of each frame, the
  /// release and the drain while `population` other pins stay: the fastest
  /// of equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int, pages: Int) -> Double {
    let host = Harness(
      objects: population + 2, frames: population + pages + 2, pins: population + 2,
      objectPages: pages, chunkWords: 8, chunks: population + pages / 8 + 4)
    for _ in 0..<population {
      let (koid, _) = host.object()
      guard host.prepare(koid, pages: 1).pin != 0 else {
        XCTFail("the standing pin was refused")
        return .infinity
      }
    }
    let (koid, _) = host.object()
    let rounds = 1000
    var best = UInt64.max
    var sum: UInt64 = 0
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = host.prepare(koid, pages: pages)
        for page in 0..<pages {
          guard let frame = host.pins.frame(pin: made.pin, page: UInt64(page)) else {
            XCTFail("the pin has no frame")
            return .infinity
          }
          sum &+= frame
        }
        host.pins.release(made.pin)
        guard host.pins.drain(memory: host.memory) == 1 else {
          XCTFail("the drain missed the release")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertNotEqual(sum, 0)
    XCTAssertEqual(host.pins.liveCount, population)
    return Double(best) / Double(rounds)
  }

  func testAPinCostsTheSameBesideThousandsOfPins() {
    let few = measure(population: 16, pages: 1)
    let many = measure(population: 8192, pages: 1)
    print("DMA page pin + frame + release + drain: \(few) ns beside 16, \(many) ns beside 8192")
    XCTAssertLessThan(many, few * 3 + 200)
  }

  func testALargePinCostsItsPagesBesideThousandsOfPins() {
    let few = measure(population: 16, pages: 48)
    let many = measure(population: 8192, pages: 48)
    print("DMA 48-page pin + frames + release + drain: \(few) ns beside 16, \(many) ns beside 8192")
    XCTAssertLessThan(many, few * 3 + 2000)
  }
}
