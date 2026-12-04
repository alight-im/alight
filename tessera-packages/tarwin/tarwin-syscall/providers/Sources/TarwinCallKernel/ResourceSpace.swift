import TarwinObject

/// The outcome of creating one §9.4 Resource object at boot.
@unsafe
public enum KernelResourceCreation {
  /// The object, holding the creator's one reference. The boot code either
  /// installs that authority in the first process's table or drops the
  /// reference through the normal object-destruction path.
  case created(UnsafePointer<ObjectHeader>)
  case duplicate
  case sealed
  case exhausted
}

/// Boot-time creation and destruction of the ten singleton Resource objects
/// (Tarwin §9.4). The object layer's directory is only evidence of which
/// singleton a live Resource object is; the object and its handles remain the
/// authority. Headers are fixed pinned storage. A destroyed header is not
/// reused: resources are created once during boot, and failing to install one
/// is a boot failure rather than a reason to make a second object with the
/// same authority. `create` and `seal` are the boot phase's serialized
/// operations; destruction needs no lock because the final reference is unique.
@safe
public struct KernelResourceSpace: ~Copyable, @unchecked Sendable {
  private let headers: PinnedSlab<ObjectHeader>
  private let directory: UnsafeMutablePointer<ResourceDirectory>
  private let koids: UnsafePointer<KoidSource>
  private var attempted: UInt32 = 0

  /// `headers` may be uninitialized and must have exactly one slot for every
  /// resource kind. `directory` is the object layer's pinned registry, initialized
  /// before the space is made and mutated only through the space. The koid
  /// source outlives the space.
  // Invariant: The caller's promise above, taken once. Header slots are
  // initialized only for a kind whose bit is not set in `attempted`.
  @_semantics("tarwin.context.any")
  public init?(
    koids: UnsafePointer<KoidSource>,
    headers: UnsafeMutableBufferPointer<ObjectHeader>,
    directory: UnsafeMutablePointer<ResourceDirectory>
  ) {
    guard headers.count == TarwinResourceKind.kindCount,
      let headers = unsafe PinnedSlab(headers)
    else { return nil }
    unsafe self.koids = koids
    self.headers = headers
    unsafe self.directory = directory
  }

  /// Make the singleton object of `kind`, before the directory is sealed.
  /// The successful result carries one kernel reference belonging to the
  /// caller; publication in a handle table retains the object separately.
  // Invariant: A slot whose attempted bit is zero has never been initialized,
  // and one whose bit is set is never reused, whether creation succeeded or
  // failed before publication.
  @_semantics("tarwin.context.any")
  public mutating func create(kind: TarwinResourceKind, ownerJob: UInt64) -> KernelResourceCreation {
    if unsafe directory.pointee.isSealed { return unsafe .sealed }
    let kindBit = UInt32(1) << kind.rawValue
    if attempted & kindBit != 0 { return unsafe .duplicate }
    attempted |= kindBit
    guard let header = unsafe ObjectHeader(
      source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.resource,
      maximumRights: ResourceDirectory.maximumRights)
    else { return unsafe .exhausted }
    let slot = Int(kind.rawValue)
    headers.initialize(slot, to: header)
    let pointer = unsafe UnsafePointer(headers.address(slot))
    switch unsafe directory.pointee.register(pointer.pointee, kind: kind) {
    case .created:
      return unsafe .created(pointer)
    case .duplicate:
      destroyUnpublished(slot)
      return unsafe .duplicate
    case .sealed:
      destroyUnpublished(slot)
      return unsafe .sealed
    case .wrongType, .wrongRights:
      // Construction above fixes type and rights. These are impossible
      // unless the caller broke the space's exclusive-directory contract;
      // fail closed without publishing the header.
      destroyUnpublished(slot)
      return unsafe .exhausted
    }
  }

  /// An object that was initialized but never published held exactly its
  /// creator reference, so releasing it is the whole destruction and no read
  /// epoch can name it. Its fixed slot is never reused, so the dead header's
  /// storage simply remains part of the boot space.
  // Invariant: `slot` was just initialized above and no address of it escaped.
  @_semantics("tarwin.context.any")
  private func destroyUnpublished(_ slot: Int) {
    let header = unsafe UnsafePointer(headers.address(slot))
    _ = unsafe header.pointee.release()
  }

  /// Seal the registry when boot has created and distributed the resources.
  // Invariant: `directory` is the pinned registry the initializer was
  // promised, and sealing is one of the boot phase's serialized operations.
  @_semantics("tarwin.context.any")
  public func seal() {
    unsafe directory.pointee.seal()
  }

  /// The last reference to `header` has gone. True means this space owned the
  /// object: its singleton registration is removed and its fixed storage is
  /// never reused. False leaves destruction with the caller.
  // Invariant: The final-release contract makes concurrent registration
  // impossible: a thread reading the registry through a live object reference
  // keeps that reference from being the final one.
  @_semantics("tarwin.context.any")
  public func retire(_ header: UnsafePointer<ObjectHeader>) -> Bool {
    guard let slot = unsafe headers.slot(of: UnsafeRawPointer(header)),
      let kind = TarwinResourceKind(rawValue: UInt32(slot))
    else { return false }
    _ = unsafe directory.pointee.remove(header.pointee, kind: kind)
    return true
  }
}
