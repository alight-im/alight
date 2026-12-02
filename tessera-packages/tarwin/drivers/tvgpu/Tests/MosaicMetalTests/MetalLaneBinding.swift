#if canImport(Metal)
import Darwin
import Metal
import MosaicMetal
import XCTest
@testable import TvGpuGuest

private struct MetalBindingInterrupt: TvGpuCompletionInterruptHook {
  var raises = 0
  mutating func raise() { raises += 1 }
}

private final class MetalBindingRegion {
  let guestBase: UInt64
  let bytes: Int
  let pointer: UnsafeMutableRawPointer

  init?(guestBase: UInt64, bytes: Int, zeroed: Bool = true) {
    self.guestBase = guestBase
    self.bytes = bytes
    pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: Int(getpagesize()))
    if zeroed {
      pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    }
  }

  deinit { pointer.deallocate() }

  func span(base: UInt64, count: UInt64) -> UnsafeMutableRawBufferPointer? {
    guard base == guestBase, count == UInt64(bytes) else { return nil }
    return UnsafeMutableRawBufferPointer(start: pointer, count: bytes)
  }

  func fill(_ value: UInt8) {
    pointer.assumingMemoryBound(to: UInt8.self).update(repeating: value, count: bytes)
  }

  func write(_ bytes: [UInt8]) {
    precondition(bytes.count <= self.bytes)
    bytes.withUnsafeBytes { pointer.copyMemory(from: $0.baseAddress!, byteCount: bytes.count) }
  }

  func read(_ count: Int, at offset: Int = 0) -> [UInt8] {
    Array(UnsafeBufferPointer(
      start: pointer.advanced(by: offset).assumingMemoryBound(to: UInt8.self), count: count))
  }
}

private final class MetalBindingRam {
  let command: MetalBindingRegion
  let receipt: MetalBindingRegion
  let target: MetalBindingRegion
  let source: MetalBindingRegion
  let replacement: MetalBindingRegion

  init?(
    commandBytes: Int, receiptBytes: Int, backingBytes: Int, replacementBytes: Int
  ) {
    guard let command = MetalBindingRegion(guestBase: 0x1_0000_1000, bytes: commandBytes),
      let receipt = MetalBindingRegion(guestBase: 0x1_0000_8000, bytes: receiptBytes),
      let target = MetalBindingRegion(guestBase: 0x1_0001_0000, bytes: backingBytes),
      let source = MetalBindingRegion(guestBase: 0x1_0002_0000, bytes: backingBytes),
      let replacement = MetalBindingRegion(guestBase: 0x1_0003_0000, bytes: replacementBytes)
    else { return nil }
    self.command = command
    self.receipt = receipt
    self.target = target
    self.source = source
    self.replacement = replacement
  }

  func span(base: UInt64, count: UInt64) -> UnsafeMutableRawBufferPointer? {
    for region in [command, receipt, target, source, replacement] {
      if let span = region.span(base: base, count: count) { return span }
    }
    return nil
  }
}

private final class MetalBindingScratch {
  private let guestCommand = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  private let guestReceipt = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  private let laneCommand = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
  private let laneCompletion = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)

  deinit {
    guestCommand.deallocate()
    guestReceipt.deallocate()
    laneCommand.deallocate()
    laneCompletion.deallocate()
  }

  var guestCommandBuffer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: guestCommand, count: 64)
  }
  var guestReceiptBuffer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: guestReceipt, count: 64)
  }
  var laneCommandBuffer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: laneCommand, count: 64)
  }
  var laneCompletionBuffer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: laneCompletion, count: 64)
  }
}

private func metalBindingNegotiation() -> TvGpuQueueNegotiation? {
  guard let capabilities = TvGpuParavirtualCapabilities(
    device: 31, slotEpoch: 7, features: TvGpuParavirtualFeature.validMask,
    maximumCommandCapacity: 65_536, maximumReceiptCapacity: 65_536)
  else { return nil }
  return TvGpuQueueNegotiation.negotiate(
    capabilities: capabilities, client: 5, context: 44, profileVersion: 1,
    requestedFeatures: 0, commandCapacity: 64, receiptCapacity: 64)
}

final class MosaicMetalDeviceLaneBindingTests: XCTestCase {
  private let width = 80
  private let height = 48
  private var pixelBytes: Int { width * height * 4 }

  private struct Opened: ~Copyable {
    let ram: MetalBindingRam
    let scratch: MetalBindingScratch
    let negotiation: TvGpuQueueNegotiation
    let surface: TvGpuInterfaceImage
    let source: TvGpuInterfaceImage
    let replacement: TvGpuInterfaceImage
    let grant: MosaicGrant
    var channel: TvGpuPresentationChannel
    var service: MosaicMetalDeviceServiceLane<MetalBindingInterrupt>
  }

  private func backingBytes() -> Int {
    let page = Int(getpagesize())
    return ((pixelBytes + page - 1) / page) * page
  }

  private func open(
    gpu: any MTLDevice, queue: any MTLCommandQueue
  ) -> Opened? {
    guard let negotiation = metalBindingNegotiation(),
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: negotiation.receiptCapacity),
      let ram = MetalBindingRam(
        commandBytes: commandBytes, receiptBytes: receiptBytes,
        backingBytes: backingBytes(), replacementBytes: backingBytes())
    else { return nil }
    let scratch = MetalBindingScratch()
    let surface = TvGpuInterfaceImage(
      id: 19, base: ram.target.guestBase, bytes: UInt64(ram.target.bytes),
      width: UInt32(width), height: UInt32(height))
    let source = TvGpuInterfaceImage(
      id: 73, base: ram.source.guestBase, bytes: UInt64(ram.source.bytes),
      width: UInt32(width), height: UInt32(height))
    let replacement = TvGpuInterfaceImage(
      id: 23, base: ram.replacement.guestBase, bytes: UInt64(ram.replacement.bytes),
      width: UInt32(width), height: UInt32(height))
    guard let commandMemory = ram.span(
      base: ram.command.guestBase, count: UInt64(commandBytes)),
      let receiptMemory = ram.span(base: ram.receipt.guestBase, count: UInt64(receiptBytes)),
      let guest = TvGpuGuestEndpoint.initialize(
        commandMemory: commandMemory, receiptMemory: receiptMemory,
        negotiation: negotiation),
      let service = MosaicMetalDeviceLaneBinding.openServiceLane(
        device: gpu, queue: queue, negotiation: negotiation,
        commandRingBase: ram.command.guestBase, receiptRingBase: ram.receipt.guestBase,
        surface: surface, compositor: 9,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 1)!,
        pageBytes: UInt64(getpagesize()),
        commandScratch: scratch.laneCommandBuffer,
        completionScratch: scratch.laneCompletionBuffer,
        executionClock: { 0 },
        interrupt: MetalBindingInterrupt(),
        memory: { base, count in ram.span(base: base, count: count) }),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: surface.id,
        width: surface.width, height: surface.height, chargedBytes: surface.bytes),
      let channel = TvGpuPresentationChannel(
        grant: grant, endpoint: guest,
        commandScratch: scratch.guestCommandBuffer,
        receiptScratch: scratch.guestReceiptBuffer)
    else { return nil }
    return Opened(
      ram: ram, scratch: scratch, negotiation: negotiation, surface: surface,
      source: source, replacement: replacement, grant: grant,
      channel: channel, service: service)
  }

  private func pumpRendered(_ opened: inout Opened) -> MetalSurfaceCommand? {
    pumpRendered(&opened) { _ in nil }
  }

  private func pumpRendered(
    _ opened: inout Opened,
    resolveRead: @escaping (UInt64) -> MosaicMetalSourceGrant?
  ) -> MetalSurfaceCommand? {
    let limit = ContinuousClock.now + .seconds(5)
    while ContinuousClock.now < limit {
      _ = opened.service.service(resolveRead: resolveRead)
      switch opened.channel.pollEvent() {
      case .rendered(let command): return command
      case .failed, .rejected: return nil
      case .empty, .released: Thread.sleep(forTimeInterval: 0.001)
      }
    }
    return nil
  }

  private func release(
    _ opened: inout Opened, command: MetalSurfaceCommand
  ) {
    XCTAssertEqual(
      opened.service.publishRelease(by: 9, epoch: 7, serial: command.serial), .published)
    XCTAssertEqual(opened.channel.pollEvent(), .released(command))
    XCTAssertTrue(opened.channel.reusable)
  }

  func testBindingPublishesMetalFramesIntoRegisteredMachineMemory() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var opened = open(gpu: gpu, queue: queue) else {
      XCTFail("Metal lane binding rejected exact registered memory")
      return
    }
    opened.ram.target.fill(0xa5)
    opened.ram.source.fill(0x5a)

    let clear = try XCTUnwrap(
      opened.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    XCTAssertEqual(opened.service.accessDoorbell(.store, offset: 0, bytes: 4), .edge)
    let first = opened.service.service { _ in nil }
    XCTAssertTrue(first.consumedEdge)
    XCTAssertEqual(first.command, .accepted)
    XCTAssertEqual(try XCTUnwrap(pumpRendered(&opened)), clear)
    let expectedClear = (0..<(width * height)).flatMap { _ in
      [0x20, 0x40, 0x80, 0xff] as [UInt8]
    }
    XCTAssertEqual(opened.ram.target.read(pixelBytes), expectedClear)
    XCTAssertEqual(
      opened.ram.target.read(opened.ram.target.bytes - pixelBytes, at: pixelBytes),
      [UInt8](repeating: 0xa5, count: opened.ram.target.bytes - pixelBytes))
    release(&opened, command: clear)

    let original = (0..<pixelBytes).map { UInt8(truncatingIfNeeded: $0 &* 37) }
    opened.ram.source.write(original)
    let negotiation = opened.negotiation
    let source = opened.source
    let target = opened.surface
    let ram = opened.ram
    XCTAssertNil(
      MosaicMetalDeviceLaneBinding.sourceGrant(
        device: gpu, negotiation: negotiation, source: source, destination: source,
        memory: { base, count in ram.span(base: base, count: count) }))
    let blit = try XCTUnwrap(
      opened.channel.present(
        by: 5, epoch: 7, now: 2, deadline: .max - 1, operation: .blit(source.id),
        canRead: { $0 == source.id }))
    XCTAssertEqual(
      opened.service.service { image in
        guard image == source.id else { return nil }
        return MosaicMetalDeviceLaneBinding.sourceGrant(
          device: gpu, negotiation: negotiation, source: source, destination: target,
          memory: { base, count in ram.span(base: base, count: count) })
      }.command,
      .accepted)
    XCTAssertEqual(
      try XCTUnwrap(
        pumpRendered(&opened) { image in
          guard image == source.id else { return nil }
          return MosaicMetalDeviceLaneBinding.sourceGrant(
            device: gpu, negotiation: negotiation, source: source, destination: target,
            memory: { base, count in ram.span(base: base, count: count) })
        }),
      blit)
    XCTAssertEqual(opened.ram.target.read(pixelBytes), original)
    release(&opened, command: blit)
  }

  func testBindingRebindsSurfaceIntoFreshRegisteredMemoryAfterDrain() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard var opened = open(gpu: gpu, queue: queue) else {
      XCTFail("Metal lane binding rejected exact registered memory")
      return
    }
    opened.ram.target.fill(0)
    opened.ram.replacement.fill(0xa5)

    let first = try XCTUnwrap(
      opened.channel.present(
        by: 5, epoch: 7, now: 1, deadline: .max - 1, operation: .clear(0xff00_00ff),
        canRead: { _ in false }))
    XCTAssertEqual(opened.service.service { _ in nil }.command, .accepted)
    XCTAssertEqual(try XCTUnwrap(pumpRendered(&opened)), first)
    release(&opened, command: first)

    let replacementGrant = try XCTUnwrap(MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: opened.replacement.id,
      width: opened.replacement.width, height: opened.replacement.height,
      chargedBytes: opened.replacement.bytes))
    XCTAssertTrue(opened.channel.rebindSurface(grant: replacementGrant))
    let laneCommandScratch = opened.scratch.laneCommandBuffer
    let laneCompletionScratch = opened.scratch.laneCompletionBuffer
    let ram = opened.ram
    XCTAssertTrue(
      MosaicMetalDeviceLaneBinding.rebindServiceLane(
        &opened.service, device: gpu, surface: opened.replacement, compositor: 9,
        commandScratch: laneCommandScratch,
        completionScratch: laneCompletionScratch,
        memory: { base, count in ram.span(base: base, count: count) }))
    XCTAssertTrue(opened.service.doorbellOpen)

    let second = try XCTUnwrap(
      opened.channel.present(
        by: 5, epoch: 7, now: 2, deadline: .max - 1, operation: .clear(0xff80_4020),
        canRead: { _ in false }))
    XCTAssertEqual(second.serial, first.serial + 1)
    XCTAssertEqual(opened.service.service { _ in nil }.command, .accepted)
    XCTAssertEqual(try XCTUnwrap(pumpRendered(&opened)), second)
    let expected = (0..<(width * height)).flatMap { _ in
      [0x20, 0x40, 0x80, 0xff] as [UInt8]
    }
    XCTAssertEqual(opened.ram.replacement.read(pixelBytes), expected)
    XCTAssertEqual(
      opened.ram.target.read(4), [0xff, 0x00, 0x00, 0xff],
      "the drained registration's memory was not written by the rebound lane")
    release(&opened, command: second)
  }

  func testBindingRefusesNonfreshRingWithoutExecutingIt() throws {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    guard let negotiation = metalBindingNegotiation(),
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: negotiation.receiptCapacity),
      let ram = MetalBindingRam(
        commandBytes: commandBytes, receiptBytes: receiptBytes,
        backingBytes: backingBytes(), replacementBytes: backingBytes())
    else {
      XCTFail("fixture rejected")
      return
    }
    ram.command.pointer.assumingMemoryBound(to: UInt64.self).pointee = 1
    let scratch = MetalBindingScratch()
    let surface = TvGpuInterfaceImage(
      id: 19, base: ram.target.guestBase, bytes: UInt64(ram.target.bytes),
      width: UInt32(width), height: UInt32(height))
    if case .some = MosaicMetalDeviceLaneBinding.openServiceLane(
      device: gpu, queue: queue, negotiation: negotiation,
      commandRingBase: ram.command.guestBase, receiptRingBase: ram.receipt.guestBase,
      surface: surface, compositor: 9,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 1)!,
      pageBytes: UInt64(getpagesize()),
      commandScratch: scratch.laneCommandBuffer,
      completionScratch: scratch.laneCompletionBuffer,
      executionClock: { 0 },
      interrupt: MetalBindingInterrupt(),
      memory: { base, count in ram.span(base: base, count: count) })
    {
      XCTFail("a lane with nonfresh ring positions opened as a fresh surface binding")
    }
    XCTAssertEqual(ram.command.pointer.assumingMemoryBound(to: UInt64.self).pointee, 1)
  }
}
#endif
