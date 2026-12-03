#if !hasFeature(Embedded) || arch(riscv64)
  import TarwinArchRv64
  import TarwinMM

  // The invalidation half of a user address space's table memory on rv64
  // (Tarwin sections 13.1 and 18.3). A hart caches user translations under
  // the address space's ASID and only a fence run on that hart removes
  // them: completing an invalidation needs the per-hart ASID records, the
  // remote-call queues and the translation epoch, which the kernel
  // composition owns. This file decides what is to be invalidated for a
  // range; the carrier runs it.

  /// The composition's shootdown of one address space: it names the address
  /// space (ASID, generation, a fresh epoch) in an `RvShootdown`, runs it
  /// on the calling hart and on every other hart that may hold the address
  /// space's translations (`rv64RunShootdown`, `rv64SendShootdown`), and
  /// returns when each has acknowledged.
  public protocol RvShootdownCarrier: ~Copyable {
    /// False when the invalidation could not be completed.
    mutating func shootDown(_ invalidation: RvLiveEditInvalidation) -> Bool
  }

  /// What removes every cached translation of `[base, base + size)`. A
  /// fence names one page or one whole address space, and each fence of a
  /// page is a round of every hart: one page is fenced by its address, and
  /// anything larger, or anything a fence cannot name, by address space.
  @_semantics("tarwin.context.any")
  public func rvUserRangeInvalidation(
    base: UInt64, size: UInt64, sv57: Bool
  ) -> RvLiveEditInvalidation {
    let page = RvLiveEditInvalidation.page(virtual: base, everyASID: false)
    guard size == 4096,
      RvShootdown(page, addressSpace: nil, sv57: sv57, svinval: false) != nil
    else { return .addressSpace }
    return page
  }

  /// `TranslationInvalidator` of one address space. A fence removes cached
  /// table entries with the leaf, so `tables` asks for nothing more.
  public struct RvUserInvalidator<Carrier: RvShootdownCarrier & ~Copyable>:
    TranslationInvalidator, ~Copyable
  {
    public var carrier: Carrier
    public let sv57: Bool
    /// False once an invalidation could not be completed: the address
    /// space's cached translations are then unknown and it must not run
    /// further.
    public private(set) var intact = true

    public init(carrier: consuming Carrier, sv57: Bool) {
      self.carrier = carrier
      self.sv57 = sv57
    }

    public mutating func invalidate(base: UInt64, size: UInt64, tables: Bool) {
      guard size != 0 else { return }
      let invalidation = rvUserRangeInvalidation(base: base, size: size, sv57: sv57)
      if carrier.shootDown(invalidation) { return }
      // More than was asked, never less.
      if invalidation == .addressSpace || !carrier.shootDown(.addressSpace) { intact = false }
    }
  }
#endif
