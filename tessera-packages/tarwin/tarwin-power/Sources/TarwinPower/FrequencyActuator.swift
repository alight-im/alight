import Synchronization
import TarwinSched

/// One operating point of a cluster as its hardware is asked for it: the
/// frequency the scheduler names, the value the port writes to request it
/// (a `_PSS` control value, a collaborative performance level, a firmware
/// performance level), and how long the change takes.
public struct FrequencyControlPoint: Equatable, Sendable {
  public let hz: UInt64
  public let control: UInt64
  public let transitionNanoseconds: UInt64

  public init(hz: UInt64, control: UInt64, transitionNanoseconds: UInt64) {
    self.hz = hz
    self.control = control
    self.transitionNanoseconds = transitionNanoseconds
  }
}

/// Which CPUs of a cluster have to write a request for it to take effect.
public enum FrequencyCoordination: UInt8, Equatable, Sendable {
  /// One write by any CPU of the cluster changes them all (`_PSD`
  /// SW_ANY, one firmware performance domain).
  case anyCPU = 0
  /// Every CPU writes its own request (`_PSD` SW_ALL and HW_ALL, a CPU
  /// with no domain).
  case everyCPU = 1
}

/// One cluster for the actuator: its control points
/// `points[pointStart ..< pointStart + pointCount]`, ascending in
/// frequency, and how its CPUs change together.
public struct FrequencyClusterDescription: Equatable, Sendable {
  public let pointStart: Int
  public let pointCount: Int
  public let coordination: FrequencyCoordination

  public init(pointStart: Int, pointCount: Int, coordination: FrequencyCoordination) {
    self.pointStart = pointStart
    self.pointCount = pointCount
    self.coordination = coordination
  }
}

/// The way a performance request reaches one CPU's hardware. The
/// architecture port conforms (a model specific register, a firmware
/// call), or `MappedPerformancePort` for registers in system memory.
public protocol PerformanceRequestPort {
  /// Write `control` as the request of `cpu`, which is the calling CPU.
  /// False when the hardware or firmware does not take it; nothing was
  /// changed then. It must not sleep.
  func request(_ control: UInt64, cpu: Int) -> Bool
}

/// The exact per-CPU accounting boundary an accepted performance request
/// crossed. The actuator calls this synchronously on `cpu` itself with the
/// certified frequency of the control point. Where every CPU writes its own
/// request, the call follows that CPU's accepted register write. Where one
/// write changes the whole cluster, the writing CPU observes it there and
/// every other member observes the accepted shared frequency on its own
/// `applyPending` pass, because only that CPU may touch its own accounting.
/// Implementations are bounded and non-sleeping; energy accounting uses the
/// boundary to close the interval charged at the old frequency. `hz` is
/// nonzero.
public protocol FrequencyWriteObserver {
  @_semantics("tarwin.context.any")
  mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64)
}

/// The observer for a frequency operation whose caller does not account
/// energy at the write. It is a value so the operation remains generic and
/// non-allocating rather than depending on an optional closure.
public struct NoFrequencyWriteObserver: FrequencyWriteObserver {
  public init() {}
  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {}
}

/// What the actuator needs to know about the kernel's CPUs.
public protocol FrequencyActuatorCPUs {
  /// The CPU the caller runs on.
  func currentCPU() -> Int
  /// Ask `cpu` to call `applyPending` soon (the scheduler's reschedule
  /// interrupt). False when the CPU was not asked because it is idle or
  /// offline: it applies what is pending before it next runs a thread.
  func prompt(cpu: Int) -> Bool
}

/// What a CPU's `applyPending` did.
public enum FrequencyApplyOutcome: UInt8, Equatable, Sendable {
  /// The CPU belongs to no cluster of the actuator.
  case notDriven = 0
  /// The CPU's hardware already has the cluster's request, or none was made.
  case current = 1
  /// The request was written.
  case applied = 2
  /// The port did not take the request. It is not written again until the
  /// cluster is asked for another point or the CPU is invalidated.
  case refused = 3
}

/// Where a cluster's latest request stands.
public struct FrequencyClusterStatus: Equatable, Sendable {
  /// The frequency last requested; nil before the first request.
  public let requestedHz: UInt64?
  /// CPUs that still have to write it (at most one counts for a cluster
  /// any CPU can change).
  public let pendingCPUs: Int
  /// Writes a port refused since boot.
  public let refusedWrites: UInt64
  /// A CPU's port refused the latest request, so the cluster may be
  /// running faster than it. The thermal policy treats its ceiling as
  /// unmet (§26.4 rule 1: the next step restricts work). It stays true
  /// until the cluster is asked for a point again, also when a later
  /// retry on that CPU was taken.
  public let refusedCurrent: Bool
}

/// Why an actuator could not be made.
public enum FrequencyActuatorFailure: UInt8, Equatable, Sendable, Error {
  /// No clusters, no CPUs, or more than the request word can number.
  case empty = 1
  /// The memory is too small or not 8-byte aligned.
  case storage = 2
  /// A cluster's points are not inside the table, are none, or do not
  /// ascend strictly from a nonzero frequency.
  case points = 3
  /// A CPU names a cluster that does not exist.
  case cpuCluster = 4
}

/// The frequency hardware of every cluster (Tarwin §12.7 rule 1, §26.4
/// rule 1) over a port that writes one CPU's request.
///
/// The scheduler asks for a point under its composition lock, on whatever
/// CPU the frequency pass runs. The request is published in one atomic
/// word per cluster and written at once where the calling CPU can write
/// it; every other CPU that has to write it does so itself, in
/// `applyPending`, which each CPU calls at the start of every scheduler
/// pass, on leaving idle and when prompted. No CPU writes another's
/// register, and nothing waits for another CPU except that a request made
/// on a CPU of a cluster any CPU can change waits out one register write
/// another CPU of that cluster may have in progress.
///
/// Every operation reads the caller's cluster and CPU and nothing else;
/// `requestFrequency` also visits the CPUs of the one cluster it changes.
public struct ClusterFrequencyActuator<Port: PerformanceRequestPort, CPUs: FrequencyActuatorCPUs>:
  SchedulerFrequencyHardware, @unchecked Sendable
{
  /// The CPU-cluster value of a CPU the actuator does not drive.
  public static var noCluster: UInt32 { .max }
  /// The most control points one cluster can have.
  public static var widestPointCount: Int { (1 << 24) - 2 }

  private static var indexMask: UInt64 { (1 << 24) - 1 }

  public static func byteCount(clusterCount: Int, cpuCount: Int) -> Int? {
    guard clusterCount > 0, cpuCount > 0, clusterCount <= Int(UInt32.max),
      cpuCount <= Int(UInt32.max)
    else { return nil }
    // Seven words per cluster, one per CPU, and the member list.
    let (clusterBytes, first) = clusterCount.multipliedReportingOverflow(by: 56)
    let (cpuBytes, second) = cpuCount.multipliedReportingOverflow(by: 8)
    let memberBytes = (cpuCount &* 4 &+ 7) & ~7
    let (sum, third) = clusterBytes.addingReportingOverflow(cpuBytes)
    let (total, fourth) = sum.addingReportingOverflow(memberBytes)
    return first || second || third || fourth ? nil : total
  }

  private let requests: UnsafeMutablePointer<Atomic<UInt64>>
  private let clusterApplied: UnsafeMutablePointer<Atomic<UInt64>>
  private let refusedCounts: UnsafeMutablePointer<Atomic<UInt64>>
  private let refusedRequests: UnsafeMutablePointer<Atomic<UInt64>>
  /// Per cluster any CPU can change: 1 while a CPU is writing the
  /// cluster's shared request, so that the request written last is the
  /// one recorded as applied.
  private let writers: UnsafeMutablePointer<Atomic<UInt64>>
  /// Per shared cluster: the newest request a write accepted. Unlike the
  /// applied word, a refused publication never replaces it, so a CPU can
  /// still observe the frequency the cluster is actually running at after a
  /// later request is refused.
  private let accepted: UnsafeMutablePointer<Atomic<UInt64>>
  /// Per CPU: hardware state in a cluster every CPU writes, and frequency-
  /// observation state in a cluster one write changes. A CPU belongs to at
  /// most one cluster, so the word has exactly one of those meanings.
  private let cpuApplied: UnsafeMutablePointer<Atomic<UInt64>>
  /// Per cluster: where its CPUs start in `members` (low half) and how
  /// many they are (high half).
  private let memberRanges: UnsafeMutablePointer<UInt64>
  private let members: UnsafeMutablePointer<UInt32>
  private let clusters: UnsafeBufferPointer<FrequencyClusterDescription>
  private let cpuClusters: UnsafeBufferPointer<UInt32>
  private let points: UnsafeBufferPointer<FrequencyControlPoint>
  /// Added to a request's effective time when another CPU has to write
  /// it: the longest a running CPU takes to reach its next pass.
  public let remoteDelayNanoseconds: UInt64
  public let port: Port
  public let cpus: CPUs

  public var clusterCount: Int { clusters.count }
  public var cpuCount: Int { cpuClusters.count }

  /// What is wrong with a description, or nil when an actuator can be made
  /// from it in `memoryBytes` bytes.
  public static func failure(
    memoryBytes: Int, aligned: Bool, clusters: UnsafeBufferPointer<FrequencyClusterDescription>,
    cpuClusters: UnsafeBufferPointer<UInt32>, points: UnsafeBufferPointer<FrequencyControlPoint>
  ) -> FrequencyActuatorFailure? {
    guard let bytes = byteCount(clusterCount: clusters.count, cpuCount: cpuClusters.count) else {
      return .empty
    }
    guard aligned, memoryBytes >= bytes, MemoryLayout<Atomic<UInt64>>.stride == 8 else {
      return .storage
    }
    for cluster in clusters {
      guard cluster.pointStart >= 0, cluster.pointCount > 0,
        cluster.pointCount <= widestPointCount, cluster.pointStart <= points.count,
        cluster.pointCount <= points.count - cluster.pointStart
      else { return .points }
      var previous: UInt64 = 0
      for index in cluster.pointStart..<cluster.pointStart + cluster.pointCount {
        guard points[index].hz > previous else { return .points }
        previous = points[index].hz
      }
    }
    for cluster in cpuClusters {
      guard cluster == noCluster || Int(cluster) < clusters.count else { return .cpuCluster }
    }
    return nil
  }

  /// `cpuClusters[cpu]` is the cluster of each kernel CPU, or `noCluster`.
  /// Nil when `failure` gives a reason.
  // Invariant: the caller owns `memory` and keeps it, `clusters`,
  // `cpuClusters` and `points` allocated, and the three tables unchanged,
  // for as long as the actuator or a copy of it is used. `failure` proved
  // the memory holds every word bound here and that every index read later
  // is inside its table.
  public init?(
    initializing memory: UnsafeMutableRawBufferPointer,
    clusters: UnsafeBufferPointer<FrequencyClusterDescription>,
    cpuClusters: UnsafeBufferPointer<UInt32>, points: UnsafeBufferPointer<FrequencyControlPoint>,
    remoteDelayNanoseconds: UInt64, port: Port, cpus: CPUs
  ) {
    guard let base = memory.baseAddress,
      Self.failure(
        memoryBytes: memory.count, aligned: UInt(bitPattern: base) & 7 == 0, clusters: clusters,
        cpuClusters: cpuClusters, points: points) == nil
    else { return nil }
    let clusterCount = clusters.count
    let cpuCount = cpuClusters.count
    let words = base.bindMemory(to: Atomic<UInt64>.self, capacity: clusterCount * 6 + cpuCount)
    for index in 0..<clusterCount * 6 + cpuCount {
      words.advanced(by: index).initialize(to: Atomic(0))
    }
    requests = words
    clusterApplied = words + clusterCount
    refusedCounts = words + clusterCount * 2
    refusedRequests = words + clusterCount * 3
    writers = words + clusterCount * 4
    accepted = words + clusterCount * 5
    cpuApplied = words + clusterCount * 6
    let ranges = (base + (clusterCount * 6 + cpuCount) * 8)
      .bindMemory(to: UInt64.self, capacity: clusterCount)
    let list = (base + (clusterCount * 7 + cpuCount) * 8)
      .bindMemory(to: UInt32.self, capacity: cpuCount)
    // A counting sort of the CPUs by cluster: counts, then starts, then
    // each CPU into its cluster's run in CPU order.
    for cluster in 0..<clusterCount { ranges.advanced(by: cluster).initialize(to: 0) }
    for cpu in 0..<cpuCount where cpuClusters[cpu] != Self.noCluster {
      ranges[Int(cpuClusters[cpu])] += 1
    }
    var start: UInt64 = 0
    for cluster in 0..<clusterCount {
      let count = ranges[cluster]
      ranges[cluster] = start
      start += count
    }
    for cpu in 0..<cpuCount { list.advanced(by: cpu).initialize(to: 0) }
    for cpu in 0..<cpuCount where cpuClusters[cpu] != Self.noCluster {
      let cluster = Int(cpuClusters[cpu])
      let filled = ranges[cluster] >> 32
      list[Int(ranges[cluster] & 0xffff_ffff + filled)] = UInt32(cpu)
      ranges[cluster] += 1 << 32
    }
    memberRanges = ranges
    members = list
    self.clusters = clusters
    self.cpuClusters = cpuClusters
    self.points = points
    self.remoteDelayNanoseconds = remoteDelayNanoseconds
    self.port = port
    self.cpus = cpus
  }

  private func memberRange(_ cluster: Int) -> Range<Int> {
    let range = memberRanges[cluster]
    let start = Int(range & 0xffff_ffff)
    return start..<start + Int(range >> 32)
  }

  /// The index, within the cluster's points, of the point at exactly `hz`.
  private func pointIndex(_ cluster: FrequencyClusterDescription, hz: UInt64) -> Int? {
    var low = 0
    var high = cluster.pointCount
    while low < high {
      let middle = low + (high - low) / 2
      let candidate = points[cluster.pointStart + middle].hz
      if candidate == hz { return middle }
      if candidate < hz { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  /// The point a request word names; nil for the word of no request.
  private func point(_ cluster: FrequencyClusterDescription, word: UInt64) -> FrequencyControlPoint?
  {
    let index = Int(word & Self.indexMask)
    guard index != 0, index <= cluster.pointCount else { return nil }
    return points[cluster.pointStart + index - 1]
  }

  /// The highest certified control-point frequency of `cluster` not above
  /// `hertz`; nil for no such cluster, no such point or a zero ceiling.
  /// Policy ceilings and thermal maxima are continuous constraints, while
  /// the actuator can request only a certified point, so this binary search
  /// is the single rounding rule every composition uses before programming.
  public func controlPointFrequency(cluster: UInt32, notAbove hertz: UInt64) -> UInt64? {
    guard hertz != 0, let clusterIndex = Int(exactly: cluster), clusterIndex < clusters.count
    else { return nil }
    let description = clusters[clusterIndex]
    var low = 0
    var high = description.pointCount
    var answer: UInt64?
    while low < high {
      let middle = low + (high - low) / 2
      let candidate = points[description.pointStart + middle].hz
      if candidate <= hertz {
        answer = candidate
        low = middle + 1
      } else {
        high = middle
      }
    }
    return answer
  }

  /// Ask `cluster` for the control point at exactly `hz`.
  ///
  /// Nil, with nothing changed, for a cluster that does not exist or has
  /// no CPU, a frequency that is not one of its points, and a calling CPU
  /// of the cluster whose port refuses the write. Otherwise the request is
  /// published; the calling CPU has written it when it belongs to the
  /// cluster, and the other CPUs that must write it are prompted. The
  /// result is `now` plus the point's transition time, plus
  /// `remoteDelayNanoseconds` when another CPU has to write.
  public mutating func requestFrequency(cluster: UInt32, hz: UInt64, now: UInt64) -> UInt64? {
    var observer = NoFrequencyWriteObserver()
    return requestFrequency(cluster: cluster, hz: hz, now: now, observer: &observer)
  }

  /// `requestFrequency` with `observer` notified once after the calling
  /// CPU's hardware accepted the request and the actuator state records that
  /// acceptance. This is the calling CPU's exact frequency-accounting
  /// boundary: it is not made for a refused write, for a CPU that is not in
  /// the cluster, or for a request that never reaches hardware. The other
  /// members of a shared-write cluster observe the same accepted frequency
  /// from their own `applyPending` passes. The observer must not reenter the
  /// actuator.
  public mutating func requestFrequency<Observer: FrequencyWriteObserver>(
    cluster: UInt32, hz: UInt64, now: UInt64, observer: inout Observer
  ) -> UInt64? {
    guard let clusterIndex = Int(exactly: cluster), clusterIndex < clusters.count else {
      return nil
    }
    let description = clusters[clusterIndex]
    let range = memberRange(clusterIndex)
    guard !range.isEmpty, let index = pointIndex(description, hz: hz) else { return nil }
    let target = points[description.pointStart + index]
    let cpu = cpus.currentCPU()
    let local = cpu >= 0 && cpu < cpuClusters.count && cpuClusters[cpu] == cluster
    let shared = local && description.coordination == .anyCPU
    if shared {
      // Another CPU of the cluster may be writing the shared request in
      // its pass: wait out that one register write, so the two writes
      // reach the hardware in the order they are recorded.
      while !claimWriter(clusterIndex) {}
    }
    defer { if shared { releaseWriter(clusterIndex) } }
    if local, !port.request(target.control, cpu: cpu) {
      refusedCounts[clusterIndex].add(1, ordering: .relaxed)
      return nil
    }
    // Requests are serialized by the scheduler composition lock, so the
    // sequence is read and advanced without a loop; the store is what the
    // other CPUs see.
    let old = requests[clusterIndex].load(ordering: .sequentiallyConsistent)
    let word = ((old >> 24) &+ 1) << 24 | UInt64(index + 1)
    requests[clusterIndex].store(word, ordering: .sequentiallyConsistent)
    var remote = false
    switch description.coordination {
    case .anyCPU:
      if local {
        accepted[clusterIndex].store(word, ordering: .sequentiallyConsistent)
        clusterApplied[clusterIndex].store(word, ordering: .sequentiallyConsistent)
        cpuApplied[cpu].store(word, ordering: .sequentiallyConsistent)
        observer.frequencyWriteAccepted(cpu: cpu, hz: target.hz)
      } else {
        remote = true
        for member in range where cpus.prompt(cpu: Int(members[member])) { break }
      }
    case .everyCPU:
      if local {
        cpuApplied[cpu].store(word, ordering: .sequentiallyConsistent)
        observer.frequencyWriteAccepted(cpu: cpu, hz: target.hz)
      }
      for member in range where Int(members[member]) != cpu || !local {
        remote = true
        _ = cpus.prompt(cpu: Int(members[member]))
      }
    }
    let (settled, overflow) = now.addingReportingOverflow(target.transitionNanoseconds)
    guard !overflow else { return .max }
    guard remote else { return settled }
    let (delayed, late) = settled.addingReportingOverflow(remoteDelayNanoseconds)
    return late ? .max : delayed
  }


  /// Record that `cpu` observed the newest accepted shared-cluster frequency.
  /// `cpuApplied` is hardware state only in an every-CPU cluster; in a
  /// shared cluster it is this per-CPU observation state. One accepted write
  /// changes the whole shared frequency domain, but each CPU's accounting
  /// boundary must still be crossed on that CPU, so the other members reach
  /// it here on their own passes even though they made no hardware write.
  /// Reading `accepted` rather than the latest publication matters after a
  /// later request is refused: the cluster is still running at the older
  /// accepted frequency, and that is the boundary the CPU has to observe.
  private func observeSharedFrequencyBoundary<Observer: FrequencyWriteObserver>(
    cpu: Int, cluster: Int, observer: inout Observer
  ) {
    guard clusters[cluster].coordination == .anyCPU else { return }
    let word = accepted[cluster].load(ordering: .sequentiallyConsistent)
    guard word != 0,
      cpuApplied[cpu].load(ordering: .sequentiallyConsistent) != word,
      let target = point(clusters[cluster], word: word)
    else { return }
    cpuApplied[cpu].store(word, ordering: .sequentiallyConsistent)
    observer.frequencyWriteAccepted(cpu: cpu, hz: target.hz)
  }

  /// Write the cluster's request to the calling CPU's hardware when it
  /// does not have it. `cpu` is the calling CPU, with interrupts masked:
  /// a CPU's `applyPending` and a `requestFrequency` it makes must not
  /// interleave. A CPU whose hardware is current pays two loads.
  public func applyPending(cpu: Int) -> FrequencyApplyOutcome {
    var observer = NoFrequencyWriteObserver()
    return applyPending(cpu: cpu, observer: &observer)
  }

  /// `applyPending` with `observer` notified once for every frequency
  /// boundary this CPU crosses in the pass, after the actuator records the
  /// accepted state. In a cluster every CPU writes, those are the requests
  /// its own hardware accepts; a pass that catches up through more than one
  /// published request reports every boundary, including when a later
  /// catch-up write is refused. In a cluster one write changes, a CPU also
  /// observes the newest accepted shared frequency here when another CPU's
  /// write already made its hardware current, so no member of the shared
  /// domain is left accounting at the old frequency. Refusals and already
  /// observed frequencies report nothing. The observer must not reenter the
  /// actuator.
  public func applyPending<Observer: FrequencyWriteObserver>(
    cpu: Int, observer: inout Observer
  ) -> FrequencyApplyOutcome {
    guard cpu >= 0, cpu < cpuClusters.count, cpuClusters[cpu] != Self.noCluster else {
      return .notDriven
    }
    let clusterIndex = Int(cpuClusters[cpu])
    let description = clusters[clusterIndex]
    let shared = description.coordination == .anyCPU
    let applied = shared ? clusterApplied + clusterIndex : cpuApplied + cpu
    var outcome = FrequencyApplyOutcome.current

    // A request published while this CPU was writing an older one is
    // written in the same call; more than a few are left to the next pass,
    // which sees them as pending.
    for _ in 0..<4 {
      let published = requests[clusterIndex].load(ordering: .sequentiallyConsistent)
      guard published != applied.pointee.load(ordering: .sequentiallyConsistent) else {
        if shared {
          observeSharedFrequencyBoundary(cpu: cpu, cluster: clusterIndex, observer: &observer)
        }
        return outcome
      }
      // A shared request has one writer at a time. The CPU that is
      // writing looks again when it is done, so this one has nothing to do.
      if shared, !claimWriter(clusterIndex) { return outcome }
      let word = requests[clusterIndex].load(ordering: .sequentiallyConsistent)
      if word != applied.pointee.load(ordering: .sequentiallyConsistent),
        let target = point(description, word: word)
      {
        let accepted = port.request(target.control, cpu: cpu)
        if accepted {
          outcome = .applied
        } else {
          refusedCounts[clusterIndex].add(1, ordering: .relaxed)
          refusedRequests[clusterIndex].store(word, ordering: .sequentiallyConsistent)
          outcome = .refused
        }
        if accepted, shared {
          self.accepted[clusterIndex].store(word, ordering: .sequentiallyConsistent)
        }
        applied.pointee.store(word, ordering: .sequentiallyConsistent)
        if accepted {
          if shared {
            observeSharedFrequencyBoundary(cpu: cpu, cluster: clusterIndex, observer: &observer)
          } else {
            observer.frequencyWriteAccepted(cpu: cpu, hz: target.hz)
          }
        }
      }
      if shared { releaseWriter(clusterIndex) }
      if outcome == .refused { return outcome }
    }
    return outcome
  }

  private func claimWriter(_ cluster: Int) -> Bool {
    writers[cluster].compareExchange(
      expected: 0, desired: 1, ordering: .sequentiallyConsistent
    ).exchanged
  }

  private func releaseWriter(_ cluster: Int) {
    writers[cluster].store(0, ordering: .sequentiallyConsistent)
  }

  /// Forget what `cpu`'s hardware was last given, so its next
  /// `applyPending` writes the cluster's request again: after an idle
  /// state or a sleep that lost the CPU's context, when the CPU comes
  /// online, and to try again a request its port refused.
  public func invalidate(cpu: Int) {
    guard cpu >= 0, cpu < cpuClusters.count, cpuClusters[cpu] != Self.noCluster else { return }
    let clusterIndex = Int(cpuClusters[cpu])
    switch clusters[clusterIndex].coordination {
    case .anyCPU:
      clusterApplied[clusterIndex].store(0, ordering: .sequentiallyConsistent)
      cpuApplied[cpu].store(0, ordering: .sequentiallyConsistent)
    case .everyCPU: cpuApplied[cpu].store(0, ordering: .sequentiallyConsistent)
    }
  }

  /// Where the cluster's latest request stands; nil for no such cluster.
  /// It visits the cluster's CPUs, for the power service and the thermal
  /// poll, not for a scheduler pass.
  public func status(cluster: UInt32) -> FrequencyClusterStatus? {
    guard let clusterIndex = Int(exactly: cluster), clusterIndex < clusters.count else {
      return nil
    }
    let description = clusters[clusterIndex]
    let word = requests[clusterIndex].load(ordering: .sequentiallyConsistent)
    var pending = 0
    if word != 0 {
      switch description.coordination {
      case .anyCPU:
        if clusterApplied[clusterIndex].load(ordering: .sequentiallyConsistent) != word {
          pending = 1
        }
      case .everyCPU:
        for member in memberRange(clusterIndex)
        where cpuApplied[Int(members[member])].load(ordering: .sequentiallyConsistent) != word {
          pending += 1
        }
      }
    }
    return FrequencyClusterStatus(
      requestedHz: point(description, word: word)?.hz, pendingCPUs: pending,
      refusedWrites: refusedCounts[clusterIndex].load(ordering: .relaxed),
      refusedCurrent: word != 0
        && refusedRequests[clusterIndex].load(ordering: .sequentiallyConsistent) == word)
  }
}
