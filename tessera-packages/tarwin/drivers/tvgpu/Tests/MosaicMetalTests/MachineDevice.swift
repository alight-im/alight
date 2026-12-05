#if canImport(Metal)
import Darwin
import Metal
import MosaicMetal
import XCTest
@testable import TvGpuGuest

/// One fixed guest-RAM window backing the wire validation and exact-span
/// machine-memory resolution of the hosted Metal whole-device tests.
private final class MetalMachineRig: TvGpuInterfaceMachine {
  let ramBase: UInt64 = 0x1_0000_0000
  let bytes = 0x40_000
  let memory: UnsafeMutableRawPointer

  init?() {
    memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4096)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
  }

  deinit { memory.deallocate() }

  func validateInterfaceGuestMemory(base: UInt64, bytes count: UInt64) -> Bool {
    span(base: base, count: count) != nil
  }

  func zeroInterfaceGuestMemory(base: UInt64, bytes count: UInt64) -> Bool {
    guard let span = span(base: base, count: count), let start = span.baseAddress
    else { return false }
    start.initializeMemory(as: UInt8.self, repeating: 0, count: span.count)
    return true
  }

  func span(base: UInt64, count: UInt64) -> UnsafeMutableRawBufferPointer? {
    guard count > 0, base >= ramBase, base - ramBase <= UInt64(bytes),
      count <= UInt64(bytes) - (base - ramBase), count <= UInt64(Int.max)
    else { return nil }
    return UnsafeMutableRawBufferPointer(
      start: memory.advanced(by: Int(base - ramBase)), count: Int(count))
  }

  func resolve(_ base: UInt64, _ count: UInt64) -> UnsafeMutableRawBufferPointer? {
    span(base: base, count: count)
  }

  func buffer(offset: Int, count: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: memory.advanced(by: offset), count: count)
  }
}

private func metalMachinePut(_ n: UInt64, bytes width: Int, at offset: Int, into b: inout [UInt8]) {
  for i in 0..<width { b[offset + i] = UInt8(truncatingIfNeeded: n >> (8 * i)) }
}

private func metalMachineWire(
  epoch: UInt64, serial: UInt64, surface: UInt64, operation: MetalSurfaceOp
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  metalMachinePut(0x3153_4d54, bytes: 4, at: 0, into: &bytes)
  metalMachinePut(1, bytes: 2, at: 4, into: &bytes)
  switch operation {
  case .clear(let color):
    metalMachinePut(1, bytes: 2, at: 6, into: &bytes)
    metalMachinePut(UInt64(color), bytes: 4, at: 48, into: &bytes)
  case .blit(let image):
    metalMachinePut(2, bytes: 2, at: 6, into: &bytes)
    metalMachinePut(image, bytes: 8, at: 32, into: &bytes)
  }
  metalMachinePut(epoch, bytes: 8, at: 8, into: &bytes)
  metalMachinePut(serial, bytes: 8, at: 16, into: &bytes)
  metalMachinePut(surface, bytes: 8, at: 24, into: &bytes)
  metalMachinePut(1_000_000, bytes: 8, at: 40, into: &bytes)
  metalMachinePut(4, bytes: 4, at: 52, into: &bytes)
  metalMachinePut(4, bytes: 4, at: 56, into: &bytes)
  return bytes
}

/// Stable caller-owned storage for the move-only machine service. The Metal
/// device and queue are host retained for the same lifetime.
private final class MetalMachineHarness {
  let ram: MetalMachineRig
  let gpu: any MTLDevice
  let queue: any MTLCommandQueue
  let laneCount = 2
  let slotsMemory: UnsafeMutablePointer<MosaicMetalMachineLaneSlot>
  let objectsMemory: UnsafeMutableRawPointer
  let scratchMemory: UnsafeMutableRawPointer
  let cellsMemory: UnsafeMutableRawPointer
  let lanesMemory: UnsafeMutablePointer<TvGpuInterfaceLaneSlot>
  let imagesMemory: UnsafeMutablePointer<TvGpuInterfaceImageSlot>

  init?(gpu: any MTLDevice, queue: any MTLCommandQueue) {
    guard let ram = MetalMachineRig() else { return nil }
    self.ram = ram
    self.gpu = gpu
    self.queue = queue
    slotsMemory = UnsafeMutablePointer<MosaicMetalMachineLaneSlot>.allocate(capacity: laneCount)
    for index in 0..<laneCount { slotsMemory[index] = MosaicMetalMachineLaneSlot() }
    objectsMemory = UnsafeMutableRawPointer.allocate(
      byteCount: MosaicMetalMachineDevice.laneObjectStride * laneCount, alignment: 16)
    scratchMemory = UnsafeMutableRawPointer.allocate(
      byteCount: MosaicMetalMachineDevice.laneScratchBytes * laneCount, alignment: 64)
    cellsMemory = UnsafeMutableRawPointer.allocate(byteCount: 8 * laneCount, alignment: 8)
    cellsMemory.initializeMemory(as: UInt8.self, repeating: 0, count: 8 * laneCount)
    lanesMemory = UnsafeMutablePointer<TvGpuInterfaceLaneSlot>.allocate(capacity: laneCount)
    imagesMemory = UnsafeMutablePointer<TvGpuInterfaceImageSlot>.allocate(capacity: laneCount * 4)
    for index in 0..<laneCount { lanesMemory[index] = TvGpuInterfaceLaneSlot() }
    for index in 0..<(laneCount * 4) { imagesMemory[index] = TvGpuInterfaceImageSlot() }
  }

  deinit {
    slotsMemory.deallocate()
    objectsMemory.deallocate()
    scratchMemory.deallocate()
    cellsMemory.deallocate()
    lanesMemory.deallocate()
    imagesMemory.deallocate()
  }

  func makeDevice() -> MosaicMetalMachineDevice? {
    guard let interface = TvGpuDeviceInterface(
      device: 9, deviceEpoch: 3,
      features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 256, maximumReceiptCapacity: 256,
      lanes: UnsafeMutableBufferPointer(start: lanesMemory, count: laneCount),
      images: UnsafeMutableBufferPointer(start: imagesMemory, count: laneCount * 4),
      imagesPerLane: 4)
    else { return nil }
    return MosaicMetalMachineDevice(
      device: gpu, queue: queue,
      interface: consume interface,
      compositor: 9,
      adapter: 31,
      pageBytes: 4096,
      slots: UnsafeMutableBufferPointer(start: slotsMemory, count: laneCount),
      objects: UnsafeMutableRawBufferPointer(
        start: objectsMemory, count: MosaicMetalMachineDevice.laneObjectStride * laneCount),
      scratch: UnsafeMutableRawBufferPointer(
        start: scratchMemory, count: MosaicMetalMachineDevice.laneScratchBytes * laneCount),
      cells: UnsafeMutableRawBufferPointer(start: cellsMemory, count: 8 * laneCount),
      executionClock: { 0 })
  }
}

@discardableResult
private func metalMachineStore(
  _ ram: MetalMachineRig, _ device: inout MosaicMetalMachineDevice,
  _ offset: UInt64, _ value: UInt64, bytes: Int = 4
) -> TvGpuMachineAccessOutcome {
  var rig = ram
  return device.access(
    .store, offset: offset, bytes: bytes, value: value, machine: &rig,
    memory: { base, count in ram.resolve(base, count) })
}

private func metalMachineWord(
  _ ram: MetalMachineRig, _ device: inout MosaicMetalMachineDevice,
  _ offset: UInt64, bytes: Int = 4
) -> UInt64? {
  var rig = ram
  let outcome = device.access(
    .load, offset: offset, bytes: bytes, value: 0, machine: &rig,
    memory: { base, count in ram.resolve(base, count) })
  if case .load(let value) = outcome { return value }
  return nil
}

private func metalMachineService(
  _ ram: MetalMachineRig, _ device: inout MosaicMetalMachineDevice
) {
  device.service(memory: { base, count in ram.resolve(base, count) })
}

/// Pump the serialized machine service until the lane raises another
/// completion edge. Metal execution is asynchronous; the edge is the proof
/// that completion publication, including registered-memory synchronization,
/// has already happened.
private func metalMachinePump(
  _ ram: MetalMachineRig, _ device: inout MosaicMetalMachineDevice,
  lane: Int = 0, beyond edges: UInt64
) -> Bool {
  let limit = ContinuousClock.now + .seconds(5)
  while ContinuousClock.now < limit {
    metalMachineService(ram, &device)
    if device.interruptEdges(lane) > edges { return true }
    Thread.sleep(forTimeInterval: 0.001)
  }
  return false
}

private func metalMachineRingOffsets(lane: Int) -> (command: Int, receipt: Int) {
  (0x1000 + lane * 0x1_0000, 0x8000 + lane * 0x1_0000)
}

@discardableResult
private func metalMachineNegotiate(
  _ ram: MetalMachineRig, _ device: inout MosaicMetalMachineDevice,
  lane: Int = 0, client: UInt64 = 7, context: UInt64 = 11
) -> UInt64? {
  let rings = metalMachineRingOffsets(lane: lane)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.laneSelectOffset, UInt64(lane))
  metalMachineStore(ram, &device, TvGpuDeviceInterface.reqFeaturesOffset, 0, bytes: 8)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.reqCommandCapacityOffset, 64)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.reqReceiptCapacityOffset, 64)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.reqClientOffset, client, bytes: 8)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.reqContextOffset, context, bytes: 8)
  metalMachineStore(
    ram, &device, TvGpuDeviceInterface.commandRingBaseOffset,
    ram.ramBase + UInt64(rings.command), bytes: 8)
  metalMachineStore(
    ram, &device, TvGpuDeviceInterface.receiptRingBaseOffset,
    ram.ramBase + UInt64(rings.receipt), bytes: 8)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.negotiateOffset, 1)
  guard metalMachineWord(ram, &device, TvGpuDeviceInterface.negotiateResultOffset) == 1
  else { return nil }
  return metalMachineWord(ram, &device, TvGpuDeviceInterface.laneEpochOffset, bytes: 8)
}

@discardableResult
private func metalMachineRegister(
  _ ram: MetalMachineRig, _ device: inout MosaicMetalMachineDevice,
  lane: Int = 0, id: UInt64, base: UInt64, bytes: UInt64,
  width: UInt32, height: UInt32, surface: Bool = false
) -> UInt64? {
  metalMachineStore(ram, &device, TvGpuDeviceInterface.laneSelectOffset, UInt64(lane))
  metalMachineStore(ram, &device, TvGpuDeviceInterface.regIdOffset, id, bytes: 8)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.regBaseOffset, base, bytes: 8)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.regBytesOffset, bytes, bytes: 8)
  metalMachineStore(ram, &device, TvGpuDeviceInterface.regWidthOffset, UInt64(width))
  metalMachineStore(ram, &device, TvGpuDeviceInterface.regHeightOffset, UInt64(height))
  metalMachineStore(ram, &device, TvGpuDeviceInterface.regSubmitOffset, surface ? 3 : 1)
  return metalMachineWord(ram, &device, TvGpuDeviceInterface.regResultOffset)
}

private func metalMachineGuest(
  _ ram: MetalMachineRig, lane: Int = 0, client: UInt64 = 7,
  context: UInt64 = 11, epoch: UInt64
) -> TvGpuGuestEndpoint? {
  guard let negotiation = TvGpuQueueNegotiation.reconstruct(
    client: client, context: context, device: 9, slotEpoch: epoch,
    features: TvGpuParavirtualFeature.requiredProfile1,
    commandCapacity: 64, receiptCapacity: 64),
    let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
    let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
  else { return nil }
  let rings = metalMachineRingOffsets(lane: lane)
  return TvGpuGuestEndpoint.initialize(
    commandMemory: ram.buffer(offset: rings.command, count: commandBytes),
    receiptMemory: ram.buffer(offset: rings.receipt, count: receiptBytes),
    negotiation: negotiation)
}

private func metalMachineDoorbell(
  _ ram: MetalMachineRig, _ device: inout MosaicMetalMachineDevice, lane: Int = 0
) -> TvGpuMachineAccessOutcome {
  var rig = ram
  return device.access(
    .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: lane), bytes: 4, value: 0,
    machine: &rig, memory: { base, count in ram.resolve(base, count) })
}

private func metalMachinePixels(_ ram: MetalMachineRig, offset: Int, count: Int) -> [UInt32] {
  var result: [UInt32] = []
  for index in 0..<count {
    result.append(ram.memory.advanced(by: offset + index * 4).loadUnaligned(as: UInt32.self))
  }
  return result
}

private func metalMachineNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

final class MosaicMetalMachineDeviceTests: XCTestCase {
  private func harness() throws -> (any MTLDevice, MetalMachineHarness) {
    guard let gpu = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device required") }
    let queue = try XCTUnwrap(gpu.makeCommandQueue())
    let harness = try XCTUnwrap(MetalMachineHarness(gpu: gpu, queue: queue))
    return (gpu, harness)
  }

  /// The wire-registered surface makes the machine bind a hosted Metal lane;
  /// clear and blit complete asynchronously through the same ring, interrupt
  /// and compositor ownership path while registered memory carries exact
  /// pixels before either rendered receipt exists.
  func testWireLaneExecutesClearAndBlitIntoRegisteredMemory() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    let sourceBase = ram.ramBase + 0x24_000
    guard let epoch = metalMachineNegotiate(ram, &device),
      metalMachineRegister(
        ram, &device, id: 19, base: surfaceBase, bytes: 4096,
        width: 4, height: 4, surface: true) == 1,
      metalMachineRegister(
        ram, &device, id: 73, base: sourceBase, bytes: 4096,
        width: 4, height: 4) == 1
    else { return XCTFail("wire setup refused") }
    XCTAssertEqual(device.laneKind(0), .service)
    guard var guest = metalMachineGuest(ram, epoch: epoch) else {
      return XCTFail("guest rejected")
    }

    metalMachineWire(epoch: epoch, serial: 1, surface: 19, operation: .clear(0xff40_8020))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }
    XCTAssertEqual(metalMachineDoorbell(ram, &device), .stored)
    XCTAssertTrue(
      metalMachinePump(ram, &device, beyond: 0),
      "hosted Metal lane did not publish its rendered receipt")
    XCTAssertEqual(
      metalMachinePixels(ram, offset: 0x20_000, count: 16),
      [UInt32](repeating: 0xff40_8020, count: 16))
    guard let clear = device.outstandingCommand(0) else { return XCTFail("no outstanding frame") }
    guard let sampled = device.sample(lane: 0, by: 9, command: clear) else {
      return XCTFail("sample refused")
    }
    XCTAssertEqual(sampled.grant.surface, 19)
    device.holdForCopy(lane: 0)
    device.endCopy(lane: 0)
    XCTAssertEqual(device.publishRelease(lane: 0, by: 9, epoch: epoch, serial: 1), .published)

    let sourceBytes = (0..<64).map { UInt8(truncatingIfNeeded: $0 &* 29 &+ 7) }
    sourceBytes.withUnsafeBytes {
      ram.memory.advanced(by: 0x24_000).copyMemory(from: $0.baseAddress!, byteCount: 64)
    }
    metalMachineWire(epoch: epoch, serial: 2, surface: 19, operation: .blit(73))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }
    let edges = device.interruptEdges(0)
    XCTAssertTrue(
      metalMachinePump(ram, &device, beyond: edges),
      "hosted Metal lane did not publish the blit receipt")
    XCTAssertEqual(
      Array(UnsafeBufferPointer(
        start: ram.memory.advanced(by: 0x20_000).assumingMemoryBound(to: UInt8.self), count: 64)),
      sourceBytes)
  }

  /// Work ringed before surface registration is terminal pre-surface work:
  /// the Metal machine composition binds the same failure lane and no Metal
  /// execution or target byte results from it.
  func testCommandBeforeSurfaceFailsExactlyWithoutMetalExecution() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    guard let epoch = metalMachineNegotiate(ram, &device),
      var guest = metalMachineGuest(ram, epoch: epoch)
    else { return XCTFail("setup refused") }
    metalMachineWire(epoch: epoch, serial: 1, surface: 19, operation: .clear(0xff40_8020))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }
    metalMachineService(ram, &device)
    XCTAssertEqual(device.laneKind(0), .preSurface)
    XCTAssertEqual(
      metalMachinePixels(ram, offset: 0x20_000, count: 16), [UInt32](repeating: 0, count: 16))
    let receiptBase = ram.memory.advanced(by: metalMachineRingOffsets(lane: 0).receipt)
    XCTAssertGreaterThan(receiptBase.assumingMemoryBound(to: UInt64.self).pointee, 0)
    XCTAssertGreaterThan(device.interruptEdges(0), 0)
  }

  /// Doorbell width/offset violations convict the live lane through the
  /// machine composition, while an ordinary trapped-page load faults without
  /// rewriting lane state.
  func testDoorbellViolationFaultsAndQuarantines() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard metalMachineNegotiate(ram, &device) != nil,
      metalMachineRegister(
        ram, &device, id: 19, base: surfaceBase, bytes: 4096,
        width: 4, height: 4, surface: true) == 1
    else { return XCTFail("setup refused") }
    var rig = ram
    let outcome = device.access(
      .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 0) + 4,
      bytes: 4, value: 0, machine: &rig,
      memory: { base, count in ram.resolve(base, count) })
    XCTAssertEqual(outcome, .fault)
    metalMachineStore(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
    XCTAssertEqual(metalMachineWord(ram, &device, TvGpuDeviceInterface.laneStatusOffset), 2)
    guard metalMachineNegotiate(ram, &device, lane: 1, client: 8, context: 12) != nil else {
      return XCTFail("second negotiation refused")
    }
    var rigTwo = ram
    let loadOutcome = device.access(
      .load, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 1), bytes: 4, value: 0,
      machine: &rigTwo, memory: { base, count in ram.resolve(base, count) })
    XCTAssertEqual(loadOutcome, .fault)
  }

  /// Reset before consumption gives the ringed command exact failure
  /// ownership without Metal execution, and only positive machine drain
  /// evidence returns the lane and its object storage to idle.
  func testResetGivesExactFailureAndDrainsToIdle() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard let epoch = metalMachineNegotiate(ram, &device),
      metalMachineRegister(
        ram, &device, id: 19, base: surfaceBase, bytes: 4096,
        width: 4, height: 4, surface: true) == 1,
      var guest = metalMachineGuest(ram, epoch: epoch)
    else { return XCTFail("setup refused") }
    metalMachineWire(epoch: epoch, serial: 1, surface: 19, operation: .clear(0xff40_8020))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }
    metalMachineStore(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
    XCTAssertEqual(
      metalMachineStore(ram, &device, TvGpuDeviceInterface.laneResetOffset, 1), .stored)
    metalMachineService(ram, &device)
    XCTAssertEqual(
      metalMachinePixels(ram, offset: 0x20_000, count: 16), [UInt32](repeating: 0, count: 16))
    XCTAssertEqual(metalMachineWord(ram, &device, TvGpuDeviceInterface.laneStatusOffset), 1)
    var rig = ram
    XCTAssertEqual(
      device.access(
        .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 0), bytes: 4, value: 0,
        machine: &rig, memory: { base, count in ram.resolve(base, count) }),
      .fault)
    device.teardownDrained(lane: 0)
    XCTAssertEqual(metalMachineWord(ram, &device, TvGpuDeviceInterface.laneStatusOffset), 0)
    XCTAssertEqual(device.laneKind(0), .empty)
  }

  /// Clean surface retirement and re-registration rebind the same Metal
  /// lane, preserving serial order while execution resumes in fresh machine
  /// memory rather than the drained registration.
  func testSurfaceRetireAndReregistrationRebindsHostedMetalLane() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    let secondBase = ram.ramBase + 0x28_000
    guard let epoch = metalMachineNegotiate(ram, &device),
      metalMachineRegister(
        ram, &device, id: 19, base: surfaceBase, bytes: 4096,
        width: 4, height: 4, surface: true) == 1,
      var guest = metalMachineGuest(ram, epoch: epoch)
    else { return XCTFail("setup refused") }
    metalMachineWire(epoch: epoch, serial: 1, surface: 19, operation: .clear(0xff40_8020))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }
    XCTAssertTrue(metalMachinePump(ram, &device, beyond: 0))
    guard let first = device.outstandingCommand(0) else { return XCTFail("no first frame") }
    device.holdForCopy(lane: 0)
    device.endCopy(lane: 0)
    XCTAssertEqual(
      device.publishRelease(lane: 0, by: 9, epoch: epoch, serial: first.serial), .published)
    metalMachineService(ram, &device)

    metalMachineStore(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
    metalMachineStore(ram, &device, TvGpuDeviceInterface.regIdOffset, 19, bytes: 8)
    metalMachineStore(ram, &device, TvGpuDeviceInterface.regSubmitOffset, 2)
    XCTAssertEqual(metalMachineWord(ram, &device, TvGpuDeviceInterface.regResultOffset), 1)
    XCTAssertEqual(
      metalMachineRegister(
        ram, &device, id: 23, base: secondBase, bytes: 4096,
        width: 4, height: 4, surface: true), 1)
    metalMachineService(ram, &device)

    metalMachineWire(epoch: epoch, serial: 2, surface: 23, operation: .clear(0xff11_2233))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }
    let edges = device.interruptEdges(0)
    XCTAssertTrue(metalMachinePump(ram, &device, beyond: edges))
    XCTAssertEqual(
      metalMachinePixels(ram, offset: 0x28_000, count: 16),
      [UInt32](repeating: 0xff11_2233, count: 16))
    XCTAssertEqual(device.laneKind(0), .service)
    guard let second = device.outstandingCommand(0) else { return XCTFail("no rebound frame") }
    XCTAssertEqual(second.serial, first.serial + 1)
  }

  /// Adapter power loss before consumption gives the ringed command exact
  /// failure ownership without Metal execution: exactly one failure receipt
  /// naming the command's exact identity, exactly one interrupt edge, target
  /// bytes untouched, a faulting doorbell, wire-visible quarantine and the
  /// failed frame still available for resource drain.
  func testPowerLossFailsRingedCommandExactlyWithoutMetalExecution() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard let epoch = metalMachineNegotiate(ram, &device),
      metalMachineRegister(
        ram, &device, id: 19, base: surfaceBase, bytes: 4096,
        width: 4, height: 4, surface: true) == 1,
      var guest = metalMachineGuest(ram, epoch: epoch)
    else { return XCTFail("setup refused") }
    XCTAssertEqual(device.laneKind(0), .service)
    [UInt8](repeating: 0xa5, count: 64).withUnsafeBytes {
      ram.memory.advanced(by: 0x20_000).copyMemory(from: $0.baseAddress!, byteCount: 64)
    }
    metalMachineWire(epoch: epoch, serial: 1, surface: 19, operation: .clear(0xff40_8020))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }

    device.powerDown()
    device.powerDown()

    var slot = [UInt8](repeating: 0, count: 64)
    let read = slot.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }
    XCTAssertEqual(read, .copied)
    let receipt = try XCTUnwrap(
      MosaicReceipt(slotBytes: slot), "power loss published no exact failure receipt")
    XCTAssertEqual(receipt.phase, .failed)
    XCTAssertEqual(receipt.epoch, epoch)
    XCTAssertEqual(receipt.serial, 1)
    XCTAssertEqual(receipt.surface, 19)
    XCTAssertEqual(device.interruptEdges(0), 1)
    XCTAssertEqual(
      Array(UnsafeBufferPointer(
        start: ram.memory.advanced(by: 0x20_000).assumingMemoryBound(to: UInt8.self), count: 64)),
      [UInt8](repeating: 0xa5, count: 64))
    var rig = ram
    XCTAssertEqual(
      device.access(
        .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 0), bytes: 4, value: 0,
        machine: &rig, memory: { base, count in ram.resolve(base, count) }),
      .fault)

    metalMachineService(ram, &device)
    var second = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(
      second.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }, .empty)
    XCTAssertEqual(device.interruptEdges(0), 1)
    metalMachineStore(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
    XCTAssertEqual(metalMachineWord(ram, &device, TvGpuDeviceInterface.laneStatusOffset), 2)
    // The ringed command never executed, so no frame resources exist to
    // drain: only an executed outstanding frame remains visible for drain.
    XCTAssertNil(device.outstandingCommand(0))
  }

  /// Power loss with one rendered-but-unreleased frame outstanding publishes
  /// its exact failure in FIFO order behind the already published rendered
  /// receipt. The command ringed behind the failed frame never executes and
  /// never produces a receipt: the lane is terminal for this epoch, so serial
  /// ordering makes every later submission definitively unexecuted rather
  /// than indeterminate. The executed frame stays visible for resource drain.
  func testPowerLossFailsOutstandingWorkInFifoOrderBehindRendered() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard let epoch = metalMachineNegotiate(ram, &device),
      metalMachineRegister(
        ram, &device, id: 19, base: surfaceBase, bytes: 4096,
        width: 4, height: 4, surface: true) == 1,
      var guest = metalMachineGuest(ram, epoch: epoch)
    else { return XCTFail("setup refused") }
    metalMachineWire(epoch: epoch, serial: 1, surface: 19, operation: .clear(0xff40_8020))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }
    XCTAssertTrue(
      metalMachinePump(ram, &device, beyond: 0),
      "hosted Metal lane did not publish its rendered receipt")
    metalMachineWire(epoch: epoch, serial: 2, surface: 19, operation: .clear(0xff11_2233))
      .withUnsafeBytes { XCTAssertEqual(guest.submitCommand($0), .written) }

    device.powerDown()

    var receipts: [MosaicReceipt] = []
    for _ in 0..<2 {
      var slot = [UInt8](repeating: 0, count: 64)
      XCTAssertEqual(
        slot.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }, .copied)
      receipts.append(try XCTUnwrap(MosaicReceipt(slotBytes: slot)))
    }
    XCTAssertEqual(receipts.map(\.phase), [.rendered, .failed])
    XCTAssertEqual(receipts.map(\.serial), [1, 1])
    XCTAssertEqual(receipts.map(\.epoch), [epoch, epoch])
    XCTAssertEqual(receipts.map(\.surface), [19, 19])
    var empty = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(
      empty.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }, .empty)
    XCTAssertEqual(device.interruptEdges(0), 2)
    XCTAssertEqual(device.outstandingCommand(0)?.serial, 1)
    metalMachineService(ram, &device)
    XCTAssertEqual(
      empty.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }, .empty)
    XCTAssertEqual(device.interruptEdges(0), 2)
    XCTAssertEqual(
      metalMachinePixels(ram, offset: 0x20_000, count: 16),
      [UInt32](repeating: 0xff40_8020, count: 16),
      "the frame that completed before power loss keeps its exact pixels and the ringed command never executed")
    var rig = ram
    XCTAssertEqual(
      device.access(
        .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 0), bytes: 4, value: 0,
        machine: &rig, memory: { base, count in ram.resolve(base, count) }),
      .fault)
  }

  /// An empty service pass is fixed-cost over the direct-indexed lanes: it
  /// does not scan transport, registration or completion history. Repeat it
  /// behind a bound Metal lane and reject growth across batches.
  func testEmptyServicePassCostDoesNotGrowAtScale() throws {
    let (_, harness) = try harness()
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard metalMachineNegotiate(ram, &device) != nil,
      metalMachineRegister(
        ram, &device, id: 19, base: surfaceBase, bytes: 4096,
        width: 4, height: 4, surface: true) == 1
    else { return XCTFail("setup refused") }

    let iterations = 4000
    let batch = 500
    var batchTimes: [UInt64] = []
    var start = metalMachineNanoseconds()
    for iteration in 0..<iterations {
      metalMachineService(ram, &device)
      if (iteration + 1) % batch == 0 {
        let end = metalMachineNanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(batchTimes.count, iterations / batch)
    if let first = batchTimes.first {
      for (index, time) in batchTimes.enumerated() where index > 0 {
        XCTAssertLessThanOrEqual(
          time, first * 3 + 1_000_000,
          "empty service batch \(index) cost \(time) grew past first batch \(first)")
      }
    }
  }
}
#endif
