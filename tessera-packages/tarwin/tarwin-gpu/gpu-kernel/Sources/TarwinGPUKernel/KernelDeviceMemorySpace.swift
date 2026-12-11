import Synchronization
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import TarwinSync

/// One CPU mapping of device-local memory in a client (Tarwin §22.1 rule 1):
/// which bytes of which memory aperture, under which lease of its device, in
/// which process.
public struct KernelDeviceMemoryMapping: Equatable, Sendable {
  /// The koid of the `MmioRange` object of the aperture.
  public let range: UInt64
  /// The lease of the device slot the memory was described under.
  public let group: UInt64, epoch: UInt64
  /// The koid of the client's `Process` object.
  public let process: UInt64
  /// The memory's physical address and size.
  public let physical: UInt64, bytes: UInt64
  /// Whether the client may store to it; it always may load.
  public let writable: Bool
  /// The space's name of this mapping, unlike that of any other mapping
  /// that exists.
  public let name: UInt64
  /// Where the address space put it; zero until it is mapped.
  public let address: UInt64
}

/// What the address space answered to a device-local memory mapping.
public enum DeviceMemoryMapOutcome: Equatable, Sendable {
  /// Mapped at this address of the client.
  case mapped(UInt64)
  case outOfMemory
  /// The platform cannot map device memory never-executable.
  case unsupported
  /// The client is exiting and takes no new mapping.
  case clientExiting
}

/// What the footprint's owner answered to a charge.
public enum DeviceMemoryCharge: Equatable, Sendable {
  case charged
  /// The client's footprint limit or its job's refuses the bytes.
  case overLimit
  /// The client is exiting and takes no new memory.
  case clientExiting
}

/// What device-local memory needs from the kernel besides the device
/// machine: the client's footprint and the client's address space.
public protocol DeviceMemoryCallMachine: DeviceCallMachine {
  /// Add `bytes` of GPU memory to the footprint of `client` (Tarwin §22.1
  /// rule 2, §13.13), or refuse and change nothing. In a lifecycle
  /// composition this is the GPU external term, not a raw write of the whole
  /// process footprint; `KernelGpuFootprints` and its `GpuFootprintPublisher`
  /// keep that composition atomic. Runs under the device lock; it does not
  /// sleep and does not reenter the memory space.
  @_semantics("tarwin.context.any")
  func chargeDeviceMemory(client: UnsafePointer<ObjectHeader>, bytes: UInt64) -> DeviceMemoryCharge
  /// Take back what one `chargeDeviceMemory` of `client` added. The process
  /// may have exited since; its object is still referenced. It does not
  /// sleep and does not reenter the memory space.
  @_semantics("tarwin.context.any")
  func releaseDeviceMemory(client: UnsafePointer<ObjectHeader>, bytes: UInt64)
  /// Map the memory into `client`, at an address the kernel chooses and
  /// answers: write-combining, never executable, read-only unless
  /// `mapping.writable`, never inherited or remapped. Either all of it is
  /// mapped or nothing is. Runs under the device lock; it does not sleep
  /// and does not reenter the memory space.
  @_semantics("tarwin.context.any")
  func mapDeviceMemory(_ mapping: KernelDeviceMemoryMapping, client: UnsafePointer<ObjectHeader>)
    -> DeviceMemoryMapOutcome
  /// Remove a mapping `mapDeviceMemory` made and synchronize every CPU that
  /// could still reach the memory through it. False when that is not
  /// finished; the space keeps the mapping and its caller asks again. It
  /// does not sleep and does not reenter the memory space.
  @_semantics("tarwin.context.any")
  func unmapDeviceMemory(_ mapping: KernelDeviceMemoryMapping, client: UnsafePointer<ObjectHeader>)
    -> Bool
}

/// The space's record of one described memory or of one mapping of it.
@safe
public struct DeviceMemorySpaceRecord {
  // All under the gate.
  // 0 free. A memory: 1 being charged, 2 described, 3 being released,
  // 4 losing its client. A mapping: 5 being mapped, 6 mapped, 7 being
  // unmapped.
  fileprivate var state: UInt8 = 0
  fileprivate var writable = false
  // Counts the uses of this record, so a name of an earlier use is stale.
  fileprivate var generation: UInt32 = 1
  fileprivate var range: UInt = 0
  fileprivate var rangeKoid: UInt64 = 0
  // The charged process of a memory, nil once that process went; the
  // process a mapping is in.
  fileprivate var client: UnsafePointer<ObjectHeader>? = nil
  fileprivate var group: UInt64 = 0, epoch: UInt64 = 0
  fileprivate var physical: UInt64 = 0, bytes: UInt64 = 0
  // A memory: its mappings, and its place in the tree ordered by address.
  fileprivate var mappings: UInt32 = 0
  fileprivate var left = -1, right = -1, parent = -1, height = 0
  // A mapping: its memory and where the client has it.
  fileprivate var memory = -1
  fileprivate var address: UInt64 = 0
  // The withdrawal pass that last failed to unmap it.
  fileprivate var pass: UInt64 = 0
  // Chains of the group and client indexes, then the free list.
  fileprivate var next: (Int, Int) = (-1, -1)
  fileprivate var previous: (Int, Int) = (-1, -1)
  fileprivate var nextFree = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The kernel's record of device-local memory (Tarwin §22.1): what a GPU or
/// accelerator driver described over its device's memory aperture, which
/// process each is charged to, and every mapping of it in a client.
///
/// A driver describes a span of a frame-buffer-like aperture of its slot as
/// one memory, charged to the client it is for; spans never overlap, so a
/// byte of device memory is in one footprint at most. The driver then maps a
/// described memory into clients (§19.3: the one sharing of device memory
/// besides doorbells). A mapping is recorded before it exists, so the
/// teardown of the driver's slot (`revoke(group:)`, from the composition's
/// `GroupTeardown.revokeMaps`) removes every mapping and every charge of the
/// group, and the end of a client's address space (`withdraw(client:)`)
/// removes that client's mappings and charges.
///
/// Nothing is allocated. Records are found by name (index and generation),
/// through hashed chains by group and by client, and described memory
/// through a balanced tree by physical address. Describing, mapping,
/// unmapping and releasing cost the same however much memory is described
/// (the tree: its logarithm); a revocation and a withdrawal take one step
/// per record of their group or client.
///
/// Locks, outermost first: a process's handle-table lock, the device space's
/// lock, the gate here. The gate is never held across a machine call. Memory
/// is described and mapped under the device lock, which a group's teardown
/// also holds, so a revocation meets every record of its group either
/// settled or not made.
@safe
public struct KernelDeviceMemorySpace: ~Copyable, @unchecked Sendable {
  /// The rights a range handle needs: the driver may map the range and
  /// manages it.
  public static var rangeRights: UInt64 {
    @_semantics("tarwin.context.any") get { TarwinRights.map | TarwinRights.manage }
  }

  public let devices: UnsafePointer<KernelDeviceSpace>
  private let records: UnsafeMutablePointer<DeviceMemorySpaceRecord>
  private let capacity: Int
  private let index: UnsafeMutablePointer<Int>
  private let mask: Int
  private let gate = KernelSpinLock()
  // Under the gate.
  private let freeHead = Atomic<Int>(-1)
  private let root = Atomic<Int>(-1)
  private let passes = Atomic<UInt64>(0)
  // Read without the gate.
  private let memories = Atomic<Int>(0)
  private let maps = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it: `records` holds one record per described
  /// memory and per mapping that can exist at once, fewer than 2^32, and
  /// `index` four times a power-of-two count.
  // Invariant: The caller's promise above, taken once. Every index used
  // below is inside the counts checked here.
  @_semantics("tarwin.context.any")
  public init?(
    devices: UnsafePointer<KernelDeviceSpace>,
    records storage: UnsafeMutableBufferPointer<DeviceMemorySpaceRecord>,
    index: UnsafeMutableBufferPointer<Int>
  ) {
    let buckets = index.count / 4
    guard let records = storage.baseAddress, let heads = index.baseAddress, buckets != 0,
      index.count == buckets * 4, buckets & (buckets - 1) == 0, storage.count < 1 << 32
    else { return nil }
    unsafe self.devices = devices
    unsafe self.records = records
    capacity = storage.count
    unsafe self.index = heads
    mask = buckets - 1
    unsafe storage.initialize(repeating: DeviceMemorySpaceRecord())
    unsafe index.initialize(repeating: -1)
    var at = storage.count
    var head = -1
    while at != 0 {
      at -= 1
      unsafe records[at].nextFree = head
      head = at
    }
    freeHead.store(head, ordering: .relaxed)
  }

  /// Memory that is described and not yet released.
  public var memoryCount: Int {
    @_semantics("tarwin.context.any") get { memories.load(ordering: .acquiring) }
  }
  /// Mappings that exist: made and not yet unmapped.
  public var mappingCount: Int {
    @_semantics("tarwin.context.any") get { maps.load(ordering: .acquiring) }
  }

  // MARK: Chains. Caller holds the gate.
  // Chain 0 and 1 hold mappings by group and by client; 2 and 3 hold
  // described memory by group and by client.

  @_semantics("tarwin.context.any")
  private func bucket(_ chain: Int, _ key: UInt64) -> Int {
    let mixed = key &* 0x9e37_79b9_7f4a_7c15
    return chain * (mask + 1) + (Int(truncatingIfNeeded: mixed >> 32) & mask)
  }

  // Invariant: `at` is a record index.
  @_semantics("tarwin.context.any")
  private func nextIn(_ chain: Int, _ at: Int) -> Int {
    let links = unsafe records[at].next
    return chain & 1 == 0 ? links.0 : links.1
  }

  // Invariant: `at` is a record index and `head` a bucket of `chain`.
  @_semantics("tarwin.context.any")
  private func link(_ chain: Int, _ at: Int, head: Int) {
    let first = unsafe index[head]
    if chain & 1 == 0 {
      unsafe records[at].next.0 = first
      unsafe records[at].previous.0 = -1
      if first != -1 { unsafe records[first].previous.0 = at }
    } else {
      unsafe records[at].next.1 = first
      unsafe records[at].previous.1 = -1
      if first != -1 { unsafe records[first].previous.1 = at }
    }
    unsafe index[head] = at
  }

  // Invariant: As for `link`; the record is on that bucket's chain.
  @_semantics("tarwin.context.any")
  private func unlink(_ chain: Int, _ at: Int, head: Int) {
    if chain & 1 == 0 {
      let next = unsafe records[at].next.0
      let previous = unsafe records[at].previous.0
      if previous == -1 { unsafe index[head] = next } else { unsafe records[previous].next.0 = next }
      if next != -1 { unsafe records[next].previous.0 = previous }
      unsafe records[at].next.0 = -1
      unsafe records[at].previous.0 = -1
    } else {
      let next = unsafe records[at].next.1
      let previous = unsafe records[at].previous.1
      if previous == -1 { unsafe index[head] = next } else { unsafe records[previous].next.1 = next }
      if next != -1 { unsafe records[next].previous.1 = previous }
      unsafe records[at].next.1 = -1
      unsafe records[at].previous.1 = -1
    }
  }

  // Invariant: `at` is a record index.
  @_semantics("tarwin.context.any")
  private func name(_ at: Int) -> UInt64 {
    unsafe UInt64(records[at].generation) << 32 | UInt64(at)
  }

  /// The record `name` names when it is in one of the states `from...to`
  /// and belongs to `range`.
  // Invariant: The index is checked against the pool before it is used.
  @_semantics("tarwin.context.any")
  private func find(_ name: UInt64, range: UInt, from: UInt8, to: UInt8) -> Int? {
    let at = Int(truncatingIfNeeded: name & 0xffff_ffff)
    guard at < capacity, unsafe UInt64(records[at].generation) == name >> 32,
      unsafe records[at].state >= from, unsafe records[at].state <= to,
      unsafe records[at].range == range
    else { return nil }
    return at
  }

  /// Return a record that is on no chain and in no tree to the pool.
  // Invariant: `at` is such a record.
  @_semantics("tarwin.context.any")
  private func free(_ at: Int) {
    let generation = unsafe records[at].generation
    unsafe records[at] = DeviceMemorySpaceRecord()
    unsafe records[at].generation = generation == .max ? 1 : generation + 1
    unsafe records[at].nextFree = freeHead.load(ordering: .relaxed)
    freeHead.store(at, ordering: .relaxed)
  }

  // Invariant: The pool is not empty when the caller says so.
  @_semantics("tarwin.context.any")
  private func take() -> Int? {
    let at = freeHead.load(ordering: .relaxed)
    guard at != -1 else { return nil }
    freeHead.store(unsafe records[at].nextFree, ordering: .relaxed)
    unsafe records[at].nextFree = -1
    return at
  }

  // MARK: The tree of described memory, by physical address. Caller holds
  // the gate. Every index is a described record or -1.

  // Invariant: `at` is -1 or a tree node; the caller holds the gate.
  @_semantics("tarwin.context.any")
  private func heightOf(_ at: Int) -> Int { at == -1 ? 0 : unsafe records[at].height }

  // Invariant: `at` is a tree node.
  @_semantics("tarwin.context.any")
  private func updateHeight(_ at: Int) {
    let left = unsafe heightOf(records[at].left)
    let right = unsafe heightOf(records[at].right)
    unsafe records[at].height = 1 + (left > right ? left : right)
  }

  // Invariant: `old` is a child of `parent`, or the root when it is -1.
  @_semantics("tarwin.context.any")
  private func replaceChild(of parent: Int, old: Int, new: Int) {
    if parent == -1 {
      root.store(new, ordering: .relaxed)
    } else if unsafe records[parent].left == old {
      unsafe records[parent].left = new
    } else {
      unsafe records[parent].right = new
    }
  }

  // Invariant: `at` is a tree node with a child on the side that rises.
  @_semantics("tarwin.context.any")
  private func rotate(_ at: Int, left: Bool) -> Int {
    let pivot = unsafe left ? records[at].right : records[at].left
    let moved = unsafe left ? records[pivot].left : records[pivot].right
    let parent = unsafe records[at].parent
    if left {
      unsafe records[pivot].left = at
      unsafe records[at].right = moved
    } else {
      unsafe records[pivot].right = at
      unsafe records[at].left = moved
    }
    unsafe records[pivot].parent = parent
    unsafe records[at].parent = pivot
    if moved != -1 { unsafe records[moved].parent = at }
    replaceChild(of: parent, old: at, new: pivot)
    updateHeight(at)
    updateHeight(pivot)
    return pivot
  }

  // Invariant: `start` is a tree node or -1.
  @_semantics("tarwin.context.any")
  private func rebalanceUpward(from start: Int) {
    var at = start
    while at != -1 {
      updateHeight(at)
      let balance = unsafe heightOf(records[at].left) - heightOf(records[at].right)
      if balance > 1 {
        let child = unsafe records[at].left
        if unsafe heightOf(records[child].left) < heightOf(records[child].right) {
          _ = rotate(child, left: true)
        }
        at = rotate(at, left: false)
      } else if balance < -1 {
        let child = unsafe records[at].right
        if unsafe heightOf(records[child].left) > heightOf(records[child].right) {
          _ = rotate(child, left: false)
        }
        at = rotate(at, left: true)
      }
      at = unsafe records[at].parent
    }
  }

  /// Whether described memory shares a byte with `physical ..< physical +
  /// bytes`. Spans do not overlap each other, so only the span that starts
  /// last at or below `physical` and the one that starts first above it
  /// can.
  // Invariant: The caller holds the gate, so every index the descent reads
  // is a stable tree node or -1.
  @_semantics("tarwin.context.any")
  private func overlaps(physical: UInt64, bytes: UInt64) -> Bool {
    var at = root.load(ordering: .relaxed)
    var below = -1
    var above = -1
    while at != -1 {
      if unsafe records[at].physical <= physical {
        below = at
        at = unsafe records[at].right
      } else {
        above = at
        at = unsafe records[at].left
      }
    }
    if below != -1, unsafe physical - records[below].physical < records[below].bytes { return true }
    if above != -1, unsafe records[above].physical - physical < bytes { return true }
    return false
  }

  // Invariant: `at` is a record with its span set, in no tree, and the
  // span overlaps no node.
  @_semantics("tarwin.context.any")
  private func insert(_ at: Int) {
    let key = unsafe records[at].physical
    var parent = -1
    var cursor = root.load(ordering: .relaxed)
    while cursor != -1 {
      parent = cursor
      cursor = unsafe key < records[cursor].physical ? records[cursor].left : records[cursor].right
    }
    unsafe records[at].left = -1
    unsafe records[at].right = -1
    unsafe records[at].height = 1
    unsafe records[at].parent = parent
    if parent == -1 {
      root.store(at, ordering: .relaxed)
    } else if unsafe key < records[parent].physical {
      unsafe records[parent].left = at
    } else {
      unsafe records[parent].right = at
    }
    rebalanceUpward(from: parent)
  }

  // Invariant: `old` is a tree node; `new` is one or -1.
  @_semantics("tarwin.context.any")
  private func transplant(_ old: Int, _ new: Int) {
    let parent = unsafe records[old].parent
    if new != -1 { unsafe records[new].parent = parent }
    replaceChild(of: parent, old: old, new: new)
  }

  // Invariant: `at` is a tree node.
  @_semantics("tarwin.context.any")
  private func removeNode(_ at: Int) {
    let left = unsafe records[at].left
    let right = unsafe records[at].right
    var repair: Int
    if left == -1 || right == -1 {
      repair = unsafe records[at].parent
      transplant(at, left != -1 ? left : right)
    } else {
      var successor = right
      while unsafe records[successor].left != -1 { successor = unsafe records[successor].left }
      if unsafe records[successor].parent != at {
        repair = unsafe records[successor].parent
        unsafe transplant(successor, records[successor].right)
        unsafe records[successor].right = right
        unsafe records[right].parent = successor
      } else {
        repair = successor
      }
      transplant(at, successor)
      unsafe records[successor].left = left
      unsafe records[left].parent = successor
    }
    unsafe records[at].left = -1
    unsafe records[at].right = -1
    unsafe records[at].parent = -1
    unsafe records[at].height = 0
    rebalanceUpward(from: repair)
  }

  // MARK: Describing

  enum Description {
    case reserved(Int)
    case overlap
    case full
  }

  /// Record `bytes` at `physical` of `range` as one memory charged to
  /// `client`, before the charge is made. The caller holds the device lock
  /// and references to both objects; the record takes its own reference to
  /// the client.
  // Invariant: Both headers are referenced by the caller for this call.
  @_semantics("tarwin.context.any")
  func reserveMemory(
    range: UnsafePointer<ObjectHeader>, lease: GroupLease, physical: UInt64, bytes: UInt64,
    client: UnsafePointer<ObjectHeader>
  ) -> Description {
    gate.lock()
    defer { gate.unlock() }
    guard !overlaps(physical: physical, bytes: bytes) else { return .overlap }
    guard freeHead.load(ordering: .relaxed) != -1, unsafe client.pointee.retainIfLive(),
      let at = take()
    else { return .full }
    unsafe records[at].state = 1
    unsafe records[at].range = UInt(bitPattern: range)
    unsafe records[at].rangeKoid = range.pointee.koid
    unsafe records[at].client = client
    unsafe records[at].group = lease.group
    unsafe records[at].epoch = lease.epoch
    unsafe records[at].physical = physical
    unsafe records[at].bytes = bytes
    insert(at)
    link(2, at, head: bucket(2, lease.group))
    link(3, at, head: bucket(3, UInt64(UInt(bitPattern: client))))
    memories.wrappingAdd(1, ordering: .relaxed)
    return .reserved(at)
  }

  /// Take a described record out of the tree and its chains and free it.
  /// Answers the client reference it held, which the caller releases once
  /// it holds no lock.
  // Invariant: `at` is a memory record with no mapping.
  @_semantics("tarwin.context.any")
  private func removeMemory(_ at: Int) -> UnsafePointer<ObjectHeader>? {
    let record = unsafe records[at]
    removeNode(at)
    unlink(2, at, head: bucket(2, record.group))
    if let client = unsafe record.client {
      unlink(3, at, head: bucket(3, UInt64(UInt(bitPattern: client))))
    }
    free(at)
    memories.wrappingSubtract(1, ordering: .relaxed)
    return unsafe record.client
  }

  /// The charge of a reserved memory was made or refused, still under the
  /// device lock it was reserved under. Answers the memory's name when it
  /// stands, and otherwise the client reference to release.
  // Invariant: `at` came from `reserveMemory` and is the caller's until now.
  @_semantics("tarwin.context.any")
  func settleMemory(_ at: Int, charged: Bool) -> (name: UInt64, released: UnsafePointer<ObjectHeader>?) {
    gate.lock()
    defer { gate.unlock() }
    if charged {
      unsafe records[at].state = 2
      return (name(at), nil)
    }
    return unsafe (0, removeMemory(at))
  }

  // Invariant: The reference released is a record's own.
  @_semantics("tarwin.context.any")
  func drop<M: DeviceMemoryCallMachine>(_ client: UnsafePointer<ObjectHeader>?, machine: M) {
    guard let client = unsafe client else { return }
    if unsafe client.pointee.release() == .destroy { unsafe machine.destroy(client) }
  }

  /// Release the described memory `name` of `range`: its charge ends and
  /// its span can be described again. Status: 0 released, 1 no such memory
  /// of this range, 22 it is still mapped or another operation has it.
  // Invariant: The address of `range` is compared, never followed.
  @_semantics("tarwin.context.any")
  func release<M: DeviceMemoryCallMachine>(
    _ name: UInt64, range: UnsafePointer<ObjectHeader>, machine: M
  ) -> UInt32 {
    gate.lock()
    guard let at = find(name, range: UInt(bitPattern: range), from: 1, to: 4) else {
      gate.unlock()
      return 1
    }
    guard unsafe records[at].state == 2, unsafe records[at].mappings == 0 else {
      gate.unlock()
      return 22
    }
    unsafe records[at].state = 3
    let client = unsafe records[at].client
    let bytes = unsafe records[at].bytes
    gate.unlock()
    if let client = unsafe client { unsafe machine.releaseDeviceMemory(client: client, bytes: bytes) }
    gate.lock()
    let released = unsafe removeMemory(at)
    gate.unlock()
    unsafe drop(released, machine: machine)
    return 0
  }

  // MARK: Mapping

  enum Reservation {
    case reserved(Int, KernelDeviceMemoryMapping)
    /// No such memory of this range.
    case unknown
    /// The process the memory was charged to is gone, or the memory is
    /// being released.
    case ended
    case full
  }

  // Invariant: `at` is a mapping record whose client is set.
  @_semantics("tarwin.context.any")
  private func mapping(_ at: Int) -> KernelDeviceMemoryMapping? {
    let record = unsafe records[at]
    guard let client = unsafe record.client else { return nil }
    return unsafe KernelDeviceMemoryMapping(
      range: record.rangeKoid, group: record.group, epoch: record.epoch,
      process: client.pointee.koid, physical: record.physical, bytes: record.bytes,
      writable: record.writable, name: name(at), address: record.address)
  }

  /// Record a mapping of the described memory `name` in `client` before it
  /// exists, so a revocation finds whatever was mapped. The caller holds
  /// the device lock and a reference to the client; the record takes its
  /// own.
  // Invariant: Both headers are referenced by the caller for this call.
  @_semantics("tarwin.context.any")
  func reserveMapping(
    _ name: UInt64, range: UnsafePointer<ObjectHeader>, client: UnsafePointer<ObjectHeader>,
    writable: Bool
  ) -> Reservation {
    gate.lock()
    defer { gate.unlock() }
    guard let memory = find(name, range: UInt(bitPattern: range), from: 1, to: 4) else {
      return .unknown
    }
    let described = unsafe records[memory]
    guard described.state == 2, unsafe described.client != nil else { return .ended }
    guard described.mappings != .max, freeHead.load(ordering: .relaxed) != -1,
      unsafe client.pointee.retainIfLive(), let at = take()
    else { return .full }
    unsafe records[memory].mappings += 1
    unsafe records[at].state = 5
    unsafe records[at].writable = writable
    unsafe records[at].range = described.range
    unsafe records[at].rangeKoid = described.rangeKoid
    unsafe records[at].client = client
    unsafe records[at].group = described.group
    unsafe records[at].epoch = described.epoch
    unsafe records[at].physical = described.physical
    unsafe records[at].bytes = described.bytes
    unsafe records[at].memory = memory
    link(0, at, head: bucket(0, described.group))
    link(1, at, head: bucket(1, UInt64(UInt(bitPattern: client))))
    maps.wrappingAdd(1, ordering: .relaxed)
    guard let made = mapping(at) else { return .full }
    return .reserved(at, made)
  }

  // Invariant: `at` is a mapping record on both chains; its client is set.
  @_semantics("tarwin.context.any")
  private func removeMapping(_ at: Int) -> UnsafePointer<ObjectHeader>? {
    let record = unsafe records[at]
    unlink(0, at, head: bucket(0, record.group))
    unsafe unlink(1, at, head: bucket(1, UInt64(UInt(bitPattern: record.client))))
    unsafe records[record.memory].mappings -= 1
    free(at)
    maps.wrappingSubtract(1, ordering: .relaxed)
    return unsafe record.client
  }

  /// The mapping of a reserved record was made at `address` or refused
  /// (nil), still under the device lock it was reserved under. A refused
  /// mapping is gone when this returns, and the caller releases the client
  /// reference it answers once it holds no lock.
  // Invariant: `at` came from `reserveMapping` and is the caller's until now.
  @_semantics("tarwin.context.any")
  func settleMapping(_ at: Int, address: UInt64?) -> UnsafePointer<ObjectHeader>? {
    gate.lock()
    defer { gate.unlock() }
    guard let address else { return unsafe removeMapping(at) }
    unsafe records[at].address = address
    unsafe records[at].state = 6
    return nil
  }

  /// Remove the mapping `name` of memory of `range`. Status: 0 unmapped, 1
  /// no such mapping of this range, 22 the unmapping is not finished or
  /// another operation has the mapping; ask again.
  // Invariant: The address of `range` is compared, never followed.
  @_semantics("tarwin.context.any")
  func unmap<M: DeviceMemoryCallMachine>(
    _ name: UInt64, range: UnsafePointer<ObjectHeader>, machine: M
  ) -> UInt32 {
    gate.lock()
    guard let at = find(name, range: UInt(bitPattern: range), from: 5, to: 7) else {
      gate.unlock()
      return 1
    }
    guard unsafe records[at].state == 6, let made = mapping(at), let client = unsafe records[at].client
    else {
      gate.unlock()
      return 22
    }
    unsafe records[at].state = 7
    gate.unlock()
    let unmapped = unsafe machine.unmapDeviceMemory(made, client: client)
    gate.lock()
    var released: UnsafePointer<ObjectHeader>? = nil
    if unmapped { unsafe released = removeMapping(at) } else { unsafe records[at].state = 6 }
    gate.unlock()
    unsafe drop(released, machine: machine)
    return unmapped ? 0 : 22
  }

  // MARK: Withdrawal

  /// Unmap every mapping on one chain whose record `matches`. False when a
  /// mapping could not be removed yet; it stays recorded.
  // Invariant: Chain links are record indices; a record in state 7 is this
  // caller's until it settles it.
  @_semantics("tarwin.context.any")
  private func unmapAll<M: DeviceMemoryCallMachine>(
    chain: Int, head: Int, machine: M, matches: (DeviceMemorySpaceRecord) -> Bool
  ) -> Bool {
    var done = true
    gate.lock()
    let pass = passes.load(ordering: .relaxed) &+ 1
    passes.store(pass, ordering: .relaxed)
    gate.unlock()
    while true {
      gate.lock()
      var at = unsafe index[head]
      while at != -1 {
        let record = unsafe records[at]
        if matches(record), record.pass != pass {
          if record.state == 6 { break }
          // Its mapper or another unmapping has it and settles it; the
          // caller comes back for whatever stands then.
          done = false
        }
        at = nextIn(chain, at)
      }
      guard at != -1, let made = mapping(at), let client = unsafe records[at].client else {
        gate.unlock()
        return done
      }
      unsafe records[at].state = 7
      gate.unlock()
      let unmapped = unsafe machine.unmapDeviceMemory(made, client: client)
      gate.lock()
      var released: UnsafePointer<ObjectHeader>? = nil
      if unmapped {
        unsafe released = removeMapping(at)
      } else {
        unsafe records[at].state = 6
        unsafe records[at].pass = pass
        done = false
      }
      gate.unlock()
      unsafe drop(released, machine: machine)
    }
  }

  /// End the charge of every described memory on one chain whose record
  /// `matches`: with `retire`, the memory itself goes (it has no mapping);
  /// without, it stays described with no client. False when a memory could
  /// not be dealt with yet.
  // Invariant: Chain links are record indices; a record in state 3 or 4 is
  // this caller's until it settles it.
  @_semantics("tarwin.context.any")
  private func uncharge<M: DeviceMemoryCallMachine>(
    chain: Int, head: Int, retire: Bool, machine: M, matches: (DeviceMemorySpaceRecord) -> Bool
  ) -> Bool {
    var done = true
    gate.lock()
    let pass = passes.load(ordering: .relaxed) &+ 1
    passes.store(pass, ordering: .relaxed)
    gate.unlock()
    while true {
      gate.lock()
      var at = unsafe index[head]
      while at != -1 {
        let record = unsafe records[at]
        if matches(record), record.pass != pass {
          if record.state == 2, !retire || record.mappings == 0 { break }
          // Being charged, released or still mapped: the caller comes back.
          done = false
          unsafe records[at].pass = pass
        }
        at = nextIn(chain, at)
      }
      guard at != -1 else {
        gate.unlock()
        return done
      }
      let client = unsafe records[at].client
      let bytes = unsafe records[at].bytes
      unsafe records[at].state = retire ? 3 : 4
      gate.unlock()
      if let client = unsafe client { unsafe machine.releaseDeviceMemory(client: client, bytes: bytes) }
      gate.lock()
      var released: UnsafePointer<ObjectHeader>? = nil
      if retire {
        unsafe released = removeMemory(at)
      } else {
        if let client = unsafe client {
          unlink(3, at, head: bucket(3, UInt64(UInt(bitPattern: client))))
        }
        unsafe records[at].client = nil
        unsafe records[at].state = 2
        unsafe released = client
      }
      gate.unlock()
      unsafe drop(released, machine: machine)
    }
  }

  /// The device group `group` is being torn down (Tarwin §19.6 step 1: the
  /// composition's `GroupTeardown.revokeMaps` calls this and reports the
  /// step done only when it answers true): every mapping of the group's
  /// device-local memory is removed from its client, then every memory
  /// described over the group's apertures is released and its charge ends.
  /// The device space refuses new work on a revoked slot before this runs.
  /// One step per mapping and per memory of the group. False when a
  /// mapping could not be removed yet; call again.
  @_semantics("tarwin.context.any")
  public func revoke<M: DeviceMemoryCallMachine>(group: UInt64, machine: M) -> Bool {
    let unmapped = unmapAll(chain: 0, head: bucket(0, group), machine: machine) {
      $0.group == group
    }
    let released = uncharge(chain: 2, head: bucket(2, group), retire: true, machine: machine) {
      $0.group == group
    }
    return unmapped && released
  }

  /// The process `client` is exiting: the composition calls this before the
  /// address space's translations are released. Every mapping of
  /// device-local memory in it is removed, and the charge of every memory
  /// described for it ends; such a memory stays described, and mapped where
  /// other processes have it, until its driver releases it, and takes no
  /// new mapping. One step per mapping and per memory of that client. False
  /// when a mapping could not be removed yet, or a record of the client was
  /// being made; call again.
  // Invariant: The address is compared, never followed.
  @_semantics("tarwin.context.any")
  public func withdraw<M: DeviceMemoryCallMachine>(client: UnsafePointer<ObjectHeader>, machine: M)
    -> Bool {
    let key = UInt(bitPattern: client)
    let unmapped = unmapAll(chain: 1, head: bucket(1, UInt64(key)), machine: machine) {
      unsafe UInt(bitPattern: $0.client) == key
    }
    let released = uncharge(
      chain: 3, head: bucket(3, UInt64(key)), retire: false, machine: machine
    ) { unsafe UInt(bitPattern: $0.client) == key }
    return unmapped && released
  }
}
