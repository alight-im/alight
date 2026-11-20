import XCTest

@testable import TvGpuGuest

final class MetalPresentationLaneTests: XCTestCase {
  private let grant = MosaicGrant(
    client: 5, context: 44, compositor: 9, epoch: 7, surface: 19,
    width: 64, height: 48, chargedBytes: 64 * 48 * 4)!

  private func word(_ bytes: [UInt8], _ offset: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<width { value |= UInt64(bytes[offset + i]) << UInt64(8 * i) }
    return value
  }

  func testCommandBytesAreExactAndBoundToTheRetainedGrant() {
    var lane = MetalPresentationLane(grant)
    var wire: [UInt8] = []
    let command = lane.present(
      by: 5, epoch: 7, now: 3, deadline: 123_456_789,
      operation: .clear(0xff80_4020), canRead: { _ in false }
    ) { bytes in
      wire = bytes
      return .accepted
    }
    XCTAssertEqual(command?.client, 5)
    XCTAssertEqual(command?.context, 44)
    XCTAssertEqual(command?.epoch, 7)
    XCTAssertEqual(command?.serial, 1)
    XCTAssertEqual(wire.count, 64)
    XCTAssertEqual(String(decoding: wire[0..<4], as: UTF8.self), "TMS1")
    XCTAssertEqual(word(wire, 4, 2), 1)
    XCTAssertEqual(word(wire, 6, 2), 1)
    XCTAssertEqual(word(wire, 8, 8), 7)
    XCTAssertEqual(word(wire, 16, 8), 1)
    XCTAssertEqual(word(wire, 24, 8), 19)
    XCTAssertEqual(word(wire, 32, 8), 0)
    XCTAssertEqual(word(wire, 40, 8), 123_456_789)
    XCTAssertEqual(word(wire, 48, 4), 0xff80_4020)
    XCTAssertEqual(word(wire, 52, 4), 64)
    XCTAssertEqual(word(wire, 56, 4), 48)
    XCTAssertEqual(word(wire, 60, 4), 0)
    XCTAssertEqual(MetalSurfaceCommand(bytes: wire, grant: grant), command)

    var tampered = wire
    tampered[60] = 1
    XCTAssertNil(MetalSurfaceCommand(bytes: tampered, grant: grant))
    tampered = wire
    tampered[8] ^= 1
    XCTAssertNil(MetalSurfaceCommand(bytes: tampered, grant: grant))
    tampered = wire
    tampered[32] = 1
    XCTAssertNil(MetalSurfaceCommand(bytes: tampered, grant: grant))
    let other = MosaicGrant(
      client: 5, context: 44, compositor: 9, epoch: 7, surface: 20,
      width: 64, height: 48, chargedBytes: 64 * 48 * 4)!
    XCTAssertNil(MetalSurfaceCommand(bytes: wire, grant: other))
  }

  func testLaneAdmitsOneFrameAndRequiresRenderedBeforeRelease() {
    var lane = MetalPresentationLane(grant)
    XCTAssertNil(
      lane.present(
        by: 4, epoch: 7, now: 1, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .accepted }))
    XCTAssertNil(
      lane.present(
        by: 5, epoch: 8, now: 1, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .accepted }))
    XCTAssertNil(
      lane.present(
        by: 5, epoch: 7, now: 10, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .accepted }))
    XCTAssertNil(
      lane.present(
        by: 5, epoch: 7, now: 1, deadline: 10, operation: .blit(73),
        canRead: { _ in false }, submit: { _ in .accepted }))

    let command = lane.present(
      by: 5, epoch: 7, now: 1, deadline: 10, operation: .blit(73),
      canRead: { $0 == 73 }, submit: { _ in .accepted })
    XCTAssertEqual(command?.serial, 1)
    XCTAssertFalse(lane.reusable)
    XCTAssertNil(
      lane.present(
        by: 5, epoch: 7, now: 2, deadline: 11, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .accepted }))

    let rendered = MosaicReceipt(.rendered, command: command!)
    XCTAssertFalse(lane.complete(MosaicReceipt(.released, command: command!).bytes))
    var staleBytes = rendered.bytes
    staleBytes[16] = 99
    XCTAssertFalse(lane.complete(staleBytes))
    XCTAssertTrue(lane.complete(rendered.bytes))
    XCTAssertFalse(lane.complete(rendered.bytes))
    XCTAssertFalse(lane.reusable)
    XCTAssertTrue(lane.complete(MosaicReceipt(.released, command: command!).bytes))
    XCTAssertTrue(lane.reusable)
    XCTAssertNil(lane.outstanding)

    let second = lane.present(
      by: 5, epoch: 7, now: 3, deadline: 12, operation: .clear(1),
      canRead: { _ in true }, submit: { _ in .accepted })
    XCTAssertEqual(second?.serial, 2)
  }

  func testNotSubmittedLeavesLaneReusableWhileIndeterminateAndFailureRetireIt() {
    var lane = MetalPresentationLane(grant)
    XCTAssertNil(
      lane.present(
        by: 5, epoch: 7, now: 1, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .notSubmitted }))
    XCTAssertTrue(lane.reusable)

    XCTAssertNil(
      lane.present(
        by: 5, epoch: 7, now: 1, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .indeterminate }))
    XCTAssertFalse(lane.reusable)
    XCTAssertTrue(lane.isRetired)
    XCTAssertEqual(lane.outstanding?.serial, 2)
    XCTAssertNil(
      lane.present(
        by: 5, epoch: 7, now: 2, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .accepted }))

    var failing = MetalPresentationLane(grant)
    let command = failing.present(
      by: 5, epoch: 7, now: 1, deadline: 10, operation: .clear(0),
      canRead: { _ in true }, submit: { _ in .accepted })!
    XCTAssertTrue(failing.complete(MosaicReceipt(.failed, command: command).bytes))
    XCTAssertFalse(failing.reusable)
    XCTAssertTrue(failing.isRetired)
    XCTAssertEqual(failing.outstanding, command)
    XCTAssertNil(
      failing.present(
        by: 5, epoch: 7, now: 2, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .accepted }))
  }

  func testReceiptEncodingRejectsBadFramingAndRevocationIsTerminal() {
    var lane = MetalPresentationLane(grant)
    let command = lane.present(
      by: 5, epoch: 7, now: 1, deadline: 10, operation: .clear(0),
      canRead: { _ in true }, submit: { _ in .accepted })!
    var receipt = MosaicReceipt(.rendered, command: command).bytes
    XCTAssertEqual(receipt.count, 32)
    XCTAssertEqual(String(decoding: receipt[0..<4], as: UTF8.self), "TMC1")
    receipt[0] = 0
    XCTAssertNil(MosaicReceipt(bytes: receipt))
    receipt = MosaicReceipt(.rendered, command: command).bytes
    receipt[16] = 0
    receipt[17] = 0
    XCTAssertNil(MosaicReceipt(bytes: receipt))

    var slot = MosaicReceipt(.rendered, command: command).slotBytes
    XCTAssertEqual(slot.count, 64)
    XCTAssertEqual(Array(slot[0..<32]), MosaicReceipt(.rendered, command: command).bytes)
    XCTAssertEqual(Array(slot[32..<64]), [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(MosaicReceipt(slotBytes: slot), MosaicReceipt(.rendered, command: command))
    slot[32] = 1
    XCTAssertNil(MosaicReceipt(slotBytes: slot), "nonzero reserved padding parsed as a receipt")

    lane.revoke()
    XCTAssertFalse(lane.reusable)
    XCTAssertTrue(lane.isRetired)
    XCTAssertEqual(lane.outstanding, command)
    XCTAssertFalse(lane.complete(MosaicReceipt(.rendered, command: command).bytes))
    XCTAssertNil(
      lane.present(
        by: 5, epoch: 7, now: 2, deadline: 10, operation: .clear(0),
        canRead: { _ in true }, submit: { _ in .accepted }))
  }
}
