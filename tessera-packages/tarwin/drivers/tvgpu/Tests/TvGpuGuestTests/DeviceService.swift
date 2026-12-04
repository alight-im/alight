import XCTest

@testable import TvGpuGuest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct ServiceInterrupt: TvGpuCompletionInterruptHook {
  var raises = 0
  mutating func raise() { raises += 1 }
}

private struct ServiceFixture {
  let commandMemory: UnsafeMutableRawPointer
  let receiptMemory: UnsafeMutableRawPointer
  let surfaceMemory: UnsafeMutableRawPointer
  let commandScratch: UnsafeMutableRawPointer
  let completionScratch: UnsafeMutableRawPointer
  let guestScratch: UnsafeMutableRawPointer
  let commandBytes: Int
  let receiptBytes: Int

  static func make() -> ServiceFixture? {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else { return nil }
    func allocate(_ bytes: Int) -> UnsafeMutableRawPointer {
      let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
      pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
      return pointer
    }
    return ServiceFixture(
      commandMemory: allocate(commandBytes), receiptMemory: allocate(receiptBytes),
      surfaceMemory: allocate(64), commandScratch: allocate(64), completionScratch: allocate(64),
      guestScratch: allocate(64), commandBytes: commandBytes, receiptBytes: receiptBytes)
  }

  func deallocate() {
    commandMemory.deallocate()
    receiptMemory.deallocate()
    surfaceMemory.deallocate()
    commandScratch.deallocate()
    completionScratch.deallocate()
    guestScratch.deallocate()
  }

  var commands: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: commandMemory, count: commandBytes)
  }
  var receipts: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: receiptMemory, count: receiptBytes)
  }
}

private func put(_ value: UInt64, bytes count: Int, at offset: Int, into output: inout [UInt8]) {
  for index in 0..<count {
    output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private func clearWire(grant: MosaicGrant, serial: UInt64, color: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 64)
  put(0x3153_4d54, bytes: 4, at: 0, into: &bytes)
  put(1, bytes: 2, at: 4, into: &bytes)
  put(1, bytes: 2, at: 6, into: &bytes)
  put(grant.epoch, bytes: 8, at: 8, into: &bytes)
  put(serial, bytes: 8, at: 16, into: &bytes)
  put(grant.surface, bytes: 8, at: 24, into: &bytes)
  put(20, bytes: 8, at: 40, into: &bytes)
  put(UInt64(color), bytes: 4, at: 48, into: &bytes)
  put(UInt64(grant.width), bytes: 4, at: 52, into: &bytes)
  put(UInt64(grant.height), bytes: 4, at: 56, into: &bytes)
  return bytes
}

private struct ServiceHarness: ~Copyable {
  var guest: TvGpuGuestEndpoint
  var service: TvGpuDeviceServiceLane<ServiceInterrupt>
  let grant: MosaicGrant

  init?(_ fixture: ServiceFixture) {
    guard let negotiation = tvGpuTestNegotiation(),
      let guest = TvGpuGuestEndpoint.initialize(
        commandMemory: fixture.commands, receiptMemory: fixture.receipts,
        negotiation: negotiation),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commands, receiptMemory: fixture.receipts,
        negotiation: negotiation),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 64),
      let image = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: fixture.surfaceMemory, count: 64),
        width: 4, height: 4),
      let surface = TvGpuSoftwareSurface(grant: grant, target: image),
      let lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: UnsafeMutableRawBufferPointer(start: fixture.commandScratch, count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(start: fixture.completionScratch, count: 64)),
      let page = TvGpuDoorbellPage(negotiation: negotiation, pageBytes: 4096),
      let service = TvGpuDeviceServiceLane(
        doorbell: page, lane: lane, interrupt: ServiceInterrupt())
    else { return nil }
    self.guest = consume guest
    self.service = consume service
    self.grant = grant
  }
}

final class TvGpuDeviceServiceTests: XCTestCase {
  func testDoorbellEdgeExecutesAndCompletionReleaseRaiseInOrder() {
    guard let fixture = ServiceFixture.make() else { return XCTFail("fixture rejected") }
    defer { fixture.deallocate() }
    guard var harness = ServiceHarness(fixture) else { return XCTFail("lane rejected") }
    let wire = clearWire(grant: harness.grant, serial: 1, color: 0xff20_1040)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(harness.guest.submitCommand(bytes), .written)
    }
    XCTAssertEqual(harness.service.accessDoorbell(.store, offset: 0, bytes: 4), .edge)
    let first = harness.service.service(now: 1) { _ in nil }
    XCTAssertTrue(first.consumedEdge)
    XCTAssertEqual(first.command, .accepted)
    XCTAssertEqual(first.completion, .published)
    XCTAssertEqual(harness.service.withInterrupt { $0.raises }, 1)
    XCTAssertEqual(
      Array(UnsafeBufferPointer(start: fixture.surfaceMemory.assumingMemoryBound(to: UInt8.self), count: 4)),
      [0x40, 0x10, 0x20, 0xff])

    let receipt = UnsafeMutableRawBufferPointer(start: fixture.guestScratch, count: 64)
    XCTAssertEqual(harness.guest.pollReceipt(into: receipt), .copied)
    let copied = (0..<64).map { receipt.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied)?.phase, .rendered)
    guard let command = harness.service.outstanding else { return XCTFail("frame was not outstanding") }
    XCTAssertNotNil(harness.service.sample(by: 9, command: command))
    harness.service.holdForCopy()
    harness.service.endCopy()
    XCTAssertEqual(harness.service.publishRelease(by: 9, epoch: harness.grant.epoch, serial: 1), .published)
    XCTAssertEqual(harness.service.withInterrupt { $0.raises }, 2)
    XCTAssertEqual(harness.guest.pollReceipt(into: receipt), .copied)
    let release = (0..<64).map { receipt.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: release)?.phase, .released)
    XCTAssertNil(harness.service.outstanding)
  }

  func testInvalidDoorbellStoreQuarantinesLaneAndFailsRingedCommandExactly() {
    guard let fixture = ServiceFixture.make() else { return XCTFail("fixture rejected") }
    defer { fixture.deallocate() }
    guard var harness = ServiceHarness(fixture) else { return XCTFail("lane rejected") }
    let wire = clearWire(grant: harness.grant, serial: 7, color: 0xff00_0000)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(harness.guest.submitCommand(bytes), .written)
    }
    XCTAssertEqual(harness.service.accessDoorbell(.store, offset: 4, bytes: 4), .violation)
    XCTAssertFalse(harness.service.doorbellOpen)
    XCTAssertTrue(harness.service.isQuarantined)
    XCTAssertEqual(harness.service.accessDoorbell(.store, offset: 0, bytes: 4), .fault)
    XCTAssertEqual(harness.service.accessDoorbell(.load, offset: 0, bytes: 4), .fault)
    XCTAssertEqual(harness.service.withInterrupt { $0.raises }, 1)
    let receipt = UnsafeMutableRawBufferPointer(start: fixture.guestScratch, count: 64)
    XCTAssertEqual(harness.guest.pollReceipt(into: receipt), .copied)
    let copied = (0..<64).map { receipt.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied)?.phase, .failed)
    XCTAssertEqual(MosaicReceipt(slotBytes: copied)?.serial, 7)
    guard let report = harness.service.withLane({ $0.takeFaultReport() }) else {
      return XCTFail("doorbell protocol violation produced no fault report")
    }
    XCTAssertEqual(report.kind, .transportCorruption)
    XCTAssertEqual(report.scope, .command)
    XCTAssertEqual(report.serial, 7)
  }

  func testPowerDownStopsDoorbellAndFailsRingedCommandExactly() {
    guard let fixture = ServiceFixture.make() else { return XCTFail("fixture rejected") }
    defer { fixture.deallocate() }
    guard var harness = ServiceHarness(fixture) else { return XCTFail("lane rejected") }
    let wire = clearWire(grant: harness.grant, serial: 11, color: 0xff00_00ff)
    wire.withUnsafeBytes { bytes in
      XCTAssertEqual(harness.guest.submitCommand(bytes), .written)
    }

    XCTAssertEqual(harness.service.powerDown(recoveryPossible: true), .published)
    XCTAssertEqual(harness.service.powerDown(recoveryPossible: true), .empty)
    XCTAssertFalse(harness.service.doorbellOpen)
    XCTAssertTrue(harness.service.isQuarantined)
    XCTAssertEqual(harness.service.accessDoorbell(.store, offset: 0, bytes: 4), .fault)
    XCTAssertEqual(harness.service.withInterrupt { $0.raises }, 1)

    let receipt = UnsafeMutableRawBufferPointer(start: fixture.guestScratch, count: 64)
    XCTAssertEqual(harness.guest.pollReceipt(into: receipt), .copied)
    let copied = (0..<64).map { receipt.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied)?.phase, .failed)
    XCTAssertEqual(MosaicReceipt(slotBytes: copied)?.serial, 11)
    XCTAssertEqual(harness.service.service(now: 20) { _ in nil }.command, .empty)
    XCTAssertEqual(harness.guest.pollReceipt(into: receipt), .empty)

    guard let report = harness.service.withLane({ $0.takeFaultReport() }) else {
      return XCTFail("power loss produced no fault report")
    }
    XCTAssertEqual(report.kind, .powerLoss)
    XCTAssertEqual(report.scope, .command)
    XCTAssertEqual(report.serial, 11)
    XCTAssertTrue(report.recoveryPossible)
    XCTAssertEqual(
      harness.service.withLane({ $0.performanceCounters(performanceEntitled: true)?.powerTransitions }),
      1)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// A service pass runs on every doorbell and completion edge. With no new
  /// ring evidence it must remain a fixed-state check, not a scan of the
  /// lane's transport history.
  func testServicePassCostDoesNotGrowAtScale() {
    guard let fixture = ServiceFixture.make() else { return XCTFail("fixture rejected") }
    defer { fixture.deallocate() }
    guard var harness = ServiceHarness(fixture) else { return XCTFail("lane rejected") }
    let iterations = 200_000
    let batch = 25_000
    var batchTimes: [UInt64] = []
    var emptyPasses = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let poll = harness.service.service(now: 0) { _ in nil }
      if !poll.consumedEdge, poll.command == .empty, poll.completion == .empty {
        emptyPasses &+= 1
      }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(emptyPasses, iterations)
    let half = batchTimes.count / 2
    guard let first = batchTimes[..<half].min(), let second = batchTimes[half...].min()
    else { return XCTFail("benchmark produced no comparable batches") }
    print("tvgpu device-service empty-pass batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "device-service pass minimum batch cost grew from \(first) to \(second) ns")
  }

  func testDoorbellAndLaneOfDifferentNegotiationsDoNotCompose() {
    guard let fixture = ServiceFixture.make() else { return XCTFail("fixture rejected") }
    defer { fixture.deallocate() }
    guard let negotiation = tvGpuTestNegotiation(),
      let device = TvGpuDeviceEndpoint.initialize(
        commandMemory: fixture.commands, receiptMemory: fixture.receipts,
        negotiation: negotiation),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 64),
      let image = TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: fixture.surfaceMemory, count: 64),
        width: 4, height: 4),
      let surface = TvGpuSoftwareSurface(grant: grant, target: image),
      let lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: UnsafeMutableRawBufferPointer(start: fixture.commandScratch, count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(start: fixture.completionScratch, count: 64)),
      let other = tvGpuTestNegotiation(client: 6),
      let page = TvGpuDoorbellPage(negotiation: other, pageBytes: 4096)
    else { return XCTFail("fixture lane rejected") }
    if let _ = TvGpuDeviceServiceLane(doorbell: page, lane: lane, interrupt: ServiceInterrupt()) {
      XCTFail("a doorbell from another negotiation composed with the lane")
    }
  }
}
