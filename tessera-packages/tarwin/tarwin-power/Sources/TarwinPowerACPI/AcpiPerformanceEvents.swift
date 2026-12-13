import TarwinFirmware
import TarwinPower

/// The binding of one ACPI processor namespace node to the kernel CPU that
/// runs it and the compact frequency cluster that CPU belongs to.
public struct AcpiPerformanceEventBinding: Equatable, Sendable {
  public let node: AcpiNodeID
  public let cpu: UInt32
  public let cluster: UInt32

  public init(node: AcpiNodeID, cpu: UInt32, cluster: UInt32) {
    self.node = node
    self.cpu = cpu
    self.cluster = cluster
  }
}

/// Fixed slot storage of `AcpiPerformanceEventTable`. Callers pin and
/// zero-init the slots; the table owns the intrusive links after validation.
public struct AcpiPerformanceEventSlot {
  fileprivate var binding: AcpiPerformanceEventBinding?
  fileprivate var ceilingHz: UInt64 = 0
  fileprivate var ceilingValid = true
  fileprivate var collaborativeControl: AcpiCollaborativeControl?
  fileprivate var collaborativeLevels: AcpiCollaborativePerformanceLevels?
  fileprivate var nextFree = 0
  fileprivate var nodePrevious = -1, nodeNext = -1
  fileprivate var cpuPrevious = -1, cpuNext = -1
  fileprivate var clusterPrevious = -1, clusterNext = -1
  public init() {}
}

/// The firmware frequency ceiling of one cluster: the lowest valid ceiling
/// of its bound processors. `hertz` zero means no processor stated a limit.
/// `valid` false dominates every number: firmware reported changed input
/// whose replacement could not be evaluated, so no stale ceiling is current.
public struct AcpiPerformanceClusterCeiling: Equatable, Sendable {
  public let valid: Bool
  public let hertz: UInt64

  public init(valid: Bool, hertz: UInt64) {
    self.valid = valid
    self.hertz = hertz
  }
}

/// Why collaborative-control evidence could not be bound to a processor's
/// event-table slot.
public enum AcpiCollaborativeBindingFailure: Equatable, Sendable, Error {
  /// No live node/CPU/cluster binding names the kernel CPU.
  case unboundCPU
  /// CPPC evidence was already bound; replacement after firmware notification
  /// belongs to `refreshCollaborative` so the change is explicit evidence.
  case alreadyBound
  /// The numeric resolution of integer and register-backed evidence failed.
  case invalidEvidence(AcpiCollaborativePerformanceResolutionFailure)
}

/// What refreshing one processor's CPPC evidence after Notify 0x83 or 0x85
/// found. A refresh carries the complete resolved levels, not only the field
/// named by the notification, because capacity, guaranteed-performance and
/// frequency conversion inputs must never be mixed from different evaluations.
public enum AcpiCollaborativeRefreshOutcome: Equatable, Sendable {
  /// No live binding names the kernel CPU.
  case unboundCPU
  /// The processor's event binding has no CPPC evidence.
  case noCollaborativeControl
  /// The newly resolved valid levels are exactly those already in force.
  case unchanged(cpu: UInt32, levels: AcpiCollaborativePerformanceLevels)
  /// Valid replacement evidence changed highest performance, guaranteed
  /// performance or both. A return from invalid input is a change even when
  /// the numbers equal the last valid numbers: the intervening input was not
  /// trustworthy.
  case changed(
    cpu: UInt32, levels: AcpiCollaborativePerformanceLevels,
    highestChanged: Bool, guaranteedChanged: Bool)
  /// The replacement control or one of its registers could not be resolved.
  /// The slot's valid levels were cleared before this answer, so composition
  /// cannot keep running on stale CPPC input.
  case invalidated(cpu: UInt32, failure: AcpiCollaborativePerformanceResolutionFailure)
}

/// What one ACPI processor `Notify` did to performance input. Frequency
/// ceiling outcomes carry the whole cluster's aggregate, not only the CPU
/// whose method ran, because a `_PSD` domain is one frequency decision.
public enum AcpiPerformanceNotifyOutcome: Equatable, Sendable {
  /// No live binding names this namespace node.
  case unboundNode
  /// ACPI defined no processor performance meaning for this value.
  case unsupportedNotify(UInt64)
  /// The binding no longer matches the processor table supplied by the
  /// caller, normally because composition rebuilt its CPU ordering.
  case staleBinding(cpu: UInt32, cluster: UInt32)
  /// Notify 0x80 re-read `_PPC`; the cluster aggregate is unchanged.
  case ceilingUnchanged(cpu: UInt32, cluster: UInt32, hertz: UInt64)
  /// Notify 0x80 re-read `_PPC`; the cluster aggregate changed. Zero clears
  /// the aggregate firmware ceiling.
  case ceilingChanged(cpu: UInt32, cluster: UInt32, hertz: UInt64)
  /// Notify 0x80 said the limit changed but `_PPC` could not be evaluated
  /// or yielded no state in the CPU's `_PSS`. The CPU and cluster input are
  /// invalid until a later notification yields a valid limit.
  case ceilingInvalidated(cpu: UInt32, cluster: UInt32)
  /// Notify 0x81: the processor's `_CST` idle-state table changed; ACPI
  /// directs composition to re-evaluate its `_CSD` dependencies as well.
  case idleStatesChanged(cpu: UInt32)
  /// Notify 0x82: the processor's throttling control input changed.
  case throttlingChanged(cpu: UInt32)
  /// Notify 0x83: CPPC guaranteed performance changed.
  case collaborativeGuaranteedPerformanceChanged(cpu: UInt32)
  /// Notify 0x84: the CPPC minimum excursion changed.
  case collaborativeMinimumExcursionChanged(cpu: UInt32)
  /// Notify 0x85: CPPC highest performance changed.
  case collaborativeHighestPerformanceChanged(cpu: UInt32)
}

/// The fixed dispatch table from ACPI processor namespace nodes to kernel
/// CPUs and frequency clusters. Nodes, CPUs and clusters have separate
/// power-of-two hash indexes: event lookup follows one node chain, duplicate
/// validation follows one CPU chain, and aggregation follows only the
/// cluster's members rather than empty capacity or unrelated processors.
/// The table performs no locking; composition serializes it with the
/// firmware notifier and the frequency composition.
public struct AcpiPerformanceEventTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<AcpiPerformanceEventSlot>
  private let nodeBuckets: UnsafeMutableBufferPointer<Int>
  private let cpuBuckets: UnsafeMutableBufferPointer<Int>
  private let clusterBuckets: UnsafeMutableBufferPointer<Int>
  private var freeHead = -1
  public private(set) var count = 0

  /// `slots` is caller-pinned fixed empty storage. All bucket tables are
  /// caller-pinned power-of-two storage initialized to -1; sizing them with
  /// the slot count keeps collision chains short without making lookup cost
  /// depend on machine capacity.
  public init?(
    slots: UnsafeMutableBufferPointer<AcpiPerformanceEventSlot>,
    nodeBuckets: UnsafeMutableBufferPointer<Int>,
    cpuBuckets: UnsafeMutableBufferPointer<Int>,
    clusterBuckets: UnsafeMutableBufferPointer<Int>
  ) {
    guard nodeBuckets.count > 0, nodeBuckets.count & (nodeBuckets.count - 1) == 0,
      cpuBuckets.count == nodeBuckets.count, clusterBuckets.count == nodeBuckets.count
    else { return nil }
    for bucket in 0..<nodeBuckets.count {
      guard nodeBuckets[bucket] == -1, cpuBuckets[bucket] == -1, clusterBuckets[bucket] == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      guard slots[index].binding == nil, slots[index].nextFree == 0,
        slots[index].collaborativeControl == nil, slots[index].collaborativeLevels == nil,
        slots[index].nodePrevious == -1, slots[index].nodeNext == -1,
        slots[index].cpuPrevious == -1, slots[index].cpuNext == -1,
        slots[index].clusterPrevious == -1, slots[index].clusterNext == -1
      else { return nil }
    }
    for index in 0..<slots.count {
      slots[index].nextFree = index + 1 < slots.count ? index + 1 : -1
    }
    if !slots.isEmpty { freeHead = 0 }
    self.slots = slots
    self.nodeBuckets = nodeBuckets
    self.cpuBuckets = cpuBuckets
    self.clusterBuckets = clusterBuckets
  }

  private func nodeBucket(_ node: AcpiNodeID) -> Int {
    let index = UInt64(UInt32(bitPattern: node.index))
    let generation = UInt64(node.generation)
    let mixed = index ^ generation &* 0x9e37_79b9_7f4a_7c15
    return Int(mixed & UInt64(nodeBuckets.count - 1))
  }

  private func cpuBucket(_ cpu: UInt32) -> Int {
    Int(UInt64(cpu) &* 0x9e37_79b9_7f4a_7c15 & UInt64(cpuBuckets.count - 1))
  }

  private func clusterBucket(_ cluster: UInt32) -> Int {
    Int(UInt64(cluster) &* 0x9e37_79b9_7f4a_7c15 & UInt64(clusterBuckets.count - 1))
  }

  private mutating func link(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiPerformanceEventSlot, Int>,
    next: WritableKeyPath<AcpiPerformanceEventSlot, Int>
  ) {
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = buckets[bucket]
    if buckets[bucket] >= 0 { slots[buckets[bucket]][keyPath: previous] = slot }
    buckets[bucket] = slot
  }

  private mutating func unlink(
    _ slot: Int, bucket: Int, buckets: UnsafeMutableBufferPointer<Int>,
    previous: WritableKeyPath<AcpiPerformanceEventSlot, Int>,
    next: WritableKeyPath<AcpiPerformanceEventSlot, Int>
  ) {
    let before = slots[slot][keyPath: previous]
    let after = slots[slot][keyPath: next]
    if before >= 0 {
      slots[before][keyPath: next] = after
    } else {
      buckets[bucket] = after
    }
    if after >= 0 { slots[after][keyPath: previous] = before }
    slots[slot][keyPath: previous] = -1
    slots[slot][keyPath: next] = -1
  }

  private func slot(node: AcpiNodeID) -> Int? {
    var slot = nodeBuckets[nodeBucket(node)]
    while slot >= 0 {
      if slots[slot].binding?.node == node { return slot }
      slot = slots[slot].nodeNext
    }
    return nil
  }

  private func slot(cpu: UInt32) -> Int? {
    var slot = cpuBuckets[cpuBucket(cpu)]
    while slot >= 0 {
      if slots[slot].binding?.cpu == cpu { return slot }
      slot = slots[slot].cpuNext
    }
    return nil
  }

  /// The binding for one namespace node, direct through its hash chain.
  public func binding(node: AcpiNodeID) -> AcpiPerformanceEventBinding? {
    guard let found = slot(node: node) else { return nil }
    return slots[found].binding
  }

  /// The binding for one kernel CPU, direct through its hash chain.
  public func binding(cpu: UInt32) -> AcpiPerformanceEventBinding? {
    guard let found = slot(cpu: cpu) else { return nil }
    return slots[found].binding
  }

  /// The valid resolved CPPC levels currently bound to one kernel CPU. Nil
  /// means no CPPC binding or input invalidated by a failed refresh; it never
  /// means stale levels are still safe to use.
  public func collaborativeLevels(cpu: UInt32) -> AcpiCollaborativePerformanceLevels? {
    guard let found = slot(cpu: cpu) else { return nil }
    return slots[found].collaborativeLevels
  }

  /// Bind the first valid CPPC evidence of an already bound kernel CPU.
  /// `readRegister` is the machine's synchronous register-port read of the
  /// enclosing word. Integer and register-backed inputs are resolved as one
  /// atomic snapshot; a resolution failure publishes nothing.
  @discardableResult
  public mutating func bindCollaborative(
    cpu: UInt32, control: AcpiCollaborativeControl,
    readRegister: (AcpiPerformanceRegister) -> UInt64?
  ) -> Result<AcpiCollaborativePerformanceLevels, AcpiCollaborativeBindingFailure> {
    guard let found = slot(cpu: cpu) else { return .failure(.unboundCPU) }
    guard slots[found].collaborativeControl == nil else { return .failure(.alreadyBound) }
    switch acpiResolveCollaborativePerformanceLevels(control, readRegister: readRegister) {
    case .success(let levels):
      slots[found].collaborativeControl = control
      slots[found].collaborativeLevels = levels
      return .success(levels)
    case .failure(let failure):
      return .failure(.invalidEvidence(failure))
    }
  }

  /// Replace one processor's CPPC evidence after Notify 0x83 or 0x85.
  /// Composition re-evaluates `_CPC` through `acpiEvaluateCollaborativeControl`
  /// and passes the exact replacement control here; register-backed fields are then read through
  /// the same machine port as at bind time. Valid input is compared
  /// atomically with the previous valid snapshot. Unresolvable input clears
  /// the valid snapshot fail closed, exactly as an unreadable `_PPC` does for
  /// the frequency ceiling.
  public mutating func refreshCollaborative(
    cpu: UInt32, control: AcpiCollaborativeControl,
    readRegister: (AcpiPerformanceRegister) -> UInt64?
  ) -> AcpiCollaborativeRefreshOutcome {
    guard let found = slot(cpu: cpu) else { return .unboundCPU }
    guard slots[found].collaborativeControl != nil else { return .noCollaborativeControl }
    switch acpiResolveCollaborativePerformanceLevels(control, readRegister: readRegister) {
    case .failure(let failure):
      slots[found].collaborativeControl = control
      slots[found].collaborativeLevels = nil
      return .invalidated(cpu: cpu, failure: failure)
    case .success(let levels):
      let previous = slots[found].collaborativeLevels
      let highestChanged = previous?.highestPerformance != levels.highestPerformance
      let guaranteedChanged = previous?.guaranteedPerformance != levels.guaranteedPerformance
      slots[found].collaborativeControl = control
      slots[found].collaborativeLevels = levels
      if highestChanged || guaranteedChanged {
        return .changed(
          cpu: cpu, levels: levels,
          highestChanged: highestChanged, guaranteedChanged: guaranteedChanged)
      }
      return .unchanged(cpu: cpu, levels: levels)
    }
  }

  /// Invalidate CPPC input when firmware reported a change but the
  /// replacement `_CPC` object itself could not be evaluated. False means no
  /// live binding for the CPU. The immutable control evidence is kept for
  /// diagnosis, but no valid level survives.
  @discardableResult
  public mutating func invalidateCollaborative(cpu: UInt32) -> Bool {
    guard let found = slot(cpu: cpu), slots[found].collaborativeControl != nil else { return false }
    slots[found].collaborativeLevels = nil
    return true
  }

  /// The aggregate firmware ceiling of one cluster, or nil when no bound
  /// CPU belongs to it. Aggregation follows the cluster chain only. Any
  /// invalid member makes the whole cluster invalid because a coordinated
  /// frequency domain cannot be run partly on unknown firmware input.
  public func clusterCeiling(_ cluster: UInt32) -> AcpiPerformanceClusterCeiling? {
    var slot = clusterBuckets[clusterBucket(cluster)]
    var seen = false
    var valid = true
    var ceiling: UInt64 = 0
    while slot >= 0 {
      if slots[slot].binding?.cluster == cluster {
        seen = true
        if !slots[slot].ceilingValid {
          valid = false
        } else {
          let member = slots[slot].ceilingHz
          if member != 0 { ceiling = ceiling == 0 ? member : min(ceiling, member) }
        }
      }
      slot = slots[slot].clusterNext
    }
    guard seen else { return nil }
    return AcpiPerformanceClusterCeiling(valid: valid, hertz: ceiling)
  }

  /// Bind one namespace node, kernel CPU and cluster. A duplicate node or
  /// CPU and a full table are refused without mutation. `ceilingValid`
  /// false represents boot input that was already known to be unreadable;
  /// `ceilingHz` then remains audit evidence rather than a usable limit.
  @discardableResult
  public mutating func bind(
    node: AcpiNodeID, cpu: UInt32, cluster: UInt32,
    ceilingHz: UInt64, ceilingValid: Bool
  ) -> Bool {
    guard freeHead >= 0, slot(node: node) == nil, slot(cpu: cpu) == nil else { return false }
    let slot = freeHead
    freeHead = slots[slot].nextFree
    slots[slot].nextFree = -1
    slots[slot].binding = AcpiPerformanceEventBinding(node: node, cpu: cpu, cluster: cluster)
    slots[slot].ceilingHz = ceilingHz
    slots[slot].ceilingValid = ceilingValid
    link(
      slot, bucket: nodeBucket(node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    link(
      slot, bucket: cpuBucket(cpu), buckets: cpuBuckets,
      previous: \.cpuPrevious, next: \.cpuNext)
    link(
      slot, bucket: clusterBucket(cluster), buckets: clusterBuckets,
      previous: \.clusterPrevious, next: \.clusterNext)
    count += 1
    return true
  }

  /// Remove one CPU's binding, normally while replacing the machine's
  /// performance composition. False means no live binding.
  @discardableResult
  public mutating func unbind(cpu: UInt32) -> Bool {
    guard let slot = slot(cpu: cpu), let binding = slots[slot].binding else { return false }
    unlink(
      slot, bucket: nodeBucket(binding.node), buckets: nodeBuckets,
      previous: \.nodePrevious, next: \.nodeNext)
    unlink(
      slot, bucket: cpuBucket(cpu), buckets: cpuBuckets,
      previous: \.cpuPrevious, next: \.cpuNext)
    unlink(
      slot, bucket: clusterBucket(binding.cluster), buckets: clusterBuckets,
      previous: \.clusterPrevious, next: \.clusterNext)
    slots[slot].binding = nil
    slots[slot].ceilingHz = 0
    slots[slot].ceilingValid = true
    slots[slot].collaborativeControl = nil
    slots[slot].collaborativeLevels = nil
    slots[slot].nextFree = freeHead
    freeHead = slot
    count -= 1
    return true
  }

  /// Handle one ACPI `Notify` for a processor node. `cpus` and `states` are
  /// the tables `acpiPerformanceStates` filled, in the same kernel CPU
  /// order the bindings name. Notify 0x80 re-reads that processor's `_PPC`;
  /// every member's lowest valid ceiling is the coordinated cluster input.
  /// Failure to re-read is not a reason to keep stale input: the member and
  /// cluster become invalid until firmware input is successfully read again.
  /// The other processor performance notifications are reported as their
  /// ACPI meanings for the composition that owns idle-state, throttling or
  /// CPPC re-evaluation; this table does not mutate those separate inputs.
  public mutating func notify<Host: AcpiHost>(
    _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID, value: UInt64,
    cpus: UnsafeBufferPointer<AcpiCPUPerformance>,
    states: UnsafeBufferPointer<AcpiPerformanceState>
  ) -> AcpiPerformanceNotifyOutcome {
    guard let slot = slot(node: node), let binding = slots[slot].binding else {
      return .unboundNode
    }
    guard let cpuIndex = Int(exactly: binding.cpu), cpuIndex < cpus.count,
      cpus[cpuIndex].node == node
    else { return .staleBinding(cpu: binding.cpu, cluster: binding.cluster) }
    switch value {
    case 0x80:
      let before = clusterCeiling(binding.cluster)
      if let ceiling = acpiPerformanceLimit(&acpi, cpu: cpus[cpuIndex], states: states) {
        slots[slot].ceilingHz = ceiling
        slots[slot].ceilingValid = true
      } else {
        slots[slot].ceilingValid = false
      }
      guard let after = clusterCeiling(binding.cluster), after.valid else {
        return .ceilingInvalidated(cpu: binding.cpu, cluster: binding.cluster)
      }
      if before == after {
        return .ceilingUnchanged(
          cpu: binding.cpu, cluster: binding.cluster, hertz: after.hertz)
      }
      return .ceilingChanged(cpu: binding.cpu, cluster: binding.cluster, hertz: after.hertz)
    case 0x81:
      return .idleStatesChanged(cpu: binding.cpu)
    case 0x82:
      return .throttlingChanged(cpu: binding.cpu)
    case 0x83:
      return .collaborativeGuaranteedPerformanceChanged(cpu: binding.cpu)
    case 0x84:
      return .collaborativeMinimumExcursionChanged(cpu: binding.cpu)
    case 0x85:
      return .collaborativeHighestPerformanceChanged(cpu: binding.cpu)
    default:
      return .unsupportedNotify(value)
    }
  }
}
