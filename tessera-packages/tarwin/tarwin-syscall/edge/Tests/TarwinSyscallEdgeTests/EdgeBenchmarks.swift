import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func edgeCPUNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func reportBest(_ name: String, iterations: Int, _ body: () -> Void) {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = edgeCPUNanoseconds()
    body()
    best = min(best, edgeCPUNanoseconds() - start)
  }
  print("TarwinSyscallEdgeBenchmarks.\(name): \(Double(best) / Double(iterations)) ns per operation")
}

private struct BenchmarkProvider: CallProvider {
  func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.handleClose ? 1 : nil
  }
  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    CallResult(first: words[0])
  }
}

/// Performance evidence for edge validation: the pure layout and park race
/// operations are constant-cost, and exact dispatch adds only the same small
/// linear register copy the ABI already requires.
final class EdgeBenchmarks: XCTestCase {
  func testArgumentLayoutBenchmark() {
    let iterations = 500_000
    var total: UInt64 = 0
    reportBest("argumentLayout", iterations: iterations) {
      for index in 0..<iterations {
        let isa: CallISA = index % 3 == 0 ? .aarch64 : index % 3 == 1 ? .x64 : .rv64
        let layout = SyscallArgumentLayout(
          isa: isa, wordCount: UInt32(index % 24))
        total &+= UInt64(layout.directWordCount) &+ UInt64(layout.tailWordCount)
      }
    }
    XCTAssertNotEqual(total, 0)
  }

  func testExactRegisterDispatchBenchmark() {
    let iterations = 200_000
    var provider = BenchmarkProvider()
    var scratch = [UInt64](repeating: 0, count: 8)
    var returned = 0
    reportBest("exactRegisterDispatch", iterations: iterations) {
      scratch.withUnsafeMutableBufferPointer { buffer in
        for index in 0..<iterations {
          if case .returned(let result) = dispatchExactCall(
            isa: .x64, savedPC: 0x802, libraryCode: 0x800..<0x900,
            userRange: 0x1000..<0x2000, number: TarwinCall.handleClose,
            registers: CallRegisters(UInt64(index)), scratch: buffer, provider: &provider),
            result.first == UInt64(index)
          {
            returned += 1
          }
        }
      }
    }
    XCTAssertGreaterThan(returned, 0)
  }

  func testParkTokenBenchmark() {
    let iterations = 200_000
    var winners = 0
    reportBest("parkTokenExactlyOnce", iterations: iterations) {
      for _ in 0..<iterations {
        let token = SyscallParkToken()
        if token.claim(.completed) { winners += 1 }
        if token.claim(.timeout) { winners -= 1 }
      }
    }
    XCTAssertGreaterThan(winners, 0)
  }
}
