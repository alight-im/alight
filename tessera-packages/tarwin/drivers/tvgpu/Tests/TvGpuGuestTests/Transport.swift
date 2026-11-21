import Synchronization
import XCTest

@testable import TvGpuGuest


private struct RecordingDoorbell: TvGpuDoorbellHook {
  let producer: UnsafePointer<Atomic<UInt64>>
  var rings = 0
  var positions = [UInt64]()
  mutating func ring() {
    rings += 1
    positions.append(producer.pointee.load(ordering: .acquiring))
  }
}

private struct RecordingInterrupt: TvGpuCompletionInterruptHook {
  let producer: UnsafePointer<Atomic<UInt64>>
  var raises = 0
  var positions = [UInt64]()
  mutating func raise() {
    raises += 1
    positions.append(producer.pointee.load(ordering: .acquiring))
  }
}

final class TvGpuTransportTests: XCTestCase {
  private func memory(
    _ bytes: Int, _ body: (UnsafeMutableRawBufferPointer) -> Void
  ) {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    defer { pointer.deallocate() }
    body(UnsafeMutableRawBufferPointer(start: pointer, count: bytes))
  }

  func testEndpointPairCarriesCommandsAndReceiptsInOppositeDirections() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    memory(commandBytes) { commandMemory in
      memory(receiptBytes) { receiptMemory in
        guard var guest = TvGpuGuestEndpoint.initialize(
          commandMemory: commandMemory, receiptMemory: receiptMemory,
          commandCapacity: 64, receiptCapacity: 64),
          var device = TvGpuDeviceEndpoint(
            openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
            commandCapacity: 64, receiptCapacity: 64)
        else {
          XCTFail("valid paired transport rejected")
          return
        }

        let grant = MosaicGrant(
          client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
          width: 64, height: 48, chargedBytes: 64 * 48 * 4)!
        var lane = MetalPresentationLane(grant)
        let command = lane.present(
          by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff00_0080),
          canRead: { _ in false }
        ) { bytes in
          bytes.withUnsafeBytes { guest.submitCommand($0) } == .written ? .accepted : .notSubmitted
        }
        XCTAssertEqual(command?.serial, 1)

        var wire = [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(wire.withUnsafeMutableBytes { device.pollCommand(into: $0) }, .copied)
        XCTAssertEqual(MetalSurfaceCommand(bytes: wire, grant: grant), command)
        XCTAssertEqual(wire.withUnsafeMutableBytes { device.pollCommand(into: $0) }, .empty)

        let receipt = MosaicReceipt(.rendered, command: command!).slotBytes
        XCTAssertEqual(receipt.withUnsafeBytes { device.complete($0) }, .written)
        var receiptCopy = [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(receiptCopy.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }, .copied)
        XCTAssertEqual(receiptCopy, receipt)
        XCTAssertTrue(receiptCopy.withUnsafeBytes { lane.completeSlot($0) })
        XCTAssertEqual(receiptCopy.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }, .empty)
      }
    }
  }

  func testEndpointGeometryAndDirectionalCapacitiesAreExact() {
    XCTAssertEqual(TvGpuTransportLayout.commandBytes(capacity: 64), 4224)
    XCTAssertEqual(TvGpuTransportLayout.receiptBytes(capacity: 64), 4224)
    XCTAssertNil(TvGpuTransportLayout.commandBytes(capacity: 3))
    XCTAssertNil(TvGpuTransportLayout.receiptBytes(capacity: 32))
    XCTAssertNil(TvGpuTransportLayout.receiptBytes(capacity: 131_072))

    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    memory(commandBytes) { commandMemory in
      memory(receiptBytes) { receiptMemory in
        if case .some = TvGpuGuestEndpoint.initialize(
          commandMemory: commandMemory, receiptMemory: receiptMemory,
          commandCapacity: 3, receiptCapacity: 64)
        { XCTFail("non-power-of-two command capacity accepted") }
        if case .some = TvGpuGuestEndpoint.initialize(
          commandMemory: commandMemory, receiptMemory: receiptMemory,
          commandCapacity: 64, receiptCapacity: 32)
        { XCTFail("undersized Ember receipt capacity accepted") }
        guard var device = TvGpuDeviceEndpoint.initialize(
          commandMemory: commandMemory, receiptMemory: receiptMemory,
          commandCapacity: 64, receiptCapacity: 64),
          var guest = TvGpuGuestEndpoint(
            openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
            commandCapacity: 64, receiptCapacity: 64)
        else {
          XCTFail("valid paired transport rejected")
          return
        }
        var emptyCommand = [UInt8](repeating: 0, count: 64)
        var emptyReceipt = [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(emptyCommand.withUnsafeMutableBytes { device.pollCommand(into: $0) }, .empty)
        XCTAssertEqual(emptyReceipt.withUnsafeMutableBytes { guest.pollReceipt(into: $0) }, .empty)
        XCTAssertEqual(emptyCommand, [UInt8](repeating: 0, count: 64))
        XCTAssertEqual(emptyReceipt, [UInt8](repeating: 0, count: 64))
      }
    }
  }

  func testOverlappingRingStorageIsRejectedWhileDisjointSubrangesShareOneAllocation() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64),
      commandBytes == receiptBytes
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    memory(commandBytes + receiptBytes) { storage in
      guard let base = storage.baseAddress else { return XCTFail() }
      let commands = UnsafeMutableRawBufferPointer(start: base, count: commandBytes)
      let disjointReceipts = UnsafeMutableRawBufferPointer(
        start: base.advanced(by: commandBytes), count: receiptBytes)
      guard TvGpuGuestEndpoint.initialize(
        commandMemory: commands, receiptMemory: disjointReceipts,
        commandCapacity: 64, receiptCapacity: 64) != nil,
        TvGpuDeviceEndpoint(
          openingCommandMemory: commands, receiptMemory: disjointReceipts,
          commandCapacity: 64, receiptCapacity: 64) != nil
      else {
        XCTFail("disjoint command/completion subranges rejected")
        return
      }

      // One trailing command-control byte overlaps the first receipt-control
      // byte in this arrangement. Either direction may be the overlapping one;
      // both endpoint constructors must reject before treating it as a queue.
      let overlappingReceipts = UnsafeMutableRawBufferPointer(
        start: base.advanced(by: commandBytes - 64), count: receiptBytes)
      if case .some = TvGpuGuestEndpoint.initialize(
        commandMemory: commands, receiptMemory: overlappingReceipts,
        commandCapacity: 64, receiptCapacity: 64)
      { XCTFail("overlapping initialized rings accepted") }
      if case .some = TvGpuDeviceEndpoint(
        openingCommandMemory: commands, receiptMemory: overlappingReceipts,
        commandCapacity: 64, receiptCapacity: 64)
      { XCTFail("overlapping opened rings accepted") }
      if case .some = TvGpuGuestEndpoint.initialize(
        commandMemory: commands, receiptMemory: commands,
        commandCapacity: 64, receiptCapacity: 64)
      { XCTFail("identical ring storage accepted") }
    }
  }

  func testNotificationEdgesFollowOnlySuccessfulReleasePublication() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    memory(commandBytes) { commandMemory in
      memory(receiptBytes) { receiptMemory in
        guard var guest = TvGpuGuestEndpoint.initialize(
          commandMemory: commandMemory, receiptMemory: receiptMemory,
          commandCapacity: 64, receiptCapacity: 64),
          var device = TvGpuDeviceEndpoint(
            openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
            commandCapacity: 64, receiptCapacity: 64),
          let commandBase = commandMemory.baseAddress,
          let receiptBase = receiptMemory.baseAddress
        else {
          XCTFail("valid paired transport rejected")
          return
        }
        var doorbell = RecordingDoorbell(
          producer: UnsafePointer(commandBase.assumingMemoryBound(to: Atomic<UInt64>.self)))
        var interrupt = RecordingInterrupt(
          producer: UnsafePointer(receiptBase.assumingMemoryBound(to: Atomic<UInt64>.self)))
        let slot = [UInt8](repeating: 1, count: 64)
        XCTAssertEqual(
          slot.withUnsafeBytes { guest.submitCommand($0, doorbell: &doorbell) }, .written)
        XCTAssertEqual(doorbell.rings, 1)
        XCTAssertEqual(doorbell.positions, [1], "doorbell fired before command publication")
        for _ in 1..<64 {
          XCTAssertEqual(slot.withUnsafeBytes { guest.submitCommand($0) }, .written)
        }
        XCTAssertEqual(
          slot.withUnsafeBytes { guest.submitCommand($0, doorbell: &doorbell) }, .full)
        XCTAssertEqual(doorbell.rings, 1, "full command ring produced a doorbell edge")
        XCTAssertEqual(doorbell.positions, [1])
        commandBase.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(63, ordering: .relaxed)
        XCTAssertEqual(
          slot.withUnsafeBytes { guest.submitCommand($0, doorbell: &doorbell) }, .violation)
        XCTAssertEqual(doorbell.rings, 1, "corrupt command positions produced a doorbell edge")

        XCTAssertEqual(
          slot.withUnsafeBytes { device.complete($0, interrupt: &interrupt) }, .written)
        XCTAssertEqual(interrupt.raises, 1)
        XCTAssertEqual(interrupt.positions, [1], "interrupt fired before completion publication")
        for _ in 1..<64 {
          XCTAssertEqual(slot.withUnsafeBytes { device.complete($0) }, .written)
        }
        XCTAssertEqual(
          slot.withUnsafeBytes { device.complete($0, interrupt: &interrupt) }, .full)
        XCTAssertEqual(interrupt.raises, 1, "full completion ring produced an interrupt")
        XCTAssertEqual(interrupt.positions, [1])
        receiptBase.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.store(63, ordering: .relaxed)
        XCTAssertEqual(
          slot.withUnsafeBytes { device.complete($0, interrupt: &interrupt) }, .violation)
        XCTAssertEqual(interrupt.raises, 1, "corrupt completion positions produced an interrupt")
      }
    }
  }

}
