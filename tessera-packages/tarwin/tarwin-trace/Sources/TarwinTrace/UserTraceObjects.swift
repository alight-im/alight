import Synchronization
import TarwinObject

// §28.2 user tracing is split between three ownership domains. The memory
// manager creates backing Memory objects, the thread runtime writes through a
// process mapping with no system call, and the trace service reads through
// its own mapping. This file owns the object-shape validation, canonical
// initialization and fixed thread association that all three share. It does
// not create address-space mappings: mapping is the memory manager's operation,
// but the exact rights below are the grants its composition must install.

/// Canonical Memory-object rights for user tracing.
///
/// The maximum mask deliberately includes duplication and transfer so a kernel
/// composition may pass a constrained capability through the object system.
/// The process and service grants are narrower and are the rights a composed
/// installation should use. A ring-producing process needs write access; a
/// trace service never does. The enable bitmap reverses that relation: user
/// threads read it and only the recording owner writes it.
public enum UserTraceMemoryRights {
  /// Maximum rights a per-thread ring Memory object must be able to grant.
  public static var ringMaximum: UInt64 {
    TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.read
      | TarwinRights.write | TarwinRights.map | TarwinRights.inspect
  }
  /// The owning process's canonical ring grant.
  public static var ringProcess: UInt64 {
    TarwinRights.read | TarwinRights.write | TarwinRights.map | TarwinRights.inspect
  }
  /// The trace service's canonical ring grant.
  public static var ringService: UInt64 {
    TarwinRights.read | TarwinRights.map | TarwinRights.inspect
  }
  /// Maximum rights a category-enable Memory object must be able to grant.
  public static var enableMaximum: UInt64 {
    TarwinRights.duplicate | TarwinRights.transfer | TarwinRights.read
      | TarwinRights.write | TarwinRights.map | TarwinRights.inspect
  }
  /// The canonical read-only enable-bitmap grant mapped into traced processes.
  public static var enableProcess: UInt64 {
    TarwinRights.read | TarwinRights.map | TarwinRights.inspect
  }
  /// The trace service's writable enable-bitmap grant.
  public static var enableService: UInt64 {
    TarwinRights.read | TarwinRights.write | TarwinRights.map | TarwinRights.inspect
  }
}

/// One memory-composition allocation of a canonical per-thread user trace
/// ring. The provider transfers exactly one kernel object reference with a
/// successful publication; the region is the object's pinned backing memory.
/// On a refused publication ownership remains with the caller, which must drop
/// that reference through the object lifecycle that created it.
public struct UserTraceRingObjectAllocation: @unchecked Sendable {
  public let header: UnsafePointer<ObjectHeader>
  public let region: UnsafeMutableRawBufferPointer
  public let capacity: UInt64

  /// Validate the object kind, maximum rights and ring geometry. This does
  /// not initialize or trust ring contents; publication initializes the region
  /// exactly once before userspace can write through it.
  // Invariant: `header` is pinned by the reference the memory composition
  // transfers with this value, and `region` is that object's backing memory.
  public init?(
    header: UnsafePointer<ObjectHeader>, region: UnsafeMutableRawBufferPointer,
    capacity: UInt64
  ) {
    guard header.pointee.kind == TarwinKind.memory,
      header.pointee.maximumRights & UserTraceMemoryRights.ringMaximum
        == UserTraceMemoryRights.ringMaximum,
      let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      let base = region.baseAddress,
      UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(UserTraceRingLayout.pageBytes - 1) == 0
    else { return nil }
    self.header = header
    self.region = region
    self.capacity = capacity
  }
}

/// The memory composition's creation endpoint for one user trace ring.
/// Arguments are the pinned composition context, owning job and requested
/// ring capacity in records. The callback must return a page-aligned backing
/// region and a Memory object whose maximum rights satisfy
/// `UserTraceMemoryRights.ringMaximum`.
public typealias UserTraceRingObjectCreate =
  (UnsafeRawPointer?, UInt64, UInt64) -> UserTraceRingObjectAllocation?

/// Bound creation endpoint for user trace ring Memory objects. A function
/// pointer and context are used because the kernel image is allocation-free;
/// no closure or thread-local object lifecycle is hidden in this value.
public struct UserTraceRingObjectProvider: @unchecked Sendable {
  public let context: UnsafeRawPointer?
  public let create: UserTraceRingObjectCreate

  public init(context: UnsafeRawPointer?, create: @escaping UserTraceRingObjectCreate) {
    self.context = context
    self.create = create
  }

  // Invariant: `context` is the pinned memory composition this endpoint was
  // created for; its result follows the allocation contract above.
  public func ring(ownerJob: UInt64, capacity: UInt64) -> UserTraceRingObjectAllocation? {
    create(context, ownerJob, capacity)
  }
}

/// One memory-composition allocation of a category-enable bitmap object.
/// Unlike the ring, the bitmap has no self-describing header: its size is the
/// exact object creation contract and the process mapping is read-only. The
/// composition must therefore pass the same `bitmapBytes` to validation and to
/// the service-side writer.
public struct UserTraceEnableObjectAllocation: @unchecked Sendable {
  public let header: UnsafePointer<ObjectHeader>
  public let region: UnsafeMutableRawBufferPointer
  public let bitmapBytes: UInt64

  // Invariant: `header` is pinned by the reference the memory composition
  // transfers with this value, and `region` is that object's backing memory.
  public init?(
    header: UnsafePointer<ObjectHeader>, region: UnsafeMutableRawBufferPointer,
    bitmapBytes: UInt64
  ) {
    guard header.pointee.kind == TarwinKind.memory,
      header.pointee.maximumRights & UserTraceMemoryRights.enableMaximum
        == UserTraceMemoryRights.enableMaximum,
      UserTraceEnableLayout.validBitmapBytes(bitmapBytes),
      let base = region.baseAddress,
      UInt64(region.count) >= bitmapBytes,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    self.header = header
    self.region = region
    self.bitmapBytes = bitmapBytes
  }
}

/// The memory composition's creation endpoint for one category-enable object.
/// Arguments are the pinned composition context, owning job and bitmap bytes.
public typealias UserTraceEnableObjectCreate =
  (UnsafeRawPointer?, UInt64, UInt64) -> UserTraceEnableObjectAllocation?

/// Bound creation endpoint for user trace enable Memory objects.
public struct UserTraceEnableObjectProvider: @unchecked Sendable {
  public let context: UnsafeRawPointer?
  public let create: UserTraceEnableObjectCreate

  public init(context: UnsafeRawPointer?, create: @escaping UserTraceEnableObjectCreate) {
    self.context = context
    self.create = create
  }

  // Invariant: `context` is the pinned memory composition this endpoint was
  // created for; its result follows the allocation contract above.
  public func bitmap(ownerJob: UInt64, bytes: UInt64) -> UserTraceEnableObjectAllocation? {
    create(context, ownerJob, bytes)
  }
}

/// Canonical kernel initialization of a category-enable Memory object's
/// backing. The entire backing region is zeroed before any mapping is made,
/// then every atomic bitmap word in the exact bitmap prefix is initialized.
/// Initialization happens once while the object is still private to the
/// kernel composition; writers and readers afterwards use
/// `UserTraceEnableBitmap` and atomic loads.
public struct UserTraceEnableMemory: @unchecked Sendable {
  public let region: UnsafeMutableRawBufferPointer
  public let bitmapBytes: UInt64

  public init?(region: UnsafeMutableRawBufferPointer, bitmapBytes: UInt64) {
    guard UserTraceEnableLayout.validBitmapBytes(bitmapBytes),
      let base = region.baseAddress,
      UInt64(region.count) >= bitmapBytes,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    var index = 0
    while index < region.count {
      base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    let words = base.assumingMemoryBound(to: Atomic<UInt64>.self)
    index = 0
    while index < Int(bitmapBytes / 8) {
      (words + index).initialize(to: Atomic<UInt64>(0))
      index += 1
    }
    self.region = region
    self.bitmapBytes = bitmapBytes
  }

  /// The exact shared bitmap prefix. The service's private reference-count
  /// storage is deliberately not part of this Memory object.
  public var bitmap: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: region.baseAddress, count: Int(bitmapBytes))
  }
}

/// Validate and initialize one enable-bitmap allocation. This is the creation
/// half a kernel memory composition performs before installing the process
/// read-only and service writable mappings. False leaves no publication half
/// initialized: either the object shape is refused before memory is touched,
/// or the whole backing has been zeroed and the canonical bitmap initialized.
public func initializeUserTraceEnableObject(
  _ allocation: UserTraceEnableObjectAllocation
) -> UserTraceEnableMemory? {
  UserTraceEnableMemory(region: allocation.region, bitmapBytes: allocation.bitmapBytes)
}

/// The fixed thread identity a kernel composition uses as a direct index.
/// `slot` is the thread object's fixed slot in the kernel's boot-sized thread
/// table, while `koid` is the boot-unique object identity occupying that slot.
/// The koid is validation evidence, so slot reuse can never make a stale ring
/// association belong to a new thread.
public struct UserTraceThreadKey: Equatable, Sendable {
  public let slot: UInt64
  public let koid: UInt64

  public init(slot: UInt64, koid: UInt64) {
    self.slot = slot
    self.koid = koid
  }
}

/// A generation-checked token for one active user-ring association.
public struct UserTraceRingObjectToken: Equatable, Sendable {
  public let slot: UInt64
  public let generation: UInt64
  public let thread: UInt64

  public init(slot: UInt64, generation: UInt64, thread: UInt64) {
    self.slot = slot
    self.generation = generation
    self.thread = thread
  }
}

/// The process and trace-service mappings of one canonical ring object.
///
/// Both mappings must cover the same canonical ring geometry and must already
/// expose the initialized `TUTR` header. The type cannot prove that two
/// machine address spaces name the same backing pages; that proof is the
/// memory manager composition's object mapping operation. What is centralized
/// here is every machine-independent fact that can be checked: geometry,
/// alignment, canonical wire form and matching capacity. Mapping base zero is
/// not accepted as a present mapping.
public struct UserTraceRingObjectMappings: @unchecked Sendable {
  /// Writable process mapping used by the producing thread.
  public let process: UnsafeMutableRawBufferPointer
  /// Read-only trace-service mapping used for export attachment.
  public let service: UnsafeMutableRawBufferPointer
  /// Canonical ring capacity both mappings expose.
  public let capacity: UInt64

  public init?(
    process: UnsafeMutableRawBufferPointer,
    service: UnsafeMutableRawBufferPointer,
    capacity: UInt64
  ) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      let processBase = process.baseAddress,
      let serviceBase = service.baseAddress,
      UInt64(process.count) >= bytes,
      UInt64(service.count) >= bytes,
      UInt(bitPattern: processBase) & UInt(UserTraceRingLayout.pageBytes - 1) == 0,
      UInt(bitPattern: serviceBase) & UInt(UserTraceRingLayout.pageBytes - 1) == 0,
      let processView = UserTraceRingView(mapping: process),
      let serviceView = UserTraceRingView(mapping: service),
      processView.capacity == capacity,
      serviceView.capacity == capacity
    else { return nil }
    self.process = process
    self.service = service
    self.capacity = capacity
  }

  /// Whether both mappings still expose the freshly initialized empty ring.
  /// The lifecycle checks this immediately before association publication;
  /// later snapshots of an active ring are valid mappings even when this is
  /// false because the thread has produced or the service has consumed records.
  public var initiallyEmpty: Bool {
    guard let processView = UserTraceRingView(mapping: process),
      let serviceView = UserTraceRingView(mapping: service)
    else { return false }
    return processView.head() == 0 && processView.tail() == 0 && processView.dropped == 0
      && serviceView.head() == 0 && serviceView.tail() == 0 && serviceView.dropped == 0
  }
}

/// Snapshot facts of one active association. The object and mapping pointers
/// are valid only while the caller independently holds the object and mapping
/// pins or serializes against withdrawal; this value is evidence lookup, not
/// ownership transfer.
public struct UserTraceRingObjectAssociation: @unchecked Sendable {
  public let token: UserTraceRingObjectToken
  public let process: UInt64
  public let capacity: UInt64
  public let header: UnsafePointer<ObjectHeader>
  public let region: UnsafeMutableRawBufferPointer
  /// Exact mappings when publication used the canonical installed-object
  /// form. Nil only for legacy direct publication with no lifecycle-owned
  /// mappings; new kernel compositions should treat that as incomplete.
  public let mappings: UserTraceRingObjectMappings?

  init(
    token: UserTraceRingObjectToken, process: UInt64, capacity: UInt64,
    header: UnsafePointer<ObjectHeader>, region: UnsafeMutableRawBufferPointer,
    mappings: UserTraceRingObjectMappings?
  ) {
    self.token = token
    self.process = process
    self.capacity = capacity
    self.header = header
    self.region = region
    self.mappings = mappings
  }
}

/// Ownership returned by a successful withdrawal. The kernel composition must
/// unmap any returned process and service mappings, then drop the object
/// reference and destroy or recycle the backing through its normal
/// memory-object lifecycle. The ring must be unmapped or made unreachable for
/// the terminated thread before the backing is reused.
public struct UserTraceRingObjectWithdrawal: @unchecked Sendable {
  public let thread: UInt64
  public let process: UInt64
  public let capacity: UInt64
  public let header: UnsafePointer<ObjectHeader>
  public let region: UnsafeMutableRawBufferPointer
  /// Exact mappings installed by the canonical lifecycle. They leave the
  /// association with the object ownership exactly once.
  public let mappings: UserTraceRingObjectMappings?

  init(
    thread: UInt64, process: UInt64, capacity: UInt64,
    header: UnsafePointer<ObjectHeader>, region: UnsafeMutableRawBufferPointer,
    mappings: UserTraceRingObjectMappings?
  ) {
    self.thread = thread
    self.process = process
    self.capacity = capacity
    self.header = header
    self.region = region
    self.mappings = mappings
  }
}

/// One fixed association-table entry. State zero is empty, one publishing,
/// two published, three withdrawing and four permanently retired after
/// generation exhaustion. Facts are stored while the entry is exclusively
/// held in the publishing or withdrawing state and are read only after an
/// acquire load observes published state.
public struct UserTraceRingObjectEntry: ~Copyable {
  fileprivate let state = Atomic<UInt64>(0)
  fileprivate let generation = Atomic<UInt64>(1)
  fileprivate let thread = Atomic<UInt64>(0)
  fileprivate let process = Atomic<UInt64>(0)
  fileprivate let capacity = Atomic<UInt64>(0)
  fileprivate let header = Atomic<UInt64>(0)
  fileprivate let regionBase = Atomic<UInt64>(0)
  fileprivate let regionBytes = Atomic<UInt64>(0)
  fileprivate let mappingsPresent = Atomic<UInt64>(0)
  fileprivate let processMapBase = Atomic<UInt64>(0)
  fileprivate let processMapBytes = Atomic<UInt64>(0)
  fileprivate let serviceMapBase = Atomic<UInt64>(0)
  fileprivate let serviceMapBytes = Atomic<UInt64>(0)

  public init() {}
}

/// Fixed constant-cost association of thread object slots to their canonical
/// user trace ring Memory objects.
///
/// Publication, lookup and withdrawal are indexed by the thread object's own
/// fixed slot; none scans the table, the process's threads or object history.
/// A successful publication takes the allocation's kernel object reference
/// and canonicalizes the backing as a `TUTR` ring before making the
/// association visible. Withdrawal is generation checked, so a stale close or
/// service token cannot remove a replacement association in the same slot.
/// The table owns no backing storage: the kernel image pins its entries for
/// the life of the boot.
public struct UserTraceRingObjectSpace: ~Copyable, @unchecked Sendable {
  private let entries: UnsafeMutableBufferPointer<UserTraceRingObjectEntry>
  private let active = Atomic<UInt64>(0)

  /// Initialize `storage` as the fixed entry table. The storage must be
  /// uninitialized, pinned and never used for another purpose. Initialization
  /// is the only operation whose cost is proportional to machine capacity;
  /// it happens once while the kernel composition is built.
  // Invariant: the caller's promise above, for the life of this value.
  public init?(entries storage: UnsafeMutableBufferPointer<UserTraceRingObjectEntry>) {
    guard !storage.isEmpty, storage.count <= 1_048_576,
      let base = storage.baseAddress
    else { return nil }
    var index = 0
    while index < storage.count {
      (base + index).initialize(to: UserTraceRingObjectEntry())
      index += 1
    }
    entries = storage
  }

  /// Fixed entries in this machine composition.
  public var capacity: Int { entries.count }
  /// Currently published associations.
  public var activeCount: UInt64 { active.load(ordering: .acquiring) }

  private func entry(_ slot: UInt64) -> UnsafeMutablePointer<UserTraceRingObjectEntry>? {
    guard slot < UInt64(entries.count), let base = entries.baseAddress else { return nil }
    return base + Int(slot)
  }

  /// Publish `allocation` as the canonical user trace ring of `key`'s thread.
  /// This compatibility form canonicalizes reused backing itself and carries
  /// no process/service mapping facts. New kernel compositions should use the
  /// canonical lifecycle, which initializes before mapping and publishes
  /// through `publishCanonicalized` with exact mappings.
  /// Nil means the key is malformed for this table, the object shape or ring
  /// geometry is invalid, the thread slot is occupied or the koid does not
  /// match the key being published. On nil the caller still owns the
  /// allocation's object reference; on success ownership has moved here.
  // Invariant: `allocation` follows its documented object-reference contract.
  public func publish(
    thread key: UserTraceThreadKey, process: UInt64,
    allocation: UserTraceRingObjectAllocation
  ) -> UserTraceRingObjectToken? {
    guard UserTraceRingMemory(region: allocation.region, capacity: allocation.capacity) != nil
    else { return nil }
    return publishCanonicalized(
      thread: key, process: process, allocation: allocation, mappings: nil)
  }

  /// Publish an already initialized canonical ring without mutating its
  /// backing. This is the association-publication half of the required
  /// installation order: object backing and canonical initialization first,
  /// process and service mappings second, this association last. The backing
  /// and every supplied mapping must still show an empty ring of the same
  /// capacity. Nil validates and changes nothing; ownership remains with the
  /// caller exactly as with `publish`.
  // Invariant: `allocation` follows its documented object-reference contract,
  // and no user thread has been allowed to write the mappings as producer
  // evidence before this publication attempt.
  public func publishCanonicalized(
    thread key: UserTraceThreadKey, process: UInt64,
    allocation: UserTraceRingObjectAllocation,
    mappings: UserTraceRingObjectMappings? = nil
  ) -> UserTraceRingObjectToken? {
    guard key.koid != 0, process != 0,
      let entryPointer = entry(key.slot),
      let ringBase = allocation.region.baseAddress,
      let backingView = UserTraceRingView(mapping: allocation.region),
      backingView.capacity == allocation.capacity,
      backingView.head() == 0,
      backingView.tail() == 0,
      backingView.dropped == 0
    else { return nil }
    if let mappings {
      guard mappings.capacity == allocation.capacity, mappings.initiallyEmpty
      else { return nil }
    }
    guard entryPointer.pointee.state.compareExchange(
      expected: 0, desired: 1, ordering: .acquiringAndReleasing
    ).exchanged else { return nil }

    let generation = entryPointer.pointee.generation.load(ordering: .relaxed)
    guard generation != 0 else {
      entryPointer.pointee.state.store(4, ordering: .releasing)
      return nil
    }
    entryPointer.pointee.thread.store(key.koid, ordering: .relaxed)
    entryPointer.pointee.process.store(process, ordering: .relaxed)
    entryPointer.pointee.capacity.store(allocation.capacity, ordering: .relaxed)
    entryPointer.pointee.header.store(UInt64(UInt(bitPattern: allocation.header)), ordering: .relaxed)
    entryPointer.pointee.regionBase.store(UInt64(UInt(bitPattern: ringBase)), ordering: .relaxed)
    entryPointer.pointee.regionBytes.store(UInt64(allocation.region.count), ordering: .relaxed)
    if let mappings,
      let processBase = mappings.process.baseAddress,
      let serviceBase = mappings.service.baseAddress
    {
      entryPointer.pointee.processMapBase.store(
        UInt64(UInt(bitPattern: processBase)), ordering: .relaxed)
      entryPointer.pointee.processMapBytes.store(
        UInt64(mappings.process.count), ordering: .relaxed)
      entryPointer.pointee.serviceMapBase.store(
        UInt64(UInt(bitPattern: serviceBase)), ordering: .relaxed)
      entryPointer.pointee.serviceMapBytes.store(
        UInt64(mappings.service.count), ordering: .relaxed)
      entryPointer.pointee.mappingsPresent.store(1, ordering: .relaxed)
    }
    entryPointer.pointee.state.store(2, ordering: .releasing)
    active.wrappingAdd(1, ordering: .relaxed)
    return UserTraceRingObjectToken(
      slot: key.slot, generation: generation, thread: key.koid)
  }

  private func publishedMappings(
    _ entryPointer: UnsafeMutablePointer<UserTraceRingObjectEntry>, capacity: UInt64
  ) -> UserTraceRingObjectMappings? {
    guard entryPointer.pointee.mappingsPresent.load(ordering: .acquiring) == 1 else { return nil }
    let processBaseWord = entryPointer.pointee.processMapBase.load(ordering: .acquiring)
    let processBytes = entryPointer.pointee.processMapBytes.load(ordering: .acquiring)
    let serviceBaseWord = entryPointer.pointee.serviceMapBase.load(ordering: .acquiring)
    let serviceBytes = entryPointer.pointee.serviceMapBytes.load(ordering: .acquiring)
    guard processBaseWord != 0, serviceBaseWord != 0,
      processBytes <= UInt64(Int.max), serviceBytes <= UInt64(Int.max),
      let processBase = UnsafeMutableRawPointer(bitPattern: UInt(processBaseWord)),
      let serviceBase = UnsafeMutableRawPointer(bitPattern: UInt(serviceBaseWord))
    else { return nil }
    return UserTraceRingObjectMappings(
      process: UnsafeMutableRawBufferPointer(start: processBase, count: Int(processBytes)),
      service: UnsafeMutableRawBufferPointer(start: serviceBase, count: Int(serviceBytes)),
      capacity: capacity)
  }

  /// Read one active association by exact thread slot. The answer is a
  /// snapshot used for service attachment or object operations; the caller
  /// remains responsible for object pinning and for serializing destruction
  /// against use of the backing memory.
  public func association(slot: UInt64) -> UserTraceRingObjectAssociation? {
    guard let entryPointer = entry(slot) else { return nil }
    guard entryPointer.pointee.state.load(ordering: .acquiring) == 2 else { return nil }
    let generation = entryPointer.pointee.generation.load(ordering: .acquiring)
    let thread = entryPointer.pointee.thread.load(ordering: .acquiring)
    let process = entryPointer.pointee.process.load(ordering: .acquiring)
    let capacity = entryPointer.pointee.capacity.load(ordering: .acquiring)
    let headerWord = entryPointer.pointee.header.load(ordering: .acquiring)
    let baseWord = entryPointer.pointee.regionBase.load(ordering: .acquiring)
    let byteCount = entryPointer.pointee.regionBytes.load(ordering: .acquiring)
    guard generation != 0, thread != 0, headerWord != 0, baseWord != 0,
      byteCount <= UInt64(Int.max),
      entryPointer.pointee.state.load(ordering: .sequentiallyConsistent) == 2,
      entryPointer.pointee.generation.load(ordering: .sequentiallyConsistent) == generation,
      entryPointer.pointee.thread.load(ordering: .sequentiallyConsistent) == thread,
      let header = UnsafePointer<ObjectHeader>(bitPattern: UInt(headerWord)),
      let base = UnsafeMutableRawPointer(bitPattern: UInt(baseWord))
    else { return nil }
    let token = UserTraceRingObjectToken(slot: slot, generation: generation, thread: thread)
    return UserTraceRingObjectAssociation(
      token: token, process: process, capacity: capacity, header: header,
      region: UnsafeMutableRawBufferPointer(start: base, count: Int(byteCount)),
      mappings: publishedMappings(entryPointer, capacity: capacity))
  }

  /// The active association for a complete thread key, nil when the koid is
  /// stale for the fixed slot.
  public func association(thread key: UserTraceThreadKey) -> UserTraceRingObjectAssociation? {
    guard let found = association(slot: key.slot), found.token.thread == key.koid else {
      return nil
    }
    return found
  }

  /// Withdraw one generation-exact association. The object's kernel reference
  /// and backing ownership move to the returned value exactly once; no facts
  /// remain visible to new lookups before that happens. False means the token
  /// is stale, the slot is not published or its generation has been retired.
  public func withdraw(
    _ token: UserTraceRingObjectToken
  ) -> UserTraceRingObjectWithdrawal? {
    guard token.thread != 0, let entryPointer = entry(token.slot) else { return nil }
    guard entryPointer.pointee.generation.load(ordering: .acquiring) == token.generation,
      entryPointer.pointee.thread.load(ordering: .acquiring) == token.thread,
      entryPointer.pointee.state.compareExchange(
        expected: 2, desired: 3, ordering: .acquiringAndReleasing
      ).exchanged
    else { return nil }

    let process = entryPointer.pointee.process.load(ordering: .acquiring)
    let capacity = entryPointer.pointee.capacity.load(ordering: .acquiring)
    let headerWord = entryPointer.pointee.header.load(ordering: .acquiring)
    let baseWord = entryPointer.pointee.regionBase.load(ordering: .acquiring)
    let byteCount = entryPointer.pointee.regionBytes.load(ordering: .acquiring)
    let mappings = publishedMappings(entryPointer, capacity: capacity)
    entryPointer.pointee.thread.store(0, ordering: .relaxed)
    entryPointer.pointee.process.store(0, ordering: .relaxed)
    entryPointer.pointee.capacity.store(0, ordering: .relaxed)
    entryPointer.pointee.header.store(0, ordering: .relaxed)
    entryPointer.pointee.regionBase.store(0, ordering: .relaxed)
    entryPointer.pointee.regionBytes.store(0, ordering: .relaxed)
    entryPointer.pointee.mappingsPresent.store(0, ordering: .relaxed)
    entryPointer.pointee.processMapBase.store(0, ordering: .relaxed)
    entryPointer.pointee.processMapBytes.store(0, ordering: .relaxed)
    entryPointer.pointee.serviceMapBase.store(0, ordering: .relaxed)
    entryPointer.pointee.serviceMapBytes.store(0, ordering: .relaxed)

    let generation = token.generation
    if generation == UInt64.max {
      entryPointer.pointee.generation.store(0, ordering: .relaxed)
      entryPointer.pointee.state.store(4, ordering: .releasing)
    } else {
      entryPointer.pointee.generation.store(generation + 1, ordering: .relaxed)
      entryPointer.pointee.state.store(0, ordering: .releasing)
    }
    active.wrappingSubtract(1, ordering: .relaxed)
    guard headerWord != 0, baseWord != 0, byteCount <= UInt64(Int.max),
      let header = UnsafePointer<ObjectHeader>(bitPattern: UInt(headerWord)),
      let base = UnsafeMutableRawPointer(bitPattern: UInt(baseWord))
    else { return nil }
    return UserTraceRingObjectWithdrawal(
      thread: token.thread, process: process, capacity: capacity, header: header,
      region: UnsafeMutableRawBufferPointer(start: base, count: Int(byteCount)),
      mappings: mappings)
  }

  /// Withdraw the current association of a thread whose lifecycle is ending.
  /// The koid must match exactly; otherwise the fixed slot has already been
  /// reused and the ending thread's ring was either withdrawn earlier or never
  /// published.
  public func withdrawThread(
    _ key: UserTraceThreadKey
  ) -> UserTraceRingObjectWithdrawal? {
    guard let found = association(thread: key) else { return nil }
    return withdraw(found.token)
  }
}
