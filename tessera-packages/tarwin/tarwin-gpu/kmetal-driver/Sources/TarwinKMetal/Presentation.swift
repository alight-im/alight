/// What a presentation shows on its drawable.
public enum KMetalPresentSource: Equatable {
  /// Fill with one little-endian BGRA8 color.
  case clear(UInt32)
  /// Copy a texture of the same context and size.
  case texture(KMetalTexture)
}

/// What a family backend is asked to put on the drawable.
public enum KMetalBackendSource: Equatable {
  case clear(UInt32)
  case binding(UInt64)
}

public enum KMetalBackendSubmission: Equatable {
  /// The command was published under this nonzero queue-local serial.
  case accepted(serial: UInt64)
  /// Definitely not submitted; the queue is intact.
  case full
  /// The queue cannot be used again.
  case fault
}

public enum KMetalBackendEvent: Equatable {
  case none
  /// The GPU finished exactly this work. Serials are the nonzero values
  /// acceptance returned; zero is corrupt transport, never completion
  /// evidence for the lane owner's never-submitted marker.
  case rendered(serial: UInt64)
  /// The compositor finished with exactly this frame, with the same nonzero
  /// serial rule as GPU completion.
  case released(serial: UInt64)
  /// Exactly this nonzero submitted serial failed.
  case failed(serial: UInt64)
  /// The completion path is corrupt; nothing more will arrive.
  case fault
}

/// Link protection of the connector a presentation backend puts frames on
/// (Tarwin.md section 22.10 rule 5). Levels are family-neutral and ordered:
/// a greater level is a stronger completed negotiation. Level zero is not a
/// protected state.
public enum KMetalOutputProtection: Equatable {
  case disconnected
  case unprotected
  case authenticating
  case protected(level: UInt32)

  /// Strength usable by content now. Authentication in progress protects
  /// nothing, and a zero level is malformed rather than weakest protection.
  public var strength: UInt32 {
    if case .protected(let level) = self { return level }
    return 0
  }

  public var wellFormed: Bool {
    if case .protected(let level) = self { return level != 0 }
    return true
  }

  /// Whether the link currently completes the protected path content that
  /// requires `requiredLevel` may use.
  public func admits(requiredLevel: UInt32) -> Bool {
    requiredLevel != 0 && wellFormed && strength >= requiredLevel
  }
}

/// The exact texture profile one family's presentation command can copy.
/// Every nil fact is unconstrained by the family; a non-nil fact must equal
/// the texture's admitted metadata. Compression is optional for the same
/// reason: some profiles require exactly uncompressed (`0`) while others name
/// one family compression token. The backend's width and height remain
/// mandatory even when these optional fields are nil.
public struct KMetalTextureRequirement: Equatable {
  public let width: UInt32?
  public let height: UInt32?
  public let depth: UInt32?
  public let layers: UInt32?
  public let mipLevels: UInt32?
  public let sampleCount: UInt32?
  public let format: UInt32?
  public let layout: UInt32?
  public let compression: UInt32?

  public init(
    width: UInt32? = nil, height: UInt32? = nil, depth: UInt32? = nil,
    layers: UInt32? = nil, mipLevels: UInt32? = nil, sampleCount: UInt32? = nil,
    format: UInt32? = nil, layout: UInt32? = nil, compression: UInt32? = nil
  ) {
    self.width = width
    self.height = height
    self.depth = depth
    self.layers = layers
    self.mipLevels = mipLevels
    self.sampleCount = sampleCount
    self.format = format
    self.layout = layout
    self.compression = compression
  }

  public func admits(_ texture: KMetalTextureDescription) -> Bool {
    (width == nil || width == texture.width)
      && (height == nil || height == texture.height)
      && (depth == nil || depth == texture.depth)
      && (layers == nil || layers == texture.layers)
      && (mipLevels == nil || mipLevels == texture.mipLevels)
      && (sampleCount == nil || sampleCount == texture.sampleCount)
      && (format == nil || format == texture.format)
      && (layout == nil || layout == texture.layout)
      && (compression == nil || compression == texture.compression)
  }
}

/// The family backend beneath one presentation queue (Tarwin.md section 22).
/// It encodes for one device family's contract and moves bytes; every rule
/// of the API is enforced above it and every device-visible rule again by
/// the driver beneath it.
public protocol KMetalPresentationBackend: ~Copyable {
  var width: UInt32 { get }
  var height: UInt32 { get }
  /// The exact source texture profile the family's copy command accepts, or
  /// nil when the family constrains only the drawable dimensions here. A
  /// family with a fixed profile must state it so a wrong format, layout,
  /// compression or sample count never reaches encoding.
  var sourceRequirement: KMetalTextureRequirement? { get }
  /// The connector's current negotiated protection, serialized with
  /// `submit` and `poll`. A backend whose output cannot protect content is
  /// `.unprotected` (the default), never a silently assumed protected path.
  /// The backend rechecks this state in the serialized operation that makes
  /// the image reach the link; if protection has weakened for a frame already
  /// submitted, that frame is reported `.failed(serial:)`, never presented.
  var outputProtection: KMetalOutputProtection { get }
  mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64, source: KMetalBackendSource
  ) -> KMetalBackendSubmission
  mutating func poll() -> KMetalBackendEvent
  /// Stop using the queue. Outstanding resources stay owned until drained.
  mutating func revoke()
  /// The queue's shared event reached `value`: exactly the work that was
  /// given that point completed or failed (Tarwin.md section 22). A backend
  /// whose event is exported signals its fence here; the default does
  /// nothing. Called once for each value, in rising order.
  mutating func eventAdvanced(to value: UInt64)
}

extension KMetalPresentationBackend where Self: ~Copyable {
  public var sourceRequirement: KMetalTextureRequirement? { nil }
  public var outputProtection: KMetalOutputProtection { .unprotected }
  public mutating func eventAdvanced(to value: UInt64) {}
}

/// One submitted frame.
public struct KMetalFrame: Equatable {
  public let serial: UInt64
  /// The point of the queue's shared event that this frame's GPU completion
  /// reaches.
  public let signalValue: UInt64
  /// The work-interval deadline the frame was submitted with.
  public let deadline: UInt64
}

public enum KMetalPresentRefusal: Equatable {
  /// The context's epoch ended.
  case contextLost
  /// The context is not the one this queue or source belongs to.
  case wrongContext
  case missingOperationClass
  /// The previous frame has not been released by the compositor.
  case drawableBusy
  /// The deadline is not in the future.
  case deadlinePassed
  case invalidSource
  /// The source is protected content, but the context or connector does not
  /// complete the protected path its content requires.
  case outputProtection
  /// The command ring is full; nothing was submitted.
  case queueFull
  /// The queue failed and must be recreated.
  case queueLost
}

public enum KMetalPresentResult: Equatable {
  case submitted(KMetalFrame)
  case refused(KMetalPresentRefusal)
}

public enum KMetalPresentationEvent: Equatable {
  case none
  /// The GPU finished the frame and the compositor now owns it. `late` is
  /// true when that happened after the frame's deadline: a performance miss,
  /// never a reason to drop or reorder.
  case gpuCompleted(KMetalFrame, late: Bool)
  /// The compositor released the frame; the drawable can be presented again.
  case released(KMetalFrame)
  /// The frame failed explicitly. Its timeline point is failed and the queue
  /// is lost; its memory stays owned until `retire`.
  case failed(KMetalFrame)
  /// A frame held behind timeline operations never reached the device
  /// because output protection weakened before publication. Its timeline
  /// point is failed, its source is client memory again, and the queue
  /// remains usable: the downgrade concerns this protected frame, not the
  /// queue's transport.
  case protectionFailed(KMetalFrame)
  /// The queue failed with no frame whose GPU completion was outstanding.
  case queueLost
  /// A frame held behind timeline operations did not reach the device
  /// before its presentation deadline. It failed explicitly without
  /// execution, its timeline point advanced as failed, its source is client
  /// memory again and the queue itself remains usable.
  case deadlineMissed(KMetalFrame)
  /// A frame held behind timeline waits was published to the device; its
  /// serial is what completion evidence now matches.
  case deferredPublication(KMetalFrame)
}

/// One point of one timeline a queue waits on or signals (Tarwin.md
/// section 22.9 rule 1). The timeline identity is driver-local: the driver
/// resolves it against the authenticated context's own objects before the
/// operation is recorded, never trusting a client-supplied number by itself
/// (section 22.5 rule 3).
public struct KMetalTimelinePoint: Equatable {
  public let timeline: UInt64
  public let value: UInt64

  public init(timeline: UInt64, value: UInt64) {
    self.timeline = timeline
    self.value = value
  }
}

/// One ordered timeline operation of a serial queue: pass only once the
/// timeline reaches the point, or advance the timeline when every operation
/// and frame submitted before it has completed.
public enum KMetalTimelineOperation: Equatable {
  case wait(KMetalTimelinePoint)
  case signal(KMetalTimelinePoint)
}

public enum KMetalTimelineRefusal: Equatable {
  /// The context's epoch ended.
  case contextLost
  /// The context is not the one this queue belongs to.
  case wrongContext
  /// The queue failed and must be recreated.
  case queueLost
  /// Every timeline operation slot of the queue is in use; nothing was
  /// recorded.
  case capacityFull
  /// The timeline object could not be pinned for the operation; nothing was
  /// recorded.
  case unavailableTimeline
}

/// A serial presentation queue for one drawable (Tarwin.md sections 22.8 and 22.9). One frame is in flight at a time: it is the client's until
/// submitted, the GPU's until it completes, the compositor's until it is
/// released, and only then the client's again.
///
/// API-visible state is validated before anything is encoded (section 5);
/// the backend's driver validates the command again.
public struct KMetalPresentationQueue<Backend: KMetalPresentationBackend & ~Copyable>: ~Copyable {
  /// The most timeline operations one queue holds at a time. The queue is
  /// serial, so its ordering storage is fixed and bounded exactly like its
  /// ring geometry (Tarwin.md section 22.8 rule 3).
  public static var timelineOperationLimit: Int { 16 }

  private enum Flight: Equatable { case idle, waiting, onGpu, withCompositor, failed }

  public let process: UInt64
  public let context: UInt64
  public let epoch: UInt64
  private let lowLatency: Bool
  private var backend: Backend
  private var flight = Flight.idle
  private var frame: KMetalFrame?
  private var source: KMetalTexture?
  private var lost = false
  /// Timeline operations in submission order; entries past `operationCount`
  /// are nil. Operations ordered before the frame in flight are the leading
  /// `preFrameOperations` ones; the rest are ordered after it.
  private var timelineOperations = InlineArray<16, KMetalTimelineOperation?>(repeating: nil)
  private var operationCount = 0
  private var preFrameOperations = 0
  /// The validated publication of a frame held behind timeline waits.
  private var pendingSource: KMetalBackendSource?
  /// The protection level a waiting protected source needs when publication
  /// is reached; nil for an unprotected source.
  private var pendingProtectionLevel: UInt32?
  /// The timeline of this queue's GPU completions.
  public private(set) var event: KMetalSharedEvent

  /// Create a queue in a live context that holds the render class. A
  /// low-latency queue also needs the low-latency presentation class.
  public init?(
    context: borrowing KMetalContext, backend: consuming Backend, lowLatency: Bool = false,
    event: KMetalSharedEvent = KMetalSharedEvent()
  ) {
    let operations =
      KMetalOperation.render | (lowLatency ? KMetalOperation.lowLatencyPresent : 0)
    guard context.acceptsWork, context.permits(operations), backend.width != 0,
      backend.height != 0
    else { return nil }
    process = context.process
    self.context = context.id
    epoch = context.epoch
    self.lowLatency = lowLatency
    self.backend = backend
    self.event = event
  }

  public var width: UInt32 { backend.width }
  public var height: UInt32 { backend.height }
  public var isLost: Bool { lost }
  /// The frame in flight, or the failed frame whose resources await `retire`.
  public var outstanding: KMetalFrame? { frame }
  /// True when the client owns the drawable.
  public var drawableAvailable: Bool { !lost && flight == .idle }

  /// Submit one frame with the deadline of the caller's presentation work
  /// interval. `now` is the monotonic clock of the same domain.
  /// `minimumProtectionLevel` is the content's required connector level for
  /// a protected texture; zero asks for the weakest completed protected
  /// negotiation. It must be zero for an unprotected source. If submission
  /// loss drops object-backed timeline operations, their pins end through
  /// `endTimelineUse` exactly once before the loss becomes visible.
  public mutating func present(
    _ presentSource: KMetalPresentSource, deadline: UInt64, now: UInt64,
    context: borrowing KMetalContext, textures: inout KMetalTextureTable,
    minimumProtectionLevel: UInt32 = 0,
    endTimelineUse: (UInt64) -> Void = { _ in }
  ) -> KMetalPresentResult {
    guard context.process == process, context.id == self.context, context.epoch == epoch
    else { return .refused(.wrongContext) }
    guard context.acceptsWork else { return .refused(.contextLost) }
    guard !lost else { return .refused(.queueLost) }
    let operations =
      KMetalOperation.render | (lowLatency ? KMetalOperation.lowLatencyPresent : 0)
    guard context.permits(operations) else { return .refused(.missingOperationClass) }
    guard flight == .idle else { return .refused(.drawableBusy) }
    guard now < deadline else { return .refused(.deadlinePassed) }

    let backendSource: KMetalBackendSource
    var texture: KMetalTexture?
    var protectionLevel: UInt32?
    switch presentSource {
    case .clear(let color):
      guard minimumProtectionLevel == 0 else { return .refused(.invalidSource) }
      backendSource = .clear(color)
    case .texture(let reference):
      guard let description = textures.resolve(reference, context: context),
        description.permitsUsage(KMetalTextureUsage.presentSource),
        description.width == backend.width, description.height == backend.height,
        backend.sourceRequirement?.admits(description) ?? true
      else { return .refused(.invalidSource) }
      if description.usage & KMetalTextureUsage.protected != 0 {
        guard context.permits(KMetalOperation.protected) else {
          return .refused(.missingOperationClass)
        }
        let required = minimumProtectionLevel == 0 ? 1 : minimumProtectionLevel
        guard backend.outputProtection.admits(requiredLevel: required) else {
          return .refused(.outputProtection)
        }
        protectionLevel = required
      } else {
        guard minimumProtectionLevel == 0 else { return .refused(.invalidSource) }
      }
      backendSource = .binding(description.binding)
      texture = reference
    }
    guard let point = event.reserve() else { return .refused(.queueLost) }
    if let texture, !textures.retain(texture) {
      event.unreserve(point)
      return .refused(.invalidSource)
    }
    if operationCount > 0 {
      // Timeline operations submitted before this frame have not executed:
      // the queue's order forbids publishing the frame yet (section 22.9
      // rule 1). The frame is submitted to the queue exactly as a published
      // one is — its timeline point is reserved and its source retained —
      // and `service` publishes it when the operations ahead of it pass.
      // Its serial is zero until then; completion evidence can never match
      // it first, because the device has not seen the command.
      preFrameOperations = operationCount
      pendingSource = backendSource
      pendingProtectionLevel = protectionLevel
      let waiting = KMetalFrame(serial: 0, signalValue: point, deadline: deadline)
      frame = waiting
      source = texture
      flight = .waiting
      return .submitted(waiting)
    }
    switch backend.submit(
      process: process, epoch: epoch, now: now, deadline: deadline, source: backendSource)
    {
    case .accepted(let serial):
      // Serial zero is not completion evidence: it is the lane owner's
      // never-submitted marker. A backend that nevertheless answers it is
      // reporting corrupt transport, exactly as an explicit fault does.
      guard serial != 0 else {
        frame = KMetalFrame(serial: 0, signalValue: point, deadline: deadline)
        source = texture
        backend.revoke()
        dropTimelineOperations(endTimelineUse: endTimelineUse)
        fail(point)
        flight = .failed
        lost = true
        return .refused(.queueLost)
      }
      let submitted = KMetalFrame(serial: serial, signalValue: point, deadline: deadline)
      frame = submitted
      source = texture
      flight = .onGpu
      return .submitted(submitted)
    case .full:
      if let texture { textures.release(texture) }
      event.unreserve(point)
      return .refused(.queueFull)
    case .fault:
      // Whether the device saw the command is unknown. The point fails so
      // nothing waits on it, and the source stays referenced until retire.
      frame = KMetalFrame(serial: 0, signalValue: point, deadline: deadline)
      source = texture
      dropTimelineOperations(endTimelineUse: endTimelineUse)
      fail(point)
      flight = .failed
      lost = true
      return .refused(.queueLost)
    }
  }

  /// Record a timeline operation in the queue's submission order. The
  /// driver resolves `point`'s timeline against the authenticated context's
  /// own objects before recording it; the queue orders exactly what it is
  /// given. Answers nil once recorded.
  private mutating func recordTimelineOperation(
    _ operation: KMetalTimelineOperation, context: borrowing KMetalContext,
    beginTimelineUse: (UInt64) -> Bool
  ) -> KMetalTimelineRefusal? {
    guard context.process == process, context.id == self.context, context.epoch == epoch
    else { return .wrongContext }
    guard context.acceptsWork else { return .contextLost }
    guard !lost else { return .queueLost }
    guard operationCount < Self.timelineOperationLimit else { return .capacityFull }
    let timeline: UInt64
    switch operation {
    case .wait(let point): timeline = point.timeline
    case .signal(let point): timeline = point.timeline
    }
    guard beginTimelineUse(timeline) else { return .unavailableTimeline }
    timelineOperations[operationCount] = operation
    operationCount += 1
    return nil
  }

  /// Order the queue to wait: work submitted after this operation executes
  /// only once `point`'s timeline has reached its value (Tarwin.md
  /// section 22.9 rule 1). Recording never moves any timeline.
  ///
  /// This overload is only for a composition whose timeline identities are
  /// not destructible objects. Shared-event objects must use the full
  /// overload so the operation pins its object exactly.
  public mutating func wait(
    on point: KMetalTimelinePoint, context: borrowing KMetalContext
  ) -> KMetalTimelineRefusal? {
    recordTimelineOperation(.wait(point), context: context, beginTimelineUse: { _ in true })
  }

  /// Order the queue to wait and pin the object its timeline names. The pin
  /// ends exactly once when the operation passes in ``service`` or when the
  /// queue loss path drops it; the matching service, poll and epoch
  /// overloads must receive the same object's `endTimelineUse` operation.
  public mutating func wait(
    on point: KMetalTimelinePoint, context: borrowing KMetalContext,
    beginTimelineUse: (UInt64) -> Bool
  ) -> KMetalTimelineRefusal? {
    recordTimelineOperation(.wait(point), context: context, beginTimelineUse: beginTimelineUse)
  }

  /// Order the queue to signal `point`'s timeline when every frame and
  /// operation submitted before it has completed. The signal itself is
  /// delivered through `service`; recording never moves any timeline.
  ///
  /// This overload is only for a composition whose timeline identities are
  /// not destructible objects. Shared-event objects must use the full
  /// overload so the operation pins its object exactly.
  public mutating func signal(
    _ point: KMetalTimelinePoint, context: borrowing KMetalContext
  ) -> KMetalTimelineRefusal? {
    recordTimelineOperation(.signal(point), context: context, beginTimelineUse: { _ in true })
  }

  /// Order the queue to signal and pin the object its timeline names. The
  /// pin ends exactly once when the operation is delivered in ``service`` or
  /// when the queue loss path drops it; the matching service, poll and epoch
  /// overloads must receive the same object's `endTimelineUse` operation.
  public mutating func signal(
    _ point: KMetalTimelinePoint, context: borrowing KMetalContext,
    beginTimelineUse: (UInt64) -> Bool
  ) -> KMetalTimelineRefusal? {
    recordTimelineOperation(.signal(point), context: context, beginTimelineUse: beginTimelineUse)
  }

  private mutating func popTimelineOperation(endTimelineUse: (UInt64) -> Void) {
    let operation = timelineOperations[0]
    var index = 0
    while index + 1 < operationCount {
      timelineOperations[index] = timelineOperations[index + 1]
      index += 1
    }
    operationCount -= 1
    timelineOperations[operationCount] = nil
    if preFrameOperations > 0 { preFrameOperations -= 1 }
    switch operation {
    case .wait(let point), .signal(let point): endTimelineUse(point.timeline)
    case nil: break
    }
  }

  /// Drop every unexecuted operation without delivering it. Queue loss is
  /// the only such path. Each pin ends after the operation storage that
  /// named it is gone, and no operation is ever delivered later.
  private mutating func dropTimelineOperations(endTimelineUse: (UInt64) -> Void) {
    while operationCount > 0 {
      operationCount -= 1
      let operation = timelineOperations[operationCount]
      timelineOperations[operationCount] = nil
      switch operation {
      case .wait(let point), .signal(let point): endTimelineUse(point.timeline)
      case nil: break
      }
    }
    preFrameOperations = 0
  }

  /// Run the queue's ordered timeline operations and publish a frame their
  /// passing unblocked. `reached` answers whether the point's timeline has
  /// reached its value, from the driver's own resolution of the timeline —
  /// a coherent fence word or another event of the driver, never client
  /// bytes. `deliver` advances the timeline of a signal whose turn it is;
  /// each point is delivered exactly once, in submission order. The driver
  /// calls this on at least the cadence of `poll`: a satisfied wait publishes
  /// its frame and a completed frame unblocks the operations ordered behind
  /// it. An operation ordered after the frame in flight executes only once
  /// that frame's GPU completion or failure is known, because completion is
  /// what work ordered before it proving itself is (section 22.9 rule 1).
  /// `now` is the monotonic clock of the frame deadline's domain. A waiting
  /// frame that reaches its deadline before publication never enters the
  /// device: it fails explicitly instead of being dropped, reordered or
  /// published too late (section 22.9 rule 4).
  public mutating func service(
    now: UInt64,
    textures: inout KMetalTextureTable,
    reached: (KMetalTimelinePoint) -> Bool,
    signal deliver: (KMetalTimelinePoint) -> Void
  ) -> KMetalPresentationEvent {
    service(
      now: now, textures: &textures, reached: reached, signal: deliver,
      endTimelineUse: { _ in })
  }

  /// Service ordered operations whose identities are destructible timeline
  /// objects. `endTimelineUse` runs exactly once for every operation that
  /// passes here; operations the queue later drops through loss end in the
  /// matching loss path instead, never in both.
  public mutating func service(
    now: UInt64,
    textures: inout KMetalTextureTable,
    reached: (KMetalTimelinePoint) -> Bool,
    signal deliver: (KMetalTimelinePoint) -> Void,
    endTimelineUse: (UInt64) -> Void
  ) -> KMetalPresentationEvent {
    guard !lost else { return .none }
    if flight == .waiting, let current = frame, now >= current.deadline {
      // The device never saw this frame. Failure is explicit and terminal
      // for the frame, but it is not transport corruption and does not lose
      // the queue. Operations ordered around it remain ordered operations;
      // with no frame behind them the leading count collapses to zero.
      fail(current.signalValue)
      if let texture = source { textures.release(texture) }
      source = nil
      frame = nil
      pendingSource = nil
      pendingProtectionLevel = nil
      preFrameOperations = 0
      flight = .idle
      return .deadlineMissed(current)
    }
    operationLoop: while operationCount > 0, let head = timelineOperations[0] {
      // An operation the frame in flight precedes executes only once that
      // frame's work is complete; compositor ownership is past completion.
      if preFrameOperations == 0, flight == .waiting || flight == .onGpu { break }
      switch head {
      case .wait(let point):
        guard reached(point) else { break operationLoop }
        popTimelineOperation(endTimelineUse: endTimelineUse)
      case .signal(let point):
        deliver(point)
        popTimelineOperation(endTimelineUse: endTimelineUse)
      }
    }
    guard flight == .waiting, preFrameOperations == 0, let current = frame,
      let backendSource = pendingSource
    else { return .none }
    if let required = pendingProtectionLevel,
      !backend.outputProtection.admits(requiredLevel: required)
    {
      // The frame never reached the device: its protected source is client
      // memory again immediately, while its point still fails so timeline
      // waiters are not indeterminate. This is not transport corruption.
      fail(current.signalValue)
      if let texture = source { textures.release(texture) }
      source = nil
      frame = nil
      pendingSource = nil
      pendingProtectionLevel = nil
      flight = .idle
      return .protectionFailed(current)
    }
    switch backend.submit(
      process: process, epoch: epoch, now: now, deadline: current.deadline,
      source: backendSource)
    {
    case .accepted(let serial):
      // As at synchronous publication, zero is the never-submitted marker
      // and can never become honest completion evidence.
      guard serial != 0 else {
        fail(current.signalValue)
        backend.revoke()
        dropTimelineOperations(endTimelineUse: endTimelineUse)
        pendingProtectionLevel = nil
        flight = .failed
        lost = true
        return .failed(current)
      }
      let published = KMetalFrame(
        serial: serial, signalValue: current.signalValue, deadline: current.deadline)
      frame = published
      pendingSource = nil
      pendingProtectionLevel = nil
      flight = .onGpu
      return .deferredPublication(published)
    case .full:
      // A full valid ring is definite non-submission (section 22.8 rule 7):
      // the frame stays waiting and the next service either retries before
      // the deadline or fails the frame explicitly once it has passed.
      return .none
    case .fault:
      fail(current.signalValue)
      dropTimelineOperations(endTimelineUse: endTimelineUse)
      pendingProtectionLevel = nil
      flight = .failed
      lost = true
      return .failed(current)
    }
  }

  /// The point completed: the event advances, then its fence.
  private mutating func complete(_ point: UInt64) -> Bool {
    guard event.complete(point) else { return false }
    backend.eventAdvanced(to: point)
    return true
  }

  /// The point failed: it still advances the event and its fence, so no
  /// waiter is left indeterminate (Tarwin.md section 22).
  private mutating func fail(_ point: UInt64) {
    if event.fail(point) { backend.eventAdvanced(to: point) }
  }

  private mutating func lose(
    _ textures: inout KMetalTextureTable, endTimelineUse: (UInt64) -> Void
  ) -> KMetalPresentationEvent {
    lost = true
    backend.revoke()
    // Ordered timeline operations die with the queue: no waiter on this
    // queue's own timeline is left indeterminate, because the frame's point
    // fails below, and a timeline the queue was going to signal simply
    // never advances from this queue, exactly as work that never completed.
    dropTimelineOperations(endTimelineUse: endTimelineUse)
    pendingSource = nil
    pendingProtectionLevel = nil
    guard let current = frame, flight == .onGpu || flight == .waiting else {
      if flight == .withCompositor { flight = .failed }
      return .queueLost
    }
    fail(current.signalValue)
    flight = .failed
    return .failed(current)
  }

  /// Take at most one completion. `now` is the monotonic clock of the
  /// deadline's domain.
  public mutating func poll(
    now: UInt64, textures: inout KMetalTextureTable
  ) -> KMetalPresentationEvent {
    poll(now: now, textures: &textures, endTimelineUse: { _ in })
  }

  /// Take at most one completion for a queue whose timeline operations pin
  /// destructible objects. If this completion loses the queue, every
  /// unexecuted operation's pin ends exactly once here.
  public mutating func poll(
    now: UInt64, textures: inout KMetalTextureTable,
    endTimelineUse: (UInt64) -> Void
  ) -> KMetalPresentationEvent {
    guard !lost else { return .none }
    switch backend.poll() {
    case .none: return .none
    case .rendered(let serial):
      guard let current = frame, flight == .onGpu, serial != 0, serial == current.serial,
        complete(current.signalValue)
      else { return lose(&textures, endTimelineUse: endTimelineUse) }
      // The copy from the source finished on the GPU with this completion.
      if let texture = source { textures.release(texture) }
      source = nil
      flight = .withCompositor
      return .gpuCompleted(current, late: now > current.deadline)
    case .released(let serial):
      guard let current = frame, flight == .withCompositor, serial != 0, serial == current.serial
      else { return lose(&textures, endTimelineUse: endTimelineUse) }
      frame = nil
      flight = .idle
      return .released(current)
    case .failed(let serial):
      guard let current = frame, flight != .idle, flight != .failed,
        serial != 0, serial == current.serial
      else { return lose(&textures, endTimelineUse: endTimelineUse) }
      lost = true
      backend.revoke()
      dropTimelineOperations(endTimelineUse: endTimelineUse)
      fail(current.signalValue)
      flight = .failed
      return .failed(current)
    case .fault: return lose(&textures, endTimelineUse: endTimelineUse)
    }
  }

  /// The context's epoch ended. The frame in flight fails on its timeline
  /// and the queue is lost; nothing is reused until `retire`.
  public mutating func epochEnded(textures: inout KMetalTextureTable) -> KMetalPresentationEvent {
    epochEnded(textures: &textures, endTimelineUse: { _ in })
  }

  /// End the epoch of a queue whose timeline operations pin destructible
  /// objects. Every unexecuted operation's pin ends exactly once here.
  public mutating func epochEnded(
    textures: inout KMetalTextureTable, endTimelineUse: (UInt64) -> Void
  ) -> KMetalPresentationEvent {
    guard !lost else { return .none }
    return lose(&textures, endTimelineUse: endTimelineUse)
  }

  /// Give up a lost queue's outstanding frame once GPU work, CPU mappings
  /// and compositor sampling drained. Returns false while anything is still
  /// in use or the queue is healthy.
  public mutating func retire(
    textures: inout KMetalTextureTable, drained: () -> Bool
  ) -> Bool {
    guard lost, drained() else { return false }
    if let texture = source { textures.release(texture) }
    source = nil
    frame = nil
    flight = .failed
    return true
  }

  /// The family backend, for a caller that owns state inside it: a doorbell
  /// hook, or the fence of an exported event.
  public mutating func withBackend<R>(_ body: (inout Backend) -> R) -> R { body(&backend) }
}

extension KMetalPresentationQueue where Backend: ~Copyable {
  /// A queue whose shared event is exported: the event starts at the value
  /// the fence holds, so the two are one timeline from the first frame.
  public init?<Base: KMetalPresentationBackend & ~Copyable, Fence: KMetalEventFence & ~Copyable>(
    context: borrowing KMetalContext, exporting backend: consuming Backend,
    lowLatency: Bool = false
  ) where Backend == KMetalExportedPresentation<Base, Fence> {
    let event = KMetalSharedEvent(initialValue: backend.fenceValue)
    self.init(context: context, backend: backend, lowLatency: lowLatency, event: event)
  }
}
