/// Validated x64 stop-stack topology for the terminal process-exit and
/// kernel-stop handoff. Each CPU owns two pinned, kernel-only, write-back data
/// stacks of exactly two 4 KiB pages: `outgoing`, on which the captured frame
/// is first consumed, and `scheduler`, whose top becomes the continuation
/// stack. Each stack has an unmapped guard page immediately below it. The
/// validator proves contiguous physical backing, exact leaf encodings,
/// canonical kernel-half placement and disjoint virtual and physical storage;
/// pinning, alias exclusion, DMA exclusion and the lifetime of every pending
/// handoff remain composition obligations.
public struct X64StopStacks: Sendable {
  public static let pageBytes: UInt64 = 4096
  public static let stackBytes: UInt64 = 2 * pageBytes

  /// Physical root of the kernel template whose tables were validated.
  public let root: UInt64
  public let outgoing, scheduler: Range<UInt64>
  public let outgoingPhysical, schedulerPhysical: Range<UInt64>

  @_semantics("tarwin.context.any")
  private static func stack(
    tables: borrowing X64KernelTranslation, va: UInt64, pa: UInt64
  ) -> (virtual: Range<UInt64>, physical: Range<UInt64>)? {
    let page = pageBytes
    let kernelBase = x64KernelHalfBase(la57: tables.la57)
    let physicalLimit = UInt64(1) << UInt64(tables.paBits)
    guard va >= kernelBase + page, va <= UInt64.max - stackBytes,
      (va | pa) & (page - 1) == 0,
      pa != 0, pa <= physicalLimit - stackBytes
    else { return nil }

    let guardVA = va - page
    guard tables.leaf(guardVA) == nil,
      tables.largeLeaf(guardVA & ~(X64LargePageLevel.page2MiB.bytes - 1), level: .page2MiB) == nil,
      tables.largeLeaf(guardVA & ~(X64LargePageLevel.page1GiB.bytes - 1), level: .page1GiB) == nil
    else { return nil }

    var offset: UInt64 = 0
    while offset < stackBytes {
      guard tables.leaf(va + offset) == x64KernelPageCached(
        pa + offset, paBits: tables.paBits, write: true, execute: false,
        cachePolicy: .writeBack, global: false)
      else { return nil }
      offset += page
    }
    return (va..<(va + stackBytes), pa..<(pa + stackBytes))
  }

  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing X64KernelTranslation,
    outgoingVA: UInt64, outgoingPA: UInt64,
    schedulerVA: UInt64, schedulerPA: UInt64
  ) {
    guard let outgoing = Self.stack(tables: tables, va: outgoingVA, pa: outgoingPA),
      let scheduler = Self.stack(tables: tables, va: schedulerVA, pa: schedulerPA),
      !outgoing.virtual.overlaps(scheduler.virtual),
      !outgoing.physical.overlaps(scheduler.physical)
    else { return nil }
    root = tables.physicalRoot
    self.outgoing = outgoing.virtual
    self.scheduler = scheduler.virtual
    outgoingPhysical = outgoing.physical
    schedulerPhysical = scheduler.physical
  }

  /// The scheduler stack top for a captured frame, or nil when the frame or
  /// root is not exact stop evidence. `frame` is the interrupted stack pointer
  /// on the outgoing stack, not a copied pointer: the whole trap-frame
  /// allocation must still fit above it. The destination is the top rather
  /// than a frame offset because the handoff consumes a fresh scheduler stack.
  @_semantics("tarwin.context.any")
  public func destination(frame: UInt64, hostRoot: UInt64) -> UInt64? {
    guard hostRoot == root, frame & UInt64(X64TrapLayout.alignment - 1) == 0,
      outgoing.contains(frame),
      outgoing.upperBound - frame >= UInt64(X64TrapLayout.allocationSize)
    else { return nil }
    return scheduler.upperBound
  }
}
