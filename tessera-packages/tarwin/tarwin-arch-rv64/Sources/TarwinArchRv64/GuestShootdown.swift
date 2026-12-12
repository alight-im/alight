import KCore

/// Cross-hart execution evidence for one rv64 G-stage invalidation.
///
/// `Rv64GuestLiveEditStep.invalidate` states what must be invalidated, but a
/// correct hypervisor still has to turn that value into an HFENCE.GVMA on
/// every hart that may hold the VMID. This file owns the architectural half
/// of that transition: exact admission of the requested page or whole-VMID
/// form, exact operand derivation for the VM's x4 translation mode, local
/// execution on a hart and the remote-call entry points that carry the same
/// request to another hart.
///
/// VMID zero is refused for a scoped guest shootdown. In HFENCE.GVMA, rs2=x0
/// is the architectural all-VMID wildcard rather than a fence for a guest
/// that happens to use identifier zero. Tarwin therefore never treats zero
/// as one owned translation namespace here; the allocator reserves it for
/// Bare or deliberately untranslated execution.
public struct Rv64GuestShootdown: Equatable, Sendable {
  /// The live-edit invalidation being carried to a hart.
  public let invalidation: Rv64GuestLiveEditInvalidation
  /// The x4 mode of the VM whose walker cached the translation.
  public let mode: Rv64GuestTranslationMode

  /// Validate the whole request before it can be pinned behind a remote
  /// call. A single-page request must name a nonzero, aligned page wholly
  /// inside the VM's x4 address width. Page zero and Bare are refused rather
  /// than silently widened: rs1=x0 is architectural wildcard evidence and a
  /// Bare machine has no G-stage walker to invalidate.
  @_semantics("tarwin.context.any")
  public init?(
    _ invalidation: Rv64GuestLiveEditInvalidation,
    mode: Rv64GuestTranslationMode
  ) {
    guard mode != .bare else { return nil }
    switch invalidation {
    case .page(let guestPhysical, let vmid):
      guard vmid != 0, rvGuestVMIDValid(vmid),
        guestPhysical != 0, guestPhysical & 4095 == 0,
        rv64GuestPhysicalRangeValid(guestPhysical, bytes: 4096, mode: mode)
      else { return nil }
    case .guestAddressSpace(let vmid):
      guard vmid != 0, rvGuestVMIDValid(vmid) else { return nil }
    }
    self.invalidation = invalidation
    self.mode = mode
  }
}

/// Exact HFENCE.GVMA evidence executed on one hart.
public struct Rv64GuestLocalInvalidation: Equatable, Sendable {
  /// Architectural rs1 operand. A page operand is already shifted right by
  /// the two bits required of x4 G-stage addresses.
  public let rs1: UInt64
  /// Architectural rs2 operand: the nonzero scoped VMID.
  public let rs2: UInt64
  /// Whether this fence covers every guest-physical address of the VMID.
  public let wholeGuestAddressSpace: Bool

  @_semantics("tarwin.context.any")
  fileprivate init(rs1: UInt64, rs2: UInt64, wholeGuestAddressSpace: Bool) {
    self.rs1 = rs1
    self.rs2 = rs2
    self.wholeGuestAddressSpace = wholeGuestAddressSpace
  }
}

/// Derive the exact local HFENCE.GVMA evidence for one validated shootdown.
/// The request is a value type admitted as a whole, so malformed memory or a
/// policy failure cannot turn into a wider fence while crossing the machine.
@_semantics("tarwin.context.any")
public func rv64GuestLocalInvalidation(
  _ shootdown: Rv64GuestShootdown
) -> Rv64GuestLocalInvalidation {
  switch shootdown.invalidation {
  case .page(let guestPhysical, let vmid):
    return Rv64GuestLocalInvalidation(
      rs1: guestPhysical >> 2, rs2: UInt64(vmid), wholeGuestAddressSpace: false)
  case .guestAddressSpace(let vmid):
    return Rv64GuestLocalInvalidation(
      rs1: 0, rs2: UInt64(vmid), wholeGuestAddressSpace: true)
  }
}

/// Publication state of one pinned guest-shootdown record.
public enum Rv64GuestShootdownOutcome: Equatable, Sendable {
  /// The target hart has not completed this post.
  case pending
  /// The target hart rejected or failed the already validated request. The
  /// fence is not evidence and the retirement state must remain pending.
  case failed
  /// The target hart completed HFENCE.GVMA and published its exact operands.
  case completed(Rv64GuestLocalInvalidation)
}

/// Pinned sender-owned state for one remote guest-physical shootdown.
///
/// `KernelRemoteCall` proves only that a target routine returned; it has no
/// result channel. This record is therefore the evidence channel of the
/// architectural operation itself. The target writes the exact HFENCE.GVMA
/// operands before publishing completion, and the sender acquires them only
/// through `outcome()` after the remote call becomes idle. A boolean alone
/// would not prove which VMID or address extent the hart fenced, while an
/// unbounded result copy could not distinguish pending, failed and complete.
public struct Rv64GuestShootdownRecord: ~Copyable, @unchecked Sendable {
  private static let pending: UInt64 = 0
  private static let completed: UInt64 = 1
  private static let failed: UInt64 = 2

  /// Exact request the target hart executes. It is immutable for the life
  /// of the record, so the published operands can be checked against the
  /// operation the sender asked for rather than merely decoded as some
  /// architecturally valid fence.
  public let shootdown: Rv64GuestShootdown
  private let outcomeWord = KernelAtomicUInt64(Self.pending)
  private let rs1Word = KernelAtomicUInt64(0)
  private let rs2Word = KernelAtomicUInt64(0)
  private let wholeGuestAddressSpaceWord = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init(_ shootdown: Rv64GuestShootdown) {
    self.shootdown = shootdown
  }

  /// Prepare the record for a new post. Sending proves the matching remote
  /// call is idle before resetting it, so no target can still be publishing
  /// the previous outcome when these words are cleared.
  @_semantics("tarwin.context.any")
  public borrowing func reset() {
    rs1Word.storeRelaxed(0)
    rs2Word.storeRelaxed(0)
    wholeGuestAddressSpaceWord.storeRelaxed(0)
    outcomeWord.storeRelaxed(Self.pending)
  }

  /// Current exact outcome. Nil is malformed evidence, not pending: the
  /// completion state was reached but the operands do not equal the fence
  /// derived from this record's immutable validated shootdown. Such evidence
  /// must never retire a VMID or live edit.
  @_semantics("tarwin.context.any")
  public borrowing func outcome() -> Rv64GuestShootdownOutcome? {
    switch outcomeWord.loadAcquire() {
    case Self.pending:
      return .pending
    case Self.failed:
      return .failed
    case Self.completed:
      let evidence = Rv64GuestLocalInvalidation(
        rs1: rs1Word.loadRelaxed(), rs2: rs2Word.loadRelaxed(),
        wholeGuestAddressSpace: wholeGuestAddressSpaceWord.loadRelaxed() != 0)
      guard evidence == rv64GuestLocalInvalidation(shootdown) else { return nil }
      return .completed(evidence)
    default:
      return nil
    }
  }

  @_semantics("tarwin.context.any")
  internal borrowing func publish(_ outcome: Rv64GuestLocalInvalidation?) {
    guard let outcome else {
      outcomeWord.storeRelease(Self.failed)
      return
    }
    rs1Word.storeRelaxed(outcome.rs1)
    rs2Word.storeRelaxed(outcome.rs2)
    wholeGuestAddressSpaceWord.storeRelaxed(outcome.wholeGuestAddressSpace ? 1 : 0)
    outcomeWord.storeRelease(Self.completed)
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Execute one validated guest shootdown on this hart. Nil means the machine
  /// primitive rejected the already admitted shape; the operand derivation is
  /// total for that shape and the fence itself has no architectural failure
  /// result, so nil is machine evidence rather than a malformed request.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func rv64InvalidateGuestLocally(
    _ shootdown: Rv64GuestShootdown
  ) -> Rv64GuestLocalInvalidation? {
    let action = rv64GuestLocalInvalidation(shootdown)
    let gpa: UInt64
    let vmid: UInt16
    switch shootdown.invalidation {
    case .page(let page, let identifier):
      gpa = page
      vmid = identifier
    case .guestAddressSpace(let identifier):
      gpa = 0
      vmid = identifier
    }
    guard unsafe invalidateRv64GuestPhysicalTranslations(
      gpa: gpa, vmid: vmid, mode: shootdown.mode)
    else { return nil }
    return action
  }

  /// The remote-call routine of a guest shootdown: execute the pinned record
  /// `argument` names on this hart and publish its exact fence evidence before
  /// the queue marks the call idle. nil means the word names no record; false
  /// means a valid request did not complete and that failure is already
  /// visible through `Rv64GuestShootdownRecord.outcome()`.
  // Invariant: The caller of this `@unsafe` function passes the argument
  // word of a call posted by `rv64SendGuestShootdown`, whose sender keeps the
  // record it names pinned and its shootdown unchanged until that call is
  // idle, which it is not before this routine returns.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64ServeGuestShootdown(
    argument: UInt64
  ) -> Bool? {
    guard let record = unsafe UnsafePointer<Rv64GuestShootdownRecord>(bitPattern: UInt(argument))
    else { return nil }
    let outcome = rv64InvalidateGuestLocally(unsafe record.pointee.shootdown)
    unsafe record.pointee.publish(outcome)
    return outcome != nil
  }

  /// Ask the hart that owns `queue` to execute `record`: clear its outcome,
  /// post `call` under the composition's `routine` word and, when the queue
  /// was empty, send the remote-call IPI. The invalidation is complete on the
  /// target only when `call` is idle again and the record outcome is
  /// `.completed` with the exact fence evidence; a sender that waits must
  /// keep answering calls made to its own hart. False means `call` is still
  /// posted from an earlier use or the IPI could not be sent.
  // Invariant: The caller of this `@unsafe` function keeps `record` and
  // `call` pinned, and the record's shootdown unchanged, until `call` is
  // idle again; `queue` is the one the hart whose supervisor interrupt file
  // is mapped at `mappedFileAddress` drains with `rv64ServeGuestShootdown`
  // for `routine`.
  @_semantics("tarwin.context.any")
  @unsafe public func rv64SendGuestShootdown(
    _ record: UnsafePointer<Rv64GuestShootdownRecord>, call: UnsafeMutablePointer<KernelRemoteCall>,
    queue: borrowing KernelRemoteCallQueue, routine: UInt64, mappedFileAddress: UInt64,
    sv57: Bool = false
  ) -> Bool {
    guard unsafe call.pointee.isIdle() else { return false }
    unsafe record.pointee.reset()
    switch unsafe queue.post(call, routine: routine, argument: UInt64(UInt(bitPattern: record))) {
    case .busy: return false
    case .queued(let interruptTarget):
      guard interruptTarget else { return true }
      return rvSendKernelIPI(.remoteCall, mappedFileAddress: mappedFileAddress, sv57: sv57)
    }
  }
#endif
