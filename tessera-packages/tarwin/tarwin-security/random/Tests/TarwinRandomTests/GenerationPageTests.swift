import TarwinRandomCore
import XCTest

final class GenerationPageTests: XCTestCase {
  private func allocatePage(byteCount: Int = 4096) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer.allocate(byteCount: byteCount, alignment: byteCount)
  }

  func testPublicationIsExplicitCoherentAndExact() {
    let backing = allocatePage()
    defer { backing.deallocate() }
    guard let writer = RandomGenerationPageWriter(freshPage: backing),
      let reader = RandomGenerationPageReader(page: UnsafeRawBufferPointer(backing))
    else {
      XCTFail("a whole aligned page must be accepted")
      return
    }

    XCTAssertNil(reader.current())
    XCTAssertFalse(writer.publish(low: 1, high: 2))
    XCTAssertTrue(writer.invalidate())
    XCTAssertNil(reader.current())
    XCTAssertTrue(writer.publish(low: 1, high: 2))
    XCTAssertEqual(reader.current(), .virtualMachine(low: 1, high: 2))
    XCTAssertFalse(writer.publish(low: 3, high: 4))
    XCTAssertEqual(reader.current(), .virtualMachine(low: 1, high: 2))

    XCTAssertTrue(writer.replace(low: 3, high: 4))
    XCTAssertEqual(reader.current(), .virtualMachine(low: 3, high: 4))
    XCTAssertTrue(writer.replace(low: 0, high: 0))
    XCTAssertEqual(reader.current(), .physical)

    XCTAssertTrue(writer.invalidate())
    XCTAssertNil(reader.current())
    XCTAssertFalse(writer.invalidate())
    XCTAssertTrue(writer.publish(generation: .virtualMachine(low: 7, high: 8)))
    XCTAssertEqual(reader.current(), .virtualMachine(low: 7, high: 8))
  }

  func testPublicationOmitsProvenanceButKeepsGenerationIdentity() {
    let backing = allocatePage()
    defer { backing.deallocate() }
    guard let writer = RandomGenerationPageWriter(freshPage: backing),
      let reader = RandomGenerationPageReader(page: UnsafeRawBufferPointer(backing))
    else {
      XCTFail("a whole aligned page must be accepted")
      return
    }

    XCTAssertTrue(writer.replace(with: .fixedDebugQEMU(low: 11, high: 12)))
    XCTAssertEqual(reader.current(), .virtualMachine(low: 11, high: 12))
    XCTAssertTrue(writer.replace(with: .physical))
    XCTAssertEqual(reader.current(), .physical)

    XCTAssertFalse(writer.replace(with: .virtualMachine(low: 0, high: 0)))
    XCTAssertEqual(reader.current(), .physical)
  }

  func testOnlyWholeNaturallyAlignedPagesAreAccepted() {
    let smallBacking = UnsafeMutableRawBufferPointer.allocate(byteCount: 2048, alignment: 2048)
    defer { smallBacking.deallocate() }
    if case .some = RandomGenerationPageWriter(freshPage: smallBacking) {
      XCTFail("a short page must not be accepted")
    }
    XCTAssertNil(RandomGenerationPageReader(page: UnsafeRawBufferPointer(smallBacking)))

    let backing = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 4096)
    defer { backing.deallocate() }
    guard let base = backing.baseAddress else {
      XCTFail("allocated page storage has a base")
      return
    }
    let misaligned = UnsafeMutableRawBufferPointer(start: base + 16, count: 4096)
    if case .some = RandomGenerationPageWriter(freshPage: misaligned) {
      XCTFail("a misaligned page must not be accepted")
    }
    XCTAssertNil(RandomGenerationPageReader(page: UnsafeRawBufferPointer(misaligned)))

    let whole = UnsafeMutableRawBufferPointer(start: base, count: 4096)
    guard let acceptedWriter = RandomGenerationPageWriter(freshPage: whole) else {
      XCTFail("a naturally aligned whole page must be accepted")
      return
    }
    XCTAssertFalse(acceptedWriter.publish(low: 1, high: 1))
    XCTAssertNotNil(RandomGenerationPageReader(page: UnsafeRawBufferPointer(whole)))
  }

  func testWidePagesAreAcceptedAndRepeatedReplacementKeepsOneIdentity() {
    let backing = allocatePage(byteCount: 16_384)
    defer { backing.deallocate() }
    guard let writer = RandomGenerationPageWriter(freshPage: backing),
      let reader = RandomGenerationPageReader(page: UnsafeRawBufferPointer(backing))
    else {
      XCTFail("a whole aligned 16 KiB page must be accepted")
      return
    }

    XCTAssertTrue(writer.replace(low: 1, high: 1))
    for round in 1...1024 {
      let low = UInt64(round + 1)
      let high = UInt64(0x1000 + round)
      XCTAssertTrue(writer.replace(low: low, high: high))
      XCTAssertEqual(reader.current(), .virtualMachine(low: low, high: high))
    }
  }

  func testGenerationPageFollowsTheTimePageOnlyInSupportedUserRanges() {
    XCTAssertEqual(
      RandomGenerationPageReader.address(userRangeBits: 47, pageSize: 4096),
      0x0000_7ff0_0000_1000)
    XCTAssertEqual(
      RandomGenerationPageReader.address(userRangeBits: 47, pageSize: 16_384),
      0x0000_7ff0_0000_4000)
    XCTAssertEqual(
      RandomGenerationPageReader.address(userRangeBits: 56, pageSize: 4096),
      0x00ff_fff0_0000_1000)
    XCTAssertNil(RandomGenerationPageReader.address(userRangeBits: 48, pageSize: 4096))
    XCTAssertNil(RandomGenerationPageReader.address(userRangeBits: 47, pageSize: 8192))
  }

  func testMalformedVersionIsNoAnswer() {
    let backing = allocatePage()
    defer { backing.deallocate() }
    guard let writer = RandomGenerationPageWriter(freshPage: backing),
      let reader = RandomGenerationPageReader(page: UnsafeRawBufferPointer(backing)),
      let base = backing.baseAddress
    else {
      XCTFail("a whole aligned page must be accepted")
      return
    }
    XCTAssertTrue(writer.replace(low: 1, high: 2))
    XCTAssertEqual(reader.current(), .virtualMachine(low: 1, high: 2))

    // Version corruption is not repaired or guessed around. This direct word
    // write is test damage to an otherwise initialized publication.
    let header = base.advanced(by: RandomGenerationPageLayout.header * 8)
      .assumingMemoryBound(to: UInt64.self)
    header.pointee = 0
    XCTAssertNil(reader.current())
  }
}
