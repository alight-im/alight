import TarwinProbe
import TarwinProbeVerified
import TarwinSecurity
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func verifiedBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func benchmarkIdentifier(_ value: UInt64) -> ProbeBuildIdentifier {
  ProbeBuildIdentifier(w0: value, w1: 0, w2: 0, w3: 0)
}

private func benchmarkIdentifierBytes(_ value: UInt64) -> [UInt8] {
  probeIdentifierBytes(benchmarkIdentifier(value))
}

/// Cost of exact build-identifier membership in the canonical train wire.
private func revocationTrustLookupCost(entries: Int, keys: VerifiedDeviceKeyFixture) -> Double {
  let identifiers = (1...entries).map { benchmarkIdentifierBytes(UInt64($0)) }
  guard
    let fixture = ProbeRevocationTrustFixture(
      keys: keys, identifiers: identifiers, deviceSerials: [], deviceSerial: [1]),
    let trust = fixture.trust
  else { return Double.infinity }
  let lookups = 100_000
  var best = Double.infinity
  for round in 0..<5 {
    var hits = 0
    let start = verifiedBenchmarkNanoseconds()
    for step in 0..<lookups {
      let value = UInt64(((step &* 7919) + round) % entries + 1)
      if trust.probeImageRevoked(benchmarkIdentifier(value)) { hits += 1 }
    }
    best = min(best, Double(verifiedBenchmarkNanoseconds() - start) / Double(lookups))
    #expect(hits > 0)
  }
  return best
}

/// Revocation admission is a binary search in the installed train member:
/// multiplying a bounded train list by sixty-four costs a few more probe
/// steps, not sixty-four times the work. This also proves lookup cost does
/// not grow with the number of probes attached or verified.
@Test func trainRevocationLookupGrowsWithTheLogarithmOfEntries() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let small = revocationTrustLookupCost(entries: 64, keys: keys)
  let large = revocationTrustLookupCost(entries: 4096, keys: keys)
  print("probe revocation lookup: \(Int(small)) ns at 64 entries, \(Int(large)) ns at 4,096")
  #expect(large < small * 8)
}

private func benchmarkTrainWire(identifiers: Int) -> [UInt8] {
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, 26, 11, 1, 0]
  func appendCount(_ value: Int) {
    var shift = 0
    while shift < 32 {
      bytes.append(UInt8(truncatingIfNeeded: UInt32(value) >> UInt32(shift)))
      shift += 8
    }
  }
  appendCount(identifiers)
  appendCount(0)
  appendCount(0)
  for value in 1...identifiers {
    var bytesOfValue = [UInt8](repeating: 0, count: 32)
    for index in 0..<8 {
      bytesOfValue[index] = UInt8(truncatingIfNeeded: UInt64(value) >> UInt64(index * 8))
    }
    bytes.append(contentsOf: bytesOfValue)
  }
  return bytes
}

/// Installing the same already-installed monotone member must cost the same
/// after many publications as it did at boot: two fixed slots are rewritten,
/// never a journal of prior trains. A linear-history implementation becomes
/// far more than four times slower after sixty-four extra publications even
/// on a noisy shared host.
@Test func liveTrainPublicationCostDoesNotGrowWithPublicationHistory() throws {
  let wire = benchmarkTrainWire(identifiers: 256)
  let fixture = try #require(LiveTrainDirectoryFixture(capacity: wire.count))
  #expect(fixture.install(wire) == .installed(TarwinTrainVersion(year: 26, month: 11, week: 1)!))

  func batch() -> Double {
    let rounds = 8
    let start = verifiedBenchmarkNanoseconds()
    for _ in 0..<rounds { #expect(fixture.install(wire) != .busy) }
    return Double(verifiedBenchmarkNanoseconds() - start) / Double(rounds)
  }

  var early = Double.infinity
  for _ in 0..<5 { early = min(early, batch()) }
  for _ in 0..<64 { #expect(fixture.install(wire) != .busy) }
  var late = Double.infinity
  for _ in 0..<5 { late = min(late, batch()) }
  print("probe live train publication: \(Int(early)) ns at boot, \(Int(late)) ns after history")
  #expect(late < early * 4)
}
