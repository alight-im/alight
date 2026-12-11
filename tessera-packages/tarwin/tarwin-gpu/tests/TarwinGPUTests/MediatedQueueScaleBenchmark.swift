import TarwinGPU
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Mediated submission is a queue fast path even though it is not user-mode
/// ring publication. Fixed slots and direct modulo indexing must keep a
/// submit/consume/retire cycle independent of completed command history.
final class GpuMediatedQueueScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  func testMediatedCommandLifecycleCostDoesNotGrowWithHistory() {
    guard let render = TarwinEntitlement.kmetal(0) else {
      XCTFail("render entitlement bit missing")
      return
    }
    accounting(
      entitlements: render | TarwinEntitlement.schedulingRealtime,
      executableEntitlements: render | TarwinEntitlement.schedulingRealtime
    ) { client, driver, tree, _, _, _ in
      let capacity = 8
      let slotBytes = 64
      let storage = UnsafeMutableRawPointer.allocate(
        byteCount: capacity * slotBytes, alignment: 64)
      storage.initializeMemory(as: UInt8.self, repeating: 0, count: capacity * slotBytes)
      let lengthPointer = UnsafeMutablePointer<UInt16>.allocate(capacity: capacity)
      lengthPointer.initialize(repeating: 0, count: capacity)
      let source = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 64)
      source.initializeMemory(as: UInt8.self, repeating: 0, count: 32)
      defer {
        storage.deallocate()
        lengthPointer.deallocate()
        source.deallocate()
      }
      var contextStorage = [GpuContextSlot](repeating: GpuContextSlot(), count: 1)
      contextStorage.withUnsafeMutableBufferPointer { contextSlots in
        guard case .installed(let processHandle) = driver.install(client.header, rights: 0x200),
          var queueAllocation = GpuAllocation(
            id: 91, bytes: UInt64(capacity * slotBytes), backing: .system)
        else {
          XCTFail("queue allocation rejected")
          return
        }
        var footprint = GpuFootprint(member: client.member, limit: .max, objectLimit: 1)
        let retire: (UnsafePointer<ObjectHeader>) -> Void = { _ in XCTFail() }
        guard footprint.charge(
          &queueAllocation, client: client, name: processHandle, driver: driver.reader,
          nonGpu: client.member.fixedFootprint, tree: tree, retire: retire)
        else {
          XCTFail("queue allocation charge rejected")
          return
        }
        guard var registry = GpuContextRegistry(slots: contextSlots),
          let adapter = GpuAdapterFacts(
            adapter: 44, device: 55, slotEpoch: 9,
            supportedOperations: GpuOperationClass.render,
            capabilities: 0, replacing: false),
          let proof = registry.create(
            client: client, tree: tree, adapter: adapter,
            operations: GpuOperationClass.render),
          var queue = GpuMediatedQueue(
            queue: 71, context: proof, allocation: queueAllocation,
            operation: GpuOperationClass.render,
            slotBytes: slotBytes,
            slots: UnsafeMutableRawBufferPointer(
              start: storage, count: capacity * slotBytes),
            lengths: UnsafeMutableBufferPointer(start: lengthPointer, count: capacity),
            priority: .realtime, client: client, tree: tree)
        else {
          XCTFail("valid mediated queue rejected")
          return
        }
        let iterations = 5000
        let batch = 500
        var times: [UInt64] = []
        var failures = 0
        var start = Self.nanoseconds()
        for iteration in 0..<iterations {
          source.storeBytes(
            of: UInt8(truncatingIfNeeded: iteration), as: UInt8.self)
          guard let submission = queue.submit(
            client: client, tree: tree, contexts: registry, slotEpoch: 9,
            bytes: UnsafeRawBufferPointer(start: source, count: 32),
            validate: { privateBytes in
              privateBytes.count == 32
                && privateBytes.load(fromByteOffset: 0, as: UInt8.self)
                  == UInt8(truncatingIfNeeded: iteration)
            }),
            queue.withOldest({ oldest, bytes in
              oldest == submission && bytes.count == 32
            }) == true,
            queue.retireOldest(submission)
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
        XCTAssertEqual(queue.count, 0)
        XCTAssertEqual(times.count, iterations / batch)
        let half = times.count / 2
        guard let first = times[1..<half].min(), let second = times[half...].min() else { return }
        print("gpu mediated submit+consume+retire: \(Double(second) / Double(batch)) ns per operation")
        print("gpu mediated batch times (ns per \(batch)): \(times)")
        XCTAssertLessThanOrEqual(
          second, first * 3,
          "mediated minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations")
      }
    }
  }
}
