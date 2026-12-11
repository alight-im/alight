import Synchronization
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

/// The outcome of installing the ten boot Resource objects in the first
/// process's handle table.
public enum KernelResourceBootSetOutcome: Equatable {
  case installed
  case invalidArgument
  case duplicate
  case sealed
  case exhausted
  case limit
  case installFailed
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
  // The address of the kernel's task space once `bind` has stored it, else 0.
  private let taskSpace = Atomic<UInt>(0)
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

  /// Name the kernel's task space, once, before the first Resource object is
  /// made. A bound space charges each object's header plus its occupied
  /// fixed directory slot to the owner job before construction and reverses
  /// that carried charge at the final-reference retirement edge (Tarwin
  /// §§9.1, 9.4, 13.13). An unbound space is the host/test form that has no
  /// job tree and therefore cannot account object memory.
  // Invariant: The caller's promise: `tasks` is pinned and outlives the
  // space. Its address is stored, not followed.
  @_semantics("tarwin.context.any")
  public func bind(tasks: UnsafeMutablePointer<KernelTaskSpace>) {
    taskSpace.store(UInt(bitPattern: tasks), ordering: .releasing)
  }

  var tasks: UnsafeMutablePointer<KernelTaskSpace>? {
    // Invariant: The word is zero or the address `bind` was promised stays
    // pinned for the life of the space.
    @_semantics("tarwin.context.any")
    get { unsafe UnsafeMutablePointer(bitPattern: taskSpace.load(ordering: .acquiring)) }
  }

  /// Reverse the memory charge of one final-released Resource header when
  /// this space is bound to accounting. Unbound host spaces carry zero in
  /// `chargedKernelMemory`, so the object layer's exact reclamation boundary
  /// is deliberately not invoked for evidence it never admitted.
  // Invariant: `header`'s final reference transition has already happened.
  @_semantics("tarwin.context.any")
  private func reclaimMemory(of header: UnsafePointer<ObjectHeader>) {
    guard let tasks = unsafe self.tasks else { return }
    unsafe tasks.pointee.reclaimObjectMemory(of: header.pointee)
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
    let registrationBytes = UInt64(MemoryLayout<ResourceSlot>.stride)
    let header: ObjectHeader?
    if let tasks = unsafe self.tasks {
      header = unsafe tasks.pointee.createAccountedObjectHeader(
        ownerJob: ownerJob, kind: TarwinKind.resource,
        maximumRights: ResourceDirectory.maximumRights, additionalBytes: registrationBytes)
    } else {
      header = unsafe ObjectHeader(
        source: koids.pointee, ownerJob: ownerJob, kind: TarwinKind.resource,
        maximumRights: ResourceDirectory.maximumRights)
    }
    guard let header else { return unsafe .exhausted }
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
    if unsafe header.pointee.release() == .destroy { unsafe reclaimMemory(of: header) }
  }

  /// Create all ten Resource objects, give the first process closeable
  /// Transfer+Inspect handles to them, drop the kernel's creator references,
  /// and seal the directory. `handles` receives one handle per resource-kind
  /// ordinal. The table must belong to the boot process and its writer lock
  /// must be held; the capability bit is the authority throughout, never a
  /// user-supplied kind integer.
  ///
  /// Capacity is checked before creation so the ordinary failure is clean.
  /// A later creation or installation failure is a boot failure: every object
  /// this operation made is destroyed and unregistered, while the fixed slots
  /// remain spent and are never reused.
  // Invariant: Resource headers made here are constructed only by `create`,
  // no address escapes before its handle-table publication, and the table is
  // the caller's locked pinned storage as `HandleTable.install` requires.
  @_semantics("tarwin.context.any")
  public mutating func createAndInstallBootSet(
    ownerJob: UInt64, into table: inout HandleTable,
    handles output: UnsafeMutableBufferPointer<UInt64>
  ) -> KernelResourceBootSetOutcome {
    let count = TarwinResourceKind.kindCount
    guard output.count == count else { return .invalidArgument }
    for i in 0..<count { unsafe output[i] = 0 }
    guard table.freeCount >= count else { return .limit }

    var createdMask: UInt32 = 0
    for raw in 0..<UInt32(count) {
      guard let kind = TarwinResourceKind(rawValue: raw) else { return .invalidArgument }
      switch unsafe create(kind: kind, ownerJob: ownerJob) {
      case .created:
        createdMask |= UInt32(1) << raw
      case .duplicate:
        destroyCreated(createdMask)
        return .duplicate
      case .sealed:
        destroyCreated(createdMask)
        return .sealed
      case .exhausted:
        destroyCreated(createdMask)
        return .exhausted
      }
    }

    for raw in 0..<UInt32(count) {
      let slot = Int(raw)
      let header = unsafe UnsafePointer(headers.address(slot))
      switch unsafe table.install(header, rights: ResourceDirectory.maximumRights) {
      case .installed(let name):
        unsafe output[slot] = name
        dropCreatorReference(slot)
      case .invalidHandle, .accessDenied, .limit:
        unsafe rollbackInstalled(table: &table, handles: output, before: slot)
        destroyCreated(createdMask, from: raw)
        return .installFailed
      }
    }

    seal()
    return .installed
  }

  /// Drop the creation reference of a resource whose storage came from this
  /// space. When it is the final reference, fixed-slot retirement unregisters
  /// the singleton here rather than depending on machine-specific destruction.
  // Invariant: `slot` is a resource-kind ordinal whose header this space
  // initialized; the caller owns exactly the creator reference being dropped.
  @_semantics("tarwin.context.any")
  private func dropCreatorReference(_ slot: Int) {
    let header = unsafe UnsafePointer(headers.address(slot))
    if unsafe header.pointee.release() == .destroy { _ = unsafe retire(header) }
  }

  /// Destroy unpublished creator-held objects in `mask`. A bit is a resource
  /// kind ordinal; bits below `first` may already have been installed and so
  /// are omitted when rolling installation back.
  // Invariant: Every bit in the range named by the arguments is one `create`
  // successfully initialized and whose creator reference has not been dropped.
  @_semantics("tarwin.context.any")
  private func destroyCreated(_ mask: UInt32, from first: UInt32 = 0) {
    for raw in first..<UInt32(TarwinResourceKind.kindCount) {
      if mask & (UInt32(1) << raw) != 0 { dropCreatorReference(Int(raw)) }
    }
  }

  /// Close the boot handles installed before `end`, zeroing their outputs.
  /// Because their creator references were dropped after publication, each
  /// close is the object's final release and retires its fixed slot.
  // Invariant: `output` elements before `end` are either zero or closeable
  // names this operation installed in the locked table.
  @_semantics("tarwin.context.any")
  private func rollbackInstalled(
    table: inout HandleTable, handles output: UnsafeMutableBufferPointer<UInt64>, before end: Int
  ) {
    for slot in 0..<end {
      let name = unsafe output[slot]
      unsafe output[slot] = 0
      if name != 0 {
        _ = unsafe table.close(name) { header in
          _ = unsafe retire(header)
        }
      }
    }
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
    // A pointer can merely lie inside fixed storage that was never published,
    // and destruction itself is unique. Authority evidence must still name
    // this exact never-reused koid; otherwise the header is not this space's
    // live singleton and the caller keeps ownership of its destruction.
    guard attempted & (UInt32(1) << UInt32(slot)) != 0,
      unsafe directory.pointee.registers(koid: header.pointee.koid, kind: kind)
    else { return false }
    guard unsafe directory.pointee.remove(header.pointee, kind: kind) else { return false }
    unsafe reclaimMemory(of: header)
    return true
  }
}
