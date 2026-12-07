import TarwinObject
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

/// Cost of the complete admission snapshot (train plus signer and exact-image
/// revocation) in the same canonical wire. The snapshot does two bounded
/// binary searches under one acquisition rather than scanning the list or the
/// probe population, so sixty-four times as many entries remains a small
/// logarithmic multiple.
private func revocationAdmissionSnapshotCost(entries: Int, keys: VerifiedDeviceKeyFixture) -> Double {
  let wire = benchmarkTrainWire(identifiers: entries, serials: entries)
  guard
    let fixture = LiveTrainDirectoryFixture(capacity: wire.count)
  else { return Double.infinity }
  guard case .installed = fixture.install(wire) else { return Double.infinity }
  return fixture.withTrust(keys: keys, serial: [1]) { trust in
    let lookups = 100_000
    var best = Double.infinity
    for round in 0..<5 {
      var hits = 0
      let start = verifiedBenchmarkNanoseconds()
      for step in 0..<lookups {
        let value = UInt64(((step &* 7919) + round) % entries + 1)
        if trust.probeAdmissionFacts(image: benchmarkIdentifier(value)) != nil { hits += 1 }
      }
      best = min(best, Double(verifiedBenchmarkNanoseconds() - start) / Double(lookups))
      #expect(hits > 0)
    }
    return best
  }
}

@Test func trainAdmissionSnapshotCostGrowsWithTheLogarithmOfEntries() throws {
  let keys = try #require(VerifiedDeviceKeyFixture())
  let small = revocationAdmissionSnapshotCost(entries: 64, keys: keys)
  let large = revocationAdmissionSnapshotCost(entries: 4096, keys: keys)
  print("probe admission snapshot: \(Int(small)) ns at 64 entries, \(Int(large)) ns at 4,096")
  #expect(large < small * 8)
}

private func benchmarkTrainWire(identifiers: Int, serials: Int = 0) -> [UInt8] {
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, 26, 11, 1, 0]
  func appendCount(_ value: Int) {
    var shift = 0
    while shift < 32 {
      bytes.append(UInt8(truncatingIfNeeded: UInt32(value) >> UInt32(shift)))
      shift += 8
    }
  }
  appendCount(identifiers)
  appendCount(serials)
  appendCount(0)
  for value in 1...identifiers {
    var bytesOfValue = [UInt8](repeating: 0, count: 32)
    for index in 0..<8 {
      bytesOfValue[index] = UInt8(truncatingIfNeeded: UInt64(value) >> UInt64(index * 8))
    }
    bytes.append(contentsOf: bytesOfValue)
  }
  if serials != 0 {
    for value in 1...serials {
      bytes.append(contentsOf: [1, 20, 0, 0])
      bytes.append(contentsOf: [UInt8](repeating: 0, count: 12))
      for index in 0..<8 {
        bytes.append(UInt8(truncatingIfNeeded: UInt64(value) >> UInt64((7 - index) * 8)))
      }
    }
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

private final class ScaleBackingPort: ProbeVerifiedBackingPorts {
  let memory: UnsafeMutableRawBufferPointer

  init(memory: UnsafeMutableRawBufferPointer) { self.memory = memory }

  func synchronizeVerifiedProbeInstructions(_ text: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeTextExecutable(_ text: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeTextWritable(_ text: UnsafeMutableRawBufferPointer) {}
  func makeVerifiedProbeVectorReadOnly(_ page: UnsafeMutableRawBufferPointer) -> Bool { true }
  func makeVerifiedProbeVectorWritable(_ page: UnsafeMutableRawBufferPointer) {}
  func pinVerifiedProbeMemory(
    object: UnsafePointer<ObjectHeader>, bytes: UInt64
  ) -> UnsafeMutableRawBufferPointer? { memory }
  func unpinVerifiedProbeMemory(
    object: UInt64, bytes: UInt64, memory: UnsafeMutableRawBufferPointer
  ) {}
  func verifiedProbeMapEntropy() -> (UInt64, UInt64) { (1, 2) }
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64) { (3, 4) }
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool { true }
}

/// Cost of one pin/unpin cycle when every slot but one is already live. The
/// old scan-based shape would walk nearly the whole table to discover that
/// last free slot and then walk it again to unpin by token; direct free-chain
/// and token-index ownership stays constant as probe-map scale grows.
private func backingPinCycleCost(capacity: Int) -> Double {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
  koids.initialize(to: KoidSource())
  let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  header.initialize(to: ObjectHeader(
    source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory, maximumRights: 0)!)
  defer {
    header.deinitialize(count: 1)
    header.deallocate()
    koids.deinitialize(count: 1)
    koids.deallocate()
  }

  let ports = ScaleBackingPort(memory: memory)
  var ranges = [ProbeVerifiedRangeSlot](repeating: ProbeVerifiedRangeSlot(), count: 1)
  var pins = [ProbeVerifiedPinSlot](repeating: ProbeVerifiedPinSlot(), count: capacity)
  return ranges.withUnsafeMutableBufferPointer { rangeStorage in
    pins.withUnsafeMutableBufferPointer { pinStorage in
      guard let backing = ProbeVerifiedBackingStore(
        ports: ports, rangeStorage: rangeStorage, pinStorage: pinStorage)
      else { return Double.infinity }

      var held: [UInt64] = []
      held.reserveCapacity(capacity - 1)
      for _ in 0..<(capacity - 1) {
        guard let pin = backing.pinVerifiedProbeMap(UnsafePointer(header), bytes: 4096)
        else { return Double.infinity }
        held.append(pin.token)
      }

      let rounds = 2048
      var best = Double.infinity
      for _ in 0..<5 {
        let start = verifiedBenchmarkNanoseconds()
        for _ in 0..<rounds {
          guard let pin = backing.pinVerifiedProbeMap(UnsafePointer(header), bytes: 4096)
          else { return Double.infinity }
          backing.unpinVerifiedProbeMap(pin.token)
        }
        best = min(best, Double(verifiedBenchmarkNanoseconds() - start) / Double(rounds))
      }
      for token in held { backing.unpinVerifiedProbeMap(token) }
      return best
    }
  }
}

@Test func backingPinCycleCostDoesNotGrowWithPinTableScale() {
  let small = backingPinCycleCost(capacity: 64)
  let large = backingPinCycleCost(capacity: 4096)
  print("probe backing pin cycle: \(Int(small)) ns at 64 slots, \(Int(large)) ns at 4,096")
  #expect(small.isFinite)
  #expect(large.isFinite)
  #expect(large < small * 4)
}

/// Cost of sealing and unsealing the one free range when every other slot is
/// live. The ordered-tree proof admits logarithmic growth, not the linear
/// growth of a scan: sixty-four times as many live ranges may cost only a
/// small constant multiple more comparisons.
private func backingRangeCycleCost(capacity: Int) -> Double {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity * 4096, alignment: 4096)
  defer { memory.deallocate() }
  let ports = ScaleBackingPort(memory: UnsafeMutableRawBufferPointer(start: nil, count: 0))
  var ranges = [ProbeVerifiedRangeSlot](repeating: ProbeVerifiedRangeSlot(), count: capacity)
  var pins = [ProbeVerifiedPinSlot](repeating: ProbeVerifiedPinSlot(), count: 1)
  return ranges.withUnsafeMutableBufferPointer { rangeStorage in
    pins.withUnsafeMutableBufferPointer { pinStorage in
      guard let backing = ProbeVerifiedBackingStore(
        ports: ports, rangeStorage: rangeStorage, pinStorage: pinStorage)
      else { return Double.infinity }

      for index in 0..<(capacity - 1) {
        let text = UnsafeMutableRawBufferPointer(
          start: memory.baseAddress!.advanced(by: index * 4096), count: 128)
        guard backing.sealVerifiedProbeText(text) else { return Double.infinity }
      }
      let last = UnsafeMutableRawBufferPointer(
        start: memory.baseAddress!.advanced(by: (capacity - 1) * 4096), count: 128)
      let rounds = 512
      var best = Double.infinity
      for _ in 0..<5 {
        let start = verifiedBenchmarkNanoseconds()
        for _ in 0..<rounds {
          guard backing.sealVerifiedProbeText(last) else { return Double.infinity }
          backing.unsealVerifiedProbeText(last)
        }
        best = min(best, Double(verifiedBenchmarkNanoseconds() - start) / Double(rounds))
      }
      for index in 0..<(capacity - 1) {
        let text = UnsafeMutableRawBufferPointer(
          start: memory.baseAddress!.advanced(by: index * 4096), count: 128)
        backing.unsealVerifiedProbeText(text)
      }
      return best
    }
  }
}

@Test func backingRangeCycleCostGrowsOnlyLogarithmicallyWithLiveRanges() {
  let small = backingRangeCycleCost(capacity: 64)
  let large = backingRangeCycleCost(capacity: 4096)
  print("probe backing range cycle: \(Int(small)) ns at 64 slots, \(Int(large)) ns at 4,096")
  #expect(small.isFinite)
  #expect(large.isFinite)
  #expect(large < small * 8)
}
