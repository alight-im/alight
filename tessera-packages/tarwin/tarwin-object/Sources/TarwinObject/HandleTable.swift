import Synchronization

/// Kernel-owned transfer descriptor. Drop or move the reference exactly once.
/// Never construct this from user data.
@safe
public struct ObjectGrant: ~Copyable {
  public let header: UnsafePointer<ObjectHeader>
  /// The object this value was created for.
  var object: ObjectHeader {
    // Invariant: The header is pinned and alive for as long as this value
    // exists (the initializer's contract), and all of its mutable state is
    // atomic.
    @_semantics("tarwin.context.any")
    unsafeAddress { unsafe header }
  }
  public let rights: UInt64
  fileprivate let countsHandle: Bool

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  init(header: UnsafePointer<ObjectHeader>, rights: UInt64, countsHandle: Bool) {
    unsafe self.header = header
    self.rights = rights
    self.countsHandle = countsHandle
  }

  /// A closeable handle capability moving between tables or through a message.
  /// Its handle count was established when the capability was minted and is
  /// preserved exactly once until the grant is dropped without installation.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  static func movedHandle(
    header: UnsafePointer<ObjectHeader>, rights: UInt64
  ) -> ObjectGrant {
    unsafe ObjectGrant(header: header, rights: rights, countsHandle: true)
  }

  /// Move installation is the boundary at which a boot Resource reaches its
  /// one service. The receiving capability keeps Inspect but loses Transfer,
  /// so the service cannot forward the singleton authority onward into an
  /// application or another service. Other objects retain their moved rights.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public consuming func narrowingRightsForMoveInstall() -> ObjectGrant {
    let narrowed =
      object.kind == TarwinKind.resource
      ? rights & ~TarwinRights.transfer : rights
    return unsafe ObjectGrant(header: header, rights: narrowed, countsHandle: countsHandle)
  }

  /// The same capability with only the rights also in `mask` (a parent
  /// narrowing a startup handle for its child; LibTessera 11.2).
  // Invariant: The header is the one this grant already holds alive.
  @_semantics("tarwin.context.any")
  public consuming func narrowed(to mask: UInt64) -> ObjectGrant {
    unsafe ObjectGrant(header: header, rights: rights & mask, countsHandle: countsHandle)
  }

  /// A reference pinned from a handle becomes a closeable capability of its
  /// own, as a duplicate of that handle would be, for the kernel to carry to
  /// another table (the executable a `Process.launch` names goes to the
  /// Launcher). Nil when the object's handle count is saturated; the
  /// reference is then released through `retire`. A grant that already is a
  /// capability is returned as it is.
  // Invariant: The header is the one this grant already holds alive.
  @_semantics("tarwin.context.any")
  public consuming func mintingHandle(
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> ObjectGrant? {
    if countsHandle { return self }
    guard object.retainHandle() else {
      unsafe drop(retire: retire)
      return nil
    }
    return unsafe ObjectGrant(header: header, rights: rights, countsHandle: true)
  }

  // The final releaser schedules destruction; storage is freed after the epoch.
  // The result is true when this drop closed the object's last closeable
  // handle, including handles in transit that were dropped rather than moved.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  @discardableResult
  public consuming func drop(retire: (UnsafePointer<ObjectHeader>) -> Void) -> Bool {
    let lastHandle = countsHandle && object.releaseHandle()
    if object.release() == .destroy { unsafe retire(header) }
    return lastHandle
  }
}

@safe
public struct HandleCell: ~Copyable {
  fileprivate let published = Atomic<UInt64>(0)
  // Invariant: An empty cell; no pointer is formed or followed.
  fileprivate let object = unsafe Atomic<UnsafeRawPointer?>(nil)
  fileprivate let rights = Atomic<UInt64>(0)
  fileprivate var generation: UInt64 = 1
  // `borrowed` means the local name is not a closeable capability for object
  // lifetime accounting and can never leave its issuing table. `permanent`
  // separately means userspace cannot close or replace that local name at all;
  // process-exit drain still does.
  fileprivate var borrowed = false
  fileprivate var permanent = false
  // In a free cell this is the free-chain link (-1 at the end). In a live
  // cell the same word carries the previous and next live links, each stored
  // plus one so zero means the end. The union keeps a million-entry policy
  // table from paying for separate free and live index storage.
  fileprivate var next: Int
  @_semantics("tarwin.context.any")
  fileprivate init(next: Int) { self.next = next }
}

public enum PinResult: ~Copyable {
  case invalidHandle, wrongType, accessDenied
  case found(ObjectGrant)
}

public struct HandleReadView {
  fileprivate let cells: PinnedSlab<HandleCell>

  /// Hold the process table's read epoch for the entire call. The table
  /// and retired object headers must remain mapped until that epoch drains.
  /// A successful result is independently pinned and may leave the epoch.
  // Invariant: A cell's object address was stored by `publish` from a header
  // the grant kept alive, and the writer lock or the read epoch keeps that
  // header mapped while the cell names it. The header is retained before it
  // leaves the epoch.
  @_semantics("tarwin.context.any")
  public func pinWithinEpoch(_ name: UInt64, kind: UInt32, need: UInt64) -> PinResult {
    let i = Int(handleIndex(name))
    guard name != 0, i < cells.count else { return .invalidHandle }
    guard cells[i].published.load(ordering: .sequentiallyConsistent) == name else {
      return .invalidHandle
    }
    let rights = cells[i].rights.load(ordering: .sequentiallyConsistent)
    guard let raw = unsafe cells[i].object.load(ordering: .sequentiallyConsistent),
      cells[i].published.load(ordering: .sequentiallyConsistent) == name
    else { return .invalidHandle }
    let header = unsafe raw.assumingMemoryBound(to: ObjectHeader.self)
    guard unsafe kind == 0 || kind == header.pointee.kind else { return .wrongType }
    guard rights & need == need else { return .accessDenied }
    guard unsafe header.pointee.retainIfLive() else { return .invalidHandle }
    return unsafe .found(ObjectGrant(header: header, rights: rights, countsHandle: false))
  }

  /// Copy the exact `Handle.info` metadata of one live publication without
  /// taking an object reference. Handle inspection is not an operation on the
  /// object and requires no rights: it describes the local capability itself.
  /// The same publication-before/after discipline as `pinWithinEpoch` makes
  /// the copied object address, kind, rights and koid one consistent cell
  /// snapshot. Retired object storage must remain mapped until this read epoch
  /// drains, but because the result is copied data it remains valid after it.
  // Invariant: A cell's object address was stored by `publish` from a header
  // the grant kept alive, and the writer lock or the read epoch keeps that
  // header mapped while the cell names it. The header's kind and koid are
  // immutable for its lifetime, so copying them here never dereferences
  // type-specific or recycled state.
  @_semantics("tarwin.context.any")
  public func infoWithinEpoch(_ name: UInt64) -> HandleInfoLookup {
    let i = Int(handleIndex(name))
    guard name != 0, i < cells.count else { return .invalidHandle }
    guard cells[i].published.load(ordering: .sequentiallyConsistent) == name else {
      return .invalidHandle
    }
    let rights = cells[i].rights.load(ordering: .sequentiallyConsistent)
    guard let raw = unsafe cells[i].object.load(ordering: .sequentiallyConsistent),
      cells[i].published.load(ordering: .sequentiallyConsistent) == name
    else { return .invalidHandle }
    let header = unsafe raw.assumingMemoryBound(to: ObjectHeader.self)
    return unsafe .found(ObjectHandleInfo(
      kind: header.pointee.kind, rights: rights, objectID: header.pointee.koid))
  }
}

public enum HandleMutation {
  case invalidHandle, accessDenied, limit
  case installed(UInt64)
}

/// Exact immutable evidence of one successful `Handle.replace` publication.
/// The old and replacement names are generations of the same capability to
/// the same object in one process. `sourceRights` and `replacementRights`
/// are the masks before and after that atomic substitution; neither is a
/// caller-reserved sentinel such as RIGHTS_SAME. Revocation propagation uses
/// `revokedRights` rather than re-reading the table: the old generation is
/// already invalid when this evidence exists and a second lookup would be
/// both redundant and racy with later reuse of the freed slot.
public struct HandleReplacementPublication: Equatable, Sendable {
  public let oldName: UInt64
  public let replacementName: UInt64
  public let sourceRights: UInt64
  public let replacementRights: UInt64

  /// The exact authority withdrawn by the replacement. Operations whose
  /// admission-time dependency intersects this mask are revoked; operations
  /// whose dependency survives it migrate to `replacementName`.
  public var revokedRights: UInt64 {
    @_semantics("tarwin.context.any") get {
      sourceRights & ~replacementRights & TarwinRights.validMask
    }
  }

  @_semantics("tarwin.context.any")
  public init(
    oldName: UInt64, replacementName: UInt64,
    sourceRights: UInt64, replacementRights: UInt64
  ) {
    self.oldName = oldName
    self.replacementName = replacementName
    self.sourceRights = sourceRights
    self.replacementRights = replacementRights
  }
}

/// The detailed result of `Handle.replace`. The capability failures are the
/// same as `HandleMutation`; success carries the exact publication evidence
/// needed to propagate selective rights revocation without re-resolving a
/// stale generation.
public enum HandleReplacementResult: Equatable, Sendable {
  case invalidHandle
  case accessDenied
  case limit
  case replaced(HandleReplacementPublication)
}

public enum MoveInstallResult: ~Copyable {
  case limit(ObjectGrant)
  case installed(UInt64)
}

public struct HandleCloseOutcome {
  public let closed: Bool
  /// True exactly when a closeable capability's one-to-zero transition was
  /// observed. Identity is copied before the object reference is dropped: the
  /// close path never dereferences a header whose final reference may already
  /// have been retired.
  public let lastHandle: Bool
  public let koid: UInt64
  public let kind: UInt32
  @_semantics("tarwin.context.any")
  public init(closed: Bool, lastHandle: Bool, koid: UInt64, kind: UInt32) {
    self.closed = closed
    self.lastHandle = lastHandle
    self.koid = koid
    self.kind = kind
  }
}

/// One writer under the process table lock; lock-free readers hold a separate
/// immutable view. Capacity and salt are fixed at process creation. The caller
/// supplies stable uninitialized storage, drains under the writer lock, waits
/// for the last read epoch, then deinitializes and frees that storage.
public struct HandleTable: ~Copyable {
  private let cells: PinnedSlab<HandleCell>
  private let salt: UInt8
  private var first = 0
  // Head of the intrusive live-handle chain. It is writer-lock state only;
  // epoch readers never follow it. Keeping it exact makes process-exit drain
  // proportional to live handles rather than reserved table capacity.
  private var liveHead = -1
  private var unused: Int
  private var limit: Int
  public private(set) var count = 0
  public var freeCount: Int {
    @_semantics("tarwin.context.any") get { min(unused, max(0, limit - count)) }
  }
  @_semantics("tarwin.context.any")
  mutating func tighten(to maximum: UInt32) { limit = min(limit, Int(maximum)) }

  // Invariant: The caller's promise, taken once (see the type's comment): the
  // storage is pinned, reached only through this value and stays alive for as
  // long as it exists. Each cell is initialized here, exactly once, at an
  // index inside `storage`.
  @_semantics("tarwin.context.any")
  public init?(storage: UnsafeMutableBufferPointer<HandleCell>, salt: UInt8) {
    guard storage.count > 0, storage.count <= Int(HandleLayout.maximumSlots),
      let base = storage.baseAddress
    else { return nil }
    self.salt = salt
    self.unused = storage.count
    self.limit = storage.count
    for i in 0..<storage.count {
      unsafe (base + i).initialize(to: HandleCell(next: i + 1 == storage.count ? -1 : i + 1))
    }
    self.cells = unsafe PinnedSlab(storage)
  }

  public var reader: HandleReadView {
    @_semantics("tarwin.context.any") get { HandleReadView(cells: cells) }
  }

  /// Both table storages must remain pinned; this is not a lifetime check.
  @_semantics("tarwin.context.any")
  public func owns(_ view: HandleReadView) -> Bool {
    cells.isSameStorage(as: view.cells)
  }

  @_semantics("tarwin.context.any")
  func contains(_ name: UInt64) -> Bool { live(name) != nil }

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  func soleHandle(_ name: UInt64, matches header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> Bool
  {
    guard count == 1, let cell = live(name) else { return false }
    // Invariant: The cell's object address is compared with the caller's,
    // never followed.
    let held = unsafe snapshot(cell)
    // Invariant: The cell's object address is compared with the caller's,
    // never followed.
    return unsafe held.header == header && held.rights == rights
  }

  /// The slot of a live name, or nil.
  @_semantics("tarwin.context.any")
  private func live(_ name: UInt64) -> Int? {
    let c = Int(handleIndex(name))
    guard name != 0, c < cells.count else { return nil }
    return cells[c].published.load(ordering: .sequentiallyConsistent) == name ? c : nil
  }

  @_semantics("tarwin.context.any")
  private static func packedLive(previous: Int, next: Int) -> Int {
    (previous + 1) << 32 | (next + 1)
  }

  @_semantics("tarwin.context.any")
  private static func livePrevious(_ packed: Int) -> Int {
    (packed >> 32) - 1
  }

  @_semantics("tarwin.context.any")
  private static func liveNext(_ packed: Int) -> Int {
    (packed & 0xffff_ffff) - 1
  }

  @_semantics("tarwin.context.any")
  private func liveLinks(_ slot: Int) -> (previous: Int, next: Int) {
    let packed = cells[slot].next
    return (Self.livePrevious(packed), Self.liveNext(packed))
  }

  @_semantics("tarwin.context.any")
  private func setLiveLinks(_ slot: Int, previous: Int, next: Int) {
    cells[slot].next = Self.packedLive(previous: previous, next: next)
  }

  @_semantics("tarwin.context.any")
  private mutating func linkLive(_ slot: Int) {
    let oldHead = liveHead
    setLiveLinks(slot, previous: -1, next: oldHead)
    if oldHead != -1 {
      let old = liveLinks(oldHead)
      setLiveLinks(oldHead, previous: slot, next: old.next)
    }
    liveHead = slot
  }

  @_semantics("tarwin.context.any")
  private mutating func unlinkLive(_ slot: Int) {
    let links = liveLinks(slot)
    if links.previous == -1 {
      liveHead = links.next
    } else {
      let previous = liveLinks(links.previous)
      setLiveLinks(links.previous, previous: previous.previous, next: links.next)
    }
    if links.next != -1 {
      let next = liveLinks(links.next)
      setLiveLinks(links.next, previous: links.previous, next: next.next)
    }
  }

  // Invariant: A cell's object address was stored by `publish` from a header
  // the grant kept alive, and the writer lock or the read epoch keeps that
  // header mapped while the cell names it.
  @_semantics("tarwin.context.any")
  private mutating func publish(_ grant: consuming ObjectGrant, permanent: Bool = false) -> UInt64 {
    let i = first
    first = cells[i].next
    unused -= 1
    count += 1
    linkLive(i)
    let name = UInt64(salt) << 56 | cells[i].generation << 20 | UInt64(i)
    cells[i].borrowed = !grant.countsHandle
    cells[i].permanent = permanent
    unsafe cells[i].object.store(UnsafeRawPointer(grant.header), ordering: .sequentiallyConsistent)
    cells[i].rights.store(grant.rights, ordering: .sequentiallyConsistent)
    cells[i].published.store(name, ordering: .sequentiallyConsistent)
    return name
  }

  /// Takes its own reference only on success; caller retains its input.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> HandleMutation
  {
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    unsafe installNamed(header, rights: rights, borrowed: false, permanent: false)
  }

  /// Permanent borrowed kernel-issued names are drained only with the process
  /// table. Userspace cannot close, replace or move them.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  mutating func installBorrowed(_ header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> HandleMutation
  {
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    unsafe installNamed(header, rights: rights, borrowed: true, permanent: true)
  }

  /// A borrowed but closeable local name: it never keeps the object alive as a
  /// closeable capability, yet closing or replacing it drops this process's
  /// access to that name. Process.current uses this weaker form; unlike
  /// Thread.current it is not specified as never-closed.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  mutating func installCloseableBorrowed(_ header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> HandleMutation
  {
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    unsafe installNamed(header, rights: rights, borrowed: true, permanent: false)
  }

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  private mutating func installNamed(
    _ header: UnsafePointer<ObjectHeader>, rights: UInt64, borrowed: Bool, permanent: Bool
  ) -> HandleMutation {
    guard unsafe rights & header.pointee.maximumRights == rights else { return .accessDenied }
    guard freeCount > 0 else { return .limit }
    guard unsafe header.pointee.retainIfLive() else { return .invalidHandle }
    // Keep the move-only grant out of an Optional in the no-allocation kernel
    // profile: capability accounting is settled before construction, then the
    // value moves exactly once into publication.
    if !borrowed, unsafe !header.pointee.retainHandle() {
      _ = unsafe header.pointee.release()
      return .limit
    }
    let grant = unsafe ObjectGrant(header: header, rights: rights, countsHandle: !borrowed)
    return .installed(publish(grant, permanent: permanent))
  }

  // Invariant: A cell's object address was stored by `publish` from a header
  // the grant kept alive, and the writer lock or the read epoch keeps that
  // header mapped while the cell names it.
  @_semantics("tarwin.context.any")
  private func snapshot(_ c: Int) -> (
    header: UnsafePointer<ObjectHeader>, rights: UInt64
  ) {
    let raw = unsafe cells[c].object.load(ordering: .sequentiallyConsistent)!
    return unsafe (
      raw.assumingMemoryBound(to: ObjectHeader.self),
      cells[c].rights.load(ordering: .sequentiallyConsistent)
    )
  }

  // Invariant: A cell's object address was stored by `publish` from a header
  // the grant kept alive, and the writer lock or the read epoch keeps that
  // header mapped while the cell names it.
  @_semantics("tarwin.context.any")
  private mutating func remove(_ c: Int) -> ObjectGrant {
    let held = unsafe snapshot(c)
    let counted = !cells[c].borrowed
    unlinkLive(c)
    cells[c].published.store(0, ordering: .sequentiallyConsistent)
    unsafe cells[c].object.store(nil, ordering: .sequentiallyConsistent)
    cells[c].rights.store(0, ordering: .sequentiallyConsistent)
    cells[c].borrowed = false
    cells[c].permanent = false
    count -= 1
    if cells[c].generation != HandleLayout.lastGeneration {
      cells[c].generation += 1
      cells[c].next = first
      first = c
      unused += 1
    } else {
      cells[c].next = -1
    }
    if counted { return unsafe ObjectGrant.movedHandle(header: held.header, rights: held.rights) }
    return unsafe ObjectGrant(header: held.header, rights: held.rights, countsHandle: false)
  }

  @_semantics("tarwin.context.any")
  public mutating func installMoved(_ grant: consuming ObjectGrant) -> MoveInstallResult {
    guard freeCount > 0 else { return .limit(grant) }
    return .installed(publish(grant.narrowingRightsForMoveInstall()))
  }

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func closeDetailed(
    _ name: UInt64,
    invalidate: (UInt64) -> Void = { _ in },
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> HandleCloseOutcome {
    guard let c = live(name), !cells[c].permanent else {
      return HandleCloseOutcome(closed: false, lastHandle: false, koid: 0, kind: TarwinKind.none)
    }
    let grant = remove(c)
    // Invariant: The grant just removed from its cell holds a reference, so
    // its header is alive until the drop below.
    let (koid, kind) = unsafe (grant.header.pointee.koid, grant.header.pointee.kind)
    // Publish cancellation while the close still owns the object reference.
    // In-flight work can then never race ahead of the close merely because the
    // final object reference was dropped before its name was invalidated.
    invalidate(name)
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    let last = unsafe grant.drop(retire: retire)
    return HandleCloseOutcome(closed: true, lastHandle: last, koid: koid, kind: kind)
  }

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func close(_ name: UInt64, retire: (UnsafePointer<ObjectHeader>) -> Void) -> Bool
  {
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    unsafe closeDetailed(name, retire: retire).closed
  }

  /// Duplicate or replace one capability without ever amplifying its rights.
  /// Duplicate mints a second counted capability; replacement invalidates the
  /// old generation and publishes the narrowed replacement as one table
  /// writer-lock transaction. `replacementPublished` runs only after that
  /// successful substitution, while the exact old/new names and masks are
  /// still immutable evidence of the edge. It is never invoked for a duplicate
  /// or a refusal. The callback must be bounded and nonreentrant with respect
  /// to this table because it runs inside the mutation lane.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func derive(
    _ name: UInt64, rights: UInt64, duplicate: Bool,
    replacementPublished: (HandleReplacementPublication) -> Void = { _ in }
  ) -> HandleMutation {
    guard let c = live(name) else { return .invalidHandle }
    guard duplicate || !cells[c].permanent else { return .invalidHandle }
    let source = unsafe snapshot(c)
    guard unsafe handleMayDerive(source.rights, rights, duplicate) else { return .accessDenied }
    let reduced = unsafe rights == UInt64.max ? source.rights : rights
    if duplicate {
      // Duplicating a borrowed name duplicates the borrowing, not ownership:
      // userspace must not be able to convert Thread.current/Process.current
      // into a closeable capability merely because a future right set admits
      // duplication.
      return unsafe installNamed(
        source.header, rights: reduced, borrowed: cells[c].borrowed,
        permanent: cells[c].permanent)
    }
    // Replacement normally reuses the old slot, even when the table is full.
    guard unused > 0 || cells[c].generation < HandleLayout.lastGeneration else { return .limit }
    let sourceRights = unsafe source.rights
    let held = remove(c)
    let replacement = unsafe held.countsHandle
      ? ObjectGrant.movedHandle(header: held.header, rights: reduced)
      : ObjectGrant(header: held.header, rights: reduced, countsHandle: false)
    let installed = publish(replacement)
    replacementPublished(HandleReplacementPublication(
      oldName: name, replacementName: installed,
      sourceRights: sourceRights, replacementRights: reduced))
    return .installed(installed)
  }

  /// Names are an immutable kernel-private copy. Preflight the entire batch
  /// before moving any references. The receiver of a moved grant must either
  /// transfer it onward or drop it, including on backpressure or peer death.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func moveForChannel(
    _ names: UnsafeBufferPointer<UInt64>,
    invalidate: (UInt64) -> Void = { _ in },
    take: (consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    guard names.count <= 64 else { return .invalidHandle }
    for i in names.indices {
      // Invariant: `names` is the caller's kernel-private copy, read only
      // inside its bounds.
      guard let c = unsafe live(names[i]), !cells[c].borrowed else { return .invalidHandle }
      guard cells[c].rights.load(ordering: .sequentiallyConsistent) & TarwinRights.transfer != 0 else {
        return .accessDenied
      }
      // Invariant: `names` is the caller's kernel-private copy, read only
      // inside its bounds.
      for j in 0..<i where unsafe names[i] == names[j] { return .invalidHandle }
    }
    // Invariant: `names` is the caller's kernel-private copy, read only
    // inside its bounds.
    for unsafe name in unsafe names {
      let grant = remove(live(name)!)
      invalidate(name)
      take(grant)
    }
    return .allowed
  }

  /// The startup handles of one `Process.launch` (LibTessera 11.2: consumed
  /// on submission, like `Channel.write`): every name must be live, movable
  /// and carry `Transfer`, and no name may repeat; otherwise nothing moves.
  /// `admit` runs once the names are proved and before any moves (the
  /// caller's last fallible step, such as reserving the completion); when it
  /// refuses nothing moves and the answer is `accessDenied`.
  /// `take` receives each grant with its index in `names`. At most 256 names
  /// (decision EX-125); repeats are found with a hash set on the stack, so
  /// the check is linear in the count.
  // Invariant: `names` is the caller's kernel-private copy, read only inside
  // its bounds; headers are read under the table's writer lock.
  @_semantics("tarwin.context.any")
  public mutating func moveForLaunch(
    _ names: UnsafeBufferPointer<UInt64>,
    admit: () -> Bool = { true },
    invalidate: (UInt64) -> Void = { _ in },
    take: (Int, consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    guard names.count <= 256 else { return .invalidHandle }
    // Open addressing at half load; zero marks an empty slot and is never a
    // live name.
    var seen = InlineArray<512, UInt64>(repeating: 0)
    for i in names.indices {
      // Invariant: `names` is the caller's kernel-private copy, read only
      // inside its bounds.
      let name = unsafe names[i]
      guard name != 0, let c = live(name), !cells[c].borrowed else { return .invalidHandle }
      guard cells[c].rights.load(ordering: .sequentiallyConsistent) & TarwinRights.transfer != 0
      else { return .accessDenied }
      var slot = Int(truncatingIfNeeded: (name &* 0x9e37_79b9_7f4a_7c15) >> 55)
      while seen[slot] != 0 {
        if seen[slot] == name { return .invalidHandle }
        slot = (slot + 1) & 511
      }
      seen[slot] = name
    }
    guard admit() else { return .accessDenied }
    for i in names.indices {
      // Invariant: `names` is the caller's kernel-private copy, read only
      // inside its bounds.
      let name = unsafe names[i]
      let grant = remove(live(name)!)
      invalidate(name)
      take(i, grant)
    }
    return .allowed
  }

  /// Kernel-authority move for launcher startup assembly. Unlike a user
  /// Channel.write this does not require Transfer: the narrowed rights are the
  /// child's authority, while the Launcher's act of installation is not a
  /// user-initiated transfer. Handles are still validated, unique and consumed
  /// exactly once under the writer lock.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func moveForKernel(
    _ names: UnsafeBufferPointer<UInt64>,
    invalidate: (UInt64) -> Void = { _ in },
    take: (consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    guard names.count <= 64 else { return .invalidHandle }
    for i in names.indices {
      // Invariant: `names` is the caller's kernel-private copy, read only
      // inside its bounds.
      guard let c = unsafe live(names[i]), !cells[c].borrowed else { return .invalidHandle }
      // Invariant: `names` is the caller's kernel-private copy, read only
      // inside its bounds.
      for j in 0..<i where unsafe names[i] == names[j] { return .invalidHandle }
    }
    // Invariant: `names` is the caller's kernel-private copy, read only
    // inside its bounds.
    for unsafe name in unsafe names {
      let grant = remove(live(name)!)
      invalidate(name)
      take(grant)
    }
    return .allowed
  }

  /// Kernel-authority move of one handle that the caller already resolved to
  /// `object` (process creation moving the child's bootstrap channel; Tarwin
  /// §11.2). The name must still be live, not borrowed, name that same
  /// object and carry `need`; a name that was closed or reused since the
  /// lookup is refused and the table is unchanged. On success `invalidate`
  /// runs in the same mutation edge after removal and before the grant is
  /// returned, matching the batch move invalidation protocol; on refusal it
  /// is not invoked.
  // Invariant: `object` is compared with the cell's address, never followed;
  // the cell's header is kept alive by the handle the grant takes over.
  @_semantics("tarwin.context.any")
  public mutating func takeForKernel(
    _ name: UInt64, object: UnsafePointer<ObjectHeader>, need: UInt64,
    invalidate: (UInt64) -> Void = { _ in }
  ) -> ObjectGrant? {
    guard let c = live(name), !cells[c].borrowed else { return nil }
    let held = unsafe snapshot(c)
    guard unsafe held.header == object, unsafe held.rights & need == need else { return nil }
    let grant = remove(c)
    invalidate(name)
    return grant
  }

  /// Drain with the same exact closeable-handle reporting as closeDetailed.
  /// Process termination uses this path: kill-on-close is a property of the
  /// last capability disappearing, not of one particular close syscall.
  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func drainDetailed(
    invalidate: (UInt64) -> Void = { _ in },
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    lastHandle: (UInt64, UInt32) -> Void
  ) {
    // Follow only the live chain. A process whose job raised its cap to the
    // architectural million-entry table does not pay an exit cost for empty
    // reserved slots. Removal is constant-time because the chain is doubly
    // linked through the same word free cells use for their free chain.
    var slot = liveHead
    while slot != -1 {
      let next = liveLinks(slot).next
      let name = cells[slot].published.load(ordering: .sequentiallyConsistent)
      if name != 0 {
        let grant = remove(slot)
        // Invariant: The grant just removed from its cell holds a reference, so
        // its header is alive until the drop below.
        let (koid, kind) = unsafe (grant.header.pointee.koid, grant.header.pointee.kind)
        invalidate(name)
        // Invariant: The headers and callbacks are this function's own
        // arguments, handed on under the contract stated above it.
        if unsafe grant.drop(retire: retire) { lastHandle(koid, kind) }
      }
      slot = next
    }
  }

  // Invariant: Every object header this function is handed or holds is pinned
  // by its caller (a counted reference, the table's writer lock or the read
  // epoch), so it is alive while read here, and all of its mutable state is
  // atomic.
  @_semantics("tarwin.context.any")
  public mutating func drain(
    invalidate: (UInt64) -> Void = { _ in }, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    // Invariant: The headers and callbacks are this function's own arguments,
    // handed on under the contract stated above it.
    unsafe drainDetailed(invalidate: invalidate, retire: retire, lastHandle: { _, _ in })
  }
}
