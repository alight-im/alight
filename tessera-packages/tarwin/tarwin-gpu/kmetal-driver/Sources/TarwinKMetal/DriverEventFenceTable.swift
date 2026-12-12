/// Caller-owned storage of the one Tarwin-fence export binding a driver event
/// can have. The slot is parallel to the event table's slot of the same
/// index; `eventRaw` repeats the exact generation-tagged ticket so a retired
/// event's binding can never become authority over a replacement object.
public struct KMetalDriverEventFenceSlot<Fence: KMetalEventFence> {
  internal var live = false
  internal var eventRaw: UInt64 = 0
  internal var signaled: UInt64 = 0
  internal var lost = false
  internal var fence: Fence?

  public init() {}

  internal var pristine: Bool {
    !live && eventRaw == 0 && signaled == 0 && !lost && fence == nil
  }
}

/// The result of binding the Tarwin fence of one shared event.
public enum KMetalDriverEventFenceBind: Equatable {
  /// The event is pinned, the fence was made at the event's current value,
  /// and future advancements can be published through this table.
  case bound
  /// The event ticket did not resolve to a live object of the event table.
  case unknownEvent
  /// The object reference is already closed; a new exported reference would
  /// be new admission, not drain of work admitted before close.
  case closedEvent
  /// This exact event generation already has its one fence binding. Further
  /// client handles are duplications of that fence, not second timelines.
  case alreadyExported
  /// The event's fixed use count is exhausted, so even the export pin could
  /// not be admitted. No fence factory ran and no binding state changed.
  case eventUseLimit
  /// The composition could not make the fence. The event pin was rolled
  /// back and no binding state was published.
  case fenceRefused
}

/// The result of publishing one event advancement to its exported fence.
public enum KMetalDriverEventFencePublication: Equatable {
  /// The fence accepted the exact new value.
  case advanced
  /// The fence had already accepted this value or a later one. As with the
  /// event itself, duplicate or backward publication is a successful no-op.
  case alreadyReached
  /// The event ticket did not resolve to a live object of the event table.
  case unknownEvent
  /// The live event has no export binding.
  case unexported
  /// The composition attempted to publish a value the driver event has not
  /// reached. That is corrupt evidence and no fence signal was attempted.
  case unreachedValue
  /// The fence refused this advancement, or had already refused an earlier
  /// one. Refusal is terminal for the binding: no later signal is attempted.
  case fenceLost
}

/// One combined CPU or device signal operation. `event` is the driver-event
/// transition; `fence` is present exactly when that transition advanced the
/// event and therefore had a fence publication edge to attempt.
public struct KMetalDriverEventFenceSignal: Equatable {
  public let event: KMetalEventSignal
  public let fence: KMetalDriverEventFencePublication?

  internal init(event: KMetalEventSignal, fence: KMetalDriverEventFencePublication?) {
    self.event = event
    self.fence = fence
  }
}

/// The exact state of one export binding, for diagnostics and drain
/// composition. `signaledValue` is the highest value positively accepted by
/// the fence, which can be behind the event after a refusal but never ahead
/// of it.
public struct KMetalDriverEventFenceState: Equatable {
  public let signaledValue: UInt64
  public let lost: Bool

  internal init(signaledValue: UInt64, lost: Bool) {
    self.signaledValue = signaledValue
    self.lost = lost
  }
}

/// Fixed parallel storage binding driver shared events to the Tarwin fences
/// they are exported as (Tarwin.md sections 22.2 and 22.9).
///
/// The table is indexed by the event slot itself, so binding, publication
/// and unbinding are direct generation-checked operations rather than scans
/// of live exports. One event generation has at most one binding: every
/// client handle is a rights-reduced duplicate of that one fence, never a
/// second fence whose value could diverge. Binding pins the event with
/// ``KMetalDriverEventTable/beginUse(_:)`` before the fence factory runs;
/// factory refusal rolls the pin back with no publication.
///
/// Publication never lets the fence run ahead of the event. A lower or
/// equal value is the same monotonic no-op the event uses, a value the
/// event has not reached is corrupt composition evidence, and a fence
/// refusal is terminal for the binding. Unbinding is deliberately strict:
/// the object must already be closed, every queue use except the export pin
/// must have drained, and the fence must either have accepted the event's
/// final value or already be lost. Only then may the composition close the
/// driver's fence handle and end the export pin. These rules keep an
/// exported wait from missing the final advancement of work admitted before
/// the event closed.
///
/// `Fence` is intentionally copyable value storage: the canonical Tarwin
/// fence wrapper is a copyable handle-plus-gate value. A family with a
/// noncopyable platform fence adapts it behind such a value rather than
/// making fixed object storage depend on move-only destruction behavior.
public struct KMetalDriverEventFenceTable<Fence: KMetalEventFence>: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<KMetalDriverEventFenceSlot<Fence>>
  /// Live export bindings, including lost bindings not yet positively closed.
  public private(set) var count = 0

  /// Take parallel export storage for `events`. The capacities must be the
  /// same so every event slot has exactly one possible export slot. Storage
  /// that has already held a binding is not pristine and cannot silently
  /// become another independent export table.
  // Invariant: the caller pins the slots for the lifetime of this value and
  // serializes every operation with the paired event table, exactly as it
  // does for queue admission and completion.
  public init?(
    slots: UnsafeMutableBufferPointer<KMetalDriverEventFenceSlot<Fence>>,
    events: borrowing KMetalDriverEventTable
  ) {
    guard !slots.isEmpty, slots.count == events.capacity else { return nil }
    for index in slots.indices where !slots[index].pristine { return nil }
    self.slots = slots
  }

  private func index(of event: KMetalDriverEvent, events: borrowing KMetalDriverEventTable) -> Int? {
    guard let index = events.eventIndex(of: event.raw), index < slots.count,
      slots[index].live, slots[index].eventRaw == event.raw
    else { return nil }
    return index
  }

  /// Bind the one fence of `event`. `makeFence` receives the event's exact
  /// current value and returns the driver-owned signaling fence made with
  /// that initial value, or nil when the kernel/object composition refused
  /// it. The factory runs before any binding is visible; refusal consumes
  /// neither the export slot nor the event pin.
  public mutating func bind(
    _ event: KMetalDriverEvent,
    events: inout KMetalDriverEventTable,
    makeFence: (UInt64) -> Fence?
  ) -> KMetalDriverEventFenceBind {
    guard let eventIndex = events.eventIndex(of: event.raw), eventIndex < slots.count
    else { return .unknownEvent }
    guard let state = events.state(of: event) else { return .unknownEvent }
    if state.closed { return .closedEvent }
    if slots[eventIndex].live { return .alreadyExported }
    // Closed and unknown events were excluded above; in this exact path a
    // refused pin can only be exhaustion of the event's fixed use count.
    guard events.beginUse(event) else { return .eventUseLimit }
    guard let value = events.signaledValue(of: event) else {
      _ = events.endUse(event)
      return .fenceRefused
    }
    guard let fence = makeFence(value) else {
      _ = events.endUse(event)
      return .fenceRefused
    }
    slots[eventIndex].live = true
    slots[eventIndex].eventRaw = event.raw
    slots[eventIndex].signaled = value
    slots[eventIndex].lost = false
    slots[eventIndex].fence = fence
    count += 1
    return .bound
  }

  /// Whether this exact event generation currently has an export binding.
  public func exported(
    _ event: KMetalDriverEvent, events: borrowing KMetalDriverEventTable
  ) -> Bool {
    index(of: event, events: events) != nil
  }

  /// The exact publication state of this exact event generation.
  public func state(
    of event: KMetalDriverEvent, events: borrowing KMetalDriverEventTable
  ) -> KMetalDriverEventFenceState? {
    guard let index = index(of: event, events: events) else { return nil }
    return KMetalDriverEventFenceState(
      signaledValue: slots[index].signaled, lost: slots[index].lost)
  }

  /// Access the driver-owned fence for composition operations such as
  /// duplicating a rights-reduced client handle. The closure runs under the
  /// same serialization as every signal and must not mutate the event or
  /// export table. It must not close or replace the driver-owned fence:
  /// ``unbind(_:events:close:)`` is the one close path. It cannot manufacture
  /// additional fence lifetime: client handles come from the kernel object's
  /// own duplication operation.
  public mutating func withFence<Result>(
    of event: KMetalDriverEvent,
    events: borrowing KMetalDriverEventTable,
    _ body: (inout Fence) -> Result
  ) -> Result? {
    guard let index = index(of: event, events: events), slots[index].fence != nil
    else { return nil }
    return body(&slots[index].fence!)
  }

  private static func publishReached(
    slots: UnsafeMutableBufferPointer<KMetalDriverEventFenceSlot<Fence>>,
    index: Int, value: UInt64
  ) -> KMetalDriverEventFencePublication {
    guard value > slots[index].signaled else { return .alreadyReached }
    if slots[index].lost { return .fenceLost }
    guard slots[index].fence != nil else { return .unexported }
    if slots[index].fence!.signal(value) {
      slots[index].signaled = value
      return .advanced
    }
    slots[index].lost = true
    return .fenceLost
  }

  /// Publish `value` to the fence of `event` after the event reached it.
  /// The value is checked against the paired event table first, so neither a
  /// stale device completion nor a future value fabricated by composition
  /// can become fence evidence.
  public mutating func publish(
    _ event: KMetalDriverEvent, value: UInt64,
    events: borrowing KMetalDriverEventTable
  ) -> KMetalDriverEventFencePublication {
    guard events.eventIndex(of: event.raw) != nil else { return .unknownEvent }
    guard let index = index(of: event, events: events) else { return .unexported }
    guard let current = events.signaledValue(of: event), value <= current
    else { return .unreachedValue }
    return Self.publishReached(slots: slots, index: index, value: value)
  }

  /// Signal the paired event and, when that signal advanced it, publish the
  /// same advancement to its export binding. The fence edge runs after the
  /// event value is published but before the first listener notification of
  /// that value, matching the fence's own rule that its coherent value is
  /// visible before its waiters wake. A listener can therefore never observe
  /// the driver event advanced while the exported fence still necessarily
  /// shows the preceding value. The fence publication edge is reported
  /// separately rather than being hidden inside the event answer.
  public mutating func signal(
    _ event: KMetalDriverEvent, value: UInt64,
    events: inout KMetalDriverEventTable,
    fire: (KMetalEventNotification) -> Void
  ) -> KMetalDriverEventFenceSignal {
    // The tables are serialized as one composition, so this resolution stays
    // exact through the signal operation. Resolving first also means the
    // pre-listener hook only touches export storage; it never borrows the
    // event table while that table is being mutated.
    let exportIndex = index(of: event, events: events)
    let exportSlots = slots
    var publication: KMetalDriverEventFencePublication?
    let eventSignal = events.signal(
      event, value: value,
      beforeListeners: { reached in
        if let exportIndex {
          publication = Self.publishReached(slots: exportSlots, index: exportIndex, value: reached)
        } else {
          publication = .unexported
        }
      }, fire: fire)
    guard eventSignal == .advanced else {
      return KMetalDriverEventFenceSignal(event: eventSignal, fence: nil)
    }
    return KMetalDriverEventFenceSignal(event: eventSignal, fence: publication)
  }

  /// End this exact export binding after the event's final value is already
  /// visible through the fence (or the fence is terminally lost). `close`
  /// performs the composition's positive close of the driver-owned fence
  /// handle and returns false when that close did not complete; in that case
  /// the binding, event pin and fence value remain exactly live for retry.
  /// A true close consumes the binding and ends the event pin exactly once.
  ///
  /// The drain preconditions are semantic, not convenience: an open event
  /// can still accept CPU writes, and every other use is a queue operation
  /// that may still produce a signal. `uses == 1` is therefore required —
  /// that one use is the export binding itself. Unbinding earlier would
  /// strand waiters on the exported fence, so this method refuses rather
  /// than treating close as teardown authority.
  public mutating func unbind(
    _ event: KMetalDriverEvent,
    events: inout KMetalDriverEventTable,
    close: (inout Fence) -> Bool
  ) -> Bool {
    guard let index = index(of: event, events: events),
      let state = events.state(of: event), state.closed, state.uses == 1,
      slots[index].lost || slots[index].signaled == state.value,
      slots[index].fence != nil
    else { return false }
    if close(&slots[index].fence!) {
      slots[index] = KMetalDriverEventFenceSlot<Fence>()
      count -= 1
      // The pin was taken before publication and the exact live object is
      // still resolved above, so this end is the matching exactly-once use.
      // If memory corruption made it fail, do not restore a closed fence as
      // a signaling path; the binding is already honestly gone.
      _ = events.endUse(event)
      return true
    }
    return false
  }
}
