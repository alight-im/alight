import Synchronization

/// Kernel-owned transfer descriptor. Drop or move the reference exactly once.
/// Never construct this from user data.
public struct ObjectGrant: ~Copyable {
  public let header: UnsafePointer<ObjectHeader>
  public let rights: UInt64
  fileprivate let countsHandle: Bool

  init(header: UnsafePointer<ObjectHeader>, rights: UInt64, countsHandle: Bool) {
    self.header = header
    self.rights = rights
    self.countsHandle = countsHandle
  }

  /// A newly minted closeable handle capability. The object reference is
  /// supplied separately by the caller; this counts only the capability.
  static func newHandle(
    header: UnsafePointer<ObjectHeader>, rights: UInt64
  ) -> ObjectGrant? {
    guard header.pointee.retainHandle() else { return nil }
    return ObjectGrant(header: header, rights: rights, countsHandle: true)
  }

  /// A closeable handle capability moving between tables or through a message.
  /// Its handle count was established when the capability was minted and is
  /// preserved exactly once until the grant is dropped without installation.
  static func movedHandle(
    header: UnsafePointer<ObjectHeader>, rights: UInt64
  ) -> ObjectGrant {
    ObjectGrant(header: header, rights: rights, countsHandle: true)
  }

  /// Move installation is the boundary at which a boot Resource reaches its
  /// one service. The receiving capability keeps Inspect but loses Transfer,
  /// so the service cannot forward the singleton authority onward into an
  /// application or another service. Other objects retain their moved rights.
  public consuming func narrowingRightsForMoveInstall() -> ObjectGrant {
    let narrowed =
      header.pointee.kind == TarwinKind.resource
      ? rights & ~TarwinRights.transfer : rights
    return ObjectGrant(header: header, rights: narrowed, countsHandle: countsHandle)
  }

  // The final releaser schedules destruction; storage is freed after the epoch.
  // The result is true when this drop closed the object's last closeable
  // handle, including handles in transit that were dropped rather than moved.
  @discardableResult
  public consuming func drop(retire: (UnsafePointer<ObjectHeader>) -> Void) -> Bool {
    let lastHandle = countsHandle && header.pointee.releaseHandle()
    if header.pointee.release() == .destroy { retire(header) }
    return lastHandle
  }
}

public struct HandleCell: ~Copyable {
  fileprivate let published = Atomic<UInt64>(0)
  fileprivate let object = Atomic<UnsafeRawPointer?>(nil)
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
  fileprivate init(next: Int) { self.next = next }
}

public enum PinResult: ~Copyable {
  case invalidHandle, wrongType, accessDenied
  case found(ObjectGrant)
}

public struct HandleReadView {
  fileprivate let cells: UnsafeBufferPointer<HandleCell>

  /// Hold the process table's read epoch for the entire call. The table
  /// and retired object headers must remain mapped until that epoch drains.
  /// A successful result is independently pinned and may leave the epoch.
  public func pinWithinEpoch(_ name: UInt64, kind: UInt32, need: UInt64) -> PinResult {
    let i = Int(handleIndex(name))
    guard name != 0, i < cells.count, let base = cells.baseAddress else { return .invalidHandle }
    let cell = base + i
    guard cell.pointee.published.load(ordering: .sequentiallyConsistent) == name else {
      return .invalidHandle
    }
    let rights = cell.pointee.rights.load(ordering: .sequentiallyConsistent)
    guard let raw = cell.pointee.object.load(ordering: .sequentiallyConsistent),
      cell.pointee.published.load(ordering: .sequentiallyConsistent) == name
    else { return .invalidHandle }
    let header = raw.assumingMemoryBound(to: ObjectHeader.self)
    guard kind == 0 || kind == header.pointee.kind else { return .wrongType }
    guard rights & need == need else { return .accessDenied }
    guard header.pointee.retainIfLive() else { return .invalidHandle }
    return .found(ObjectGrant(header: header, rights: rights, countsHandle: false))
  }
}

public enum HandleMutation {
  case invalidHandle, accessDenied, limit
  case installed(UInt64)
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
  private let cells: UnsafeMutableBufferPointer<HandleCell>
  private let salt: UInt8
  private var first = 0
  // Head of the intrusive live-handle chain. It is writer-lock state only;
  // epoch readers never follow it. Keeping it exact makes process-exit drain
  // proportional to live handles rather than reserved table capacity.
  private var liveHead = -1
  private var unused: Int
  private var limit: Int
  public private(set) var count = 0
  public var freeCount: Int { min(unused, max(0, limit - count)) }
  mutating func tighten(to maximum: UInt32) { limit = min(limit, Int(maximum)) }

  public init?(storage: UnsafeMutableBufferPointer<HandleCell>, salt: UInt8) {
    guard storage.count > 0, storage.count <= Int(HandleLayout.maximumSlots),
      let base = storage.baseAddress
    else { return nil }
    self.cells = storage
    self.salt = salt
    self.unused = storage.count
    self.limit = storage.count
    for i in 0..<storage.count {
      (base + i).initialize(to: HandleCell(next: i + 1 == storage.count ? -1 : i + 1))
    }
  }

  public var reader: HandleReadView { HandleReadView(cells: UnsafeBufferPointer(cells)) }

  /// Both table storages must remain pinned; this is not a lifetime check.
  public func owns(_ view: HandleReadView) -> Bool {
    UnsafeBufferPointer(cells).baseAddress == view.cells.baseAddress
      && cells.count == view.cells.count
  }

  func contains(_ name: UInt64) -> Bool { live(name) != nil }

  func soleHandle(_ name: UInt64, matches header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> Bool
  {
    guard count == 1, let cell = live(name) else { return false }
    let held = snapshot(cell)
    return held.header == header && held.rights == rights
  }

  private func live(_ name: UInt64) -> UnsafeMutablePointer<HandleCell>? {
    let i = Int(handleIndex(name))
    guard name != 0, i < cells.count, let base = cells.baseAddress else { return nil }
    let c = base + i
    return c.pointee.published.load(ordering: .sequentiallyConsistent) == name ? c : nil
  }

  private static func packedLive(previous: Int, next: Int) -> Int {
    (previous + 1) << 32 | (next + 1)
  }

  private static func livePrevious(_ packed: Int) -> Int {
    (packed >> 32) - 1
  }

  private static func liveNext(_ packed: Int) -> Int {
    (packed & 0xffff_ffff) - 1
  }

  private func liveLinks(_ slot: Int) -> (previous: Int, next: Int) {
    let packed = cells.baseAddress![slot].next
    return (Self.livePrevious(packed), Self.liveNext(packed))
  }

  private func setLiveLinks(_ slot: Int, previous: Int, next: Int) {
    cells.baseAddress![slot].next = Self.packedLive(previous: previous, next: next)
  }

  private mutating func linkLive(_ slot: Int) {
    let oldHead = liveHead
    setLiveLinks(slot, previous: -1, next: oldHead)
    if oldHead != -1 {
      let old = liveLinks(oldHead)
      setLiveLinks(oldHead, previous: slot, next: old.next)
    }
    liveHead = slot
  }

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

  private mutating func publish(_ grant: consuming ObjectGrant, permanent: Bool = false) -> UInt64 {
    let i = first
    let c = cells.baseAddress! + i
    first = c.pointee.next
    unused -= 1
    count += 1
    linkLive(i)
    let name = UInt64(salt) << 56 | c.pointee.generation << 20 | UInt64(i)
    c.pointee.borrowed = !grant.countsHandle
    c.pointee.permanent = permanent
    c.pointee.object.store(UnsafeRawPointer(grant.header), ordering: .sequentiallyConsistent)
    c.pointee.rights.store(grant.rights, ordering: .sequentiallyConsistent)
    c.pointee.published.store(name, ordering: .sequentiallyConsistent)
    return name
  }

  /// Takes its own reference only on success; caller retains its input.
  public mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> HandleMutation
  {
    installNamed(header, rights: rights, borrowed: false, permanent: false)
  }

  /// Permanent borrowed kernel-issued names are drained only with the process
  /// table. Userspace cannot close, replace or move them.
  mutating func installBorrowed(_ header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> HandleMutation
  {
    installNamed(header, rights: rights, borrowed: true, permanent: true)
  }

  /// A borrowed but closeable local name: it never keeps the object alive as a
  /// closeable capability, yet closing or replacing it drops this process's
  /// access to that name. Process.current uses this weaker form; unlike
  /// Thread.current it is not specified as never-closed.
  mutating func installCloseableBorrowed(_ header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> HandleMutation
  {
    installNamed(header, rights: rights, borrowed: true, permanent: false)
  }

  private mutating func installNamed(
    _ header: UnsafePointer<ObjectHeader>, rights: UInt64, borrowed: Bool, permanent: Bool
  ) -> HandleMutation {
    guard rights & header.pointee.maximumRights == rights else { return .accessDenied }
    guard freeCount > 0 else { return .limit }
    guard header.pointee.retainIfLive() else { return .invalidHandle }
    let grant: ObjectGrant?
    if borrowed {
      grant = ObjectGrant(header: header, rights: rights, countsHandle: false)
    } else {
      grant = ObjectGrant.newHandle(header: header, rights: rights)
    }
    guard let grant else {
      _ = header.pointee.release()
      return .limit
    }
    return .installed(publish(grant, permanent: permanent))
  }

  private func snapshot(_ c: UnsafeMutablePointer<HandleCell>) -> (
    header: UnsafePointer<ObjectHeader>, rights: UInt64
  ) {
    let raw = c.pointee.object.load(ordering: .sequentiallyConsistent)!
    return (
      raw.assumingMemoryBound(to: ObjectHeader.self),
      c.pointee.rights.load(ordering: .sequentiallyConsistent)
    )
  }

  private mutating func remove(_ c: UnsafeMutablePointer<HandleCell>, index: Int) -> ObjectGrant {
    let held = snapshot(c)
    let counted = !c.pointee.borrowed
    unlinkLive(index)
    c.pointee.published.store(0, ordering: .sequentiallyConsistent)
    c.pointee.object.store(nil, ordering: .sequentiallyConsistent)
    c.pointee.rights.store(0, ordering: .sequentiallyConsistent)
    c.pointee.borrowed = false
    c.pointee.permanent = false
    count -= 1
    if c.pointee.generation != HandleLayout.lastGeneration {
      c.pointee.generation += 1
      c.pointee.next = first
      first = index
      unused += 1
    } else {
      c.pointee.next = -1
    }
    if counted { return ObjectGrant.movedHandle(header: held.header, rights: held.rights) }
    return ObjectGrant(header: held.header, rights: held.rights, countsHandle: false)
  }

  public mutating func installMoved(_ grant: consuming ObjectGrant) -> MoveInstallResult {
    guard freeCount > 0 else { return .limit(grant) }
    return .installed(publish(grant.narrowingRightsForMoveInstall()))
  }

  public mutating func closeDetailed(
    _ name: UInt64,
    invalidate: (UInt64) -> Void = { _ in },
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> HandleCloseOutcome {
    guard let c = live(name), !c.pointee.permanent else {
      return HandleCloseOutcome(closed: false, lastHandle: false, koid: 0, kind: TarwinKind.none)
    }
    let grant = remove(c, index: Int(handleIndex(name)))
    let koid = grant.header.pointee.koid
    let kind = grant.header.pointee.kind
    // Publish cancellation while the close still owns the object reference.
    // In-flight work can then never race ahead of the close merely because the
    // final object reference was dropped before its name was invalidated.
    invalidate(name)
    let last = grant.drop(retire: retire)
    return HandleCloseOutcome(closed: true, lastHandle: last, koid: koid, kind: kind)
  }

  public mutating func close(_ name: UInt64, retire: (UnsafePointer<ObjectHeader>) -> Void) -> Bool
  {
    closeDetailed(name, retire: retire).closed
  }

  public mutating func derive(_ name: UInt64, rights: UInt64, duplicate: Bool) -> HandleMutation {
    guard let c = live(name) else { return .invalidHandle }
    guard duplicate || !c.pointee.permanent else { return .invalidHandle }
    let source = snapshot(c)
    guard handleMayDerive(source.rights, rights, duplicate) else { return .accessDenied }
    let reduced = rights == UInt64.max ? source.rights : rights
    if duplicate {
      // Duplicating a borrowed name duplicates the borrowing, not ownership:
      // userspace must not be able to convert Thread.current/Process.current
      // into a closeable capability merely because a future right set admits
      // duplication.
      return installNamed(
        source.header, rights: reduced, borrowed: c.pointee.borrowed,
        permanent: c.pointee.permanent)
    }
    // Replacement normally reuses the old slot, even when the table is full.
    guard unused > 0 || c.pointee.generation < HandleLayout.lastGeneration else { return .limit }
    let held = remove(c, index: Int(handleIndex(name)))
    let replacement = held.countsHandle
      ? ObjectGrant.movedHandle(header: held.header, rights: reduced)
      : ObjectGrant(header: held.header, rights: reduced, countsHandle: false)
    return .installed(publish(replacement))
  }

  /// Names are an immutable kernel-private copy. Preflight the entire batch
  /// before moving any references. The receiver of a moved grant must either
  /// transfer it onward or drop it, including on backpressure or peer death.
  public mutating func moveForChannel(
    _ names: UnsafeBufferPointer<UInt64>,
    invalidate: (UInt64) -> Void = { _ in },
    take: (consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    guard names.count <= 64 else { return .invalidHandle }
    for i in names.indices {
      guard let c = live(names[i]), !c.pointee.borrowed else { return .invalidHandle }
      guard c.pointee.rights.load(ordering: .sequentiallyConsistent) & TarwinRights.transfer != 0 else {
        return .accessDenied
      }
      for j in 0..<i where names[i] == names[j] { return .invalidHandle }
    }
    for name in names {
      let grant = remove(live(name)!, index: Int(handleIndex(name)))
      invalidate(name)
      take(grant)
    }
    return .allowed
  }

  /// Kernel-authority move for launcher startup assembly. Unlike a user
  /// Channel.write this does not require Transfer: the narrowed rights are the
  /// child's authority, while the Launcher's act of installation is not a
  /// user-initiated transfer. Handles are still validated, unique and consumed
  /// exactly once under the writer lock.
  public mutating func moveForKernel(
    _ names: UnsafeBufferPointer<UInt64>,
    invalidate: (UInt64) -> Void = { _ in },
    take: (consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    guard names.count <= 64 else { return .invalidHandle }
    for i in names.indices {
      guard let c = live(names[i]), !c.pointee.borrowed else { return .invalidHandle }
      for j in 0..<i where names[i] == names[j] { return .invalidHandle }
    }
    for name in names {
      let grant = remove(live(name)!, index: Int(handleIndex(name)))
      invalidate(name)
      take(grant)
    }
    return .allowed
  }

  /// Drain with the same exact closeable-handle reporting as closeDetailed.
  /// Process termination uses this path: kill-on-close is a property of the
  /// last capability disappearing, not of one particular close syscall.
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
      let c = cells.baseAddress! + slot
      let next = liveLinks(slot).next
      let name = c.pointee.published.load(ordering: .sequentiallyConsistent)
      if name != 0 {
        let grant = remove(c, index: slot)
        let koid = grant.header.pointee.koid
        let kind = grant.header.pointee.kind
        invalidate(name)
        if grant.drop(retire: retire) { lastHandle(koid, kind) }
      }
      slot = next
    }
  }

  public mutating func drain(
    invalidate: (UInt64) -> Void = { _ in }, retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    drainDetailed(invalidate: invalidate, retire: retire, lastHandle: { _, _ in })
  }
}
