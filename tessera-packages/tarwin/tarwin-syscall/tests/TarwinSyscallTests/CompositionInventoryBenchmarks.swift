import TarwinABI
import TarwinSyscall
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func inventoryCpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

private struct FirstPublicCallsProvider: CallProvider {
  func argumentCount(for number: UInt64) -> UInt32? {
    (1...8).contains(number) ? 1 : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    CallResult()
  }
}

/// Provider-composition inventory at scale. Inspection is allowed to read
/// every expectation once; it must not rescan the composition or the
/// catalogue as the expectation list grows.
final class CompositionInventoryBenchmarks: XCTestCase {
  func testInventoryCostPerExpectationBesideALargerList() {
    let small = (1...16).map { UInt64($0) }
    let large = (1...128).map { UInt64($0) }
    let provider = FirstPublicCallsProvider()
    let rounds = 500

    func measure(_ expected: [UInt64]) -> Double {
      var bits = [UInt64](repeating: 0, count: 3)
      var best = UInt64.max
      var accepted = 0
      for _ in 0..<8 {
        let start = inventoryCpuNanoseconds()
        expected.withUnsafeBufferPointer { numbers in
          bits.withUnsafeMutableBufferPointer { scratch in
            for _ in 0..<rounds {
              let inventory = CallProviderCompositionInventory(
                expected: numbers, provider: provider, uniquenessWords: scratch)
              accepted += inventory.uniqueProviderCount == 8 ? 1 : 0
            }
          }
        }
        best = min(best, inventoryCpuNanoseconds() - start)
      }
      XCTAssertEqual(accepted, 8 * rounds)
      return Double(best) / Double(rounds * expected.count)
    }

    let smallCost = measure(small)
    let largeCost = measure(large)
    print(
      "CompositionInventoryBenchmarks 16 expectations: \(smallCost) ns per expectation; "
        + "128 expectations: \(largeCost) ns per expectation")
    XCTAssertLessThan(largeCost, smallCost * 4)
  }
}
