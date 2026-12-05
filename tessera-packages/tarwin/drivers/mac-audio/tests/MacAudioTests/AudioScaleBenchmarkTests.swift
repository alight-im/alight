import XCTest
import MacAudioWire
import MacAudioHost

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The PCM ring and the real-time processor sit on the audio callback path:
/// every render and capture slice crosses them hundreds of times per second.
/// Positions are monotonic and capacity fixed, so a write/read round trip must
/// cost the same after arbitrary wrap history: no scan, allocation or
/// compaction may appear as the indices grow.
final class AudioScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func assertConstantCost(
    _ label: String, iterations: Int, batch: Int, operation: () -> Void,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    var batchTimes: [UInt64] = []
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      operation()
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    // Drop the first warm-up batch, then compare the least noisy batch in each
    // half. Positive interference from the shared host must not become a false
    // scale failure; a genuine history-dependent scan raises both minima.
    let half = batchTimes.count / 2
    guard batchTimes.count > 2, let first = batchTimes[1..<half].min(),
      let second = batchTimes[half...].min()
    else {
      XCTFail("not enough batches for \(label)", file: file, line: line)
      return
    }
    let perOperation = Double(second) / Double(batch)
    print("\(label): \(perOperation) ns per operation")
    print("\(label) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "\(label) minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations",
      file: file, line: line)
    XCTAssertLessThan(perOperation, 200_000, file: file, line: line)
  }

  func testRingWriteReadCostDoesNotGrowAtScale() {
    let configuration = AudioConfiguration(sampleRate: 48_000, channels: 2, format: .f32)!
    let ring = AudioRing(capacity: 1024, configuration: configuration)!
    let frames = 240
    let samples = [Float](repeating: 0.5, count: frames * 2)
    let output = UnsafeMutableBufferPointer<Float>.allocate(capacity: frames * 2)
    defer { output.deallocate() }
    samples.withUnsafeBufferPointer { input in
      assertConstantCost("audio ring write+read", iterations: 200_000, batch: 10_000) {
        ring.write(input, frames: frames)
        ring.read(into: output, frames: frames)
      }
    }
  }

  func testProcessorRenderCaptureCostDoesNotGrowAtScale() {
    let configuration = AudioConfiguration(sampleRate: 48_000, channels: 2, format: .f32)!
    let ring = AudioRing(capacity: 1024, configuration: configuration)!
    let processor = AudioProcessor(ring: ring)
    processor.running.store(true, ordering: .releasing)
    let frames = 240
    let samples = [Float](repeating: 0.25, count: frames * 2)
    let renderOut = UnsafeMutableBufferPointer<Float>.allocate(capacity: frames * 2)
    defer { renderOut.deallocate() }
    // Keep the ring half full so render and capture both move real frames.
    samples.withUnsafeBufferPointer { input in
      assertConstantCost("processor render+capture", iterations: 200_000, batch: 10_000) {
        processor.capture(input, frames: frames, timestampNs: 1)
        processor.render(into: renderOut, frames: frames, timestampNs: 1)
      }
    }
  }
}
