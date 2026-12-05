import XCTest

@testable import AdrenoGPU

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Command submission and completion are the Adreno provider's steady-state
/// hot path. A client may keep many buffers open across a composition, but a
/// job that names only two of them must not pay for the rest: retirement is
/// work for buffers whose client reference closed, never a scan of every live
/// allocation on every completed timeline wait.
final class AdrenoScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func measureCompletedWaits(
    _ provider: AdrenoGPUProvider, value: UInt64, iterations: Int
  ) throws -> Double {
    var best = UInt64.max
    for _ in 0..<7 {
      var completed = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        if try provider.waitTimeline(reaching: value, timeoutNanoseconds: 0) {
          completed += 1
        }
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(completed, iterations)
      best = min(best, end - start)
    }
    return Double(best) / Double(iterations)
  }

  /// The same completed timeline answer is polled while the number of
  /// unrelated open buffers rises by a factor of sixteen. Constant-time
  /// completion accounting keeps the measurement flat; scanning the buffer
  /// table from the timeline path makes it rise with idle history. Submitting
  /// one job per measurement round keeps the ring and memstore live, while the
  /// repeated poll isolates the completion path from fixed packet-encoding cost.
  func testCompletedTimelinePollCostDoesNotScanIdleBuffers() throws {
    let platform = FakeAdreno()
    guard let candidate = AdrenoDiscovery.match(s23PlusNode()) else {
      throw XCTSkip("node does not match")
    }
    let provider = try AdrenoGPUProvider(
      candidate: candidate, profile: testProfile(), platform: platform)
    let commands = try provider.createBuffer(length: 256, cache: .writeCombined, gpuReadOnly: true)
    let data = try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false)
    let job = AdrenoGPUJob(
      commands: [.init(handle: commands.handle, byteOffset: 0, dwordCount: 4)],
      buffers: [
        .init(handle: commands.handle, usage: .read), .init(handle: data.handle, usage: .write),
      ])
    var idle: [AdrenoGPUGrant] = []
    defer {
      for buffer in idle + [commands, data] {
        try? provider.closeBuffer(buffer.handle)
      }
    }

    let counts = [8, 32, 128]
    var measurements: [Int: Double] = [:]
    for count in counts {
      while idle.count < count {
        idle.append(try provider.createBuffer(length: 4096, cache: .cached, gpuReadOnly: false))
      }
      let value = try provider.submit(job)
      XCTAssertTrue(try provider.waitTimeline(reaching: value, timeoutNanoseconds: 0))
      measurements[count] = try measureCompletedWaits(provider, value: value, iterations: 5_000)
    }

    let small = try XCTUnwrap(measurements[8])
    let middle = try XCTUnwrap(measurements[32])
    let large = try XCTUnwrap(measurements[128])
    print(
      "adreno completed timeline poll: \(small) ns with 8 idle buffers, "
        + "\(middle) ns with 32, \(large) ns with 128")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "completed timeline poll cost grew from \(small) to \(large) ns as idle buffers increased")
    XCTAssertLessThan(large, 2_000)
  }
}
