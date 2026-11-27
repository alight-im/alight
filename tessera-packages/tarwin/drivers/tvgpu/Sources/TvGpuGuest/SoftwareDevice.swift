/// Result of consuming at most one command-ring slot for a software device
/// lane. `.rejected` means the copied bytes formed a wire command but device
/// admission refused it; the lane is quarantined and an exact failure receipt
/// is published or retained in `pendingCompletion` for ordered transmission.
public enum TvGpuDeviceCommandPoll: Equatable {
  case empty
  case accepted
  case rejected
  case transportFault
}

/// Result of publishing a device completion. `.pending` means the completion
/// ring was validly full and the exact receipt remains retained inside the
/// device lane; it is never dropped or reordered because of backpressure.
public enum TvGpuDeviceCompletionPoll: Equatable {
  case empty
  case published
  case pending
  case transportFault
}

/// One ring-attached software device lane for the MosaicDisplay presentation
/// profile. The lane owns no memory: ring storage belongs to the transport
/// binding, pixel backing to the memory owner, and the two scratch slots to
/// the driver. It consumes only private copies produced by
/// `TvGpuDeviceEndpoint`, executes them through `TvGpuSoftwareSurface`, and
/// copies completion records back before release publication. Doorbell and
/// interrupt edges remain outside this portable type.
///
/// This is deliberately one authenticated client/context/epoch lane. A clean
/// surface replacement may rebind the lane's presentation target, but only
/// after every old-registration frame and receipt has drained; a device
/// service can replicate the value for independent queues without giving one
/// surface's wire integer authority in another context.
public struct TvGpuSoftwareDeviceLane: ~Copyable {
  private var surface: TvGpuSoftwareSurface
  private var endpoint: TvGpuDeviceEndpoint
  private var grant: MosaicGrant
  private let commandScratch: UnsafeMutableRawBufferPointer
  private let completionScratch: UnsafeMutableRawBufferPointer
  private var pending: MosaicReceipt?
  /// At reset a rendered receipt can already be backpressured while the same
  /// outstanding frame still needs an exact failure. One serial lane never
  /// produces more than those two terminal completions, so the second fixed
  /// slot preserves FIFO ordering without allocation or unbounded history.
  private var followingPending: MosaicReceipt?
  private var resetFailureIssued = false
  private var powerDownRecorded = false
  private var transportFailed = false
  private let identity: TvGpuLaneIdentity
  private var counters = TvGpuLaneCounters()
  /// Fixed driver-service storage for adapter-wide aggregation. It is not
  /// owned or lifetime-managed by this lane; callers attach it only while
  /// the lane is serviced on the same serialized device path.
  private let adapterCounters: UnsafeMutablePointer<TvGpuAdapterCounters>?
  private var firstFaultReport: TvGpuFaultReport?
  private var secondFaultReport: TvGpuFaultReport?

  public init?(
    surface: consuming TvGpuSoftwareSurface,
    endpoint: consuming TvGpuDeviceEndpoint,
    identity: TvGpuLaneIdentity,
    commandScratch: UnsafeMutableRawBufferPointer,
    completionScratch: UnsafeMutableRawBufferPointer,
    adapterCounters: UnsafeMutablePointer<TvGpuAdapterCounters>? = nil
  ) {
    if let adapterCounters {
      let counterBytes = UnsafeRawBufferPointer(
        start: UnsafeRawPointer(adapterCounters), count: MemoryLayout<TvGpuAdapterCounters>.stride)
      guard !TvGpuSoftwareImage.overlaps(counterBytes, UnsafeRawBufferPointer(commandScratch)),
        !TvGpuSoftwareImage.overlaps(counterBytes, UnsafeRawBufferPointer(completionScratch))
      else { return nil }
    }
    guard commandScratch.count == TvGpuTransportLayout.commandSlotBytes,
      completionScratch.count == TvGpuTransportLayout.receiptSlotBytes,
      commandScratch.baseAddress != nil, completionScratch.baseAddress != nil,
      !TvGpuSoftwareImage.overlaps(
        UnsafeRawBufferPointer(commandScratch), UnsafeRawBufferPointer(completionScratch)),
      endpoint.negotiation.binds(grant: surface.grant),
      adapterCounters == nil || adapterCounters?.pointee.adapter == identity.adapter
    else { return nil }
    grant = surface.grant
    self.surface = consume surface
    self.endpoint = consume endpoint
    self.identity = identity
    self.commandScratch = commandScratch
    self.completionScratch = completionScratch
    self.adapterCounters = adapterCounters
  }

  public var outstanding: MetalSurfaceCommand? { surface.outstanding }
  public var pendingCompletion: MosaicReceipt? { pending }
  /// The immutable client/context/device/epoch and ring-geometry proof this
  /// lane's endpoint was opened under. Device-service composition uses it to
  /// keep a lane and its doorbell page from different negotiations apart.
  public var negotiation: TvGpuQueueNegotiation { endpoint.negotiation }
  /// Number of exact receipts retained behind valid completion-ring
  /// backpressure, in publication order. Two is the reset case described at
  /// `followingPending`; the count never grows with transport history.
  public var retainedCompletionCount: Int {
    (pending == nil ? 0 : 1) + (followingPending == nil ? 0 : 1)
  }
  public var isQuarantined: Bool { transportFailed || surface.isRetired }

  /// Bind execution to a fresh surface registration of this lane's client,
  /// context, compositor and epoch. The old registration must have no frame, copy or
  /// retained completion left in the lane: the wire's completion identity has
  /// no registration generation, so rebinding earlier could make old and new
  /// surface evidence indistinguishable. The transport endpoint and the
  /// lane-wide serial ordering are unchanged.
  @discardableResult
  public mutating func rebindSurface(grant: MosaicGrant, target: TvGpuSoftwareImage) -> Bool {
    guard !transportFailed, pending == nil, followingPending == nil, !resetFailureIssued
    else { return false }
    guard surface.rebind(grant: grant, target: target) else { return false }
    self.grant = grant
    return true
  }

  /// Context-isolated counter state is visible to a client only when the
  /// caller has already evaluated Tarwin's live `tessera.kmetal.performance`
  /// entitlement query for that client. The boolean is not authority by
  /// itself; it is the driver boundary's recorded result of that query.
  public func performanceCounters(performanceEntitled: Bool) -> TvGpuLaneCounters? {
    performanceEntitled ? counters : nil
  }

  /// Take the oldest lane fault report. The lane's state machine can produce
  /// at most two reports before terminal quarantine: the command fault that
  /// retires the lane and, while publishing that failure, a transport fault.
  /// They therefore occupy two fixed report slots rather than allocating or
  /// dropping the second fault silently.
  public mutating func takeFaultReport() -> TvGpuFaultReport? {
    guard let report = firstFaultReport else { return nil }
    firstFaultReport = secondFaultReport
    secondFaultReport = nil
    return report
  }

  public mutating func recordReset() { counters.recordReset() }
  public mutating func recordPowerTransition() { counters.recordPowerTransition() }

  /// Apply the adapter power-down transition to this lane. Profile 1 has no
  /// save/restore contract for a partially consumed user-mode queue, so the
  /// honest transition is terminal for this lane epoch: an already published
  /// or outstanding command receives exact failure ownership, and recovery
  /// is composition of a fresh lane epoch after power returns. The lane
  /// counter records that this context observed the transition; the adapter
  /// owner records the one physical transition separately rather than once
  /// per lane.
  @discardableResult
  public mutating func powerDown<I: TvGpuCompletionInterruptHook & ~Copyable>(
    recoveryPossible: Bool, interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    if !powerDownRecorded {
      powerDownRecorded = true
      counters.recordPowerTransition()
    }
    return revoke(
      kind: .powerDown, recoveryPossible: recoveryPossible, interrupt: &interrupt)
  }
  public mutating func setMemoryPressure(bytes: UInt64) {
    counters.setMemoryPressure(bytes: bytes)
  }
  public mutating func recordPresentationLatency(nanoseconds: UInt64) {
    counters.recordPresentationLatency(nanoseconds: nanoseconds)
    adapterCounters?.pointee.recordPresentationLatency(nanoseconds: nanoseconds)
  }

  private mutating func recordSubmissionEvent() {
    counters.recordSubmission()
    adapterCounters?.pointee.recordSubmission()
  }

  private mutating func recordCompletionEvent() {
    counters.recordCompletion()
    adapterCounters?.pointee.recordCompletion()
  }

  private mutating func recordFaultEvent() {
    counters.recordFault()
    adapterCounters?.pointee.recordFault()
  }

  private mutating func recordFault(
    scope: TvGpuFaultScope, kind: TvGpuFaultKind, serial: UInt64,
    recoveryPossible: Bool
  ) {
    recordFaultEvent()
    guard let report = TvGpuFaultReport(
      scope: scope, adapter: identity.adapter, context: grant.context,
      queue: identity.queue, serial: serial, kind: kind,
      addressClass: .none, recoveryPossible: recoveryPossible)
    else { return }
    if firstFaultReport == nil {
      firstFaultReport = report
    } else if secondFaultReport == nil {
      secondFaultReport = report
    }
  }

  private mutating func transportFault() {
    guard !transportFailed else { return }
    transportFailed = true
    recordFault(scope: .queue, kind: .transportCorruption, serial: 0, recoveryPossible: false)
    surface.revoke()
  }

  /// Publish a receipt only when no older receipt is waiting. A full ring is
  /// backpressure, not loss: retain the exact value and let the caller retry
  /// through `flushPending` or the normal completion poll. Corrupt positions
  /// or scratch aliasing quarantine the transport rather than being retried
  /// as ordinary fullness. The interrupt edge is raised only after the ring
  /// accepts and release-publishes the completion.
  private mutating func publish<I: TvGpuCompletionInterruptHook & ~Copyable>(
    _ receipt: MosaicReceipt, interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    guard !transportFailed else { return .transportFault }
    guard pending == nil else { return .pending }
    guard receipt.encodeSlot(into: completionScratch) else {
      transportFault()
      return .transportFault
    }
    switch endpoint.complete(UnsafeRawBufferPointer(completionScratch)) {
    case .written:
      recordCompletionEvent()
      interrupt.raise()
      return .published
    case .full:
      pending = receipt
      return .pending
    case .malformed, .violation:
      transportFault()
      return .transportFault
    }
  }

  private mutating func flushPendingImpl<I: TvGpuCompletionInterruptHook & ~Copyable>(
    interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    guard !transportFailed else { return .transportFault }
    guard let receipt = pending else { return .empty }
    guard receipt.encodeSlot(into: completionScratch) else {
      transportFault()
      return .transportFault
    }
    switch endpoint.complete(UnsafeRawBufferPointer(completionScratch)) {
    case .written:
      recordCompletionEvent()
      pending = followingPending
      followingPending = nil
      interrupt.raise()
      return .published
    case .full:
      return .pending
    case .malformed, .violation:
      transportFault()
      return .transportFault
    }
  }

  /// Retry the oldest retained completion. Completion order is FIFO per this
  /// serial lane, so a pending value blocks newer completion publication.
  public mutating func flushPending() -> TvGpuDeviceCompletionPoll {
    var noInterrupt = TvGpuNoCompletionInterruptHook()
    return flushPendingImpl(interrupt: &noInterrupt)
  }

  /// Retry the oldest retained completion and raise the caller-bound
  /// interrupt only if that retry release-publishes it.
  public mutating func flushPending<I: TvGpuCompletionInterruptHook & ~Copyable>(
    interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    flushPendingImpl(interrupt: &interrupt)
  }

  private mutating func pollCommandImpl<I: TvGpuCompletionInterruptHook & ~Copyable>(
    now: UInt64, resolveRead: (UInt64) -> TvGpuSoftwareSourceGrant?, interrupt: inout I
  ) -> TvGpuDeviceCommandPoll {
    guard !transportFailed else { return .transportFault }
    guard !surface.isRetired else { return .rejected }
    switch endpoint.pollCommand(into: commandScratch) {
    case .empty:
      return .empty
    case .malformed, .violation:
      transportFault()
      return .transportFault
    case .copied:
      break
    }
    recordSubmissionEvent()
    let copied = UnsafeRawBufferPointer(commandScratch)
    guard let command = MetalSurfaceCommand(buffer: copied, grant: grant) else {
      recordFault(scope: .queue, kind: .malformedCommand, serial: 0, recoveryPossible: false)
      transportFailed = true
      surface.revoke()
      return .transportFault
    }
    switch surface.submit(buffer: copied, by: grant.client, now: now, resolveRead: resolveRead) {
    case .accepted:
      return .accepted
    case .notSubmitted, .indeterminate:
      // The wire command names an exact frame but cannot be admitted. The
      // safest honest state is terminal failure for this lane; do not leave
      // its timeline indeterminate or silently drop the consumed submission.
      recordFault(
        scope: .command, kind: .admissionFailure, serial: command.serial,
        recoveryPossible: false)
      surface.revoke()
      _ = publish(MosaicReceipt(.failed, command: command), interrupt: &interrupt)
      return .rejected
    }
  }

  /// Consume at most one copied command slot and execute it synchronously in
  /// the software surface. `now` is the trusted monotonic clock in the frame
  /// deadline's domain, not a client field. Unparseable bytes are transport
  /// corruption: no exact epoch/serial exists for a failure receipt, so the
  /// lane is quarantined. A parseable but inadmissible or already expired
  /// command is definitely failed, never retried in place; its exact failure
  /// receipt is published when the completion ring accepts it or retained as
  /// backpressure otherwise.
  public mutating func pollCommand(
    now: UInt64, resolveRead: (UInt64) -> TvGpuSoftwareSourceGrant?
  ) -> TvGpuDeviceCommandPoll {
    var noInterrupt = TvGpuNoCompletionInterruptHook()
    return pollCommandImpl(now: now, resolveRead: resolveRead, interrupt: &noInterrupt)
  }

  /// Command consumption with the lane's bound completion interrupt. The
  /// edge is raised only inside this operation when an exact failure receipt
  /// is actually release-published; an admission failure retained behind a
  /// full completion ring produces no early edge.
  public mutating func pollCommand<I: TvGpuCompletionInterruptHook & ~Copyable>(
    now: UInt64, resolveRead: (UInt64) -> TvGpuSoftwareSourceGrant?, interrupt: inout I
  ) -> TvGpuDeviceCommandPoll {
    pollCommandImpl(now: now, resolveRead: resolveRead, interrupt: &interrupt)
  }

  private mutating func pollRenderedImpl<I: TvGpuCompletionInterruptHook & ~Copyable>(
    interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    guard !transportFailed else { return .transportFault }
    if pending != nil { return flushPendingImpl(interrupt: &interrupt) }
    guard !surface.isRetired, let receipt = surface.poll() else { return .empty }
    return publish(receipt, interrupt: &interrupt)
  }

  /// Publish the software surface's completed-render receipt. If the receipt
  /// ring is full the exact completion remains pending; queueing inside the
  /// device lane does not signal the client and does not make the surface
  /// sampleable through the wire before publication.
  public mutating func pollRendered() -> TvGpuDeviceCompletionPoll {
    var noInterrupt = TvGpuNoCompletionInterruptHook()
    return pollRenderedImpl(interrupt: &noInterrupt)
  }

  /// Publish the completed-render receipt and raise the bound interrupt only
  /// after its position is release-published.
  public mutating func pollRendered<I: TvGpuCompletionInterruptHook & ~Copyable>(
    interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    pollRenderedImpl(interrupt: &interrupt)
  }

  private mutating func publishReleaseImpl<I: TvGpuCompletionInterruptHook & ~Copyable>(
    by compositor: UInt64, epoch: UInt64, serial: UInt64, interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    guard !transportFailed else { return .transportFault }
    guard pending == nil else { return .pending }
    guard !surface.isRetired,
      let receipt = surface.release(by: compositor, epoch: epoch, serial: serial)
    else { return .empty }
    return publish(receipt, interrupt: &interrupt)
  }

  /// Generate and publish the compositor-release receipt after the caller's
  /// copy has completed. Release remains distinct from GPU completion. If an
  /// older completion is backpressured, the surface release is not consumed
  /// early; the compositor must retry after `flushPending` publishes it.
  public mutating func publishRelease(
    by compositor: UInt64, epoch: UInt64, serial: UInt64
  ) -> TvGpuDeviceCompletionPoll {
    var noInterrupt = TvGpuNoCompletionInterruptHook()
    return publishReleaseImpl(
      by: compositor, epoch: epoch, serial: serial, interrupt: &noInterrupt)
  }

  /// Generate the compositor-release receipt and raise the bound interrupt
  /// only after its position is release-published.
  public mutating func publishRelease<I: TvGpuCompletionInterruptHook & ~Copyable>(
    by compositor: UInt64, epoch: UInt64, serial: UInt64, interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    publishReleaseImpl(by: compositor, epoch: epoch, serial: serial, interrupt: &interrupt)
  }

  /// Sampling is local to the trusted compositor path. The caller still must
  /// bracket the copy with `holdForCopy`/`endCopy`; the wire release is made
  /// only by `publishRelease` after that copy completes.
  public func sample(
    by compositor: UInt64, command: MetalSurfaceCommand
  ) -> (grant: MosaicGrant, image: TvGpuSoftwareImage)? {
    surface.sample(by: compositor, command: command)
  }

  public mutating func holdForCopy() { surface.holdForCopy() }
  public mutating func endCopy() { surface.endCopy() }

  private mutating func publishResetFailure<I: TvGpuCompletionInterruptHook & ~Copyable>(
    _ receipt: MosaicReceipt, interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    guard pending != nil else { return publish(receipt, interrupt: &interrupt) }
    // FIFO evidence is stronger than reset urgency: the older rendered
    // completion must be published first, then this exact failure. Retaining
    // the second receipt avoids both reordering and completion loss.
    guard followingPending == nil else { return .pending }
    followingPending = receipt
    return .pending
  }

  /// Terminal revocation keeps the exact outstanding frame visible as drain
  /// evidence, stops all further command and normal completion generation,
  /// and completes that frame's timeline with an exact failure. `.empty`
  /// means no uncompleted frame needed failure evidence (or it was already
  /// issued); `.pending` means the failure or an older completion remains in
  /// fixed backpressure storage and `flushPending` must still be polled.
  /// Retained receipts are never discarded by revocation.
  @discardableResult
  public mutating func revoke() -> TvGpuDeviceCompletionPoll {
    var noInterrupt = TvGpuNoCompletionInterruptHook()
    return revoke(kind: .reset, recoveryPossible: false, interrupt: &noInterrupt)
  }

  /// Revoke with the caller's honest reset, removal or protocol-violation
  /// classification, raising the bound interrupt only when the exact failure
  /// receipt is actually release-published. Repeated revocation is idempotent
  /// and never creates a duplicate timeline completion.
  @discardableResult
  public mutating func revoke<I: TvGpuCompletionInterruptHook & ~Copyable>(
    kind: TvGpuRevocationCause, recoveryPossible: Bool, interrupt: inout I
  ) -> TvGpuDeviceCompletionPoll {
    guard !transportFailed else { return .transportFault }
    surface.revoke()
    var command = surface.outstanding
    if command == nil && !resetFailureIssued {
      // A release-published command already belongs to the device even when
      // reset wins the race before the normal pump copies it out. Take that
      // one private copy now so its exact timeline can be failed instead of
      // leaving the client indeterminate behind ring bytes. This final
      // ownership transfer never executes the command.
      switch endpoint.pollCommand(into: commandScratch) {
      case .empty:
        break
      case .malformed, .violation:
        transportFault()
        return .transportFault
      case .copied:
        recordSubmissionEvent()
        let copied = UnsafeRawBufferPointer(commandScratch)
        guard let parsed = MetalSurfaceCommand(buffer: copied, grant: grant) else {
          recordFault(
            scope: .queue, kind: .malformedCommand, serial: 0,
            recoveryPossible: false)
          transportFailed = true
          return .transportFault
        }
        command = parsed
      }
    }
    guard let command else {
      return pending == nil ? .empty : .pending
    }
    guard !resetFailureIssued else {
      return pending == nil ? .empty : .pending
    }
    resetFailureIssued = true
    recordFault(
      scope: .command, kind: kind.faultKind, serial: command.serial,
      recoveryPossible: recoveryPossible)
    return publishResetFailure(
      MosaicReceipt(.failed, command: command), interrupt: &interrupt)
  }
}
