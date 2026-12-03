import KCore

/// Tarwin section 18.3: "TLB invalidation uses broadcast instructions where
/// the architecture has them (… `sinval.vma` with Svinval on rv64) and IPIs
/// otherwise." SFENCE.VMA and SINVAL.VMA act on the hart that executes them
/// only, so on rv64 every invalidation of a translation another hart may
/// hold is carried to that hart: this file is the execution of one
/// `RvLiveEditInvalidation` on a hart, with SINVAL.VMA for a single leaf
/// where the machine has Svinval, and the request another hart is sent
/// through a kcore remote call.

/// The address space an invalidation belongs to, as the harts know it.
public struct RvShootdownAddressSpace: Equatable, Sendable {
  /// The ASID the allocator gave the address space, in `generation`.
  public let asid: UInt16
  public let generation: UInt64
  /// The epoch the edit started (`RvTranslationEpoch.advance`).
  public let epoch: UInt64

  /// Refuses ASID 0, which no address space of an allocator holds, and an
  /// epoch no edit starts.
  @_semantics("tarwin.context.any")
  public init?(asid: UInt16, generation: UInt64, epoch: UInt64) {
    guard Int(asid) >= rvFirstUserASID, epoch > 1 else { return nil }
    self.asid = asid
    self.generation = generation
    self.epoch = epoch
  }
}

/// One invalidation to run on a hart. `addressSpace` is nil for the kernel
/// half, whose translations are global, and for every edit on a machine
/// that runs without ASIDs, where user translations are cached under
/// ASID 0.
public struct RvShootdown: Equatable, Sendable {
  public let invalidation: RvLiveEditInvalidation
  public let addressSpace: RvShootdownAddressSpace?
  public let sv57: Bool
  /// Whether the harts have Svinval (they all do or none does).
  public let svinval: Bool

  /// Refuses a page that is not one: unaligned, not canonical, or address
  /// zero, which the fence's operand cannot name.
  @_semantics("tarwin.context.any")
  public init?(
    _ invalidation: RvLiveEditInvalidation, addressSpace: RvShootdownAddressSpace?, sv57: Bool,
    svinval: Bool
  ) {
    if case .page(let virtual, _) = invalidation {
      guard virtual != 0, virtual & 4095 == 0, rvCanonicalAddress(virtual, sv57: sv57) else {
        return nil
      }
    }
    self.invalidation = invalidation
    self.addressSpace = addressSpace
    self.sv57 = sv57
    self.svinval = svinval
  }
}

/// What one hart executes for a shootdown. Unlike a CPU with PCIDs, a hart
/// can name any ASID in a fence, installed or not, so no form waits for a
/// switch.
public enum RvLocalInvalidation: Equatable, Sendable {
  /// SINVAL.VMA between SFENCE.W.INVAL and SFENCE.INVAL.IR for the leaf at
  /// `virtual` under `asid`.
  case leaf(virtual: UInt64, asid: UInt16)
  /// SFENCE.VMA at `virtual` under `asid`.
  case page(virtual: UInt64, asid: UInt16)
  /// SFENCE.VMA at `virtual` with rs2 = x0: every address space, and the
  /// only form that removes a global translation.
  case pageEverywhere(virtual: UInt64)
  /// SFENCE.VMA with rs1 = x0 under `asid`: all its non-global
  /// translations.
  case addressSpace(asid: UInt16)
  /// SFENCE.VMA with both operands x0.
  case everything
}

/// What a hart executes for `shootdown`.
@_semantics("tarwin.context.any")
public func rvLocalInvalidation(_ shootdown: RvShootdown) -> RvLocalInvalidation {
  // Without an allocator every user root runs under ASID 0.
  let asid = shootdown.addressSpace?.asid ?? 0
  switch shootdown.invalidation {
  case .page(let virtual, let everyASID):
    if everyASID { return .pageEverywhere(virtual: virtual) }
    if shootdown.svinval { return .leaf(virtual: virtual, asid: asid) }
    return .page(virtual: virtual, asid: asid)
  case .addressSpace:
    return .addressSpace(asid: asid)
  case .everything:
    return .everything
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Run `shootdown` on this hart and return what was executed.
  @_semantics("tarwin.context.any")
  public func rv64InvalidateLocally(_ shootdown: RvShootdown) -> RvLocalInvalidation {
    let action = rvLocalInvalidation(shootdown)
    // Invariant: each form removes cached translations only; the operands
    // were checked when the request was made, so none is refused.
    switch action {
    case .leaf(let virtual, let asid):
      _ = unsafe invalidateRv64LeafTranslation(
        va: virtual, asid: asid, svinval: true, sv57: shootdown.sv57)
    case .page(let virtual, let asid):
      _ = unsafe invalidateRv64Translations(va: virtual, asid: asid, sv57: shootdown.sv57)
    case .pageEverywhere(let virtual):
      _ = unsafe invalidateRv64GlobalTranslations(va: virtual, sv57: shootdown.sv57)
    case .addressSpace(let asid):
      _ = unsafe invalidateRv64Translations(va: 0, asid: asid, sv57: shootdown.sv57)
    case .everything:
      rv64InvalidateLocalContexts()
    }
    return action
  }

  /// Run `shootdown` on this hart, whose record is `processor`, and record
  /// that the hart has seen the edit's epoch. The initiating hart calls
  /// this for itself; the others reach it through `rv64ServeShootdown`.
  /// Interrupts are masked.
  @_semantics("tarwin.context.any")
  public func rv64RunShootdown(
    _ shootdown: RvShootdown, processor: inout RvProcessorASIDs
  ) -> RvLocalInvalidation {
    let action = rv64InvalidateLocally(shootdown)
    if let space = shootdown.addressSpace {
      processor.acknowledge(
        identifier: space.asid, generation: space.generation, epoch: space.epoch)
    }
    return action
  }

  /// The remote-call routine of a shootdown: run the request `argument`
  /// names on this hart (`rv64RunShootdown`) and return what was executed,
  /// or nil for a word that names no request. Called from the hart's
  /// remote-call drain with interrupts masked.
  // Invariant: The caller of this `@unsafe` function passes the argument
  // word of a call posted by `rv64SendShootdown`, whose sender keeps the
  // request it names pinned and unchanged until that call is idle, which it
  // is not before this routine returns.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64ServeShootdown(
    argument: UInt64, processor: inout RvProcessorASIDs
  ) -> RvLocalInvalidation? {
    guard let request = unsafe UnsafePointer<RvShootdown>(bitPattern: UInt(argument)) else {
      return nil
    }
    return rv64RunShootdown(unsafe request.pointee, processor: &processor)
  }

  /// The routine for a hart that runs without ASIDs and so keeps no record.
  // Invariant: as for the form above.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64ServeShootdown(argument: UInt64) -> RvLocalInvalidation? {
    guard let request = unsafe UnsafePointer<RvShootdown>(bitPattern: UInt(argument)) else {
      return nil
    }
    return rv64InvalidateLocally(unsafe request.pointee)
  }

  /// Ask the hart that owns `queue` to run `request`: post `call` for it
  /// under the composition's `routine` word and, when the queue was empty,
  /// send that hart the remote-call IPI. The invalidation is complete on
  /// the target once `call` is idle again; a sender that waits must keep
  /// answering calls made to its own hart. false means `call` is still
  /// posted from an earlier use or the IPI could not be sent.
  // Invariant: The caller of this `@unsafe` function keeps `request` and
  // `call` pinned, and `request` unchanged, until `call` is idle again;
  // `queue` is the one the hart whose supervisor interrupt file is mapped
  // at `mappedFileAddress` drains with `rv64ServeShootdown` for `routine`.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64SendShootdown(
    _ request: UnsafePointer<RvShootdown>, call: UnsafeMutablePointer<KernelRemoteCall>,
    queue: borrowing KernelRemoteCallQueue, routine: UInt64, mappedFileAddress: UInt64
  ) -> Bool {
    switch unsafe queue.post(call, routine: routine, argument: UInt64(UInt(bitPattern: request))) {
    case .busy: return false
    case .queued(let interruptTarget):
      guard interruptTarget else { return true }
      let sv57 = unsafe request.pointee.sv57
      return rvSendKernelIPI(.remoteCall, mappedFileAddress: mappedFileAddress, sv57: sv57)
    }
  }
#endif
