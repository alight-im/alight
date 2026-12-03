import Ember
import XCTest

/// A backend that plays back what a family backend could report, so the
/// queue's handling of every report is observable without a device.
struct ScriptedBackend: EmberPresentationBackend {
  var width: UInt32 = 4
  var height: UInt32 = 4
  var submissions: [EmberBackendSubmission] = []
  var events: [EmberBackendEvent] = []
  var submitted: [EmberBackendSource] = []
  var revoked = false
  var next: UInt64 = 0

  mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64, source: EmberBackendSource
  ) -> EmberBackendSubmission {
    submitted.append(source)
    if !submissions.isEmpty { return submissions.removeFirst() }
    next += 1
    return .accepted(serial: next)
  }
  mutating func poll() -> EmberBackendEvent { events.isEmpty ? .none : events.removeFirst() }
  mutating func revoke() { revoked = true }
}

private func scripted(
  _ backend: ScriptedBackend = ScriptedBackend(), operations: UInt64 = EmberOperation.render,
  lowLatency: Bool = false,
  _ body: (
    inout EmberPresentationQueue<ScriptedBackend>, inout EmberContext, inout EmberTextureTable
  ) -> Void
) {
  var slots = [EmberTextureSlot](repeating: EmberTextureSlot(), count: 4)
  slots.withUnsafeMutableBufferPointer { slots in
    guard var textures = EmberTextureTable(slots: slots),
      var context = EmberContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: operations),
      var queue = EmberPresentationQueue(
        context: context, backend: backend, lowLatency: lowLatency)
    else { return XCTFail("queue rejected") }
    body(&queue, &context, &textures)
  }
}

final class EmberPresentationQueueTests: XCTestCase {
  func testQueueCreationNeedsALiveContextWithItsOperationClasses() {
    func creates(_ context: borrowing EmberContext, lowLatency: Bool = false) -> Bool {
      if let _ = EmberPresentationQueue(
        context: context, backend: ScriptedBackend(), lowLatency: lowLatency)
      {
        return true
      }
      return false
    }
    func valid(epoch: UInt64, operations: UInt64) -> Bool {
      if let _ = EmberContext(
        process: 5, adapter: 31, id: 44, epoch: epoch, operations: operations)
      {
        return true
      }
      return false
    }
    guard
      var context = EmberContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: EmberOperation.compute)
    else { return XCTFail() }
    XCTAssertFalse(creates(context), "a compute-only context presented")
    XCTAssertFalse(valid(epoch: 0, operations: 1))
    XCTAssertFalse(valid(epoch: 7, operations: 1 << 20))
    guard
      var render = EmberContext(
        process: 5, adapter: 31, id: 45, epoch: 7, operations: EmberOperation.render)
    else { return XCTFail() }
    XCTAssertFalse(
      creates(render, lowLatency: true), "a low-latency queue was created without its class")
    XCTAssertTrue(creates(render))
    render.indicate(.reset)
    XCTAssertFalse(creates(render))
    context.indicate(.deviceLost)
    context.indicate(.reset)
    XCTAssertEqual(context.state, .lost, "a loss was softened")
  }

  func testAFullRingIsNotASubmission() {
    var backend = ScriptedBackend()
    backend.submissions = [.full]
    scripted(backend) { queue, context, textures in
      guard
        let texture = textures.create(
          context: context, binding: 9, width: 4, height: 4,
          usage: EmberTextureUsage.presentSource)
      else { return XCTFail() }
      XCTAssertEqual(
        queue.present(
          .texture(texture), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.queueFull))
      XCTAssertFalse(textures.inUse(texture), "an unsubmitted frame kept its source")
      XCTAssertEqual(queue.event.reserved, queue.event.value)
      XCTAssertTrue(queue.drawableAvailable)
      guard
        case .submitted(let frame) = queue.present(
          .texture(texture), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail("a full ring poisoned the queue") }
      XCTAssertEqual(frame.signalValue, queue.event.value + 1)
    }
  }

  func testSourcesMustBelongToTheContextAndFitTheDrawable() {
    scripted { queue, context, textures in
      guard
        let other = EmberContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: EmberOperation.render),
        let foreign = textures.create(
          context: other, binding: 9, width: 4, height: 4,
          usage: EmberTextureUsage.presentSource),
        let small = textures.create(
          context: context, binding: 10, width: 2, height: 4,
          usage: EmberTextureUsage.presentSource),
        let target = textures.create(
          context: context, binding: 11, width: 4, height: 4,
          usage: EmberTextureUsage.renderTarget),
        let good = textures.create(
          context: context, binding: 12, width: 4, height: 4,
          usage: EmberTextureUsage.presentSource | EmberTextureUsage.renderTarget)
      else { return XCTFail() }
      XCTAssertNil(
        textures.create(
          context: context, binding: 13, width: 4, height: 4,
          usage: EmberTextureUsage.presentSource), "the table exceeded its storage")
      XCTAssertNil(textures.resolve(foreign, context: context))
      for bad in [foreign, small, target] {
        XCTAssertEqual(
          queue.present(.texture(bad), deadline: 9, now: 1, context: context, textures: &textures),
          .refused(.invalidSource))
      }
      XCTAssertEqual(
        queue.present(.clear(0), deadline: 9, now: 1, context: other, textures: &textures),
        .refused(.wrongContext))
      XCTAssertTrue(textures.destroy(small, drained: { true }))
      XCTAssertEqual(
        queue.present(.texture(small), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.invalidSource), "a destroyed texture was presented")
      guard
        let reused = textures.create(
          context: context, binding: 14, width: 4, height: 4,
          usage: EmberTextureUsage.presentSource)
      else { return XCTFail() }
      XCTAssertNotEqual(reused, small)
      XCTAssertNil(textures.resolve(small, context: context), "a stale reference resolved")
      XCTAssertFalse(textures.destroy(good, drained: { false }))
      guard
        case .submitted = queue.present(
          .texture(good), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(textures.resolve(good, context: context)?.binding, 12)
    }
  }

  func testCompletionsThatDoNotMatchTheFrameInFlightLoseTheQueue() {
    // A release before GPU completion.
    var early = ScriptedBackend()
    early.events = [.released(serial: 1)]
    scripted(early) { queue, context, textures in
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .failed(frame))
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      XCTAssertTrue(queue.isLost)
    }
    // A completion for another serial.
    var wrong = ScriptedBackend()
    wrong.events = [.rendered(serial: 2)]
    scripted(wrong) { queue, context, textures in
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .failed(frame))
      XCTAssertEqual(queue.event.value, frame.signalValue)
    }
    // GPU completion reported twice: the second is not a release.
    var twice = ScriptedBackend()
    twice.events = [.rendered(serial: 1), .rendered(serial: 1), .released(serial: 1)]
    scripted(twice) { queue, context, textures in
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .gpuCompleted(frame, late: false))
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .queueLost)
      XCTAssertEqual(
        queue.event.outcome(of: frame.signalValue), .completed,
        "a completed point was rewritten as failed")
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .none)
      XCTAssertFalse(queue.drawableAvailable)
      XCTAssertEqual(queue.outstanding, frame)
    }
    // A completion with nothing in flight.
    var idle = ScriptedBackend()
    idle.events = [.rendered(serial: 1)]
    scripted(idle) { queue, _, textures in
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .queueLost)
    }
  }

  func testATransportFaultFailsTheTimelineAndKeepsResourcesUntilDrained() {
    var backend = ScriptedBackend()
    backend.submissions = [.fault]
    scripted(backend) { queue, context, textures in
      guard
        let texture = textures.create(
          context: context, binding: 9, width: 4, height: 4,
          usage: EmberTextureUsage.presentSource)
      else { return XCTFail() }
      XCTAssertEqual(
        queue.present(
          .texture(texture), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.queueLost))
      XCTAssertEqual(queue.event.outcome(of: queue.event.value), .failed)
      XCTAssertEqual(queue.event.value, queue.event.reserved, "a point was left pending")
      XCTAssertTrue(textures.inUse(texture), "memory the device may be reading was freed")
      XCTAssertFalse(textures.destroy(texture, drained: { true }))
      XCTAssertTrue(queue.retire(textures: &textures, drained: { true }))
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
    }
  }

  func testEpochEndFailsOnlyWorkThatHadNotCompleted() {
    scripted { queue, context, textures in
      XCTAssertFalse(queue.retire(textures: &textures, drained: { true }), "a healthy queue retired")
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      context.indicate(.reset)
      XCTAssertEqual(queue.epochEnded(textures: &textures), .failed(frame))
      XCTAssertEqual(queue.epochEnded(textures: &textures), .none)
      XCTAssertEqual(
        queue.present(.clear(0), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.contextLost))
    }
  }

  func testTimelinePointsAdvanceInSubmissionOrderAcrossFrames() {
    var backend = ScriptedBackend()
    backend.events = [
      .rendered(serial: 1), .released(serial: 1), .rendered(serial: 2), .released(serial: 2),
    ]
    scripted(backend) { queue, context, textures in
      var last: UInt64 = 0
      for _ in 0..<2 {
        guard
          case .submitted(let frame) = queue.present(
            .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
        else { return XCTFail() }
        XCTAssertGreaterThan(frame.signalValue, last)
        last = frame.signalValue
        XCTAssertEqual(queue.event.outcome(of: last), .pending)
        XCTAssertEqual(queue.poll(now: 2, textures: &textures), .gpuCompleted(frame, late: false))
        XCTAssertEqual(queue.event.outcome(of: last), .completed)
        XCTAssertEqual(queue.poll(now: 2, textures: &textures), .released(frame))
      }
    }
  }
}
