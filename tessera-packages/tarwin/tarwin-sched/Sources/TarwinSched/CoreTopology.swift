/// Firmware's account of one logical CPU's place in a physical core: the
/// compact identifier of the core it is a hardware thread of, and whether
/// its processor model leaks between the hardware threads of one core
/// (the train's speculation table, section 25.8). Core identifiers are
/// normalized at the platform boundary: for `c` cores they are `0..<c`.
public struct SchedulerCPUCoreDescription: Equatable, Sendable {
  public let core: UInt32
  public let vulnerableToSiblingLeak: Bool

  @_semantics("tarwin.context.any")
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
  /// The logical CPU attached at each hardware-thread lane, or `UInt16.max`.
  var members = InlineArray<8, UInt16>(repeating: .max)
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Caller-pinned record of one logical CPU's core and hardware-thread lane.
public struct SchedulerCPULane {
  var core: UInt16 = 0
  var lane: UInt16 = 0
  /// Boot-only duplicate-index slots; `build` zeroes them again in the lane
  /// fill before returning a topology.
  var duplicate0: UInt16 = 0
  var duplicate1: UInt16 = 0
  @_semantics("tarwin.context.any")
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
public enum SchedulerCoreTopologyBuild<Machine: SchedulerMachine & ~Copyable>: ~Copyable {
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
/// A refused topology leaves every queue as it was: duplicate queues, the
/// firmware account and each queue's attachability are all checked before
/// the first attach. All storage
/// is the caller's, pinned for the lifetime of the run queues, and
/// serialized with them by the scheduler composition lock. Every query and
/// `settle` touch one core only: their cost is bounded by the hardware
/// threads of a core, never by the machine's CPUs or threads.
@safe
public struct SchedulerCoreTopology<Machine: SchedulerMachine & ~Copyable>: ~Copyable, @unchecked Sendable {
  private let cores: UnsafeMutableBufferPointer<SchedulerCoreSlot>
  private let lanes: UnsafeMutableBufferPointer<SchedulerCPULane>
  private let siblings: UnsafeMutableBufferPointer<UnsafeMutablePointer<SchedulerHeart<Machine>>>
  /// Cores whose hardware threads are held to "same job or idle".
  public let isolatedCoreCount: Int

  /// `hearts[i]` and `descriptions[i]` describe logical CPU `i`. `lanes` and
  /// `siblings` hold one element per CPU; `cores` one per physical core.
  // Invariant: The caller of this `@unsafe` function vouches that every
  // buffer is valid for its count, that the three output buffers are pinned
  // and exclusively the topology's, and that every heart is live and
  // serialized with it. The counts are checked against the CPU count first; a
  // core identifier is checked below `cores.count` before it indexes `cores`;
  // `first` plus a lane is below the CPU count because the cores' counts sum
  // to it.
  @_semantics("tarwin.context.any")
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

    // A heart supplied for two CPUs is invalid even when neither core is
    // isolated: both CPUs would dispatch one machine context. Validate the
    // whole input before counting cores. `lanes` is output storage and is
    // rewritten below; until then its two boot-only entries per CPU are one
    // 2n-entry open-addressed index. The table never passes half full and the
    // duplicate check stays proportional to the machine's CPUs instead of
    // degrading into millions of probes at the section 32 ceiling (TS-109).
    for i in 0..<n { unsafe lanes[i] = SchedulerCPULane() }
    let tableEntries = 2 * n
    for i in 0..<n {
      let address = UInt(bitPattern: unsafe hearts[i])
      var probe = Int(mixedKernelThreadID(UInt64(address)) % UInt64(tableEntries))
      while true {
        let element = probe >> 1
        let stored: UInt16
        if probe & 1 == 0 {
          stored = unsafe lanes[element].duplicate0
        } else {
          stored = unsafe lanes[element].duplicate1
        }
        if stored == 0 {
          if probe & 1 == 0 {
            unsafe lanes[element].duplicate0 = UInt16(i) + 1
          } else {
            unsafe lanes[element].duplicate1 = UInt16(i) + 1
          }
          break
        }
        let other = Int(stored) - 1
        guard unsafe hearts[other] != hearts[i] else {
          return .refused(.duplicateQueue(cpu: i))
        }
        probe = probe + 1 == tableEntries ? 0 : probe + 1
      }
    }

    for c in cores.indices { unsafe cores[c] = SchedulerCoreSlot() }
    for i in 0..<n {
      let id = unsafe descriptions[i].core
      guard id < UInt32(cores.count) else { return .refused(.unknownCore(cpu: i)) }
      let c = Int(id)
      guard unsafe Int(cores[c].count) < SchedulerIsolatedCore.maximumSiblings else {
        return .refused(.tooManySiblings(core: id))
      }
      unsafe cores[c].count += 1
      if unsafe descriptions[i].vulnerableToSiblingLeak { unsafe cores[c].isolated = true }
    }
    var offset: UInt32 = 0
    var isolatedCores = 0
    for c in cores.indices {
      unsafe cores[c].first = offset
      unsafe offset += UInt32(cores[c].count)
      unsafe cores[c].isolated = unsafe coreSchedulingRequired && cores[c].isolated && cores[c].count > 1
      if unsafe cores[c].isolated { isolatedCores += 1 }
      unsafe cores[c].count = 0
    }
    for i in 0..<n {
      let c = unsafe Int(descriptions[i].core)
      let lane = unsafe cores[c].count
      let start = unsafe Int(cores[c].first)
      unsafe siblings[start + Int(lane)] = unsafe hearts[i]
      unsafe cores[c].members[Int(lane)] = UInt16(i)
      unsafe lanes[i] = SchedulerCPULane()
      unsafe lanes[i].core = UInt16(c)
      unsafe lanes[i].lane = UInt16(lane)
      unsafe cores[c].count = lane + 1
      if unsafe cores[c].isolated {
        guard unsafe hearts[i].pointee.canAttachIsolatedCore else {
          return .refused(.queueNotAttachable(cpu: i))
        }
      } else if unsafe hearts[i].pointee.enforcesCoreIsolation {
        // Already a hardware thread of some other core: this topology could
        // not settle it.
        return .refused(.queueNotAttachable(cpu: i))
      }
    }
    // The preflight has already established that every distinct queue is
    // attachable. Attach them only after all fallible input validation, so a
    // refused topology changes no queue.
    guard let base = cores.baseAddress else { return .refused(.malformedStorage) }
    for i in 0..<n where unsafe cores[Int(lanes[i].core)].isolated {
      let core = unsafe Self.sharedCore(base.advanced(by: Int(lanes[i].core)))
      precondition(unsafe hearts[i].pointee.attachIsolatedCore(core, lane: Int(lanes[i].lane)))
    }
    return unsafe .built(
      SchedulerCoreTopology(
        cores: cores, lanes: lanes, siblings: siblings, isolatedCoreCount: isolatedCores))
  }

  /// The shared core inside a pinned slot. `core` is the slot's first stored
  /// property, so the slot's address is the core's; the pointer stays valid
  /// as long as the caller's pinned storage does.
  // Invariant: `SchedulerCoreSlot` holds exactly one `SchedulerIsolatedCore`
  // as its first stored property, so the slot's address is the core's
  // address.
  @_semantics("tarwin.context.any")
  private static func sharedCore(
    _ slot: UnsafeMutablePointer<SchedulerCoreSlot>
  ) -> UnsafeMutablePointer<SchedulerIsolatedCore> {
    unsafe UnsafeMutableRawPointer(slot).assumingMemoryBound(to: SchedulerIsolatedCore.self)
  }

  // Invariant: Only `build` calls this, with the buffers it validated and
  // filled.
  @_semantics("tarwin.context.any")
  private init(
    cores: UnsafeMutableBufferPointer<SchedulerCoreSlot>,
    lanes: UnsafeMutableBufferPointer<SchedulerCPULane>,
    siblings: UnsafeMutableBufferPointer<UnsafeMutablePointer<SchedulerHeart<Machine>>>,
    isolatedCoreCount: Int
  ) {
    unsafe self.cores = unsafe cores
    unsafe self.lanes = unsafe lanes
    unsafe self.siblings = unsafe siblings
    self.isolatedCoreCount = isolatedCoreCount
  }

  // Invariant: Reads only the count of `lanes`.
  @_semantics("tarwin.context.any")
  public var cpuCount: Int { unsafe lanes.count }

  /// Whether `cpu` is a hardware thread of an isolated core; the value for
  /// `SchedulerCPUReference.isolatedSiblings`.
  // Invariant: `cores`, `lanes` and `siblings` are the buffers `build`
  // validated and filled: `lanes` has one entry per CPU, each lane names a
  // core index below `cores.count`, and each core's `first` and `count`
  // delimit its hearts inside `siblings`. `cpu` is checked against
  // `lanes.count` first.
  @_semantics("tarwin.context.any")
  public borrowing func isolatesSiblings(cpu: Int) -> Bool {
    guard cpu >= 0, unsafe cpu < lanes.count else { return false }
    return unsafe cores[Int(lanes[cpu].core)].isolated
  }

  /// Hardware threads of the core `cpu` belongs to, itself included.
  // Invariant: `cores`, `lanes` and `siblings` are the buffers `build`
  // validated and filled: `lanes` has one entry per CPU, each lane names a
  // core index below `cores.count`, and each core's `first` and `count`
  // delimit its hearts inside `siblings`. `cpu` is checked against
  // `lanes.count` first.
  @_semantics("tarwin.context.any")
  public borrowing func hardwareThreads(ofCoreContaining cpu: Int) -> Int {
    guard cpu >= 0, unsafe cpu < lanes.count else { return 0 }
    return unsafe Int(cores[Int(lanes[cpu].core)].count)
  }

  /// The logical CPU attached at `lane` of the core `cpu` belongs to. The
  /// lane count is `hardwareThreads(ofCoreContaining:)`; invalid input is nil.
  // Invariant: as `hardwareThreads(ofCoreContaining:)`; every lane below a
  // core's count was given its logical CPU by `build`.
  @_semantics("tarwin.context.any")
  public borrowing func siblingCPU(of cpu: Int, lane: Int) -> Int? {
    guard cpu >= 0, unsafe cpu < lanes.count, lane >= 0 else { return nil }
    let core = unsafe Int(lanes[cpu].core)
    guard unsafe lane < Int(cores[core].count) else { return nil }
    let member = unsafe cores[core].members[lane]
    return member == .max ? nil : Int(member)
  }

  /// The job a sibling hardware thread of `cpu`'s isolated core executes,
  /// zero when every sibling is idle or the core is not isolated. Siblings
  /// execute one job, so the first one found is the core's.
  // Invariant: `cores`, `lanes` and `siblings` are the buffers `build`
  // validated and filled: `lanes` has one entry per CPU, each lane names a
  // core index below `cores.count`, and each core's `first` and `count`
  // delimit its hearts inside `siblings`. `cpu` is checked against
  // `lanes.count` first.
  @_semantics("tarwin.context.any")
  public borrowing func runningSiblingJob(cpu: Int) -> UInt64 {
    guard cpu >= 0, unsafe cpu < lanes.count else { return 0 }
    let c = unsafe Int(lanes[cpu].core)
    guard unsafe cores[c].isolated else { return 0 }
    let own = unsafe Int(lanes[cpu].lane)
    for lane in unsafe 0..<Int(cores[c].count) where lane != own {
      if let job = unsafe cores[c].core.executingJob(lane: lane) { return job }
    }
    return 0
  }

  /// The placement snapshot of `cpu` for a wake or balance decision.
  @_semantics("tarwin.context.any")
  public borrowing func environment(
    cpu: Int, online: Bool, thermalHeadroom: Bool
  ) -> SchedulerCPUEnvironment {
    SchedulerCPUEnvironment(
      online: online, thermalHeadroom: thermalHeadroom,
      runningSiblingJob: runningSiblingJob(cpu: cpu))
  }

  /// The thread `cpu` keeps off the processor for the sake of the sibling
  /// rule, if any.
  // Invariant: `cores`, `lanes` and `siblings` are the buffers `build`
  // validated and filled: `lanes` has one entry per CPU, each lane names a
  // core index below `cores.count`, and each core's `first` and `count`
  // delimit its hearts inside `siblings`. `cpu` is checked against
  // `lanes.count` first.
  @_semantics("tarwin.context.any")
  public borrowing func hold(cpu: Int) -> SchedulerCoreHold? {
    guard cpu >= 0, unsafe cpu < lanes.count else { return nil }
    let c = unsafe Int(lanes[cpu].core)
    guard unsafe cores[c].isolated else { return nil }
    return unsafe cores[c].core.hold(lane: Int(lanes[cpu].lane))
  }

  /// Redispatch the siblings of `cpu`'s core that a scheduler operation on
  /// `cpu` left stale. Called after every such operation; on a core that is
  /// not isolated it does nothing. Returns the dispatches performed.
  // Invariant: `cores`, `lanes` and `siblings` are the buffers `build`
  // validated and filled: `lanes` has one entry per CPU, each lane names a
  // core index below `cores.count`, and each core's `first` and `count`
  // delimit its hearts inside `siblings`. `cpu` is checked against
  // `lanes.count` first, and the rebased group is the core's own range of
  // `siblings`.
  @discardableResult
  @_semantics("tarwin.context.any")
  public borrowing func settle(cpu: Int, now: UInt64) -> Int {
    guard cpu >= 0, unsafe cpu < lanes.count else { return 0 }
    let c = unsafe Int(lanes[cpu].core)
    guard unsafe cores[c].isolated, let base = unsafe cores.baseAddress else { return 0 }
    let first = unsafe Int(cores[c].first)
    let group = unsafe UnsafeBufferPointer(
      rebasing: siblings[first..<(first + Int(cores[c].count))])
    let core = unsafe Self.sharedCore(base.advanced(by: c))
    return unsafe settleIsolatedCore(core, siblings: group, now: now)
  }
}
