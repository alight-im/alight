import XCTest
@testable import TVMMDevices

private final class ControlledMemoryBackend: VirtioMemoryDeviceBackend, @unchecked Sendable {
  var plugAllowed = true
  var unplugAllowed = true
  var unplugAllAllowed = true
  var plugCalls: [(address: UInt64, count: UInt64)] = []
  var unplugCalls: [(address: UInt64, count: UInt64)] = []
  var unplugAllCalls: [[(address: UInt64, count: UInt64)]] = []

  func plugMemoryBlocks(at address: UInt64, count: UInt64) -> Bool {
    guard plugAllowed else { return false }
    plugCalls.append((address, count))
    return true
  }

  func unplugMemoryBlocks(at address: UInt64, count: UInt64) -> Bool {
    guard unplugAllowed else { return false }
    unplugCalls.append((address, count))
    return true
  }

  func unplugAllMemoryBlocks(runs: [(address: UInt64, count: UInt64)]) -> Bool {
    guard unplugAllAllowed else { return false }
    unplugAllCalls.append(runs)
    return true
  }
}

private func request(_ type: UInt16, address: UInt64 = 0, blocks: UInt16 = 0) -> [UInt8] {
  var bytes = bytesLE16(type)
  bytes += [UInt8](repeating: 0, count: 6)
  bytes += bytesLE64(address)
  bytes += bytesLE16(blocks)
  bytes += [UInt8](repeating: 0, count: 6)
  XCTAssertEqual(bytes.count, 24)
  return bytes
}

private func responseType(_ response: [UInt8]) -> UInt16 {
  XCTAssertEqual(response.count, 10)
  return le16(response[0...])
}

private func responseState(_ response: [UInt8]) -> UInt16 {
  XCTAssertEqual(response.count, 10)
  return le16(response[8...])
}

final class MemoryDeviceTests: XCTestCase {
  // A 16-block device of 2 MiB blocks at 1 GiB, like a small host hotplug
  // region composition.
  private func device(
    blocks: UInt64 = 16, requesting: Bool = true,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor
      | VirtioFeature.ringEventIndex
  ) -> VirtioMemoryDevice {
    guard let geometry = VirtioMemoryDeviceGeometry(
      blockSize: 2 << 20, address: 1 << 30, regionSize: blocks * (2 << 20))
    else { fatalError("test geometry is architectural") }
    var device = VirtioMemoryDevice(geometry: geometry, commonFeatures: commonFeatures)
    if requesting {
      XCTAssertEqual(device.requestSize(blocks * (2 << 20)), true)
    }
    return device
  }

  private var base: UInt64 { 1 << 30 }
  private var block: UInt64 { 2 << 20 }

  private let descriptorTable: UInt64 = 0x1000
  private let driverArea: UInt64 = 0x2000
  private let deviceArea: UInt64 = 0x3000

  private func splitLayout() -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: descriptorTable,
      driverArea: driverArea, deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func packedLayout() -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: 4, descriptorRing: descriptorTable,
      driverArea: driverArea, deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func initialize(_ device: inout VirtioMemoryDevice, features: UInt64) throws {
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(features)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
  }

  private func initializedDevice(features: UInt64? = nil) throws -> VirtioMemoryDevice {
    let selection = features
      ?? (VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringEventIndex)
    var result = device(
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | (selection & VirtioFeature.ringPacked) | (selection & VirtioFeature.ringReset))
    try initialize(&result, features: selection)
    return result
  }

  private func splitDescriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: descriptorTable + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  private func packedDescriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    id: UInt16, flags: UInt16
  ) throws {
    try memory.writeBytes(
      at: descriptorTable + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  private func publishSplitRequest(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, command: [UInt8]
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: command)
    try splitDescriptor(memory, index: 0, address: 0x4000, length: 24, flags: 1, next: 1)
    try splitDescriptor(memory, index: 1, address: 0x5000, length: 10, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  func testGeometryRefusesNonPowerOfTwoBlocksUnalignedAddressesAndWrappingRegions() {
    XCTAssertNil(VirtioMemoryDeviceGeometry(blockSize: 3 << 20, address: 0, regionSize: 3 << 20))
    XCTAssertNil(VirtioMemoryDeviceGeometry(blockSize: 0, address: 0, regionSize: 1 << 20))
    XCTAssertNil(VirtioMemoryDeviceGeometry(blockSize: 1 << 20, address: 3, regionSize: 1 << 20))
    XCTAssertNil(VirtioMemoryDeviceGeometry(blockSize: 1 << 20, address: 0, regionSize: 0))
    XCTAssertNil(VirtioMemoryDeviceGeometry(blockSize: 1 << 20, address: 0, regionSize: (1 << 20) + 1))
    XCTAssertNil(
      VirtioMemoryDeviceGeometry(
        blockSize: 1 << 20, address: .max &~ 0xFFFFF, regionSize: 2 << 20))
    XCTAssertNotNil(VirtioMemoryDeviceGeometry(blockSize: 1 << 20, address: 0, regionSize: 1 << 20))
  }

  func testFreshDevicePublishesNothingPluggedAndTheWholeRegionUsable() {
    let device = device(requesting: false)
    XCTAssertEqual(device.pluggedSize, 0)
    XCTAssertEqual(device.usableRegionSize, 16 * block)
    XCTAssertEqual(device.requestedSize, 0)
    let configuration = device.configuration
    XCTAssertEqual(configuration.count, 56)
    XCTAssertEqual(le64(configuration[0...]), block)
    XCTAssertEqual(le64(configuration[16...]), base)
    XCTAssertEqual(le64(configuration[24...]), 16 * block)
    XCTAssertEqual(le64(configuration[32...]), 16 * block)
    XCTAssertEqual(le64(configuration[40...]), 0)
    XCTAssertEqual(le64(configuration[48...]), 0)
  }

  func testPlugTransitionIsExactAndReflectedInPluggedSize() {
    var device = device()
    let backend = ControlledMemoryBackend()
    let response = device.execute(
      request: request(0, address: base + 4 * block, blocks: 3), backend: backend)
    XCTAssertEqual(responseType(response), 0)
    XCTAssertEqual(device.pluggedSize, 3 * block)
    XCTAssertEqual(backend.plugCalls, [(base + 4 * block, 3)])
  }

  func testFreshDeviceNegativeAcknowledgesPlugWhileNothingIsRequested() {
    var device = device(requesting: false)
    let backend = ControlledMemoryBackend()
    let response = device.execute(request: request(0, address: base, blocks: 1), backend: backend)
    XCTAssertEqual(responseType(response), 1)
    XCTAssertEqual(device.pluggedSize, 0)
    XCTAssertTrue(backend.plugCalls.isEmpty)
  }

  func testPlugRefusesUnalignedZeroAndOutOfUsableRegionSpansBeforeTouchingTheBackend() {
    var device = device()
    let backend = ControlledMemoryBackend()
    for malformed in [
      request(0, address: base + 1, blocks: 1),  // unaligned
      request(0, address: base, blocks: 0),  // zero blocks
      request(0, address: base + 15 * block, blocks: 2),  // crosses the region end
      request(0, address: base - block, blocks: 1),  // before the region
    ] {
      XCTAssertEqual(responseType(device.execute(request: malformed, backend: backend)), 3)
    }
    XCTAssertTrue(backend.plugCalls.isEmpty)
    XCTAssertEqual(device.pluggedSize, 0)
  }

  func testPlugOfAnAlreadyPluggedBlockIsAnErrorWithoutASecondEffect() {
    var device = device()
    let backend = ControlledMemoryBackend()
    _ = device.execute(request: request(0, address: base, blocks: 2), backend: backend)
    let again = device.execute(request: request(0, address: base + block, blocks: 2), backend: backend)
    XCTAssertEqual(responseType(again), 3)
    XCTAssertEqual(backend.plugCalls.count, 1)
    XCTAssertEqual(device.pluggedSize, 2 * block)
  }

  func testPlugBeyondTheRequestedSizeIsNegativeAcknowledgedWithoutEffect() {
    var device = device()
    let backend = ControlledMemoryBackend()
    XCTAssertEqual(device.requestSize(2 * block), true)
    XCTAssertEqual(
      responseType(device.execute(request: request(0, address: base, blocks: 1), backend: backend)), 0)
    // One block is already plugged toward a two-block request, so a
    // two-block plug would overshoot the device's own admission limit and
    // is NACKed before the backend is consulted.
    let overshooting = device.execute(
      request: request(0, address: base + 2 * block, blocks: 2), backend: backend)
    XCTAssertEqual(responseType(overshooting), 1)
    XCTAssertEqual(backend.plugCalls, [(base, 1)])
    XCTAssertEqual(device.pluggedSize, block)
    // Exactly filling the request remains valid; anything beyond a full
    // request is NACKed even when the target blocks are unplugged.
    XCTAssertEqual(
      responseType(
        device.execute(request: request(0, address: base + 2 * block, blocks: 1), backend: backend)), 0)
    XCTAssertEqual(
      responseType(
        device.execute(request: request(0, address: base + 3 * block, blocks: 1), backend: backend)), 1)
    XCTAssertEqual(device.pluggedSize, 2 * block)
  }

  func testPlugAdmissionNearTheAddressSpaceTopCannotOverflow() {
    let hugeBlock: UInt64 = 1 << 60
    guard let geometry = VirtioMemoryDeviceGeometry(
      blockSize: hugeBlock, address: 0, regionSize: 15 * hugeBlock)
    else { fatalError("test geometry is architectural") }
    var device = VirtioMemoryDevice(geometry: geometry)
    XCTAssertEqual(device.requestSize(15 * hugeBlock), true)
    let backend = ControlledMemoryBackend()
    XCTAssertEqual(
      responseType(device.execute(request: request(0, address: 0, blocks: 14), backend: backend)),
      0)
    // The existing total and this wide request are each representable, but
    // their naïve sum is not. Admission still has exactly one answer: NACK.
    let response = device.execute(request: request(0, address: 0, blocks: 15), backend: backend)
    XCTAssertEqual(responseType(response), 1)
    XCTAssertEqual(device.pluggedSize, 14 * hugeBlock)
  }

  func testBackendRefusalAnswersBusyAndChangesNoState() {
    var device = device()
    let backend = ControlledMemoryBackend()
    backend.plugAllowed = false
    let response = device.execute(request: request(0, address: base, blocks: 1), backend: backend)
    XCTAssertEqual(responseType(response), 2)
    XCTAssertEqual(device.pluggedSize, 0)
    backend.plugAllowed = true
    XCTAssertEqual(
      responseType(device.execute(request: request(0, address: base, blocks: 1), backend: backend)), 0)
    XCTAssertEqual(device.pluggedSize, block)
  }

  func testUnplugRequiresPluggedBlocksAndReleasesThemExactly() {
    var device = device()
    let backend = ControlledMemoryBackend()
    _ = device.execute(request: request(0, address: base, blocks: 2), backend: backend)
    let unplugged = device.execute(request: request(1, address: base, blocks: 1), backend: backend)
    XCTAssertEqual(responseType(unplugged), 0)
    XCTAssertEqual(device.pluggedSize, block)
    XCTAssertEqual(backend.unplugCalls, [(base, 1)])
    // The remaining plugged half cannot unplug its unplugged neighbour.
    XCTAssertEqual(
      responseType(device.execute(request: request(1, address: base, blocks: 2), backend: backend)), 3)
    XCTAssertEqual(device.pluggedSize, block)
  }

  func testUnplugAllAcknowledgesAndEmptiesTheDevice() {
    var device = device()
    let backend = ControlledMemoryBackend()
    _ = device.execute(request: request(0, address: base, blocks: 2), backend: backend)
    _ = device.execute(request: request(0, address: base + 5 * block, blocks: 3), backend: backend)
    let response = device.execute(request: request(2), backend: backend)
    XCTAssertEqual(responseType(response), 0)
    XCTAssertEqual(device.pluggedSize, 0)
    // The two plugged ranges reach the backend as two contiguous runs in
    // ascending order, never as one merged or reordered effect.
    XCTAssertEqual(backend.unplugAllCalls, [[(base, 2), (base + 5 * block, 3)]])
  }

  func testUnplugAllRefusalIsAtomic() {
    var device = device()
    let backend = ControlledMemoryBackend()
    _ = device.execute(request: request(0, address: base, blocks: 2), backend: backend)
    backend.unplugAllAllowed = false
    let response = device.execute(request: request(2), backend: backend)
    XCTAssertEqual(responseType(response), 2)
    XCTAssertEqual(device.pluggedSize, 2 * block)
    XCTAssertTrue(backend.unplugAllCalls.isEmpty)
  }

  func testUnplugAllWithNothingPluggedAcknowledgesWithoutBackendEffect() {
    var device = device()
    let backend = ControlledMemoryBackend()
    backend.unplugAllAllowed = false
    let response = device.execute(request: request(2), backend: backend)
    XCTAssertEqual(responseType(response), 0)
    XCTAssertEqual(device.pluggedSize, 0)
    XCTAssertTrue(backend.unplugAllCalls.isEmpty)
  }

  func testStateAnswersPluggedUnpluggedAndMixedExactly() {
    var device = device()
    let backend = ControlledMemoryBackend()
    _ = device.execute(request: request(0, address: base, blocks: 2), backend: backend)
    let pluggedAnswer = device.execute(request: request(3, address: base, blocks: 1), backend: backend)
    XCTAssertEqual(responseType(pluggedAnswer), 0)
    XCTAssertEqual(responseState(pluggedAnswer), 0)
    let unpluggedAnswer = device.execute(
      request: request(3, address: base + 4 * block, blocks: 2), backend: backend)
    XCTAssertEqual(responseState(unpluggedAnswer), 1)
    let mixedAnswer = device.execute(request: request(3, address: base, blocks: 3), backend: backend)
    XCTAssertEqual(responseState(mixedAnswer), 2)
  }

  func testUnknownRequestTypeIsAnErrorWithoutEffect() {
    var device = device()
    let backend = ControlledMemoryBackend()
    XCTAssertEqual(responseType(device.execute(request: request(9), backend: backend)), 3)
    XCTAssertEqual(device.pluggedSize, 0)
    XCTAssertTrue(backend.plugCalls.isEmpty)
  }

  func testResizeRequestsGrowTheUsableRegionAndPublishExactSizes() {
    var device = device(requesting: false)
    let generation = device.state.configurationGeneration
    XCTAssertEqual(device.requestSize(4 * block), true)
    XCTAssertEqual(device.requestedSize, 4 * block)
    XCTAssertNotEqual(device.state.configurationGeneration, generation)
    let resizedGeneration = device.state.configurationGeneration
    // Reasserting the same size is not a configuration change.
    XCTAssertEqual(device.requestSize(4 * block), false)
    XCTAssertEqual(device.state.configurationGeneration, resizedGeneration)
    // Non-multiples and oversize requests are composition errors.
    XCTAssertNil(device.requestSize(4 * block + 1))
    XCTAssertNil(device.requestSize(17 * block))
    XCTAssertEqual(device.requestedSize, 4 * block)
    // The configuration carries exactly what the resize asked for.
    let configuration = device.configuration
    XCTAssertEqual(le64(configuration[48...]), 4 * block)
  }

  func testPaddingIsIgnoredEverywhere() {
    var device = device()
    let backend = ControlledMemoryBackend()
    var padded = request(0, address: base, blocks: 1)
    padded[2] = 0xff
    padded[7] = 0xff
    padded[18] = 0xff
    padded[23] = 0xff
    XCTAssertEqual(responseType(device.execute(request: padded, backend: backend)), 0)
    XCTAssertEqual(device.pluggedSize, block)
  }

  func testAcpiPxmFeatureFollowsTheNodeIdentity() {
    guard let withNode = VirtioMemoryDeviceGeometry(
      blockSize: block, address: base, regionSize: 4 * block, nodeId: 2)
    else { fatalError("test geometry is architectural") }
    XCTAssertEqual(VirtioMemoryDevice(geometry: withNode).deviceFeatures, 1)
    XCTAssertEqual(device().deviceFeatures, 0)
    // Without the feature the node field publishes zero.
    XCTAssertEqual(le16(device().configuration[8...]), 0)
    XCTAssertEqual(le16(VirtioMemoryDevice(geometry: withNode).configuration[8...]), 2)
  }

  func testSplitQueueExecutesPlugAndPublishesTheExactResponse() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = splitLayout()
    try publishSplitRequest(
      memory, layout: layout, command: request(0, address: base, blocks: 1))
    var device = try initializedDevice()
    let backend = ControlledMemoryBackend()

    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    let response = try memory.readBytes(at: 0x5000, count: 10)
    XCTAssertEqual(responseType(response), 0)
    XCTAssertEqual(device.pluggedSize, block)
    XCTAssertEqual(backend.plugCalls, [(base, 1)])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 10)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend), .idle)
  }

  func testSplitQueueMalformedRequestShapeBreaksTheQueueBeforeAnyEffect() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = splitLayout()
    let command = request(0, address: base, blocks: 1)
    try memory.writeBytes(at: 0x4000, bytes: Array(command.prefix(23)))
    try splitDescriptor(memory, index: 0, address: 0x4000, length: 23, flags: 1, next: 1)
    try splitDescriptor(memory, index: 1, address: 0x5000, length: 10, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    var device = try initializedDevice()
    let backend = ControlledMemoryBackend()

    XCTAssertThrowsError(
      try device.processOne(layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioMemoryDeviceError, .malformedRequestShape)
    }
    XCTAssertTrue(device.requestQueue.broken)
    XCTAssertTrue(backend.plugCalls.isEmpty)
    XCTAssertEqual(device.pluggedSize, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
  }

  func testDeviceAndQueueResetNeverChangeMemoryBlockState() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = splitLayout()
    try publishSplitRequest(
      memory, layout: layout, command: request(0, address: base, blocks: 1))
    var device = try initializedDevice(
      features: VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringEventIndex | VirtioFeature.ringReset)
    let backend = ControlledMemoryBackend()
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(device.requestQueue.nextAvailableIndex, 1)

    try device.resetQueue()
    XCTAssertEqual(device.requestQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.pluggedSize, block)
    try device.writeStatus(0)
    // A virtio device reset reopens initialization but is not a system
    // reset: virtio-mem forbids it from changing the state of memory blocks.
    XCTAssertEqual(device.pluggedSize, block)
    XCTAssertEqual(device.requestedSize, 16 * block)
    XCTAssertEqual(device.state.status, [])
  }

  func testPackedQueueExecutesTheSameRequestAndPublishesOneUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    try memory.writeBytes(at: 0x4000, bytes: request(0, address: base, blocks: 1))
    let available = VirtioPackedDescriptorFlag.available
    let write = VirtioPackedDescriptorFlag.write
    let next = VirtioPackedDescriptorFlag.next
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 24, id: 0,
      flags: available | next)
    try packedDescriptor(
      memory, index: 1, address: 0x5000, length: 10, id: 0x42,
      flags: available | write)
    var device = try initializedDevice(
      features: VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringEventIndex | VirtioFeature.ringPacked)
    let backend = ControlledMemoryBackend()

    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    let response = try memory.readBytes(at: 0x5000, count: 10)
    XCTAssertEqual(responseType(response), 0)
    XCTAssertEqual(device.pluggedSize, block)
    XCTAssertEqual(backend.plugCalls, [(base, 1)])
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 10)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x42)
    XCTAssertEqual(device.packedRequestQueue.nextAvailableIndex, 2)
  }
}
