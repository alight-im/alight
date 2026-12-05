import TarwinKMetal
import XCTest

private func videoDescriptor(
  kind: KMetalVideoSessionKind = .decode, codec: UInt32 = 7, profile: UInt32 = 2,
  level: UInt32 = 5, minWidth: UInt32 = 64, maxWidth: UInt32 = 1920,
  minHeight: UInt32 = 64, maxHeight: UInt32 = 1080, referenceCapacity: UInt32 = 4,
  outputFormat: UInt32 = 3, protected: Bool = false
) -> KMetalVideoSessionDescriptor {
  guard let descriptor = KMetalVideoSessionDescriptor(
    kind: kind, codec: codec, profile: profile, level: level,
    minWidth: minWidth, maxWidth: maxWidth, minHeight: minHeight, maxHeight: maxHeight,
    referenceCapacity: referenceCapacity, outputFormat: outputFormat, protected: protected)
  else { fatalError("test descriptor refused") }
  return descriptor
}

private func videoCapability(
  kind: KMetalVideoSessionKind = .decode, codec: UInt32 = 7, profile: UInt32 = 2,
  level: UInt32 = 5, minWidth: UInt32 = 32, maxWidth: UInt32 = 4096,
  minHeight: UInt32 = 32, maxHeight: UInt32 = 2160, referenceCapacity: UInt32 = 8,
  outputFormat: UInt32 = 3, isolated: Bool = true, protectedPath: Bool = false
) -> KMetalVideoCapability {
  KMetalVideoCapability(
    kind: kind, codec: codec, profile: profile, level: level,
    minWidth: minWidth, maxWidth: maxWidth, minHeight: minHeight, maxHeight: maxHeight,
    referenceCapacity: referenceCapacity, outputFormat: outputFormat,
    isolated: isolated, protectedPath: protectedPath)
}

private let videoOperations = KMetalOperation.videoDecode | KMetalOperation.videoEncode
  | KMetalOperation.protected

private func withSessions(
  capacity: Int = 16, operations: UInt64 = KMetalOperation.videoDecode,
  textureCount: Int = 8,
  _ body: (inout KMetalVideoSessionTable, inout KMetalTextureTable, inout KMetalContext) -> Void
) {
  var sessionSlots = [KMetalVideoSessionSlot](repeating: KMetalVideoSessionSlot(), count: capacity)
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: textureCount)
  sessionSlots.withUnsafeMutableBufferPointer { sessionSlots in
    textureSlots.withUnsafeMutableBufferPointer { textureSlots in
      guard
        var sessions = KMetalVideoSessionTable(slots: sessionSlots),
        var textures = KMetalTextureTable(slots: textureSlots),
        var context = KMetalContext(process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
      else { return XCTFail("setup refused") }
      body(&sessions, &textures, &context)
    }
  }
}

private func videoTexture(
  _ textures: inout KMetalTextureTable, context: borrowing KMetalContext,
  binding: UInt64 = 71, usage: UInt64 = KMetalTextureUsage.videoReference
) -> KMetalTexture? {
  textures.create(
    context: context, binding: binding, width: 1920, height: 1080, depth: 1, layers: 1,
    mipLevels: 1, sampleCount: 1, format: 3, layout: 1, compression: 0, usage: usage)
}

/// Explicit video session admission, object composition and drain-gated
/// destruction (Tarwin.md sections 22.6 and 22.11).
final class KMetalVideoSessionTests: XCTestCase {
  func testACapabilityAdmittedSessionResolvesToItsExactShape() {
    withSessions { sessions, _, context in
      guard
        let session = sessions.create(
          context: context, capability: videoCapability(), descriptor: videoDescriptor()),
        let resolved = sessions.resolve(session, context: context)
      else { return XCTFail("valid session refused") }

      XCTAssertEqual(resolved.kind, .decode)
      XCTAssertEqual(resolved.codec, 7)
      XCTAssertEqual(resolved.profile, 2)
      XCTAssertEqual(resolved.level, 5)
      XCTAssertEqual(resolved.minWidth, 64)
      XCTAssertEqual(resolved.maxWidth, 1920)
      XCTAssertEqual(resolved.referenceCapacity, 4)
      XCTAssertEqual(resolved.outputFormat, 3)
      XCTAssertFalse(resolved.protected)
      XCTAssertEqual(sessions.count, 1)
    }
  }

  func testHardwareWithoutTheExactShapeIsolationOrProtectedPathRefusesCreation() {
    withSessions { sessions, _, context in
      func admitted(
        _ capability: KMetalVideoCapability,
        descriptor: KMetalVideoSessionDescriptor = videoDescriptor()
      ) -> Bool {
        sessions.create(context: context, capability: capability, descriptor: descriptor) != nil
      }

      XCTAssertFalse(admitted(videoCapability(kind: .encode)))
      XCTAssertFalse(admitted(videoCapability(codec: 8)))
      XCTAssertFalse(admitted(videoCapability(profile: 3)))
      XCTAssertFalse(admitted(videoCapability(level: 6)))
      XCTAssertFalse(admitted(videoCapability(outputFormat: 4)))
      XCTAssertFalse(admitted(videoCapability(maxWidth: 1024)))
      XCTAssertFalse(admitted(videoCapability(minWidth: 128)))
      XCTAssertFalse(admitted(videoCapability(maxHeight: 720)))
      XCTAssertFalse(admitted(videoCapability(referenceCapacity: 2)))
      XCTAssertFalse(admitted(videoCapability(isolated: false)))
      XCTAssertFalse(
        admitted(
          videoCapability(protectedPath: false), descriptor: videoDescriptor(protected: true)))
      XCTAssertEqual(sessions.count, 0)
    }
  }

  func testASessionNeedsTheExactOperationClassesOfItsLiveContext() {
    withSessions(operations: KMetalOperation.render) { sessions, _, context in
      XCTAssertNil(
        sessions.create(context: context, capability: videoCapability(), descriptor: videoDescriptor()))
    }
    withSessions(operations: KMetalOperation.videoEncode) { sessions, _, context in
      XCTAssertNil(
        sessions.create(context: context, capability: videoCapability(), descriptor: videoDescriptor()))
      XCTAssertNotNil(
        sessions.create(
          context: context, capability: videoCapability(kind: .encode),
          descriptor: videoDescriptor(kind: .encode)))
    }
    withSessions(operations: KMetalOperation.videoDecode) { sessions, _, context in
      XCTAssertNil(
        sessions.create(
          context: context, capability: videoCapability(protectedPath: true),
          descriptor: videoDescriptor(protected: true)))
    }
    withSessions(operations: videoOperations) { sessions, _, context in
      XCTAssertNotNil(
        sessions.create(
          context: context, capability: videoCapability(protectedPath: true),
          descriptor: videoDescriptor(protected: true)))
    }
  }

  func testASessionResolvesOnlyInItsOwnLiveContextAndEpoch() {
    withSessions { sessions, _, context in
      guard
        let stranger = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.videoDecode),
        let session = sessions.create(
          context: context, capability: videoCapability(), descriptor: videoDescriptor())
      else { return XCTFail() }
      XCTAssertNil(sessions.resolve(session, context: stranger))
      guard
        let successor = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 8, operations: KMetalOperation.videoDecode)
      else { return XCTFail() }
      XCTAssertNil(sessions.resolve(session, context: successor))
      context.indicate(.reset)
      XCTAssertNil(sessions.resolve(session, context: context))
      XCTAssertFalse(sessions.beginUse(session, context: context))
    }
  }

  func testAnObjectMustBeAProtectedMatchingVideoReferenceOfTheSameContext() {
    withSessions(operations: videoOperations) { sessions, textures, context in
      guard
        let session = sessions.create(
          context: context, capability: videoCapability(), descriptor: videoDescriptor()),
        let reference = videoTexture(&textures, context: context),
        let renderOnly = videoTexture(
          &textures, context: context, binding: 72, usage: KMetalTextureUsage.sharing),
        let protectedReference = videoTexture(
          &textures, context: context, binding: 73,
          usage: KMetalTextureUsage.videoReference | KMetalTextureUsage.protected)
      else { return XCTFail() }

      XCTAssertTrue(
        sessions.validate(texture: reference, in: session, context: context, textures: textures))
      XCTAssertFalse(
        sessions.validate(texture: renderOnly, in: session, context: context, textures: textures))
      XCTAssertFalse(
        sessions.validate(
          texture: protectedReference, in: session, context: context, textures: textures))

      guard
        let protectedSession = sessions.create(
          context: context, capability: videoCapability(protectedPath: true),
          descriptor: videoDescriptor(protected: true))
      else { return XCTFail("protected session refused") }
      XCTAssertTrue(
        sessions.validate(
          texture: protectedReference, in: protectedSession, context: context, textures: textures))
      XCTAssertFalse(
        sessions.validate(
          texture: reference, in: protectedSession, context: context, textures: textures))

      guard
        let stranger = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: videoOperations),
        let foreign = videoTexture(&textures, context: stranger, binding: 74)
      else { return XCTFail() }
      XCTAssertFalse(
        sessions.validate(texture: foreign, in: session, context: context, textures: textures))
    }
  }

  func testClosingEndsTheReferenceAtOnceAndDrainsBehindUsesAndEvidence() {
    withSessions { sessions, _, context in
      guard
        let session = sessions.create(
          context: context, capability: videoCapability(), descriptor: videoDescriptor())
      else { return XCTFail() }
      XCTAssertTrue(sessions.beginUse(session, context: context))

      var drained = false
      XCTAssertEqual(sessions.close(session) { drained }, .draining)
      XCTAssertNil(sessions.resolve(session, context: context))
      XCTAssertFalse(sessions.beginUse(session, context: context))
      XCTAssertEqual(sessions.count, 1)

      sessions.endUse(session)
      XCTAssertEqual(sessions.close(session) { drained }, .draining)
      drained = true
      XCTAssertEqual(sessions.close(session) { drained }, .released)
      XCTAssertEqual(sessions.count, 0)
      XCTAssertEqual(sessions.close(session) { true }, .refused)
    }
  }

  func testAReusedSlotCannotBeResolvedByTheRetiredGeneration() {
    withSessions(capacity: 1, operations: videoOperations) { sessions, _, context in
      guard
        let first = sessions.create(
          context: context, capability: videoCapability(), descriptor: videoDescriptor())
      else { return XCTFail() }
      XCTAssertEqual(sessions.close(first) { true }, .released)
      guard
        let second = sessions.create(
          context: context, capability: videoCapability(kind: .encode),
          descriptor: videoDescriptor(kind: .encode))
      else { return XCTFail("reuse refused") }
      XCTAssertNotEqual(first, second)
      XCTAssertNil(sessions.resolve(first, context: context))
      XCTAssertEqual(sessions.resolve(second, context: context)?.kind, .encode)
    }
  }

  func testATableFullOfSessionsRefusesOneMore() {
    withSessions(capacity: 2) { sessions, _, context in
      XCTAssertNotNil(
        sessions.create(context: context, capability: videoCapability(), descriptor: videoDescriptor()))
      XCTAssertNotNil(
        sessions.create(context: context, capability: videoCapability(), descriptor: videoDescriptor()))
      XCTAssertNil(
        sessions.create(context: context, capability: videoCapability(), descriptor: videoDescriptor()))
      XCTAssertEqual(sessions.count, 2)
    }
  }
}

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func videoNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// The per-round create/resolve/close cost of batches of sessions in one
/// table of 64 slots, best time per batch in nanoseconds for each round.
/// Sessions are admitted in waves and closed again, so a scan over slots or
/// history would pay the table size or the retired generation count.
private func kMetalVideoSessionRoundCosts(rounds: Int, batch: Int) -> [UInt64]? {
  let sessionSlots = UnsafeMutableBufferPointer<KMetalVideoSessionSlot>.allocate(capacity: 64)
  sessionSlots.initialize(repeating: KMetalVideoSessionSlot())
  defer {
    sessionSlots.deinitialize()
    sessionSlots.deallocate()
  }
  guard var sessions = KMetalVideoSessionTable(slots: sessionSlots),
    let context = KMetalContext(
      process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.videoDecode)
  else { return nil }
  var admitted = [KMetalVideoSession]()
  admitted.reserveCapacity(batch)
  var costs = [UInt64]()
  for _ in 0..<rounds {
    var best = UInt64.max
    for _ in 0..<3 {
      let start = videoNanoseconds()
      for _ in 0..<batch {
        guard
          let session = sessions.create(
            context: context, capability: videoCapability(), descriptor: videoDescriptor()),
          sessions.resolve(session, context: context) != nil
        else { return nil }
        admitted.append(session)
      }
      for session in admitted {
        guard sessions.close(session) { true } == .released else { return nil }
      }
      admitted.removeAll(keepingCapacity: true)
      best = min(best, videoNanoseconds() - start)
    }
    costs.append(best)
  }
  return costs
}

/// Flat admission, resolution and drain cost over thousands of retired
/// sessions, so table cost cannot depend on how many sessions exist or
/// existed.
final class KMetalVideoSessionScaleBenchmarkTests: XCTestCase {
  func testCreateResolveCloseStaysFlatOverThousandsOfGenerations() {
    guard let costs = kMetalVideoSessionRoundCosts(rounds: 8, batch: 64), costs.count == 8,
      let first = costs.first, let last = costs.last
    else { return XCTFail("video session benchmark setup refused") }
    print(
      "kmetal video session round: \(Double(first) / (64 * 3)) ns per operation first, "
        + "\(Double(last) / (64 * 3)) after \(7 * 3 * 64) retired admissions")
    XCTAssertLessThanOrEqual(
      last, first * 4 + 1_000_000, "session cost grew from \(first) to \(last) ns per round")
  }
}
