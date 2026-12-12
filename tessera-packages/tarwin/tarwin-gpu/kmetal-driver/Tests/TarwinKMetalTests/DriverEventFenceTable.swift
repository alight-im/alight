import TarwinKMetal
import XCTest

private final class DriverEventTestFenceLog {
  var accepted: [UInt64] = []
}

private struct DriverEventTestFence: KMetalEventFence {
  var accepted: [UInt64] = []
  var records = true
  var refuseAt: UInt64?
  var closes = 0
  var log: DriverEventTestFenceLog?

  mutating func signal(_ value: UInt64) -> Bool {
    if value == refuseAt { return false }
    if records { accepted.append(value) }
    log?.accepted.append(value)
    return true
  }
}

private func withDriverEventExports(
  eventCapacity: Int = 2,
  listenerCapacity: Int = 2,
  _ body: (inout KMetalDriverEventTable, inout KMetalDriverEventFenceTable<DriverEventTestFence>) -> Void
) {
  var eventSlots = [KMetalDriverEventSlot](
    repeating: KMetalDriverEventSlot(), count: eventCapacity)
  var listenerSlots = [KMetalEventListenerSlot](
    repeating: KMetalEventListenerSlot(), count: listenerCapacity)
  var fenceSlots = [KMetalDriverEventFenceSlot<DriverEventTestFence>](
    repeating: KMetalDriverEventFenceSlot<DriverEventTestFence>(), count: eventCapacity)
  eventSlots.withUnsafeMutableBufferPointer { eventSlots in
    listenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
      fenceSlots.withUnsafeMutableBufferPointer { fenceSlots in
        guard var events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots),
          var exports = KMetalDriverEventFenceTable(slots: fenceSlots, events: events)
        else { return XCTFail("driver event export tables rejected pristine storage") }
        body(&events, &exports)
      }
    }
  }
}

/// Export bindings of driver shared-event objects as Tarwin fences: exact
/// initial value, monotonic propagation, drain-gated unbinding and exact
/// generation reuse.
final class KMetalDriverEventFenceTableTests: XCTestCase {
  func testUnexportedAndStaleEventsHaveNoExportEvidence() {
    withDriverEventExports(eventCapacity: 1, listenerCapacity: 1) { events, exports in
      guard let event = events.create() else { return XCTFail() }

      // Before any binding the live event is simply unexported: no fence
      // access, no state, no publication edge, and unbinding is refused
      // without running any close.
      XCTAssertFalse(exports.exported(event, events: events))
      XCTAssertNil(exports.state(of: event, events: events))
      XCTAssertNil(exports.withFence(of: event, events: events, { $0.accepted }))
      XCTAssertEqual(events.signal(event, value: 3, fire: { _ in }), .advanced)
      XCTAssertEqual(exports.publish(event, value: 3, events: events), .unexported)
      var closeAttempts = 0
      XCTAssertFalse(exports.unbind(event, events: &events, close: { _ in
        closeAttempts += 1
        return true
      }))
      XCTAssertEqual(closeAttempts, 0)

      // The same negative answers are generation-exact: once the object is
      // retired and its slot reused, the stale ticket answers as an unknown
      // event rather than reaching the replacement's binding.
      XCTAssertEqual(exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
      XCTAssertTrue(events.close(event))
      XCTAssertTrue(exports.unbind(event, events: &events, close: { _ in true }))
      XCTAssertTrue(events.retire(event, drained: { true }))
      guard let replacement = events.create() else { return XCTFail("the slot was not reused") }
      XCTAssertEqual(
        exports.bind(replacement, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
      XCTAssertFalse(exports.exported(event, events: events))
      XCTAssertNil(exports.state(of: event, events: events))
      XCTAssertNil(exports.withFence(of: event, events: events, { $0.accepted }))
      XCTAssertEqual(exports.publish(event, value: 1, events: events), .unknownEvent)
      XCTAssertEqual(
        exports.publish(
          timelineIdentity: event.timelineIdentity, value: 1, events: events),
        .unknownEvent)
      let staleSignal = exports.signal(
        timelineIdentity: event.timelineIdentity, value: 1, events: &events, fire: { _ in })
      XCTAssertEqual(staleSignal.event, .unknownEvent)
      XCTAssertNil(staleSignal.fence)
      XCTAssertFalse(exports.unbind(event, events: &events, close: { _ in true }))
      XCTAssertFalse(
        exports.unbind(
          timelineIdentity: event.timelineIdentity, events: &events, close: { _ in true }))
      XCTAssertFalse(exports.exported(timelineIdentity: event.timelineIdentity, events: events))
      XCTAssertNil(exports.state(timelineIdentity: event.timelineIdentity, events: events))
      XCTAssertNil(
        exports.withFence(timelineIdentity: event.timelineIdentity, events: events, { $0.accepted }))
      XCTAssertTrue(exports.exported(replacement, events: events))

      XCTAssertTrue(events.close(replacement))
      XCTAssertTrue(exports.unbind(replacement, events: &events, close: { _ in true }))
      XCTAssertTrue(events.retire(replacement, drained: { true }))
      XCTAssertEqual(exports.count, 0)
    }
  }

  func testTimelineIdentityDrainOperationsResolveTheExactExportGeneration() {
    withDriverEventExports(eventCapacity: 1, listenerCapacity: 1) { events, exports in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)

      XCTAssertTrue(exports.exported(timelineIdentity: event.timelineIdentity, events: events))
      XCTAssertFalse(exports.exported(timelineIdentity: 0, events: events))
      XCTAssertEqual(
        exports.state(timelineIdentity: event.timelineIdentity, events: events)?.signaledValue, 0)
      XCTAssertNil(exports.state(timelineIdentity: 0, events: events))
      XCTAssertEqual(
        exports.withFence(timelineIdentity: event.timelineIdentity, events: events, { $0.accepted }),
        [])
      XCTAssertNil(exports.withFence(timelineIdentity: 0, events: events, { $0.accepted }))

      // Drain preconditions are unchanged when the evidence arrives as the
      // opaque queue identity: the close operation does not run for an open
      // event, an unreached fence value or a malformed identity.
      var closeAttempts = 0
      XCTAssertFalse(
        exports.unbind(timelineIdentity: event.timelineIdentity, events: &events, close: { _ in
          closeAttempts += 1
          return true
        }))
      XCTAssertFalse(
        exports.unbind(timelineIdentity: 0, events: &events, close: { _ in
          closeAttempts += 1
          return true
        }))
      XCTAssertEqual(closeAttempts, 0)

      XCTAssertEqual(events.signal(event, value: 5, fire: { _ in }), .advanced)
      XCTAssertTrue(events.close(event))
      XCTAssertFalse(
        exports.unbind(timelineIdentity: event.timelineIdentity, events: &events, close: { _ in
          closeAttempts += 1
          return true
        }), "the exported fence had not positively reached the event's final value")
      XCTAssertEqual(closeAttempts, 0)
      XCTAssertEqual(
        exports.publish(timelineIdentity: event.timelineIdentity, value: 5, events: events),
        .advanced)

      XCTAssertTrue(
        exports.unbind(timelineIdentity: event.timelineIdentity, events: &events, close: { _ in
          closeAttempts += 1
          return true
        }))
      XCTAssertEqual(closeAttempts, 1)
      XCTAssertEqual(events.state(of: event)?.uses, 0)
      XCTAssertFalse(
        exports.unbind(timelineIdentity: event.timelineIdentity, events: &events, close: { _ in true }),
        "positive close consumed the live binding exactly once")
      XCTAssertTrue(events.retire(event, drained: { true }))
    }
  }

  func testExportBindingPublishesExactlyTheEventTimeline() {
    withDriverEventExports { events, exports in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertEqual(events.signal(event, value: 4, fire: { _ in }), .advanced)

      var initialValues: [UInt64] = []
      let publicationLog = DriverEventTestFenceLog()
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: {
          initialValues.append($0)
          return DriverEventTestFence(log: publicationLog)
        }), .bound)
      XCTAssertEqual(initialValues, [4])
      XCTAssertEqual(events.state(of: event)?.uses, 1, "the export did not pin the object")
      XCTAssertEqual(exports.count, 1)
      XCTAssertEqual(exports.state(of: event, events: events)?.signaledValue, 4)

      guard case .registered(let listener) = events.notify(event, target: 6)
      else { return XCTFail() }
      var fired: [KMetalEventNotification] = []
      var fenceValuesWhenFired: [[UInt64]] = []
      let advanced = exports.signal(event, value: 6, events: &events, fire: {
        fired.append($0)
        fenceValuesWhenFired.append(publicationLog.accepted)
      })
      XCTAssertEqual(advanced.event, .advanced)
      XCTAssertEqual(advanced.fence, .advanced)
      XCTAssertEqual(fired.map(\.listener), [listener])
      XCTAssertEqual(
        fenceValuesWhenFired, [[6]],
        "the first listener of an advancement observed the exported fence before publication")
      XCTAssertEqual(
        exports.withFence(of: event, events: events, { $0.accepted }), [6],
        "the fence starts at the initial value; only advancements are signaled")

      let duplicate = exports.signal(event, value: 6, events: &events, fire: { _ in })
      XCTAssertEqual(duplicate.event, .alreadyReached)
      XCTAssertNil(duplicate.fence)
      XCTAssertEqual(exports.publish(event, value: 6, events: events), .alreadyReached)
      XCTAssertEqual(exports.publish(event, value: 8, events: events), .unreachedValue)
      XCTAssertEqual(exports.withFence(of: event, events: events, { $0.accepted }), [6])

      // A device completion path may use the table's publication edge after
      // resolving the event signal itself; the same monotonic rule applies.
      XCTAssertEqual(events.signal(event, value: 8, fire: { _ in }), .advanced)
      XCTAssertEqual(exports.publish(event, value: 8, events: events), .advanced)
      XCTAssertEqual(exports.withFence(of: event, events: events, { $0.accepted }), [6, 8])

      XCTAssertTrue(events.close(event))
      XCTAssertFalse(events.retire(event, drained: { true }), "the export pin drained early")
      var closes = 0
      XCTAssertFalse(exports.unbind(event, events: &events, close: { _ in false }))
      XCTAssertTrue(exports.exported(event, events: events), "a refused close consumed the binding")
      XCTAssertEqual(events.state(of: event)?.uses, 1, "a refused close ended the event pin")
      XCTAssertEqual(exports.state(of: event, events: events)?.signaledValue, 8)
      XCTAssertTrue(exports.unbind(event, events: &events, close: {
        $0.closes += 1
        closes += 1
        return true
      }))
      XCTAssertEqual(closes, 1)
      XCTAssertEqual(events.state(of: event)?.uses, 0)
      XCTAssertEqual(exports.count, 0)
      XCTAssertTrue(events.retire(event, drained: { true }))
    }
  }

  func testUnbindingWaitsForQueueDrainAndNeverDropsTheFinalSignal() {
    withDriverEventExports(eventCapacity: 2) { events, exports in
      guard let first = events.create(), let second = events.create() else { return XCTFail() }
      XCTAssertEqual(exports.bind(first, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
      XCTAssertEqual(exports.bind(second, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)

      // A queue operation admitted before close can still publish the final
      // signal. Both that use and positive publication are prerequisites of
      // closing the export.
      XCTAssertTrue(events.beginUse(first))
      XCTAssertTrue(events.close(first))
      XCTAssertFalse(exports.unbind(first, events: &events, close: { _ in true }))
      let firstSignal = exports.signal(first, value: 5, events: &events, fire: { _ in })
      XCTAssertEqual(firstSignal.fence, .advanced)
      XCTAssertFalse(exports.unbind(first, events: &events, close: { _ in true }))
      XCTAssertTrue(events.endUse(first))
      XCTAssertTrue(exports.unbind(first, events: &events, close: { _ in true }))

      // The second event reaches its final value in the event table but the
      // publication edge has not run yet. Closing the driver's signaling
      // handle here would strand an exported waiter, so it is refused.
      XCTAssertTrue(events.beginUse(second))
      XCTAssertTrue(events.close(second))
      XCTAssertEqual(events.signal(second, value: 7, fire: { _ in }), .advanced)
      XCTAssertTrue(events.endUse(second))
      var closeAttempts = 0
      XCTAssertFalse(exports.unbind(second, events: &events, close: { _ in
        closeAttempts += 1
        return true
      }))
      XCTAssertEqual(closeAttempts, 0, "close ran before the final fence publication")
      XCTAssertEqual(exports.publish(second, value: 7, events: events), .advanced)
      XCTAssertTrue(exports.unbind(second, events: &events, close: { _ in
        closeAttempts += 1
        return true
      }))
      XCTAssertEqual(closeAttempts, 1)
    }
  }

  func testFenceLossIsTerminalButDoesNotMoveTheEventBackward() {
    withDriverEventExports(eventCapacity: 1) { events, exports in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: { _ in
          DriverEventTestFence(refuseAt: 5)
        }), .bound)

      XCTAssertEqual(exports.signal(event, value: 4, events: &events, fire: { _ in }).fence, .advanced)
      XCTAssertEqual(exports.signal(event, value: 5, events: &events, fire: { _ in }).fence, .fenceLost)
      XCTAssertEqual(events.signaledValue(of: event), 5)
      XCTAssertEqual(exports.signal(event, value: 6, events: &events, fire: { _ in }).fence, .fenceLost)
      XCTAssertEqual(events.signaledValue(of: event), 6)
      XCTAssertEqual(exports.withFence(of: event, events: events, { $0.accepted }), [4])
      XCTAssertEqual(exports.state(of: event, events: events)?.lost, true)

      XCTAssertTrue(events.close(event))
      // Once the kernel fence itself is lost, Tarwin has ended its waiters
      // with device loss. The export may close even though the event's last
      // value was never accepted as a positive signal.
      XCTAssertTrue(exports.unbind(event, events: &events, close: { _ in true }))
      XCTAssertTrue(events.retire(event, drained: { true }))
    }
  }

  func testPositiveDeviceLossDoesNotInventAFinalSignalButAllowsDrain() {
    withDriverEventExports(eventCapacity: 2) { events, exports in
      guard let event = events.create(), let other = events.create() else { return XCTFail() }
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
      XCTAssertFalse(exports.disconnect(other, events: events), "an unexported event was lost")
      // Advance the event without running the export publication edge. An
      // initial value of zero is already positively reached, so this is what
      // makes loss, rather than ordinary final-value drain, necessary.
      XCTAssertEqual(events.signal(event, value: 3, fire: { _ in }), .advanced)
      XCTAssertTrue(events.close(event))
      XCTAssertFalse(
        exports.unbind(event, events: &events, close: { _ in true }),
        "an unreached final value closed as if it had been signaled")

      // Kernel device-slot revocation wakes the fence's waiters with device
      // loss outside this table. Recording that positive fact must not move
      // either timeline or signal the fence again; it only makes the loss
      // terminal state available to the export's normal drain rule.
      XCTAssertTrue(exports.disconnect(event, events: events))
      XCTAssertTrue(exports.disconnect(event, events: events), "terminal loss was not idempotent")
      XCTAssertEqual(events.signaledValue(of: event), 3)
      XCTAssertEqual(exports.state(of: event, events: events)?.signaledValue, 0)
      XCTAssertEqual(exports.state(of: event, events: events)?.lost, true)
      let accepted: [UInt64]? = exports.withFence(of: event, events: events, { $0.accepted })
      XCTAssertEqual(accepted, [])

      XCTAssertTrue(exports.unbind(event, events: &events, close: { _ in true }))
      XCTAssertEqual(events.state(of: event)?.uses, 0)
      XCTAssertTrue(events.retire(event, drained: { true }))
      XCTAssertFalse(exports.disconnect(event, events: events), "a stale ticket remained live")
    }
  }

  func testFactoryRefusalRollsBackAndGenerationReuseIsExact() {
    withDriverEventExports(eventCapacity: 1) { events, exports in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertEqual(exports.bind(event, events: &events, makeFence: { _ in nil }), .fenceRefused)
      XCTAssertEqual(events.state(of: event)?.uses, 0)
      XCTAssertEqual(exports.count, 0)

      XCTAssertEqual(exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
      var factoryCalls = 0
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: { _ in
          factoryCalls += 1
          return DriverEventTestFence()
        }), .alreadyExported)
      XCTAssertEqual(factoryCalls, 0)

      XCTAssertTrue(events.close(event))
      XCTAssertTrue(exports.unbind(event, events: &events, close: { _ in true }))
      XCTAssertTrue(events.retire(event, drained: { true }))
      XCTAssertEqual(exports.publish(event, value: 1, events: events), .unknownEvent)
      XCTAssertEqual(exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .unknownEvent)

      guard let replacement = events.create() else { return XCTFail("the event slot was not reused") }
      XCTAssertNotEqual(replacement, event)
      XCTAssertEqual(
        exports.bind(replacement, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
      XCTAssertEqual(exports.publish(event, value: 1, events: events), .unknownEvent)
      XCTAssertTrue(events.close(replacement))
      XCTAssertTrue(exports.unbind(replacement, events: &events, close: { _ in true }))
      XCTAssertTrue(events.retire(replacement, drained: { true }))
    }
  }

  func testClosedEventCannotGainANewExportedReference() {
    withDriverEventExports(eventCapacity: 1) { events, exports in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertTrue(events.close(event))
      XCTAssertEqual(exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .closedEvent)
      XCTAssertEqual(events.state(of: event)?.uses, 0)
      XCTAssertTrue(events.retire(event, drained: { true }))
    }
  }

  func testAlreadyExportedAnswerIsExactEvenAfterClose() {
    withDriverEventExports(eventCapacity: 1) { events, exports in
      guard let event = events.create() else { return XCTFail() }
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }),
        .bound)
      XCTAssertTrue(events.close(event))

      // Close stops a first export, but it does not erase the fact that this
      // exact event generation already has its one kernel timeline. The
      // repeated bind therefore remains the duplicate-export answer, and no
      // second fence factory can run behind the existing binding.
      var factoryCalls = 0
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: { _ in
          factoryCalls += 1
          return DriverEventTestFence()
        }), .alreadyExported)
      XCTAssertEqual(factoryCalls, 0)
      XCTAssertEqual(events.state(of: event)?.uses, 1)
      XCTAssertTrue(exports.unbind(event, events: &events, close: { _ in true }))

      // Positive close of the driver handle ends the binding, not the export
      // fact of this generation. Before retirement the same ticket still
      // cannot manufacture a second kernel timeline behind the closed one.
      XCTAssertEqual(events.state(of: event)?.uses, 0)
      XCTAssertEqual(
        exports.bind(event, events: &events, makeFence: { _ in
          factoryCalls += 1
          return DriverEventTestFence()
        }), .alreadyExported)
      XCTAssertEqual(factoryCalls, 0)
      XCTAssertTrue(events.retire(event, drained: { true }))
    }
  }

  func testPositiveUnbindDoesNotMakeExportStoragePristineAgain() {
    var eventSlots = [KMetalDriverEventSlot](repeating: KMetalDriverEventSlot(), count: 1)
    var listenerSlots = [KMetalEventListenerSlot](repeating: KMetalEventListenerSlot(), count: 1)
    var fenceSlots = [KMetalDriverEventFenceSlot<DriverEventTestFence>](
      repeating: KMetalDriverEventFenceSlot<DriverEventTestFence>(), count: 1)

    // Even a perfectly drained export leaves exact generation evidence in its
    // parallel slot. Reusing the bytes as another independent export table
    // would lose that fact, so initialization must continue to refuse them.
    eventSlots.withUnsafeMutableBufferPointer { eventSlots in
      listenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
        fenceSlots.withUnsafeMutableBufferPointer { fenceSlots in
          guard var events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots),
            var exports = KMetalDriverEventFenceTable(slots: fenceSlots, events: events),
            let event = events.create()
          else { return XCTFail() }
          XCTAssertEqual(
            exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
          XCTAssertTrue(events.close(event))
          XCTAssertTrue(exports.unbind(event, events: &events, close: { _ in true }))
          XCTAssertTrue(events.retire(event, drained: { true }))
          XCTAssertEqual(exports.count, 0)
        }
      }
    }

    var freshEventSlots = [KMetalDriverEventSlot](repeating: KMetalDriverEventSlot(), count: 1)
    var freshListenerSlots = [KMetalEventListenerSlot](repeating: KMetalEventListenerSlot(), count: 1)
    freshEventSlots.withUnsafeMutableBufferPointer { eventSlots in
      freshListenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
        fenceSlots.withUnsafeMutableBufferPointer { fenceSlots in
          guard let events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots)
          else { return XCTFail("fresh event storage was rejected") }
          XCTAssertTrue(KMetalDriverEventFenceTable(slots: fenceSlots, events: events) == nil)
        }
      }
    }
  }

  func testParallelStorageCapacityAndPristinenessAreValidated() {
    var capacityEventSlots = [KMetalDriverEventSlot](repeating: KMetalDriverEventSlot(), count: 2)
    var capacityListenerSlots = [KMetalEventListenerSlot](repeating: KMetalEventListenerSlot(), count: 1)
    var oneFenceSlot = [KMetalDriverEventFenceSlot<DriverEventTestFence>]()
    capacityEventSlots.withUnsafeMutableBufferPointer { eventSlots in
      capacityListenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
        oneFenceSlot.withUnsafeMutableBufferPointer { oneFenceSlot in
          guard let events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots)
          else { return XCTFail() }
          XCTAssertTrue(KMetalDriverEventFenceTable(slots: oneFenceSlot, events: events) == nil)
        }
      }
    }

    // A slot that already held a binding is composition state, not pristine
    // parallel storage for a new export table. The first table's value is
    // deliberately dropped without unbinding here; fixed storage retains the
    // bytes that prove this is not fresh memory.
    var usedEventSlots = [KMetalDriverEventSlot](repeating: KMetalDriverEventSlot(), count: 2)
    var usedListenerSlots = [KMetalEventListenerSlot](repeating: KMetalEventListenerSlot(), count: 1)
    var fenceSlots = [KMetalDriverEventFenceSlot<DriverEventTestFence>](
      repeating: KMetalDriverEventFenceSlot<DriverEventTestFence>(), count: 2)
    fenceSlots.withUnsafeMutableBufferPointer { fenceSlots in
      usedEventSlots.withUnsafeMutableBufferPointer { eventSlots in
        usedListenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
          guard var events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots),
            var exports = KMetalDriverEventFenceTable(slots: fenceSlots, events: events),
            let event = events.create()
          else { return XCTFail() }
          XCTAssertEqual(
            exports.bind(event, events: &events, makeFence: { _ in DriverEventTestFence() }), .bound)
        }
      }
    }

    var freshEventSlots = [KMetalDriverEventSlot](repeating: KMetalDriverEventSlot(), count: 2)
    var freshListenerSlots = [KMetalEventListenerSlot](repeating: KMetalEventListenerSlot(), count: 1)
    fenceSlots.withUnsafeMutableBufferPointer { fenceSlots in
      freshEventSlots.withUnsafeMutableBufferPointer { eventSlots in
        freshListenerSlots.withUnsafeMutableBufferPointer { listenerSlots in
          guard let events = KMetalDriverEventTable(slots: eventSlots, listeners: listenerSlots)
          else { return XCTFail() }
          XCTAssertTrue(KMetalDriverEventFenceTable(slots: fenceSlots, events: events) == nil)
        }
      }
    }
  }

  func testExportLifecycleCostIsFlat() {
    withDriverEventExports(eventCapacity: 4, listenerCapacity: 1) { events, exports in
      flat("kmetal driver event fence export lifecycle", iterations: 18_000, batch: 3000) { iteration in
        guard let event = events.create() else { return false }
        guard exports.bind(event, events: &events, makeFence: { _ in
          DriverEventTestFence(records: false)
        }) == .bound
        else { return false }
        let signaled = exports.signal(event, value: 1, events: &events, fire: { _ in })
        guard signaled.event == .advanced, signaled.fence == .advanced,
          events.close(event),
          exports.unbind(event, events: &events, close: { _ in true }),
          events.retire(event, drained: { true })
        else { return false }
        return true
      }
    }
  }
}
