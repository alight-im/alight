import TarwinGPU
import XCTest

final class MosaicDisplayTransportTests: XCTestCase {
  private func facts(surface: UInt64 = 31, width: UInt32 = 640, height: UInt32 = 480)
    -> MosaicDisplaySurfaceFacts
  {
    guard let facts = MosaicDisplaySurfaceFacts(
      client: 11, context: 13, compositor: 17, epoch: 9,
      surface: surface, width: width, height: height)
    else { fatalError("invalid test surface facts") }
    return facts
  }

  private func command(
    serial: UInt64, surface: UInt64 = 31, deadline: UInt64 = 100,
    width: UInt32 = 640, height: UInt32 = 480,
    operation: MosaicDisplayOperation = .clear(0x1122_3344)
  ) -> MosaicDisplayCommand {
    guard let command = MosaicDisplayCommand(
      epoch: 9, serial: serial, surface: surface, deadline: deadline,
      width: width, height: height, operation: operation)
    else { fatalError("invalid test command") }
    return command
  }

  func testTransportGeometryValidatesCapacitiesAndExactDisjointRingSpans() {
    guard let geometry = MosaicDisplayTransportGeometry(commandCapacity: 64, receiptCapacity: 128)
    else { return XCTFail("valid ring geometry rejected") }
    XCTAssertEqual(geometry.commandBytes, 128 + 64 * 64)
    XCTAssertEqual(geometry.receiptBytes, 128 + 128 * 64)
    XCTAssertNil(MosaicDisplayTransportGeometry(commandCapacity: 63, receiptCapacity: 64))
    XCTAssertNil(MosaicDisplayTransportGeometry(commandCapacity: 96, receiptCapacity: 64))
    XCTAssertNil(MosaicDisplayTransportGeometry(commandCapacity: 65_537, receiptCapacity: 64))
    let commandEnd = 0x1000 + geometry.commandBytes
    let alignedReceipt = (commandEnd + 127) & ~UInt64(127)
    XCTAssertTrue(geometry.validDisjointSpans(commandBase: 0x1000, receiptBase: alignedReceipt))
    XCTAssertFalse(
      geometry.validDisjointSpans(commandBase: 0x1000, receiptBase: commandEnd - 1),
      "one-byte ring overlap accepted")
    XCTAssertFalse(
      geometry.validDisjointSpans(commandBase: 0x1001, receiptBase: alignedReceipt),
      "unaligned command ring accepted")
    XCTAssertFalse(
      geometry.validDisjointSpans(commandBase: UInt64.max - 16, receiptBase: 0x1000),
      "wrapping command ring accepted")
  }

  func testImageGeometrySeparatesPixelsFromBackingPadding() {
    guard let image = MosaicDisplayImageGeometry(width: 640, height: 480, backingBytes: 1_232_896)
    else { return XCTFail("valid image geometry rejected") }
    XCTAssertEqual(image.pixelBytes, 640 * 480 * 4)
    XCTAssertTrue(image.matches(width: 640, height: 480))
    XCTAssertFalse(image.matches(width: 320, height: 480))
    XCTAssertNil(MosaicDisplayImageGeometry(width: 640, height: 480, backingBytes: image.pixelBytes - 1))
    XCTAssertNil(MosaicDisplayImageGeometry(width: 0, height: 480, backingBytes: image.pixelBytes))
    XCTAssertNil(MosaicDisplayImageGeometry(width: 16_385, height: 1, backingBytes: .max))
  }

  func testSpanOverlapIsHalfOpenAndDoesNotOverflow() {
    XCTAssertFalse(
      MosaicDisplayWire.spansOverlap(
        firstBase: 0x1000, firstBytes: 0x100, secondBase: 0x1100, secondBytes: 0x100),
      "adjacent spans overlapped")
    XCTAssertTrue(
      MosaicDisplayWire.spansOverlap(
        firstBase: 0x1000, firstBytes: 0x100, secondBase: 0x10ff, secondBytes: 0x100))
    XCTAssertTrue(
      MosaicDisplayWire.spansOverlap(
        firstBase: UInt64.max - 1, firstBytes: 1,
        secondBase: UInt64.max - 1, secondBytes: 1))
    XCTAssertFalse(
      MosaicDisplayWire.spansOverlap(
        firstBase: UInt64.max - 1, firstBytes: 1,
        secondBase: UInt64.max, secondBytes: 1))
  }

  func testClearCommandEncodesExactWireSlotAndRoundTrips() {
    let value = command(serial: 19)
    var bytes = [UInt8](repeating: 0xff, count: MosaicDisplayWire.commandSlotBytes)
    XCTAssertTrue(bytes.withUnsafeMutableBytes { value.encode(into: $0) })
    XCTAssertEqual(Array(bytes[0..<8]), [0x54, 0x4d, 0x53, 0x31, 1, 0, 1, 0])
    XCTAssertEqual(Array(bytes[8..<16]), [9, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[16..<24]), [19, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[24..<32]), [31, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[32..<40]), [0, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[40..<48]), [100, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[48..<52]), [0x44, 0x33, 0x22, 0x11])
    XCTAssertEqual(Array(bytes[52..<56]), [0x80, 2, 0, 0])
    XCTAssertEqual(Array(bytes[56..<60]), [0xe0, 1, 0, 0])
    XCTAssertEqual(Array(bytes[60..<64]), [0, 0, 0, 0])
    XCTAssertEqual(
      bytes.withUnsafeBytes { MosaicDisplayCommand(decodingCopy: $0) }, value)
  }

  func testBlitCommandUsesSourceFieldAndZeroPixel() {
    let value = command(serial: 20, operation: .blit(77))
    var bytes = [UInt8](repeating: 0, count: MosaicDisplayWire.commandSlotBytes)
    XCTAssertTrue(bytes.withUnsafeMutableBytes { value.encode(into: $0) })
    XCTAssertEqual(Array(bytes[6..<8]), [2, 0])
    XCTAssertEqual(Array(bytes[32..<40]), [77, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[48..<52]), [0, 0, 0, 0])
    XCTAssertEqual(
      bytes.withUnsafeBytes { MosaicDisplayCommand(decodingCopy: $0) }, value)
  }

  func testCommandRejectsMalformedWireForms() {
    let value = command(serial: 21)
    var bytes = [UInt8](repeating: 0, count: MosaicDisplayWire.commandSlotBytes)
    XCTAssertTrue(bytes.withUnsafeMutableBytes { value.encode(into: $0) })
    func decoded() -> MosaicDisplayCommand? {
      bytes.withUnsafeBytes { MosaicDisplayCommand(decodingCopy: $0) }
    }
    XCTAssertNotNil(decoded())
    bytes[0] = 0
    XCTAssertNil(decoded(), "wrong magic decoded")
    bytes[0] = 0x54
    bytes[5] = 1
    XCTAssertNil(decoded(), "wrong version decoded")
    bytes[5] = 0
    bytes[7] = 3
    XCTAssertNil(decoded(), "unknown opcode decoded")
    bytes[7] = 0
    bytes[32] = 1
    XCTAssertNil(decoded(), "clear with a source decoded")
    bytes[32] = 0
    bytes[6] = 2
    XCTAssertNil(decoded(), "blit with a pixel decoded")
    bytes[48] = 0
    bytes[49] = 0
    bytes[50] = 0
    bytes[51] = 0
    XCTAssertNil(decoded(), "blit without a source decoded")
    bytes[6] = 1
    bytes[60] = 1
    XCTAssertNil(decoded(), "nonzero reserved bytes decoded")
    bytes[60] = 0
    bytes[16] = 0
    XCTAssertNil(decoded(), "zero serial decoded")
    bytes[16] = 21
    bytes[40] = 0
    XCTAssertNil(decoded(), "zero deadline decoded")
  }

  func testCommandConstructionRejectsNonWireValues() {
    XCTAssertNil(
      MosaicDisplayCommand(
        epoch: 0, serial: 1, surface: 1, deadline: 1,
        width: 1, height: 1, operation: .clear(0)),
      "zero epoch constructed")
    XCTAssertNil(
      MosaicDisplayCommand(
        epoch: 1, serial: 0, surface: 1, deadline: 1,
        width: 1, height: 1, operation: .clear(0)),
      "zero serial constructed")
    XCTAssertNil(
      MosaicDisplayCommand(
        epoch: 1, serial: 1, surface: 1, deadline: 1,
        width: 0, height: 1, operation: .clear(0)),
      "zero width constructed")
    XCTAssertNil(
      MosaicDisplayCommand(
        epoch: 1, serial: 1, surface: 1, deadline: 1,
        width: 16_385, height: 1, operation: .clear(0)),
      "oversize width constructed")
    XCTAssertNil(
      MosaicDisplayCommand(
        epoch: 1, serial: 1, surface: 1, deadline: 1,
        width: 1, height: 1, operation: .blit(0)),
      "zero blit source constructed")
  }

  func testReceiptEncodesExactZeroPaddedSlotAndRoundTrips() {
    guard let receipt = MosaicDisplayReceipt(
      phase: .rendered, epoch: 9, serial: 19, surface: 31)
    else { return XCTFail("valid receipt rejected") }
    var bytes = [UInt8](repeating: 0xff, count: MosaicDisplayWire.receiptSlotBytes)
    XCTAssertTrue(bytes.withUnsafeMutableBytes { receipt.encodeSlot(into: $0) })
    XCTAssertEqual(Array(bytes[0..<8]), [0x54, 0x43, 0x4d, 0x31, 1, 0, 1, 0])
    XCTAssertEqual(Array(bytes[8..<16]), [9, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[16..<24]), [19, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[24..<32]), [31, 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(bytes[32..<64]), [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(
      bytes.withUnsafeBytes { MosaicDisplayReceipt(decodingSlotCopy: $0) }, receipt)
  }

  func testReceiptRejectsMalformedPaddingVersionPhaseAndIdentity() {
    guard let receipt = MosaicDisplayReceipt(
      phase: .released, epoch: 9, serial: 19, surface: 31)
    else { return XCTFail("valid receipt rejected") }
    var bytes = [UInt8](repeating: 0, count: MosaicDisplayWire.receiptSlotBytes)
    XCTAssertTrue(bytes.withUnsafeMutableBytes { receipt.encodeSlot(into: $0) })
    func decoded() -> MosaicDisplayReceipt? {
      bytes.withUnsafeBytes { MosaicDisplayReceipt(decodingSlotCopy: $0) }
    }
    XCTAssertNotNil(decoded())
    bytes[32] = 1
    XCTAssertNil(decoded(), "nonzero padding decoded")
    bytes[32] = 0
    bytes[7] = 9
    XCTAssertNil(decoded(), "unknown phase decoded")
    bytes[7] = 0
    bytes[4] = 2
    XCTAssertNil(decoded(), "wrong version decoded")
    bytes[4] = 1
    bytes[8] = 0
    XCTAssertNil(decoded(), "zero epoch decoded")
    bytes[8] = 9
    bytes[16] = 0
    XCTAssertNil(decoded(), "zero serial decoded")
  }

  func testLaneAdmitsMonotonicGappedSerialsOneFrameAtATime() {
    var lane = MosaicDisplaySurfaceLane(facts: facts())
    XCTAssertEqual(lane.submit(command(serial: 7), at: 10), .admitted)
    XCTAssertEqual(lane.submit(command(serial: 8), at: 10), .frameOutstanding)
    guard let rendered = MosaicDisplayReceipt(phase: .rendered, epoch: 9, serial: 7, surface: 31),
      let released = MosaicDisplayReceipt(phase: .released, epoch: 9, serial: 7, surface: 31)
    else { return XCTFail("valid receipts rejected") }
    XCTAssertEqual(lane.complete(rendered), .rendered)
    XCTAssertEqual(lane.complete(rendered), .duplicatePhase)
    XCTAssertEqual(lane.complete(released), .released)
    XCTAssertNil(lane.outstandingSerial)
    XCTAssertEqual(lane.submit(command(serial: 7), at: 10), .staleSerial)
    XCTAssertEqual(lane.submit(command(serial: 12), at: 10), .admitted)
    XCTAssertEqual(lane.outstandingSerial, 12)
  }

  func testLaneRejectsMismatchedReorderedAndFutureReceiptsWithoutFreeingFrame() {
    var lane = MosaicDisplaySurfaceLane(facts: facts())
    XCTAssertEqual(lane.submit(command(serial: 7), at: 10), .admitted)
    func receipt(
      _ phase: MosaicDisplayPhase, serial: UInt64, epoch: UInt64 = 9, surface: UInt64 = 31
    ) -> MosaicDisplayReceipt {
      guard let receipt = MosaicDisplayReceipt(
        phase: phase, epoch: epoch, serial: serial, surface: surface)
      else { fatalError("invalid test receipt") }
      return receipt
    }
    XCTAssertEqual(lane.complete(receipt(.released, serial: 7)), .reorderedPhase)
    XCTAssertEqual(lane.complete(receipt(.rendered, serial: 6)), .staleSerial)
    XCTAssertEqual(lane.complete(receipt(.rendered, serial: 8)), .futureSerial)
    XCTAssertEqual(lane.complete(receipt(.rendered, serial: 7, epoch: 10)), .foreignSurface)
    XCTAssertEqual(lane.complete(receipt(.rendered, serial: 7, surface: 32)), .foreignSurface)
    XCTAssertEqual(lane.outstandingSerial, 7)
    XCTAssertFalse(lane.outstandingRendered)
  }

  func testFailureRetiresLaneAndPreservesExactOutstandingFrameForDrain() {
    var lane = MosaicDisplaySurfaceLane(facts: facts())
    XCTAssertEqual(lane.submit(command(serial: 7), at: 10), .admitted)
    guard let failed = MosaicDisplayReceipt(phase: .failed, epoch: 9, serial: 7, surface: 31)
    else { return XCTFail("valid failure receipt rejected") }
    XCTAssertEqual(lane.complete(failed), .failed)
    XCTAssertTrue(lane.isRetired)
    XCTAssertEqual(lane.outstandingSerial, 7)
    XCTAssertEqual(lane.submit(command(serial: 8), at: 10), .retired)
    XCTAssertEqual(lane.complete(failed), .retired)
  }

  func testLaneEnforcesDeadlineAndExactSurfaceGeometry() {
    var lane = MosaicDisplaySurfaceLane(facts: facts())
    XCTAssertEqual(lane.submit(command(serial: 7, deadline: 10), at: 10), .expiredDeadline)
    XCTAssertEqual(lane.submit(command(serial: 7, surface: 32), at: 9), .foreignSurface)
    XCTAssertEqual(lane.submit(command(serial: 7, width: 641), at: 9), .foreignSurface)
    XCTAssertEqual(lane.submit(command(serial: 7, height: 481), at: 9), .foreignSurface)
    XCTAssertEqual(
      lane.submit(command(serial: 7, operation: .blit(31)), at: 9), .aliasingSource,
      "a blit used its destination surface as its source")
    XCTAssertNil(lane.outstandingSerial)
  }

  func testRebindRequiresDrainedLaneAndSameTransportIdentity() {
    var lane = MosaicDisplaySurfaceLane(facts: facts())
    guard let replacement = MosaicDisplaySurfaceFacts(
      client: 11, context: 13, compositor: 17, epoch: 9,
      surface: 41, width: 320, height: 200),
      let foreign = MosaicDisplaySurfaceFacts(
        client: 12, context: 13, compositor: 17, epoch: 9,
        surface: 42, width: 320, height: 200)
    else { return XCTFail("valid replacement facts rejected") }
    XCTAssertTrue(lane.rebind(to: replacement))
    XCTAssertEqual(lane.submit(command(serial: 7, surface: 41, width: 320, height: 200), at: 10), .admitted)
    XCTAssertFalse(lane.rebind(to: facts()), "rebind occurred while a frame was outstanding")
    lane.retire()
    XCTAssertFalse(lane.rebind(to: replacement), "retired lane rebinded")
    var fresh = MosaicDisplaySurfaceLane(facts: facts())
    XCTAssertFalse(fresh.rebind(to: foreign), "another client's surface rebound the lane")
  }
}
