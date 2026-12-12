import TarwinSync

/// Boxed payload published through a `HostedEpochPublication` cell.
///
/// The box mirrors the kernel's intrusive read-mostly object shape: every
/// box carries its own retirement node storage for its whole lifetime, so
/// the publication writer edge never allocates and the retirement-node
/// lookup it performs inside the serialized writer gate is one constant-time
/// stored-property read. The node allocation is one raw allocation whose
/// first stride is the initialized `EpochRetired` link; the box's own object
/// bits are stored after it at a fixed aligned offset so the universal
/// handback closure can reconstruct exactly which object a reclaimed node
/// belonged to without a table, a scan or type knowledge.
///
/// Payloads are immutable after publication. Readers receive the box inside
/// an epoch read scope; retaining the box beyond the scope is memory-safe
/// because ARC owns the storage, but the epoch contract is what makes the
/// payload's publication state exact, so compositions that mutate through
/// shared references inside the payload remain responsible for their own
/// synchronization as in the kernel object model.
public final class HostedEpochPublicationBox<Payload> {
  public let payload: Payload

  /// Raw allocation: `EpochRetired` at offset zero, box object bits at
  /// `Self.bitsOffset`. The node is embedded storage in the exact kernel
  /// sense: it is initialized once at box creation, ownership of the link
  /// transfers to the reclaimer when the box is replaced, and the allocation
  /// is released only when the box itself is destroyed, which the
  /// publication ownership chain guarantees happens no earlier than the
  /// handback of its node.
  let retirementAllocation: UnsafeMutableRawPointer

  /// The initialized intrusive retirement link at offset zero of the
  /// allocation. This is the pointer handed to the reclaimer at replacement
  /// and handed back by `advance` after the grace period.
  var retirementNode: UnsafeMutablePointer<EpochRetired> {
    retirementAllocation.assumingMemoryBound(to: EpochRetired.self)
  }

  static var bitsOffset: Int {
    let alignment = MemoryLayout<UInt>.alignment
    return (MemoryLayout<EpochRetired>.stride + alignment - 1) & ~(alignment - 1)
  }

  static var allocationSize: Int { bitsOffset + MemoryLayout<UInt>.size }

  static var allocationAlignment: Int {
    max(MemoryLayout<EpochRetired>.alignment, MemoryLayout<UInt>.alignment)
  }

  public init(payload: Payload) {
    self.payload = payload
    let allocation = UnsafeMutableRawPointer.allocate(
      byteCount: Self.allocationSize, alignment: Self.allocationAlignment)
    allocation.bindMemory(to: EpochRetired.self, capacity: 1).initialize(to: EpochRetired())
    retirementAllocation = allocation
    // The object bits are identity evidence for handback reconstruction only.
    // They deliberately carry no retain: the single ownership reference that
    // keeps a published box alive until its handback is taken by the
    // publication edge itself, so these bits are never a use-after-free
    // because they are only read while that reference is still held.
    allocation.storeBytes(
      of: UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()),
      toByteOffset: Self.bitsOffset, as: UInt.self)
  }

  deinit {
    retirementNode.deinitialize(count: 1)
    retirementAllocation.deallocate()
  }
}

/// Type-erased epoch handback service for hosted publication boxes.
///
/// One reclaimer may serve several publication cells of several payload
/// types. Because a published box's bits are stored in its own node
/// allocation and ARC identity is type-erased, one universal closure reclaims
/// every box shape exactly: it releases the single ownership reference the
/// publication edge took, after which ordinary ARC destruction releases the
/// node allocation itself. Compositions that retire non-box nodes through
/// the same reclaimer must demultiplex before consulting this closure.
public enum HostedEpochReclamation {
  /// Reclaim one handed-back publication-box node. Must be called at most
  /// once per node, exactly when `advance` hands the node back; the
  /// reclaimer's own contract already guarantees both.
  public static func reclaimBox(_ node: UnsafeMutablePointer<EpochRetired>) {
    let raw = UnsafeMutableRawPointer(node)
    let bitsOffset = (MemoryLayout<EpochRetired>.stride + MemoryLayout<UInt>.alignment - 1)
      & ~(MemoryLayout<UInt>.alignment - 1)
    let bits = raw.load(fromByteOffset: bitsOffset, as: UInt.self)
    guard let opaque = UnsafeRawPointer(bitPattern: bits) else { return }
    // This release balances the retain the successful publication edge took.
    // It may be the object's last reference; nothing in the node allocation
    // is touched afterwards because box destruction releases that memory.
    Unmanaged<AnyObject>.fromOpaque(opaque).release()
  }
}

/// Hosted owner of one pinned `KernelEpochPublication` cell composed over a
/// `HostedEpochReclaimer`.
///
/// The primitive deliberately starts from inline storage and a caller-owned
/// reclaimer coupling. This composition supplies both for hosted use: the
/// cell is allocated and initialized before use, pinned for the object's
/// whole lifetime, and destroyed before the storage is released; every
/// operation names the exact primitive reclaimer of the supplied hosted
/// reclaimer, so publication reads and writer edges enter the identical
/// epoch domain that binding and driver evidence already use.
///
/// The published word is the box object pointer itself, which preserves the
/// primitive's exact semantics: republishing the already current box is
/// `.unchanged`, and conditional publication compares exact object identity
/// of the current publication. Ownership follows the kernel intrusive
/// contract. A successful publication takes one retain of the new box before
/// the word becomes visible; that reference is released only when the box's
/// own retirement node is handed back after its grace period, so the node
/// allocation embedded in the box can never be freed beneath the reclaimer.
/// A failed publication is atomic: nothing is published, nothing is queued
/// and the edge's retain is dropped again before returning.
///
/// Retirement nodes of replaced boxes are queued by the primitive after the
/// writer gate is released, and the composition kicks the hosted reclaimer's
/// driver exactly when a nonzero predecessor was queued, so writer threads
/// still never wait for reclamation while a running driver drains batches in
/// bounded quanta. Reclamation itself is the universal
/// `HostedEpochReclamation.reclaimBox` closure, supplied either to the
/// driver or to manual `advance` calls.
///
/// Destruction follows the upstream contract: every reader has left, every
/// retired node has been handed back and reclaimed, and the driver is
/// stopped. A box still current at destruction has never been queued; the
/// destructor releases its publication-edge reference directly.
public final class HostedEpochPublication<Payload>: @unchecked Sendable {
  public typealias Box = HostedEpochPublicationBox<Payload>

  /// The hosted reclaimer whose domain protects every read and whose chains
  /// carry every replaced box. The composition borrows it; destruction order
  /// (reclaimer outliving its publication cells) is the caller's contract,
  /// exactly as the primitive documents for one-owner placement.
  public let reclaimer: HostedEpochReclaimer

  private let cell: UnsafeMutablePointer<KernelEpochPublication>

  /// Allocate and pin one publication cell. When `initial` is supplied the
  /// cell starts populated through the ordinary publication path: the edge
  /// takes the initial box's ownership reference and no predecessor exists
  /// to retire. Nil means allocation failure; the primitive value type has
  /// no failure surface of its own beyond the caller-pinned storage this
  /// object supplies.
  public init?(reclaimer: HostedEpochReclaimer, initial: Box? = nil) {
    let cell = UnsafeMutablePointer<KernelEpochPublication>.allocate(capacity: 1)
    cell.initialize(to: KernelEpochPublication())
    self.reclaimer = reclaimer
    self.cell = cell
    if let initial {
      let retain = Unmanaged.passRetained(initial)
      let published = cell.pointee.publish(
        in: reclaimer.primitiveReclaimer.pointee,
        value: Self.word(for: initial)
      ) { _ in nil }
      switch published {
      case .published:
        break
      case .unchanged, .retirementUnavailable:
        // An empty fresh cell cannot produce either result for a nonzero
        // word; release defensively so a primitive evolution cannot leak.
        retain.release()
      }
    }
  }

  deinit {
    // A still-current box was never queued for reclamation, so its
    // publication-edge reference is released here directly. Boxes already
    // replaced are the reclaimer's upstream destruction contract.
    let current = cell.pointee.diagnosticValue()
    if current != 0, let opaque = UnsafeRawPointer(bitPattern: UInt(current)) {
      Unmanaged<AnyObject>.fromOpaque(opaque).release()
    }
    cell.deinitialize(count: 1)
    cell.deallocate()
  }

  private static func word(for box: Box) -> UInt64 {
    UInt64(UInt(bitPattern: Unmanaged.passUnretained(box).toOpaque()))
  }

  private static func box(for word: UInt64) -> Box? {
    guard word != 0, let opaque = UnsafeRawPointer(bitPattern: UInt(word)) else { return nil }
    return Unmanaged<Box>.fromOpaque(opaque).takeUnretainedValue()
  }

  /// Read the current box inside the epoch that protects its storage. The
  /// body must copy out everything it needs beyond the scope; the box object
  /// itself remains memory-safe under ARC but its publication currency ends
  /// with the scope. `slot` is the primitive's explicit participant slot.
  @_semantics("tarwin.context.any")
  public func withRead<R: ~Copyable>(slot: Int, _ body: (Box?) -> R) -> R {
    cell.pointee.withRead(in: reclaimer.primitiveReclaimer.pointee, slot: slot) { word in
      body(Self.box(for: word))
    }
  }

  /// Read the current box through the calling thread's bound participant
  /// slot. Nil means the thread has no binding, exactly as the reclaimer's
  /// convenience read reports; an empty cell is `nil` inside the body
  /// instead, preserving the distinction between admission failure and an
  /// empty publication.
  public func withCurrentRead<R>(_ body: (Box?) -> R) -> R? {
    // Resolve the binding first, then take the primitive's exact acquire
    // load inside the domain. The slot cannot change underneath the call
    // because only the calling thread can unbind itself.
    guard let slot = reclaimer.currentBoundSlot() else { return nil }
    return cell.pointee.withRead(in: reclaimer.primitiveReclaimer.pointee, slot: slot) { word in
      body(Self.box(for: word))
    }
  }

  /// Publish `box` unconditionally, or clear the cell when `box` is nil.
  /// The result is the primitive's exact evidence: `.published` carries the
  /// replaced word, `.unchanged` means the identical box was already current
  /// (or the cell was already empty), and `.retirementUnavailable` is atomic
  /// failure with nothing published or queued. A nonzero predecessor's node
  /// is queued with the reclaimer by the primitive after the writer gate is
  /// released; this composition then kicks the driver so one bounded drain
  /// pass is scheduled without the writer ever waiting for it.
  @discardableResult
  public func publish(pause: () -> Void = {}, _ box: Box?) -> EpochPublicationResult {
    var retain: Unmanaged<Box>?
    if let box { retain = Unmanaged.passRetained(box) }
    let value = box.map(Self.word(for:)) ?? 0
    let primitive = reclaimer.primitiveReclaimer
    let result = cell.pointee.publish(
      pause: pause,
      in: primitive.pointee,
      value: value
    ) { predecessor in
      // Consulted only for the exact nonzero predecessor inside the
      // serialized writer edge. The predecessor box is still owned by its
      // own publication edge reference at this point, so reconstructing its
      // identity is a constant-time read of storage that cannot be freed.
      guard let opaque = UnsafeRawPointer(bitPattern: UInt(predecessor)) else { return nil }
      return Unmanaged<Box>.fromOpaque(opaque).takeUnretainedValue().retirementNode
    }
    switch result {
    case .published(let previous):
      if previous != 0 { reclaimer.kickReclamationDriver() }
    case .unchanged, .retirementUnavailable:
      retain?.release()
    }
    return result
  }

  /// Publish `box` only when the exact `expected` box identity is still the
  /// serialized current publication. This is the removal/replacement form
  /// for a writer that observed the cell inside an epoch: because writers
  /// serialize on one gate, no concurrent replacement can hide between the
  /// observation and this mutation. `nil` expectation means the empty cell.
  /// The result is the primitive's exact conditional evidence.
  @discardableResult
  public func publishIfCurrent(
    pause: () -> Void = {},
    expected: Box?,
    _ box: Box?
  ) -> EpochConditionalPublicationResult {
    var retain: Unmanaged<Box>?
    if let box { retain = Unmanaged.passRetained(box) }
    let value = box.map(Self.word(for:)) ?? 0
    let expectedWord = expected.map(Self.word(for:)) ?? 0
    let primitive = reclaimer.primitiveReclaimer
    let result = cell.pointee.publishIfCurrent(
      pause: pause,
      in: primitive.pointee,
      expected: expectedWord,
      value: value
    ) { predecessor in
      guard let opaque = UnsafeRawPointer(bitPattern: UInt(predecessor)) else { return nil }
      return Unmanaged<Box>.fromOpaque(opaque).takeUnretainedValue().retirementNode
    }
    switch result {
    case .published(let previous):
      if previous != 0 { reclaimer.kickReclamationDriver() }
    case .notCurrent, .unchanged, .retirementUnavailable:
      retain?.release()
    }
    return result
  }

  /// Instantaneous diagnostic identity of the current box. Not a lifetime
  /// pin: the box may already have been replaced. Use `withRead` for access.
  public var diagnosticBox: Box? {
    Self.box(for: cell.pointee.diagnosticValue())
  }
}
