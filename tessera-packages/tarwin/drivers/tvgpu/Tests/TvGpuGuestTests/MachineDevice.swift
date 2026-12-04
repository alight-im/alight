import XCTest
@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The hosting machine for the whole-device service tests: one fixed guest
/// RAM window of real memory, answering both the register file's validation
/// and the service's exact-span resolution from it.
private final class MachineRig: TvGpuInterfaceMachine {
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

private func machinePut(_ n: UInt64, bytes width: Int, at offset: Int, into b: inout [UInt8]) {
  for i in 0..<width { b[offset + i] = UInt8(truncatingIfNeeded: n >> (8 * i)) }
}

private func machineClear(epoch: UInt64, serial: UInt64, surface: UInt64, color: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  machinePut(0x3153_4d54, bytes: 4, at: 0, into: &bytes)
  machinePut(1, bytes: 2, at: 4, into: &bytes)
  machinePut(1, bytes: 2, at: 6, into: &bytes)
  machinePut(epoch, bytes: 8, at: 8, into: &bytes)
  machinePut(serial, bytes: 8, at: 16, into: &bytes)
  machinePut(surface, bytes: 8, at: 24, into: &bytes)
  machinePut(1_000_000, bytes: 8, at: 40, into: &bytes)
  machinePut(UInt64(color), bytes: 4, at: 48, into: &bytes)
  machinePut(4, bytes: 4, at: 52, into: &bytes)
  machinePut(4, bytes: 4, at: 56, into: &bytes)
  return bytes
}

/// The machine-service test harness: the RAM window, the caller-owned lane
/// storage and the device built over them. `Harness` is a class so the
/// move-only device stays a local of the test while the storage it borrows
/// has a stable address.
private final class Harness {
  let ram: MachineRig
  let laneCount = 2
  let slotsMemory: UnsafeMutablePointer<TvGpuMachineLaneSlot>
  let objectsMemory: UnsafeMutableRawPointer
  let scratchMemory: UnsafeMutableRawPointer
  let cellsMemory: UnsafeMutableRawPointer
  let lanesMemory: UnsafeMutablePointer<TvGpuInterfaceLaneSlot>
  let imagesMemory: UnsafeMutablePointer<TvGpuInterfaceImageSlot>

  init?() {
    guard let ram = MachineRig() else { return nil }
    self.ram = ram
    slotsMemory = UnsafeMutablePointer<TvGpuMachineLaneSlot>.allocate(capacity: laneCount)
    for index in 0..<laneCount { slotsMemory[index] = TvGpuMachineLaneSlot() }
    objectsMemory = UnsafeMutableRawPointer.allocate(
      byteCount: TvGpuMachineDevice.laneObjectStride * laneCount, alignment: 16)
    scratchMemory = UnsafeMutableRawPointer.allocate(
      byteCount: TvGpuMachineDevice.laneScratchBytes * laneCount, alignment: 64)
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

  func makeDevice() -> TvGpuMachineDevice? {
    guard let interface = TvGpuDeviceInterface(
      device: 9, deviceEpoch: 3,
      features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 256, maximumReceiptCapacity: 256,
      lanes: UnsafeMutableBufferPointer(start: lanesMemory, count: laneCount),
      images: UnsafeMutableBufferPointer(start: imagesMemory, count: laneCount * 4),
      imagesPerLane: 4)
    else { return nil }
    return TvGpuMachineDevice(
      interface: consume interface,
      compositor: 9,
      adapter: 31,
      pageBytes: 4096,
      slots: UnsafeMutableBufferPointer(start: slotsMemory, count: laneCount),
      objects: UnsafeMutableRawBufferPointer(
        start: objectsMemory, count: TvGpuMachineDevice.laneObjectStride * laneCount),
      scratch: UnsafeMutableRawBufferPointer(
        start: scratchMemory, count: TvGpuMachineDevice.laneScratchBytes * laneCount),
      cells: UnsafeMutableRawBufferPointer(start: cellsMemory, count: 8 * laneCount))
  }
}

@discardableResult
private func store(
  _ ram: MachineRig, _ device: inout TvGpuMachineDevice, _ offset: UInt64, _ value: UInt64,
  bytes: Int = 4
) -> TvGpuMachineAccessOutcome {
  var rig = ram
  return device.access(
    .store, offset: offset, bytes: bytes, value: value, machine: &rig,
    memory: { base, count in ram.resolve(base, count) })
}

private func word(
  _ ram: MachineRig, _ device: inout TvGpuMachineDevice, _ offset: UInt64, bytes: Int = 4
) -> UInt64? {
  var rig = ram
  let outcome = device.access(
    .load, offset: offset, bytes: bytes, value: 0, machine: &rig,
    memory: { base, count in ram.resolve(base, count) })
  if case .load(let value) = outcome { return value }
  return nil
}

private func service(_ ram: MachineRig, _ device: inout TvGpuMachineDevice, now: UInt64 = 100) {
  device.service(now: now, memory: { base, count in ram.resolve(base, count) })
}

private func ringOffsets(lane: Int) -> (command: Int, receipt: Int) {
  (0x1000 + lane * 0x1_0000, 0x8000 + lane * 0x1_0000)
}

/// Write the lane's negotiation registers and evaluate. Answers the lane
/// epoch the wire reports, or nil when negotiation was refused.
private func negotiate(
  _ ram: MachineRig, _ device: inout TvGpuMachineDevice, lane: Int = 0,
  client: UInt64 = 7, context: UInt64 = 11
) -> UInt64? {
  let rings = ringOffsets(lane: lane)
  store(ram, &device, TvGpuDeviceInterface.laneSelectOffset, UInt64(lane))
  store(ram, &device, TvGpuDeviceInterface.reqFeaturesOffset, 0, bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.reqCommandCapacityOffset, 64)
  store(ram, &device, TvGpuDeviceInterface.reqReceiptCapacityOffset, 64)
  store(ram, &device, TvGpuDeviceInterface.reqClientOffset, client, bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.reqContextOffset, context, bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.commandRingBaseOffset, ram.ramBase + UInt64(rings.command), bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.receiptRingBaseOffset, ram.ramBase + UInt64(rings.receipt), bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.negotiateOffset, 1)
  guard word(ram, &device, TvGpuDeviceInterface.negotiateResultOffset) == 1 else { return nil }
  return word(ram, &device, TvGpuDeviceInterface.laneEpochOffset, bytes: 8)
}

/// Register an image or the lane's surface through the wire registers.
@discardableResult
private func register(
  _ ram: MachineRig, _ device: inout TvGpuMachineDevice, lane: Int = 0,
  id: UInt64, base: UInt64, bytes: UInt64, width: UInt32, height: UInt32,
  surface: Bool = false
) -> UInt64? {
  store(ram, &device, TvGpuDeviceInterface.laneSelectOffset, UInt64(lane))
  store(ram, &device, TvGpuDeviceInterface.regIdOffset, id, bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.regBaseOffset, base, bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.regBytesOffset, bytes, bytes: 8)
  store(ram, &device, TvGpuDeviceInterface.regWidthOffset, UInt64(width))
  store(ram, &device, TvGpuDeviceInterface.regHeightOffset, UInt64(height))
  store(ram, &device, TvGpuDeviceInterface.regSubmitOffset, surface ? 3 : 1)
  return word(ram, &device, TvGpuDeviceInterface.regResultOffset)
}

/// The guest endpoint of one negotiated lane, built from the wire facts
/// exactly as a guest driver would reconstruct them.
private func guest(
  _ ram: MachineRig, lane: Int = 0, client: UInt64 = 7, context: UInt64 = 11, epoch: UInt64
) -> TvGpuGuestEndpoint? {
  guard let negotiation = TvGpuQueueNegotiation.reconstruct(
    client: client, context: context, device: 9, slotEpoch: epoch,
    features: TvGpuParavirtualFeature.requiredProfile1,
    commandCapacity: 64, receiptCapacity: 64),
    let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
    let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
  else { return nil }
  let rings = ringOffsets(lane: lane)
  return TvGpuGuestEndpoint.initialize(
    commandMemory: ram.buffer(offset: rings.command, count: commandBytes),
    receiptMemory: ram.buffer(offset: rings.receipt, count: receiptBytes),
    negotiation: negotiation)
}

/// One doorbell store of the lane at its slot's in-page offset zero.
private func doorbell(
  _ ram: MachineRig, _ device: inout TvGpuMachineDevice, lane: Int = 0
) -> TvGpuMachineAccessOutcome {
  var rig = ram
  return device.access(
    .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: lane), bytes: 4, value: 0,
    machine: &rig, memory: { base, count in ram.resolve(base, count) })
}

private func pixels(_ ram: MachineRig, offset: Int, count: Int) -> [UInt32] {
  var result: [UInt32] = []
  for index in 0..<count {
    let base = offset + index * 4
    result.append(ram.memory.advanced(by: base).loadUnaligned(as: UInt32.self))
  }
  return result
}

final class TvGpuMachineDeviceTests: XCTestCase {

  /// Negotiation alone binds nothing; the surface registration through the
  /// wire is what makes the machine service build the lane, and a clear
  /// command then executes end to end: doorbell edge, execution into the
  /// registered backing, rendered receipt, interrupt edge, distinct
  /// compositor copy and release.
  func testSurfaceRegistrationBindsAndFrameExecutesThroughTheWire() {
    guard let harness = Harness(), var device = harness.makeDevice() else {
      return XCTFail("device rejected")
    }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard let epoch = negotiate(ram, &device) else { return XCTFail("negotiation refused") }
    XCTAssertEqual(device.laneKind(0), .empty)
    XCTAssertEqual(
      register(ram, &device, id: 19, base: surfaceBase, bytes: 4096, width: 4, height: 4,
        surface: true), 1)
    XCTAssertEqual(device.laneKind(0), .service)
    guard var guestEndpoint = guest(ram, epoch: epoch) else { return XCTFail("guest rejected") }
    let wire = machineClear(epoch: epoch, serial: 1, surface: 19, color: 0xff40_8020)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(guestEndpoint.submitCommand(bytes), .written)
    }
    XCTAssertEqual(doorbell(ram, &device), .stored)
    service(ram, &device, now: 100)
    // Every pixel of the surface is the clear color.
    XCTAssertEqual(
      pixels(ram, offset: 0x20_000, count: 16), [UInt32](repeating: 0xff40_8020, count: 16))
    // The interrupt edge count advanced only with release publication of a
    // completion.
    XCTAssertGreaterThan(device.interruptEdges(0), 0)
    guard let command = device.outstandingCommand(0) else {
      return XCTFail("no outstanding frame")
    }
    XCTAssertEqual(command.serial, 1)
    // The compositor path: sample, copy with holds, release distinctly.
    guard let sampled = device.sample(lane: 0, by: 9, command: command) else {
      return XCTFail("sample refused")
    }
    XCTAssertEqual(sampled.grant.surface, 19)
    device.holdForCopy(lane: 0)
    device.endCopy(lane: 0)
    XCTAssertEqual(device.publishRelease(lane: 0, by: 9, epoch: epoch, serial: 1), .published)
    service(ram, &device, now: 101)
    XCTAssertNil(device.outstandingCommand(0))
  }

  /// A command ringed before any surface registration exists is terminal
  /// pre-surface work: the machine service binds the failure lane, consumes
  /// exactly that command and publishes its failure without touching a
  /// pixel.
  func testCommandBeforeSurfaceFailsExactlyWithoutExecution() {
    guard let harness = Harness(), var device = harness.makeDevice() else {
      return XCTFail("device rejected")
    }
    let ram = harness.ram
    guard let epoch = negotiate(ram, &device) else { return XCTFail("negotiation refused") }
    guard var guestEndpoint = guest(ram, epoch: epoch) else { return XCTFail("guest rejected") }
    let wire = machineClear(epoch: epoch, serial: 1, surface: 19, color: 0xff40_8020)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(guestEndpoint.submitCommand(bytes), .written)
    }
    service(ram, &device, now: 100)
    XCTAssertEqual(device.laneKind(0), .preSurface)
    // No pixel anywhere in the would-be surface area changed.
    XCTAssertEqual(pixels(ram, offset: 0x20_000, count: 16), [UInt32](repeating: 0, count: 16))
    // A nonzero receipt producer position means the exact failure was
    // published into the guest's receipt ring.
    let receiptBase = ram.memory.advanced(by: ringOffsets(lane: 0).receipt)
    XCTAssertGreaterThan(receiptBase.assumingMemoryBound(to: UInt64.self).pointee, 0)
    XCTAssertGreaterThan(device.interruptEdges(0), 0)
  }

  /// A store outside the doorbell's granted bytes faults the access and
  /// quarantines the lane on the wire; loads of the trapped page fault even
  /// on a live lane before any violation.
  func testDoorbellViolationFaultsAndQuarantines() {
    guard let harness = Harness(), var device = harness.makeDevice() else {
      return XCTFail("device rejected")
    }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard negotiate(ram, &device) != nil,
      register(ram, &device, id: 19, base: surfaceBase, bytes: 4096, width: 4, height: 4,
        surface: true) == 1
    else { return XCTFail("setup refused") }
    var rig = ram
    let outcome = device.access(
      .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 0) + 4, bytes: 4, value: 0,
      machine: &rig, memory: { base, count in ram.resolve(base, count) })
    XCTAssertEqual(outcome, .fault)
    store(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
    XCTAssertEqual(word(ram, &device, TvGpuDeviceInterface.laneStatusOffset), 2)
    guard negotiate(ram, &device, lane: 1, client: 8, context: 12) != nil else {
      return XCTFail("second negotiation refused")
    }
    var rigTwo = ram
    let loadOutcome = device.access(
      .load, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 1), bytes: 4, value: 0,
      machine: &rigTwo, memory: { base, count in ram.resolve(base, count) })
    XCTAssertEqual(loadOutcome, .fault)
  }

  /// LANE_RESET begins exact teardown: the lane's ringed but unconsumed
  /// command fails without execution, doorbell accesses fault behind the
  /// closing page, and only the machine's positive drain evidence returns
  /// the lane to idle.
  func testResetGivesExactFailureAndDrainsToIdle() {
    guard let harness = Harness(), var device = harness.makeDevice() else {
      return XCTFail("device rejected")
    }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    guard let epoch = negotiate(ram, &device),
      register(ram, &device, id: 19, base: surfaceBase, bytes: 4096, width: 4, height: 4,
        surface: true) == 1
    else { return XCTFail("setup refused") }
    guard var guestEndpoint = guest(ram, epoch: epoch) else { return XCTFail("guest rejected") }
    let wire = machineClear(epoch: epoch, serial: 1, surface: 19, color: 0xff40_8020)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(guestEndpoint.submitCommand(bytes), .written)
    }
    store(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
    XCTAssertEqual(store(ram, &device, TvGpuDeviceInterface.laneResetOffset, 1), .stored)
    service(ram, &device, now: 100)
    XCTAssertEqual(pixels(ram, offset: 0x20_000, count: 16), [UInt32](repeating: 0, count: 16))
    // The lane still reports live while the drain is owed.
    XCTAssertEqual(word(ram, &device, TvGpuDeviceInterface.laneStatusOffset), 1)
    var rig = ram
    let outcome = device.access(
      .store, offset: TvGpuDeviceInterface.doorbellSlotBase(lane: 0), bytes: 4, value: 0,
      machine: &rig, memory: { base, count in ram.resolve(base, count) })
    XCTAssertEqual(outcome, .fault)
    device.teardownDrained(lane: 0)
    XCTAssertEqual(word(ram, &device, TvGpuDeviceInterface.laneStatusOffset), 0)
    XCTAssertEqual(device.laneKind(0), .empty)
  }

  /// A surface retired after its frame drained and re-registered under a
  /// new identity rebinds the same lane: execution resumes against the new
  /// backing.
  func testSurfaceRetireAndReregistrationRebinds() {
    guard let harness = Harness(), var device = harness.makeDevice() else {
      return XCTFail("device rejected")
    }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    let secondBase = ram.ramBase + 0x28_000
    guard let epoch = negotiate(ram, &device),
      register(ram, &device, id: 19, base: surfaceBase, bytes: 4096, width: 4, height: 4,
        surface: true) == 1
    else { return XCTFail("setup refused") }
    guard var guestEndpoint = guest(ram, epoch: epoch) else { return XCTFail("guest rejected") }
    let first = machineClear(epoch: epoch, serial: 1, surface: 19, color: 0xff40_8020)
    first.withUnsafeBytes { bytes in
      XCTAssertEqual(guestEndpoint.submitCommand(bytes), .written)
    }
    service(ram, &device, now: 100)
    guard let command = device.outstandingCommand(0) else {
      return XCTFail("no outstanding frame")
    }
    device.holdForCopy(lane: 0)
    device.endCopy(lane: 0)
    XCTAssertEqual(
      device.publishRelease(lane: 0, by: 9, epoch: epoch, serial: command.serial), .published)
    service(ram, &device, now: 101)
    store(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
    store(ram, &device, TvGpuDeviceInterface.regIdOffset, 19, bytes: 8)
    store(ram, &device, TvGpuDeviceInterface.regSubmitOffset, 2)
    XCTAssertEqual(word(ram, &device, TvGpuDeviceInterface.regResultOffset), 1)
    XCTAssertEqual(
      register(ram, &device, id: 23, base: secondBase, bytes: 4096, width: 4, height: 4,
        surface: true), 1)
    service(ram, &device, now: 102)
    let second = machineClear(epoch: epoch, serial: 2, surface: 23, color: 0xff11_2233)
    second.withUnsafeBytes { bytes in
      XCTAssertEqual(guestEndpoint.submitCommand(bytes), .written)
    }
    service(ram, &device, now: 103)
    XCTAssertEqual(
      pixels(ram, offset: 0x28_000, count: 16), [UInt32](repeating: 0xff11_2233, count: 16))
    XCTAssertEqual(device.laneKind(0), .service)
  }

  /// The wire identity registers answer through the machine service exactly
  /// as the register file defines them, and the region byte count follows
  /// the advertised lane count.
  func testIdentityAndRegionGeometry() {
    guard let harness = Harness(), var device = harness.makeDevice() else {
      return XCTFail("device rejected")
    }
    let ram = harness.ram
    XCTAssertEqual(
      word(ram, &device, TvGpuDeviceInterface.magicOffset), UInt64(TvGpuDeviceInterface.magic))
    XCTAssertEqual(word(ram, &device, TvGpuDeviceInterface.laneCountOffset), 2)
    XCTAssertEqual(
      device.regionBytes,
      TvGpuDeviceInterface.doorbellBase + 2 * TvGpuDeviceInterface.doorbellStride)
    XCTAssertEqual(device.interruptEdges(0), 0)
    XCTAssertEqual(device.interruptEdges(1), 0)
  }
}

final class TvGpuMachineDeviceScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Negotiate, bind, execute, reset and drain whole lanes repeatedly. The
  /// cost of a pass must not grow with the number of retired lanes behind
  /// the device.
  func testLaneLifecycleCostDoesNotGrow() {
    guard let harness = Harness() else { return XCTFail("harness rejected") }
    let ram = harness.ram
    let surfaceBase = ram.ramBase + 0x20_000
    // One device generation per round would waste the wire's fresh epochs;
    // lanes reset and re-negotiate on the same generation instead.
    guard var device = harness.makeDevice() else { return XCTFail("device rejected") }
    func round() -> Bool {
      guard let epoch = negotiate(ram, &device),
        register(ram, &device, id: 19, base: surfaceBase, bytes: 4096, width: 4, height: 4,
          surface: true) == 1,
        var guestEndpoint = guest(ram, epoch: epoch)
      else { return false }
      let wire = machineClear(epoch: epoch, serial: 1, surface: 19, color: 0xff40_8020)
      var written = false
      wire.withUnsafeBytes { bytes in written = guestEndpoint.submitCommand(bytes) == .written }
      guard written else { return false }
      service(ram, &device, now: 100)
      store(ram, &device, TvGpuDeviceInterface.laneSelectOffset, 0)
      store(ram, &device, TvGpuDeviceInterface.laneResetOffset, 1)
      service(ram, &device, now: 101)
      device.teardownDrained(lane: 0)
      return word(ram, &device, TvGpuDeviceInterface.laneStatusOffset) == 0
    }
    for _ in 0..<16 {
      XCTAssertTrue(round())
    }
    func measure(_ iterations: Int) -> UInt64 {
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        XCTAssertTrue(round())
      }
      return (Self.nanoseconds() - start) / UInt64(iterations)
    }
    let first = measure(64)
    let second = measure(64)
    // Generous constant for shared machines: cost growth with history
    // would be multiplicative, not noise.
    XCTAssertLessThan(second, first * 4 + 100_000)
  }
}
