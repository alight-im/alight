import TarwinKMetal
import XCTest

private func commandVideoDescriptor(
  kind: KMetalVideoSessionKind = .decode, referenceCapacity: UInt32 = 4,
  outputFormat: UInt32 = 3, protected: Bool = false
) -> KMetalVideoSessionDescriptor {
  guard let descriptor = KMetalVideoSessionDescriptor(
    kind: kind, codec: 7, profile: 2, level: 5,
    minWidth: 64, maxWidth: 1920, minHeight: 64, maxHeight: 1080,
    referenceCapacity: referenceCapacity, outputFormat: outputFormat, protected: protected)
  else { fatalError("test descriptor refused") }
  return descriptor
}

private func commandVideoCapability(
  kind: KMetalVideoSessionKind = .decode, protectedPath: Bool = false
) -> KMetalVideoCapability {
  KMetalVideoCapability(
    kind: kind, codec: 7, profile: 2, level: 5,
    minWidth: 32, maxWidth: 4096, minHeight: 32, maxHeight: 2160,
    referenceCapacity: 8, outputFormat: 3, isolated: true, protectedPath: protectedPath)
}

private func withVideoCommandRig(
  operations: UInt64 = KMetalOperation.videoDecode | KMetalOperation.videoEncode
    | KMetalOperation.protected,
  _ body: (
    inout KMetalVideoSessionTable, inout KMetalVideoObjectTable,
    inout KMetalTextureTable, inout KMetalBufferTable,
    inout KMetalPipelineTable, inout KMetalAddressAllocator, inout KMetalContext,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var sessionSlots = [KMetalVideoSessionSlot](repeating: KMetalVideoSessionSlot(), count: 4)
  var objectSlots = [KMetalVideoObjectSlot](repeating: KMetalVideoObjectSlot(), count: 32)
  var objectSessionSlots = [KMetalVideoObjectSessionSlot](
    repeating: KMetalVideoObjectSessionSlot(), count: 4)
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 24)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 6)
  var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: 2)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 8)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: 6)
  sessionSlots.withUnsafeMutableBufferPointer { sessionSlots in
    objectSlots.withUnsafeMutableBufferPointer { objectSlots in
      objectSessionSlots.withUnsafeMutableBufferPointer { objectSessionSlots in
        textureSlots.withUnsafeMutableBufferPointer { textureSlots in
          bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
            pipelineSlots.withUnsafeMutableBufferPointer { pipelineSlots in
              addressSlots.withUnsafeMutableBufferPointer { addressSlots in
                commands.withUnsafeMutableBufferPointer { commands in
                  guard
                    var sessions = KMetalVideoSessionTable(slots: sessionSlots),
                    var objects = KMetalVideoObjectTable(
                      slots: objectSlots, sessionSlots: objectSessionSlots),
                    var textures = KMetalTextureTable(slots: textureSlots),
                    var buffers = KMetalBufferTable(slots: bufferSlots),
                    var pipelines = KMetalPipelineTable(slots: pipelineSlots),
                    var space = KMetalAddressAllocator(
                      base: 0x5100_0000_0000, bytes: 1 << 20, granuleBytes: 0x1000,
                      slots: addressSlots),
                    var context = KMetalContext(
                      process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
                  else { return XCTFail("setup refused") }
                  body(
                    &sessions, &objects, &textures, &buffers, &pipelines, &space,
                    &context, commands)
                }
              }
            }
          }
        }
      }
    }
  }
}

private func commandVideoTexture(
  _ textures: inout KMetalTextureTable, context: borrowing KMetalContext,
  binding: UInt64, width: UInt32 = 1920, height: UInt32 = 1080, format: UInt32 = 3,
  usage: UInt64 = KMetalTextureUsage.videoReference
) -> KMetalTexture? {
  textures.create(
    context: context, binding: binding, width: width, height: height, depth: 1, layers: 1,
    mipLevels: 1, sampleCount: 1, format: format, layout: 1, compression: 0, usage: usage)
}

private func commandVideoBuffer(
  _ buffers: inout KMetalBufferTable, context: borrowing KMetalContext,
  space: inout KMetalAddressAllocator, binding: UInt64 = 51, bytes: UInt64 = 0x1000,
  access: UInt64 = KMetalBufferAccess.deviceRead
) -> KMetalBuffer? {
  buffers.create(context: context, space: &space, binding: binding, bytes: bytes, access: access)
}

private func commandTextureObject(
  _ objects: inout KMetalVideoObjectTable, session: KMetalVideoSession,
  role: KMetalVideoObjectRole, texture: KMetalTexture,
  context: borrowing KMetalContext, sessions: borrowing KMetalVideoSessionTable,
  textures: inout KMetalTextureTable
) -> KMetalVideoObject? {
  objects.createTexture(
    session: session, role: role, texture: texture, context: context,
    sessions: sessions, textures: &textures)
}

private func commandBufferObject(
  _ objects: inout KMetalVideoObjectTable, session: KMetalVideoSession,
  role: KMetalVideoObjectRole, buffer: KMetalBuffer, protectedMemory: Bool = false,
  context: borrowing KMetalContext, sessions: borrowing KMetalVideoSessionTable,
  buffers: inout KMetalBufferTable
) -> KMetalVideoObject? {
  objects.createBuffer(
    session: session, role: role, buffer: buffer, protectedMemory: protectedMemory,
    context: context, sessions: sessions, buffers: &buffers)
}

private func decodeWithReferences(
  _ batch: inout KMetalCommandBuffer, session: KMetalVideoSession,
  bitstream: KMetalVideoObject, output: KMetalVideoObject,
  references: [KMetalVideoObject], entropy: KMetalVideoObject? = nil,
  reconstruction: KMetalVideoObject? = nil,
  context: borrowing KMetalContext, sessions: borrowing KMetalVideoSessionTable,
  objects: borrowing KMetalVideoObjectTable
) -> KMetalCommandRefusal? {
  references.withUnsafeBufferPointer {
    batch.decodeVideo(
      session: session, bitstream: bitstream, bitstreamOffset: 0x40, bitstreamBytes: 0x800,
      output: output, references: $0, entropyState: entropy, reconstruction: reconstruction,
      context: context, sessions: sessions, objects: objects)
  }
}

/// Explicit video decode and encode commands: object-role resolution,
/// protected boundary, commit revalidation and drain-gated lifetime of the
/// session and every explicit object (Tarwin.md sections 22.5, 22.6 and
/// 22.11).
final class KMetalVideoCommandTests: XCTestCase {
  func testDecodeRecordsFrozenEvidenceAndDrainsEveryObject() {
    withVideoCommandRig { sessions, objects, textures, buffers, pipelines, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let outputTexture = commandVideoTexture(&textures, context: context, binding: 61),
        let referenceTexture = commandVideoTexture(&textures, context: context, binding: 62),
        let reconstructionTexture = commandVideoTexture(&textures, context: context, binding: 63),
        let bitstreamBuffer = commandVideoBuffer(&buffers, context: context, space: &space),
        let entropyBuffer = commandVideoBuffer(
          &buffers, context: context, space: &space, binding: 52,
          access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite),
        let output = commandTextureObject(
          &objects, session: session, role: .outputImage, texture: outputTexture,
          context: context, sessions: sessions, textures: &textures),
        let reference = commandTextureObject(
          &objects, session: session, role: .referenceFrame, texture: referenceTexture,
          context: context, sessions: sessions, textures: &textures),
        let reconstruction = commandTextureObject(
          &objects, session: session, role: .reconstructionBuffer,
          texture: reconstructionTexture, context: context, sessions: sessions,
          textures: &textures),
        let bitstream = commandBufferObject(
          &objects, session: session, role: .bitstreamInput, buffer: bitstreamBuffer,
          context: context, sessions: sessions, buffers: &buffers),
        let entropy = commandBufferObject(
          &objects, session: session, role: .entropyState, buffer: entropyBuffer,
          context: context, sessions: sessions, buffers: &buffers),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(decodeWithReferences(
        &batch, session: session, bitstream: bitstream, output: output,
        references: [reference], entropy: entropy, reconstruction: reconstruction,
        context: context, sessions: sessions, objects: objects))

      let operation = batch.command(0)?.videoOperation
      XCTAssertEqual(batch.command(0)?.kind, .videoDecode)
      XCTAssertEqual(operation?.session.kind, .decode)
      XCTAssertEqual(operation?.bitstream.object.ticket, bitstream)
      XCTAssertEqual(operation?.bitstream.object.role, .bitstreamInput)
      XCTAssertEqual(operation?.bitstream.range.binding, 51)
      XCTAssertEqual(operation?.bitstream.range.offset, 0x40)
      XCTAssertEqual(operation?.bitstream.range.bytes, 0x800)
      XCTAssertEqual(operation?.output.ticket, output)
      XCTAssertEqual(operation?.referenceCount, 1)
      XCTAssertEqual(operation?.reference(0)?.ticket, reference)
      XCTAssertEqual(operation?.reconstruction?.ticket, reconstruction)
      XCTAssertEqual(operation?.entropyState?.ticket, entropy)
      XCTAssertNil(operation?.reference(1))

      XCTAssertTrue(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions, objects: &objects))
      for object in [bitstream, output, reference, reconstruction, entropy] {
        XCTAssertTrue(objects.inUse(object))
      }
      XCTAssertTrue(sessions.inUse(session))

      XCTAssertEqual(
        sessions.close(session, referencesDrained: { objects.referencesDrained(for: session) }),
        .draining,
        "session memory left while submitted work still named it")
      XCTAssertEqual(
        objects.close(
          output, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { true }),
        .draining,
        "output object memory left while the submitted decode still named it")
      XCTAssertTrue(batch.finish(
        buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions, objects: &objects))
      for object in [bitstream, output, reference, reconstruction, entropy] {
        XCTAssertFalse(objects.inUse(object))
      }
      XCTAssertFalse(sessions.inUse(session))
      XCTAssertEqual(
        objects.close(
          output, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { true }),
        .released)
      for object in [bitstream, reference, reconstruction, entropy] {
        XCTAssertEqual(
          objects.close(
            object, sessions: sessions, buffers: &buffers, textures: &textures,
            referencesDrained: { true }),
          .released)
      }
      XCTAssertEqual(
        sessions.close(session, referencesDrained: { objects.referencesDrained(for: session) }),
        .released)
    }
  }

  func testEncodeValidatesItsOwnSessionKindAndBitstreamDirection() {
    withVideoCommandRig { sessions, objects, textures, buffers, _, space, context, commands in
      guard
        let decodeSession = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let encodeSession = sessions.create(
          context: context, capability: commandVideoCapability(kind: .encode),
          descriptor: commandVideoDescriptor(kind: .encode)),
        let inputTexture = commandVideoTexture(&textures, context: context, binding: 61),
        let input = commandTextureObject(
          &objects, session: encodeSession, role: .inputImage, texture: inputTexture,
          context: context, sessions: sessions, textures: &textures),
        let readBuffer = commandVideoBuffer(
          &buffers, context: context, space: &space, binding: 51),
        let writeBuffer = commandVideoBuffer(
          &buffers, context: context, space: &space, binding: 52,
          access: KMetalBufferAccess.deviceWrite),
        let readOnlyOutput = commandBufferObject(
          &objects, session: encodeSession, role: .bitstreamOutput, buffer: writeBuffer,
          context: context, sessions: sessions, buffers: &buffers),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      // A read-only buffer cannot even be admitted as bitstream output.
      XCTAssertNil(commandBufferObject(
        &objects, session: encodeSession, role: .bitstreamOutput, buffer: readBuffer,
        context: context, sessions: sessions, buffers: &buffers))

      func encode(session: KMetalVideoSession) -> KMetalCommandRefusal? {
        [KMetalVideoObject]().withUnsafeBufferPointer {
          batch.encodeVideo(
            session: session, bitstream: readOnlyOutput, bitstreamOffset: 0,
            bitstreamBytes: 0x100, input: input, references: $0,
            entropyState: nil, reconstruction: nil,
            context: context, sessions: sessions, objects: objects)
        }
      }

      XCTAssertEqual(
        encode(session: decodeSession), .invalidVideoOperation,
        "an encode through a decode session is no encode at all")
      XCTAssertEqual(batch.commandCount, 0)
      XCTAssertNil(encode(session: encodeSession))
      XCTAssertEqual(batch.command(0)?.kind, .videoEncode)
      XCTAssertEqual(batch.command(0)?.videoOperation?.session.kind, .encode)
      XCTAssertEqual(batch.command(0)?.videoOperation?.bitstream.range.binding, 52)
      XCTAssertEqual(batch.command(0)?.videoOperation?.output.role, .inputImage)
    }
  }

  func testEncodingRefusesWrongRolesSessionsAndOverlappingBindings() {
    withVideoCommandRig { sessions, objects, textures, buffers, _, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let otherSession = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let outputTexture = commandVideoTexture(&textures, context: context, binding: 61),
        let referenceTexture = commandVideoTexture(&textures, context: context, binding: 62),
        let foreignTexture = commandVideoTexture(&textures, context: context, binding: 63),
        let bitstreamBuffer = commandVideoBuffer(&buffers, context: context, space: &space),
        let output = commandTextureObject(
          &objects, session: session, role: .outputImage, texture: outputTexture,
          context: context, sessions: sessions, textures: &textures),
        let reference = commandTextureObject(
          &objects, session: session, role: .referenceFrame, texture: referenceTexture,
          context: context, sessions: sessions, textures: &textures),
        let foreignOutput = commandTextureObject(
          &objects, session: otherSession, role: .outputImage, texture: foreignTexture,
          context: context, sessions: sessions, textures: &textures),
        let bitstream = commandBufferObject(
          &objects, session: session, role: .bitstreamInput, buffer: bitstreamBuffer,
          context: context, sessions: sessions, buffers: &buffers),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      func attempt(
        bitstream: KMetalVideoObject, output: KMetalVideoObject,
        references: [KMetalVideoObject] = []
      ) -> KMetalCommandRefusal? {
        decodeWithReferences(
          &batch, session: session, bitstream: bitstream, output: output,
          references: references, context: context, sessions: sessions, objects: objects)
      }

      XCTAssertEqual(attempt(bitstream: output, output: output), .invalidVideoOperation,
        "an image admission is not bitstream evidence")
      XCTAssertEqual(attempt(bitstream: bitstream, output: reference), .invalidVideoOperation,
        "a reference admission is not the output image")
      XCTAssertEqual(attempt(bitstream: bitstream, output: foreignOutput), .invalidVideoOperation,
        "another session's object is not evidence in this one")
      XCTAssertEqual(
        attempt(bitstream: bitstream, output: output, references: [output]),
        .invalidVideoOperation, "the output cannot reference itself")
      XCTAssertEqual(
        attempt(bitstream: bitstream, output: output, references: [reference, reference]),
        .overlapping, "two admissions cannot make one memory object two roles")
      XCTAssertEqual(batch.commandCount, 0)
      XCTAssertNil(attempt(bitstream: bitstream, output: output, references: [reference]))
      XCTAssertEqual(batch.commandCount, 1)
    }
  }

  func testObjectUnawareCommitAndFinishRefuseTheBatch() {
    withVideoCommandRig { sessions, objects, textures, buffers, pipelines, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let outputTexture = commandVideoTexture(&textures, context: context, binding: 61),
        let bitstreamBuffer = commandVideoBuffer(&buffers, context: context, space: &space),
        let output = commandTextureObject(
          &objects, session: session, role: .outputImage, texture: outputTexture,
          context: context, sessions: sessions, textures: &textures),
        let bitstream = commandBufferObject(
          &objects, session: session, role: .bitstreamInput, buffer: bitstreamBuffer,
          context: context, sessions: sessions, buffers: &buffers),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(decodeWithReferences(
        &batch, session: session, bitstream: bitstream, output: output, references: [],
        context: context, sessions: sessions, objects: objects))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertFalse(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines))
      XCTAssertFalse(batch.committed)
      XCTAssertFalse(sessions.inUse(session))
      XCTAssertFalse(objects.inUse(output))
      XCTAssertTrue(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions, objects: &objects))
      XCTAssertTrue(sessions.inUse(session))
      XCTAssertTrue(objects.inUse(output))
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertFalse(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(batch.finish(buffers: &buffers, textures: &textures))
      XCTAssertFalse(batch.finish(buffers: &buffers, textures: &textures, pipelines: &pipelines))
      XCTAssertTrue(sessions.inUse(session))
      XCTAssertTrue(batch.finish(
        buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions, objects: &objects))
      XCTAssertFalse(sessions.inUse(session))
      XCTAssertFalse(objects.inUse(output))
    }
  }

  func testAClosedSessionOrObjectRefusesCommitWithoutCountingAnything() {
    withVideoCommandRig { sessions, objects, textures, buffers, pipelines, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let outputTexture = commandVideoTexture(&textures, context: context, binding: 61),
        let bitstreamBuffer = commandVideoBuffer(&buffers, context: context, space: &space),
        let output = commandTextureObject(
          &objects, session: session, role: .outputImage, texture: outputTexture,
          context: context, sessions: sessions, textures: &textures),
        let bitstream = commandBufferObject(
          &objects, session: session, role: .bitstreamInput, buffer: bitstreamBuffer,
          context: context, sessions: sessions, buffers: &buffers),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(decodeWithReferences(
        &batch, session: session, bitstream: bitstream, output: output, references: [],
        context: context, sessions: sessions, objects: objects))
      XCTAssertEqual(
        objects.close(
          output, sessions: sessions, buffers: &buffers, textures: &textures,
          referencesDrained: { true }),
        .released)
      XCTAssertFalse(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions, objects: &objects))
      XCTAssertFalse(objects.inUse(bitstream))
      XCTAssertFalse(sessions.inUse(session))
      XCTAssertFalse(batch.committed)
    }
  }

  func testProtectedSessionsStayOnTheProtectedSide() {
    withVideoCommandRig { sessions, objects, textures, buffers, _, space, context, commands in
      guard
        let protectedSession = sessions.create(
          context: context, capability: commandVideoCapability(protectedPath: true),
          descriptor: commandVideoDescriptor(protected: true)),
        let protectedTexture = commandVideoTexture(
          &textures, context: context, binding: 61,
          usage: KMetalTextureUsage.videoReference | KMetalTextureUsage.protected),
        let plainTexture = commandVideoTexture(&textures, context: context, binding: 62),
        let bitstreamBuffer = commandVideoBuffer(&buffers, context: context, space: &space),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(commandTextureObject(
        &objects, session: protectedSession, role: .outputImage, texture: plainTexture,
        context: context, sessions: sessions, textures: &textures),
        "unprotected memory entered a protected session")
      guard
        let output = commandTextureObject(
          &objects, session: protectedSession, role: .outputImage,
          texture: protectedTexture, context: context, sessions: sessions,
          textures: &textures),
        let bitstream = commandBufferObject(
          &objects, session: protectedSession, role: .bitstreamInput,
          buffer: bitstreamBuffer, protectedMemory: true,
          context: context, sessions: sessions, buffers: &buffers)
      else { return XCTFail("protected objects refused") }
      XCTAssertNil(decodeWithReferences(
        &batch, session: protectedSession, bitstream: bitstream, output: output,
        references: [], context: context, sessions: sessions, objects: objects))
      XCTAssertTrue(
        (batch.command(0)?.videoOperation?.output.usage ?? 0)
          & KMetalTextureUsage.protected != 0)
    }
  }

  func testTheOperationClassIsAnsweredBeforeAnySessionFact() {
    withVideoCommandRig(operations: KMetalOperation.videoDecode) {
      sessions, objects, textures, buffers, _, space, context, commands in
      guard
        let decodeSession = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let outputTexture = commandVideoTexture(&textures, context: context, binding: 61),
        let bitstreamBuffer = commandVideoBuffer(&buffers, context: context, space: &space),
        let output = commandTextureObject(
          &objects, session: decodeSession, role: .outputImage, texture: outputTexture,
          context: context, sessions: sessions, textures: &textures),
        let bitstream = commandBufferObject(
          &objects, session: decodeSession, role: .bitstreamInput, buffer: bitstreamBuffer,
          context: context, sessions: sessions, buffers: &buffers),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        [KMetalVideoObject]().withUnsafeBufferPointer {
          batch.encodeVideo(
            session: decodeSession,
            bitstream: bitstream, bitstreamOffset: 0, bitstreamBytes: 0x100,
            input: output, references: $0,
            entropyState: nil, reconstruction: nil,
            context: context, sessions: sessions, objects: objects)
        },
        .missingOperationClass,
        "a context whose word denies the encode class encodes nothing, whatever the session")
      XCTAssertEqual(batch.commandCount, 0)
    }
  }
}
