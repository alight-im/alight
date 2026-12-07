import TarwinObject

/// The lifecycle boundary a process table needs to propagate object-rights
/// revocation. Implementations run inside the caller's table mutation lane;
/// they may take the affected object's operation lock but must not sleep,
/// allocate or re-enter this table. An implementation using an
/// `ObjectRevocationRouter` shard takes that bounded shard lock only to read
/// the route, releases it, and only then waits for the object's operation
/// lock. Route withdrawal or completion settlement may retake the shard lock
/// beneath that object lock; it never inverts that order while still holding
/// the shard.
public protocol ObjectRevocationLifecycle {
  /// Enqueue final object destruction; storage is reclaimed after the read
  /// epoch by the composition, never here.
  @_semantics("tarwin.context.any")
  mutating func retireObject(_ header: UnsafePointer<ObjectHeader>)

  /// `name` closed in `process`. Cancel every in-flight operation admitted
  /// through this exact pair. `processExit` distinguishes the drain lane for
  /// diagnostics; its propagation scope is the same as close.
  @_semantics("tarwin.context.any")
  mutating func handleClosed(process: UInt64, name: UInt64, processExit: Bool)

  /// `name` was atomically replaced by `replacement`, a narrower handle to
  /// the same capability. Cancel only the in-flight operations whose
  /// admission dependency intersects `revokedRights`; other already admitted
  /// operations retain the authority they were proved to need and migrate
  /// their exact revocation ownership to the replacement so its later close
  /// cancels precisely that inherited work.
  @_semantics("tarwin.context.any")
  mutating func handleDowngraded(
    process: UInt64, name: UInt64, replacement: UInt64, revokedRights: UInt64)

  /// `name` moved out of this process. This is withdrawal for future
  /// admissions, not close revocation of already admitted operations.
  @_semantics("tarwin.context.any")
  mutating func handleTransferred(process: UInt64, name: UInt64)

  /// The final closeable capability to an object disappeared globally.
  @_semantics("tarwin.context.any")
  mutating func lastHandleClosed(koid: UInt64, kind: UInt32)
}

/// A process handle table with the revocation edge semantics of §9 made
/// explicit. The wrapped `HandleTable` remains the authority for publication,
/// capacity, generation and reference lifetime; this type's job is to make
/// every edge use the correct propagation lane exactly once.
///
/// The process owner is the never-reused koid of the process object. Numeric
/// handle equality across two process tables is not capability equality, so
/// every propagation record carries both halves.
public struct RevokingHandleTable: ~Copyable {
  private var table: HandleTable
  public let process: UInt64

  @_semantics("tarwin.context.any")
  public init?(storage: UnsafeMutableBufferPointer<HandleCell>, salt: UInt8, process: UInt64) {
    guard process != 0, let table = unsafe HandleTable(storage: storage, salt: salt) else {
      return nil
    }
    self.table = consume table
    self.process = process
  }

  public var count: Int {
    @_semantics("tarwin.context.any") get { table.count }
  }

  public var freeCount: Int {
    @_semantics("tarwin.context.any") get { table.freeCount }
  }

  public var reader: HandleReadView {
    @_semantics("tarwin.context.any") get { table.reader }
  }

  /// Install a newly minted capability. Installation performs no revocation;
  /// rights have already been constrained by the object maximum before the
  /// grant exists.
  @_semantics("tarwin.context.any")
  public mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64)
    -> HandleMutation
  {
    unsafe table.install(header, rights: rights)
  }

  /// Install a capability moved through a channel or startup message. Move
  /// installation itself narrows Resources as Tarwin requires; the old
  /// process's withdrawal was reported when the grant left its table.
  @_semantics("tarwin.context.any")
  public mutating func installMoved(_ grant: consuming ObjectGrant) -> MoveInstallResult {
    table.installMoved(grant)
  }

  /// Duplicate does not revoke anything. The new capability may be narrower
  /// but the source remains installed under its old name.
  @_semantics("tarwin.context.any")
  public mutating func duplicate(_ name: UInt64, rights: UInt64) -> HandleMutation {
    ObjectGenericCalls.duplicate(in: &table, name: name, rights: rights)
  }

  /// Atomically replace `name` with a reduced-rights handle. The old name is
  /// invalidated once; propagation is selective because the replacement stays
  /// in the same process and operation admissions record their right needs.
  @_semantics("tarwin.context.any")
  public mutating func replace<L: ObjectRevocationLifecycle>(
    _ name: UInt64, rights: UInt64, lifecycle: inout L
  ) -> HandleMutation {
    // Snapshot the old publication before substituting the reduced grant. The
    // exact mask matters: only authority actually withdrawn from this handle
    // may revoke an in-flight operation. The conservative complement remains
    // solely as the impossible-state fallback if the mutation lane observed a
    // publication that could no longer be pinned.
    let oldRights = unsafe ObjectHandleAdmission.exactPublishedRights(
      in: table.reader, name: name,
      retire: { unsafe lifecycle.retireObject($0) })
    let result = ObjectGenericCalls.replace(in: &table, name: name, rights: rights)
    if case .installed(let replacement) = result {
      var revokedRights = ObjectRightsAlgebra.potentiallyRevokedByReplacement(newRights: rights)
      if let oldRights {
        revokedRights = ObjectRightsAlgebra.revokedRights(before: oldRights, after: rights)
      }
      lifecycle.handleDowngraded(
        process: process, name: name, replacement: replacement, revokedRights: revokedRights)
    }
    return result
  }

  /// Close one handle. The object operation invalidation is published while
  /// the close still owns the object reference, matching the race boundary
  /// documented by `ObjectRightsRevocationSet`.
  @_semantics("tarwin.context.any")
  public mutating func closeDetailed<L: ObjectRevocationLifecycle>(
    _ name: UInt64, lifecycle: inout L
  ) -> HandleCloseOutcome {
    unsafe ObjectGenericCalls.close(
      in: &table, name: name,
      invalidate: { lifecycle.handleClosed(process: process, name: $0, processExit: false) },
      retire: { unsafe lifecycle.retireObject($0) },
      lastHandle: { lifecycle.lastHandleClosed(koid: $0, kind: $1) })
  }

  @_semantics("tarwin.context.any")
  public mutating func close<L: ObjectRevocationLifecycle>(
    _ name: UInt64, lifecycle: inout L
  ) -> Bool {
    closeDetailed(name, lifecycle: &lifecycle).closed
  }

  /// Close every name in an already copied kernel batch, continuing past
  /// invalid entries exactly as LibTessera's closeMany requires. The result is
  /// false when any entry was invalid; closure propagation still happens for
  /// every valid entry in list order.
  // Invariant: `names` is the caller's kernel-private immutable copy, read
  // only inside its bounds.
  @_semantics("tarwin.context.any")
  public mutating func closeMany<L: ObjectRevocationLifecycle>(
    _ names: UnsafeBufferPointer<UInt64>, lifecycle: inout L
  ) -> Bool {
    let result = unsafe ObjectGenericCalls.closeMany(
      in: &table, names: names,
      invalidate: { lifecycle.handleClosed(process: process, name: $0, processExit: false) },
      retire: { unsafe lifecycle.retireObject($0) },
      lastHandle: { lifecycle.lastHandleClosed(koid: $0, kind: $1) })
    return result == .closedAll
  }

  /// Channel transfer consumes local names. That withdrawal prevents every
  /// later admission through them but is not close revocation of operations
  /// already admitted: the capability survived the transfer and the original
  /// operation keeps the process/port pair it was admitted with.
  // Invariant: `names` is the caller's kernel-private immutable copy, read
  // only inside its bounds by the table implementation.
  @_semantics("tarwin.context.any")
  public mutating func moveForChannel<L: ObjectRevocationLifecycle>(
    _ names: UnsafeBufferPointer<UInt64>, lifecycle: inout L,
    take: (consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    unsafe table.moveForChannel(
      names,
      invalidate: { lifecycle.handleTransferred(process: process, name: $0) },
      take: take)
  }

  /// Startup-handle moves at `Process.launch` consume the parent's names on
  /// submission. They use the transfer lane for the same reason channel moves
  /// do: admission through the old parent name ends, while already admitted
  /// operations are not retroactively closed. `admit` remains the caller's
  /// last fallible preflight and nothing moves when it refuses.
  // Invariant: `names` is the caller's kernel-private immutable copy, read
  // only inside its bounds by the table implementation.
  @_semantics("tarwin.context.any")
  public mutating func moveForLaunch<L: ObjectRevocationLifecycle>(
    _ names: UnsafeBufferPointer<UInt64>, lifecycle: inout L,
    admit: () -> Bool = { true },
    take: (Int, consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    unsafe table.moveForLaunch(
      names,
      admit: admit,
      invalidate: { lifecycle.handleTransferred(process: process, name: $0) },
      take: take)
  }

  /// Kernel-authority startup moves have the same withdrawal semantics as a
  /// channel move. The narrower child grant is produced by the move install,
  /// not by re-expanding rights here.
  // Invariant: `names` is the caller's kernel-private immutable copy, read
  // only inside its bounds by the table implementation.
  @_semantics("tarwin.context.any")
  public mutating func moveForKernel<L: ObjectRevocationLifecycle>(
    _ names: UnsafeBufferPointer<UInt64>, lifecycle: inout L,
    take: (consuming ObjectGrant) -> Void
  ) -> HandleCheck {
    unsafe table.moveForKernel(
      names,
      invalidate: { lifecycle.handleTransferred(process: process, name: $0) },
      take: take)
  }

  /// Kernel-authority move of one exactly revalidated handle. The single-name
  /// edge is still a transfer withdrawal: admission through the old local name
  /// ends when the grant leaves this table, while operations already admitted
  /// keep their original completion ownership.
  // Invariant: `object` is the pinned header the caller resolved before this
  // mutation lane; the table compares the address without following it.
  @_semantics("tarwin.context.any")
  public mutating func takeForKernel<L: ObjectRevocationLifecycle>(
    _ name: UInt64, object: UnsafePointer<ObjectHeader>, need: UInt64,
    lifecycle: inout L
  ) -> ObjectGrant? {
    guard let grant = unsafe table.takeForKernel(name, object: object, need: need) else {
      return nil
    }
    lifecycle.handleTransferred(process: process, name: name)
    return grant
  }

  /// Process termination closes every local capability. Propagation follows
  /// live entries only, so exit cost is proportional to open handles rather
  /// than a job-raised million-slot capacity. Borrowed permanent names are
  /// drained here even though userspace cannot close them individually.
  @_semantics("tarwin.context.any")
  public mutating func drain<L: ObjectRevocationLifecycle>(lifecycle: inout L) {
    unsafe table.drainDetailed(
      invalidate: { lifecycle.handleClosed(process: process, name: $0, processExit: true) },
      retire: { unsafe lifecycle.retireObject($0) },
      lastHandle: { lifecycle.lastHandleClosed(koid: $0, kind: $1) })
  }
}
