import TarwinSched

/// Measure capacity-weighted utilization of one frequency cluster. `cpus` is
/// the same machine-ordered reference array the caller used to compose the
/// SMP coordinator; `clusterHeads` and `nextCPU` are the membership chains a
/// successful `buildPerformanceStateCoordination` left in its caller-pinned
/// chain storage. The chain confines the pass to the cluster's own CPUs: its
/// cost never depends on unrelated CPUs elsewhere in the machine.
///
/// Every CPU contributes `busy * capacity` to the numerator and
/// `elapsed * capacity` to the denominator, weighted by that CPU's
/// machine-reference capacity. This is the exact aggregate fraction of the
/// cluster's machine-reference work capacity consumed. Equal-time weighting
/// is correct only for a homogeneous cluster; on a heterogeneous frequency
/// domain it overstates work on small CPUs and understates work on big ones.
/// All arithmetic is exact, in tarwin-sched's 192-bit wide division: no
/// service is rounded away before the single final floor to ppb.
///
/// `samples` is indexed exactly like `cpus`; a nil entry starts at that
/// queue's zero-execution initialization sample. Every window and the chain
/// itself are validated before the first caller sample is replaced. As in
/// tarwin-sched's own measurement, the second same-instant sample read cannot
/// differ under the composition lock; it exists only to commit the validated
/// window without variable-length temporary storage.
// Invariant: CPU indexes are accepted only from the validated membership
// chain and checked against `cpus`, `samples` and `nextCPU` before use. The
// walk is bounded by the CPU count, so no repeated or cyclic member can make
// it unbounded. Output sample writes are only to validated CPU positions.
@_semantics("tarwin.context.any")
public func measureCapacityWeightedClusterUtilizationPpb<Machine: SchedulerMachine & ~Copyable>(
  cpus: UnsafeBufferPointer<SchedulerCPUReference<Machine>>, cluster: UInt32, now: UInt64,
  samples: UnsafeMutableBufferPointer<SchedulerCPUUtilizationSample?>,
  clusterHeads: UnsafeBufferPointer<UInt16>, nextCPU: UnsafeBufferPointer<UInt16>
) -> UInt32? {
  let cpuCount = cpus.count
  guard cpuCount != 0, cpuCount <= Int(UInt16.max), samples.count == cpuCount,
    nextCPU.count >= cpuCount, cluster < UInt32(clusterHeads.count)
  else { return nil }
  let head = unsafe clusterHeads[Int(cluster)]
  guard head != UInt16.max else { return nil }

  var numerator = Wide192()
  var denominator = Wide192()
  var memberCount = 0
  var member = Int(head)
  while member != Int(UInt16.max) {
    // A repeat is impossible before the chain has taken more distinct steps
    // than the machine has CPUs. This count bound therefore rejects every
    // cycle without a machine-sized bitset on the kernel stack.
    guard memberCount < cpuCount, member >= 0, member < cpuCount else { return nil }
    let cpu = unsafe cpus[member]
    guard cpu.cluster == cluster, cpu.capacity != 0 else { return nil }
    guard let current = unsafe cpu.heart.pointee.utilizationSample(now: now) else { return nil }
    let earlier = unsafe samples[member] ?? cpu.heart.pointee.initialUtilizationSample()
    guard let window = current.windowSince(earlier), window.busyNS <= window.elapsedNS,
      numerator.addProduct(value: window.busyNS, factor: cpu.capacity),
      denominator.addProduct(value: window.elapsedNS, factor: cpu.capacity)
    else { return nil }
    memberCount += 1
    let next = unsafe nextCPU[member]
    member = next == UInt16.max ? Int(UInt16.max) : Int(next)
  }
  guard memberCount != 0,
    let ppb = weightedUtilizationPpbWide192(numerator: numerator, denominator: denominator)
  else { return nil }

  member = Int(head)
  for _ in 0..<memberCount {
    guard member >= 0, member < cpuCount,
      let current = unsafe cpus[member].heart.pointee.utilizationSample(now: now)
    else { return nil }
    unsafe samples[member] = current
    let next = unsafe nextCPU[member]
    member = next == UInt16.max ? Int(UInt16.max) : Int(next)
  }
  return ppb
}
