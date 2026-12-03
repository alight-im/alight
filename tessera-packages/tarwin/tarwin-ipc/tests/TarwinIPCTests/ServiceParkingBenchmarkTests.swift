import XCTest

@testable import TarwinIPC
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

  /// Nanoseconds per park + holder lookup + unpark of a service that shares
  /// its bucket with one service held by `holders` CPUs.
  private func measureBesideAService(heldBy holders: Int) -> Double {
    let capacity = 8_192
    let storage = UnsafeMutableBufferPointer<ServiceParkSlot>.allocate(capacity: capacity)
    storage.initialize(repeating: ServiceParkSlot())
    defer { storage.deallocate() }
    var parking = ServiceParking(slots: storage)!
    let heavy: UInt64 = 77
    var light: UInt64 = 1_000
    while fixedBucket(light, slots: capacity) != fixedBucket(heavy, slots: capacity) { light += 1 }
    for cpu in 0..<holders { XCTAssertTrue(parking.park(service: heavy, cpu: UInt32(cpu))) }
    // The figure is the fastest batch: a preemption on the shared host only
    // adds time.
    let batches = 20
    let rounds = 5_000
    var found: UInt64 = 0
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard parking.park(service: light, cpu: 9), parking.park(service: light, cpu: 4_000)
        else { return .infinity }
        found &+= UInt64(parking.holder(service: light, except: 9) ?? 0)
        found &+= UInt64(parking.parkedCPU(service: light, preferring: 2) == nil ? 1 : 0)
        parking.unpark(service: light, cpu: 9)
        parking.unpark(service: light, cpu: 4_000)
      }
      best = min(best, Self.nanoseconds() - start)
    }
    XCTAssertEqual(found, UInt64(batches * rounds) * 4_000)
    XCTAssertEqual(parking.count, holders)
    return Double(best) / Double(rounds)
  }

  /// A service with receivers on every CPU of the largest machine (section
  /// 32: 4,096) is one entry of its bucket for the services beside it.
  func testCostDoesNotGrowWithTheCPUsOfAServiceInTheSameBucket() {
    // Alternating runs, the fastest of each: a busy host slows whole runs.
    var small = Double.infinity
    var large = Double.infinity
    for _ in 0..<3 {
      small = min(small, measureBesideAService(heldBy: 1))
      large = min(large, measureBesideAService(heldBy: 4_096))
    }
    print("ServiceParking beside a service on 1 CPU: \(small) ns, on 4096 CPUs: \(large) ns")
    XCTAssertLessThan(large, max(small * 3, 2_000))
  }

  /// Every sequence of parks and unparks leaves the directory answering as
  /// a plain map from (service, CPU) to a count does, in a table small
  /// enough that services share buckets and CPUs go beyond 64.
  func testTheDirectoryAgreesWithAMapUnderRandomParksAndUnparks() {
    let capacity = 48
    let storage = UnsafeMutableBufferPointer<ServiceParkSlot>.allocate(capacity: capacity)
    storage.initialize(repeating: ServiceParkSlot())
    defer { storage.deallocate() }
    var parking = ServiceParking(slots: storage)!
    struct Key: Hashable {
      var service: UInt64
      var cpu: UInt32
    }
    var model: [Key: UInt32] = [:]
    var seed: UInt64 = 0x1234_5678_9abc_def1
    func next(_ bound: UInt64) -> UInt64 {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      return seed % bound
    }
    let cpus: [UInt32] = [0, 1, 63, 64, 65, 1_000, 4_095]
    for _ in 0..<60_000 {
      let key = Key(service: 1 + next(9), cpu: cpus[Int(next(UInt64(cpus.count)))])
      if next(2) == 0 {
        let room = model[key] != nil || model.count < capacity
        XCTAssertEqual(parking.canPark(service: key.service, cpu: key.cpu), room)
        XCTAssertEqual(parking.park(service: key.service, cpu: key.cpu), room)
        if room { model[key, default: 0] += 1 }
      } else if let held = model[key] {
        let removed = 1 + UInt32(next(UInt64(held)))
        parking.unpark(service: key.service, cpu: key.cpu, count: removed)
        model[key] = held == removed ? nil : held - removed
      }
      XCTAssertEqual(parking.count, model.count)
      let service = 1 + next(9)
      let probe = cpus[Int(next(UInt64(cpus.count)))]
      let holders = Set(model.keys.filter { $0.service == service }.map(\.cpu))
      XCTAssertEqual(
        parking.parked(service: service, cpu: probe), model[Key(service: service, cpu: probe)] ?? 0)
      let other = parking.holder(service: service, except: probe)
      XCTAssertEqual(other == nil, holders.subtracting([probe]).isEmpty)
      if let other { XCTAssertTrue(other != probe && holders.contains(other)) }
      let any = parking.parkedCPU(service: service, preferring: probe)
      XCTAssertEqual(any == nil, holders.isEmpty)
      if let any { XCTAssertTrue(holders.contains(probe) ? any == probe : holders.contains(any)) }
    }
    for (key, held) in model { parking.unpark(service: key.service, cpu: key.cpu, count: held) }
    XCTAssertEqual(parking.count, 0)
    for index in 0..<capacity { XCTAssertTrue(parking.park(service: 500, cpu: UInt32(index))) }
    XCTAssertFalse(parking.park(service: 501, cpu: 0))
  }
}
