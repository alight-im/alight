import TarwinIPC
import TarwinIPCChannels
import TarwinObject
import XCTest

/// §16.1 as an executable reference model: a channel is a bounded FIFO of
/// whole messages. A naive array of byte arrays is driven with the same
/// deterministic stream as the circular `ChannelQueue`; statuses, payloads
/// and the readable/writable signals have to agree at every step, across
/// wrap-around of both the message ring and the byte ring.
final class ChannelQueueModelTests: XCTestCase {
  private struct Generator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9e37_79b9_7f4a_7c15
      var z = state
      z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
      z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
      return z ^ (z >> 31)
    }
    mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
  }

  private func run(seed: UInt64, messages: Int, byteQuota: Int, steps: Int) {
    var random = Generator(state: seed)
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: messages)
    lengths.initialize(repeating: ChannelSize())
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: byteQuota, alignment: 8)
    payload.initializeMemory(as: UInt8.self, repeating: 0)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: messages * 64)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    var table = HandleTable(storage: cells, salt: 5)!
    var queue = ChannelQueue(lengths: lengths, bytes: payload, grants: grants)!
    defer {
      queue.closeReceiver { _ in XCTFail("no handle was ever queued") }
      table.drain { _ in XCTFail() }
      cells.deinitialize()
      cells.deallocate()
      grants.deallocate()
      lengths.deinitialize()
      lengths.deallocate()
      payload.deallocate()
    }

    var model: [[UInt8]] = []
    var modelBytes = 0
    var senderClosed = false
    var delivered = 0
    var accepted = 0
    let none = UnsafeBufferPointer<UInt64>(start: nil, count: 0)

    for step in 0..<steps {
      switch random.below(100) {
      case 0..<52:
        let count = random.below(byteQuota / 2 + 2)
        var bytes = [UInt8](repeating: 0, count: count)
        for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: random.next()) }
        let status = bytes.withUnsafeBytes {
          queue.write($0, names: none, from: &table, invalidate: { _ in }) { _ in XCTFail() }
        }
        let expected: ChannelStatus
        if senderClosed {
          expected = .peerClosed
        } else if model.count == messages || count > byteQuota - modelBytes
          || modelBytes == byteQuota
        {
          expected = .shouldWait
        } else {
          expected = .ok
          model.append(bytes)
          modelBytes += count
          accepted += 1
        }
        XCTAssertEqual(status, expected, "write \(count), seed \(seed) step \(step)")
      case 52..<60:
        // A receiver that offers too little room learns the size and the
        // message stays queued, whole and first.
        guard let head = model.first, !head.isEmpty else { continue }
        var small = [UInt8](repeating: 0, count: head.count - 1)
        var size = ChannelSize()
        let status = small.withUnsafeMutableBytes {
          queue.read(
            into: $0, names: UnsafeMutableBufferPointer(start: nil, count: 0), to: &table,
            size: &size)
        }
        XCTAssertEqual(
          status, .bufferTooSmall(bytes: head.count, handles: 0), "seed \(seed) step \(step)")
      case 60..<98:
        var data = [UInt8](repeating: 0, count: byteQuota)
        var size = ChannelSize()
        let status = data.withUnsafeMutableBytes {
          queue.read(
            into: $0, names: UnsafeMutableBufferPointer(start: nil, count: 0), to: &table,
            size: &size)
        }
        if model.isEmpty {
          // An empty channel whose writer is gone reports the closure;
          // queued messages are always delivered first.
          XCTAssertEqual(
            status, senderClosed ? .peerClosed : .shouldWait, "read, seed \(seed) step \(step)")
        } else {
          XCTAssertEqual(status, .ok, "read, seed \(seed) step \(step)")
          let head = model.removeFirst()
          modelBytes -= head.count
          delivered += 1
          XCTAssertEqual(size.bytes, head.count)
          XCTAssertEqual(Array(data.prefix(size.bytes)), head, "seed \(seed) step \(step)")
        }
      default:
        if random.below(40) == 0 {
          queue.closeSender()
          senderClosed = true
        }
      }
      XCTAssertEqual(queue.count, model.count, "seed \(seed) step \(step)")
      XCTAssertEqual(queue.usedBytes, modelBytes, "seed \(seed) step \(step)")
      XCTAssertEqual(queue.readable, !model.isEmpty)
      XCTAssertEqual(
        queue.writable, !senderClosed && model.count < messages && modelBytes < byteQuota,
        "writable, seed \(seed) step \(step)")
      XCTAssertEqual(queue.nextSize?.bytes, model.first?.count)
    }
    XCTAssertEqual(delivered + model.count, accepted, "a message was lost, seed \(seed)")
  }

  func testBoundedFIFOAgreesWithReferenceModel() {
    for seed in 1...30 {
      run(
        seed: UInt64(seed), messages: 1 + seed % 9, byteQuota: 24 + 37 * (seed % 7),
        steps: 4_000)
    }
  }
}
