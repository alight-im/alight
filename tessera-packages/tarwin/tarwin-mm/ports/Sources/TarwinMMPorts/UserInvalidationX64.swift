#if !hasFeature(Embedded) || arch(x86_64)
  import TarwinArchX64
  import TarwinMM

  // The invalidation half of a user address space's table memory on x64
  // (Tarwin sections 13.1 and 18.3). A CPU caches user translations under
  // the address space's PCID, and only an instruction run on that CPU, or
  // INVLPGB where the machine has it, removes them: completing an
  // invalidation needs the per-CPU PCID records, the remote-call queues and
  // the translation epoch, which the kernel composition owns. This file
  // decides what is to be invalidated for a range; the carrier runs it.

  /// The composition's shootdown of one address space: it names the address
  /// space (PCID, generation, a fresh epoch) in an `X64Shootdown`, runs it
  /// on the calling CPU and on every other CPU that may hold the address
  /// space's translations (`x64RunShootdown`, `x64SendShootdown`, or
  /// `x64BroadcastShootdown`), and returns when each has acknowledged.
  public protocol X64ShootdownCarrier: ~Copyable {
    /// False when the invalidation could not be completed.
    mutating func shootDown(_ invalidation: X64LiveEditInvalidation) -> Bool
  }

  /// What removes every cached translation of `[base, base + size)`: one
  /// invalidation per 4 KiB page, which also removes a large translation
  /// that covers the page, or the whole address space when the range is
  /// more pages than one edit may name or is not a page range at all.
  @_semantics("tarwin.context.any")
  public func x64UserRangeInvalidation(
    base: UInt64, size: UInt64, tables: Bool, la57: Bool
  ) -> X64LiveEditInvalidation {
    let (end, overflow) = base.addingReportingOverflow(size)
    guard size != 0, !overflow else { return .addressSpace }
    let pages = X64LiveEditInvalidation.pages(
      start: base, end: end, stride: 4096, leafOnly: !tables)
    return X64Shootdown(pages, addressSpace: nil, la57: la57) == nil ? .addressSpace : pages
  }

  /// `TranslationInvalidator` of one address space.
  public struct X64UserInvalidator<Carrier: X64ShootdownCarrier & ~Copyable>:
    TranslationInvalidator, ~Copyable
  {
    public var carrier: Carrier
    public let la57: Bool
    /// False once an invalidation could not be completed: the address
    /// space's cached translations are then unknown and it must not run
    /// further.
    public private(set) var intact = true

    public init(carrier: consuming Carrier, la57: Bool) {
      self.carrier = carrier
      self.la57 = la57
    }

    public mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
      guard size != 0 else { return }
      let invalidation = x64UserRangeInvalidation(base: base, size: size, tables: tables, la57: la57)
      if carrier.shootDown(invalidation) { return }
      // More than was asked, never less.
      if invalidation == .addressSpace || !carrier.shootDown(.addressSpace) { intact = false }
    }
  }
#endif
