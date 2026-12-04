/// How much of an adapter one recovery replaces (Tarwin.md section 22).
/// Recovery starts at the narrowest scope the hardware can isolate and only
/// ever widens.
public enum GpuRecoveryScope: UInt8, Equatable {
  case context = 1
  case engine = 2
  case device = 3
}

/// The steps of one recovery, in their only order.
public enum GpuRecoveryStage: UInt8, Equatable {
  /// Affected memory and completions are quarantined; nothing new is consumed.
  case quarantine = 0
  /// Failure is signaled on the exact timelines of work that did not finish.
  case failTimelines = 1
  case drainGpu = 2
  case drainCpu = 3
  case drainScanout = 4
  /// Every affected client has been told of the reset or loss.
  case indicate = 5
  /// A fresh epoch may be bound.
  case rebind = 6
}

/// What a client is told before a new epoch accepts its work.
public enum GpuEpochIndication: Equatable {
  /// State was reconstructed exactly, or only this context was replaced.
  case reset
  /// The context is gone with its device state.
  case deviceLost
}

/// Platform and driver evidence for the drain steps. Each call is a
/// serialized poll of one step: true means definitely complete.
public protocol GpuRecoveryEvidence: ~Copyable {
  mutating func complete(_ stage: GpuRecoveryStage) -> Bool
}

/// Caller-owned per-context enrollment record.
public struct GpuRecoveryMember {
  internal var enrollment: UInt64 = 0
  internal var indicated: UInt64 = 0
  public init() {}
}

/// Epoch ownership and recovery order for one adapter (Tarwin.md section 22,
/// 15 and 27). While it is live, `epoch` is the value context, queue and
/// memory composition compare against. A recovery stops acceptance for what
/// it covers, runs quarantine, timeline failure and the three drains in
/// order, requires an explicit indication to every affected context, and
/// only then binds an epoch strictly newer than any used before. Device
/// removal ends in loss and never rebinds.
///
/// Contexts enroll by the index of their registry slot. Enrollment,
/// indication and the affected-context count are constant-time: a recovery
/// never walks the contexts.
public struct GpuDeviceRecovery: ~Copyable {
  private enum State: Equatable { case live, recovering, lost }

  public let adapter: UInt64, device: UInt64
  public private(set) var epoch: UInt64
  private var state = State.live
  private var stage = GpuRecoveryStage.quarantine
  public private(set) var scope: GpuRecoveryScope?
  private var removed = false
  private var transparent = false
  private var target = -1
  private let members: UnsafeMutableBufferPointer<GpuRecoveryMember>
  /// Enrollment generation; advancing it withdraws every member at once.
  private var enrollment: UInt64 = 1
  /// Recovery generation; a member is indicated when it carries this value.
  private var recovery: UInt64 = 0
  private var enrolled = 0
  private var pending = 0

  public init?(
    adapter: GpuAdapterFacts, members: UnsafeMutableBufferPointer<GpuRecoveryMember>
  ) {
    guard !members.isEmpty, !adapter.replacing else { return nil }
    for member in members where member.enrollment != 0 || member.indicated != 0 { return nil }
    self.adapter = adapter.adapter
    device = adapter.device
    epoch = adapter.slotEpoch
    self.members = members
  }

  public var isLive: Bool { state == .live }
  public var isLost: Bool { state == .lost }
  /// Contexts still owed an indication by the recovery in progress.
  public var pendingIndications: Int { pending }

  private func isEnrolled(_ context: Int) -> Bool {
    context >= 0 && context < members.count && members[context].enrollment == enrollment
  }

  private func covers(_ context: Int) -> Bool {
    guard state != .live else { return false }
    if state == .lost || scope != .context { return true }
    return context == target
  }

  /// Enroll a context created under the live epoch. Refused during a
  /// recovery that covers the device and after loss.
  public mutating func enroll(context: Int, epoch contextEpoch: UInt64) -> Bool {
    guard context >= 0, context < members.count, contextEpoch == epoch,
      state == .live || (state == .recovering && scope == .context && context != target),
      !isEnrolled(context)
    else { return false }
    members[context].enrollment = enrollment
    members[context].indicated = 0
    enrolled += 1
    return true
  }

  /// Withdraw a context whose registry slot was removed. A context that a
  /// recovery covers still owes nothing once it no longer exists.
  public mutating func withdraw(context: Int) -> Bool {
    guard isEnrolled(context) else { return false }
    if covers(context), members[context].indicated != recovery { pending -= 1 }
    members[context].enrollment = 0
    members[context].indicated = 0
    enrolled -= 1
    if state == .recovering, scope == .context, context == target { target = -1 }
    return true
  }

  /// Whether new work of `context` under `epoch` may be published now.
  public func acceptsWork(context: Int, epoch workEpoch: UInt64) -> Bool {
    workEpoch == epoch && isEnrolled(context) && !covers(context)
  }

  /// Begin a recovery. `context` names the affected context for a context
  /// recovery. `reconstructible` is the driver's evidence that hardware state
  /// can be rebuilt exactly; it decides what clients are told, never whether
  /// they are told.
  public mutating func begin(
    scope requested: GpuRecoveryScope, context: Int = -1, reconstructible: Bool
  ) -> Bool {
    guard state == .live else { return false }
    if requested == .context { guard isEnrolled(context) else { return false } }
    state = .recovering
    stage = .quarantine
    scope = requested
    transparent = reconstructible
    recovery &+= 1
    target = requested == .context ? context : -1
    pending = requested == .context ? 1 : enrolled
    return true
  }

  /// Widen a recovery that could not be contained. Every step starts again
  /// for the wider scope, and contexts indicated for the narrower one are
  /// indicated again: what they were told is no longer the whole truth.
  public mutating func escalate(to wider: GpuRecoveryScope, reconstructible: Bool) -> Bool {
    guard state == .recovering, let current = scope, wider.rawValue > current.rawValue
    else { return false }
    scope = wider
    stage = .quarantine
    transparent = transparent && reconstructible
    recovery &+= 1
    target = -1
    pending = enrolled
    return true
  }

  /// The device is gone. Whatever recovery was running becomes a loss of the
  /// whole device; the drain steps still run and every context is told.
  public mutating func removeDevice() {
    guard state != .lost, !removed else { return }
    removed = true
    if state == .live {
      state = .recovering
    }
    scope = .device
    stage = .quarantine
    transparent = false
    recovery &+= 1
    target = -1
    pending = enrolled
  }

  /// Drive the drain steps. A step that reported completion is never asked
  /// again; an incomplete step is returned and nothing after it runs. The
  /// result is `.indicate` while clients are still owed an indication and
  /// `.rebind` when a new epoch may be bound (or, for a removed device, when
  /// loss is final).
  public mutating func advance<E: GpuRecoveryEvidence & ~Copyable>(
    evidence: inout E
  ) -> GpuRecoveryStage? {
    guard state == .recovering else { return nil }
    while stage.rawValue < GpuRecoveryStage.indicate.rawValue {
      guard evidence.complete(stage), let next = GpuRecoveryStage(rawValue: stage.rawValue + 1)
      else { return stage }
      stage = next
    }
    if stage == .indicate {
      guard pending == 0 else { return .indicate }
      stage = .rebind
    }
    if removed {
      state = .lost
      enrollment &+= 1
      enrolled = 0
    }
    return .rebind
  }

  /// Deliver the indication to one affected context, exactly once per
  /// recovery. It is available as soon as recovery begins: a client need not
  /// wait for the drains to learn its work failed.
  public mutating func indicate(context: Int) -> GpuEpochIndication? {
    guard state != .live, isEnrolled(context), covers(context),
      members[context].indicated != recovery
    else { return nil }
    members[context].indicated = recovery
    pending -= 1
    if removed || state == .lost { return .deviceLost }
    return transparent || scope == .context ? .reset : .deviceLost
  }

  /// Finish the recovery. For an engine or device recovery `newEpoch` must
  /// be newer than the epoch it replaces; every context of the old epoch is
  /// withdrawn and must be created again. A context recovery keeps the device
  /// epoch and withdraws only the replaced context.
  public mutating func rebind(newEpoch: UInt64) -> Bool {
    guard state == .recovering, stage == .rebind, !removed, let finished = scope
    else { return false }
    if finished == .context {
      guard newEpoch == epoch else { return false }
      if isEnrolled(target) {
        members[target].enrollment = 0
        members[target].indicated = 0
        enrolled -= 1
      }
    } else {
      guard newEpoch > epoch else { return false }
      epoch = newEpoch
      enrollment &+= 1
      enrolled = 0
    }
    state = .live
    scope = nil
    target = -1
    pending = 0
    return true
  }
}
