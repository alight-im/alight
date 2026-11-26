import TarwinObject
import XCTest

@testable import TarwinGPU

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Context admission and use are on driver object/queue paths. Direct-index
/// generation lookup and an intrusive free list must keep repeated
/// create/proof/remove cycles independent of retired context history.
final class GpuContextScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testContextLifecycleCostDoesNotGrowWithHistory() {
    guard let render = TarwinEntitlement.kmetal(0) else {
      XCTFail("render entitlement bit missing")
      return
    }
    accounting(entitlements: render, executableEntitlements: render) {
      client, _, tree, _, _, _ in
      var slotStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1024)
      slotStorage.withUnsafeMutableBufferPointer { slots in
        guard var registry = GpuContextRegistry(slots: slots),
          let adapter = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 77,
            supportedOperations: GpuOperationClass.render,
            capabilities: 1, replacing: false)
        else {
          XCTFail("valid context registry rejected")
          return
        }
        let iterations = 5000
        let batch = 500
        var times: [UInt64] = []
        var failures = 0
        var start = Self.nanoseconds()
        for iteration in 0..<iterations {
          guard let proof = registry.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render, requiredFeatures: 1),
            registry.proof(
              for: proof.context, client: client, tree: tree, device: 55,
              slotEpoch: 77, requiredOperations: GpuOperationClass.render) != nil,
            registry.remove(proof.context, referencesDrained: { true })
          else {
            failures &+= 1
            continue
          }
          if (iteration + 1) % batch == 0 {
            let end = Self.nanoseconds()
            times.append(end - start)
            start = end
          }
        }
        XCTAssertEqual(failures, 0)
        XCTAssertEqual(registry.count, 0)
        XCTAssertEqual(times.count, iterations / batch)
        let half = times.count / 2
        guard let first = times[1..<half].min(), let second = times[half...].min() else { return }
        print("gpu context create+proof+remove: \(Double(second) / Double(batch)) ns per operation")
        print("gpu context batch times (ns per \(batch)): \(times)")
        XCTAssertLessThanOrEqual(
          second, first * 3,
          "context minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
        XCTAssertLessThan(Double(second) / Double(batch), 200_000)
      }
    }
  }
}
