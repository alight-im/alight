/// The result of creating the kernel's fixed boot-resource population.
public enum BootResourceCreation: Equatable, Sendable {
  /// Every resource object was created, registered exactly once, and sealed.
  case created
  /// The caller supplied fewer than `TarwinResourceKind.kindCount` object slots.
  case insufficientStorage
  /// Object identity was exhausted before this kind could be created.
  case identityExhausted(TarwinResourceKind)
  /// A pre-existing or sealed directory rejected this kind. Any resources the
  /// creation edge had already made were removed and destroyed before return.
  case registrationRejected(TarwinResourceKind, ResourceRegistration)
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
  /// The resource kind occupying `index` in the fixed boot population. The
  /// explicit mapping is deliberate: the boot population is exactly the ten
  /// §9.4 authorities, not a reflection-driven scan that can drift silently.
  @_semantics("tarwin.context.any")
  private static func kind(at index: Int) -> TarwinResourceKind {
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
    default: preconditionFailure("boot resource index outside the fixed population")
    }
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
    directory: inout ResourceDirectory
  ) {
    var slot = count
    while slot > 0 {
      slot -= 1
      let object = unsafe storage.baseAddress!.advanced(by: slot)
      _ = unsafe directory.remove(object.pointee, kind: kind(at: slot))
      let action = unsafe object.pointee.release()
      precondition(action == .destroy)
      unsafe object.deinitialize(count: 1)
    }
  }

  /// Create, register and seal the complete fixed resource population.
  /// `ownerJob` is supplied by the kernel composition (normally the root or
  /// tessera.init job); object ownership is accounting identity and does not
  /// change which singleton kind authorizes a privileged call.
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
    guard storage.count >= TarwinResourceKind.kindCount else { return .insufficientStorage }
    let base = storage.baseAddress!
    var initialized = 0
    for index in 0..<TarwinResourceKind.kindCount {
      let resourceKind = kind(at: index)
      guard
        let header = ObjectHeader(
          source: source, ownerJob: ownerJob, kind: TarwinKind.resource,
          maximumRights: ResourceDirectory.maximumRights)
      else {
        unsafe rollback(storage, count: initialized, directory: &directory)
        return .identityExhausted(resourceKind)
      }
      let object = unsafe base.advanced(by: index)
      unsafe object.initialize(to: header)
      initialized += 1
      let registration = unsafe directory.register(object.pointee, kind: resourceKind)
      guard registration == .created else {
        unsafe rollback(storage, count: initialized, directory: &directory)
        return .registrationRejected(resourceKind, registration)
      }
    }
    directory.seal()
    return .created
  }
}
