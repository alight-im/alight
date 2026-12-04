import Synchronization
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinObject
import TarwinSync

/// One granted doorbell page (Tarwin §22.3): which page of which register
/// range, under which lease of its device, in which client.
public struct KernelDoorbellMapping: Equatable, Sendable {
  /// The koid of the `MmioRange` object the page belongs to.
  public let range: UInt64
  /// The lease of the range's device slot the grant was made under.
  public let group: UInt64, epoch: UInt64
  /// The koid of the client's `Process` object.
  public let process: UInt64
  /// The page's byte offset in the range, its physical address and its size.
  public let offset: UInt64, physical: UInt64, bytes: UInt64
}

/// What the address space answered to a doorbell mapping.
public enum DoorbellMapOutcome: Equatable, Sendable {
  case mapped
  case outOfMemory
  /// The platform cannot make this mapping with the enforcement asked.
  case unsupported
  /// The client is exiting and takes no new mapping.
  case clientExiting
}

/// What the doorbell grants need from the kernel besides the device machine:
/// which pages are doorbells, what the client's translation enforces, and
/// the mapping itself.
public protocol DoorbellCallMachine: DeviceCallMachine {
  /// What a native process's own user translation enforces for a device
  /// page, from the architecture port.
  @_semantics("tarwin.context.any") var doorbellTranslation: DoorbellTranslationFacts { get }
  /// Whether the page at `offset` of aperture `apertureIndex` of `node` is
  /// one its driver designated as a doorbell, and what stands behind it; nil
  /// when it is not a doorbell. The designation is slot state the kernel
  /// holds from the device's enumeration and its driver's binding, never an
  /// argument of the grant. Runs under the device lock.
  @_semantics("tarwin.context.any")
  func doorbellBacking(lease: GroupLease, node: RegistryNode, apertureIndex: Int, offset: UInt64)
    -> DoorbellBacking?
  /// Map the page into `client`, at an address the kernel chooses, so that
  /// stores reach the device and loads and fetches fault: an uncached,
  /// never-executable leaf, store-only when `enforcement` is `.translation`
  /// and otherwise over a page whose device model faults them. Either the
  /// page is mapped or nothing is. Runs under the device lock; it does not
  /// sleep and does not reenter the doorbell space.
  @_semantics("tarwin.context.any")
  func mapDoorbell(
    _ mapping: KernelDoorbellMapping, client: UnsafePointer<ObjectHeader>,
    enforcement: DoorbellEnforcement
  ) -> DoorbellMapOutcome
  /// Remove a mapping `mapDoorbell` made and synchronize every CPU that
  /// could still reach the page through it. False when that is not finished;
  /// the space keeps the grant and its caller asks again. Runs under the
  /// device lock when a group is revoked; it does not sleep and does not
  /// reenter the doorbell space.
  @_semantics("tarwin.context.any")
  func unmapDoorbell(_ mapping: KernelDoorbellMapping, client: UnsafePointer<ObjectHeader>) -> Bool
}

/// The space's record of one grant.
@safe
public struct DoorbellGrantRecord {
  // All under the gate.
  fileprivate var range: UInt = 0
  fileprivate var rangeKoid: UInt64 = 0
  fileprivate var client: UnsafePointer<ObjectHeader>? = nil
  fileprivate var group: UInt64 = 0, epoch: UInt64 = 0
  fileprivate var offset: UInt64 = 0, physical: UInt64 = 0, bytes: UInt64 = 0
  // 0 free, 1 being mapped, 2 mapped, 3 being unmapped.
  fileprivate var state: UInt8 = 0
  // The withdrawal pass that last failed to unmap it.
  fileprivate var pass: UInt64 = 0
  // Chains of the page, group and client indexes, then the free list.
  fileprivate var next: (Int, Int, Int) = (-1, -1, -1)
  fileprivate var previous: (Int, Int, Int) = (-1, -1, -1)
  fileprivate var nextFree = -1
  @_semantics("tarwin.context.any")
  public init() {}

  // Invariant: `client` is nil or a referenced process header of the grant;
  // it is dereferenced only after the nil check.
  @_semantics("tarwin.context.any")
  fileprivate var mapping: KernelDoorbellMapping? {
    guard let client = unsafe client else { return nil }
    return unsafe KernelDoorbellMapping(
      range: rangeKoid, group: group, epoch: epoch, process: client.pointee.koid, offset: offset,
      physical: physical, bytes: bytes)
  }
}

/// The kernel's record of doorbell grants (Tarwin §22.3: "the kernel ...
/// records the grant so it is revoked with the driver's slot").
///
/// Nothing is allocated. A grant is one record, found three ways through
/// hashed chains: by its page (a page has one client at a time), by the
/// IOMMU group of its device (`revoke(group:)`, which the composition's
/// `GroupTeardown.revokeMaps` calls before it reports the step done) and by
/// its client (`withdraw(client:)`, which the composition calls when a
/// process's address space is going). Each holds a reference to the client's
/// `Process` object until the mapping is gone. A grant and a withdrawal cost
/// the same however many grants exist.
///
/// Locks, outermost first: a process's handle-table lock, the device space's
/// lock, the gate here. The gate is never held across a machine call. A
/// grant is recorded and mapped under the device lock, which a group's
/// teardown also holds, so a revocation meets every grant of its group
/// either mapped or not made.
@safe
public struct KernelDoorbellSpace: ~Copyable, @unchecked Sendable {
  /// The rights a range handle needs for a grant: the driver may map the
  /// range and manages it.
  public static var grantRights: UInt64 {
    @_semantics("tarwin.context.any") get { TarwinRights.map | TarwinRights.manage }
  }

  public let devices: UnsafePointer<KernelDeviceSpace>
  private let records: UnsafeMutablePointer<DoorbellGrantRecord>
  private let capacity: Int
  private let index: UnsafeMutablePointer<Int>
  private let mask: Int
  private let gate = KernelSpinLock()
  // Under the gate.
  private let freeHead = Atomic<Int>(-1)
  private let passes = Atomic<UInt64>(0)
  // Read without the gate.
  private let live = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it: `grants` holds one record per grant that can
  /// exist at once, and `index` three times a power-of-two count.
  // Invariant: The caller's promise above, taken once. Every index used
  // below is inside the counts checked here.
  @_semantics("tarwin.context.any")
  public init?(
    devices: UnsafePointer<KernelDeviceSpace>,
    grants: UnsafeMutableBufferPointer<DoorbellGrantRecord>,
    index: UnsafeMutableBufferPointer<Int>
  ) {
    let buckets = index.count / 3
    guard let records = grants.baseAddress, let heads = index.baseAddress, buckets != 0,
      index.count == buckets * 3, buckets & (buckets - 1) == 0
    else { return nil }
    unsafe self.devices = devices
    unsafe self.records = records
    capacity = grants.count
    unsafe self.index = heads
    mask = buckets - 1
    unsafe grants.initialize(repeating: DoorbellGrantRecord())
    unsafe index.initialize(repeating: -1)
    var at = grants.count
    var head = -1
    while at != 0 {
      at -= 1
      unsafe records[at].nextFree = head
      head = at
    }
    freeHead.store(head, ordering: .relaxed)
  }

  /// Grants that exist: made and not yet unmapped.
  public var grantCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }

  // MARK: Chains. Caller holds the gate.

  @_semantics("tarwin.context.any")
  private func bucket(_ chain: Int, _ key: UInt64, _ second: UInt64 = 0) -> Int {
    let mixed = (key ^ (second &* 0xff51_afd7_ed55_8ccd)) &* 0x9e37_79b9_7f4a_7c15
    return chain * (mask + 1) + (Int(truncatingIfNeeded: mixed >> 32) & mask)
  }

  // Invariant: `at` is a record index; `chain` is 0, 1 or 2.
  @_semantics("tarwin.context.any")
  private func nextIn(_ chain: Int, _ at: Int) -> Int {
    let links = unsafe records[at].next
    return chain == 0 ? links.0 : chain == 1 ? links.1 : links.2
  }

  // Invariant: As for `nextIn`.
  @_semantics("tarwin.context.any")
  private func setLinks(_ chain: Int, _ at: Int, next: Int? = nil, previous: Int? = nil) {
    if let next {
      if chain == 0 {
        unsafe records[at].next.0 = next
      } else if chain == 1 {
        unsafe records[at].next.1 = next
      } else {
        unsafe records[at].next.2 = next
      }
    }
    if let previous {
      if chain == 0 {
        unsafe records[at].previous.0 = previous
      } else if chain == 1 {
        unsafe records[at].previous.1 = previous
      } else {
        unsafe records[at].previous.2 = previous
      }
    }
  }

  // Invariant: `at` is a record index and `head` a bucket of `chain`.
  @_semantics("tarwin.context.any")
  private func link(_ chain: Int, _ at: Int, head: Int) {
    let first = unsafe index[head]
    setLinks(chain, at, next: first, previous: -1)
    if first != -1 { setLinks(chain, first, previous: at) }
    unsafe index[head] = at
  }

  // Invariant: As for `link`; the record is on that bucket's chain.
  @_semantics("tarwin.context.any")
  private func unlink(_ chain: Int, _ at: Int, head: Int) {
    let next = nextIn(chain, at)
    let links = unsafe records[at].previous
    let previous = chain == 0 ? links.0 : chain == 1 ? links.1 : links.2
    if previous == -1 { unsafe index[head] = next } else { setLinks(chain, previous, next: next) }
    if next != -1 { setLinks(chain, next, previous: previous) }
    setLinks(chain, at, next: -1, previous: -1)
  }

  // Invariant: `at` is a record on all three chains; its client is set.
  @_semantics("tarwin.context.any")
  private func remove(_ at: Int) -> UnsafePointer<ObjectHeader>? {
    let record = unsafe records[at]
    unlink(0, at, head: bucket(0, UInt64(record.range), record.offset))
    unlink(1, at, head: bucket(1, record.group))
    unsafe unlink(2, at, head: bucket(2, UInt64(UInt(bitPattern: record.client))))
    unsafe records[at] = DoorbellGrantRecord()
    unsafe records[at].nextFree = freeHead.load(ordering: .relaxed)
    freeHead.store(at, ordering: .relaxed)
    live.wrappingSubtract(1, ordering: .relaxed)
    return unsafe record.client
  }

  // MARK: Granting

  enum Reservation {
    case reserved(Int, KernelDoorbellMapping)
    case busy
    case full
  }

  /// Record a grant of the page at `offset` of `range` to `client` before
  /// its mapping exists, so a revocation finds whatever was mapped. The
  /// caller holds the device lock and references to both objects; the
  /// record takes its own reference to the client.
  // Invariant: Both headers are referenced by the caller for this call.
  @_semantics("tarwin.context.any")
  func reserve(
    range: UnsafePointer<ObjectHeader>, lease: GroupLease, offset: UInt64, physical: UInt64,
    bytes: UInt64, client: UnsafePointer<ObjectHeader>
  ) -> Reservation {
    let key = UInt(bitPattern: range)
    gate.lock()
    defer { gate.unlock() }
    let page = bucket(0, UInt64(key), offset)
    var at = unsafe index[page]
    while at != -1 {
      if unsafe records[at].range == key, unsafe records[at].offset == offset { return .busy }
      at = nextIn(0, at)
    }
    let free = freeHead.load(ordering: .relaxed)
    guard free != -1, unsafe client.pointee.retainIfLive() else { return .full }
    freeHead.store(unsafe records[free].nextFree, ordering: .relaxed)
    unsafe records[free].nextFree = -1
    unsafe records[free].range = key
    unsafe records[free].rangeKoid = range.pointee.koid
    unsafe records[free].client = client
    unsafe records[free].group = lease.group
    unsafe records[free].epoch = lease.epoch
    unsafe records[free].offset = offset
    unsafe records[free].physical = physical
    unsafe records[free].bytes = bytes
    unsafe records[free].state = 1
    link(0, free, head: page)
    link(1, free, head: bucket(1, lease.group))
    link(2, free, head: bucket(2, UInt64(UInt(bitPattern: client))))
    live.wrappingAdd(1, ordering: .relaxed)
    guard let mapping = unsafe records[free].mapping else { return .full }
    return .reserved(free, mapping)
  }

  /// The mapping of a reserved grant was made or refused, still under the
  /// device lock the reservation was made under. A refused grant is gone
  /// when this returns, and the caller releases the client reference it
  /// answers once it holds no lock.
  // Invariant: `at` came from `reserve` and is the caller's until now.
  @_semantics("tarwin.context.any")
  func settle(_ at: Int, mapped: Bool) -> UnsafePointer<ObjectHeader>? {
    gate.lock()
    defer { gate.unlock() }
    if mapped {
      unsafe records[at].state = 2
      return nil
    }
    return unsafe remove(at)
  }

  // Invariant: The reference released is the record's own.
  @_semantics("tarwin.context.any")
  func drop<M: DoorbellCallMachine>(_ client: UnsafePointer<ObjectHeader>?, machine: M) {
    guard let client = unsafe client else { return }
    if unsafe client.pointee.release() == .destroy { unsafe machine.destroy(client) }
  }

  // MARK: Withdrawal

  /// Unmap every grant on one chain whose record `matches`. False when a
  /// mapping could not be removed yet; its grant stays recorded.
  // Invariant: Chain links are record indices; a record in state 3 is this
  // caller's until it settles it.
  @_semantics("tarwin.context.any")
  private func withdraw<M: DoorbellCallMachine>(
    chain: Int, head: Int, machine: M, matches: (DoorbellGrantRecord) -> Bool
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
          if record.state == 2 { break }
          // Its granter or another withdrawal has it and settles it; the
          // caller comes back for whatever stands then.
          done = false
        }
        at = nextIn(chain, at)
      }
      guard at != -1, let mapping = unsafe records[at].mapping, let client = unsafe records[at].client
      else {
        gate.unlock()
        return done
      }
      unsafe records[at].state = 3
      gate.unlock()
      let unmapped = unsafe machine.unmapDoorbell(mapping, client: client)
      gate.lock()
      var released: UnsafePointer<ObjectHeader>? = nil
      if unmapped {
        unsafe released = remove(at)
      } else {
        unsafe records[at].state = 2
        unsafe records[at].pass = pass
        done = false
      }
      gate.unlock()
      unsafe drop(released, machine: machine)
    }
  }

  /// The device group `group` is being torn down (Tarwin §19.6 step 1: the
  /// composition's `GroupTeardown.revokeMaps` calls this and reports the
  /// step done only when it answers true): every doorbell page granted from
  /// the group's register ranges is unmapped from its client. The device
  /// space refuses new grants of a revoked slot before this runs. The work
  /// is one step per grant of the group. False when a mapping could not be
  /// removed yet; call again.
  /// A grant's reference to its client is released here, under the device
  /// lock the teardown holds; it is the last one only for a process whose
  /// exit never reached `withdraw(client:)`.
  @_semantics("tarwin.context.any")
  public func revoke<M: DoorbellCallMachine>(group: UInt64, machine: M) -> Bool {
    withdraw(chain: 1, head: bucket(1, group), machine: machine) { $0.group == group }
  }

  /// The process `client` is exiting: the composition calls this before the
  /// address space's translations are released, so every doorbell page
  /// granted to it is unmapped and its page can be granted again. One step
  /// per grant of that client. False when a mapping could not be removed
  /// yet, or a grant to it was being made; call again.
  // Invariant: The address is compared, never followed.
  @_semantics("tarwin.context.any")
  public func withdraw<M: DoorbellCallMachine>(client: UnsafePointer<ObjectHeader>, machine: M)
    -> Bool {
    let key = UInt(bitPattern: client)
    return withdraw(chain: 2, head: bucket(2, UInt64(key)), machine: machine) {
      unsafe UInt(bitPattern: $0.client) == key
    }
  }
}
