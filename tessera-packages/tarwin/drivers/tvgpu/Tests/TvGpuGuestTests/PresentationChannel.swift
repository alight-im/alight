import XCTest

@testable import TvGpuGuest

final class TvGpuPresentationChannelTests: XCTestCase {
  private func memory(
    _ bytes: Int, _ body: (UnsafeMutableRawBufferPointer) -> Void
  ) {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 64)
    defer { pointer.deallocate() }
    body(UnsafeMutableRawBufferPointer(start: pointer, count: bytes))
  }

  private func grant() -> MosaicGrant {
    MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
      width: 64, height: 48, chargedBytes: 64 * 48 * 4)!
  }

  private func exerciseOrderedRelease(
    commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandBuffer: UnsafeMutableRawBufferPointer,
    receiptBuffer: UnsafeMutableRawBufferPointer
  ) {
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: tvGpuTestNegotiation()!),
      var device = TvGpuDeviceEndpoint(
        openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
        negotiation: tvGpuTestNegotiation()!)
    else {
      XCTFail("valid paired transport rejected")
      return
    }
    let grant = grant()
    guard var channel = TvGpuPresentationChannel(
      grant: grant, endpoint: guest,
      commandScratch: commandBuffer, receiptScratch: receiptBuffer)
    else {
      XCTFail("valid channel rejected")
      return
    }
    guard let command = channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff00_0080),
      canRead: { _ in false })
    else {
      XCTFail("first frame rejected")
      return
    }
    XCTAssertEqual(command.serial, 1)
    XCTAssertFalse(channel.reusable)
    XCTAssertNil(channel.present(
      by: 5, epoch: 7, now: 2, deadline: 20, operation: .clear(0),
      canRead: { _ in false }))

    var wire = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(wire.withUnsafeMutableBytes { device.pollCommand(into: $0) }, .copied)
    XCTAssertEqual(MetalSurfaceCommand(bytes: wire, grant: grant), command)
    XCTAssertEqual(channel.pollCompletion(), .empty)

    let rendered = MosaicReceipt(.rendered, command: command).slotBytes
    XCTAssertEqual(rendered.withUnsafeBytes { device.complete($0) }, .written)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertFalse(channel.reusable)

    let released = MosaicReceipt(.released, command: command).slotBytes
    XCTAssertEqual(released.withUnsafeBytes { device.complete($0) }, .written)
    XCTAssertEqual(channel.pollCompletion(), .completed)
    XCTAssertTrue(channel.reusable)
    XCTAssertNil(channel.outstanding)
  }

  func testChannelCarriesOneFrameThroughRingsUntilOrderedRelease() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    var commandScratch = [UInt8](repeating: 0, count: 64)
    var receiptScratch = [UInt8](repeating: 0, count: 64)
    commandScratch.withUnsafeMutableBytes { commandBuffer in
      receiptScratch.withUnsafeMutableBytes { receiptBuffer in
        memory(commandBytes) { commandMemory in
          memory(receiptBytes) { receiptMemory in
            exerciseOrderedRelease(
              commandMemory: commandMemory, receiptMemory: receiptMemory,
              commandBuffer: commandBuffer, receiptBuffer: receiptBuffer)
          }
        }
      }
    }
  }


  private func exerciseRebind(
    commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandBuffer: UnsafeMutableRawBufferPointer,
    receiptBuffer: UnsafeMutableRawBufferPointer
  ) {
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: tvGpuTestNegotiation()!),
      var device = TvGpuDeviceEndpoint(
        openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
        negotiation: tvGpuTestNegotiation()!)
    else {
      XCTFail("valid paired transport rejected")
      return
    }
    guard var channel = TvGpuPresentationChannel(
      grant: grant(), endpoint: guest,
      commandScratch: commandBuffer, receiptScratch: receiptBuffer)
    else {
      XCTFail("valid channel rejected")
      return
    }
    guard let first = channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff00_0080),
      canRead: { _ in false })
    else {
      XCTFail("first frame rejected")
      return
    }
    var wire = [UInt8](repeating: 0, count: 64)
    XCTAssertEqual(wire.withUnsafeMutableBytes { device.pollCommand(into: $0) }, .copied)
    for phase in [MosaicPhase.rendered, .released] {
      let receipt = MosaicReceipt(phase, command: first).slotBytes
      XCTAssertEqual(receipt.withUnsafeBytes { device.complete($0) }, .written)
      XCTAssertEqual(channel.pollCompletion(), .completed)
    }

    let wrongCompositor = MosaicGrant(
      client: 5, context: 44, compositor: 10, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 16)!
    let replacement = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 23,
      width: 2, height: 2, chargedBytes: 16)!
    XCTAssertFalse(channel.rebindSurface(grant: wrongCompositor))
    XCTAssertTrue(channel.rebindSurface(grant: replacement))
    guard let second = channel.present(
      by: 5, epoch: 7, now: 2, deadline: 20, operation: .clear(0xff80_4020),
      canRead: { _ in false })
    else {
      XCTFail("replacement frame rejected")
      return
    }
    XCTAssertEqual(second.serial, first.serial + 1)
    XCTAssertEqual(second.surface, 23)
    XCTAssertEqual(wire.withUnsafeMutableBytes { device.pollCommand(into: $0) }, .copied)
    XCTAssertEqual(MetalSurfaceCommand(bytes: wire, grant: replacement), second)
  }

  func testSurfaceRebindPreservesTransportAndSerialOrdering() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    var commandScratch = [UInt8](repeating: 0, count: 64)
    var receiptScratch = [UInt8](repeating: 0, count: 64)
    commandScratch.withUnsafeMutableBytes { commandBuffer in
      receiptScratch.withUnsafeMutableBytes { receiptBuffer in
        memory(commandBytes) { commandMemory in
          memory(receiptBytes) { receiptMemory in
            exerciseRebind(
              commandMemory: commandMemory, receiptMemory: receiptMemory,
              commandBuffer: commandBuffer, receiptBuffer: receiptBuffer)
          }
        }
      }
    }
  }

  private func exerciseMalformedCompletion(
    commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandBuffer: UnsafeMutableRawBufferPointer,
    receiptBuffer: UnsafeMutableRawBufferPointer
  ) {
    guard let guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: tvGpuTestNegotiation()!),
      var device = TvGpuDeviceEndpoint(
        openingCommandMemory: commandMemory, receiptMemory: receiptMemory,
        negotiation: tvGpuTestNegotiation()!)
    else {
      XCTFail("valid paired transport rejected")
      return
    }
    guard var channel = TvGpuPresentationChannel(
      grant: grant(), endpoint: guest,
      commandScratch: commandBuffer, receiptScratch: receiptBuffer)
    else {
      XCTFail("valid channel rejected")
      return
    }
    guard let command = channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(0xff00_0080),
      canRead: { _ in false })
    else {
      XCTFail("first frame rejected")
      return
    }
    var malformed = MosaicReceipt(.rendered, command: command).slotBytes
    malformed[63] = 1
    XCTAssertEqual(malformed.withUnsafeBytes { device.complete($0) }, .written)
    XCTAssertEqual(channel.pollCompletion(), .rejected)
    XCTAssertTrue(channel.isRetired)
    XCTAssertFalse(channel.reusable)
    XCTAssertEqual(channel.outstanding, command)
    XCTAssertNil(channel.present(
      by: 5, epoch: 7, now: 2, deadline: 20, operation: .clear(0),
      canRead: { _ in false }))
  }

  func testMalformedCompletionQuarantinesLaneWithoutReleasingFrame() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    var commandScratch = [UInt8](repeating: 0, count: 64)
    var receiptScratch = [UInt8](repeating: 0, count: 64)
    commandScratch.withUnsafeMutableBytes { commandBuffer in
      receiptScratch.withUnsafeMutableBytes { receiptBuffer in
        memory(commandBytes) { commandMemory in
          memory(receiptBytes) { receiptMemory in
            exerciseMalformedCompletion(
              commandMemory: commandMemory, receiptMemory: receiptMemory,
              commandBuffer: commandBuffer, receiptBuffer: receiptBuffer)
          }
        }
      }
    }
  }

  private func exerciseRevocationAndFullRing(
    commandMemory: UnsafeMutableRawBufferPointer,
    receiptMemory: UnsafeMutableRawBufferPointer,
    commandBuffer: UnsafeMutableRawBufferPointer,
    receiptBuffer: UnsafeMutableRawBufferPointer
  ) {
    guard var guest = TvGpuGuestEndpoint.initialize(
      commandMemory: commandMemory, receiptMemory: receiptMemory,
      negotiation: tvGpuTestNegotiation()!)
    else {
      XCTFail("valid transport rejected")
      return
    }
    let filler = [UInt8](repeating: 1, count: 64)
    for _ in 0..<64 {
      XCTAssertEqual(filler.withUnsafeBytes { guest.submitCommand($0) }, .written)
    }
    guard var channel = TvGpuPresentationChannel(
      grant: grant(), endpoint: guest,
      commandScratch: commandBuffer, receiptScratch: receiptBuffer)
    else {
      XCTFail("valid channel rejected")
      return
    }
    XCTAssertNil(channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(1),
      canRead: { _ in false }))
    XCTAssertTrue(channel.reusable)
    channel.revoke()
    XCTAssertTrue(channel.isRetired)
    XCTAssertNil(channel.present(
      by: 5, epoch: 7, now: 1, deadline: 20, operation: .clear(1),
      canRead: { _ in false }))
  }

  func testRevocationIsTerminalAndRingRefusalIsDefiniteNonSubmission() {
    guard let commandBytes = TvGpuTransportLayout.commandBytes(capacity: 64),
      let receiptBytes = TvGpuTransportLayout.receiptBytes(capacity: 64)
    else {
      XCTFail("valid transport geometry rejected")
      return
    }
    var commandScratch = [UInt8](repeating: 0, count: 64)
    var receiptScratch = [UInt8](repeating: 0, count: 64)
    commandScratch.withUnsafeMutableBytes { commandBuffer in
      receiptScratch.withUnsafeMutableBytes { receiptBuffer in
        memory(commandBytes) { commandMemory in
          memory(receiptBytes) { receiptMemory in
            exerciseRevocationAndFullRing(
              commandMemory: commandMemory, receiptMemory: receiptMemory,
              commandBuffer: commandBuffer, receiptBuffer: receiptBuffer)
          }
        }
      }
    }
  }
}
