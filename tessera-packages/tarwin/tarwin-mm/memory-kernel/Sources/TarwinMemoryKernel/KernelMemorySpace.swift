import KCore
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinMM
import TarwinMMCalls
import TarwinMMVirt
import TarwinObject
import TarwinSync
import TarwinSyscall

/// The storage of one user address space, handed to the memory space when
/// the address space is made and handed back when it has been torn down.
@safe
public struct AddressSpaceStorage {
  public let mappings: UnsafeMutableBufferPointer<MappingRecord>
  public let reservations: UnsafeMutableBufferPointer<ReservationRecord>
  public let index: UnsafeMutablePointer<UserAddressSpaceIndex>

  /// Each piece is allocated, pinned and reached through nothing else until
  /// the memory space hands the value back.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    mappings: UnsafeMutableBufferPointer<MappingRecord>,
    reservations: UnsafeMutableBufferPointer<ReservationRecord>,
    index: UnsafeMutablePointer<UserAddressSpaceIndex>
  ) {
    unsafe self.mappings = mappings
    unsafe self.reservations = reservations
    unsafe self.index = index
  }
}

/// One Memory kernel object's slot: the links of the chains its header
/// travels (free, awaiting teardown, awaiting a grace period).
public struct MemoryHeaderRecord: ~Copyable {
  var next = -1
  var dead = false
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One address space's slot.
@safe
public struct AddressSpaceRecord: ~Copyable {
  static var free: UInt8 { 0 }
  static var live: UInt8 { 1 }
  static var dying: UInt8 { 2 }
  var state: UInt8 = 0
  /// Distinguishes this slot's tenants, so the name of an address space
  /// that is gone never resolves to the one that took its slot.
  var generation: UInt32 = 1
  var next = -1
  var storage: AddressSpaceStorage?
  /// The address space's memory footprint (section 13.13, MM-223): the
  /// resident private pages and the compressed bytes its mappings cover.
  /// Changed under the memory lock only.
  var footprintPages = 0
  var footprintCompressedBytes: UInt64 = 0
  /// Page-table bytes charged to this address space (section 13.13). This
  /// term is synchronized from the translation owner rather than derived
  /// from backing state: tables grow when a fault publishes and can be
  /// released when a revocation empties them.
  var footprintTableBytes: UInt64 = 0
  /// The drain step that last charged this address space for a page, so a
  /// page mapped here through two objects is charged once.
  var footprintStamp: UInt64 = 0
  /// Membership in the chain of address spaces whose footprint changed
  /// since it was last reported.
  var footprintChanged = false
  var footprintChangedNext = -1
  /// Stamp of the memory-error victim collection that already contains this
  /// address space. It is pass state under the memory lock, not backing or
  /// process state; deduplication never scans the victim output list.
  var memoryErrorStamp: UInt64 = 0
  /// Membership in the chain aging scans: live address spaces, and dying
  /// ones whose teardown is still memory work to do. Aging follows this
  /// chain, so an epoch never inspects free or retired capacity.
  var scanLinked = false
  var scanPrevious = -1
  var scanNext = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// "This address space maps bytes of this object" (a Memory object mapped
/// shared, or the object a private or file mapping owns): one record for
/// each such pair, in two indexes. `pairNext` chains the records of one
/// (object, address space) bucket, so adding and removing a mapping finds
/// its record without visiting the other address spaces that map the object.
/// `objectNext`/`objectPrevious` chain the records of one object bucket, so a
/// resize visits the address spaces that map that object and no others.
public struct ObjectMappingRecord {
  var object: MemoryObjectHandle?
  var space = -1
  var bytes: UInt64 = 0
  var pairNext = -1
  var objectNext = -1
  var objectPrevious = -1
  @_semantics("tarwin.context.any")
  public init() {}
}

/// One device-fault service attempt under the memory lock. `waitForMemory`
/// is the same backing-frame exhaustion classification a processor fault
/// uses; the resolution remains the permission or exception the device layer
/// may act on when no wait is needed.
public struct DeviceFaultServiceAttempt {
  public let resolution: ObjectFaultResolution
  public let waitForMemory: Bool

  public init(resolution: ObjectFaultResolution, waitForMemory: Bool) {
    self.resolution = resolution
    self.waitForMemory = waitForMemory
  }
}

/// Result of retiring one user-memory frame after an uncorrectable memory
/// error and terminating the processes that mapped it. Victim counts are
/// unique generation-qualified address spaces, not translation aliases:
/// every alias of the same process is still one termination and one crash
/// report for the retired physical page.
public enum KernelMemoryErrorRetirement: Equatable, Sendable {
  /// The caller did not supply one victim slot per address-space slot. The
  /// operation refused before revocation or backing mutation because it
  /// could not prove exact victim collection without allocation.
  case insufficientVictimStorage
  /// The frame is free, unknown, or physical/device memory rather than RAM
  /// owned as user memory by the object space. The machine-check owner must
  /// classify that kind itself; unknown or kernel ownership panics.
  case notUserMemory
  /// Reverse frame ownership does not agree with backing state. This is
  /// kernel-memory corruption evidence, not a user-memory termination.
  case inconsistentOwnership
  /// A processor or device translation revocation refused before backing
  /// mutation. Object ownership is unchanged; already revoked translations
  /// are absent and may be restored only by later faults.
  case revocationRefused
  /// The frame had already been failed and retired. Victims are deliberately
  /// not reported again: a repeated machine-check report must not produce a
  /// second termination or crash report for the same ownership edge.
  case alreadyRetired
  /// Backing was failed, the frame permanently retired, translations revoked
  /// and `victims` unique address spaces handed to the termination operation.
  case retired(owners: Int, victims: Int)
}

/// The kernel's Memory objects and user address spaces (Tarwin sections 12.2
/// and 13), over the native call context: the `ObjectHeader` of every Memory
/// object, the `MemoryComposition` that binds each to its pages, the address
/// space of every process, and the lock that serializes them.
///
/// Serialization. Every change to the composition and to an address space is
/// made inside `serialized`, which holds one sleeping mutex (decision
/// MM-221): a Memory call may wait for a pager or for swap, so the lock is
/// not a spin lock. The thread that holds it may enter again, so a page fault
/// taken by a user copy made inside a call resolves under the call's hold.
///
/// Teardown. `destroy` and `releaseAddressSpace` only queue, under a spin
/// lock, so they are callable where a reference is dropped or a process
/// ends. `settle` does the work under the memory lock: a dead object's
/// binding is retired and its pages freed once no mapping holds them; a
/// dead address space is unmapped mapping by mapping, with `Memory.unmap`'s
/// accounting, and its storage handed back. `reclaim` returns header slots
/// through the object space's read epoch, so a reader that found a header
/// still reads a header.
///
/// Storage is the caller's, pinned for the life of the space; the space
/// itself is pinned and reached through a pointer. Nothing here allocates.
@safe
public struct KernelMemorySpace<Lock: KernelSleepLockBackend>: ~Copyable, @unchecked Sendable {
  /// What a Memory object's own header may ever grant.
  public static var memoryRights: UInt64 { TarwinRights.defaultCreated | TarwinRights.map }

  public let objects: UnsafePointer<KernelObjectSpace>
  let koids: UnsafePointer<KoidSource>
  let composition: UnsafeMutablePointer<MemoryComposition>
  let architecture: MemoryArchitecture
  let userBits: UInt8

  private let backend: Lock
  private let mutex: KCore.KernelMutex<Lock>

  private let records: MemorySlab<MemoryHeaderRecord>
  private let headers: MemorySlab<ObjectHeader>
  private let gate = KernelSpinLock()
  private let freeHead = Atomic<Int>(-1)
  private let workHead = Atomic<Int>(-1)
  private let retiredHead = Atomic<Int>(-1)
  private let graceHead = Atomic<Int>(-1)
  private let graceTicket = Atomic<UInt64>(0)
  private let live = Atomic<Int>(0)
  private let pending = Atomic<Int>(0)
  private let retired = Atomic<Int>(0)

  private let spaceRecords: MemorySlab<AddressSpaceRecord>
  let spaces: MemorySlab<UserAddressSpace>
  private let spaceFreeHead = Atomic<Int>(-1)
  private let spaceWorkHead = Atomic<Int>(-1)
  private let spaceScanHead = Atomic<Int>(-1)
  private let liveSpaces = Atomic<Int>(0)
  private let pendingSpaces = Atomic<Int>(0)
  private let accessCollectionProbes = Atomic<Int>(0)

  private let shares: MemorySlab<ObjectMappingRecord>
  private let pairHeads: MemorySlab<Int>
  private let objectHeads: MemorySlab<Int>
  private let shareFreeHead = Atomic<Int>(-1)

  // Both under the memory lock.
  private let footprintStamp = Atomic<UInt64>(0)
  private let footprintChangedHead = Atomic<Int>(-1)
  /// Monotonic stamp of uncorrectable-memory victim collections. It advances
  /// only under the memory lock, so exact address-space deduplication costs
  /// one stored word rather than a quadratic scan of the victim list.
  private let memoryErrorPass = Atomic<UInt64>(0)

  /// The shared-virtual-addressing binding storage (section 13.12): one
  /// record for each (device, PASID) pair bound to a process's page tables
  /// at once. Every byte of the table's state is this storage; the table
  /// veneer is constructed where it is used. An empty buffer is a kernel
  /// without devices that share process addressing: binding fails and
  /// revocation enumerates nothing.
  let deviceBindingStorage: UnsafeMutableBufferPointer<SharedVirtualBinding>
  let deviceBindingIndex: UnsafeMutablePointer<SharedVirtualAddressingIndex>

  /// `objects` and `koids` are the kernel's pinned object space and koid
  /// source. `composition` is the pinned, initialized composition every
  /// Memory object of this kernel lives in; from here on it is reached only
  /// through this space. `records` and `headers` are one slot for each
  /// Memory object that can exist at once (headers uninitialized);
  /// `spaceRecords` and `spaces` one for each address space (`spaces`
  /// uninitialized); `shares` one for each (object, address space) pair that
  /// can be mapped at once, with `pairHeads` and `objectHeads` its
  /// hash buckets. `backend` is the scheduler's sleep boundary.
  // Invariant: The caller's promises above, taken once.
  @_semantics("tarwin.context.any")
  public init?(
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    composition: UnsafeMutablePointer<MemoryComposition>,
    architecture: MemoryArchitecture, userBits: UInt8, backend: Lock,
    records: UnsafeMutableBufferPointer<MemoryHeaderRecord>,
    headers: UnsafeMutableBufferPointer<ObjectHeader>,
    spaceRecords: UnsafeMutableBufferPointer<AddressSpaceRecord>,
    spaces: UnsafeMutableBufferPointer<UserAddressSpace>,
    shares: UnsafeMutableBufferPointer<ObjectMappingRecord>,
    pairHeads: UnsafeMutableBufferPointer<Int>,
    objectHeads: UnsafeMutableBufferPointer<Int>,
    deviceBindings: UnsafeMutableBufferPointer<SharedVirtualBinding>,
    deviceBindingIndex: UnsafeMutablePointer<SharedVirtualAddressingIndex>
  ) {
    guard let records = unsafe MemorySlab(records), let headers = unsafe MemorySlab(headers),
      let spaceRecords = unsafe MemorySlab(spaceRecords), let spaces = unsafe MemorySlab(spaces),
      let shares = unsafe MemorySlab(shares), let pairHeads = unsafe MemorySlab(pairHeads),
      let objectHeads = unsafe MemorySlab(objectHeads),
      records.count == headers.count, spaceRecords.count == spaces.count,
      spaces.count < Int(UInt32.max), validUserAddressWidth(architecture, userBits: userBits)
    else { return nil }
    unsafe self.objects = objects
    unsafe self.koids = koids
    unsafe self.composition = composition
    self.architecture = architecture
    self.userBits = userBits
    self.backend = backend
    self.mutex = KCore.KernelMutex(backend: backend)
    self.records = records
    self.headers = headers
    self.spaceRecords = spaceRecords
    self.spaces = spaces
    self.shares = shares
    self.pairHeads = pairHeads
    self.objectHeads = objectHeads
    unsafe self.deviceBindingStorage = deviceBindings
    unsafe self.deviceBindingIndex = deviceBindingIndex
    // Initializing the veneer once initializes the storage; the table is
    // a stateless veneer over it from then on (`init(continuing:)`).
    _ = unsafe SharedVirtualAddressingTable(bindings: deviceBindings, index: deviceBindingIndex)
    var slot = records.count - 1
    while slot >= 0 {
      records.initialize(slot, to: MemoryHeaderRecord())
      records[slot].next = freeHead.load(ordering: .relaxed)
      freeHead.store(slot, ordering: .relaxed)
      slot -= 1
    }
    slot = spaceRecords.count - 1
    while slot >= 0 {
      spaceRecords.initialize(slot, to: AddressSpaceRecord())
      spaceRecords[slot].next = spaceFreeHead.load(ordering: .relaxed)
      spaceFreeHead.store(slot, ordering: .relaxed)
      slot -= 1
    }
    slot = shares.count - 1
    while slot >= 0 {
      shares.initialize(slot, to: ObjectMappingRecord())
      shares[slot].pairNext = shareFreeHead.load(ordering: .relaxed)
      shareFreeHead.store(slot, ordering: .relaxed)
      slot -= 1
    }
    for bucket in 0..<pairHeads.count { pairHeads.initialize(bucket, to: -1) }
    for bucket in 0..<objectHeads.count { objectHeads.initialize(bucket, to: -1) }
  }

  /// Memory objects whose header is in use, dead ones not yet settled
  /// included.
  public var objectCount: Int { live.load(ordering: .relaxed) }
  /// Dead Memory objects and address spaces `settle` has yet to take down.
  public var pendingCount: Int {
    pending.load(ordering: .relaxed) + pendingSpaces.load(ordering: .relaxed)
  }
  /// Header slots waiting for a grace period.
  public var retiredCount: Int { retired.load(ordering: .relaxed) }
  /// Address spaces in use, dying ones not yet settled included.
  public var addressSpaceCount: Int { liveSpaces.load(ordering: .relaxed) }

  /// Address-space records inspected by the latest access-evidence aging
  /// pass. This is scale evidence: the pass follows the scan chain rather
  /// than visiting free or retired table capacity.
  public var lastAccessCollectionSlotProbes: Int {
    accessCollectionProbes.load(ordering: .relaxed)
  }

  /// Whether `header` is a Memory object of this space.
  // Invariant: The address is only located in the slab.
  @_semantics("tarwin.context.any")
  public func owns(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    unsafe headers.slot(of: UnsafeRawPointer(header)) != nil
  }

  // MARK: The memory lock

  /// Run `body` holding the memory lock. The thread that holds it enters
  /// again without waiting. nil when the caller is not a thread the
  /// scheduler can put to sleep; `body` has not run then.
  @_semantics("tarwin.context.sleepable")
  public func serialized<R: ~Copyable>(_ body: () -> R) -> R? {
    guard let token = backend.currentOwnerToken(), KCore.KernelMutex<Lock>.validOwnerToken(token) else {
      return nil
    }
    // The mutex word is the one ownership record. Only the holder can read
    // its own token there; a parallel serialized-owner cache could disagree
    // with the lock and turn the intended re-entry into a recursive lock.
    if mutex.isHeldByCurrentThread() { return body() }
    guard mutex.lock() else { return nil }
    defer { mutex.unlock() }
    let result = body()
    // Whatever the operation did to backing state reaches the footprint
    // of the address spaces it concerns before another thread can read it.
    settleFootprints()
    return result
  }

  /// The composition, for code that runs inside `serialized`.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised; the memory lock makes the access exclusive.
  public var memory: MemoryComposition {
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe UnsafePointer(composition) }
    @_semantics("tarwin.context.any")
    nonmutating unsafeMutableAddress { unsafe composition }
  }

  // MARK: Memory object headers

  /// A header for a new Memory object owned by `ownerJob`, holding its
  /// creation reference; nil when every slot is in use.
  // Invariant: `koids` is the pinned source the initializer was promised;
  // the slot is the caller's alone until its header is published.
  @_semantics("tarwin.context.any")
  func createHeader(ownerJob: UInt64) -> UnsafePointer<ObjectHeader>? {
    guard
      let header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.memory,
        maximumRights: Self.memoryRights)
    else { return nil }
    gate.lock()
    let slot = freeHead.load(ordering: .relaxed)
    guard slot != -1 else {
      gate.unlock()
      return nil
    }
    freeHead.store(records[slot].next, ordering: .relaxed)
    records[slot].next = -1
    records[slot].dead = false
    gate.unlock()
    headers.initialize(slot, to: header)
    live.wrappingAdd(1, ordering: .relaxed)
    return unsafe UnsafePointer(headers.address(slot))
  }

  /// The last reference to `header` is gone. Queues the object's teardown
  /// and returns true when the header is a Memory object of this space;
  /// false leaves it to its owner. Never sleeps.
  // Invariant: The address is only located in the slab.
  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)) else { return false }
    gate.lock()
    if !records[slot].dead {
      records[slot].dead = true
      records[slot].next = workHead.load(ordering: .relaxed)
      workHead.store(slot, ordering: .relaxed)
      pending.wrappingAdd(1, ordering: .releasing)
    }
    gate.unlock()
    return true
  }

  // MARK: Address spaces

  // Invariant: under `gate`; `slot` is not already scan-linked. Insertion
  // changes only the head and the new node, never a node already in the
  // chain, so a memory-lock scan can follow it while processes are made.
  @_semantics("tarwin.context.any")
  private func linkScanSpace(_ slot: Int) {
    let head = spaceScanHead.load(ordering: .relaxed)
    spaceRecords[slot].scanLinked = true
    spaceRecords[slot].scanPrevious = -1
    spaceRecords[slot].scanNext = head
    if head != -1 { spaceRecords[head].scanPrevious = slot }
    spaceScanHead.store(slot, ordering: .relaxed)
  }

  // Invariant: under `gate`, with the memory lock held. Removal therefore
  // cannot tear a chain an aging scan is following.
  @_semantics("tarwin.context.any")
  private func unlinkScanSpace(_ slot: Int) {
    guard spaceRecords[slot].scanLinked else { return }
    let previous = spaceRecords[slot].scanPrevious
    let next = spaceRecords[slot].scanNext
    if previous == -1 { spaceScanHead.store(next, ordering: .relaxed) } else {
      spaceRecords[previous].scanNext = next
    }
    if next != -1 { spaceRecords[next].scanPrevious = previous }
    spaceRecords[slot].scanLinked = false
    spaceRecords[slot].scanPrevious = -1
    spaceRecords[slot].scanNext = -1
  }

  /// Make an empty address space over `storage` and return its name, the
  /// value a process is created over (`ProcessCallState.initialMap`). nil
  /// when every address-space slot is in use or the storage is not one an
  /// address space accepts; the storage is the caller's again then.
  // Invariant: The storage is the caller's promise, handed on to the
  // address space; the slot is this call's alone until it is marked live.
  @_semantics("tarwin.context.any")
  public func adoptAddressSpace(_ storage: AddressSpaceStorage) -> UInt64? {
    guard
      let made = unsafe UserAddressSpace(
        mappings: storage.mappings, reservations: storage.reservations, index: storage.index,
        architecture: architecture, userBits: userBits)
    else { return nil }
    gate.lock()
    let slot = spaceFreeHead.load(ordering: .relaxed)
    guard slot != -1 else {
      gate.unlock()
      return nil
    }
    spaceFreeHead.store(spaceRecords[slot].next, ordering: .relaxed)
    spaceRecords[slot].next = -1
    gate.unlock()
    spaces.initialize(slot, to: made)
    spaceRecords[slot].storage = storage
    spaceRecords[slot].footprintPages = 0
    spaceRecords[slot].footprintCompressedBytes = 0
    spaceRecords[slot].footprintTableBytes = 0
    gate.lock()
    spaceRecords[slot].state = AddressSpaceRecord.live
    linkScanSpace(slot)
    let generation = spaceRecords[slot].generation
    gate.unlock()
    liveSpaces.wrappingAdd(1, ordering: .relaxed)
    return UInt64(generation) << 32 | UInt64(slot + 1)
  }

  /// The slot of the live address space `map` names: what a
  /// `KernelAddressTranslations` knows the address space by.
  @_semantics("tarwin.context.any")
  public func slot(ofAddressSpace map: UInt64) -> Int? {
    let low = map & 0xffff_ffff
    guard low != 0, low <= UInt64(spaceRecords.count) else { return nil }
    let slot = Int(low) - 1
    gate.lock()
    defer { gate.unlock() }
    guard spaceRecords[slot].state == AddressSpaceRecord.live,
      UInt64(spaceRecords[slot].generation) == map >> 32
    else { return nil }
    return slot
  }

  /// The generation-qualified kernel name of the address space in `slot`,
  /// whether it is live or in teardown. Translation coordination uses this
  /// exact consumer identity rather than the bare slot: a slot can be reused
  /// only after teardown has withdrawn every translation relation, but the
  /// generation-qualified name is what CPU and device fault requests, shared
  /// virtual bindings and reverse-index consumers all agree on. Nil outside
  /// the slots or while the slot has never been adopted.
  @_semantics("tarwin.context.any")
  public func addressSpaceName(slot: Int) -> UInt64? {
    guard slot >= 0, slot < spaceRecords.count else { return nil }
    gate.lock()
    defer { gate.unlock() }
    guard spaceRecords[slot].state != AddressSpaceRecord.free else { return nil }
    return UInt64(spaceRecords[slot].generation) << 32 | UInt64(slot + 1)
  }

  /// The process over `map` has ended and none of its threads will run
  /// again (`CallMachine.terminated`). Queues the address space's teardown;
  /// false when `map` names no live address space. Never sleeps.
  @_semantics("tarwin.context.any")
  public func releaseAddressSpace(_ map: UInt64) -> Bool {
    let low = map & 0xffff_ffff
    guard low != 0, low <= UInt64(spaceRecords.count) else { return false }
    let slot = Int(low) - 1
    gate.lock()
    defer { gate.unlock() }
    guard spaceRecords[slot].state == AddressSpaceRecord.live,
      UInt64(spaceRecords[slot].generation) == map >> 32
    else { return false }
    spaceRecords[slot].state = AddressSpaceRecord.dying
    spaceRecords[slot].next = spaceWorkHead.load(ordering: .relaxed)
    spaceWorkHead.store(slot, ordering: .relaxed)
    pendingSpaces.wrappingAdd(1, ordering: .releasing)
    return true
  }

  /// Borrow the address space in `slot`, inside `serialized`.
  @_semantics("tarwin.context.any")
  func withAddressSpace<R>(_ slot: Int, _ body: (borrowing UserAddressSpace) -> R) -> R {
    body(spaces[slot])
  }

  /// §11.1's frozen-process memory ordering at the kernel composition
  /// boundary. The job layer calls this after the process's threads are
  /// stopped by `Job.freeze`, and again with `false` at `Job.thaw`; the
  /// memory lock serializes the mark change with mapping, fault and
  /// reclamation state. Returns the number of resident frames whose
  /// first-in-line mark changed, or nil when `map` names no live address
  /// space or the caller is not a thread that may sleep.
  @_semantics("tarwin.context.sleepable")
  public func setFrozen(_ frozen: Bool, ofAddressSpace map: UInt64) -> Int? {
    guard let slot = slot(ofAddressSpace: map) else { return nil }
    return serialized {
      unsafe spaces[slot].setFrozen(frozen, objects: composition.pointee.objects)  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
    }
  }

  // MARK: Which address spaces map an object

  private func pairBucket(_ object: MemoryObjectHandle, _ space: Int) -> Int {
    let mixed = (UInt64(UInt(bitPattern: object.slot)) &* 0x9e37_79b9_7f4a_7c15)
      ^ (UInt64(UInt(bitPattern: space)) &* 0xc2b2_ae3d_27d4_eb4f)
    return Int((mixed ^ mixed >> 29) % UInt64(pairHeads.count))
  }

  private func objectBucket(_ object: MemoryObjectHandle) -> Int {
    let mixed = UInt64(UInt(bitPattern: object.slot)) &* 0x9e37_79b9_7f4a_7c15
    return Int((mixed ^ mixed >> 31) % UInt64(objectHeads.count))
  }

  /// Record `bytes` more of `object`, from byte `offset`, mapped in address
  /// space `space`, and charge the address space for what the range adds
  /// to its footprint; false when no record is free. The mapping is not in
  /// the address space yet. Inside `serialized`.
  @_semantics("tarwin.context.any")
  func noteMapping(_ object: MemoryObjectHandle, space: Int, offset: UInt64, bytes: UInt64) -> Bool {
    let added = footprint(of: object, offset: offset, bytes: bytes, uncoveredIn: space)
    guard recordMapping(object, space: space, bytes: bytes) else { return false }
    chargeFootprint(space, pages: added.pages, compressedBytes: Int64(added.compressedBytes))
    return true
  }

  /// `bytes` of a mapping of `object`, from byte `offset`, left address
  /// space `space`, which stops being charged for what only that range
  /// covered. The mapping is no longer in the address space. Inside
  /// `serialized`.
  @_semantics("tarwin.context.any")
  func noteUnmapping(_ object: MemoryObjectHandle, space: Int, offset: UInt64, bytes: UInt64) {
    forgetMapping(object, space: space, bytes: bytes)
    let removed = footprint(of: object, offset: offset, bytes: bytes, uncoveredIn: space)
    chargeFootprint(space, pages: -removed.pages, compressedBytes: -Int64(removed.compressedBytes))
  }

  @_semantics("tarwin.context.any")
  private func recordMapping(_ object: MemoryObjectHandle, space: Int, bytes: UInt64) -> Bool {
    let pair = pairBucket(object, space)
    var at = pairHeads[pair]
    while at != -1 {
      if shares[at].space == space, shares[at].object == object {
        shares[at].bytes =
          shares[at].bytes > UInt64.max - bytes ? UInt64.max : shares[at].bytes + bytes
        return true
      }
      at = shares[at].pairNext
    }
    let slot = shareFreeHead.load(ordering: .relaxed)
    guard slot != -1 else { return false }
    shareFreeHead.store(shares[slot].pairNext, ordering: .relaxed)
    shares[slot].object = object
    shares[slot].space = space
    shares[slot].bytes = bytes
    shares[slot].pairNext = pairHeads[pair]
    pairHeads[pair] = slot
    let bucket = objectBucket(object)
    let head = objectHeads[bucket]
    shares[slot].objectPrevious = -1
    shares[slot].objectNext = head
    if head != -1 { shares[head].objectPrevious = slot }
    objectHeads[bucket] = slot
    return true
  }

  @_semantics("tarwin.context.any")
  private func forgetMapping(_ object: MemoryObjectHandle, space: Int, bytes: UInt64) {
    let pair = pairBucket(object, space)
    var previous = -1
    var at = pairHeads[pair]
    while at != -1 {
      if shares[at].space == space, shares[at].object == object { break }
      previous = at
      at = shares[at].pairNext
    }
    guard at != -1 else { return }
    if shares[at].bytes > bytes {
      shares[at].bytes -= bytes
      return
    }
    if previous == -1 { pairHeads[pair] = shares[at].pairNext } else {
      shares[previous].pairNext = shares[at].pairNext
    }
    let before = shares[at].objectPrevious
    let after = shares[at].objectNext
    if before == -1 { objectHeads[objectBucket(object)] = after } else {
      shares[before].objectNext = after
    }
    if after != -1 { shares[after].objectPrevious = before }
    shares[at] = ObjectMappingRecord()
    shares[at].pairNext = shareFreeHead.load(ordering: .relaxed)
    shareFreeHead.store(at, ordering: .relaxed)
  }

  /// Whether any address space maps part of `[offset, offset + length)` of
  /// `object`. The work is the address spaces that map the object,
  /// and in each the object's own mappings. Inside `serialized`.
  @_semantics("tarwin.context.any")
  func objectRangeIsMapped(_ object: MemoryObjectHandle, offset: UInt64, length: UInt64) -> Bool {
    var at = objectHeads[objectBucket(object)]
    while at != -1 {
      if shares[at].object == object,
        spaces[shares[at].space].objectRangeIsMapped(object, offset: offset, length: length)
      {
        return true
      }
      at = shares[at].objectNext
    }
    return false
  }

  // MARK: Footprint

  // Section 13.13 and decision MM-223. An address space is charged for
  // each page the object space charges (a resident frame with one owner,
  // or a compressed block) that at least one of its mappings covers,
  // through the object that holds the page or a shared slice over it. The
  // charge is kept as mappings come and go and as pages change state, so
  // reading a footprint reads two stored numbers.

  /// Whether a mapping of address space `space` covers `page` of `owner`,
  /// through `owner` or a shared slice over it. The work is the shared
  /// slices of that object and, for each, the address space's mappings of
  /// it.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.any")
  private func footprintCovered(_ owner: MemoryObjectHandle, page: Int, in space: Int) -> Bool {
    var covered = false
    let size = UInt64(unsafe composition.pointee.objects.pageSize)
    unsafe composition.pointee.objects.forEachFrameSharer(of: owner, pageRange: page..<page + 1) {
      sharer, pages in
      if !covered,
        spaces[space].objectRangeIsMapped(
          sharer, offset: UInt64(pages.lowerBound) * size, length: size)
      {
        covered = true
      }
    }
    return covered
  }

  /// What `bytes` of `object` from byte `offset` hold of charged pages no
  /// mapping of address space `space` covers: what mapping the range adds
  /// to the address space's footprint, and what unmapping it took away.
  /// An object nothing is charged for costs nothing; otherwise the work is
  /// the pages of the range.
  // Invariant: As for `footprintCovered`.
  @_semantics("tarwin.context.any")
  private func footprint(
    of object: MemoryObjectHandle, offset: UInt64, bytes: UInt64, uncoveredIn space: Int
  ) -> (pages: Int, compressedBytes: UInt64) {
    let size = UInt64(unsafe composition.pointee.objects.pageSize)
    guard bytes != 0, offset <= UInt64.max - bytes,
      (offset + bytes - 1) / size < UInt64(Int.max)
    else { return (0, 0) }
    let first = Int(offset / size)
    let last = Int((offset + bytes - 1) / size)
    var pages = 0
    var compressedBytes: UInt64 = 0
    unsafe composition.pointee.objects.forEachFootprintPage(object, pageRange: first..<last + 1) {
      owner, page, resident, compressed in
      guard !footprintCovered(owner, page: page, in: space) else { return }
      if resident { pages += 1 }
      compressedBytes += compressed
    }
    return (pages, compressedBytes)
  }

  /// Queue an address space whose footprint changed for reporting. Inside
  /// `serialized`.
  @_semantics("tarwin.context.any")
  private func noteFootprintChanged(_ space: Int) {
    guard !spaceRecords[space].footprintChanged else { return }
    spaceRecords[space].footprintChanged = true
    spaceRecords[space].footprintChangedNext = footprintChangedHead.load(ordering: .relaxed)
    footprintChangedHead.store(space, ordering: .releasing)
  }

  /// Change what address space `space` is charged, and queue it for
  /// `takeFootprintChanges`.
  @_semantics("tarwin.context.any")
  private func chargeFootprint(_ space: Int, pages: Int, compressedBytes: Int64) {
    guard pages != 0 || compressedBytes != 0 else { return }
    // Saturating: a mapping made without `noteMapping` and removed through
    // `noteUnmapping` was never charged, and must not take the kernel down.
    let held = spaceRecords[space].footprintCompressedBytes
    spaceRecords[space].footprintPages = max(spaceRecords[space].footprintPages + pages, 0)
    spaceRecords[space].footprintCompressedBytes =
      compressedBytes < 0
      ? held - min(held, compressedBytes.magnitude)
      : held + min(UInt64.max - held, compressedBytes.magnitude)
    noteFootprintChanged(space)
  }

  /// Carry every change of backing state since the last call to the
  /// address spaces that map the changed pages. The work is the pages that
  /// changed and, for each, the address spaces that map its object: never
  /// every page of a process, nor every process. Inside `serialized`.
  // Invariant: As for `footprintCovered`.
  @_semantics("tarwin.context.any")
  private func settleFootprints() {
    guard unsafe composition.pointee.objects.footprintChangesPending else { return }
    let size = UInt64(unsafe composition.pointee.objects.pageSize)
    unsafe composition.pointee.objects.drainFootprintChanges { owner, page, residentPages, compressedBytes in
      // A page of an object that is gone is mapped nowhere.
      guard let owner else { return }
      let stamp = footprintStamp.load(ordering: .relaxed) &+ 1
      footprintStamp.store(stamp, ordering: .relaxed)
      unsafe composition.pointee.objects.forEachFrameSharer(of: owner, pageRange: page..<page + 1) {
        sharer, pages in
        var at = objectHeads[objectBucket(sharer)]
        while at != -1 {
          let space = shares[at].space
          if shares[at].object == sharer, spaceRecords[space].footprintStamp != stamp,
            spaces[space].objectRangeIsMapped(
              sharer, offset: UInt64(pages.lowerBound) * size, length: size)
          {
            spaceRecords[space].footprintStamp = stamp
            chargeFootprint(space, pages: residentPages, compressedBytes: compressedBytes)
          }
          at = shares[at].objectNext
        }
      }
    }
  }

  /// The memory footprint of the address space `map` names, in bytes: its
  /// resident private pages and its compressed memory at compressed size
  /// (section 13.13). GPU memory and the kernel memory charged to the
  /// process are other packages' terms. nil when `map` names no live
  /// address space. Two stored numbers are read. Inside `serialized`.
  // Invariant: As for `footprintCovered`.
  @_semantics("tarwin.context.any")
  public func footprintBytes(ofAddressSpace map: UInt64) -> UInt64? {
    guard let slot = slot(ofAddressSpace: map) else { return nil }
    return footprintBytes(slot)
  }

  // Invariant: As for `footprintCovered`.
  @_semantics("tarwin.context.any")
  private func footprintBytes(_ slot: Int) -> UInt64 {
    let size = UInt64(unsafe composition.pointee.objects.pageSize)
    let resident = UInt64(max(spaceRecords[slot].footprintPages, 0)).multipliedReportingOverflow(by: size)
    let memory = resident.partialValue.addingReportingOverflow(spaceRecords[slot].footprintCompressedBytes)
    let total = memory.partialValue.addingReportingOverflow(spaceRecords[slot].footprintTableBytes)
    return resident.overflow || memory.overflow || total.overflow ? UInt64.max : total.partialValue
  }

  /// Synchronize the page-table term of one address space from its
  /// translation owner. Inside `serialized`. Table storage changes outside
  /// backing state — a fault can allocate intermediate tables for a shared
  /// or file page, and a revocation can release empty ones — so every
  /// translation-editing entry resynchronizes it rather than treating it as
  /// part of the resident-page delta queue.
  @_semantics("tarwin.context.any")
  func syncTranslationTableMemory<T: KernelAddressTranslations>(
    slot: Int, translations: T
  ) {
    guard slot >= 0, slot < spaceRecords.count else { return }
    let bytes = translations.tableBytes(slot: slot)
    guard spaceRecords[slot].footprintTableBytes != bytes else { return }
    spaceRecords[slot].footprintTableBytes = bytes
    noteFootprintChanged(slot)
  }

  /// Publish the current page-table memory of the address space in `slot`.
  /// The composing kernel calls this after attaching a process's tables;
  /// later growth and release through faults, revocations and teardown is
  /// synchronized by the memory space itself. False when the slot is not a
  /// live or dying address space of this kernel, or the caller is not a
  /// thread that may sleep.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public func noteTranslationTableMemory<T: KernelAddressTranslations>(
    slot: Int, translations: T
  ) -> Bool {
    let noted: Bool? = serialized {
      guard slot >= 0, slot < spaceRecords.count else { return false }
      gate.lock()
      let known = spaceRecords[slot].state != AddressSpaceRecord.free
      gate.unlock()
      guard known else { return false }
      syncTranslationTableMemory(slot: slot, translations: translations)
      return true
    }
    return noted ?? false
  }

  /// Visit each address space whose footprint changed since it was last
  /// visited, with its slot, its name and its footprint now; an address
  /// space being torn down is visited too, as its mappings go. `visit`
  /// runs with the memory lock held, so two reports of one address space
  /// arrive in the order the footprint took those values; it must not
  /// sleep. The work is the address spaces that changed. Does nothing when
  /// the caller is not a thread that may sleep.
  @_semantics("tarwin.context.sleepable")
  public func takeFootprintChanges(_ visit: (_ slot: Int, _ map: UInt64, _ bytes: UInt64) -> Void) {
    // Read without the lock: a change queued after this read is taken by
    // the caller's next visit, as one queued after the lock was dropped is.
    guard footprintChangedHead.load(ordering: .acquiring) != -1 else { return }
    _ = serialized {
      while true {
        let slot = footprintChangedHead.load(ordering: .relaxed)
        guard slot != -1 else { return }
        footprintChangedHead.store(spaceRecords[slot].footprintChangedNext, ordering: .relaxed)
        spaceRecords[slot].footprintChanged = false
        spaceRecords[slot].footprintChangedNext = -1
        gate.lock()
        let known = spaceRecords[slot].state != AddressSpaceRecord.free
        let generation = spaceRecords[slot].generation
        gate.unlock()
        if known { visit(slot, UInt64(generation) << 32 | UInt64(slot + 1), footprintBytes(slot)) }
      }
    }
  }

  // MARK: User-copy memory tags

  /// Validate the logical memory tags of every user granule `[pointer,
  /// pointer + length)` touches before a kernel copy moves any byte. The
  /// virtual lookup uses the architecturally untagged address; the expected
  /// allocation tag is the low four bits of the pointer's top byte, matching
  /// aarch64's logical tag field. Every mapping crossed by the copy is
  /// resolved through complete backing ownership first, so a compressed,
  /// swapped or demand-zero page is validated against its restored resident
  /// tag metadata rather than being failed merely because its backing was
  /// cold. The scan is exact: partial granules validate their backing
  /// granule, a hole or wrong permission fails, and file backing whose tags
  /// are not logically present fails closed. The work is the copy's pages.
  ///
  /// `write` is true for a kernel-to-user copy and false for user-to-kernel;
  /// it both enforces the mapping permission and makes resolution provide a
  /// private writable frame where copy-on-write requires one. False also
  /// covers an absent or torn-down address space and unwired backing
  /// ownership. This entry serializes itself, so it may be called from a
  /// machine copy primitive as well as inside a memory call's existing
  /// serialization.
  @_semantics("tarwin.context.sleepable")
  public func userCopyTagsValid(
    slot: Int, pointer: UInt64, length: Int, write: Bool
  ) -> Bool {
    guard length >= 0 else { return false }
    if length == 0 { return true }
    let valid: Bool? = serialized {
      guard slot >= 0, slot < spaceRecords.count else { return false }
      gate.lock()
      let live = spaceRecords[slot].state == AddressSpaceRecord.live
      gate.unlock()
      guard live else { return false }

      let pageBytes = UInt64(memory.objects.pageSize)
      guard pageBytes != 0 else { return false }
      // Backing cannot change inside this serialization, so resolution is
      // once for each object page rather than once for every 16-byte granule.
      var resolvedObject: MemoryObjectHandle? = nil
      var resolvedPage = -1
      return TarwinMM.userCopyTagsValid(pointer: UInt(pointer), length: length) { granule in
        guard let mapping = spaces[slot].lookup(granule, write: write, execute: false)
        else { return nil }
        let objectPageWide = mapping.objectOffset / pageBytes
        let granuleWide = (mapping.objectOffset % pageBytes) / UInt64(HeapTags.granuleBytes)
        guard objectPageWide <= UInt64(Int.max), granuleWide <= UInt64(Int.max)
        else { return nil }
        let objectPage = Int(objectPageWide)
        if mapping.object != resolvedObject || objectPage != resolvedPage {
          guard let resolution = memory.resolveFault(
            mapping.object, page: objectPage, writable: write
          ), resolution != .exception else { return nil }
          resolvedObject = mapping.object
          resolvedPage = objectPage
        }
        return memory.objects.memoryTag(
          mapping.object, page: objectPage, granule: Int(granuleWide))
      }
    }
    return valid ?? false
  }

  // MARK: Translations

  /// Collect every live address space's hardware access and write evidence
  /// into the object space and re-arm it for the next epoch. Access evidence
  /// feeds frame aging immediately before `MemoryComposition.ageMemoryColdness`;
  /// write evidence is the same scan's dirty ownership, so a clean tracked
  /// leaf stays clean while a machine-observed write reaches file writeback
  /// or frame state before any revocation can erase it. False when the caller
  /// cannot hold the memory lock or any address space's tables refuse the
  /// scan; the epoch is skipped then rather than aging memory blind.
  @_semantics("tarwin.context.sleepable")
  public func collectMemoryAccesses<Translations: KernelAddressTranslations>(
    translations: Translations
  ) -> Bool {
    let complete: Bool? = serialized {
      var complete = true
      var probes = 0
      var slot = spaceScanHead.load(ordering: .acquiring)
      while slot != -1 {
        gate.lock()
        let live = spaceRecords[slot].state == AddressSpaceRecord.live
        let next = spaceRecords[slot].scanNext
        gate.unlock()
        probes += 1
        if live {
          switch translations.collectEvidence(slot: slot, objects: memory.objects, addressSpace: spaces[slot]) {
          case .done, .unchanged:
            break
          case .noMemory, .invalid, .refused:
            complete = false
          }
        }
        slot = next
      }
      accessCollectionProbes.store(probes, ordering: .relaxed)
      return complete
    }
    return complete ?? false
  }

  /// Invalidate the device translation caches of every binding of the
  /// process whose address space is in `slot`, for `[base, base + size)`.
  /// Section 13.12's "with the same permissions": a device bound to the
  /// process's page tables must not keep an access the processor no longer
  /// has, and a frame being reclaimed must not be written through a stale
  /// device translation while it serves another owner. The work is the
  /// process's own bindings. False when one invalidation was refused, which
  /// fails the revocation exactly as a table refusal does. Inside
  /// `serialized`; the enumeration is empty, and costs nothing, in a kernel
  /// without shared-virtual storage.
  // Invariant: the memory lock makes the binding storage exclusive.
  @_semantics("tarwin.context.any")
  public func revokeDeviceTranslations(
    slot: Int, base: UInt64, size: UInt64,
    invalidate: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> Bool {
    let deviceBindingCount = unsafe deviceBindingStorage.count
    guard slot >= 0, slot < spaceRecords.count, deviceBindingCount != 0 else { return true }
    gate.lock()
    let generation = spaceRecords[slot].generation
    gate.unlock()
    let process = UInt64(generation) << 32 | UInt64(slot + 1)
    var complete = true
    let table = unsafe SharedVirtualAddressingTable(
      continuing: deviceBindingStorage, index: deviceBindingIndex)
    _ = table.forEachActiveBinding(process: process) { device, pasid in
      if !invalidate(device, pasid, base, size) { complete = false }
    }
    return complete
  }

  /// Take translations of `[base, base + size)` of the address space in
  /// `slot` off the processors and off every device bound to its tables.
  /// Inside `serialized`.
  @_semantics("tarwin.context.any")
  public func revokeRangeTranslations<T: KernelAddressTranslations>(
    slot: Int, base: UInt64, size: UInt64, revocation: TranslationRevocation, translations: T,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> Bool {
    if revocation != .execute,
      !translations.consumeDirtyEvidence(
        slot: slot, base: base, size: size, objects: unsafe composition.pointee.objects,  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and the access is of its own live state.
        addressSpace: spaces[slot])
    {
      syncTranslationTableMemory(slot: slot, translations: translations)
      return false
    }
    let cpu =
      switch revocation {
      case .all: translations.remove(slot: slot, base: base, size: size)
      case .write: translations.revokeWrite(slot: slot, base: base, size: size)
      case .execute: translations.revokeExecute(slot: slot, base: base, size: size)
      case .writeOrExecute: translations.revokeWriteOrExecute(slot: slot, base: base, size: size)
      }
    // A removal can merge translations and return now-empty tables; even a
    // refused partial edit can have released some. Republish the exact
    // table-memory term before any device or backing decision consumes it.
    syncTranslationTableMemory(slot: slot, translations: translations)
    let device = revokeDeviceTranslations(
      slot: slot, base: base, size: size, invalidate: invalidateDevice)
    return cpu && device
  }

  /// Take translations of the frames behind `pageRange` of `object` out of
  /// every address space, through every object that shares those frames
  /// (section 13.6), and out of every device bound to such an address
  /// space's tables (section 13.12). When `director` is supplied, each
  /// successful mapping edit also drops or narrows the exact directed
  /// reverse-index consumers before the backing mutation that called here.
  /// The work is the address spaces that
  /// map those objects and, in each, the mappings of the object: never
  /// every address space. False when some table or device invalidation
  /// refused; translations already revoked stay revoked, which only costs
  /// their owners a fault. Inside `serialized`.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.any")
  public func revokeTranslations<T: KernelAddressTranslations>(
    _ revocation: TranslationRevocation, of object: MemoryObjectHandle, pageRange: Range<Int>,
    translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> Bool {
    var complete = true
    let page = UInt64(unsafe composition.pointee.objects.pageSize)
    let known = unsafe composition.pointee.objects.forEachFrameSharer(of: object, pageRange: pageRange) {
      sharer, pages in
      var at = objectHeads[objectBucket(sharer)]
      while at != -1 {
        if shares[at].object == sharer {
          let slot = shares[at].space
          spaces[slot].forEachMapping(
            of: sharer, offset: UInt64(pages.lowerBound) * page, length: UInt64(pages.count) * page
          ) { base, size in
            let done = revokeRangeTranslations(
              slot: slot, base: base, size: size, revocation: revocation,
              translations: translations, invalidateDevice: invalidateDevice)
            if done, let director = unsafe director {
              unsafe noteRangeTranslationsRevoked(
                slot: slot, base: base, size: size, revocation: revocation,
                director: director.pointee)
            } else if !done {
              complete = false
            }
          }
        }
        at = shares[at].objectNext
      }
    }
    return known && complete
  }

  /// The exact section 13.5 mapping and backing snapshot of one user address,
  /// taken in the memory owner's serialization for the virtual-memory fault
  /// coordinator. The answer joins the live address-space mapping, guard
  /// classification and mapping epoch with the object space's typed backing
  /// identity in one instant; nil only when `map` names no live address space
  /// or the caller is not a thread that may sleep. A fault transaction that
  /// leaves the lock for backing I/O must plan from this snapshot rather than
  /// from independent mapping and backing reads taken at different times.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func faultLookup(at address: UInt64, in map: UInt64) -> VirtMappingLookup? {
    let lookup: VirtMappingLookup?? = serialized {
      guard let slot = slot(ofAddressSpace: map) else { return nil }
      return unsafe virtMemoryFaultLookup(
        at: address, in: spaces[slot], objects: composition.pointee.objects)
    }
    return lookup ?? nil
  }

  /// Section 13.5: resolve a page fault taken by a thread of the process
  /// over address space `map`, and publish the translation it needs. The
  /// trap handler acts on the disposition alone. It takes the memory lock,
  /// which the faulting thread may already hold (a user copy made inside a
  /// Memory call), and may wait for a pager or for swap. `preferredNode` is
  /// the faulting thread's first-touch memory node when the trap handler can
  /// prove it directly; otherwise `firstTouchCPU` is the logical processor
  /// the faulting thread is executing on and the memory owner derives the
  /// node from immutable firmware topology inside this serialization.
  /// Backing restoration falls back outward by firmware distance.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised and its providers' storage is pinned with it; the memory lock
  // makes the accesses exclusive.
  @_semantics("tarwin.context.sleepable")
  public func pageFault<T: KernelAddressTranslations>(
    _ fault: PageFault, in map: UInt64, translations: T,
    fileReadAhead: FileReadAheadContext? = nil, preferredNode: Int? = nil,
    firstTouchCPU: Int? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> PageFaultDisposition {
    // Kernel memory is wired and kernel code reaches user memory through
    // the copy routines only: nothing to resolve, and no lock to take
    // where the fault may have been raised.
    if fault.origin == .kernel {
      return .kernelPanic(
        fault.address < UInt64(1) << UInt64(userBits) ? .userAddressOutsideCopy : .kernelAddress)
    }
    let failure = PageFaultException(kind: .backingFailure, address: fault.address)
    let unmapped = PageFaultException(kind: .pageNotMapped, address: fault.address)
    let disposition: PageFaultDisposition? = serialized {
      guard let slot = slot(ofAddressSpace: map) else {
        return fault.origin == .user ? .exception(unmapped) : .copyFault(unmapped)
      }
      // A composition that owns no backing cannot supply a page.
      guard let providers = unsafe composition.pointee.backingProviders else {
        return fault.origin == .user ? .exception(failure) : .copyFault(failure)
      }
      // An already-present dirty-tracked leaf explains some architecture
      // accounting faults without any backing resolution. Consume exactly
      // that transition first; otherwise resolving the fault would republish
      // the same clean leaf and the write would fault forever.
      switch translations.consumeAccessDirtyFault(
        slot: slot, fault: fault, objects: unsafe composition.pointee.objects,
        addressSpace: spaces[slot])
      {
      case .done:
        syncTranslationTableMemory(slot: slot, translations: translations)
        return .resume
      case .unchanged:
        break
      case .noMemory, .invalid, .refused:
        return .tablesRefused
      }
      // A write that copies a shared frame gives the page a new frame:
      // every other translation of the page, in this address space and
      // the others, still names the old one and goes first.
      if fault.access == .write, fault.cause != .tagCheck,
        let info = spaces[slot].queryMapping(fault.address)
      {
        let size = UInt64(unsafe composition.pointee.objects.pageSize)
        let page = Int((fault.address - info.base + info.objectOffset) / size)
        if unsafe composition.pointee.objects.faultBacking(info.object, page: page) == .copyOnWrite,
          !(unsafe revokeTranslations(
            .all, of: info.object, pageRange: page..<page + 1, translations: translations,
            invalidateDevice: invalidateDevice))
        {
          return .tablesRefused
        }
      }
      var attemptNode = preferredNode
      if attemptNode == nil, let firstTouchCPU {
        attemptNode = unsafe composition.pointee.objects.allocationNode(forCPU: firstTouchCPU)  // Invariant: composition is the pinned kernel memory composition, alive for the whole kernel lifetime, and this immutable topology lookup is under memory serialization.
      }
      let outcome = unsafe spaces[slot].handlePageFault(
        fault, space: composition.pointee.objects, frameScratch: providers.frameScratch,
        compressedPool: &providers.compressedPool.pointee,
        ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
        swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
        nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
        unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
        fileReadAhead: fileReadAhead, preferredNode: attemptNode,
        writableTranslationsTrackDirty: providers.writableTranslationsTrackDirty,
        compressedPools: providers.compressedPools)
      // The fault path resolves through the address-space layer directly, so
      // republish the pool's constant-time absolute accounting here rather
      // than letting restoration be the one compressed-pool mutation the
      // directory never hears about. Publication is harmless when the fault
      // did not touch compressed backing.
      unsafe composition.pointee.republishCompressedPoolAccounting()
      let disposition = unsafe translations.settle(slot: slot, outcome, objects: composition.pointee.objects)
      // Publishing this fault may have allocated intermediate tables even
      // when the backing was already resident or shared, a change no
      // object-page footprint delta can represent.
      syncTranslationTableMemory(slot: slot, translations: translations)
      return disposition
    }
    // A fault taken where the scheduler cannot put the thread to sleep
    // (interrupts off, a spin lock held) cannot be resolved there.
    return disposition
      ?? (fault.origin == .user ? .exception(failure) : .copyFault(failure))
  }

  /// Section 13.10.3: one step of reclamation under memory pressure, with
  /// the translations of each page taken out of every address space before
  /// its frame is. nil when the composition owns no backing, or the caller
  /// is not a thread that may sleep; neither is reclamation exhaustion. When
  /// `pressure` is present, the completed serialized step is sampled for a
  /// free-memory threshold crossing.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock; a non-nil `pressure` is pinned for the
  // kernel lifetime by the composition.
  @_semantics("tarwin.context.sleepable")
  public func reclaimStep<T: KernelAddressTranslations>(
    device: SwapDeviceClass, coldThreshold: UInt8, translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil
  ) -> ReclaimMechanism? {
    unsafe reclaimStep(
      device: device, compressionColdThreshold: coldThreshold, swapColdThreshold: coldThreshold,
      translations: translations, director: director, invalidateDevice: invalidateDevice,
      pressure: pressure)
  }

  /// The translating composition's step with the exact age boundaries of
  /// resident compression and compressed-block swap. Compression coldness is
  /// not swap coldness: section 13.7 writes out only the coldest compressed
  /// segments, so giving both mechanisms the compression boundary would
  /// write memory out long before its policy class. When `director` is
  /// supplied, every translation the step withdraws retires its directed
  /// reverse-index consumer inside the same serialized reclaim operation.
  // Invariant: as for the uniform-threshold step above.
  @_semantics("tarwin.context.sleepable")
  public func reclaimStep<T: KernelAddressTranslations>(
    device: SwapDeviceClass, compressionColdThreshold: UInt8, swapColdThreshold: UInt8,
    translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil
  ) -> ReclaimMechanism? {
    let step: ReclaimMechanism?? = serialized {
      unsafe composition.pointee.reclaimStep(
        device: device, compressionColdThreshold: compressionColdThreshold,
        swapColdThreshold: swapColdThreshold
      ) {
        object, pages in
        unsafe revokeTranslations(
          .all, of: object, pageRange: pages, translations: translations,
          director: director, invalidateDevice: invalidateDevice)
      }
    }
    // Purge, compression and clean-file eviction are upward free-memory
    // edges; swap and restoration work inside the same serialized attempt
    // can allocate as well. Sampling here keeps manual reclamation on the
    // same threshold baseline as the pressure thread's own pass.
    if step != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: `pressure` is the composition's pinned pressure object, alive for the kernel lifetime; the sample itself serializes with memory ownership.
    }
    return step ?? nil
  }

  /// Evacuate one ordinary resident object-space frame slot (not a physical
  /// address; the platform memory owner performs that conversion) for
  /// memory-health retirement (section 18.5). The memory object layer copies
  /// bytes, tags and backing metadata exactly once; this composition supplies the required proof that
  /// neither a processor nor a device can still translate the old frame by
  /// applying the same all-consumer, object-sharer revocation protocol used
  /// before compression or purge. CPU table removal and device/IOMMU
  /// invalidation both have to succeed before ownership moves.
  ///
  /// Nil means the composition owns no backing or the caller cannot sleep.
  /// `.revocationRefused`, `.pinned` and `.noMemory` leave object ownership
  /// unchanged; translations already revoked are restored only by later
  /// faults. `.moved` means the source slot has been permanently withdrawn in
  /// the object frame pool, so the platform health monitor may retire the
  /// physical page without racing reuse. When `pressure` is present, the
  /// completed serialized evacuation attempt is sampled for a free-memory
  /// threshold crossing because retirement permanently removes ordinary
  /// inventory.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock; a non-nil `pressure` is pinned for the
  // kernel lifetime by the composition.
  @_semantics("tarwin.context.sleepable")
  public func evacuateResidentFrameForRetirement<T: KernelAddressTranslations>(
    _ frame: Int, translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil
  ) -> ResidentFrameEvacuation? {
    let result: ResidentFrameEvacuation?? = serialized {
      unsafe composition.pointee.objects.evacuateResidentFrameForRetirement(frame) {
        object, pages in
        unsafe revokeTranslations(
          .all, of: object, pageRange: pages, translations: translations,
          director: director, invalidateDevice: invalidateDevice)
      }
    }
    // A successful health evacuation retires the source frame from the
    // ordinary inventory even though its bytes moved to another frame. That
    // permanent loss is a downward free-memory edge and belongs to the same
    // threshold observation discipline as allocation.
    if result != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: as for `reclaimStep`.
    }
    return result ?? nil
  }

  /// Add every live address space mapping `page` of `owner` to the victim
  /// list of one memory-error pass. `owner` is a backing object entry that
  /// names the failed frame; shared slices over it are windows of the same
  /// backing and must count as mappings too. The object-share index bounds
  /// the walk to objects sharing this frame and the address spaces mapping
  /// those objects; victim deduplication is the per-pass stamp, never a scan
  /// of victims already collected. Inside `serialized`.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock; victim storage is caller-owned and has
  // one slot per address-space slot, proved by the public operation.
  @_semantics("tarwin.context.any")
  private func noteMemoryErrorVictims(
    of owner: MemoryObjectHandle, page: Int, stamp: UInt64,
    victims: UnsafeMutableBufferPointer<UInt64>, count: inout Int
  ) {
    let size = UInt64(unsafe composition.pointee.objects.pageSize)
    unsafe composition.pointee.objects.forEachFrameSharer(of: owner, pageRange: page..<page + 1) {
      sharer, pages in
      var at = objectHeads[objectBucket(sharer)]
      while at != -1 {
        let space = shares[at].space
        if shares[at].object == sharer,
          space >= 0, space < spaceRecords.count,
          spaceRecords[space].memoryErrorStamp != stamp,
          spaces[space].objectRangeIsMapped(
            sharer, offset: UInt64(pages.lowerBound) * size, length: UInt64(pages.count) * size)
        {
          gate.lock()
          let live = spaceRecords[space].state == AddressSpaceRecord.live
          let generation = spaceRecords[space].generation
          gate.unlock()
          if live, count < victims.count {
            spaceRecords[space].memoryErrorStamp = stamp
            unsafe victims[count] = UInt64(generation) << 32 | UInt64(space + 1)
            count += 1
          }
        }
        at = shares[at].objectNext
      }
    }
  }

  /// Retire one user RAM frame after an uncorrectable memory error and
  /// terminate every process that mapped it (Tarwin section 18.5). `frame`
  /// is the object-space frame slot and `physicalPage` the physical address
  /// of that slot; the platform memory owner supplies both halves of the
  /// same conversion. `victims` must have one slot for every address-space
  /// slot of this memory space. Requiring that fixed capacity up front is
  /// deliberate: victim collection cannot allocate, and an operation that
  /// cannot name every process it must terminate must not begin.
  ///
  /// The memory lock first collects the exact mapping victims, revokes every
  /// processor and device translation of every backing owner, marks the
  /// backing failed and permanently retires the frame. Only after that lock
  /// is released does this operation call `terminateVictim` once for each
  /// generation-qualified address-space name. Termination therefore cannot
  /// invert memory and process lifetime locks. The callback answers false
  /// when the exact process generation has already ended or is already
  /// terminating; it owns the `Crashed` termination and the section 28.4
  /// crash report whose cause is `MemoryError` and whose evidence names
  /// `physicalPage`.
  ///
  /// Nil means the caller cannot enter the memory lock. Refusals before
  /// `.retired` do not invoke the termination callback. `.alreadyRetired`
  /// suppresses repeat victim reports for the same failure edge. A process
  /// that maps the already failed object later is not retroactively killed
  /// by this operation; its access fails as backing failure rather than
  /// receiving fabricated zero, file or stale bytes.
  // Invariant: as for `evacuateResidentFrameForRetirement`; victim storage
  // is the caller's for the whole operation and is written only inside its
  // count capacity.
  @_semantics("tarwin.context.sleepable")
  public func retireUncorrectableUserFrame<T: KernelAddressTranslations>(
    _ frame: Int, physicalPage: UInt64,
    victims: UnsafeMutableBufferPointer<UInt64>, translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    terminateVictim: (UInt64, UInt64) -> Bool
  ) -> KernelMemoryErrorRetirement? {
    guard victims.count >= spaceRecords.count else { return .insufficientVictimStorage }
    var victimCount = 0
    let result: ResidentFrameFailure? = serialized {
      var stamp = memoryErrorPass.wrappingAdd(1, ordering: .relaxed).newValue
      if stamp == 0 { stamp = memoryErrorPass.wrappingAdd(1, ordering: .relaxed).newValue }
      return unsafe composition.pointee.objects.failResidentFrameForUncorrectableError(
        frame,
        revokeTranslations: { object, pages in
          unsafe revokeTranslations(
            .all, of: object, pageRange: pages, translations: translations,
            director: director, invalidateDevice: invalidateDevice)
        },
        visitOwner: { object, page in
          unsafe noteMemoryErrorVictims(
            of: object, page: page, stamp: stamp, victims: victims, count: &victimCount)
        })
    }
    guard let failure = result else { return nil }
    switch failure {
    case .notResident:
      return .notUserMemory
    case .inconsistentOwnership:
      return .inconsistentOwnership
    case .revocationRefused:
      return .revocationRefused
    case .alreadyFailed(_):
      return .alreadyRetired
    case .failed(let owners):
      for index in 0..<victimCount {
        _ = terminateVictim(unsafe victims[index], physicalPage)
      }
      return .retired(owners: owners, victims: victimCount)
    }
  }

  /// The object and page behind `address` in the address space `map`
  /// names: what a driver pins before a device reads or writes a user
  /// buffer. nil when no mapping covers the address, `map` names no live
  /// address space, or the caller is not a thread that may sleep.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func mappedPage(at address: UInt64, in map: UInt64) -> (object: MemoryObjectHandle, page: Int)? {
    let found: (object: MemoryObjectHandle, page: Int)?? = serialized {
      guard let slot = slot(ofAddressSpace: map), let info = spaces[slot].queryMapping(address)
      else { return nil }
      let size = UInt64(unsafe composition.pointee.objects.pageSize)
      return (info.object, Int((address - info.base + info.objectOffset) / size))
    }
    return found ?? nil
  }

  /// Pin `pageRange` of `object` for a device, as `MemoryComposition.pinObject`
  /// does, in a kernel that publishes translations. A device may write the
  /// pinned frames, so a page that shares its frame with a snapshot gets a
  /// frame of its own; the translations of the frame it leaves go out of
  /// every address space first, and the next fault publishes the pinned one.
  /// A directed composition passes its pinned director so those removals
  /// retire the same reverse-index consumers in the memory-owner operation.
  /// False when the pin is refused, the tables refuse, or the caller is not
  /// a thread that may sleep; nothing is pinned then. The work is the pages
  /// pinned and the address spaces that map the ones copied. Backing
  /// materialized or restored for the pin is first touch by the thread that
  /// performs the admission; `firstTouchCPU` is the machine's current-CPU
  /// evidence for that thread where firmware topology is installed. When
  /// `pressure` is present, the completed serialized pin attempt is sampled for a
  /// free-memory threshold crossing because restoration for pinning is
  /// backing allocation even when a later refusal retains no pin.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock; a non-nil `pressure` is pinned for the
  // kernel lifetime by the composition.
  @_semantics("tarwin.context.sleepable")
  public func pinObject<T: KernelAddressTranslations>(
    _ object: MemoryObjectHandle, pageRange: Range<Int>, translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil,
    firstTouchCPU: Int? = nil
  ) -> Bool {
    let pinned: Bool? = serialized {
      var page = pageRange.lowerBound
      while page < pageRange.upperBound {
        if unsafe composition.pointee.objects.faultBacking(object, page: page) == .copyOnWrite,
          !(unsafe revokeTranslations(
            .all, of: object, pageRange: page..<page + 1, translations: translations,
            director: director, invalidateDevice: invalidateDevice))
        {
          return false
        }
        page += 1
      }
      var allocationNode: Int? = nil
      if let firstTouchCPU {
        allocationNode = unsafe composition.pointee.objects.allocationNode(forCPU: firstTouchCPU)  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime; topology is immutable state read under the memory lock.
      }
      // Demand-zero materialization and backing restoration for the pin are
      // first touch by the thread performing this device-admission operation.
      return unsafe composition.pointee.objects.withAllocationNode(allocationNode) {
        unsafe composition.pointee.pinObject(object, pageRange: pageRange)  // Invariant: as above; the pin is of live object state under the memory lock.
      }
    }
    if pinned != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: `pressure` is the composition's pinned pressure object, alive for the kernel lifetime; the sample itself serializes with memory ownership.
    }
    return pinned ?? false
  }

  /// Pin `pageRange` of `object` for a device and publish the exact frames
  /// the pin made stable in one serialized memory-owner operation (sections
  /// 13.3 and 13.5). The pin contract is `pinObject`'s own: writable backing
  /// is required, compressed, swapped and file backing is restored or
  /// upgraded first, and every copy-on-write page loses its old translations
  /// through every processor and bound device before it is separated. What
  /// this operation adds is the device owner's frame evidence without a
  /// second memory-owner transition: `output` must have exactly one element
  /// for each page, and success writes every element exactly once with the
  /// resident frame or cache lease the same pin holds. A `.frame` location
  /// is an object-space frame index whose physical base belongs to the
  /// platform owner; a `.lease` location is already the lease's physical
  /// byte address.
  ///
  /// False writes no element and leaves no pin behind: the object or range
  /// is stale or malformed, the output count is not the exact page count,
  /// writing the backing is not permitted, a translation or device
  /// invalidation refuses the copy-on-write withdrawal, backing cannot be
  /// restored or pinned, or a page the pin succeeded for has no publishable
  /// frame. The last case rolls the whole pin back before answering rather
  /// than letting a device program partial ownership. Backing materialized
  /// or restored for the pin is first touch by the admitting thread, whose
  /// current processor is `firstTouchCPU` when the machine can supply it.
  /// The caller still releases a successful pin through `unpinObject` exactly
  /// once after its device translations and writes are drained. When `pressure` is present,
  /// the completed serialized pin attempt is sampled for a free-memory
  /// threshold crossing because restoration for pinning is backing allocation
  /// even when a later refusal publishes no frame.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock. `output` is caller-pinned storage valid
  // for its whole count and not aliased with the object bytes being pinned; a
  // non-nil `pressure` is pinned for the kernel lifetime by the composition.
  @_semantics("tarwin.context.sleepable")
  public func pinObject<T: KernelAddressTranslations>(
    _ object: MemoryObjectHandle, pageRange: Range<Int>,
    into output: UnsafeMutableBufferPointer<TranslationFrame>,
    translations: T,
    director: UnsafePointer<VirtFaultDirector>? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool,
    pressure: UnsafePointer<KernelMemoryPressure<Lock>>? = nil,
    firstTouchCPU: Int? = nil
  ) -> Bool {
    guard pageRange.lowerBound >= 0, pageRange.lowerBound < pageRange.upperBound,
      output.count == pageRange.upperBound - pageRange.lowerBound
    else { return false }
    let pinned: Bool? = serialized {
      guard let info = unsafe composition.pointee.objects.info(object),  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime, and the access is of its own live state.
        pageRange.upperBound <= info.pages
      else { return false }
      var page = pageRange.lowerBound
      while page < pageRange.upperBound {
        if unsafe composition.pointee.objects.faultBacking(object, page: page) == .copyOnWrite,
          !(unsafe revokeTranslations(
            .all, of: object, pageRange: page..<page + 1, translations: translations,
            director: director, invalidateDevice: invalidateDevice))
        {
          return false
        }
        page += 1
      }
      var allocationNode: Int? = nil
      if let firstTouchCPU {
        allocationNode = unsafe composition.pointee.objects.allocationNode(forCPU: firstTouchCPU)  // Invariant: as above; topology is immutable state read under the memory lock.
      }
      // The pin's materialization/restoration is the admitting thread's
      // first touch even though the consumer is a device.
      let pinAcquired = unsafe composition.pointee.objects.withAllocationNode(allocationNode) {
        unsafe composition.pointee.pinObject(object, pageRange: pageRange)  // Invariant: as above; the pin is of live object state under the memory lock.
      }
      guard pinAcquired else { return false }
      // Validate the complete frame set before writing one caller element.
      // Once the pin exists its frames cannot leave under this serialization,
      // so the second pass cannot observe a page the first proved resident.
      page = pageRange.lowerBound
      while page < pageRange.upperBound {
        guard unsafe composition.pointee.objects.translationFrame(object, page: page) != nil  // Invariant: as above.
        else {
          _ = unsafe composition.pointee.objects.unpin(object, pageRange: pageRange)  // Invariant: as above; rollback is exactly the pin acquired above.
          return false
        }
        page += 1
      }
      page = pageRange.lowerBound
      while page < pageRange.upperBound {
        if let frame = unsafe composition.pointee.objects.translationFrame(object, page: page) {  // Invariant: as above.
          unsafe output[page - pageRange.lowerBound] = frame  // Invariant: the output count was validated as exactly the page count, so this index is inside the caller-pinned buffer.
        }
        page += 1
      }
      return true
    }
    if pinned != nil, let pressure = unsafe pressure {
      _ = unsafe pressure.pointee.sampleFreeMemory()  // Invariant: as for the pinning operation above.
    }
    return pinned ?? false
  }

  /// The frame a translation of `page` of `object` would publish now
  /// (section 13.5), as one serialized memory-owner snapshot. A `.frame`
  /// location is an object-space frame index whose physical base belongs to
  /// the memory composition's platform owner; a `.lease` location is already
  /// the cache frame's physical byte address. The answer does not pin
  /// anything: without a pin through `pinObject`, a later fault or reclaim
  /// operation can retire it. Nil when the object or page is stale,
  /// backing is not resident, the caller is not a thread that may
  /// sleep, or the frame was retired after an uncorrectable memory error.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func objectTranslationFrame(
    _ object: MemoryObjectHandle, page: Int
  ) -> TranslationFrame? {
    let frame: TranslationFrame?? = serialized {
      unsafe composition.pointee.objects.translationFrame(object, page: page)  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime, and the access is of its own live state.
    }
    return frame ?? nil
  }

  /// The frames that translations of every page of `pageRange` of `object`
  /// would publish in one serialized memory-owner snapshot (section 13.5).
  /// `output` must have exactly one element for each page; true writes every element
  /// exactly once, with nil where that page had no resident publishable frame
  /// in the same snapshot. The lookup neither pins nor materializes backing,
  /// so entries are stable across later fault or reclaim operations only for
  /// pages the caller has already pinned through `pinObject`. False writes no
  /// element: the object or range is stale or malformed, the output count is
  /// not the exact page count, or the caller is not a thread that may sleep.
  /// Frame locations have the same meaning as `objectTranslationFrame`'s.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock. `output` is caller-pinned storage valid
  // for its whole count and not aliased with the object bytes being examined.
  @_semantics("tarwin.context.sleepable")
  public func objectTranslationFrames(
    _ object: MemoryObjectHandle, pageRange: Range<Int>,
    into output: UnsafeMutableBufferPointer<TranslationFrame?>
  ) -> Bool {
    guard pageRange.lowerBound >= 0, pageRange.lowerBound < pageRange.upperBound,
      output.count == pageRange.upperBound - pageRange.lowerBound
    else { return false }
    let written: Bool? = serialized {
      guard let info = unsafe composition.pointee.objects.info(object),  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime, and the access is of its own live state.
        pageRange.upperBound <= info.pages
      else { return false }
      for page in pageRange {
        unsafe output[page - pageRange.lowerBound] = composition.pointee.objects.translationFrame(  // Invariant: as above; the index is inside the exact-count output validated by the caller contract.
          object, page: page)
      }
      return true
    }
    return written ?? false
  }

  /// The object's kind, exact page count, cache policy, seal, volatile
  /// state and physical base in one serialized memory-owner snapshot
  /// (section 13.3). A device or loader owner validating a pin or a
  /// population range against the object's real geometry answers every
  /// field from the same instant: pairing a page count read before a
  /// resize with a cache policy read after it is exactly the incoherence
  /// the memory owner's serialization exists to prevent. The answer is
  /// evidence only — it neither pins backing nor mutates purgeable state,
  /// and a `volatile` answer is the object's present reclamation class,
  /// not a promise that its contents survive. Nil when the object is
  /// stale or the caller is not a thread that may sleep.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func objectInfo(
    _ object: MemoryObjectHandle
  ) -> (
    kind: MemoryObjectKind, pages: Int, cachePolicy: MemoryCachePolicy, sealed: Bool,
    volatile: Bool, physicalBase: UInt64
  )? {
    typealias Info = (
      kind: MemoryObjectKind, pages: Int, cachePolicy: MemoryCachePolicy, sealed: Bool,
      volatile: Bool, physicalBase: UInt64
    )
    let info: Info?? = serialized {
      guard let snapshot = unsafe composition.pointee.objects.info(object)  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime, and the access is of its own live state.
      else { return nil }
      return (
        kind: snapshot.kind, pages: snapshot.pages, cachePolicy: snapshot.cachePolicy,
        sealed: snapshot.sealed, volatile: snapshot.volatile, physicalBase: snapshot.physicalBase
      )
    }
    return info ?? nil
  }

  /// The exact device-pin admission shape of `pageRange` of `object` in one
  /// serialized memory-owner snapshot (sections 13.3 and 19.4). A DMA owner
  /// must not pair an object size read before a resize, write authority read
  /// before a seal, or backing-kind read before a shared window appears:
  /// those are different instants and can admit memory whose ownership has
  /// already changed. This answer joins the object's page count, whether the
  /// requested page range lies inside it, whether the exact range permits
  /// writing, whether its ultimate backing is device MMIO, the direct
  /// physical-use classification when the object itself is physical, and the
  /// physical-use classification of the backing object a shared window
  /// ultimately names.
  ///
  /// `rangeInObject` is false for an empty, negative-in-origin or truncated
  /// range; `writable` is false then as well, and is also false for sealed
  /// or read-only shared backing because a device may write the pinned
  /// bytes. `deviceMemory` follows aliases to their backing owner and is
  /// true only for MMIO; `physicalUse` is the object's own physical
  /// classification and nil for anonymous, contiguous, file, clone and
  /// shared objects; and `backingPhysicalUse` follows the cache-policy
  /// backing owner, so a shared window of firmware memory still carries the
  /// firmware classification DMA admission must refuse even though it is not
  /// device MMIO. Nil means the object is stale or the caller is
  /// not a thread that may sleep; no admission bit is guessed then. The
  /// answer is evidence only and neither pins nor materializes backing.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func objectDevicePinShape(
    _ object: MemoryObjectHandle, pageRange: Range<Int>
  ) -> (
    pages: Int, rangeInObject: Bool, writable: Bool, deviceMemory: Bool,
    physicalUse: PhysicalMemoryUse?, backingPhysicalUse: PhysicalMemoryUse?
  )? {
    typealias Shape = (
      pages: Int, rangeInObject: Bool, writable: Bool, deviceMemory: Bool,
      physicalUse: PhysicalMemoryUse?, backingPhysicalUse: PhysicalMemoryUse?
    )
    let shape: Shape?? = serialized {
      guard let info = unsafe composition.pointee.objects.info(object)  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime, and the access is of its own live state.
      else { return nil }
      let inObject = pageRange.lowerBound >= 0 && pageRange.lowerBound < pageRange.upperBound
        && pageRange.upperBound <= info.pages
      let backingPhysicalUse: PhysicalMemoryUse?
      if let domain = unsafe composition.pointee.objects.cachePolicyDomain(object) {  // Invariant: as above.
        backingPhysicalUse = unsafe composition.pointee.objects.physicalUse(domain.object)  // Invariant: as above.
      } else {
        backingPhysicalUse = nil
      }
      var writable = false
      if inObject {
        writable = unsafe composition.pointee.objects.permitsWriting(object, pageRange: pageRange)  // Invariant: as above; the range shape was validated in the same serialization.
      }
      return (
        pages: info.pages,
        rangeInObject: inObject,
        writable: writable,
        deviceMemory: unsafe composition.pointee.objects.isDeviceMemory(object),  // Invariant: as above.
        physicalUse: unsafe composition.pointee.objects.physicalUse(object),  // Invariant: as above.
        backingPhysicalUse: backingPhysicalUse
      )
    }
    return shape ?? nil
  }

  /// Release the device-access pins of exactly `pageRange` of `object`
  /// (section 13.3). Release is atomic over the range: if any page is not
  /// pinned, the object is stale or the range is malformed, false answers
  /// before one pin count changes. Success does not move backing, restore a
  /// translation withdrawn for the pin or make the bytes inaccessible; it
  /// only returns the resident frames or file leases to ordinary reclamation
  /// eligibility. The device owner calls this only after its writes are
  /// drained and its device or IOMMU translations of the frames are gone;
  /// those device-ordering operations belong to the device layer, not to
  /// memory ownership. False also when the caller is not a thread that may
  /// sleep.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func unpinObject(_ object: MemoryObjectHandle, pageRange: Range<Int>) -> Bool {
    let unpinned: Bool? = serialized {
      unsafe composition.pointee.objects.unpin(object, pageRange: pageRange)  // Invariant: composition is the pinned kernel memory composition, alive for the kernel lifetime, and the access is of its own live state.
    }
    return unpinned ?? false
  }

  // MARK: Shared virtual addressing (section 13.12)

  /// The exact epoch a device layer stamps on the PRI or ATS requests it
  /// takes for `(device, pasid, process)`, or nil when no active binding
  /// joins them. The lookup and the later fault service are separately
  /// serialized; carrying the epoch in the request is what lets service
  /// reject a request made stale by unbind and rebind in between.
  @_semantics("tarwin.context.sleepable")
  public func devicePageTableEpoch(device: UInt64, pasid: UInt32, process: UInt64) -> UInt64? {
    let deviceBindingCount = unsafe deviceBindingStorage.count  // Invariant: the device binding storage is composition-pinned for the kernel lifetime; the count read is of live state.
    guard deviceBindingCount != 0 else { return nil }
    return serialized {
      let table = unsafe SharedVirtualAddressingTable(  // Invariant: the device binding storage and index are composition-pinned for the kernel lifetime, so the continued veneer reads live state.
        continuing: deviceBindingStorage, index: deviceBindingIndex)
      return table.pageTableEpoch(device: device, pasid: pasid, process: process)
    } ?? nil
  }

  /// Bind the page tables of the process over address space `map` to
  /// `pasid` of `device` (decision MM-232). The binding's process identity
  /// is the address-space name itself: the boot-local, generation-checked
  /// value the memory space gave `adoptAddressSpace`, so a stale binding
  /// can never resolve to a later tenant of the same slot. nil when `map`
  /// names no live address space, the tuple or process is already bound,
  /// the kernel carries no shared-virtual storage, or the caller is not a
  /// thread that may sleep. The device layer publishes the binding to the
  /// IOMMU only after this returns: before it, no device request can be
  /// serviced for the tuple.
  // Invariant: the memory lock makes the binding storage exclusive.
  @_semantics("tarwin.context.sleepable")
  public func bindDeviceMemory(device: UInt64, pasid: UInt32, ofAddressSpace map: UInt64)
    -> SharedVirtualBindingHandle? {
    let deviceBindingCount = unsafe deviceBindingStorage.count
    guard slot(ofAddressSpace: map) != nil, deviceBindingCount != 0 else { return nil }
    return serialized {
      let table = unsafe SharedVirtualAddressingTable(
        continuing: deviceBindingStorage, index: deviceBindingIndex)
      return table.bind(device: device, pasid: pasid, process: map)
    } ?? nil
  }

  /// Release one binding. `invalidate` is the device layer's detach and
  /// invalidation of section 22.1 rule 7 — stop new device page requests,
  /// detach the PASID, invalidate IOMMU and device translations, drain
  /// writes — for the binding's device, PASID and process; the binding
  /// stays usable when it answers false, and nothing is torn down then.
  /// Under the memory lock, so no fault of the binding is being serviced
  /// while it runs.
  @_semantics("tarwin.context.sleepable")
  public func unbindDeviceMemory(
    _ handle: SharedVirtualBindingHandle,
    invalidate: (UInt64, UInt32, UInt64) -> Bool
  ) -> Bool {
    let deviceBindingCount = unsafe deviceBindingStorage.count  // Invariant: the device binding storage is composition-pinned for the kernel lifetime; the count read is of live state.
    guard deviceBindingCount != 0 else { return false }
    return serialized {
      let table = unsafe SharedVirtualAddressingTable(  // Invariant: the device binding storage and index are composition-pinned for the kernel lifetime, so the continued veneer reads live state.
        continuing: deviceBindingStorage, index: deviceBindingIndex)
      return table.unbind(handle, invalidateDevice: invalidate)
    } ?? false
  }

  /// `unbindDeviceMemory` for a kernel whose faults run through the section
  /// 13.5 virt fault director (MM-242). In-flight PRI/ATS faults of both
  /// device consumer kinds of this exact binding are cancelled before the
  /// device layer's detach and invalidation run, so a backing operation
  /// that re-enters afterward can never publish into the PASID being torn
  /// down. Once the binding is gone, both consumers' exact reverse-index
  /// relations are dropped in the same memory-owner serialization; the CPU
  /// companion relations of the shared process table are not touched —
  /// they belong to the processor's own translation lifetime, which
  /// survives the unbind. If the device layer refuses the invalidation the
  /// binding stays usable and no relation is dropped; the cancellation is
  /// harmless because a cancelled transaction simply never publishes and
  /// the device faults again.
  // Invariant: `director` is the pinned coordinator of the kernel's
  // directed fault entries, used only under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func unbindDeviceMemory(
    _ handle: SharedVirtualBindingHandle,
    director: UnsafePointer<VirtFaultDirector>,
    invalidate: (UInt64, UInt32, UInt64) -> Bool
  ) -> Bool {
    let deviceBindingCount = unsafe deviceBindingStorage.count
    guard deviceBindingCount != 0 else { return false }
    return serialized {
      let table = unsafe SharedVirtualAddressingTable(
        continuing: deviceBindingStorage, index: deviceBindingIndex)
      var tornDevice: UInt64 = 0
      var tornPasid: UInt32 = 0
      var tornProcess: UInt64 = 0
      let unbound = table.unbind(handle) { device, pasid, process in
        _ = unsafe director.pointee.cancelFaults(
          consumer: .devicePageRequest(device: device, pasid: pasid, addressSpace: process))
        _ = unsafe director.pointee.cancelFaults(
          consumer: .deviceTranslatedAccess(device: device, pasid: pasid, addressSpace: process))
        tornDevice = device
        tornPasid = pasid
        tornProcess = process
        return invalidate(device, pasid, process)
      }
      if unbound, tornProcess != 0 {
        _ = unsafe director.pointee.dropConsumer(
          .devicePageRequest(device: tornDevice, pasid: tornPasid, addressSpace: tornProcess))
        _ = unsafe director.pointee.dropConsumer(
          .deviceTranslatedAccess(device: tornDevice, pasid: tornPasid, addressSpace: tornProcess))
      }
      return unbound
    } ?? false
  }

  /// One device-fault service attempt. The attempt is nil only when the
  /// caller is not a thread that may sleep. `waitForMemory` distinguishes
  /// backing-frame exhaustion from a permission, binding or backing failure
  /// using the same fault-policy predicate as the processor fault entry.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  func serviceDeviceFaultAttempt<T: KernelAddressTranslations>(
    _ request: DevicePageRequest, translations: T,
    fileReadAhead: FileReadAheadContext? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> DeviceFaultServiceAttempt? {
    serialized {
      guard let slot = slot(ofAddressSpace: request.process),
        let providers = unsafe composition.pointee.backingProviders
      else { return DeviceFaultServiceAttempt(resolution: .exception, waitForMemory: false) }
      let size = UInt64(unsafe composition.pointee.objects.pageSize)
      var needsFrame = false
      var page = 0
      var object: MemoryObjectHandle?
      if let info = spaces[slot].lookup(
        request.address, write: request.write, execute: request.execute)
      {
        page = Int(info.objectOffset / size)
        object = info.object
        needsFrame = unsafe faultNeedsMemoryFrame(
          composition.pointee.objects.faultBacking(info.object, page: page), write: request.write)
      }
      // A device write that copies a shared frame gives the object page a
      // new frame exactly as a processor's write fault does, so every other
      // translation of the page — a processor's or a device's, in this
      // address space and the others — still names the old one and goes
      // first. The permission-validated lookup above is what makes this a
      // write fault's copy; a request the mapping rejects never revokes the
      // old frame. Refusal publishes nothing.
      if request.write, !request.execute, let object,
        unsafe composition.pointee.objects.faultBacking(object, page: page) == .copyOnWrite,
        !(unsafe revokeTranslations(
          .all, of: object, pageRange: page..<page + 1, translations: translations,
          invalidateDevice: invalidateDevice))
      {
        return DeviceFaultServiceAttempt(resolution: .exception, waitForMemory: false)
      }
      let table = unsafe SharedVirtualAddressingTable(
        continuing: deviceBindingStorage, index: deviceBindingIndex)
      let authenticated = request.pageTableEpoch != 0
        && table.pageTableEpoch(device: request.device, pasid: request.pasid, process: request.process)
          == request.pageTableEpoch
      var resolution = unsafe table.serviceFault(
        request, userSpace: spaces[slot], space: composition.pointee.objects,
        frameScratch: providers.frameScratch,
        compressedPool: &providers.compressedPool.pointee,
        ledger: &providers.swapLedger.pointee, key: providers.swapKey.pointee,
        swapInput: providers.swapInput, compressedScratch: providers.compressedScratch,
        nonceScratch: providers.nonceScratch, pinFilePage: providers.pinFilePage,
        unpinFilePage: providers.unpinFilePage, upgradeFilePage: providers.upgradeFilePage,
        fileReadAhead: fileReadAhead, compressedPools: providers.compressedPools)
      if resolution.permission == .mapWritable {
        // This legacy service answers the device context directly rather
        // than publishing through `UserTranslations.publish`, so the CPU-table
        // publication path is not there to account the write authority being
        // granted. Device writes are not guaranteed to update processor leaf
        // dirty evidence even when an IOMMU walks shared tables; the writable
        // answer itself is the write observation. The request's translation
        // grant is one base page, so exactly that logical page is accounted.
        guard let object,
          unsafe composition.pointee.objects.noteWrite(object, page: page)
        else {
          resolution = .exception
          unsafe composition.pointee.republishCompressedPoolAccounting()
          return DeviceFaultServiceAttempt(resolution: resolution, waitForMemory: false)
        }
      }
      // Device-fault service uses the same direct address-space backing path
      // as a processor fault. Republish absolute compressed-pool accounting
      // after restoration or copy-on-write materialization, whether or not
      // this particular request touched compressed storage.
      unsafe composition.pointee.republishCompressedPoolAccounting()
      let noFreeFrames = unsafe composition.pointee.objects.freeOrdinaryPages() == 0
      return DeviceFaultServiceAttempt(
        resolution: resolution,
        waitForMemory: resolution.permission == .exception && authenticated && needsFrame
          && noFreeFrames)
    }
  }

  /// Service a device page request (PRI or ATS) exactly as a CPU fault of
  /// the bound process: the backing is restored — decompressed, swapped
  /// in, copied on write — and the answer is the translation permission
  /// the device context may publish, never more than the process's own
  /// mapping allows. `.exception` for a tuple bound to nothing, a process
  /// the binding does not name, an unmapped address or backing that
  /// cannot be restored; nil when the caller is not a thread that may
  /// sleep. The address space named in the binding must still be live: a
  /// stale binding of a dead process is never serviced.
  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock.
  @_semantics("tarwin.context.sleepable")
  public func serviceDeviceFault<T: KernelAddressTranslations>(
    _ request: DevicePageRequest, translations: T,
    fileReadAhead: FileReadAheadContext? = nil,
    invalidateDevice: (UInt64, UInt32, UInt64, UInt64) -> Bool
  ) -> ObjectFaultResolution? {
    serviceDeviceFaultAttempt(
      request, translations: translations, fileReadAhead: fileReadAhead,
      invalidateDevice: invalidateDevice)?.resolution
  }

  // MARK: Teardown

  /// Take down what `destroy` and `releaseAddressSpace` queued in the pinned
  /// space at `space`. Called at the start of every Memory call and by the
  /// kernel's reclaim thread; it takes the memory lock, so the caller is a
  /// thread that may sleep. `machine` receives the storage of each address
  /// space taken down.
  // Invariant: `space` is the pinned memory space, the caller's promise.
  @_semantics("tarwin.context.sleepable")
  public static func settle<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace>, machine: M
  ) where M.MemoryLock == Lock {
    guard
      unsafe space.pointee.pending.load(ordering: .acquiring) != 0
        || space.pointee.pendingSpaces.load(ordering: .acquiring) != 0
    else { return }
    let settled: Void? = unsafe space.pointee.serialized {
      unsafe space.pointee.settleAddressSpaces(at: space, machine: machine, director: nil)
      unsafe space.pointee.settleObjects()
    }
    // Retiring a dead address space can return its whole backing inventory.
    // The machine's pressure object observes that upward edge here as well
    // as through a Memory call that happened to settle a process.
    if settled != nil { sampleFreeMemoryPressure(machine) }
  }

  /// `settle` for a kernel whose faults run through the section 13.5 virt
  /// fault director. `director` is the pinned coordinator the kernel's
  /// directed fault entries use. Before one dying address space's tables
  /// are torn down, every in-flight fault of its CPU consumer and of every
  /// device consumer bound to it is cancelled, so a backing operation that
  /// re-enters after teardown can never publish a translation into storage
  /// being reused; after the wholesale CPU invalidation and each device
  /// binding's invalidation, the consumer's exact reverse-index relations
  /// are dropped with the same serialization as the table edits (MM-242).
  // Invariant: `director` is pinned for the call and used only under the
  // memory lock, the same serialization directed fault service runs in.
  @_semantics("tarwin.context.sleepable")
  public static func settleDirected<M: MemoryCallMachine>(
    _ space: UnsafePointer<KernelMemorySpace>, machine: M,
    director: UnsafePointer<VirtFaultDirector>
  ) where M.MemoryLock == Lock {
    guard
      unsafe space.pointee.pending.load(ordering: .acquiring) != 0
        || space.pointee.pendingSpaces.load(ordering: .acquiring) != 0
    else { return }
    let settled: Void? = unsafe space.pointee.serialized {
      unsafe space.pointee.settleAddressSpaces(at: space, machine: machine, director: director)
      unsafe space.pointee.settleObjects()
    }
    // Directed teardown frees the same backing inventory as the undirected
    // settle path; cancellation and reverse-index retirement do not change
    // that free-memory threshold edge.
    if settled != nil { sampleFreeMemoryPressure(machine) }
  }

  // Invariant: `composition` is the pinned composition the initializer was
  // promised, under the memory lock; a queued header is read after its last
  // reference went and before its slot is recycled.
  private func settleObjects() {
    var any = false
    while true {
      gate.lock()
      let slot = workHead.load(ordering: .relaxed)
      if slot != -1 { workHead.store(records[slot].next, ordering: .relaxed) }
      gate.unlock()
      guard slot != -1 else { break }
      // The binding stays while mappings or shared slices still need the
      // pages; it is reclaimed when the last of them goes.
      unsafe composition.pointee.retireBinding(headers[slot].koid)
      any = true
      gate.lock()
      records[slot].next = retiredHead.load(ordering: .relaxed)
      retiredHead.store(slot, ordering: .relaxed)
      gate.unlock()
      retired.wrappingAdd(1, ordering: .releasing)
      live.wrappingSubtract(1, ordering: .relaxed)
      pending.wrappingSubtract(1, ordering: .releasing)
    }
    guard any else { return }
    unsafe composition.pointee.reclaimRetiredBindings {
      unsafe composition.pointee.destroyObject($0)
    }
  }

  // Invariant: The slot was taken off the work chain by this thread, so the
  // address space and its storage are this thread's alone.
  private func settleAddressSpaces<M: MemoryCallMachine>(
    at pointer: UnsafePointer<KernelMemorySpace>, machine: M,
    director: UnsafePointer<VirtFaultDirector>?
  ) where M.MemoryLock == Lock {
    while true {
      gate.lock()
      let slot = spaceWorkHead.load(ordering: .relaxed)
      if slot != -1 { spaceWorkHead.store(spaceRecords[slot].next, ordering: .relaxed) }
      gate.unlock()
      guard slot != -1 else { return }
      gate.lock()
      let generation = spaceRecords[slot].generation
      gate.unlock()
      let process = UInt64(generation) << 32 | UInt64(slot + 1)
      let deviceBindingCount = unsafe deviceBindingStorage.count
      let table = unsafe SharedVirtualAddressingTable(
        continuing: deviceBindingStorage, index: deviceBindingIndex)
      // MM-242: in-flight directed faults of every consumer being torn down
      // are cancelled before any translation is invalidated. Cancellation
      // never undoes backing work already done — a started operation still
      // finishes its handoff — but the cancelled transaction can never
      // publish into the tables and PASIDs being removed here. A dying
      // space fails `slot(ofAddressSpace:)`, so no new transaction of its
      // consumers can begin after this point either.
      if let director = unsafe director {
        _ = unsafe director.pointee.cancelFaults(consumer: .cpu(addressSpace: process))
        if deviceBindingCount != 0 {
          _ = table.forEachActiveBinding(process: process) { device, pasid in
            _ = unsafe director.pointee.cancelFaults(
              consumer: .devicePageRequest(device: device, pasid: pasid, addressSpace: process))
            _ = unsafe director.pointee.cancelFaults(
              consumer: .deviceTranslatedAccess(device: device, pasid: pasid, addressSpace: process))
          }
        }
      }
      // No thread of the process runs again: its translations go at once,
      // so the unmapping below revokes nothing table by table. Dirty-tracked
      // hardware evidence still belongs to objects that can outlive the
      // process, however. Consume it before the wholesale teardown; if the
      // tables are already untrustworthy, conservatively dirty every writable
      // mapped page rather than letting a shared file object lose a write.
      if !machine.translations.consumeDirtyEvidence(
        slot: slot, base: 0, size: UInt64(1) << UInt64(userBits),
        objects: unsafe composition.pointee.objects, addressSpace: spaces[slot])
      {
        _ = spaces[slot].markWritableMappedPagesDirty(
          objects: unsafe composition.pointee.objects)
      }
      // Devices bound to the process's tables get the same wholesale
      // invalidation: a binding still here outlived the orderly retirement
      // of section 22.1 rule 7, and the frames below are being freed either
      // way, so no device translation of them may survive. The binding
      // record is memory's own and goes with them; detaching the PASID
      // itself stays the device layer's.
      machine.translations.addressSpaceEnded(slot: slot)
      syncTranslationTableMemory(slot: slot, translations: machine.translations)
      if let director = unsafe director {
        // The CPU context's translations are all gone. The reverse index's
        // exact consumer relations go with them in the same serialization,
        // including the CPU companions device publications created.
        _ = unsafe director.pointee.dropConsumer(.cpu(addressSpace: process))
      }
      if deviceBindingCount != 0 {
        _ = table.dropAll(process: process) { device, pasid, _ in
          let invalidated = machine.invalidateDeviceTranslations(
            device: device, pasid: pasid, base: 0, size: UInt64(1) << UInt64(userBits))
          if let director = unsafe director {
            // This binding's ATC/PRI lifetime ends here whether or not the
            // device context still answers: the frames are being reused
            // either way, so neither device consumer may keep reverse-index
            // relations that would count them as backing consumers.
            _ = unsafe director.pointee.dropConsumer(
              .devicePageRequest(device: device, pasid: pasid, addressSpace: process))
            _ = unsafe director.pointee.dropConsumer(
              .deviceTranslatedAccess(device: device, pasid: pasid, addressSpace: process))
          }
          return invalidated
        }
      }
      let page = spaces[slot].pageSize
      let teardown = unsafe MemorySyncCalls(AddressSpaceTeardown(space: pointer, slot: slot, machine: machine))
      guard teardown.unmapEverything(base: page, length: (UInt64(1) << UInt64(userBits)) - page)
      else {
        // Nothing was unmapped. Keep the address space queued, so its
        // mappings go on holding their objects until a later pass.
        gate.lock()
        spaceRecords[slot].next = spaceWorkHead.load(ordering: .relaxed)
        spaceWorkHead.store(slot, ordering: .relaxed)
        gate.unlock()
        return
      }
      let storage = spaceRecords[slot].storage.take()
      gate.lock()
      unlinkScanSpace(slot)
      spaceRecords[slot].state = AddressSpaceRecord.free
      spaceRecords[slot].generation =
        spaceRecords[slot].generation == UInt32.max ? 1 : spaceRecords[slot].generation + 1
      spaceRecords[slot].next = spaceFreeHead.load(ordering: .relaxed)
      spaceFreeHead.store(slot, ordering: .relaxed)
      gate.unlock()
      liveSpaces.wrappingSubtract(1, ordering: .relaxed)
      pendingSpaces.wrappingSubtract(1, ordering: .releasing)
      if let storage { machine.addressSpaceReleased(storage, slot: slot) }
    }
  }

  /// Return the header slots of settled objects once no reader that could
  /// have found them is still reading; the number returned. Never sleeps.
  // Invariant: `objects` is the pinned object space the initializer was
  // promised; chain links are header slots.
  @discardableResult
  @_semantics("tarwin.context.any")
  public func reclaim() -> Int {
    guard retired.load(ordering: .acquiring) != 0 else { return 0 }
    var freed = 0
    gate.lock()
    let ticket = graceTicket.load(ordering: .relaxed)
    if ticket != 0, unsafe objects.pointee.reclaimer.domain.finishGracePeriod(ticket) {
      var slot = graceHead.load(ordering: .relaxed)
      while slot != -1 {
        let next = records[slot].next
        records[slot].next = freeHead.load(ordering: .relaxed)
        freeHead.store(slot, ordering: .relaxed)
        freed += 1
        slot = next
      }
      graceHead.store(-1, ordering: .relaxed)
      graceTicket.store(0, ordering: .relaxed)
    }
    if graceTicket.load(ordering: .relaxed) == 0, retiredHead.load(ordering: .relaxed) != -1,
      let next = unsafe objects.pointee.reclaimer.domain.beginGracePeriod()
    {
      graceHead.store(retiredHead.load(ordering: .relaxed), ordering: .relaxed)
      retiredHead.store(-1, ordering: .relaxed)
      graceTicket.store(next, ordering: .relaxed)
    }
    gate.unlock()
    if freed != 0 { retired.wrappingSubtract(freed, ordering: .relaxed) }
    return freed
  }
}
