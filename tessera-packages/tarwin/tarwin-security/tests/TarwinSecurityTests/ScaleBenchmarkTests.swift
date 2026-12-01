import XCTest

@testable import TarwinSecurity

// Scale benchmarks for the security package's lookup operations (Tarwin.md
// section 25, repository performance rule): revocation, attestation
// membership and entitlement queries must stay bounded as train history
// grows. Each benchmark measures the best of several repetitions so a
// shared-machine interruption cannot fail the gate, and every bound is
// orders of magnitude above the measured indexed cost yet far below any
// scan of the same data.

private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class ScaleBenchmarkTests: XCTestCase {
  private func id(_ a: UInt64) -> RevokedBuildIdentifier {
    RevokedBuildIdentifier(w0: a, w1: 0, w2: 0, w3: 0)
  }

  func testRevocationIdentifierLookupAtMillionEntryScale() {
    let count = 1_000_000
    var entries: [RevokedBuildIdentifier] = []
    entries.reserveCapacity(count)
    for i in 0..<count { entries.append(id(UInt64(i) &* 2)) }
    guard let list = RevocationList(train: 26, buildIdentifiers: entries, serials: []) else {
      XCTFail("sorted million-entry list rejected")
      return
    }
    // Correctness at scale: edge, interior, absent-low, absent-high.
    XCTAssertTrue(list.buildIdentifierRevoked(id(0)))
    XCTAssertTrue(list.buildIdentifierRevoked(id(UInt64(count / 2) &* 2)))
    XCTAssertTrue(list.buildIdentifierRevoked(id(UInt64(count - 1) &* 2)))
    XCTAssertFalse(list.buildIdentifierRevoked(id(1)))
    XCTAssertFalse(list.buildIdentifierRevoked(id(UInt64(count) &* 2)))

    // Alternate present and absent needles across the whole key space.
    let needles: [RevokedBuildIdentifier] = (0..<20_000).map {
      id(UInt64(($0 &* 977) % count) &* 2 &+ UInt64($0 & 1))
    }
    let best = bestOf(3) {
      var hits = 0
      for needle in needles where list.buildIdentifierRevoked(needle) { hits += 1 }
      XCTAssertGreaterThan(hits, 0)
    }
    // 20,000 binary searches over a million entries: indexed cost is a few
    // milliseconds at worst; a scan of the list per lookup would take
    // minutes. One second is the gate.
    XCTAssertLessThan(best, 1_000_000_000, "revocation lookup cost at 1M entries")
  }

  private func serialBytes(_ i: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 8)
    for b in 0..<4 { bytes[4 + b] = UInt8(truncatingIfNeeded: i >> (8 * (3 - b))) }
    return bytes
  }

  func testRevocationSerialLookupAtScale() {
    let count = 500_000
    var serials: [RevokedSerial] = []
    serials.reserveCapacity(count)
    for i in 0..<count {
      serials.append(RevokedSerial(role: .release, bytes: serialBytes(i))!)
    }
    guard let list = RevocationList(train: 26, buildIdentifiers: [], serials: serials) else {
      XCTFail("sorted serial list rejected")
      return
    }
    func serial(_ i: Int) -> RevokedSerial {
      RevokedSerial(role: .release, bytes: serialBytes(i))!
    }
    XCTAssertTrue(list.serialRevoked(serial(0)))
    XCTAssertTrue(list.serialRevoked(serial(count - 1)))
    let wrongRole = RevokedSerial(role: .developer, bytes: serialBytes(0))!
    XCTAssertFalse(list.serialRevoked(wrongRole))

    let needles: [RevokedSerial] = (0..<20_000).map { serial(($0 &* 613) % count) }
    let best = bestOf(3) {
      var hits = 0
      for needle in needles where list.serialRevoked(needle) { hits += 1 }
      XCTAssertEqual(hits, needles.count)
    }
    XCTAssertLessThan(best, 1_000_000_000, "serial lookup cost at 500k entries")
  }

  func testMonotoneInstallCheckAtScale() {
    // Train updates are infrequent, but the superset proof must still be
    // bounded: each entry resolves by binary search, never by rescanning.
    let count = 100_000
    var entries: [RevokedBuildIdentifier] = []
    entries.reserveCapacity(count + 1)
    for i in 0..<count { entries.append(id(UInt64(i))) }
    let base = RevocationList(train: 26, buildIdentifiers: entries, serials: [])!
    var grownEntries = entries
    grownEntries.append(id(UInt64(count)))
    let grown = RevocationList(train: 27, buildIdentifiers: grownEntries, serials: [])!
    let best = bestOf(3) {
      XCTAssertTrue(base.entriesAllPresent(in: grown))
    }
    XCTAssertLessThan(best, 2_000_000_000, "monotone install check at 100k entries")
  }

  func testAttestationMeasurementCatalogAtScale() {
    let count = 1_000_000
    var measurements: [Measurement256] = []
    measurements.reserveCapacity(count)
    for i in 0..<count {
      measurements.append(
        Measurement256(w0: UInt64(count - i), w1: UInt64(i), w2: 0, w3: 0))
    }
    guard let catalog = AttestationMeasurementCatalog(measurements) else {
      XCTFail("duplicate-free million-entry catalog rejected")
      return
    }
    XCTAssertTrue(
      catalog.contains(Measurement256(w0: 1, w1: UInt64(count - 1), w2: 0, w3: 0)))
    XCTAssertTrue(catalog.contains(Measurement256(w0: UInt64(count), w1: 0, w2: 0, w3: 0)))
    XCTAssertFalse(catalog.contains(Measurement256(w0: 0, w1: 0, w2: 0, w3: 0)))

    let probes: [Measurement256] = (0..<20_000).map {
      let index = ($0 &* 397) % count
      return Measurement256(w0: UInt64(count - index), w1: UInt64(index), w2: 0, w3: 0)
    }
    let best = bestOf(3) {
      var hits = 0
      for probe in probes where catalog.contains(probe) { hits += 1 }
      XCTAssertEqual(hits, probes.count)
    }
    XCTAssertLessThan(best, 1_000_000_000, "attestation membership at 1M measurements")
  }

  func testCanonicalEntitlementQueryAtScale() {
    // One canonical array with 100,000 sorted distinct names.
    let count = 100_000
    var json = "["
    for i in 0..<count {
      if i != 0 { json += "," }
      json += "\"tessera.example.e\(String(format: "%08x", i))\""
    }
    json += "]"
    let bytes = Array(json.utf8)
    let capacity = CanonicalEntitlementIndex.nameStorageCapacity(
      forCanonicalByteCount: bytes.count)
    var storage = [Range<Int>](repeating: 0..<0, count: capacity)

    // Probe names are plain UTF-8, prebuilt outside the measured loop.
    let probes: [[UInt8]] = (0..<20_000).map {
      Array("tessera.example.e\(String(format: "%08x", ($0 &* 331) % count))".utf8)
    }
    let best: UInt64 = bytes.withUnsafeBytes { raw in
      storage.withUnsafeMutableBufferPointer { store in
        guard let index = CanonicalEntitlementIndex(canonicalJSON: raw, nameStorage: store)
        else {
          XCTFail("canonical index rejected valid input")
          return UInt64.max
        }
        return bestOf(3) {
          var hits = 0
          for probe in probes {
            probe.withUnsafeBufferPointer { name in
              if index.contains(utf8Name: name) { hits += 1 }
            }
          }
          XCTAssertEqual(hits, probes.count)
        }
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "entitlement query at 100k names")
  }
}
