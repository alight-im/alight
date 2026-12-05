import UsbNetwork
import XCTest

final class BlockTests: XCTestCase {
  private func parameters(
    out: UInt32 = 8192, divisor: UInt16 = 4, remainder: UInt16 = 2, alignment: UInt16 = 4,
    datagrams: UInt16 = 0, formats: UInt16 = 1
  ) -> [UInt8] {
    func two(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8)] }
    func four(_ value: UInt32) -> [UInt8] { two(UInt16(value & 0xffff)) + two(UInt16(value >> 16)) }
    return two(28) + two(formats) + four(16384) + two(4) + two(0) + two(4) + two(0) + four(out)
      + two(divisor) + two(remainder) + two(alignment) + two(datagrams)
  }

  func testBlocksRoundTripUnderEveryAlignment() throws {
    for (divisor, remainder, alignment) in [(4, 2, 4), (1, 0, 4), (8, 6, 8), (64, 0, 32), (16, 5, 4)] {
      let parsed = try XCTUnwrap(
        NetworkBlockParameters(
          parameters(
            divisor: UInt16(divisor), remainder: UInt16(remainder), alignment: UInt16(alignment))))
      var writer = NetworkBlockWriter(parameters: parsed, limit: 16384, packetBytes: 512)
      var frames: [[UInt8]] = []
      for index in 0..<40 {
        let next = frame(14 + (index * 131) % 1500, seed: index)
        guard writer.append(next) else {
          XCTAssertFalse(writer.fits(next.count))
          break
        }
        frames.append(next)
      }
      XCTAssertGreaterThan(frames.count, 1)
      let block = writer.finish(sequence: 9)
      XCTAssertLessThanOrEqual(block.count, 8192)
      let ranges = try XCTUnwrap(networkBlockFrames(block, maximumFrameBytes: 1514))
      XCTAssertEqual(ranges.map { Array(block[$0]) }, frames)
      for range in ranges { XCTAssertEqual((range.lowerBound + 14) % divisor, remainder) }
      let table = Int(block[10]) | Int(block[11]) << 8
      XCTAssertEqual(table % alignment, 0)
      // A block below the function's largest never ends on a packet boundary.
      XCTAssertNotEqual(block.count % 512, 0)
    }
  }

  func testBlockThatWouldEndOnAPacketBoundaryIsMadeLonger() throws {
    let parsed = try XCTUnwrap(NetworkBlockParameters(parameters(divisor: 1, remainder: 0)))
    // Header 12, frame, table 16 (aligned to 4): choose the frame so the sum is 512.
    for size in 470...490 {
      var writer = NetworkBlockWriter(parameters: parsed, limit: 16384, packetBytes: 512)
      XCTAssertTrue(writer.append(frame(size, seed: size)))
      let block = writer.finish(sequence: 1)
      XCTAssertNotEqual(block.count % 512, 0, "frame of \(size)")
      XCTAssertEqual(Int(block[8]) | Int(block[9]) << 8, block.count)
      XCTAssertEqual(
        try XCTUnwrap(networkBlockFrames(block, maximumFrameBytes: 1514)).map(\.count), [size])
    }
  }

  func testWriterKeepsToTheFunctionsLimits() throws {
    let limited = try XCTUnwrap(NetworkBlockParameters(parameters(out: 2048, datagrams: 3)))
    var writer = NetworkBlockWriter(parameters: limited, limit: 16384, packetBytes: 512)
    var taken = 0
    while writer.append(frame(60, seed: taken)) { taken += 1 }
    XCTAssertEqual(taken, 3)
    XCTAssertFalse(writer.fits(60))

    var full = NetworkBlockWriter(parameters: limited, limit: 16384, packetBytes: 512)
    XCTAssertTrue(full.append(frame(1514, seed: 1)))
    XCTAssertFalse(full.append(frame(1514, seed: 2)))
    XCTAssertFalse(full.append([1, 2, 3]))
    XCTAssertLessThanOrEqual(full.finish(sequence: 0).count, 2048)
  }

  func testUnusableParametersAreRefused() throws {
    XCTAssertNotNil(NetworkBlockParameters(parameters()))
    XCTAssertEqual(try XCTUnwrap(NetworkBlockParameters(parameters(formats: 2))).preferredFormat, .thirtyTwo)
    XCTAssertEqual(try XCTUnwrap(NetworkBlockParameters(parameters(formats: 3))).preferredFormat, .sixteen)
    XCTAssertNil(NetworkBlockParameters(Array(parameters().dropLast())))
    XCTAssertNil(NetworkBlockParameters(parameters(formats: 0)))
    XCTAssertNil(NetworkBlockParameters(parameters(divisor: 0)))
    XCTAssertNil(NetworkBlockParameters(parameters(divisor: 4, remainder: 4)))
    XCTAssertNil(NetworkBlockParameters(parameters(alignment: 6)))
    XCTAssertNil(NetworkBlockParameters(parameters(alignment: 2)))
    XCTAssertNil(NetworkBlockParameters(parameters(out: 512)))
  }

  func testFrameCheckedBlocksRoundTripAndBadChecksAreDropped() throws {
    for format in [NetworkBlockFormat.sixteen, .thirtyTwo] {
      let parsed = try XCTUnwrap(NetworkBlockParameters(parameters(formats: 3)))
      var writer = NetworkBlockWriter(
        parameters: parsed, limit: 16384, packetBytes: 512, format: format, frameChecks: true)
      let short = frame(20, seed: 40)
      let whole = frame(300, seed: 41)
      XCTAssertTrue(writer.append(short))
      XCTAssertTrue(writer.append(whole))
      let block = writer.finish(sequence: 20)
      let table =
        format == .sixteen
        ? Int(block[10]) | Int(block[11]) << 8
        : Int(block[12]) | Int(block[13]) << 8 | Int(block[14]) << 16 | Int(block[15]) << 24
      XCTAssertEqual(block[table + 3], 0x31)
      let ranges = try XCTUnwrap(
        networkBlockFrames(block, maximumFrameBytes: 1514, expectedFormat: format))
      XCTAssertEqual(ranges.count, 2)
      // Padding before the check is part of the datagram; only the check
      // itself is taken off.
      XCTAssertEqual(ranges[0].count, 60)
      XCTAssertEqual(Array(block[ranges[0]].prefix(short.count)), short)
      XCTAssertTrue(Array(block[ranges[0]].dropFirst(short.count)).allSatisfy { $0 == 0 })
      XCTAssertEqual(Array(block[ranges[1]]), whole)
      // Independent vectors: the standard CRC-32 of the padded first frame
      // is cb54dbef and of the second e50366c8, least significant byte first.
      XCTAssertEqual(Array(block[ranges[0].upperBound..<ranges[0].upperBound + 4]), [239, 219, 84, 203])
      XCTAssertEqual(Array(block[ranges[1].upperBound..<ranges[1].upperBound + 4]), [200, 102, 3, 229])

      var corrupt = block
      let first =
        format == .sixteen
        ? Int(block[table + 8]) | Int(block[table + 9]) << 8
        : Int(block[table + 16]) | Int(block[table + 17]) << 8 | Int(block[table + 18]) << 16
          | Int(block[table + 19]) << 24
      corrupt[first + 60] ^= 1
      let surviving = try XCTUnwrap(
        networkBlockFrames(corrupt, maximumFrameBytes: 1514, expectedFormat: format))
      XCTAssertEqual(surviving.map { Array(corrupt[$0]) }, [whole])
    }
  }

  func testThirtyTwoBitBlocksRoundTrip() throws {
    let parsed = try XCTUnwrap(NetworkBlockParameters(parameters(formats: 3)))
    var writer = NetworkBlockWriter(
      parameters: parsed, limit: 16384, packetBytes: 512, format: .thirtyTwo)
    let frames = (0..<12).map { frame(60 + $0 * 7, seed: 500 + $0) }
    for frame in frames { XCTAssertTrue(writer.append(frame)) }
    let block = writer.finish(sequence: 0x1234)
    XCTAssertEqual(Array(block[0..<4]), Array("ncmh".utf8))
    XCTAssertEqual(Int(block[4]) | Int(block[5]) << 8, 16)
    XCTAssertEqual(
      Int(block[8]) | Int(block[9]) << 8 | Int(block[10]) << 16 | Int(block[11]) << 24, block.count)
    let table = Int(block[12]) | Int(block[13]) << 8 | Int(block[14]) << 16 | Int(block[15]) << 24
    XCTAssertEqual(table % 4, 0)
    XCTAssertEqual(Array(block[table..<table + 4]), Array("ncm0".utf8))
    XCTAssertNil(networkBlockFrames(block, maximumFrameBytes: 1514, expectedFormat: .sixteen))
    let ranges = try XCTUnwrap(
      networkBlockFrames(block, maximumFrameBytes: 1514, expectedFormat: .thirtyTwo))
    XCTAssertEqual(ranges.map { Array(block[$0]) }, frames)
  }

  func testMalformedThirtyTwoBitBlocksYieldNothing() throws {
    let parsed = try XCTUnwrap(NetworkBlockParameters(parameters(formats: 3)))
    var writer = NetworkBlockWriter(
      parameters: parsed, limit: 16384, packetBytes: 512, format: .thirtyTwo)
    XCTAssertTrue(writer.append(frame(100, seed: 1)))
    XCTAssertTrue(writer.append(frame(200, seed: 2)))
    let good = writer.finish(sequence: 3)
    XCTAssertEqual(networkBlockFrames(good, maximumFrameBytes: 1514)?.count, 2)
    let table = Int(good[12]) | Int(good[13]) << 8 | Int(good[14]) << 16 | Int(good[15]) << 24
    func broken(_ change: (inout [UInt8]) -> Void) -> [Range<Int>]? {
      var block = good
      change(&block)
      return networkBlockFrames(block, maximumFrameBytes: 1514)
    }
    XCTAssertNil(broken { $0[0] = 0 })
    XCTAssertNil(broken { $0[4] = 12 })
    XCTAssertNil(broken { $0[11] = 0xff })  // longer than what arrived
    XCTAssertNil(broken { $0[12] = 0xfc; $0[15] = 0xff })  // table outside
    XCTAssertNil(broken { $0[12] = 4; $0[13] = 0; $0[14] = 0; $0[15] = 0 })
    XCTAssertNil(broken { $0[table] = 0 })
    XCTAssertNil(broken { $0[table + 4] = 0xf0 })  // table larger than the block
    XCTAssertNil(broken { $0[table + 4] = 16 })  // too small for an entry and terminator
    XCTAssertNil(broken {
      let offset = good.count - 13
      $0[table + 16] = UInt8(offset & 0xff)
      $0[table + 17] = UInt8((offset >> 8) & 0xff)
      $0[table + 18] = 0
      $0[table + 19] = 0
    })  // frame outside the block
    XCTAssertNil(broken { $0[table + 20] = 0xff; $0[table + 21] = 0x7f })  // frame too long
    XCTAssertNil(broken { $0[table + 20] = 4; $0[table + 21] = 0 })  // shorter than a header
    XCTAssertNil(broken { $0[table + 16] = 4; $0[table + 17] = 0 })  // frame over the header
    XCTAssertNil(broken {
      $0[table + 8] = UInt8(table & 0xff)
      $0[table + 9] = UInt8(table >> 8 & 0xff)
    })  // a table that names itself as the next one
    XCTAssertEqual(broken { $0[12] = 0; $0[13] = 0; $0[14] = 0; $0[15] = 0 }, [])
  }

  /// A block a hostile device could send: every one is dropped whole.
  func testMalformedBlocksYieldNothing() throws {
    let parsed = try XCTUnwrap(NetworkBlockParameters(parameters()))
    var writer = NetworkBlockWriter(parameters: parsed, limit: 16384, packetBytes: 512)
    XCTAssertTrue(writer.append(frame(100, seed: 1)))
    XCTAssertTrue(writer.append(frame(200, seed: 2)))
    let good = writer.finish(sequence: 3)
    XCTAssertEqual(networkBlockFrames(good, maximumFrameBytes: 1514)?.count, 2)
    let table = Int(good[10]) | Int(good[11]) << 8
    func broken(_ change: (inout [UInt8]) -> Void) -> [Range<Int>]? {
      var block = good
      change(&block)
      return networkBlockFrames(block, maximumFrameBytes: 1514)
    }
    XCTAssertNil(broken { $0[0] = 0 })  // not a header
    XCTAssertNil(broken { $0[4] = 16 })  // a header of another size
    XCTAssertNil(broken { $0[9] = 0xff })  // longer than what arrived
    XCTAssertNil(broken { $0[10] = 0xfc; $0[11] = 0xff })  // table outside
    XCTAssertNil(broken { $0[10] = 4; $0[11] = 0 })  // table inside the header
    XCTAssertNil(broken { $0[table] = 0 })  // not a table
    XCTAssertNil(broken { $0[table + 4] = 0xf0 })  // table larger than the block
    XCTAssertNil(broken { $0[table + 4] = 12 })  // one entry, so no terminator
    XCTAssertNil(broken { $0[table + 9] = 0xff })  // frame outside the block
    XCTAssertNil(broken { $0[table + 10] = 0xff; $0[table + 11] = 0x7f })  // frame too long
    XCTAssertNil(broken { $0[table + 10] = 4; $0[table + 11] = 0 })  // shorter than a header
    XCTAssertNil(broken { $0[table + 8] = 4; $0[table + 9] = 0 })  // frame over the header
    // A table that names itself as the next one.
    XCTAssertNil(broken { $0[table + 6] = UInt8(table & 0xff); $0[table + 7] = UInt8(table >> 8) })
    XCTAssertNil(networkBlockFrames([], maximumFrameBytes: 1514))
    XCTAssertNil(networkBlockFrames(Array(good.prefix(11)), maximumFrameBytes: 1514))
    XCTAssertNil(networkBlockFrames(Array(good.dropLast(4)), maximumFrameBytes: 1514))
    // A limit below a frame the block holds refuses the block.
    XCTAssertNil(networkBlockFrames(good, maximumFrameBytes: 150))
    // A header alone, pointing at no table, is a block without frames.
    XCTAssertEqual(broken { $0[10] = 0; $0[11] = 0 }, [])
  }

  /// Whatever bytes arrive, decoding ends and every range it gives lies
  /// inside the block.
  func testArbitraryBytesNeverReachOutsideTheBlock() {
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    for round in 0..<20_000 {
      let count = Int(next() % 300)
      var block = (0..<count).map { _ in UInt8(truncatingIfNeeded: next()) }
      // Most random blocks fail at the signature; give many a plausible start.
      if round % 2 == 0, count >= 32 {
        block.replaceSubrange(0..<12, with: [0x4e, 0x43, 0x4d, 0x48, 12, 0, 0, 0, 0, 0, 12, 0])
        block.replaceSubrange(12..<16, with: [0x4e, 0x43, 0x4d, 0x30])
        block[16] = UInt8(16 + 4 * (next() % 4))
        block[17] = 0
        block[19] = 0
        for entry in stride(from: 20, to: min(count - 1, 44), by: 2) { block[entry + 1] = 0 }
      }
      guard let frames = networkBlockFrames(block, maximumFrameBytes: 1514) else { continue }
      for range in frames {
        XCTAssertGreaterThanOrEqual(range.lowerBound, 12)
        XCTAssertLessThanOrEqual(range.upperBound, block.count)
        XCTAssertGreaterThanOrEqual(range.count, 14)
      }
    }
  }
}
