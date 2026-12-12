import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class LoopbackQueueTests: XCTestCase {
  private func withQueue(
    packets: Int, bytes: Int, _ body: (LoopbackQueue) -> Void,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let wordCount = LoopbackQueue.storageWords(packets: packets) else {
      XCTFail("invalid loopback queue geometry", file: file, line: line)
      return
    }
    var words = [UInt64](repeating: 0, count: wordCount)
    var storage = [UInt8](repeating: 0, count: bytes)
    words.withUnsafeMutableBufferPointer { wordStorage in
      storage.withUnsafeMutableBytes { byteStorage in
        guard let queue = LoopbackQueue(
          formatting: wordStorage, bytes: byteStorage, packets: packets)
        else {
          XCTFail("loopback queue did not format", file: file, line: line)
          return
        }
        body(queue)
      }
    }
  }

  private func append(_ queue: LoopbackQueue, _ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { queue.append(PacketBytes($0)) }
  }

  private func frame(_ length: Int, seed: UInt8) -> [UInt8] {
    (0..<length).map { seed &+ UInt8($0) }
  }

  func testFramesDrainInArrivalOrder() {
    withQueue(packets: 4, bytes: 16) { queue in
      XCTAssertTrue(append(queue, [1]))
      XCTAssertTrue(append(queue, [2, 2]))
      XCTAssertTrue(append(queue, [3, 3, 3]))
      var drained: [[UInt8]] = []
      while let frame = queue.first() {
        drained.append(frame.bytes)
        queue.removeFirst()
      }
      XCTAssertEqual(drained, [[1], [2, 2], [3, 3, 3]])
      XCTAssertTrue(queue.isEmpty)
    }
  }

  func testFullPacketAndByteMemoryRefusesWithoutChangingContents() {
    withQueue(packets: 2, bytes: 4) { queue in
      XCTAssertTrue(append(queue, [1, 1, 1]))
      XCTAssertTrue(append(queue, [2]))
      XCTAssertFalse(append(queue, [3]))
      XCTAssertEqual(queue.count, 2)
      XCTAssertEqual(queue.bytesQueued, 4)
      XCTAssertEqual(queue.first()?.bytes, [1, 1, 1])
      queue.removeFirst()
      XCTAssertTrue(append(queue, [3]))
      XCTAssertEqual(queue.first()?.bytes, [2])
    }
  }

  func testFrameCrossingByteRingEndReadsAsOneLogicalFrame() {
    withQueue(packets: 4, bytes: 10) { queue in
      XCTAssertTrue(append(queue, frame(4, seed: 10)))
      XCTAssertTrue(append(queue, frame(4, seed: 20)))
      queue.removeFirst()
      XCTAssertTrue(append(queue, frame(4, seed: 30)))
      queue.removeFirst()
      guard let wrapped = queue.first() else { return XCTFail("wrapped frame missing") }
      XCTAssertEqual(wrapped.first.count, 2)
      XCTAssertEqual(wrapped.second.count, 2)
      XCTAssertEqual(wrapped.bytes, frame(4, seed: 30))
    }
  }

  func testRandomizedUseMatchesFifoOracle() {
    withQueue(packets: 8, bytes: 32) { queue in
      var oracle: [[UInt8]] = []
      var state: UInt64 = 0x853c_49e6_748f_ea9b
      func random(_ bound: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 32) % UInt64(bound))
      }
      for _ in 0..<400 {
        if oracle.isEmpty || random(3) != 0 {
          let payload = frame(random(9), seed: UInt8(truncatingIfNeeded: state))
          if append(queue, payload) { oracle.append(payload) }
        } else {
          queue.removeFirst()
          oracle.removeFirst()
        }
        XCTAssertEqual(queue.count, oracle.count)
      }
      var drained: [[UInt8]] = []
      while let frame = queue.first() {
        drained.append(frame.bytes)
        queue.removeFirst()
      }
      XCTAssertEqual(drained, oracle)
    }
  }

  func testMovePreservesOrderAcrossOwnerStorage() {
    withQueue(packets: 4, bytes: 12) { source in
      withQueue(packets: 4, bytes: 12) { destination in
        XCTAssertTrue(append(source, [1, 2]))
        XCTAssertTrue(append(source, [3]))
        XCTAssertTrue(source.move(into: destination))
        XCTAssertTrue(source.isEmpty)
        XCTAssertEqual(destination.first()?.bytes, [1, 2])
        destination.removeFirst()
        XCTAssertEqual(destination.first()?.bytes, [3])
      }
    }
  }
}
