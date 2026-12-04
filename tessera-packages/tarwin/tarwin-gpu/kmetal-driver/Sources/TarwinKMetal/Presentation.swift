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
  /// The GPU finished exactly this work.
  case rendered(serial: UInt64)
  /// The compositor finished with exactly this frame.
  case released(serial: UInt64)
  case failed(serial: UInt64)
  /// The completion path is corrupt; nothing more will arrive.
  case fault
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
  /// The queue failed with no frame whose GPU completion was outstanding.
  case queueLost
}

/// A serial presentation queue for one drawable (Tarwin.md sections 22.8 and 22.9). One frame is in flight at a time: it is the client's until
/// submitted, the GPU's until it completes, the compositor's until it is
/// released, and only then the client's again.
///
/// API-visible state is validated before anything is encoded (section 5);
/// the backend's driver validates the command again.
public struct KMetalPresentationQueue<Backend: KMetalPresentationBackend & ~Copyable>: ~Copyable {
  private enum Flight: Equatable { case idle, onGpu, withCompositor, failed }

  public let process: UInt64
  public let context: UInt64
  public let epoch: UInt64
  private let lowLatency: Bool
  private var backend: Backend
  private var flight = Flight.idle
  private var frame: KMetalFrame?
  private var source: KMetalTexture?
  private var lost = false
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
  public mutating func present(
    _ presentSource: KMetalPresentSource, deadline: UInt64, now: UInt64,
    context: borrowing KMetalContext, textures: inout KMetalTextureTable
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
    switch presentSource {
    case .clear(let color): backendSource = .clear(color)
    case .texture(let reference):
      guard let description = textures.resolve(reference, context: context),
        description.permitsUsage(KMetalTextureUsage.presentSource),
        description.width == backend.width, description.height == backend.height,
        backend.sourceRequirement?.admits(description) ?? true
      else { return .refused(.invalidSource) }
      backendSource = .binding(description.binding)
      texture = reference
    }
    guard let point = event.reserve() else { return .refused(.queueLost) }
    if let texture, !textures.retain(texture) {
      event.unreserve(point)
      return .refused(.invalidSource)
    }
    switch backend.submit(
      process: process, epoch: epoch, now: now, deadline: deadline, source: backendSource)
    {
    case .accepted(let serial):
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
      fail(point)
      flight = .failed
      lost = true
      return .refused(.queueLost)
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

  private mutating func lose(_ textures: inout KMetalTextureTable) -> KMetalPresentationEvent {
    lost = true
    backend.revoke()
    guard let current = frame, flight == .onGpu else {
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
    guard !lost else { return .none }
    switch backend.poll() {
    case .none: return .none
    case .rendered(let serial):
      guard let current = frame, flight == .onGpu, serial == current.serial,
        complete(current.signalValue)
      else { return lose(&textures) }
      // The copy from the source finished on the GPU with this completion.
      if let texture = source { textures.release(texture) }
      source = nil
      flight = .withCompositor
      return .gpuCompleted(current, late: now > current.deadline)
    case .released(let serial):
      guard let current = frame, flight == .withCompositor, serial == current.serial
      else { return lose(&textures) }
      frame = nil
      flight = .idle
      return .released(current)
    case .failed(let serial):
      guard let current = frame, flight != .idle, flight != .failed, serial == current.serial
      else { return lose(&textures) }
      lost = true
      backend.revoke()
      if flight == .onGpu { fail(current.signalValue) }
      flight = .failed
      return .failed(current)
    case .fault: return lose(&textures)
    }
  }

  /// The context's epoch ended. The frame in flight fails on its timeline
  /// and the queue is lost; nothing is reused until `retire`.
  public mutating func epochEnded(textures: inout KMetalTextureTable) -> KMetalPresentationEvent {
    guard !lost else { return .none }
    return lose(&textures)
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
