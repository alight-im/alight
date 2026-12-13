import TarwinKMetal

/// The source of one memory-composed presentation. Clear frames carry no
/// client memory. Texture frames name the exact memory-backed texture lease
/// and the allocation admission that lease was published from, so the queue
/// cannot associate scanout ownership with a same-sized or foreign payload.
public enum GpuKMetalPresentationMemorySource: Equatable {
  case clear(UInt32)
  case texture(GpuKMetalTextureLease, GpuKMetalMemoryAllocationAdmission)
}

/// Why memory composition refused a presentation before the command queue
/// could admit it.
public enum GpuKMetalPresentationMemoryRefusal: Equatable {
  /// The texture lease, allocation admission, protection evidence or lane
  /// state are not one exact composition.
  case wrongComposition
  /// The allocation is retiring, its proof does not resolve, its protection
  /// evidence is invalid, or fixed scanout-use storage is full. No
  /// presentation command was encoded.
  case scanoutUnavailable
  /// An earlier memory ownership transition failed validation. The queue
  /// remains serviceable so exposure can drain, but it admits no new frame
  /// through this composition.
  case memoryLeaseInvalid
}

/// The result of presenting through memory composition.
public enum GpuKMetalPresentationMemoryPresent: Equatable {
  case submitted(KMetalFrame)
  case refused(KMetalPresentRefusal)
  case memoryRefused(GpuKMetalPresentationMemoryRefusal)
}

/// What happened to the frame memory reference while servicing one queue
/// event.
public enum GpuKMetalPresentationMemoryTransition: Equatable {
  /// No memory ownership transition was due.
  case none
  /// Scanout ownership ended because the frame never reached the device,
  /// because a positive compositor release followed a failed handoff, or
  /// because positive teardown drain evidence was consumed.
  case scanoutEnded
  /// GPU completion atomically transferred scanout ownership to the
  /// compositor. There was no unowned gap and no extra fixed use slot.
  case compositorBegan
  /// The compositor's completed release consumed the last frame-memory
  /// ownership of this presentation.
  case compositorEnded
  /// The accountant did not resolve the exact generation, allocation and
  /// kind of the lane's lease. The ticket is preserved and the lane is
  /// closed to new presentation rather than dropping or double-consuming
  /// memory ownership.
  case memoryLeaseInvalid
}

/// One queue event paired with the memory-ownership transition it caused.
public struct GpuKMetalPresentationMemoryEvent: Equatable {
  public let event: KMetalPresentationEvent
  public let memory: GpuKMetalPresentationMemoryTransition

  internal init(
    _ event: KMetalPresentationEvent,
    _ memory: GpuKMetalPresentationMemoryTransition
  ) {
    self.event = event
    self.memory = memory
  }
}

/// The result of retiring a lost queue through memory composition.
public enum GpuKMetalPresentationMemoryRetirement: Equatable {
  /// Queue retirement and the exact memory release both completed.
  case retired(GpuKMetalPresentationMemoryTransition)
  /// The queue is lost but its positive GPU/CPU/compositor drain evidence is
  /// not complete. Memory remains referenced.
  case notDrained
  /// The queue is not lost, so retirement is not a valid operation.
  case refused
  /// The memory lease no longer resolves exactly; nothing was consumed.
  case memoryLeaseInvalid
}

/// A serial presentation queue joined to exact allocation scanout and
/// compositor lifetime (Tarwin.md section 22.9 rule 5 with section 22.7
/// rule 2).
///
/// `KMetalPresentationQueue` owns client texture references and frame order;
/// `KMetalMemoryAccountant` owns allocation references. Neither alone proves
/// both halves of frame memory lifetime. This composition is the single
/// boundary that joins them. Before a texture presentation reaches encoding
/// it begins one scanout reference of the exact allocation admitted for the
/// texture lease. Every refusal before device ownership consumes that
/// reference again in the same call. A submission whose backend outcome is
/// uncertain keeps the reference until positive retirement drain evidence,
/// exactly as the queue keeps the object reference.
///
/// GPU completion atomically transfers scanout ownership to compositor
/// ownership through the accountant's generation-changing use transfer.
/// Compositor release is the only ordinary end of that ownership. If the
/// atomic handoff itself fails validation, the scanout reference remains
/// owned; a later positive compositor release still consumes that same
/// allocation reference rather than leaking it until reset. Deadline
/// and protection failure before publication end scanout ownership at once
/// because the device never saw the frame. Explicit failure or transport
/// loss does not drop ownership early: `retire` consumes it only with the
/// same positive drain evidence that lets the queue give up the frame.
///
/// The wrapper is noncopyable because copying its lease state would split
/// ownership of generation tickets. It owns fixed value state only and does
/// not allocate. The composition owner serializes calls; as with the queue
/// itself, no lock is hidden inside the value.
public struct GpuKMetalPresentationMemoryQueue<
  Backend: KMetalPresentationBackend & ~Copyable
>: ~Copyable {
  private var queue: KMetalPresentationQueue<Backend>
  private var frame: KMetalFrame?
  private var scanoutLease: GpuKMetalScanoutLease?
  private var compositorLease: GpuKMetalCompositorLease?
  /// True after exact memory ownership validation failed. The lane preserves
  /// its tickets as corruption evidence and admits no further presentation;
  /// service and retirement remain available so the owner can
  /// reduce device exposure.
  public private(set) var memoryLeaseInvalid = false

  /// Construct one memory-composed presentation queue. The arguments are
  /// exactly those of `KMetalPresentationQueue`; memory ownership begins only
  /// when a texture frame is presented.
  public init?(
    context: borrowing KMetalContext, backend: consuming Backend, lowLatency: Bool = false,
    event: KMetalSharedEvent = KMetalSharedEvent()
  ) {
    guard let queue = KMetalPresentationQueue(
      context: context, backend: backend, lowLatency: lowLatency, event: event)
    else { return nil }
    self.queue = queue
  }

  public var width: UInt32 { queue.width }
  public var height: UInt32 { queue.height }
  public var isLost: Bool { queue.isLost }
  public var outstanding: KMetalFrame? { queue.outstanding }
  public var drawableAvailable: Bool { queue.drawableAvailable }
  public var event: KMetalSharedEvent { queue.event }
  /// Whether GPU scanout ownership of frame memory is live.
  public var scanoutOwned: Bool { scanoutLease != nil }
  /// Whether compositor ownership of frame memory is live.
  public var compositorOwned: Bool { compositorLease != nil }

  private func frameMatchesMemory(_ candidate: KMetalFrame) -> Bool {
    guard scanoutLease != nil || compositorLease != nil, let frame else { return false }
    return frame.signalValue == candidate.signalValue
      && frame.deadline == candidate.deadline
      && (frame.serial == 0 || frame.serial == candidate.serial)
  }

  private mutating func invalidateMemoryLease() -> GpuKMetalPresentationMemoryTransition {
    memoryLeaseInvalid = true
    return .memoryLeaseInvalid
  }

  private mutating func endScanoutMemory(
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalPresentationMemoryTransition {
    guard let lease = scanoutLease,
      GpuKMetalMemoryComposition.endScanout(lease, accountant: &accountant)
    else { return invalidateMemoryLease() }
    scanoutLease = nil
    frame = nil
    return .scanoutEnded
  }

  private mutating func transferScanoutMemory(
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalPresentationMemoryTransition {
    guard let lease = scanoutLease,
      let compositor = GpuKMetalMemoryComposition.completeScanout(
        lease, accountant: &accountant)
    else { return invalidateMemoryLease() }
    scanoutLease = nil
    compositorLease = compositor
    return .compositorBegan
  }

  private mutating func releaseCompositorMemory(
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalPresentationMemoryTransition {
    guard let lease = compositorLease,
      GpuKMetalMemoryComposition.releaseCompositor(lease, accountant: &accountant)
    else { return invalidateMemoryLease() }
    compositorLease = nil
    frame = nil
    return .compositorEnded
  }

  /// Present one frame. For a texture source the texture lease and allocation
  /// admission must already be one published memory composition. `protectedPath`
  /// is the composition's positive evidence that scanout and compositor use
  /// remain inside the protected display path; it must be false for
  /// unprotected memory and true for protected memory. The memory accountant
  /// enforces that exact pairing.
  ///
  /// Scanout memory is acquired before the queue can encode the command.
  /// Therefore fixed-reference exhaustion prevents publication rather than
  /// leaving an already submitted frame unowned. If queue validation or a
  /// definite full ring refuses the frame, the same call consumes the fresh
  /// reference before the refusal becomes visible. If submission loss drops
  /// object-backed timeline operations already recorded in the queue, their
  /// pins end through `endTimelineUse` exactly once before that loss becomes
  /// visible.
  public mutating func present(
    _ source: GpuKMetalPresentationMemorySource,
    deadline: UInt64, now: UInt64,
    context: borrowing KMetalContext,
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant,
    minimumProtectionLevel: UInt32 = 0,
    protectedPath: Bool = false,
    endTimelineUse: (UInt64) -> Void = { _ in }
  ) -> GpuKMetalPresentationMemoryPresent {
    guard !memoryLeaseInvalid else { return .memoryRefused(.memoryLeaseInvalid) }
    switch source {
    case .clear(let color):
      guard !protectedPath else { return .memoryRefused(.wrongComposition) }
      switch queue.present(
        .clear(color), deadline: deadline, now: now, context: context,
        textures: &textures, minimumProtectionLevel: minimumProtectionLevel,
        endTimelineUse: endTimelineUse)
      {
      case .submitted(let frame): return .submitted(frame)
      case .refused(let refusal): return .refused(refusal)
      }
    case .texture(let textureLease, let admission):
      guard textureLease.allocation == admission.ticket,
        scanoutLease == nil, compositorLease == nil
      else { return .memoryRefused(.wrongComposition) }
      guard let scanout = GpuKMetalMemoryComposition.beginScanout(
        admission: admission, accountant: &accountant, protectedPath: protectedPath)
      else { return .memoryRefused(.scanoutUnavailable) }
      let result = queue.present(
        .texture(textureLease.texture), deadline: deadline, now: now,
        context: context, textures: &textures,
        minimumProtectionLevel: minimumProtectionLevel,
        endTimelineUse: endTimelineUse)
      switch result {
      case .submitted(let frame):
        scanoutLease = scanout
        self.frame = frame
      case .refused(.queueLost):
        // A lost queue can mean the backend's answer left submission
        // uncertain. The queue then retains the frame object until positive
        // drain; scanout memory must follow exactly that ownership. When no
        // outstanding frame exists the refusal happened before submission
        // (for example shared-event reservation failure) and the fresh
        // reference is rolled back now.
        if let outstanding = queue.outstanding {
          scanoutLease = scanout
          frame = outstanding
        } else {
          guard GpuKMetalMemoryComposition.endScanout(scanout, accountant: &accountant)
          else {
            scanoutLease = scanout
            memoryLeaseInvalid = true
            return .memoryRefused(.memoryLeaseInvalid)
          }
        }
      case .refused:
        guard GpuKMetalMemoryComposition.endScanout(scanout, accountant: &accountant)
        else {
          scanoutLease = scanout
          memoryLeaseInvalid = true
          return .memoryRefused(.memoryLeaseInvalid)
        }
      }
      switch result {
      case .submitted(let frame): return .submitted(frame)
      case .refused(let refusal): return .refused(refusal)
      }
    }
  }

  /// Record a timeline wait exactly as the underlying serial queue does.
  public mutating func wait(
    on point: KMetalTimelinePoint, context: borrowing KMetalContext
  ) -> KMetalTimelineRefusal? {
    queue.wait(on: point, context: context)
  }

  /// Record a timeline wait whose object is pinned by the driver.
  public mutating func wait(
    on point: KMetalTimelinePoint, context: borrowing KMetalContext,
    beginTimelineUse: (UInt64) -> Bool
  ) -> KMetalTimelineRefusal? {
    queue.wait(on: point, context: context, beginTimelineUse: beginTimelineUse)
  }

  /// Record a timeline signal exactly as the underlying serial queue does.
  public mutating func signal(
    _ point: KMetalTimelinePoint, context: borrowing KMetalContext
  ) -> KMetalTimelineRefusal? {
    queue.signal(point, context: context)
  }

  /// Record a timeline signal whose object is pinned by the driver.
  public mutating func signal(
    _ point: KMetalTimelinePoint, context: borrowing KMetalContext,
    beginTimelineUse: (UInt64) -> Bool
  ) -> KMetalTimelineRefusal? {
    queue.signal(point, context: context, beginTimelineUse: beginTimelineUse)
  }

  private mutating func processMemoryEvent(
    _ event: KMetalPresentationEvent,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalPresentationMemoryTransition {
    switch event {
    case .none:
      return .none
    case .deferredPublication(let published):
      guard scanoutLease != nil else { return compositorLease == nil ? .none : invalidateMemoryLease() }
      guard frameMatchesMemory(published) else { return invalidateMemoryLease() }
      frame = published
      return .none
    case .gpuCompleted(let completed, _):
      guard scanoutLease != nil else { return compositorLease == nil ? .none : invalidateMemoryLease() }
      guard frameMatchesMemory(completed) else { return invalidateMemoryLease() }
      return transferScanoutMemory(accountant: &accountant)
    case .released(let released):
      // A positive compositor release proves that the completed frame is no
      // longer sampled. Normally that consumes compositor ownership. When an
      // exact atomic handoff failed at GPU completion, scanout ownership was
      // deliberately retained instead; it is the same allocation reference
      // and the positive release is exact enough to consume it rather than
      // leak memory until reset.
      if compositorLease != nil {
        guard scanoutLease == nil else { return invalidateMemoryLease() }
        guard frameMatchesMemory(released) else { return invalidateMemoryLease() }
        return releaseCompositorMemory(accountant: &accountant)
      }
      guard scanoutLease != nil else { return .none }
      guard frameMatchesMemory(released) else { return invalidateMemoryLease() }
      return endScanoutMemory(accountant: &accountant)
    case .failed(let failed):
      if scanoutLease != nil || compositorLease != nil,
        !frameMatchesMemory(failed)
      { return invalidateMemoryLease() }
      return .none
    case .queueLost:
      return .none
    case .protectionFailed(let failed), .deadlineMissed(let failed):
      guard scanoutLease != nil else { return compositorLease == nil ? .none : invalidateMemoryLease() }
      guard frameMatchesMemory(failed) else { return invalidateMemoryLease() }
      return endScanoutMemory(accountant: &accountant)
    }
  }

  /// Service ordered timeline operations and any deferred publication,
  /// applying the frame memory ownership transition of the resulting event
  /// before the event becomes visible to the driver.
  public mutating func service(
    now: UInt64,
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant,
    reached: (KMetalTimelinePoint) -> Bool,
    signal deliver: (KMetalTimelinePoint) -> Void
  ) -> GpuKMetalPresentationMemoryEvent {
    service(
      now: now, textures: &textures, accountant: &accountant,
      reached: reached, signal: deliver, endTimelineUse: { _ in })
  }

  /// Service ordered operations whose identities are destructible timeline
  /// objects, with exact memory ownership applied to the resulting event.
  public mutating func service(
    now: UInt64,
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant,
    reached: (KMetalTimelinePoint) -> Bool,
    signal deliver: (KMetalTimelinePoint) -> Void,
    endTimelineUse: (UInt64) -> Void
  ) -> GpuKMetalPresentationMemoryEvent {
    let event = queue.service(
      now: now, textures: &textures, reached: reached, signal: deliver,
      endTimelineUse: endTimelineUse)
    return GpuKMetalPresentationMemoryEvent(
      event, processMemoryEvent(event, accountant: &accountant))
  }

  /// Poll one completion or release and apply its exact memory ownership
  /// transition atomically with the event boundary.
  public mutating func poll(
    now: UInt64,
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalPresentationMemoryEvent {
    poll(now: now, textures: &textures, accountant: &accountant, endTimelineUse: { _ in })
  }

  /// Poll one completion or release for a queue whose timeline operations
  /// pin destructible objects.
  public mutating func poll(
    now: UInt64,
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant,
    endTimelineUse: (UInt64) -> Void
  ) -> GpuKMetalPresentationMemoryEvent {
    let event = queue.poll(now: now, textures: &textures, endTimelineUse: endTimelineUse)
    return GpuKMetalPresentationMemoryEvent(
      event, processMemoryEvent(event, accountant: &accountant))
  }

  /// End the context epoch of the underlying queue. Memory ownership is not
  /// fabricated as drain: uncertain in-flight ownership remains until the
  /// positive retirement boundary.
  public mutating func epochEnded(
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant
  ) -> GpuKMetalPresentationMemoryEvent {
    epochEnded(textures: &textures, accountant: &accountant, endTimelineUse: { _ in })
  }

  /// End the epoch of a queue whose timeline operations pin destructible
  /// objects.
  public mutating func epochEnded(
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant,
    endTimelineUse: (UInt64) -> Void
  ) -> GpuKMetalPresentationMemoryEvent {
    let event = queue.epochEnded(textures: &textures, endTimelineUse: endTimelineUse)
    return GpuKMetalPresentationMemoryEvent(
      event, processMemoryEvent(event, accountant: &accountant))
  }

  private func memoryLeaseResolves(accountant: borrowing KMetalMemoryAccountant) -> Bool {
    if scanoutLease != nil, compositorLease != nil { return false }
    if let lease = scanoutLease {
      guard let use = accountant.resolveUse(lease.scanout),
        use.allocation == lease.allocation, use.kind == .scanout
      else { return false }
    }
    if let lease = compositorLease {
      guard let use = accountant.resolveUse(lease.compositor),
        use.allocation == lease.allocation, use.kind == .compositor
      else { return false }
    }
    return true
  }

  /// Retire a lost queue only after positive GPU, CPU-mapping and compositor
  /// drain evidence. The same serialized operation consumes whichever frame
  /// memory ownership remains: scanout while device ownership was uncertain,
  /// or compositor ownership when completion had already transferred it.
  /// Validation happens before the queue is asked to retire, so a foreign or
  /// stale accountant cannot leave object references released while charge
  /// references remain.
  public mutating func retire(
    textures: inout KMetalTextureTable,
    accountant: inout KMetalMemoryAccountant,
    drained: () -> Bool
  ) -> GpuKMetalPresentationMemoryRetirement {
    guard queue.isLost else { return .refused }
    guard memoryLeaseResolves(accountant: accountant) else {
      memoryLeaseInvalid = true
      return .memoryLeaseInvalid
    }
    guard queue.retire(textures: &textures, drained: drained) else { return .notDrained }
    let transition: GpuKMetalPresentationMemoryTransition
    if scanoutLease != nil {
      transition = endScanoutMemory(accountant: &accountant)
    } else if compositorLease != nil {
      transition = releaseCompositorMemory(accountant: &accountant)
    } else {
      transition = .none
    }
    if transition == .memoryLeaseInvalid { return .memoryLeaseInvalid }
    return .retired(transition)
  }

  /// Access the family backend, exactly as the underlying queue exposes it.
  public mutating func withBackend<R>(_ body: (inout Backend) -> R) -> R {
    queue.withBackend(body)
  }
}

extension GpuKMetalPresentationMemoryQueue where Backend: ~Copyable {
  /// A memory-composed queue whose shared event is exported as a Tarwin
  /// fence. The event starts at the fence's value exactly as the underlying
  /// KMetal presentation contract requires; memory composition changes no
  /// timeline semantics.
  public init?<Base: KMetalPresentationBackend & ~Copyable, Fence: KMetalEventFence & ~Copyable>(
    context: borrowing KMetalContext, exporting backend: consuming Backend,
    lowLatency: Bool = false
  ) where Backend == KMetalExportedPresentation<Base, Fence> {
    let event = KMetalSharedEvent(initialValue: backend.fenceValue)
    self.init(context: context, backend: backend, lowLatency: lowLatency, event: event)
  }
}
