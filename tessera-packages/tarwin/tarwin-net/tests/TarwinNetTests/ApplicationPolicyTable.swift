import TarwinNetIPv6
import TarwinNet
import XCTest

/// The policy table against a plain model, and its cost as the endpoints
/// of other applications grow.
final class ApplicationPolicyTableTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var t = timespec()
    clock_gettime(CLOCK_MONOTONIC, &t)
    return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
  }

  private func withTable(
    endpoints: Int, applications: Int, _ body: (ApplicationPolicyTable) -> Void
  ) {
    let needed = ApplicationPolicyTable.storageWords(
      endpoints: endpoints, applications: applications)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0xdead_beef)
    defer { words.deallocate() }
    body(ApplicationPolicyTable(formatting: words, endpoints: endpoints, applications: applications)!)
  }

  private func owned(_ table: ApplicationPolicyTable, _ application: UInt64) -> Set<UInt64> {
    var seen: Set<UInt64> = []
    var next = table.firstEndpoint(of: application)
    while let koid = next {
      XCTAssertTrue(seen.insert(koid).inserted, "an endpoint is walked once")
      next = table.endpoint(after: koid)
    }
    return seen
  }

  func testStorageIsRefusedWhenShortOrOutOfRange() {
    XCTAssertNil(ApplicationPolicyTable.storageWords(endpoints: 0, applications: 4))
    XCTAssertNil(ApplicationPolicyTable.storageWords(endpoints: 4, applications: 0))
    let needed = ApplicationPolicyTable.storageWords(endpoints: 8, applications: 4)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: needed)
    words.initialize(repeating: 0)
    defer { words.deallocate() }
    let short = UnsafeMutableBufferPointer(rebasing: words[0..<needed - 1])
    XCTAssertNil(ApplicationPolicyTable(formatting: short, endpoints: 8, applications: 4))
    XCTAssertNil(ApplicationPolicyTable(attaching: words), "unformatted words are not a table")
    let table = ApplicationPolicyTable(formatting: words, endpoints: 8, applications: 4)!
    XCTAssertTrue(table.attribute(11, to: 3))
    XCTAssertNil(ApplicationPolicyTable(attaching: short))
    let again = ApplicationPolicyTable(attaching: words)!
    XCTAssertEqual(again.application(of: 11), 3)
    XCTAssertEqual(again.endpointCapacity, 8)
    XCTAssertEqual(again.applicationCapacity, 4)
  }

  func testAFullTableRefusesWithoutChangingAnything() {
    withTable(endpoints: 2, applications: 2) { table in
      XCTAssertTrue(table.attribute(1, to: 10))
      XCTAssertTrue(table.attribute(2, to: 11))
      XCTAssertFalse(table.attribute(3, to: 10), "no room for a third endpoint")
      XCTAssertNil(table.application(of: 3))
      XCTAssertEqual(table.deny(12), .full, "no room for a third application")
      XCTAssertFalse(table.isDenied(12))
      XCTAssertFalse(table.attribute(2, to: 12), "moving needs the new application's record")
      XCTAssertEqual(table.application(of: 2), 11)
      table.forget(1)
      XCTAssertEqual(table.deny(12), .denied, "the emptied application gave its record back")
      XCTAssertEqual(owned(table, 11), [2])
    }
  }

  func testDenialRefusesItsEndpointsUntilAllowedAndRevocationOutlivesIt() {
    withTable(endpoints: 8, applications: 4) { table in
      XCTAssertTrue(table.attribute(1, to: 10))
      XCTAssertTrue(table.attribute(2, to: 10))
      XCTAssertTrue(table.attribute(3, to: 11))
      XCTAssertEqual(table.deny(10), .denied)
      XCTAssertEqual(table.deny(10), .unchanged)
      XCTAssertTrue(table.refuses(1))
      XCTAssertTrue(table.refuses(2))
      XCTAssertFalse(table.refuses(3))
      XCTAssertTrue(table.revoke(1))
      XCTAssertFalse(table.revoke(99), "an endpoint nobody attributed")
      table.allow(10)
      XCTAssertTrue(table.refuses(1), "a revoked endpoint stays unusable")
      XCTAssertFalse(table.refuses(2))
      XCTAssertTrue(table.attribute(1, to: 11), "a new object under the same identity")
      XCTAssertFalse(table.refuses(1))
      XCTAssertEqual(owned(table, 10), [2])
      XCTAssertEqual(owned(table, 11), [1, 3])
    }
  }

  func testMovingKeepsEverything() {
    withTable(endpoints: 64, applications: 8) { small in
      for koid in UInt64(1)...60 { XCTAssertTrue(small.attribute(koid, to: koid % 5)) }
      XCTAssertEqual(small.deny(3), .denied)
      XCTAssertEqual(small.deny(7), .denied)
      small.revoke(12)
      withTable(endpoints: 32, applications: 8) { XCTAssertFalse(small.move(into: $0)) }
      XCTAssertEqual(small.endpointCount, 60)
      withTable(endpoints: 128, applications: 16) { large in
        XCTAssertTrue(small.move(into: large))
        XCTAssertEqual(small.endpointCount, 0)
        XCTAssertEqual(large.endpointCount, 60)
        for application in UInt64(0)..<5 {
          XCTAssertEqual(
            owned(large, application), Set((UInt64(1)...60).filter { $0 % 5 == application }))
        }
        XCTAssertTrue(large.isDenied(3))
        XCTAssertTrue(large.isDenied(7))
        XCTAssertTrue(large.isRevoked(12))
        XCTAssertFalse(large.isRevoked(13))
      }
    }
  }

  func testRandomOperationsMatchAModel() {
    var random = SystemRandomNumberGenerator()
    let endpointLimit = 48
    let applicationLimit = 6
    withTable(endpoints: endpointLimit, applications: applicationLimit) { table in
      var applicationOf: [UInt64: UInt64] = [:]
      var denied: Set<UInt64> = []
      var revoked: Set<UInt64> = []
      func records() -> Int { denied.union(applicationOf.values).count }
      for step in 0..<40_000 {
        let koid = UInt64.random(in: 0..<64, using: &random)
        let application = UInt64.random(in: 0..<8, using: &random)
        switch Int.random(in: 0..<8, using: &random) {
        case 0, 1, 2:
          let known = denied.contains(application) || applicationOf.values.contains(application)
          let fits: Bool
          if let current = applicationOf[koid] {
            fits = current == application || known || records() < applicationLimit
          } else {
            fits = applicationOf.count < endpointLimit && (known || records() < applicationLimit)
          }
          XCTAssertEqual(table.attribute(koid, to: application), fits, "step \(step)")
          if fits {
            if applicationOf[koid] != application { revoked.remove(koid) }
            applicationOf[koid] = application
          }
        case 3, 4:
          table.forget(koid)
          applicationOf[koid] = nil
          revoked.remove(koid)
        case 5:
          let known = denied.contains(application) || applicationOf.values.contains(application)
          let result = table.deny(application)
          if denied.contains(application) {
            XCTAssertEqual(result, .unchanged, "step \(step)")
          } else if known || records() < applicationLimit {
            XCTAssertEqual(result, .denied, "step \(step)")
            denied.insert(application)
          } else {
            XCTAssertEqual(result, .full, "step \(step)")
          }
        case 6:
          table.allow(application)
          denied.remove(application)
        default:
          XCTAssertEqual(table.revoke(koid), applicationOf[koid] != nil, "step \(step)")
          if applicationOf[koid] != nil { revoked.insert(koid) }
        }
        XCTAssertEqual(table.endpointCount, applicationOf.count, "step \(step)")
        XCTAssertEqual(table.applicationCount, records(), "step \(step)")
        if step % 64 == 0 {
          for probe in UInt64(0)..<64 {
            XCTAssertEqual(table.application(of: probe), applicationOf[probe], "step \(step)")
            XCTAssertEqual(table.isRevoked(probe), revoked.contains(probe), "step \(step)")
            let refused =
              revoked.contains(probe) || applicationOf[probe].map(denied.contains) == true
            XCTAssertEqual(table.refuses(probe), refused, "step \(step)")
          }
          for probe in UInt64(0)..<8 {
            XCTAssertEqual(table.isDenied(probe), denied.contains(probe), "step \(step)")
            let expected = Set(applicationOf.filter { $0.value == probe }.keys)
            XCTAssertEqual(owned(table, probe), expected, "step \(step)")
            XCTAssertEqual(table.endpointCount(of: probe), expected.count, "step \(step)")
          }
        }
      }
    }
  }

  /// One application's endpoints come and go, are checked, denied, walked
  /// and allowed, beside `others` endpoints of other applications.
  private func cost(others: Int, rounds: Int) -> Double {
    var perRound = 0.0
    withTable(endpoints: others + 16, applications: others / 4 + 4) { table in
      for other in 0..<others {
        XCTAssertTrue(table.attribute(UInt64(other) + 1_000, to: UInt64(other / 4) + 100))
      }
      func round(_ r: Int) {
        let base = UInt64(r % 8)
        for koid in base..<base + 8 { table.attribute(koid, to: 1) }
        var refused = 0
        for koid in base..<base + 8 where table.refuses(koid) { refused += 1 }
        _ = table.deny(1)
        var next = table.firstEndpoint(of: 1)
        while let koid = next {
          table.revoke(koid)
          next = table.endpoint(after: koid)
        }
        for koid in base..<base + 8 where table.refuses(koid) { refused += 1 }
        table.allow(1)
        for koid in base..<base + 8 { table.forget(koid) }
        precondition(refused == 8)
      }
      for r in 0..<rounds / 10 { round(r) }
      let start = Self.nanoseconds()
      for r in 0..<rounds { round(r) }
      perRound = Double(Self.nanoseconds() - start) / Double(rounds)
      XCTAssertEqual(table.endpointCount, others)
    }
    return perRound
  }

  func testCostDoesNotGrowWithOtherApplicationsEndpoints() {
    let small = cost(others: 1_000, rounds: 5_000)
    let large = cost(others: 1_000_000, rounds: 5_000)
    print("application policy: \(small) ns per round beside 1000 endpoints, \(large) ns beside 1000000")
    XCTAssertLessThanOrEqual(large, small * 8 + 1_000)
  }
}
