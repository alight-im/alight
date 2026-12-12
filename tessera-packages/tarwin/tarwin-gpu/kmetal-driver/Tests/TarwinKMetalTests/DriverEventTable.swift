import TarwinKMetal
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func driverEventNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func withDriverEvents(
  eventCapacity: Int = 4,
  listenerCapacity: Int = 4,
  _ body: (inout KMetalDriverEventTable) -> Void
) {
  var eventSlots = [KMetalDriverEventSlot](
    repeating: KMetalDriverEventSlot(), count: eventCapacity)
  var listenerSlots = [KMetalEventListenerSlot](
    repeating: KMetalEventListenerSlot(), count: listenerCapacity)
  eventSlots.withUnsafeMutableBufferPointer { eventSlots in
    listenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
      guard var table = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots)
      else { return XCTFail("driver event table rejected pristine storage") }
      body(&table)
    }
  }
}

/// Measure repeated notify+signal rounds while unrelated one-shot listeners
/// remain live on another event. The returned value is the fastest batch
/// cost, matching the scale benchmarks' use of minima to reject noisy
/// outliers rather than reward them.
private func driverEventSignalCost(unrelatedListeners: Int) -> UInt64? {
  let iterations = 1_200
  let batch = 200
  var eventSlots = [KMetalDriverEventSlot](repeating: KMetalDriverEventSlot(), count: 2)
  var listenerSlots = [KMetalEventListenerSlot](
    repeating: KMetalEventListenerSlot(), count: unrelatedListeners + 1)
  var best: UInt64?
  eventSlots.withUnsafeMutableBufferPointer { eventSlots in
    listenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
      guard var table = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots),
        let signaled = table.create(), let unrelated = table.create()
      else { return }
      for _ in 0..<unrelatedListeners {
        guard case .registered = table.notify(unrelated, target: .max) else { return }
      }
      var value: UInt64 = 0
      for _ in 0..<(iterations / batch) {
        let start = driverEventNanoseconds()
        for _ in 0..<batch {
          value += 1
          guard case .registered = table.notify(signaled, target: value) else { return }
          var fired = 0
          guard table.signal(signaled, value: value, fire: { _ in fired += 1 }) == .advanced,
            fired == 1
          else { return }
        }
        let elapsed = driverEventNanoseconds() - start
        best = min(best ?? .max, elapsed)
      }
    }
  }
  return best
}

/// CPU-visible shared-event timelines: monotonic values, one-shot listeners,
/// cancellation for timed waits and generation-exact object draining.
final class KMetalDriverEventTableTests: XCTestCase {
  func testSharedEventSignalsNeverMoveTheTimelineBackward() {
    withDriverEvents { events in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertEqual(events.signaledValue(of: event), 0)
      XCTAssertTrue(events.reached(event, value: 0))
      XCTAssertFalse(events.reached(event, value: 1))
      XCTAssertEqual(events.count, 1)

      XCTAssertEqual(events.signal(event, value: 42, fire: { _ in }), .advanced)
      XCTAssertEqual(events.signaledValue(of: event), 42)
      XCTAssertEqual(events.signal(event, value: 41, fire: { _ in }), .alreadyReached)
      XCTAssertEqual(events.signal(event, value: 42, fire: { _ in }), .alreadyReached)
      XCTAssertEqual(events.signaledValue(of: event), 42)
      XCTAssertTrue(events.reached(event, value: 42))
      XCTAssertFalse(events.reached(event, value: 43))
      XCTAssertEqual(events.signal(event, value: 43, fire: { _ in }), .advanced)
      XCTAssertEqual(events.signaledValue(of: event), 43)

      XCTAssertTrue(events.close(event))
      XCTAssertTrue(events.retire(event, drained: { true }))
      XCTAssertNil(events.signaledValue(of: event))
      XCTAssertFalse(events.reached(event, value: 0))
    }
  }

  func testNotificationsFireExactlyOnceInValueOrder() {
    withDriverEvents(listenerCapacity: 3) { events in
      guard let event = events.create() else { return XCTFail() }
      var registrations: [KMetalEventListener] = []
      for target in [UInt64(9), 5, 12] {
        guard case .registered(let listener) = events.notify(event, target: target)
        else { return XCTFail("unreached notification refused") }
        registrations.append(listener)
      }
      XCTAssertEqual(events.listenerCount, 3)
      XCTAssertEqual(events.state(of: event)?.listeners, 3)
      XCTAssertEqual(events.notify(event, target: 0), .alreadyReached)
      XCTAssertEqual(events.listenerCount, 3, "a reached target consumed fixed storage")

      var fired: [KMetalEventNotification] = []
      XCTAssertEqual(events.signal(event, value: 8, fire: { fired.append($0) }), .advanced)
      XCTAssertEqual(fired.map(\.target), [5])
      XCTAssertEqual(fired.map(\.value), [8])
      XCTAssertEqual(fired[0].listener, registrations[1])
      XCTAssertEqual(events.listenerCount, 2)
      XCTAssertFalse(events.cancel(registrations[1]), "a fired listener remained cancelable")

      XCTAssertEqual(events.signal(event, value: 12, fire: { fired.append($0) }), .advanced)
      XCTAssertEqual(fired.map(\.target), [5, 9, 12])
      XCTAssertEqual(fired.map(\.listener), [registrations[1], registrations[0], registrations[2]])
      XCTAssertEqual(events.listenerCount, 0)
      XCTAssertEqual(events.state(of: event)?.listeners, 0)

      // Once the timeline is at 12 every target at or below it is an
      // immediate notification and consumes no registration slot.
      for target in [UInt64(0), 5, 12] {
        XCTAssertEqual(events.notify(event, target: target), .alreadyReached)
      }
      guard case .registered = events.notify(event, target: 13)
      else { return XCTFail("a future target refused registration") }
      XCTAssertEqual(events.listenerCount, 1)
    }
  }

  func testTimedWaitCancellationRemovesTheRegistrationBeforeLaterSignals() {
    withDriverEvents(listenerCapacity: 2) { events in
      guard let event = events.create() else { return XCTFail() }
      guard case .registered(let listener) = events.notify(event, target: 10)
      else { return XCTFail() }
      XCTAssertTrue(events.cancel(listener))
      XCTAssertFalse(events.cancel(listener))
      XCTAssertEqual(events.listenerCount, 0)
      XCTAssertEqual(events.state(of: event)?.listeners, 0)

      var fired = false
      XCTAssertEqual(events.signal(event, value: 10, fire: { _ in fired = true }), .advanced)
      XCTAssertFalse(fired, "a canceled timed wait fired after its timeout")
    }
  }

  func testCancellationInsideOneEventKeepsEveryOtherRegistrationExact() {
    withDriverEvents(eventCapacity: 2, listenerCapacity: 6) { events in
      guard let event = events.create(), let unrelated = events.create()
      else { return XCTFail() }
      var first: KMetalEventListener?
      var middle: KMetalEventListener?
      var last: KMetalEventListener?
      for target in [UInt64(5), 7, 9] {
        guard case .registered(let listener) = events.notify(event, target: target)
        else { return XCTFail() }
        if target == 5 { first = listener }
        if target == 7 { middle = listener }
        if target == 9 { last = listener }
      }
      guard case .registered(let unrelatedListener) = events.notify(unrelated, target: 1)
      else { return XCTFail() }
      guard let initialFirst = first, let initialMiddle = middle, let initialLast = last
      else { return XCTFail() }

      XCTAssertTrue(events.cancel(initialMiddle))
      // A replacement reuses the canceled fixed slot but belongs at the end
      // of the event's live registration list, not in the canceled hole.
      guard case .registered(let replacement) = events.notify(event, target: 6)
      else { return XCTFail() }
      XCTAssertEqual(events.listenerCount, 4)

      var fired: [KMetalEventNotification] = []
      XCTAssertEqual(events.signal(event, value: 9, fire: { fired.append($0) }), .advanced)
      XCTAssertEqual(fired.map(\.listener), [initialFirst, initialLast, replacement])
      XCTAssertEqual(fired.map(\.target), [5, 9, 6])
      XCTAssertEqual(events.listenerCount, 1)
      XCTAssertEqual(events.state(of: unrelated)?.listeners, 1)
      XCTAssertTrue(events.cancel(unrelatedListener))
      XCTAssertEqual(events.listenerCount, 0)

      // Head and tail cancellation of the same event leave no link behind
      // for a later signal or object-retirement drain proof.
      for target in [UInt64(10), 11, 12] {
        guard case .registered(let listener) = events.notify(event, target: target)
        else { return XCTFail() }
        if target == 10 { first = listener }
        if target == 12 { last = listener }
      }
      guard let head = first, let tail = last else { return XCTFail() }
      XCTAssertTrue(events.cancel(head))
      XCTAssertTrue(events.cancel(tail))
      XCTAssertEqual(events.state(of: event)?.listeners, 1)
      XCTAssertTrue(events.close(event))
      var firedAfterClose: [KMetalEventNotification] = []
      XCTAssertEqual(events.signal(event, value: 12, fire: { firedAfterClose.append($0) }), .advanced)
      XCTAssertEqual(firedAfterClose.map(\.target), [11])
      XCTAssertTrue(events.retire(event, drained: { true }))
    }
  }

  func testNotificationCapacityIsFixedAndReuseIsGenerationExact() {
    withDriverEvents(listenerCapacity: 1) { events in
      guard let first = events.create(), let second = events.create()
      else { return XCTFail() }
      guard case .registered(let listener) = events.notify(first, target: 10)
      else { return XCTFail() }
      XCTAssertEqual(events.notify(second, target: 10), .capacityFull)
      XCTAssertTrue(events.cancel(listener))

      guard case .registered(let replacement) = events.notify(second, target: 10)
      else { return XCTFail("a canceled registration did not free its slot") }
      XCTAssertNotEqual(replacement, listener)
      XCTAssertFalse(events.cancel(listener), "a stale registration canceled its replacement")

      var fired: [KMetalEventNotification] = []
      XCTAssertEqual(events.signal(first, value: 10, fire: { fired.append($0) }), .advanced)
      XCTAssertTrue(fired.isEmpty, "the canceled first event registration fired")
      XCTAssertEqual(events.signal(second, value: 10, fire: { fired.append($0) }), .advanced)
      XCTAssertEqual(fired.map(\.listener), [replacement])
    }
  }

  func testClosedEventsDrainBehindUsesAndReuseNeverResolvesStaleTickets() {
    withDriverEvents(eventCapacity: 1) { events in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertTrue(events.beginUse(event))
      XCTAssertTrue(events.beginUse(timelineIdentity: event.timelineIdentity))
      XCTAssertEqual(events.state(of: event)?.uses, 2)

      guard case .registered(let listener) = events.notify(event, target: 9)
      else { return XCTFail() }
      XCTAssertTrue(events.close(event))
      XCTAssertTrue(events.state(of: event)?.closed == true)
      XCTAssertFalse(events.beginUse(event), "a closed object admitted new queue work")
      XCTAssertEqual(events.notify(event, target: 10), .closedEvent)
      XCTAssertFalse(events.retire(event, drained: { true }), "uses drained behind the object")
      XCTAssertFalse(events.endUse(timelineIdentity: 0), "a malformed identity ended a use")
      XCTAssertTrue(events.endUse(event))
      XCTAssertFalse(events.retire(event, drained: { true }), "a listener drained behind the object")

      var fired: [KMetalEventNotification] = []
      XCTAssertEqual(events.signal(event, value: 9, fire: { fired.append($0) }), .advanced)
      XCTAssertEqual(fired.count, 1)
      XCTAssertEqual(fired[0].listener, listener)
      XCTAssertTrue(events.endUse(timelineIdentity: event.timelineIdentity))
      XCTAssertFalse(events.endUse(event), "uses were unbalanced")
      XCTAssertFalse(events.retire(event, drained: { false }))
      XCTAssertTrue(events.retire(event, drained: { true }))
      XCTAssertNil(events.state(of: event))

      guard let replacement = events.create() else { return XCTFail("the slot was not reusable") }
      XCTAssertNotEqual(replacement.timelineIdentity, event.timelineIdentity)
      XCTAssertNil(events.event(forTimelineIdentity: event.timelineIdentity))
      XCTAssertEqual(events.signaledValue(of: replacement), 0)
      XCTAssertFalse(events.close(event), "a stale ticket closed the replacement")
      XCTAssertTrue(events.close(replacement))
      XCTAssertTrue(events.retire(replacement, drained: { true }))
    }
  }

  func testRetirementProofIsNotPolledBehindPositiveUses() {
    withDriverEvents(eventCapacity: 1, listenerCapacity: 1) { events in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertTrue(events.beginUse(event))
      XCTAssertTrue(events.close(event))
      var polls = 0
      XCTAssertFalse(events.retire(event, drained: {
        polls += 1
        return true
      }))
      XCTAssertEqual(polls, 0)
      XCTAssertTrue(events.endUse(event))
      XCTAssertTrue(events.retire(event, drained: {
        polls += 1
        return true
      }))
      XCTAssertEqual(polls, 1)
    }
  }

  func testRetirementProofIsNotPolledBehindPendingListeners() {
    withDriverEvents(eventCapacity: 1, listenerCapacity: 1) { events in
      guard let event = events.create() else { return XCTFail() }
      guard case .registered(let listener) = events.notify(event, target: 1)
      else { return XCTFail() }
      XCTAssertTrue(events.close(event))
      var polls = 0
      XCTAssertFalse(events.retire(event, drained: {
        polls += 1
        return true
      }))
      XCTAssertEqual(polls, 0)
      XCTAssertTrue(events.cancel(listener))
      XCTAssertTrue(events.retire(event, drained: {
        polls += 1
        return true
      }))
      XCTAssertEqual(polls, 1)
    }
  }

  func testMaximumValueEndsEveryWaitAndFurtherAdvancement() {
    withDriverEvents { events in
      guard let event = events.create() else { return XCTFail() }
      guard case .registered(let listener) = events.notify(event, target: .max)
      else { return XCTFail() }
      var fired: [KMetalEventNotification] = []
      XCTAssertEqual(events.signal(event, value: .max, fire: { fired.append($0) }), .advanced)
      XCTAssertEqual(fired.map(\.listener), [listener])
      XCTAssertTrue(events.reached(event, value: .max))
      XCTAssertEqual(events.signal(event, value: .max, fire: { _ in }), .alreadyReached)
    }
  }

  func testSignalCostDoesNotGrowWithUnrelatedListeners() {
    guard let few = driverEventSignalCost(unrelatedListeners: 16),
      let many = driverEventSignalCost(unrelatedListeners: 2_048)
    else { return XCTFail() }
    print("kmetal driver event signal unrelated listeners: \(few) ns to \(many) ns per batch")
    XCTAssertLessThanOrEqual(
      many, few * 4 + 100_000,
      "signal cost grew from \(few) to \(many) ns with unrelated listeners")
  }

  func testDriverEventLifecycleCostIsFlat() {
    withDriverEvents(eventCapacity: 4, listenerCapacity: 4) { events in
      flat("kmetal driver event create+signal+notify+retire", iterations: 24_000, batch: 3000) {
        iteration in
        guard let event = events.create(),
          case .registered(let listener) = events.notify(event, target: 2)
        else { return false }
        var fired: [KMetalEventNotification] = []
        guard events.signal(event, value: 1, fire: { fired.append($0) }) == .advanced,
          fired.isEmpty,
          events.signal(event, value: 2, fire: { fired.append($0) }) == .advanced,
          fired.count == 1,
          fired[0].listener == listener,
          events.close(event),
          events.retire(event, drained: { true })
        else { return false }
        return true
      }
    }
  }

  func testPristineStorageAndCapacityAreValidated() {
    var eventSlots = [KMetalDriverEventSlot()]
    var listenerSlots = [KMetalEventListenerSlot()]
    eventSlots.withUnsafeMutableBufferPointer { eventSlots in
      listenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
        guard var events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots),
          let event = events.create()
        else { return XCTFail() }
        XCTAssertTrue(events.close(event))
        XCTAssertTrue(events.retire(event, drained: { true }))
        // Retirement advances the slot generation. Storage that has been used
        // before is not pristine and cannot silently become another table.
        XCTAssertTrue(KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots) == nil)
      }
    }

    withDriverEvents(eventCapacity: 1, listenerCapacity: 1) { events in
      guard let first = events.create() else { return XCTFail() }
      XCTAssertNil(events.create())
      XCTAssertTrue(events.close(first))
      XCTAssertTrue(events.retire(first, drained: { true }))
      guard events.create() != nil else { return XCTFail("retirement did not recycle capacity") }
    }
  }
}
