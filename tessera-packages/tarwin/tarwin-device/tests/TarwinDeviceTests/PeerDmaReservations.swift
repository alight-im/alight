import TarwinDevice
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class PeerDmaReservationLedgerTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private static func fastest(_ runs: Int, _ body: () -> Void) -> UInt64 {
    var best = UInt64.max
    for _ in 0..<runs {
      let start = nanoseconds()
      body()
      best = min(best, nanoseconds() - start)
    }
    return best
  }

  func testSharedConsentReleasesUnderlyingExactlyOnceAfterFinalRetirement() {
    guard var ledger = PeerDmaReservationLedger(capacity: 8) else {
      XCTFail("ledger storage was not accepted")
      return
    }
    XCTAssertTrue(ledger.acquire(consent: 41))
    XCTAssertTrue(ledger.acquire(consent: 41))
    XCTAssertEqual(ledger.references(for: 41), 2)
    XCTAssertEqual(ledger.reservationCount, 1)

    var underlyingReleases = 0
    XCTAssertTrue(
      ledger.release(consent: 41, releaseReservation: {
        underlyingReleases += 1
        return true
      }))
    XCTAssertEqual(underlyingReleases, 0)
    XCTAssertEqual(ledger.references(for: 41), 1)

    XCTAssertEqual(ledger.revoke(consent: 41, releaseReservation: { false }), .closed)
    XCTAssertEqual(underlyingReleases, 0)
    XCTAssertEqual(ledger.isClosed(41), true)
    XCTAssertFalse(ledger.acquire(consent: 41))
    XCTAssertTrue(
      ledger.release(consent: 41, releaseReservation: {
        underlyingReleases += 1
        return true
      }))
    XCTAssertEqual(underlyingReleases, 1)
    XCTAssertNil(ledger.references(for: 41))
    XCTAssertEqual(ledger.reservationCount, 0)
  }

  func testUncertainFinalReleaseRetriesWithoutDroppingTheReference() {
    guard var ledger = PeerDmaReservationLedger(capacity: 4) else {
      XCTFail("ledger storage was not accepted")
      return
    }
    XCTAssertTrue(ledger.acquire(consent: 77))
    XCTAssertEqual(ledger.revoke(consent: 77, releaseReservation: { false }), .closed)

    var attempts = 0
    for _ in 0..<2 {
      XCTAssertFalse(
        ledger.release(consent: 77, releaseReservation: {
          attempts += 1
          return false
        }))
      XCTAssertEqual(ledger.references(for: 77), 1)
      XCTAssertEqual(ledger.reservationCount, 1)
      XCTAssertEqual(ledger.isClosed(77), true)
      XCTAssertFalse(ledger.acquire(consent: 77))
    }
    XCTAssertTrue(
      ledger.release(consent: 77, releaseReservation: {
        attempts += 1
        return true
      }))
    XCTAssertEqual(attempts, 3)
    XCTAssertNil(ledger.references(for: 77))
    XCTAssertEqual(ledger.revoke(consent: 77, releaseReservation: { true }), .absent)
  }

  func testReferenceFreeLiveConsentRemainsAcquirableWithoutUnderlyingRelease() {
    guard var ledger = PeerDmaReservationLedger(capacity: 4) else {
      XCTFail("ledger storage was not accepted")
      return
    }
    XCTAssertTrue(ledger.acquire(consent: 33))
    var underlyingReleases = 0
    XCTAssertTrue(
      ledger.release(consent: 33, releaseReservation: {
        underlyingReleases += 1
        return true
      }))
    XCTAssertEqual(underlyingReleases, 0)
    XCTAssertEqual(ledger.references(for: 33), 0)
    XCTAssertEqual(ledger.isClosed(33), false)
    XCTAssertEqual(ledger.reservationCount, 1)

    XCTAssertTrue(ledger.acquire(consent: 33))
    XCTAssertEqual(ledger.references(for: 33), 1)
    XCTAssertEqual(ledger.revoke(consent: 33, releaseReservation: { false }), .closed)
    XCTAssertTrue(
      ledger.release(consent: 33, releaseReservation: {
        underlyingReleases += 1
        return true
      }))
    XCTAssertEqual(underlyingReleases, 1)
    XCTAssertNil(ledger.references(for: 33))
  }

  func testRevokingReferenceFreeReservationReleasesAndRetriesUncertainty() {
    guard var ledger = PeerDmaReservationLedger(capacity: 4) else {
      XCTFail("ledger storage was not accepted")
      return
    }
    XCTAssertTrue(ledger.acquire(consent: 44))
    XCTAssertTrue(ledger.release(consent: 44, releaseReservation: { false }))
    XCTAssertEqual(ledger.references(for: 44), 0)

    var attempts = 0
    XCTAssertEqual(
      ledger.revoke(consent: 44, releaseReservation: {
        attempts += 1
        return false
      }), .uncertain)
    XCTAssertEqual(ledger.references(for: 44), 0)
    XCTAssertEqual(ledger.isClosed(44), true)
    XCTAssertFalse(ledger.acquire(consent: 44))
    XCTAssertEqual(ledger.reservationCount, 1)

    XCTAssertEqual(
      ledger.revoke(consent: 44, releaseReservation: {
        attempts += 1
        return true
      }), .closed)
    XCTAssertEqual(attempts, 2)
    XCTAssertNil(ledger.references(for: 44))
    XCTAssertEqual(ledger.reservationCount, 0)
    XCTAssertEqual(ledger.revoke(consent: 44, releaseReservation: { true }), .absent)
  }

  func testCapacityIsExactAndClosedEmptyRecordsAreReusable() {
    guard var ledger = PeerDmaReservationLedger(capacity: 2) else {
      XCTFail("ledger storage was not accepted")
      return
    }
    XCTAssertTrue(ledger.acquire(consent: 1))
    XCTAssertTrue(ledger.acquire(consent: 2))
    XCTAssertFalse(ledger.acquire(consent: 3))
    XCTAssertEqual(ledger.revoke(consent: 1, releaseReservation: { false }), .closed)
    XCTAssertTrue(ledger.release(consent: 1, releaseReservation: { true }))
    XCTAssertTrue(ledger.acquire(consent: 3))
    XCTAssertEqual(ledger.reservationCount, 2)
    XCTAssertEqual(ledger.references(for: 3), 1)
    XCTAssertFalse(ledger.acquire(consent: 0))
    XCTAssertFalse(ledger.release(consent: 99, releaseReservation: { true }))
  }

  /// Mapping installation and retirement are device hot paths. Consent
  /// lookup must stay indexed as unrelated transfers accumulate reservations.
  func testConsentReferenceOperationsStayFlatAtInventoryScale() {
    func measure(population: UInt64, iterations: Int) -> UInt64 {
      guard var ledger = PeerDmaReservationLedger(capacity: PeerDmaReservationLedger.maximumCapacity)
      else { fatalError("maximum ledger capacity was not accepted") }
      let target = population + 10_000
      for consent in 1...population {
        if !ledger.acquire(consent: consent) { fatalError("population setup did not fit") }
      }
      if !ledger.acquire(consent: target) { fatalError("target setup did not fit") }

      return Self.fastest(5) {
        for _ in 0..<iterations {
          if ledger.references(for: target) == nil { fatalError("indexed lookup missed") }
          if !ledger.acquire(consent: target) { fatalError("shared acquire failed") }
          if !ledger.release(consent: target, releaseReservation: { false }) {
            fatalError("live final reference did not become reference-free")
          }
        }
      }
    }

    let iterations = 256
    let small = measure(population: 512, iterations: iterations)
    let large = measure(population: 4_000, iterations: iterations)
    print("peer DMA reservation benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 2_000_000,
      "peer DMA reservation operations grew with unrelated consent population")
  }
}
