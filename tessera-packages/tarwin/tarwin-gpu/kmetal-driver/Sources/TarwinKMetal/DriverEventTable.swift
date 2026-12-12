/// A driver-owned shared-event object (Tarwin.md sections 22.2 and 22.9).
///
/// The value is the timeline identity used in ``KMetalTimelinePoint`` when
/// queue operations name this event. It is generation tagged, so a stale
/// queue operation can never name a later object that reuses the same slot.
public struct KMetalDriverEvent: Equatable {
  internal let raw: UInt64

  /// The opaque driver-local timeline identity carried by queue operations.
  /// It is not a client handle: admission still has to resolve it in this
  /// table and validate the caller's rights before recording work.
  public var timelineIdentity: UInt64 { raw }
}

/// One registered one-shot notification of a shared event.
public struct KMetalEventListener: Equatable {
  internal let raw: UInt64
}

/// The notification facts for a listener whose target the event reached.
/// The listener registration is consumed before this value is delivered, so
/// every registration fires at most once.
public struct KMetalEventNotification: Equatable {
  public let listener: KMetalEventListener
  public let event: KMetalDriverEvent
  public let target: UInt64
  public let value: UInt64

  internal init(
    listener: KMetalEventListener, event: KMetalDriverEvent,
    target: UInt64, value: UInt64
  ) {
    self.listener = listener
    self.event = event
    self.target = target
    self.value = value
  }
}

/// The result of registering a one-shot event notification.
public enum KMetalEventNotifyResult: Equatable {
  /// The target was not reached and the fixed registration now exists.
  case registered(KMetalEventListener)
  /// The event had already reached the target. Nothing was registered; the
  /// caller delivers the notification immediately, exactly as a signal does.
  case alreadyReached
  /// The event ticket did not resolve to a live object of this table.
  case unknownEvent
  /// The object reference has closed; no new notification can be admitted.
  case closedEvent
  /// Every caller-owned notification slot was in use.
  case capacityFull
}

/// The result of publishing one CPU or device signal.
public enum KMetalEventSignal: Equatable {
  /// The timeline advanced to the requested value.
  case advanced
  /// The timeline was already at or beyond the requested value and therefore
  /// did not move. Signals never decrease an event, on the CPU or the device.
  case alreadyReached
  /// The event ticket did not resolve to a live object of this table.
  case unknownEvent
}

/// The exact live state of one shared event, for diagnostics and family
/// composition. `closed` means the last object reference ended; already
/// admitted device operations may still be draining behind the object.
public struct KMetalDriverEventState: Equatable {
  public let value: UInt64
  public let closed: Bool
  public let uses: UInt32
  public let listeners: UInt32

  internal init(value: UInt64, closed: Bool, uses: UInt32, listeners: UInt32) {
    self.value = value
    self.closed = closed
    self.uses = uses
    self.listeners = listeners
  }
}

/// Caller-owned storage of one shared-event object.
public struct KMetalDriverEventSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = -1
  internal var live = false
  internal var closed = false
  internal var value: UInt64 = 0
  internal var uses: UInt32 = 0
  internal var listeners: UInt32 = 0
  /// The event's intrusive registration list, in admission order. Keeping
  /// the list with the event is what lets a signal visit only registrations
  /// whose target this signal can satisfy, never registrations of unrelated
  /// events in the same fixed storage.
  internal var listenerHead: Int32 = -1
  internal var listenerTail: Int32 = -1

  public init() {}
}

/// Caller-owned storage of one one-shot notification registration.
public struct KMetalEventListenerSlot {
  internal var generation: UInt64 = 0
  internal var nextFree: Int32 = -1
  internal var live = false
  internal var eventIndex: Int32 = -1
  internal var eventGeneration: UInt64 = 0
  internal var target: UInt64 = 0
  /// Links of the owning event's intrusive registration list. They are
  /// storage indexes, never tickets, and are meaningful only while `live`.
  internal var previousForEvent: Int32 = -1
  internal var nextForEvent: Int32 = -1

  public init() {}
}

private let kMetalDriverEventIndexBits: UInt64 = 20
private let kMetalDriverEventIndexMask: UInt64 = (1 << 20) - 1
private let kMetalDriverEventMaximumGeneration: UInt64 = (1 << 44) - 1

private func kMetalDriverEventTicket(index: Int, generation: UInt64) -> UInt64 {
  generation << kMetalDriverEventIndexBits | UInt64(index)
}

private func kMetalDriverEventUnpack(_ raw: UInt64) -> (index: Int, generation: UInt64) {
  (
    index: Int(raw & kMetalDriverEventIndexMask),
    generation: raw >> kMetalDriverEventIndexBits
  )
}

/// The shared-event objects of one driver service.
///
/// A KMetal shared event is one monotonically advancing 64-bit timeline.
/// CPU writes and device queue signals use the same rule: a value below or
/// equal to the current value leaves the timeline unchanged, never moves it
/// backwards, and is not an error. Waits and one-shot notifications compare
/// only `current >= target`. That is the behavior of KMetal's driver-event
/// contract and what makes the object exportable as a Tarwin fence.
///
/// The table is fixed storage and performs no allocation. Event slots and
/// notification slots are both caller owned, generation tagged and directly
/// resolved. All use is serialized with the driver's queue admission and
/// completion paths; the table does not hide a lock. Queue operations use
/// ``beginUse`` when their submission is
/// admitted and ``endUse`` when the execution owner retires the operation;
/// `close` ends admission of new operations and listeners immediately while
/// the object drains behind positive uses. This mirrors the execution
/// engine's own rule that timeline identity must be exact and monotonic
/// before work is recorded. Rights over an exported Tarwin fence are a
/// handle property of the kernel object; this table deliberately does not
/// duplicate that check.
public struct KMetalDriverEventTable: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<KMetalDriverEventSlot>
  private let listeners: UnsafeMutableBufferPointer<KMetalEventListenerSlot>
  private var freeHead: Int32 = -1
  private var freeListenerHead: Int32 = -1
  /// Live event objects, including closed objects still draining.
  public private(set) var count = 0
  /// Live one-shot notification registrations.
  public private(set) var listenerCount = 0

  /// Take caller-owned event and notification storage. Every slot must start
  /// pristine; the table itself installs the first generation and free-list
  /// links. Both capacities are nonzero and at most the ticket index width.
  public init?(
    slots: UnsafeMutableBufferPointer<KMetalDriverEventSlot>,
    listeners: UnsafeMutableBufferPointer<KMetalEventListenerSlot>
  ) {
    guard !slots.isEmpty, slots.count <= 1 << 20,
      !listeners.isEmpty, listeners.count <= 1 << 20
    else { return nil }
    for index in slots.indices {
      if slots[index].generation != 0 || slots[index].live || slots[index].closed
        || slots[index].uses != 0 || slots[index].listeners != 0
      {
        return nil
      }
    }
    for index in listeners.indices {
      if listeners[index].generation != 0 || listeners[index].live {
        return nil
      }
    }
    for index in slots.indices {
      slots[index].generation = 1
      slots[index].nextFree = index + 1 == slots.count ? -1 : Int32(index + 1)
    }
    for index in listeners.indices {
      listeners[index].generation = 1
      listeners[index].nextFree = index + 1 == listeners.count ? -1 : Int32(index + 1)
    }
    self.slots = slots
    self.listeners = listeners
    freeHead = 0
    freeListenerHead = 0
  }

  func eventIndex(of raw: UInt64) -> Int? {
    let unpacked = kMetalDriverEventUnpack(raw)
    guard unpacked.index < slots.count, slots[unpacked.index].live,
      slots[unpacked.index].generation == unpacked.generation
    else { return nil }
    return unpacked.index
  }

  private func listenerIndex(of raw: UInt64) -> Int? {
    let unpacked = kMetalDriverEventUnpack(raw)
    guard unpacked.index < listeners.count, listeners[unpacked.index].live,
      listeners[unpacked.index].generation == unpacked.generation
    else { return nil }
    return unpacked.index
  }

  /// Events in one table generation occupy direct fixed slots. Export tables
  /// parallel this storage so binding lookup is direct rather than a scan.
  var capacity: Int { slots.count }

  private func ticket(forEvent index: Int) -> KMetalDriverEvent {
    KMetalDriverEvent(raw: kMetalDriverEventTicket(index: index, generation: slots[index].generation))
  }

  private func ticket(forListener index: Int) -> KMetalEventListener {
    KMetalEventListener(
      raw: kMetalDriverEventTicket(index: index, generation: listeners[index].generation))
  }

  /// Create a fresh shared event. KMetal shared events start at zero.
  public mutating func create() -> KMetalDriverEvent? {
    guard freeHead >= 0 else { return nil }
    let index = Int(freeHead)
    freeHead = slots[index].nextFree
    slots[index].live = true
    slots[index].closed = false
    slots[index].value = 0
    slots[index].uses = 0
    slots[index].listeners = 0
    slots[index].listenerHead = -1
    slots[index].listenerTail = -1
    count += 1
    return ticket(forEvent: index)
  }

  /// Resolve the exact live event state, including a closed object that is
  /// still draining behind admitted queue operations or listeners.
  public func state(of event: KMetalDriverEvent) -> KMetalDriverEventState? {
    guard let index = eventIndex(of: event.raw) else { return nil }
    return KMetalDriverEventState(
      value: slots[index].value, closed: slots[index].closed,
      uses: slots[index].uses, listeners: slots[index].listeners)
  }

  /// The current monotonically advancing value of an exact live event.
  public func signaledValue(of event: KMetalDriverEvent) -> UInt64? {
    guard let index = eventIndex(of: event.raw) else { return nil }
    return slots[index].value
  }

  /// Whether an exact live event has reached `value`. Already admitted queue
  /// waits keep this truthful while their object reference is closed and the
  /// execution owner drains them.
  public func reached(_ event: KMetalDriverEvent, value: UInt64) -> Bool {
    guard let index = eventIndex(of: event.raw) else { return false }
    return slots[index].value >= value
  }

  /// Resolve a queue-operation timeline identity to an event ticket.
  /// Resolution is exact ticket identity, never index similarity.
  public func event(forTimelineIdentity identity: UInt64) -> KMetalDriverEvent? {
    guard eventIndex(of: identity) != nil else { return nil }
    return KMetalDriverEvent(raw: identity)
  }

  /// Admit one queue operation's use of the object. The caller has already
  /// validated the operation's rights over the object or its exported fence;
  /// this pin is the object-lifetime half of that admission. Closed objects
  /// admit no new work, even if old work is still draining.
  public mutating func beginUse(_ event: KMetalDriverEvent) -> Bool {
    guard let index = eventIndex(of: event.raw), !slots[index].closed,
      slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  /// Admit a queue operation directly from its timeline identity.
  public mutating func beginUse(timelineIdentity identity: UInt64) -> Bool {
    guard let index = eventIndex(of: identity), !slots[index].closed,
      slots[index].uses != .max
    else { return false }
    slots[index].uses += 1
    return true
  }

  /// End exactly one use admitted by ``beginUse``. Ending a stale ticket or
  /// ending more times than admission succeeded is refused rather than
  /// balanced against another generation of the slot.
  public mutating func endUse(_ event: KMetalDriverEvent) -> Bool {
    guard let index = eventIndex(of: event.raw), slots[index].uses != 0 else { return false }
    slots[index].uses -= 1
    return true
  }

  /// End a queue operation use directly from its timeline identity.
  public mutating func endUse(timelineIdentity identity: UInt64) -> Bool {
    guard let index = eventIndex(of: identity), slots[index].uses != 0 else { return false }
    slots[index].uses -= 1
    return true
  }

  /// Remove one live registration from its event's intrusive list. The
  /// registration still owns its slot after unlinking; callers retire that
  /// slot separately so ticket generation and table counts change exactly
  /// once. Event/generation identity is repeated before the head or tail is
  /// mutated: a stale listener generation must never become authority over a
  /// later object in the same event slot.
  private mutating func unlinkListener(at index: Int) {
    let eventIndex = Int(listeners[index].eventIndex)
    guard eventIndex >= 0, eventIndex < slots.count, slots[eventIndex].live,
      slots[eventIndex].generation == listeners[index].eventGeneration
    else {
      listeners[index].previousForEvent = -1
      listeners[index].nextForEvent = -1
      return
    }
    let previous = listeners[index].previousForEvent
    let next = listeners[index].nextForEvent
    if previous >= 0, Int(previous) < listeners.count {
      listeners[Int(previous)].nextForEvent = next
    } else {
      slots[eventIndex].listenerHead = next
    }
    if next >= 0, Int(next) < listeners.count {
      listeners[Int(next)].previousForEvent = previous
    } else {
      slots[eventIndex].listenerTail = previous
    }
    listeners[index].previousForEvent = -1
    listeners[index].nextForEvent = -1
  }

  /// Publish a CPU or device signal. The signal monotonicity rule is the
  /// same for both sources. Every one-shot listener whose target the new
  /// value reaches is consumed before `fire` is invoked, and `fire` receives
  /// a payload whose listener ticket is already stale; a listener therefore
  /// cannot be canceled or fired twice after delivery begins. `fire` runs in
  /// the serialized signaling operation and must not mutate this table; the
  /// adapter publishes the payload to the listener's own queue or waiter.
  public mutating func signal(
    _ event: KMetalDriverEvent, value: UInt64,
    fire: (KMetalEventNotification) -> Void
  ) -> KMetalEventSignal {
    signal(event, value: value, beforeListeners: { _ in }, fire: fire)
  }

  /// Publish a signal whose composition has one export edge to make visible
  /// before listener delivery. The event value itself is the first mutation;
  /// `beforeListeners` then runs exactly once, before the first registration
  /// of that value is consumed. This gives a composition whose exported form
  /// of the same timeline has its own release/wake ordering — a Tarwin fence
  /// in particular — one place to publish that form before an event listener
  /// can run. The hook is part of the same serialized operation and, like
  /// `fire`, must not mutate this table.
  mutating func signal(
    _ event: KMetalDriverEvent, value: UInt64,
    beforeListeners: (UInt64) -> Void,
    fire: (KMetalEventNotification) -> Void
  ) -> KMetalEventSignal {
    guard let index = eventIndex(of: event.raw) else { return .unknownEvent }
    guard value > slots[index].value else { return .alreadyReached }
    slots[index].value = value
    let eventTicket = ticket(forEvent: index)
    beforeListeners(value)

    // Consume matching registrations first, following only this event's
    // intrusive list. Unrelated listeners therefore cannot make a signal
    // linear in the table's whole fixed capacity. Reusing a freed listener
    // slot inside `fire` cannot produce a missed notification: registration
    // at the already reached value answers `.alreadyReached` instead.
    var listenerPosition = slots[index].listenerHead
    var remaining = slots[index].listeners
    while listenerPosition >= 0, remaining != 0 {
      remaining -= 1
      let listenerIndex = Int(listenerPosition)
      guard listenerIndex < listeners.count, listeners[listenerIndex].live,
        listeners[listenerIndex].eventIndex == Int32(index),
        listeners[listenerIndex].eventGeneration == slots[index].generation
      else { break }
      listenerPosition = listeners[listenerIndex].nextForEvent
      guard listeners[listenerIndex].target <= value else { continue }
      let listenerTicket = ticket(forListener: listenerIndex)
      let target = listeners[listenerIndex].target
      unlinkListener(at: listenerIndex)
      retireListener(at: listenerIndex)
      if slots[index].listeners != 0 { slots[index].listeners -= 1 }
      listenerCount -= 1
      fire(
        KMetalEventNotification(
          listener: listenerTicket, event: eventTicket,
          target: target, value: value))
    }
    return .advanced
  }

  /// Register a one-shot notification at `target`. Registration is fixed
  /// storage because a driver cannot allocate a listener list while a device
  /// completion path is signaling. A target already reached is reported
  /// without consuming storage; the adapter delivers it immediately.
  public mutating func notify(
    _ event: KMetalDriverEvent, target: UInt64
  ) -> KMetalEventNotifyResult {
    guard let index = eventIndex(of: event.raw) else { return .unknownEvent }
    if slots[index].closed { return .closedEvent }
    if slots[index].value >= target { return .alreadyReached }
    guard freeListenerHead >= 0, slots[index].listeners != .max else { return .capacityFull }
    let listenerIndex = Int(freeListenerHead)
    freeListenerHead = listeners[listenerIndex].nextFree
    listeners[listenerIndex].live = true
    listeners[listenerIndex].eventIndex = Int32(index)
    listeners[listenerIndex].eventGeneration = slots[index].generation
    listeners[listenerIndex].target = target
    listeners[listenerIndex].previousForEvent = slots[index].listenerTail
    listeners[listenerIndex].nextForEvent = -1
    if slots[index].listenerTail >= 0 {
      listeners[Int(slots[index].listenerTail)].nextForEvent = Int32(listenerIndex)
    } else {
      slots[index].listenerHead = Int32(listenerIndex)
    }
    slots[index].listenerTail = Int32(listenerIndex)
    slots[index].listeners += 1
    listenerCount += 1
    return .registered(ticket(forListener: listenerIndex))
  }

  private mutating func retireListener(at index: Int) {
    let generation = listeners[index].generation
    listeners[index] = KMetalEventListenerSlot()
    if generation < kMetalDriverEventMaximumGeneration {
      listeners[index].generation = generation + 1
      listeners[index].nextFree = freeListenerHead
      freeListenerHead = Int32(index)
    } else {
      listeners[index].generation = generation
      listeners[index].nextFree = -1
    }
  }

  /// Cancel a registration whose target has not fired. This is the timeout
  /// path of a synchronous wait: canceling exactly once removes the fixed
  /// registration before a later signal can consume it. False means the
  /// ticket was stale or the notification had already been consumed.
  public mutating func cancel(_ listener: KMetalEventListener) -> Bool {
    guard let index = listenerIndex(of: listener.raw) else { return false }
    let eventIndex = Int(listeners[index].eventIndex)
    unlinkListener(at: index)
    if eventIndex >= 0, eventIndex < slots.count, slots[eventIndex].live,
      slots[eventIndex].generation == listeners[index].eventGeneration,
      slots[eventIndex].listeners != 0
    {
      slots[eventIndex].listeners -= 1
    }
    retireListener(at: index)
    listenerCount -= 1
    return true
  }

  /// Close the last object reference. The timeline remains live for already
  /// admitted operations and listeners, but no new use or notification can
  /// be admitted. Closing is exactly-once.
  public mutating func close(_ event: KMetalDriverEvent) -> Bool {
    guard let index = eventIndex(of: event.raw), !slots[index].closed else { return false }
    slots[index].closed = true
    return true
  }

  /// Retire a closed object after every queue use and notification has ended
  /// and the caller positively proves the execution owner's references are
  /// drained. With ``KMetalExecutionEngine`` that proof is the exact
  /// `releaseTimeline` call for this event's identity, made only after the
  /// operation pins above are already zero. Retirement is refused, never
  /// merely deferred inside the table,
  /// when any use remains or the proof is absent. Reuse receives a new
  /// generation, so stale queue identities cannot address the new object.
  public mutating func retire(
    _ event: KMetalDriverEvent, drained: () -> Bool
  ) -> Bool {
    guard let index = eventIndex(of: event.raw), slots[index].closed,
      slots[index].uses == 0, slots[index].listeners == 0,
      drained()
    else { return false }
    let generation = slots[index].generation
    slots[index] = KMetalDriverEventSlot()
    if generation < kMetalDriverEventMaximumGeneration {
      slots[index].generation = generation + 1
      slots[index].nextFree = freeHead
      freeHead = Int32(index)
    } else {
      slots[index].generation = generation
      slots[index].nextFree = -1
    }
    count -= 1
    return true
  }
}
