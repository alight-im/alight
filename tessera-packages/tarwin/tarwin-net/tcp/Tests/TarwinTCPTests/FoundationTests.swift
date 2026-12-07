@testable import TarwinTCP
import XCTest

final class TcpFoundationTests: XCTestCase {
  func testSequenceOrderingAndRangesWrap() {
    let before = TcpSequenceNumber(UInt32.max - 3)
    let after = TcpSequenceNumber(5)
    XCTAssertTrue(before.isBefore(after))
    XCTAssertTrue(after.isAfter(before))
    XCTAssertEqual(before.bytesForward(to: after), 9)

    let range = TcpSequenceRange(start: before, length: 9)
    XCTAssertEqual(range.length, 9)
    XCTAssertTrue(range.contains(before))
    XCTAssertTrue(range.contains(TcpSequenceNumber(4)))
    XCTAssertFalse(range.contains(after))

    let overlap = TcpSequenceRange(start: TcpSequenceNumber(UInt32.max - 1), length: 4)
    XCTAssertEqual(range.intersection(overlap)?.length, 4)
  }

  func testSackSetMergesTouchingBlocksAndCountsCoverageOnce() {
    var sacks = TcpSackSet()
    sacks.insert(TcpSequenceRange(start: TcpSequenceNumber(100), length: 10))
    sacks.insert(TcpSequenceRange(start: TcpSequenceNumber(110), length: 10))
    sacks.insert(TcpSequenceRange(start: TcpSequenceNumber(105), length: 10))
    XCTAssertEqual(sacks.count, 1)
    XCTAssertEqual(sacks.coverage(of: TcpSequenceRange(start: TcpSequenceNumber(100), length: 20)), 20)

    sacks.insert(TcpSequenceRange(start: TcpSequenceNumber(130), length: 10))
    XCTAssertEqual(sacks.count, 2)
    XCTAssertEqual(sacks.coverage(of: TcpSequenceRange(start: TcpSequenceNumber(90), length: 60)), 30)
  }

  func testWireHeaderRoundTripWithOptions() {
    var options = TcpHeaderOptions()
    options.maximumSegmentSize = 1440
    options.windowScale = 7
    options.sackPermitted = true
    options.timestamp = (value: 0x0102_0304, echo: 0xa0b0_c0d0)
    options.sacks.insert(TcpSequenceRange(start: TcpSequenceNumber(1000), end: TcpSequenceNumber(1040)))

    var output = [UInt8](repeating: 0, count: 256)
    let payloadBytes: [UInt8] = [1, 2, 3, 4, 5]
    let written = output.withUnsafeMutableBufferPointer { out in
      payloadBytes.withUnsafeBufferPointer { payload in
        tcpWriteSegment(
          into: out, sourcePort: 1234, destinationPort: 80,
          sequence: TcpSequenceNumber(42), acknowledgment: TcpSequenceNumber(77),
          flags: [.ack, .psh], window: 4096, options: options, payload: payload)
      }
    }
    guard let length = written else { return XCTFail("segment did not fit") }
    let parsed = output.withUnsafeBufferPointer { bytes in
      TcpSegmentView(bytes: UnsafeBufferPointer(start: bytes.baseAddress, count: length))
    }
    guard let segment = parsed else { return XCTFail("written segment did not parse") }
    XCTAssertEqual(segment.sourcePort, 1234)
    XCTAssertEqual(segment.destinationPort, 80)
    XCTAssertEqual(segment.sequence, TcpSequenceNumber(42))
    XCTAssertEqual(segment.acknowledgment, TcpSequenceNumber(77))
    XCTAssertTrue(segment.flags.contains(.ack))
    XCTAssertEqual(segment.window, 4096)
    XCTAssertEqual(Array(segment.payload), payloadBytes)

    var iterator = segment.makeOptionIterator()
    var sawMss = false, sawScale = false, sawSackPermitted = false, sawTimestamp = false
    var sawSack = false
    while let option = iterator.next() {
      switch option {
      case .maximumSegmentSize(1440): sawMss = true
      case .windowScale(7): sawScale = true
      case .sackPermitted: sawSackPermitted = true
      case .timestamp(value: 0x0102_0304, echo: 0xa0b0_c0d0): sawTimestamp = true
      case .sackBlock(let block):
        if block.start == TcpSequenceNumber(1000), block.end == TcpSequenceNumber(1040) { sawSack = true }
      default: break
      }
    }
    XCTAssertTrue(sawMss && sawScale && sawSackPermitted && sawTimestamp && sawSack)
  }

  func testMalformedOptionLengthIsRefused() {
    var bytes = [UInt8](repeating: 0, count: 24)
    bytes[12] = 6 << 4  // 24-byte header, four option bytes
    bytes[20] = 8      // timestamp kind
    bytes[21] = 3      // impossible length for the option and framing here
    let parsed = bytes.withUnsafeBufferPointer { TcpSegmentView(bytes: $0) }
    XCTAssertNil(parsed)
  }

  func testChecksumAcrossOddSpanBoundariesMatchesContiguousChecksum() {
    let first: [UInt8] = [1, 2, 3]
    let second: [UInt8] = [4, 5, 6, 7]
    var split = TcpInternetChecksum()
    first.withUnsafeBufferPointer { split.append($0) }
    second.withUnsafeBufferPointer { split.append($0) }
    var whole = TcpInternetChecksum()
    (first + second).withUnsafeBufferPointer { whole.append($0) }
    XCTAssertEqual(split.finish(), whole.finish())
  }

  func testSendBufferRetainsRetransmissionBytesAcrossWrapAndAcknowledgment() {
    var storage = [UInt8](repeating: 0, count: 16)
    storage.withUnsafeMutableBufferPointer { raw in
      let bytes = UnsafeMutableRawBufferPointer(raw)
      guard var buffer = TcpSendBuffer(bytes: bytes, firstSequence: TcpSequenceNumber(100)) else {
        return XCTFail("valid send buffer rejected")
      }
      let input = Array(UInt8(0)..<UInt8(12))
      input.withUnsafeBufferPointer { XCTAssertEqual(buffer.append($0), 12) }
      XCTAssertEqual(buffer.discardThrough(TcpSequenceNumber(104)), 4)
      input.withUnsafeBufferPointer { XCTAssertEqual(buffer.append($0), 8) }

      var copy = [UInt8](repeating: 0, count: 12)
      let range = TcpSequenceRange(start: TcpSequenceNumber(104), length: 12)
      let copied = copy.withUnsafeMutableBufferPointer { out in
        buffer.copy(range: range, into: out)
      }
      XCTAssertTrue(copied)
      XCTAssertEqual(copy, Array(input[4...]) + input[0...3])
    }
  }

  func testReassemblyReceiverSwsWithholdsSmallRightEdgeGrowth() {
    var storage = [UInt8](repeating: 0, count: 16)
    var bitWords = [UInt64](repeating: 0, count: 1)
    storage.withUnsafeMutableBufferPointer { rawStorage in
      bitWords.withUnsafeMutableBufferPointer { bits in
        guard var window = TcpReassemblyWindow(
          bytes: UnsafeMutableRawBufferPointer(rawStorage), bits: bits,
          receiveNext: TcpSequenceNumber(1000), sillyWindowAvoidanceUnit: 536)
        else { return XCTFail("valid reassembly window rejected") }
        XCTAssertEqual(window.advertisedWindow, 16)

        let fill = [UInt8](repeating: 7, count: 16)
        fill.withUnsafeBufferPointer {
          let inserted = window.insert(sequence: TcpSequenceNumber(1000), payload: $0)
          XCTAssertEqual(inserted.newlyReceivedBytes, 16)
        }
        XCTAssertEqual(window.advertisedWindow, 0)

        var output = [UInt8](repeating: 0, count: 4)
        XCTAssertEqual(output.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }, 4)
        XCTAssertEqual(window.freeBytes, 4)
        XCTAssertEqual(window.advertisedWindow, 0,
          "four bytes of a sixteen-byte window remain below the half-buffer SWS increment")
        XCTAssertEqual(output.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }, 4)
        XCTAssertEqual(window.advertisedWindow, 8,
          "the accumulated half-buffer increment reopens exactly the free memory")
        XCTAssertEqual(window.receiveRightEdge, TcpSequenceNumber(1024))

        let refill = [UInt8](repeating: 8, count: 8)
        refill.withUnsafeBufferPointer {
          let inserted = window.insert(sequence: TcpSequenceNumber(1016), payload: $0)
          XCTAssertEqual(inserted.newlyReceivedBytes, 8)
        }
        XCTAssertEqual(window.advertisedWindow, 0)
      }
    }
  }

  func testReassemblyTracksOutOfOrderDuplicatesAndConflicts() {
    var storage = [UInt8](repeating: 0, count: 16)
    var bitWords = [UInt64](repeating: 0, count: 1)
    storage.withUnsafeMutableBufferPointer { rawStorage in
      bitWords.withUnsafeMutableBufferPointer { bits in
        guard var window = TcpReassemblyWindow(
          bytes: UnsafeMutableRawBufferPointer(rawStorage), bits: bits,
          receiveNext: TcpSequenceNumber(1000))
        else { return XCTFail("valid reassembly window rejected") }

        let first: [UInt8] = [1, 2, 3, 4]
        first.withUnsafeBufferPointer {
          let inserted = window.insert(sequence: TcpSequenceNumber(1004), payload: $0)
          XCTAssertEqual(inserted.newlyReceivedBytes, 4)
        }
        XCTAssertTrue(window.hasOutOfOrderBytes)
        XCTAssertEqual(window.sackBlocks().count, 1)

        first.withUnsafeBufferPointer {
          let duplicate = window.insert(sequence: TcpSequenceNumber(1004), payload: $0)
          XCTAssertEqual(duplicate.duplicateBytes, 4)
          XCTAssertFalse(duplicate.conflictingOverlap)
        }
        let conflicting: [UInt8] = [9, 2, 3, 4]
        conflicting.withUnsafeBufferPointer {
          let conflict = window.insert(sequence: TcpSequenceNumber(1004), payload: $0)
          XCTAssertTrue(conflict.conflictingOverlap)
        }

        let contiguous: [UInt8] = [8, 7, 6, 5]
        contiguous.withUnsafeBufferPointer {
          _ = window.insert(sequence: TcpSequenceNumber(1000), payload: $0)
        }
        var output = [UInt8](repeating: 0, count: 8)
        let taken = output.withUnsafeMutableBufferPointer { window.takeContiguous(into: $0) }
        XCTAssertEqual(taken, 8)
        XCTAssertEqual(output, [8, 7, 6, 5, 1, 2, 3, 4])
        XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1008))
        XCTAssertFalse(window.hasOutOfOrderBytes)
      }
    }
  }

  func testOverlappingRetransmissionScansPastDuplicatesToFillLaterHoles() {
    var storage = [UInt8](repeating: 0, count: 16)
    var bitWords = [UInt64](repeating: 0, count: 1)
    storage.withUnsafeMutableBufferPointer { rawStorage in
      bitWords.withUnsafeMutableBufferPointer { bits in
        guard var window = TcpReassemblyWindow(
          bytes: UnsafeMutableRawBufferPointer(rawStorage), bits: bits,
          receiveNext: TcpSequenceNumber(1000))
        else { return XCTFail("valid reassembly window rejected") }

        let tail = [UInt8](repeating: 3, count: 4)
        tail.withUnsafeBufferPointer {
          XCTAssertEqual(window.insert(sequence: TcpSequenceNumber(1012), payload: $0).newlyReceivedBytes, 4)
        }
        XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1000))

        // A retransmitted whole-window segment begins with twelve bytes of
        // empty sequence space and ends in the occupied tail. Its full range
        // is inside the advertised edge; occupancy must decide duplication
        // byte by byte rather than free-memory length truncating the scan.
        let whole = [UInt8](repeating: 3, count: 16)
        let inserted = whole.withUnsafeBufferPointer {
          window.insert(sequence: TcpSequenceNumber(1000), payload: $0)
        }
        XCTAssertEqual(inserted.clippedBytes, 0)
        XCTAssertEqual(inserted.newlyReceivedBytes, 12)
        XCTAssertEqual(inserted.duplicateBytes, 4)
        XCTAssertFalse(inserted.conflictingOverlap)
        XCTAssertEqual(window.receiveNext, TcpSequenceNumber(1016))
        XCTAssertFalse(window.hasOutOfOrderBytes)
      }
    }
  }
}
