#if os(macOS)
import Foundation
import TarwinArchHosted
import XCTest

/// Benchmarks process launch against unrelated live hosted processes. The
/// launch primitive holds no registry of children, so its cost is the host
/// spawn itself and must not follow how many tasks the hosted kernel already
/// supervises.
final class HostProcessBenchmarks: XCTestCase {
  private func measureLaunch(liveCount: Int) throws -> Double {
    var live: [HostProcess] = []
    for _ in 0..<liveCount {
      let bootstrap = try HostPort.receive()
      let send = try bootstrap.makeSend()
      live.append(try HostProcess.spawn(executable: "/usr/bin/true", bootstrapPort: send))
    }
    defer {
      for process in live { try? process.terminate() }
    }

    let clock = HostClock()
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed: UInt64
      do {
        let bootstrap = try HostPort.receive()
        let send = try bootstrap.makeSend()
        let start = clock.monotonicNanos()
        let process = try HostProcess.spawn(executable: "/usr/bin/true", bootstrapPort: send)
        elapsed = clock.monotonicNanos() - start
        try process.terminate()
      }
      best = min(best, Double(elapsed))
    }
    return best
  }

  func testProcessLaunchDoesNotScanLiveProcesses() throws {
    let small = try measureLaunch(liveCount: 0)
    let large = try measureLaunch(liveCount: 16)
    print("benchmark hosted process launch: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 20_000_000,
      "process launch grows with the number of live hosted processes")
  }
}
#endif
