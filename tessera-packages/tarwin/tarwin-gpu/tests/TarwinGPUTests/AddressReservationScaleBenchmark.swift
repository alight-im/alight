import TarwinGPU
import TarwinObject
import XCTest

/// Reserving and releasing a GPU address space must not cost more in
/// proportion to the reservations the process already holds, including when
/// the drawn position is taken and the free range is far away.
final class GpuAddressReservationScaleBenchmarkTests: XCTestCase {
  private func cycleNanoseconds(populated: Int, rounds: Int) -> Double? {
    var result: Double?
    withReservations(capacity: populated + 1) { table, _ in
      // Pack the start of the region with adjacent reservations, so a draw
      // that lands among them has to pass all of them to reach free space.
      let bytes = UInt64(1) << 21
      for _ in 0..<populated {
        guard table.reserve(bytes: bytes, randomWord: 0) != nil else {
          return XCTFail("populate rejected")
        }
      }
      var hits = 0
      let clock = ContinuousClock()
      let elapsed = clock.measure {
        for round in 0..<rounds {
          // Alternate a draw inside the packed run with one in open space.
          let word = round & 1 == 0 ? UInt64(0) : UInt64(round) &* 0x9e37_79b9
          if let held = table.reserve(bytes: bytes, randomWord: word) {
            if table.holds(held) { hits += 1 }
            if table.release(held) { hits += 1 }
          }
        }
      }
      XCTAssertEqual(hits, rounds * 2)
      let parts = elapsed.components
      result =
        (Double(parts.seconds) * 1e9 + Double(parts.attoseconds) / 1e9) / Double(rounds)
    }
    return result
  }

  func testReserveReleaseCostGrowsFarSlowerThanHeldReservations() {
    _ = cycleNanoseconds(populated: 16, rounds: 2_000)
    guard let small = cycleNanoseconds(populated: 16, rounds: 20_000),
      let large = cycleNanoseconds(populated: 16_384, rounds: 20_000)
    else { return XCTFail("benchmark did not run") }
    print("gpu address reservation reserve+release: \(small) ns at 16, \(large) ns at 16384")
    // 1024 times the reservations; a walk over them would cost hundreds of times more.
    XCTAssertLessThan(large, small * 12)
  }
}
