import TarwinKMetal
import XCTest

/// A backend that plays back what a family backend could report, so the
/// queue's handling of every report is observable without a device.
struct ScriptedBackend: KMetalPresentationBackend {
  var width: UInt32 = 4
  var height: UInt32 = 4
  var sourceRequirement: KMetalTextureRequirement?
  var outputProtection: KMetalOutputProtection = .unprotected
  var submissions: [KMetalBackendSubmission] = []
  var events: [KMetalBackendEvent] = []
  var submitted: [KMetalBackendSource] = []
  var revoked = false
  var next: UInt64 = 0

  mutating func submit(
    process: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64, source: KMetalBackendSource
  ) -> KMetalBackendSubmission {
    submitted.append(source)
    if !submissions.isEmpty { return submissions.removeFirst() }
    next += 1
    return .accepted(serial: next)
  }
  mutating func poll() -> KMetalBackendEvent { events.isEmpty ? .none : events.removeFirst() }
  mutating func revoke() { revoked = true }
}

func scripted(
  _ backend: ScriptedBackend = ScriptedBackend(), textureCapacity: Int = 4,
  operations: UInt64 = KMetalOperation.render,
  lowLatency: Bool = false,
  _ body: (
    inout KMetalPresentationQueue<ScriptedBackend>, inout KMetalContext, inout KMetalTextureTable
  ) -> Void
) {
  var slots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: textureCapacity)
  slots.withUnsafeMutableBufferPointer { slots in
    guard var textures = KMetalTextureTable(slots: slots),
      var context = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: operations),
      var queue = KMetalPresentationQueue(
        context: context, backend: backend, lowLatency: lowLatency)
    else { return XCTFail("queue rejected") }
    body(&queue, &context, &textures)
  }
}

private func textureTable(
  operations: UInt64,
  _ body: (inout KMetalTextureTable, inout KMetalContext) -> Void
) {
  var slots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 8)
  slots.withUnsafeMutableBufferPointer { slots in
    guard var textures = KMetalTextureTable(slots: slots),
      var context = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
    else { return XCTFail("texture setup rejected") }
    body(&textures, &context)
  }
}

final class KMetalPresentationQueueTests: XCTestCase {
  func testTextureMetadataIsExactAndRequired() {
    textureTable(operations: KMetalOperation.render) { textures, context in
      guard
        let texture = textures.create(
          context: context, binding: 9, width: 4, height: 8, depth: 2, layers: 3,
          mipLevels: 4, sampleCount: 2, format: 0x42, layout: 0x17, compression: 0x99,
          usage: KMetalTextureUsage.renderTarget | KMetalTextureUsage.sharing),
        let description = textures.resolve(texture, context: context)
      else { return XCTFail() }
      XCTAssertEqual(description.width, 4)
      XCTAssertEqual(description.height, 8)
      XCTAssertEqual(description.depth, 2)
      XCTAssertEqual(description.layers, 3)
      XCTAssertEqual(description.mipLevels, 4)
      XCTAssertEqual(description.sampleCount, 2)
      XCTAssertEqual(description.format, 0x42)
      XCTAssertEqual(description.layout, 0x17)
      XCTAssertEqual(description.compression, 0x99)
      XCTAssertTrue(description.permitsUsage(KMetalTextureUsage.renderTarget))
      XCTAssertTrue(description.permitsUsage(KMetalTextureUsage.sharing))
      XCTAssertFalse(description.permitsUsage(KMetalTextureUsage.scanout))
      XCTAssertFalse(description.permitsUsage(0))

      func made(
        width: UInt32 = 4, height: UInt32 = 8, depth: UInt32 = 2, layers: UInt32 = 3,
        mipLevels: UInt32 = 4, sampleCount: UInt32 = 2, format: UInt32 = 0x42,
        layout: UInt32 = 0x17, usage: UInt64 = KMetalTextureUsage.renderTarget
      ) -> Bool {
        textures.create(
          context: context, binding: 10, width: width, height: height, depth: depth,
          layers: layers, mipLevels: mipLevels, sampleCount: sampleCount, format: format,
          layout: layout, compression: 0, usage: usage) != nil
      }
      XCTAssertFalse(made(width: 0))
      XCTAssertFalse(made(height: 0))
      XCTAssertFalse(made(depth: 0))
      XCTAssertFalse(made(layers: 0))
      XCTAssertFalse(made(mipLevels: 0))
      XCTAssertFalse(made(sampleCount: 0))
      XCTAssertFalse(made(format: 0))
      XCTAssertFalse(made(layout: 0))
      XCTAssertFalse(made(usage: 0))
      XCTAssertFalse(made(usage: 1 << 20))
      XCTAssertEqual(textures.count, 1, "a refused texture still occupied the table")
    }
  }

  func testTextureUsageNeedsItsOwnOperationClassAuthority() {
    textureTable(operations: KMetalOperation.compute) { textures, context in
      XCTAssertNotNil(
        textures.create(
          context: context, binding: 1, width: 1, height: 1, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.sharing))
      for usage in [
        KMetalTextureUsage.renderTarget, KMetalTextureUsage.scanout,
        KMetalTextureUsage.blitSource, KMetalTextureUsage.blitDestination,
        KMetalTextureUsage.videoReference, KMetalTextureUsage.protected,
      ] {
        XCTAssertNil(
          textures.create(
            context: context, binding: 2, width: 1, height: 1, depth: 1, layers: 1,
            mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
            usage: usage))
      }
    }
    textureTable(operations: KMetalOperation.videoDecode) { textures, context in
      XCTAssertNotNil(
        textures.create(
          context: context, binding: 1, width: 1, height: 1, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.videoReference))
      XCTAssertNil(
        textures.create(
          context: context, binding: 2, width: 1, height: 1, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.protected))
    }
    textureTable(operations: KMetalOperation.protected) { textures, context in
      XCTAssertNotNil(
        textures.create(
          context: context, binding: 1, width: 1, height: 1, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.protected))
    }
  }

  func testDestroyingATextureClosesItBeforeItsMemoryDrains() {
    scripted(textureCapacity: 1) { queue, context, textures in
      guard
        let texture = textures.create(
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource),
        case .submitted(let frame) = queue.present(
          .texture(texture), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail() }

      XCTAssertFalse(textures.destroy(texture, drained: { true }))
      XCTAssertNil(
        textures.resolve(texture, context: context),
        "a texture whose client reference was destroyed still admitted new work")
      XCTAssertEqual(textures.count, 1, "memory in use by the GPU was released")
      XCTAssertNil(
        textures.create(
          context: context, binding: 10, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource),
        "an undrained texture's storage was reused")

      queue.withBackend { $0.events = [.rendered(serial: frame.serial)] }
      XCTAssertEqual(queue.poll(now: 2, textures: &textures), .gpuCompleted(frame, late: false))
      XCTAssertFalse(textures.inUse(texture))
      XCTAssertFalse(
        textures.destroy(texture, drained: { false }),
        "memory was released before CPU mappings and compositor sampling drained")
      XCTAssertEqual(textures.count, 1)
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
      XCTAssertEqual(textures.count, 0)
      XCTAssertNotNil(
        textures.create(
          context: context, binding: 10, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource),
        "a fully drained texture's storage was not reusable")
    }
  }

  func testAPresentationSourceMustMatchTheFamilyProfileExactly() {
    var backend = ScriptedBackend()
    backend.sourceRequirement = KMetalTextureRequirement(
      width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
      sampleCount: 1, format: 7, layout: 9, compression: 0)
    scripted(backend, textureCapacity: 16) { queue, context, textures in
      func make(
        binding: UInt64, depth: UInt32 = 1, layers: UInt32 = 1, mipLevels: UInt32 = 1,
        sampleCount: UInt32 = 1, format: UInt32 = 7, layout: UInt32 = 9,
        compression: UInt32 = 0
      ) -> KMetalTexture? {
        textures.create(
          context: context, binding: binding, width: 4, height: 4, depth: depth,
          layers: layers, mipLevels: mipLevels, sampleCount: sampleCount, format: format,
          layout: layout, compression: compression, usage: KMetalTextureUsage.presentSource)
      }
      var wrong: [KMetalTexture] = []
      let wrongFacts: [(UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32)] = [
        (2, 1, 1, 1, 7, 9, 0),
        (1, 2, 1, 1, 7, 9, 0),
        (1, 1, 2, 1, 7, 9, 0),
        (1, 1, 1, 2, 7, 9, 0),
        (1, 1, 1, 1, 8, 9, 0),
        (1, 1, 1, 1, 7, 8, 0),
        (1, 1, 1, 1, 7, 9, 1),
      ]
      for (index, facts) in wrongFacts.enumerated() {
        guard
          let texture = make(
            binding: UInt64(20 + index), depth: facts.0, layers: facts.1,
            mipLevels: facts.2, sampleCount: facts.3, format: facts.4,
            layout: facts.5, compression: facts.6)
        else { return XCTFail() }
        wrong.append(texture)
      }
      for texture in wrong {
        XCTAssertEqual(
          queue.present(
            .texture(texture), deadline: 9, now: 1, context: context, textures: &textures),
          .refused(.invalidSource))
      }
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0)
      guard
        let valid = make(binding: 30),
        case .submitted = queue.present(
          .texture(valid), deadline: 9, now: 1, context: context, textures: &textures)
      else { return XCTFail("the exact family profile was refused") }
    }
  }

  func testQueueCreationNeedsALiveContextWithItsOperationClasses() {
    func creates(_ context: borrowing KMetalContext, lowLatency: Bool = false) -> Bool {
      if let _ = KMetalPresentationQueue(
        context: context, backend: ScriptedBackend(), lowLatency: lowLatency)
      {
        return true
      }
      return false
    }
    func valid(epoch: UInt64, operations: UInt64) -> Bool {
      if let _ = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: epoch, operations: operations)
      {
        return true
      }
      return false
    }
    guard
      var context = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.compute)
    else { return XCTFail() }
    XCTAssertFalse(creates(context), "a compute-only context presented")
    XCTAssertFalse(valid(epoch: 0, operations: 1))
    XCTAssertFalse(valid(epoch: 7, operations: 1 << 20))
    guard
      var render = KMetalContext(
        process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.render)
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
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource)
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
        let other = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.render),
        let foreign = textures.create(
          context: other, binding: 9, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource),
        let small = textures.create(
          context: context, binding: 10, width: 2, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource),
        let target = textures.create(
          context: context, binding: 11, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.renderTarget),
        let good = textures.create(
          context: context, binding: 12, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource | KMetalTextureUsage.renderTarget)
      else { return XCTFail() }
      XCTAssertNil(
        textures.create(
          context: context, binding: 13, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource), "the table exceeded its storage")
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
          context: context, binding: 14, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource)
      else { return XCTFail() }
      XCTAssertNotEqual(reused, small)
      XCTAssertNil(textures.resolve(small, context: context), "a stale reference resolved")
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
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1, mipLevels: 1,
          sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource)
      else { return XCTFail() }
      XCTAssertEqual(
        queue.present(
          .texture(texture), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.queueLost))
      XCTAssertEqual(queue.event.outcome(of: queue.event.value), .failed)
      XCTAssertEqual(queue.event.value, queue.event.reserved, "a point was left pending")
      XCTAssertTrue(textures.inUse(texture), "memory the device may be reading was freed")
      XCTAssertFalse(textures.destroy(texture, drained: { true }))
      XCTAssertNil(
        textures.resolve(texture, context: context),
        "a destroyed in-flight texture still admitted new work")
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

  func testProtectedPresentationNeedsTheProtectedContextAndNegotiatedLink() {
    var backend = ScriptedBackend()
    backend.outputProtection = .protected(level: 2)
    scripted(
      backend, textureCapacity: 8,
      operations: KMetalOperation.render | KMetalOperation.protected
    ) { queue, context, textures in
      guard
        let protected = textures.create(
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource | KMetalTextureUsage.protected)
      else { return XCTFail("a protected texture was not admitted") }

      queue.withBackend { $0.outputProtection = .unprotected }
      XCTAssertEqual(
        queue.present(
          .texture(protected), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.outputProtection))
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0)
      XCTAssertFalse(textures.inUse(protected), "a refused frame retained its source")
      XCTAssertEqual(queue.event.reserved, 0, "a refused frame reserved a timeline point")

      for state in [KMetalOutputProtection.disconnected, .authenticating, .protected(level: 1)] {
        queue.withBackend { $0.outputProtection = state }
        XCTAssertEqual(
          queue.present(
            .texture(protected), deadline: 9, now: 1, context: context, textures: &textures,
            minimumProtectionLevel: 2),
          .refused(.outputProtection))
      }
      queue.withBackend { $0.outputProtection = .protected(level: 0) }
      XCTAssertEqual(
        queue.present(
          .texture(protected), deadline: 9, now: 1, context: context, textures: &textures),
        .refused(.outputProtection))

      queue.withBackend { $0.outputProtection = .protected(level: 2) }
      guard
        let unprotectedAuthority = KMetalContext(
          process: context.process, adapter: context.adapter, id: context.id,
          epoch: context.epoch, operations: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertEqual(
        queue.present(
          .texture(protected), deadline: 9, now: 1, context: unprotectedAuthority,
          textures: &textures),
        .refused(.missingOperationClass))

      guard
        case .submitted = queue.present(
          .texture(protected), deadline: 9, now: 1, context: context, textures: &textures,
          minimumProtectionLevel: 2)
      else { return XCTFail("the end-to-end protected path was refused") }
      XCTAssertEqual(queue.withBackend { $0.submitted }, [.binding(9)])
    }
  }

  func testAQueuedProtectedFrameFailsExplicitlyWhenProtectionDropsBeforePublication() {
    var backend = ScriptedBackend()
    backend.outputProtection = .protected(level: 2)
    scripted(
      backend, textureCapacity: 4,
      operations: KMetalOperation.render | KMetalOperation.protected
    ) { queue, context, textures in
      guard
        let protected = textures.create(
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource | KMetalTextureUsage.protected)
      else { return XCTFail("a protected texture was not admitted") }
      XCTAssertNil(queue.wait(on: KMetalTimelinePoint(timeline: 4, value: 9), context: context))
      guard
        case .submitted(let frame) = queue.present(
          .texture(protected), deadline: 9, now: 1, context: context, textures: &textures,
          minimumProtectionLevel: 2)
      else { return XCTFail() }
      XCTAssertTrue(textures.inUse(protected))

      queue.withBackend { $0.outputProtection = .unprotected }
      XCTAssertEqual(
        queue.service(now: 2, textures: &textures, reached: { _ in true }, signal: { _ in }),
        .protectionFailed(frame))
      XCTAssertEqual(queue.withBackend { $0.submitted.count }, 0, "the device saw protected content")
      XCTAssertEqual(queue.event.outcome(of: frame.signalValue), .failed)
      XCTAssertFalse(textures.inUse(protected), "memory never submitted stayed pinned")
      XCTAssertFalse(queue.isLost, "a content protection failure poisoned the transport")
      XCTAssertTrue(queue.drawableAvailable)

      guard
        case .submitted(let clear) = queue.present(
          .clear(0), deadline: 9, now: 2, context: context, textures: &textures)
      else { return XCTFail("the queue did not accept later unprotected work") }
      XCTAssertNotEqual(clear.signalValue, frame.signalValue)
    }
  }

  func testAQueuedProtectedFrameIsRecheckedAndPublishedWhileProtectionHolds() {
    var backend = ScriptedBackend()
    backend.outputProtection = .protected(level: 3)
    scripted(
      backend, textureCapacity: 4,
      operations: KMetalOperation.render | KMetalOperation.protected
    ) { queue, context, textures in
      guard
        let protected = textures.create(
          context: context, binding: 9, width: 4, height: 4, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 1, layout: 1, compression: 0,
          usage: KMetalTextureUsage.presentSource | KMetalTextureUsage.protected)
      else { return XCTFail("a protected texture was not admitted") }
      XCTAssertNil(queue.wait(on: KMetalTimelinePoint(timeline: 4, value: 9), context: context))
      guard
        case .submitted(let frame) = queue.present(
          .texture(protected), deadline: 9, now: 1, context: context, textures: &textures,
          minimumProtectionLevel: 2)
      else { return XCTFail() }
      queue.withBackend { $0.outputProtection = .protected(level: 3) }
      guard
        case .deferredPublication(let published) = queue.service(
          now: 2, textures: &textures, reached: { _ in true }, signal: { _ in })
      else { return XCTFail("a still-protected frame was not published") }
      XCTAssertEqual(published.signalValue, frame.signalValue)
      XCTAssertEqual(queue.withBackend { $0.submitted }, [.binding(9)])
    }
  }
}
