import XCTest

@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

import Synchronization

/// The presentation transport is on the frame path. Once its fixed slots are
/// allocated, a command/receipt round trip must cost the same after arbitrary
/// history: monotonic positions and slot reuse must never trigger a scan,
/// allocation or compaction.
final class TvGpuTransportScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testCommandReceiptRoundTripCostDoesNotGrowAtScale() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    let commandPointer = UnsafeMutableRawPointer.allocate(byteCount: commandBytes, alignment: 64)
    let receiptPointer = UnsafeMutableRawPointer.allocate(byteCount: receiptBytes, alignment: 64)
    defer {
      commandPointer.deallocate()
      receiptPointer.deallocate()
    }
    let commandMemory = UnsafeMutableRawBufferPointer(start: commandPointer, count: commandBytes)
    let receiptMemory = UnsafeMutableRawBufferPointer(start: receiptPointer, count: receiptBytes)
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: tvGpuTestNegotiation()!),
      var device = TvGpuDeviceEndpoint(
        openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
        negotiation: tvGpuTestNegotiation()!)
    else {
      XCTFail("valid paired transport rejected")
      return
    }

    let command = [UInt8](repeating: 0x41, count: 64)
    let receipt = [UInt8](repeating: 0x52, count: 64)
    var commandOut = [UInt8](repeating: 0, count: 64)
    var receiptOut = [UInt8](repeating: 0, count: 64)
    let iterations = 4000
    let batch = 500
    var batchTimes: [UInt64] = []
    var failures = 0
    command.withUnsafeBytes { commandIn in
      receipt.withUnsafeBytes { receiptIn in
        commandOut.withUnsafeMutableBytes { commandCopy in
          receiptOut.withUnsafeMutableBytes { receiptCopy in
            var start = Self.nanoseconds()
            for iteration in 0..<iterations {
              if guest.submitCommand(commandIn) != .written { failures &+= 1 }
              if device.pollCommand(into: commandCopy) != .copied { failures &+= 1 }
              if device.complete(receiptIn) != .written { failures &+= 1 }
              if guest.pollReceipt(into: receiptCopy) != .copied { failures &+= 1 }
              if (iteration + 1) % batch == 0 {
                let end = Self.nanoseconds()
                batchTimes.append(end - start)
                start = end
              }
            }
          }
        }
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    // Drop the first warm-up batch, then compare the least noisy batch in each
    // half. Positive interference from the shared host must not become a
    // false scale failure; a genuine history-dependent scan raises both minima.
    let half = batchTimes.count / 2
    guard let first = batchTimes[1..<half].min(), let second = batchTimes[half...].min()
    else { return }
    let perOperation = Double(second) / Double(batch)
    print("tvgpu command+receipt round trip: \(perOperation) ns per operation")
    print("tvgpu round-trip batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "round-trip minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
    XCTAssertLessThan(perOperation, 200_000)
  }

  /// A doorbell access is handled on every submission, so its cost must not
  /// depend on how many edges, loads or consumptions came before.
  func testDoorbellAccessCostDoesNotGrowAtScale() {
    guard var page = TvGpuDoorbellPage(negotiation: tvGpuTestNegotiation()!, pageBytes: 4096)
    else { return XCTFail("doorbell page rejected") }
    let iterations = 400_000
    let batch = 50_000
    var batchTimes: [UInt64] = []
    var edges = 0
    var faults = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      if page.access(
        .store, offset: TvGpuDoorbellPage.edgeOffset, bytes: TvGpuDoorbellPage.edgeBytes) == .edge,
        page.takeEdge()
      { edges &+= 1 }
      if page.access(.load, offset: UInt64(iteration & 0xffc), bytes: 4) == .fault { faults &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(edges, iterations)
    XCTAssertEqual(faults, iterations)
    let half = batchTimes.count / 2
    guard let first = batchTimes[1..<half].min(), let second = batchTimes[half...].min()
    else { return XCTFail("benchmark produced no comparable batches") }
    print("tvgpu doorbell access batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "doorbell access minimum batch cost grew from \(first) to \(second) ns")
  }

  /// The client-side doorbell edge is one store on the command submission
  /// path; repeated submissions must not make it scan or allocate.
  func testClientDoorbellStoreCostDoesNotGrowAtScale() {
    let raw = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    defer { raw.deallocate() }
    let word = raw.assumingMemoryBound(to: Atomic<UInt32>.self)
    word.initialize(to: Atomic(1))
    defer { word.deinitialize(count: 1) }
    guard var store = TvGpuDoorbellStore(page: raw) else {
      return XCTFail("aligned doorbell page rejected")
    }
    let iterations = 200_000
    let batch = 25_000
    var batchTimes: [UInt64] = []
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      store.ring()
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(word.pointee.load(ordering: .acquiring), 0)
    let half = batchTimes.count / 2
    guard let first = batchTimes[..<half].min(), let second = batchTimes[half...].min()
    else { return XCTFail("benchmark produced no comparable batches") }
    print("tvgpu client doorbell-store batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "client doorbell-store minimum batch cost grew from \(first) to \(second) ns")
  }

  func testNegotiationCostDoesNotGrowAtScale() {
    guard let capabilities = TvGpuParavirtualCapabilities(
      device: 31, slotEpoch: 7, features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 65_536, maximumReceiptCapacity: 65_536)
    else {
      XCTFail("valid capability snapshot rejected")
      return
    }
    let iterations = 4000
    let batch = 500
    var batchTimes: [UInt64] = []
    var failures = 0
    var evidence: UInt64 = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      guard let negotiation = TvGpuQueueNegotiation.negotiate(
        capabilities: capabilities, client: 5, context: 44, profileVersion: 1,
        requestedFeatures: TvGpuParavirtualFeature.contextCounters,
        commandCapacity: 64, receiptCapacity: 64)
      else {
        failures &+= 1
        continue
      }
      evidence = evidence &+ negotiation.features &+ UInt64(negotiation.commandCapacity)
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertNotEqual(evidence, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    let half = batchTimes.count / 2
    guard let first = batchTimes[..<half].min(), let second = batchTimes[half...].min()
    else { return }
    print("tvgpu queue negotiation batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "negotiation minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
  }

  func testQueueTeardownPollCostDoesNotGrowAtScale() {
    var hooks = ImmediateTeardownHooks()
    let iterations = 4000
    let batch = 500
    var batchTimes: [UInt64] = []
    var incomplete = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      var teardown = TvGpuQueueTeardown()
      if teardown.poll(hooks: &hooks) != .complete { incomplete &+= 1 }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(incomplete, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    let half = batchTimes.count / 2
    guard let first = batchTimes[..<half].min(), let second = batchTimes[half...].min()
    else { return }
    let perTeardown = Double(second) / Double(batch)
    print("tvgpu queue teardown poll: \(perTeardown) ns per complete lifecycle")
    print("tvgpu teardown batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "teardown minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
    XCTAssertLessThan(perTeardown, 200_000)
  }
}

private struct ImmediateTeardownHooks: TvGpuQueueTeardownHooks {
  mutating func stopDoorbells() -> Bool { true }
  mutating func stopInterrupts() -> Bool { true }
  mutating func stopDeviceConsumption() -> Bool { true }
  mutating func drainGpuAccess() -> Bool { true }
  mutating func drainCpuAccess() -> Bool { true }
  mutating func drainScanoutAccess() -> Bool { true }
  mutating func invalidateMappings() -> Bool { true }
  mutating func releaseMemory() -> Bool { true }
}
