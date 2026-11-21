import Testing

@testable import TarwinProbe

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func hashBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

// A splitmix64-style finalizer so keys are uniform over the table rather than
// clustered by the benchmark's own key sequence.
private func mixedHash(_ key: UInt64) -> UInt64 {
  var z = key &+ 0x9e37_79b9_7f4a_7c15
  z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
  z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
  return z ^ (z >> 31)
}

/// Measure lookup cost per operation on a table pre-filled to one half of the
/// given capacity, alternating hit and miss keys so the fill never moves.
private func lookupCostPerOperation(capacity: UInt64, iterations: Int) -> Double? {
  let bytes = Int(capacity) * Int(ProbeHashMap.entryBytes)
  let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 8)
  defer { backing.deallocate() }
  guard var map = ProbeHashMap(capacity: capacity, byteQuota: UInt64(bytes), slots: backing)
  else { return nil }

  // Fill to one half with uniformly distributed distinct keys.
  var keys: [UInt64] = []
  var key: UInt64 = 1
  while keys.count < Int(capacity / 2) {
    let hash = mixedHash(key)
    let reply = map.operate(hook: .tracepoint, key: key, value: key, hash: hash, operation: .insert)
    if reply.status == .inserted { keys.append(key) }
    key += 1
  }
  guard !keys.isEmpty else { return nil }

  var sink: UInt64 = 0
  let start = hashBenchmarkNanoseconds()
  for iteration in 0..<iterations {
    // Even iterations hit a present key, odd iterations miss. Key selection is
    // outside the measured helper call: the table sees the same distribution
    // at any capacity.
    let hit = (iteration & 1) == 0
    let probeKey = hit ? keys[iteration % keys.count] : UInt64(iteration) &+ 0x1000_0000
    let reply = map.operate(
      hook: .tracepoint, key: probeKey, value: 0, hash: mixedHash(probeKey), operation: .lookup)
    sink &+= reply.value
  }
  let elapsed = hashBenchmarkNanoseconds() - start
  if sink == UInt64.max { return nil }
  return Double(elapsed) / Double(iterations)
}

/// Scale benchmark for the §27.2 hash-table helper. Probe maps reach 2^24
/// entries, but every helper call is bounded to a fixed 64-slot collision
/// window: lookup cost at one half fill must be independent of the map's
/// capacity rather than growing with the number of entries the table holds.
@Test func hashMapLookupCostDoesNotGrowWithCapacity() {
  let iterations = 60_000
  guard let small = lookupCostPerOperation(capacity: 4_096, iterations: iterations),
    let large = lookupCostPerOperation(capacity: 262_144, iterations: iterations)
  else {
    Issue.record("hash map setup")
    return
  }
  print("probe hash lookup: \(small) ns/op at capacity 4096, \(large) ns/op at capacity 262144")
  // Same load factor, same key distribution: a scan or chain whose cost
  // depends on the table's size would diverge far beyond this noise allowance
  // on a shared machine.
  #expect(large <= small * 5)
  #expect(large < 20_000)
}
