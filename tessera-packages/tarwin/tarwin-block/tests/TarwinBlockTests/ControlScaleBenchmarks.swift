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

  private func sessionAdmissionCost(devices: Int, admissions: Int) -> UInt64 {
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
        // Leave every other registration in the table, then use the target's
        // real initial-session admission once before the measured health
        // admissions. This measures the same hash lookup path under a large
        // registered-device set rather than a special same-driver case.
        XCTAssertTrue(control.remove(device: 65_537))
        var session = BlockControlSession(device: 65_537, driver: 131_071, role: .initial)!
        if session.admit(shape.record(), control: &control) != .registered(shape) { failures += 1 }
        var best = UInt64.max
        for round in 0..<5 {
          let start = Self.nanoseconds()
          for admission in 0..<admissions {
            let generation = UInt64(round * admissions + admission + 1)
            let event = session.admit(
              BlockDeviceHealth(
                generation: generation, wearMilliPercent: 100,
                temperatureMilliKelvin: 300_000, mediaErrors: 0, selfTest: .passed)!.record(),
              control: &control)
            if event != .health(
              BlockDeviceHealth(
                generation: generation, wearMilliPercent: 100,
                temperatureMilliKelvin: 300_000, mediaErrors: 0, selfTest: .passed)!)
            { failures += 1 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertEqual(failures, 0)
        return best
      }
    }
  }

  private func enumerationPageCost(capacity: Int, pages: Int, budget: UInt32) -> UInt64 {
    var slotStorage = (0..<capacity).map { _ in BlockDeviceControlSlot() }
    var bucketStorage = [Int32](repeating: -1, count: capacity)
    return slotStorage.withUnsafeMutableBufferPointer { slots in
      bucketStorage.withUnsafeMutableBufferPointer { buckets in
        var control = BlockDeviceControl(slots: slots, buckets: buckets)!
        let shape = registration()
        for index in 0..<32 {
          _ = control.register(
            device: UInt64(index + 1) * 65_537, driver: UInt64(index + 1) * 131_071,
            registration: shape)
        }
        var evidence: UInt64 = 0
        var best = UInt64.max
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for round in 0..<pages {
            guard
              let page = control.enumerateRegistered(budget: budget, body: { entry in
                evidence ^= entry.device &+ UInt64(round)
              })
            else { return UInt64.max }
            if page.count != budget { evidence ^= 0x9e37 }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        if evidence == 0 { best &+= 1 }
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

  func testControlSessionAdmissionCostDoesNotScanTheRegisteredDeviceSet() {
    let admissions = 10_000
    let small = sessionAdmissionCost(devices: 64, admissions: admissions)
    let large = sessionAdmissionCost(devices: 4096, admissions: admissions)
    print(
      "block control admission: \(small / UInt64(admissions)) ns with 64 devices, "
        + "\(large / UInt64(admissions)) ns with 4,096")
    XCTAssertLessThanOrEqual(large, small * 4)
  }

  func testControlEnumerationPageCostDoesNotScanEmptyCapacity() {
    let pages = 10_000
    let small = enumerationPageCost(capacity: 64, pages: pages, budget: 16)
    let large = enumerationPageCost(capacity: 4096, pages: pages, budget: 16)
    print(
      "block control enumeration page: \(small / UInt64(pages)) ns with capacity 64, "
        + "\(large / UInt64(pages)) ns with capacity 4,096")
    XCTAssertLessThanOrEqual(large, small * 4)
  }
}
