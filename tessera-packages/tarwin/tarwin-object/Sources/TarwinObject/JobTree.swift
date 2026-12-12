/// Normalized kernel policy. ABI decoders resolve ordinary inherited axes
/// before constructing this value; realtime nil is itself the normalized
/// no-additional-constraint form. Larger QoS, band and I/O ranks are more
/// privileged.
public struct JobLimits: Equatable, Sendable {
  public var processes: UInt32
  public var threadsPerProcess: UInt32
  public var handlesPerProcess: UInt32
  public var footprint: UInt64
  public var cpuShare: UInt32
  /// Cap on the total deadline-class reservation processes in this job may
  /// hold at once, in parts per billion of one core. Nil states that the job
  /// adds no cap of its own and inherits its ancestry; a value, including
  /// `.max`, is an explicit ceiling for tightening validation.
  public var realtimeLimitPpb: UInt64?
  public var maxQos: UInt8
  public var jetsamBand: UInt8
  public var ioRank: UInt8
  public var entitlements: UInt64
  public var denials: UInt32
  public var killOnClose: Bool

  @_semantics("tarwin.context.any")
  public init(
    processes: UInt32, threadsPerProcess: UInt32, handlesPerProcess: UInt32,
    footprint: UInt64, cpuShare: UInt32, realtimeLimitPpb: UInt64? = nil, maxQos: UInt8,
    jetsamBand: UInt8, ioRank: UInt8, entitlements: UInt64, denials: UInt32, killOnClose: Bool
  ) {
    self.processes = processes
    self.threadsPerProcess = threadsPerProcess
    self.handlesPerProcess = handlesPerProcess
    self.footprint = footprint
    self.cpuShare = cpuShare
    self.realtimeLimitPpb = realtimeLimitPpb
    self.maxQos = maxQos
    self.jetsamBand = jetsamBand
    self.ioRank = ioRank
    self.entitlements = entitlements
    self.denials = denials
    self.killOnClose = killOnClose
  }
  @_semantics("tarwin.context.any")
  private static func inheritedRealtimeLimit(_ own: UInt64?, _ ancestor: UInt64?) -> UInt64? {
    switch (own, ancestor) {
    case let (own?, ancestor?): min(own, ancestor)
    case let (own?, nil): own
    case let (nil, ancestor?): ancestor
    case (nil, nil): nil
    }
  }

  /// Whether every axis is no wider than `other`. For realtime, nil is the
  /// normalized representation of no additional job constraint, so it is
  /// within every ceiling; an explicit value must tighten an explicit
  /// ancestor ceiling. Other axes have already been resolved by their ABI
  /// decoders and therefore compare directly.
  @_semantics("tarwin.context.any")
  fileprivate func withinCeiling(_ other: Self) -> Bool {
    let realtimeWithin: Bool
    if let own = realtimeLimitPpb, let ancestor = other.realtimeLimitPpb {
      realtimeWithin = own <= ancestor
    } else {
      realtimeWithin = true
    }
    return processes <= other.processes && threadsPerProcess <= other.threadsPerProcess
      && handlesPerProcess <= other.handlesPerProcess && footprint <= other.footprint
      && cpuShare <= other.cpuShare && realtimeWithin && maxQos <= other.maxQos
      && jetsamBand <= other.jetsamBand && ioRank <= other.ioRank
      && entitlements & ~other.entitlements == 0 && other.denials & ~denials == 0
      && (!other.killOnClose || killOnClose)
  }

  fileprivate var valid: Bool {
    @_semantics("tarwin.context.any")
    get {
      // Tarwin §32's architectural ceilings are not merely implementation
      // capacity: wider policy values cannot be represented by the kernel's
      // 20-bit handle index or per-process thread table contract. Reject them
      // rather than letting a job believe it granted impossible width.
      processes <= 1_048_576 && threadsPerProcess <= ThreadLayout.maximumPerProcess
        && handlesPerProcess <= HandleLayout.maximumSlots && maxQos <= 5 && jetsamBand <= 6
        && denials & ~7 == 0
    }
  }
  @_semantics("tarwin.context.any")
  fileprivate func bounded(by other: Self) -> Self {
    Self(
      processes: min(processes, other.processes),
      threadsPerProcess: min(threadsPerProcess, other.threadsPerProcess),
      handlesPerProcess: min(handlesPerProcess, other.handlesPerProcess),
      footprint: min(footprint, other.footprint),
      cpuShare: min(cpuShare, other.cpuShare),
      realtimeLimitPpb: Self.inheritedRealtimeLimit(realtimeLimitPpb, other.realtimeLimitPpb),
      maxQos: min(maxQos, other.maxQos),
      jetsamBand: min(jetsamBand, other.jetsamBand), ioRank: min(ioRank, other.ioRank),
      entitlements: entitlements & other.entitlements, denials: denials | other.denials,
      killOnClose: killOnClose || other.killOnClose)
  }
}

/// Tarwin §32 "Threads per process": the width a process gets when no job
/// policy states one, and the widest a policy may state.
public enum ThreadLayout {
  public static let defaultPerProcess: UInt32 = 8_192
  public static let maximumPerProcess: UInt32 = 65_536
}

extension JobLimits {
  /// Threads per process for a job created with `requested` beneath a job
  /// whose effective policy allows `ceiling`. Zero states no width: the job
  /// gets the default, or the ceiling where an ancestor is already narrower.
  /// A stated width is returned as it is; whether it loosens the ceiling is
  /// the caller's tightening check.
  @_semantics("tarwin.context.any")
  public static func threadsPerProcess(requested: UInt32, ceiling: UInt32) -> UInt32 {
    requested == 0 ? min(ThreadLayout.defaultPerProcess, ceiling) : requested
  }
  /// Handles per process, by the same rule (§9.3.3).
  @_semantics("tarwin.context.any")
  public static func handlesPerProcess(requested: UInt32, ceiling: UInt32) -> UInt32 {
    requested == 0 ? min(HandleLayout.defaultSlots, ceiling) : requested
  }
}

/// The effect of an idempotent job-state operation. `unchanged` is still a
/// successful use of the operation; it only means no standing changed and no
/// member process needs a scheduler kick.
public enum JobStateTransition: Equatable, Sendable {
  case changed
  /// The job's own bit changed, but an ancestor already imposed the same
  /// effective state, so no member's current standing changed.
  case latent
  case unchanged
  case refused
}

public struct JobKey: Equatable {
  fileprivate let slot: Int
  fileprivate let generation: UInt64
  public let id: UInt64
  /// The job's position in the tree's job storage, below the count the tree
  /// was given. A composition keeps its own per-job state in a parallel
  /// array at this index; the position names another job once this one is
  /// removed.
  public var index: Int { @_semantics("tarwin.context.any") get { slot } }
}
public struct ProcessKey: Equatable {
  fileprivate let slot: Int
  fileprivate let generation: UInt64
  public let id: UInt64
  /// Kernel memory that exists for the process from its creation edge until
  /// teardown, before any memory-manager or external-owner footprint report.
  /// It is part of the member's total footprint and can never be resized
  /// away while the process exists.
  public let fixedFootprint: UInt64
  /// The process's position in the tree's member storage, below the count
  /// the tree was given; it names another process once this one is detached.
  public var index: Int { @_semantics("tarwin.context.any") get { slot } }
}
public struct JobUsage: Equatable {
  public fileprivate(set) var processes: UInt32 = 0
  public fileprivate(set) var footprint: UInt64 = 0
  /// Kernel memory charged to this job or any job beneath it on behalf of the
  /// objects it owns (Tarwin §9.1 "its owning job (for accounting)", §13.13).
  /// It is not process footprint: object lifetime is handle ownership, not the
  /// lifetime of whichever process created the object, so process teardown
  /// never moves it. It consumes the same memory ceiling as footprint does.
  public fileprivate(set) var kernelMemory: UInt64 = 0
}

/// The job inputs of one deadline-reservation admission (Tarwin §12.3 rule 3).
/// `usedPpb` excludes the reservation being replaced, and `limitPpb` is the
/// tightest room remaining under the job's own cap and every ancestor's cap.
/// The scheduler's admission uses the pair exactly as it uses cluster capacity
/// figures; the transaction form below validates and commits the same walk.
public struct JobRealtimeTerms: Equatable, Sendable {
  public let usedPpb: UInt64
  public let limitPpb: UInt64

  @_semantics("tarwin.context.any")
  public init(usedPpb: UInt64, limitPpb: UInt64) {
    self.usedPpb = usedPpb
    self.limitPpb = limitPpb
  }
}

/// Snapshot used for JobInfo production. CPU time is supplied by the scheduler
/// because the object registry enforces membership/lifetime, not timekeeping.
public struct JobInfoValues: Equatable {
  public let jobId: UInt64
  public let parentJobId: UInt64
  public let processCount: UInt32
  public let childJobCount: UInt32
  public let state: UInt32
  public let residentBytes: UInt64
  public let cpuTime: UInt64
}
public enum ReturnGate: Equatable, Sendable { case run, frozen, terminate }

/// What a process's place in the job tree means for the rest of the kernel
/// (Tarwin §11.1): whether it runs, is frozen (it uses no CPU and is first
/// in line for memory reclamation) or is to terminate, and the policies of
/// its job as narrowed by every ancestor. The scheduler reads `cpuShare`,
/// `realtimeLimitPpb` and `maxQos`, memory pressure `jetsamBand` and
/// `footprint` (§13.10, §13.13), the request queues `ioRank` (§20.2).
public struct ProcessStanding: Equatable, Sendable {
  public let gate: ReturnGate
  public let jetsamBand: UInt8
  public let ioRank: UInt8
  public let cpuShare: UInt32
  public let realtimeLimitPpb: UInt64
  public let maxQos: UInt8
  public let footprint: UInt64

  @_semantics("tarwin.context.any")
  public init(
    gate: ReturnGate, jetsamBand: UInt8, ioRank: UInt8, cpuShare: UInt32,
    realtimeLimitPpb: UInt64 = .max, maxQos: UInt8, footprint: UInt64
  ) {
    self.gate = gate
    self.jetsamBand = jetsamBand
    self.ioRank = ioRank
    self.cpuShare = cpuShare
    self.realtimeLimitPpb = realtimeLimitPpb
    self.maxQos = maxQos
    self.footprint = footprint
  }
}

public struct JobNode {
  fileprivate var generation: UInt64 = 0
  fileprivate var id: UInt64 = 0, parent: Int? = nil, limits: JobLimits? = nil
  fileprivate var usage = JobUsage(), frozen = false, killed = false
  /// Deadline-reservation budget of every thread in this job's subtree, in
  /// parts per billion of one processor. The total is propagated up the
  /// ancestry at commit, so each row caps its whole subtree without scanning
  /// descendant jobs, processes or threads. It is zero in an empty slot and
  /// must be zero again before removal.
  fileprivate var realtimeUsedPpb: UInt64 = 0
  /// Exact owner-parent kernel-memory charge admitted for this child object's
  /// registration. Zero for the kernel-owned root and for empty slots; removal
  /// reverses this immutable value rather than recomputing layout facts that
  /// could drift from the admission edge.
  fileprivate var occupiedMemoryCharge: UInt64 = 0
  // A job becomes terminally dead when it is inside a killed subtree and its
  // own subtree no longer contains a process. This bit makes that transition
  // exactly-once even though death can be reached either by Job.kill on an
  // already empty subtree or by the final process detach after the kill.
  fileprivate var terminationPublished = false
  // Intrusive child and direct-member lists. They let state changes touch the
  // affected subtree rather than scanning every process in the system.
  fileprivate var firstChild = -1, nextSibling = -1, prevSibling = -1, childJobs: UInt32 = 0
  fileprivate var firstMember = -1, directProcesses: UInt32 = 0
  // Free-list and koid-index links. The index is a treap: object KOIDs are
  // the binary-search keys and their mixed values are heap priorities. It is
  // stored in the nodes themselves, so lookup and admission never scan either
  // unrelated jobs or free capacity and no hidden allocation is needed.
  fileprivate var nextFree = -1
  fileprivate var indexLeft = -1, indexRight = -1, indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  // Slot zero is never freed and never moves, so it also carries whole-tree
  // state. Keeping that state in caller storage rather than in this struct is
  // what lets every tree operation remain nonmutating at the value level: the
  // tree lock, not Swift value copying, is the synchronization boundary.
  fileprivate var treeFreeJobHead = -1
  fileprivate var treeFreeMemberHead = -1
  fileprivate var treeJobIndexRoot = -1
  fileprivate var treeMemberIndexRoot = -1
  @_semantics("tarwin.context.any")
  public init() {}
}
public struct JobMember {
  fileprivate var generation: UInt64 = 0
  fileprivate var id: UInt64 = 0, job = 0, footprint: UInt64 = 0
  /// The immutable creation-time portion of `footprint` (per-process backing
  /// storage), retained until the same detach that releases the variable
  /// memory-manager and external-owner terms.
  fileprivate var fixedFootprint: UInt64 = 0
  fileprivate var nextInJob = -1, prevInJob = -1
  fileprivate var nextFree = -1
  fileprivate var indexLeft = -1, indexRight = -1, indexParent = -1
  fileprivate var indexPriority: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Call under the job-tree lock; the caller owns the slots, initialized empty,
/// and keeps each registered kernel object alive until removal. No callbacks or
/// allocation occur during a charge. Process teardown must detach exactly once.
public struct JobTree: ~Copyable {
  private let jobs: PinnedSlab<JobNode>
  private let members: PinnedSlab<JobMember>
  public let root: JobKey

  /// The kernel memory ownership charge of one child-job object at its
  /// registration edge: the object header itself plus the occupied registry
  /// slot that names it. The slab is caller-pinned rather than dynamically
  /// allocated, but an occupied slot is held on behalf of exactly one object;
  /// charging it and the header while the object exists is what makes object
  /// population consume the owner job's memory ceiling instead of making
  /// kernel object creation free (§§9.1, 13.13). The root job slot and its
  /// header are kernel-owned and are never charged to a user job.
  private static var occupiedJobMemory: UInt64 {
    @_semantics("tarwin.context.any")
    get { UInt64(MemoryLayout<JobNode>.stride + MemoryLayout<ObjectHeader>.stride) }
  }
  private static var occupiedMemberMemory: UInt64 {
    @_semantics("tarwin.context.any")
    get { UInt64(MemoryLayout<JobMember>.stride) }
  }

  // Invariant: The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists.
  @_semantics("tarwin.context.any")
  public init?(
    jobs: UnsafeMutableBufferPointer<JobNode>, members: UnsafeMutableBufferPointer<JobMember>,
    root: borrowing ObjectHeader, limits: JobLimits
  ) {
    guard root.kind == TarwinKind.job, root.ownerJob == 0, limits.valid, !jobs.isEmpty
    else { return nil }
    let jobs = unsafe PinnedSlab(jobs)
    let members = unsafe PinnedSlab(members)
    for i in jobs.indices where jobs[i].id != 0 { return nil }
    for i in members.indices where members[i].id != 0 { return nil }
    self.jobs = jobs
    self.members = members
    self.root = JobKey(slot: 0, generation: 1, id: root.koid)
    jobs[0] = JobNode()
    if jobs.count > 1 {
      jobs[0].treeFreeJobHead = 1
      for i in 1..<jobs.count {
        jobs[i].nextFree = i + 1 == jobs.count ? -1 : i + 1
      }
    }
    if !members.isEmpty {
      jobs[0].treeFreeMemberHead = 0
      for i in members.indices {
        members[i].nextFree = i + 1 == members.count ? -1 : i + 1
      }
    }
    jobs[0].generation = 1
    jobs[0].id = root.koid
    jobs[0].limits = limits
    jobs[0].indexPriority = Self.indexPriority(root.koid)
    jobs[0].treeJobIndexRoot = 0
  }

  @_semantics("tarwin.context.any")
  private static func indexPriority(_ id: UInt64) -> UInt64 {
    var h = id &* 0x9E37_79B9_7F4A_7C15
    h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
    h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
    return h ^ (h >> 31)
  }

  @_semantics("tarwin.context.any")
  private func takeFreeJob() -> Int? {
    let slot = jobs[0].treeFreeJobHead
    guard slot != -1 else { return nil }
    jobs[0].treeFreeJobHead = jobs[slot].nextFree
    jobs[slot].nextFree = -1
    return slot
  }

  @_semantics("tarwin.context.any")
  private func retireJob(_ slot: Int) {
    guard jobs[slot].generation != .max else {
      jobs[slot].nextFree = -1
      return
    }
    jobs[slot].nextFree = jobs[0].treeFreeJobHead
    jobs[0].treeFreeJobHead = slot
  }

  @_semantics("tarwin.context.any")
  private func takeFreeMember() -> Int? {
    let slot = jobs[0].treeFreeMemberHead
    guard slot != -1 else { return nil }
    jobs[0].treeFreeMemberHead = members[slot].nextFree
    members[slot].nextFree = -1
    return slot
  }

  @_semantics("tarwin.context.any")
  private func retireMember(_ slot: Int) {
    guard members[slot].generation != .max else {
      members[slot].nextFree = -1
      return
    }
    members[slot].nextFree = jobs[0].treeFreeMemberHead
    jobs[0].treeFreeMemberHead = slot
  }

  @_semantics("tarwin.context.any")
  private func jobIndexFind(_ id: UInt64) -> Int? {
    var slot = jobs[0].treeJobIndexRoot
    while slot != -1 {
      if jobs[slot].id == id { return slot }
      slot = id < jobs[slot].id ? jobs[slot].indexLeft : jobs[slot].indexRight
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private func jobRotateUp(_ slot: Int) {
    let parent = jobs[slot].indexParent
    guard parent != -1 else {
      jobs[0].treeJobIndexRoot = slot
      return
    }
    let grandparent = jobs[parent].indexParent
    if jobs[parent].indexLeft == slot {
      let middle = jobs[slot].indexRight
      jobs[slot].indexRight = parent
      jobs[parent].indexLeft = middle
      if middle != -1 { jobs[middle].indexParent = parent }
    } else {
      let middle = jobs[slot].indexLeft
      jobs[slot].indexLeft = parent
      jobs[parent].indexRight = middle
      if middle != -1 { jobs[middle].indexParent = parent }
    }
    jobs[parent].indexParent = slot
    jobs[slot].indexParent = grandparent
    if grandparent == -1 {
      jobs[0].treeJobIndexRoot = slot
    } else if jobs[grandparent].indexLeft == parent {
      jobs[grandparent].indexLeft = slot
    } else {
      jobs[grandparent].indexRight = slot
    }
  }

  @_semantics("tarwin.context.any")
  private func jobIndexInsert(_ slot: Int, id: UInt64) {
    jobs[slot].indexLeft = -1
    jobs[slot].indexRight = -1
    jobs[slot].indexPriority = Self.indexPriority(id)
    var parent = -1
    var cursor = jobs[0].treeJobIndexRoot
    while cursor != -1 {
      parent = cursor
      cursor = id < jobs[cursor].id ? jobs[cursor].indexLeft : jobs[cursor].indexRight
    }
    jobs[slot].indexParent = parent
    if parent == -1 {
      jobs[0].treeJobIndexRoot = slot
    } else if id < jobs[parent].id {
      jobs[parent].indexLeft = slot
    } else {
      jobs[parent].indexRight = slot
    }
    while jobs[slot].indexParent != -1,
      jobs[slot].indexPriority > jobs[jobs[slot].indexParent].indexPriority
    {
      jobRotateUp(slot)
    }
  }

  @_semantics("tarwin.context.any")
  private func jobIndexRemove(_ slot: Int) {
    while true {
      let left = jobs[slot].indexLeft
      let right = jobs[slot].indexRight
      if left == -1 && right == -1 {
        let parent = jobs[slot].indexParent
        if parent == -1 {
          if jobs[0].treeJobIndexRoot == slot { jobs[0].treeJobIndexRoot = -1 }
        } else if jobs[parent].indexLeft == slot {
          jobs[parent].indexLeft = -1
        } else {
          jobs[parent].indexRight = -1
        }
        jobs[slot].indexLeft = -1
        jobs[slot].indexRight = -1
        jobs[slot].indexParent = -1
        jobs[slot].indexPriority = 0
        return
      }
      let child: Int
      if right == -1 {
        child = left
      } else if left == -1 {
        child = right
      } else {
        child = jobs[left].indexPriority > jobs[right].indexPriority ? left : right
      }
      jobRotateUp(child)
    }
  }

  @_semantics("tarwin.context.any")
  private func memberIndexFind(_ id: UInt64) -> Int? {
    var slot = jobs[0].treeMemberIndexRoot
    while slot != -1 {
      if members[slot].id == id { return slot }
      slot = id < members[slot].id ? members[slot].indexLeft : members[slot].indexRight
    }
    return nil
  }

  @_semantics("tarwin.context.any")
  private func memberRotateUp(_ slot: Int) {
    let parent = members[slot].indexParent
    guard parent != -1 else {
      jobs[0].treeMemberIndexRoot = slot
      return
    }
    let grandparent = members[parent].indexParent
    if members[parent].indexLeft == slot {
      let middle = members[slot].indexRight
      members[slot].indexRight = parent
      members[parent].indexLeft = middle
      if middle != -1 { members[middle].indexParent = parent }
    } else {
      let middle = members[slot].indexLeft
      members[slot].indexLeft = parent
      members[parent].indexRight = middle
      if middle != -1 { members[middle].indexParent = parent }
    }
    members[parent].indexParent = slot
    members[slot].indexParent = grandparent
    if grandparent == -1 {
      jobs[0].treeMemberIndexRoot = slot
    } else if members[grandparent].indexLeft == parent {
      members[grandparent].indexLeft = slot
    } else {
      members[grandparent].indexRight = slot
    }
  }

  @_semantics("tarwin.context.any")
  private func memberIndexInsert(_ slot: Int, id: UInt64) {
    members[slot].indexLeft = -1
    members[slot].indexRight = -1
    members[slot].indexPriority = Self.indexPriority(id)
    var parent = -1
    var cursor = jobs[0].treeMemberIndexRoot
    while cursor != -1 {
      parent = cursor
      cursor = id < members[cursor].id ? members[cursor].indexLeft : members[cursor].indexRight
    }
    members[slot].indexParent = parent
    if parent == -1 {
      jobs[0].treeMemberIndexRoot = slot
    } else if id < members[parent].id {
      members[parent].indexLeft = slot
    } else {
      members[parent].indexRight = slot
    }
    while members[slot].indexParent != -1,
      members[slot].indexPriority > members[members[slot].indexParent].indexPriority
    {
      memberRotateUp(slot)
    }
  }

  @_semantics("tarwin.context.any")
  private func memberIndexRemove(_ slot: Int) {
    while true {
      let left = members[slot].indexLeft
      let right = members[slot].indexRight
      if left == -1 && right == -1 {
        let parent = members[slot].indexParent
        if parent == -1 {
          if jobs[0].treeMemberIndexRoot == slot { jobs[0].treeMemberIndexRoot = -1 }
        } else if members[parent].indexLeft == slot {
          members[parent].indexLeft = -1
        } else {
          members[parent].indexRight = -1
        }
        members[slot].indexLeft = -1
        members[slot].indexRight = -1
        members[slot].indexParent = -1
        members[slot].indexPriority = 0
        return
      }
      let child: Int
      if right == -1 {
        child = left
      } else if left == -1 {
        child = right
      } else {
        child = members[left].indexPriority > members[right].indexPriority ? left : right
      }
      memberRotateUp(child)
    }
  }

  @_semantics("tarwin.context.any")
  private func valid(_ k: JobKey) -> Bool {
    jobs.indices.contains(k.slot) && jobs[k.slot].id == k.id
      && jobs[k.slot].generation == k.generation
  }
  @_semantics("tarwin.context.any")
  private func valid(_ p: ProcessKey) -> Bool {
    members.indices.contains(p.slot) && members[p.slot].id == p.id
      && members[p.slot].generation == p.generation
  }
  @_semantics("tarwin.context.any")
  private func walk(_ slot: Int, _ visit: (Int) -> Bool) -> Bool {
    var i: Int? = slot
    while let j = i {
      if !visit(j) { return false }
      i = jobs[j].parent
    }
    return true
  }

  /// Killing a job makes every descendant job terminal as well: creation and
  /// attachment are refused through the ancestor walk, and every member's
  /// return gate terminates. Keep that effective state explicit for info and
  /// termination publication instead of requiring destructive mutation of
  /// every child object at the moment the ancestor is killed.
  @_semantics("tarwin.context.any")
  private func effectivelyKilled(_ slot: Int) -> Bool {
    var current: Int? = slot
    while let i = current {
      if jobs[i].killed { return true }
      current = jobs[i].parent
    }
    return false
  }

  /// Whether a strict ancestor already freezes this job. This is separate
  /// from the job's own bit because freeze state is inherited only while the
  /// ancestor remains frozen; a latent child bit still matters after a thaw.
  @_semantics("tarwin.context.any")
  private func frozenAbove(_ slot: Int) -> Bool {
    var current = jobs[slot].parent
    while let i = current {
      if jobs[i].frozen { return true }
      current = jobs[i].parent
    }
    return false
  }

  /// Publish the exactly-once transition into Dead. The callback receives the
  /// never-reused job koid under the tree lock; it is a recording callback,
  /// not permission to reenter the tree or perform observer notification in
  /// this locking domain. Compositions deliver the object signal after their
  /// lock ordering permits it.
  ///
  /// `reporting` distinguishes an observer-carrying call from the
  /// observerless compatibility forms. A Dead transition is consumed only
  /// when a real observer receives it: an observerless kill or detach neither
  /// publishes nor marks the transition made, so a later observer-carrying
  /// call still reports it exactly once. Without this rule an observerless
  /// call on an already-empty killed job ate the exactly-once publication and
  /// the object's TERMINATED signal never fired (Tarwin §11.5 requires it
  /// whenever a job can have no process ever again).
  @_semantics("tarwin.context.any")
  private func publishTerminationIfDead(
    _ slot: Int, reporting: Bool, terminationReady: (UInt64) -> Void
  ) {
    guard reporting, !jobs[slot].terminationPublished, effectivelyKilled(slot),
      jobs[slot].usage.processes == 0
    else { return }
    jobs[slot].terminationPublished = true
    terminationReady(jobs[slot].id)
  }

  /// Visit `slot` and every descendant job in deterministic preorder using
  /// the intrusive child/sibling chains. Cost is the affected subtree only.
  @_semantics("tarwin.context.any")
  private func visitSubtreeJobs(_ slot: Int, _ visit: (Int) -> Void) {
    var node = slot
    while true {
      visit(node)
      if jobs[node].firstChild >= 0 {
        node = jobs[node].firstChild
        continue
      }
      while true {
        if node == slot { return }
        guard let parent = jobs[node].parent else { return }
        let sibling = jobs[node].nextSibling
        if sibling >= 0 {
          node = sibling
          break
        }
        node = parent
      }
    }
  }
  /// Resolve the live key of a registered job object by koid through the
  /// intrusive treap. Lookup cost follows the live job index, never a scan of
  /// capacity or unrelated objects. Nil for objects never registered or removed.
  @_semantics("tarwin.context.any")
  public func key(ofKoid id: UInt64) -> JobKey? {
    guard let slot = jobIndexFind(id) else { return nil }
    return JobKey(slot: slot, generation: jobs[slot].generation, id: id)
  }
  @_semantics("tarwin.context.any")
  public func policy(_ job: JobKey) -> JobLimits? {
    guard valid(job) else { return nil }
    var limits = jobs[job.slot].limits!
    _ = walk(job.slot) {
      limits = limits.bounded(by: jobs[$0].limits!)
      return true
    }
    return limits
  }
  @_semantics("tarwin.context.any")
  public func usage(_ job: JobKey) -> JobUsage? { valid(job) ? jobs[job.slot].usage : nil }

  /// The deadline reservation currently charged to this job's whole subtree.
  /// Zero includes an invalid key only in the sense that nil is impossible to
  /// confuse with it: the optional distinguishes live registry evidence.
  @_semantics("tarwin.context.any")
  public func realtimeUsedPpb(of job: JobKey) -> UInt64? {
    valid(job) ? jobs[job.slot].realtimeUsedPpb : nil
  }

  /// The tightest realtime headroom beneath `job` after subtracting the
  /// reservation being replaced. `old` is zero for a new admission and exactly
  /// the thread's current reservation for replacement or release. Nil means
  /// the key is dead or the caller's old-reservation evidence is impossible.
  /// The caller serializes this with every other realtime mutation of the
  /// tree (normally the scheduler's admission serialization); the walk costs
  /// the job depth and never scans unrelated jobs or threads.
  // Invariant: `job` names a live node throughout the caller's serialization,
  // and a live node's parent chain contains only live ancestors because
  // children and member processes hold their ancestors in the tree.
  @_semantics("tarwin.context.any")
  public func realtimeHeadroomPpb(of job: JobKey, replacing old: UInt64 = 0) -> UInt64? {
    guard valid(job) else { return nil }
    var room = UInt64.max
    var cursor: Int? = job.slot
    while let slot = cursor {
      let used = jobs[slot].realtimeUsedPpb
      guard used >= old else { return nil }
      let net = used - old
      let limit = jobs[slot].limits!.realtimeLimitPpb ?? .max
      room = min(room, net > limit ? 0 : limit - net)
      cursor = jobs[slot].parent
    }
    return room
  }

  /// The job inputs of an admission replacing `old` (zero for a new one):
  /// the tightest remaining room as a limit with nothing already used against
  /// it, matching the scheduler's admission-input contract.
  @_semantics("tarwin.context.any")
  public func realtimeTerms(for job: JobKey, replacing old: UInt64 = 0) -> JobRealtimeTerms? {
    guard let room = realtimeHeadroomPpb(of: job, replacing: old) else { return nil }
    return JobRealtimeTerms(usedPpb: 0, limitPpb: room)
  }

  /// Whether replacing `old` with `request` in `job` would fit every cap on
  /// its ancestor path. A release (`request == 0`) always fits once the old
  /// reservation evidence itself is exact.
  @_semantics("tarwin.context.any")
  public func canReplaceRealtimeReservation(
    _ old: UInt64, with request: UInt64, in job: JobKey
  ) -> Bool {
    guard let room = realtimeHeadroomPpb(of: job, replacing: old) else { return false }
    return request <= room
  }

  /// Commit a replacement already validated by
  /// `canReplaceRealtimeReservation`. This is shared by direct replacement
  /// and the transactional form so neither can invent different accounting.
  // Invariant: validation under the caller's serialization proved every
  // subtraction and cap inequality, so the additions cannot overflow.
  @_semantics("tarwin.context.any")
  private func commitRealtimeReplacement(_ old: UInt64, with request: UInt64, in job: JobKey) {
    var cursor: Int? = job.slot
    while let slot = cursor {
      jobs[slot].realtimeUsedPpb = jobs[slot].realtimeUsedPpb - old + request
      cursor = jobs[slot].parent
    }
  }

  /// Validate one realtime replacement, run the scheduler mutation that owns
  /// the reservation, and commit the job totals only when that mutation says
  /// it committed. Nil means the job side refused before invoking `mutation`;
  /// a returned mutation result with `commit == false` leaves the job totals
  /// unchanged. The caller must hold the serialization that makes validation
  /// true across the mutation and commit — in the native scheduler that is
  /// the scheduler lock, with this job accounting treated as its leaf — and
  /// the mutation must not re-enter that serialization.
  @_semantics("tarwin.context.any")
  public func transactRealtimeReservation<Result>(
    _ old: UInt64, with request: UInt64, in job: JobKey,
    mutation: () -> (result: Result, commit: Bool)
  ) -> Result? {
    guard canReplaceRealtimeReservation(old, with: request, in: job) else { return nil }
    let produced = mutation()
    if produced.commit { commitRealtimeReplacement(old, with: request, in: job) }
    return produced.result
  }

  /// Exchange the reservation `old` of one thread of `job` for `request`, in
  /// the job's total and every ancestor's. Admission is `old == 0`, release
  /// is `request == 0`. Use this direct form only when the object mutation
  /// and accounting cannot fail independently; cross-object operations use
  /// `transactRealtimeReservation`.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func replaceRealtimeReservation(
    _ old: UInt64, with request: UInt64, in job: JobKey
  ) -> Bool {
    guard canReplaceRealtimeReservation(old, with: request, in: job) else { return false }
    commitRealtimeReplacement(old, with: request, in: job)
    return true
  }

  /// Produce the live registry facts behind JobInfo. The public process count
  /// is direct membership, while `usage.processes` is the subtree population
  /// used for the Killing/Dead transition. Empty child-job objects still being
  /// retired therefore do not keep a killed job Killing.
  @_semantics("tarwin.context.any")
  public func infoValues(_ job: JobKey, cpuTime: UInt64) -> JobInfoValues? {
    guard valid(job) else { return nil }
    let node = jobs[job.slot]
    let parentId = node.parent.map { jobs[$0].id } ?? 0
    let terminal = effectivelyKilled(job.slot)
    let state: UInt32 = terminal ? (node.usage.processes == 0 ? 2 : 1) : 0
    // §13.13: the footprint a job is limited and reported on includes the
    // kernel memory charged to it. The sum cannot overflow: every charge
    // proved the total no larger than a limit, itself at most UInt64.max.
    return JobInfoValues(
      jobId: node.id, parentJobId: parentId, processCount: node.directProcesses,
      childJobCount: node.childJobs, state: state,
      residentBytes: node.usage.footprint + node.usage.kernelMemory,
      cpuTime: cpuTime)
  }

  /// Serialize this job's Object.info record directly from live tree state.
  // Invariant: `output` is the caller's writable buffer, passed on unchanged;
  // the writer checks its size before storing.
  @_semantics("tarwin.context.any")
  public func writeInfo(
    _ job: JobKey, version: UInt32, into output: UnsafeMutableRawBufferPointer,
    cpuTime: UInt64
  ) -> Bool {
    guard let values = infoValues(job, cpuTime: cpuTime) else { return false }
    return unsafe ObjectInfoWire.writeJobV1(
      into: output, version: version, jobId: values.jobId, parentJobId: values.parentJobId,
      processCount: values.processCount, childJobCount: values.childJobCount,
      state: values.state, residentBytes: values.residentBytes, cpuTime: values.cpuTime)
  }

  /// The live job directly containing a live process. Exception escalation and
  /// diagnostics use this instead of caching a job key that teardown may invalidate.
  @_semantics("tarwin.context.any")
  public func enclosingJob(of process: ProcessKey) -> JobKey? {
    guard valid(process) else { return nil }
    let slot = members[process.slot].job
    return JobKey(slot: slot, generation: jobs[slot].generation, id: jobs[slot].id)
  }

  /// The live parent of a live job, nearest first. Root has no parent. A child
  /// job cannot be removed while this key is valid because removal requires an
  /// empty child list, so following these keys cannot skip a live ancestor.
  @_semantics("tarwin.context.any")
  public func parent(of job: JobKey) -> JobKey? {
    guard valid(job), let slot = jobs[job.slot].parent else { return nil }
    return JobKey(slot: slot, generation: jobs[slot].generation, id: jobs[slot].id)
  }

  @_semantics("tarwin.context.any")
  public func create(
    _ header: borrowing ObjectHeader, under parent: JobKey, policy limits: JobLimits,
    additionalOccupiedBytes: UInt64 = 0
  ) -> JobKey? {
    let id = header.koid
    let (occupiedMemory, occupiedOverflow) = Self.occupiedJobMemory.addingReportingOverflow(
      additionalOccupiedBytes)
    guard !occupiedOverflow,
      header.kind == TarwinKind.job, header.ownerJob == parent.id, let ceiling = policy(parent),
      limits.valid, limits.withinCeiling(ceiling), walk(parent.slot, { !jobs[$0].killed }),
      jobIndexFind(id) == nil,
      chargeKernelMemory(parent, bytes: occupiedMemory)
    else { return nil }
    guard let i = takeFreeJob() else {
      _ = unchargeKernelMemory(parent, bytes: occupiedMemory)
      return nil
    }
    jobs[i].generation += 1
    jobs[i].occupiedMemoryCharge = occupiedMemory
    jobs[i].id = id
    jobs[i].parent = parent.slot
    jobs[i].limits = limits
    let sibling = jobs[parent.slot].firstChild
    jobs[i].nextSibling = sibling
    jobs[i].prevSibling = -1
    if sibling >= 0 { jobs[sibling].prevSibling = i }
    jobs[parent.slot].firstChild = i
    jobs[parent.slot].childJobs += 1
    jobIndexInsert(i, id: id)
    return JobKey(slot: i, generation: jobs[i].generation, id: id)
  }
  @_semantics("tarwin.context.any")
  public func tighten(_ job: JobKey, to limits: JobLimits) -> Bool {
    guard valid(job), let stored = jobs[job.slot].limits, let current = policy(job), limits.valid
    else { return false }

    // The non-realtime axes are concrete in both the stored and effective
    // policy, so the ancestry-effective tightening comparison is exact.
    var requested = limits
    requested.realtimeLimitPpb = nil
    var currentWithoutRealtime = current
    currentWithoutRealtime.realtimeLimitPpb = nil
    guard requested.withinCeiling(currentWithoutRealtime) else { return false }

    // Realtime nil is the normalized inheritance form, not an omission that
    // silently rewrites the record. A job whose stored policy states a cap
    // therefore cannot reset that axis to inheritance: even when an ancestor
    // currently masks the stored cap, removing it would be a loosening of the
    // job's own replacement policy. Once stated, the cap's monotonic ceiling
    // is that stored value rather than the currently masked effective value;
    // otherwise an ancestor tightening would freeze the masked cap forever
    // and reject even a strictly tighter replacement. Before the first stored
    // cap, the effective value is exactly the ancestry ceiling the new cap
    // must not widen.
    if let requestedCap = limits.realtimeLimitPpb {
      let realtimeCeiling = stored.realtimeLimitPpb ?? current.realtimeLimitPpb ?? .max
      guard requestedCap <= realtimeCeiling else { return false }
    } else if stored.realtimeLimitPpb != nil {
      return false
    }
    jobs[job.slot].limits = limits
    return true
  }
  /// Attach a process object, atomically admitting its population, the
  /// occupied member-registry slot and the immutable per-process backing
  /// memory named by `fixedFootprint`. That fixed term is part of the
  /// process's total footprint until detach; callers resizing the footprint
  /// continue to include it in the total they publish.
  @_semantics("tarwin.context.any")
  public func attach(
    _ header: borrowing ObjectHeader, to job: JobKey, fixedFootprint: UInt64 = 0
  ) -> ProcessKey? {
    let id = header.koid
    guard valid(job), header.kind == TarwinKind.process, header.ownerJob == job.id,
      memberIndexFind(id) == nil,
      walk(
        job.slot,
        { slot in
          guard !jobs[slot].killed, jobs[slot].limits!.denials & 1 == 0,
            jobs[slot].usage.processes < jobs[slot].limits!.processes
          else { return false }
          let limit = jobs[slot].limits!.footprint
          // Admit the immutable process backing and the occupied member slot
          // in the same ancestor walk as population. Fixed backing is process
          // footprint, while the registry slot is kernel memory; together they
          // consume one ceiling atomically, with no partially charged edge to
          // roll back if fixed capacity is exhausted afterwards.
          guard fixedFootprint <= limit else { return false }
          let afterFixed = limit - fixedFootprint
          guard jobs[slot].usage.footprint <= afterFixed else { return false }
          let afterFootprint = afterFixed - jobs[slot].usage.footprint
          guard Self.occupiedMemberMemory <= afterFootprint else { return false }
          return jobs[slot].usage.kernelMemory
            <= afterFootprint - Self.occupiedMemberMemory
        })
    else { return nil }
    guard let i = takeFreeMember() else { return nil }
    members[i].generation += 1
    members[i].id = id
    members[i].job = job.slot
    members[i].footprint = fixedFootprint
    members[i].fixedFootprint = fixedFootprint
    let next = jobs[job.slot].firstMember
    members[i].nextInJob = next
    members[i].prevInJob = -1
    if next >= 0 { members[next].prevInJob = i }
    jobs[job.slot].firstMember = i
    jobs[job.slot].directProcesses += 1
    memberIndexInsert(i, id: id)
    _ = walk(job.slot) {
      jobs[$0].usage.processes += 1
      jobs[$0].usage.kernelMemory += Self.occupiedMemberMemory
      jobs[$0].usage.footprint += fixedFootprint
      return true
    }
    return ProcessKey(
      slot: i, generation: members[i].generation, id: id, fixedFootprint: fixedFootprint)
  }
  @_semantics("tarwin.context.any")
  public func resizeFootprint(_ process: ProcessKey, to amount: UInt64) -> Bool {
    guard valid(process), amount >= members[process.slot].fixedFootprint else { return false }
    let old = members[process.slot].footprint
    let job = members[process.slot].job
    if amount > old {
      let delta = amount - old
      guard
        walk(
          job,
          { i in
            let used = jobs[i].usage.footprint
            let kernel = jobs[i].usage.kernelMemory
            let limit = jobs[i].limits!.footprint
            // Overflow-free form of footprint + kernelMemory + delta <= limit.
            // Kernel memory charged beneath this job consumes the same ceiling:
            // a job whose objects hold most of its memory limit has that much
            // less headroom for its processes' footprints (§11.1, §13.13).
            return !jobs[i].killed && delta <= limit && used <= limit - delta
              && kernel <= limit - delta - used
          })
      else { return false }
      _ = walk(job) {
        jobs[$0].usage.footprint += delta
        return true
      }
    } else {
      _ = walk(job) {
        jobs[$0].usage.footprint -= old - amount
        return true
      }
    }
    members[process.slot].footprint = amount
    return true
  }
  /// Charge kernel memory allocated on this job's behalf — the objects it
  /// owns and the fixed storage their handles and registries occupy — against
  /// its memory ceiling and every ancestor's (Tarwin §9.1, §13.13; §13.10
  /// "Kernel memory is charged to the job on whose behalf it is allocated").
  /// The charge is atomic over the whole ancestry: either every ancestor
  /// admits it or nothing is charged. It is refused in a killed subtree and
  /// for a zero size, so exact pairing with `unchargeKernelMemory` never
  /// depends on a charge that did not happen. Cost is the ancestry depth, as
  /// for every tree accounting operation; no unrelated job is visited.
  @_semantics("tarwin.context.any")
  public func chargeKernelMemory(_ job: JobKey, bytes: UInt64) -> Bool {
    guard valid(job), bytes != 0 else { return false }
    guard
      walk(
        job.slot,
        { i in
          let footprint = jobs[i].usage.footprint
          let kernel = jobs[i].usage.kernelMemory
          let limit = jobs[i].limits!.footprint
          return !jobs[i].killed && bytes <= limit && footprint <= limit - bytes
            && kernel <= limit - bytes - footprint
        })
    else { return false }
    _ = walk(job.slot) {
      jobs[$0].usage.kernelMemory += bytes
      return true
    }
    return true
  }

  /// Exact reversal of one successful `chargeKernelMemory` of the same size on
  /// the same job. The pairing contract is the object's destruction edge: the
  /// final releaser uncharges exactly what creation charged, even after the
  /// job was killed or emptied, so this never refuses on state — only a
  /// generation-stale key or a zero size is no charge at all. Subtraction
  /// cannot underflow because every charge added exactly these bytes to every
  /// ancestor this walk visits and removal of the job is refused while any
  /// charge stands.
  @_semantics("tarwin.context.any")
  public func unchargeKernelMemory(_ job: JobKey, bytes: UInt64) -> Bool {
    guard valid(job), bytes != 0 else { return false }
    _ = walk(job.slot) {
      jobs[$0].usage.kernelMemory -= bytes
      return true
    }
    return true
  }

  /// Observerless compatibility form. This detach never consumes a Dead
  /// transition's exactly-once publication: a killed job it leaves empty
  /// stays publishable, so a later observer-carrying kill or detach still
  /// reports TERMINATED exactly once rather than finding the publication
  /// silently eaten here.
  @_semantics("tarwin.context.any")
  public func detach(_ process: ProcessKey) -> Bool {
    detach(process, reporting: false, terminationReady: { _ in })
  }

  /// Detach a dead process and report every job whose Dead transition this
  /// final population decrement completes. `terminationReady` is exactly-once
  /// for each registered job object and runs under the tree lock; record the
  /// koid there and publish object signals in the composition's observer
  /// locking domain.
  @_semantics("tarwin.context.any")
  public func detach(_ process: ProcessKey, terminationReady: (UInt64) -> Void) -> Bool {
    detach(process, reporting: true, terminationReady: terminationReady)
  }

  /// Detach with a publication edge after the member key has been validated
  /// but before population and footprint accounting move. Process cleanup uses
  /// this single tree operation to make TERMINATED visible before the job's
  /// accounting changes, without a detachable failure edge between those two
  /// effects. The callback runs in the tree's locking domain and must not
  /// reenter the tree.
  @_semantics("tarwin.context.any")
  func detachPublishingBeforeAccounting(
    _ process: ProcessKey, publish: () -> Void, terminationReady: (UInt64) -> Void
  ) -> Bool {
    detach(
      process, reporting: true, beforeAccounting: publish,
      terminationReady: terminationReady)
  }

  @_semantics("tarwin.context.any")
  private func detach(
    _ process: ProcessKey, reporting: Bool, beforeAccounting: () -> Void = {},
    terminationReady: (UInt64) -> Void
  ) -> Bool {
    guard valid(process) else { return false }
    beforeAccounting()
    let m = members[process.slot]
    _ = walk(m.job) {
      jobs[$0].usage.footprint -= m.footprint
      jobs[$0].usage.processes -= 1
      jobs[$0].usage.kernelMemory -= Self.occupiedMemberMemory
      return true
    }
    let previous = members[process.slot].prevInJob
    let next = members[process.slot].nextInJob
    if previous >= 0 { members[previous].nextInJob = next } else { jobs[m.job].firstMember = next }
    if next >= 0 { members[next].prevInJob = previous }
    jobs[m.job].directProcesses -= 1
    memberIndexRemove(process.slot)
    members[process.slot].id = 0
    members[process.slot].footprint = 0
    members[process.slot].fixedFootprint = 0
    members[process.slot].nextInJob = -1
    members[process.slot].prevInJob = -1
    retireMember(process.slot)
    // Only this process's ancestor chain can have changed population. Jobs in
    // a killed subtree that were already empty were published when the kill
    // was applied, so visiting this chain is both sufficient and proportional
    // to the ancestry rather than unrelated jobs.
    _ = walk(m.job) {
      publishTerminationIfDead($0, reporting: reporting, terminationReady: terminationReady)
      return true
    }
    return true
  }
  @_semantics("tarwin.context.any")
  public func remove(_ job: JobKey) -> Bool {
    // A job whose objects still hold charged kernel memory is not empty even
    // when no process or child remains: the charges' destruction edges name
    // this job and would underflow a recycled slot's accounting. Footprint
    // reaches zero exactly when the last process detaches; naming both zero
    // tests makes the empty-leaf rule explicit rather than inherited.
    guard valid(job), job != root, jobs[job.slot].usage.processes == 0,
      jobs[job.slot].firstChild == -1, jobs[job.slot].usage.kernelMemory == 0,
      jobs[job.slot].usage.footprint == 0, jobs[job.slot].realtimeUsedPpb == 0
    else { return false }
    if let parent = jobs[job.slot].parent {
      // The child object header, its occupied registry slot and every
      // composition-supplied registration byte were charged to their owner
      // parent at creation. Release exactly the immutable admission charge at
      // the destruction edge before unlinking, even when the parent is killed;
      // the tree invariant that a parent with a live child cannot be removed
      // makes the subtraction exact.
      let occupiedMemory = jobs[job.slot].occupiedMemoryCharge
      _ = walk(parent) {
        jobs[$0].usage.kernelMemory -= occupiedMemory
        return true
      }
      let previous = jobs[job.slot].prevSibling
      let next = jobs[job.slot].nextSibling
      if previous >= 0 { jobs[previous].nextSibling = next } else { jobs[parent].firstChild = next }
      if next >= 0 { jobs[next].prevSibling = previous }
      jobs[parent].childJobs -= 1
    }
    jobIndexRemove(job.slot)
    let generation = jobs[job.slot].generation
    jobs[job.slot] = JobNode()
    jobs[job.slot].generation = generation
    retireJob(job.slot)
    return true
  }
  /// Apply the frozen bit. Reapplying the bit already present is a successful
  /// no-op: the standing of no member changed, so a caller must not pay for a
  /// subtree walk or kick processes again. A job beneath a killed ancestor is
  /// refused, as before.
  @_semantics("tarwin.context.any")
  public func frozenTransition(_ frozen: Bool, job: JobKey) -> JobStateTransition {
    guard valid(job), walk(job.slot, { !jobs[$0].killed }) else { return .refused }
    guard jobs[job.slot].frozen != frozen else { return .unchanged }
    let inherited = frozenAbove(job.slot)
    jobs[job.slot].frozen = frozen
    return inherited ? .latent : .changed
  }

  /// Compatibility form for object users that need only validity: both a
  /// transition and a successful idempotent no-op are true.
  @_semantics("tarwin.context.any")
  public func setFrozen(_ frozen: Bool, job: JobKey) -> Bool {
    frozenTransition(frozen, job: job) != .refused
  }
  /// Whether `kill` has been applied to this job itself (not an ancestor).
  @_semantics("tarwin.context.any")
  public func killed(_ job: JobKey) -> Bool {
    valid(job) && jobs[job.slot].killed
  }
  /// Observerless compatibility form. Like the observerless detach, this
  /// kill marks the subtree terminal but never consumes a Dead transition's
  /// exactly-once publication: already-empty jobs stay publishable, and a
  /// later observer-carrying kill of the same job still reports them exactly
  /// once.
  @_semantics("tarwin.context.any")
  public func kill(_ job: JobKey) -> Bool {
    kill(job, reporting: false, terminationReady: { _ in })
  }

  /// Mark the job terminal and report every descendant job that is already
  /// empty enough to be Dead. Descendants that still contain processes report
  /// their exactly-once transition when the final member detaches. Calling
  /// kill again is idempotent but still completes any not-yet-published Dead
  /// transitions in the same tree state.
  @_semantics("tarwin.context.any")
  public func kill(_ job: JobKey, terminationReady: (UInt64) -> Void) -> Bool {
    kill(job, reporting: true, terminationReady: terminationReady)
  }

  @_semantics("tarwin.context.any")
  private func kill(
    _ job: JobKey, reporting: Bool, terminationReady: (UInt64) -> Void
  ) -> Bool {
    guard valid(job) else { return false }
    jobs[job.slot].killed = true
    visitSubtreeJobs(job.slot) {
      publishTerminationIfDead($0, reporting: reporting, terminationReady: terminationReady)
    }
    return true
  }

  /// The scheduler-facing terminal-bit transition for `kill`: idempotent at
  /// the call surface but reports `unchanged` when the bit was already set.
  /// That caller must not walk or kick the member subtree again; a repeated
  /// kill changes no process's standing. This primitive classifies only the
  /// control transition; object termination publication remains the normal
  /// job-death path's responsibility.
  @_semantics("tarwin.context.any")
  public func killTransition(_ job: JobKey) -> JobStateTransition {
    guard valid(job) else { return .refused }
    guard !jobs[job.slot].killed else { return .unchanged }
    var inherited = false
    var ancestor = jobs[job.slot].parent
    while let slot = ancestor {
      inherited = inherited || jobs[slot].killed
      ancestor = jobs[slot].parent
    }
    jobs[job.slot].killed = true
    return inherited ? .latent : .changed
  }
  /// Notify after the last *handle* closes, not after the last kernel
  /// reference. Kill-on-close is a state transition plus scheduler evidence:
  /// the first transition kicks every member process beneath the job so a
  /// running thread cannot continue merely because it has no voluntary
  /// blocking point. The callback runs under the tree lock and must not
  /// re-enter it; it queues the scheduler interrupt/wake work.
  @_semantics("tarwin.context.any")
  public func lastHandleClosed(
    _ job: JobKey, kick: (ProcessKey) -> Void,
    terminationReady: (UInt64) -> Void = { _ in }
  ) {
    guard policy(job)?.killOnClose == true, valid(job) else { return }
    let alreadyKilled = jobs[job.slot].killed
    guard kill(job, terminationReady: terminationReady), !alreadyKilled else { return }
    visitMembers(of: job, kick)
  }
  /// Scheduler rechecks at the safe point before returning to user mode.
  @_semantics("tarwin.context.any")
  public func returnGate(_ process: ProcessKey) -> ReturnGate {
    guard valid(process) else { return .terminate }
    var frozen = false
    let alive = walk(members[process.slot].job) {
      frozen = frozen || jobs[$0].frozen
      return !jobs[$0].killed
    }
    return !alive ? .terminate : (frozen ? .frozen : .run)
  }
  /// The standing of one process, in one walk from its job to the root: the
  /// cost is the depth of the job, whatever else the tree holds. Nil for a
  /// process that is no longer a member.
  @_semantics("tarwin.context.any")
  public func standing(_ process: ProcessKey) -> ProcessStanding? {
    guard valid(process) else { return nil }
    let job = members[process.slot].job
    var limits = jobs[job].limits!
    var frozen = false
    var killed = false
    _ = walk(job) {
      limits = limits.bounded(by: jobs[$0].limits!)
      frozen = frozen || jobs[$0].frozen
      killed = killed || jobs[$0].killed
      return true
    }
    return ProcessStanding(
      gate: killed ? .terminate : (frozen ? .frozen : .run), jetsamBand: limits.jetsamBand,
      ioRank: limits.ioRank, cpuShare: limits.cpuShare,
      realtimeLimitPpb: limits.realtimeLimitPpb ?? .max, maxQos: limits.maxQos,
      footprint: limits.footprint)
  }
  /// Visit every live job exactly once for ownership audit. Includes the
  /// root. The visitor must not reenter the tree or release objects.
  public func forEachJob(_ visit: (JobKey) -> Void) {
    for i in jobs.indices where jobs[i].id != 0 {
      visit(JobKey(slot: i, generation: jobs[i].generation, id: jobs[i].id))
    }
  }
  /// Identify the threads' processes to kick after a subtree policy or state
  /// change. The walk follows the intrusive child/member lists, so its cost is
  /// the affected subtree rather than every process in the system. The visitor
  /// must not sleep, reenter the tree or release objects.
  @_semantics("tarwin.context.any")
  public func visitMembers(of job: JobKey, _ visit: (ProcessKey) -> Void) {
    guard valid(job) else { return }
    var node = job.slot
    while true {
      var member = jobs[node].firstMember
      while member >= 0 {
        visit(
          ProcessKey(
            slot: member, generation: members[member].generation, id: members[member].id,
            fixedFootprint: members[member].fixedFootprint))
        member = members[member].nextInJob
      }
      if jobs[node].firstChild >= 0 {
        node = jobs[node].firstChild
        continue
      }
      while true {
        if node == job.slot { return }
        guard let parent = jobs[node].parent else { return }
        let sibling = jobs[node].nextSibling
        if sibling >= 0 {
          node = sibling
          break
        }
        node = parent
      }
    }
  }
}
