import XCTest

@testable import TvGpuGuest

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
        guard let guest = TvGpuGuestEndpoint.initialize(
          commandMemory: commandMemory, receiptMemory: receiptMemory,
          commandCapacity: 64, receiptCapacity: 64),
          let device = TvGpuDeviceEndpoint(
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
        guard let device = TvGpuDeviceEndpoint.initialize(
          commandMemory: commandMemory, receiptMemory: receiptMemory,
          commandCapacity: 64, receiptCapacity: 64),
          let guest = TvGpuGuestEndpoint(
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
}
