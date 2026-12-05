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
    inout KMetalVideoSessionTable, inout KMetalTextureTable, inout KMetalBufferTable,
    inout KMetalPipelineTable, inout KMetalAddressAllocator, inout KMetalContext,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var sessionSlots = [KMetalVideoSessionSlot](repeating: KMetalVideoSessionSlot(), count: 4)
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 24)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 4)
  var pipelineSlots = [KMetalPipelineSlot](repeating: KMetalPipelineSlot(), count: 2)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 6)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: 6)
  sessionSlots.withUnsafeMutableBufferPointer { sessionSlots in
    textureSlots.withUnsafeMutableBufferPointer { textureSlots in
      bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
        pipelineSlots.withUnsafeMutableBufferPointer { pipelineSlots in
          addressSlots.withUnsafeMutableBufferPointer { addressSlots in
            commands.withUnsafeMutableBufferPointer { commands in
              guard
                var sessions = KMetalVideoSessionTable(slots: sessionSlots),
                var textures = KMetalTextureTable(slots: textureSlots),
                var buffers = KMetalBufferTable(slots: bufferSlots),
                var pipelines = KMetalPipelineTable(slots: pipelineSlots),
                var space = KMetalAddressAllocator(
                  base: 0x5100_0000_0000, bytes: 1 << 20, granuleBytes: 0x1000,
                  slots: addressSlots),
                var context = KMetalContext(
                  process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
              else { return XCTFail("setup refused") }
              body(&sessions, &textures, &buffers, &pipelines, &space, &context, commands)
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

private func decodeWithReferences(
  _ batch: inout KMetalCommandBuffer, session: KMetalVideoSession,
  bitstream: KMetalBuffer, output: KMetalTexture, references: [KMetalTexture],
  context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable,
  textures: borrowing KMetalTextureTable, sessions: borrowing KMetalVideoSessionTable
) -> KMetalCommandRefusal? {
  references.withUnsafeBufferPointer {
    batch.decodeVideo(
      session: session, bitstream: bitstream, bitstreamOffset: 0x40, bitstreamBytes: 0x800,
      output: output, references: $0,
      context: context, buffers: buffers, textures: textures, sessions: sessions)
  }
}

/// Explicit video decode and encode commands: session resolution, exact
/// object composition, protected boundary, commit revalidation and
/// drain-gated lifetime of session, bitstream and frames (Tarwin.md
/// sections 22.5, 22.6 and 22.11).
final class KMetalVideoCommandTests: XCTestCase {
  func testDecodeRecordsFrozenEvidenceAndDrainsEveryObject() {
    withVideoCommandRig { sessions, textures, buffers, pipelines, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let output = commandVideoTexture(&textures, context: context, binding: 61),
        let reference = commandVideoTexture(&textures, context: context, binding: 62),
        let bitstream = commandVideoBuffer(&buffers, context: context, space: &space),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(decodeWithReferences(
        &batch, session: session, bitstream: bitstream, output: output,
        references: [reference],
        context: context, buffers: buffers, textures: textures, sessions: sessions))

      let command = batch.command(0)
      XCTAssertEqual(command?.kind, .videoDecode)
      let operation = command?.videoOperation
      XCTAssertEqual(operation?.session.ticket, session)
      XCTAssertEqual(operation?.session.kind, .decode)
      XCTAssertEqual(operation?.session.codec, 7)
      XCTAssertEqual(operation?.session.referenceCapacity, 4)
      XCTAssertEqual(operation?.session.outputFormat, 3)
      XCTAssertEqual(operation?.bitstream.buffer, bitstream)
      XCTAssertEqual(operation?.bitstream.binding, 51)
      XCTAssertEqual(operation?.bitstream.offset, 0x40)
      XCTAssertEqual(operation?.bitstream.bytes, 0x800)
      XCTAssertEqual(operation?.output.ticket, output)
      XCTAssertEqual(operation?.output.binding, 61)
      XCTAssertEqual(operation?.referenceCount, 1)
      XCTAssertEqual(operation?.reference(0)?.ticket, reference)
      XCTAssertNil(operation?.reference(1))

      XCTAssertTrue(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions))
      XCTAssertTrue(buffers.inUse(bitstream))
      XCTAssertTrue(textures.inUse(output))
      XCTAssertTrue(textures.inUse(reference))
      XCTAssertTrue(sessions.inUse(session))

      XCTAssertEqual(
        sessions.close(session, referencesDrained: { true }), .draining,
        "session memory left while submitted work still named it")
      XCTAssertFalse(
        textures.destroy(output, drained: { true }),
        "output memory left while the submitted decode still named it")
      XCTAssertTrue(batch.finish(
        buffers: &buffers, textures: &textures, pipelines: &pipelines, sessions: &sessions))
      XCTAssertFalse(buffers.inUse(bitstream))
      XCTAssertFalse(textures.inUse(output))
      XCTAssertFalse(textures.inUse(reference))
      XCTAssertFalse(sessions.inUse(session))
      XCTAssertEqual(sessions.close(session, referencesDrained: { true }), .released)
      XCTAssertTrue(textures.destroy(output, drained: { true }))
    }
  }

  func testEncodeValidatesItsOwnSessionKindAndDeviceWriteBitstream() {
    withVideoCommandRig { sessions, textures, buffers, _, space, context, commands in
      guard
        let decodeSession = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let encodeSession = sessions.create(
          context: context, capability: commandVideoCapability(kind: .encode),
          descriptor: commandVideoDescriptor(kind: .encode)),
        let output = commandVideoTexture(&textures, context: context, binding: 61),
        let input = commandVideoBuffer(&buffers, context: context, space: &space, binding: 51),
        let sink = commandVideoBuffer(
          &buffers, context: context, space: &space, binding: 52,
          access: KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      func encode(
        session: KMetalVideoSession, bitstream: KMetalBuffer
      ) -> KMetalCommandRefusal? {
        [KMetalTexture]().withUnsafeBufferPointer {
          batch.encodeVideo(
            session: session, bitstream: bitstream, bitstreamOffset: 0, bitstreamBytes: 0x100,
            output: output, references: $0,
            context: context, buffers: buffers, textures: textures, sessions: sessions)
        }
      }

      XCTAssertEqual(
        encode(session: decodeSession, bitstream: sink), .invalidVideoOperation,
        "an encode through a decode session is no encode at all")
      XCTAssertEqual(batch.commandCount, 0)

      XCTAssertEqual(
        encode(session: encodeSession, bitstream: input), .invalidRange,
        "the encode's bitstream is written: read-only memory cannot hold it")

      XCTAssertNil(encode(session: encodeSession, bitstream: sink))
      XCTAssertEqual(batch.command(0)?.kind, .videoEncode)
      XCTAssertEqual(batch.command(0)?.videoOperation?.session.kind, .encode)
      XCTAssertEqual(batch.command(0)?.videoOperation?.bitstream.binding, 52)
    }
  }

  func testEncodingRefusesWrongComposition() {
    withVideoCommandRig { sessions, textures, buffers, _, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let output = commandVideoTexture(&textures, context: context, binding: 61),
        let wrongFormat = commandVideoTexture(
          &textures, context: context, binding: 63, format: 9),
        let oversized = commandVideoTexture(
          &textures, context: context, binding: 64, width: 2560),
        let plainUsage = commandVideoTexture(
          &textures, context: context, binding: 65,
          usage: KMetalTextureUsage.videoReference | KMetalTextureUsage.protected),
        let renderOnly = commandVideoTexture(
          &textures, context: context, binding: 66, usage: KMetalTextureUsage.sharing),
        let bitstream = commandVideoBuffer(&buffers, context: context, space: &space),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      func attempt(
        output: KMetalTexture, references: [KMetalTexture] = []
      ) -> KMetalCommandRefusal? {
        decodeWithReferences(
          &batch, session: session, bitstream: bitstream, output: output,
          references: references,
          context: context, buffers: buffers, textures: textures, sessions: sessions)
      }

      XCTAssertEqual(attempt(output: wrongFormat), .invalidVideoOperation)
      XCTAssertEqual(attempt(output: oversized), .invalidVideoOperation)
      XCTAssertEqual(
        attempt(output: plainUsage), .invalidVideoOperation,
        "protected memory never enters an unprotected session")
      XCTAssertEqual(attempt(output: renderOnly), .invalidVideoOperation)
      XCTAssertEqual(
        attempt(output: output, references: [output]), .invalidVideoOperation,
        "the output cannot reference itself")
      XCTAssertEqual(
        attempt(output: output, references: [renderOnly]), .invalidVideoOperation)
      XCTAssertEqual(batch.commandCount, 0)
      XCTAssertNil(attempt(output: output))
      XCTAssertEqual(batch.commandCount, 1)
    }
  }

  func testReferenceCountIsBoundedByCapacityAndTheRecordLimit() {
    withVideoCommandRig { sessions, textures, buffers, _, space, context, commands in
      guard
        let narrow = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor(referenceCapacity: 1)),
        let output = commandVideoTexture(&textures, context: context, binding: 61),
        let first = commandVideoTexture(&textures, context: context, binding: 62),
        let second = commandVideoTexture(&textures, context: context, binding: 63),
        let bitstream = commandVideoBuffer(&buffers, context: context, space: &space),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        decodeWithReferences(
          &batch, session: narrow, bitstream: bitstream, output: output,
          references: [first, second],
          context: context, buffers: buffers, textures: textures, sessions: sessions),
        .invalidVideoOperation,
        "more references than the session admitted are not one frame's objects")
      XCTAssertNil(decodeWithReferences(
        &batch, session: narrow, bitstream: bitstream, output: output, references: [first],
        context: context, buffers: buffers, textures: textures, sessions: sessions))
    }
  }

  func testSessionUnawareCommitAndFinishRefuseTheBatch() {
    withVideoCommandRig { sessions, textures, buffers, pipelines, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let output = commandVideoTexture(&textures, context: context, binding: 61),
        let bitstream = commandVideoBuffer(&buffers, context: context, space: &space),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(decodeWithReferences(
        &batch, session: session, bitstream: bitstream, output: output, references: [],
        context: context, buffers: buffers, textures: textures, sessions: sessions))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertFalse(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines))
      XCTAssertFalse(batch.committed)
      XCTAssertFalse(sessions.inUse(session))
      XCTAssertTrue(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions))
      XCTAssertTrue(sessions.inUse(session))
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertFalse(batch.finish(buffers: &buffers, pipelines: &pipelines))
      XCTAssertFalse(batch.finish(buffers: &buffers, textures: &textures))
      XCTAssertFalse(batch.finish(buffers: &buffers, textures: &textures, pipelines: &pipelines))
      XCTAssertTrue(sessions.inUse(session))
      XCTAssertTrue(batch.finish(
        buffers: &buffers, textures: &textures, pipelines: &pipelines, sessions: &sessions))
      XCTAssertFalse(sessions.inUse(session))
    }
  }

  func testAClosedSessionOrStoppedTextureRefusesCommitWithoutCountingAnything() {
    withVideoCommandRig { sessions, textures, buffers, pipelines, space, context, commands in
      guard
        let session = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let output = commandVideoTexture(&textures, context: context, binding: 61),
        let reference = commandVideoTexture(&textures, context: context, binding: 62),
        let bitstream = commandVideoBuffer(&buffers, context: context, space: &space),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(decodeWithReferences(
        &batch, session: session, bitstream: bitstream, output: output, references: [reference],
        context: context, buffers: buffers, textures: textures, sessions: sessions))
      XCTAssertEqual(sessions.close(session, referencesDrained: { true }), .released)
      XCTAssertFalse(batch.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions))
      XCTAssertFalse(buffers.inUse(bitstream))
      XCTAssertFalse(textures.inUse(output))
      XCTAssertFalse(batch.committed)
      XCTAssertTrue(batch.discard())

      guard var second = KMetalCommandBuffer(context: context, slots: commands),
        let reopened = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor())
      else { return XCTFail() }
      XCTAssertNil(decodeWithReferences(
        &second, session: reopened, bitstream: bitstream, output: output,
        references: [reference],
        context: context, buffers: buffers, textures: textures, sessions: sessions))
      XCTAssertTrue(textures.destroy(reference, drained: { true }))
      XCTAssertFalse(second.commit(
        context: context, buffers: &buffers, textures: &textures, pipelines: &pipelines,
        sessions: &sessions))
      XCTAssertFalse(buffers.inUse(bitstream))
      XCTAssertFalse(textures.inUse(output))
      XCTAssertFalse(sessions.inUse(reopened))
    }
  }

  func testProtectedSessionsStayOnTheProtectedSide() {
    withVideoCommandRig { sessions, textures, buffers, _, space, context, commands in
      guard
        let protectedSession = sessions.create(
          context: context, capability: commandVideoCapability(protectedPath: true),
          descriptor: commandVideoDescriptor(protected: true)),
        let protectedOutput = commandVideoTexture(
          &textures, context: context, binding: 61,
          usage: KMetalTextureUsage.videoReference | KMetalTextureUsage.protected),
        let plainOutput = commandVideoTexture(&textures, context: context, binding: 62),
        let bitstream = commandVideoBuffer(&buffers, context: context, space: &space),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        decodeWithReferences(
          &batch, session: protectedSession, bitstream: bitstream, output: plainOutput,
          references: [],
          context: context, buffers: buffers, textures: textures, sessions: sessions),
        .invalidVideoOperation,
        "a protected session never decodes into unprotected memory")
      XCTAssertNil(decodeWithReferences(
        &batch, session: protectedSession, bitstream: bitstream, output: protectedOutput,
        references: [],
        context: context, buffers: buffers, textures: textures, sessions: sessions))
      XCTAssertTrue(
        (batch.command(0)?.videoOperation?.output.usage ?? 0)
          & KMetalTextureUsage.protected != 0)
    }
  }

  func testTheOperationClassIsAnsweredBeforeAnySessionFact() {
    withVideoCommandRig(operations: KMetalOperation.videoDecode) {
      sessions, textures, buffers, _, space, context, commands in
      guard
        let decodeSession = sessions.create(
          context: context, capability: commandVideoCapability(),
          descriptor: commandVideoDescriptor()),
        let output = commandVideoTexture(&textures, context: context, binding: 61),
        let sink = commandVideoBuffer(
          &buffers, context: context, space: &space,
          access: KMetalBufferAccess.deviceWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        [KMetalTexture]().withUnsafeBufferPointer {
          batch.encodeVideo(
            session: decodeSession, bitstream: sink, bitstreamOffset: 0, bitstreamBytes: 0x100,
            output: output, references: $0,
            context: context, buffers: buffers, textures: textures, sessions: sessions)
        },
        .missingOperationClass,
        "a context whose word denies the encode class encodes nothing, whatever the session")
      XCTAssertEqual(batch.commandCount, 0)
    }
  }
}
