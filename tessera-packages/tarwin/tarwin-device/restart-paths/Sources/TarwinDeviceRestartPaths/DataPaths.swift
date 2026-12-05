import Synchronization
import TarwinDevice
import TarwinSync

/// What a data path carries, which decides the budget of its device's
/// restart (Tarwin §19.6 step 6).
public enum DeviceDataPathKind: UInt8, Equatable, Sendable {
  /// A block device's queue (`PortBlockQueue`).
  case block = 1
  /// A network interface: its registration, its transmit queue and one
  /// receive queue per hardware queue.
  case network = 2
  /// The display stream service of the device.
  case display = 3
  /// The audio stream service of the device.
  case audio = 4
  /// The input stream service of the device.
  case input = 5

  var restartBudget: DeviceRestartBudget {
    switch self {
    case .block: .storage
    case .network: .network
    case .display: .display
    case .audio: .audio
    case .input: .input
    }
  }
}

/// Where a path stands in a restart of its device.
public enum DeviceDataPathPhase: UInt8, Equatable, Sendable {
  /// Requests reach the driver.
  case running = 0
  /// The driver's instance failed: the path publishes nothing and holds
  /// every request until the replacement can take them.
  case kept = 1
  /// The device left the machine or was given up: every request has its
  /// final status and the path takes no more.
  case ended = 2
}

/// A path's name in the table: its record and the use of that record, so a
/// name kept after `detach` names nothing.
public struct DeviceDataPath: Equatable, Sendable {
  let slot: Int
  let generation: UInt64
}

/// One record of the path table.
public struct DeviceDataPathRecord {
  // All under the table's lock. A free record has group 0.
  var group: UInt64 = 0
  var name: UInt64 = 0
  var generation: UInt64 = 0
  var receiveQueues: UInt32 = 0
  var kind = DeviceDataPathKind.block
  var phase = DeviceDataPathPhase.running
  // The chain of its index bucket, or the free chain.
  var next = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

// Storage the table was handed at initialization, pinned by the caller for
// the life of the table and reached only through it (Tarwin section 8.1
// rule 1: the unsafe pointer enters here once). The table indexes it only
// with a slot of its own links or an index it compared with `count`.
@safe
struct PathSlab<Element>: @unchecked Sendable {
  private let base: UnsafeMutablePointer<Element>
  let count: Int

  // Invariant: The caller's promise, taken once: `storage` outlives every
  // copy of this value and is reached only through it.
  @_semantics("tarwin.context.any")
  init?(_ storage: UnsafeMutableBufferPointer<Element>) {
    guard let base = storage.baseAddress, !storage.isEmpty else { return nil }
    unsafe self.base = base
    self.count = storage.count
  }

  subscript(index: Int) -> Element {
    // Invariant: `index` is a slot of this slab (asserted), alive by the
    // initializer's contract.
    @_semantics("tarwin.context.any")
    @inline(__always)
    unsafeAddress {
      assert(UInt(bitPattern: index) < UInt(bitPattern: count))
      return unsafe UnsafePointer(base + index)
    }
    // Invariant: As for the read accessor.
    @_semantics("tarwin.context.any")
    @inline(__always)
    nonmutating unsafeMutableAddress {
      assert(UInt(bitPattern: index) < UInt(bitPattern: count))
      return unsafe base + index
    }
  }

  // Invariant: `index` is a slot of this slab, asserted here; the slot is
  // uninitialized or trivially destructible.
  @_semantics("tarwin.context.any")
  func initialize(_ index: Int, to value: Element) {
    assert(UInt(bitPattern: index) < UInt(bitPattern: count))
    unsafe (base + index).initialize(to: value)
  }
}

/// The kernel data paths behind device groups (Tarwin §19.6): which block
/// queues, network interfaces and display/audio/input stream services are
/// served by the driver of which IOMMU group. The block layer, network
/// stack and stream services attach a path when a driver registers the
/// object they serve and detach it when the object is destroyed;
/// `DeviceDataPathHardware` then carries a restart of the group to exactly
/// those paths.
///
/// The paths of a group are found through a chained index of the group, so
/// a restart visits the paths of its own device and what it costs does not
/// grow with the number of devices or paths in the machine.
///
/// Lock order: the device lock, the restart table's lock, this table's lock,
/// then whatever serializes one queue (`DeviceDataPathMachine`).
@safe
public struct DeviceDataPaths: ~Copyable, @unchecked Sendable {
  let records: PathSlab<DeviceDataPathRecord>
  private let groups: PathSlab<Int>
  let lock = KernelSpinLock()
  // Under the lock.
  private let freeHead = Atomic<Int>(-1)
  private let uses = Atomic<UInt64>(0)
  // Read without the lock.
  private let attached = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the table and
  /// reached only through it: `records` holds one element per path that can
  /// be attached at once, and `groupIndex` has a power-of-two count.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    records storage: UnsafeMutableBufferPointer<DeviceDataPathRecord>,
    groupIndex: UnsafeMutableBufferPointer<Int>
  ) {
    guard let records = unsafe PathSlab(storage), let groups = unsafe PathSlab(groupIndex),
      groups.count & (groups.count - 1) == 0
    else { return nil }
    self.records = records
    self.groups = groups
    for slot in 0..<records.count {
      var record = DeviceDataPathRecord()
      record.next = slot + 1 < records.count ? slot + 1 : -1
      records.initialize(slot, to: record)
    }
    for bucket in 0..<groups.count { groups.initialize(bucket, to: -1) }
    freeHead.store(0, ordering: .relaxed)
  }

  /// Paths attached now.
  public var count: Int {
    @_semantics("tarwin.context.any") get { attached.load(ordering: .acquiring) }
  }

  @_semantics("tarwin.context.any")
  private func bucket(_ group: UInt64) -> Int {
    Int(truncatingIfNeeded: (group &* 0x9e37_79b9_7f4a_7c15) >> 32) & (groups.count - 1)
  }

  // The first path of `group` at or after `slot` in its bucket's chain, or
  // -1. Caller holds the lock.
  @_semantics("tarwin.context.any")
  func path(of group: UInt64, from slot: Int) -> Int {
    var at = slot
    while at != -1, records[at].group != group { at = records[at].next }
    return at
  }

  // The first path of `group`, or -1. Caller holds the lock.
  @_semantics("tarwin.context.any")
  func first(of group: UInt64) -> Int { path(of: group, from: groups[bucket(group)]) }

  // The path of `group` after `slot`, or -1. Caller holds the lock.
  @_semantics("tarwin.context.any")
  func next(of group: UInt64, after slot: Int) -> Int {
    path(of: group, from: records[slot].next)
  }

  @_semantics("tarwin.context.any")
  private func attach(
    group: UInt64, kind: DeviceDataPathKind, name: UInt64, receiveQueues: UInt32
  ) -> DeviceDataPath? {
    guard group != 0 else { return nil }
    lock.lock()
    defer { lock.unlock() }
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else { return nil }
    freeHead.store(records[slot].next, ordering: .relaxed)
    let generation = uses.wrappingAdd(1, ordering: .relaxed).newValue
    let b = bucket(group)
    records[slot].group = group
    records[slot].name = name
    records[slot].generation = generation
    records[slot].receiveQueues = receiveQueues
    records[slot].kind = kind
    // A path attached while its group's driver is being replaced has no
    // request the failed instance saw: it runs from the start.
    records[slot].phase = .running
    records[slot].next = groups[b]
    groups[b] = slot
    attached.wrappingAdd(1, ordering: .releasing)
    return DeviceDataPath(slot: slot, generation: generation)
  }

  /// The block queue the owner calls `name` is served by the driver of
  /// `group`. Nil when the table is full or `group` is zero.
  @_semantics("tarwin.context.any")
  public func attachBlock(group: UInt64, name: UInt64) -> DeviceDataPath? {
    attach(group: group, kind: .block, name: name, receiveQueues: 0)
  }

  /// The network interface the owner calls `name`, with `receiveQueues`
  /// receive queues, is served by the driver of `group`. Nil when the table
  /// is full or `group` is zero.
  @_semantics("tarwin.context.any")
  public func attachNetwork(
    group: UInt64, name: UInt64, receiveQueues: UInt32
  ) -> DeviceDataPath? {
    attach(group: group, kind: .network, name: name, receiveQueues: receiveQueues)
  }

  /// The display, audio or input stream service the owner calls `name` is
  /// served by the driver of `group`. Nil when `kind` is not a stream kind,
  /// the table is full or `group` is zero.
  @_semantics("tarwin.context.any")
  public func attachStream(
    group: UInt64, name: UInt64, kind: DeviceDataPathKind
  ) -> DeviceDataPath? {
    switch kind {
    case .display, .audio, .input: break
    case .block, .network: return nil
    }
    return attach(group: group, kind: kind, name: name, receiveQueues: 0)
  }

  /// The owner destroyed the queue, interface or stream service: no
  /// restart reaches it again. False when `path` names no attached path.
  @_semantics("tarwin.context.any")
  public func detach(_ path: DeviceDataPath) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard UInt(bitPattern: path.slot) < UInt(bitPattern: records.count),
      records[path.slot].group != 0, records[path.slot].generation == path.generation
    else { return false }
    let b = bucket(records[path.slot].group)
    var at = groups[b]
    if at == path.slot {
      groups[b] = records[path.slot].next
    } else {
      while at != -1 {
        let next = records[at].next
        if next == path.slot {
          records[at].next = records[path.slot].next
          break
        }
        at = next
      }
    }
    records[path.slot].group = 0
    records[path.slot].name = 0
    records[path.slot].next = freeHead.load(ordering: .relaxed)
    freeHead.store(path.slot, ordering: .relaxed)
    attached.wrappingSubtract(1, ordering: .releasing)
    return true
  }

  /// Where `path` stands, or nil when it names no attached path.
  @_semantics("tarwin.context.any")
  public func phase(of path: DeviceDataPath) -> DeviceDataPathPhase? {
    lock.lock()
    defer { lock.unlock() }
    guard UInt(bitPattern: path.slot) < UInt(bitPattern: records.count),
      records[path.slot].group != 0, records[path.slot].generation == path.generation
    else { return nil }
    return records[path.slot].phase
  }

  /// The budget a restart of `group` is held to (Tarwin §19.6 step 6):
  /// the shortest budget of every kind of path behind it. Nil when the
  /// group has no path here, and the composition chooses by the device's
  /// family.
  @_semantics("tarwin.context.any")
  public func budget(of group: UInt64) -> DeviceRestartBudget? {
    lock.lock()
    defer { lock.unlock() }
    var budget: DeviceRestartBudget? = nil
    var at = first(of: group)
    while at != -1 {
      let candidate = records[at].kind.restartBudget
      if budget.map({ candidate.milliseconds < $0.milliseconds }) ?? true {
        budget = candidate
      }
      at = next(of: group, after: at)
    }
    return budget
  }
}
