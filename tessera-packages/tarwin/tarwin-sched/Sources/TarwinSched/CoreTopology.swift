/// Firmware's account of one logical CPU's place in a physical core: the
/// compact identifier of the core it is a hardware thread of, and whether
/// its processor model leaks between the hardware threads of one core
/// (the train's speculation table, section 25.8). Core identifiers are
/// normalized at the platform boundary: for `c` cores they are `0..<c`.
public struct SchedulerCPUCoreDescription: Equatable, Sendable {
  public let core: UInt32
  public let vulnerableToSiblingLeak: Bool

  public init(core: UInt32, vulnerableToSiblingLeak: Bool) {
    self.core = core
    self.vulnerableToSiblingLeak = vulnerableToSiblingLeak
  }
}

/// Caller-pinned record of one physical core. It embeds the shared
/// `SchedulerIsolatedCore` the sibling run queues attach to, so its address
/// must not change while those queues live.
public struct SchedulerCoreSlot {
  var core = SchedulerIsolatedCore()
  var first: UInt32 = 0
  var count: UInt8 = 0
  var isolated = false
  public init() {}
}

/// Caller-pinned record of one logical CPU's core and hardware-thread lane.
public struct SchedulerCPULane {
  var core: UInt32 = 0
  var lane: UInt8 = 0
  public init() {}
}

public enum SchedulerCoreTopologyFailure: Equatable, Sendable {
  /// The buffers disagree in length, are empty or exceed the CPU ceiling.
  case malformedStorage
  /// A description names a core outside the supplied core storage.
  case unknownCore(cpu: Int)
  /// A core carries more hardware threads than one isolated core can.
  case tooManySiblings(core: UInt32)
  /// The same run queue was supplied for two logical CPUs.
  case duplicateQueue(cpu: Int)
  /// A sibling queue of a core that must be isolated is not idle, already
  /// belongs to a core, or is inside a kernel floating-point bracket.
  case queueNotAttachable(cpu: Int)
}

/// Outcome of composing the machine's core topology.
public enum SchedulerCoreTopologyBuild<Machine: SchedulerMachine>: ~Copyable {
  case built(SchedulerCoreTopology<Machine>)
  case refused(SchedulerCoreTopologyFailure)
}

/// The kernel's composition of core scheduling (section 25.8) from the
/// firmware topology and the hardening decision. Built once, before any
/// thread runs: every core that has two or more hardware threads, at least
/// one of them on a vulnerable processor model, has its sibling run queues
/// attached to one shared `SchedulerIsolatedCore` when core scheduling is
/// required. Afterwards the composition asks it, per CPU, what a sibling
/// executes (wake placement) and settles the core after each scheduler
/// operation on one of its hardware threads.
///
/// A refused topology leaves every queue as it was: the firmware account and
/// each queue are checked before the first attach, and a queue named by two
/// cores, which only its second attach reveals, undoes the attaches made
/// before it. All storage
/// is the caller's, pinned for the lifetime of the run queues, and
/// serialized with them by the scheduler composition lock. Every query and
/// `settle` touch one core only: their cost is bounded by the hardware
/// threads of a core, never by the machine's CPUs or threads.
public struct SchedulerCoreTopology<Machine: SchedulerMachine>: ~Copyable, @unchecked Sendable {
  private let cores: UnsafeMutableBufferPointer<SchedulerCoreSlot>
  private let lanes: UnsafeMutableBufferPointer<SchedulerCPULane>
  private let siblings: UnsafeMutableBufferPointer<UnsafeMutablePointer<SchedulerHeart<Machine>>>
  /// Cores whose hardware threads are held to "same job or idle".
  public let isolatedCoreCount: Int

  /// `hearts[i]` and `descriptions[i]` describe logical CPU `i`. `lanes` and
  /// `siblings` hold one element per CPU; `cores` one per physical core.
  @unsafe public static func build(
    hearts: UnsafeBufferPointer<UnsafeMutablePointer<SchedulerHeart<Machine>>>,
    descriptions: UnsafeBufferPointer<SchedulerCPUCoreDescription>,
    coreSchedulingRequired: Bool,
    cores: UnsafeMutableBufferPointer<SchedulerCoreSlot>,
    lanes: UnsafeMutableBufferPointer<SchedulerCPULane>,
    siblings: UnsafeMutableBufferPointer<UnsafeMutablePointer<SchedulerHeart<Machine>>>
  ) -> SchedulerCoreTopologyBuild<Machine> {
    let n = hearts.count
    guard n != 0, n <= SchedulerSMPCoordinator<Machine>.maximumCPUs, descriptions.count == n,
      lanes.count == n, siblings.count == n, !cores.isEmpty, cores.count <= n
    else { return .refused(.malformedStorage) }

    for c in cores.indices { cores[c] = SchedulerCoreSlot() }
    for i in 0..<n {
      let id = descriptions[i].core
      guard id < UInt32(cores.count) else { return .refused(.unknownCore(cpu: i)) }
      let c = Int(id)
      guard Int(cores[c].count) < SchedulerIsolatedCore.maximumSiblings else {
        return .refused(.tooManySiblings(core: id))
      }
      cores[c].count += 1
      if descriptions[i].vulnerableToSiblingLeak { cores[c].isolated = true }
    }
    var offset: UInt32 = 0
    var isolatedCores = 0
    for c in cores.indices {
      cores[c].first = offset
      offset += UInt32(cores[c].count)
      cores[c].isolated = coreSchedulingRequired && cores[c].isolated && cores[c].count > 1
      if cores[c].isolated { isolatedCores += 1 }
      cores[c].count = 0
    }
    for i in 0..<n {
      let c = Int(descriptions[i].core)
      let lane = cores[c].count
      // A queue supplied twice inside one core would attach twice; across
      // cores it would be dispatched under two cores' rules.
      let start = Int(cores[c].first)
      for other in start..<(start + Int(lane)) where siblings[other] == hearts[i] {
        return .refused(.duplicateQueue(cpu: i))
      }
      siblings[start + Int(lane)] = hearts[i]
      lanes[i] = SchedulerCPULane()
      lanes[i].core = descriptions[i].core
      lanes[i].lane = lane
      cores[c].count = lane + 1
      if cores[c].isolated {
        guard hearts[i].pointee.canAttachIsolatedCore else {
          return .refused(.queueNotAttachable(cpu: i))
        }
      } else if hearts[i].pointee.enforcesCoreIsolation {
        // Already a hardware thread of some other core: this topology could
        // not settle it.
        return .refused(.queueNotAttachable(cpu: i))
      }
    }
    // Distinct queues cannot fail here after the preflight. A queue named
    // for two CPUs of different cores does: on its second attach when both
    // cores are isolated, or by being attached although its other core is
    // not. Every attach made so far is then undone, so a refused topology
    // changes nothing. (A queue repeated among cores that are not isolated
    // is attached nowhere and answers the same for both CPUs.)
    guard let base = cores.baseAddress else { return .refused(.malformedStorage) }
    var attached = 0
    var duplicate: Int? = nil
    while attached < n, duplicate == nil {
      let i = attached
      if cores[Int(lanes[i].core)].isolated {
        let core = Self.sharedCore(base.advanced(by: Int(lanes[i].core)))
        if unsafe !hearts[i].pointee.attachIsolatedCore(core, lane: Int(lanes[i].lane)) {
          duplicate = i
          break
        }
      }
      attached += 1
    }
    if duplicate == nil {
      for i in 0..<n
      where !cores[Int(lanes[i].core)].isolated && hearts[i].pointee.enforcesCoreIsolation {
        duplicate = i
        break
      }
    }
    if let duplicate {
      for done in 0..<attached where cores[Int(lanes[done].core)].isolated {
        hearts[done].pointee.detachIsolatedCore()
      }
      return .refused(.duplicateQueue(cpu: duplicate))
    }
    return .built(
      SchedulerCoreTopology(
        cores: cores, lanes: lanes, siblings: siblings, isolatedCoreCount: isolatedCores))
  }

  /// The shared core inside a pinned slot. `core` is the slot's first stored
  /// property, so the slot's address is the core's; the pointer stays valid
  /// as long as the caller's pinned storage does.
  private static func sharedCore(
    _ slot: UnsafeMutablePointer<SchedulerCoreSlot>
  ) -> UnsafeMutablePointer<SchedulerIsolatedCore> {
    UnsafeMutableRawPointer(slot).assumingMemoryBound(to: SchedulerIsolatedCore.self)
  }

  private init(
    cores: UnsafeMutableBufferPointer<SchedulerCoreSlot>,
    lanes: UnsafeMutableBufferPointer<SchedulerCPULane>,
    siblings: UnsafeMutableBufferPointer<UnsafeMutablePointer<SchedulerHeart<Machine>>>,
    isolatedCoreCount: Int
  ) {
    self.cores = cores
    self.lanes = lanes
    self.siblings = siblings
    self.isolatedCoreCount = isolatedCoreCount
  }

  public var cpuCount: Int { lanes.count }

  /// Whether `cpu` is a hardware thread of an isolated core; the value for
  /// `SchedulerCPUReference.isolatedSiblings`.
  public borrowing func isolatesSiblings(cpu: Int) -> Bool {
    guard cpu >= 0, cpu < lanes.count else { return false }
    return cores[Int(lanes[cpu].core)].isolated
  }

  /// Hardware threads of the core `cpu` belongs to, itself included.
  public borrowing func hardwareThreads(ofCoreContaining cpu: Int) -> Int {
    guard cpu >= 0, cpu < lanes.count else { return 0 }
    return Int(cores[Int(lanes[cpu].core)].count)
  }

  /// The job a sibling hardware thread of `cpu`'s isolated core executes,
  /// zero when every sibling is idle or the core is not isolated. Siblings
  /// execute one job, so the first one found is the core's.
  public borrowing func runningSiblingJob(cpu: Int) -> UInt64 {
    guard cpu >= 0, cpu < lanes.count else { return 0 }
    let c = Int(lanes[cpu].core)
    guard cores[c].isolated else { return 0 }
    let own = Int(lanes[cpu].lane)
    for lane in 0..<Int(cores[c].count) where lane != own {
      if let job = cores[c].core.executingJob(lane: lane) { return job }
    }
    return 0
  }

  /// The placement snapshot of `cpu` for a wake or balance decision.
  public borrowing func environment(
    cpu: Int, online: Bool, thermalHeadroom: Bool
  ) -> SchedulerCPUEnvironment {
    SchedulerCPUEnvironment(
      online: online, thermalHeadroom: thermalHeadroom,
      runningSiblingJob: runningSiblingJob(cpu: cpu))
  }

  /// The thread `cpu` keeps off the processor for the sake of the sibling
  /// rule, if any.
  public borrowing func hold(cpu: Int) -> SchedulerCoreHold? {
    guard cpu >= 0, cpu < lanes.count else { return nil }
    let c = Int(lanes[cpu].core)
    guard cores[c].isolated else { return nil }
    return cores[c].core.hold(lane: Int(lanes[cpu].lane))
  }

  /// Redispatch the siblings of `cpu`'s core that a scheduler operation on
  /// `cpu` left stale. Called after every such operation; on a core that is
  /// not isolated it does nothing. Returns the dispatches performed.
  @discardableResult
  public borrowing func settle(cpu: Int, now: UInt64) -> Int {
    guard cpu >= 0, cpu < lanes.count else { return 0 }
    let c = Int(lanes[cpu].core)
    guard cores[c].isolated, let base = cores.baseAddress else { return 0 }
    let first = Int(cores[c].first)
    let group = UnsafeBufferPointer(
      rebasing: siblings[first..<(first + Int(cores[c].count))])
    let core = Self.sharedCore(base.advanced(by: c))
    return settleIsolatedCore(core, siblings: group, now: now)
  }
}
