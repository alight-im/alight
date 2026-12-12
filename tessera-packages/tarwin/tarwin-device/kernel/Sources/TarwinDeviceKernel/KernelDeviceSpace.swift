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
  // The slot's `Interrupt` objects: the device's wired interrupts first,
  // then the vectors allocated under the lease so far.
  fileprivate var wiredCount = 0
  fileprivate var interruptCount = 0
  fileprivate var power: DevicePowerController? = nil
  fileprivate var reset = DeviceResetController()
  // Under the gate: the free or retired chain, the koid index chain and the
  // object's place in the chain of pending lifecycle work.
  fileprivate var next = -1
  fileprivate var chain = -1
  fileprivate var groupChain = -1
  fileprivate var koid: UInt64 = 0
  fileprivate var work: UInt8 = 0
  fileprivate var workNext = -1
  // Range, interrupt, domain and DMA buffer objects of this slot not yet destroyed
  // and retired, and whether the destroyed slot waits for them before its
  // storage is retired.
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

// The peer half of the machine's DMA hardware as `PeerDmaInstallation`
// drives it. The pointer exists only for one locked installation call, so
// hardware state is mutated in place rather than in a copied handle.
@unsafe
private struct KernelPeerDmaPlatform<D: DeviceDmaHardware>: DmaPeerCallPlatform {
  let dma: UnsafeMutablePointer<D>
  let lease: GroupLease

  @_semantics("tarwin.context.any")
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool {
    unsafe dma.pointee.acquirePeerConsent(consent)
  }
  @_semantics("tarwin.context.any")
  mutating func mapPeer(
    domain: UInt64, address: UInt64, aperture: DeviceRange, access: DmaAccess
  ) -> Bool {
    unsafe dma.pointee.mapPeer(lease: lease, address: address, aperture: aperture, access: access)
  }
}

/// The kernel's storage for `DeviceSlot` objects and the lock of the device
/// registry they are leases of (Tarwin §19.1, §19.2).
///
/// Nothing is allocated. Slot objects come from a fixed pool the composition
/// sizes at boot; the registry is the composition's too, in its own storage
/// (DV-091), and is reached only through this space once the space exists.
/// A slot object is found from its header address by arithmetic and from its
/// koid or hot-plug group through two virtual chains in one fixed index, so
/// no operation's cost grows with the number of devices or slots.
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
  // Nil in a space built without range storage: its slots list no ranges.
  private let ranges: DeviceSlab<ObjectHeader>?
  // DMA storage, all or none: one domain header per slot object, a fixed
  // run of mapping entries per slot object, and one pool of buffer objects.
  private let domains: DeviceSlab<ObjectHeader>?
  // Under the device lock: each slot object's I/O address space; koid zero
  // while the slot has none.
  private let spaces: DeviceSlab<SlotDomain>?
  private let entries: DeviceSlab<DomainEntry>?
  private let buffers: DeviceSlab<ObjectHeader>?
  private let bufferRecords: DeviceSlab<DmaBufferRecord>?
  /// The DMA mappings one slot's domain can hold at once; zero in a space
  /// built without DMA storage.
  public let mappingsPerSlot: Int
  // Interrupt storage, both or neither: a fixed run of `Interrupt` objects
  // per slot object and the delivery state of each.
  private let interrupts: DeviceSlab<ObjectHeader>?
  private let interruptStates: DeviceSlab<DeviceInterruptRecord>?
  /// The `Interrupt` objects one slot can carry, its device's wired
  /// interrupts and every vector allocated during one lease together; zero
  /// in a space built without interrupt storage.
  public let interruptsPerSlot: Int
  // Doorbell grant records, a fixed run per slot object.
  private let doorbells: DeviceSlab<DeviceDoorbellRecord>?
  /// The doorbell pages one slot can have granted at once (Tarwin §22.3);
  /// zero in a space built without doorbell storage.
  public let doorbellsPerSlot: Int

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
  // The DmaBuffer pool's chains, linked through `DmaBufferRecord.next`.
  private let bufferFree = Atomic<Int>(-1)
  private let bufferWorkHead = Atomic<Int>(-1)
  private let bufferWorkTail = Atomic<Int>(-1)
  private let bufferRetiredHead = Atomic<Int>(-1)
  private let bufferRetiredTail = Atomic<Int>(-1)
  private let bufferGraceHead = Atomic<Int>(-1)
  private let bufferGraceTail = Atomic<Int>(-1)
  // Buffers on the work chain (counted in `pending` too), on the retired
  // chain and in the grace batch (both counted in `retired` too).
  private let bufferWork = Atomic<Int>(0)
  private let bufferWaiting = Atomic<Int>(0)
  private let bufferGraceCount = Atomic<Int>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it: `slotRecords` and `slotHeaders` hold one
  /// element per slot object and `slotIndex` has a power-of-two count. The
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
    slotIndex: UnsafeMutableBufferPointer<Int>
  ) {
    unsafe self.init(
      objects: objects, koids: koids, resources: resources, registry: registry,
      slotRecords: slotRecords, slotHeaders: slotHeaders, slotIndex: slotIndex,
      rangeHeaders: nil, dma: nil, interrupts: nil, doorbells: nil)
  }

  /// A space whose slots carry the `MmioRange` objects of their devices'
  /// register regions (Tarwin §19.3): as above, and `rangeHeaders` holds
  /// `rangesPerSlot` elements per slot object. The space built without
  /// them gives every slot an empty range list.
  // Invariant: As for the initializer above.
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
    unsafe self.init(
      objects: objects, koids: koids, resources: resources, registry: registry,
      slotRecords: slotRecords, slotHeaders: slotHeaders, slotIndex: slotIndex,
      rangeHeaders: rangeHeaders, dma: nil, interrupts: nil, doorbells: nil)
  }

  /// A space whose slots carry an `IommuDomain` and whose drivers can make
  /// `DmaBuffer` objects (Tarwin §19.4). Besides the storage above:
  /// `domainHeaders` and `domainStates` hold one element per slot object,
  /// `domainEntries` an equal nonzero number of elements per slot object
  /// (the mappings one domain can hold at once), and `bufferHeaders` and
  /// `bufferRecords` one element per `DmaBuffer` object that can exist in
  /// the machine.
  // Invariant: As for the initializer above.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>,
    registry: UnsafeMutablePointer<HardwareRegistry>,
    slotRecords: UnsafeMutableBufferPointer<DeviceSlotRecord>,
    slotHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    slotIndex: UnsafeMutableBufferPointer<Int>,
    rangeHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    domainHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    domainStates: UnsafeMutableBufferPointer<SlotDomain>,
    domainEntries: UnsafeMutableBufferPointer<DomainEntry>,
    bufferHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    bufferRecords: UnsafeMutableBufferPointer<DmaBufferRecord>
  ) {
    unsafe self.init(
      objects: objects, koids: koids, resources: resources, registry: registry,
      slotRecords: slotRecords, slotHeaders: slotHeaders, slotIndex: slotIndex,
      rangeHeaders: rangeHeaders,
      dma: (domainHeaders, domainStates, domainEntries, bufferHeaders, bufferRecords),
      interrupts: nil, doorbells: nil)
  }

  /// A space whose slots also carry the `Interrupt` objects of their
  /// devices (Tarwin §18.2, §19.2). Besides the storage above:
  /// `interruptHeaders` and `interruptRecords` hold an equal nonzero number
  /// of elements per slot object, the most interrupt objects one lease can
  /// have: a device with more wired interrupts than that gets no slot, and
  /// `DeviceSlot.allocateVectors` is refused once a lease has used them up.
  // Invariant: As for the initializer above.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>,
    registry: UnsafeMutablePointer<HardwareRegistry>,
    slotRecords: UnsafeMutableBufferPointer<DeviceSlotRecord>,
    slotHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    slotIndex: UnsafeMutableBufferPointer<Int>,
    rangeHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    domainHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    domainStates: UnsafeMutableBufferPointer<SlotDomain>,
    domainEntries: UnsafeMutableBufferPointer<DomainEntry>,
    bufferHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    bufferRecords: UnsafeMutableBufferPointer<DmaBufferRecord>,
    interruptHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    interruptRecords: UnsafeMutableBufferPointer<DeviceInterruptRecord>
  ) {
    unsafe self.init(
      objects: objects, koids: koids, resources: resources, registry: registry,
      slotRecords: slotRecords, slotHeaders: slotHeaders, slotIndex: slotIndex,
      rangeHeaders: rangeHeaders,
      dma: (domainHeaders, domainStates, domainEntries, bufferHeaders, bufferRecords),
      interrupts: (interruptHeaders, interruptRecords), doorbells: nil)
  }

  /// A space whose drivers can also grant doorbell pages to their clients
  /// (Tarwin §22.3). Besides the storage above: `doorbellRecords` holds an
  /// equal nonzero number of elements per slot object, the most doorbell
  /// pages one lease can have granted at once.
  // Invariant: As for the initializer above.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>,
    registry: UnsafeMutablePointer<HardwareRegistry>,
    slotRecords: UnsafeMutableBufferPointer<DeviceSlotRecord>,
    slotHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    slotIndex: UnsafeMutableBufferPointer<Int>,
    rangeHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    domainHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    domainStates: UnsafeMutableBufferPointer<SlotDomain>,
    domainEntries: UnsafeMutableBufferPointer<DomainEntry>,
    bufferHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    bufferRecords: UnsafeMutableBufferPointer<DmaBufferRecord>,
    interruptHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    interruptRecords: UnsafeMutableBufferPointer<DeviceInterruptRecord>,
    doorbellRecords: UnsafeMutableBufferPointer<DeviceDoorbellRecord>
  ) {
    unsafe self.init(
      objects: objects, koids: koids, resources: resources, registry: registry,
      slotRecords: slotRecords, slotHeaders: slotHeaders, slotIndex: slotIndex,
      rangeHeaders: rangeHeaders,
      dma: (domainHeaders, domainStates, domainEntries, bufferHeaders, bufferRecords),
      interrupts: (interruptHeaders, interruptRecords), doorbells: doorbellRecords)
  }

  // Invariant: As for the public initializers, whose promises this takes.
  @_semantics("tarwin.context.any")
  private init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>,
    registry: UnsafeMutablePointer<HardwareRegistry>,
    slotRecords: UnsafeMutableBufferPointer<DeviceSlotRecord>,
    slotHeaders: UnsafeMutableBufferPointer<ObjectHeader>,
    slotIndex: UnsafeMutableBufferPointer<Int>,
    rangeHeaders: UnsafeMutableBufferPointer<ObjectHeader>?,
    dma: (
      UnsafeMutableBufferPointer<ObjectHeader>, UnsafeMutableBufferPointer<SlotDomain>,
      UnsafeMutableBufferPointer<DomainEntry>,
      UnsafeMutableBufferPointer<ObjectHeader>, UnsafeMutableBufferPointer<DmaBufferRecord>
    )?,
    interrupts: (
      UnsafeMutableBufferPointer<ObjectHeader>, UnsafeMutableBufferPointer<DeviceInterruptRecord>
    )?,
    doorbells: UnsafeMutableBufferPointer<DeviceDoorbellRecord>?
  ) {
    guard let records = unsafe DeviceSlab(slotRecords),
      let headers = unsafe DeviceSlab(slotHeaders), let index = unsafe DeviceSlab(slotIndex),
      headers.count == records.count, index.count & (index.count - 1) == 0
    else { return nil }
    var rangeSlab: DeviceSlab<ObjectHeader>? = nil
    if let rangeHeaders = unsafe rangeHeaders {
      guard let ranges = unsafe DeviceSlab(rangeHeaders),
        ranges.count / Self.rangesPerSlot == records.count,
        ranges.count % Self.rangesPerSlot == 0
      else { return nil }
      rangeSlab = ranges
    }
    var domainSlab: DeviceSlab<ObjectHeader>? = nil
    var spaceSlab: DeviceSlab<SlotDomain>? = nil
    var entrySlab: DeviceSlab<DomainEntry>? = nil
    var bufferSlab: DeviceSlab<ObjectHeader>? = nil
    var bufferRecordSlab: DeviceSlab<DmaBufferRecord>? = nil
    if let dma = unsafe dma {
      guard let domains = unsafe DeviceSlab(dma.0), let spaces = unsafe DeviceSlab(dma.1),
        let entries = unsafe DeviceSlab(dma.2),
        let buffers = unsafe DeviceSlab(dma.3), let bufferRecords = unsafe DeviceSlab(dma.4),
        domains.count == records.count, spaces.count == records.count,
        entries.count % records.count == 0, bufferRecords.count == buffers.count
      else { return nil }
      domainSlab = domains
      spaceSlab = spaces
      entrySlab = entries
      bufferSlab = buffers
      bufferRecordSlab = bufferRecords
    }
    var lineSlab: DeviceSlab<ObjectHeader>? = nil
    var lineStateSlab: DeviceSlab<DeviceInterruptRecord>? = nil
    if let interrupts = unsafe interrupts {
      guard let lines = unsafe DeviceSlab(interrupts.0),
        let states = unsafe DeviceSlab(interrupts.1),
        states.count == lines.count, lines.count % records.count == 0
      else { return nil }
      lineSlab = lines
      lineStateSlab = states
    }
    var bellSlab: DeviceSlab<DeviceDoorbellRecord>? = nil
    if let doorbells = unsafe doorbells {
      guard let bells = unsafe DeviceSlab(doorbells), bells.count % records.count == 0
      else { return nil }
      bellSlab = bells
    }
    // Every refusal is above: nothing below fails.
    self.doorbells = bellSlab
    doorbellsPerSlot = bellSlab.map { $0.count / records.count } ?? 0
    if let bells = bellSlab {
      for bell in 0..<bells.count { bells.initialize(bell, to: DeviceDoorbellRecord()) }
    }
    self.interrupts = lineSlab
    interruptStates = lineStateSlab
    interruptsPerSlot = lineSlab.map { $0.count / records.count } ?? 0
    if let states = lineStateSlab {
      for line in 0..<states.count { states.initialize(line, to: DeviceInterruptRecord()) }
    }
    ranges = rangeSlab
    domains = domainSlab
    spaces = spaceSlab
    entries = entrySlab
    buffers = bufferSlab
    bufferRecords = bufferRecordSlab
    mappingsPerSlot = entrySlab.map { $0.count / records.count } ?? 0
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
    if let spaces = spaceSlab, let entries = entrySlab, let buffers = bufferSlab,
      let bufferRecords = bufferRecordSlab
    {
      for slot in 0..<spaces.count { spaces.initialize(slot, to: Self.noDomain()) }
      for entry in 0..<entries.count { entries.initialize(entry, to: .vacant) }
      for buffer in 0..<buffers.count {
        bufferRecords.initialize(buffer, to: DmaBufferRecord())
        bufferRecords[buffer].next = buffer + 1 < buffers.count ? buffer + 1 : -1
      }
      bufferFree.store(0, ordering: .relaxed)
    }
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

  // Index entries are virtual: even is a slot's koid chain node, odd its
  // group chain node. One fixed bucket array therefore answers both lookups
  // without scanning the slot pool.
  @_semantics("tarwin.context.any")
  private static func entry(_ slot: Int, group: Bool) -> Int { slot << 1 | (group ? 1 : 0) }

  @_semantics("tarwin.context.any")
  private func nextInIndex(_ entry: Int) -> Int {
    entry & 1 == 0 ? records[entry >> 1].chain : records[entry >> 1].groupChain
  }

  @_semantics("tarwin.context.any")
  private func unlinkIndex(_ slot: Int, group: Bool, key: UInt64) {
    let wanted = Self.entry(slot, group: group)
    let b = bucket(key)
    var at = index[b]
    if at == wanted {
      index[b] = nextInIndex(at)
    } else {
      while at != -1 {
        let next = nextInIndex(at)
        if next == wanted {
          if at & 1 == 0 {
            records[at >> 1].chain = nextInIndex(wanted)
          } else {
            records[at >> 1].groupChain = nextInIndex(wanted)
          }
          break
        }
        at = next
      }
    }
    if group {
      records[slot].groupChain = -1
    } else {
      records[slot].chain = -1
    }
  }

  @_semantics("tarwin.context.any")
  private func unlink(_ slot: Int) {
    unlinkIndex(slot, group: false, key: records[slot].koid)
    unlinkIndex(slot, group: true, key: records[slot].group)
    records[slot].koid = 0
  }

  @_semantics("tarwin.context.any")
  private func find(_ koid: UInt64) -> Int {
    var at = index[bucket(koid)]
    while at != -1 {
      let slot = at >> 1
      if at & 1 == 0, records[slot].koid == koid { return slot }
      at = nextInIndex(at)
    }
    return -1
  }

  @_semantics("tarwin.context.any")
  private func find(group: UInt64) -> Int {
    var at = index[bucket(group)]
    while at != -1 {
      let slot = at >> 1
      if at & 1 != 0, records[slot].group == group { return slot }
      at = nextInIndex(at)
    }
    return -1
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
    createSlot(
      authority, node: node, process: process, ownerJob: ownerJob, isolate: isolate,
      geometry: { _, _ in nil })
  }

  /// The same, for a machine with DMA: after `isolate` succeeds, `geometry`
  /// answers the I/O address space of the domain it made, and the slot then
  /// carries an `IommuDomain` object over it (Tarwin §19.4 rule 1). nil, an
  /// address space that is not whole pages, or a space built without DMA
  /// storage leaves the slot without a domain.
  // Invariant: As above; a domain's entries are the run of the entry slab
  // that belongs to the slot, which nothing else reaches while the slot is
  // off the free chain.
  @_semantics("tarwin.context.any")
  public func createSlot(
    _ authority: DeviceRootAuthority, node: UInt64, process: UInt64, ownerJob: UInt64,
    isolate: (_ group: UInt64, _ epoch: UInt64) -> Bool,
    geometry: (_ group: UInt64, _ epoch: UInt64) -> DmaDomainGeometry?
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
    let rangeCount = ranges == nil ? 0 : found.device.mmio.count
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
      ranges?.initialize(slot * Self.rangesPerSlot + range, to: object)
    }
    // The same for the device's wired interrupts. A device with more than
    // one lease's run holds cannot be given a slot by this space.
    let wired = interrupts == nil ? 0 : Int(found.device.wiredInterrupts)
    guard wired <= interruptsPerSlot else {
      plane.unlock()
      free(slot)
      return .exhausted
    }
    for line in 0..<wired {
      guard
        let object = unsafe ObjectHeader(
          source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.interrupt,
          maximumRights: interruptDriverRights)
      else {
        plane.unlock()
        free(slot)
        return .exhausted
      }
      interrupts?.initialize(slot * interruptsPerSlot + line, to: object)
    }
    var space: DmaDomainGeometry? = nil
    if let domains {
      guard
        let object = unsafe ObjectHeader(
          source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.iommuDomain,
          maximumRights: TarwinRights.manage)
      else {
        plane.unlock()
        free(slot)
        return .exhausted
      }
      domains.initialize(slot, to: object)
    }
    let lease = unsafe registry.pointee.assign(
      deviceRoot: true, node: node, process: process,
      isolate: { group, epoch in
        guard isolate(group, epoch) else { return false }
        space = geometry(group, epoch)
        return true
      })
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
    records[slot].wiredCount = wired
    records[slot].interruptCount = wired
    if let interruptStates {
      for line in 0..<wired {
        interruptStates[slot * interruptsPerSlot + line].state.store(
          DeviceInterruptRecord.idle, ordering: .releasing)
      }
    }
    var children = rangeCount + wired
    if let domains, let spaces, let entries {
      if let space, space.aperture.valid(),
        space.pageBytes != 0, space.pageBytes & (space.pageBytes - 1) == 0,
        space.aperture.base & (space.pageBytes - 1) == 0,
        space.aperture.length & (space.pageBytes - 1) == 0
      {
        unsafe spaces[slot] = SlotDomain(
          group: lease.group, koid: domains[slot].koid, epoch: lease.epoch,
          aperture: space.aperture, page: space.pageBytes,
          storage: UnsafeMutableBufferPointer(
            start: entries.address(slot * mappingsPerSlot), count: mappingsPerSlot))
        children += 1
      } else {
        spaces[slot] = Self.noDomain()
      }
    }
    let koid = headers[slot].koid
    // Publish while the device lock is still held: a hot-plug commit ordered
    // after this creation either finds this exact slot by group or runs
    // before the lease existed. Lock order is device lock, then gate.
    gate.lock()
    records[slot].work = 0
    records[slot].koid = koid
    records[slot].rangesAlive = children
    records[slot].parked = false
    let koidBucket = bucket(koid)
    records[slot].chain = index[koidBucket]
    index[koidBucket] = Self.entry(slot, group: false)
    let groupBucket = bucket(lease.group)
    records[slot].groupChain = index[groupBucket]
    index[groupBucket] = Self.entry(slot, group: true)
    gate.unlock()
    plane.unlock()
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
    guard !records[slot].revoked else { return nil }
    let lease = lease(slot)
    // Hot-plug can revoke the registry lease before the object's queued
    // withdrawal has run. Never admit or use that in-between state as live.
    return unsafe registry.pointee.holds(lease) ? lease : nil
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
    guard let ranges else {
      return unsafe SlotMmioInventory(slot: header, lease: lease(slot), count: 0) { _ in header }
    }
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
    guard let at = unsafe ranges?.slot(of: UnsafeRawPointer(header)) else { return nil }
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

  // MARK: Doorbells

  /// `MmioRange.grantDoorbell` (Tarwin §22.3): map one designated page of
  /// the register region `header` names into `client`, for the driver
  /// process `owner`, and record the grant so that it is removed with the
  /// driver's slot. The checks, the mapping and the record are made under
  /// the device lock: the grant is either recorded before the group's
  /// revocation, and removed by it, or refused. A page has one client at a
  /// time, until the lease ends. The caller holds a reference to both
  /// headers.
  // Invariant: The range's address is only located in the slab, never
  // followed; a record index is inside the slot's run of the doorbell slab.
  // `registry` is the pinned registry, reached only under the device lock.
  // The client's header is alive by the caller's reference, and by the
  // record's own from the grant until the mapping is gone.
  @_semantics("tarwin.context.any")
  public func grantDoorbell<H: DeviceDoorbellHardware>(
    range header: UnsafePointer<ObjectHeader>, owner: UInt64,
    client: UnsafePointer<ObjectHeader>, offset: UInt64, pageBytes: UInt64, hardware: inout H
  ) -> DoorbellGrantOutcome {
    guard let doorbells else { return .unsupported }
    plane.lock()
    defer { plane.unlock() }
    guard let binding = unsafe binding(header),
      let at = unsafe ranges?.slot(of: UnsafeRawPointer(header))
    else { return .lost }
    let lease = binding.lease
    guard lease.process == owner else { return .denied }
    guard unsafe registry.pointee.activeSlot(lease, process: owner, node: lease.node) != nil,
      let node = unsafe registry.pointee.node(lease.node),
      binding.apertureIndex < node.device.mmio.count
    else { return .lost }
    let aperture = node.device.mmio[binding.apertureIndex].range
    guard pageBytes != 0, offset % pageBytes == 0, offset < aperture.length,
      pageBytes <= aperture.length - offset,
      hardware.designates(
        node: node, aperture: binding.apertureIndex, offset: offset, bytes: pageBytes)
    else { return .notDesignated }
    let base = (at / Self.rangesPerSlot) * doorbellsPerSlot
    var free = -1
    for bell in base..<(base + doorbellsPerSlot) {
      if unsafe doorbells[bell].client == nil {
        if free == -1 { free = bell }
      } else if doorbells[bell].aperture == binding.apertureIndex
        && doorbells[bell].offset == offset
      {
        return .busy
      }
    }
    guard free != -1 else { return .exhausted }
    guard unsafe client.pointee.retainIfLive() else { return .lost }
    let physical = aperture.base + offset
    guard unsafe hardware.install(lease: lease, client: client, physical: physical, bytes: pageBytes)
    else {
      // The caller's reference outlives this one.
      _ = unsafe client.pointee.release()
      return .refused
    }
    unsafe doorbells[free].client = client
    doorbells[free].aperture = binding.apertureIndex
    doorbells[free].offset = offset
    doorbells[free].physical = physical
    doorbells[free].bytes = pageBytes
    doorbells[free].mapped = true
    return .granted
  }

  // Give back the client references of a slot's removed doorbell mappings.
  // Called with no lock held; each record is taken under the device lock.
  // Invariant: A record index is inside the slot's run of the doorbell
  // slab; a taken client is the reference the grant recorded.
  @_semantics("tarwin.context.any")
  private func releaseDoorbellClients(
    _ slot: Int, dispose: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    guard let doorbells else { return }
    for bell in (slot * doorbellsPerSlot)..<((slot + 1) * doorbellsPerSlot) {
      plane.lock()
      var client: UnsafePointer<ObjectHeader>? = nil
      if !doorbells[bell].mapped {
        unsafe client = doorbells[bell].client
        unsafe doorbells[bell].client = nil
      }
      plane.unlock()
      if let client = unsafe client, unsafe client.pointee.release() == .destroy {
        unsafe dispose(client)
      }
    }
  }

  // MARK: Interrupts

  // Caller holds the device lock and keeps the slot header alive.
  // Invariant: The address is only located in the slab, never followed; the
  // slot's wired interrupt objects were initialised when the slot was made.
  @_semantics("tarwin.context.any")
  private func interruptInventory(_ header: UnsafePointer<ObjectHeader>)
    -> SlotInterruptInventory?
  {
    guard let interrupts, let slot = unsafe headers.slot(of: UnsafeRawPointer(header)),
      !records[slot].revoked
    else { return nil }
    return unsafe SlotInterruptInventory(
      slot: header, lease: lease(slot),
      first: UnsafePointer(interrupts.address(slot * interruptsPerSlot)),
      count: records[slot].wiredCount)
  }

  // Caller holds the device lock and keeps the slot header alive.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  private func leaseBinding(_ header: UnsafePointer<ObjectHeader>) -> SlotObjectLeaseBinding? {
    guard interrupts != nil, let slot = unsafe headers.slot(of: UnsafeRawPointer(header)),
      !records[slot].revoked
    else { return nil }
    return unsafe SlotObjectLeaseBinding(slot: header, lease: lease(slot))
  }

  /// True when the space was built with interrupt storage.
  public var deliversInterrupts: Bool {
    @_semantics("tarwin.context.any") get { interrupts != nil }
  }

  /// Run `body` under the device lock with the registry and the lookups of
  /// a slot object's wired interrupt objects (`DeviceSlot.interrupts`) and
  /// of its lease (`DeviceSlot.allocateVectors`, Tarwin §19.2). Both answer
  /// nil for a header that is not one of the space's, for a revoked slot
  /// and in a space built without interrupt storage. The caller keeps the
  /// slot header alive. Inside, `body` may call `allocateVectors`,
  /// `releaseVectors`, `armWired` and `arm`, and must not otherwise reenter
  /// the space.
  // Invariant: `registry` is the pinned registry, reached only under the
  // device lock.
  @_semantics("tarwin.context.any")
  public func withInterrupts<R>(
    _ body: (
      borrowing HardwareRegistry, (UnsafePointer<ObjectHeader>) -> SlotInterruptInventory?,
      (UnsafePointer<ObjectHeader>) -> SlotObjectLeaseBinding?
    ) -> R
  ) -> R {
    plane.lock()
    defer { plane.unlock() }
    return unsafe body(
      registry.pointee, { unsafe interruptInventory($0) }, { unsafe leaseBinding($0) })
  }

  // Caller holds the device lock. `at` is an interrupt object of a slot
  // whose lease is live.
  @_semantics("tarwin.context.any")
  private func line(_ at: Int) -> DeviceInterruptLine {
    let slot = at / interruptsPerSlot
    let position = at % interruptsPerSlot
    let wired = position < records[slot].wiredCount
    return DeviceInterruptLine(
      lease: lease(slot), wired: wired,
      index: UInt32(wired ? position : position - records[slot].wiredCount), route: at)
  }

  /// `count` new vector objects for the lease of the slot object `slot`,
  /// charged to `job`, allocated and remapped by `hardware` and still
  /// masked; nil when the lease has no room for them, koids ran out or the
  /// hardware refused, and then nothing was allocated. The space holds one
  /// reference to each until the lease is revoked or `releaseVectors` gives
  /// them back. Call it only inside a `withInterrupts` body. The work is
  /// proportional to `count` alone.
  // Invariant: The run of a live slot beyond its interrupt count is
  // reached by nothing else until the count is raised below, under the
  // device lock the caller holds. `koids` is the pinned source.
  @_semantics("tarwin.context.any")
  public func allocateVectors<H: DeviceInterruptHardware>(
    slot header: UnsafePointer<ObjectHeader>, count: Int, job: UInt64, hardware: inout H
  ) -> SlotVectorAllocation? {
    guard let interrupts, let interruptStates,
      let slot = unsafe headers.slot(of: UnsafeRawPointer(header)), !records[slot].revoked
    else { return nil }
    let position = records[slot].interruptCount
    guard count > 0, count <= interruptsPerSlot - position else { return nil }
    let base = slot * interruptsPerSlot + position
    for vector in 0..<count {
      guard
        let object = unsafe ObjectHeader(
          source: koids.pointee, ownerJob: job, kind: TarwinKind.interrupt,
          maximumRights: interruptDriverRights)
      else { return nil }
      interrupts.initialize(base + vector, to: object)
    }
    let lease = lease(slot)
    guard
      hardware.allocateVectors(
        lease: lease, first: UInt32(position - records[slot].wiredCount), count: UInt32(count),
        route: base)
    else { return nil }
    for vector in 0..<count {
      interruptStates[base + vector].state.store(DeviceInterruptRecord.idle, ordering: .releasing)
    }
    records[slot].interruptCount = position + count
    gate.lock()
    records[slot].rangesAlive += count
    gate.unlock()
    return unsafe SlotVectorAllocation(
      lease: lease, first: UnsafePointer(interrupts.address(base)), count: count)
  }

  /// Give back the `count` vector objects starting at `first`, which
  /// `allocateVectors` made and whose handles could not be published:
  /// their vectors return to the hardware and the space's references go.
  /// Their places in the lease's run are not used again before the lease
  /// ends. Call it only inside a `withInterrupts` body, after the handles
  /// were closed. `koid` is the first object's: a caller that left the
  /// device lock since the allocation may name storage whose lease ended
  /// meanwhile, and then nothing is done, the revocation having let the
  /// objects go.
  // Invariant: The address is only located in the slab, never followed.
  // The vectors were never unmasked, so no handler reads their state.
  @_semantics("tarwin.context.any")
  public func releaseVectors<H: DeviceInterruptHardware>(
    first: UnsafePointer<ObjectHeader>, koid: UInt64, count: Int, hardware: inout H
  ) {
    guard let interrupts, let interruptStates,
      let base = unsafe interrupts.slot(of: UnsafeRawPointer(first)), count > 0,
      base % interruptsPerSlot + count <= interruptsPerSlot,
      interruptStates[base].state.load(ordering: .acquiring) == DeviceInterruptRecord.idle,
      interrupts[base].koid == koid
    else { return }
    let slot = base / interruptsPerSlot
    if !records[slot].revoked {
      hardware.releaseVectors(
        lease: lease(slot),
        first: UInt32(base % interruptsPerSlot - records[slot].wiredCount), count: UInt32(count))
    }
    var died = 0
    for vector in base..<(base + count) {
      let was = interruptStates[vector].state.exchange(
        DeviceInterruptRecord.revoked, ordering: .acquiringAndReleasing)
      guard was == DeviceInterruptRecord.idle else { continue }
      if interrupts[vector].release() == .destroy { died += 1 }
    }
    gate.lock()
    for _ in 0..<died { childGone(slot) }
    gate.unlock()
  }

  /// Unmask the wired interrupts of the slot object `slot` that were never
  /// unmasked: their handles are being issued. The caller keeps the slot
  /// header alive. Call it only inside a
  /// `withInterrupts` body.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func armWired<H: DeviceInterruptHardware>(
    slot header: UnsafePointer<ObjectHeader>, hardware: inout H
  ) {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)), !records[slot].revoked
    else { return }
    arm(from: slot * interruptsPerSlot, count: records[slot].wiredCount, hardware: &hardware)
  }

  /// Unmask the `count` vectors starting at `first`, which
  /// `allocateVectors` made and whose handles the driver now holds. Call it
  /// only inside a `withInterrupts` body. `koid` is the first object's, as
  /// for `releaseVectors`.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func arm<H: DeviceInterruptHardware>(
    first: UnsafePointer<ObjectHeader>, koid: UInt64, count: Int, hardware: inout H
  ) {
    guard let interrupts, let interruptStates,
      let base = unsafe interrupts.slot(of: UnsafeRawPointer(first)), count > 0,
      base % interruptsPerSlot + count <= interruptsPerSlot,
      !records[base / interruptsPerSlot].revoked,
      interruptStates[base].state.load(ordering: .acquiring) == DeviceInterruptRecord.idle,
      interrupts[base].koid == koid
    else { return }
    arm(from: base, count: count, hardware: &hardware)
  }

  // Caller holds the device lock; the run belongs to a live lease.
  @_semantics("tarwin.context.any")
  private func arm<H: DeviceInterruptHardware>(from base: Int, count: Int, hardware: inout H) {
    guard let interruptStates else { return }
    for at in base..<(base + count) {
      let armed = interruptStates[at].state.compareExchange(
        expected: DeviceInterruptRecord.idle, desired: DeviceInterruptRecord.armed,
        ordering: .acquiringAndReleasing
      ).exchanged
      if armed { hardware.unmask(line(at)) }
    }
  }

  /// `Interrupt.complete` (Tarwin §18.2 rule 1) on the interrupt object
  /// `header`, to which the caller holds a reference: clear the delivery
  /// and unmask the source. Answers what `rearm` decides: 4 the caller is
  /// not the lease's driver, 70 the lease is over or the device gone, 23
  /// nothing was delivered; 3 when the header is not one of the space's
  /// interrupt objects.
  // Invariant: The address is only located in the slab, never followed. A
  // live interrupt object keeps its slot's storage from being reused, so
  // the record read is the one the object was made under. `registry` is
  // the pinned registry, reached only under the device lock.
  @_semantics("tarwin.context.any")
  public func complete<H: DeviceInterruptHardware>(
    _ header: UnsafePointer<ObjectHeader>, rearm: borrowing InterruptRearm, hardware: inout H
  ) -> UInt32 {
    guard let interrupts, let interruptStates,
      let at = unsafe interrupts.slot(of: UnsafeRawPointer(header))
    else { return 3 }
    let slot = at / interruptsPerSlot
    plane.lock()
    defer { plane.unlock() }
    let lease = lease(slot)
    let state = interruptStates[at].state.load(ordering: .acquiring)
    let lost =
      unsafe records[slot].revoked || state == DeviceInterruptRecord.revoked
      || state == DeviceInterruptRecord.vacant
      || registry.pointee.activeSlot(lease, process: lease.process, node: lease.node) == nil
    return rearm.apply(
      owner: lease.process, lost: lost, delivered: state == DeviceInterruptRecord.delivered
    ) {
      // Masked since its delivery, so no handler runs for it: the signal
      // goes before the source can fire again.
      _ = interrupts[at].updateSignals(clear: TarwinSignal.signaled, set: 0)
      interruptStates[at].state.store(DeviceInterruptRecord.armed, ordering: .releasing)
      hardware.unmask(line(at))
    }
  }

  /// The kernel's handler for the device interrupt routed to `route`
  /// (Tarwin §18.2 rule 1): acknowledge and mask it, and, when a driver
  /// holds it armed, raise `signaled` on its object and hand the object to
  /// `notify`, which wakes its waiters and posts to the port a driver bound
  /// with `Object.waitAsync`. True when it was delivered. It stays masked
  /// until `Interrupt.complete`. Takes no lock and does constant work, so
  /// it runs in interrupt context on any CPU; the hardware's teardown waits
  /// for it before a lease's objects are let go.
  // Invariant: `route` is checked against the slab. An armed object's
  // header is initialised and referenced by the space until its lease is
  // revoked, which waits for this handler.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func deliver(
    route: Int, acknowledgeAndMask: () -> Void,
    notify: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    acknowledgeAndMask()
    guard let interrupts, let interruptStates, route >= 0, route < interrupts.count,
      interruptStates[route].state.compareExchange(
        expected: DeviceInterruptRecord.armed, desired: DeviceInterruptRecord.delivered,
        ordering: .acquiringAndReleasing
      ).exchanged
    else { return false }
    _ = interrupts[route].updateSignals(clear: 0, set: TarwinSignal.signaled)
    unsafe notify(UnsafePointer(interrupts.address(route)))
    return true
  }

  // MARK: DMA

  // A slot's domain while it has none: no group, no address space, no
  // mapping storage.
  @_semantics("tarwin.context.any")
  private static func noDomain() -> SlotDomain {
    unsafe SlotDomain(
      group: 0, koid: 0, epoch: 0, aperture: DeviceRange(base: 0, length: 0), page: 0,
      storage: UnsafeMutableBufferPointer(start: nil, count: 0))
  }

  // Caller holds the device lock and keeps the slot header alive.
  // Invariant: The address is only located in the slab, never followed; the
  // domain header of a live slot was initialised when the slot was made.
  @_semantics("tarwin.context.any")
  private func domainBinding(_ header: UnsafePointer<ObjectHeader>) -> SlotDomainBinding? {
    guard let domains, let spaces,
      let slot = unsafe headers.slot(of: UnsafeRawPointer(header)),
      !records[slot].revoked, spaces[slot].koid != 0
    else { return nil }
    return unsafe SlotDomainBinding(
      slot: header, domain: UnsafePointer(domains.address(slot)), lease: lease(slot),
      backing: spaces[slot])
  }

  /// Run `body` under the device lock with the registry and the lookup of a
  /// slot object's domain (`DeviceSlot.iommuDomain`, Tarwin §19.2). The
  /// lookup answers nil for a header that is not one of the space's, for a
  /// revoked slot and for a slot without a domain. The caller keeps the
  /// slot header alive, and `body` must not reenter the space.
  // Invariant: `registry` is the pinned registry, reached only under the
  // device lock.
  @_semantics("tarwin.context.any")
  public func withDomainLookup<R>(
    _ body: (borrowing HardwareRegistry, (UnsafePointer<ObjectHeader>) -> SlotDomainBinding?) -> R
  ) -> R {
    plane.lock()
    defer { plane.unlock() }
    return unsafe body(registry.pointee) { unsafe domainBinding($0) }
  }

  /// Run `body` under the device lock with the registry, for
  /// `DmaBuffer.create` (Tarwin §19.4). Inside, `visitDomain` reaches the
  /// domain a domain object names; `body` may also call `allocateBuffer`
  /// and `destroy` and must not otherwise reenter the space. Holding the
  /// device lock across the mapping orders it against the group's
  /// revocation: a mapping is either made before the domain is sealed, and
  /// retired with it, or refused.
  // Invariant: `registry` is the pinned registry, reached only under the
  // device lock.
  @_semantics("tarwin.context.any")
  public func withDomains<R>(_ body: (borrowing HardwareRegistry) -> R) -> R {
    plane.lock()
    defer { plane.unlock() }
    return unsafe body(registry.pointee)
  }

  /// Inside `withDomains` only: run `body` on the slot object's index (for
  /// `allocateBuffer`), the binding the domain was published under and the
  /// domain itself. nil when the header is not one of the space's domains
  /// or its slot was revoked. The caller holds a reference to the header.
  // Invariant: The address is only located in the slab, never followed; a
  // live domain object keeps its slot's storage from being reused. The
  // caller holds the device lock, by the rule above.
  @_semantics("tarwin.context.any")
  public func visitDomain(
    _ header: UnsafePointer<ObjectHeader>,
    _ body: (Int, SlotDomainBinding, inout SlotDomain) -> CallResult
  ) -> CallResult? {
    guard let domains, let spaces, let slot = unsafe domains.slot(of: UnsafeRawPointer(header)),
      !records[slot].revoked, spaces[slot].koid == domains[slot].koid,
      let binding = unsafe SlotDomainBinding(
        slot: UnsafePointer(headers.address(slot)), domain: header, lease: lease(slot),
        backing: spaces[slot])
    else { return nil }
    return body(slot, binding, &spaces[slot])
  }

  /// Install one DeviceKit-authenticated peer aperture in the live target
  /// domain its consent names (Tarwin §19.4 rule 4). This is the kernel
  /// composition beneath whatever transport delivers the consent; it is not
  /// a driver call. The consent itself supplies the exact target lease, so a
  /// stale group epoch, wrong node or wrong driver process never reaches the
  /// domain or the IOMMU. Authentication and the platform isolation verdict
  /// remain the caller's exact manager/platform evidence, while reservation
  /// acquisition, random IOVA choice and hardware installation are composed
  /// here under the same device lock as source and target revocation.
  ///
  /// `.retry` means the unbiased address choice collided or no random word
  /// was ready; the same consent may be retried. `.refused` means authority,
  /// admission or reservation acquisition failed before a mapping exists.
  /// `.quarantined` means the domain entry owns the acquired reservation
  /// until the mandatory retirement sequence completes.
  // Invariant: `dma` is the machine's DMA hardware for this call and does
  // not reenter the space. `registry` is the pinned registry reached only
  // under the device lock.
  @_semantics("tarwin.context.any")
  public func createPeerMapping<D: DeviceDmaHardware>(
    consent: PeerDmaConsent, dma: inout D,
    validateConsent: (PeerDmaConsent) -> Bool,
    isolatedPath: (PeerDmaConsent) -> Bool
  ) -> MapDma {
    plane.lock()
    defer { plane.unlock() }
    guard let spaces else { return .refused }
    let slot = find(group: consent.target.group)
    guard slot != -1, !records[slot].revoked, spaces[slot].koid != 0,
      lease(slot) == consent.target
    else { return .refused }
    let lease = consent.target
    guard
      let slotState = unsafe registry.pointee.activeSlot(
        lease, process: lease.process, node: lease.node)
    else { return .refused }
    let query = PeerDmaInstallation(consent: consent)
    return withUnsafeMutablePointer(to: &dma) { dma in
      var platform = unsafe KernelPeerDmaPlatform(dma: dma, lease: lease)
      for _ in 0..<16 {
        guard let word = unsafe dma.pointee.randomWord() else { return .retry }
        switch query.issue(
          slot: slotState, backing: &spaces[slot], randomWord: word, platform: &platform,
          validateConsent: validateConsent, isolatedPath: isolatedPath)
        {
        case .retry: continue
        case let outcome: return outcome
        }
      }
      return .retry
    }
  }

  /// Retire every mapping made from one revoked peer consent in its target
  /// domain. DeviceKit's consent identifier is the authority key; the rest
  /// of the consent is used only to find the exact target lease it was
  /// minted for. True means no live target-domain mapping of the consent
  /// remains. When the target lease itself is gone or already revoking,
  /// target teardown owns the same entries, so the consent-specific sweep
  /// is complete from the revoke caller's perspective. False leaves every
  /// unfinished entry quarantined at its exact step for retry.
  // Invariant: As in `createPeerMapping`.
  @_semantics("tarwin.context.any")
  public func retirePeerConsentMappings<D: DeviceDmaHardware>(
    consent: PeerDmaConsent, dma: inout D
  ) -> Bool {
    plane.lock()
    defer { plane.unlock() }
    guard let spaces else { return true }
    let slot = find(group: consent.target.group)
    guard slot != -1, spaces[slot].koid != 0, lease(slot) == consent.target
    else { return true }
    guard !spaces[slot].revoking else { return true }
    let lease = consent.target
    return withUnsafeMutablePointer(to: &dma) { dma in
      spaces[slot].retirePeerConsent(
        consent.id,
        detach: { _, base, bytes in
          unsafe dma.pointee.detach(group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
        },
        invalidate: { _, base, bytes in
          unsafe dma.pointee.invalidateTranslations(
            group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
        },
        drainAtcs: { _, base, bytes in
          unsafe dma.pointee.invalidateDeviceCaches(
            group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
        },
        drainWrites: { _, base, bytes in
          unsafe dma.pointee.drainWrites(
            group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
        },
        releaseReservation: { token in
          unsafe dma.pointee.release(.peerConsent(token))
        },
        retired: { _ in })
    }
  }

  /// A fresh `DmaBuffer` object for a mapping in the domain of slot object
  /// `slot`, charged to `job`, with one reference the caller owns; nil when
  /// the pool is empty. Call it only inside a `visitDomain` body, with
  /// that visit's index. Constant work.
  // Invariant: A buffer taken from the free chain is reached by nothing
  // else; `koids` is the pinned source the initializer was promised.
  @_semantics("tarwin.context.any")
  public func allocateBuffer(slot: Int, job: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard let buffers, let bufferRecords else { return nil }
    gate.lock()
    let buffer = bufferFree.load(ordering: .relaxed)
    guard buffer != -1 else {
      gate.unlock()
      return nil
    }
    bufferFree.store(bufferRecords[buffer].next, ordering: .relaxed)
    gate.unlock()
    guard
      let object = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: job, kind: TarwinKind.dmaBuffer,
        maximumRights: TarwinRights.manage)
    else {
      gate.lock()
      bufferRecords[buffer].next = bufferFree.load(ordering: .relaxed)
      bufferFree.store(buffer, ordering: .relaxed)
      gate.unlock()
      return nil
    }
    buffers.initialize(buffer, to: object)
    gate.lock()
    bufferRecords[buffer].owner = slot
    bufferRecords[buffer].next = -1
    records[slot].rangesAlive += 1
    gate.unlock()
    return unsafe UnsafePointer(buffers.address(buffer))
  }

  // Caller holds the gate.
  @_semantics("tarwin.context.any")
  private func enqueueBuffer(_ buffer: Int, _ bufferRecords: DeviceSlab<DmaBufferRecord>) {
    bufferRecords[buffer].next = -1
    let tail = bufferWorkTail.load(ordering: .relaxed)
    if tail == -1 {
      bufferWorkHead.store(buffer, ordering: .relaxed)
    } else {
      bufferRecords[tail].next = buffer
    }
    bufferWorkTail.store(buffer, ordering: .relaxed)
    bufferWork.wrappingAdd(1, ordering: .relaxed)
    pending.wrappingAdd(1, ordering: .relaxed)
  }

  // One closed DmaBuffer from the work chain: retire its mapping, if the
  // domain still holds it, and then its storage. 1 when it finished, 0 when
  // a step is unfinished and it went back on the chain, -1 when the chain
  // was empty.
  // Invariant: A buffer on the work chain was destroyed and not yet
  // retired, so its header and its owner slot's domain are still in place.
  @_semantics("tarwin.context.any")
  private func settleBuffer<D: DeviceDmaHardware>(dma: UnsafeMutablePointer<D>) -> Int {
    guard let buffers, let bufferRecords, let spaces else { return -1 }
    gate.lock()
    let buffer = bufferWorkHead.load(ordering: .relaxed)
    if buffer != -1 {
      let next = bufferRecords[buffer].next
      bufferWorkHead.store(next, ordering: .relaxed)
      if next == -1 { bufferWorkTail.store(-1, ordering: .relaxed) }
      bufferWork.wrappingSubtract(1, ordering: .relaxed)
      pending.wrappingSubtract(1, ordering: .relaxed)
    }
    let slot = buffer == -1 ? -1 : bufferRecords[buffer].owner
    gate.unlock()
    guard buffer != -1 else { return -1 }
    plane.lock()
    var gone = true
    if spaces[slot].holds(buffer: buffers[buffer].koid) {
      let lease = lease(slot)
      let group = lease.group
      let epoch = lease.epoch
      // A domain being revoked retires the mapping itself; until it has,
      // this refuses and the buffer waits.
      gone = spaces[slot].retireBuffer(
        buffers[buffer],
        detach: { _, base, bytes in
          unsafe dma.pointee.detach(group: group, epoch: epoch, base: base, bytes: bytes)
        },
        invalidate: { _, base, bytes in
          unsafe dma.pointee.invalidateTranslations(
            group: group, epoch: epoch, base: base, bytes: bytes)
        },
        drainAtcs: { _, base, bytes in
          unsafe dma.pointee.invalidateDeviceCaches(
            group: group, epoch: epoch, base: base, bytes: bytes)
        },
        drainWrites: { _, base, bytes in
          unsafe dma.pointee.drainWrites(group: group, epoch: epoch, base: base, bytes: bytes)
        },
        recordUnmap: { base, bytes in
          unsafe dma.pointee.recordDmaUnmap(lease: lease, iova: base, bytes: bytes)
        },
        releasePin: { unsafe dma.pointee.release(.memoryPin($0)) })
    }
    plane.unlock()
    gate.lock()
    if gone {
      bufferRecords[buffer].next = -1
      let tail = bufferRetiredTail.load(ordering: .relaxed)
      if tail == -1 {
        bufferRetiredHead.store(buffer, ordering: .relaxed)
      } else {
        bufferRecords[tail].next = buffer
      }
      bufferRetiredTail.store(buffer, ordering: .relaxed)
      bufferWaiting.wrappingAdd(1, ordering: .relaxed)
      retired.wrappingAdd(1, ordering: .relaxed)
      childGone(slot)
    } else {
      enqueueBuffer(buffer, bufferRecords)
    }
    gate.unlock()
    return gone ? 1 : 0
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

  /// The kernel withdraws the lease of the slot object with this koid while
  /// its driver may still hold the handle: the device issued DMA outside its
  /// domain (Tarwin §19.6, `TARWIN-D0003`). `settle` revokes the lease in the
  /// mandatory order; the handle then names an object that answers
  /// `DeviceLost`. Constant work under any lock.
  @_semantics("tarwin.context.any")
  public func withdraw(koid: UInt64) { lastHandleClosed(koid: koid) }

  /// The registry tore down `group` itself in a hot-plug commit: withdraw
  /// the lease of the slot object standing for it even while its driver
  /// keeps the handle. Constant work under the device lock the hot-plug
  /// commit already holds; `settle` drops the space's object references and
  /// every further use of the handle answers `DeviceLost`.
  // Invariant: The group index entry was published under the same lock
  // ordering as the lease it names.
  @_semantics("tarwin.context.any")
  public func withdrawGroup(_ group: UInt64) {
    gate.lock()
    let slot = find(group: group)
    if slot != -1, records[slot].work & workDestroyed == 0 { enqueue(slot, workClose) }
    gate.unlock()
  }

  // The slot object and exact lease currently indexed for `group`. The
  // caller holds the device lock; this method takes the gate in the
  // documented order. nil means the hot-plug teardown has no object state
  // of this space to retire.
  // Invariant: The record of an indexed live slot is stable while the
  // device lock excludes its revocation.
  @_semantics("tarwin.context.any")
  func hotplugLease(group: UInt64) -> (slot: Int, lease: GroupLease)? {
    gate.lock()
    defer { gate.unlock() }
    let slot = find(group: group)
    guard slot != -1, !records[slot].revoked else { return nil }
    return (slot, lease(slot))
  }

  // Doorbell half of a hot-plug revocation. The caller holds the device
  // lock; false keeps the registry transaction quarantined for retry.
  // Invariant: `hardware` is valid for the synchronous commit.
  @_semantics("tarwin.context.any")
  func revokeHotplugDoorbells<B: DeviceDoorbellHardware>(
    group: UInt64, hardware: UnsafeMutablePointer<B>
  ) -> Bool {
    guard let found = hotplugLease(group: group) else { return true }
    return unsafe revokeDoorbells(
      doorbells, found.slot, doorbellsPerSlot, found.lease, hardware)
  }

  // DMA half of a hot-plug revocation after the platform answers whether
  // requesters are stopped and drained. The caller holds the device lock.
  // Invariant: `dma` is valid for the synchronous commit.
  @_semantics("tarwin.context.any")
  func retireHotplugDma<D: DeviceDmaHardware>(
    group: UInt64, stopped: Bool, dma: UnsafeMutablePointer<D>
  ) -> Bool {
    guard let found = hotplugLease(group: group) else { return stopped }
    return unsafe revokeDomain(spaces, found.slot, found.lease, stopped: stopped, dma: dma)
  }

  /// The last reference to `header` has gone (the kernel's
  /// `CallMachine.destroy`). True when it was one of the space's objects, a
  /// slot, one of a slot's register ranges, a slot's domain or a DMA
  /// buffer.
  /// Constant work under any lock; `settle` revokes and retires it.
  // Invariant: The address is only located in the slab, never followed.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    if let range = unsafe ranges?.slot(of: UnsafeRawPointer(header)) {
      // A range object's last reference went with a driver's handle, after
      // the space dropped its own at revocation.
      let slot = range / Self.rangesPerSlot
      gate.lock()
      childGone(slot)
      gate.unlock()
      return true
    }
    if let line = unsafe interrupts?.slot(of: UnsafeRawPointer(header)) {
      // An interrupt object's last reference went with a driver's handle,
      // after the space dropped its own.
      gate.lock()
      childGone(line / interruptsPerSlot)
      gate.unlock()
      return true
    }
    if let slot = unsafe domains?.slot(of: UnsafeRawPointer(header)) {
      // A domain object's last reference went with a driver's handle,
      // after the space dropped its own at revocation.
      gate.lock()
      childGone(slot)
      gate.unlock()
      return true
    }
    if let buffers, let bufferRecords,
      let buffer = unsafe buffers.slot(of: UnsafeRawPointer(header))
    {
      // The driver closed a DmaBuffer: `settle` retires its mapping.
      gate.lock()
      enqueueBuffer(buffer, bufferRecords)
      gate.unlock()
      return true
    }
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if records[slot].work & workDestroyed == 0 { enqueue(slot, workDead | workDestroyed) }
    gate.unlock()
    return true
  }

  // Caller holds the gate: one range, domain or buffer object of a slot is
  // gone for good.
  @_semantics("tarwin.context.any")
  private func childGone(_ slot: Int) {
    records[slot].rangesAlive -= 1
    if records[slot].rangesAlive == 0, records[slot].parked {
      records[slot].parked = false
      retire(slot)
    }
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
    var none = NoDeviceDma()
    return settle(limit: limit, cpu: cpu, teardown: &teardown, dma: &none)
  }

  /// The same, for a machine with DMA. `dma` retires the mappings of a
  /// closed `DmaBuffer` and, when a group is revoked, of its whole domain:
  /// `teardown.retireDma` then stops the group's requesters and drains what
  /// they had in flight, after which every mapping is detached, invalidated
  /// in the translation unit and in the devices' caches, waited out and
  /// only then unpinned (Tarwin §19.4 rule 3), before the group is reset.
  // Invariant: As above. The pointers to `teardown` and `dma` are used only
  // inside the closures that made them, on this CPU.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<P: GroupTeardown & ~Copyable, D: DeviceDmaHardware>(
    limit: Int, cpu: Int, teardown: inout P, dma: inout D
  ) -> Int {
    settle(limit: limit, cpu: cpu, teardown: &teardown, dma: &dma, signal: { _ in })
  }

  /// The same, for a machine that delivers interrupts to drivers; see the
  /// last overload, which this one calls for a machine without doorbells.
  // Invariant: As above.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<P: GroupTeardown & ~Copyable, D: DeviceDmaHardware>(
    limit: Int, cpu: Int, teardown: inout P, dma: inout D,
    signal: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Int {
    var none = NoDeviceDoorbells()
    return unsafe settle(
      limit: limit, cpu: cpu, teardown: &teardown, dma: &dma, doorbells: &none, signal: signal,
      dispose: { _ in })
  }

  /// The same, for a machine that delivers interrupts to drivers. When a
  /// group is revoked, after `teardown.maskInterrupts` has masked and
  /// drained its sources, each of the lease's `Interrupt` objects gets
  /// `error` raised and is handed to `signal`, which wakes its waiters and
  /// its `Object.waitAsync` observers: the driver learns the device is
  /// lost instead of waiting for an interrupt that cannot come.
  ///
  /// `doorbells` removes the doorbell mappings the lease's driver granted
  /// to its clients (Tarwin §22.3), in the step that removes the driver's
  /// own register mappings and before the group is quiesced and reset. The
  /// space's reference to each client's process is then given back; one
  /// that was the last is handed to `dispose`.
  // Invariant: As above. An interrupt object is handed to `signal` while
  // the space still holds its reference.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle<
    P: GroupTeardown & ~Copyable, D: DeviceDmaHardware, B: DeviceDoorbellHardware
  >(
    limit: Int, cpu: Int, teardown: inout P, dma: inout D, doorbells hardware: inout B,
    signal: (UnsafePointer<ObjectHeader>) -> Void,
    dispose: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Int {
    var done = 0
    var attempts = 0
    // An object whose teardown cannot finish yet goes back on the chain, so
    // one call visits no more objects than were waiting when it began.
    // Closed buffers go first: a slot's revocation finds fewer mappings.
    let waitingBuffers = min(limit, bufferWork.load(ordering: .acquiring))
    while attempts < waitingBuffers {
      attempts += 1
      let outcome = unsafe objects.pointee.reclaimer.domain.withRead(slot: cpu) { () -> Int in
        withUnsafeMutablePointer(to: &dma) { unsafe settleBuffer(dma: $0) }
      }
      guard outcome != -1 else { break }
      done += outcome
    }
    let limit = min(
      limit - attempts,
      pending.load(ordering: .acquiring) - bufferWork.load(ordering: .acquiring))
    attempts = 0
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
        var lines = 0
        var domain = false
        if !records[slot].revoked {
          let lease = lease(slot)
          let bells = doorbells
          let perSlot = doorbellsPerSlot
          let over = withUnsafeMutablePointer(to: &dma) { dma in
            withUnsafeMutablePointer(to: &hardware) { hardware in
              // A group the registry tore down itself (its devices left the
              // machine) has no requester left: only its mappings remain.
              guard unsafe registry.pointee.holds(lease) else {
                let unmapped = unsafe revokeDoorbells(bells, slot, perSlot, lease, hardware)
                return unsafe revokeDomain(spaces, slot, lease, stopped: true, dma: dma)
                  && unmapped
              }
              return withUnsafeMutablePointer(to: &teardown) { teardown in
                var steps = unsafe DomainTeardown(
                  teardown: teardown, dma: dma, doorbell: hardware, spaces: spaces,
                  doorbells: bells, doorbellsPerSlot: perSlot, slot: slot, lease: lease)
                return unsafe registry.pointee.revoke(lease, deviceRoot: true, provider: &steps)
              }
            }
          }
          if over {
            records[slot].revoked = true
            dropped = records[slot].rangeCount
            lines = records[slot].interruptCount
            if let spaces { domain = spaces[slot].koid != 0 }
          }
        }
        let revoked = records[slot].revoked
        plane.unlock()
        // Clients whose doorbell mappings were just removed are let go,
        // whether or not the rest of the teardown finished.
        unsafe releaseDoorbellClients(slot, dispose: dispose)
        // The lease is over: the space's reference to each range object
        // goes, once. One a driver's handle still names lives on, refusing
        // every use, until that handle is closed.
        var died = 0
        if let ranges {
          for range in 0..<dropped
          where ranges[slot * Self.rangesPerSlot + range].release() == .destroy {
            died += 1
          }
        }
        // The same for its interrupt objects, each told the device is lost
        // first. One whose allocation was given back is already gone.
        if let interrupts, let interruptStates {
          for line in (slot * interruptsPerSlot)..<(slot * interruptsPerSlot + lines) {
            let was = interruptStates[line].state.exchange(
              DeviceInterruptRecord.revoked, ordering: .acquiringAndReleasing)
            guard was != DeviceInterruptRecord.revoked, was != DeviceInterruptRecord.vacant
            else { continue }
            _ = interrupts[line].updateSignals(clear: 0, set: TarwinSignal.error)
            unsafe signal(UnsafePointer(interrupts.address(line)))
            if interrupts[line].release() == .destroy { died += 1 }
          }
        }
        // The same for its domain object, whose mappings are all retired.
        if domain, let domains, domains[slot].release() == .destroy { died += 1 }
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
    var freedBuffers = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      if graceHead.load(ordering: .relaxed) != -1 {
        records[graceTail.load(ordering: .relaxed)].next = freeHead.load(ordering: .relaxed)
        freeHead.store(graceHead.load(ordering: .relaxed), ordering: .relaxed)
      }
      graceHead.store(-1, ordering: .relaxed)
      graceTail.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
      freed = graceCount.load(ordering: .relaxed)
      graceCount.store(0, ordering: .relaxed)
      if let bufferRecords, bufferGraceHead.load(ordering: .relaxed) != -1 {
        bufferRecords[bufferGraceTail.load(ordering: .relaxed)].next =
          bufferFree.load(ordering: .relaxed)
        bufferFree.store(bufferGraceHead.load(ordering: .relaxed), ordering: .relaxed)
        bufferGraceHead.store(-1, ordering: .relaxed)
        bufferGraceTail.store(-1, ordering: .relaxed)
        freedBuffers = bufferGraceCount.load(ordering: .relaxed)
        bufferGraceCount.store(0, ordering: .relaxed)
      }
    }
    if graceTicket.load(ordering: .relaxed) == 0,
      retiredHead.load(ordering: .relaxed) != -1
        || bufferRetiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      graceTail.store(retiredTail.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      retiredTail.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
      graceCount.store(waiting.load(ordering: .relaxed), ordering: .relaxed)
      waiting.store(0, ordering: .relaxed)
      bufferGraceHead.store(bufferRetiredHead.load(ordering: .relaxed), ordering: .relaxed)
      bufferGraceTail.store(bufferRetiredTail.load(ordering: .relaxed), ordering: .relaxed)
      bufferRetiredHead.store(-1, ordering: .relaxed)
      bufferRetiredTail.store(-1, ordering: .relaxed)
      bufferGraceCount.store(bufferWaiting.load(ordering: .relaxed), ordering: .relaxed)
      bufferWaiting.store(0, ordering: .relaxed)
    }
    gate.unlock()
    if freed + freedBuffers != 0 {
      retired.wrappingSubtract(freed + freedBuffers, ordering: .relaxed)
    }
    return freed
  }
}
// Caller holds the device lock. Fence every target domain's peer mappings
// whose source aperture belonged to the group and epoch being revoked
// (Tarwin §19.4 rule 4). The target devices are still running: this is the
// ordinary synchronous unmap sequence in each target domain, not a target
// teardown. Every target is attempted on every call, so one uncertain
// target cannot hide behind another; the source epoch is not over, and its
// aperture cannot be reused, while any target mapping of it remains.
// Invariant: `dma` points at the caller's hardware for this call.
@_semantics("tarwin.context.any")
private func retirePeerSourceMappings<D: DeviceDmaHardware>(
  _ spaces: DeviceSlab<SlotDomain>?, excluding sourceSlot: Int, sourceGroup: UInt64,
  sourceEpoch: UInt64, dma: UnsafeMutablePointer<D>
) -> Bool {
  guard let spaces else { return true }
  var complete = true
  for target in 0..<spaces.count {
    // A target already inside its own revocation is retiring every mapping,
    // this one included, through `revokeAll`; asking its sealed domain for
    // the narrower sweep would otherwise report a spurious unfinished peer.
    guard target != sourceSlot, spaces[target].koid != 0, !spaces[target].revoking
    else { continue }
    let group = spaces[target].group
    let epoch = spaces[target].epoch
    let retired = spaces[target].retirePeerSource(
      sourceGroup: sourceGroup, sourceEpoch: sourceEpoch,
      detach: { _, base, bytes in
        unsafe dma.pointee.detach(group: group, epoch: epoch, base: base, bytes: bytes)
      },
      invalidate: { _, base, bytes in
        unsafe dma.pointee.invalidateTranslations(
          group: group, epoch: epoch, base: base, bytes: bytes)
      },
      drainAtcs: { _, base, bytes in
        unsafe dma.pointee.invalidateDeviceCaches(
          group: group, epoch: epoch, base: base, bytes: bytes)
      },
      drainWrites: { _, base, bytes in
        unsafe dma.pointee.drainWrites(
          group: group, epoch: epoch, base: base, bytes: bytes)
      },
      releaseReservation: { consent in
        unsafe dma.pointee.release(.peerConsent(consent))
      },
      retired: { _ in })
    complete = retired && complete
  }
  return complete
}

// Caller holds the device lock. Retire every mapping of a slot's domain
// (Tarwin §19.4 rule 3, at teardown): seal it against new mappings, then,
// once the group's requesters are stopped and drained, detach each
// mapping, complete the unit's and the devices' invalidations, wait out
// writes in flight and only then give its pin back. The same step fences
// peer users of the slot's apertures everywhere else before the group may
// be reset or its device memory reassigned. False while a step is
// unfinished; what remains stays quarantined and is tried again.
// Invariant: `dma` points at the caller's hardware for this call.
@_semantics("tarwin.context.any")
private func revokeDomain<D: DeviceDmaHardware>(
  _ spaces: DeviceSlab<SlotDomain>?, _ slot: Int, _ lease: GroupLease, stopped: Bool,
  dma: UnsafeMutablePointer<D>
) -> Bool {
  let peers = retirePeerSourceMappings(
    spaces, excluding: slot, sourceGroup: lease.group, sourceEpoch: lease.epoch, dma: dma)
  guard let spaces, spaces[slot].koid != 0 else { return stopped && peers }
  let group = lease.group
  let epoch = lease.epoch
  let own = spaces[slot].revokeAll(
    group: group, epoch: epoch, requestersStoppedAndDrained: stopped,
    detach: { _, base, bytes in
      guard unsafe dma.pointee.detach(group: group, epoch: epoch, base: base, bytes: bytes)
      else { return false }
      unsafe dma.pointee.recordDmaUnmap(lease: lease, iova: base, bytes: bytes)
      return true
    },
    invalidate: { _, base, bytes in
      unsafe dma.pointee.invalidateTranslations(
        group: group, epoch: epoch, base: base, bytes: bytes)
    },
    drainAtcs: { _, base, bytes in
      unsafe dma.pointee.invalidateDeviceCaches(
        group: group, epoch: epoch, base: base, bytes: bytes)
    },
    drainWrites: { _, base, bytes in
      unsafe dma.pointee.drainWrites(group: group, epoch: epoch, base: base, bytes: bytes)
    },
    releaseReservation: { unsafe dma.pointee.release($0) },
    retired: { _, _ in })
  return own && peers
}


// Remove the doorbell mappings a slot's driver granted. The caller holds
// the device lock. A removed mapping keeps its client reference, which
// `releaseDoorbellClients` gives back outside the lock. False while a
// mapping could not be removed; it is tried again.
// Invariant: `hardware` points at the caller's hardware for this call; a
// record index is inside the slot's run of the doorbell slab, and a
// recorded client is alive by the record's reference.
@_semantics("tarwin.context.any")
private func revokeDoorbells<B: DeviceDoorbellHardware>(
  _ doorbells: DeviceSlab<DeviceDoorbellRecord>?, _ slot: Int, _ perSlot: Int,
  _ lease: GroupLease, _ hardware: UnsafeMutablePointer<B>
) -> Bool {
  guard let doorbells else { return true }
  var done = true
  for bell in (slot * perSlot)..<((slot + 1) * perSlot) {
    guard doorbells[bell].mapped, let client = unsafe doorbells[bell].client
    else { continue }
    if unsafe hardware.pointee.unmap(
      lease: lease, client: client, physical: doorbells[bell].physical,
      bytes: doorbells[bell].bytes)
    {
      doorbells[bell].mapped = false
    } else {
      done = false
    }
  }
  return done
}

/// The registry's teardown steps for a group whose slot carries a domain:
/// the composition's, with the domain's mappings retired between stopping
/// the group's requesters and resetting it.
// Invariant: Both pointers are the `settle` caller's values, used on its
// CPU inside the closures that made them.
@unsafe
private struct DomainTeardown<
  P: GroupTeardown & ~Copyable, D: DeviceDmaHardware, B: DeviceDoorbellHardware
>: GroupTeardown {
  let teardown: UnsafeMutablePointer<P>
  let dma: UnsafeMutablePointer<D>
  let doorbell: UnsafeMutablePointer<B>
  let spaces: DeviceSlab<SlotDomain>?
  let doorbells: DeviceSlab<DeviceDoorbellRecord>?
  let doorbellsPerSlot: Int
  let slot: Int
  let lease: GroupLease

  @_semantics("tarwin.context.any")
  mutating func maskInterrupts(group: UInt64) -> Bool {
    unsafe teardown.pointee.maskInterrupts(group: group)
  }
  @_semantics("tarwin.context.any")
  mutating func revokeMaps(group: UInt64) -> Bool {
    // Both run every time, so one that cannot finish does not hold up the
    // other; each is idempotent.
    let clients = unsafe revokeDoorbells(doorbells, slot, doorbellsPerSlot, lease, doorbell)
    return unsafe teardown.pointee.revokeMaps(group: group) && clients
  }
  @_semantics("tarwin.context.any")
  mutating func retireDma(group: UInt64) -> Bool {
    // Seal the domain before asking whether the requesters are quiet, so
    // no mapping is made behind the answer.
    unsafe revokeDomain(
      spaces, slot, lease, stopped: teardown.pointee.retireDma(group: group), dma: dma)
  }
  @_semantics("tarwin.context.any")
  mutating func reset(group: UInt64) -> Bool {
    unsafe teardown.pointee.reset(group: group)
  }
}

/// The registry's teardown steps for a hot-plug commit: restart-aware
/// platform teardown plus the exact slot object's doorbell and DMA state.
/// The group index makes each lookup constant-work; no commit scans the
/// slot pool. Every method runs under the device lock, and object lookup
/// takes the space's gate only in the documented outer-to-inner order.
// Invariant: All pointers are valid only for the synchronous commit that
// made this value, on that caller's CPU.
@unsafe
public struct KernelHotplugTeardown<
  P: GroupTeardown & ~Copyable, D: DeviceDmaHardware, B: DeviceDoorbellHardware
>: GroupTeardown, ~Copyable {
  private let space: UnsafePointer<KernelDeviceSpace>
  public var inner: P
  private let dma: UnsafeMutablePointer<D>
  private let doorbells: UnsafeMutablePointer<B>

  /// `space`, `dma` and `doorbells` are pinned or caller storage valid for
  /// the synchronous commit.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    space: UnsafePointer<KernelDeviceSpace>, inner: consuming P,
    dma: UnsafeMutablePointer<D>, doorbells: UnsafeMutablePointer<B>
  ) {
    unsafe self.space = space
    self.inner = consume inner
    unsafe self.dma = dma
    unsafe self.doorbells = doorbells
  }

  @_semantics("tarwin.context.any")
  public mutating func maskInterrupts(group: UInt64) -> Bool {
    inner.maskInterrupts(group: group)
  }

  @_semantics("tarwin.context.any")
  public mutating func revokeMaps(group: UInt64) -> Bool {
    // Both halves are idempotent and both run on every attempt, so one
    // unfinished platform cannot leave client doorbells mapped behind it.
    let clients = unsafe space.pointee.revokeHotplugDoorbells(group: group, hardware: doorbells)
    return inner.revokeMaps(group: group) && clients
  }

  @_semantics("tarwin.context.any")
  public mutating func retireDma(group: UInt64) -> Bool {
    let stopped = inner.retireDma(group: group)
    return unsafe space.pointee.retireHotplugDma(group: group, stopped: stopped, dma: dma)
  }

  @_semantics("tarwin.context.any")
  public mutating func reset(group: UInt64) -> Bool {
    inner.reset(group: group)
  }
}
