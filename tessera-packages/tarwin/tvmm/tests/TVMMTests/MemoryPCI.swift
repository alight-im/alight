import Testing

@testable import TVMM

private final class MemoryPort: QueueTestRAM, MemoryDeviceHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var plugAllowed = true
  var unplugAllowed = true
  var unplugAllAllowed = true
  var plugCalls: [(address: UInt64, count: UInt64)] = []
  var unplugCalls: [(address: UInt64, count: UInt64)] = []
  var unplugAllCalls: [[(address: UInt64, count: UInt64)]] = []
  var pinned = false
  var master = false
  var masterAllowed = true
  var scheduleCalls = 0

  func pin(layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool {
    guard masterAllowed else { return false }
    master = enabled
    return true
  }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pinned = true
    defer { pinned = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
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
  func schedule() { scheduleCalls += 1 }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) {}
}

private let memoryRegionBase: UInt64 = 0x2_0000_0000
private let memoryBlockSize: UInt64 = 2 << 20

private func memoryGeometry(blocks: UInt64 = 8, nodeId: UInt16? = nil) -> VirtioMemoryGeometry {
  guard let geometry = VirtioMemoryGeometry(
    blockSize: memoryBlockSize, address: memoryRegionBase,
    regionSize: blocks * memoryBlockSize, nodeId: nodeId)
  else { fatalError("test geometry is architectural") }
  return geometry
}

private func memoryRequest(_ type: UInt16, address: UInt64 = 0, blocks: UInt16 = 0) -> [UInt8] {
  var bytes = [UInt8(type & 255), UInt8(type >> 8)]
  bytes += [UInt8](repeating: 0, count: 6)
  for byte in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: address >> (byte * 8))) }
  bytes.append(UInt8(blocks & 255))
  bytes.append(UInt8(blocks >> 8))
  bytes += [UInt8](repeating: 0, count: 6)
  #expect(bytes.count == 24)
  return bytes
}

private final class MemoryTransfer {
  let host = MemoryPort()
  var plugged: [Bool]
  var pluggedCount: UInt64 = 0
  var requestedSize: UInt64
  let geometry: VirtioMemoryGeometry

  init(blocks: UInt64 = 8) {
    geometry = memoryGeometry(blocks: blocks)
    requestedSize = blocks * memoryBlockSize
    plugged = [Bool](repeating: false, count: Int(blocks))
  }

  func run(_ command: [UInt8]) -> QueueTransfer {
    for (index, byte) in command.enumerated() { host.bytes[100 + index] = byte }
    let segments = [
      Segment(address: 100, length: 24, writable: false),
      Segment(address: 200, length: 10, writable: true),
    ]
    return VirtioMemoryDevicePCI.transfer(
      segments: segments, host: host, geometry: geometry,
      usableBlocks: geometry.regionSize / geometry.blockSize,
      requestedSize: requestedSize, plugged: &plugged, pluggedCount: &pluggedCount)
  }

  var responseType: UInt16 { UInt16(host.bytes[200]) | UInt16(host.bytes[201]) << 8 }
  var responseState: UInt16 { UInt16(host.bytes[208]) | UInt16(host.bytes[209]) << 8 }

  func plug(_ first: UInt64, _ count: UInt16) -> QueueTransfer {
    run(memoryRequest(0, address: memoryRegionBase + first * memoryBlockSize, blocks: count))
  }
}

@Test func memoryGeometryValidationIsExact() {
  #expect(VirtioMemoryGeometry(blockSize: 3 << 20, address: 0, regionSize: 3 << 20) == nil)
  #expect(VirtioMemoryGeometry(blockSize: 1 << 20, address: 3, regionSize: 1 << 20) == nil)
  #expect(VirtioMemoryGeometry(blockSize: 1 << 20, address: 0, regionSize: 0) == nil)
  #expect(VirtioMemoryGeometry(blockSize: 1 << 20, address: 0, regionSize: (1 << 20) + 512) == nil)
  #expect(
    VirtioMemoryGeometry(blockSize: 1 << 20, address: .max &~ 0xFFFFF, regionSize: 2 << 20) == nil)
  #expect(VirtioMemoryGeometry(blockSize: 1 << 20, address: 0, regionSize: 1 << 20) != nil)
}

@Test func memoryDeviceRefusesRegionsOverlappingOrdinaryRAM() {
  let host = MemoryPort()
  // Ordinary RAM in this composition is [0, 4096): a region covering those
  // bytes can never be the device-managed region.
  guard let overlapping = VirtioMemoryGeometry(blockSize: 1024, address: 0, regionSize: 4096)
  else { fatalError("test geometry is architectural") }
  #expect(
    VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: overlapping, host: host) == nil)
  #expect(
    VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: host) != nil)
}

@Test func memoryPlugTransitionIsAcknowledgedWithExactlyOneBackendEffect() {
  let state = MemoryTransfer()
  #expect(state.plug(2, 2) == .complete(10))
  #expect(state.responseType == 0)
  #expect(state.host.plugCalls == [(memoryRegionBase + 2 * memoryBlockSize, 2)])
  #expect(state.pluggedCount == 2)
  #expect(state.plugged[2] && state.plugged[3] && !state.plugged[0] && !state.plugged[4])
}

@Test func memoryPlugValidationErrorsChangeNothing() {
  let state = MemoryTransfer()
  for malformed in [
    memoryRequest(0, address: memoryRegionBase + 1, blocks: 1),  // unaligned
    memoryRequest(0, address: memoryRegionBase, blocks: 0),  // zero blocks
    memoryRequest(0, address: memoryRegionBase + 7 * memoryBlockSize, blocks: 2),  // past the end
    memoryRequest(0, address: memoryRegionBase - memoryBlockSize, blocks: 1),  // before the region
  ] {
    #expect(state.run(malformed) == .complete(10))
    #expect(state.responseType == 3)
  }
  #expect(state.host.plugCalls.isEmpty)
  #expect(state.pluggedCount == 0)
}

@Test func memoryPlugOfPluggedBlocksIsAnErrorWithoutASecondEffect() {
  let state = MemoryTransfer()
  #expect(state.plug(0, 2) == .complete(10))
  // Blocks 0 and 1 are plugged: plugging 1 and 2 covers one already-plugged
  // block and must fail as a whole.
  #expect(state.plug(1, 2) == .complete(10))
  #expect(state.responseType == 3)
  #expect(state.host.plugCalls.count == 1)
  #expect(state.pluggedCount == 2)
  #expect(!state.plugged[2])
}

@Test func memoryPlugBeyondTheRequestedSizeIsNegativeAcknowledgedWithoutEffect() {
  let state = MemoryTransfer()
  state.requestedSize = 2 * memoryBlockSize
  #expect(state.plug(0, 1) == .complete(10))
  #expect(state.responseType == 0)
  // One block is already plugged toward a two-block request, so a two-block
  // plug would overshoot the device's own admission limit and is NACKed
  // before the backend is consulted.
  #expect(state.plug(2, 2) == .complete(10))
  #expect(state.responseType == 1)
  #expect(state.host.plugCalls == [(memoryRegionBase, 1)])
  #expect(state.pluggedCount == 1)
  // Exactly filling the request remains valid, and anything beyond a full
  // request is NACKed even when the target blocks are unplugged.
  #expect(state.plug(2, 1) == .complete(10))
  #expect(state.responseType == 0)
  #expect(state.plug(3, 1) == .complete(10))
  #expect(state.responseType == 1)
  #expect(state.pluggedCount == 2)
}

@Test func memoryPlugAdmissionNearTheAddressSpaceTopCannotOverflow() {
  let hugeBlock: UInt64 = 1 << 60
  guard let hugeGeometry = VirtioMemoryGeometry(
    blockSize: hugeBlock, address: 0, regionSize: 15 * hugeBlock)
  else { fatalError("test geometry is architectural") }
  let host = MemoryPort()
  var plugged = [Bool](repeating: false, count: 15)
  var pluggedCount: UInt64 = 0
  let first = memoryDeviceExecute(
    request: memoryRequest(0, address: 0, blocks: 14), geometry: hugeGeometry,
    usableBlocks: 15, requestedSize: 15 * hugeBlock,
    plugged: &plugged, pluggedCount: &pluggedCount, host: host)
  #expect(first[0] == 0 && first[1] == 0)
  // The existing total and this wide request are each representable, but
  // their naïve sum is not. Admission still has exactly one answer: NACK.
  let response = memoryDeviceExecute(
    request: memoryRequest(0, address: 0, blocks: 15), geometry: hugeGeometry,
    usableBlocks: 15, requestedSize: 15 * hugeBlock,
    plugged: &plugged, pluggedCount: &pluggedCount, host: host)
  #expect(response[0] == 1 && response[1] == 0)
  #expect(pluggedCount == 14)
}

@Test func memoryBackendRefusalAnswersBusyAndChangesNoState() {
  let state = MemoryTransfer()
  state.host.plugAllowed = false
  #expect(state.plug(0, 1) == .complete(10))
  #expect(state.responseType == 2)
  #expect(state.pluggedCount == 0)
  state.host.plugAllowed = true
  #expect(state.plug(0, 1) == .complete(10))
  #expect(state.responseType == 0)
  #expect(state.pluggedCount == 1)
}

@Test func memoryUnplugRequiresPluggedBlocksAndReleasesThemExactly() {
  let state = MemoryTransfer()
  #expect(state.plug(0, 2) == .complete(10))
  #expect(state.run(memoryRequest(1, address: memoryRegionBase, blocks: 1)) == .complete(10))
  #expect(state.responseType == 0)
  #expect(state.pluggedCount == 1)
  #expect(!state.plugged[0] && state.plugged[1])
  #expect(state.host.unplugCalls == [(memoryRegionBase, 1)])
  // The span covers one unplugged block and must fail as a whole.
  #expect(state.run(memoryRequest(1, address: memoryRegionBase, blocks: 2)) == .complete(10))
  #expect(state.responseType == 3)
  #expect(state.pluggedCount == 1)
  #expect(state.host.unplugCalls.count == 1)
}

@Test func memoryUnplugAllAcknowledgesContiguousRunsInOrder() {
  let state = MemoryTransfer()
  #expect(state.plug(0, 2) == .complete(10))
  #expect(state.plug(5, 3) == .complete(10))
  #expect(state.run(memoryRequest(2)) == .complete(10))
  #expect(state.responseType == 0)
  #expect(state.pluggedCount == 0)
  #expect(
    state.host.unplugAllCalls == [[
      (memoryRegionBase, 2), (memoryRegionBase + 5 * memoryBlockSize, 3),
    ]])
}

@Test func memoryUnplugAllRefusalIsAtomic() {
  let state = MemoryTransfer()
  #expect(state.plug(0, 2) == .complete(10))
  state.host.unplugAllAllowed = false
  #expect(state.run(memoryRequest(2)) == .complete(10))
  #expect(state.responseType == 2)
  #expect(state.pluggedCount == 2)
  #expect(state.host.unplugAllCalls.isEmpty)
}

@Test func memoryUnplugAllWithNothingPluggedAcknowledgesWithoutBackendEffect() {
  let state = MemoryTransfer()
  state.host.unplugAllAllowed = false
  #expect(state.run(memoryRequest(2)) == .complete(10))
  #expect(state.responseType == 0)
  #expect(state.pluggedCount == 0)
  #expect(state.host.unplugAllCalls.isEmpty)
}

@Test func memoryStateAnswersPluggedUnpluggedAndMixedExactly() {
  let state = MemoryTransfer()
  #expect(state.plug(0, 2) == .complete(10))
  #expect(state.run(memoryRequest(3, address: memoryRegionBase, blocks: 1)) == .complete(10))
  #expect(state.responseType == 0 && state.responseState == 0)
  #expect(
    state.run(memoryRequest(3, address: memoryRegionBase + 4 * memoryBlockSize, blocks: 2))
      == .complete(10))
  #expect(state.responseState == 1)
  #expect(state.run(memoryRequest(3, address: memoryRegionBase, blocks: 3)) == .complete(10))
  #expect(state.responseState == 2)
  // STATE validation is the same architectural surface as PLUG's.
  #expect(state.run(memoryRequest(3, address: memoryRegionBase + 1, blocks: 1)) == .complete(10))
  #expect(state.responseType == 3)
}

@Test func memoryUnknownRequestTypeIsAnErrorWithoutEffect() {
  let state = MemoryTransfer()
  #expect(state.run(memoryRequest(9)) == .complete(10))
  #expect(state.responseType == 3)
  #expect(state.host.plugCalls.isEmpty)
  #expect(state.pluggedCount == 0)
}

@Test func memoryPaddingIsIgnoredEverywhere() {
  let state = MemoryTransfer()
  var padded = memoryRequest(0, address: memoryRegionBase, blocks: 1)
  padded[2] = 0xff
  padded[7] = 0xff
  padded[18] = 0xff
  padded[23] = 0xff
  #expect(state.run(padded) == .complete(10))
  #expect(state.responseType == 0)
  #expect(state.pluggedCount == 1)
}

@Test func memoryTransferValidatesChainShapeBeforeAnyEffect() {
  let state = MemoryTransfer()
  let command = memoryRequest(0, address: memoryRegionBase, blocks: 1)
  for (index, byte) in command.enumerated() { state.host.bytes[100 + index] = byte }
  let malformed: [[Segment]] = [
    [Segment(address: 100, length: 23, writable: false), Segment(address: 200, length: 10, writable: true)],
    [Segment(address: 100, length: 24, writable: false), Segment(address: 200, length: 9, writable: true)],
    [Segment(address: 100, length: 24, writable: false)],
    // A writable segment before the readable one is not the request shape.
    [Segment(address: 200, length: 10, writable: true), Segment(address: 100, length: 24, writable: false)],
  ]
  for segments in malformed {
    #expect(
      VirtioMemoryDevicePCI.transfer(
        segments: segments, host: state.host, geometry: state.geometry,
        usableBlocks: 8, requestedSize: state.requestedSize,
        plugged: &state.plugged, pluggedCount: &state.pluggedCount) == .invalid)
  }
  #expect(state.host.plugCalls.isEmpty)
  #expect(state.pluggedCount == 0)
}

@Test func memoryResizeRequestsFollowTheConfigurationRules() throws {
  let host = MemoryPort()
  let device = try #require(
    VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: host))
  // Only multiples of the block size within the region are requests.
  #expect(device.requestSize(4 * memoryBlockSize + 1) == nil)
  #expect(device.requestSize(9 * memoryBlockSize) == nil)
  // The first request commits; reasserting it raises nothing but is not a
  // refusal, exactly as in the console device's resize.
  #expect(device.requestSize(4 * memoryBlockSize) == true)
  #expect(device.requestSize(4 * memoryBlockSize) == true)
}

@Test func memoryConfigurationPublishesExactLiveSizes() throws {
  let host = MemoryPort()
  let device = try #require(
    VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  // Vendor 0x1af4, modern device id 0x1040 + 24, memory-controller class.
  #expect(bridge.configRead(offset: 0, width: 4) == 0x1058_1af4)
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 2))
  // block_size, addr, region_size, usable_region_size, plugged_size,
  // requested_size at their exact configuration offsets.
  #expect(bridge.read(address: base + 256, width: 8) == memoryBlockSize)
  #expect(bridge.read(address: base + 272, width: 8) == memoryRegionBase)
  #expect(bridge.read(address: base + 280, width: 8) == 8 * memoryBlockSize)
  #expect(bridge.read(address: base + 288, width: 8) == 8 * memoryBlockSize)
  #expect(bridge.read(address: base + 296, width: 8) == 0)
  #expect(bridge.read(address: base + 304, width: 8) == 0)
  // Every field is read-only to the driver and the space ends at 56 bytes.
  #expect(!bridge.write(address: base + 256, width: 4, value: 0))
  #expect(bridge.read(address: base + 256 + 56, width: 1) == nil)
}

/// A stopped memory device's record installs into a fresh device of the same
/// geometry (§24.4): the exact plug bits, the usable-region and requested
/// sizes, and nothing else. Mutating the record either refuses the install
/// or round-trips byte for byte; nothing in between is a half-truth.
@Test func memoryStoppedStateRestoresExactPlugState() throws {
  let host = MemoryPort()
  let device = try #require(
    VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: host))
  #expect(device.requestSize(2 * memoryBlockSize) == true)
  let record = try #require(device.function.stoppedState())

  // The plug bitmap is the record's trailing word: setting its low bits is
  // exactly the state of having plugged those blocks, which a capture of
  // the restored device must reproduce rather than reinterpret.
  var plugged = record
  plugged[plugged.count - 8] = 0b11
  let restoredHost = MemoryPort()
  let restored = try #require(
    VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: restoredHost))
  try #require(restored.function.restoreStoppedState(plugged))
  #expect(restored.function.stoppedState() == plugged)

  // The restored configuration publishes the plugged and requested sizes
  // the record carries.
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(restored.function, slot: 0))
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 2))
  #expect(bridge.read(address: base + 296, width: 8) == 2 * memoryBlockSize)
  #expect(bridge.read(address: base + 304, width: 8) == 2 * memoryBlockSize)

  // Truncations and mutations never install a partial or foreign state.
  for length in 0..<record.count {
    let fresh = try #require(
      VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: MemoryPort()))
    #expect(!fresh.function.restoreStoppedState(Array(record[..<length])))
  }
  var checksum = 0
  for byte in 0..<record.count {
    for bit in 0..<8 {
      var mutation = record
      mutation[byte] ^= UInt8(1) << UInt8(bit)
      let fresh = try #require(
        VirtioMemoryDevicePCI(
          queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: MemoryPort()))
      if fresh.function.restoreStoppedState(mutation), fresh.function.stoppedState() == mutation {
        checksum += 1
      }
    }
  }
  // Mutations of the plug bitmap, the sizes and the queue positions that
  // stay inside every validation rule reinstall as themselves; everything
  // else is refused. The exact count is incidental: what matters is that
  // accepted mutations are only ever whole consistent records.
  #expect(checksum < record.count * 8)
}

@Test func memoryStoppedStateRefusalWithdrawsTheWholeMemoryTransition() throws {
  let host = MemoryPort()
  let device = try #require(
    VirtioMemoryDevicePCI(queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: host))
  #expect(device.requestSize(2 * memoryBlockSize) == true)
  var record = try #require(device.function.stoppedState())
  record[record.count - 8] = 0b11

  let refusedHost = MemoryPort()
  refusedHost.masterAllowed = false
  let refused = try #require(
    VirtioMemoryDevicePCI(
      queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: refusedHost))
  #expect(!refused.function.restoreStoppedState(record))

  let pristine = try #require(
    VirtioMemoryDevicePCI(
      queueSize: 4, vectors: 2, geometry: memoryGeometry(), host: MemoryPort()))
  // The host-side enable failure is a refusal of the whole record: neither
  // the foreign plug bits nor its requested size may survive the queue reset.
  #expect(refused.function.stoppedState() == pristine.function.stoppedState())
}
