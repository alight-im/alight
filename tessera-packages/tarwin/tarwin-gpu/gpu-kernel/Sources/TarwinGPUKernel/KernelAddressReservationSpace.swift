import Synchronization
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinObject
import TarwinSync

/// What placing a GPU address space needs from the kernel besides the
/// device machine: the draw.
public protocol AddressReservationCallMachine: DeviceCallMachine {
  /// One word from the kernel's random generator (Tarwin §13.9: the kernel
  /// draws); nil when none is ready. Never a value a client or a driver
  /// supplied. It does not sleep.
  @_semantics("tarwin.context.any")
  func addressReservationWord() -> UInt64?
}

/// The space's record of one process that holds reservations: its table.
@safe
public struct AddressReservationTable: ~Copyable {
  // All under the gate. The process's header, referenced while the table
  // is in use; nil when it is free.
  fileprivate var client: UnsafePointer<ObjectHeader>? = nil
  fileprivate var reservations: GpuAddressReservations? = nil
  // The chain of the client index, then the free list.
  fileprivate var next = -1
  fileprivate var previous = -1
  fileprivate var nextFree = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The space's record of one reservation: whose it is and which lease of
/// which device group made it.
@safe
public struct AddressReservationGrant {
  // All under the gate.
  fileprivate var reservation: GpuAddressReservation? = nil
  fileprivate var table = -1
  fileprivate var group: UInt64 = 0, epoch: UInt64 = 0
  // Chains of the range, group and table indexes, then the free list.
  fileprivate var next: (Int, Int, Int) = (-1, -1, -1)
  fileprivate var previous: (Int, Int, Int) = (-1, -1, -1)
  fileprivate var nextFree = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// Where the GPU address spaces of every process sit (Tarwin §13.9, §22.1
/// rule 3, Appendix A.2; decision GP-064): a process GPU address space is
/// its driver's, but its position in the part of the user address space
/// kept for GPU address spaces is the kernel's draw, with 24 bits of
/// entropy, and two address spaces of one process never share an address
/// whichever drivers made them.
///
/// Nothing is allocated. A process that holds reservations has one table
/// (`GpuAddressReservations`) over its own run of `records`, found by the
/// address of its header through a hashed chain; the table holds a
/// reference to the process until its last reservation is given back, so
/// the address names no other process meanwhile. A reservation is also one
/// grant record, found by its table and base (`release`), by the IOMMU
/// group of the device whose driver made it (`revoke(group:)`, which a
/// composition calls from its group teardown) and by its table
/// (`withdraw(client:)`, which a composition calls when a process's address
/// space is going). Reserving and releasing cost the logarithm of the
/// process's own reservations, at most `perProcess`, however many processes,
/// devices and reservations exist; a revocation or withdrawal is one such
/// step for each reservation it ends.
///
/// Locks, outermost first: a process's handle-table lock, the device
/// space's lock, the gate here, the task space's tree lock. A reservation is recorded under the device
/// lock, which a group's teardown also holds, so a revocation meets every
/// reservation of its group either recorded or not made. Nothing here
/// sleeps or calls the machine under the gate.
@safe
public struct KernelAddressReservationSpace: ~Copyable, @unchecked Sendable {
  /// The right a slot handle needs: the driver manages the device.
  public static var slotRights: UInt64 {
    @_semantics("tarwin.context.any") get { TarwinRights.manage }
  }

  public let devices: UnsafePointer<KernelDeviceSpace>
  public let tasks: UnsafeMutablePointer<KernelTaskSpace>
  /// The page size of a process's CPU translation, and the unit every base
  /// and size is a multiple of.
  public let pageBytes: UInt64, granuleBytes: UInt64
  /// How many GPU address spaces one process can hold at once.
  public let perProcess: Int
  private let tables: UnsafeMutablePointer<AddressReservationTable>
  private let records: UnsafeMutablePointer<GpuAddressReservationRecord>
  private let grants: UnsafeMutablePointer<AddressReservationGrant>
  private let index: UnsafeMutablePointer<Int>
  private let mask: Int
  private let gate = KernelSpinLock()
  // Under the gate.
  private let freeTable = Atomic<Int>(-1)
  private let freeGrant = Atomic<Int>(-1)
  // Read without the gate.
  private let live = Atomic<Int>(0)

  /// All storage is the caller's, pinned for the life of the space and
  /// reached only through it: `tables` holds one record per process that
  /// can hold reservations at once, `records` a whole number of records for
  /// each of them (that number is `perProcess`), `grants` one record per
  /// reservation that can exist at once, and `index` four times a
  /// power-of-two count. nil when the counts do not fit together or the
  /// granule cannot carry the entropy (`GpuAddressReservations.accepts`).
  // Invariant: The caller's promise above, taken once. Every index used
  // below is inside the counts checked here.
  @_semantics("tarwin.context.any")
  public init?(
    devices: UnsafePointer<KernelDeviceSpace>, tasks: UnsafeMutablePointer<KernelTaskSpace>,
    pageBytes: UInt64, granuleBytes: UInt64,
    tables: UnsafeMutableBufferPointer<AddressReservationTable>,
    records: UnsafeMutableBufferPointer<GpuAddressReservationRecord>,
    grants: UnsafeMutableBufferPointer<AddressReservationGrant>,
    index: UnsafeMutableBufferPointer<Int>
  ) {
    let buckets = index.count / 4
    guard let tableBase = tables.baseAddress, let recordBase = records.baseAddress,
      let grantBase = grants.baseAddress, let heads = index.baseAddress, buckets != 0,
      index.count == buckets * 4, buckets & (buckets - 1) == 0,
      records.count >= tables.count, records.count % tables.count == 0,
      records.count / tables.count <= Int(Int32.max),
      GpuAddressReservations.accepts(pageBytes: pageBytes, granuleBytes: granuleBytes)
    else { return nil }
    unsafe self.devices = devices
    unsafe self.tasks = tasks
    self.pageBytes = pageBytes
    self.granuleBytes = granuleBytes
    perProcess = records.count / tables.count
    unsafe self.tables = tableBase
    unsafe self.records = recordBase
    unsafe self.grants = grantBase
    unsafe self.index = heads
    mask = buckets - 1
    unsafe records.initialize(repeating: GpuAddressReservationRecord())
    unsafe grants.initialize(repeating: AddressReservationGrant())
    unsafe index.initialize(repeating: -1)
    var at = tables.count
    var head = -1
    while at != 0 {
      at -= 1
      var table = AddressReservationTable()
      table.nextFree = head
      unsafe (tableBase + at).initialize(to: table)
      head = at
    }
    freeTable.store(head, ordering: .relaxed)
    at = grants.count
    head = -1
    while at != 0 {
      at -= 1
      unsafe grantBase[at].nextFree = head
      head = at
    }
    freeGrant.store(head, ordering: .relaxed)
  }

  /// Reservations that exist: made and not yet given back.
  public var reservationCount: Int {
    @_semantics("tarwin.context.any") get { live.load(ordering: .acquiring) }
  }

  // MARK: Chains. Caller holds the gate.

  // Chains 0, 1 and 2 hold grants; chain 3 holds tables.
  @_semantics("tarwin.context.any")
  private func bucket(_ chain: Int, _ key: UInt64, _ second: UInt64 = 0) -> Int {
    let mixed = (key ^ (second &* 0xff51_afd7_ed55_8ccd)) &* 0x9e37_79b9_7f4a_7c15
    return chain * (mask + 1) + (Int(truncatingIfNeeded: mixed >> 32) & mask)
  }

  // Invariant: `at` is a grant index; `chain` is 0, 1 or 2.
  @_semantics("tarwin.context.any")
  private func nextIn(_ chain: Int, _ at: Int) -> Int {
    let links = unsafe grants[at].next
    return chain == 0 ? links.0 : chain == 1 ? links.1 : links.2
  }

  // Invariant: As for `nextIn`.
  @_semantics("tarwin.context.any")
  private func setLinks(_ chain: Int, _ at: Int, next: Int? = nil, previous: Int? = nil) {
    if let next {
      if chain == 0 {
        unsafe grants[at].next.0 = next
      } else if chain == 1 {
        unsafe grants[at].next.1 = next
      } else {
        unsafe grants[at].next.2 = next
      }
    }
    if let previous {
      if chain == 0 {
        unsafe grants[at].previous.0 = previous
      } else if chain == 1 {
        unsafe grants[at].previous.1 = previous
      } else {
        unsafe grants[at].previous.2 = previous
      }
    }
  }

  // Invariant: `at` is a grant index and `head` a bucket of `chain`.
  @_semantics("tarwin.context.any")
  private func link(_ chain: Int, _ at: Int, head: Int) {
    let first = unsafe index[head]
    setLinks(chain, at, next: first, previous: -1)
    if first != -1 { setLinks(chain, first, previous: at) }
    unsafe index[head] = at
  }

  // Invariant: As for `link`; the grant is on that bucket's chain.
  @_semantics("tarwin.context.any")
  private func unlink(_ chain: Int, _ at: Int, head: Int) {
    let next = nextIn(chain, at)
    let links = unsafe grants[at].previous
    let previous = chain == 0 ? links.0 : chain == 1 ? links.1 : links.2
    if previous == -1 { unsafe index[head] = next } else { setLinks(chain, previous, next: next) }
    if next != -1 { setLinks(chain, next, previous: previous) }
    setLinks(chain, at, next: -1, previous: -1)
  }

  /// The table of the process whose header is at `client`, or -1.
  // Invariant: Chain links are table indices; the address is compared,
  // never followed.
  @_semantics("tarwin.context.any")
  private func table(of client: UInt) -> Int {
    var at = unsafe index[bucket(3, UInt64(client))]
    while at != -1 {
      if unsafe UInt(bitPattern: tables[at].client) == client { return at }
      at = unsafe tables[at].next
    }
    return -1
  }

  /// The grant of `table` whose range begins at `base`, or -1.
  // Invariant: Chain links are grant indices.
  @_semantics("tarwin.context.any")
  private func grant(table: Int, base: UInt64) -> Int {
    var at = unsafe index[bucket(0, UInt64(table), base)]
    while at != -1 {
      if unsafe grants[at].table == table, unsafe grants[at].reservation?.base == base {
        return at
      }
      at = nextIn(0, at)
    }
    return -1
  }

  /// End the grant at `at`: its range is free in its process's table, and a
  /// table that holds nothing more is free too. Answers the reference such a
  /// table held, which the caller releases once it holds no lock.
  // Invariant: `at` is a grant on all three chains, of a table in use.
  @_semantics("tarwin.context.any")
  private func remove(_ at: Int) -> UnsafePointer<ObjectHeader>? {
    let grant = unsafe grants[at]
    let table = grant.table
    unlink(0, at, head: bucket(0, UInt64(table), grant.reservation?.base ?? 0))
    unlink(1, at, head: bucket(1, grant.group))
    unlink(2, at, head: bucket(2, UInt64(table)))
    unsafe grants[at] = AddressReservationGrant()
    unsafe grants[at].nextFree = freeGrant.load(ordering: .relaxed)
    freeGrant.store(at, ordering: .relaxed)
    live.wrappingSubtract(1, ordering: .relaxed)
    var empty = true
    if var held = unsafe tables[table].reservations.take() {
      if let reservation = grant.reservation { _ = held.release(reservation) }
      empty = held.count == 0
      if !empty { unsafe tables[table].reservations = consume held }
    }
    guard empty else { return nil }
    let client = unsafe tables[table].client
    let head = bucket(3, UInt64(UInt(bitPattern: client)))
    let next = unsafe tables[table].next
    let previous = unsafe tables[table].previous
    if previous == -1 { unsafe index[head] = next } else { unsafe tables[previous].next = next }
    if next != -1 { unsafe tables[next].previous = previous }
    unsafe tables[table].client = nil
    unsafe tables[table].next = -1
    unsafe tables[table].previous = -1
    unsafe tables[table].nextFree = freeTable.load(ordering: .relaxed)
    freeTable.store(table, ordering: .relaxed)
    return unsafe client
  }

  // MARK: Reserving

  enum Outcome {
    /// The base of the reserved range.
    case reserved(UInt64)
    /// The size is not one a reservation can have.
    case invalid
    /// No record is free, the client holds `perProcess` reservations, or no
    /// free range of the region is long enough.
    case full
    case clientExiting
  }

  /// Reserve `bytes` of the GPU region of `client` for an address space the
  /// driver holding `lease` makes, at the position `randomWord` draws. The
  /// caller holds the device lock and a reference to `client`; the client's
  /// table takes its own.
  // Invariant: The client's header is referenced by the caller for this
  // call. A table's run of `perProcess` records is its own while in use.
  @_semantics("tarwin.context.any")
  func reserve(
    lease: GroupLease, client: UnsafePointer<ObjectHeader>, bytes: UInt64, randomWord: UInt64
  ) -> Outcome {
    guard let process = unsafe tasks.pointee.process(of: client) else { return .clientExiting }
    let member = unsafe process.pointee.member
    let key = UInt(bitPattern: client)
    gate.lock()
    defer { gate.unlock() }
    // Asked under the gate: a process leaves its job before its exit calls
    // `withdraw(client:)`, which takes the gate, so a process that still
    // stands here is withdrawn after this reservation is recorded.
    guard let standing = unsafe tasks.pointee.standing(of: process), standing.gate != .terminate
    else { return .clientExiting }
    let free = freeGrant.load(ordering: .relaxed)
    guard free != -1 else { return .full }
    var at = table(of: key)
    let made: GpuAddressReservation
    if at != -1 {
      guard var held = unsafe tables[at].reservations.take() else { return .full }
      let admitted = held.admits(bytes: bytes)
      let reservation = admitted ? held.reserve(bytes: bytes, randomWord: randomWord) : nil
      unsafe tables[at].reservations = consume held
      guard admitted else { return .invalid }
      guard let reservation else { return .full }
      made = reservation
    } else {
      at = freeTable.load(ordering: .relaxed)
      guard at != -1 else { return .full }
      let run = unsafe UnsafeMutableBufferPointer(
        start: records + at * perProcess, count: perProcess)
      unsafe run.initialize(repeating: GpuAddressReservationRecord())
      guard
        var fresh = unsafe GpuAddressReservations(
          process: member, pageBytes: pageBytes, granuleBytes: granuleBytes, storage: run)
      else { return .full }
      guard fresh.admits(bytes: bytes) else { return .invalid }
      guard let reservation = fresh.reserve(bytes: bytes, randomWord: randomWord) else {
        return .full
      }
      guard unsafe client.pointee.retainIfLive() else { return .clientExiting }
      made = reservation
      freeTable.store(unsafe tables[at].nextFree, ordering: .relaxed)
      unsafe tables[at].nextFree = -1
      unsafe tables[at].client = client
      unsafe tables[at].reservations = consume fresh
      let head = bucket(3, UInt64(key))
      let first = unsafe index[head]
      unsafe tables[at].next = first
      unsafe tables[at].previous = -1
      if first != -1 { unsafe tables[first].previous = at }
      unsafe index[head] = at
    }
    freeGrant.store(unsafe grants[free].nextFree, ordering: .relaxed)
    unsafe grants[free].nextFree = -1
    unsafe grants[free].reservation = made
    unsafe grants[free].table = at
    unsafe grants[free].group = lease.group
    unsafe grants[free].epoch = lease.epoch
    link(0, free, head: bucket(0, UInt64(at), made.base))
    link(1, free, head: bucket(1, lease.group))
    link(2, free, head: bucket(2, UInt64(at)))
    live.wrappingAdd(1, ordering: .relaxed)
    return .reserved(made.base)
  }

  /// Give back the reservation of `client` that begins at `base` and that
  /// the driver holding `lease` made. False when there is none: a
  /// reservation another device's driver made is not this caller's to end.
  /// `released` is a reference the caller releases once it holds no lock.
  // Invariant: The client's address is compared, never followed.
  @_semantics("tarwin.context.any")
  func release(lease: GroupLease, client: UnsafePointer<ObjectHeader>, base: UInt64)
    -> (found: Bool, released: UnsafePointer<ObjectHeader>?)
  {
    gate.lock()
    defer { gate.unlock() }
    let table = table(of: UInt(bitPattern: client))
    guard table != -1 else { return (false, nil) }
    let at = grant(table: table, base: base)
    guard at != -1, unsafe grants[at].group == lease.group, unsafe grants[at].epoch == lease.epoch
    else { return (false, nil) }
    return unsafe (true, remove(at))
  }

  // Invariant: The reference released is a table's own.
  @_semantics("tarwin.context.any")
  func drop<M: CallMachine>(_ client: UnsafePointer<ObjectHeader>?, machine: M) {
    guard let client = unsafe client else { return }
    if unsafe client.pointee.release() == .destroy { unsafe machine.destroy(client) }
  }

  // MARK: Withdrawal

  /// The device group `group` is being torn down (Tarwin §19.6: the
  /// composition's group teardown calls this with `revokeMaps`): the
  /// address spaces its driver made are gone with the device's
  /// translations, and every reservation made under the group is given
  /// back. One step per reservation of the group. A table's reference to
  /// its process is released here, under the device lock the teardown
  /// holds; it is the last one only for a process whose exit never reached
  /// `withdraw(client:)`.
  // Invariant: Chain links are grant indices.
  @_semantics("tarwin.context.any")
  public func revoke<M: CallMachine>(group: UInt64, machine: M) {
    while true {
      gate.lock()
      var at = unsafe index[bucket(1, group)]
      while at != -1, unsafe grants[at].group != group { at = nextIn(1, at) }
      guard at != -1 else {
        gate.unlock()
        return
      }
      let released = unsafe remove(at)
      gate.unlock()
      unsafe drop(released, machine: machine)
    }
  }

  /// The process `client` is exiting: the composition calls this when its
  /// address space is going, so its reservations and its table are free for
  /// other processes. One step per reservation of that client.
  // Invariant: The address is compared, never followed; chain links are
  // grant indices.
  @_semantics("tarwin.context.any")
  public func withdraw<M: CallMachine>(client: UnsafePointer<ObjectHeader>, machine: M) {
    let key = UInt(bitPattern: client)
    while true {
      gate.lock()
      let table = table(of: key)
      var at = table == -1 ? -1 : unsafe index[bucket(2, UInt64(table))]
      while at != -1, unsafe grants[at].table != table { at = nextIn(2, at) }
      guard at != -1 else {
        gate.unlock()
        return
      }
      let released = unsafe remove(at)
      gate.unlock()
      unsafe drop(released, machine: machine)
    }
  }
}
