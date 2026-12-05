import TarwinKMetal
import XCTest

private func withTextureCopyRig(
  operations: UInt64 = KMetalOperation.render,
  _ body: (
    inout KMetalTextureTable, inout KMetalBufferTable, inout KMetalContext,
    UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 8)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 4)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 8)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: 8)
  textureSlots.withUnsafeMutableBufferPointer { textureSlots in
    bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
      addressSlots.withUnsafeMutableBufferPointer { addressSlots in
        commands.withUnsafeMutableBufferPointer { commands in
          guard
            var textures = KMetalTextureTable(slots: textureSlots),
            var buffers = KMetalBufferTable(slots: bufferSlots),
            var space = KMetalAddressAllocator(
              base: 0x5000_0000_0000, bytes: 1 << 20, granuleBytes: 0x1000,
              slots: addressSlots),
            var context = KMetalContext(
              process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
          else { return XCTFail("setup refused") }
          _ = space
          body(&textures, &buffers, &context, commands)
        }
      }
    }
  }
}

private func makeCopyTextures(
  _ textures: inout KMetalTextureTable, context: borrowing KMetalContext
) -> (source: KMetalTexture, destination: KMetalTexture)? {
  guard
    let source = textures.create(
      context: context, binding: 31, width: 8, height: 8, depth: 1, layers: 2,
      mipLevels: 2, sampleCount: 1, format: 7, layout: 1, compression: 0,
      usage: KMetalTextureUsage.blitSource),
    let destination = textures.create(
      context: context, binding: 32, width: 8, height: 8, depth: 1, layers: 2,
      mipLevels: 2, sampleCount: 1, format: 7, layout: 2, compression: 0,
      usage: KMetalTextureUsage.blitDestination)
  else { return nil }
  return (source, destination)
}

/// Texture copies: explicit usage authority, exact private geometry and
/// drain-gated object lifetime (Tarwin.md sections 22.5 through 22.8).
final class KMetalTextureCopyTests: XCTestCase {
  func testTextureCopyRecordsValidatedPrivateGeometryAndDrainsBothTextures() {
    withTextureCopyRig { textures, buffers, context, commands in
      guard
        let pair = makeCopyTextures(&textures, context: context),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(batch.copy(
        from: pair.source, sourceSlice: 1, sourceLevel: 1,
        sourceOrigin: KMetalTextureOrigin(x: 0, y: 1), size: KMetalTextureExtent(width: 4, height: 2),
        to: pair.destination, destinationSlice: 0, destinationLevel: 0,
        destinationOrigin: KMetalTextureOrigin(x: 2, y: 3),
        context: context, textures: textures))

      let command = batch.command(0)
      XCTAssertEqual(command?.kind, .textureCopy)
      let copy = command?.textureCopy
      XCTAssertEqual(copy?.source.binding, 31)
      XCTAssertEqual(copy?.source.width, 8)
      XCTAssertEqual(copy?.source.layout, 1)
      XCTAssertEqual(copy?.destination.binding, 32)
      XCTAssertEqual(copy?.destination.layout, 2)
      XCTAssertEqual(copy?.sourceSlice, 1)
      XCTAssertEqual(copy?.sourceLevel, 1)
      XCTAssertEqual(copy?.destinationSlice, 0)
      XCTAssertEqual(copy?.destinationLevel, 0)
      XCTAssertEqual(copy?.sourceOrigin, KMetalTextureOrigin(x: 0, y: 1))
      XCTAssertEqual(copy?.destinationOrigin, KMetalTextureOrigin(x: 2, y: 3))
      XCTAssertEqual(copy?.size, KMetalTextureExtent(width: 4, height: 2))
      XCTAssertEqual(copy?.source.ticket, pair.source)
      XCTAssertEqual(copy?.destination.ticket, pair.destination)

      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertTrue(textures.inUse(pair.source))
      XCTAssertTrue(textures.inUse(pair.destination))
      XCTAssertFalse(
        textures.destroy(pair.source, drained: { true }),
        "a texture left while submitted work still named it")
      XCTAssertNil(textures.resolve(pair.source, context: context))
      XCTAssertTrue(batch.finish(buffers: &buffers, textures: &textures))
      XCTAssertFalse(textures.inUse(pair.source))
      XCTAssertFalse(textures.inUse(pair.destination))
      XCTAssertTrue(textures.destroy(pair.source, drained: { true }))
      XCTAssertTrue(textures.destroy(pair.destination, drained: { true }))
    }
  }

  func testEncodingRefusesBadUsageGeometryCompatibilityAndOverlap() {
    withTextureCopyRig { textures, buffers, context, commands in
      guard
        let pair = makeCopyTextures(&textures, context: context),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.copy(
        from: pair.source, sourceSlice: 0, sourceLevel: 0,
        sourceOrigin: KMetalTextureOrigin(), size: KMetalTextureExtent(width: 2, height: 2),
        to: pair.destination, destinationSlice: 0, destinationLevel: 0,
        destinationOrigin: KMetalTextureOrigin(x: 4, y: 4),
        context: context, textures: textures))
      XCTAssertEqual(batch.commandCount, 1)

      XCTAssertEqual(
        batch.copy(
          from: pair.source, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: KMetalTextureOrigin(), size: KMetalTextureExtent(width: 0, height: 2),
          to: pair.destination, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(), context: context, textures: textures),
        .invalidTextureCopy)
      XCTAssertEqual(
        batch.copy(
          from: pair.source, sourceSlice: 0, sourceLevel: 1,
          sourceOrigin: KMetalTextureOrigin(x: 3, y: 3), size: KMetalTextureExtent(width: 2, height: 2),
          to: pair.destination, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(), context: context, textures: textures),
        .invalidTextureCopy)
      XCTAssertEqual(
        batch.copy(
          from: pair.source, sourceSlice: 2, sourceLevel: 0,
          sourceOrigin: KMetalTextureOrigin(), size: KMetalTextureExtent(width: 1, height: 1),
          to: pair.destination, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(), context: context, textures: textures),
        .invalidTextureCopy)

      guard
        let wrongFormat = textures.create(
          context: context, binding: 33, width: 8, height: 8, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 8, layout: 2, compression: 0,
          usage: KMetalTextureUsage.blitDestination),
        let noSourceUsage = textures.create(
          context: context, binding: 34, width: 8, height: 8, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 7, layout: 1, compression: 0,
          usage: KMetalTextureUsage.sharing),
        let readWrite = textures.create(
          context: context, binding: 35, width: 8, height: 8, depth: 1, layers: 1,
          mipLevels: 1, sampleCount: 1, format: 7, layout: 1, compression: 0,
          usage: KMetalTextureUsage.blitSource | KMetalTextureUsage.blitDestination)
      else { return XCTFail() }
      XCTAssertEqual(
        batch.copy(
          from: pair.source, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: KMetalTextureOrigin(), size: KMetalTextureExtent(width: 1, height: 1),
          to: wrongFormat, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(), context: context, textures: textures),
        .invalidTextureCopy)
      XCTAssertEqual(
        batch.copy(
          from: noSourceUsage, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: KMetalTextureOrigin(), size: KMetalTextureExtent(width: 1, height: 1),
          to: pair.destination, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(), context: context, textures: textures),
        .invalidTextureCopy)
      XCTAssertEqual(
        batch.copy(
          from: readWrite, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: KMetalTextureOrigin(x: 1, y: 1), size: KMetalTextureExtent(width: 3, height: 3),
          to: readWrite, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(x: 3, y: 3), context: context, textures: textures),
        .overlapping)
      XCTAssertNil(
        batch.copy(
          from: readWrite, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: KMetalTextureOrigin(x: 0, y: 0), size: KMetalTextureExtent(width: 2, height: 2),
          to: readWrite, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(x: 2, y: 2), context: context, textures: textures),
        "exactly neighbouring texel regions are disjoint")
    }
  }

  func testTextureUnawareCommitRefusesAndAStoppedTextureSubmitsNothing() {
    withTextureCopyRig { textures, buffers, context, commands in
      guard
        let pair = makeCopyTextures(&textures, context: context),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.copy(
        from: pair.source, sourceSlice: 0, sourceLevel: 0,
        sourceOrigin: KMetalTextureOrigin(), size: KMetalTextureExtent(width: 2, height: 2),
        to: pair.destination, destinationSlice: 0, destinationLevel: 0,
        destinationOrigin: KMetalTextureOrigin(), context: context, textures: textures))

      XCTAssertFalse(
        batch.commit(context: context, buffers: &buffers),
        "a texture batch committed without texture lifetime accounting")
      XCTAssertFalse(batch.committed)

      XCTAssertTrue(textures.destroy(pair.source, drained: { true }))
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertFalse(batch.committed)
      XCTAssertFalse(textures.inUse(pair.destination), "a refused commit counted another texture")
    }
  }

  func testCapturePreservesTheFrozenTextureCopy() {
    withTextureCopyRig { textures, buffers, context, commands in
      guard
        let pair = makeCopyTextures(&textures, context: context),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.copy(
        from: pair.source, sourceSlice: 1, sourceLevel: 1,
        sourceOrigin: KMetalTextureOrigin(x: 1), size: KMetalTextureExtent(width: 2, height: 2),
        to: pair.destination, destinationSlice: 0, destinationLevel: 0,
        destinationOrigin: KMetalTextureOrigin(x: 3), context: context, textures: textures))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))

      var session = KMetalCaptureSlot()
      var records = [KMetalCaptureRecordSlot](repeating: KMetalCaptureRecordSlot(), count: 2)
      var bytes = [UInt8](repeating: 0, count: 16)
      records.withUnsafeMutableBufferPointer { records in
        bytes.withUnsafeMutableBytes { bytes in
          guard var capture = KMetalCaptureTable(slot: &session, records: records, bytes: bytes),
            let ticket = capture.begin(context: context)
          else { return XCTFail() }
          XCTAssertNil(capture.record(batch: batch, capture: ticket, context: context))
          let record = capture.record(ticket, at: 0)?.recordedCommand
          XCTAssertEqual(record?.kind, .textureCopy)
          XCTAssertEqual(record?.textureCopy, batch.command(0)?.textureCopy)
        }
      }
    }
  }
}
