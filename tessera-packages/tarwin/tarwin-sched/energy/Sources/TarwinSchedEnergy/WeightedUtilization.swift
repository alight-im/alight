import TarwinSched

/// A 192-bit unsigned integer in 64-bit limbs. Capacity-weighted utilization
/// multiplies full-resolution nanosecond windows by parts-per-billion CPU
/// capacities and then by the ppb scale; 128 bits are not enough for the
/// exact worst case on a maximum-size machine. Freestanding kernel images
/// have no widening division runtime, so the final ratio is reconstructed in
/// thirty bounded multiply-and-compare steps.
private struct Wide192: Equatable {
  var high = UInt64(0)
  var middle = UInt64(0)
  var low = UInt64(0)

  @_semantics("tarwin.context.any")
  init() {}

  @_semantics("tarwin.context.any")
  var isZero: Bool { high == 0 && middle == 0 && low == 0 }
}

@_semantics("tarwin.context.any")
private func compareWide192(_ left: Wide192, _ right: Wide192) -> Int {
  if left.high != right.high { return left.high < right.high ? -1 : 1 }
  if left.middle != right.middle { return left.middle < right.middle ? -1 : 1 }
  if left.low != right.low { return left.low < right.low ? -1 : 1 }
  return 0
}

/// Sum two limbs and a carry bit. When the first addition overflows, its
/// modulo sum is at most `UInt64.max - 1`, so adding the one carry bit cannot
/// produce a second carry. The returned carry is therefore exactly zero or
/// one even though it is represented as a UInt64 limb.
@inline(__always)
@_semantics("tarwin.context.any")
private func sumWide192Limb(_ a: UInt64, _ b: UInt64, _ carry: UInt64) -> (
  sum: UInt64, carry: UInt64
) {
  let (partial, firstCarry) = a.addingReportingOverflow(b)
  let (sum, secondCarry) = partial.addingReportingOverflow(carry)
  return (sum, (firstCarry ? 1 : 0) + (secondCarry ? 1 : 0))
}

extension Wide192 {
  /// Add `value * factor`. The product is at most 96 bits for a ppb factor;
  /// machine-size accumulation remains far below 192 bits, but overflow is
  /// still reported rather than truncated because the inputs are external
  /// accounting evidence.
  @inline(__always)
  @discardableResult
  @_semantics("tarwin.context.any")
  mutating func addProduct(value: UInt64, factor: UInt32) -> Bool {
    let product = value.multipliedFullWidth(by: UInt64(factor))
    let lowSum = sumWide192Limb(low, product.low, 0)
    low = lowSum.sum
    let middleSum = sumWide192Limb(middle, product.high, lowSum.carry)
    middle = middleSum.sum
    let highSum = sumWide192Limb(high, 0, middleSum.carry)
    high = highSum.sum
    return highSum.carry == 0
  }

  /// Multiply by a ppb-scale factor, reporting overflow beyond 192 bits.
  /// Splitting at the 64-bit limbs is the exact base-2^64 recurrence:
  /// limb zero of the result is the low product's low half, limb one is the
  /// low product's high half plus the middle product's low half, and so on.
  @inline(__always)
  @_semantics("tarwin.context.any")
  func multiplied(by factor: UInt32) -> (value: Wide192, overflow: Bool) {
    let factor64 = UInt64(factor)
    let lowProduct = low.multipliedFullWidth(by: factor64)
    let middleProduct = middle.multipliedFullWidth(by: factor64)
    let highProduct = high.multipliedFullWidth(by: factor64)
    var result = Wide192()
    result.low = lowProduct.low
    let middleSum = sumWide192Limb(middleProduct.low, lowProduct.high, 0)
    result.middle = middleSum.sum
    let highSum = sumWide192Limb(highProduct.low, middleProduct.high, middleSum.carry)
    result.high = highSum.sum
    return (result, highProduct.high != 0 || highSum.carry != 0)
  }
}

/// Exact floor of `(numerator / denominator) * 1e9` for a fraction at most
/// one. The quotient is known to fit in thirty bits, so the binary search is
/// constant-work and uses only native-width multiplication limbs.
@_semantics("tarwin.context.any")
private func weightedUtilizationPpb(numerator: Wide192, denominator: Wide192) -> UInt32? {
  guard !denominator.isZero, compareWide192(numerator, denominator) <= 0 else { return nil }
  let scaled = numerator.multiplied(by: 1_000_000_000)
  guard !scaled.overflow else { return nil }
  var low = UInt32(0)
  var high = UInt32(1_000_000_000)
  while low < high {
    let middle = low + (high - low + 1) / 2
    let product = denominator.multiplied(by: middle)
    // Overflow means this product is certainly above the scaled numerator:
    // the fraction is no greater than one and the scaled numerator already
    // fit the same 192-bit representation.
    if !product.overflow, compareWide192(product.value, scaled.value) <= 0 {
      low = middle
    } else {
      high = middle - 1
    }
  }
  return low
}

/// Measure capacity-weighted utilization of one frequency cluster. `cpus` is
/// the same machine-ordered reference array the caller used to compose the
/// SMP coordinator; `clusterHeads` and `nextCPU` are the membership chains a
/// successful `buildPerformanceStateCoordination` left in its caller-pinned
/// chain storage. The chain confines the pass to the cluster's own CPUs: its
/// cost never depends on unrelated CPUs elsewhere in the machine.
///
/// Every CPU contributes `busy * maximumMachineCapacity` to the numerator
/// and `elapsed * maximumMachineCapacity` to the denominator. This is the
/// exact aggregate fraction of the cluster's maximum machine-reference work
/// capacity consumed. Equal-time weighting is correct only for a homogeneous
/// cluster; on a heterogeneous frequency domain it overstates work on small
/// CPUs and understates work on big ones. All arithmetic is exact: no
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
    let ppb = weightedUtilizationPpb(numerator: numerator, denominator: denominator)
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
