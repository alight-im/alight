#if canImport(Metal)
import Darwin
import Metal
import MosaicMetal
import TvGpuGuest
import XCTest

private struct CountingInterrupt: TvGpuCompletionInterruptHook {
  var raises = 0
  mutating func raise() { raises += 1 }
}

private func laneTestNegotiation(
  client: UInt64 = 5, commandCapacity: Int = 64, receiptCapacity: Int = 64
) -> TvGpuQueueNegotiation? {
  guard let capabilities = TvGpuParavirtualCapabilities(
    device: 31, slotEpoch: 7, features: TvGpuParavirtualFeature.validMask,
    maximumCommandCapacity: 65_536, maximumReceiptCapacity: 65_536)
  else { return nil }
  return TvGpuQueueNegotiation.negotiate(
    capabilities: capabilities, client: client, context: 44, profileVersion: 1,
    requestedFeatures: 0, commandCapacity: commandCapacity,
    receiptCapacity: receiptCapacity)
}

private struct LaneRingFixture {
  let commandMemory: UnsafeMutableRawPointer
  let receiptMemory: UnsafeMutableRawPointer
  let commandScratch: UnsafeMutableRawPointer
  let receiptScratch: UnsafeMutableRawPointer
  let deviceCommandScratch: UnsafeMutableRawPointer
  let deviceCompletionScratch: UnsafeMutableRawPointer
  let commandBytes: Int
  let receiptBytes: Int

  static func make() -> LaneRingFixture? {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else { return nil }
    return LaneRingFixture(
      commandMemory: allocate(commandBytes), receiptMemory: allocate(receiptBytes),
      commandScratch: allocate(64), receiptScratch: allocate(64),
      deviceCommandScratch: allocate(64), deviceCompletionScratch: allocate(64),
      commandBytes: commandBytes, receiptBytes: receiptBytes)

    func allocate(_ bytes: Int) -> UnsafeMutableRawPointer {
      let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
      pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
      return pointer
    }
  }

  func deallocate() {
    commandMemory.deallocate()
    receiptMemory.deallocate()
    commandScratch.deallocate()
    receiptScratch.deallocate()
    deviceCommandScratch.deallocate()
    deviceCompletionScratch.deallocate()
  }

  var commandBuffer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: commandMemory, count: commandBytes)
  }
  var receiptBuffer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: receiptMemory, count: receiptBytes)
  }
  var guestCommandScratch: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: commandScratch, count: 64)
  }
  var guestReceiptScratch: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: receiptScratch, count: 64)
  }
  var laneCommandScratch: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: deviceCommandScratch, count: 64)
  }
  var laneCompletionScratch: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: deviceCompletionScratch, count: 64)
  }
}

final class MetalDeviceLaneTests: XCTestCase {
  private let grant = MosaicGrant(
    client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
    width: 64, height: 48, chargedBytes: 64 * 48 * 4)!
  private let region = MTLRegionMake2D(0, 0, 64, 48)

  private func makeTarget(_ gpu: any MTLDevice, width: Int = 64, height: Int = 48) -> (any MTLTexture)? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    return gpu.makeTexture(descriptor: descriptor)
  }

  private func pixels(_ texture: any MTLTexture, width: Int = 64, height: Int = 48) -> [UInt8] {
    var pixels = [UInt8](repeating: 1, count: width * height * 4)
    let region = MTLRegionMake2D(0, 0, width, height)
    pixels.withUnsafeMutableBytes {
      texture.getBytes($0.baseAddress!, bytesPerRow: width * 4, from: region, mipmapLevel: 0)
    }
    return pixels
  }

  private func prepareSentinel(_ texture: any MTLTexture, _ value: UInt8, width: Int = 64, height: Int = 48) {
    let sentinel = [UInt8](repeating: value, count: width * height * 4)
    let region = MTLRegionMake2D(0, 0, width, height)
    sentinel.withUnsafeBytes {
      texture.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width * 4)
    }
  }

  /// One whole ring-transport rig: guest channel, device lane, ring memory
  /// and Metal target. Noncopyable because the channel and lane are; the
  /// fixture's raw memory is released explicitly by `deallocate`.
  private struct Rig: ~Copyable {
    var channel: TvGpuPresentationChannel
    var lane: MosaicMetalDeviceLane
    let fixture: LaneRingFixture
    let device: MetalSurfaceDevice
    let target: any MTLTexture

    func deallocate() { fixture.deallocate() }
  }

  private func makeRig(
    _ gpu: any MTLDevice, queue: any MTLCommandQueue
  ) -> Rig? {
    guard let fixture = LaneRingFixture.make(), let negotiation = laneTestNegotiation(),
      let guest = TvGpuGuestEndpoint.initialize(
        commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: negotiation),
      let deviceEndpoint = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: negotiation),
      let target = makeTarget(gpu),
      let device = MetalSurfaceDevice(grant: grant, queue: queue, target: target),
      let channel = TvGpuPresentationChannel(
        grant: grant, endpoint: guest,
        commandScratch: fixture.guestCommandScratch,
        receiptScratch: fixture.guestReceiptScratch)
    else { return nil }
    guard let lane = MosaicMetalDeviceLane(
      device: device, endpoint: deviceEndpoint,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
      commandScratch: fixture.laneCommandScratch,
      completionScratch: fixture.laneCompletionScratch,
      executionClock: { 0 })
    else { return nil }
    return Rig(
      channel: channel, lane: lane, fixture: fixture, device: device, target: target)
  }

  private func pumpRendered(_ lane: inout MosaicMetalDeviceLane) -> TvGpuDeviceCompletionPoll {
    var interrupt = CountingInterrupt()
    let limit = ContinuousClock.now + .seconds(5)
    var result = lane.pollRendered(interrupt: &interrupt)
    while result == .empty && ContinuousClock.now < limit {
      Thread.sleep(forTimeInterval: 0.001)
      result = lane.pollRendered(interrupt: &interrupt)
    }
    return result
  }

  func testRingTransportExecutesClearAndBlitOnMetalWithExactPixels() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeRig(gpu, queue: queue) else {
      XCTFail("rig rejected")
      return
    }
    defer { rig.fixture.deallocate() }

    // A clear command encoded by the guest lane crosses both rings and lands
    // exact pixels through real Metal execution.
    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      rig.lane.pollCommand(resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(interrupt.raises, 0, "accepted work is not completion evidence")
    XCTAssertEqual(rig.lane.performanceCounters(performanceEntitled: true)?.submissions, 1)
    XCTAssertNil(rig.lane.performanceCounters(performanceEntitled: false))
    XCTAssertEqual(pumpRendered(&rig.lane), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .rendered(command))
    XCTAssertFalse(rig.channel.reusable)
    XCTAssertEqual(
      pixels(rig.target),
      Array(repeating: [0x20, 0x40, 0x80, 0xff] as [UInt8], count: 3072).flatMap { $0 })

    // The completed surface is sampleable through the lane, and release is a
    // distinct wire phase that makes the guest lane reusable.
    XCTAssertNotNil(rig.lane.sample(by: 9, command: command))
    rig.lane.holdForCopy()
    rig.lane.endCopy()
    XCTAssertEqual(
      rig.lane.publishRelease(by: 9, epoch: 7, serial: command.serial, interrupt: &interrupt),
      .published)
    XCTAssertEqual(rig.channel.pollEvent(), .released(command))
    XCTAssertTrue(rig.channel.reusable)
    XCTAssertNil(rig.lane.outstanding)

    // A blit of a read-only source image crosses the same transport and lands
    // exact copied pixels.
    let sourceDescriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: 64, height: 48, mipmapped: false)
    sourceDescriptor.usage = [.shaderRead]
    sourceDescriptor.storageMode = .shared
    let source = try XCTUnwrap(gpu.makeTexture(descriptor: sourceDescriptor))
    let original = (0..<(64 * 48 * 4)).map { UInt8(truncatingIfNeeded: $0 &* 37) }
    original.withUnsafeBytes {
      source.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 256)
    }
    let proof = try XCTUnwrap(
      MosaicMetalSourceGrant(image: 73, client: 5, context: 44, epoch: 7, texture: source))
    let blit = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 2, deadline: .max - 1, operation: .blit(73), canRead: { $0 == 73 }))
    XCTAssertEqual(
      rig.lane.pollCommand(resolveRead: { $0 == 73 ? proof : nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(pumpRendered(&rig.lane), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .rendered(blit))
    XCTAssertEqual(pixels(rig.target), original)
    XCTAssertEqual(
      rig.lane.publishRelease(by: 9, epoch: 7, serial: blit.serial, interrupt: &interrupt), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .released(blit))
    XCTAssertTrue(rig.channel.reusable)
  }

  func testRingTransportPublishesExactPixelsIntoRegisteredMemoryBacking() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    let width = 64
    let height = 48
    let pixelBytes = width * height * 4
    let pageBytes = Int(getpagesize())
    let backingBytes = ((pixelBytes + pageBytes - 1) / pageBytes) * pageBytes
    let targetPointer = UnsafeMutableRawPointer.allocate(byteCount: backingBytes, alignment: pageBytes)
    let sourcePointer = UnsafeMutableRawPointer.allocate(byteCount: backingBytes, alignment: pageBytes)
    defer {
      targetPointer.deallocate()
      sourcePointer.deallocate()
    }
    targetPointer.initializeMemory(as: UInt8.self, repeating: 0xa5, count: backingBytes)
    sourcePointer.initializeMemory(as: UInt8.self, repeating: 0x5a, count: backingBytes)
    let targetBacking = UnsafeMutableRawBufferPointer(start: targetPointer, count: backingBytes)
    let sourceBacking = UnsafeMutableRawBufferPointer(start: sourcePointer, count: backingBytes)
    guard let targetImage = MosaicMetalMemoryImage(
      device: gpu, image: 19, client: 5, context: 44, epoch: 7,
      backing: targetBacking, width: 64, height: 48),
      let sourceImage = MosaicMetalMemoryImage(
        device: gpu, image: 73, client: 5, context: 44, epoch: 7,
        backing: sourceBacking, width: 64, height: 48),
      let fixture = LaneRingFixture.make(),
      let negotiation = laneTestNegotiation(),
      let guest = TvGpuGuestEndpoint.initialize(
        commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: negotiation),
      let deviceEndpoint = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: negotiation),
      let memoryDevice = MetalSurfaceDevice(
        grant: grant, queue: queue, target: targetImage.texture,
        memoryImage: targetImage),
      var channel = TvGpuPresentationChannel(
        grant: grant, endpoint: guest,
        commandScratch: fixture.guestCommandScratch,
        receiptScratch: fixture.guestReceiptScratch),
      var lane = MosaicMetalDeviceLane(
        device: memoryDevice, endpoint: deviceEndpoint,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: fixture.laneCommandScratch,
        completionScratch: fixture.laneCompletionScratch,
        executionClock: { 0 })
    else {
      XCTFail("memory-backed ring rig rejected")
      return
    }
    defer { fixture.deallocate() }

    let clear = try XCTUnwrap(
      channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      lane.pollCommand(resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(pumpRendered(&lane), .published)
    XCTAssertEqual(channel.pollEvent(), .rendered(clear))
    let observedClear = Array(UnsafeBufferPointer(
      start: targetPointer.assumingMemoryBound(to: UInt8.self), count: pixelBytes))
    let expectedClear = (0..<(width * height)).flatMap { _ in
      [0x20, 0x40, 0x80, 0xff] as [UInt8]
    }
    XCTAssertEqual(observedClear, expectedClear)
    XCTAssertEqual(
      lane.publishRelease(by: 9, epoch: 7, serial: clear.serial, interrupt: &interrupt),
      .published)
    XCTAssertEqual(channel.pollEvent(), .released(clear))

    let original = (0..<pixelBytes).map { UInt8(truncatingIfNeeded: $0 &* 37) }
    original.withUnsafeBytes { bytes in
      sourcePointer.copyMemory(from: bytes.baseAddress!, byteCount: pixelBytes)
    }
    let blit = try XCTUnwrap(
      channel.present(
        by: 5, epoch: 7, now: 2, deadline: .max - 1, operation: .blit(73),
        canRead: { $0 == 73 }))
    XCTAssertNil(sourceImage.sourceGrant(destination: sourceImage))
    XCTAssertEqual(
      lane.pollCommand(
        resolveRead: { $0 == 73 ? sourceImage.sourceGrant(destination: targetImage) : nil },
        interrupt: &interrupt),
      .accepted)
    XCTAssertEqual(pumpRendered(&lane), .published)
    XCTAssertEqual(channel.pollEvent(), .rendered(blit))
    let observedBlit = Array(UnsafeBufferPointer(
      start: targetPointer.assumingMemoryBound(to: UInt8.self), count: pixelBytes))
    XCTAssertEqual(observedBlit, original)
    let padding = Array(UnsafeBufferPointer(
      start: targetPointer.advanced(by: pixelBytes).assumingMemoryBound(to: UInt8.self),
      count: backingBytes - pixelBytes))
    XCTAssertEqual(padding, [UInt8](repeating: 0xa5, count: backingBytes - pixelBytes))
    XCTAssertEqual(
      lane.publishRelease(by: 9, epoch: 7, serial: blit.serial, interrupt: &interrupt),
      .published)
    XCTAssertEqual(channel.pollEvent(), .released(blit))
  }

  func testExpiredDeadlineIsExactlyFailedWithoutWritingPixels() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    // The guest lane admits the command before its deadline, but the lane's
    // trusted execution clock is already at it: definite failure, no pixel.
    guard let fixture2 = LaneRingFixture.make(),
      let negotiation = laneTestNegotiation(),
      let guest2 = TvGpuGuestEndpoint.initialize(
        commandMemory: fixture2.commandBuffer, receiptMemory: fixture2.receiptBuffer,
        negotiation: negotiation),
      let endpoint2 = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture2.commandBuffer, receiptMemory: fixture2.receiptBuffer,
        negotiation: negotiation),
      let target2 = makeTarget(gpu),
      let device2 = MetalSurfaceDevice(grant: grant, queue: queue, target: target2),
      var channel2 = TvGpuPresentationChannel(
        grant: grant, endpoint: guest2,
        commandScratch: fixture2.guestCommandScratch,
        receiptScratch: fixture2.guestReceiptScratch)
    else {
      XCTFail("second rig rejected")
      return
    }
    defer { fixture2.deallocate() }
    prepareSentinel(target2, 0x5a)
    let sentinel = pixels(target2)
    var lane2 = MosaicMetalDeviceLane(
      device: device2, endpoint: endpoint2,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
      commandScratch: fixture2.laneCommandScratch,
      completionScratch: fixture2.laneCompletionScratch,
      executionClock: { 100 })!
    let command = try XCTUnwrap(
      channel2.present(
        by: 5, epoch: 7, now: 1, deadline: 100, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      lane2.pollCommand(resolveRead: { _ in nil }, interrupt: &interrupt), .rejected)
    XCTAssertEqual(interrupt.raises, 1, "the exact failure receipt is published at once")
    XCTAssertEqual(pixels(target2), sentinel)
    XCTAssertEqual(channel2.pollEvent(), .failed(command))
    XCTAssertTrue(channel2.isRetired)
    let fault = try XCTUnwrap(lane2.takeFaultReport())
    XCTAssertEqual(fault.kind, .admissionFailure)
    XCTAssertEqual(fault.serial, command.serial)
    XCTAssertNil(lane2.takeFaultReport())
  }

  func testMalformedRingBytesQuarantineTheLane() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeRig(gpu, queue: queue) else {
      XCTFail("rig rejected")
      return
    }
    defer { rig.fixture.deallocate() }

    // Garbage bytes written straight into the command ring have no exact
    // frame identity: quarantine rather than a guessed failure receipt.
    var garbage = [UInt8](repeating: 0, count: 64)
    garbage[0] = 0xff
    let written = garbage.withUnsafeBytes { bytes -> TvGpuRingWrite in
      var endpoint = TvGpuGuestEndpoint(
        openingCommandMemory: rig.fixture.commandBuffer,
        receiptMemory: rig.fixture.receiptBuffer,
        negotiation: laneTestNegotiation()!)!
      return endpoint.submitCommand(bytes)
    }
    XCTAssertEqual(written, .written)
    XCTAssertEqual(rig.lane.pollCommand(resolveRead: { _ in nil }), .transportFault)
    XCTAssertTrue(rig.lane.isQuarantined)
    let fault = try XCTUnwrap(rig.lane.takeFaultReport())
    XCTAssertEqual(fault.kind, .malformedCommand)
    XCTAssertEqual(fault.scope, .queue)
  }

  func testResetBeforeCompletionPublishesExactFailure() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeRig(gpu, queue: queue) else {
      XCTFail("rig rejected")
      return
    }
    defer { rig.fixture.deallocate() }
    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      rig.lane.pollCommand(resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    // Revocation before GPU completion completes the exact frame's timeline
    // with failure; the frame stays visible as drain evidence.
    XCTAssertEqual(
      rig.lane.revoke(kind: .reset, recoveryPossible: false, interrupt: &interrupt), .published)
    XCTAssertEqual(interrupt.raises, 1)
    XCTAssertEqual(rig.channel.pollEvent(), .failed(command))
    XCTAssertTrue(rig.channel.isRetired)
    XCTAssertEqual(rig.lane.outstanding, command)
    // Repeated revocation never duplicates the timeline completion.
    XCTAssertEqual(
      rig.lane.revoke(kind: .reset, recoveryPossible: false, interrupt: &interrupt), .empty)
    let fault = try XCTUnwrap(rig.lane.takeFaultReport())
    XCTAssertEqual(fault.kind, .reset)
    XCTAssertEqual(fault.serial, command.serial)
  }


  func testSurfaceRebindKeepsTheLaneAndExecutesOnTheFreshMetalTarget() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeRig(gpu, queue: queue) else {
      XCTFail("rig rejected")
      return
    }
    defer { rig.fixture.deallocate() }

    // Complete one frame on the original registration first. Rebinding is a
    // surface replacement, not a fresh lane: the next wire serial continues
    // after it instead of restarting at one.
    let first = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff00_00ff),
        canRead: { _ in false }))
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      rig.lane.pollCommand(resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(pumpRendered(&rig.lane), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .rendered(first))
    XCTAssertEqual(
      rig.lane.publishRelease(by: 9, epoch: 7, serial: first.serial, interrupt: &interrupt),
      .published)
    XCTAssertEqual(rig.channel.pollEvent(), .released(first))

    prepareSentinel(rig.target, 0x5a)
    let originalSentinel = pixels(rig.target)
    let replacementTarget = try XCTUnwrap(makeTarget(gpu, width: 2, height: 2))
    let replacementGrant = try XCTUnwrap(MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 16))
    XCTAssertTrue(rig.channel.rebindSurface(grant: replacementGrant))
    XCTAssertTrue(rig.lane.rebindSurface(grant: replacementGrant, target: replacementTarget))

    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 2, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    XCTAssertEqual(command.serial, first.serial + 1)
    XCTAssertEqual(command.surface, 23)
    XCTAssertEqual(
      rig.lane.pollCommand(resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(pumpRendered(&rig.lane), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .rendered(command))
    XCTAssertEqual(pixels(replacementTarget, width: 2, height: 2), [
      0x20, 0x40, 0x80, 0xff,
      0x20, 0x40, 0x80, 0xff,
      0x20, 0x40, 0x80, 0xff,
      0x20, 0x40, 0x80, 0xff,
    ])
    XCTAssertEqual(pixels(rig.target), originalSentinel)
    XCTAssertEqual(
      rig.lane.publishRelease(by: 9, epoch: 7, serial: command.serial, interrupt: &interrupt),
      .published)
    XCTAssertEqual(rig.channel.pollEvent(), .released(command))
    XCTAssertTrue(rig.channel.reusable)
  }

  func testSurfaceRebindIsRefusedUntilFrameEvidenceDrains() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeRig(gpu, queue: queue) else {
      XCTFail("rig rejected")
      return
    }
    defer { rig.fixture.deallocate() }

    let replacementTarget = try XCTUnwrap(makeTarget(gpu, width: 2, height: 2))
    let replacementGrant = try XCTUnwrap(MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 16))
    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      rig.lane.pollCommand(resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(pumpRendered(&rig.lane), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .rendered(command))

    XCTAssertFalse(rig.channel.rebindSurface(grant: replacementGrant))
    XCTAssertFalse(rig.lane.rebindSurface(grant: replacementGrant, target: replacementTarget))
    XCTAssertNotNil(rig.lane.sample(by: 9, command: command))
    rig.lane.holdForCopy()
    rig.lane.endCopy()
    XCTAssertEqual(
      rig.lane.publishRelease(by: 9, epoch: 7, serial: command.serial, interrupt: &interrupt),
      .published)
    XCTAssertEqual(rig.channel.pollEvent(), .released(command))
    XCTAssertTrue(rig.channel.rebindSurface(grant: replacementGrant))
    XCTAssertTrue(rig.lane.rebindSurface(grant: replacementGrant, target: replacementTarget))
  }

  func testSurfaceRebindRefusesAWrongCompositorOrIncompatibleTarget() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeRig(gpu, queue: queue) else {
      XCTFail("rig rejected")
      return
    }
    defer { rig.fixture.deallocate() }

    let target = try XCTUnwrap(makeTarget(gpu, width: 2, height: 2))
    let wrongCompositor = try XCTUnwrap(MosaicGrant(
      client: 5, context: 44, compositor: 10, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 16))
    let replacementGrant = try XCTUnwrap(MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 16))
    let wrongSize = try XCTUnwrap(makeTarget(gpu, width: 4, height: 4))
    XCTAssertFalse(rig.channel.rebindSurface(grant: wrongCompositor))
    XCTAssertFalse(rig.lane.rebindSurface(grant: wrongCompositor, target: target))
    XCTAssertFalse(rig.lane.rebindSurface(grant: replacementGrant, target: wrongSize))
    XCTAssertTrue(rig.channel.rebindSurface(grant: replacementGrant))
    XCTAssertTrue(rig.lane.rebindSurface(grant: replacementGrant, target: target))
  }

  func testResetOfUnconsumedPublishedCommandFailsItWithoutExecuting() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeRig(gpu, queue: queue) else {
      XCTFail("rig rejected")
      return
    }
    defer { rig.fixture.deallocate() }
    prepareSentinel(rig.target, 0xa5)
    let sentinel = pixels(rig.target)
    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    // Reset wins the race before the pump copies the published command out:
    // its ownership transfers to the device exactly once and never executes.
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      rig.lane.revoke(kind: .reset, recoveryPossible: false, interrupt: &interrupt), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .failed(command))
    // Let any erroneously admitted Metal work finish, then prove no pixel moved.
    Thread.sleep(forTimeInterval: 0.2)
    XCTAssertEqual(pixels(rig.target), sentinel)
  }
}

private struct MetalServiceRig: ~Copyable {
  var channel: TvGpuPresentationChannel
  var service: MosaicMetalDeviceServiceLane<CountingInterrupt>
  let fixture: LaneRingFixture
  let target: any MTLTexture

  func deallocate() { fixture.deallocate() }
}

extension MetalDeviceLaneTests {
  private func makeServiceRig(
    _ gpu: any MTLDevice, queue: any MTLCommandQueue
  ) -> MetalServiceRig? {
    guard let fixture = LaneRingFixture.make(), let negotiation = laneTestNegotiation(),
      let guest = TvGpuGuestEndpoint.initialize(
        commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: negotiation),
      let deviceEndpoint = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: negotiation),
      let target = makeTarget(gpu),
      let device = MetalSurfaceDevice(grant: grant, queue: queue, target: target),
      let channel = TvGpuPresentationChannel(
        grant: grant, endpoint: guest,
        commandScratch: fixture.guestCommandScratch,
        receiptScratch: fixture.guestReceiptScratch),
      let lane = MosaicMetalDeviceLane(
        device: device, endpoint: deviceEndpoint,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: fixture.laneCommandScratch,
        completionScratch: fixture.laneCompletionScratch,
        executionClock: { 0 }),
      let page = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: 4096),
      let service = MosaicMetalDeviceServiceLane(
        doorbell: page, lane: lane, interrupt: CountingInterrupt())
    else { return nil }
    return MetalServiceRig(channel: channel, service: service, fixture: fixture, target: target)
  }

  private func pumpServiceRendered(_ rig: inout MetalServiceRig) -> MetalSurfaceCommand? {
    let limit = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < limit {
      _ = rig.service.service { _ in nil }
      switch rig.channel.pollEvent() {
      case .rendered(let command):
        return command
      case .failed, .rejected:
        return nil
      case .empty, .released:
        Thread.sleep(forTimeInterval: 0.001)
      }
    }
    return nil
  }

  func testServiceDoorbellEdgeExecutesAndBoundInterruptPublishesInOrder() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeServiceRig(gpu, queue: queue) else {
      XCTFail("service rig rejected")
      return
    }
    defer { rig.deallocate() }

    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    XCTAssertEqual(rig.service.accessDoorbell(.store, offset: 0, bytes: 4), .edge)
    let first = rig.service.service { _ in nil }
    XCTAssertTrue(first.consumedEdge)
    XCTAssertEqual(first.command, .accepted)

    let rendered = try XCTUnwrap(pumpServiceRendered(&rig), "Metal render never completed")
    XCTAssertEqual(rendered, command)
    XCTAssertEqual(rig.service.withInterrupt { $0.raises }, 1)
    XCTAssertEqual(
      pixels(rig.target),
      Array(repeating: [0x20, 0x40, 0x80, 0xff] as [UInt8], count: 3072).flatMap { $0 })

    XCTAssertNotNil(rig.service.sample(by: 9, command: command))
    rig.service.holdForCopy()
    rig.service.endCopy()
    XCTAssertEqual(
      rig.service.publishRelease(by: 9, epoch: 7, serial: command.serial), .published)
    XCTAssertEqual(rig.service.withInterrupt { $0.raises }, 2)
    XCTAssertEqual(rig.channel.pollEvent(), .released(command))
    XCTAssertTrue(rig.channel.reusable)
    XCTAssertNil(rig.service.outstanding)
  }

  func testServiceConsumesRingPositionsWithoutADoorbellEdge() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeServiceRig(gpu, queue: queue) else {
      XCTFail("service rig rejected")
      return
    }
    defer { rig.deallocate() }

    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff00_00ff),
        canRead: { _ in false }))
    let first = rig.service.service { _ in nil }
    XCTAssertFalse(first.consumedEdge)
    XCTAssertEqual(first.command, .accepted)
    XCTAssertEqual(try XCTUnwrap(pumpServiceRendered(&rig)), command)
    XCTAssertEqual(rig.service.withInterrupt { $0.raises }, 1)
    XCTAssertEqual(
      rig.service.publishRelease(by: 9, epoch: 7, serial: command.serial), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .released(command))
  }

  func testInvalidServiceDoorbellStoreQuarantinesAndFailsRingedCommandExactly() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeServiceRig(gpu, queue: queue) else {
      XCTFail("service rig rejected")
      return
    }
    defer { rig.deallocate() }
    prepareSentinel(rig.target, 0xa5)
    let sentinel = pixels(rig.target)

    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    XCTAssertEqual(rig.service.accessDoorbell(.store, offset: 4, bytes: 4), .violation)
    XCTAssertFalse(rig.service.doorbellOpen)
    XCTAssertTrue(rig.service.isQuarantined)
    XCTAssertEqual(rig.service.accessDoorbell(.store, offset: 0, bytes: 4), .fault)
    XCTAssertEqual(rig.service.withInterrupt { $0.raises }, 1)
    XCTAssertEqual(rig.channel.pollEvent(), .failed(command))
    XCTAssertTrue(rig.channel.isRetired)

    Thread.sleep(forTimeInterval: 0.1)
    XCTAssertEqual(pixels(rig.target), sentinel)
    XCTAssertEqual(rig.service.service { _ in nil }.command, .empty)
    let report = try XCTUnwrap(
      rig.service.withLane { $0.takeFaultReport() },
      "doorbell protocol violation produced no fault report")
    XCTAssertEqual(report.kind, .transportCorruption)
    XCTAssertEqual(report.scope, .command)
    XCTAssertEqual(report.serial, command.serial)
  }

  func testServicePowerDownStopsDoorbellAndFailsRingedCommandExactly() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeServiceRig(gpu, queue: queue) else {
      XCTFail("service rig rejected")
      return
    }
    defer { rig.deallocate() }

    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff00_ffff),
        canRead: { _ in false }))
    XCTAssertEqual(rig.service.powerDown(recoveryPossible: true), .published)
    XCTAssertEqual(rig.service.powerDown(recoveryPossible: true), .empty)
    XCTAssertFalse(rig.service.doorbellOpen)
    XCTAssertTrue(rig.service.isQuarantined)
    XCTAssertEqual(rig.service.accessDoorbell(.store, offset: 0, bytes: 4), .fault)
    XCTAssertEqual(rig.service.withInterrupt { $0.raises }, 1)
    XCTAssertEqual(rig.channel.pollEvent(), .failed(command))
    XCTAssertEqual(rig.service.service { _ in nil }.command, .empty)

    let report = try XCTUnwrap(
      rig.service.withLane { $0.takeFaultReport() },
      "power loss produced no fault report")
    XCTAssertEqual(report.kind, .powerLoss)
    XCTAssertEqual(report.scope, .command)
    XCTAssertEqual(report.serial, command.serial)
    XCTAssertTrue(report.recoveryPossible)
    XCTAssertEqual(
      rig.service.withLane { $0.performanceCounters(performanceEntitled: true)?.powerTransitions },
      1)
  }

  func testServiceDoorbellAndLaneOfDifferentNegotiationsDoNotCompose() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard let fixture = LaneRingFixture.make(), let negotiation = laneTestNegotiation(),
      let deviceEndpoint = TvGpuDeviceEndpoint.initialize(
        commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: negotiation),
      let target = makeTarget(gpu),
      let device = MetalSurfaceDevice(grant: grant, queue: queue, target: target),
      let lane = MosaicMetalDeviceLane(
        device: device, endpoint: deviceEndpoint,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: fixture.laneCommandScratch,
        completionScratch: fixture.laneCompletionScratch,
        executionClock: { 0 }),
      let other = laneTestNegotiation(client: 6),
      let page = TvGpuDoorbellPage(negotiation: other, pageBytes: 4096)
    else {
      XCTFail("mismatched service fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    if let _ = MosaicMetalDeviceServiceLane(
      doorbell: page, lane: lane, interrupt: CountingInterrupt())
    {
      XCTFail("a doorbell from another negotiation composed with the Metal lane")
    }
  }

  func testServiceSurfaceRebindKeepsDoorbellAndExecutesOnFreshTarget() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeServiceRig(gpu, queue: queue) else {
      XCTFail("service rig rejected")
      return
    }
    defer { rig.deallocate() }

    let first = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff00_00ff),
        canRead: { _ in false }))
    XCTAssertEqual(rig.service.service { _ in nil }.command, .accepted)
    XCTAssertEqual(try XCTUnwrap(pumpServiceRendered(&rig)), first)
    XCTAssertEqual(
      rig.service.publishRelease(by: 9, epoch: 7, serial: first.serial), .published)
    XCTAssertEqual(rig.channel.pollEvent(), .released(first))

    let replacementTarget = try XCTUnwrap(makeTarget(gpu, width: 2, height: 2))
    let replacementGrant = try XCTUnwrap(MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 16))
    XCTAssertTrue(rig.channel.rebindSurface(grant: replacementGrant))
    XCTAssertTrue(rig.service.rebindSurface(grant: replacementGrant, target: replacementTarget))
    XCTAssertTrue(rig.service.doorbellOpen)

    let command = try XCTUnwrap(
      rig.channel.present(
        by: 5, epoch: 7, now: 2, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    XCTAssertEqual(command.serial, first.serial + 1)
    XCTAssertEqual(rig.service.accessDoorbell(.store, offset: 0, bytes: 4), .edge)
    XCTAssertEqual(rig.service.service { _ in nil }.command, .accepted)
    XCTAssertEqual(try XCTUnwrap(pumpServiceRendered(&rig)), command)
    XCTAssertEqual(pixels(replacementTarget, width: 2, height: 2), [
      0x20, 0x40, 0x80, 0xff,
      0x20, 0x40, 0x80, 0xff,
      0x20, 0x40, 0x80, 0xff,
      0x20, 0x40, 0x80, 0xff,
    ])
  }

  private func serviceNanoseconds(
    from start: ContinuousClock.Instant, to end: ContinuousClock.Instant
  ) -> UInt64 {
    let components = (end - start).components
    return UInt64(components.seconds) &* 1_000_000_000
      &+ UInt64(components.attoseconds / 1_000_000_000)
  }

  /// A hosted Metal service pass runs on doorbell and completion edges. With
  /// no new ring evidence it remains a fixed-state check, not a scan of the
  /// lane's transport or GPU history.
  func testServicePassCostDoesNotGrowAtScale() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var rig = makeServiceRig(gpu, queue: queue) else {
      XCTFail("service rig rejected")
      return
    }
    defer { rig.deallocate() }

    let iterations = 50_000
    let batch = 5_000
    var batchTimes: [UInt64] = []
    var emptyPasses = 0
    var start = ContinuousClock.now
    for iteration in 0..<iterations {
      let poll = rig.service.service { _ in nil }
      if !poll.consumedEdge, poll.command == .empty, poll.completion == .empty {
        emptyPasses &+= 1
      }
      if (iteration + 1) % batch == 0 {
        let end = ContinuousClock.now
        batchTimes.append(serviceNanoseconds(from: start, to: end))
        start = end
      }
    }
    XCTAssertEqual(emptyPasses, iterations)
    let half = batchTimes.count / 2
    guard let first = batchTimes[..<half].min(), let second = batchTimes[half...].min()
    else { return XCTFail("benchmark produced no comparable batches") }
    print("MosaicMetal service empty-pass batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "Metal service-pass minimum batch cost grew from \(first) to \(second) ns")
  }
}
#endif
