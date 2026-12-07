import TarwinObject

// Canonical thread-lifecycle composition of §28.2's per-thread user trace
// ring Memory objects. The memory manager owns addresses and object storage;
// this type owns only the order and rollback relation that makes one ring
// installation or teardown exact.

/// Object, backing and mapping facts handed to the memory composition during
/// rollback or final teardown. The callbacks must treat them as borrowed:
/// the lifecycle passes ownership only through the documented release call.
public struct UserTraceRingObjectTeardown: @unchecked Sendable {
  public let thread: UInt64
  public let process: UInt64
  public let capacity: UInt64
  public let header: UnsafePointer<ObjectHeader>
  public let region: UnsafeMutableRawBufferPointer
  public let processMapping: UnsafeMutableRawBufferPointer?
  public let serviceMapping: UnsafeMutableRawBufferPointer?

  /// Make teardown facts for a memory-composition callback. This initializer
  /// does not transfer object or mapping ownership; it exists so a test or
  /// composition adapter can describe the exact callback contract.
  public init(
    thread: UInt64, process: UInt64, capacity: UInt64,
    header: UnsafePointer<ObjectHeader>, region: UnsafeMutableRawBufferPointer,
    processMapping: UnsafeMutableRawBufferPointer?,
    serviceMapping: UnsafeMutableRawBufferPointer?
  ) {
    self.thread = thread
    self.process = process
    self.capacity = capacity
    self.header = header
    self.region = region
    self.processMapping = processMapping
    self.serviceMapping = serviceMapping
  }
}

/// Memory composition operation that installs one mapping of a newly
/// initialized ring object. Arguments are the mapper context, thread key,
/// owning process identity and validated object allocation. The result is the
/// whole canonical ring mapping in that address space, or nil with no mapping
/// installed. The implementation decides addresses and enforces the rights
/// already named by `UserTraceMemoryRights`.
public typealias UserTraceRingObjectMap =
  (UnsafeRawPointer?, UserTraceThreadKey, UInt64, UserTraceRingObjectAllocation)
  -> UnsafeMutableRawBufferPointer?

/// Memory composition operation that removes one exact installed mapping.
/// The operation is intentionally total: removing a mapping the composition
/// itself installed must always be possible in bounded memory-manager state.
/// If removal is impossible because the composition is damaged, the callback
/// must fail closed in that composition rather than return while the bytes
/// remain reachable.
public typealias UserTraceRingObjectUnmap =
  (UnsafeRawPointer?, UserTraceRingObjectTeardown) -> Void

/// Memory composition operation that drops the kernel object reference after
/// every installed mapping has been removed. This is the object's exact-once
/// release point; it is called even when installation is rolled back before
/// association publication.
public typealias UserTraceRingObjectRelease =
  (UnsafeRawPointer?, UserTraceRingObjectTeardown) -> Void

/// Binding of the memory-manager operations a canonical user-ring lifecycle
/// needs. The value is copyable composition glue; all storage it names must
/// be pinned for the life of the kernel composition.
public struct UserTraceRingObjectMapper: @unchecked Sendable {
  public let context: UnsafeRawPointer?
  public let mapProcess: UserTraceRingObjectMap
  public let mapService: UserTraceRingObjectMap
  public let unmapProcess: UserTraceRingObjectUnmap
  public let unmapService: UserTraceRingObjectUnmap
  public let releaseObject: UserTraceRingObjectRelease

  public init(
    context: UnsafeRawPointer?,
    mapProcess: @escaping UserTraceRingObjectMap,
    mapService: @escaping UserTraceRingObjectMap,
    unmapProcess: @escaping UserTraceRingObjectUnmap,
    unmapService: @escaping UserTraceRingObjectUnmap,
    releaseObject: @escaping UserTraceRingObjectRelease
  ) {
    self.context = context
    self.mapProcess = mapProcess
    self.mapService = mapService
    self.unmapProcess = unmapProcess
    self.unmapService = unmapService
    self.releaseObject = releaseObject
  }
}

/// Why a thread ring could not be installed as one exact object lifecycle.
/// Every failure is atomic with respect to externally visible state: either
/// no mapping was installed, or rollback removed the mappings already made;
/// the created object reference is released exactly once in either case.
public enum UserTraceRingObjectInstallError: Equatable, Sendable, Error {
  /// The memory-object provider refused or could not allocate canonical
  /// backing. Nothing was mapped or published.
  case objectUnavailable
  /// The provider returned an object whose backing could not be canonicalized
  /// as the requested `TUTR` ring. The object reference was released.
  case invalidObject
  /// The process mapping could not be installed. The object reference was
  /// released and no service mapping or association exists.
  case processMappingUnavailable
  /// The service mapping could not be installed. The process mapping was
  /// rolled back before the object reference was released.
  case serviceMappingUnavailable
  /// A returned mapping did not expose the initialized canonical ring with
  /// the requested capacity. Both mapping sides were rolled back and the
  /// object reference was released.
  case invalidMapping
  /// The fixed thread association was occupied, malformed or generation
  /// retired. Both mappings were rolled back and the object reference was
  /// released; no association became visible.
  case associationUnavailable
}

/// A successfully installed thread ring. `memoryObject` is the boot-unique
/// Memory-object KOID the trace service must use when publishing its export
/// association; the token is the generation-checked kernel association.
public struct UserTraceRingObjectInstallation: @unchecked Sendable {
  public let token: UserTraceRingObjectToken
  public let memoryObject: UInt64
  public let mappings: UserTraceRingObjectMappings

  init(
    token: UserTraceRingObjectToken, memoryObject: UInt64,
    mappings: UserTraceRingObjectMappings
  ) {
    self.token = token
    self.memoryObject = memoryObject
    self.mappings = mappings
  }
}

/// Canonical creation, mapping, association, withdrawal and release of one
/// thread's user trace ring Memory object.
///
/// The lifecycle enforces the only safe order across the object and memory
/// manager boundary: allocate and validate the Memory object, zero and
/// canonicalize its backing while it is private, install the writable process
/// mapping and read-only service mapping, validate both mappings, publish the
/// fixed thread association, and only then let the thread runtime learn the
/// process mapping. Failure before association unwinds in reverse order and
/// releases the object exactly once. Withdrawal first makes the association
/// invisible through `UserTraceRingObjectSpace`, then unmaps service and
/// process views and releases the object exactly once.
///
/// This type owns neither the object provider nor mapper storage. Calls for
/// one thread are serialized by the thread lifecycle caller; the underlying
/// association table remains atomic so a racing direct operation cannot
/// publish the same slot twice.
public struct UserTraceRingObjectLifecycle: @unchecked Sendable {
  public let provider: UserTraceRingObjectProvider
  public let mapper: UserTraceRingObjectMapper

  public init(provider: UserTraceRingObjectProvider, mapper: UserTraceRingObjectMapper) {
    self.provider = provider
    self.mapper = mapper
  }

  private func teardown(
    thread: UInt64, process: UInt64, allocation: UserTraceRingObjectAllocation,
    processMapping: UnsafeMutableRawBufferPointer?,
    serviceMapping: UnsafeMutableRawBufferPointer?
  ) -> UserTraceRingObjectTeardown {
    UserTraceRingObjectTeardown(
      thread: thread, process: process, capacity: allocation.capacity,
      header: allocation.header, region: allocation.region,
      processMapping: processMapping, serviceMapping: serviceMapping)
  }

  private func rollback(_ facts: UserTraceRingObjectTeardown) {
    if facts.serviceMapping != nil {
      mapper.unmapService(mapper.context, facts)
    }
    if facts.processMapping != nil {
      mapper.unmapProcess(mapper.context, facts)
    }
    mapper.releaseObject(mapper.context, facts)
  }

  /// Create, initialize, map and publish the canonical ring of `key`'s
  /// thread. `process` is the process identity carried by the association and
  /// given to both mapping operations; `ownerJob` is the object lifecycle's
  /// owning job. On success the object reference and mappings are owned by the
  /// published association until `withdraw` or `withdrawThread`; on failure
  /// rollback has already run and no object ownership remains with this value.
  public func install(
    thread key: UserTraceThreadKey, process: UInt64, ownerJob: UInt64,
    capacity: UInt64,
    space: borrowing UserTraceRingObjectSpace
  ) -> Result<UserTraceRingObjectInstallation, UserTraceRingObjectInstallError> {
    guard key.koid != 0, process != 0, ownerJob != 0,
      let allocation = provider.ring(ownerJob: ownerJob, capacity: capacity)
    else { return .failure(.objectUnavailable) }

    func failed(
      _ error: UserTraceRingObjectInstallError,
      processMapping: UnsafeMutableRawBufferPointer? = nil,
      serviceMapping: UnsafeMutableRawBufferPointer? = nil
    ) -> Result<UserTraceRingObjectInstallation, UserTraceRingObjectInstallError> {
      rollback(teardown(
        thread: key.koid, process: process, allocation: allocation,
        processMapping: processMapping, serviceMapping: serviceMapping))
      return .failure(error)
    }

    guard UserTraceRingMemory(region: allocation.region, capacity: allocation.capacity) != nil
    else { return failed(.invalidObject) }

    guard let processMapping = mapper.mapProcess(
      mapper.context, key, process, allocation)
    else { return failed(.processMappingUnavailable) }

    guard let serviceMapping = mapper.mapService(
      mapper.context, key, process, allocation)
    else { return failed(.serviceMappingUnavailable, processMapping: processMapping) }

    guard let mappings = UserTraceRingObjectMappings(
      process: processMapping, service: serviceMapping, capacity: allocation.capacity),
      mappings.initiallyEmpty
    else {
      return failed(
        .invalidMapping, processMapping: processMapping, serviceMapping: serviceMapping)
    }

    guard let token = space.publishCanonicalized(
      thread: key, process: process, allocation: allocation, mappings: mappings)
    else {
      return failed(
        .associationUnavailable,
        processMapping: processMapping, serviceMapping: serviceMapping)
    }
    return .success(UserTraceRingObjectInstallation(
      token: token, memoryObject: allocation.header.pointee.koid, mappings: mappings))
  }

  /// Withdraw and retire exactly the association `token` names. Nil means the
  /// token is stale, was not published through the canonical installed-object
  /// lifecycle, or another owner has already withdrawn it. Successful return
  /// is the teardown facts after unmapping and exact-once object release.
  @discardableResult
  public func withdraw(
    _ token: UserTraceRingObjectToken,
    space: borrowing UserTraceRingObjectSpace
  ) -> UserTraceRingObjectTeardown? {
    // Refuse legacy incomplete associations before withdrawal rather than
    // consuming their only ownership fact and then being unable to unmap.
    guard let prior = space.association(slot: token.slot),
      prior.token == token,
      prior.mappings != nil,
      let withdrawal = space.withdraw(token),
      let mappings = withdrawal.mappings
    else { return nil }
    let facts = UserTraceRingObjectTeardown(
      thread: withdrawal.thread, process: withdrawal.process,
      capacity: withdrawal.capacity, header: withdrawal.header,
      region: withdrawal.region,
      processMapping: mappings.process, serviceMapping: mappings.service)
    rollback(facts)
    return facts
  }

  /// Withdraw and retire the current ring association of an ending thread.
  /// The complete key prevents a thread-slot reuse from tearing down the
  /// replacement thread's object.
  @discardableResult
  public func withdrawThread(
    _ key: UserTraceThreadKey,
    space: borrowing UserTraceRingObjectSpace
  ) -> UserTraceRingObjectTeardown? {
    guard let association = space.association(thread: key) else { return nil }
    return withdraw(association.token, space: space)
  }
}
