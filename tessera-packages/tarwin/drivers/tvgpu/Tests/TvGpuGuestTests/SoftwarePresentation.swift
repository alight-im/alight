import XCTest

@testable import TvGpuGuest

final class TvGpuSoftwarePresentationTests: XCTestCase {
  private func put(_ value: UInt64, bytes count: Int, at offset: Int, into output: inout [UInt8]) {
    for index in 0..<count {
      output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  private func wireCommand(
    grant: MosaicGrant, serial: UInt64, operation: MetalSurfaceOp, deadline: UInt64 = 100
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 64)
    put(0x3153_4d54, bytes: 4, at: 0, into: &bytes)
    put(1, bytes: 2, at: 4, into: &bytes)
    switch operation {
    case .clear(let color):
      put(1, bytes: 2, at: 6, into: &bytes)
      put(UInt64(color), bytes: 4, at: 48, into: &bytes)
    case .blit(let image):
      put(2, bytes: 2, at: 6, into: &bytes)
      put(image, bytes: 8, at: 32, into: &bytes)
    }
    put(grant.epoch, bytes: 8, at: 8, into: &bytes)
    put(serial, bytes: 8, at: 16, into: &bytes)
    put(grant.surface, bytes: 8, at: 24, into: &bytes)
    put(deadline, bytes: 8, at: 40, into: &bytes)
    put(UInt64(grant.width), bytes: 4, at: 52, into: &bytes)
    put(UInt64(grant.height), bytes: 4, at: 56, into: &bytes)
    return bytes
  }

  private func sourceGrant(
    image: UInt64 = 77, client: UInt64 = 5, context: UInt64 = 44, epoch: UInt64 = 7,
    pixels: TvGpuSoftwareImage
  ) -> TvGpuSoftwareSourceGrant? {
    TvGpuSoftwareSourceGrant(
      image: image, client: client, context: context, epoch: epoch, pixels: pixels)
  }

  private func allocation(_ bytes: Int) -> UnsafeMutableRawPointer {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    return pointer
  }

  private func pixel(_ base: UnsafeMutableRawPointer, _ offset: Int) -> [UInt8] {
    (0..<4).map { base.load(fromByteOffset: offset + $0, as: UInt8.self) }
  }

  func testSoftwareSurfaceExecutesExactClearAndBlitWithoutAliasing() {
    let bytes = 4 * 4 * 4
    let target = allocation(bytes)
    let source = allocation(bytes)
    defer { target.deallocate(); source.deallocate() }
    for index in 0..<bytes {
      source.advanced(by: index).storeBytes(of: UInt8(truncatingIfNeeded: index &+ 7), as: UInt8.self)
    }
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
      chargedBytes: UInt64(bytes)),
      let targetImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: target, count: bytes), width: 4, height: 4),
      let sourceImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: source, count: bytes), width: 4, height: 4)
    else {
      XCTFail("valid software surface inputs rejected")
      return
    }
    guard var surface = TvGpuSoftwareSurface(grant: grant, target: targetImage) else {
      XCTFail("valid software surface rejected")
      return
    }
    let clearWire = wireCommand(grant: grant, serial: 1, operation: .clear(0x1122_3344))
    guard let clearCommand = MetalSurfaceCommand(bytes: clearWire, grant: grant) else {
      XCTFail("valid wire command rejected")
      return
    }
    XCTAssertEqual(clearWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { _ in nil })
    }, .accepted)
    for pixelIndex in 0..<16 {
      XCTAssertEqual(pixel(target, pixelIndex * 4), [0x44, 0x33, 0x22, 0x11])
    }
    XCTAssertEqual(surface.poll(), MosaicReceipt(.rendered, command: clearCommand))
    XCTAssertNil(surface.poll())

    // A non-increasing serial is not consumed, and release of the completed
    // copy is a separate event from rendering.
    XCTAssertEqual(clearWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { _ in nil })
    }, .notSubmitted)
    XCTAssertEqual(
      surface.release(by: 9, epoch: grant.epoch, serial: clearCommand.serial),
      MosaicReceipt(.released, command: clearCommand))

    let blitWire = wireCommand(grant: grant, serial: 2, operation: .blit(77))
    guard let blitCommand = MetalSurfaceCommand(bytes: blitWire, grant: grant) else {
      XCTFail("valid blit command rejected")
      return
    }
    XCTAssertEqual(blitWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { id in
        id == 77 ? sourceGrant(pixels: sourceImage) : nil
      })
    }, .accepted)
    for index in 0..<bytes {
      XCTAssertEqual(
        target.load(fromByteOffset: index, as: UInt8.self),
        UInt8(truncatingIfNeeded: index &+ 7))
    }
    XCTAssertEqual(surface.poll(), MosaicReceipt(.rendered, command: blitCommand))

    // The object identifier alone is not authority: resolving it to aliasing
    // target memory rejects the command before a partial copy can exist.
    let aliasWire = wireCommand(grant: grant, serial: 3, operation: .blit(78))
    target.storeBytes(of: UInt8(0xa5), as: UInt8.self)
    XCTAssertEqual(aliasWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { id in
        id == 78 ? sourceGrant(image: 78, pixels: targetImage) : nil
      })
    }, .notSubmitted)
    XCTAssertEqual(target.load(as: UInt8.self), 0xa5)

    // A resolver proof from another client, context or epoch, or one naming a
    // different local image, cannot borrow the destination lane's authority.
    XCTAssertEqual(aliasWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { id in
        id == 78 ? sourceGrant(image: 78, client: 6, pixels: sourceImage) : nil
      })
    }, .notSubmitted)
    XCTAssertEqual(aliasWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { id in
        id == 78 ? sourceGrant(image: 78, context: 45, pixels: sourceImage) : nil
      })
    }, .notSubmitted)
    XCTAssertEqual(aliasWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { id in
        id == 78 ? sourceGrant(image: 78, epoch: 8, pixels: sourceImage) : nil
      })
    }, .notSubmitted)
    XCTAssertEqual(aliasWire.withUnsafeBytes {
      surface.submit(buffer: $0, by: 5, now: 1, resolveRead: { id in
        id == 78 ? sourceGrant(image: 79, pixels: sourceImage) : nil
      })
    }, .notSubmitted)
    XCTAssertEqual(target.load(as: UInt8.self), 0xa5)
  }

  func testTransportCarriesSoftwarePresentationThroughCompositionRelease() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    let commandMemory = allocation(commandBytes)
    let receiptMemory = allocation(receiptBytes)
    let surfaceMemory = allocation(4 * 4 * 4)
    let outputMemory = allocation(4 * 4 * 4)
    let commandScratchMemory = allocation(64)
    let receiptScratchMemory = allocation(64)
    let deviceScratchMemory = allocation(64)
    let completionScratchMemory = allocation(64)
    defer {
      commandMemory.deallocate()
      receiptMemory.deallocate()
      surfaceMemory.deallocate()
      outputMemory.deallocate()
      commandScratchMemory.deallocate()
      receiptScratchMemory.deallocate()
      deviceScratchMemory.deallocate()
      completionScratchMemory.deallocate()
    }
    let commandBuffer = UnsafeMutableRawBufferPointer(start: commandScratchMemory, count: 64)
    let receiptBuffer = UnsafeMutableRawBufferPointer(start: receiptScratchMemory, count: 64)
    let deviceBuffer = UnsafeMutableRawBufferPointer(start: deviceScratchMemory, count: 64)
    let completionBuffer = UnsafeMutableRawBufferPointer(start: completionScratchMemory, count: 64)
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: UnsafeMutableRawBufferPointer(start: commandMemory, count: commandBytes),
      receiptMemory: UnsafeMutableRawBufferPointer(start: receiptMemory, count: receiptBytes),
      negotiation: tvGpuTestNegotiation()!),
      var device = TvGpuDeviceEndpoint(
        openingCommandMemory: UnsafeMutableRawBufferPointer(start: commandMemory, count: commandBytes),
        receiptMemory: UnsafeMutableRawBufferPointer(start: receiptMemory, count: receiptBytes),
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let targetImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: surfaceMemory, count: 4 * 4 * 4),
        width: 4, height: 4),
      let outputImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: outputMemory, count: 4 * 4 * 4),
        width: 4, height: 4)
    else {
      XCTFail("valid end-to-end inputs rejected")
      return
    }
    guard var surface = TvGpuSoftwareSurface(grant: grant, target: targetImage) else {
      XCTFail("valid software surface rejected")
      return
    }
    guard var channel = TvGpuPresentationChannel(
      grant: grant, endpoint: guest,
      commandScratch: commandBuffer, receiptScratch: receiptBuffer)
    else {
      XCTFail("valid channel rejected")
      return
    }
    guard let command = channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff20_1040),
      canRead: { _ in false })
    else {
      XCTFail("first frame rejected")
      return
    }

    XCTAssertEqual(device.pollCommand(into: deviceBuffer), .copied)
    XCTAssertEqual(
      surface.submit(buffer: UnsafeRawBufferPointer(deviceBuffer), by: 5, now: 1) { _ in nil },
      .accepted)
    guard let rendered = surface.poll() else {
      XCTFail("software backend did not complete rendered work")
      return
    }
    XCTAssertEqual(rendered, MosaicReceipt(.rendered, command: command))
    XCTAssertTrue(rendered.encodeSlot(into: completionBuffer))
    XCTAssertEqual(device.complete(UnsafeRawBufferPointer(completionBuffer)), .written)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertFalse(channel.reusable)

    guard let outstanding = channel.outstanding,
      let sampled = surface.sample(by: 9, command: outstanding)
    else {
      XCTFail("completed surface could not be sampled by its compositor")
      return
    }
    surface.holdForCopy()
    let layerPointer = UnsafeMutablePointer<TvGpuSoftwareLayer>.allocate(capacity: 1)
    layerPointer.initialize(to: TvGpuSoftwareLayer(
      grant: sampled.grant, image: sampled.image.readOnly, x: 1, y: 1))
    defer { layerPointer.deallocate() }
    let layers = UnsafeBufferPointer(start: layerPointer, count: 1)
    let admission = TvGpuSoftwareComposition.begin(by: 9, output: outputImage, layers: layers)
    surface.endCopy()
    XCTAssertEqual(admission.0, .admitted)
    guard var frame = admission.1 else {
      XCTFail("valid composition rejected")
      return
    }
    XCTAssertTrue(frame.collect())
    XCTAssertTrue(frame.latch(by: 9))
    guard let hit = frame.hit(x: 2, y: 2) else {
      XCTFail("latched layer did not hit")
      return
    }
    XCTAssertEqual(hit.client, 5)
    XCTAssertEqual(hit.context, 44)
    XCTAssertEqual(hit.surface, 19)
    XCTAssertEqual(hit.epoch, grant.epoch)
    XCTAssertEqual(hit.x, 1)
    XCTAssertEqual(hit.y, 1)
    XCTAssertEqual(pixel(outputMemory, (2 * 4 + 2) * 4), [0x40, 0x10, 0x20, 0xff])
    XCTAssertEqual(pixel(outputMemory, 0), [0, 0, 0, 255])
    XCTAssertNil(frame.hit(x: 0, y: 0))

    guard let released = surface.release(
      by: 9, epoch: grant.epoch, serial: outstanding.serial)
    else {
      XCTFail("completed composition did not release the surface")
      return
    }
    XCTAssertTrue(released.encodeSlot(into: completionBuffer))
    XCTAssertEqual(device.complete(UnsafeRawBufferPointer(completionBuffer)), .written)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertTrue(channel.reusable)
    frame.retire()
    XCTAssertNil(frame.hit(x: 2, y: 2))
  }

  func testCompositionRejectsDuplicateSurfacesBeforeTouchingOutput() {
    let bytes = 2 * 2 * 4
    let firstMemory = allocation(bytes)
    let secondMemory = allocation(bytes)
    let outputMemory = allocation(bytes)
    defer { firstMemory.deallocate(); secondMemory.deallocate(); outputMemory.deallocate() }
    firstMemory.initializeMemory(as: UInt8.self, repeating: 0x11, count: bytes)
    secondMemory.initializeMemory(as: UInt8.self, repeating: 0x33, count: bytes)
    outputMemory.initializeMemory(as: UInt8.self, repeating: 0xaa, count: bytes)
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 2, height: 2,
      chargedBytes: UInt64(bytes)),
      let firstImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: firstMemory, count: bytes), width: 2, height: 2),
      let output = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: outputMemory, count: bytes), width: 2, height: 2)
    else {
      XCTFail("valid composition inputs rejected")
      return
    }
    let layer = TvGpuSoftwareLayer(grant: grant, image: firstImage.readOnly, x: 0, y: 0)
    let layerPointer = UnsafeMutablePointer<TvGpuSoftwareLayer>.allocate(capacity: 2)
    layerPointer.initialize(to: layer)
    layerPointer.advanced(by: 1).initialize(to: layer)
    defer { layerPointer.deallocate() }
    let layers = UnsafeBufferPointer(start: layerPointer, count: 2)
    let result = TvGpuSoftwareComposition.begin(by: 9, output: output, layers: layers)
    XCTAssertEqual(result.0, .duplicateSurface)
    XCTAssertNil(result.1)
    XCTAssertEqual(outputMemory.load(as: UInt8.self), 0xaa)
    XCTAssertEqual(outputMemory.load(fromByteOffset: bytes - 1, as: UInt8.self), 0xaa)

    // Surface IDs are context-local. The same numeric ID in another
    // authenticated context is a different surface and must not be rejected
    // as a duplicate merely because its wire integer matches.
    guard let otherGrant = MosaicGrant(
      client: 6, context: 45, compositor: 9, epoch: 7, surface: 19,
      width: 2, height: 2, chargedBytes: UInt64(bytes)),
      let secondImage = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: secondMemory, count: bytes),
        width: 2, height: 2)
    else {
      XCTFail("cross-context collision setup rejected")
      return
    }
    layerPointer.advanced(by: 1).pointee = TvGpuSoftwareLayer(
      grant: otherGrant, image: secondImage.readOnly, x: 0, y: 0)
    let collision = TvGpuSoftwareComposition.begin(by: 9, output: output, layers: layers)
    XCTAssertEqual(collision.0, .admitted)
    XCTAssertNotNil(collision.1)
    XCTAssertEqual(outputMemory.load(as: UInt8.self), 0x33)
  }

  func testRevocationRetainsExactOutstandingCommandForDrain() {
    let bytes = 2 * 2 * 4
    let targetMemory = allocation(bytes)
    defer { targetMemory.deallocate() }
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
      width: 2, height: 2, chargedBytes: UInt64(bytes)),
      let target = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: targetMemory, count: bytes),
        width: 2, height: 2),
      var surface = TvGpuSoftwareSurface(grant: grant, target: target)
    else {
      XCTFail("valid surface rejected")
      return
    }
    let wire = wireCommand(grant: grant, serial: 1, operation: .clear(0xff00_0000), deadline: 20)
    guard let command = MetalSurfaceCommand(bytes: wire, grant: grant) else {
      XCTFail("valid command rejected")
      return
    }
    XCTAssertEqual(
      wire.withUnsafeBytes { surface.submit(buffer: $0, by: 5, now: 1) { _ in nil } },
      .accepted)
    XCTAssertEqual(surface.outstanding, command)
    surface.revoke()
    XCTAssertTrue(surface.isRetired)
    XCTAssertEqual(
      surface.outstanding, command,
      "revocation hid the exact frame whose backing must drain")
    XCTAssertNil(surface.poll())
    XCTAssertNil(surface.release(by: 9, epoch: grant.epoch, serial: command.serial))
  }
}
