#if canImport(Metal)
import Darwin
import HostedMetalGPU
import Metal
import TarwinGPU
import XCTest

@MainActor
private final class ScaleAccounting: HostedGPUAccounting {
  private(set) var charged: UInt64 = 0

  func charge(_ allocation: inout GpuAllocation, client: UInt64) -> Bool {
    charged += allocation.bytes
    return true
  }

  func release(_ allocation: inout GpuAllocation, client: UInt64) -> Bool {
    guard allocation.bytes <= charged else { return false }
    charged -= allocation.bytes
    return true
  }
}

@MainActor
private final class ScaleFence: HostedFenceSink {
  func signal(_ value: UInt64) -> Bool { true }
  func disconnect() {}
}

/// Render polling is on every compositor deadline path. It must inspect only
/// surfaces with accepted GPU work: scanning every registered idle surface
/// makes each frame cost proportional to the number of windows a session has
/// ever opened, rather than to the work in flight.
final class HostedMetalGPUScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  @MainActor
  func testEmptyRenderPollCostDoesNotScanIdleSurfaces() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = ScaleAccounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting))
    let fence = ScaleFence()
    var registered: [UInt64] = []
    defer {
      for surface in registered {
        XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: surface, epoch: 1))
      }
      XCTAssertEqual(accounting.charged, 0)
    }

    func measureEmptyPolls() -> Double {
      let iterations = 2_000
      var best = UInt64.max
      for _ in 0..<9 {
        var receiptCount = 0
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          receiptCount += gpu.pollRenders().count
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(receiptCount, 0)
        best = min(best, end - start)
      }
      return Double(best) / Double(iterations)
    }

    let counts = [16, 64, 256]
    var measurements: [Int: Double] = [:]
    for count in counts {
      while registered.count < count {
        let surface = UInt64(registered.count + 1)
        guard case .some = gpu.register(
          client: 3, context: 4, compositor: 7, epoch: 1, surface: surface,
          width: 1, height: 1, fence: fence)
        else {
          XCTFail("could not register benchmark surface \(surface)")
          return
        }
        registered.append(surface)
      }
      measurements[count] = measureEmptyPolls()
    }

    let small = try XCTUnwrap(measurements[16])
    let middle = try XCTUnwrap(measurements[64])
    let large = try XCTUnwrap(measurements[256])
    print(
      "empty hosted Metal render poll: \(small) ns at 16 surfaces, "
        + "\(middle) ns at 64, \(large) ns at 256")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "empty render poll cost grew from \(small) to \(large) ns as idle surfaces increased")
    XCTAssertLessThan(large, 2_000)
  }
}
#endif
