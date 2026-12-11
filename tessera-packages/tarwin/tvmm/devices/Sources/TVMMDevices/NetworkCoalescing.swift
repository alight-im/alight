/// virtio-net notification-coalescing parameters (virtio 1.3 §5.1.6.5.9).
/// Either member being zero is virtio's unmoderated state: completion of
/// every packet meets the notification condition. With both nonzero the
/// condition is the earlier of `maxPackets` completions and `maxMicroseconds`
/// elapsed from the first completion of the group.
public struct VirtioNetworkCoalescingParameters: Equatable, Sendable {
  public var maxPackets: UInt32
  public var maxMicroseconds: UInt32

  public init(maxPackets: UInt32 = 0, maxMicroseconds: UInt32 = 0) {
    self.maxPackets = maxPackets
    self.maxMicroseconds = maxMicroseconds
  }

  public var moderated: Bool { maxPackets != 0 && maxMicroseconds != 0 }

  var wireBytes: [UInt8] { bytesLE32(maxPackets) + bytesLE32(maxMicroseconds) }

  init?(wireBytes: [UInt8]) {
    guard wireBytes.count == 8 else { return nil }
    maxPackets = le32(wireBytes[0..<4])
    maxMicroseconds = le32(wireBytes[4..<8])
  }
}

/// The mutable counting half of one transmit or receive virtqueue's
/// coalescing moderation. The type is deliberately clock-free: callers hand
/// each completion or timer observation a monotonic microsecond count, so the
/// device model remains deterministic and independent of any host runtime.
/// Wrapping arithmetic is used only for the elapsed-time comparison; the
/// architectural range is the 32-bit microsecond parameter.
struct VirtioNetworkCoalescingState: Equatable, Sendable {
  private(set) var parameters = VirtioNetworkCoalescingParameters()
  private var countedPackets: UInt32 = 0
  private var firstPacketMicroseconds: UInt64 = 0
  /// The used index the ring had before the first completion of this group.
  /// A deferred timer notification is judged against the whole interval
  /// from that index to the ring's present index, exactly as the series of
  /// suppressed publications would have been judged one by one.
  private var groupStartUsedIndex: UInt16?
  private var pendingStartUsedIndex: UInt16?
  /// Packed-ring publication identities in the current or pending group.
  /// Each key is the descriptor position in its low fifteen bits and the
  /// pass wrap in bit fifteen, the same encoding as packed event
  /// suppression. Split-ring callers pass no keys and continue to use the
  /// monotonic publication interval above.
  private var groupCompletionKeys: Set<UInt16> = []
  private var pendingCompletionKeys: Set<UInt16> = []
  private var lastNotificationCompletionKeys: [UInt16] = []
  private var counting = false
  /// A parameter change found that already completed packets meet the new
  /// condition. The pure device model has no interrupt controller of its own,
  /// so this condition is held until the next completion or explicit timer
  /// service reports it. Holding it does not delay or reorder packet data.
  private var conditionPending = false

  private func elapsed(_ parameters: VirtioNetworkCoalescingParameters, now: UInt64) -> Bool {
    now &- firstPacketMicroseconds >= UInt64(parameters.maxMicroseconds)
  }

  private mutating func clearCount() {
    countedPackets = 0
    firstPacketMicroseconds = 0
    groupStartUsedIndex = nil
    groupCompletionKeys = []
    counting = false
  }

  /// The publication interval's start when a timer or parameter-change
  /// notification is due. Nil cannot occur for a met group, but is kept out
  /// of the boolean service answer so the transport can be conservative if
  /// state machine composition changes above it.
  var notificationStartUsedIndex: UInt16? {
    conditionPending ? pendingStartUsedIndex : groupStartUsedIndex
  }

  /// A parameter change made already completed work satisfy the new
  /// notification condition. The transport still owns the interrupt edge, so
  /// this bit is reported through control processing and consumed by explicit
  /// timer service or the next packet completion.
  var notificationPending: Bool { conditionPending }

  /// Packed publication identities covered by the most recent met
  /// notification condition. Timer service and packet completion both
  /// report through this property after their boolean answer. The array is
  /// empty for split rings, whose exact interval evidence is represented
  /// by `notificationStartUsedIndex` instead.
  var notificationCompletionKeys: [UInt16] { lastNotificationCompletionKeys }

  mutating func reset() {
    parameters = VirtioNetworkCoalescingParameters()
    clearCount()
    conditionPending = false
    pendingStartUsedIndex = nil
    pendingCompletionKeys = []
    lastNotificationCompletionKeys = []
  }

  /// Replace the parameters without restarting an incomplete group. virtio's
  /// count starts at the first packet, not at the control command; a stricter
  /// command therefore looks at the completions already counted. When those
  /// completions already meet the new condition the notification is pending,
  /// while a looser command simply lets the same group continue under the new
  /// limits. An unmoderated command has no group to continue.
  mutating func setParameters(
    _ next: VirtioNetworkCoalescingParameters, nowMicroseconds: UInt64
  ) {
    let completedWorkIsVisible = counting && countedPackets != 0
    let alreadyMet = completedWorkIsVisible
      && (!next.moderated || countedPackets >= next.maxPackets
        || elapsed(next, now: nowMicroseconds))
    parameters = next
    if alreadyMet {
      pendingStartUsedIndex = groupStartUsedIndex
      pendingCompletionKeys = groupCompletionKeys
      clearCount()
      conditionPending = true
    } else if !next.moderated {
      clearCount()
    }
  }

  /// Record one completed packet and answer whether its notification
  /// condition is met. The answer is independent of driver interrupt
  /// suppression: suppression decides whether an interrupt is generated, not
  /// whether the group ended, so a met condition always starts a new group.
  mutating func completePacket(
    nowMicroseconds: UInt64, usedIndex: UInt16, completionKeys: [UInt16] = []
  ) -> Bool {
    // A parameter-change edge belongs to work completed before this packet.
    // Reporting it must not swallow the packet itself: after virtio's met
    // condition the next packet starts the next group, and this is that next
    // packet. One interrupt can cover both pieces of completion evidence.
    let parameterChangeDue = conditionPending
    let parameterKeys = parameterChangeDue ? pendingCompletionKeys : []
    if parameterChangeDue {
      conditionPending = false
      pendingStartUsedIndex = nil
      pendingCompletionKeys = []
      clearCount()
    }
    guard parameters.moderated else {
      clearCount()
      lastNotificationCompletionKeys = Array(parameterKeys.union(completionKeys))
      return true
    }
    if !counting {
      counting = true
      firstPacketMicroseconds = nowMicroseconds
      groupStartUsedIndex = usedIndex
      groupCompletionKeys = []
      countedPackets = 0
    }
    countedPackets &+= 1
    groupCompletionKeys.formUnion(completionKeys)
    guard countedPackets >= parameters.maxPackets
      || elapsed(parameters, now: nowMicroseconds)
    else {
      lastNotificationCompletionKeys = Array(parameterKeys)
      return parameterChangeDue
    }
    lastNotificationCompletionKeys = Array(parameterKeys.union(groupCompletionKeys))
    clearCount()
    return true
  }

  /// Service a timer observation. Timer service is explicit because this
  /// package models device-visible state, not a host scheduler: a transport
  /// calls it when its moderation clock fires, and may also call it from its
  /// ordinary device loop. The answer consumes the pending or expired group
  /// exactly as a completion does; no timer interrupt is generated while the
  /// group is still incomplete.
  mutating func serviceTimer(nowMicroseconds: UInt64) -> Bool {
    if conditionPending {
      conditionPending = false
      pendingStartUsedIndex = nil
      lastNotificationCompletionKeys = Array(pendingCompletionKeys)
      pendingCompletionKeys = []
      return true
    }
    guard counting, parameters.moderated, elapsed(parameters, now: nowMicroseconds)
    else {
      lastNotificationCompletionKeys = []
      return false
    }
    lastNotificationCompletionKeys = Array(groupCompletionKeys)
    clearCount()
    return true
  }

  /// Testing and transport diagnostics may need to know whether a timer is
  /// worth arming; they never need the counter itself.
  var timerArmed: Bool { counting && parameters.moderated }

  /// The monotonic microsecond count at which the current group's time half
  /// expires. Addition wraps with the same monotonic-clock domain as the
  /// elapsed comparison; equality is expiry.
  var timerDeadlineMicroseconds: UInt64? {
    guard timerArmed else { return nil }
    return firstPacketMicroseconds &+ UInt64(parameters.maxMicroseconds)
  }
}
