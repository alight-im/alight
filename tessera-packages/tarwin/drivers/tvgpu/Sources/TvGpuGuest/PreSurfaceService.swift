/// The terminal device-service lane for a valid command that reached a
/// negotiated `tessera.tvgpu` lane before any surface registration existed.
/// Profile 1 has no implicit presentation target: such a command is never
/// held until a later registration and never reinterpreted as post-surface
/// work. The device consumes its oldest copied command, validates only the
/// wire form needed to name its exact frame, publishes or retains one
/// terminal failure receipt, and then consumes no further command.
///
/// This type exists for the narrow pre-surface case. Its endpoint is opened
/// from ring memory whose positions may already be nonzero, so it is not a
/// fresh lane and can never be upgraded into a surface service lane. Ring
/// corruption and malformed command bytes are transport corruption because
/// they do not yield an exact frame identity. Doorbell edges remain hints;
/// ring positions remain the authoritative evidence.
public struct TvGpuPreSurfaceServiceLane<Interrupt: TvGpuCompletionInterruptHook & ~Copyable>: ~Copyable {
  private var doorbell: TvGpuDoorbellPage
  private var endpoint: TvGpuDeviceEndpoint
  private var interrupt: Interrupt
  private let commandScratch: UnsafeMutableRawBufferPointer
  private let completionScratch: UnsafeMutableRawBufferPointer
  private var pending: MosaicReceipt?
  private var failureIssued = false
  private var transportFailed = false
  private var protocolViolation = false

  public init?(
    doorbell: consuming TvGpuDoorbellPage,
    endpoint: consuming TvGpuDeviceEndpoint,
    commandScratch: UnsafeMutableRawBufferPointer,
    completionScratch: UnsafeMutableRawBufferPointer,
    interrupt: consuming Interrupt
  ) {
    guard doorbell.negotiation == endpoint.negotiation,
      commandScratch.count == TvGpuTransportLayout.commandSlotBytes,
      completionScratch.count == TvGpuTransportLayout.receiptSlotBytes,
      commandScratch.baseAddress != nil, completionScratch.baseAddress != nil,
      !TvGpuSoftwareImage.overlaps(
        UnsafeRawBufferPointer(commandScratch), UnsafeRawBufferPointer(completionScratch))
    else { return nil }
    self.doorbell = consume doorbell
    self.endpoint = consume endpoint
    self.commandScratch = commandScratch
    self.completionScratch = completionScratch
    self.interrupt = consume interrupt
  }

  public var negotiation: TvGpuQueueNegotiation { endpoint.negotiation }
  public var doorbellOpen: Bool { doorbell.isOpen }
  public var pendingCompletion: MosaicReceipt? { pending }
  /// The lane is terminal either because transport corruption convicted it
  /// or because one exact pre-surface submission has already been failed.
  /// A retained completion is still flushed after either transition.
  public var isQuarantined: Bool {
    transportFailed || protocolViolation || failureIssued || !doorbell.isOpen
  }

  private mutating func publish(_ receipt: MosaicReceipt) -> TvGpuDeviceCompletionPoll {
    guard !transportFailed else { return .transportFault }
    guard pending == nil else { return .pending }
    guard receipt.encodeSlot(into: completionScratch) else {
      transportFailed = true
      return .transportFault
    }
    switch endpoint.complete(UnsafeRawBufferPointer(completionScratch), interrupt: &interrupt) {
    case .written:
      return .published
    case .full:
      pending = receipt
      return .pending
    case .malformed, .violation:
      transportFailed = true
      return .transportFault
    }
  }

  private mutating func flushPending() -> TvGpuDeviceCompletionPoll {
    guard !transportFailed else { return .transportFault }
    guard let receipt = pending else { return .empty }
    guard receipt.encodeSlot(into: completionScratch) else {
      transportFailed = true
      return .transportFault
    }
    switch endpoint.complete(UnsafeRawBufferPointer(completionScratch), interrupt: &interrupt) {
    case .written:
      pending = nil
      return .published
    case .full:
      return .pending
    case .malformed, .violation:
      transportFailed = true
      return .transportFault
    }
  }

  /// Consume and fail at most one exact pre-surface command. A copied command
  /// is never executed, whatever its opcode; parsing it is only ownership
  /// evidence for the failure receipt.
  private mutating func consumeFailure() -> (TvGpuDeviceCommandPoll, TvGpuDeviceCompletionPoll) {
    guard !transportFailed else { return (.transportFault, .transportFault) }
    guard !failureIssued else { return (.empty, .empty) }
    switch endpoint.pollCommand(into: commandScratch) {
    case .empty:
      return (.empty, .empty)
    case .malformed, .violation:
      transportFailed = true
      return (.transportFault, .transportFault)
    case .copied:
      break
    }
    let copied = UnsafeRawBufferPointer(commandScratch)
    guard let command = TvGpuWireCommand(buffer: copied),
      command.epoch == endpoint.negotiation.slotEpoch,
      let receipt = MosaicReceipt(
        phase: .failed, epoch: command.epoch, serial: command.serial,
        surface: command.surface)
    else {
      transportFailed = true
      return (.transportFault, .transportFault)
    }
    failureIssued = true
    return (.rejected, publish(receipt))
  }

  /// Deliver one access exit for this lane's doorbell page. A load or fetch
  /// faults without state change. A violating store closes the unbacked page
  /// and quarantines the lane as protocol corruption.
  @discardableResult
  public mutating func accessDoorbell(
    _ kind: TvGpuDoorbellAccess, offset: UInt64, bytes: Int
  ) -> TvGpuDoorbellOutcome {
    let outcome = doorbell.access(kind, offset: offset, bytes: bytes)
    if outcome == .violation {
      protocolViolation = true
      // As in reset, the violating access ends the lane but does not erase
      // ownership of a command already release-published to the command ring.
      // Consume and fail that first command if it is still present; an
      // already retained failure remains flushable because the violation was
      // of the doorbell page, not of the completion ring's positions.
      if !failureIssued, !transportFailed {
        _ = consumeFailure()
      } else {
        _ = flushPending()
      }
    }
    return outcome
  }

  /// Run one serialized pass. Older retained failure completion evidence is
  /// flushed before any command is considered; because the failure path does
  /// no rendering, one pass can consume a valid pre-surface command and then
  /// publish its exact failure immediately. It never consumes a second
  /// command behind the first.
  @discardableResult
  public mutating func service() -> TvGpuDeviceServicePoll {
    let edge = doorbell.isOpen ? doorbell.takeEdge() : false
    var command = TvGpuDeviceCommandPoll.empty
    var completion = flushPending()
    if completion == .empty, !transportFailed, !protocolViolation, !failureIssued {
      (command, completion) = consumeFailure()
    }
    return TvGpuDeviceServicePoll(
      consumedEdge: edge, command: command, completion: completion)
  }

  /// Stop notification first, then take terminal ownership of one ringed but
  /// not yet consumed command if it exists. This is reset/removal ownership,
  /// never execution. A repeated reset is idempotent; an already retained
  /// failure remains ordered behind completion-ring backpressure.
  @discardableResult
  public mutating func revoke() -> TvGpuDeviceCompletionPoll {
    _ = doorbell.stop()
    if !failureIssued, !transportFailed {
      let (command, completion) = consumeFailure()
      if command != .empty { return completion }
    }
    return flushPending()
  }

  /// Apply adapter power loss. As with reset, notification stops first; a
  /// ringed command is failed exactly once if its identity can still be
  /// copied, and retained completion evidence is never discarded. Recovery
  /// is composition of a fresh lane epoch, never reuse of this value.
  @discardableResult
  public mutating func powerDown() -> TvGpuDeviceCompletionPoll {
    revoke()
  }

  /// Access the interrupt object for platform state owned inside it. The
  /// hook is raised only after release publication of a completion.
  public mutating func withInterrupt<R>(_ body: (inout Interrupt) -> R) -> R {
    body(&interrupt)
  }
}
