import Synchronization
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinProbe

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Best-of-several thread-CPU time per call, so a preempted batch on a shared
/// machine does not decide the result.
private func bestNanosecondsEach(batch: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<8 {
    let start = cpuNanoseconds()
    for _ in 0..<batch { body() }
    best = min(best, cpuNanoseconds() - start)
  }
  return Double(best) / Double(batch)
}

// Host regression measurement of the hook site's share of §27.4's 50 ns
// trivial-probe budget: an unarmed site, and an armed site whose probe does
// nothing. The reference-device figure is the conformance result.
@Test func hookSiteCostStaysInsideTheTrivialProbeBudget() {
  let point = ProbeHookPoint(identifier: 1, hook: .scheduler)!
  var entered: UInt64 = 0
  var instructions: UInt64 = 0
  func site() {
    point.observe(
      cpu: 1,
      context: { .scheduler(.contextSwitch, thread: 7, cpu: 1, sourceCPU: 1, targetCPU: 1) },
      meter: {
        instructions += 1
        return instructions
      },
      enter: { _, _ in
        entered += 1
        return 0
      })
  }
  var publishedObserved: UInt64 = 0
  let publicationWord = Atomic<UInt64>(0)
  let publicationLoad = bestNanosecondsEach(batch: 20_000) {
    if publicationWord.load(ordering: .relaxed) != 0 { publishedObserved += 1 }
  }
  let unarmed = bestNanosecondsEach(batch: 20_000, site)
  #expect(entered == 0 && publishedObserved == 0)
  let published = point.claim(image: 3) && point.arm(image: 3, worstCaseCost: 4)
  let armed = bestNanosecondsEach(batch: 20_000, site)
  let failures = point.failureCount
  #expect(published && entered == 160_000 && failures == 0)
  #if DEBUG
    // Unoptimized builds do not inline the site's closures or the atomics.
    let armedBudget = 600.0
  #else
    let armedBudget = 50.0
  #endif
  // The host is not the reference device and shared-machine cache pressure is
  // outside the implementation's control. The regression evidence is therefore
  // comparative: an unarmed site must remain a small constant multiple of one
  // identical relaxed publication-word load, not acquire hook-directory,
  // attachment or context work. The absolute reference-device budget remains
  // conformance evidence.
  #expect(
    unarmed <= publicationLoad * 6 + 20,
    "unarmed hook site: \(unarmed) ns, publication load: \(publicationLoad) ns")
  #expect(armed <= armedBudget, "armed trivial probe: \(armed) ns")
}

// Attach resolves a hook identifier in the directory; that must not get
// slower as the kernel grows more hook points.
@Test func hookDirectoryLookupCostDoesNotGrowWithTheNumberOfPoints() {
  func lookupCost(points: UInt64) -> Double {
    let bytes = Int(ProbeHookDirectory.storageBytes(capacity: points)!)
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: bytes, alignment: MemoryLayout<ProbeHookPoint>.alignment)
    defer { storage.deallocate() }
    var directory = ProbeHookDirectory(storage: storage)!
    for _ in 0..<points { _ = directory.register(.tracepoint) }
    var next: UInt64 = 1
    var found: UInt64 = 0
    let each = bestNanosecondsEach(batch: 20_000) {
      // Stride through the whole table so the large case is not one hot line.
      next = (next &* 2_654_435_761) % points + 1
      if directory.hook(next) == .tracepoint { found += 1 }
    }
    #expect(found == 160_000)
    return each
  }
  let small = lookupCost(points: 64)
  let large = lookupCost(points: 65_536)
  // 1,024 times the points; allow cache misses over a 37 MiB table, not a scan.
  #expect(large <= small * 8 + 400, "64 points: \(small) ns, 65,536 points: \(large) ns")
}

// Canonical adoption is the boot witness that the first six hook identifiers
// have the required meaning. It compares fixed prefix facts and must never
// scan the rest of a kernel's hook-point capacity.
@Test func canonicalHookAdoptionCostDoesNotGrowWithDirectoryCapacity() {
  func adoptionCost(capacity: UInt64) -> Double {
    let bytes = Int(ProbeHookDirectory.storageBytes(capacity: capacity)!)
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: bytes, alignment: MemoryLayout<ProbeHookPoint>.alignment)
    defer { storage.deallocate() }
    var directory = ProbeHookDirectory(storage: storage)!
    guard let canonical = ProbeCanonicalHookSet.register(into: &directory) else {
      Issue.record("canonical registration refused")
      return .infinity
    }
    while directory.count < capacity { _ = directory.register(.tracepoint) }
    var adopted = 0
    let each = bestNanosecondsEach(batch: 20_000) {
      if ProbeCanonicalHookSet.adopt(from: directory) == canonical { adopted += 1 }
    }
    #expect(adopted == 160_000)
    return each
  }
  let small = adoptionCost(capacity: ProbeCanonicalHookSet.count)
  let large = adoptionCost(capacity: 65_536)
  #expect(large <= small * 4 + 200, "six points: \(small) ns, 65,536 points: \(large) ns")
}
