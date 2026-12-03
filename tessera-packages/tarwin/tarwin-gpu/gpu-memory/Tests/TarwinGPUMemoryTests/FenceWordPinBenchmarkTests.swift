import Foundation
import TarwinGPUMemory
import TarwinMM
import XCTest

/// A fence's creation pins a word and its destruction releases it. Neither,
/// nor the worker's drain, may cost more when thousands of other fences hold
/// pins (Tarwin §22.2; nothing walks the pins).
final class FenceWordPinBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one pin + release + drain while `population` other
  /// words stay pinned: the fastest of equal batches, so a preemption on the
  /// shared host does not count.
  private func measure(population: Int) -> Double {
    let host = Harness(
      objects: population + 2, frames: population + 2, pins: population + 2, objectPages: 1)
    for _ in 0..<population {
      let (koid, _) = host.object()
      guard host.pin(koid, 0) != nil else {
        XCTFail("the standing pin was refused")
        return .infinity
      }
    }
    let (koid, _) = host.object()
    let rounds = 2000
    var best = UInt64.max
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for round in 0..<rounds {
        guard let made = host.pin(koid, UInt64(round % 500 * 8)) else {
          XCTFail("the pin was refused")
          return .infinity
        }
        host.pins.release(made.pin)
        guard host.pins.drain(memory: host.memory) == 1 else {
          XCTFail("the drain missed the release")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(host.pins.liveCount, population)
    return Double(best) / Double(rounds)
  }

  func testAPinCostsTheSameBesideThousandsOfPins() {
    let few = measure(population: 16)
    let many = measure(population: 8192)
    print("fence word pin + release + drain: \(few) ns beside 16, \(many) ns beside 8192")
    XCTAssertLessThan(many, few * 3 + 200)
  }
}
