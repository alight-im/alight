import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class GpuPort: QueueTestRAM, VirtioGPUHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var pinCount = 0
  var resetCount = 0
  var master = false
  var pinnedPayload = false
  var scheduled: [Int] = []
  var allocations: [(UInt64, UInt64, UInt64)] = []
  var allocationResult: UInt64 = 17
  var sequentialImages = false
  var destroyed: [UInt64] = []
  var backingPins = 0
  var transfers = 0
  var flushes = 0
  var scanouts: [(UInt64, UInt64)] = []
  var cursorUpdates: [(UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)] = []
  var cursorMoves: [(UInt64, UInt64, UInt64)] = []
  var messages: [(UInt64, UInt32)] = []
  var line = false

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    pinCount += 1
    return true
  }
  func reset() -> Bool {
    resetCount += 1
    scheduled.removeAll()
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pinnedPayload = true
    defer { pinnedPayload = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinnedPayload)
    bytes[Int(address)] = value
  }
  func schedule(queue: Int) { scheduled.append(queue) }

  func allocateImage(format: UInt64, width: UInt64, height: UInt64) -> UInt64 {
    allocations.append((format, width, height))
    return sequentialImages ? allocationResult + UInt64(allocations.count - 1) : allocationResult
  }
  func destroyImage(_ image: UInt64) -> Bool {
    destroyed.append(image)
    return image == allocationResult
  }
  func pinImageBacking(_ spans: [Segment]) -> UInt64 {
    backingPins += 1
    return 18
  }
  func unpinImageBacking(_ token: UInt64) {}
  func transferToImage(_ image: UInt64, backing: UInt64, offset: UInt64, rect: PixelRect) -> Bool {
    transfers += 1
    return image == allocationResult && backing == 18
  }
  func flushImage(_ image: UInt64, rect: PixelRect) -> Bool {
    flushes += 1
    return image == allocationResult
  }
  func setScanout(_ surface: UInt64, image: UInt64, rect: PixelRect) -> Bool {
    scanouts.append((surface, image))
    return surface == 3 && image == allocationResult
  }
  func updateCursor(
    _ surface: UInt64, image: UInt64, x: UInt64, y: UInt64, hotX: UInt64, hotY: UInt64
  ) -> Bool {
    cursorUpdates.append((surface, image, x, y, hotX, hotY))
    return surface == 3 && image == allocationResult
  }
  func moveCursor(_ surface: UInt64, x: UInt64, y: UInt64) -> Bool {
    cursorMoves.append((surface, x, y))
    return surface == 3
  }
  func inject(message: UInt64, data: UInt32) -> Bool {
    messages.append((message, data))
    return true
  }
  func setINTx(asserted: Bool) { line = asserted }
}

private func copyCommand(_ host: GpuPort, _ command: [UInt8], at address: Int) {
  for (index, byte) in command.enumerated() { host.bytes[address + index] = byte }
}

private func createResourceCommand(width: UInt8 = 8, height: UInt8 = 8) -> [UInt8] {
  var command = gpuCommand(0x101, 40)
  command[24] = 2  // resource identifier
  command[28] = 1  // BGRA8-style format in the controller's accepted set
  command[32] = width
  command[36] = height
  return command
}

private func cursorCommand(_ operation: UInt64) -> [UInt8] {
  var command: [UInt8] = []
  little(&command, operation, 4)
  little(&command, 1, 4)  // fence flag
  little(&command, 91, 8)  // fence identifier
  little(&command, 0, 4)  // no context without VIRTIO_GPU_F_CONTEXT_INIT
  little(&command, 0, 4)  // ring index and reserved bytes
  little(&command, 0, 4)  // scanout zero
  little(&command, 11, 4)  // x
  little(&command, 13, 4)  // y
  little(&command, 0, 4)  // position padding
  little(&command, 2, 4)  // resource identifier
  little(&command, 3, 4)  // hot x
  little(&command, 5, 4)  // hot y
  little(&command, 0, 4)  // update padding
  return command
}

@Test func virtioGpuTransferExecutesOnlyOneDirectionOrderedControlMessage() {
  let host = GpuPort()
  var controller = DisplayController(
    limit: 4096, maxImages: 2, outputs: [Scanout(width: 8, height: 8, surface: 3)])
  let command = createResourceCommand()
  copyCommand(host, command, at: 512)
  let spans = [
    Segment(address: 512, length: UInt64(command.count), writable: false),
    Segment(address: 1024, length: 408, writable: true),
  ]
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(host.allocations.count == 1)
  #expect(host.allocations.first?.0 == 1 && host.allocations.first?.1 == 8)
  #expect(host.allocations.first?.2 == 8)
  #expect(vword(host.bytes, 1024, 4) == 0x1100)
  #expect(host.bytes[1028] == 1 && host.bytes[1032] == 91)
  #expect(controller.charged == 256)

  let reversed = [
    Segment(address: 1024, length: 24, writable: true),
    Segment(address: 512, length: UInt64(command.count), writable: false),
  ]
  let allocationsBefore = host.allocations.count
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: reversed, controller: &controller, ram: host.ram, host: host)
      == .invalid)
  #expect(
    VirtioGPU.transfer(
      queue: 2, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .invalid)
  #expect(
    VirtioGPU.transfer(
      queue: 0,
      segments: [Segment(address: 512, length: UInt64(command.count), writable: false)],
      controller: &controller, ram: host.ram, host: host) == .invalid)
  #expect(host.allocations.count == allocationsBefore)
}

@Test func virtioGpuCursorQueueUpdatesAndMovesOnlySixtyFourPixelResources() {
  let host = GpuPort()
  var controller = DisplayController(
    limit: 65536, maxImages: 2, outputs: [Scanout(width: 64, height: 64, surface: 3)])
  var create = createResourceCommand(width: 64, height: 64)
  copyCommand(host, create, at: 512)
  let createSpans = [
    Segment(address: 512, length: UInt64(create.count), writable: false),
    Segment(address: 1024, length: 24, writable: true),
  ]
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: createSpans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1100)

  let update = cursorCommand(0x300)
  copyCommand(host, update, at: 512)
  let spans = [
    Segment(address: 512, length: UInt64(update.count), writable: false),
    Segment(address: 1024, length: 24, writable: true),
  ]
  #expect(
    VirtioGPU.transfer(
      queue: 1, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1100)
  #expect(host.cursorUpdates.count == 1)
  #expect(host.cursorUpdates.first?.0 == 3 && host.cursorUpdates.first?.1 == 17)
  #expect(host.cursorUpdates.first?.2 == 11 && host.cursorUpdates.first?.3 == 13)
  #expect(host.cursorUpdates.first?.4 == 3 && host.cursorUpdates.first?.5 == 5)

  var move = cursorCommand(0x301)
  for byte in 40..<56 { move[byte] = 0xff }  // ignored update-only fields
  copyCommand(host, move, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 1, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1100)
  #expect(host.cursorMoves.count == 1)
  #expect(host.cursorMoves.first?.0 == 3 && host.cursorMoves.first?.1 == 11)
  #expect(host.cursorMoves.first?.2 == 13)

  create[24] = 3
  create[32] = 8  // a non-cursor-sized resource cannot become the pointer shape
  create[36] = 8
  copyCommand(host, create, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: createSpans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1100)
  var badResource = cursorCommand(0x300)
  badResource[40] = 3
  copyCommand(host, badResource, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 1, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1203)
}

@Test func virtioGpuPciCompletesControlCommandAndPublishesThenInterrupts() throws {
  let host = GpuPort()
  let device = try #require(
    VirtioGPU(
      queueSize: 4, vectors: 3, memoryLimit: 4096, maxImages: 2,
      outputs: [Scanout(width: 8, height: 8, surface: 3)], host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pinCount == 1)

  let command = createResourceCommand()
  copyCommand(host, command, at: 512)
  host.put(0, 512, 8)
  host.put(8, UInt64(command.count), 4)
  host.put(12, 1, 2)
  host.put(14, 1, 2)
  host.put(16, 1024, 8)
  host.put(24, 408, 4)
  host.put(28, 2, 2)
  host.put(30, 0, 2)
  host.put(66, 1, 2)

  #expect(put(4096, 2, 0))
  #expect(host.allocations.count == 1)
  #expect(host.allocations.first?.0 == 1 && host.allocations.first?.1 == 8)
  #expect(host.allocations.first?.2 == 8)
  #expect(vword(host.bytes, 1024, 4) == 0x1100)
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 132, 4) == 0)
  #expect(vword(host.bytes, 136, 4) == 24)
  #expect(host.line)
  #expect(bridge.read(address: base + 64, width: 1) == 1 && !host.line)
}

@Test func virtioGpuConfigurationPublishesScanoutsAndAtomicEventsClear() throws {
  let host = GpuPort()
  let device = try #require(
    VirtioGPU(
      queueSize: 4, vectors: 3, memoryLimit: 4096, maxImages: 2,
      outputs: [Scanout(width: 8, height: 8, surface: 3)], host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 2))

  #expect(bridge.read(address: base + 256, width: 4) == 0)
  #expect(bridge.read(address: base + 264, width: 4) == 1)
  #expect(bridge.read(address: base + 268, width: 4) == 0)
  #expect(device.displayInfoChanged())
  #expect(bridge.read(address: base + 256, width: 4) == 1)
  #expect(!bridge.write(address: base + 260, width: 1, value: 1))
  #expect(bridge.read(address: base + 256, width: 4) == 1)
  #expect(bridge.write(address: base + 260, width: 4, value: 1))
  #expect(bridge.read(address: base + 256, width: 4) == 0)
}

private func gpuTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func gpuScaleBatchesAreConstant(_ times: [UInt64], floor: UInt64) -> Bool {
  // Timing noise can only add time. Compare post-warm-up batch minima so a
  // shared-host scheduling burst does not masquerade as algorithmic growth.
  let samples = times.dropFirst()
  guard samples.count >= 4 else { return false }
  let half = samples.count / 2
  guard let early = samples.prefix(half).min(), let late = samples.suffix(half).min()
  else { return false }
  return late <= max(early * 2, floor)
}

/// §1.3/workspace scale rule: resource creation and later lookup are indexed
/// by guest resource identifier, so their cost does not grow with the number
/// of live images in the VM. Noise-resistant batch minima must not grow.
@Test func virtioGpuResourceLookupCostDoesNotGrowWithImageCount() {
  let host = GpuPort()
  host.sequentialImages = true
  var controller = DisplayController(
    limit: 65536, maxImages: 8192, outputs: [Scanout(width: 64, height: 64, surface: 3)])
  var command = createResourceCommand(width: 1, height: 1)
  let spans = [
    Segment(address: 512, length: UInt64(command.count), writable: false),
    Segment(address: 1024, length: 24, writable: true),
  ]
  var times: [UInt64] = []
  var checksum: UInt64 = 0
  var start = gpuTimerNanoseconds()
  for iteration in 0..<6_000 {
    let id = UInt64(iteration + 1)
    for byte in 0..<4 { command[24 + byte] = UInt8(truncatingIfNeeded: id >> (byte * 8)) }
    copyCommand(host, command, at: 512)
    if VirtioGPU.transfer(
      queue: 0, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24)
    {
      checksum &+= 1
    }
    if (iteration + 1) % 500 == 0 {
      let end = gpuTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum == 6_000)
  #expect(controller.images.count == 6_000)
  print("virtio-gpu resource batch times (ns per 500): \(times)")
  #expect(gpuScaleBatchesAreConstant(times, floor: 1_000_000))
}
