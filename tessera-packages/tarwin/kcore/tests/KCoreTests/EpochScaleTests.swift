import Foundation
import KCore
import Testing

private func withContiguousEpochDomain<R>(
  _ cpuCount: Int,
  _ body: (borrowing KernelEpochDomain) -> R
) -> R? {
  guard cpuCount > 0 else { return nil }
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { storage.deallocate() }
  guard let slots = KernelEpochDomain.initializeSlots(storage, cpuCount: cpuCount)
  else { return nil }
  defer { KernelEpochDomain.deinitializeSlots(slots) }
  guard let domain = KernelEpochDomain(slots: slots, cpuCount: cpuCount) else { return nil }
  return body(domain)
}

private func withParticipatingEpochDomain<R>(
  _ cpuCount: Int,
  publish publishedCPUs: [Int],
  _ body: (borrowing KernelEpochDomain) -> R
) -> R? {
  guard cpuCount > 0 else { return nil }
  let slotStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: cpuCount * MemoryLayout<UInt64>.stride,
    alignment: MemoryLayout<UInt64>.alignment)
  defer { slotStorage.deallocate() }
  guard let slots = KernelEpochDomain.initializeSlots(slotStorage, cpuCount: cpuCount)
  else { return nil }
  defer { KernelEpochDomain.deinitializeSlots(slots) }

  let participationBytes = KernelEpochDomain.participationWordCount(cpuCount: cpuCount)
    * MemoryLayout<UInt64>.stride
  guard participationBytes != 0 else { return nil }
  let participationStorage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: participationBytes, alignment: MemoryLayout<UInt64>.alignment)
  defer { participationStorage.deallocate() }
  guard
    let participation = KernelEpochDomain.initializeParticipationWords(
      participationStorage, cpuCount: cpuCount)
  else { return nil }
  defer { KernelEpochDomain.deinitializeParticipationWords(participation) }

  guard
    let domain = KernelEpochDomain(
      slots: slots, participationWords: participation, cpuCount: cpuCount)
  else { return nil }
  for cpu in publishedCPUs {
    guard domain.publishCPU(cpu) == .published else { return nil }
  }
  return body(domain)
}

/// Benchmark: epoch enrollment is a constant-time per-CPU protocol. Enter and
/// exit touch only the CPU's own slot and the global epoch word, so the cost
/// of a round trip must not follow the number of slots the domain was formed
/// with. If enrollment scanned or swept other slots, the wide case would cost
/// far more per round trip than the narrow one.
@Test func epochEnrollmentCostDoesNotFollowSlotCount() {
  let clock = ContinuousClock()
  let probes = 4_000
  func measure(cpuCount: Int) -> Duration {
    let measured = withContiguousEpochDomain(cpuCount) { domain -> Duration in
      var best: Duration?
      for _ in 0..<5 {
        var roundTrips = 0
        let elapsed = clock.measure {
          for _ in 0..<probes {
            if let epoch = domain.enter(cpu: 0) {
              if domain.exit(cpu: 0, epoch: epoch) { roundTrips += 1 }
            }
          }
        }
        if roundTrips != probes {
          Issue.record("enrollment benchmark dropped a round trip")
        }
        best = best.map { min($0, elapsed) } ?? elapsed
      }
      return best ?? .zero
    }
    guard let elapsed = measured else {
      Issue.record("enrollment benchmark domain was refused")
      return .zero
    }
    return elapsed
  }

  // Interleave the shapes so host processor pressure is not attributed to
  // only the wide measurement.
  var bestNarrow: Duration?
  var bestWide: Duration?
  for _ in 0..<5 {
    let narrow = measure(cpuCount: 8)
    let wide = measure(cpuCount: 4_096)
    bestNarrow = bestNarrow.map { min($0, narrow) } ?? narrow
    bestWide = bestWide.map { min($0, wide) } ?? wide
  }
  let narrow = bestNarrow ?? .zero
  let wide = bestWide ?? .zero
  print(
    "epoch enrollment: \(probes) round trips in \(narrow) at 8 slots, \(wide) at 4096 slots")
  #expect(wide < narrow * 4 + .milliseconds(2))
}

/// Benchmark: a participating domain's reclamation scan reads one bitmap word
/// pair per sixty-four configured CPUs and then only the slots of CPUs that
/// can have protected access. Never-published or offline CPUs cost no per-slot
/// read, so with sparse online membership a maximum-width machine scans far
/// below the contiguous boot-shape walk of every slot. If the scan degenerated
/// to visiting every configured slot, the sparse participating case would cost
/// what the contiguous walk costs.
@Test func epochParticipatingScanCostFollowsMembershipNotMachineWidth() {
  let clock = ContinuousClock()
  let probes = 400
  let width = 4_096

  // Both scans run over a domain whose global epoch has advanced past the
  // retirement stamp with no readers, so every measurement is a complete scan
  // rather than an early exit on a blocking reader.
  func contiguousScan() -> Duration {
    let measured = withContiguousEpochDomain(width) { domain -> Duration in
      guard domain.advanceEpoch() else { return .zero }
      var best: Duration?
      for _ in 0..<5 {
        var exact = true
        let elapsed = clock.measure {
          for _ in 0..<probes {
            exact = domain.canReclaim(retiredAt: 0) && exact
          }
        }
        if !exact { Issue.record("contiguous scan benchmark lost a reader-free scan") }
        best = best.map { min($0, elapsed) } ?? elapsed
      }
      return best ?? .zero
    }
    guard let elapsed = measured else {
      Issue.record("contiguous scan benchmark domain was refused")
      return .zero
    }
    return elapsed
  }

  func participatingScan(publishedCPUs: [Int]) -> Duration {
    let measured = withParticipatingEpochDomain(width, publish: publishedCPUs) { domain -> Duration in
      guard domain.advanceEpoch() else { return .zero }
      var best: Duration?
      for _ in 0..<5 {
        var exact = true
        let elapsed = clock.measure {
          for _ in 0..<probes {
            exact = domain.canReclaim(retiredAt: 0) && exact
          }
        }
        if !exact { Issue.record("participating scan benchmark lost a reader-free scan") }
        best = best.map { min($0, elapsed) } ?? elapsed
      }
      return best ?? .zero
    }
    guard let elapsed = measured else {
      Issue.record("participating scan benchmark domain was refused")
      return .zero
    }
    return elapsed
  }

  var bestContiguous: Duration?
  var bestSparse: Duration?
  var bestDense: Duration?
  for _ in 0..<5 {
    let contiguous = contiguousScan()
    let sparse = participatingScan(publishedCPUs: [0, 2_000])
    let dense = participatingScan(publishedCPUs: Array(0..<width))
    bestContiguous = bestContiguous.map { min($0, contiguous) } ?? contiguous
    bestSparse = bestSparse.map { min($0, sparse) } ?? sparse
    bestDense = bestDense.map { min($0, dense) } ?? dense
  }
  let contiguous = bestContiguous ?? .zero
  let sparse = bestSparse ?? .zero
  let dense = bestDense ?? .zero
  print(
    "epoch scan at 4096 CPUs: \(probes) scans in \(sparse) sparse, \(dense) dense, \(contiguous) contiguous")
  // The sparse participating scan must beat the per-slot contiguous walk by a
  // wide margin, and the dense participating scan, which honestly visits every
  // member's slot, must cost more than the sparse one. Margins are
  // conservative because both sides are best-of measurements.
  #expect(sparse * 4 < contiguous)
  #expect(sparse * 2 < dense)
}

/// Benchmark: a participating scan whose membership is fixed does not become a
/// per-slot walk as configured width grows. Scan cost follows the bitmap word
/// count — sixty-four times fewer words than slots at maximum width — plus the
/// slots of CPUs that can have protected access, so widening the machine at
/// fixed sparse membership costs the additional bitmap word pairs and nothing
/// per configured slot.
@Test func epochParticipatingScanCostTracksBitmapWordsNotSlots() {
  let clock = ContinuousClock()
  let probes = 400
  func measure(cpuCount: Int) -> Duration {
    let measured = withParticipatingEpochDomain(cpuCount, publish: [0, cpuCount / 2]) {
      domain -> Duration in
      guard domain.advanceEpoch() else { return .zero }
      var best: Duration?
      for _ in 0..<5 {
        var exact = true
        let elapsed = clock.measure {
          for _ in 0..<probes {
            exact = domain.canReclaim(retiredAt: 0) && exact
          }
        }
        if !exact { Issue.record("bitmap-width scan benchmark lost a scan") }
        best = best.map { min($0, elapsed) } ?? elapsed
      }
      return best ?? .zero
    }
    guard let elapsed = measured else {
      Issue.record("bitmap-width scan benchmark domain was refused")
      return .zero
    }
    return elapsed
  }

  var bestNarrow: Duration?
  var bestWide: Duration?
  for _ in 0..<5 {
    let narrow = measure(cpuCount: 64)
    let wide = measure(cpuCount: 4_096)
    bestNarrow = bestNarrow.map { min($0, narrow) } ?? narrow
    bestWide = bestWide.map { min($0, wide) } ?? wide
  }
  let narrow = bestNarrow ?? .zero
  let wide = bestWide ?? .zero
  print(
    "epoch participating scan: \(probes) scans in \(narrow) at 64 CPUs, \(wide) at 4096 CPUs")
  // The wide machine carries sixty-four times the bitmap words, so some growth
  // is the design's honest word-scan cost; a per-slot walk would cost sixty-
  // four times the per-slot reads instead, which this bound refuses.
  #expect(wide < narrow * 16 + .milliseconds(2))
}

/// Benchmark: lock-order validation is a bounded debug mechanism. The
/// reachability walk expands each reached class from four matrix words once,
/// so acquisition cost in a saturated acyclic graph is a fixed walk rather
/// than a scan of every recorded edge. If validation followed the edge count,
/// the dense case — thirty-two thousand recorded edges — would cost far more
/// per acquisition than the empty graph at the same nesting depth.
@Test func lockOrderValidationCostIsBoundedInDenseGraph() {
  let clock = ContinuousClock()
  let probes = 100
  let classCount = 256

  // Saturate one domain with the densest acyclic graph: an edge from every
  // class to every later class, recorded through real validated acquisitions
  // in index order so no edge ever completes a cycle.
  func saturate(_ domain: inout KernelLockOrderDomain) {
    for outer in 0..<(classCount - 1) {
      var context = KernelLockOrderContext()
      let outerID = UInt64(outer + 1)
      if domain.acquire(outerID, context: &context) != nil {
        Issue.record("saturation outer acquisition was refused")
        return
      }
      for inner in (outer + 1)..<classCount {
        let innerID = UInt64(inner + 1)
        if domain.acquire(innerID, context: &context) != nil {
          Issue.record("saturation inner acquisition was refused")
          return
        }
        _ = domain.release(innerID, context: &context)
      }
      _ = domain.release(outerID, context: &context)
    }
  }

  // One depth-four nested acquisition round trip over classes that are already
  // interned, so the measurement is validation and edge recording rather than
  // table growth.
  func measure(dense: Bool) -> Duration {
    var domain = KernelLockOrderDomain()
    for index in 0..<classCount {
      if domain.registerClass(UInt64(index + 1)) == nil {
        Issue.record("class registration was refused")
        return .zero
      }
    }
    if dense { saturate(&domain) }
    var best: Duration?
    for _ in 0..<5 {
      var exact = true
      let elapsed = clock.measure {
        for _ in 0..<probes {
          var context = KernelLockOrderContext()
          var acquired = true
          for depth in 0..<4 {
            if domain.acquire(UInt64(depth * 64 + 1), context: &context) != nil {
              acquired = false
            }
          }
          for depth in (0..<4).reversed() {
            if domain.release(UInt64(depth * 64 + 1), context: &context) != nil {
              acquired = false
            }
          }
          exact = acquired && exact
        }
      }
      if !exact { Issue.record("validation benchmark dropped an acquisition") }
      best = best.map { min($0, elapsed) } ?? elapsed
    }
    return best ?? .zero
  }

  var bestSparse: Duration?
  var bestDense: Duration?
  for _ in 0..<5 {
    let sparse = measure(dense: false)
    let dense = measure(dense: true)
    bestSparse = bestSparse.map { min($0, sparse) } ?? sparse
    bestDense = bestDense.map { min($0, dense) } ?? dense
  }
  let sparse = bestSparse ?? .zero
  let dense = bestDense ?? .zero
  print(
    "lock-order validation: \(probes) depth-four round trips in \(sparse) sparse, \(dense) dense")
  // The dense walk honestly expands every reached class once, so it is real
  // work beside the empty graph; the bound refuses the complexity regression
  // in which validation scans the thirty-two thousand recorded edges per
  // acquisition, which would cost orders of magnitude more than the bounded
  // matrix walk.
  #expect(dense < sparse * 8 + .milliseconds(12))
}
