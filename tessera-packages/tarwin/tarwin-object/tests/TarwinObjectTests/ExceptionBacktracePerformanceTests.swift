import XCTest

@testable import TarwinObject

final class ExceptionBacktracePerformanceTests: XCTestCase {
  func testFrameChainWalkBenchmarkAtLargeStackDepth() {
    let frames = 4096
    let base: UInt64 = 0x1000
    let userRange = base..<(base + UInt64(frames) * 16 + 0x1000)
    var words = [UInt64](repeating: 0, count: frames * 2)
    for i in 0..<frames {
      words[i * 2] = i + 1 == frames ? 0 : base + UInt64(i + 1) * 16
      words[i * 2 + 1] = base + 0x100 + UInt64(i % 128) * 8
    }
    var outputStorage = [UInt64](repeating: 0, count: frames)
    outputStorage.withUnsafeMutableBufferPointer { output in
      var walked = 0
      measureKernelOperations {
        for _ in 0..<10 {
          let result = collectFramePointerBacktrace(
            layout: .recordAtPointer, initialFramePointer: base, userRange: userRange,
            into: output,
            load: { address in
              let index = Int((address - base) / 8)
              return index >= 0 && index < words.count ? words[index] : nil
            },
            decodeReturn: { $0 })
          if result.end == .clean { walked += result.count }
        }
      }
      XCTAssertEqual(walked, frames * 100)
    }
  }
}
