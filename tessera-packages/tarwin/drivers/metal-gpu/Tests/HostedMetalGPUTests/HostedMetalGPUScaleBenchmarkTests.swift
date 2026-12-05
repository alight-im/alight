#if canImport(Metal)
import Darwin
import HostedMetalGPU
import IOSurface
import Metal
import TarwinGPU
import TvGpuGuest
import XCTest

@MainActor
private final class ScaleAccounting: HostedGPUAccounting {
  private(set) var charged: UInt64 = 0
  var releases = true

  func charge(_ allocation: inout GpuAllocation, client: UInt64) -> Bool {
    charged += allocation.bytes
    return true
  }

  func release(_ allocation: inout GpuAllocation, client: UInt64) -> Bool {
    guard releases, allocation.bytes <= charged else { return false }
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
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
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

  @MainActor
  func testReadSourceRejectionCostDoesNotScanIdleSurfaces() async throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = ScaleAccounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    let fence = ScaleFence()
    guard case .some(let sourceRegistration) = gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 1, surface: 1_001,
      width: 1, height: 1, fence: fence),
      case .some(let destinationRegistration) = gpu.register(
        client: 3, context: 4, compositor: 7, epoch: 1, surface: 1_002,
        width: 1, height: 1, fence: fence)
    else {
      XCTFail("could not register read-source benchmark surfaces")
      return
    }
    let mode = try XCTUnwrap(
      HostedOutputMode(output: 1, generation: 1, width: 2, height: 2, scale: 1, refreshHz: 60))
    XCTAssertTrue(gpu.configure(mode, compositor: 7))

    let sourceGrant = sourceRegistration.0
    let destinationGrant = destinationRegistration.0
    var sourceLane = MetalPresentationLane(sourceGrant)
    let clear = try XCTUnwrap(sourceLane.present(
      by: 3, epoch: 1, now: 1, deadline: 5, operation: .clear(0xff20_6080),
      canRead: { _ in false },
      submit: { gpu.submit($0, client: 3, context: 4, surface: 1_001, now: 1, deadline: 5) }))
    let clearRender = try await poll { gpu.pollRenders().first }
    XCTAssertTrue(sourceLane.complete(clearRender.bytes))
    XCTAssertTrue(gpu.compose(
      output: 1, generation: 1, compositor: 7,
      placements: [HostedPlacement(client: 3, command: clear, x: 0, y: 0)]))
    let copy = try await poll { gpu.collect(output: 1) }
    XCTAssertTrue(sourceLane.complete(try XCTUnwrap(copy.receipts.first).bytes))
    XCTAssertTrue(gpu.finishPresentation(.discarded(try XCTUnwrap(copy.frame).id)))

    var destinationLane = MetalPresentationLane(destinationGrant)
    _ = try XCTUnwrap(destinationLane.present(
      by: 3, epoch: 1, now: 10, deadline: 15, operation: .blit(1_001),
      canRead: { $0 == 1_001 },
      submit: {
        gpu.submit(
          $0, client: 3, context: 4, surface: 1_002, now: 10, deadline: 15,
          readable: [1_001])
      }))

    var writeBytes: [UInt8] = []
    XCTAssertNil(sourceLane.present(
      by: 3, epoch: 1, now: 20, deadline: 25, operation: .clear(0xff00_0000),
      canRead: { _ in false },
      submit: {
        writeBytes = Array($0)
        return .notSubmitted
      }))
    XCTAssertEqual(writeBytes.count, 64)

    func measureRejectedWrites() -> Double {
      let iterations = 1_000
      var best = UInt64.max
      for _ in 0..<9 {
        var rejections = 0
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          if case .notSubmitted = gpu.submit(
            writeBytes, client: 3, context: 4, surface: 1_001, now: 20, deadline: 25)
          {
            rejections += 1
          }
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(rejections, iterations)
        best = min(best, end - start)
      }
      return Double(best) / Double(iterations)
    }

    let counts = [16, 64, 256]
    var measurements: [Int: Double] = [:]
    var idleSurfaces: [UInt64] = []
    for count in counts {
      while idleSurfaces.count < count {
        let surface = UInt64(idleSurfaces.count + 1)
        guard case .some = gpu.register(
          client: 3, context: 4, compositor: 7, epoch: 1, surface: surface,
          width: 1, height: 1, fence: fence)
        else {
          XCTFail("could not register idle surface \(surface)")
          return
        }
        idleSurfaces.append(surface)
      }
      measurements[count] = measureRejectedWrites()
    }

    let render = try await poll { gpu.pollRenders().first }
    XCTAssertEqual(render.surface, 1_002)
    XCTAssertTrue(destinationLane.complete(render.bytes))
    for surface in [1_001, 1_002] + idleSurfaces {
      XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: surface, epoch: 1))
    }
    XCTAssertEqual(accounting.charged, 0)

    let small = try XCTUnwrap(measurements[16])
    let middle = try XCTUnwrap(measurements[64])
    let large = try XCTUnwrap(measurements[256])
    print(
      "read-source rejection: \(small) ns at 16 idle surfaces, "
        + "\(middle) ns at 64, \(large) ns at 256")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "read-source rejection cost grew from \(small) to \(large) ns as idle surfaces increased")
    XCTAssertLessThan(large, 2_000)
  }

  @MainActor
  func testDuplicateImportRejectionCostDoesNotScanLiveImports() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = ScaleAccounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    var handles: [HostedImportedSurface] = []
    var firstBacking: IOSurface?
    defer {
      for handle in handles { XCTAssertTrue(gpu.retireSurface(handle)) }
    }

    func measureDuplicateRejections(of backing: IOSurface) -> Double {
      let iterations = 1_000
      var best = UInt64.max
      for _ in 0..<9 {
        var rejections = 0
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          if gpu.importSurface(
            backing, client: 3, context: 4, compositor: 7, epoch: 1, surface: 10_000) == nil
          {
            rejections += 1
          }
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(rejections, iterations)
        best = min(best, end - start)
      }
      return Double(best) / Double(iterations)
    }

    let counts = [16, 64, 256]
    var measurements: [Int: Double] = [:]
    for count in counts {
      while handles.count < count {
        let surface = UInt64(handles.count + 1)
        guard let backing = IOSurface(properties: [
          .width: 1, .height: 1, .bytesPerElement: 4, .pixelFormat: 0x42475241,
        ]), let handle = gpu.importSurface(
          backing, client: 3, context: 4, compositor: 7, epoch: 1, surface: surface)
        else {
          XCTFail("could not import benchmark surface \(surface)")
          return
        }
        if firstBacking == nil { firstBacking = backing }
        handles.append(handle)
      }
      measurements[count] = measureDuplicateRejections(of: try XCTUnwrap(firstBacking))
    }

    let small = try XCTUnwrap(measurements[16])
    let middle = try XCTUnwrap(measurements[64])
    let large = try XCTUnwrap(measurements[256])
    print(
      "duplicate import rejection: \(small) ns at 16 live imports, "
        + "\(middle) ns at 64, \(large) ns at 256")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "duplicate import rejection cost grew from \(small) to \(large) ns as live imports increased")
    XCTAssertLessThan(large, 2_000)
  }

  @MainActor
  func testOutputInvalidationCostDoesNotScanBackingHistory() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = ScaleAccounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    var preparedOutputs = 0
    var generation: UInt64 = 1

    func measureInvalidations() -> Double {
      let iterations = 1_000
      var best = UInt64.max
      for _ in 0..<9 {
        var reconfigured = 0
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          generation += 1
          if let mode = HostedOutputMode(
            output: 1, generation: generation, width: 1, height: 1, scale: 1, refreshHz: 60),
            gpu.configure(mode, compositor: 7)
          {
            reconfigured += 1
          }
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(reconfigured, iterations)
        best = min(best, end - start)
      }
      return Double(best) / Double(iterations)
    }

    let counts = [16, 64, 256]
    var measurements: [Int: Double] = [:]
    for count in counts {
      while preparedOutputs < count {
        preparedOutputs += 1
        let mode = try XCTUnwrap(
          HostedOutputMode(
            output: UInt64(preparedOutputs), generation: 1, width: 1, height: 1, scale: 1,
            refreshHz: 60))
        guard gpu.configure(mode, compositor: 7),
          gpu.compose(
            output: mode.output, generation: mode.generation, compositor: 7,
            importedPlacements: [])
        else {
          XCTFail("could not prepare output backing \(preparedOutputs)")
          return
        }
      }
      measurements[count] = measureInvalidations()
    }

    let small = try XCTUnwrap(measurements[16])
    let middle = try XCTUnwrap(measurements[64])
    let large = try XCTUnwrap(measurements[256])
    print(
      "output invalidation: \(small) ns at 16 live backings, "
        + "\(middle) ns at 64, \(large) ns at 256")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "output invalidation cost grew from \(small) to \(large) ns as live backings increased")
    XCTAssertLessThan(large, 2_000)
  }

  @MainActor
  func testRetirementRejectionCostDoesNotScanOutputs() throws {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    let accounting = ScaleAccounting()
    let gpu = try XCTUnwrap(HostedMetalGPU(device: device, accounting: accounting, executionClock: { 0 }))
    let fence = ScaleFence()
    guard case .some = gpu.register(
      client: 3, context: 4, compositor: 7, epoch: 1, surface: 1,
      width: 1, height: 1, fence: fence)
    else {
      XCTFail("could not register retirement benchmark surface")
      return
    }
    accounting.releases = false
    XCTAssertFalse(gpu.retireSurface(client: 3, context: 4, surface: 1, epoch: 1))
    var outputCount = 0

    func measureRejectedRetirements() -> Double {
      let iterations = 1_000
      var best = UInt64.max
      for _ in 0..<9 {
        var rejections = 0
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          if !gpu.retireSurface(client: 3, context: 4, surface: 1, epoch: 1) { rejections += 1 }
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(rejections, iterations)
        best = min(best, end - start)
      }
      return Double(best) / Double(iterations)
    }

    let counts = [16, 64, 256]
    var measurements: [Int: Double] = [:]
    for count in counts {
      while outputCount < count {
        outputCount += 1
        let mode = try XCTUnwrap(
          HostedOutputMode(
            output: UInt64(outputCount), generation: 1, width: 1, height: 1, scale: 1,
            refreshHz: 60))
        XCTAssertTrue(gpu.configure(mode, compositor: 7))
      }
      measurements[count] = measureRejectedRetirements()
    }
    accounting.releases = true
    XCTAssertTrue(gpu.retireSurface(client: 3, context: 4, surface: 1, epoch: 1))
    XCTAssertEqual(accounting.charged, 0)

    let small = try XCTUnwrap(measurements[16])
    let middle = try XCTUnwrap(measurements[64])
    let large = try XCTUnwrap(measurements[256])
    print(
      "retirement rejection: \(small) ns at 16 outputs, "
        + "\(middle) ns at 64, \(large) ns at 256")
    XCTAssertLessThanOrEqual(
      large, small * 3,
      "retirement rejection cost grew from \(small) to \(large) ns as outputs increased")
    XCTAssertLessThan(large, 2_000)
  }

  @MainActor
  private func poll<T>(_ body: () -> T?) async throws -> T {
    let end = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < end {
      if let result = body() { return result }
      try await Task.sleep(for: .milliseconds(2))
    }
    return try XCTUnwrap(nil as T?, "Metal operation timed out")
  }
}
#endif
