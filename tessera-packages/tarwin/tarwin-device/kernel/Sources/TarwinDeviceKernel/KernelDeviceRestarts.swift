import Synchronization
import TarwinDevice
import TarwinSync

/// The kernel data paths behind device groups, as transparent driver restart
/// needs them (Tarwin §19.6): the block layer's queues, the network stack's
/// transmit queues and the streams of user-space subsystems, each found by
/// the IOMMU group of the device that serves it. A group with no such data
/// path answers true and does nothing.
///
/// Every function runs under the restart table's lock with preemption
/// disabled, and the teardown ones under the device lock too: none may
/// sleep, allocate or reenter the device space or the restart table. A
/// function that answers false has finished nothing it cannot repeat, and is
/// called again.
public protocol DeviceRestartHardware {
  /// The monotonic clock, in milliseconds.
  mutating func now() -> UInt64
  /// Keep every request issued to the failed instance, in order, and let new
  /// ones queue behind them; none completes with an error (step 2).
  mutating func preserve(group: UInt64) -> Bool
  /// Resubmit the kept block requests to the replacement, in their original
  /// order (step 3). False until the replacement can take them.
  mutating func replayBlock(group: UInt64) -> Bool
  /// Let the kept network transmit queues run again (step 3).
  mutating func resumeNetwork(group: UInt64) -> Bool
  /// Tell stream clients of the gap, once, with `OVERRUN` (step 4).
  mutating func signalStreamGap(group: UInt64) -> Bool
  /// The device has gone: complete every pending operation with
  /// `DeviceRemoved` (step 5).
  mutating func completeRemoved(group: UInt64)
  /// No replacement will come (DeviceKit gave the node up): complete every
  /// pending operation as unavailable.
  mutating func abandon(group: UInt64)
  /// A `TARWIN-D0002` or `TARWIN-D0003` diagnostic (Tarwin §35).
  mutating func report(_ diagnostic: DeviceDiagnostic)
  /// The data paths of `group` are moving again under the lease of `epoch`;
  /// `report` holds the downtime against the group's budget (step 6).
  mutating func resumed(group: UInt64, epoch: UInt64, report: DeviceRestartReport)
}

/// One tracked group of the restart table.
public struct DeviceRestartRecord {
  // All under the table's lock. A free record has group 0.
  fileprivate var group: UInt64 = 0
  fileprivate var node: UInt64 = 0
  fileprivate var koid: UInt64 = 0
  fileprivate var coordinator: DeviceRestartCoordinator? = nil
  fileprivate var cause: DriverFailure = .terminated
  // Stopped by a reconciliation: its diagnostic waits for the commit, which
  // tells a restart from a removal.
  fileprivate var unannounced = false
  fileprivate var queued = false
  fileprivate var groupChain = -1
  fileprivate var nodeChain = -1
  // The free chain, or the chain of records `poll` has work for.
  fileprivate var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

public enum RestartAdmission: Equatable {
  /// The lease is the group's first: its restarts are now sequenced here.
  case tracked
  /// The lease is the replacement of a failed instance and the data paths
  /// are moving again.
  case resumed(DeviceRestartReport)
  /// The lease is the replacement; a data path could not resume yet and
  /// `poll` tries again.
  case resuming
  /// The table is full: this lease's failure tears the device down without
  /// keeping requests.
  case exhausted
  /// The group still has a live or unfinished instance, or the lease is not
  /// newer than the one that failed.
  case refused
}

/// Transparent driver restart over the kernel's device space (Tarwin §19.6,
/// decision TW-020): one `DeviceRestartCoordinator` per leased group, found
/// by group or by the slot's node through chained indexes, so nothing here
/// costs more as groups are added.
///
/// A composition admits every new lease (`DeviceCallMachine.slotCreated`),
/// wraps its group teardown in `RestartTeardown`, commits reconciliations
/// with `KernelDeviceSpace.commit(restarts:teardown:hardware:)` and calls
/// `poll` from the tick that calls `settle`. Then, when a lease is revoked
/// because its driver terminated, was declared hung or its device faulted,
/// the data paths keep their requests before the device is fenced and reset;
/// the next lease of the group resubmits them; a device that left the
/// machine completes them with `DeviceRemoved` instead.
///
/// Lock order: the device lock, then this table's lock (a leaf).
@safe
public struct KernelDeviceRestarts: ~Copyable, @unchecked Sendable {
  private let records: DeviceSlab<DeviceRestartRecord>
  private let groups: DeviceSlab<Int>
  private let nodes: DeviceSlab<Int>
  private let lock = KernelSpinLock()
  // Under the lock.
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let workTail = Atomic<Int>(-1)
  // Read without the lock.
  private let tracked = Atomic<Int>(0)
  private let waiting = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the table and
  /// reached only through it: `records` holds one element per group that
  /// can be tracked at once, and both indexes have power-of-two counts.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    records storage: UnsafeMutableBufferPointer<DeviceRestartRecord>,
    groupIndex: UnsafeMutableBufferPointer<Int>, nodeIndex: UnsafeMutableBufferPointer<Int>
  ) {
    guard let records = unsafe DeviceSlab(storage), let groups = unsafe DeviceSlab(groupIndex),
      let nodes = unsafe DeviceSlab(nodeIndex), groups.count & (groups.count - 1) == 0,
      nodes.count & (nodes.count - 1) == 0
    else { return nil }
    self.records = records
    self.groups = groups
    self.nodes = nodes
    for slot in 0..<records.count {
      records.initialize(slot, to: DeviceRestartRecord())
      records[slot].next = slot + 1 < records.count ? slot + 1 : -1
    }
    for bucket in 0..<groups.count { groups.initialize(bucket, to: -1) }
    for bucket in 0..<nodes.count { nodes.initialize(bucket, to: -1) }
    freeHead.store(0, ordering: .relaxed)
  }

  /// Groups whose restarts are sequenced here.
  public var trackedCount: Int {
    @_semantics("tarwin.context.any") get { tracked.load(ordering: .acquiring) }
  }
  /// Records `poll` has work for.
  public var waitingCount: Int {
    @_semantics("tarwin.context.any") get { waiting.load(ordering: .acquiring) }
  }

  // MARK: Indexes and chains. Caller holds the lock.

  @_semantics("tarwin.context.any")
  private func bucket(_ key: UInt64, _ count: Int) -> Int {
    Int(truncatingIfNeeded: (key &* 0x9e37_79b9_7f4a_7c15) >> 32) & (count - 1)
  }

  @_semantics("tarwin.context.any")
  private func find(group: UInt64) -> Int {
    var at = groups[bucket(group, groups.count)]
    while at != -1, records[at].group != group { at = records[at].groupChain }
    return at
  }

  @_semantics("tarwin.context.any")
  private func find(node: UInt64) -> Int {
    var at = nodes[bucket(node, nodes.count)]
    while at != -1, records[at].node != node { at = records[at].nodeChain }
    return at
  }

  @_semantics("tarwin.context.any")
  private func linkNode(_ slot: Int) {
    let b = bucket(records[slot].node, nodes.count)
    records[slot].nodeChain = nodes[b]
    nodes[b] = slot
  }

  @_semantics("tarwin.context.any")
  private func unlinkNode(_ slot: Int) {
    let b = bucket(records[slot].node, nodes.count)
    var at = nodes[b]
    if at == slot {
      nodes[b] = records[slot].nodeChain
    } else {
      while at != -1 {
        let next = records[at].nodeChain
        if next == slot {
          records[at].nodeChain = records[slot].nodeChain
          break
        }
        at = next
      }
    }
    records[slot].nodeChain = -1
  }

  @_semantics("tarwin.context.any")
  private func unlinkGroup(_ slot: Int) {
    let b = bucket(records[slot].group, groups.count)
    var at = groups[b]
    if at == slot {
      groups[b] = records[slot].groupChain
    } else {
      while at != -1 {
        let next = records[at].groupChain
        if next == slot {
          records[at].groupChain = records[slot].groupChain
          break
        }
        at = next
      }
    }
    records[slot].groupChain = -1
  }

  @_semantics("tarwin.context.any")
  private func enqueue(_ slot: Int) {
    guard !records[slot].queued else { return }
    records[slot].queued = true
    records[slot].next = -1
    let tail = workTail.load(ordering: .relaxed)
    if tail == -1 {
      workHead.store(slot, ordering: .relaxed)
    } else {
      records[tail].next = slot
    }
    workTail.store(slot, ordering: .relaxed)
    waiting.wrappingAdd(1, ordering: .relaxed)
  }

  @_semantics("tarwin.context.any")
  private func pushFree(_ slot: Int) {
    records[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
  }

  // Stop tracking a record. One still on the work chain returns to the pool
  // when `poll` reaches it.
  @_semantics("tarwin.context.any")
  private func forget(_ slot: Int) {
    unlinkGroup(slot)
    unlinkNode(slot)
    records[slot].group = 0
    records[slot].node = 0
    records[slot].koid = 0
    records[slot].coordinator = nil
    records[slot].cause = .terminated
    records[slot].unannounced = false
    tracked.wrappingSubtract(1, ordering: .relaxed)
    if !records[slot].queued { pushFree(slot) }
  }

  // MARK: Admission

  /// A slot object (its koid) now stands for `lease`. The group's first
  /// lease begins tracking with `budget`; the lease after a failed one is
  /// the replacement instance, whose admission resubmits the kept block
  /// requests, lets the network queues run and reports the stream gap
  /// (Tarwin §19.6 steps 3 and 4).
  // Invariant: The pointer to `hardware` is used only inside the closure
  // that made it, on this CPU.
  @_semantics("tarwin.context.any")
  public func admit<H: DeviceRestartHardware>(
    _ lease: GroupLease, koid: UInt64, budget: DeviceRestartBudget, hardware: inout H
  ) -> RestartAdmission {
    lock.lock()
    defer { lock.unlock() }
    let at = find(group: lease.group)
    if at != -1, var coordinator = records[at].coordinator {
      switch coordinator.phase {
      case .running, .resuming:
        // The registry grants a group again only once its last lease is
        // wholly revoked, so a newer lease proves the tracked instance was
        // torn down where this table was not asked (it ended between its
        // creation and its admission). Its requests are kept now; the
        // device is already fenced and reset.
        guard lease.epoch > coordinator.epoch else { return .refused }
        var diagnostic: DeviceDiagnostic? = nil
        let kept = withUnsafeMutablePointer(to: &hardware) { hardware in
          var platform = unsafe RemovalPlatform(
            hardware: hardware, group: lease.group, kept: false)
          let now = unsafe hardware.pointee.now()
          return coordinator.begin(
            failure: records[at].cause, at: now, platform: &platform,
            reportDiagnostic: { diagnostic = $0 })
        }
        records[at].coordinator = coordinator
        if let diagnostic { hardware.report(diagnostic.withNode(records[at].node)) }
        guard kept else { return .refused }
      default: break
      }
      guard coordinator.admitsReplacement(group: lease.group, epoch: lease.epoch) else {
        return .refused
      }
      if records[at].node != lease.node {
        unlinkNode(at)
        records[at].node = lease.node
        linkNode(at)
      }
      records[at].koid = koid
      let report = withUnsafeMutablePointer(to: &hardware) {
        unsafe resume(at, epoch: lease.epoch, hardware: $0)
      }
      return report.map { .resumed($0) } ?? .resuming
    }
    guard
      let coordinator = DeviceRestartCoordinator(
        group: lease.group, epoch: lease.epoch, budget: budget)
    else { return .refused }
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else { return .exhausted }
    freeHead.store(records[slot].next, ordering: .relaxed)
    records[slot].next = -1
    records[slot].group = lease.group
    records[slot].node = lease.node
    records[slot].koid = koid
    records[slot].coordinator = coordinator
    let b = bucket(lease.group, groups.count)
    records[slot].groupChain = groups[b]
    groups[b] = slot
    linkNode(slot)
    tracked.wrappingAdd(1, ordering: .relaxed)
    return .tracked
  }

  // Caller holds the lock. Leaves the record on the work chain while a data
  // path cannot resume yet.
  // Invariant: `hardware` is valid for the call (the caller's closure).
  @_semantics("tarwin.context.any")
  private func resume<H: DeviceRestartHardware>(
    _ at: Int, epoch: UInt64, hardware: UnsafeMutablePointer<H>
  ) -> DeviceRestartReport? {
    guard var coordinator = records[at].coordinator else { return nil }
    let group = records[at].group
    var platform = unsafe ResumePlatform(hardware: hardware, group: group)
    let now = unsafe hardware.pointee.now()
    let report = coordinator.resume(group: group, epoch: epoch, at: now, platform: &platform)
    records[at].coordinator = coordinator
    if let report {
      records[at].cause = .terminated
      unsafe hardware.pointee.resumed(group: group, epoch: coordinator.epoch, report: report)
    } else if case .resuming = coordinator.phase {
      enqueue(at)
    }
    return report
  }

  // MARK: Failure

  /// Record why the live instance of `group` is about to lose its lease: the
  /// DeviceKit watchdog declared it hung, or the translation unit reported
  /// DMA outside its domain. Returns the koid of the group's slot object,
  /// which the caller hands to `KernelDeviceSpace.withdraw` for a DMA fault
  /// (a hung driver's process is terminated by DeviceKit); 0 when the group
  /// is not tracked or has no live instance.
  @_semantics("tarwin.context.any")
  public func fail(group: UInt64, failure: DriverFailure) -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    let at = find(group: group)
    guard at != -1, let coordinator = records[at].coordinator, records[at].koid != 0 else {
      return 0
    }
    switch coordinator.phase {
    case .running, .resuming: break
    default: return 0
    }
    // A fault is never downgraded by a later, weaker report.
    if records[at].cause != .dmaFault { records[at].cause = failure }
    return records[at].koid
  }

  // One step of the group teardown, for `RestartTeardown`. nil when the
  // group is not tracked here: the caller runs the step itself.
  // Invariant: Both pointers are valid for the call (the caller's closure).
  @_semantics("tarwin.context.any")
  fileprivate func stop<P: GroupTeardown, H: DeviceRestartHardware>(
    _ group: UInt64, _ step: DeviceStopStep, announce: Bool, inner: UnsafeMutablePointer<P>,
    hardware: UnsafeMutablePointer<H>
  ) -> Bool? {
    lock.lock()
    defer { lock.unlock() }
    let at = find(group: group)
    guard at != -1, var coordinator = records[at].coordinator else { return nil }
    var platform = unsafe StopPlatform(inner: inner, hardware: hardware, group: group)
    let passed: Bool
    switch coordinator.phase {
    case .running, .resuming:
      var diagnostic: DeviceDiagnostic? = nil
      let now = unsafe hardware.pointee.now()
      passed = coordinator.begin(
        failure: records[at].cause, at: now, through: step, platform: &platform,
        reportDiagnostic: { diagnostic = $0 })
      records[at].koid = 0
      if let diagnostic {
        if announce {
          unsafe hardware.pointee.report(diagnostic.withNode(records[at].node))
        } else {
          records[at].unannounced = true
          enqueue(at)
        }
      }
    case .stopping:
      passed = coordinator.advanceStop(through: step, platform: &platform)
    case .awaitingReplacement, .removed:
      // The lease torn down is not one this record admitted.
      return nil
    }
    records[at].coordinator = coordinator
    return passed
  }

  // MARK: Removal

  /// The device of `node` has left the machine and its group is fenced: the
  /// pending operations of its data paths complete with `DeviceRemoved`
  /// (Tarwin §19.6 step 5) and the group is forgotten. False when no tracked
  /// lease was of that node.
  // Invariant: The pointer to `hardware` is used only inside the closure
  // that made it, on this CPU.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func removed<H: DeviceRestartHardware>(node: UInt64, hardware: inout H) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let at = find(node: node)
    guard at != -1, var coordinator = records[at].coordinator else { return false }
    let group = records[at].group
    // A teardown that began already kept the requests.
    let kept: Bool
    switch coordinator.phase {
    case .running, .resuming: kept = false
    default: kept = true
    }
    withUnsafeMutablePointer(to: &hardware) { hardware in
      var platform = unsafe RemovalPlatform(hardware: hardware, group: group, kept: kept)
      coordinator.remove(platform: &platform)
    }
    forget(at)
    return true
  }

  /// DeviceKit will start no replacement for `group` (its restart budget is
  /// exhausted and the node is `Failed`): the kept requests complete as
  /// unavailable and the group is forgotten. False unless the group is
  /// waiting for a replacement.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func abandon<H: DeviceRestartHardware>(group: UInt64, hardware: inout H) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let at = find(group: group)
    guard at != -1, records[at].coordinator?.phase == .awaitingReplacement else { return false }
    hardware.abandon(group: group)
    forget(at)
    return true
  }

  /// DeviceKit is stopping the live instance of `group` on purpose and will
  /// start no other (its driver is unloaded): the coming teardown is not a
  /// restart. False unless the group has a running instance.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func release(group: UInt64) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let at = find(group: group)
    guard at != -1, records[at].coordinator?.phase == .running else { return false }
    forget(at)
    return true
  }

  // MARK: Deferred work

  /// Carry out what could not finish when it was asked for, visiting at
  /// most `limit` records: retry the resume of a replacement whose data path
  /// was not ready, and report the restart of a group a reconciliation
  /// revoked and kept. Returns the number of records with nothing left to
  /// do. Call it from the tick that calls `settle`, while `waitingCount` is
  /// nonzero.
  // Invariant: The pointer to `hardware` is used only inside the closure
  // that made it, on this CPU.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func poll<H: DeviceRestartHardware>(limit: Int, hardware: inout H) -> Int {
    guard waiting.load(ordering: .acquiring) != 0 else { return 0 }
    lock.lock()
    defer { lock.unlock() }
    var visits = min(limit, waiting.load(ordering: .relaxed))
    var done = 0
    while visits > 0 {
      visits -= 1
      let at = workHead.load(ordering: .relaxed)
      guard at != -1 else { break }
      let next = records[at].next
      workHead.store(next, ordering: .relaxed)
      if next == -1 { workTail.store(-1, ordering: .relaxed) }
      records[at].queued = false
      records[at].next = -1
      waiting.wrappingSubtract(1, ordering: .relaxed)
      guard records[at].group != 0, let coordinator = records[at].coordinator else {
        // Forgotten while it waited.
        if records[at].group == 0 { pushFree(at) }
        done += 1
        continue
      }
      if records[at].unannounced {
        records[at].unannounced = false
        hardware.report(
          DeviceDiagnostic(
            code: .driverRestart, group: coordinator.group, epoch: coordinator.epoch,
            node: records[at].node, failure: records[at].cause))
      }
      if case .resuming = coordinator.phase {
        let report = withUnsafeMutablePointer(to: &hardware) {
          unsafe resume(at, epoch: coordinator.epoch, hardware: $0)
        }
        if report == nil { continue }
      }
      done += 1
    }
    return done
  }

  /// Where the restart of `group` stands, or nil when it is not tracked.
  @_semantics("tarwin.context.any")
  public func phase(of group: UInt64) -> DeviceRestartPhase? {
    lock.lock()
    defer { lock.unlock() }
    let at = find(group: group)
    return at == -1 ? nil : records[at].coordinator?.phase
  }
}

/// A composition's group teardown with transparent driver restart around it
/// (Tarwin §19.6): before the first step of a tracked group's teardown the
/// data paths keep their requests (step 2), then the composition's own steps
/// run in the registry's order — interrupts, register mappings, DMA, reset
/// (step 1) — and the group waits for its replacement. A group the table
/// does not track is torn down by `inner` alone.
///
/// `announce` is true for the teardown `settle` runs (a driver's lease
/// ended: the diagnostic is raised at once) and false for the one a
/// reconciliation commits, where the diagnostic waits until the commit tells
/// whether the device stayed.
@safe
public struct RestartTeardown<P: GroupTeardown, H: DeviceRestartHardware>: GroupTeardown {
  private let restarts: UnsafePointer<KernelDeviceRestarts>
  public var inner: P
  public var hardware: H
  private let announce: Bool

  /// `restarts` is pinned kernel storage that outlives this value.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    restarts: UnsafePointer<KernelDeviceRestarts>, inner: P, hardware: H, announce: Bool = true
  ) {
    unsafe self.restarts = restarts
    self.inner = inner
    self.hardware = hardware
    self.announce = announce
  }

  // Invariant: `restarts` is the pinned table; the pointers to the two
  // members are used only inside the closures that made them.
  @_semantics("tarwin.context.any")
  private mutating func run(_ step: DeviceStopStep, _ group: UInt64) -> Bool {
    let restarts = unsafe self.restarts
    let announce = self.announce
    let tracked = withUnsafeMutablePointer(to: &inner) { inner in
      withUnsafeMutablePointer(to: &hardware) { hardware in
        unsafe restarts.pointee.stop(
          group, step, announce: announce, inner: inner, hardware: hardware)
      }
    }
    if let tracked { return tracked }
    switch step {
    case .preserveRequests: return true
    case .interrupts: return inner.maskInterrupts(group: group)
    case .mmio: return inner.revokeMaps(group: group)
    case .dma: return inner.retireDma(group: group)
    case .reset: return inner.reset(group: group)
    }
  }

  @_semantics("tarwin.context.any")
  public mutating func maskInterrupts(group: UInt64) -> Bool { run(.interrupts, group) }
  @_semantics("tarwin.context.any")
  public mutating func revokeMaps(group: UInt64) -> Bool { run(.mmio, group) }
  @_semantics("tarwin.context.any")
  public mutating func retireDma(group: UInt64) -> Bool { run(.dma, group) }
  @_semantics("tarwin.context.any")
  public mutating func reset(group: UInt64) -> Bool { run(.reset, group) }
}

/// A complete hardware inventory sampled for one hot-plug reconciliation.
///
/// The buffers are caller-pinned and only have to remain valid for the
/// publication call. `devices` is the whole machine inventory in parent-first
/// order, not only the hot-plugged subtree: `HardwareRegistry.stage` is a
/// complete-machine comparison, so a partial list would remove every device
/// it omitted. `replaced` names locations whose disappearance and reinsertion
/// must not be treated as the same device generation.
@safe
public struct DeviceHotplugInventory {
  public let devices: UnsafeBufferPointer<HardwareDevice>
  public let replaced: UnsafeBufferPointer<DeviceLocation>
  public let removalReason: Unplug

  @_semantics("tarwin.context.any")
  public init(
    devices: UnsafeBufferPointer<HardwareDevice>,
    replaced: UnsafeBufferPointer<DeviceLocation>, removalReason: Unplug
  ) {
    unsafe self.devices = devices
    unsafe self.replaced = replaced
    self.removalReason = removalReason
  }
}

public enum DeviceHotplugPublication: Equatable {
  /// The inventory was staged and every affected group finished teardown in
  /// this call.
  case committed
  /// The inventory was staged, but at least one teardown step is uncertain
  /// and the staged transaction remains owned by the registry. Retry with
  /// `commit(restarts:teardown:hardware:)`; do not stage over it.
  case commitPending
  /// Enumeration or resource assignment could not produce a trustworthy
  /// complete inventory. Admission remains frozen because the hardware change
  /// has already been noticed; repair the platform evidence and publish again.
  case inventoryRefused
}

extension KernelDeviceSpace {
  /// Publish one noticed hardware change as a complete staged inventory
  /// (Tarwin §19.1), then run the restart-aware teardown of every affected
  /// group (Tarwin §19.6).
  ///
  /// This is the kernel-side hot-plug ordering boundary. Admission is frozen
  /// before `inventory` runs, so bus enumeration, hot-plug BAR assignment and
  /// topology discovery cannot race creation of a slot for a generation that
  /// is already leaving. The closure receives the registry only by borrow: it
  /// may sample platform state and fill caller-pinned inventory buffers, but
  /// cannot mutate or reenter the registry. When it returns an inventory this
  /// method itself stages and commits it. A complete-machine snapshot is
  /// mandatory even when the physical event concerned one slot.
  ///
  /// `inventory` must not block, allocate from the kernel heap, take the
  /// device lock or call back into this space. On the first notification of a
  /// change, composition calls this before unmasking or enabling any new
  /// requester. When the answer is `commitPending`, the same transaction is
  /// finished by retrying `commit`; a later hardware event calls this method
  /// again only after that transaction commits, while `HardwareRegistry`'s
  /// superseded-freeze state preserves the fact that another reconciliation
  /// is required.
  // Invariant: `restarts` is pinned kernel storage that outlives the call;
  // the inventory buffers are valid for the closure's synchronous use below.
  @_semantics("tarwin.context.any")
  public func publishHotplug<P: GroupTeardown, H: DeviceRestartHardware>(
    restarts: UnsafePointer<KernelDeviceRestarts>, teardown: P, hardware: H,
    inventory: (borrowing HardwareRegistry) -> DeviceHotplugInventory?
  ) -> DeviceHotplugPublication {
    var dma = NoDeviceDma()
    var doorbells = NoDeviceDoorbells()
    return unsafe publishHotplug(
      restarts: restarts, teardown: teardown, hardware: hardware, dma: &dma,
      doorbells: &doorbells, inventory: inventory)
  }

  /// The same, for a machine whose slots carry DMA domains and doorbell
  /// grants. The commit retires those exact object-owned mappings inside
  /// the registry's mandatory group teardown order, and every group whose
  /// revocation completes immediately withdraws its slot object: a driver
  /// that keeps or never closes the handle cannot pin the dead lease's
  /// object state. `dma` and `doorbells` are used synchronously under the
  /// device lock and must not reenter this space.
  // Invariant: As above; the hardware pointers are confined to this call.
  @_semantics("tarwin.context.any")
  public func publishHotplug<
    P: GroupTeardown, H: DeviceRestartHardware, D: DeviceDmaHardware,
    B: DeviceDoorbellHardware
  >(
    restarts: UnsafePointer<KernelDeviceRestarts>, teardown: P, hardware: H,
    dma: inout D, doorbells: inout B,
    inventory: (borrowing HardwareRegistry) -> DeviceHotplugInventory?
  ) -> DeviceHotplugPublication {
    let staged = reconcile { registry -> Bool in
      registry.freeze()
      guard let snapshot = inventory(registry) else { return false }
      return unsafe registry.stage(
        snapshot.devices, replaced: snapshot.replaced, reason: snapshot.removalReason)
    }
    guard staged else { return .inventoryRefused }
    return unsafe commit(
      restarts: restarts, teardown: teardown, hardware: hardware, dma: &dma,
      doorbells: &doorbells) ? .committed : .commitPending
  }

  /// Commit the staged inventory (Tarwin §19.1) on a machine with
  /// transparent driver restart. Every affected group is torn down through
  /// `teardown` with its requests kept first; when the commit has finished,
  /// a tracked device that left the machine completes its pending
  /// operations with `DeviceRemoved` (Tarwin §19.6 step 5), and one that
  /// stayed waits for its replacement like any failed instance. False while
  /// a teardown step is unfinished: call again, as for the registry's own
  /// `commit`.
  // Invariant: `restarts` is pinned kernel storage that outlives the call.
  @_semantics("tarwin.context.any")
  public func commit<P: GroupTeardown, H: DeviceRestartHardware>(
    restarts: UnsafePointer<KernelDeviceRestarts>, teardown: P, hardware: H
  ) -> Bool {
    var dma = NoDeviceDma()
    var doorbells = NoDeviceDoorbells()
    return unsafe commit(
      restarts: restarts, teardown: teardown, hardware: hardware, dma: &dma,
      doorbells: &doorbells)
  }

  /// The same, for a machine whose slots carry DMA domains and doorbell
  /// grants. Both are retired inside the affected group's ordered teardown;
  /// the exact completed group revocation is reported by the registry and
  /// queues only that slot object for withdrawal. False while any step is
  /// unfinished, with completed unmaps remaining idempotently retired.
  // Invariant: As above; the hardware pointers are confined to this call.
  @_semantics("tarwin.context.any")
  public func commit<
    P: GroupTeardown, H: DeviceRestartHardware, D: DeviceDmaHardware,
    B: DeviceDoorbellHardware
  >(
    restarts: UnsafePointer<KernelDeviceRestarts>, teardown: P, hardware: H,
    dma: inout D, doorbells: inout B
  ) -> Bool {
    withUnsafePointer(to: self) { space in
      withUnsafeMutablePointer(to: &dma) { dma in
        withUnsafeMutablePointer(to: &doorbells) { doorbells in
          var restart = unsafe RestartTeardown(
            restarts: restarts, inner: teardown, hardware: hardware, announce: false)
          var steps = unsafe KernelHotplugTeardown(
            space: space, inner: restart, dma: dma, doorbells: doorbells)
          let committed = reconcile { registry -> Bool in
            let before = registry.revision
            guard
              registry.commit(&steps, revoked: { group in
                unsafe space.pointee.withdrawGroup(group)
              })
            else { return false }
            guard registry.revision != before else { return true }
            // What the step to the new revision removed: no more than changed.
            var index = 0
            while let event = registry.event(at: index) {
              if case .removed(let node, _) = event {
                unsafe restarts.pointee.removed(node: node, hardware: &steps.inner.hardware)
              }
              index += 1
            }
            return true
          }
          // The groups that stayed report their restart now, whether or not
          // the commit has finished: their requests are already kept.
          unsafe restarts.pointee.poll(
            limit: restarts.pointee.waitingCount, hardware: &steps.inner.hardware)
          return committed
        }
      }
    }
  }
}

// The coordinator's steps for a registry-sequenced teardown.
// Invariant: Both pointers are valid for the life of the value, which its
// maker confines to one closure.
@safe
private struct StopPlatform<P: GroupTeardown, H: DeviceRestartHardware>: DriverRestartPlatform {
  let inner: UnsafeMutablePointer<P>
  let hardware: UnsafeMutablePointer<H>
  let group: UInt64

  @_semantics("tarwin.context.any")
  init(inner: UnsafeMutablePointer<P>, hardware: UnsafeMutablePointer<H>, group: UInt64) {
    unsafe self.inner = inner
    unsafe self.hardware = hardware
    self.group = group
  }
  @_semantics("tarwin.context.any")
  mutating func preserveOutstandingRequests() -> Bool {
    unsafe hardware.pointee.preserve(group: group)
  }
  @_semantics("tarwin.context.any")
  mutating func quiesceInterrupts() -> Bool { unsafe inner.pointee.maskInterrupts(group: group) }
  @_semantics("tarwin.context.any")
  mutating func revokeMmio() -> Bool { unsafe inner.pointee.revokeMaps(group: group) }
  @_semantics("tarwin.context.any")
  mutating func retireDma() -> Bool { unsafe inner.pointee.retireDma(group: group) }
  @_semantics("tarwin.context.any")
  mutating func resetDevice() -> Bool { unsafe inner.pointee.reset(group: group) }
  @_semantics("tarwin.context.any")
  mutating func replayBlockRequests() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func resumeNetworkQueues() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func signalStreamOverrun() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func completeDeviceRemoved() {}
}

// The coordinator's steps for a replacement's admission: the device is
// already fenced and reset, only the data paths move.
// Invariant: As for `StopPlatform`.
@safe
private struct ResumePlatform<H: DeviceRestartHardware>: DriverRestartPlatform {
  let hardware: UnsafeMutablePointer<H>
  let group: UInt64

  @_semantics("tarwin.context.any")
  init(hardware: UnsafeMutablePointer<H>, group: UInt64) {
    unsafe self.hardware = hardware
    self.group = group
  }
  @_semantics("tarwin.context.any")
  mutating func preserveOutstandingRequests() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func quiesceInterrupts() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func revokeMmio() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func retireDma() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func resetDevice() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func replayBlockRequests() -> Bool { unsafe hardware.pointee.replayBlock(group: group) }
  @_semantics("tarwin.context.any")
  mutating func resumeNetworkQueues() -> Bool {
    unsafe hardware.pointee.resumeNetwork(group: group)
  }
  @_semantics("tarwin.context.any")
  mutating func signalStreamOverrun() -> Bool {
    unsafe hardware.pointee.signalStreamGap(group: group)
  }
  @_semantics("tarwin.context.any")
  mutating func completeDeviceRemoved() {}
}

// The coordinator's steps for a device that has gone: the registry fenced
// the group when it committed the removal, so only the data paths are left.
// Invariant: As for `StopPlatform`.
@safe
private struct RemovalPlatform<H: DeviceRestartHardware>: DriverRestartPlatform {
  let hardware: UnsafeMutablePointer<H>
  let group: UInt64
  // The requests are already kept.
  let kept: Bool

  @_semantics("tarwin.context.any")
  init(hardware: UnsafeMutablePointer<H>, group: UInt64, kept: Bool) {
    unsafe self.hardware = hardware
    self.group = group
    self.kept = kept
  }
  @_semantics("tarwin.context.any")
  mutating func preserveOutstandingRequests() -> Bool {
    unsafe kept || hardware.pointee.preserve(group: group)
  }
  @_semantics("tarwin.context.any")
  mutating func quiesceInterrupts() -> Bool { true }
  @_semantics("tarwin.context.any")
  mutating func revokeMmio() -> Bool { true }
  @_semantics("tarwin.context.any")
  mutating func retireDma() -> Bool { true }
  @_semantics("tarwin.context.any")
  mutating func resetDevice() -> Bool { true }
  @_semantics("tarwin.context.any")
  mutating func replayBlockRequests() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func resumeNetworkQueues() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func signalStreamOverrun() -> Bool { false }
  @_semantics("tarwin.context.any")
  mutating func completeDeviceRemoved() { unsafe hardware.pointee.completeRemoved(group: group) }
}
