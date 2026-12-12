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

private func scanoutCommand(resource: UInt8) -> [UInt8] {
  var command = gpuCommand(0x103, 48)
  command[32] = 8  // width
  command[36] = 8  // height
  command[40] = 0  // scanout slot
  command[44] = resource
  return command
}

private func destroyCommand(resource: UInt8) -> [UInt8] {
  var command = gpuCommand(0x102, 32)
  command[24] = resource
  return command
}

/// Run one control or cursor command through a ring of the device on its
/// bridge. Queue zero's rings sit at 1024/1088/1152, queue one's at
/// 1280/1344/1408; commands go in at 512 and answers out at 1024+512.
@discardableResult
private func runGpuCommand(
  _ host: GpuPort, _ put: (UInt64, Int, UInt64) -> Bool, queue: Int, ringIndex: Int,
  command: [UInt8]
) -> Bool {
  let desc: UInt64 = queue == 0 ? 1024 : 1280
  let avail = desc + 64
  copyCommand(host, command, at: 512)
  host.put(desc, 512, 8)
  host.put(desc + 8, UInt64(command.count), 4)
  host.put(desc + 12, 1, 2)
  host.put(desc + 14, 1, 2)
  host.put(desc + 16, 1664, 8)
  host.put(desc + 24, 408, 4)
  host.put(desc + 28, 2, 2)
  host.put(desc + 30, 0, 2)
  host.put(avail + 4 + UInt64(ringIndex) * 2, 0, 2)
  host.put(avail + 2, UInt64(ringIndex + 1), 2)
  return put(4096 + UInt64(queue) * 4, 2, UInt64(queue))
}

@Test func virtioGpuStoppedStateRestoresOnlyAHostResourceFreeDevice() throws {
  let base: UInt64 = 0xc000_0000
  func makeDevice(_ host: GpuPort) throws -> VirtioGPU {
    try #require(
      VirtioGPU(
        queueSize: 4, vectors: 3, memoryLimit: 65536, maxImages: 4,
        outputs: [Scanout(width: 64, height: 64, surface: 3)], host: host))
  }
  func enable(_ device: VirtioGPU) throws -> VirtioPCIBridge {
    let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
    try #require(bridge.install(device.function, slot: 0))
    func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
      bridge.write(address: base + at, width: width, value: value)
    }
    try #require(bridge.configWrite(offset: 16, width: 4, value: base))
    try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
    try #require(put(20, 1, 1) && put(20, 1, 3))
    try #require(put(8, 4, 0) && put(12, 4, 0))
    try #require(put(8, 4, 1) && put(12, 4, 1))
    try #require(put(20, 1, 11))
    try #require(put(22, 2, 0) && put(32, 8, 1024) && put(40, 8, 1088) && put(48, 8, 1152))
    try #require(put(28, 2, 1))
    try #require(put(22, 2, 1) && put(32, 8, 1280) && put(40, 8, 1344) && put(48, 8, 1408))
    try #require(put(28, 2, 1) && put(20, 1, 15))
    return bridge
  }
  func putter(_ bridge: VirtioPCIBridge) -> (UInt64, Int, UInt64) -> Bool {
    { at, width, value in bridge.write(address: base + at, width: width, value: value) }
  }

  // A device whose display service can hold nothing snapshots whole: the
  // record carries the queues and the pending display-information event,
  // and a fresh device restores it exactly, events included.
  let host = GpuPort()
  let device = try makeDevice(host)
  _ = try enable(device)
  _ = device.displayInfoChanged()
  let state = try #require(device.function.stoppedState())

  let restoredHost = GpuPort()
  let restored = try makeDevice(restoredHost)
  #expect(restored.function.restoreStoppedState(state))
  #expect(restored.function.stoppedState() == state)

  let restoredBridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(restoredBridge.install(restored.function, slot: 0))
  try #require(restoredBridge.configWrite(offset: 16, width: 4, value: base))
  try #require(restoredBridge.configWrite(offset: 4, width: 2, value: 2))
  #expect(restoredBridge.read(address: base + 256, width: 4) == 1)

  // A resource the host still holds is display state outside the record.
  let busyHost = GpuPort()
  let busy = try makeDevice(busyHost)
  let busyBridge = try enable(busy)
  #expect(
    runGpuCommand(
      busyHost, putter(busyBridge), queue: 0, ringIndex: 0,
      command: createResourceCommand(width: 64, height: 64)))
  #expect(busy.function.stoppedState() == nil)

  // Creating and destroying every image returns the device to the boundary,
  // but a scanout committed to the service in between does not.
  let scanoutHost = GpuPort()
  let scanoutDevice = try makeDevice(scanoutHost)
  let scanoutBridge = try enable(scanoutDevice)
  #expect(
    runGpuCommand(
      scanoutHost, putter(scanoutBridge), queue: 0, ringIndex: 0,
      command: createResourceCommand(width: 64, height: 64)))
  #expect(
    runGpuCommand(scanoutHost, putter(scanoutBridge), queue: 0, ringIndex: 1, command: scanoutCommand(resource: 2)))
  #expect(
    runGpuCommand(scanoutHost, putter(scanoutBridge), queue: 0, ringIndex: 2, command: destroyCommand(resource: 2)))
  #expect(scanoutHost.destroyed.count == 1)
  #expect(scanoutDevice.function.stoppedState() == nil)

  // Without any of that, a device that only ever created and destroyed
  // images is exactly as it began and snapshots again.
  let cycleHost = GpuPort()
  let cycleDevice = try makeDevice(cycleHost)
  let cycleBridge = try enable(cycleDevice)
  #expect(
    runGpuCommand(
      cycleHost, putter(cycleBridge), queue: 0, ringIndex: 0,
      command: createResourceCommand(width: 64, height: 64)))
  #expect(
    runGpuCommand(cycleHost, putter(cycleBridge), queue: 0, ringIndex: 1, command: destroyCommand(resource: 2)))
  #expect(cycleDevice.function.stoppedState() != nil)
}

@Test func virtioGpuCursorCommandsCommitServiceStateOnlyWhenAccepted() {
  let host = GpuPort()
  var controller = DisplayController(
    limit: 65536, maxImages: 2, outputs: [Scanout(width: 64, height: 64, surface: 3)])
  let spans = [
    Segment(address: 512, length: 56, writable: false),
    Segment(address: 1024, length: 24, writable: true),
  ]

  // A move the scanout does not exist for is refused and commits nothing.
  var rejected = cursorCommand(0x301)
  rejected[24] = 9
  copyCommand(host, rejected, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 1, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1202)
  #expect(!controller.hostDisplayStateCommitted)

  // An accepted move is position state of the display service.
  let move = cursorCommand(0x301)
  copyCommand(host, move, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 1, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1100)
  #expect(controller.hostDisplayStateCommitted)
}

@Test func virtioGpuEdidFeatureIsOfferedOnlyByEdidDevices() throws {
  let host = GpuPort()
  let output = Scanout(width: 8, height: 8, surface: 3, edid: [0, 0xff, 0xff, 0xff])
  let plain = try #require(
    VirtioGPU(
      queueSize: 4, vectors: 3, memoryLimit: 4096, maxImages: 2, outputs: [output], host: host))
  let offering = try #require(
    VirtioGPU(
      queueSize: 4, vectors: 3, memoryLimit: 4096, maxImages: 2, outputs: [output], edid: true,
      host: host))
  #expect(
    plain.function.common.read(offset: 4, width: 4)
      == (VirtioPCITransportFeature.indirectDescriptors | VirtioPCITransportFeature.eventIndex))
  #expect(
    offering.function.common.read(offset: 4, width: 4)
      == (VirtioPCITransportFeature.indirectDescriptors | VirtioPCITransportFeature.eventIndex | 2))

  // An EDID field beyond virtio's fixed 1024 bytes cannot be represented on
  // the wire, so the construction is invalid rather than truncated.
  let oversized = Scanout(
    width: 8, height: 8, surface: 3, edid: [UInt8](repeating: 0, count: 1025))
  #expect(
    VirtioGPU(
      queueSize: 4, vectors: 3, memoryLimit: 4096, maxImages: 2, outputs: [oversized], edid: true,
      host: host) == nil)
}

@Test func virtioGpuGetEdidPublishesTheScanoutBlobInTheFixedWidthStructure() {
  let host = GpuPort()
  var blob = [UInt8](repeating: 0, count: 128)
  blob[0] = 0
  blob[1] = 0xff
  blob[18] = 1
  blob[19] = 4
  var controller = DisplayController(
    limit: 4096, maxImages: 2,
    outputs: [
      Scanout(width: 8, height: 8, surface: 3, edid: blob),
      Scanout(width: 8, height: 8, surface: 4),
    ])
  let command = gpuCommand(0x010a, 32)
  copyCommand(host, command, at: 512)
  let spans = [
    Segment(address: 512, length: UInt64(command.count), writable: false),
    Segment(address: 1024, length: 1056, writable: true),
  ]
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: spans, controller: &controller, ram: host.ram,
      edidNegotiated: true, host: host) == .complete(1056))
  #expect(vword(host.bytes, 1024, 4) == 0x1104)
  #expect(host.bytes[1028] == 1 && host.bytes[1032] == 91)
  #expect(vword(host.bytes, 1048, 4) == 128)
  #expect(host.bytes[1057] == 0xff)
  #expect(host.bytes[1056 + 18] == 1 && host.bytes[1056 + 19] == 4)
  #expect(host.bytes[1056 + 1024 - 1] == 0)

  // A scanout whose display carries no EDID data answers an empty blob
  // rather than an error.
  var empty = command
  empty[24] = 1
  copyCommand(host, empty, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: spans, controller: &controller, ram: host.ram,
      edidNegotiated: true, host: host) == .complete(1056))
  #expect(vword(host.bytes, 1024, 4) == 0x1104)
  #expect(vword(host.bytes, 1048, 4) == 0)
  #expect(host.bytes[1056...].allSatisfy { $0 == 0 })
}

@Test func virtioGpuGetEdidRefusesInvalidInputAndUnnegotiatedUse() {
  let host = GpuPort()
  var controller = DisplayController(
    limit: 4096, maxImages: 2,
    outputs: [Scanout(width: 8, height: 8, surface: 3, edid: [0xff])])
  let command = gpuCommand(0x010a, 32)
  let spans = [
    Segment(address: 512, length: UInt64(command.count), writable: false),
    Segment(address: 1024, length: 1056, writable: true),
  ]

  // Without VIRTIO_GPU_F_EDID negotiated the command is unrecognized.
  copyCommand(host, command, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: spans, controller: &controller, ram: host.ram, host: host)
      == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1200)

  // A scanout beyond the configuration is the invalid-scanout error.
  var badScanout = command
  badScanout[24] = 1
  copyCommand(host, badScanout, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: spans, controller: &controller, ram: host.ram,
      edidNegotiated: true, host: host) == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1202)

  // Reserved bytes and a writable side too short for the fixed-width
  // structure are malformed requests.
  var reserved = command
  reserved[28] = 1
  copyCommand(host, reserved, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: spans, controller: &controller, ram: host.ram,
      edidNegotiated: true, host: host) == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1205)

  let shortSpans = [
    Segment(address: 512, length: UInt64(command.count), writable: false),
    Segment(address: 1024, length: 1055, writable: true),
  ]
  copyCommand(host, command, at: 512)
  #expect(
    VirtioGPU.transfer(
      queue: 0, segments: shortSpans, controller: &controller, ram: host.ram,
      edidNegotiated: true, host: host) == .complete(24))
  #expect(vword(host.bytes, 1024, 4) == 0x1205)
}
