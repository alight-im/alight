import Foundation
import TarwinIPCMemory
import TarwinMM
import XCTest

/// `Port.create` pins a range and the port's destruction releases it.
/// Neither, nor the worker's drain, may cost more when thousands of other
/// ports hold rings, or when the other rings are large (Tarwin §10.5;
/// nothing walks the pins or the window).
final class PortRingPinBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one pin + release + drain of a three-page range (the
  /// smallest rings) while `population` other ranges of `standingPages`
  /// pages stay pinned: the fastest of equal batches, so a preemption on
  /// the shared host does not count.
  private func measure(population: Int, standingPages: Int) -> Double {
    // A pin takes its pages rounded up to a power of two from the window.
    var pagesEach = 4
    while pagesEach < standingPages { pagesEach *= 2 }
    let host = Harness(
      objects: population + 2, frames: population * standingPages + 8, pins: population + 2,
      windowPages: (population + 2) * pagesEach, objectPages: pagesEach)
    host.recordsEvents = false
    host.aliasesWindow = false
    for _ in 0..<population {
      let (koid, _) = host.object()
      guard host.pin(koid, page: 0, pages: standingPages) != nil else {
        XCTFail("the standing pin was refused")
        return .infinity
      }
    }
    let (koid, _) = host.object()
    let rounds = 2000
    var best = UInt64.max
    for _ in 0..<12 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard let made = host.pin(koid, page: 0, pages: 3) else {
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
    let few = measure(population: 16, standingPages: 3)
    let many = measure(population: 8192, standingPages: 3)
    print("port ring pin + release + drain: \(few) ns beside 16, \(many) ns beside 8192")
    XCTAssertLessThan(many, few * 3 + 200)
  }

  func testAPinCostsTheSameBesideLargeRings() {
    let small = measure(population: 256, standingPages: 3)
    let large = measure(population: 256, standingPages: 96)
    print("port ring pin + release + drain: \(small) ns beside 3-page rings, \(large) ns beside 96-page rings")
    XCTAssertLessThan(large, small * 3 + 200)
  }
}
