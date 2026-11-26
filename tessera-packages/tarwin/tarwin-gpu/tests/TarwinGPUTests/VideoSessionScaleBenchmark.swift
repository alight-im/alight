import TarwinObject
import XCTest

@testable import TarwinGPU

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Video-session admission and per-use validation sit on command submission
/// paths. Direct-index generation tickets and the intrusive free list must
/// keep create/use/remove independent of retired session history.
final class GpuVideoSessionScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testVideoSessionLifecycleCostDoesNotGrowWithHistory() {
    guard let decode = TarwinEntitlement.kmetal(2) else {
      XCTFail("video decode entitlement bit missing")
      return
    }
    accounting(entitlements: decode, executableEntitlements: decode) {
      client, _, tree, _, _, _ in
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      var sessionStorage = [GpuVideoSessionSlot](repeating: GpuVideoSessionSlot(), count: 1024)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        sessionStorage.withUnsafeMutableBufferPointer { sessionSlots in
          let operations = GpuOperationClass.videoDecode
          guard var contexts = GpuContextRegistry(slots: contextSlots),
            let adapter = GpuAdapterFacts(
              adapter: 44, device: 55, slotEpoch: 77,
              supportedOperations: operations, capabilities: 0, replacing: false),
            let context = contexts.create(
              client: client, tree: tree, adapter: adapter, operations: operations),
            var sessions = GpuVideoSessionRegistry(slots: sessionSlots),
            let descriptor = GpuVideoSessionDescriptor(
              kind: .decode, codec: 7, profile: 3, level: 2,
              minWidth: 64, maxWidth: 1280, minHeight: 64, maxHeight: 720,
              referenceCapacity: 4, outputFormat: 9, protected: false),
            let capability = GpuVideoCapabilityProof(
              kind: .decode, codec: 7, profile: 3, level: 2,
              minWidth: 32, maxWidth: 1920, minHeight: 32, maxHeight: 1080,
              referenceCapacity: 8, outputFormat: 9, isolated: true,
              protectedPath: false)
          else {
            XCTFail("valid video-session setup rejected")
            return
          }
          let iterations = 5000
          let batch = 500
          var times: [UInt64] = []
          var failures = 0
          var start = Self.nanoseconds()
          for iteration in 0..<iterations {
            guard let session = sessions.create(
              context: context, descriptor: descriptor, capability: capability,
              client: client, tree: tree),
              sessions.proof(
                for: session.session, context: context, client: client, tree: tree) != nil,
              sessions.remove(session.session, referencesDrained: { true })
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
          XCTAssertEqual(sessions.count, 0)
          XCTAssertEqual(times.count, iterations / batch)
          let half = times.count / 2
          guard let first = times[1..<half].min(), let second = times[half...].min() else { return }
          print("gpu video session create+proof+remove: \(Double(second) / Double(batch)) ns per operation")
          print("gpu video session batch times (ns per \(batch)): \(times)")
          XCTAssertLessThanOrEqual(
            second, first * 3,
            "video-session minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
          XCTAssertLessThan(Double(second) / Double(batch), 200_000)
        }
      }
    }
  }
}
