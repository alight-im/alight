import TarwinObserve
import TarwinProbe
import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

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

/// A platform whose probe does nothing, so the measurement is the site.
private struct QuietPlatform: KernelObserverPlatform {
  func monotonicNanos() -> UInt64 { 1 }
  func retiredInstructions() -> UInt64 { 0 }
  func enterProbe(image: UInt64, context: borrowing ProbeContext) -> UInt64 { 0 }
  func redirectEndpointLive(_ endpoint: UInt64) -> Bool { false }
}

private final class QuietKernel {
  let traceStorage: UnsafeMutableRawBufferPointer
  let hookStorage: UnsafeMutableRawBufferPointer
  let observer: KernelObserver<QuietPlatform>
  init?(cpus: UInt64, capacity: UInt64, points: UInt64) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: capacity),
      let hookBytes = KernelObserver<QuietPlatform>.hookStorageBytes(additionalPoints: points)
    else { return nil }
    traceStorage = .allocate(byteCount: Int(traceBytes), alignment: 4096)
    hookStorage = .allocate(
      byteCount: Int(hookBytes), alignment: MemoryLayout<ProbeHookPoint>.alignment)
    guard
      var observer = KernelObserver(
        platform: QuietPlatform(), cpus: cpus, ringCapacity: capacity,
        traceStorage: traceStorage, hookStorage: hookStorage)
    else {
      traceStorage.deallocate()
      hookStorage.deallocate()
      return nil
    }
    for _ in 0..<points { _ = observer.registerPoint(.tracepoint) }
    self.observer = observer
  }
  deinit {
    traceStorage.deallocate()
    hookStorage.deallocate()
  }
  var schedulerHook: UInt64 { observer.hooks.scheduler }
  func point(_ identifier: UInt64) -> UnsafePointer<ProbeHookPoint>? {
    observer.point(identifier)
  }
  func region(_ cpu: UInt64) -> UnsafeMutableRawBufferPointer? {
    observer.trace.ringRegion(cpu: cpu)
  }
}

// The cost a scheduler pays at a context switch for being observable: with
// nothing observing, with tracing on, and with a trivial probe attached too.
// None of them may depend on how many CPUs, ring slots or hook points the
// machine has.
@Test func observationSiteCostIsFlatInMachineSize() throws {
  func cost(
    cpus: UInt64, capacity: UInt64, points: UInt64
  ) throws -> (idle: Double, traced: Double, probed: Double) {
    let kernel = try #require(QuietKernel(cpus: cpus, capacity: capacity, points: points))
    var views = [KernelTraceRingView]()
    for cpu in 0..<cpus {
      let region = try #require(kernel.region(cpu))
      views.append(try #require(KernelTraceRingView(mapping: region)))
    }
    var cpu: UInt64 = 0
    var instant: UInt64 = 0
    // Closures passed directly, so the optimizer sees the site as a kernel
    // path would hold it: inlined into its caller.
    let idle = bestNanosecondsEach(batch: 20_000) {
      // Stride over the CPUs (a power of two) so the large case is not one
      // hot ring.
      cpu = (cpu &* 5 &+ 1) & (cpus - 1)
      instant += 1
      kernel.observer.contextSwitch(cpu: cpu, previous: instant, next: instant + 1, at: instant)
    }
    let site = {
      cpu = (cpu &* 5 &+ 1) & (cpus - 1)
      instant += 1
      kernel.observer.contextSwitch(cpu: cpu, previous: instant, next: instant + 1, at: instant)
      // The trace service keeps up.
      views[Int(cpu)].releaseTail(views[Int(cpu)].head())
    }

    var published: UInt64 = 0
    for view in views { published += view.head() }
    #expect(published == 0)
    _ = kernel.observer.trace.gate.set(.contextSwitch, enabled: true)
    let traced = bestNanosecondsEach(batch: 20_000, site)
    for view in views { published += view.head() }
    #expect(published == 160_000)
    let scheduler = try #require(kernel.point(kernel.schedulerHook))
    let armed = scheduler.pointee.claim(image: 9) && scheduler.pointee.arm(image: 9, worstCaseCost: 4)
    #expect(armed)
    let probed = bestNanosecondsEach(batch: 20_000, site)
    let failures = scheduler.pointee.failureCount
    #expect(failures == 0)
    return (idle, traced, probed)
  }
  let small = try cost(cpus: 1, capacity: 64, points: 0)
  let large = try cost(cpus: 256, capacity: 65_536, points: 65_536)
  #if DEBUG
    let idleBudget = 400.0
  #else
    let idleBudget = 15.0
  #endif
  #expect(small.idle <= idleBudget, "unobserved site: \(small.idle) ns")
  #expect(large.idle <= idleBudget, "unobserved site, large machine: \(large.idle) ns")
  // 256 times the rings, 1,024 times the slots, 65,536 more hook points:
  // cache misses are allowed, a scan is not.
  #expect(
    large.traced <= small.traced * 8 + 400,
    "traced: \(small.traced) ns small, \(large.traced) ns large")
  #expect(
    large.probed <= small.probed * 8 + 400,
    "traced and probed: \(small.probed) ns small, \(large.probed) ns large")
}
