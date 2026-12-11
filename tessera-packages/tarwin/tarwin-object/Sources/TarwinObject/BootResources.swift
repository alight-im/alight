/// The result of creating the kernel's fixed boot-resource population.
public enum BootResourceCreation: Equatable, Sendable {
  /// Every resource object was created, registered exactly once, and sealed.
  case created
  /// The caller supplied fewer than `TarwinResourceKind.kindCount` object slots.
  case insufficientStorage
  /// Object identity was exhausted before this kind could be created.
  case identityExhausted(TarwinResourceKind)
  /// The owning job or its ancestry refused the fixed object-plus-registry
  /// memory charge before this kind could be created.
  case memoryRefused(TarwinResourceKind)
  /// A pre-existing or sealed directory rejected this kind. Any resources the
  /// creation edge had already made were removed and destroyed before return.
  case registrationRejected(TarwinResourceKind, ResourceRegistration)
}

/// The ten handle names installed in tessera.init's table, indexed by the
/// fixed boot-resource population order. Zero means no name was installed;
/// successful handoff never exposes a zero member because zero is never a
/// valid handle.
public struct BootResourceHandles: Equatable, Sendable {
  public internal(set) var names = InlineArray<10, UInt64>(repeating: 0)

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public static func == (left: BootResourceHandles, right: BootResourceHandles) -> Bool {
    for index in 0..<TarwinResourceKind.kindCount where left.names[index] != right.names[index] {
      return false
    }
    return true
  }

  /// The handle tessera.init holds for `kind` after a successful handoff.
  @_semantics("tarwin.context.any")
  public func name(for kind: TarwinResourceKind) -> UInt64 {
    names[Int(kind.rawValue)]
  }
}

/// The result of giving the boot-resource population to tessera.init.
public enum BootResourceHandoff: Equatable, Sendable {
  /// Every resource became a closeable Transfer+Inspect capability in the
  /// init process's handle table. Installation is intentionally not move
  /// installation: Transfer must survive in init so the one mandated service
  /// handoff can happen, and is narrowed only when that handoff is installed
  /// in the receiving service.
  case installed(BootResourceHandles)
  /// The object storage had fewer than ten entries.
  case insufficientStorage
  /// An entry was not a live, correctly registered Resource object with the
  /// exact boot maximum rights. Nothing was installed.
  case invalidPopulation(TarwinResourceKind)
  /// The init table could not hold the fixed population. Nothing was
  /// installed, because preflight happens before publication.
  case tableLimit
  /// A theoretically impossible installation refusal after preflight. Every
  /// earlier name was removed before return, so the edge still has no partial
  /// user-visible result.
  case installationRefused(TarwinResourceKind)
}

/// Atomic creation of the ten privileged Resource objects named by Tarwin
/// §9.4. Boot has one exact publication edge: either every singleton exists,
/// is registered under its own kind and the directory is sealed, or no object
/// made by this edge remains initialized or registered.
///
/// The object storage is caller-pinned. On `.created`, slots
/// `0..<TarwinResourceKind.kindCount` are initialized in `TarwinResourceKind`
/// raw-value order and each carries the caller's one kernel reference. On
/// every refusal those slots are left uninitialized, so the caller must not
/// read or deinitialize them. The created objects never duplicate one
/// another's identity: koid issuance is monotonic and never reused.
public enum BootResources {
  /// The resource kind occupying `index` in the fixed boot population, or nil
  /// outside it. The explicit mapping is deliberate: the boot population is
  /// exactly the ten §9.4 authorities, not a reflection-driven scan that can
  /// drift silently.
  @_semantics("tarwin.context.any")
  public static func populationKind(at index: Int) -> TarwinResourceKind? {
    switch index {
    case 0: return .launch
    case 1: return .deviceRoot
    case 2: return .namespace
    case 3: return .power
    case 4: return .clock
    case 5: return .debug
    case 6: return .probe
    case 7: return .security
    case 8: return .network
    case 9: return .hypervisor
    default: return nil
    }
  }

  @_semantics("tarwin.context.any")
  private static func kind(at index: Int) -> TarwinResourceKind {
    guard let kind = populationKind(at: index) else {
      preconditionFailure("boot resource index outside the fixed population")
    }
    return kind
  }

  /// Destroy resources `0..<count` in reverse creation order. A registration
  /// refusal can race no other boot mutation because the directory mutation
  /// lane is the caller's; removing by exact object identity therefore cannot
  /// disturb a registration this edge did not make.
  // Invariant: the first `count` object slots are initialized and were made
  // by this creation edge; their only reference is the one construction made.
  @_semantics("tarwin.context.any")
  private static func rollback(
    _ storage: UnsafeMutableBufferPointer<ObjectHeader>, count: Int,
    directory: inout ResourceDirectory,
    reclaimMemory: (borrowing ObjectHeader) -> Void
  ) {
    var slot = count
    while slot > 0 {
      slot -= 1
      let object = unsafe storage.baseAddress!.advanced(by: slot)
      _ = unsafe directory.remove(object.pointee, kind: kind(at: slot))
      let action = unsafe object.pointee.release()
      precondition(action == .destroy)
      unsafe reclaimMemory(object.pointee)
      unsafe object.deinitialize(count: 1)
    }
  }

  /// The shared fixed-population creation edge. `makeHeader` reports memory
  /// admission separately through its inout evidence; `reclaimMemory` is the
  /// exact rollback half of whatever admission scheme made that header.
  // Invariant: `storage` is pinned, uninitialized in its first ten elements
  // and remains alive for the kernel lifetime after success. `source` is the
  // kernel's one monotonic identity source.
  @_semantics("tarwin.context.any")
  @discardableResult
  @unsafe private static func create(
    into storage: UnsafeMutableBufferPointer<ObjectHeader>,
    source: borrowing KoidSource,
    ownerJob: UInt64,
    directory: inout ResourceDirectory,
    makeHeader: (TarwinResourceKind, inout Bool) -> ObjectHeader?,
    reclaimMemory: (borrowing ObjectHeader) -> Void
  ) -> BootResourceCreation {
    guard storage.count >= TarwinResourceKind.kindCount else { return .insufficientStorage }
    let base = storage.baseAddress!
    var initialized = 0
    for index in 0..<TarwinResourceKind.kindCount {
      let resourceKind = kind(at: index)
      var memoryAdmissionRefused = false
      guard let header = makeHeader(resourceKind, &memoryAdmissionRefused) else {
        unsafe rollback(
          storage, count: initialized, directory: &directory, reclaimMemory: reclaimMemory)
        return memoryAdmissionRefused
          ? .memoryRefused(resourceKind) : .identityExhausted(resourceKind)
      }
      let object = unsafe base.advanced(by: index)
      unsafe object.initialize(to: header)
      initialized += 1
      let registration = unsafe directory.register(object.pointee, kind: resourceKind)
      guard registration == .created else {
        unsafe rollback(
          storage, count: initialized, directory: &directory, reclaimMemory: reclaimMemory)
        return .registrationRejected(resourceKind, registration)
      }
    }
    directory.seal()
    return .created
  }

  /// Create, register and seal the complete fixed resource population without
  /// job-memory accounting. `ownerJob` is supplied by the kernel composition;
  /// object ownership is accounting identity and does not change which
  /// singleton kind authorizes a privileged call.
  ///
  /// Registration order is the kind numbering itself. That makes rollback an
  /// exact reverse-order destruction edge and keeps the operation independent
  /// of object, process or job population: the boot population is ten, never
  /// a scan of the system.
  // Invariant: `storage` is pinned, uninitialized in its first ten elements
  // and remains alive for the kernel lifetime after success. `source` is the
  // kernel's one monotonic identity source.
  @_semantics("tarwin.context.any")
  @discardableResult
  @unsafe public static func create(
    into storage: UnsafeMutableBufferPointer<ObjectHeader>,
    source: borrowing KoidSource,
    ownerJob: UInt64,
    directory: inout ResourceDirectory
  ) -> BootResourceCreation {
    unsafe create(
      into: storage, source: source, ownerJob: ownerJob, directory: &directory,
      makeHeader: { _, _ in
        ObjectHeader(
          source: source, ownerJob: ownerJob, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)
      },
      reclaimMemory: { _ in })
  }

  /// The production job-accounted creation edge. The caller holds the tree's
  /// mutation serialization for the whole fixed population. Every Resource is
  /// charged for its header plus its occupied `ResourceSlot`; rollback
  /// reverses those exact charges before return. Omitting this overload is
  /// the unaccounted host/test form, not the production composition.
  // Invariant: as the unaccounted `create`, with `tree` serialized by the
  // caller for creation and rollback.
  @_semantics("tarwin.context.any")
  @discardableResult
  @unsafe public static func create(
    into storage: UnsafeMutableBufferPointer<ObjectHeader>,
    source: borrowing KoidSource,
    ownerJob: UInt64,
    directory: inout ResourceDirectory,
    memoryTree tree: borrowing JobTree
  ) -> BootResourceCreation {
    let registrationBytes = UInt64(MemoryLayout<ResourceSlot>.stride)
    return unsafe create(
      into: storage, source: source, ownerJob: ownerJob, directory: &directory,
      makeHeader: { _, memoryAdmissionRefused in
        ObjectLifetime.createAccountedHeader(
          source: source, tree: tree, ownerJob: ownerJob,
          kind: TarwinKind.resource, maximumRights: ResourceDirectory.maximumRights,
          additionalBytes: registrationBytes, memoryAdmissionRefused: &memoryAdmissionRefused)
      },
      reclaimMemory: { object in
        let reclamation = ObjectLifetime.reclaimMemory(of: object, in: tree)
        if case .released = reclamation {} else {
          preconditionFailure("accounted boot resource rollback could not reverse its charge")
        }
      })
  }

  /// Give the complete registered boot-resource population to tessera.init.
  /// This is the second half of §9.4's boot edge after `create`: init receives
  /// every singleton as a closeable capability carrying Transfer and Inspect,
  /// so it can make exactly the one service handoff. `install` is used rather
  /// than move installation because the narrowing of RS-001 belongs at the
  /// receiving service boundary, not in init's own authority.
  ///
  /// The edge is atomic even though table insertion is naturally sequential:
  /// the whole fixed population and capacity are validated before the first
  /// publication, and an impossible post-preflight refusal closes precisely
  /// the names installed by this call while they are still inside the locked
  /// boot handoff. No rollback name can have escaped to userspace or admitted
  /// an operation, so withdrawal has no revocation propagation.
  // Invariant: `storage` is the pinned initialized population produced by
  // `create` and stays alive independently of the handles installed here;
  // `retire` is the composition's object retirement lane used only for the
  // logically impossible destruction of a rollback object.
  @_semantics("tarwin.context.any")
  @unsafe public static func installInInit(
    from storage: UnsafeBufferPointer<ObjectHeader>,
    directory: borrowing ResourceDirectory,
    into table: inout HandleTable,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> BootResourceHandoff {
    guard storage.count >= TarwinResourceKind.kindCount else { return .insufficientStorage }
    guard let base = storage.baseAddress else { return .insufficientStorage }
    for index in 0..<TarwinResourceKind.kindCount {
      let resourceKind = kind(at: index)
      let object = unsafe base.advanced(by: index)
      guard unsafe object.pointee.kind == TarwinKind.resource,
        unsafe object.pointee.maximumRights == ResourceDirectory.maximumRights,
        unsafe object.pointee.released == false,
        directory.registers(koid: unsafe object.pointee.koid, kind: resourceKind)
      else { return .invalidPopulation(resourceKind) }
    }
    guard table.freeCount >= TarwinResourceKind.kindCount else { return .tableLimit }

    var handles = BootResourceHandles()
    var installed = 0
    for index in 0..<TarwinResourceKind.kindCount {
      let resourceKind = kind(at: index)
      let object = unsafe base.advanced(by: index)
      switch unsafe table.install(object, rights: ResourceDirectory.maximumRights) {
      case .installed(let name):
        handles.names[index] = name
        installed += 1
      case .invalidHandle, .accessDenied, .limit:
        while installed > 0 {
          installed -= 1
          let name = handles.names[installed]
          handles.names[installed] = 0
          _ = unsafe table.closeDetailed(name, retire: retire)
        }
        return .installationRefused(resourceKind)
      }
    }
    return .installed(handles)
  }
}
