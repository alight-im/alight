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
}
