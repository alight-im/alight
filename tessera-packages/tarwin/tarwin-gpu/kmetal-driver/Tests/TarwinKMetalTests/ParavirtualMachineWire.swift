import TarwinKMetal
import TarwinKMetalTvGpu
import TvGpuGuest
import XCTest

/// The machine memory map for the wire integration test: one fixed guest
/// RAM window of real memory, like the machine-service tests of the driver
/// package but driving the register file through the guest's own control
/// client rather than direct accesses.
private final class WireRig: TvGpuInterfaceMachine {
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
}

/// The hosting machine of the wire test: caller-owned lane storage, the
/// machine device placement-initialized into stable memory, and the access
/// entry points the guest-side MMIO bridge and doorbell hook call. Every
/// access is serialized by the test itself, as the machine contract
/// requires of its one owner.
private final class WireMachine {
  let rig: WireRig
  private let deviceMemory: UnsafeMutablePointer<TvGpuMachineDevice>
  private let slotsMemory: UnsafeMutablePointer<TvGpuMachineLaneSlot>
  private let objectsMemory: UnsafeMutableRawPointer
  private let scratchMemory: UnsafeMutableRawPointer
  private let cellsMemory: UnsafeMutableRawPointer
  private let lanesMemory: UnsafeMutablePointer<TvGpuInterfaceLaneSlot>
  private let imagesMemory: UnsafeMutablePointer<TvGpuInterfaceImageSlot>
  let laneCount = 1

  init?() {
    guard let rig = WireRig() else { return nil }
    self.rig = rig
    slotsMemory = UnsafeMutablePointer<TvGpuMachineLaneSlot>.allocate(capacity: laneCount)
    slotsMemory[0] = TvGpuMachineLaneSlot()
    objectsMemory = UnsafeMutableRawPointer.allocate(
      byteCount: TvGpuMachineDevice.laneObjectStride * laneCount, alignment: 16)
    scratchMemory = UnsafeMutableRawPointer.allocate(
      byteCount: TvGpuMachineDevice.laneScratchBytes * laneCount, alignment: 64)
    cellsMemory = UnsafeMutableRawPointer.allocate(byteCount: 8 * laneCount, alignment: 8)
    cellsMemory.initializeMemory(as: UInt8.self, repeating: 0, count: 8 * laneCount)
    lanesMemory = UnsafeMutablePointer<TvGpuInterfaceLaneSlot>.allocate(capacity: laneCount)
    imagesMemory = UnsafeMutablePointer<TvGpuInterfaceImageSlot>.allocate(capacity: laneCount * 4)
    lanesMemory[0] = TvGpuInterfaceLaneSlot()
    for index in 0..<(laneCount * 4) { imagesMemory[index] = TvGpuInterfaceImageSlot() }
    guard let interface = TvGpuDeviceInterface(
      device: 9, deviceEpoch: 3,
      features: TvGpuParavirtualFeature.validMask,
      maximumCommandCapacity: 256, maximumReceiptCapacity: 256,
      lanes: UnsafeMutableBufferPointer(start: lanesMemory, count: laneCount),
      images: UnsafeMutableBufferPointer(start: imagesMemory, count: laneCount * 4),
      imagesPerLane: 4)
    else {
      slotsMemory.deallocate()
      objectsMemory.deallocate()
      scratchMemory.deallocate()
      cellsMemory.deallocate()
      lanesMemory.deallocate()
      imagesMemory.deallocate()
      return nil
    }
    guard let device = TvGpuMachineDevice(
      interface: consume interface,
      compositor: testCompositor,
      adapter: testAdapter,
      pageBytes: 4096,
      slots: UnsafeMutableBufferPointer(start: slotsMemory, count: laneCount),
      objects: UnsafeMutableRawBufferPointer(
        start: objectsMemory, count: TvGpuMachineDevice.laneObjectStride * laneCount),
      scratch: UnsafeMutableRawBufferPointer(
        start: scratchMemory, count: TvGpuMachineDevice.laneScratchBytes * laneCount),
      cells: UnsafeMutableRawBufferPointer(start: cellsMemory, count: 8 * laneCount))
    else {
      slotsMemory.deallocate()
      objectsMemory.deallocate()
      scratchMemory.deallocate()
      cellsMemory.deallocate()
      lanesMemory.deallocate()
      imagesMemory.deallocate()
      return nil
    }
    deviceMemory = UnsafeMutablePointer<TvGpuMachineDevice>.allocate(capacity: 1)
    deviceMemory.initialize(to: consume device)
  }

  deinit {
    deviceMemory.deinitialize(count: 1)
    deviceMemory.deallocate()
    slotsMemory.deallocate()
    objectsMemory.deallocate()
    scratchMemory.deallocate()
    cellsMemory.deallocate()
    lanesMemory.deallocate()
    imagesMemory.deallocate()
  }

  func access(
    _ kind: TvGpuDoorbellAccess, offset: UInt64, bytes: Int, value: UInt64 = 0
  ) -> TvGpuMachineAccessOutcome {
    var rig = self.rig
    let memory: (UInt64, UInt64) -> UnsafeMutableRawBufferPointer? = { base, count in
      self.rig.span(base: base, count: count)
    }
    return deviceMemory.pointee.access(
      kind, offset: offset, bytes: bytes, value: value, machine: &rig, memory: memory)
  }

  func service(now: UInt64) {
    deviceMemory.pointee.service(now: now) { base, count in
      self.rig.span(base: base, count: count)
    }
  }

  func interruptEdges(lane: Int) -> UInt64 {
    deviceMemory.pointee.interruptEdges(lane)
  }

  func laneKind(_ lane: Int) -> TvGpuMachineLaneKind? {
    deviceMemory.pointee.laneKind(lane)
  }

  func outstandingCommand(_ lane: Int) -> MetalSurfaceCommand? {
    deviceMemory.pointee.outstandingCommand(lane)
  }

  func sample(
    lane: Int, by compositor: UInt64, command: MetalSurfaceCommand
  ) -> (grant: MosaicGrant, image: TvGpuSoftwareImage)? {
    deviceMemory.pointee.sample(lane: lane, by: compositor, command: command)
  }

  func holdForCopy(lane: Int) { deviceMemory.pointee.holdForCopy(lane: lane) }
  func endCopy(lane: Int) { deviceMemory.pointee.endCopy(lane: lane) }

  func publishRelease(
    lane: Int, by compositor: UInt64, epoch: UInt64, serial: UInt64
  ) -> TvGpuDeviceCompletionPoll {
    deviceMemory.pointee.publishRelease(lane: lane, by: compositor, epoch: epoch, serial: serial)
  }

  func pixel(offset: Int, index: Int) -> UInt32 {
    rig.memory.advanced(by: offset + index * 4).loadUnaligned(as: UInt32.self)
  }
}

/// The guest driver's control-page MMIO, bridged into the machine's access
/// path exactly as a mapped device region would be. A faulting access is a
/// failed access here, as the protocol states of a hosted implementation.
private struct WireMmio: TvGpuControlMmio {
  let machine: WireMachine

  mutating func loadControl32(offset: UInt64) -> UInt32? {
    guard case .load(let value) = machine.access(.load, offset: offset, bytes: 4)
    else { return nil }
    return UInt32(truncatingIfNeeded: value)
  }

  mutating func loadControl64(offset: UInt64) -> UInt64? {
    guard case .load(let value) = machine.access(.load, offset: offset, bytes: 8)
    else { return nil }
    return value
  }

  mutating func storeControl32(offset: UInt64, value: UInt32) -> Bool {
    machine.access(.store, offset: offset, bytes: 4, value: UInt64(value)) == .stored
  }

  mutating func storeControl64(offset: UInt64, value: UInt64) -> Bool {
    machine.access(.store, offset: offset, bytes: 8, value: value) == .stored
  }
}

/// The guest driver's doorbell edge, delivered as the trapped store the
/// granted mapping would make: one 32-bit store at the lane slot's base,
/// routed by the machine into the lane's doorbell page.
private struct WireDoorbell: TvGpuDoorbellHook {
  let machine: WireMachine
  let lane: Int

  mutating func ring() {
    _ = machine.access(
      .store, offset: TvGpuControlClient<WireMmio>.doorbellOffset(lane: lane), bytes: 4, value: 0)
  }
}

final class KMetalParavirtualMachineWireTests: XCTestCase {
  /// The W4 chain through the real wire: the guest driver probes and
  /// negotiates with its control client over exact-width MMIO, registers
  /// the lane's surface, and presents through the KMetal contract backend;
  /// the machine-hosted device binds the lane from those same wire events,
  /// executes the copied commands into readable pixels, and the compositor
  /// path verifies them before the distinct release reaches the client.
  func testKMetalPresentationThroughTheMachineWire() {
    guard let machine = WireMachine() else { return XCTFail("machine rejected") }
    let ram = machine.rig
    guard var client = TvGpuControlClient(probing: WireMmio(machine: machine)) else {
      return XCTFail("probe rejected")
    }
    XCTAssertEqual(client.probe.laneCount, 1)
    let commandRingBase = ram.ramBase + 0x1000
    let receiptRingBase = ram.ramBase + 0x8000
    guard
      let negotiation = client.negotiate(
        lane: 0, device: 9, client: testProcess, context: 44,
        commandCapacity: 64, receiptCapacity: 64,
        commandRingBase: commandRingBase, receiptRingBase: receiptRingBase)
    else { return XCTFail("negotiation refused") }
    // Negotiation alone binds nothing in the machine's composition.
    XCTAssertEqual(machine.laneKind(0), .empty)

    let surfaceBase = ram.ramBase + 0x20_000
    guard
      let grant = client.registerSurface(
        lane: 0, negotiation: negotiation, compositor: testCompositor, id: testSurface,
        base: surfaceBase, bytes: 4096, width: 4, height: 4)
    else { return XCTFail("surface registration refused") }
    // The registration access itself is what bound the lane.
    XCTAssertEqual(machine.laneKind(0), .service)

    guard
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64),
      let commandMemory = ram.span(base: commandRingBase, count: UInt64(commandBytes)),
      let receiptMemory = ram.span(base: receiptRingBase, count: UInt64(receiptBytes)),
      let endpoint = TvGpuGuestEndpoint.initialize(
        commandMemory: commandMemory, receiptMemory: receiptMemory, negotiation: negotiation)
    else { return XCTFail("endpoint rejected") }
    let commandScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 64)
    let receiptScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 64)
    commandScratch.baseAddress!.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    receiptScratch.baseAddress!.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    defer {
      commandScratch.deallocate()
      receiptScratch.deallocate()
    }
    guard
      let backend = KMetalTvGpuPresentation(
        grant: grant, endpoint: endpoint, commandScratch: commandScratch,
        receiptScratch: receiptScratch, doorbell: WireDoorbell(machine: machine, lane: 0)),
      let context = KMetalContext(
        process: testProcess, adapter: testAdapter, id: 44, epoch: negotiation.slotEpoch,
        operations: KMetalOperation.render)
    else { return XCTFail("backend rejected") }
    guard var queue = KMetalPresentationQueue(context: context, backend: backend)
    else { return XCTFail("queue rejected") }
    let textureSlots = UnsafeMutableBufferPointer<KMetalTextureSlot>.allocate(capacity: 4)
    textureSlots.initialize(repeating: KMetalTextureSlot())
    defer {
      textureSlots.deinitialize()
      textureSlots.deallocate()
    }
    guard var textures = KMetalTextureTable(slots: textureSlots) else { return XCTFail() }

    // Present one clear frame. Submission rings the trapped doorbell through
    // the machine's access path, and nothing executes before the device
    // service runs.
    let color: UInt32 = 0xff20_1040
    guard case .submitted(let frame) = queue.present(
      .clear(color), deadline: 20, now: 1, context: context, textures: &textures)
    else { return XCTFail("present refused") }
    XCTAssertEqual(machine.interruptEdges(lane: 0), 0)
    for index in 0..<16 {
      XCTAssertEqual(machine.pixel(offset: 0x20_000, index: index), 0)
    }

    machine.service(now: 2)
    // The device executed into the registered backing: every pixel is the
    // clear color.
    for index in 0..<16 {
      XCTAssertEqual(machine.pixel(offset: 0x20_000, index: index), color, "pixel \(index)")
    }
    // The completion interrupt edge advanced only with release publication,
    // and the client's poll reports exact GPU completion.
    XCTAssertEqual(machine.interruptEdges(lane: 0), 1)
    XCTAssertEqual(queue.poll(now: 3, textures: &textures), .gpuCompleted(frame, late: false))
    XCTAssertFalse(queue.drawableAvailable)

    // The host compositor samples through the machine service, copies and
    // releases; only then is the frame reusable.
    guard let command = machine.outstandingCommand(0) else {
      return XCTFail("no outstanding frame")
    }
    XCTAssertEqual(command.serial, frame.serial)
    guard let sampled = machine.sample(lane: 0, by: testCompositor, command: command) else {
      return XCTFail("sample refused")
    }
    XCTAssertEqual(sampled.grant.surface, testSurface)
    machine.holdForCopy(lane: 0)
    machine.endCopy(lane: 0)
    XCTAssertEqual(
      machine.publishRelease(
        lane: 0, by: testCompositor, epoch: negotiation.slotEpoch, serial: command.serial),
      .published)
    machine.service(now: 4)
    XCTAssertEqual(queue.poll(now: 5, textures: &textures), .released(frame))
    XCTAssertTrue(queue.drawableAvailable)
    XCTAssertNil(machine.outstandingCommand(0))
  }

  /// The control client refuses what the wire refuses: a second surface on
  /// one lane and a negotiation over memory the machine does not give the
  /// device never become work, and a lane reset through the client begins
  /// the machine's exact teardown.
  func testControlClientAndWireRefusalsAlign() {
    guard let machine = WireMachine() else { return XCTFail("machine rejected") }
    let ram = machine.rig
    guard var client = TvGpuControlClient(probing: WireMmio(machine: machine)) else {
      return XCTFail("probe rejected")
    }
    // Ring memory outside the machine's guest RAM refuses negotiation.
    XCTAssertNil(
      client.negotiate(
        lane: 0, device: 9, client: testProcess, context: 44,
        commandCapacity: 64, receiptCapacity: 64,
        commandRingBase: 0x1000, receiptRingBase: 0x8000))
    guard
      let negotiation = client.negotiate(
        lane: 0, device: 9, client: testProcess, context: 44,
        commandCapacity: 64, receiptCapacity: 64,
        commandRingBase: ram.ramBase + 0x1000, receiptRingBase: ram.ramBase + 0x8000),
      client.registerSurface(
        lane: 0, negotiation: negotiation, compositor: testCompositor, id: testSurface,
        base: ram.ramBase + 0x20_000, bytes: 4096, width: 4, height: 4) != nil
    else { return XCTFail("setup refused") }
    // One lane presents exactly one surface.
    XCTAssertFalse(
      client.registerImage(
        lane: 0, id: 23, base: ram.ramBase + 0x28_000, bytes: 4096, width: 4, height: 4,
        surface: true))
    // Reset through the client begins exact teardown; the machine's drain
    // evidence is still owed, so the lane is not idle.
    XCTAssertTrue(client.resetLane(0))
    machine.service(now: 2)
    XCTAssertEqual(client.laneStatus(0), .live)
  }
  /// Scale benchmark: the whole wire cycle (negotiated submission, trapped
  /// doorbell, device service, completion and release publication) repeated
  /// over thousands of frames on one lane stays at constant per-frame cost.
  func testMachineWirePresentationScale() {
    guard let machine = WireMachine() else { return XCTFail("machine rejected") }
    let ram = machine.rig
    guard var client = TvGpuControlClient(probing: WireMmio(machine: machine)) else {
      return XCTFail("probe rejected")
    }
    guard
      let negotiation = client.negotiate(
        lane: 0, device: 9, client: testProcess, context: 44,
        commandCapacity: 64, receiptCapacity: 64,
        commandRingBase: ram.ramBase + 0x1000, receiptRingBase: ram.ramBase + 0x8000),
      let grant = client.registerSurface(
        lane: 0, negotiation: negotiation, compositor: testCompositor, id: testSurface,
        base: ram.ramBase + 0x20_000, bytes: 4096, width: 4, height: 4),
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64),
      let commandMemory = ram.span(base: ram.ramBase + 0x1000, count: UInt64(commandBytes)),
      let receiptMemory = ram.span(base: ram.ramBase + 0x8000, count: UInt64(receiptBytes)),
      let endpoint = TvGpuGuestEndpoint.initialize(
        commandMemory: commandMemory, receiptMemory: receiptMemory, negotiation: negotiation)
    else { return XCTFail("setup rejected") }
    let commandScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 64)
    let receiptScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 64)
    commandScratch.baseAddress!.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    receiptScratch.baseAddress!.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    defer {
      commandScratch.deallocate()
      receiptScratch.deallocate()
    }
    guard
      let backend = KMetalTvGpuPresentation(
        grant: grant, endpoint: endpoint, commandScratch: commandScratch,
        receiptScratch: receiptScratch, doorbell: WireDoorbell(machine: machine, lane: 0)),
      let context = KMetalContext(
        process: testProcess, adapter: testAdapter, id: 44, epoch: negotiation.slotEpoch,
        operations: KMetalOperation.render),
      var queue = KMetalPresentationQueue(context: context, backend: backend)
    else { return XCTFail("backend rejected") }
    let textureSlots = UnsafeMutableBufferPointer<KMetalTextureSlot>.allocate(capacity: 4)
    textureSlots.initialize(repeating: KMetalTextureSlot())
    defer {
      textureSlots.deinitialize()
      textureSlots.deallocate()
    }
    guard var textures = KMetalTextureTable(slots: textureSlots) else { return XCTFail() }

    var now: UInt64 = 1
    var completed = 0
    let frames = 4_000
    var start = timespec()
    clock_gettime(CLOCK_MONOTONIC, &start)
    for _ in 0..<frames {
      guard case .submitted(let frame) = queue.present(
        .clear(0xff00_0000), deadline: now + 100, now: now, context: context, textures: &textures)
      else { return XCTFail("present refused") }
      machine.service(now: now + 1)
      guard case .gpuCompleted = queue.poll(now: now + 2, textures: &textures) else {
        return XCTFail("completion missing")
      }
      guard let command = machine.outstandingCommand(0),
        machine.sample(lane: 0, by: testCompositor, command: command) != nil
      else { return XCTFail("sample refused") }
      machine.holdForCopy(lane: 0)
      machine.endCopy(lane: 0)
      guard
        machine.publishRelease(
          lane: 0, by: testCompositor, epoch: negotiation.slotEpoch, serial: command.serial)
          == .published
      else { return XCTFail("release refused") }
      machine.service(now: now + 3)
      guard case .released = queue.poll(now: now + 4, textures: &textures) else {
        return XCTFail("release missing")
      }
      XCTAssertEqual(frame.serial, command.serial)
      completed += 1
      now += 10
    }
    var end = timespec()
    clock_gettime(CLOCK_MONOTONIC, &end)
    XCTAssertEqual(completed, frames)
    let nanos = (end.tv_sec - start.tv_sec) * 1_000_000_000 + (end.tv_nsec - start.tv_nsec)
    print("machine-wire frame cycles: \(frames) in \(nanos) ns (\(nanos / frames) ns/frame)")
  }

}
