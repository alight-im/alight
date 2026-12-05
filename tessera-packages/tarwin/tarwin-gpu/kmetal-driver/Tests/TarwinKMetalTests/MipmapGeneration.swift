import TarwinKMetal
import XCTest

private func withMipmapRig(
  operations: UInt64 = KMetalOperation.render | KMetalOperation.protected,
  commandSlots: Int = 4,
  _ body: (
    inout KMetalTextureTable, inout KMetalBufferTable, inout KMetalContext,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 10)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 2)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: commandSlots)
  textureSlots.withUnsafeMutableBufferPointer { textureSlots in
    bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
      commands.withUnsafeMutableBufferPointer { commands in
        guard
          var textures = KMetalTextureTable(slots: textureSlots),
          var buffers = KMetalBufferTable(slots: bufferSlots),
          var context = KMetalContext(
            process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
        else { return XCTFail("setup refused") }
        body(&textures, &buffers, &context, commands)
      }
    }
  }
}

private func mipmapTexture(
  _ textures: inout KMetalTextureTable, context: borrowing KMetalContext,
  binding: UInt64 = 61, mipLevels: UInt32 = 4, sampleCount: UInt32 = 1,
  compression: UInt32 = 0,
  usage: UInt64 = KMetalTextureUsage.blitSource | KMetalTextureUsage.blitDestination
) -> KMetalTexture? {
  textures.create(
    context: context, binding: binding, width: 17, height: 9, depth: 3, layers: 2,
    mipLevels: mipLevels, sampleCount: sampleCount, format: 7, layout: 1,
    compression: compression, usage: usage)
}

/// Mipmap generation: exact private texture evidence, explicit usage
/// authority, capture fidelity and drain-gated object lifetime (Tarwin.md
/// sections 22.5 through 22.10).
final class KMetalMipmapGenerationTests: XCTestCase {
  func testGenerationRecordsFrozenTextureEvidenceAndDrainsIt() {
    withMipmapRig { textures, buffers, context, commands in
      guard
        let texture = mipmapTexture(
          &textures, context: context, compression: 3,
          usage: KMetalTextureUsage.blitSource | KMetalTextureUsage.blitDestination
            | KMetalTextureUsage.protected),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(batch.generateMipmaps(for: texture, context: context, textures: textures))
      let command = batch.command(0)
      XCTAssertEqual(command?.kind, .mipmapGeneration)
      let generation = command?.mipmapGeneration
      XCTAssertEqual(generation?.texture.ticket, texture)
      XCTAssertEqual(generation?.texture.binding, 61)
      XCTAssertEqual(generation?.texture.width, 17)
      XCTAssertEqual(generation?.texture.height, 9)
      XCTAssertEqual(generation?.texture.depth, 3)
      XCTAssertEqual(generation?.texture.layers, 2)
      XCTAssertEqual(generation?.texture.mipLevels, 4)
      XCTAssertEqual(generation?.texture.sampleCount, 1)
      XCTAssertEqual(generation?.texture.format, 7)
      XCTAssertEqual(generation?.texture.layout, 1)
      XCTAssertEqual(generation?.texture.compression, 3)
      XCTAssertEqual(
        generation?.texture.usage,
        KMetalTextureUsage.blitSource | KMetalTextureUsage.blitDestination
          | KMetalTextureUsage.protected)

      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertTrue(textures.inUse(texture))
      XCTAssertFalse(
        textures.destroy(texture, drained: { true }),
        "texture memory left while submitted mip generation still named it")
      XCTAssertNil(textures.resolve(texture, context: context))
      XCTAssertTrue(batch.finish(buffers: &buffers, textures: &textures))
      XCTAssertFalse(textures.inUse(texture))
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
    }
  }

  func testEncodingRequiresBlitReadAndWriteAuthorityAndAGenericMipChain() {
    withMipmapRig { textures, buffers, context, commands in
      guard
        let sourceOnly = mipmapTexture(
          &textures, context: context, binding: 62, usage: KMetalTextureUsage.blitSource),
        let destinationOnly = mipmapTexture(
          &textures, context: context, binding: 63, usage: KMetalTextureUsage.blitDestination),
        let sharedOnly = mipmapTexture(
          &textures, context: context, binding: 64, usage: KMetalTextureUsage.sharing),
        let multisampleChain = mipmapTexture(
          &textures, context: context, binding: 65, sampleCount: 4),
        let oneLevelMultisample = mipmapTexture(
          &textures, context: context, binding: 66, mipLevels: 1, sampleCount: 4),
        let ordinary = mipmapTexture(&textures, context: context, binding: 67),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertEqual(
        batch.generateMipmaps(for: sourceOnly, context: context, textures: textures),
        .invalidMipmapGeneration)
      XCTAssertEqual(
        batch.generateMipmaps(for: destinationOnly, context: context, textures: textures),
        .invalidMipmapGeneration)
      XCTAssertEqual(
        batch.generateMipmaps(for: sharedOnly, context: context, textures: textures),
        .invalidMipmapGeneration)
      XCTAssertEqual(
        batch.generateMipmaps(for: multisampleChain, context: context, textures: textures),
        .invalidMipmapGeneration)
      XCTAssertNil(
        batch.generateMipmaps(for: oneLevelMultisample, context: context, textures: textures),
        "a one-level texture is KMetal's exact no-op, even when it has several samples")
      XCTAssertEqual(batch.commandCount, 1)

      XCTAssertTrue(textures.destroy(ordinary, drained: { true }))
      XCTAssertEqual(
        batch.generateMipmaps(for: ordinary, context: context, textures: textures),
        .invalidMipmapGeneration)
      XCTAssertEqual(batch.commandCount, 1)
    }
  }

  func testTextureUnawareCommitAndFinishRefuseTheBatch() {
    withMipmapRig { textures, buffers, context, commands in
      guard
        let texture = mipmapTexture(&textures, context: context),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.generateMipmaps(for: texture, context: context, textures: textures))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertFalse(batch.committed)
      XCTAssertFalse(textures.inUse(texture))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertTrue(textures.inUse(texture))
      XCTAssertFalse(batch.finish(buffers: &buffers))
      XCTAssertTrue(textures.inUse(texture))
      XCTAssertTrue(batch.finish(buffers: &buffers, textures: &textures))
      XCTAssertFalse(textures.inUse(texture))
    }
  }

  func testAStoppedTextureRefusesCommitWithoutCountingAnything() {
    withMipmapRig { textures, buffers, context, commands in
      guard
        let texture = mipmapTexture(&textures, context: context),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.generateMipmaps(for: texture, context: context, textures: textures))
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertFalse(batch.committed)
      XCTAssertFalse(textures.inUse(texture))
    }
  }

  func testCapturePreservesTheFrozenMipmapGeneration() {
    withMipmapRig { textures, buffers, context, commands in
      guard
        let texture = mipmapTexture(&textures, context: context, compression: 2),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.generateMipmaps(for: texture, context: context, textures: textures))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))

      var session = KMetalCaptureSlot()
      var recordStorage = [KMetalCaptureRecordSlot](repeating: KMetalCaptureRecordSlot(), count: 2)
      var byteStorage = [UInt8](repeating: 0, count: 16)
      recordStorage.withUnsafeMutableBufferPointer { records in
        byteStorage.withUnsafeMutableBytes { bytes in
          guard
            var capture = KMetalCaptureTable(slot: &session, records: records, bytes: bytes),
            let ticket = capture.begin(context: context)
          else { return XCTFail() }
          XCTAssertNil(capture.record(batch: batch, capture: ticket, context: context))
          let record = capture.record(ticket, at: 0)?.recordedCommand
          XCTAssertEqual(record?.kind, .mipmapGeneration)
          XCTAssertEqual(record?.mipmapGeneration, batch.command(0)?.mipmapGeneration)
        }
      }
    }
  }
}

/// Mipmap generation encoding, submission and completion stay direct-indexed
/// beside thousands of retired batches.
final class KMetalMipmapGenerationScaleBenchmarkTests: XCTestCase {
  func testLifecycleCostDoesNotGrowWithHistory() {
    withMipmapRig(commandSlots: 2) { textures, buffers, context, commands in
      guard let texture = mipmapTexture(&textures, context: context) else { return XCTFail() }
      flat("kmetal mipmap generation encode+commit+finish", iterations: 18_000, batch: 3000) { _ in
        guard var batch = KMetalCommandBuffer(context: context, slots: commands),
          batch.generateMipmaps(for: texture, context: context, textures: textures) == nil,
          batch.commit(context: context, buffers: &buffers, textures: &textures),
          batch.finish(buffers: &buffers, textures: &textures)
        else { return false }
        return true
      }
    }
  }
}
