// §28.2 trace-recording control. The kernel event gate and the user category
// bitmap are independent shared mechanisms, but one recording must enable and
// disable its selected kernel classes and user categories as one exact
// operation. This control is the trace service's canonical fixed-memory join
// of those mechanisms. It owns no scheduling, IPC or output policy.

/// Fixed state of one recording slot. The service supplies a buffer of these
/// slots to `TraceRecordingControl`; initialization is the control's, not the
/// caller's. The type is public only so the required fixed storage can be
/// declared outside the control object.
public struct TraceRecordingControlSlot {
  var generation: UInt64 = 1
  var active = false
  var kernelMask: UInt16 = 0
  var userCount: UInt8 = 0
  var userHashes = InlineArray<16, UInt64>(repeating: 0)

  public init() {}
}

/// A generation-checked handle to one active recording. A stale token cannot
/// stop or inspect a later recording that reused the same fixed slot.
public struct TraceRecordingToken: Equatable, Sendable {
  public let slot: Int
  public let generation: UInt64
}

/// Why a recording could not be installed.
public enum TraceRecordingStartError: Equatable, Sendable, Error {
  /// No fixed recording slot remains.
  case capacity
  /// The selection is empty, too large, duplicated or names a non-kernel
  /// trace kind. Nothing changed.
  case invalidSelection
  /// A fixed user-bitmap or kernel-kind reference count is full. Nothing
  /// remains installed from this attempt.
  case referenceCapacity
}

/// The trace service's canonical control of kernel and user trace recording.
///
/// A recording is a fixed-size selection: up to nine distinct kernel event
/// classes and up to sixteen distinct user-category hashes. Starting it takes
/// one fixed free slot, reference-counts overlapping recordings, publishes a
/// user category through `UserTraceEnableBitmap` and publishes a kernel class
/// through `KernelTraceGate`. Stopping it reverses exactly that selection;
/// colliding or overlapping recordings remain enabled until their last stop.
///
/// The service serializes this value. Kernel emitters and user threads may
/// concurrently read the gate and bitmap: publication is atomic and a class
/// or category is never disabled while another active recording still
/// references it. All operations are bounded by the fixed maximum selection,
/// never by slot capacity or recording history.
public struct TraceRecordingControl: ~Copyable {
  /// User-category hashes one recording may select. Sixteen is a service
  /// policy bound, not a wire-format limit: it keeps every control mutation a
  /// small fixed-cost operation while covering ordinary recording groups.
  public static let maximumUserCategories = 16
  /// Kernel event classes one recording may select.
  public static let maximumKernelKinds = 9

  private let slots: UnsafeMutableBufferPointer<TraceRecordingControlSlot>
  private let freeSlots: UnsafeMutableBufferPointer<UInt16>
  private var freeCount: Int
  private var bitmap: UserTraceEnableBitmap
  private var kernelReferences = InlineArray<16, UInt16>(repeating: 0)
  /// Recordings currently active.
  public private(set) var activeCount = 0

  /// Take caller-pinned fixed storage for at most `slots.count` simultaneous
  /// recordings. `freeSlots` must have at least the same count. `bitmap` must
  /// be the service's only writing end of the shared user category bitmap;
  /// after construction, mutate it through this control alone.
  public init?(
    bitmap: consuming UserTraceEnableBitmap,
    slots: UnsafeMutableBufferPointer<TraceRecordingControlSlot>,
    freeSlots: UnsafeMutableBufferPointer<UInt16>
  ) {
    guard slots.count > 0, slots.count <= 65_536, freeSlots.count >= slots.count,
      slots.baseAddress != nil, freeSlots.baseAddress != nil
    else { return nil }
    self.slots = slots
    self.freeSlots = freeSlots
    freeCount = slots.count
    var index = 0
    while index < slots.count {
      slots[index] = TraceRecordingControlSlot()
      // Pop order is deterministic but unimportant; the list is deliberately
      // initialized so pop/push are indexed operations rather than scans.
      freeSlots[index] = UInt16(slots.count - 1 - index)
      index += 1
    }
    self.bitmap = bitmap
  }

  private static func kernelBit(_ kind: TraceKind) -> UInt16 {
    1 << UInt16(kind.rawValue)
  }

  /// Whether the shared user bitmap currently publishes `hash`.
  public func userCategoryEnabled(hash: UInt64) -> Bool {
    bitmap.enabled(hash: hash)
  }

  /// Start one recording. Kernel classes are named by count/accessor rather
  /// than an allocated array; user categories are already canonical hashes
  /// (`UserTraceEnableLayout.categoryHash`). The whole selection is validated
  /// before any visible state changes. Reference-count failure rolls back
  /// every user bit this attempt enabled, and kernel gate publication happens
  /// only after those operations can no longer fail.
  public mutating func start(
    kernelCount: Int,
    kernelKind: (Int) -> TraceKind?,
    userCount: Int,
    userHash: (Int) -> UInt64,
    gate: borrowing KernelTraceGate
  ) -> Result<TraceRecordingToken, TraceRecordingStartError> {
    guard freeCount != 0 else { return .failure(.capacity) }
    guard kernelCount >= 0, kernelCount <= Self.maximumKernelKinds,
      userCount >= 0, userCount <= Self.maximumUserCategories,
      kernelCount + userCount != 0
    else { return .failure(.invalidSelection) }

    var kernelMask: UInt16 = 0
    var kernelIndex = 0
    while kernelIndex < kernelCount {
      guard let kind = kernelKind(kernelIndex), kernelWireKind(kind) else {
        return .failure(.invalidSelection)
      }
      let bit = Self.kernelBit(kind)
      guard kernelMask & bit == 0 else { return .failure(.invalidSelection) }
      kernelMask |= bit
      let referenceIndex = Int(kind.rawValue)
      guard kernelReferences[referenceIndex] < UInt16.max else {
        return .failure(.referenceCapacity)
      }
      kernelIndex += 1
    }

    var hashes = InlineArray<16, UInt64>(repeating: 0)
    var userIndex = 0
    while userIndex < userCount {
      let hash = userHash(userIndex)
      var prior = 0
      while prior < userIndex {
        guard hashes[prior] != hash else { return .failure(.invalidSelection) }
        prior += 1
      }
      hashes[userIndex] = hash
      userIndex += 1
    }

    var enabledUsers = 0
    while enabledUsers < userCount {
      if !bitmap.enable(hash: hashes[enabledUsers]) {
        var rollback = 0
        while rollback < enabledUsers {
          _ = bitmap.disable(hash: hashes[rollback])
          rollback += 1
        }
        return .failure(.referenceCapacity)
      }
      enabledUsers += 1
    }

    var remainingKernelMask = kernelMask
    var kernelRaw = 1
    while kernelRaw <= Self.maximumKernelKinds {
      let bit = UInt16(1 << kernelRaw)
      if remainingKernelMask & bit != 0, let kind = TraceKind(rawValue: UInt8(kernelRaw)) {
        let referenceIndex = Int(kind.rawValue)
        let wasReferenced = kernelReferences[referenceIndex] != 0
        kernelReferences[referenceIndex] += 1
        if !wasReferenced { _ = gate.set(kind, enabled: true) }
        remainingKernelMask &= ~bit
      }
      kernelRaw += 1
    }

    freeCount -= 1
    let slotIndex = Int(freeSlots[freeCount])
    slots[slotIndex].active = true
    slots[slotIndex].kernelMask = kernelMask
    slots[slotIndex].userCount = UInt8(userCount)
    slots[slotIndex].userHashes = hashes
    activeCount += 1
    return .success(
      TraceRecordingToken(slot: slotIndex, generation: slots[slotIndex].generation))
  }

  /// Stop exactly the recording `token` names. False for a stale token or
  /// one that names no active recording. A successful stop disables a kernel
  /// class or user category only when this was its last active reference.
  @discardableResult
  public mutating func stop(
    _ token: TraceRecordingToken,
    gate: borrowing KernelTraceGate
  ) -> Bool {
    guard slots.indices.contains(token.slot) else { return false }
    let slotIndex = token.slot
    guard slots[slotIndex].active, slots[slotIndex].generation == token.generation else {
      return false
    }

    var mask = slots[slotIndex].kernelMask
    var kindRaw = 1
    while kindRaw <= Self.maximumKernelKinds {
      let bit = UInt16(1 << kindRaw)
      if mask & bit != 0, let kind = TraceKind(rawValue: UInt8(kindRaw)) {
        let referenceIndex = Int(kind.rawValue)
        kernelReferences[referenceIndex] -= 1
        if kernelReferences[referenceIndex] == 0 { _ = gate.set(kind, enabled: false) }
        mask &= ~bit
      }
      kindRaw += 1
    }

    var userIndex = 0
    while userIndex < Int(slots[slotIndex].userCount) {
      _ = bitmap.disable(hash: slots[slotIndex].userHashes[userIndex])
      userIndex += 1
    }

    slots[slotIndex].active = false
    slots[slotIndex].kernelMask = 0
    slots[slotIndex].userCount = 0
    slots[slotIndex].generation &+= 1
    if slots[slotIndex].generation == 0 { slots[slotIndex].generation = 1 }
    freeSlots[freeCount] = UInt16(slotIndex)
    freeCount += 1
    activeCount -= 1
    return true
  }

  /// Whether `token` currently names an active recording.
  public func active(_ token: TraceRecordingToken) -> Bool {
    slots.indices.contains(token.slot) && slots[token.slot].active
      && slots[token.slot].generation == token.generation
  }
}
