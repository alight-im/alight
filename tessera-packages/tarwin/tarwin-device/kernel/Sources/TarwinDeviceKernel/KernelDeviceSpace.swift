import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinObject
import TarwinSync

/// Proof that the caller presented the registered `DeviceRoot` resource
/// (Tarwin §9.4): the authority to read the device registry and to create
/// device slots. Only `KernelDeviceSpace.authority(resource:)` makes one.
public struct DeviceRootAuthority {
  @_semantics("tarwin.context.any")
  fileprivate init() {}
}

/// The space's bookkeeping for one `DeviceSlot` object. Its header lives in
/// the parallel header slab at the same index.
public struct DeviceSlotRecord: ~Copyable {
  // Under the device lock: the assignment the object stands for, whether
  // its teardown has finished, and the serialized power and reset state.
  fileprivate var node: UInt64 = 0
  fileprivate var group: UInt64 = 0
  fileprivate var process: UInt64 = 0
  fileprivate var epoch: UInt64 = 0
  fileprivate var revoked = true
  // How many register ranges the device has: the slot's `MmioRange` objects.
  fileprivate var rangeCount = 0
  fileprivate var power: DevicePowerController? = nil
  fileprivate var reset = DeviceResetController()
  // Under the gate: the free or retired chain, the koid index chain and the
  // object's place in the chain of pending lifecycle work.
  fileprivate var next = -1
  fileprivate var chain = -1
  fileprivate var koid: UInt64 = 0
  fileprivate var work: UInt8 = 0
  fileprivate var workNext = -1
  // Range objects of this slot not yet destroyed, and whether the destroyed
  // slot waits for them before its storage is retired.
  fileprivate var rangesAlive = 0
  fileprivate var parked = false
  @_semantics("tarwin.context.any")
  public init() {}
}

// Bits of a slot object's pending work.
private let workQueued: UInt8 = 1  // on the work chain
private let workClose: UInt8 = 2  // its last closeable handle has gone
private let workDead: UInt8 = 4  // its last reference has gone
private let workDestroyed: UInt8 = 8  // `destroy` was called; sticky

public enum SlotCreation: Equatable {
  /// The pool slot of the new object; its creator reference is still held.
  case created(Int)
  /// No slot object is free, or koids ran out.
  case exhausted
  /// No node has that identifier.
  case missing
  /// The node is in no IOMMU group (a kernel-owned device, or one whose
  /// description failed), so it can never have a slot.
  case unassignable
  /// The node's group is assigned or still being torn down, could not be
  /// isolated, or a reconciliation is staged: a later attempt can succeed.
  case refused
}

/// The kernel's storage for `DeviceSlot` objects and the lock of the device
/// registry they are leases of (Tarwin §19.1, §19.2).
///
/// Nothing is allocated. Slot objects come from a fixed pool the composition
/// sizes at boot; the registry is the composition's too, in its own storage
/// (DV-091), and is reached only through this space once the space exists.
/// A slot object is found from its header address by arithmetic and from its
/// koid through a chained index, so no operation's cost grows with the
/// number of devices or slots.
///
/// A slot object carries the `MmioRange` objects of its device's register
/// regions (Tarwin §19.3), one per enumerated aperture, in a parallel slab
/// at sixteen per slot: a range is found from its header address by the
/// same arithmetic, and its aperture is read from the registry on every
/// use. The space holds one reference to each while the lease is live and
/// drops it when the lease is revoked; a handle a driver still holds then
/// names an object that answers `DeviceLost`. The slot's storage is not
/// reused while one of its range objects is alive.
///
/// A slot object stands for one registry lease (node, group, owning process,
/// epoch). Its handle cannot be duplicated, so when the last closeable
/// handle goes — the driver closed it, or the driver process terminated and
/// its table was drained — the lease is revoked: interrupts masked, register
/// mappings revoked, DMA retired, the group reset (Tarwin §19.6 step 1).
/// `lastHandleClosed` and `destroy` are what the kernel's `CallMachine`
/// hooks call for a `DeviceSlot`; they run under the releasing path's locks
/// and only queue. `settle` carries the teardown out and retries a step that
/// could not finish. A destroyed object's storage returns to the pool only
/// after its lease is revoked and every handle lookup that could still see
/// the header has left the object space's read epoch.
///
/// Locks, outermost first: a process's handle-table lock, the device lock
/// here, then the gate (a leaf). Every entry runs with preemption disabled.
@safe
public struct KernelDeviceSpace: ~Copyable, @unchecked Sendable {
  /// The rights of a new slot handle: it can be moved to the driver, read
  /// (configuration reads), managed (every other slot operation) and
  /// inspected, never duplicated.
  public static var slotRights: UInt64 {
    @_semantics("tarwin.context.any") get {
      TarwinRights.transfer | TarwinRights.read | TarwinRights.manage | TarwinRights.inspect
    }
  }

  /// The `MmioRange` objects one slot can carry: the most register regions
  /// the registry describes for a device.
  public static var rangesPerSlot: Int {
    @_semantics("tarwin.context.any") get { MmioApertureList.capacity }
  }

  /// The kernel's object space: handle lookups run in its read epoch.
  public let objects: UnsafePointer<KernelObjectSpace>
  private let koids: UnsafePointer<KoidSource>
  private let resources: UnsafePointer<ResourceDirectory>
  private let registry: UnsafeMutablePointer<HardwareRegistry>

  private let records: DeviceSlab<DeviceSlotRecord>
  private let headers: DeviceSlab<ObjectHeader>
  private let index: DeviceSlab<Int>
  private let ranges: DeviceSlab<ObjectHeader>

  // The registry, hot-plug and configuration lock.
  private let plane = KernelSpinLock()
  private let gate = KernelSpinLock()
  // All under the gate; -1 ends a chain.
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let workTail = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let retiredTail = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTail = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  private let waiting = Atomic<Int>(0)
  private let graceCount = Atomic<Int>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it: `slotRecords` and `slotHeaders` hold one
  /// element per slot object, `slotIndex` has a power-of-two count and
  /// `rangeHeaders` holds `rangesPerSlot` elements per slot object. The
  /// registry, the resource directory, the koid source and the object space
  /// outlive this space, and the registry is used only through it.
  // Invariant: The caller's promise above, taken once. Every slab index
  // written below is inside the count just checked.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>,
    registry: UnsafeMutablePointer<HardwareRegistry>,
    slotRecords: UnsafeMutableBufferPointer<DeviceSlotRecord>,
    slotHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    slotIndex: UnsafeMutableBufferPointer<Int>,
    rangeHeaders: UnsafeMutableBufferPointer<ObjectHeader>
  ) {
    guard let records = unsafe DeviceSlab(slotRecords),
      let headers = unsafe DeviceSlab(slotHeaders), let index = unsafe DeviceSlab(slotIndex),
      let ranges = unsafe DeviceSlab(rangeHeaders),
      headers.count == records.count, index.count & (index.count - 1) == 0,
      ranges.count / Self.rangesPerSlot == records.count,
      ranges.count % Self.rangesPerSlot == 0
    else { return nil }
    self.ranges = ranges
    unsafe self.objects = objects
    unsafe self.koids = koids
    unsafe self.resources = resources
    unsafe self.registry = registry
    self.records = records
    self.headers = headers
    self.index = index
    for slot in 0..<records.count {
      records.initialize(slot, to: DeviceSlotRecord())
      records[slot].next = slot + 1 < records.count ? slot + 1 : -1
    }
    freeHead.store(0, ordering: .relaxed)
    for bucket in 0..<index.count { index.initialize(bucket, to: -1) }
  }

  /// Slot objects that exist: created and not yet destroyed and revoked.
  public var slotCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }
  /// Objects whose close or destruction `settle` has still to carry out.
  public var pendingCount: Int {
    @_semantics("tarwin.context.any") get { pending.load(ordering: .acquiring) }
  }
  /// Destroyed objects whose slots `reclaim` has still to return to the pool.
  public var retiredCount: Int {
    @_semantics("tarwin.context.any") get { retired.load(ordering: .acquiring) }
  }

  // MARK: Authority and the registry

  /// The authority `resource` carries, or nil when it is not the registered
  /// `DeviceRoot` resource. The caller holds a reference to the header.
  // Invariant: `resources` is the pinned directory the initializer was
  // promised; the header is alive by the caller's reference.
  @_semantics("tarwin.context.any")
  public func authority(resource: UnsafePointer<ObjectHeader>) -> DeviceRootAuthority? {
    guard unsafe resources.pointee.authorizes(resource.pointee, kind: .deviceRoot) else {
      return nil
    }
    return DeviceRootAuthority()
  }

  /// Read the registry and its changes (Tarwin §19.1) under the device lock.
  /// `body` must not reenter the space.
  // Invariant: `registry` is the pinned registry the initializer was
  // promised, reached only under the device lock.
  @_semantics("tarwin.context.any")
  public func withRegistry<R>(
    _ authority: DeviceRootAuthority, _ body: (borrowing HardwareRegistry) -> R
  ) -> R {
    plane.lock()
    defer { plane.unlock() }
    return unsafe body(registry.pointee)
  }

  /// The kernel's own enumeration: stage and commit a new inventory, or
  /// freeze admission for a hot-plug notification, under the device lock.
  /// Not a call path: no process reaches it. `body` must not reenter the
  /// space.
  // Invariant: As for `withRegistry`.
  @_semantics("tarwin.context.any")
  public func reconcile<R>(_ body: (inout HardwareRegistry) -> R) -> R {
    plane.lock()
    defer { plane.unlock() }
    return unsafe body(&registry.pointee)
  }

  // MARK: Koid index and free chain. Caller holds the gate.

  @_semantics("tarwin.context.any")
  private func bucket(_ koid: UInt64) -> Int {
    Int(truncatingIfNeeded: (koid &* 0x9e37_79b9_7f4a_7c15) >> 32) & (index.count - 1)
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    let b = bucket(records[slot].koid)
    var at = index[b]
    if at == slot {
      index[b] = records[slot].chain
    } else {
      while at != -1 {
        let next = records[at].chain
        if next == slot {
          records[at].chain = records[slot].chain
          break
        }
        at = next
      }
    }
    records[slot].chain = -1
    records[slot].koid = 0
  }

  @_semantics("tarwin.context.any")
  private func find(_ koid: UInt64) -> Int {
    var at = index[bucket(koid)]
    while at != -1, records[at].koid != koid { at = records[at].chain }
    return at
  }

  @_semantics("tarwin.context.any")
  private func takeFree() -> Int {
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    if slot != -1 { freeHead.store(records[slot].next, ordering: .relaxed) }
    gate.unlock()
    return slot
  }

  @_semantics("tarwin.context.any")
  private func free(_ slot: Int) {
    gate.lock()
    records[slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(slot, ordering: .relaxed)
    gate.unlock()
  }

  // MARK: Creation

  /// Create the `DeviceSlot` of `node` for the driver process `process`
  /// (its koid), charged to `ownerJob` (Tarwin §19.2). `isolate` attaches
  /// every member of the node's group to a fresh domain and establishes
  /// interrupt remapping for (group, epoch) before it reports success. The
  /// creator owns one reference to the new header, released by `publish`.
  /// A caller that finds the pool empty may `settle` and `reclaim` and try
  /// again.
  // Invariant: The slot was taken from the free chain, so its header and
  // record are this caller's alone until the slot is indexed. `registry` is
  // the pinned registry, reached only under the device lock.
  @_semantics("tarwin.context.any")
  public func createSlot(
    _ authority: DeviceRootAuthority, node: UInt64, process: UInt64, ownerJob: UInt64,
    isolate: (_ group: UInt64, _ epoch: UInt64) -> Bool
  ) -> SlotCreation {
    let slot = takeFree()
    guard slot != -1 else { return .exhausted }
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.deviceSlot,
        maximumRights: Self.slotRights)
    else {
      free(slot)
      return .exhausted
    }
    plane.lock()
    guard let found = unsafe registry.pointee.node(node) else {
      plane.unlock()
      free(slot)
      return .missing
    }
    // The range objects first: a slot is never assigned without them. A
    // header made for an assignment that is then refused was never
    // published, and its storage is simply written again.
    let rangeCount = found.device.mmio.count
    for range in 0..<rangeCount {
      guard
        let object = unsafe ObjectHeader(
          source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.mmioRange,
          maximumRights: mmioRangeDriverRights)
      else {
        plane.unlock()
        free(slot)
        return .exhausted
      }
      ranges.initialize(slot * Self.rangesPerSlot + range, to: object)
    }
    let lease = unsafe registry.pointee.assign(
      deviceRoot: true, node: node, process: process, isolate: isolate)
    guard let lease else {
      plane.unlock()
      free(slot)
      return found.device.group == nil ? .unassignable : .refused
    }
    headers.initialize(slot, to: header)
    records[slot].rangeCount = rangeCount
    records[slot].node = lease.node
    records[slot].group = lease.group
    records[slot].process = lease.process
    records[slot].epoch = lease.epoch
    records[slot].revoked = false
    records[slot].power = DevicePowerController(supported: found.device.powerStates)
    records[slot].reset = DeviceResetController()
    plane.unlock()
    let koid = headers[slot].koid
    gate.lock()
    records[slot].work = 0
    records[slot].koid = koid
    records[slot].rangesAlive = rangeCount
    records[slot].parked = false
    let b = bucket(koid)
    records[slot].chain = index[b]
    index[b] = slot
    gate.unlock()
    live.wrappingAdd(1, ordering: .relaxed)
    return .created(slot)
  }

  /// The header of a slot `createSlot` returned.
  // Invariant: `slot` came from `createSlot`; the address stays inside the slab.
  @_semantics("tarwin.context.any")
  public func header(of slot: Int) -> UnsafePointer<ObjectHeader> {
    unsafe UnsafePointer(headers.address(slot))
  }

  /// Drop the creator's reference once the handle is installed; `retire`
  /// receives an object nothing kept, whose lease `settle` then revokes.
  // Invariant: `slot` came from `createSlot` and its creator reference is
  // still held, so the header is alive until it is released here.
  @_semantics("tarwin.context.any")
  public func publish(_ slot: Int, retire: (UnsafePointer<ObjectHeader>) -> Void) {
    if headers[slot].release() == .destroy { unsafe retire(UnsafePointer(headers.address(slot))) }
  }

  // MARK: Use

  /// True when `header` is one of this space's slot objects.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  /// The lease a slot object stands for, or nil when the header is not one
  /// of the space's or its teardown has finished. The caller holds a
  /// reference to the header.
  // Invariant: The address is only located in the slab, never followed; the
  // caller's reference keeps the slot from being recycled.
  @_semantics("tarwin.context.any")
  public func lease(of header: UnsafePointer<ObjectHeader>) -> GroupLease? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    plane.lock()
    defer { plane.unlock() }
    return records[slot].revoked ? nil : lease(slot)
  }

  // Caller holds the device lock.
  @_semantics("tarwin.context.any")
  private func lease(_ slot: Int) -> GroupLease {
    GroupLease(
      node: records[slot].node, group: records[slot].group, process: records[slot].process,
      epoch: records[slot].epoch)
  }

  /// Run `body` on the device a slot object grants, under the device lock:
  /// its lease, the group's live slot state, the device's registry node and
  /// the object's power and reset controllers. nil when the header is not
  /// one of the space's, the lease was revoked, the device left the machine
  /// or a reconciliation is staged; the caller reports that as a lost
  /// device and never touches hardware. The caller holds a reference to the
  /// header. `body` must not reenter the space except `destroy` and
  /// `lastHandleClosed`.
  // Invariant: The address is only located in the slab, never followed; the
  // caller's reference keeps the slot from being recycled. `registry` is
  // the pinned registry, reached only under the device lock.
  @_semantics("tarwin.context.any")
  public func withSlot<R>(
    _ header: UnsafePointer<ObjectHeader>,
    _ body: (
      GroupLease, DeviceSlotState, RegistryNode, inout DevicePowerController?,
      inout DeviceResetController
    ) -> R
  ) -> R? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return nil }
    plane.lock()
    defer { plane.unlock() }
    guard !records[slot].revoked else { return nil }
    let lease = lease(slot)
    guard
      let state = unsafe registry.pointee.activeSlot(
        lease, process: lease.process, node: lease.node),
      let node = unsafe registry.pointee.node(lease.node)
    else { return nil }
    return body(lease, state, node, &records[slot].power, &records[slot].reset)
  }

  // MARK: Register ranges

  // Caller holds the device lock and a reference to the header.
  // Invariant: The address is only located in the slab, never followed; a
  // range index below the slot's count is inside the range slab.
  @_semantics("tarwin.context.any")
  private func inventory(_ header: UnsafePointer<ObjectHeader>) -> SlotMmioInventory? {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)), !records[slot].revoked
    else { return nil }
    let ranges = self.ranges
    return unsafe SlotMmioInventory(
      slot: header, lease: lease(slot), count: records[slot].rangeCount
    ) { unsafe UnsafePointer(ranges.address(slot * Self.rangesPerSlot + $0)) }
  }

  // Caller holds the device lock and a reference to the header.
  // Invariant: The address is only located in the slab, never followed. A
  // live range object keeps its slot's storage from being reused, so the
  // record read is the one the range was made with.
  @_semantics("tarwin.context.any")
  private func binding(_ header: UnsafePointer<ObjectHeader>) -> SlotMmioRangeBinding? {
    guard let at = unsafe ranges.slot(of: UnsafeRawPointer(header)) else { return nil }
    let slot = at / Self.rangesPerSlot
    let aperture = at % Self.rangesPerSlot
    guard !records[slot].revoked, aperture < records[slot].rangeCount else { return nil }
    let lease = lease(slot)
    return unsafe SlotMmioRangeBinding(
      range: header, lease: lease, node: lease.node, apertureIndex: aperture)
  }

  /// Run `body` under the device lock with the registry and the lookup of a
  /// slot object's range inventory (`DeviceSlot.mmioRanges`, Tarwin §19.2).
  /// The lookup answers nil for a header that is not one of the space's and
  /// for a revoked slot. The caller keeps the slot header alive (a
  /// reference, or its process's table lock while a handle names it), and
  /// `body` must not reenter the space.
  // Invariant: `registry` is the pinned registry, reached only under the
  // device lock.
  @_semantics("tarwin.context.any")
  public func withInventory<R>(
    _ body: (borrowing HardwareRegistry, (UnsafePointer<ObjectHeader>) -> SlotMmioInventory?) -> R
  ) -> R {
    plane.lock()
    defer { plane.unlock() }
    return unsafe body(registry.pointee) { unsafe inventory($0) }
  }

  /// Run `body` under the device lock with the registry and the lookup of a
  /// range object's binding (`MmioRange.map`, Tarwin §19.3): the lease it
  /// was published under and the index of its aperture, whose geometry the
  /// caller then reads from the registry. The lookup answers nil for a
  /// header that is not one of the space's and for a range whose slot was
  /// revoked. The caller holds a reference to the header, and `body` must
  /// not reenter the space. Holding the device lock across the mapping
  /// orders it against the group's revocation: a mapping is either made
  /// before `revokeMaps` runs, and removed by it, or refused.
  // Invariant: As for `withInventory`.
  @_semantics("tarwin.context.any")
  public func withBinding<R>(
    _ body: (borrowing HardwareRegistry, (UnsafePointer<ObjectHeader>) -> SlotMmioRangeBinding?)
      -> R
  ) -> R {
    plane.lock()
    defer { plane.unlock() }
    return unsafe body(registry.pointee) { unsafe binding($0) }
  }

  // Caller holds the gate: a dead, revoked slot with no range object left
  // goes to the chain `reclaim` returns to the pool after the read epoch.
  @_semantics("tarwin.context.any")
  private func retire(_ slot: Int) {
    records[slot].next = -1
    let tail = retiredTail.load(ordering: .relaxed)
    if tail == -1 {
      retiredHead.store(slot, ordering: .relaxed)
    } else {
      records[tail].next = slot
    }
    retiredTail.store(slot, ordering: .relaxed)
    waiting.wrappingAdd(1, ordering: .relaxed)
    retired.wrappingAdd(1, ordering: .relaxed)
  }

  // MARK: Lifecycle

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private func enqueue(_ slot: Int, _ bits: UInt8) {
    let had = records[slot].work
    records[slot].work = had | bits | workQueued
    guard had & workQueued == 0 else { return }
    records[slot].workNext = -1
    let tail = workTail.load(ordering: .relaxed)
    if tail == -1 {
      workHead.store(slot, ordering: .relaxed)
    } else {
      records[tail].workNext = slot
    }
    workTail.store(slot, ordering: .relaxed)
    pending.wrappingAdd(1, ordering: .relaxed)
  }

  /// The last closeable handle to the slot object with this koid has gone
  /// (the kernel's `CallMachine.lastHandleClosed` for a `DeviceSlot`).
  /// Constant work under any lock; `settle` revokes the lease.
  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64) {
    gate.lock()
    let slot = find(koid)
    if slot != -1, records[slot].work & workDestroyed == 0 { enqueue(slot, workClose) }
    gate.unlock()
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was one of the space's objects, a
  /// slot or one of a slot's register ranges.
  /// Constant work under any lock; `settle` revokes and retires it.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    if let range = unsafe ranges.slot(of: UnsafeRawPointer(header)) {
      // A range object's last reference went with a driver's handle, after
      // the space dropped its own at revocation.
      let slot = range / Self.rangesPerSlot
      gate.lock()
      records[slot].rangesAlive -= 1
      if records[slot].rangesAlive == 0, records[slot].parked {
        records[slot].parked = false
        retire(slot)
      }
      gate.unlock()
      return true
    }
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if records[slot].work & workDestroyed == 0 { enqueue(slot, workDead | workDestroyed) }
    gate.unlock()
    return true
  }

  /// Carry out pending closes and destructions, attempting at most `limit`
  /// of them, and return how many finished. Each revokes its lease through
  /// the registry in the mandatory order — mask and drain interrupts, revoke
  /// register mappings, retire DMA, reset the group — and a step `teardown`
  /// could not finish, or a reconciliation that is staged, leaves the object
  /// queued so a later call resumes at that step; one call tries each
  /// waiting object at most once. Call it holding no
  /// handle-table lock, and from a timer tick or an idle CPU while
  /// `pendingCount` is nonzero.
  // Invariant: An object taken from the work chain is in a slot that cannot
  // be recycled before this CPU leaves the read epoch entered around it: a
  // slot is retired only by the work of its destruction, and returns to the
  // pool only after the epoch. `registry` is the pinned registry, reached
  // only under the device lock.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<P: GroupTeardown & ~Copyable>(
    limit: Int, cpu: Int, teardown: inout P
  ) -> Int {
    var done = 0
    var attempts = 0
    // An object whose teardown cannot finish yet goes back on the chain, so
    // one call visits no more objects than were waiting when it began.
    let limit = min(limit, pending.load(ordering: .acquiring))
    while attempts < limit, pending.load(ordering: .acquiring) != 0 {
      attempts += 1
      let outcome = unsafe objects.pointee.reclaimer.domain.withRead(slot: cpu) { () -> Int in
        gate.lock()
        let slot = workHead.load(ordering: .relaxed)
        var bits: UInt8 = 0
        if slot != -1 {
          let next = records[slot].workNext
          workHead.store(next, ordering: .relaxed)
          if next == -1 { workTail.store(-1, ordering: .relaxed) }
          bits = records[slot].work
          records[slot].work = bits & workDestroyed
          pending.wrappingSubtract(1, ordering: .relaxed)
        }
        gate.unlock()
        guard slot != -1 else { return -1 }
        plane.lock()
        var dropped = 0
        if !records[slot].revoked {
          let lease = lease(slot)
          if unsafe !registry.pointee.holds(lease)
            || registry.pointee.revoke(lease, deviceRoot: true, provider: &teardown)
          {
            records[slot].revoked = true
            dropped = records[slot].rangeCount
          }
        }
        let revoked = records[slot].revoked
        plane.unlock()
        // The lease is over: the space's reference to each range object
        // goes, once. One a driver's handle still names lives on, refusing
        // every use, until that handle is closed.
        var died = 0
        for range in 0..<dropped
        where ranges[slot * Self.rangesPerSlot + range].release() == .destroy {
          died += 1
        }
        guard revoked else {
          // Keep what was asked for and try the unfinished step again.
          gate.lock()
          enqueue(slot, bits & (workClose | workDead))
          gate.unlock()
          return 0
        }
        gate.lock()
        records[slot].rangesAlive -= died
        guard bits & workDead != 0 else {
          gate.unlock()
          return 1
        }
        unlink(slot)
        if records[slot].rangesAlive == 0 {
          retire(slot)
        } else {
          records[slot].parked = true
        }
        gate.unlock()
        live.wrappingSubtract(1, ordering: .relaxed)
        return 1
      }
      guard outcome != -1 else { break }
      done += outcome
    }
    return done
  }

  /// Drive the read epoch: return the batch of destroyed objects whose
  /// readers have all left to the pool, then start a grace period for the
  /// objects destroyed since. Constant work plus one load per CPU; call it
  /// from a timer tick or an idle CPU while `retiredCount` is nonzero.
  /// Returns the number of slots returned.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var freed = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      records[graceTail.load(ordering: .relaxed)].next = freeHead.load(ordering: .relaxed)
      freeHead.store(graceHead.load(ordering: .relaxed), ordering: .relaxed)
      graceHead.store(-1, ordering: .relaxed)
      graceTail.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
      freed = graceCount.load(ordering: .relaxed)
      graceCount.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0,
      retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      graceTail.store(retiredTail.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      retiredTail.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
      graceCount.store(waiting.load(ordering: .relaxed), ordering: .relaxed)
      waiting.store(0, ordering: .relaxed)
    }
    gate.unlock()
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }
}
