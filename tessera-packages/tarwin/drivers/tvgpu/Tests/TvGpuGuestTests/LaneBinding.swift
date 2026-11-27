import XCTest
@testable import TvGpuGuest

private struct BindingInterrupt: TvGpuCompletionInterruptHook {
  var raises = 0
  mutating func raise() { raises += 1 }
}

private final class BindingRam {
  let ramBase: UInt64 = 0x1_0000_0000
  let bytes = 0x30_000
  let memory: UnsafeMutableRawPointer

  init?() {
    memory = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
  }

  deinit { memory.deallocate() }

  func span(base: UInt64, count: UInt64) -> UnsafeMutableRawBufferPointer? {
    guard base >= ramBase, base - ramBase <= UInt64(bytes),
      count <= UInt64(bytes) - (base - ramBase), count <= UInt64(Int.max)
    else { return nil }
    return UnsafeMutableRawBufferPointer(
      start: memory.advanced(by: Int(base - ramBase)), count: Int(count))
  }

  func buffer(offset: Int, count: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: memory.advanced(by: offset), count: count)
  }
}

private func put(_ n: UInt64, bytes width: Int, at offset: Int, into b: inout [UInt8]) {
  for i in 0..<width { b[offset + i] = UInt8(truncatingIfNeeded: n >> (8 * i)) }
}

private func bindingClear(grant: MosaicGrant, serial: UInt64, color: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  put(0x3153_4d54, bytes: 4, at: 0, into: &bytes)
  put(1, bytes: 2, at: 4, into: &bytes)
  put(1, bytes: 2, at: 6, into: &bytes)
  put(grant.epoch, bytes: 8, at: 8, into: &bytes)
  put(serial, bytes: 8, at: 16, into: &bytes)
  put(grant.surface, bytes: 8, at: 24, into: &bytes)
  put(100, bytes: 8, at: 40, into: &bytes)
  put(UInt64(color), bytes: 4, at: 48, into: &bytes)
  put(UInt64(grant.width), bytes: 4, at: 52, into: &bytes)
  put(UInt64(grant.height), bytes: 4, at: 56, into: &bytes)
  return bytes
}

final class TvGpuDeviceLaneBindingTests: XCTestCase {
  private struct Opened: ~Copyable {
    let ram: BindingRam
    var guest: TvGpuGuestEndpoint
    var service: TvGpuDeviceServiceLane<BindingInterrupt>
    let surface: TvGpuInterfaceImage
  }

  private struct OpenedPreSurface: ~Copyable {
    let ram: BindingRam
    var guest: TvGpuGuestEndpoint
    var service: TvGpuPreSurfaceServiceLane<BindingInterrupt>
  }

  private func open(surfaceOffset: Int = 0x10_000, surfaceBytes: UInt64 = 4096) -> Opened? {
    guard let ram = BindingRam(), let negotiation = tvGpuTestNegotiation(),
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: negotiation.receiptCapacity)
    else { return nil }
    let commandBase = ram.ramBase + 0x1000
    let receiptBase = ram.ramBase + 0x8000
    let commandMemory = ram.buffer(offset: 0x1000, count: commandBytes)
    let receiptMemory = ram.buffer(offset: 0x8000, count: receiptBytes)
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: negotiation)
    else { return nil }
    let surface = TvGpuInterfaceImage(
      id: 19, base: ram.ramBase + UInt64(surfaceOffset), bytes: surfaceBytes,
      width: 4, height: 4)
    let commandScratch = ram.memory.advanced(by: 0x28_000)
    let completionScratch = ram.memory.advanced(by: 0x28_040)
    guard let service = TvGpuDeviceLaneBinding.openServiceLane(
      negotiation: negotiation,
      commandRingBase: commandBase,
      receiptRingBase: receiptBase,
      surface: surface,
      compositor: 9,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 1)!,
      pageBytes: 4096,
      commandScratch: UnsafeMutableRawBufferPointer(start: commandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: completionScratch, count: 64),
      interrupt: BindingInterrupt(),
      memory: { base, count in ram.span(base: base, count: count) })
    else { return nil }
    return Opened(ram: ram, guest: consume guest, service: consume service, surface: surface)
  }

  private func openPreSurface(wire: [UInt8], extraWire: [UInt8]? = nil) -> OpenedPreSurface? {
    guard let ram = BindingRam(), let negotiation = tvGpuTestNegotiation(),
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: negotiation.receiptCapacity)
    else { return nil }
    let commandBase = ram.ramBase + 0x1000
    let receiptBase = ram.ramBase + 0x8000
    let commandMemory = ram.buffer(offset: 0x1000, count: commandBytes)
    let receiptMemory = ram.buffer(offset: 0x8000, count: receiptBytes)
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: negotiation)
    else { return nil }
    var wrote = TvGpuRingWrite.malformed
    wire.withUnsafeBytes { bytes in wrote = guest.submitCommand(bytes) }
    guard wrote == .written else { return nil }
    if let extraWire {
      extraWire.withUnsafeBytes { bytes in wrote = guest.submitCommand(bytes) }
      guard wrote == .written else { return nil }
    }
    let commandScratch = ram.memory.advanced(by: 0x28_000)
    let completionScratch = ram.memory.advanced(by: 0x28_040)
    guard let service = TvGpuDeviceLaneBinding.openPreSurfaceServiceLane(
      negotiation: negotiation,
      commandRingBase: commandBase,
      receiptRingBase: receiptBase,
      pageBytes: 4096,
      commandScratch: UnsafeMutableRawBufferPointer(start: commandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: completionScratch, count: 64),
      interrupt: BindingInterrupt(),
      memory: { base, count in ram.span(base: base, count: count) })
    else { return nil }
    return OpenedPreSurface(ram: ram, guest: consume guest, service: consume service)
  }

  private func preSurfaceGrant(surface: UInt64 = 19) -> MosaicGrant? {
    MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: surface,
      width: 4, height: 4, chargedBytes: 4096)
  }

  func testPreSurfaceCommandIsFailedExactlyWithoutExecution() {
    guard let grant = preSurfaceGrant() else { return XCTFail("grant rejected") }
    let wire = bindingClear(grant: grant, serial: 31, color: 0xff20_1040)
    guard var opened = openPreSurface(wire: wire) else {
      return XCTFail("pre-surface binding rejected canonical ring work")
    }
    _ = opened.service.accessDoorbell(.store, offset: 0, bytes: 4)
    let poll = opened.service.service()
    XCTAssertTrue(poll.consumedEdge)
    XCTAssertEqual(poll.command, .rejected)
    XCTAssertEqual(poll.completion, .published)
    XCTAssertTrue(opened.service.isQuarantined)
    XCTAssertEqual(opened.service.withInterrupt { $0.raises }, 1)

    var receiptBytes = [UInt8](repeating: 0, count: 64)
    let read = receiptBytes.withUnsafeMutableBytes { opened.guest.pollReceipt(into: $0) }
    XCTAssertEqual(read, .copied)
    let receipt = receiptBytes.withUnsafeBytes { MosaicReceipt(slotBuffer: $0) }
    XCTAssertEqual(receipt?.phase, .failed)
    XCTAssertEqual(receipt?.epoch, grant.epoch)
    XCTAssertEqual(receipt?.serial, 31)
    XCTAssertEqual(receipt?.surface, grant.surface)
    XCTAssertEqual(opened.service.service().command, .empty)
  }

  func testPreSurfaceCommandWithAWrongLaneEpochIsTransportCorruption() {
    guard let grant = preSurfaceGrant() else { return XCTFail("grant rejected") }
    var wire = bindingClear(grant: grant, serial: 35, color: 0xff20_1040)
    put(9, bytes: 8, at: 8, into: &wire)
    guard var opened = openPreSurface(wire: wire) else {
      return XCTFail("pre-surface binding rejected ring work")
    }
    let poll = opened.service.service()
    XCTAssertEqual(poll.command, .transportFault)
    XCTAssertEqual(poll.completion, .transportFault)
    var receiptBytes = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(
      receiptBytes.withUnsafeMutableBytes { opened.guest.pollReceipt(into: $0) }, .empty)
  }

  func testPreSurfaceDoorbellViolationStillFailsTheRingedCommandExactly() {
    guard let grant = preSurfaceGrant() else { return XCTFail("grant rejected") }
    let wire = bindingClear(grant: grant, serial: 37, color: 0xff20_1040)
    guard var opened = openPreSurface(wire: wire) else {
      return XCTFail("pre-surface binding rejected ring work")
    }
    XCTAssertEqual(opened.service.accessDoorbell(.store, offset: 4, bytes: 4), .violation)
    XCTAssertTrue(opened.service.isQuarantined)
    XCTAssertEqual(opened.service.pendingCompletion, nil)
    XCTAssertEqual(opened.service.withInterrupt { $0.raises }, 1)
    var receiptBytes = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(
      receiptBytes.withUnsafeMutableBytes { opened.guest.pollReceipt(into: $0) }, .copied)
    let receipt = receiptBytes.withUnsafeBytes { MosaicReceipt(slotBuffer: $0) }
    XCTAssertEqual(receipt?.phase, .failed)
    XCTAssertEqual(receipt?.serial, 37)
  }

  func testMalformedPreSurfaceBytesAreTransportCorruptionWithoutAReceipt() {
    guard var opened = openPreSurface(wire: [UInt8](repeating: 0, count: 64)) else {
      return XCTFail("pre-surface binding rejected ring work")
    }
    let poll = opened.service.service()
    XCTAssertEqual(poll.command, .transportFault)
    XCTAssertEqual(poll.completion, .transportFault)
    XCTAssertTrue(opened.service.isQuarantined)
    XCTAssertEqual(opened.service.withInterrupt { $0.raises }, 0)
    var receiptBytes = [UInt8](repeating: 0, count: 64)
    let read = receiptBytes.withUnsafeMutableBytes { opened.guest.pollReceipt(into: $0) }
    XCTAssertEqual(read, .empty)
  }

  func testPreSurfaceFailureConsumesOnlyTheFirstCommand() {
    guard let grant = preSurfaceGrant() else { return XCTFail("grant rejected") }
    let first = bindingClear(grant: grant, serial: 41, color: 0xff00_00ff)
    let second = bindingClear(grant: grant, serial: 42, color: 0xff00_ff00)
    guard var opened = openPreSurface(wire: first, extraWire: second) else {
      return XCTFail("pre-surface binding rejected two commands")
    }
    XCTAssertEqual(opened.service.service().command, .rejected)
    XCTAssertTrue(opened.service.isQuarantined)
    XCTAssertEqual(opened.service.service().command, .empty)
    var receiptBytes = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(
      receiptBytes.withUnsafeMutableBytes { opened.guest.pollReceipt(into: $0) }, .copied)
    XCTAssertEqual(
      receiptBytes.withUnsafeMutableBytes { opened.guest.pollReceipt(into: $0) }, .empty)
  }

  func testPreSurfaceRevokeFailsARingedCommandWithoutExecutingIt() {
    guard let grant = preSurfaceGrant() else { return XCTFail("grant rejected") }
    let wire = bindingClear(grant: grant, serial: 51, color: 0xff00_00ff)
    guard var opened = openPreSurface(wire: wire) else {
      return XCTFail("pre-surface binding rejected ring work")
    }
    XCTAssertEqual(opened.service.revoke(), .published)
    XCTAssertFalse(opened.service.doorbellOpen)
    XCTAssertEqual(opened.service.withInterrupt { $0.raises }, 1)
    var receiptBytes = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(
      receiptBytes.withUnsafeMutableBytes { opened.guest.pollReceipt(into: $0) }, .copied)
    let receipt = receiptBytes.withUnsafeBytes { MosaicReceipt(slotBuffer: $0) }
    XCTAssertEqual(receipt?.serial, 51)
  }

  func testBindingOpensExactRegisteredMemoryAndPresents() {
    guard var opened = open() else { return XCTFail("binding rejected exact memory") }
    let ram = opened.ram
    XCTAssertEqual(opened.service.negotiation.client, 5)
    XCTAssertEqual(opened.service.negotiation.context, 44)
    XCTAssertTrue(opened.service.doorbellOpen)
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
      width: 4, height: 4, chargedBytes: 4096)
    else { return XCTFail("grant rejected") }
    let wire = bindingClear(grant: grant, serial: 1, color: 0xff20_1040)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(opened.guest.submitCommand(bytes), .written)
    }
    XCTAssertEqual(opened.service.accessDoorbell(.store, offset: 0, bytes: 4), .edge)
    let poll = opened.service.service(now: 1) { _ in nil }
    XCTAssertTrue(poll.consumedEdge)
    XCTAssertEqual(poll.command, .accepted)
    XCTAssertEqual(poll.completion, .published)
    XCTAssertEqual(opened.service.withInterrupt { $0.raises }, 1)
    let pixels = ram.memory.advanced(by: 0x10_000).assumingMemoryBound(to: UInt8.self)
    XCTAssertEqual(Array(UnsafeBufferPointer(start: pixels, count: 4)), [0x40, 0x10, 0x20, 0xff])
  }

  func testBindingRefusesAliasedOrMissingMemoryBeforeOpening() {
    guard let negotiation = tvGpuTestNegotiation(), let ram = BindingRam(),
      let commandBytes = TvGpuTransportLayout.commandBytes(capacity: negotiation.commandCapacity),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: negotiation.receiptCapacity)
    else { return XCTFail("fixture rejected") }
    let commandBase = ram.ramBase + 0x1000
    let receiptBase = ram.ramBase + 0x8000
    let commandScratch = ram.memory.advanced(by: 0x28_000)
    let completionScratch = ram.memory.advanced(by: 0x28_040)
    // A surface overlapping the command ring is ownership corruption even
    // when the resolver can answer both spans.
    let aliased = TvGpuInterfaceImage(
      id: 19, base: commandBase, bytes: 4096, width: 4, height: 4)
    if case .some = TvGpuDeviceLaneBinding.openServiceLane(
      negotiation: negotiation,
      commandRingBase: commandBase,
      receiptRingBase: receiptBase,
      surface: aliased,
      compositor: 9,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 1)!,
      pageBytes: 4096,
      commandScratch: UnsafeMutableRawBufferPointer(start: commandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: completionScratch, count: 64),
      interrupt: BindingInterrupt(),
      memory: { base, count in ram.span(base: base, count: count) }) {
      XCTFail("aliased surface memory opened")
    }

    let surface = TvGpuInterfaceImage(
      id: 19, base: ram.ramBase + 0x10_000, bytes: 4096, width: 4, height: 4)
    if case .some = TvGpuDeviceLaneBinding.openServiceLane(
      negotiation: negotiation,
      commandRingBase: commandBase,
      receiptRingBase: receiptBase,
      surface: surface,
      compositor: 9,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 1)!,
      pageBytes: 4096,
      commandScratch: UnsafeMutableRawBufferPointer(start: commandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: completionScratch, count: 64),
      interrupt: BindingInterrupt(),
      memory: { base, count in
        base == surface.base ? nil : ram.span(base: base, count: count)
      }) {
      XCTFail("missing surface memory opened")
    }
    let aliasedCounters = ram.memory.advanced(by: 0x1000)
      .assumingMemoryBound(to: TvGpuAdapterCounters.self)
    if case .some = TvGpuDeviceLaneBinding.openServiceLane(
      negotiation: negotiation,
      commandRingBase: commandBase,
      receiptRingBase: receiptBase,
      surface: surface,
      compositor: 9,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 1)!,
      pageBytes: 4096,
      commandScratch: UnsafeMutableRawBufferPointer(start: commandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: completionScratch, count: 64),
      adapterCounters: aliasedCounters,
      interrupt: BindingInterrupt(),
      memory: { base, count in ram.span(base: base, count: count) })
    {
      XCTFail("adapter counters overlapping ring memory opened")
    }

    if var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: ram.buffer(offset: 0x1000, count: commandBytes),
      receiptMemory: ram.buffer(offset: 0x8000, count: receiptBytes),
      negotiation: negotiation)
    {
      [UInt8](repeating: 0, count: 64).withUnsafeBytes { bytes in
        XCTAssertEqual(guest.submitCommand(bytes), .written)
      }
      if case .some = TvGpuDeviceLaneBinding.openServiceLane(
        negotiation: negotiation,
        commandRingBase: commandBase,
        receiptRingBase: receiptBase,
        surface: surface,
        compositor: 9,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 1)!,
        pageBytes: 4096,
        commandScratch: UnsafeMutableRawBufferPointer(start: commandScratch, count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(start: completionScratch, count: 64),
        interrupt: BindingInterrupt(),
        memory: { base, count in ram.span(base: base, count: count) })
      {
        XCTFail("a lane with pre-surface ring work opened as a fresh surface binding")
      }
    } else {
      XCTFail("guest endpoint rejected fresh rings")
    }
    XCTAssertGreaterThan(commandBytes, 0)
    XCTAssertGreaterThan(receiptBytes, 0)
  }

  func testRegisteredBackingMayBeLargerThanTheLinearImage() {
    guard var opened = open(surfaceBytes: 8192) else { return XCTFail("binding rejected") }
    let ram = opened.ram
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
      width: 4, height: 4, chargedBytes: 8192)
    else { return XCTFail("grant rejected") }
    let wire = bindingClear(grant: grant, serial: 1, color: 0xff00_00ff)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(opened.guest.submitCommand(bytes), .written)
    }
    _ = opened.service.accessDoorbell(.store, offset: 0, bytes: 4)
    XCTAssertEqual(opened.service.service(now: 1) { _ in nil }.completion, .published)
    // Only the tightly packed image bytes are pixels; the registered backing
    // beyond them is transport-owned padding, not a second image row.
    let pixels = ram.memory.advanced(by: 0x10_000).assumingMemoryBound(to: UInt8.self)
    XCTAssertEqual(Array(UnsafeBufferPointer(start: pixels, count: 4)), [0xff, 0, 0, 0xff])
    XCTAssertEqual(ram.memory.advanced(by: 0x10_000 + 64).assumingMemoryBound(to: UInt8.self).pointee, 0)
  }

  private func rebind(
    _ opened: inout Opened, id: UInt64, offset: UInt64, width: UInt32, height: UInt32
  ) -> Bool {
    let ram = opened.ram
    let registration = TvGpuInterfaceImage(
      id: id, base: ram.ramBase + offset, bytes: 4096, width: width, height: height)
    return TvGpuDeviceLaneBinding.rebindServiceLane(
      &opened.service, surface: registration, compositor: 9,
      commandScratch: UnsafeMutableRawBufferPointer(
        start: ram.memory.advanced(by: 0x28_000), count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(
        start: ram.memory.advanced(by: 0x28_040), count: 64),
      memory: { base, count in ram.span(base: base, count: count) })
  }

  func testSurfaceRebindKeepsTheLaneAndUsesTheFreshRegistration() {
    guard var opened = open() else { return XCTFail("binding rejected") }
    let ram = opened.ram
    XCTAssertTrue(rebind(&opened, id: 23, offset: 0x18_000, width: 2, height: 2))
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 4096)
    else { return XCTFail("grant rejected") }
    let wire = bindingClear(grant: grant, serial: 1, color: 0xff80_4000)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(opened.guest.submitCommand(bytes), .written)
    }
    _ = opened.service.accessDoorbell(.store, offset: 0, bytes: 4)
    let poll = opened.service.service(now: 1) { _ in nil }
    XCTAssertEqual(poll.command, .accepted)
    XCTAssertEqual(poll.completion, .published)
    let fresh = ram.memory.advanced(by: 0x18_000).assumingMemoryBound(to: UInt8.self)
    XCTAssertEqual(Array(UnsafeBufferPointer(start: fresh, count: 4)), [0, 0x40, 0x80, 0xff])
    XCTAssertEqual(ram.memory.advanced(by: 0x10_000).assumingMemoryBound(to: UInt8.self).pointee, 0)
    XCTAssertTrue(opened.service.doorbellOpen)
  }

  func testSurfaceRebindRefusesADifferentCompositor() {
    guard var opened = open() else { return XCTFail("binding rejected") }
    let ram = opened.ram
    let registration = TvGpuInterfaceImage(
      id: 23, base: ram.ramBase + 0x18_000, bytes: 4096, width: 2, height: 2)
    XCTAssertFalse(
      TvGpuDeviceLaneBinding.rebindServiceLane(
        &opened.service, surface: registration, compositor: 10,
        commandScratch: UnsafeMutableRawBufferPointer(
          start: ram.memory.advanced(by: 0x28_000), count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(
          start: ram.memory.advanced(by: 0x28_040), count: 64),
        memory: { base, count in ram.span(base: base, count: count) }))
    XCTAssertTrue(rebind(&opened, id: 23, offset: 0x18_000, width: 2, height: 2))
  }

  func testSurfaceRebindIsRefusedWhileOldFrameEvidenceIsRetained() {
    guard var opened = open() else { return XCTFail("binding rejected") }
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
      width: 4, height: 4, chargedBytes: 4096)
    else { return XCTFail("grant rejected") }
    let wire = bindingClear(grant: grant, serial: 1, color: 0xff00_00ff)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(opened.guest.submitCommand(bytes), .written)
    }
    _ = opened.service.accessDoorbell(.store, offset: 0, bytes: 4)
    XCTAssertEqual(opened.service.service(now: 1) { _ in nil }.completion, .published)
    XCTAssertNotNil(opened.service.outstanding)
    XCTAssertFalse(rebind(&opened, id: 23, offset: 0x18_000, width: 2, height: 2))

    let command = opened.service.outstanding
    XCTAssertNotNil(command)
    if let command {
      XCTAssertNotNil(opened.service.sample(by: 9, command: command))
    }
    opened.service.holdForCopy()
    opened.service.endCopy()
    XCTAssertEqual(
      opened.service.publishRelease(by: 9, epoch: grant.epoch, serial: 1), .published)
    XCTAssertNil(opened.service.outstanding)
    XCTAssertTrue(rebind(&opened, id: 23, offset: 0x18_000, width: 2, height: 2))
  }

  func testSurfaceRebindDoesNotRestartSerialOrdering() {
    guard var opened = open() else { return XCTFail("binding rejected") }
    XCTAssertTrue(rebind(&opened, id: 23, offset: 0x18_000, width: 2, height: 2))
    guard let grant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 4096)
    else { return XCTFail("grant rejected") }
    let first = bindingClear(grant: grant, serial: 7, color: 0xff00_00ff)
    first.withUnsafeBytes { bytes in
      XCTAssertEqual(opened.guest.submitCommand(bytes), .written)
    }
    _ = opened.service.accessDoorbell(.store, offset: 0, bytes: 4)
    XCTAssertEqual(opened.service.service(now: 1) { _ in nil }.command, .accepted)
    XCTAssertEqual(
      opened.service.publishRelease(by: 9, epoch: grant.epoch, serial: 7), .published)
    XCTAssertTrue(rebind(&opened, id: 24, offset: 0x20_000, width: 2, height: 2))

    guard let secondGrant = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 24,
      width: 2, height: 2, chargedBytes: 4096)
    else { return XCTFail("grant rejected") }
    let regressed = bindingClear(grant: secondGrant, serial: 7, color: 0xff00_00ff)
    regressed.withUnsafeBytes { bytes in
      XCTAssertEqual(opened.guest.submitCommand(bytes), .written)
    }
    _ = opened.service.accessDoorbell(.store, offset: 0, bytes: 4)
    let poll = opened.service.service(now: 2) { _ in nil }
    XCTAssertEqual(poll.command, .rejected)
    XCTAssertTrue(opened.service.isQuarantined)
  }
}
