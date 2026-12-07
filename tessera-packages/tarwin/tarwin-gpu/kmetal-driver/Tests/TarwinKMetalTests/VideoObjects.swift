import TarwinKMetal
import XCTest

private func objectVideoDescriptor(
  kind: KMetalVideoSessionKind = .decode, referenceCapacity: UInt32 = 2,
  outputFormat: UInt32 = 3, protected: Bool = false
) -> KMetalVideoSessionDescriptor {
  guard let descriptor = KMetalVideoSessionDescriptor(
    kind: kind, codec: 7, profile: 2, level: 5,
    minWidth: 64, maxWidth: 1920, minHeight: 64, maxHeight: 1080,
    referenceCapacity: referenceCapacity, outputFormat: outputFormat, protected: protected)
  else { fatalError("test descriptor refused") }
  return descriptor
}

private func objectVideoCapability(
  kind: KMetalVideoSessionKind = .decode, outputFormat: UInt32 = 3,
  isolated: Bool = true, protectedPath: Bool = false
) -> KMetalVideoCapability {
  KMetalVideoCapability(
    kind: kind, codec: 7, profile: 2, level: 5,
    minWidth: 32, maxWidth: 4096, minHeight: 32, maxHeight: 2160,
    referenceCapacity: 8, outputFormat: outputFormat,
    isolated: isolated, protectedPath: protectedPath)
}

private let objectOperations = KMetalOperation.videoDecode | KMetalOperation.videoEncode
  | KMetalOperation.protected

private func withVideoObjects(
  sessionCapacity: Int = 4, objectCapacity: Int = 16,
  textureCapacity: Int = 16, bufferCapacity: Int = 16,
  operations: UInt64 = objectOperations,
  _ body: (
    inout KMetalVideoSessionTable, inout KMetalVideoObjectTable,
    inout KMetalTextureTable, inout KMetalBufferTable, inout KMetalAddressAllocator,
    inout KMetalContext
  ) -> Void
) {
  var sessionSlots = [KMetalVideoSessionSlot](repeating: KMetalVideoSessionSlot(), count: sessionCapacity)
  var objectSlots = [KMetalVideoObjectSlot](repeating: KMetalVideoObjectSlot(), count: objectCapacity)
  var objectSessionSlots = [KMetalVideoObjectSessionSlot](
    repeating: KMetalVideoObjectSessionSlot(), count: sessionCapacity)
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: textureCapacity)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: bufferCapacity)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 32)
  sessionSlots.withUnsafeMutableBufferPointer { sessionSlots in
    objectSlots.withUnsafeMutableBufferPointer { objectSlots in
      objectSessionSlots.withUnsafeMutableBufferPointer { objectSessionSlots in
        textureSlots.withUnsafeMutableBufferPointer { textureSlots in
          bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
            addressSlots.withUnsafeMutableBufferPointer { addressSlots in
              guard
                var sessions = KMetalVideoSessionTable(slots: sessionSlots),
                var objects = KMetalVideoObjectTable(
                  slots: objectSlots, sessionSlots: objectSessionSlots),
                var textures = KMetalTextureTable(slots: textureSlots),
                var buffers = KMetalBufferTable(slots: bufferSlots),
                var space = KMetalAddressAllocator(
                  base: 0x5200_0000_0000, bytes: 1 << 24, granuleBytes: 0x1000,
                  slots: addressSlots),
                var context = KMetalContext(
                  process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
              else { return XCTFail("video object setup refused") }
              body(&sessions, &objects, &textures, &buffers, &space, &context)
            }
          }
        }
      }
    }
  }
}

private func videoObjectSession(
  _ sessions: inout KMetalVideoSessionTable, context: borrowing KMetalContext,
  kind: KMetalVideoSessionKind = .decode, referenceCapacity: UInt32 = 2,
  outputFormat: UInt32 = 3, protected: Bool = false
) -> KMetalVideoSession? {
  sessions.create(
    context: context,
    capability: objectVideoCapability(
      kind: kind, outputFormat: outputFormat, protectedPath: protected),
    descriptor: objectVideoDescriptor(
      kind: kind, referenceCapacity: referenceCapacity,
      outputFormat: outputFormat, protected: protected))
}

private func objectBuffer(
  _ buffers: inout KMetalBufferTable, space: inout KMetalAddressAllocator,
  context: borrowing KMetalContext, binding: UInt64, access: UInt64,
  bytes: UInt64 = 0x1000
) -> KMetalBuffer? {
  buffers.create(context: context, space: &space, binding: binding, bytes: bytes, access: access)
}

private func objectTexture(
  _ textures: inout KMetalTextureTable, context: borrowing KMetalContext,
  binding: UInt64, width: UInt32 = 1920, height: UInt32 = 1080,
  format: UInt32 = 3, usage: UInt64 = KMetalTextureUsage.videoReference
) -> KMetalTexture? {
  textures.create(
    context: context, binding: binding, width: width, height: height, depth: 1,
    layers: 1, mipLevels: 1, sampleCount: 1, format: format, layout: 1,
    compression: 0, usage: usage)
}

/// Explicit video object admission and exact drain-gated lifetimes
/// (Tarwin.md sections 22.6 and 22.11).
final class KMetalVideoObjectTests: XCTestCase {
  func testExplicitObjectsResolveToTheirFrozenAdmissionFacts() {
    withVideoObjects { sessions, objects, textures, buffers, space, context in
      guard
        let session = videoObjectSession(&sessions, context: context),
        let bitstream = objectBuffer(
          &buffers, space: &space, context: context, binding: 71,
          access: KMetalBufferAccess.deviceRead),
        let entropy = objectBuffer(
          &buffers, space: &space, context: context, binding: 72,
          access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite),
        let referenceTexture = objectTexture(&textures, context: context, binding: 73),
        let outputTexture = objectTexture(&textures, context: context, binding: 74)
      else { return XCTFail("resource setup refused") }

      guard
        let input = objects.createBuffer(
          session: session, role: .bitstreamInput, buffer: bitstream,
          protectedMemory: false, context: context, sessions: sessions, buffers: &buffers),
        let entropyObject = objects.createBuffer(
          session: session, role: .entropyState, buffer: entropy,
          protectedMemory: false, context: context, sessions: sessions, buffers: &buffers),
        let reference = objects.createTexture(
          session: session, role: .referenceFrame, texture: referenceTexture,
          context: context, sessions: sessions, textures: &textures),
        let output = objects.createTexture(
          session: session, role: .outputImage, texture: outputTexture,
          context: context, sessions: sessions, textures: &textures)
      else { return XCTFail("valid video objects refused") }

      XCTAssertEqual(objects.count, 4)
      XCTAssertEqual(objects.activeReferences(for: session), 1)
      guard
        let inputFacts = objects.resolve(input, context: context, sessions: sessions),
        let entropyFacts = objects.resolve(entropyObject, context: context, sessions: sessions),
        let referenceFacts = objects.resolve(reference, context: context, sessions: sessions),
        let outputFacts = objects.resolve(output, context: context, sessions: sessions)
      else { return XCTFail("valid video objects did not resolve") }
      XCTAssertEqual(inputFacts.role, .bitstreamInput)
      XCTAssertEqual(inputFacts.storage, .buffer)
      XCTAssertEqual(inputFacts.binding, 71)
      XCTAssertEqual(inputFacts.bytes, 0x1000)
      XCTAssertEqual(inputFacts.access, KMetalBufferAccess.deviceRead)
      XCTAssertEqual(entropyFacts.access,
        KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite)
      XCTAssertEqual(referenceFacts.storage, .texture)
      XCTAssertEqual(referenceFacts.binding, 73)
      XCTAssertEqual(referenceFacts.width, 1920)
      XCTAssertEqual(referenceFacts.height, 1080)
      XCTAssertEqual(referenceFacts.usage, KMetalTextureUsage.videoReference)
      XCTAssertEqual(outputFacts.format, 3)
      XCTAssertFalse(outputFacts.protectedMemory)
    }
  }

  func testImpossibleRolesDirectionsFormatsProtectionAndCapacityAreRefused() {
    withVideoObjects { sessions, objects, textures, buffers, space, context in
      guard
        let session = videoObjectSession(&sessions, context: context),
        let readBuffer = objectBuffer(
          &buffers, space: &space, context: context, binding: 81,
          access: KMetalBufferAccess.deviceRead),
        let writeOnlyBuffer = objectBuffer(
          &buffers, space: &space, context: context, binding: 82,
          access: KMetalBufferAccess.deviceWrite),
        let normalTexture = objectTexture(&textures, context: context, binding: 83),
        let wrongFormat = objectTexture(&textures, context: context, binding: 84, format: 4),
        let tooSmall = objectTexture(
          &textures, context: context, binding: 85, width: 32, height: 32),
        let notVideo = objectTexture(
          &textures, context: context, binding: 86, usage: KMetalTextureUsage.sharing),
        let protectedTexture = objectTexture(
          &textures, context: context, binding: 87,
          usage: KMetalTextureUsage.videoReference | KMetalTextureUsage.protected)
      else { return XCTFail("resource setup refused") }

      XCTAssertNil(objects.createTexture(
        session: session, role: .bitstreamInput, texture: normalTexture,
        context: context, sessions: sessions, textures: &textures))
      XCTAssertNil(objects.createBuffer(
        session: session, role: .referenceFrame, buffer: readBuffer,
        protectedMemory: false, context: context, sessions: sessions, buffers: &buffers))
      XCTAssertNil(objects.createBuffer(
        session: session, role: .bitstreamInput, buffer: writeOnlyBuffer,
        protectedMemory: false, context: context, sessions: sessions, buffers: &buffers))
      XCTAssertNil(objects.createBuffer(
        session: session, role: .entropyState, buffer: readBuffer,
        protectedMemory: false, context: context, sessions: sessions, buffers: &buffers))
      XCTAssertNil(objects.createBuffer(
        session: session, role: .bitstreamInput, buffer: readBuffer,
        protectedMemory: true, context: context, sessions: sessions, buffers: &buffers))
      XCTAssertNil(objects.createTexture(
        session: session, role: .outputImage, texture: wrongFormat,
        context: context, sessions: sessions, textures: &textures))
      XCTAssertNil(objects.createTexture(
        session: session, role: .referenceFrame, texture: tooSmall,
        context: context, sessions: sessions, textures: &textures))
      XCTAssertNil(objects.createTexture(
        session: session, role: .referenceFrame, texture: notVideo,
        context: context, sessions: sessions, textures: &textures))
      XCTAssertNil(objects.createTexture(
        session: session, role: .referenceFrame, texture: protectedTexture,
        context: context, sessions: sessions, textures: &textures))

      guard
        let first = objects.createTexture(
          session: session, role: .referenceFrame, texture: normalTexture,
          context: context, sessions: sessions, textures: &textures),
        let secondTexture = objectTexture(&textures, context: context, binding: 88),
        let second = objects.createTexture(
          session: session, role: .referenceFrame, texture: secondTexture,
          context: context, sessions: sessions, textures: &textures),
        let thirdTexture = objectTexture(&textures, context: context, binding: 89)
      else { return XCTFail("reference setup refused") }
      XCTAssertNil(objects.createTexture(
        session: session, role: .referenceFrame, texture: thirdTexture,
        context: context, sessions: sessions, textures: &textures),
        "reference capacity admitted one frame too many")
      XCTAssertEqual(objects.activeReferences(for: session), 2)
      _ = objects.close(
        first, sessions: sessions, buffers: &buffers, textures: &textures,
        referencesDrained: { true })
      XCTAssertEqual(objects.activeReferences(for: session), 1)
      XCTAssertNotNil(objects.createTexture(
        session: session, role: .referenceFrame, texture: thirdTexture,
        context: context, sessions: sessions, textures: &textures))
      XCTAssertNotNil(objects.resolve(second, context: context, sessions: sessions))
    }
  }

  func testObjectsResolveOnlyForTheirLiveSessionContextAndEpoch() {
    withVideoObjects { sessions, objects, textures, buffers, space, context in
      guard
        let session = videoObjectSession(&sessions, context: context),
        let texture = objectTexture(&textures, context: context, binding: 91),
        let object = objects.createTexture(
          session: session, role: .referenceFrame, texture: texture,
          context: context, sessions: sessions, textures: &textures),
        let stranger = KMetalContext(
          process: 5, adapter: 31, id: 45, epoch: 7, operations: objectOperations),
        let successor = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 8, operations: objectOperations),
        let otherSession = videoObjectSession(&sessions, context: context)
      else { return XCTFail("setup refused") }

      XCTAssertNil(objects.resolve(object, context: stranger, sessions: sessions))
      XCTAssertNil(objects.resolve(object, context: successor, sessions: sessions))
      XCTAssertNotNil(objects.resolve(object, context: context, sessions: sessions))
      _ = sessions.close(otherSession) { true }
      context.indicate(.reset)
      XCTAssertNil(objects.resolve(object, context: context, sessions: sessions))
      XCTAssertFalse(objects.beginUse(object, context: context, sessions: sessions))
    }
  }

  func testAdmissionRetainsResourceMemoryUntilObjectAndDeviceReferencesDrain() {
    withVideoObjects { sessions, objects, textures, buffers, space, context in
      guard
        let session = videoObjectSession(&sessions, context: context),
        let bitstream = objectBuffer(
          &buffers, space: &space, context: context, binding: 101,
          access: KMetalBufferAccess.deviceRead),
        let texture = objectTexture(&textures, context: context, binding: 102),
        let input = objects.createBuffer(
          session: session, role: .bitstreamInput, buffer: bitstream,
          protectedMemory: false, context: context, sessions: sessions, buffers: &buffers),
        let image = objects.createTexture(
          session: session, role: .outputImage, texture: texture,
          context: context, sessions: sessions, textures: &textures)
      else { return XCTFail("setup refused") }

      XCTAssertEqual(
        buffers.close(bitstream, space: &space, drained: { true }, invalidated: { true }),
        .draining,
        "client close freed a bitstream buffer retained by the video object")
      XCTAssertFalse(
        textures.destroy(texture, drained: { true }),
        "client destroy freed an output image retained by the video object")
      XCTAssertNotNil(objects.resolve(input, context: context, sessions: sessions))
      XCTAssertNotNil(objects.resolve(image, context: context, sessions: sessions))

      XCTAssertTrue(objects.beginUse(input, context: context, sessions: sessions))
      var familyReferencesGone = false
      XCTAssertEqual(
        objects.close(
          input, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { familyReferencesGone }),
        .draining)
      XCTAssertNil(objects.resolve(input, context: context, sessions: sessions))
      objects.endUse(input)
      XCTAssertEqual(
        objects.close(
          input, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { familyReferencesGone }),
        .draining)
      familyReferencesGone = true
      XCTAssertEqual(
        objects.close(
          input, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { familyReferencesGone }),
        .released)
      XCTAssertEqual(
        buffers.close(bitstream, space: &space, drained: { true }, invalidated: { true }),
        .released,
        "the underlying buffer did not drain after the exact object lifetime ended")

      XCTAssertEqual(
        objects.close(
          image, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { true }),
        .released)
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
    }
  }

  func testClosingOneSessionEndsExactlyItsObjectsWithoutScanningAnotherSession() {
    withVideoObjects { sessions, objects, textures, buffers, space, context in
      guard
        let firstSession = videoObjectSession(&sessions, context: context),
        let secondSession = videoObjectSession(&sessions, context: context),
        let firstTexture = objectTexture(&textures, context: context, binding: 111),
        let secondTexture = objectTexture(&textures, context: context, binding: 112),
        let first = objects.createTexture(
          session: firstSession, role: .referenceFrame, texture: firstTexture,
          context: context, sessions: sessions, textures: &textures),
        let second = objects.createTexture(
          session: secondSession, role: .referenceFrame, texture: secondTexture,
          context: context, sessions: sessions, textures: &textures)
      else { return XCTFail("setup refused") }

      var drainFirst = false
      XCTAssertFalse(objects.closeSession(
        firstSession, sessions: sessions, buffers: &buffers, textures: &textures,
        referencesDrained: { object in object != first || drainFirst }))
      XCTAssertNil(objects.resolve(first, context: context, sessions: sessions))
      XCTAssertNotNil(objects.resolve(second, context: context, sessions: sessions))
      XCTAssertEqual(objects.activeReferences(for: firstSession), 0)
      XCTAssertEqual(objects.activeReferences(for: secondSession), 1)
      XCTAssertFalse(objects.referencesDrained(for: firstSession))

      drainFirst = true
      XCTAssertTrue(objects.closeSession(
        firstSession, sessions: sessions, buffers: &buffers, textures: &textures,
        referencesDrained: { object in object != first || drainFirst }))
      XCTAssertTrue(objects.referencesDrained(for: firstSession))
      XCTAssertNotNil(objects.resolve(second, context: context, sessions: sessions))
    }
  }

  func testAReusedObjectSlotCannotBeResolvedByTheRetiredGeneration() {
    withVideoObjects(objectCapacity: 1) { sessions, objects, textures, buffers, space, context in
      guard
        let session = videoObjectSession(&sessions, context: context),
        let firstTexture = objectTexture(&textures, context: context, binding: 121),
        let secondTexture = objectTexture(&textures, context: context, binding: 122),
        let first = objects.createTexture(
          session: session, role: .outputImage, texture: firstTexture,
          context: context, sessions: sessions, textures: &textures)
      else { return XCTFail("setup refused") }
      XCTAssertEqual(
        objects.close(
          first, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { true }),
        .released)
      guard let second = objects.createTexture(
        session: session, role: .outputImage, texture: secondTexture,
        context: context, sessions: sessions, textures: &textures)
      else { return XCTFail("generation-safe reuse refused") }
      XCTAssertNotEqual(first, second)
      XCTAssertNil(objects.resolve(first, context: context, sessions: sessions))
      XCTAssertNotNil(objects.resolve(second, context: context, sessions: sessions))
      XCTAssertEqual(
        objects.close(
          first, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { true }),
        .refused)
    }
  }
}

/// Object admission is on video command submission paths. Churn must stay
/// flat beside the maximum fixed-table population rather than scanning live
/// or retired objects.
final class KMetalVideoObjectScaleBenchmarkTests: XCTestCase {
  func testObjectAdmissionResolutionUseAndReleaseStayFlatAtScale() {
    withVideoObjects(sessionCapacity: 1, objectCapacity: 4096, textureCapacity: 2, bufferCapacity: 2) {
      sessions, objects, textures, buffers, space, context in
      guard
        let session = videoObjectSession(&sessions, context: context),
        let bitstream = objectBuffer(
          &buffers, space: &space, context: context, binding: 131,
          access: KMetalBufferAccess.deviceRead)
      else { return XCTFail("setup refused") }

      // Populate most of the fixed table before measuring churn. If lookup
      // or release scanned live or retired objects, the measured iterations
      // would degrade beside this population; direct-indexed tickets do not.
      var retained: [KMetalVideoObject] = []
      retained.reserveCapacity(3000)
      for _ in 0..<3000 {
        guard let object = objects.createBuffer(
          session: session, role: .bitstreamInput, buffer: bitstream,
          protectedMemory: false, context: context, sessions: sessions, buffers: &buffers)
        else { return XCTFail("population admission refused") }
        retained.append(object)
      }
      XCTAssertEqual(objects.count, 3000)

      flat("kmetal video object create+resolve+use+release", iterations: 24_000, batch: 3000) { _ in
        guard
          let object = objects.createBuffer(
            session: session, role: .bitstreamInput, buffer: bitstream,
            protectedMemory: false, context: context, sessions: sessions, buffers: &buffers),
          objects.resolve(object, context: context, sessions: sessions) != nil,
          objects.beginUse(object, context: context, sessions: sessions)
        else { return false }
        objects.endUse(object)
        return objects.close(
          object, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { true }) == .released
      }
      for object in retained {
        XCTAssertEqual(
          objects.close(
            object, sessions: sessions, buffers: &buffers, textures: &textures,
            referencesDrained: { true }),
          .released)
      }
      XCTAssertEqual(objects.count, 0)
    }
  }
}
