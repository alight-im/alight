import XCTest

@testable import TarwinIPCChannels

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The parking directory sits on the Service.receive and queued-call paths.
/// Its park, lookup and unpark must cost the same whether a handful or tens
/// of thousands of unrelated services have receivers parked across CPUs.
final class ServiceParkingBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds per park + lookup + unpark of one service while `population`
  /// unrelated (service, CPU) pairs stay parked.
  private func measure(population: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ServiceParkSlot>.allocate(capacity: population + 8)
    storage.initialize(repeating: ServiceParkSlot())
    defer { storage.deallocate() }
    var parking = ServiceParking(slots: storage)!
    for index in 0..<population {
      XCTAssertTrue(parking.park(service: UInt64(1_000 + index / 4), cpu: UInt32(index % 4)))
    }
    XCTAssertEqual(parking.count, population)
    let rounds = 200_000
    var found: UInt64 = 0
    let start = Self.nanoseconds()
    for round in 0..<rounds {
      let service = UInt64(10_000_000 + (round & 1023))
      guard parking.park(service: service, cpu: 9) else { return .infinity }
      found &+= UInt64(parking.parkedCPU(service: service, preferring: 2) ?? 0)
      parking.unpark(service: service, cpu: 9)
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(found, UInt64(rounds) * 9)
    XCTAssertEqual(parking.count, population)
    return Double(elapsed) / Double(rounds)
  }

  func testParkLookupUnparkCostDoesNotGrowWithParkedServices() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 65_536)
    print("ServiceParking park+lookup+unpark: \(small) ns at 16 parked, \(large) ns at 65536")
    XCTAssertLessThan(large, max(small * 4, 2_000))
  }

  func testEveryCPUOfAServiceIsFoundAndReleased() {
    let storage = UnsafeMutableBufferPointer<ServiceParkSlot>.allocate(capacity: 64)
    storage.initialize(repeating: ServiceParkSlot())
    defer { storage.deallocate() }
    var parking = ServiceParking(slots: storage)!
    for cpu in 0..<8 as Range<UInt32> {
      XCTAssertTrue(parking.park(service: 5, cpu: cpu))
      XCTAssertTrue(parking.park(service: 6, cpu: cpu))
    }
    var seen: Set<UInt32> = []
    while let cpu = parking.parkedCPU(service: 5, preferring: 100) {
      XCTAssertTrue(seen.insert(cpu).inserted)
      parking.unpark(service: 5, cpu: cpu)
    }
    XCTAssertEqual(seen.count, 8)
    XCTAssertEqual(parking.parkedCPU(service: 6, preferring: 3), 3)
    XCTAssertEqual(parking.count, 8)
  }
}
