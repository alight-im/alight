import TarwinKMetal
import XCTest

/// Queue-ordered timeline waits and signals (Tarwin.md section 22.9 rule 1).
final class KMetalTimelineOperationTests: XCTestCase {
  func testAFrameBehindAnUnsatisfiedWaitIsNotPublished() {
    scripted { queue, context, textures in
      let gate = KMetalTimelinePoint(timeline: 4, value: 9)
      XCTAssertNil(queue.wait(on: gate, context: context))
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(frame.serial, 0)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0, "the device saw the command")
      XCTAssertFalse(queue.drawableAvailable)
      var satisfied = false
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in satisfied }, signal: { _ in }), .none)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0)
      satisfied = true
      guard
        case .deferredPublication(let published) = queue.service(
          now: 2, textures: &textures, reached: { _ in satisfied }, signal: { _ in })
      else { return XCTFail("a satisfied wait did not publish its frame") }
      XCTAssertEqual(published.signalValue, frame.signalValue)
      XCTAssertNotEqual(published.serial, 0)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 1)
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .pending)
    }
  }

  func testAWaitingFrameKeepsItsSourceAndPublishesTheExactCommand() {
    scripted { queue, context, textures in
      guard
        let texture = textures.create(
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource)
      else { return XCTFail() }
      XCTAssertNil(queue.wait(on: KMetalTimelinePoint(timeline: 4, value: 9), context: context))
      guard
        case .submitted = queue.present(
          .texture(texture), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertTrue(textures.inUse(texture), "a waiting frame's source was not retained")
      guard
        case .deferredPublication(let published) = queue.service(
          now: 2, textures: &textures, reached: { _ in true }, signal: { _ in })
      else { return XCTFail("a satisfied wait did not publish its frame") }
      XCTAssertEqual(published.serial, 1)
      XCTAssertEqual(published.signalValue, 1)
      XCTAssertEqual(published.deadline, 9)
      XCTAssertEqual(queue.withBackend { $0.submitted }, [.binding(9)])
    }
  }

  func testASignalBehindAFrameIsDeliveredOnlyAfterItsGpuCompletion() {
    var backend = ScriptedBackend()
    backend.events = [.rendered(serial: 1), .released(serial: 1)]
    scripted(backend) { queue, context, textures in
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      let point = KMetalTimelinePoint(timeline: 7, value: 33)
      XCTAssertNil(queue.signal(point, context: context))
      var delivered: [KMetalTimelinePoint] = []
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in false }, signal: { delivered.append($0) }), .none)
      XCTAssertEqual(delivered, [], "a signal executed before the work ordered before it")
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .gpuCompleted(frame, late: false))
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in false }, signal: { delivered.append($0) }), .none)
      XCTAssertEqual(delivered, [point])
      // The signal was delivered exactly once.
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in false }, signal: { delivered.append($0) }), .none)
      XCTAssertEqual(delivered.count, 1)
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .released(frame))
    }
  }

  func testASignalBeforeAFrameIsDeliveredBeforeTheFramePublishes() {
    scripted { queue, context, textures in
      let point = KMetalTimelinePoint(timeline: 7, value: 33)
      XCTAssertNil(queue.signal(point, context: context))
      var delivered: [KMetalTimelinePoint] = []
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in false }, signal: { delivered.append($0) }), .none)
      XCTAssertEqual(delivered, [point], "an idle queue held a signal with nothing before it")
      // With the signal executed, a present publishes synchronously.
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertNotEqual(frame.serial, 0)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 1)
    }
  }

  func testASignalOrderedAfterAWaitWaitsForIt() {
    scripted { queue, context, textures in
      let gate = KMetalTimelinePoint(timeline: 4, value: 9)
      let point = KMetalTimelinePoint(timeline: 7, value: 33)
      XCTAssertNil(queue.wait(on: gate, context: context))
      XCTAssertNil(queue.signal(point, context: context))
      var delivered: [KMetalTimelinePoint] = []
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in false }, signal: { delivered.append($0) }), .none)
      XCTAssertEqual(delivered, [], "a signal passed the wait ordered before it")
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { $0 == gate }, signal: { delivered.append($0) }), .none)
      XCTAssertEqual(delivered, [point])
    }
  }

  func testTimelineOperationsNeedTheLiveContextAndQueue() {
    scripted { queue, context, textures in
      guard
        let other = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.render)
      else { return XCTFail() }
      let point = KMetalTimelinePoint(timeline: 4, value: 9)
      XCTAssertEqual(queue.wait(on: point, context: other), .wrongContext)
      XCTAssertEqual(queue.signal(point, context: other), .wrongContext)
      for _ in 0..<KMetalPresentationQueue<ScriptedBackend>.timelineOperationLimit {
        XCTAssertNil(queue.wait(on: point, context: context))
      }
      XCTAssertEqual(queue.wait(on: point, context: context), .capacityFull)
      XCTAssertEqual(queue.signal(point, context: context), .capacityFull)
      context.indicate(.reset)
      XCTAssertEqual(queue.epochEnded(textures: &textures), .queueLost)
      XCTAssertEqual(queue.wait(on: point, context: context), .contextLost)
      XCTAssertEqual(queue.signal(point, context: context), .contextLost)
    }
  }

  func testEpochEndFailsAFrameHeldBehindAWait() {
    scripted { queue, context, textures in
      XCTAssertNil(queue.wait(on: KMetalTimelinePoint(timeline: 4, value: 9), context: context))
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      context.indicate(.reset)
      XCTAssertEqual(queue.epochEnded(textures: &textures), .failed(frame))
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      XCTAssertEqual(queue.event.value, queue.event.reserved, "a point was left pending")
      // The operations died with the queue: service neither waits nor signals.
      var delivered = false
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in true }, signal: { _ in delivered = true }), .none)
      XCTAssertFalse(delivered)
      XCTAssertTrue(queue.retire(textures: &textures, drained: { true }))
    }
  }

  func testAWaitingFrameAtItsDeadlineFailsWithoutReachingTheDevice() {
    scripted { queue, context, textures in
      guard
        let texture = textures.create(
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource)
      else { return XCTFail() }
      let gate = KMetalTimelinePoint(timeline: 4, value: 9)
      XCTAssertNil(queue.wait(on: gate, context: context))
      guard
        case .submitted(let frame) = queue.present(
          .texture(texture), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertTrue(textures.inUse(texture))
      XCTAssertEqual(
        queue.service(now: 8, textures: &textures, reached: { _ in false }, signal: { _ in }),
        .none)
      XCTAssertEqual(
        queue.service(now: 9, textures: &textures, reached: { _ in true }, signal: { _ in }),
        .deadlineMissed(frame))
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0, "an expired frame reached the device")
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      XCTAssertFalse(textures.inUse(texture), "a never-submitted source stayed pinned")
      XCTAssertFalse(queue.isLost, "a timing failure poisoned the queue transport")
      XCTAssertTrue(queue.drawableAvailable)

      // The explicit wait remains an ordered queue operation after the frame
      // fails. A replacement frame waits behind it rather than overtaking it.
      guard
        case .submitted(let replacement) = queue.present(
          .clear(0), deadline: 20, now: 10, context: context, textures: &textures)
      else { return XCTFail() }
      XCTAssertEqual(replacement.serial, 0)
      XCTAssertEqual(
        queue.service(now: 11, textures: &textures, reached: { _ in false }, signal: { _ in }),
        .none)
      guard
        case .deferredPublication(let published) = queue.service(
          now: 12, textures: &textures, reached: { _ in true }, signal: { _ in })
      else { return XCTFail("the satisfied ordered wait did not publish the replacement") }
      XCTAssertEqual(published.signalValue, replacement.signalValue)
    }
  }

  func testAFullRingAtDeferredPublicationIsRetried() {
    scripted { queue, context, textures in
      XCTAssertNil(queue.wait(on: KMetalTimelinePoint(timeline: 4, value: 9), context: context))
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      queue.withBackend { $0.submissions = [.full] }
      XCTAssertEqual(queue.service(now: 2, textures: &textures, reached: { _ in true }, signal: { _ in }), .none)
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 1, "a full ring was retried wrong")
      guard
        case .deferredPublication(let published) = queue.service(
          now: 2, textures: &textures, reached: { _ in true }, signal: { _ in })
      else { return XCTFail("a drained ring did not take the waiting frame") }
      XCTAssertEqual(published.signalValue, frame.signalValue)
    }
  }

  func testAFaultAtDeferredPublicationFailsTheTimeline() {
    scripted { queue, context, textures in
      XCTAssertNil(queue.wait(on: KMetalTimelinePoint(timeline: 4, value: 9), context: context))
      guard
        case .submitted(let frame) = queue.present(
          .clear(0), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }
      queue.withBackend { $0.submissions = [.fault] }
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in true }, signal: { _ in }), .failed(frame))
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      XCTAssertTrue(queue.isLost)
    }
  }
}
