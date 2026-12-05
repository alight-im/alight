#if canImport(Metal)
  import Darwin
  import Metal
  import TvGpuGuest

  /// One ring-attached hosted Metal device lane for the MosaicDisplay
  /// presentation profile: the same transport, ownership, backpressure,
  /// quarantine and exact-failure contract as `TvGpuSoftwareDeviceLane`, with
  /// command execution on a real Metal device through `MetalSurfaceDevice`
  /// instead of the portable software surface. Ring storage belongs to the
  /// transport binding, textures to the device registry, and the two scratch
  /// slots to the driver; the lane owns no memory. The ring endpoint's fixed
  /// scratch is the only command copy, and completion records are copied into
  /// fixed receipt scratch before release publication. Doorbell and interrupt
  /// edges remain outside this type.
  ///
  /// Unlike the software lane there is no single consumption-time `now`:
  /// Metal admission revalidates the lane's trusted execution clock before
  /// command-buffer creation, before encoder creation and immediately before
  /// commit, which is strictly stronger evidence than one consumption-time
  /// sample. A command consumed at or after its deadline is definitely failed
  /// by the same admission-refusal path rather than partially encoded.
  ///
  /// Surface rebinding follows `TvGpuSoftwareDeviceLane`: a replacement
  /// registration is admitted only after this lane's frame, copy and
  /// retained-completion state has drained, while the rings, endpoint and
  /// lane-wide serial ordering survive.
  public struct MosaicMetalDeviceLane: ~Copyable {
    private let device: MetalSurfaceDevice
    private var endpoint: TvGpuDeviceEndpoint
    private var grant: MosaicGrant
    private let commandScratch: UnsafeMutableRawBufferPointer
    private let completionScratch: UnsafeMutableRawBufferPointer
    private let executionClock: () -> UInt64
    private var pending: MosaicReceipt?
    /// At reset a rendered receipt can already be backpressured while the
    /// same outstanding frame still needs an exact failure. One serial lane
    /// never produces more than those two terminal completions, so the second
    /// fixed slot preserves FIFO ordering without allocation or unbounded
    /// history.
    private var followingPending: MosaicReceipt?
    private var inFlight: MetalSurfaceCommand?
    private var resetFailureIssued = false
    private var powerDownRecorded = false
    private var transportFailed = false
    private let identity: TvGpuLaneIdentity
    private var counters = TvGpuLaneCounters()
    private let adapterCounters: UnsafeMutablePointer<TvGpuAdapterCounters>?
    private var firstFaultReport: TvGpuFaultReport?
    private var secondFaultReport: TvGpuFaultReport?

    public init?(
      device: MetalSurfaceDevice,
      endpoint: consuming TvGpuDeviceEndpoint,
      identity: TvGpuLaneIdentity,
      commandScratch: UnsafeMutableRawBufferPointer,
      completionScratch: UnsafeMutableRawBufferPointer,
      executionClock: @escaping () -> UInt64 = mach_absolute_time,
      adapterCounters: UnsafeMutablePointer<TvGpuAdapterCounters>? = nil
    ) {
      guard commandScratch.count == TvGpuTransportLayout.commandSlotBytes,
        completionScratch.count == TvGpuTransportLayout.receiptSlotBytes,
        commandScratch.baseAddress != nil, completionScratch.baseAddress != nil,
        endpoint.negotiation.binds(grant: device.grant),
        adapterCounters == nil || adapterCounters?.pointee.adapter == identity.adapter
      else { return nil }
      grant = device.grant
      self.device = device
      self.endpoint = endpoint
      self.identity = identity
      self.commandScratch = commandScratch
      self.completionScratch = completionScratch
      self.executionClock = executionClock
      self.adapterCounters = adapterCounters
    }

    /// Exact command whose backing, source and scanout references must drain
    /// after failure or revocation. Normal compositor release clears it; a
    /// terminal lane never reuses or hides it.
    public var outstanding: MetalSurfaceCommand? { inFlight }
    public var pendingCompletion: MosaicReceipt? { pending }
    public var negotiation: TvGpuQueueNegotiation { endpoint.negotiation }
    /// Number of exact receipts retained behind valid completion-ring
    /// backpressure, in publication order. Two is the reset case described at
    /// `followingPending`; the count never grows with transport history.
    public var retainedCompletionCount: Int {
      (pending == nil ? 0 : 1) + (followingPending == nil ? 0 : 1)
    }
    public var isQuarantined: Bool { transportFailed || device.isRetired }

    /// Bind execution to a fresh surface registration of this same lane.
    /// The rings, endpoint, interrupt ordering and lane-wide monotonic serial
    /// state survive. Rebind is refused while any old-registration frame,
    /// compositor copy or retained completion remains, because the wire
    /// receipt has no registration generation.
    @discardableResult
    public mutating func rebindSurface(
      grant: MosaicGrant, target: any MTLTexture,
      memoryImage: MosaicMetalMemoryImage? = nil
    ) -> Bool {
      guard !transportFailed, pending == nil, followingPending == nil, !resetFailureIssued,
        inFlight == nil
      else { return false }
      guard device.rebind(
        grant: grant, target: target, memoryImage: memoryImage)
      else { return false }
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

    /// Take the oldest lane fault report. At most two reports exist before
    /// terminal quarantine: the command fault that retires the lane and,
    /// while publishing that failure, a transport fault.
    public mutating func takeFaultReport() -> TvGpuFaultReport? {
      guard let report = firstFaultReport else { return nil }
      firstFaultReport = secondFaultReport
      secondFaultReport = nil
      return report
    }

    public mutating func recordReset() { counters.recordReset() }
    public mutating func recordPowerTransition() { counters.recordPowerTransition() }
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
      device.revoke()
    }

    /// Publish a receipt only when no older receipt is waiting. A full ring
    /// is backpressure, not loss: retain the exact value and let the caller
    /// retry through `flushPending` or the normal completion poll. The
    /// interrupt edge is raised only after the ring accepts and
    /// release-publishes the completion.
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

    /// Retry the oldest retained completion. Completion order is FIFO per
    /// this serial lane, so a pending value blocks newer completion
    /// publication.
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
      resolveRead: (UInt64) -> MosaicMetalSourceGrant?, interrupt: inout I
    ) -> TvGpuDeviceCommandPoll {
      guard !transportFailed else { return .transportFault }
      guard !device.isRetired else { return .rejected }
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
        device.revoke()
        return .transportFault
      }
      switch device.submit(
        buffer: copied, by: grant.client, executionClock: executionClock, resolveRead: resolveRead)
      {
      case .accepted:
        inFlight = command
        return .accepted
      case .notSubmitted, .indeterminate:
        // The wire command names an exact frame but cannot be admitted. The
        // safest honest state is terminal failure for this lane; do not
        // leave its timeline indeterminate or silently drop the consumed
        // submission.
        recordFault(
          scope: .command, kind: .admissionFailure, serial: command.serial,
          recoveryPossible: false)
        device.revoke()
        _ = publish(MosaicReceipt(.failed, command: command), interrupt: &interrupt)
        return .rejected
      }
    }

    /// Consume at most one copied command slot and submit it to the Metal
    /// device. Unparseable bytes are transport corruption: no exact
    /// epoch/serial exists for a failure receipt, so the lane is quarantined.
    /// A parseable but inadmissible or already expired command is definitely
    /// failed, never retried in place; its exact failure receipt is published
    /// when the completion ring accepts it or retained as backpressure
    /// otherwise.
    public mutating func pollCommand(
      resolveRead: (UInt64) -> MosaicMetalSourceGrant?
    ) -> TvGpuDeviceCommandPoll {
      var noInterrupt = TvGpuNoCompletionInterruptHook()
      return pollCommandImpl(resolveRead: resolveRead, interrupt: &noInterrupt)
    }

    /// Command consumption with the lane's bound completion interrupt. The
    /// edge is raised only inside this operation when an exact failure
    /// receipt is actually release-published; an admission failure retained
    /// behind a full completion ring produces no early edge.
    public mutating func pollCommand<I: TvGpuCompletionInterruptHook & ~Copyable>(
      resolveRead: (UInt64) -> MosaicMetalSourceGrant?, interrupt: inout I
    ) -> TvGpuDeviceCommandPoll {
      pollCommandImpl(resolveRead: resolveRead, interrupt: &interrupt)
    }

    private mutating func pollRenderedImpl<I: TvGpuCompletionInterruptHook & ~Copyable>(
      interrupt: inout I
    ) -> TvGpuDeviceCompletionPoll {
      guard !transportFailed else { return .transportFault }
      if pending != nil { return flushPendingImpl(interrupt: &interrupt) }
      guard let receipt = device.poll() else { return .empty }
      switch receipt.phase {
      case .rendered:
        break
      case .failed:
        // GPU execution failure retires the device. The exact frame's
        // timeline ends here rather than remaining indeterminate.
        if let command = inFlight, command.serial == receipt.serial {
          inFlight = nil
        }
        recordFault(
          scope: .command, kind: .executionFailure, serial: receipt.serial,
          recoveryPossible: false)
      case .released:
        // The device never generates release; compositor publication alone
        // owns that phase. Ignore impossible evidence rather than completing
        // a frame the compositor still samples.
        return .empty
      }
      return publish(receipt, interrupt: &interrupt)
    }

    /// Publish the Metal device's completed-render receipt. If the receipt
    /// ring is full the exact completion remains pending; queueing inside the
    /// device lane does not signal the client and does not make the surface
    /// sampleable through the wire before publication.
    public mutating func pollRendered() -> TvGpuDeviceCompletionPoll {
      var noInterrupt = TvGpuNoCompletionInterruptHook()
      return pollRenderedImpl(interrupt: &noInterrupt)
    }

    /// Publish the completed-render receipt and raise the bound interrupt
    /// only after its position is release-published.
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
      guard let receipt = device.release(by: compositor, epoch: epoch, serial: serial)
      else { return .empty }
      if let command = inFlight, command.serial == serial { inFlight = nil }
      return publish(receipt, interrupt: &interrupt)
    }

    /// Generate and publish the compositor-release receipt after the
    /// caller's copy has completed. Release remains distinct from GPU
    /// completion. If an older completion is backpressured, the device
    /// release is not consumed early; the compositor must retry after
    /// `flushPending` publishes it.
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

    /// Sampling is local to the trusted compositor path. The caller still
    /// must bracket the copy with `holdForCopy`/`endCopy`; the wire release
    /// is made only by `publishRelease` after that copy completes.
    public func sample(
      by compositor: UInt64, command: MetalSurfaceCommand
    ) -> (grant: MosaicGrant, texture: any MTLTexture)? {
      device.sample(by: compositor, command: command)
    }

    public func holdForCopy() { device.holdForCopy() }
    public func endCopy() { device.endCopy() }

    private mutating func publishResetFailure<I: TvGpuCompletionInterruptHook & ~Copyable>(
      _ receipt: MosaicReceipt, interrupt: inout I
    ) -> TvGpuDeviceCompletionPoll {
      guard pending != nil else { return publish(receipt, interrupt: &interrupt) }
      // FIFO evidence is stronger than reset urgency: the older rendered
      // completion must be published first, then this exact failure.
      guard followingPending == nil else { return .pending }
      followingPending = receipt
      return .pending
    }

    /// Terminal revocation keeps the exact outstanding frame visible as
    /// drain evidence, stops all further command and normal completion
    /// generation, and completes that frame's timeline with an exact
    /// failure. `.empty` means no uncompleted frame needed failure evidence
    /// (or it was already issued); `.pending` means the failure or an older
    /// completion remains in fixed backpressure storage and `flushPending`
    /// must still be polled. Retained receipts are never discarded by
    /// revocation.
    @discardableResult
    public mutating func revoke() -> TvGpuDeviceCompletionPoll {
      var noInterrupt = TvGpuNoCompletionInterruptHook()
      return revoke(kind: .reset, recoveryPossible: false, interrupt: &noInterrupt)
    }

    /// Revoke with the caller's honest reset, removal or protocol-violation
    /// classification, raising the bound interrupt only when the exact
    /// failure receipt is actually release-published. Repeated revocation is
    /// idempotent and never creates a duplicate timeline completion.
    @discardableResult
    public mutating func revoke<I: TvGpuCompletionInterruptHook & ~Copyable>(
      kind: TvGpuRevocationCause, recoveryPossible: Bool, interrupt: inout I
    ) -> TvGpuDeviceCompletionPoll {
      guard !transportFailed else { return .transportFault }
      device.revoke()
      var command = inFlight
      if command == nil && !resetFailureIssued {
        // A release-published command already belongs to the device even
        // when reset wins the race before the normal pump copies it out.
        // Take that one private copy now so its exact timeline can be failed
        // instead of leaving the client indeterminate behind ring bytes.
        // This final ownership transfer never executes the command.
        switch endpoint.pollCommand(into: commandScratch) {
        case .empty:
          break
        case .malformed, .violation:
          transportFault()
          return .transportFault
        case .copied:
          recordSubmissionEvent()
          let copied = Array(UnsafeRawBufferPointer(commandScratch))
          guard let parsed = MetalSurfaceCommand(bytes: copied, grant: grant) else {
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

    /// Apply the adapter power-down transition to this lane. Profile 1 has
    /// no save/restore contract for a partially consumed user-mode queue, so
    /// the honest transition is terminal for this lane epoch: an already
    /// published or outstanding command receives exact failure ownership, and
    /// recovery is composition of a fresh lane epoch after power returns.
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
  }
#endif
