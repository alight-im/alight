import TarwinBlockWire
import XCTest

@testable import TarwinBlock

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// Scale evidence for the block device control directory. Device count is a
/// boot-time fixed capacity, but lookups and lifecycle mutations still must
/// be hash operations rather than scans of every registered device.
final class BlockDeviceControlScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func registration() -> BlockDeviceRegistration {
    let limits = BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false)!
    return BlockDeviceRegistration(limits: limits, queueCount: 1, queueDepth: 4)!
  }

  private func lookupCost(devices: Int, lookups: Int) -> UInt64 {
    var slotStorage = (0..<devices).map { _ in BlockDeviceControlSlot() }
    var bucketStorage = [Int32](repeating: -1, count: devices)
    return slotStorage.withUnsafeMutableBufferPointer { slots in
      bucketStorage.withUnsafeMutableBufferPointer { buckets in
        var control = BlockDeviceControl(slots: slots, buckets: buckets)!
        let shape = registration()
        var failures = 0
        for index in 0..<devices {
          if control.register(
            device: UInt64(index + 1) * 65_537, driver: UInt64(index + 1) * 131_071,
            registration: shape) != nil
          { failures += 1 }
        }
        var best = UInt64.max
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for lookup in 0..<lookups {
            let device = UInt64(lookup % devices + 1) * 65_537
            if control.registration(for: device) != shape { failures += 1 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(failures, 0)
        return best
      }
    }
  }

  func testControlLookupCostDoesNotScanTheRegisteredDeviceSet() {
    let lookups = 20_000
    let small = lookupCost(devices: 64, lookups: lookups)
    let large = lookupCost(devices: 4096, lookups: lookups)
    print(
      "block control lookup: \(small / UInt64(lookups)) ns with 64 devices, "
        + "\(large / UInt64(lookups)) ns with 4,096")
    XCTAssertLessThanOrEqual(large, small * 4)
  }
}
