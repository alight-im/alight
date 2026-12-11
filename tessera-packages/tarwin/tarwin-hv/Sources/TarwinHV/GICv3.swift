// §23.4 in-kernel vGICv3 state. The tables are fixed at the architecture's
// 1,020-ID / 512-vCPU bound, so lookup and delivery never scan guest-supplied
// storage or allocate in the interrupt path. Values here are architectural
// state only; a CPU's list registers remain owned by its stopped/run transition.

/// One bit for each architectural special-or-peripheral identifier in the
/// non-extended GICv3 namespace. SGI/PPI state uses the low 32 bits per CPU;
/// SPI state uses identifiers 32...1019 in the distributor.
struct GicBitset1024 {
  private var words: InlineArray<16, UInt64>

  init() {
    words = .init(repeating: 0)
  }

  func isSet(_ bit: UInt32) -> Bool {
    guard bit < 1024 else { return false }
    return words[Int(bit / 64)] & (UInt64(1) << (bit % 64)) != 0
  }

  mutating func set(_ bit: UInt32, _ value: Bool) {
    guard bit < 1024 else { return }
    let mask = UInt64(1) << (bit % 64)
    if value { words[Int(bit / 64)] |= mask } else { words[Int(bit / 64)] &= ~mask }
  }
}

private func validSpi(_ id: UInt32) -> Bool { id >= 32 && id < 1020 }
private func validPrivate(_ id: UInt32) -> Bool { id < 32 }
private func higherPriority(_ priority: UInt8, than other: UInt8) -> Bool {
  priority < other
}

/// Shared-peripheral interrupt state in the virtual distributor. Routing uses
/// either a 24-bit affinity (GICD_IROUTER, with bit 31 selecting 1-of-N) or,
/// when affinity routing is disabled, the low eight target bits.
public struct VGicv3Distributor {
  public private(set) var distributorEnabled = false
  public private(set) var affinityRouting = false
  private var enabled = GicBitset1024()
  private var pending = GicBitset1024()
  private var active = GicBitset1024()
  private var level = GicBitset1024()
  private var edge = GicBitset1024()
  private var group1 = GicBitset1024()
  private var priority: InlineArray<1024, UInt8>
  private var route: InlineArray<988, UInt32>
  private var activeOwner: InlineArray<988, UInt16>

  public init() {
    priority = .init(repeating: 0x80)
    route = .init(repeating: 1)
    activeOwner = .init(repeating: .max)
  }

  public mutating func setDistributorEnabled(_ value: Bool) {
    distributorEnabled = value
  }

  /// Changing the routing representation is valid only while no SPI is live;
  /// otherwise the same architectural route bits could silently select a
  /// different vCPU after state had already been admitted.
  public mutating func setAffinityRouting(_ value: Bool) -> Bool {
    var id: UInt32 = 32
    while id < 1020 {
      if pending.isSet(id) || active.isSet(id) || level.isSet(id) { return false }
      id += 1
    }
    affinityRouting = value
    return true
  }

  /// Program the level/edge configuration. Reconfiguration of a live line is
  /// refused rather than manufacturing or dropping an edge.
  public mutating func configureSPI(_ id: UInt32, edgeTriggered: Bool) -> Bool {
    guard validSpi(id), !pending.isSet(id), !active.isSet(id), !level.isSet(id) else {
      return false
    }
    edge.set(id, edgeTriggered)
    return true
  }

  public mutating func setSPIEnabled(_ id: UInt32, _ value: Bool) -> Bool {
    guard validSpi(id) else { return false }
    enabled.set(id, value)
    return true
  }

  public mutating func setSPIGroup1(_ id: UInt32, _ value: Bool) -> Bool {
    guard validSpi(id) else { return false }
    group1.set(id, value)
    return true
  }

  public mutating func setSPIPriority(_ id: UInt32, _ value: UInt8) -> Bool {
    guard validSpi(id) else { return false }
    priority[Int(id)] = value
    return true
  }

  public mutating func setSPIRoute(_ id: UInt32, _ value: UInt32) -> Bool {
    guard validSpi(id) else { return false }
    route[Int(id - 32)] = value
    return true
  }

  public func spiPriority(_ id: UInt32) -> UInt8? {
    validSpi(id) ? priority[Int(id)] : nil
  }

  public func spiIsGroup1(_ id: UInt32) -> Bool? {
    validSpi(id) ? group1.isSet(id) : nil
  }

  /// A device-line transition. Edge-triggered lines latch only the asserting
  /// edge; level-triggered pending state follows the input level, except that
  /// an active interrupt stays active until its end-of-interrupt/deactivation.
  public mutating func signalSPI(_ id: UInt32, asserted: Bool) -> Bool {
    guard validSpi(id) else { return false }
    if edge.isSet(id) {
      if asserted { pending.set(id, true) }
    } else {
      level.set(id, asserted)
      pending.set(id, asserted)
    }
    return true
  }

  /// The guest's pending-set bit. Level-triggered lines cannot be forced
  /// pending while their input is low or forced clear while it is high.
  public mutating func writeSPIPending(_ id: UInt32, _ value: Bool) -> Bool {
    guard validSpi(id) else { return false }
    if !edge.isSet(id), level.isSet(id) != value { return false }
    pending.set(id, value)
    return true
  }

  public func spiIsPending(_ id: UInt32) -> Bool? {
    validSpi(id) ? pending.isSet(id) : nil
  }

  public func spiIsActive(_ id: UInt32) -> Bool? {
    validSpi(id) ? active.isSet(id) : nil
  }

  public func spiRouteValue(_ id: UInt32) -> UInt32? {
    validSpi(id) ? route[Int(id - 32)] : nil
  }

  /// Whether this exact interrupt route names the CPU. In 1-of-N mode every
  /// participating CPU is a candidate; the controller chooses exactly one.
  public func spiRouteMatches(
    _ id: UInt32, cpu: Int, affinity: UInt32, participating: Bool
  ) -> Bool {
    guard validSpi(id), cpu >= 0 else { return false }
    let bits = route[Int(id - 32)]
    if affinityRouting {
      if bits & 0x8000_0000 != 0 { return participating }
      return (bits & 0x00ff_ffff) == (affinity & 0x00ff_ffff)
    }
    guard cpu < 8 else { return false }
    return bits & (UInt32(1) << UInt32(cpu)) != 0
  }

  fileprivate mutating func activateSPI(_ id: UInt32, cpu: Int) {
    pending.set(id, false)
    active.set(id, true)
    activeOwner[Int(id - 32)] = UInt16(cpu)
  }

  /// End a shared interrupt. Only the CPU that acknowledged it may drop its
  /// active state; the owner is fixed at activation because an SPI's pending
  /// bit is global rather than per CPU. If its level input is still asserted
  /// the line is pending again after deactivation, as the architecture requires.
  fileprivate mutating func deactivateSPI(_ id: UInt32, cpu: Int) -> Bool {
    guard active.isSet(id), activeOwner[Int(id - 32)] == UInt16(cpu) else { return false }
    active.set(id, false)
    activeOwner[Int(id - 32)] = .max
    if !edge.isSet(id), level.isSet(id) { pending.set(id, true) }
    return true
  }

  fileprivate func bestSPI(
    group0Enabled: Bool, group1Enabled: Bool, priorityMask: UInt8,
    runningPriority: UInt8, target: (UInt32) -> Bool
  ) -> (id: UInt32, priority: UInt8, group1: Bool)? {
    guard distributorEnabled else { return nil }
    var best: (id: UInt32, priority: UInt8, group1: Bool)?
    var id: UInt32 = 32
    while id < 1020 {
      let isGroup1 = group1.isSet(id)
      let p = priority[Int(id)]
      if pending.isSet(id), enabled.isSet(id),
        (isGroup1 ? group1Enabled : group0Enabled),
        higherPriority(p, than: priorityMask), higherPriority(p, than: runningPriority),
        target(id)
      {
        if best == nil || higherPriority(p, than: best!.priority)
          || (p == best!.priority && id < best!.id)
        {
          best = (id, p, isGroup1)
        }
      }
      id += 1
    }
    return best
  }

  fileprivate func activeSPIPriority(_ id: UInt32, cpu: Int) -> UInt8? {
    validSpi(id) && active.isSet(id) && activeOwner[Int(id - 32)] == UInt16(cpu)
      ? priority[Int(id)] : nil
  }
}

/// Register set 5 on aarch64, per vCPU: the redistributor slice of the
/// machine's interrupt state (the SGI/PPI bitmaps, priorities and delivery
/// controls of one CPU). The distributor, ITS and list registers are
/// machine-level or run-path state captured through their own surfaces;
/// this is exactly the per-vCPU portion §24.4 moves with the vCPU.
///
///    0 enabled bitmap   1 pending bitmap   2 active bitmap
///    3 level bitmap     4 edge bitmap      5 group1 bitmap
///    6 flags: bit 0 the redistributor's delivery enable, bits 15:8 the
///      priority mask
///    7...10 the 32 priorities, eight per word, line 0 in the low byte of
///      word 7
///   11 zero
///
/// The running priority is not carried: it is derived state, recomputed
/// from the active lines on restore as after every end of interrupt.
public struct ArmGicv3CpuState: Equatable, Sendable {
  public static let wordCount = 12
  public static let enabled = 0, pending = 1, active = 2, level = 3, edge = 4, group1 = 5
  public static let flags = 6, priorities = 7
  public var words: InlineArray<12, UInt64>

  public init() { words = .init(repeating: 0) }

  public init?(_ buffer: UnsafeBufferPointer<UInt64>) {
    guard buffer.count == Self.wordCount else { return nil }
    words = .init(repeating: 0)
    for i in 0..<Self.wordCount { words[i] = buffer[i] }
  }

  public func copy(into buffer: UnsafeMutableBufferPointer<UInt64>) {
    precondition(buffer.count == Self.wordCount)
    for i in 0..<Self.wordCount { buffer[i] = words[i] }
  }

  /// True when the image is one the state machine can itself reach. The
  /// bitmaps are 32-bit state, and the flags carry no bit beyond the two
  /// defined fields. For a level-triggered PPI the pending bit is the input
  /// level — the invariant `writePending` and `signalPPI` both maintain —
  /// with exactly one exception: a line the CPU has acknowledged is active
  /// with its pending bit consumed, and is repended only when it is
  /// deactivated with the input still high.
  public func valid() -> Bool {
    for index in ArmGicv3CpuState.enabled...ArmGicv3CpuState.group1
    where words[index] >> 32 != 0 { return false }
    for id: UInt32 in 16..<32 {
      let mask = UInt64(1) << id
      guard words[ArmGicv3CpuState.edge] & mask == 0 else { continue }
      let input = words[ArmGicv3CpuState.level] & mask != 0
      let pending = words[ArmGicv3CpuState.pending] & mask != 0
      let active = words[ArmGicv3CpuState.active] & mask != 0
      if input != pending, !(active && input && !pending) { return false }
    }
    return words[ArmGicv3CpuState.flags] & ~0xff01 == 0 && words[11] == 0
  }

  public static func == (a: ArmGicv3CpuState, b: ArmGicv3CpuState) -> Bool {
    for i in 0..<wordCount where a.words[i] != b.words[i] { return false }
    return true
  }
}

/// Per-CPU SGI/PPI state for the architecture bound of 512 virtual CPUs.
/// Priorities are packed eight to a word; all updates are single-bit or
/// single-byte operations under the VM interrupt-controller lock.
public struct VGicv3Redistributors {
  private var enabled: InlineArray<512, UInt64>
  private var pending: InlineArray<512, UInt64>
  private var active: InlineArray<512, UInt64>
  private var level: InlineArray<512, UInt64>
  private var edge: InlineArray<512, UInt64>
  private var group1: InlineArray<512, UInt64>
  private var priorityWords: InlineArray<2048, UInt64>
  private var priorityMask: InlineArray<512, UInt8>
  private var runningPriority: InlineArray<512, UInt8>
  private var redistributorEnabled: InlineArray<512, UInt8>

  public init() {
    enabled = .init(repeating: 0)
    pending = .init(repeating: 0)
    active = .init(repeating: 0)
    level = .init(repeating: 0)
    edge = .init(repeating: 0xffff_ffff)
    group1 = .init(repeating: 0xffff_ffff)
    priorityWords = .init(repeating: 0x8080_8080_8080_8080)
    priorityMask = .init(repeating: 0xff)
    runningPriority = .init(repeating: 0xff)
    redistributorEnabled = .init(repeating: 0)
  }

  private func bit(_ id: UInt32) -> UInt64 { UInt64(1) << id }

  public mutating func setRedistributorEnabled(_ cpu: Int, _ value: Bool) -> Bool {
    guard cpu >= 0 && cpu < 512 else { return false }
    redistributorEnabled[cpu] = value ? 1 : 0
    return true
  }

  public func isRedistributorEnabled(_ cpu: Int) -> Bool {
    cpu >= 0 && cpu < 512 && redistributorEnabled[cpu] != 0
  }

  public mutating func configurePPI(_ cpu: Int, _ id: UInt32, edgeTriggered: Bool) -> Bool {
    guard cpu >= 0 && cpu < 512, id >= 16 && id < 32,
      pending[cpu] & bit(id) == 0, active[cpu] & bit(id) == 0, level[cpu] & bit(id) == 0
    else { return false }
    if edgeTriggered { edge[cpu] |= bit(id) } else { edge[cpu] &= ~bit(id) }
    return true
  }

  public mutating func setEnabled(_ cpu: Int, _ id: UInt32, _ value: Bool) -> Bool {
    guard cpu >= 0 && cpu < 512, validPrivate(id) else { return false }
    if value { enabled[cpu] |= bit(id) } else { enabled[cpu] &= ~bit(id) }
    return true
  }

  public mutating func setGroup1(_ cpu: Int, _ id: UInt32, _ value: Bool) -> Bool {
    guard cpu >= 0 && cpu < 512, validPrivate(id) else { return false }
    if value { group1[cpu] |= bit(id) } else { group1[cpu] &= ~bit(id) }
    return true
  }

  private func priorityOffset(_ cpu: Int, _ id: UInt32) -> (word: Int, shift: UInt64) {
    (cpu * 4 + Int(id / 8), UInt64((id % 8) * 8))
  }

  public mutating func setPriority(_ cpu: Int, _ id: UInt32, _ value: UInt8) -> Bool {
    guard cpu >= 0 && cpu < 512, validPrivate(id) else { return false }
    let at = priorityOffset(cpu, id)
    priorityWords[at.word] = priorityWords[at.word] & ~(UInt64(0xff) << at.shift)
      | UInt64(value) << at.shift
    return true
  }

  public func priority(_ cpu: Int, _ id: UInt32) -> UInt8? {
    guard cpu >= 0 && cpu < 512, validPrivate(id) else { return nil }
    let at = priorityOffset(cpu, id)
    return UInt8((priorityWords[at.word] >> at.shift) & 0xff)
  }

  public mutating func setPriorityMask(_ cpu: Int, _ value: UInt8) -> Bool {
    guard cpu >= 0 && cpu < 512 else { return false }
    priorityMask[cpu] = value
    return true
  }

  public func currentPriorityMask(_ cpu: Int) -> UInt8? {
    cpu >= 0 && cpu < 512 ? priorityMask[cpu] : nil
  }

  /// A virtual SGI delivered by the source vCPU's maintenance operation. SGIs
  /// are edge-triggered; there is no input deassertion state.
  public mutating func receiveSGI(_ cpu: Int, _ id: UInt32) -> Bool {
    guard cpu >= 0 && cpu < 512, id < 16 else { return false }
    pending[cpu] |= bit(id)
    return true
  }

  /// A PPI device line transition, using the line's configured trigger mode.
  public mutating func signalPPI(_ cpu: Int, _ id: UInt32, asserted: Bool) -> Bool {
    guard cpu >= 0 && cpu < 512, id >= 16 && id < 32 else { return false }
    if edge[cpu] & bit(id) != 0 {
      if asserted { pending[cpu] |= bit(id) }
    } else {
      if asserted { level[cpu] |= bit(id); pending[cpu] |= bit(id) }
      else { level[cpu] &= ~bit(id); pending[cpu] &= ~bit(id) }
    }
    return true
  }

  public mutating func writePending(_ cpu: Int, _ id: UInt32, _ value: Bool) -> Bool {
    guard cpu >= 0 && cpu < 512, validPrivate(id) else { return false }
    if id >= 16, edge[cpu] & bit(id) == 0, (level[cpu] & bit(id) != 0) != value {
      return false
    }
    if value { pending[cpu] |= bit(id) } else { pending[cpu] &= ~bit(id) }
    return true
  }

  fileprivate func bestPrivate(
    _ cpu: Int, group0Enabled: Bool, group1Enabled: Bool
  ) -> (id: UInt32, priority: UInt8, group1: Bool)? {
    guard isRedistributorEnabled(cpu) else { return nil }
    var best: (id: UInt32, priority: UInt8, group1: Bool)?
    var id: UInt32 = 0
    while id < 32 {
      let mask = bit(id)
      let isGroup1 = group1[cpu] & mask != 0
      if pending[cpu] & mask != 0, enabled[cpu] & mask != 0,
        isGroup1 ? group1Enabled : group0Enabled,
        let p = priority(cpu, id),
        higherPriority(p, than: priorityMask[cpu]),
        higherPriority(p, than: runningPriority[cpu])
      {
        if best == nil || higherPriority(p, than: best!.priority)
          || (p == best!.priority && id < best!.id)
        {
          best = (id, p, isGroup1)
        }
      }
      id += 1
    }
    return best
  }

  fileprivate mutating func activatePrivate(_ cpu: Int, _ id: UInt32) {
    pending[cpu] &= ~bit(id)
    active[cpu] |= bit(id)
  }

  fileprivate mutating func deactivatePrivate(_ cpu: Int, _ id: UInt32) -> Bool {
    guard cpu >= 0 && cpu < 512, validPrivate(id), active[cpu] & bit(id) != 0 else {
      return false
    }
    active[cpu] &= ~bit(id)
    if id >= 16, edge[cpu] & bit(id) == 0, level[cpu] & bit(id) != 0 {
      pending[cpu] |= bit(id)
    }
    return true
  }

  fileprivate func activePrivatePriority(_ cpu: Int, _ id: UInt32) -> UInt8? {
    guard validPrivate(id), active[cpu] & bit(id) != 0 else { return nil }
    return priority(cpu, id)
  }

  fileprivate mutating func setRunningPriority(_ cpu: Int, _ value: UInt8) {
    runningPriority[cpu] = value
  }

  fileprivate func currentRunningPriority(_ cpu: Int) -> UInt8 {
    runningPriority[cpu]
  }

  /// Snapshot one CPU's private interrupt state. The running priority is
  /// derived and recomputed on restore, so it is not part of the image.
  public func capture(cpu: Int) -> ArmGicv3CpuState? {
    guard cpu >= 0 && cpu < 512 else { return nil }
    var state = ArmGicv3CpuState()
    state.words[ArmGicv3CpuState.enabled] = enabled[cpu]
    state.words[ArmGicv3CpuState.pending] = pending[cpu]
    state.words[ArmGicv3CpuState.active] = active[cpu]
    state.words[ArmGicv3CpuState.level] = level[cpu]
    state.words[ArmGicv3CpuState.edge] = edge[cpu]
    state.words[ArmGicv3CpuState.group1] = group1[cpu]
    state.words[ArmGicv3CpuState.flags] =
      (redistributorEnabled[cpu] != 0 ? 1 : 0) | UInt64(priorityMask[cpu]) << 8
    for word in 0..<4 { state.words[ArmGicv3CpuState.priorities + word] = priorityWords[cpu * 4 + word] }
    return state
  }

  /// Install a snapshot. The image is validated as reachable before anything
  /// changes; the running priority is then recomputed from the active lines
  /// exactly as `recomputeRunningPriority` does after an end of interrupt,
  /// so restore cannot invent a priority ceiling no acknowledgement raised.
  public mutating func restore(cpu: Int, state: ArmGicv3CpuState) -> Bool {
    guard cpu >= 0 && cpu < 512, state.valid() else { return false }
    enabled[cpu] = state.words[ArmGicv3CpuState.enabled]
    pending[cpu] = state.words[ArmGicv3CpuState.pending]
    active[cpu] = state.words[ArmGicv3CpuState.active]
    level[cpu] = state.words[ArmGicv3CpuState.level]
    edge[cpu] = state.words[ArmGicv3CpuState.edge]
    group1[cpu] = state.words[ArmGicv3CpuState.group1]
    let flags = state.words[ArmGicv3CpuState.flags]
    redistributorEnabled[cpu] = flags & 1 != 0 ? 1 : 0
    priorityMask[cpu] = UInt8(flags >> 8 & 0xff)
    for word in 0..<4 { priorityWords[cpu * 4 + word] = state.words[ArmGicv3CpuState.priorities + word] }
    var best: UInt8 = 0xff
    for id: UInt32 in 0..<32 where active[cpu] & (UInt64(1) << id) != 0 {
      if let p = priority(cpu, id), higherPriority(p, than: best) { best = p }
    }
    runningPriority[cpu] = best
    return true
  }
}

public enum VGicv3InterruptSource: Equatable {
  case cpuInterface
  case its(device: UInt32, event: UInt32, collection: UInt32)
}

public struct VGicv3Interrupt: Equatable {
  public let id: UInt32
  public let priority: UInt8
  public let group1: Bool
  public let cpu: Int
  public let source: VGicv3InterruptSource

  public init(
    id: UInt32, priority: UInt8, group1: Bool, cpu: Int,
    source: VGicv3InterruptSource = .cpuInterface
  ) {
    self.id = id
    self.priority = priority
    self.group1 = group1
    self.cpu = cpu
    self.source = source
  }
}

/// The vGICv3 distributor and redistributors for one VM. Affinities are
/// supplied by the kernel's CPU-topology object at creation; the VMM never
/// chooses them. Exact-affinity SPIs target one CPU. A 1-of-N route chooses
/// the lowest-index participating CPU, making direct-injection ownership
/// deterministic while preserving the architecture's external-arbitration
/// freedom.
public struct VGicv3 {
  public let cpuCount: Int
  public var its: VGicv3ITS
  private var distributor = VGicv3Distributor()
  private var redistributors = VGicv3Redistributors()
  private var affinity: InlineArray<512, UInt32>
  private var participating: InlineArray<8, UInt64>
  private var group0Enabled: InlineArray<512, UInt8>
  private var group1Enabled: InlineArray<512, UInt8>

  public init?(cpuCount: Int, lpiLimit: UInt32 = 65536, affinityOf: (Int) -> UInt32) {
    guard cpuCount > 0 && cpuCount <= 512,
      let its = VGicv3ITS(cpuCount: cpuCount, lpiLimit: lpiLimit)
    else { return nil }
    self.cpuCount = cpuCount
    self.its = its
    affinity = .init(repeating: 0)
    participating = .init(repeating: 0)
    group0Enabled = .init(repeating: 0)
    group1Enabled = .init(repeating: 0)
    for cpu in 0..<cpuCount { affinity[cpu] = affinityOf(cpu) & 0x00ff_ffff }
  }

  private func validCpu(_ cpu: Int) -> Bool { cpu >= 0 && cpu < cpuCount }

  public mutating func setDistributorEnabled(_ value: Bool) {
    distributor.setDistributorEnabled(value)
  }

  public mutating func setAffinityRouting(_ value: Bool) -> Bool {
    distributor.setAffinityRouting(value)
  }

  public mutating func setCpuParticipating(_ cpu: Int, _ value: Bool) -> Bool {
    guard validCpu(cpu) else { return false }
    let mask = UInt64(1) << UInt64(cpu % 64)
    if value { participating[cpu / 64] |= mask } else { participating[cpu / 64] &= ~mask }
    return true
  }

  public func cpuIsParticipating(_ cpu: Int) -> Bool {
    validCpu(cpu) && participating[cpu / 64] & (UInt64(1) << UInt64(cpu % 64)) != 0
  }

  public mutating func setGroupEnables(_ cpu: Int, group0: Bool, group1: Bool) -> Bool {
    guard validCpu(cpu) else { return false }
    group0Enabled[cpu] = group0 ? 1 : 0
    group1Enabled[cpu] = group1 ? 1 : 0
    return true
  }

  /// The current virtual CPU-interface group enables. Direct-injection
  /// residency needs this exact serialized state rather than a second copy
  /// supplied by machine composition.
  public func groupEnables(_ cpu: Int) -> (group0: Bool, group1: Bool)? {
    guard validCpu(cpu) else { return nil }
    return (group0Enabled[cpu] != 0, group1Enabled[cpu] != 0)
  }

  public mutating func configureSPI(_ id: UInt32, edgeTriggered: Bool) -> Bool {
    distributor.configureSPI(id, edgeTriggered: edgeTriggered)
  }
  public mutating func setSPIEnabled(_ id: UInt32, _ value: Bool) -> Bool {
    distributor.setSPIEnabled(id, value)
  }
  public mutating func setSPIGroup1(_ id: UInt32, _ value: Bool) -> Bool {
    distributor.setSPIGroup1(id, value)
  }
  public mutating func setSPIPriority(_ id: UInt32, _ value: UInt8) -> Bool {
    distributor.setSPIPriority(id, value)
  }
  public mutating func setSPIRoute(_ id: UInt32, _ value: UInt32) -> Bool {
    distributor.setSPIRoute(id, value)
  }
  public mutating func signalSPI(_ id: UInt32, asserted: Bool) -> Bool {
    distributor.signalSPI(id, asserted: asserted)
  }
  public mutating func writeSPIPending(_ id: UInt32, _ value: Bool) -> Bool {
    distributor.writeSPIPending(id, value)
  }
  public func spiIsPending(_ id: UInt32) -> Bool? {
    distributor.spiIsPending(id)
  }
  public func spiIsActive(_ id: UInt32) -> Bool? {
    distributor.spiIsActive(id)
  }

  public mutating func setRedistributorEnabled(_ cpu: Int, _ value: Bool) -> Bool {
    validCpu(cpu) && redistributors.setRedistributorEnabled(cpu, value)
  }
  public mutating func configurePPI(_ cpu: Int, _ id: UInt32, edgeTriggered: Bool) -> Bool {
    validCpu(cpu) && redistributors.configurePPI(cpu, id, edgeTriggered: edgeTriggered)
  }
  public mutating func setPrivateEnabled(_ cpu: Int, _ id: UInt32, _ value: Bool) -> Bool {
    validCpu(cpu) && redistributors.setEnabled(cpu, id, value)
  }
  public mutating func setPrivateGroup1(_ cpu: Int, _ id: UInt32, _ value: Bool) -> Bool {
    validCpu(cpu) && redistributors.setGroup1(cpu, id, value)
  }
  public mutating func setPrivatePriority(_ cpu: Int, _ id: UInt32, _ value: UInt8) -> Bool {
    validCpu(cpu) && redistributors.setPriority(cpu, id, value)
  }
  public mutating func setPriorityMask(_ cpu: Int, _ value: UInt8) -> Bool {
    validCpu(cpu) && redistributors.setPriorityMask(cpu, value)
  }
  public mutating func receiveSGI(_ cpu: Int, _ id: UInt32) -> Bool {
    validCpu(cpu) && redistributors.receiveSGI(cpu, id)
  }
  public mutating func signalPPI(_ cpu: Int, _ id: UInt32, asserted: Bool) -> Bool {
    validCpu(cpu) && redistributors.signalPPI(cpu, id, asserted: asserted)
  }
  public mutating func writePrivatePending(_ cpu: Int, _ id: UInt32, _ value: Bool) -> Bool {
    validCpu(cpu) && redistributors.writePending(cpu, id, value)
  }

  /// §24.4 snapshot and restore of one vCPU's private interrupt state.
  /// Restore validates the complete image before any bitmap changes, so a
  /// malformed migration image leaves the controller untouched.
  public func captureCpuInterruptState(_ cpu: Int) -> ArmGicv3CpuState? {
    validCpu(cpu) ? redistributors.capture(cpu: cpu) : nil
  }
  public mutating func restoreCpuInterruptState(_ cpu: Int, state: ArmGicv3CpuState) -> Bool {
    validCpu(cpu) && redistributors.restore(cpu: cpu, state: state)
  }

  private func spiTarget(_ id: UInt32) -> Int? {
    var firstOneOfN: Int?
    for cpu in 0..<cpuCount {
      let participating = cpuIsParticipating(cpu) && redistributors.isRedistributorEnabled(cpu)
      guard distributor.spiRouteMatches(
        id, cpu: cpu, affinity: affinity[cpu], participating: participating)
      else { continue }
      // Legacy target masks and exact affinity routes name definite CPUs;
      // the first match is the endpoint. A 1-of-N route matches every
      // participant, so arbitration picks one deterministic endpoint and
      // two copies can never be injected.
      guard let bits = distributor.spiRouteValue(id) else { return nil }
      if !distributor.affinityRouting || bits & 0x8000_0000 == 0 { return cpu }
      if firstOneOfN == nil { firstOneOfN = cpu }
    }
    return firstOneOfN
  }

  /// The highest-priority interrupt that may be presented to this CPU now.
  /// The scan bounds are architectural or fixed VM resources; no guest-controlled
  /// table length or linked list is walked. LPIs are nonsecure Group 1 and
  /// participate only when both group and redistributor delivery are enabled.
  public func highestInterrupt(for cpu: Int) -> VGicv3Interrupt? {
    guard validCpu(cpu) else { return nil }
    let g0 = group0Enabled[cpu] != 0
    let g1 = group1Enabled[cpu] != 0
    let mask = redistributors.currentPriorityMask(cpu) ?? 0
    let running = redistributors.currentRunningPriority(cpu)
    let privateBest = redistributors.bestPrivate(cpu, group0Enabled: g0, group1Enabled: g1)
    let sharedBest = distributor.bestSPI(
      group0Enabled: g0, group1Enabled: g1,
      priorityMask: mask, runningPriority: running
    ) { spiTarget($0) == cpu }
    let lpiBest = g1 && redistributors.isRedistributorEnabled(cpu)
      ? its.highestPending(cpu: cpu, priorityMask: mask, runningPriority: running)
      : nil

    var best: VGicv3Interrupt?
    func consider(
      id: UInt32, priority: UInt8, group1: Bool,
      source: VGicv3InterruptSource = .cpuInterface
    ) {
      if best == nil || higherPriority(priority, than: best!.priority)
        || (priority == best!.priority && id < best!.id)
      {
        best = VGicv3Interrupt(
          id: id, priority: priority, group1: group1, cpu: cpu, source: source)
      }
    }
    if let privateBest {
      consider(id: privateBest.id, priority: privateBest.priority, group1: privateBest.group1)
    }
    if let sharedBest {
      consider(id: sharedBest.id, priority: sharedBest.priority, group1: sharedBest.group1)
    }
    if let lpiBest {
      consider(
        id: lpiBest.intid, priority: lpiBest.priority, group1: true,
        source: .its(
          device: lpiBest.device, event: lpiBest.event, collection: lpiBest.collection))
    }
    return best
  }

  /// Acknowledge the currently highest interrupt: pending becomes active and
  /// the running priority is raised. State changes under one controller lock
  /// with the list-register write, so a failed write cannot half-consume it.
  /// For an LPI the complete ITS tuple is validated before the write; the
  /// same lock makes the post-write acknowledgement incapable of failing.
  public mutating func activateForInjection(
    _ cpu: Int, count: Int, empty: UInt64,
    write: (Int, UInt64) -> Bool
  ) -> VGicv3Interrupt? {
    guard validCpu(cpu), let interrupt = highestInterrupt(for: cpu) else { return nil }
    var lpi: VGicItsTranslation?
    if case .its(let device, let event, let collection) = interrupt.source {
      let candidate = VGicItsTranslation(
        device: device, event: event, collection: collection, intid: interrupt.id,
        cpu: cpu, priority: interrupt.priority)
      guard its.canAcknowledge(candidate) else { return nil }
      lpi = candidate
    }
    guard let listEntry = ArmVirtualIRQ(interrupt: interrupt.id, priority: interrupt.priority),
      listEntry.inject(count: count, empty: empty, write: write)
    else { return nil }
    if let lpi {
      guard its.acknowledge(lpi) else { return nil }
    } else if interrupt.id < 32 {
      redistributors.activatePrivate(cpu, interrupt.id)
    } else {
      distributor.activateSPI(interrupt.id, cpu: cpu)
    }
    let running = redistributors.currentRunningPriority(cpu)
    redistributors.setRunningPriority(
      cpu, higherPriority(interrupt.priority, than: running) ? interrupt.priority : running)
    return interrupt
  }

  /// Complete priority drop and deactivation for an active interrupt. EOIs in
  /// the wrong order do not manufacture ownership of another line. A still
  /// asserted level input is repended by the line state machine itself.
  public mutating func endOfInterrupt(_ cpu: Int, _ id: UInt32) -> Bool {
    guard validCpu(cpu) else { return false }
    let ended: Bool
    if id < 32 {
      ended = redistributors.deactivatePrivate(cpu, id)
    } else if id < 1020 {
      ended = distributor.deactivateSPI(id, cpu: cpu)
    } else {
      ended = its.endOfInterrupt(cpu: cpu, intid: id)
    }
    guard ended else { return false }
    recomputeRunningPriority(cpu)
    return true
  }

  private mutating func recomputeRunningPriority(_ cpu: Int) {
    var best: UInt8 = 0xff
    var id: UInt32 = 0
    while id < 32 {
      if let p = redistributors.activePrivatePriority(cpu, id), higherPriority(p, than: best) {
        best = p
      }
      id += 1
    }
    id = 32
    while id < 1020 {
      if let p = distributor.activeSPIPriority(id, cpu: cpu), higherPriority(p, than: best) { best = p }
      id += 1
    }
    let lpiPriority = its.activePriority(cpu: cpu)
    if higherPriority(lpiPriority, than: best) { best = lpiPriority }
    redistributors.setRunningPriority(cpu, best)
  }
}
