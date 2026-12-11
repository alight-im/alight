import TarwinObject
import XCTest

@testable import TarwinGPU

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Resource admission is on buffer/texture creation and command-validation
/// paths. Direct-index generation tickets and the intrusive free list must
/// keep create/use/remove cycles independent of retired object history.
final class GpuResourceScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testResourceLifecycleCostDoesNotGrowWithHistory() {
    guard let render = TarwinEntitlement.kmetal(0) else {
      XCTFail("render entitlement bit missing")
      return
    }
    accounting(entitlements: render, executableEntitlements: render) {
      client, driver, tree, _, _, _ in
      guard case .installed(let name) = driver.install(client.header, rights: 0x200) else {
        XCTFail("process handle rejected")
        return
      }
      let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
      var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
      var allocation = GpuAllocation(id: 80, bytes: 4096, backing: .system)!
      guard footprint.charge(
        &allocation, client: client, name: name, driver: driver.reader,
        nonGpu: client.member.fixedFootprint, tree: tree, retire: retire)
      else {
        XCTFail("allocation charge rejected")
        return
      }
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      var resourceStorage = [GpuResourceSlot](repeating: GpuResourceSlot(), count: 1024)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        resourceStorage.withUnsafeMutableBufferPointer { resourceSlots in
          guard var contexts = GpuContextRegistry(slots: contextSlots),
            let adapter = GpuAdapterFacts(
              adapter: 44, device: 55, slotEpoch: 77,
              supportedOperations: GpuOperationClass.render,
              capabilities: 0, replacing: false),
            let context = contexts.create(
              client: client, tree: tree, adapter: adapter,
              operations: GpuOperationClass.render),
            var resources = GpuResourceRegistry(slots: resourceSlots)
          else {
            XCTFail("valid resource setup rejected")
            return
          }
          let iterations = 5000
          let batch = 500
          var times: [UInt64] = []
          var failures = 0
          var start = Self.nanoseconds()
          for iteration in 0..<iterations {
            guard let object = resources.createBuffer(
              context: context, allocation: allocation, offset: 0, bytes: 4096,
              usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
              client: client, tree: tree),
              resources.proof(
                for: object.resource, context: context,
                usage: GpuResourceUsage.rendering, operations: GpuOperationClass.render,
                client: client, tree: tree) != nil,
              resources.remove(object.resource, referencesDrained: { true })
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
          XCTAssertEqual(resources.count, 0)
          XCTAssertEqual(times.count, iterations / batch)
          let half = times.count / 2
          guard let first = times[1..<half].min(), let second = times[half...].min() else { return }
          print("gpu resource create+proof+remove: \(Double(second) / Double(batch)) ns per operation")
          print("gpu resource batch times (ns per \(batch)): \(times)")
          XCTAssertLessThanOrEqual(
            second, first * 3,
            "resource minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
          XCTAssertLessThan(Double(second) / Double(batch), 200_000)
        }
      }
    }
  }
}
