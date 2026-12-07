import TarwinArchX64
import TarwinX64Bootstrap
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func firstEntryCpuNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Control-stack proof validation must inspect each shadow page exactly once.
/// The scale check compares CPU cost per validated page rather than wall-clock
/// constants, so it remains valid across shared build machines.
final class FirstEntryBenchmarks: XCTestCase {
  func testControlStackProofCostPerPageBesideALargerStack() {
    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 256 * 4096, alignment: 4096)
    defer { backing.deallocate() }
    guard var tables = X64UserTranslation(backing: backing, physical: 0x100000, paBits: 48)
    else {
      XCTFail("benchmark translation construction failed")
      return
    }
    let small = UInt64(0x1_0010_0000)..<UInt64(0x1_0010_4000)
    let large = UInt64(0x1_0020_0000)..<UInt64(0x1_0024_0000)
    for index in 0..<4 {
      XCTAssertTrue(tables.insertShadow(
        virtual: small.lowerBound + UInt64(index) * 4096,
        physical: 0x300000 + UInt64(index) * 4096))
    }
    for index in 0..<64 {
      XCTAssertTrue(tables.insertShadow(
        virtual: large.lowerBound + UInt64(index) * 4096,
        physical: 0x400000 + UInt64(index) * 4096))
    }

    func measure(_ shadow: Range<UInt64>, physical: UInt64, stackBytes: UInt64) -> Double {
      let rounds = 200
      var best = UInt64.max
      var accepted = 0
      for _ in 0..<8 {
        let start = firstEntryCpuNanoseconds()
        for _ in 0..<rounds {
          if X64ChildControlStack(
            tables: tables, shadow: shadow, physical: physical, stackBytes: stackBytes) != nil
          {
            accepted += 1
          }
        }
        best = min(best, firstEntryCpuNanoseconds() - start)
      }
      XCTAssertEqual(accepted, 8 * rounds)
      return Double(best) / Double(rounds * shadow.count / 4096)
    }

    let smallCost = measure(small, physical: 0x300000, stackBytes: 8192)
    let largeCost = measure(large, physical: 0x400000, stackBytes: 2 * 1024 * 1024)
    print(
      "FirstEntryBenchmarks 4 shadow pages: \(smallCost) ns per page; "
        + "64 shadow pages: \(largeCost) ns per page")
    XCTAssertLessThan(largeCost, smallCost * 4)
  }
}
