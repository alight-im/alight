import Synchronization
import XCTest

@testable import TvGpuGuest


private struct CountingDoorbell: TvGpuDoorbellHook {
  var rings = 0
  mutating func ring() { rings += 1 }
}

private struct CountingInterrupt: TvGpuCompletionInterruptHook {
  var raises = 0
  mutating func raise() { raises += 1 }
}

final class TvGpuSoftwareDeviceTests: XCTestCase {
  private func allocation(_ bytes: Int) -> UnsafeMutableRawPointer {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
    return pointer
  }

  private func put(_ value: UInt64, bytes count: Int, at offset: Int, into output: inout [UInt8]) {
    for index in 0..<count {
      output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  private func blitWire(grant: MosaicGrant, serial: UInt64, image: UInt64) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 64)
    put(0x3153_4d54, bytes: 4, at: 0, into: &bytes)
    put(1, bytes: 2, at: 4, into: &bytes)
    put(2, bytes: 2, at: 6, into: &bytes)
    put(grant.epoch, bytes: 8, at: 8, into: &bytes)
    put(serial, bytes: 8, at: 16, into: &bytes)
    put(grant.surface, bytes: 8, at: 24, into: &bytes)
    put(image, bytes: 8, at: 32, into: &bytes)
    put(20, bytes: 8, at: 40, into: &bytes)
    put(UInt64(grant.width), bytes: 4, at: 52, into: &bytes)
    put(UInt64(grant.height), bytes: 4, at: 56, into: &bytes)
    return bytes
  }

  private struct RingFixture {
    let commandMemory: UnsafeMutableRawPointer
    let receiptMemory: UnsafeMutableRawPointer
    let surfaceMemory: UnsafeMutableRawPointer
    let commandScratch: UnsafeMutableRawPointer
    let receiptScratch: UnsafeMutableRawPointer
    let deviceCommandScratch: UnsafeMutableRawPointer
    let deviceCompletionScratch: UnsafeMutableRawPointer
    let commandBytes: Int
    let receiptBytes: Int

    static func make() -> RingFixture? {
      guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
        let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
      else { return nil }
      let fixture = RingFixture(
        commandMemory: allocate(commandBytes), receiptMemory: allocate(receiptBytes),
        surfaceMemory: allocate(4 * 4 * 4), commandScratch: allocate(64),
        receiptScratch: allocate(64), deviceCommandScratch: allocate(64),
        deviceCompletionScratch: allocate(64), commandBytes: commandBytes,
        receiptBytes: receiptBytes)
      return fixture

      func allocate(_ bytes: Int) -> UnsafeMutableRawPointer {
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
        pointer.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
        return pointer
      }
    }

    func deallocate() {
      commandMemory.deallocate()
      receiptMemory.deallocate()
      surfaceMemory.deallocate()
      commandScratch.deallocate()
      receiptScratch.deallocate()
      deviceCommandScratch.deallocate()
      deviceCompletionScratch.deallocate()
    }

    var commandBuffer: UnsafeMutableRawBufferPointer {
      UnsafeMutableRawBufferPointer(start: commandMemory, count: commandBytes)
    }
    var receiptBuffer: UnsafeMutableRawBufferPointer {
      UnsafeMutableRawBufferPointer(start: receiptMemory, count: receiptBytes)
    }
    var surfaceImage: TvGpuSoftwareImage? {
      TvGpuSoftwareImage(
        bytes: UnsafeMutableRawBufferPointer(start: surfaceMemory, count: 4 * 4 * 4),
        width: 4, height: 4)
    }
  }

  func testDeviceLaneExecutesRingCommandAndPublishesDistinctReceipts() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }
    guard var channel = TvGpuPresentationChannel(
      grant: grant, endpoint: guest,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.commandScratch, count: 64),
      receiptScratch: UnsafeMutableRawBufferPointer(start: fixture.receiptScratch, count: 64)),
      var lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64))
    else {
      XCTFail("channel or device lane rejected")
      return
    }
    var doorbell = CountingDoorbell()
    guard let command = channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff20_1040),
      canRead: { _ in false }, doorbell: &doorbell)
    else {
      XCTFail("present rejected")
      return
    }
    XCTAssertEqual(doorbell.rings, 1)

    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      lane.pollCommand(now: 1, resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(interrupt.raises, 0, "accepted work is not completion evidence")
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.submissions, 1)
    XCTAssertNil(lane.performanceCounters(performanceEntitled: false))
    for pixelIndex in 0..<16 {
      XCTAssertEqual(
        fixture.surfaceMemory.load(fromByteOffset: pixelIndex * 4, as: UInt8.self), 0x40)
      XCTAssertEqual(
        fixture.surfaceMemory.load(fromByteOffset: pixelIndex * 4 + 1, as: UInt8.self), 0x10)
      XCTAssertEqual(
        fixture.surfaceMemory.load(fromByteOffset: pixelIndex * 4 + 2, as: UInt8.self), 0x20)
      XCTAssertEqual(
        fixture.surfaceMemory.load(fromByteOffset: pixelIndex * 4 + 3, as: UInt8.self), 0xff)
    }
    XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
    XCTAssertEqual(interrupt.raises, 1)
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.completions, 1)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertFalse(channel.reusable)

    guard lane.sample(by: 9, command: command) != nil else {
      XCTFail("device lane did not expose the completed surface")
      return
    }
    lane.holdForCopy()
    lane.endCopy()
    XCTAssertEqual(
      lane.publishRelease(
        by: 9, epoch: grant.epoch, serial: command.serial, interrupt: &interrupt), .published)
    XCTAssertEqual(interrupt.raises, 2)
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.completions, 2)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertTrue(channel.reusable)
  }

  func testExpiredDeadlineFailsExplicitlyWithoutExecutingPixels() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }
    guard var channel = TvGpuPresentationChannel(
      grant: grant, endpoint: guest,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.commandScratch, count: 64),
      receiptScratch: UnsafeMutableRawBufferPointer(start: fixture.receiptScratch, count: 64)),
      var lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64))
    else {
      XCTFail("channel or device lane rejected")
      return
    }
    fixture.surfaceMemory.initializeMemory(as: UInt8.self, repeating: 0x7f, count: 4 * 4 * 4)
    var doorbell = CountingDoorbell()
    guard let command = channel.present(
      by: 5, epoch: 7, now: 1, deadline: 5, operation: .clear(0xff20_1040),
      canRead: { _ in false }, doorbell: &doorbell)
    else {
      XCTFail("unexpired frame rejected at presentation")
      return
    }
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      lane.pollCommand(now: 5, resolveRead: { _ in nil }, interrupt: &interrupt), .rejected,
      "a frame consumed at its deadline executed instead of failing explicitly")
    XCTAssertEqual(interrupt.raises, 1)
    XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .empty)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertTrue(channel.isRetired)
    XCTAssertEqual(channel.outstanding, command)
    XCTAssertEqual(lane.takeFaultReport()?.kind, .admissionFailure)
    for byte in 0..<(4 * 4 * 4) {
      XCTAssertEqual(
        fixture.surfaceMemory.load(fromByteOffset: byte, as: UInt8.self), 0x7f,
        "expired frame wrote pixel byte \(byte)")
    }
  }

  func testAdapterCountersAggregateLaneEventsWithoutBecomingContextState() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    let aggregatePointer = UnsafeMutablePointer<TvGpuAdapterCounters>.allocate(capacity: 1)
    aggregatePointer.initialize(to: TvGpuAdapterCounters(adapter: 31)!)
    defer {
      aggregatePointer.deinitialize(count: 1)
      aggregatePointer.deallocate()
    }
    XCTAssertNil(TvGpuAdapterCounters(adapter: 0))

    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }
    guard var channel = TvGpuPresentationChannel(
      grant: grant, endpoint: guest,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.commandScratch, count: 64),
      receiptScratch: UnsafeMutableRawBufferPointer(start: fixture.receiptScratch, count: 64)),
      var lane = TvGpuSoftwareDeviceLane(
        surface: surface, endpoint: device,
        identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
        commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
        completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64),
        adapterCounters: aggregatePointer)
    else {
      XCTFail("channel or adapter-attached device lane rejected")
      return
    }

    var doorbell = CountingDoorbell()
    guard let firstWireCommand = channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff20_1040),
      canRead: { _ in false }, doorbell: &doorbell)
    else {
      XCTFail("first present rejected")
      return
    }
    var interrupt = CountingInterrupt()
    XCTAssertEqual(lane.pollCommand(now: 1, resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    lane.holdForCopy()
    lane.endCopy()
    XCTAssertEqual(
      lane.publishRelease(
        by: 9, epoch: grant.epoch, serial: firstWireCommand.serial, interrupt: &interrupt), .published)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertTrue(channel.reusable)
    lane.recordPresentationLatency(nanoseconds: 7)

    guard channel.present(
      by: 5, epoch: 7, now: 2, deadline: 21, operation: .clear(0xff30_5060),
      canRead: { _ in false }, doorbell: &doorbell) != nil
    else {
      XCTFail("reused lane rejected its second frame")
      return
    }
    XCTAssertEqual(lane.pollCommand(now: 1, resolveRead: { _ in nil }, interrupt: &interrupt), .accepted)
    XCTAssertEqual(lane.revoke(kind: .reset, recoveryPossible: false, interrupt: &interrupt), .published)

    lane.recordReset()
    aggregatePointer.pointee.recordReset()
    aggregatePointer.pointee.recordPowerTransition()
    aggregatePointer.pointee.setMemoryPressure(bytes: 1234)
    XCTAssertNil(aggregatePointer.pointee.read(performanceEntitled: false))
    guard let aggregate = aggregatePointer.pointee.read(performanceEntitled: true) else {
      XCTFail("entitled adapter-wide counter read rejected")
      return
    }
    XCTAssertEqual(aggregate.adapter, 31)
    XCTAssertEqual(aggregate.submissions, 2)
    XCTAssertEqual(aggregate.completions, 3)
    XCTAssertEqual(aggregate.faults, 1)
    XCTAssertEqual(aggregate.resets, 1)
    XCTAssertEqual(aggregate.powerTransitions, 1)
    XCTAssertEqual(aggregate.memoryPressureBytes, 1234)
    XCTAssertEqual(aggregate.presentationLatencySamples, 1)
    XCTAssertEqual(aggregate.presentationLatencyNanosecondsTotal, 7)
    XCTAssertEqual(aggregate.presentationLatencyNanosecondsMaximum, 7)

    // Aggregation is additive cross-client evidence, not a replacement for
    // the lane's own exact context-isolated counters.
    let laneCounters = lane.performanceCounters(performanceEntitled: true)
    XCTAssertEqual(laneCounters?.submissions, 2)
    XCTAssertEqual(laneCounters?.resets, 1)
  }

  func testDeviceLaneRejectsCountersForAnotherAdapter() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    let aggregatePointer = UnsafeMutablePointer<TvGpuAdapterCounters>.allocate(capacity: 1)
    aggregatePointer.initialize(to: TvGpuAdapterCounters(adapter: 32)!)
    defer {
      aggregatePointer.deinitialize(count: 1)
      aggregatePointer.deallocate()
    }
    guard let device = TvGpuDeviceEndpoint(
      openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoint or surface rejected")
      return
    }
    if case .some = TvGpuSoftwareDeviceLane(
      surface: surface, endpoint: device,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64),
      adapterCounters: aggregatePointer)
    {
      XCTFail("a lane accepted another adapter's aggregate counter storage")
    }
  }

  func testDeviceLaneRetainsExactCompletionAcrossRingBackpressure() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      var device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }
    var submitLane = MetalPresentationLane(grant)
    guard let command = submitLane.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff00_0000),
      canRead: { _ in false },
      submit: { bytes in
        bytes.withUnsafeBytes { guest.submitCommand($0) } == .written ? .accepted : .notSubmitted
      })
    else {
      XCTFail("present rejected")
      return
    }

    // Fill all 64 completion slots before moving the endpoint into the lane.
    // The raw consumer below is the first consumer endpoint ever opened for
    // those positions, so draining them is a legitimate serialized ownership
    // transfer rather than a bypass of another consumer's position state.
    let filler = MosaicReceipt(.failed, command: command).slotBytes
    for _ in 0..<64 {
      XCTAssertEqual(filler.withUnsafeBytes { device.complete($0) }, .written)
    }
    XCTAssertEqual(filler.withUnsafeBytes { device.complete($0) }, .full)

    guard var lane = TvGpuSoftwareDeviceLane(
      surface: surface, endpoint: device,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64))
    else {
      XCTFail("device lane rejected")
      return
    }
    XCTAssertEqual(lane.pollCommand(now: 1) { _ in nil }, .accepted)
    var interrupt = CountingInterrupt()
    XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .pending)
    XCTAssertEqual(interrupt.raises, 0, "backpressured completion raised an early interrupt")
    XCTAssertEqual(lane.pendingCompletion, MosaicReceipt(.rendered, command: command))
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.completions, 0)

    guard var completionRing = TvGpuSpscRing(
      opening: fixture.receiptBuffer, capacity: 64,
      slotBytes: TvGpuTransportLayout.receiptSlotBytes, role: .consumer)
    else {
      XCTFail("raw completion ring rejected")
      return
    }
    let drain = UnsafeMutableRawBufferPointer(start: fixture.receiptScratch, count: 64)
    for _ in 0..<64 {
      XCTAssertEqual(completionRing.read(into: drain), .copied)
    }
    XCTAssertEqual(completionRing.read(into: drain), .empty)

    XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .published)
    XCTAssertEqual(interrupt.raises, 1)
    XCTAssertNil(lane.pendingCompletion)
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.completions, 1)
    XCTAssertEqual(completionRing.read(into: drain), .copied)
    let copied = (0..<64).map { drain.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied), MosaicReceipt(.rendered, command: command))
    XCTAssertEqual(completionRing.read(into: drain), .empty)
  }

  func testDeviceLaneQuarantinesUnparseableCommandAndFailsInadmissibleCommand() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }

    // Transport carries exact bytes without parsing them. Zero bytes pass
    // through the ring but are not a TMS1 command, so no exact failure
    // completion can be trusted; the lane quarantines instead.
    let zero = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(zero.withUnsafeBytes { guest.submitCommand($0) }, .written)
    guard var lane = TvGpuSoftwareDeviceLane(
      surface: surface, endpoint: device,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 41)!,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64))
    else {
      XCTFail("device lane rejected")
      return
    }
    XCTAssertEqual(lane.pollCommand(now: 1) { _ in nil }, .transportFault)
    XCTAssertTrue(lane.isQuarantined)
    XCTAssertNil(lane.pendingCompletion)
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.submissions, 1)
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.faults, 1)
    XCTAssertEqual(
      lane.takeFaultReport(),
      TvGpuFaultReport(
        scope: .queue, adapter: 31, context: 44, queue: 41,
        kind: .malformedCommand, addressClass: .none, recoveryPossible: false))
    XCTAssertNil(lane.takeFaultReport())

    // A parseable blit whose source object cannot resolve is not silently
    // dropped. The lane publishes exact terminal failure evidence for the
    // consumed frame and remains quarantined for resource drain.
    guard let second = RingFixture.make() else {
      XCTFail("second fixture rejected")
      return
    }
    defer { second.deallocate() }
    guard var guest2 = TvGpuGuestEndpoint.initialize(
      commandMemory: second.commandBuffer, receiptMemory: second.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let device2 = TvGpuDeviceEndpoint(
        openingCommandMemory: second.commandBuffer, receiptMemory: second.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant2 = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image2 = second.surfaceImage,
      let surface2 = TvGpuSoftwareSurface(grant: grant2, target: image2)
    else {
      XCTFail("second endpoints rejected")
      return
    }
    let wire = blitWire(grant: grant2, serial: 1, image: 77)
    XCTAssertEqual(wire.withUnsafeBytes { guest2.submitCommand($0) }, .written)
    guard var lane2 = TvGpuSoftwareDeviceLane(
      surface: surface2, endpoint: device2,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 42)!,
      commandScratch: UnsafeMutableRawBufferPointer(start: second.deviceCommandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: second.deviceCompletionScratch, count: 64))
    else {
      XCTFail("second device lane rejected")
      return
    }
    var failureInterrupt = CountingInterrupt()
    XCTAssertEqual(
      lane2.pollCommand(now: 1, resolveRead: { _ in nil }, interrupt: &failureInterrupt), .rejected)
    XCTAssertEqual(failureInterrupt.raises, 1, "published terminal failure did not raise the interrupt")
    XCTAssertTrue(lane2.isQuarantined)
    XCTAssertEqual(
      lane2.takeFaultReport(),
      TvGpuFaultReport(
        scope: .command, adapter: 31, context: 44, queue: 42, serial: 1,
        kind: .admissionFailure, addressClass: .none, recoveryPossible: false))
    XCTAssertEqual(lane2.performanceCounters(performanceEntitled: true)?.submissions, 1)
    XCTAssertEqual(lane2.performanceCounters(performanceEntitled: true)?.faults, 1)
    XCTAssertEqual(lane2.performanceCounters(performanceEntitled: true)?.completions, 1)
    let output = UnsafeMutableRawBufferPointer(start: second.receiptScratch, count: 64)
    XCTAssertEqual(guest2.pollReceipt(into: output), .copied)
    let copied = (0..<64).map { output.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied)?.phase, .failed)
    XCTAssertEqual(MosaicReceipt(slotBytes: copied)?.serial, 1)
  }
  func testAdmissionFaultAndFailureCompletionTransportFaultAreReportedInOrder() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }
    let wire = blitWire(grant: grant, serial: 1, image: 77)
    XCTAssertEqual(wire.withUnsafeBytes { guest.submitCommand($0) }, .written)

    // Fault-inject the completion producer position after publication but
    // before the device lane uses the endpoint. The exact inadmissible-command
    // fault must remain first; the failure publication's transport corruption
    // is the second and terminal report, never a retry loop.
    let completionProducer = fixture.receiptMemory.assumingMemoryBound(to: Atomic<UInt64>.self)
    completionProducer.pointee.store(.max, ordering: .relaxed)

    guard var lane = TvGpuSoftwareDeviceLane(
      surface: surface, endpoint: device,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 43)!,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64))
    else {
      XCTFail("device lane rejected")
      return
    }
    XCTAssertEqual(lane.pollCommand(now: 1) { _ in nil }, .rejected)
    XCTAssertTrue(lane.isQuarantined)
    XCTAssertEqual(
      lane.takeFaultReport(),
      TvGpuFaultReport(
        scope: .command, adapter: 31, context: 44, queue: 43, serial: 1,
        kind: .admissionFailure, addressClass: .none, recoveryPossible: false))
    XCTAssertEqual(
      lane.takeFaultReport(),
      TvGpuFaultReport(
        scope: .queue, adapter: 31, context: 44, queue: 43,
        kind: .transportCorruption, addressClass: .none, recoveryPossible: false))
    XCTAssertNil(lane.takeFaultReport())
    let counters = lane.performanceCounters(performanceEntitled: true)
    XCTAssertEqual(counters?.submissions, 1)
    XCTAssertEqual(counters?.faults, 2)
    XCTAssertEqual(counters?.completions, 0)
  }

  func testRevocationFailsRingSubmittedCommandOnceWithoutExecutingIt() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      let device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }
    var submitLane = MetalPresentationLane(grant)
    guard let command = submitLane.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff80_4020),
      canRead: { _ in false },
      submit: { bytes in
        bytes.withUnsafeBytes { guest.submitCommand($0) } == .written ? .accepted : .notSubmitted
      })
    else {
      XCTFail("present rejected")
      return
    }
    guard var lane = TvGpuSoftwareDeviceLane(
      surface: surface, endpoint: device,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 44)!,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64))
    else {
      XCTFail("device lane rejected")
      return
    }
    var interrupt = CountingInterrupt()
    XCTAssertEqual(
      lane.revoke(kind: .removal, recoveryPossible: true, interrupt: &interrupt), .published)
    XCTAssertEqual(interrupt.raises, 1)
    XCTAssertNil(lane.outstanding, "an unexecuted ring command has no device backing to drain")
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.submissions, 1)
    for pixelIndex in 0..<16 {
      XCTAssertEqual(
        fixture.surfaceMemory.load(fromByteOffset: pixelIndex * 4, as: UInt8.self), 0,
        "reset ownership transfer executed the command it was only supposed to fail")
    }
    XCTAssertEqual(
      lane.takeFaultReport(),
      TvGpuFaultReport(
        scope: .command, adapter: 31, context: 44, queue: 44, serial: command.serial,
        kind: .removal, addressClass: .none, recoveryPossible: true))
    let output = UnsafeMutableRawBufferPointer(start: fixture.receiptScratch, count: 64)
    XCTAssertEqual(guest.pollReceipt(into: output), .copied)
    let copied = (0..<64).map { output.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied), MosaicReceipt(.failed, command: command))
    XCTAssertEqual(lane.revoke(kind: .removal, recoveryPossible: true, interrupt: &interrupt), .empty)
    XCTAssertEqual(interrupt.raises, 1, "repeated revocation duplicated the timeline failure")
    XCTAssertEqual(guest.pollReceipt(into: output), .empty)
  }

  func testResetFailureFollowsBackpressuredRenderedCompletionInFIFOOrder() {
    guard let fixture = RingFixture.make() else {
      XCTFail("fixture rejected")
      return
    }
    defer { fixture.deallocate() }
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
      negotiation: tvGpuTestNegotiation()!),
      var device = TvGpuDeviceEndpoint(
        openingCommandMemory: fixture.commandBuffer, receiptMemory: fixture.receiptBuffer,
        negotiation: tvGpuTestNegotiation()!),
      let grant = MosaicGrant(
        client: 5, context: 44, compositor: 9, epoch: 7, surface: 19, width: 4, height: 4,
        chargedBytes: 4 * 4 * 4),
      let image = fixture.surfaceImage,
      let surface = TvGpuSoftwareSurface(grant: grant, target: image)
    else {
      XCTFail("endpoints rejected")
      return
    }
    var submitLane = MetalPresentationLane(grant)
    guard let command = submitLane.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff80_4020),
      canRead: { _ in false },
      submit: { bytes in
        bytes.withUnsafeBytes { guest.submitCommand($0) } == .written ? .accepted : .notSubmitted
      })
    else {
      XCTFail("present rejected")
      return
    }

    let filler = MosaicReceipt(.failed, command: command).slotBytes
    for _ in 0..<64 {
      XCTAssertEqual(filler.withUnsafeBytes { device.complete($0) }, .written)
    }
    guard var lane = TvGpuSoftwareDeviceLane(
      surface: surface, endpoint: device,
      identity: TvGpuLaneIdentity(adapter: 31, queue: 45)!,
      commandScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCommandScratch, count: 64),
      completionScratch: UnsafeMutableRawBufferPointer(start: fixture.deviceCompletionScratch, count: 64))
    else {
      XCTFail("device lane rejected")
      return
    }
    XCTAssertEqual(lane.pollCommand(now: 1) { _ in nil }, .accepted)
    var interrupt = CountingInterrupt()
    XCTAssertEqual(lane.pollRendered(interrupt: &interrupt), .pending)
    XCTAssertEqual(lane.pendingCompletion, MosaicReceipt(.rendered, command: command))
    XCTAssertEqual(
      lane.revoke(kind: .reset, recoveryPossible: false, interrupt: &interrupt), .pending)
    XCTAssertEqual(interrupt.raises, 0, "backpressured reset completion raised an early interrupt")
    XCTAssertEqual(lane.retainedCompletionCount, 2)

    guard var completionRing = TvGpuSpscRing(
      opening: fixture.receiptBuffer, capacity: 64,
      slotBytes: TvGpuTransportLayout.receiptSlotBytes, role: .consumer)
    else {
      XCTFail("raw completion ring rejected")
      return
    }
    let drain = UnsafeMutableRawBufferPointer(start: fixture.receiptScratch, count: 64)
    for _ in 0..<64 {
      XCTAssertEqual(completionRing.read(into: drain), .copied)
    }
    XCTAssertEqual(completionRing.read(into: drain), .empty)
    XCTAssertEqual(lane.flushPending(interrupt: &interrupt), .published)
    XCTAssertEqual(interrupt.raises, 1)
    XCTAssertEqual(lane.retainedCompletionCount, 1)
    XCTAssertEqual(completionRing.read(into: drain), .copied)
    var copied = (0..<64).map { drain.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied), MosaicReceipt(.rendered, command: command))

    XCTAssertEqual(lane.flushPending(interrupt: &interrupt), .published)
    XCTAssertEqual(interrupt.raises, 2)
    XCTAssertEqual(lane.retainedCompletionCount, 0)
    XCTAssertEqual(completionRing.read(into: drain), .copied)
    copied = (0..<64).map { drain.baseAddress!.load(fromByteOffset: $0, as: UInt8.self) }
    XCTAssertEqual(MosaicReceipt(slotBytes: copied), MosaicReceipt(.failed, command: command))
    XCTAssertEqual(completionRing.read(into: drain), .empty)
    XCTAssertEqual(lane.outstanding, command)
    XCTAssertEqual(lane.performanceCounters(performanceEntitled: true)?.completions, 2)
  }

}
