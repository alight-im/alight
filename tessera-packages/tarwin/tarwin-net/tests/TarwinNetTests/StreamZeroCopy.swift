import TarwinNetIPv6
import TarwinNetWire
import XCTest

@testable import TarwinNet

/// Sender memory and the composition's transmit pins for stream sends by
/// reference. It counts every byte read out of the memory, so a test can
/// tell a transmission that copied from one that did not.
private final class SenderMemory {
  var bytes: [UInt8]
  var readable = true
  var bytesRead = 0
  var checksummed = 0
  var pins: [UInt64: (header: [UInt8], offset: Int, count: Int)] = [:]
  var pinsMade = 0
  var pinsReleased = 0
  var nextPin: UInt64 = 0
  var outcomes: [Bool] = []

  init(_ bytes: [UInt8]) { self.bytes = bytes }

  var source: StreamSendSource {
    StreamSendSource(
      read: { offset, count in
        guard self.readable, offset + count <= self.bytes.count else { return nil }
        self.bytesRead += count
        return Array(self.bytes[offset..<offset + count])
      },
      checksum: { offset, count in
        guard self.readable, offset + count <= self.bytes.count else { return nil }
        self.checksummed += count
        return sumBytes(self.bytes, offset, count, 0)
      },
      pin: { header, offset, count in
        guard self.readable else { return nil }
        self.nextPin += 1
        self.pinsMade += 1
        self.pins[self.nextPin] = (header, offset, count)
        return TransmitScatterPin(
          token: self.nextPin, memory: 7, listOffset: self.nextPin * 64,
          vectors: [
            NetDmaVector(address: 0x1000, bytes: UInt32(header.count)),
            NetDmaVector(address: 0x10_0000 + UInt64(offset), bytes: UInt32(count)),
          ])
      },
      releasePin: { token in
        self.pins[token] = nil
        self.pinsReleased += 1
      },
      released: { self.outcomes.append($0) })
  }
}

final class StreamZeroCopyTests: XCTestCase {
  private let clientBits: UInt64 = 1 << 1
  private let endpoint: UInt64 = 21

  private func pattern(_ count: Int, seed: UInt8 = 3) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed) &+ $0 / 251) }
  }

  /// A worker with one stream established to a peer the test plays.
  private func established(
    bridge: NetTxBridge?, offloads: InterfaceOffloads? = nil, streamSourceCapacity: Int? = nil
  ) -> NetWorker {
    let worker = NetWorker(
      capacity: 8, interface: 1, epoch: 1, bridge: bridge, entropy: { (77, nil) },
      interfaceOffloads: offloads, streamSourceCapacity: streamSourceCapacity)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, 2], prefixLength: 24)!
    ])
    XCTAssertTrue(worker.createEndpoint(koid: endpoint))
    XCTAssertNil(
      worker.bindEndpoint(endpoint, local: [192, 0, 2, 2], port: 0x8144, entitlements: clientBits))
    guard
      case .success = worker.connectEndpoint(
        endpoint, remote: [192, 0, 2, 1], remotePort: 80, localPort: 0x8144,
        initialSequence: 1000, receiveBytes: 4096, retries: 3, entitlements: clientBits, at: 0)
    else {
      XCTFail("connect refused")
      return worker
    }
    _ = sent(worker, bridge, nil, at: 0)
    worker.deliver(wire(70, [], flags: 18, ack: 1001, window: 60000))
    worker.runPass(at: 1)
    _ = sent(worker, bridge, nil, at: 1)
    XCTAssertEqual(worker.streamState(endpoint), .established)
    return worker
  }

  /// Everything the interface transmits now, as wire packets. A scatter
  /// packet is its header followed by the sender memory its pin names.
  private func sent(
    _ worker: NetWorker, _ bridge: NetTxBridge?, _ memory: SenderMemory?, at now: UInt64
  ) -> [[UInt8]] {
    guard let bridge else { return worker.drainDriver().map(\.bytes) }
    var packets: [[UInt8]] = []
    var progress = true
    while progress {
      progress = false
      if bridge.drain(at: now, congested: false, transmit: { bytes, _, _, _, _ in
        packets.append(Array(bytes))
        return true
      }) > 0 { progress = true }
      var resolved: (header: [UInt8], offset: Int, count: Int)?
      if bridge.drainScatter(
        at: now, congested: false,
        readVectors: { pin in
          resolved = memory?.pins[pin]
          return worker.referencedTransmitVectors(pin: pin)
        },
        transmit: { vectors, _, _, _, _ in
          guard let memory, let pin = resolved,
            vectors.count == 2, Int(vectors[0].bytes) == pin.header.count,
            Int(vectors[1].bytes) == pin.count
          else { return false }
          packets.append(pin.header + memory.bytes[pin.offset..<pin.offset + pin.count])
          return true
        }) > 0
      { progress = true }
    }
    return packets
  }

  /// Play the peer until the stream has nothing more to send: collect
  /// payload in sequence order and acknowledge it. Every packet must decode
  /// with a valid checksum.
  private func exchange(
    _ worker: NetWorker, _ bridge: NetTxBridge?, _ memory: SenderMemory?, from start: UInt64,
    received: inout [UInt8], acknowledge: Bool = true
  ) -> UInt64 {
    var now = start
    var idle = 0
    while idle < 3 {
      now += 1_000_000
      worker.runPass(at: now)
      var progressed = false
      for packet in sent(worker, bridge, memory, at: now + 1_000_000_000) {
        guard let segment = tcpSegment(packet) else {
          XCTFail("transmitted packet does not decode")
          continue
        }
        let expected = 1001 &+ UInt32(received.count)
        if !segment.payload.isEmpty, segment.sequence == expected {
          received += segment.payload
          progressed = true
        }
      }
      if progressed, acknowledge {
        worker.deliver(
          wire(71, [], ack: 1001 &+ UInt32(received.count), window: 60000))
      }
      idle = progressed ? 0 : idle + 1
    }
    return now
  }

  /// A full output reference ring is backpressure for zero-copy, not loss:
  /// the worker refuses the pinned write without retaining its source, and
  /// the caller's copy fallback enters the ordinary kernel-owned send path.
  func testFullOutputReferenceRingIsRefusedSoTheCallerCopies() {
    let worker = established(bridge: nil)
    var accepted = 0
    for index in 0..<(TcpConnectionLayout.referenceRecords + 1) {
      let memory = SenderMemory([UInt8(truncatingIfNeeded: index)])
      if worker.sendStreamReferenced(endpoint, bytes: 1, at: UInt64(2 + index), source: memory.source)
        != nil
      {
        accepted += 1
      }
    }
    // The first byte published while no payload was outstanding; Nagle then
    // holds the following one-byte references behind it until every fixed
    // output record is taken.
    XCTAssertEqual(accepted, TcpConnectionLayout.referenceRecords + 1)
    let refused = SenderMemory(pattern(20_000))
    XCTAssertNil(
      worker.sendStreamReferenced(
        endpoint, bytes: refused.bytes.count, at: 100, source: refused.source))
    XCTAssertTrue(refused.outcomes.isEmpty)
    XCTAssertEqual(worker.streamSourceCount, accepted)
    let copied = pattern(1000, seed: 9)
    XCTAssertEqual(worker.writeStream(endpoint, copied[...], at: 101, drain: false), copied.count)
  }

  func testFullFixedSourceRegistrySelectsTheCopyFallback() {
    let worker = established(bridge: nil, streamSourceCapacity: 1)
    XCTAssertEqual(worker.streamSourceCapacity, 1)
    let first = SenderMemory(pattern(100))
    XCTAssertNotNil(worker.sendStreamReferenced(endpoint, bytes: 100, at: 2, source: first.source))
    XCTAssertEqual(worker.streamSourceCount, 1)
    let second = SenderMemory(pattern(100))
    XCTAssertNil(worker.sendStreamReferenced(endpoint, bytes: 100, at: 3, source: second.source))
    XCTAssertTrue(second.outcomes.isEmpty)
    XCTAssertEqual(worker.streamSourceCount, 1)
  }

  func testLargeSendTransmitsFromSenderMemoryAndCompletesWhenAcknowledged() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge)
    let memory = SenderMemory(pattern(200_001))
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    var received: [UInt8] = []
    var now = exchange(worker, bridge, memory, from: 2, received: &received, acknowledge: false)
    XCTAssertFalse(received.isEmpty)
    XCTAssertTrue(memory.outcomes.isEmpty, "completed before the peer acknowledged")
    worker.deliver(wire(71, [], ack: 1001 &+ UInt32(received.count), window: 60000))
    now = exchange(worker, bridge, memory, from: now, received: &received)
    XCTAssertEqual(received, memory.bytes)
    XCTAssertEqual(memory.outcomes, [true])
    XCTAssertEqual(memory.bytesRead, 0, "the stack copied sender memory")
    XCTAssertEqual(worker.copiedStreamSegments, 0)
    XCTAssertGreaterThan(worker.referencedStreamSegments, 0)
    XCTAssertEqual(memory.pinsMade, memory.pinsReleased)
    XCTAssertEqual(worker.streamSourceCount, 0)
  }

  func testChecksumOffloadLeavesThePayloadUntouched() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge, offloads: InterfaceOffloads(rawValue: 1))
    let memory = SenderMemory(pattern(50_000))
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    var now: UInt64 = 2
    var acked = 0
    var idle = 0
    var received: [UInt8] = []
    while idle < 3 {
      now += 1_000_000
      worker.runPass(at: now)
      let before = received.count
      for packet in sent(worker, bridge, memory, at: now + 1_000_000_000) {
        // The interface completes the checksum, so the test accepts the seed.
        guard let segment = tcpSegment(packet, checksumValidated: true) else { continue }
        if segment.sequence == 1001 &+ UInt32(received.count) { received += segment.payload }
      }
      if received.count > acked {
        acked = received.count
        worker.deliver(wire(71, [], ack: 1001 &+ UInt32(acked), window: 60000))
      }
      idle = received.count > before ? 0 : idle + 1
    }
    XCTAssertEqual(received, memory.bytes)
    XCTAssertEqual(memory.outcomes, [true])
    XCTAssertEqual(memory.bytesRead, 0)
    XCTAssertEqual(memory.checksummed, 0, "the stack summed a payload the interface sums")
  }

  func testSegmentationOffloadCarriesManySegmentsInOneReferencedPacket() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge, offloads: InterfaceOffloads(rawValue: 3))
    let memory = SenderMemory(pattern(60_000))
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    var now: UInt64 = 2
    var idle = 0
    var largest = 0
    var received: [UInt8] = []
    while idle < 3 {
      now += 1_000_000
      worker.runPass(at: now)
      let before = received.count
      for packet in sent(worker, bridge, memory, at: now + 1_000_000_000) {
        guard let segment = tcpSegment(packet, checksumValidated: true) else { continue }
        if segment.sequence == 1001 &+ UInt32(received.count) {
          received += segment.payload
          largest = max(largest, segment.payload.count)
        }
      }
      if received.count > before {
        worker.deliver(wire(71, [], ack: 1001 &+ UInt32(received.count), window: 60000))
      }
      idle = received.count > before ? 0 : idle + 1
    }
    XCTAssertEqual(received, memory.bytes)
    XCTAssertEqual(memory.outcomes, [true])
    XCTAssertEqual(memory.bytesRead, 0)
    XCTAssertEqual(memory.checksummed, 0)
    // One published packet covered several of the stream's segments.
    XCTAssertGreaterThan(largest, 2 * 536)
  }

  func testLostSegmentIsRetransmittedFromSenderMemory() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge)
    let memory = SenderMemory(pattern(30_000))
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    worker.runPass(at: 3)
    let first = sent(worker, bridge, memory, at: 1_000_000_000).compactMap { tcpSegment($0) }
    guard let head = first.first(where: { $0.sequence == 1001 && !$0.payload.isEmpty }) else {
      return XCTFail("no first segment")
    }
    // The peer acknowledges nothing: the first flight is lost.
    var resent: TcpSegment?
    var now: UInt64 = 3
    for _ in 0..<40 where resent == nil {
      now = worker.nextDeadline() ?? now + 1_000_000_000
      worker.runPass(at: now)
      resent = sent(worker, bridge, memory, at: now + 1_000_000_000).compactMap { tcpSegment($0) }
        .first { $0.sequence == 1001 && !$0.payload.isEmpty }
    }
    guard let resent else { return XCTFail("no retransmission") }
    XCTAssertEqual(Array(resent.payload), Array(memory.bytes.prefix(resent.payload.count)))
    XCTAssertEqual(resent.payload.count, head.payload.count)
    XCTAssertEqual(memory.bytesRead, 0)
    XCTAssertTrue(memory.outcomes.isEmpty)

    var received = Array(resent.payload)
    worker.deliver(wire(71, [], ack: 1001 &+ UInt32(received.count), window: 60000))
    _ = exchange(worker, bridge, memory, from: now, received: &received)
    XCTAssertEqual(received, memory.bytes)
    XCTAssertEqual(memory.outcomes, [true])
    XCTAssertEqual(memory.bytesRead, 0)
  }

  func testWrittenBytesAroundAReferencedRangeKeepStreamOrder() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge)
    let before = pattern(700, seed: 9), after = pattern(900, seed: 40)
    let memory = SenderMemory(pattern(20_000))
    XCTAssertEqual(worker.writeStream(endpoint, before[...], at: 2), before.count)
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    XCTAssertEqual(worker.writeStream(endpoint, after[...], at: 2), after.count)
    var received: [UInt8] = []
    _ = exchange(worker, bridge, memory, from: 2, received: &received)
    XCTAssertEqual(received, before + memory.bytes + after)
    XCTAssertEqual(memory.outcomes, [true])
    XCTAssertEqual(memory.bytesRead, 0)
  }

  func testInterfaceWithoutScatterTransmitGetsWholePackets() {
    // No transmit bridge: the driver queue takes contiguous packets only.
    let worker = established(bridge: nil)
    let memory = SenderMemory(pattern(12_345))
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    var received: [UInt8] = []
    _ = exchange(worker, nil, memory, from: 2, received: &received)
    XCTAssertEqual(received, memory.bytes)
    XCTAssertEqual(memory.outcomes, [true])
    XCTAssertEqual(worker.referencedStreamSegments, 0)
    XCTAssertGreaterThan(worker.copiedStreamSegments, 0)
    XCTAssertEqual(memory.pinsMade, 0)
  }

  func testWithdrawnSourceIsCopiedOnceAndNeverReadAgain() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge)
    let memory = SenderMemory(pattern(40_000))
    guard
      let token = worker.sendStreamReferenced(
        endpoint, bytes: memory.bytes.count, at: 2, source: memory.source)
    else { return XCTFail("refused") }
    var received: [UInt8] = []
    var now = exchange(worker, bridge, memory, from: 2, received: &received, acknowledge: false)
    let delivered = received.count
    XCTAssertGreaterThan(delivered, 0)
    XCTAssertLessThan(delivered, memory.bytes.count)
    worker.deliver(wire(71, [], ack: 1001 &+ UInt32(delivered), window: 60000))
    worker.runPass(at: now + 1)
    // Segments this pass queued leave the interface, unacknowledged.
    _ = sent(worker, bridge, memory, at: now + 1_000_000_000)

    worker.withdrawStreamSource(token, endpoint: endpoint)
    XCTAssertEqual(worker.streamSourceCount, 0)
    // Only what the peer has not acknowledged is copied.
    XCTAssertLessThanOrEqual(memory.bytesRead, memory.bytes.count - delivered)
    let copied = memory.bytesRead
    let expected = memory.bytes
    // The sender reuses its memory.
    memory.readable = false
    memory.bytes = [UInt8](repeating: 0xee, count: expected.count)
    let pinsBefore = memory.pinsMade

    // The peer lost those segments; the stream repairs them from its copy.
    for _ in 0..<60 where received.count < expected.count {
      now += 1_000_000_000
      now = exchange(worker, bridge, memory, from: now, received: &received)
    }
    XCTAssertEqual(received, expected)
    XCTAssertEqual(memory.bytesRead, copied)
    XCTAssertEqual(memory.pinsMade, pinsBefore)
    XCTAssertTrue(memory.outcomes.isEmpty, "a withdrawn source is not reported")
    XCTAssertEqual(worker.streamState(endpoint), .established)
  }

  func testWithdrawingUnreadableMemoryResetsTheConnection() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge)
    let memory = SenderMemory(pattern(40_000))
    guard
      let token = worker.sendStreamReferenced(
        endpoint, bytes: memory.bytes.count, at: 2, source: memory.source)
    else { return XCTFail("refused") }
    worker.runPass(at: 3)
    _ = sent(worker, bridge, memory, at: 1_000_000_000)
    memory.readable = false
    worker.withdrawStreamSource(token, endpoint: endpoint)
    XCTAssertEqual(worker.streamState(endpoint), .reset)
    let reset = sent(worker, bridge, memory, at: 2_000_000_000).compactMap { tcpSegment($0) }
    XCTAssertTrue(reset.contains { $0.flags & 4 != 0 }, "the peer is not told")
    XCTAssertEqual(worker.streamSourceCount, 0)
    worker.runPass(at: 4)
    XCTAssertTrue(memory.outcomes.isEmpty)
  }

  func testPeerResetReleasesTheSourceAsUndelivered() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge)
    let memory = SenderMemory(pattern(40_000))
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    worker.runPass(at: 3)
    _ = sent(worker, bridge, memory, at: 1_000_000_000)
    worker.deliver(wire(71, [], flags: 4, ack: 1001, window: 0))
    worker.runPass(at: 4)
    worker.runPass(at: 5)
    XCTAssertEqual(memory.outcomes, [false])
    XCTAssertEqual(worker.streamSourceCount, 0)
    XCTAssertEqual(memory.pinsMade, memory.pinsReleased)
  }

  func testDestroyingTheEndpointReleasesTheSource() {
    let bridge = NetTxBridge(slots: 64, slotBytes: 2048, queuePackets: 256, queueFlows: 8) { $0 }!
    let worker = established(bridge: bridge)
    let memory = SenderMemory(pattern(40_000))
    XCTAssertNotNil(
      worker.sendStreamReferenced(endpoint, bytes: memory.bytes.count, at: 2, source: memory.source))
    worker.runPass(at: 3)
    worker.revokeEndpoint(endpoint)
    worker.runPass(at: 4)
    XCTAssertEqual(memory.outcomes, [false])
    XCTAssertEqual(worker.streamSourceCount, 0)
  }

  /// A stream holds a source once: a second range of a source it still
  /// holds is refused and the first range's hold is unchanged.
  func testASecondRangeOfASourceStillHeldIsRefused() {
    let worker = established(bridge: nil)
    guard case .stream(let connection, nil)? = worker.endpoints[endpoint] else {
      return XCTFail("no stream")
    }
    let sink = TcpReferenceSink()
    let first = TcpReference(source: 9000, offset: 0, count: 500)
    XCTAssertTrue(worker.pump.writeReferenced(connection, first, sink: sink, at: 2) { _ in true })
    let again = TcpReference(source: 9000, offset: 500, count: 500)
    XCTAssertFalse(worker.pump.writeReferenced(connection, again, sink: sink, at: 3) { _ in true })
    let other = TcpReference(source: 9001, offset: 0, count: 500)
    XCTAssertTrue(worker.pump.writeReferenced(connection, other, sink: sink, at: 4) { _ in true })
    // Acknowledging the first range alone finishes its source.
    worker.deliver(wire(72, [], ack: 1501, window: 60000))
    worker.runPass(at: 5)
    let released = sink.drain()
    XCTAssertEqual(released.map(\.source), [9000])
    XCTAssertEqual(released.map(\.delivered), [true])
  }

  /// Sending by reference reads no sender memory however large the send
  /// is, and its cost per byte does not grow with the send or with the
  /// number of sends outstanding on the connection.
  func testReferencedSendCostDoesNotGrowWithSizeOrOutstandingSends() {
    func run(sends: Int, bytes: Int) -> (seconds: Double, read: Int) {
      let bridge = NetTxBridge(
        slots: 64, slotBytes: 2048, queuePackets: 512, queueFlows: 8) { $0 }!
      let worker = established(bridge: bridge)
      let memory = SenderMemory(pattern(bytes))
      var received = 0
      var queued = 0
      var now: UInt64 = 2
      let clock = ContinuousClock()
      let start = clock.now
      while received < sends * bytes {
        now += 1_000_000
        // Keep the send buffer supplied: several sources are outstanding.
        while queued < sends,
          worker.sendStreamReferenced(endpoint, bytes: bytes, at: now, source: memory.source) != nil
        { queued += 1 }
        worker.runPass(at: now)
        var progressed = false
        _ = bridge.drain(at: now + 1_000_000_000, congested: false) { _, _, _, _, _ in true }
        _ = bridge.drainScatter(
          at: now + 1_000_000_000, congested: false,
          readVectors: { worker.referencedTransmitVectors(pin: $0) },
          transmit: { vectors, _, _, _, _ in
            received += Int(vectors[1].bytes)
            progressed = true
            return true
          })
        _ = bridge.drain(at: now + 1_000_000_000, congested: false) { _, _, _, _, _ in true }
        if progressed {
          worker.deliver(wire(71, [], ack: 1001 &+ UInt32(truncatingIfNeeded: received), window: 60000))
        }
      }
      worker.runPass(at: now + 1)
      XCTAssertEqual(memory.outcomes.count, sends)
      let elapsed = clock.now - start
      return (
        Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18,
        memory.bytesRead
      )
    }
    let small = run(sends: 4, bytes: 64 * 1024)
    let large = run(sends: 64, bytes: 256 * 1024)
    XCTAssertEqual(small.read, 0)
    XCTAssertEqual(large.read, 0)
    let smallPerByte = small.seconds / Double(4 * 64 * 1024)
    let largePerByte = large.seconds / Double(64 * 256 * 1024)
    print(
      "stream reference: \(smallPerByte * 1e9) ns/byte for 256 KiB in 4 sends,",
      "\(largePerByte * 1e9) ns/byte for 16 MiB in 64 sends")
    XCTAssertLessThan(largePerByte, smallPerByte * 4)
  }
}
