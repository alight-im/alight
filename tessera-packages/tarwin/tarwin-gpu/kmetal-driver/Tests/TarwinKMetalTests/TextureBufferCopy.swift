import TarwinKMetal
import XCTest

private let bufferRead = KMetalBufferAccess.deviceRead
private let bufferWrite = KMetalBufferAccess.deviceWrite

private func withBufferTextureCopyRig(
  operations: UInt64 = KMetalOperation.render | KMetalOperation.protected,
  _ body: (
    inout KMetalTextureTable, inout KMetalBufferTable, inout KMetalAddressAllocator,
    inout KMetalContext, UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) -> Void
) {
  var textureSlots = [KMetalTextureSlot](repeating: KMetalTextureSlot(), count: 10)
  var bufferSlots = [KMetalBufferSlot](repeating: KMetalBufferSlot(), count: 6)
  var addressSlots = [KMetalAddressSlot](repeating: KMetalAddressSlot(), count: 10)
  var commands = [KMetalCommandSlot](repeating: KMetalCommandSlot(), count: 8)
  textureSlots.withUnsafeMutableBufferPointer { textureSlots in
    bufferSlots.withUnsafeMutableBufferPointer { bufferSlots in
      addressSlots.withUnsafeMutableBufferPointer { addressSlots in
        commands.withUnsafeMutableBufferPointer { commands in
          guard
            var textures = KMetalTextureTable(slots: textureSlots),
            var buffers = KMetalBufferTable(slots: bufferSlots),
            var space = KMetalAddressAllocator(
              base: 0x5100_0000_0000, bytes: 1 << 20, granuleBytes: 0x1000,
              slots: addressSlots),
            var context = KMetalContext(
              process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
          else { return XCTFail("setup refused") }
          body(&textures, &buffers, &space, &context, commands)
        }
      }
    }
  }
}

private func makeTexture(
  _ textures: inout KMetalTextureTable, context: borrowing KMetalContext,
  binding: UInt64 = 41, usage: UInt64 = KMetalTextureUsage.blitDestination
) -> KMetalTexture? {
  textures.create(
    context: context, binding: binding, width: 8, height: 8, depth: 4, layers: 2,
    mipLevels: 2, sampleCount: 1, format: 7, layout: 1, compression: 0,
    usage: usage)
}

/// Copies between linear buffers and textures: exact layout arithmetic,
/// explicit usage authority, protection boundaries and drain-gated lifetime
/// (Tarwin.md sections 22.5 through 22.10).
final class KMetalTextureBufferCopyTests: XCTestCase {
  func testBufferToTextureRecordsExactLayoutAndDrainsBothObjects() {
    withBufferTextureCopyRig { textures, buffers, space, context, commands in
      guard
        let texture = makeTexture(&textures, context: context),
        let source = buffers.create(
          context: context, space: &space, binding: 51, bytes: 0x1000,
          access: bufferRead),
        let sourceBase = buffers.resolve(source, context: context)?.address,
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      // width 4 at four bytes a texel, three rows with padding and two
      // depth slices: (3 - 1) * 32 + 16 + (2 - 1) * 96 = 176 bytes.
      XCTAssertNil(batch.copyFromBuffer(
        source, sourceOffset: 0x20,
        rowBytes: 16, bytesPerRow: 32, bytesPerImage: 96,
        toTexture: texture, destinationSlice: 1, destinationLevel: 0,
        destinationOrigin: KMetalTextureOrigin(x: 1, y: 2, z: 0),
        size: KMetalTextureExtent(width: 4, height: 3, depth: 2),
        context: context, buffers: buffers, textures: textures))

      let command = batch.command(0)
      XCTAssertEqual(command?.kind, .bufferTextureCopy)
      let copy = command?.bufferTextureCopy
      XCTAssertEqual(copy?.direction, .bufferToTexture)
      XCTAssertEqual(copy?.texture.ticket, texture)
      XCTAssertEqual(copy?.texture.binding, 41)
      XCTAssertEqual(copy?.buffer.buffer, source)
      XCTAssertEqual(copy?.buffer.binding, 51)
      XCTAssertEqual(copy?.buffer.offset, 0x20)
      XCTAssertEqual(copy?.buffer.address, sourceBase + 0x20)
      XCTAssertEqual(copy?.buffer.bytes, 176)
      XCTAssertEqual(copy?.slice, 1)
      XCTAssertEqual(copy?.level, 0)
      XCTAssertEqual(copy?.origin, KMetalTextureOrigin(x: 1, y: 2, z: 0))
      XCTAssertEqual(copy?.size, KMetalTextureExtent(width: 4, height: 3, depth: 2))
      XCTAssertEqual(copy?.rowBytes, 16)
      XCTAssertEqual(copy?.bytesPerRow, 32)
      XCTAssertEqual(copy?.bytesPerImage, 96)

      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertTrue(buffers.inUse(source))
      XCTAssertTrue(textures.inUse(texture))
      XCTAssertFalse(
        textures.destroy(texture, drained: { true }),
        "texture memory left while the submitted copy still named it")
      XCTAssertNil(textures.resolve(texture, context: context))
      XCTAssertTrue(batch.finish(buffers: &buffers, textures: &textures))
      XCTAssertFalse(buffers.inUse(source))
      XCTAssertFalse(textures.inUse(texture))
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
    }
  }

  func testTextureToBufferRecordsDirectionAndExactWriteExtent() {
    withBufferTextureCopyRig { textures, buffers, space, context, commands in
      guard
        let texture = makeTexture(
          &textures, context: context, usage: KMetalTextureUsage.blitSource),
        let destination = buffers.create(
          context: context, space: &space, binding: 52, bytes: 0x1000,
          access: bufferWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      XCTAssertNil(batch.copyFromTexture(
        texture, sourceSlice: 0, sourceLevel: 1,
        sourceOrigin: KMetalTextureOrigin(x: 0, y: 1, z: 0),
        size: KMetalTextureExtent(width: 2, height: 2, depth: 1),
        toBuffer: destination, destinationOffset: 0x40,
        rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
        context: context, buffers: buffers, textures: textures))

      let copy = batch.command(0)?.bufferTextureCopy
      XCTAssertEqual(copy?.direction, .textureToBuffer)
      XCTAssertEqual(copy?.texture.ticket, texture)
      XCTAssertEqual(copy?.buffer.buffer, destination)
      XCTAssertEqual(copy?.buffer.offset, 0x40)
      // Mip level 1 of an 8x8x4 texture is 4x4x2, so the 2x2x1 region fits.
      XCTAssertEqual(copy?.buffer.bytes, 16)
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertTrue(batch.finish(buffers: &buffers, textures: &textures))
    }
  }

  func testEncodingRefusesBadGeometryLayoutUsageAccessAndAliasing() {
    withBufferTextureCopyRig { textures, buffers, space, context, commands in
      guard
        let texture = makeTexture(&textures, context: context),
        let sourceTexture = makeTexture(
          &textures, context: context, binding: 42, usage: KMetalTextureUsage.blitSource),
        let noUsage = makeTexture(
          &textures, context: context, binding: 43, usage: KMetalTextureUsage.sharing),
        let readBuffer = buffers.create(
          context: context, space: &space, binding: 53, bytes: 0x1000,
          access: bufferRead),
        let writeBuffer = buffers.create(
          context: context, space: &space, binding: 54, bytes: 0x1000,
          access: bufferWrite),
        let aliased = buffers.create(
          context: context, space: &space, binding: 41, bytes: 0x1000,
          access: bufferRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      let origin = KMetalTextureOrigin()
      let size = KMetalTextureExtent(width: 2, height: 2, depth: 1)
      XCTAssertEqual(
        batch.copyFromBuffer(
          readBuffer, sourceOffset: 0, rowBytes: 0, bytesPerRow: 8, bytesPerImage: 16,
          toTexture: texture, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, size: size,
          context: context, buffers: buffers, textures: textures),
        .invalidBufferTextureCopy)
      XCTAssertEqual(
        batch.copyFromBuffer(
          readBuffer, sourceOffset: 0, rowBytes: 16, bytesPerRow: 8, bytesPerImage: 16,
          toTexture: texture, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, size: size,
          context: context, buffers: buffers, textures: textures),
        .invalidBufferTextureCopy)
      XCTAssertEqual(
        batch.copyFromBuffer(
          readBuffer, sourceOffset: 0, rowBytes: 8, bytesPerRow: 8, bytesPerImage: 8,
          toTexture: texture, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, size: size,
          context: context, buffers: buffers, textures: textures),
        .invalidBufferTextureCopy,
        "a second row would overlap the next depth slice in the linear layout")
      XCTAssertEqual(
        batch.copyFromBuffer(
          readBuffer, sourceOffset: 0, rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
          toTexture: texture, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: KMetalTextureOrigin(x: 7, y: 0), size: size,
          context: context, buffers: buffers, textures: textures),
        .invalidBufferTextureCopy)
      XCTAssertEqual(
        batch.copyFromBuffer(
          readBuffer, sourceOffset: 0, rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
          toTexture: noUsage, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, size: size,
          context: context, buffers: buffers, textures: textures),
        .invalidBufferTextureCopy)
      XCTAssertEqual(
        batch.copyFromBuffer(
          writeBuffer, sourceOffset: 0, rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
          toTexture: texture, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, size: size,
          context: context, buffers: buffers, textures: textures),
        .invalidRange,
        "a buffer-to-texture source needs device-read access")
      XCTAssertEqual(
        batch.copyFromTexture(
          sourceTexture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin,
          size: size, toBuffer: readBuffer, destinationOffset: 0,
          rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
          context: context, buffers: buffers, textures: textures),
        .invalidRange,
        "a texture-to-buffer destination needs device-write access")
      XCTAssertEqual(
        batch.copyFromBuffer(
          aliased, sourceOffset: 0, rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
          toTexture: texture, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, size: size,
          context: context, buffers: buffers, textures: textures),
        .overlapping)
      XCTAssertEqual(batch.commandCount, 0)
    }
  }

  func testTextureUnawareCommitRefusesAndARefusedCommitCountsNothing() {
    withBufferTextureCopyRig { textures, buffers, space, context, commands in
      guard
        let texture = makeTexture(&textures, context: context),
        let source = buffers.create(
          context: context, space: &space, binding: 55, bytes: 0x1000,
          access: bufferRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.copyFromBuffer(
        source, sourceOffset: 0, rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
        toTexture: texture, destinationSlice: 0, destinationLevel: 0,
        destinationOrigin: KMetalTextureOrigin(),
        size: KMetalTextureExtent(width: 2, height: 2, depth: 1),
        context: context, buffers: buffers, textures: textures))

      XCTAssertFalse(batch.commit(context: context, buffers: &buffers))
      XCTAssertTrue(textures.destroy(texture, drained: { true }))
      XCTAssertFalse(batch.commit(context: context, buffers: &buffers, textures: &textures))
      XCTAssertFalse(batch.committed)
      XCTAssertFalse(buffers.inUse(source), "a refused commit counted the buffer")
    }
  }

  func testProtectedCopiesNeverCrossIntoUnprotectedMemory() {
    withBufferTextureCopyRig { textures, buffers, space, context, commands in
      guard
        let protectedSource = makeTexture(
          &textures, context: context, binding: 44,
          usage: KMetalTextureUsage.blitSource | KMetalTextureUsage.protected),
        let unprotectedDestination = makeTexture(
          &textures, context: context, binding: 45,
          usage: KMetalTextureUsage.blitDestination),
        let protectedDestination = makeTexture(
          &textures, context: context, binding: 46,
          usage: KMetalTextureUsage.blitDestination | KMetalTextureUsage.protected),
        let readBuffer = buffers.create(
          context: context, space: &space, binding: 56, bytes: 0x1000,
          access: bufferRead),
        let writeBuffer = buffers.create(
          context: context, space: &space, binding: 57, bytes: 0x1000,
          access: bufferWrite),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }

      let origin = KMetalTextureOrigin()
      let size = KMetalTextureExtent(width: 2, height: 2, depth: 1)
      XCTAssertEqual(
        batch.copy(
          from: protectedSource, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: origin, size: size,
          to: unprotectedDestination, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, context: context, textures: textures),
        .invalidTextureCopy,
        "a protected source may not be copied into unprotected texture memory")
      XCTAssertNil(
        batch.copy(
          from: protectedSource, sourceSlice: 0, sourceLevel: 0,
          sourceOrigin: origin, size: size,
          to: protectedDestination, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, context: context, textures: textures),
        "a protected-to-protected texture copy stays inside the protected boundary")
      XCTAssertEqual(
        batch.copyFromTexture(
          protectedSource, sourceSlice: 0, sourceLevel: 0, sourceOrigin: origin,
          size: size, toBuffer: writeBuffer, destinationOffset: 0,
          rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
          context: context, buffers: buffers, textures: textures),
        .invalidBufferTextureCopy,
        "ordinary linear memory is not evidence of a protected readback path")
      XCTAssertNil(
        batch.copyFromBuffer(
          readBuffer, sourceOffset: 0, rowBytes: 8, bytesPerRow: 8, bytesPerImage: 16,
          toTexture: protectedDestination, destinationSlice: 0, destinationLevel: 0,
          destinationOrigin: origin, size: size,
          context: context, buffers: buffers, textures: textures),
        "writing unprotected bytes into protected memory exposes no plaintext")
    }
  }

  func testCapturePreservesTheFrozenBufferTextureCopy() {
    withBufferTextureCopyRig { textures, buffers, space, context, commands in
      guard
        let texture = makeTexture(&textures, context: context),
        let source = buffers.create(
          context: context, space: &space, binding: 58, bytes: 0x1000,
          access: bufferRead),
        var batch = KMetalCommandBuffer(context: context, slots: commands)
      else { return XCTFail() }
      XCTAssertNil(batch.copyFromBuffer(
        source, sourceOffset: 0x10, rowBytes: 8, bytesPerRow: 12, bytesPerImage: 28,
        toTexture: texture, destinationSlice: 0, destinationLevel: 0,
        destinationOrigin: KMetalTextureOrigin(x: 1),
        size: KMetalTextureExtent(width: 2, height: 2, depth: 2),
        context: context, buffers: buffers, textures: textures))
      XCTAssertTrue(batch.commit(context: context, buffers: &buffers, textures: &textures))

      var session = KMetalCaptureSlot()
      var recordStorage = [KMetalCaptureRecordSlot](repeating: KMetalCaptureRecordSlot(), count: 2)
      var byteStorage = [UInt8](repeating: 0, count: 16)
      withUnsafeMutablePointer(to: &session) { session in
        recordStorage.withUnsafeMutableBufferPointer { recordStorage in
          byteStorage.withUnsafeMutableBytes { byteStorage in
            guard
              var capture = KMetalCaptureTable(
                slot: session, records: recordStorage, bytes: byteStorage),
              let ticket = capture.begin(context: context)
            else { return XCTFail() }
            XCTAssertNil(capture.record(batch: batch, capture: ticket, context: context))
            let record = capture.record(ticket, at: 0)?.recordedCommand
            XCTAssertEqual(record?.kind, .bufferTextureCopy)
            XCTAssertEqual(record?.bufferTextureCopy, batch.command(0)?.bufferTextureCopy)
          }
        }
      }
    }
  }
}
