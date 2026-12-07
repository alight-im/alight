import Synchronization
import TarwinObject

// Canonical process-lifecycle composition of §28.2's shared user trace
// category-enable Memory object. The ring lifecycle is per thread; this
// object is the service-controlled bitmap those threads read without a system
// call. The memory manager still owns addresses and object storage. This file
// owns the exact initialization, process association, unmapping and release
// order that makes one shared enable object safe to use.

/// The fixed process identity a kernel composition uses as a direct index.
/// `slot` is the process object's fixed slot in the kernel's boot-sized
/// process table, while `koid` is the boot-unique object identity occupying
/// that slot. The koid is validation evidence, so process-slot reuse cannot
/// make a stale exit withdraw the replacement process's mapping.
public struct UserTraceProcessKey: Equatable, Sendable {
  public let slot: UInt64
  public let koid: UInt64

  public init(slot: UInt64, koid: UInt64) {
    self.slot = slot
    self.koid = koid
  }
}

/// A generation-checked token for one process's enable-bitmap association.
public struct UserTraceEnableObjectToken: Equatable, Sendable {
  public let slot: UInt64
  public let generation: UInt64
  public let process: UInt64

  public init(slot: UInt64, generation: UInt64, process: UInt64) {
    self.slot = slot
    self.generation = generation
    self.process = process
  }
}

/// One validated mapping of an enable-bitmap Memory object. The mapping may
/// cover the object's whole page-aligned backing; only the canonical bitmap
/// prefix is shared state. A nonzero base, 64-bit alignment and sufficient
/// length are the machine-independent facts every composition must validate.
public struct UserTraceEnableObjectMapping: @unchecked Sendable {
  public let mapping: UnsafeMutableRawBufferPointer
  public let bitmapBytes: UInt64

  public init?(mapping: UnsafeMutableRawBufferPointer, bitmapBytes: UInt64) {
    guard UserTraceEnableLayout.validBitmapBytes(bitmapBytes),
      let base = mapping.baseAddress,
      UInt64(mapping.count) >= bitmapBytes,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    self.mapping = mapping
    self.bitmapBytes = bitmapBytes
  }

  /// The exact shared bitmap prefix userspace reads or the service writes.
  public var bitmap: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: mapping.baseAddress, count: Int(bitmapBytes))
  }

  /// Whether the bitmap prefix currently contains only zero bits. This is
  /// installation evidence for a newly initialized object. It is not required
  /// when a process is admitted while recording is already active.
  public var zeroed: Bool {
    let prefix = bitmap
    guard let base = prefix.baseAddress else { return false }
    var index = 0
    while index < prefix.count {
      if base.load(fromByteOffset: index, as: UInt8.self) != 0 { return false }
      index += 1
    }
    return true
  }
}

/// Snapshot facts of one active process enable-bitmap association. The
/// mapping pointer is valid only while the caller serializes against process
/// teardown; this value is evidence lookup, not ownership transfer.
public struct UserTraceEnableObjectAssociation: @unchecked Sendable {
  public let token: UserTraceEnableObjectToken
  public let memoryObject: UInt64
  public let bitmapBytes: UInt64
  public let mapping: UnsafeMutableRawBufferPointer

  init(
    token: UserTraceEnableObjectToken, memoryObject: UInt64,
    bitmapBytes: UInt64, mapping: UnsafeMutableRawBufferPointer
  ) {
    self.token = token
    self.memoryObject = memoryObject
    self.bitmapBytes = bitmapBytes
    self.mapping = mapping
  }
}

/// Ownership facts returned when one process association is withdrawn. The
/// kernel composition must unmap exactly this process mapping before reusing
/// its address range. The Memory object itself is not owned by the process
/// association and is released only by `UserTraceEnableObjectLifecycle.close`.
public struct UserTraceEnableObjectProcessWithdrawal: @unchecked Sendable {
  public let process: UInt64
  public let memoryObject: UInt64
  public let bitmapBytes: UInt64
  public let mapping: UnsafeMutableRawBufferPointer

  init(
    process: UInt64, memoryObject: UInt64,
    bitmapBytes: UInt64, mapping: UnsafeMutableRawBufferPointer
  ) {
    self.process = process
    self.memoryObject = memoryObject
    self.bitmapBytes = bitmapBytes
    self.mapping = mapping
  }
}

/// One fixed process association-table entry. State zero is empty, one
/// publishing, two published, three withdrawing and four permanently retired
/// after generation exhaustion. Facts are stored while the entry is
/// exclusively held in the publishing or withdrawing state and are read only
/// after an acquire load observes published state.
public struct UserTraceEnableObjectEntry: ~Copyable {
  fileprivate let state = Atomic<UInt64>(0)
  fileprivate let generation = Atomic<UInt64>(1)
  fileprivate let process = Atomic<UInt64>(0)
  fileprivate let memoryObject = Atomic<UInt64>(0)
  fileprivate let bitmapBytes = Atomic<UInt64>(0)
  fileprivate let mappingBase = Atomic<UInt64>(0)
  fileprivate let mappingBytes = Atomic<UInt64>(0)

  public init() {}
}

/// Fixed constant-cost association of process object slots to their mappings
/// of the shared user trace enable-bitmap Memory object.
///
/// Publication, lookup and withdrawal are indexed by the process object's own
/// fixed slot; none scans the table, the process's threads or object history.
/// Withdrawal is generation checked, so a stale process-exit operation cannot
/// remove a replacement process's association in the same slot. The table
/// owns neither the Memory object nor mapping storage: the kernel image pins
/// its entries for the life of the boot.
public struct UserTraceEnableObjectSpace: ~Copyable, @unchecked Sendable {
  private let entries: UnsafeMutableBufferPointer<UserTraceEnableObjectEntry>
  private let active = Atomic<UInt64>(0)

  /// Initialize `storage` as the fixed entry table. The storage must be
  /// uninitialized, pinned and never used for another purpose. Initialization
  /// is the only operation whose cost is proportional to machine capacity;
  /// it happens once while the kernel composition is built.
  // Invariant: the caller's promise above, for the life of this value.
  public init?(entries storage: UnsafeMutableBufferPointer<UserTraceEnableObjectEntry>) {
    guard !storage.isEmpty, storage.count <= 1_048_576,
      let base = storage.baseAddress
    else { return nil }
    var index = 0
    while index < storage.count {
      (base + index).initialize(to: UserTraceEnableObjectEntry())
      index += 1
    }
    entries = storage
  }

  /// Fixed entries in this machine composition.
  public var capacity: Int { entries.count }
  /// Currently published process associations.
  public var activeCount: UInt64 { active.load(ordering: .acquiring) }

  private func entry(_ slot: UInt64) -> UnsafeMutablePointer<UserTraceEnableObjectEntry>? {
    guard slot < UInt64(entries.count), let base = entries.baseAddress else { return nil }
    return base + Int(slot)
  }

  /// Publish `mapping` as the enable-bitmap view of `key`'s process.
  /// `memoryObject` must be the nonzero boot-unique KOID of the authenticated
  /// shared enable Memory object, never a value read from process-writable
  /// memory. Nil validates and changes nothing; the caller retains mapping
  /// ownership. Success moves exactly that mapping's withdrawal ownership to
  /// the returned token.
  public func publish(
    process key: UserTraceProcessKey,
    memoryObject: UInt64,
    mapping: UserTraceEnableObjectMapping
  ) -> UserTraceEnableObjectToken? {
    guard key.koid != 0, memoryObject != 0,
      let entryPointer = entry(key.slot),
      let mappingBase = mapping.mapping.baseAddress
    else { return nil }
    guard entryPointer.pointee.state.compareExchange(
      expected: 0, desired: 1, ordering: .acquiringAndReleasing
    ).exchanged else { return nil }

    let generation = entryPointer.pointee.generation.load(ordering: .relaxed)
    guard generation != 0 else {
      entryPointer.pointee.state.store(4, ordering: .releasing)
      return nil
    }
    entryPointer.pointee.process.store(key.koid, ordering: .relaxed)
    entryPointer.pointee.memoryObject.store(memoryObject, ordering: .relaxed)
    entryPointer.pointee.bitmapBytes.store(mapping.bitmapBytes, ordering: .relaxed)
    entryPointer.pointee.mappingBase.store(
      UInt64(UInt(bitPattern: mappingBase)), ordering: .relaxed)
    entryPointer.pointee.mappingBytes.store(
      UInt64(mapping.mapping.count), ordering: .relaxed)
    entryPointer.pointee.state.store(2, ordering: .releasing)
    active.wrappingAdd(1, ordering: .relaxed)
    return UserTraceEnableObjectToken(
      slot: key.slot, generation: generation, process: key.koid)
  }

  /// Read one active association by exact process slot. The answer is a
  /// snapshot; the caller remains responsible for mapping lifetime and for
  /// serializing destruction against users of the mapping.
  public func association(slot: UInt64) -> UserTraceEnableObjectAssociation? {
    guard let entryPointer = entry(slot) else { return nil }
    guard entryPointer.pointee.state.load(ordering: .acquiring) == 2 else { return nil }
    let generation = entryPointer.pointee.generation.load(ordering: .acquiring)
    let process = entryPointer.pointee.process.load(ordering: .acquiring)
    let memoryObject = entryPointer.pointee.memoryObject.load(ordering: .acquiring)
    let bitmapBytes = entryPointer.pointee.bitmapBytes.load(ordering: .acquiring)
    let baseWord = entryPointer.pointee.mappingBase.load(ordering: .acquiring)
    let byteCount = entryPointer.pointee.mappingBytes.load(ordering: .acquiring)
    guard generation != 0, process != 0, memoryObject != 0, baseWord != 0,
      UserTraceEnableLayout.validBitmapBytes(bitmapBytes),
      byteCount >= bitmapBytes, byteCount <= UInt64(Int.max),
      entryPointer.pointee.state.load(ordering: .sequentiallyConsistent) == 2,
      entryPointer.pointee.generation.load(ordering: .sequentiallyConsistent) == generation,
      entryPointer.pointee.process.load(ordering: .sequentiallyConsistent) == process,
      let base = UnsafeMutableRawPointer(bitPattern: UInt(baseWord))
    else { return nil }
    return UserTraceEnableObjectAssociation(
      token: UserTraceEnableObjectToken(
        slot: slot, generation: generation, process: process),
      memoryObject: memoryObject, bitmapBytes: bitmapBytes,
      mapping: UnsafeMutableRawBufferPointer(start: base, count: Int(byteCount)))
  }

  /// The active association for a complete process key, nil when the koid is
  /// stale for the fixed slot.
  public func association(
    process key: UserTraceProcessKey
  ) -> UserTraceEnableObjectAssociation? {
    guard let found = association(slot: key.slot), found.token.process == key.koid else {
      return nil
    }
    return found
  }

  /// Withdraw one generation-exact process association. The returned mapping
  /// ownership moves to the caller exactly once and no facts remain visible
  /// to new lookups before that happens. Nil means the token is stale, the
  /// slot is not published or its generation has been retired.
  public func withdraw(
    _ token: UserTraceEnableObjectToken
  ) -> UserTraceEnableObjectProcessWithdrawal? {
    guard token.process != 0, let entryPointer = entry(token.slot) else { return nil }
    guard entryPointer.pointee.generation.load(ordering: .acquiring) == token.generation,
      entryPointer.pointee.process.load(ordering: .acquiring) == token.process,
      entryPointer.pointee.state.compareExchange(
        expected: 2, desired: 3, ordering: .acquiringAndReleasing
      ).exchanged
    else { return nil }

    let memoryObject = entryPointer.pointee.memoryObject.load(ordering: .acquiring)
    let bitmapBytes = entryPointer.pointee.bitmapBytes.load(ordering: .acquiring)
    let baseWord = entryPointer.pointee.mappingBase.load(ordering: .acquiring)
    let byteCount = entryPointer.pointee.mappingBytes.load(ordering: .acquiring)
    entryPointer.pointee.process.store(0, ordering: .relaxed)
    entryPointer.pointee.memoryObject.store(0, ordering: .relaxed)
    entryPointer.pointee.bitmapBytes.store(0, ordering: .relaxed)
    entryPointer.pointee.mappingBase.store(0, ordering: .relaxed)
    entryPointer.pointee.mappingBytes.store(0, ordering: .relaxed)

    let generation = token.generation
    if generation == UInt64.max {
      entryPointer.pointee.generation.store(0, ordering: .relaxed)
      entryPointer.pointee.state.store(4, ordering: .releasing)
    } else {
      entryPointer.pointee.generation.store(generation + 1, ordering: .relaxed)
      entryPointer.pointee.state.store(0, ordering: .releasing)
    }
    active.wrappingSubtract(1, ordering: .relaxed)
    guard baseWord != 0, byteCount <= UInt64(Int.max),
      let base = UnsafeMutableRawPointer(bitPattern: UInt(baseWord))
    else { return nil }
    return UserTraceEnableObjectProcessWithdrawal(
      process: token.process, memoryObject: memoryObject,
      bitmapBytes: bitmapBytes,
      mapping: UnsafeMutableRawBufferPointer(start: base, count: Int(byteCount)))
  }

  /// Withdraw the current association of a process whose lifecycle is
  /// ending. The koid must match exactly; otherwise the fixed slot has been
  /// reused and the ending process's association was either withdrawn earlier
  /// or never published.
  public func withdrawProcess(
    _ key: UserTraceProcessKey
  ) -> UserTraceEnableObjectProcessWithdrawal? {
    guard let found = association(process: key) else { return nil }
    return withdraw(found.token)
  }
}

/// Memory composition operation that installs the service's writable mapping
/// of a newly initialized enable object. The result is the object mapping in
/// the trace service's address space, or nil with no mapping installed.
public typealias UserTraceEnableObjectMapService =
  (UnsafeRawPointer?, UserTraceEnableObjectAllocation) -> UnsafeMutableRawBufferPointer?

/// Memory composition operation that installs one process's read-only
/// mapping of the initialized enable object. Arguments are the mapper
/// context, complete process key and validated object allocation. The result
/// is the object mapping in that process, or nil with no mapping installed.
public typealias UserTraceEnableObjectMapProcess =
  (UnsafeRawPointer?, UserTraceProcessKey, UserTraceEnableObjectAllocation)
  -> UnsafeMutableRawBufferPointer?

/// Object and mapping facts handed to the memory composition when the
/// service mapping or object reference is torn down. The callbacks must treat
/// them as borrowed: ownership moves only through the documented release
/// operation of the whole lifecycle.
public struct UserTraceEnableObjectServiceTeardown: @unchecked Sendable {
  public let memoryObject: UInt64
  public let bitmapBytes: UInt64
  public let header: UnsafePointer<ObjectHeader>
  public let region: UnsafeMutableRawBufferPointer
  public let serviceMapping: UnsafeMutableRawBufferPointer?

  public init(
    memoryObject: UInt64, bitmapBytes: UInt64,
    header: UnsafePointer<ObjectHeader>, region: UnsafeMutableRawBufferPointer,
    serviceMapping: UnsafeMutableRawBufferPointer?
  ) {
    self.memoryObject = memoryObject
    self.bitmapBytes = bitmapBytes
    self.header = header
    self.region = region
    self.serviceMapping = serviceMapping
  }
}

/// Process and mapping facts handed to the memory composition when one
/// process view is rolled back or finally unmapped.
public struct UserTraceEnableObjectProcessTeardown: @unchecked Sendable {
  public let process: UInt64
  public let memoryObject: UInt64
  public let bitmapBytes: UInt64
  public let processMapping: UnsafeMutableRawBufferPointer

  public init(
    process: UInt64, memoryObject: UInt64, bitmapBytes: UInt64,
    processMapping: UnsafeMutableRawBufferPointer
  ) {
    self.process = process
    self.memoryObject = memoryObject
    self.bitmapBytes = bitmapBytes
    self.processMapping = processMapping
  }
}

/// Memory composition operation that removes the service's exact installed
/// mapping. The operation is intentionally total: removing a mapping the
/// composition itself installed must always be possible in bounded
/// memory-manager state.
public typealias UserTraceEnableObjectUnmapService =
  (UnsafeRawPointer?, UserTraceEnableObjectServiceTeardown) -> Void

/// Memory composition operation that removes one process's exact installed
/// mapping. As with the service unmap, this operation must be total in a
/// well-formed memory composition.
public typealias UserTraceEnableObjectUnmapProcess =
  (UnsafeRawPointer?, UserTraceEnableObjectProcessTeardown) -> Void

/// Memory composition operation that drops the enable object's kernel
/// reference after the service mapping and every process mapping are gone.
/// This is the object's exact-once release point.
public typealias UserTraceEnableObjectRelease =
  (UnsafeRawPointer?, UserTraceEnableObjectServiceTeardown) -> Void

/// Binding of memory-manager operations a canonical enable-object lifecycle
/// needs. The value is copyable composition glue; every piece of storage it
/// names must be pinned for the life of the kernel composition.
public struct UserTraceEnableObjectMapper: @unchecked Sendable {
  public let context: UnsafeRawPointer?
  public let mapService: UserTraceEnableObjectMapService
  public let mapProcess: UserTraceEnableObjectMapProcess
  public let unmapService: UserTraceEnableObjectUnmapService
  public let unmapProcess: UserTraceEnableObjectUnmapProcess
  public let releaseObject: UserTraceEnableObjectRelease

  public init(
    context: UnsafeRawPointer?,
    mapService: @escaping UserTraceEnableObjectMapService,
    mapProcess: @escaping UserTraceEnableObjectMapProcess,
    unmapService: @escaping UserTraceEnableObjectUnmapService,
    unmapProcess: @escaping UserTraceEnableObjectUnmapProcess,
    releaseObject: @escaping UserTraceEnableObjectRelease
  ) {
    self.context = context
    self.mapService = mapService
    self.mapProcess = mapProcess
    self.unmapService = unmapService
    self.unmapProcess = unmapProcess
    self.releaseObject = releaseObject
  }
}

/// Why the shared enable object could not be installed for the service.
public enum UserTraceEnableObjectInstallError: Equatable, Sendable, Error {
  /// This lifecycle already owns an installed enable object.
  case alreadyInstalled
  /// The memory-object provider refused or could not allocate canonical
  /// backing. Nothing was mapped or released by this lifecycle.
  case objectUnavailable
  /// The service mapping could not be installed. The object reference was
  /// released exactly once.
  case serviceMappingUnavailable
  /// The returned service mapping did not cover the canonical bitmap or did
  /// not expose the freshly zeroed initialized backing. It was unmapped and
  /// the object reference was released exactly once.
  case invalidServiceMapping
}

/// Why one process could not be associated with the installed enable object.
public enum UserTraceEnableProcessInstallError: Equatable, Sendable, Error {
  /// The shared object has not been installed for the service.
  case serviceUnavailable
  /// The process mapping could not be installed. Nothing changed.
  case processMappingUnavailable
  /// The returned process mapping did not cover the canonical bitmap. It was
  /// unmapped before this error returned.
  case invalidProcessMapping
  /// The fixed process association was occupied, malformed or generation
  /// retired. The process mapping was rolled back; no association became
  /// visible.
  case associationUnavailable
}

/// A successfully admitted process's enable-bitmap view. The process runtime
/// learns the exact mapping only as part of this successful atomic admission;
/// a rolled-back admission never exposes an address userspace may keep.
public struct UserTraceEnableProcessInstallation: @unchecked Sendable {
  public let token: UserTraceEnableObjectToken
  public let memoryObject: UInt64
  public let bitmapBytes: UInt64
  public let mapping: UserTraceEnableObjectMapping

  public init(
    token: UserTraceEnableObjectToken, memoryObject: UInt64,
    bitmapBytes: UInt64, mapping: UserTraceEnableObjectMapping
  ) {
    self.token = token
    self.memoryObject = memoryObject
    self.bitmapBytes = bitmapBytes
    self.mapping = mapping
  }

  /// Bind the zero-system-call reader over this admission's exact bitmap
  /// prefix. The caller keeps the process mapping alive through the object
  /// lifecycle until the token is withdrawn.
  public func reader() -> UserTraceEnableReader? {
    UserTraceEnableReader(bitmap: UnsafeRawBufferPointer(mapping.bitmap))
  }
}

/// The successfully installed service end of the shared enable object.
/// `memoryObject` is the boot-unique Memory-object KOID. The mapping is the
/// service's writable view of the canonical bitmap prefix.
public struct UserTraceEnableObjectInstallation: @unchecked Sendable {
  public let memoryObject: UInt64
  public let bitmapBytes: UInt64
  public let serviceMapping: UserTraceEnableObjectMapping

  init(
    memoryObject: UInt64, bitmapBytes: UInt64,
    serviceMapping: UserTraceEnableObjectMapping
  ) {
    self.memoryObject = memoryObject
    self.bitmapBytes = bitmapBytes
    self.serviceMapping = serviceMapping
  }

  /// Bind the service writing end over this installation's exact bitmap
  /// prefix. `references` is caller-pinned service-private storage with one
  /// count per bit, exactly as `UserTraceEnableBitmap` requires.
  public func writer(
    references: UnsafeMutableBufferPointer<UInt16>
  ) -> UserTraceEnableBitmap? {
    UserTraceEnableBitmap(bitmap: serviceMapping.bitmap, references: references)
  }
}

private struct UserTraceEnableObjectInstalled: @unchecked Sendable {
  let allocation: UserTraceEnableObjectAllocation
  let installation: UserTraceEnableObjectInstallation
}

/// Canonical creation, service mapping, process association, withdrawal and
/// release of the shared user trace enable-bitmap Memory object.
///
/// Installation allocates and validates the object, zeroes and initializes
/// its backing while it is private, installs and validates the service's
/// writable mapping, and only then makes the installation available to
/// process admission. Admitting a process installs its read-only mapping
/// before publishing the fixed association; failure rolls back that mapping.
/// Process withdrawal makes the association invisible before unmapping it.
///
/// The object may be closed only after every process association has been
/// withdrawn. Close then unmaps the service view and releases the object
/// exactly once. This type is noncopyable because that object reference and
/// the service mapping have one owner. Calls are serialized by the composing
/// process lifecycle; the association table itself remains atomic.
public struct UserTraceEnableObjectLifecycle: ~Copyable, @unchecked Sendable {
  public let provider: UserTraceEnableObjectProvider
  public let mapper: UserTraceEnableObjectMapper
  private var installed: UserTraceEnableObjectInstalled?

  public init(provider: UserTraceEnableObjectProvider, mapper: UserTraceEnableObjectMapper) {
    self.provider = provider
    self.mapper = mapper
  }

  /// The installed service facts, or nil before successful installation or
  /// after close. This is lookup evidence only; ownership remains here.
  public var service: UserTraceEnableObjectInstallation? { installed?.installation }

  private func serviceTeardown(
    _ installed: UserTraceEnableObjectInstalled,
    serviceMapping: UnsafeMutableRawBufferPointer?
  ) -> UserTraceEnableObjectServiceTeardown {
    UserTraceEnableObjectServiceTeardown(
      memoryObject: installed.installation.memoryObject,
      bitmapBytes: installed.installation.bitmapBytes,
      header: installed.allocation.header,
      region: installed.allocation.region,
      serviceMapping: serviceMapping)
  }

  private func processTeardown(
    process: UInt64, memoryObject: UInt64, bitmapBytes: UInt64,
    mapping: UnsafeMutableRawBufferPointer
  ) -> UserTraceEnableObjectProcessTeardown {
    UserTraceEnableObjectProcessTeardown(
      process: process, memoryObject: memoryObject,
      bitmapBytes: bitmapBytes, processMapping: mapping)
  }

  /// Create, initialize and map the shared object for the trace service.
  /// `ownerJob` is the object lifecycle's owning job and `bitmapBytes` the
  /// exact canonical bitmap size. On failure rollback has already run: any
  /// service mapping installed by the callback is removed and the object
  /// reference is released exactly once.
  public mutating func installService(
    ownerJob: UInt64, bitmapBytes: UInt64
  ) -> Result<UserTraceEnableObjectInstallation, UserTraceEnableObjectInstallError> {
    guard installed == nil else { return .failure(.alreadyInstalled) }
    guard ownerJob != 0,
      let allocation = provider.bitmap(ownerJob: ownerJob, bytes: bitmapBytes)
    else { return .failure(.objectUnavailable) }

    let memoryObject = allocation.header.pointee.koid
    func allocationTeardown(
      serviceMapping: UnsafeMutableRawBufferPointer?
    ) -> UserTraceEnableObjectServiceTeardown {
      UserTraceEnableObjectServiceTeardown(
        memoryObject: memoryObject, bitmapBytes: bitmapBytes,
        header: allocation.header, region: allocation.region,
        serviceMapping: serviceMapping)
    }
    func failed(
      _ error: UserTraceEnableObjectInstallError,
      serviceMapping: UnsafeMutableRawBufferPointer? = nil
    ) -> Result<UserTraceEnableObjectInstallation, UserTraceEnableObjectInstallError> {
      if serviceMapping != nil {
        mapper.unmapService(mapper.context, allocationTeardown(serviceMapping: serviceMapping))
      }
      mapper.releaseObject(mapper.context, allocationTeardown(serviceMapping: nil))
      return .failure(error)
    }

    guard initializeUserTraceEnableObject(allocation) != nil
    else { return failed(.objectUnavailable) }

    guard let serviceRawMapping = mapper.mapService(mapper.context, allocation)
    else { return failed(.serviceMappingUnavailable) }
    guard let serviceMapping = UserTraceEnableObjectMapping(
      mapping: serviceRawMapping, bitmapBytes: bitmapBytes),
      serviceMapping.zeroed
    else { return failed(.invalidServiceMapping, serviceMapping: serviceRawMapping) }

    let installation = UserTraceEnableObjectInstallation(
      memoryObject: memoryObject, bitmapBytes: bitmapBytes,
      serviceMapping: serviceMapping)
    installed = UserTraceEnableObjectInstalled(
      allocation: allocation, installation: installation)
    return .success(installation)
  }

  /// Install and publish one process's read-only association with the shared
  /// bitmap. The process mapping operation runs before association
  /// publication, but userspace must not be given its address unless the
  /// whole operation succeeds. On failure the mapping is rolled back before
  /// the error returns.
  public func publishProcess(
    _ key: UserTraceProcessKey,
    space: borrowing UserTraceEnableObjectSpace
  ) -> Result<UserTraceEnableProcessInstallation, UserTraceEnableProcessInstallError> {
    guard let installed else { return .failure(.serviceUnavailable) }
    guard key.koid != 0 else { return .failure(.associationUnavailable) }
    guard let rawMapping = mapper.mapProcess(
      mapper.context, key, installed.allocation)
    else { return .failure(.processMappingUnavailable) }
    let memoryObject = installed.installation.memoryObject
    let bitmapBytes = installed.installation.bitmapBytes

    func rollback(_ mapping: UnsafeMutableRawBufferPointer) {
      mapper.unmapProcess(
        mapper.context,
        processTeardown(
          process: key.koid, memoryObject: memoryObject,
          bitmapBytes: bitmapBytes, mapping: mapping))
    }

    guard let mapping = UserTraceEnableObjectMapping(
      mapping: rawMapping, bitmapBytes: bitmapBytes)
    else {
      rollback(rawMapping)
      return .failure(.invalidProcessMapping)
    }
    guard let token = space.publish(
      process: key, memoryObject: memoryObject, mapping: mapping)
    else {
      rollback(rawMapping)
      return .failure(.associationUnavailable)
    }
    return .success(UserTraceEnableProcessInstallation(
      token: token, memoryObject: memoryObject,
      bitmapBytes: bitmapBytes, mapping: mapping))
  }

  /// Withdraw and unmap exactly the association `token` names. Nil means the
  /// token is stale, the association belongs to another enable object, or
  /// another owner has already withdrawn it. Successful return is the exact
  /// process teardown facts after unmapping.
  @discardableResult
  public func withdrawProcess(
    _ token: UserTraceEnableObjectToken,
    space: borrowing UserTraceEnableObjectSpace
  ) -> UserTraceEnableObjectProcessTeardown? {
    guard let installed,
      let prior = space.association(slot: token.slot),
      prior.token == token,
      prior.memoryObject == installed.installation.memoryObject,
      let withdrawal = space.withdraw(token)
    else { return nil }
    let facts = processTeardown(
      process: withdrawal.process, memoryObject: withdrawal.memoryObject,
      bitmapBytes: withdrawal.bitmapBytes, mapping: withdrawal.mapping)
    mapper.unmapProcess(mapper.context, facts)
    return facts
  }

  /// Withdraw and unmap the current enable-bitmap association of an ending
  /// process. The complete key prevents process-slot reuse from tearing down
  /// the replacement process's mapping.
  @discardableResult
  public func withdrawProcess(
    _ key: UserTraceProcessKey,
    space: borrowing UserTraceEnableObjectSpace
  ) -> UserTraceEnableObjectProcessTeardown? {
    guard let association = space.association(process: key) else { return nil }
    return withdrawProcess(association.token, space: space)
  }

  /// Close the shared object after every process association has been
  /// withdrawn. False means no object is installed or process associations
  /// remain. On success the service mapping has been unmapped and the object
  /// reference released exactly once; this lifecycle can install a fresh
  /// object only in a later recording-service generation.
  @discardableResult
  public mutating func close(
    space: borrowing UserTraceEnableObjectSpace
  ) -> Bool {
    guard let installed, space.activeCount == 0 else { return false }
    let mapping = installed.installation.serviceMapping.mapping
    mapper.unmapService(
      mapper.context, serviceTeardown(installed, serviceMapping: mapping))
    mapper.releaseObject(
      mapper.context, serviceTeardown(installed, serviceMapping: nil))
    self.installed = nil
    return true
  }
}
