/// What one serialized device-service pass did for a lane. `command` and
/// `completion` are the outcomes of the explicit ring operations the pass
/// made; `.empty` includes the cases where no operation was needed or the
/// serial lane state did not permit one yet. A command admission failure can
/// itself publish or retain the exact failure receipt inside the lane; that
/// terminal ownership transition is visible through `pendingCompletion`,
/// the guest's completion ring and the interrupt evidence, and is not
/// restated as a second command outcome.
public struct TvGpuDeviceServicePoll: Equatable {
  /// At least one doorbell edge had arrived since the previous service pass.
  /// Edges are only notification: ring positions, not this bit, decide how
  /// much work the device consumes.
  public let consumedEdge: Bool
  public let command: TvGpuDeviceCommandPoll
  public let completion: TvGpuDeviceCompletionPoll

  public init(
    consumedEdge: Bool, command: TvGpuDeviceCommandPoll,
    completion: TvGpuDeviceCompletionPoll
  ) {
    self.consumedEdge = consumedEdge
    self.command = command
    self.completion = completion
  }
}

/// The device-model composition of one negotiated user-mode presentation
/// lane: its trapped doorbell page, software execution lane and completion
/// interrupt edge. The pieces share one client, context, device, slot epoch
/// and ring geometry by construction.
///
/// The hosting machine delivers every access to the doorbell page to
/// `accessDoorbell`; the page is never backed by memory. A valid edge only
/// tells the serialized device service to look. `service` is therefore safe
/// to call after the edge, after a completion-ring position changes, or from
/// the device loop without an edge: the authoritative evidence remains the
/// ring positions. A doorbell store outside the granted bytes closes the page
/// and quarantines the lane as protocol corruption. Stopping or resetting the
/// lane stops the doorbell first and then gives any uncompleted accepted
/// frame exact failure ownership.
public struct TvGpuDeviceServiceLane<Interrupt: TvGpuCompletionInterruptHook & ~Copyable>: ~Copyable {
  private var doorbell: TvGpuDoorbellPage
  private var lane: TvGpuSoftwareDeviceLane
  private var interrupt: Interrupt

  public init?(
    doorbell: consuming TvGpuDoorbellPage,
    lane: consuming TvGpuSoftwareDeviceLane,
    interrupt: consuming Interrupt
  ) {
    guard doorbell.negotiation == lane.negotiation else { return nil }
    self.doorbell = consume doorbell
    self.lane = consume lane
    self.interrupt = consume interrupt
  }

  public var negotiation: TvGpuQueueNegotiation { doorbell.negotiation }
  public var doorbellOpen: Bool { doorbell.isOpen }
  public var outstanding: MetalSurfaceCommand? { lane.outstanding }
  public var pendingCompletion: MosaicReceipt? { lane.pendingCompletion }
  public var retainedCompletionCount: Int { lane.retainedCompletionCount }
  public var isQuarantined: Bool { lane.isQuarantined || !doorbell.isOpen }

  /// Deliver one access exit for the doorbell page. Loads and fetches fault
  /// without device state changing. An invalid store is both a faulting
  /// access and transport corruption: close the page, retire the lane and
  /// make the exact outstanding frame terminal rather than letting later
  /// shared-memory bytes stand as evidence.
  @discardableResult
  public mutating func accessDoorbell(
    _ kind: TvGpuDoorbellAccess, offset: UInt64, bytes: Int
  ) -> TvGpuDoorbellOutcome {
    let outcome = doorbell.access(kind, offset: offset, bytes: bytes)
    if outcome == .violation {
      _ = lane.revoke(
        kind: .protocolViolation, recoveryPossible: false, interrupt: &interrupt)
    }
    return outcome
  }

  /// Run one serialized device-service pass. Older retained completions have
  /// priority over newer completion evidence. When no frame is executing the
  /// pass consumes at most one command; because the portable software backend
  /// finishes execution synchronously, the same pass may then publish its
  /// rendered receipt. It never consumes a second command behind the first:
  /// profile 1 has one outstanding frame per surface.
  @discardableResult
  public mutating func service(
    now: UInt64, resolveRead: (UInt64) -> TvGpuSoftwareSourceGrant?
  ) -> TvGpuDeviceServicePoll {
    let edge = doorbell.isOpen ? doorbell.takeEdge() : false
    var command = TvGpuDeviceCommandPoll.empty
    var completion = lane.flushPending(interrupt: &interrupt)
    if completion == .empty, lane.outstanding == nil, !lane.isQuarantined {
      command = lane.pollCommand(now: now, resolveRead: resolveRead, interrupt: &interrupt)
    }
    if completion == .empty, command == .empty || command == .accepted {
      completion = lane.pollRendered(interrupt: &interrupt)
    }
    return TvGpuDeviceServicePoll(
      consumedEdge: edge, command: command, completion: completion)
  }

  /// Stop notification first, then perform terminal lane revocation. The
  /// interrupt is raised only if the exact failure receipt was actually
  /// release-published inside this call; a retained receipt remains visible
  /// through `pendingCompletion` and `service`'s ordered backpressure flush.
  @discardableResult
  public mutating func revoke(
    kind: TvGpuRevocationCause, recoveryPossible: Bool
  ) -> TvGpuDeviceCompletionPoll {
    _ = doorbell.stop()
    return lane.revoke(
      kind: kind, recoveryPossible: recoveryPossible, interrupt: &interrupt)
  }

  /// Apply adapter power loss to this lane. The doorbell stops first so no
  /// further client notification can be taken as work evidence; then the
  /// lane performs terminal exact-failure ownership. Power-on recovery is
  /// outside this value and must compose a fresh lane epoch.
  @discardableResult
  public mutating func powerDown(
    recoveryPossible: Bool
  ) -> TvGpuDeviceCompletionPoll {
    _ = doorbell.stop()
    return lane.powerDown(recoveryPossible: recoveryPossible, interrupt: &interrupt)
  }

  /// Bind execution to a fresh live surface registration of this same lane.
  /// The doorbell, endpoint, interrupt and serial ordering are preserved;
  /// the inner lane refuses while any old-registration frame, copy or
  /// completion is still retained.
  @discardableResult
  public mutating func rebindSurface(grant: MosaicGrant, target: TvGpuSoftwareImage) -> Bool {
    lane.rebindSurface(grant: grant, target: target)
  }

  /// Sample the completed frame for the trusted compositor path.
  public func sample(
    by compositor: UInt64, command: MetalSurfaceCommand
  ) -> (grant: MosaicGrant, image: TvGpuSoftwareImage)? {
    lane.sample(by: compositor, command: command)
  }

  public mutating func holdForCopy() { lane.holdForCopy() }
  public mutating func endCopy() { lane.endCopy() }

  /// Publish the compositor's completed release through this lane's bound
  /// interrupt, never through the edgeless convenience path.
  @discardableResult
  public mutating func publishRelease(
    by compositor: UInt64, epoch: UInt64, serial: UInt64
  ) -> TvGpuDeviceCompletionPoll {
    lane.publishRelease(
      by: compositor, epoch: epoch, serial: serial, interrupt: &interrupt)
  }

  /// Access the software lane for the compositor and diagnostics paths
  /// (counters and fault reports). The caller remains on the same serialized
  /// device-service path and must not use the lane's edgeless completion
  /// conveniences to bypass this composition's bound interrupt.
  public mutating func withLane<R>(_ body: (inout TvGpuSoftwareDeviceLane) -> R) -> R {
    body(&lane)
  }

  /// Access the interrupt object for platform state owned inside it. The
  /// hook itself is only raised after release publication of a completion.
  public mutating func withInterrupt<R>(_ body: (inout Interrupt) -> R) -> R {
    body(&interrupt)
  }
}
