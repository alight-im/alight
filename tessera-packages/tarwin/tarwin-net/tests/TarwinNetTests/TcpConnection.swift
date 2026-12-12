import TarwinNetIPv6
import TarwinNet
import XCTest

final class TcpConnectionTests: XCTestCase {
  func testActiveOpenRejectsBadAcksAndRetransmitsOnlyUnackedSuffix() {
    for v6 in [false, true] {
      let syn = tcpSegment(
        wire(
          .max, [], flags: 18, options: [2, 4, 0, 8, 4, 2, 0, 0], v6: v6, ack: 0xffff_fffe,
          window: 6))!
      let path = TcpPath(
        local: syn.destination, remote: syn.source, localPort: syn.destinationPort, remotePort: 80,
        mtu: 1500)!
      var c = TcpConnection(path: path, initialSequence: 0xffff_fffd, receiveBytes: 128)!
      var packets: [TcpSegment] = []
      func emit(_ b: [UInt8]) -> Bool {
        guard let s = tcpSegment(b) else {
          XCTFail("bad output checksum")
          return false
        }
        packets.append(s)
        return true
      }
      XCTAssertFalse(c.connect(at: 0) { _ in false })
      XCTAssertEqual(c.state, .idle)
      XCTAssertTrue(c.connect(at: 0, emit: emit))
      XCTAssertEqual(packets.last?.options.mss, UInt16(v6 ? 1440 : 1460))
      XCTAssertFalse(c.input(syn, at: 1) { _ in false })
      XCTAssertEqual(c.state, .synSent)
      let bad = tcpSegment(wire(3, [], flags: 18, v6: v6, ack: 0))!
      XCTAssertFalse(c.input(bad, at: 1) { _ in true })
      XCTAssertTrue(c.input(syn, at: 10) { _ in true })
      XCTAssertEqual(c.state, .established)
      XCTAssertFalse(c.pump(at: 10) { _ in false })
      XCTAssertTrue(c.pump(at: 10, emit: emit))
      XCTAssertEqual(packets.last?.ack, 0)
      XCTAssertEqual(c.write([0, 1, 2, 3, 4, 5, 6, 7][...], at: 11, emit: emit), 6)
      XCTAssertEqual(c.write([9][...], at: 12, emit: emit), 0)
      func input(
        _ seq: UInt32, _ ack: UInt32, _ time: UInt64, _ flags: UInt8 = 16, _ bytes: [UInt8] = []
      ) -> Bool {
        c.input(tcpSegment(wire(seq, bytes, flags: flags, v6: v6, ack: ack))!, at: time) { _ in true
        }
      }
      XCTAssertTrue(input(0, 100, 13, 16, [88]))
      XCTAssertEqual(c.readable, 0)
      XCTAssertEqual(c.unacknowledged, 6)
      XCTAssertTrue(input(0, 0, 100))
      XCTAssertEqual(c.unacknowledged, 4)
      XCTAssertTrue(c.pump(at: 1_000_000_100, emit: emit))
      XCTAssertEqual(packets.last?.sequence, 0)
      XCTAssertEqual(Array(packets.last!.payload), [2, 3, 4, 5])
      XCTAssertFalse(c.pump(at: 2, emit: emit))
      XCTAssertTrue(input(0, 4, 1_000_000_101, 17, [9, 8]))
      XCTAssertEqual(c.state, .closeWait)
      XCTAssertEqual(c.read(upTo: 5) { Array($0) == [9, 8] }, 2)
      XCTAssertTrue(c.endOfInput)
      XCTAssertTrue(c.finish(at: 1_000_000_102, emit: emit))
      XCTAssertEqual(c.state, .lastAck)
      XCTAssertTrue(input(3, 5, 1_000_000_103))
      XCTAssertEqual(c.state, .closed)
    }
  }

  func testReceiverSwsReopensWireWindowOnlyAfterMssIncrement() {
    let syn = tcpSegment(
      wire(.max, [], flags: 18, options: [2, 4, 0, 3], ack: 5, window: 60000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 8, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(
      c.input(tcpSegment(wire(0, Array(repeating: 7, count: 8), ack: 5, window: 60000))!, at: 2) {
        _ in true
      })
    var windows: [UInt32] = []
    func pump(_ now: UInt64) {
      XCTAssertTrue(
        c.pump(at: now) { bytes in
          if let segment = tcpSegment(bytes) { windows.append(UInt32(segment.window)) }
          return true
        })
    }
    pump(2)
    windows.removeAll()
    for (index, expected) in [0, 0, 3].enumerated() {
      XCTAssertEqual(c.read(upTo: 1) { _ in true }, 1)
      pump(UInt64(3 + index))
      XCTAssertEqual(windows.last, UInt32(expected))
      windows.removeAll()
    }
  }

  func testRetryBudgetAndAbortNeverPublishAfterTerminalState() {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 33092, remotePort: 80, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 30, retries: 1, control: .cubic)!
    XCTAssertTrue(c.connect(at: 10) { _ in true })
    XCTAssertFalse(
      c.pump(at: 1_000_000_009) { _ in
        XCTFail()
        return false
      })
    XCTAssertTrue(c.pump(at: 1_000_000_010) { tcpSegment($0)?.sequence == 4 })
    XCTAssertFalse(
      c.pump(at: 3_000_000_010) { _ in
        XCTFail()
        return false
      })
    XCTAssertEqual(c.state, .timedOut)
    var d = TcpConnection(path: path, initialSequence: 4, receiveBytes: 30)!
    XCTAssertTrue(d.connect(at: 0) { _ in true })
    d.abort()
    XCTAssertEqual(d.state, .reset)
    XCTAssertFalse(
      d.pump(at: .max) { _ in
        XCTFail()
        return false
      })
  }
  func testZeroWindowRstChallengeAndTimeWait() {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 33092, remotePort: 80, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 4)!
    func input(
      _ seq: UInt32, _ ack: UInt32, _ flags: UInt8, _ window: UInt16 = 64, _ now: UInt64 = 2
    ) {
      XCTAssertTrue(
        c.input(tcpSegment(wire(seq, [], flags: flags, ack: ack, window: window))!, at: now) { _ in
          true
        })
    }
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    input(88, 5, 18, 0)
    XCTAssertEqual(
      c.write([][...], at: 2) { _ in
        XCTFail()
        return true
      }, 0)
    input(89, 5, 16)
    input(90, 5, 4)
    XCTAssertEqual(c.state, .established)
    XCTAssertTrue(c.pump(at: 2) { tcpSegment($0)?.ack == 89 })
    XCTAssertTrue(c.finish(at: 2) { tcpSegment($0)?.flags == 17 })
    input(89, 5, 17)
    XCTAssertEqual(c.state, .closing)
    input(90, 6, 16)
    XCTAssertEqual(c.state, .timeWait)
    input(89, 6, 17, 64, 100)
    XCTAssertTrue(c.pump(at: 120_000_000_002) { tcpSegment($0)?.ack == 90 })
    XCTAssertEqual(c.state, .timeWait)
    XCTAssertFalse(c.pump(at: 120_000_000_100) { _ in false })
    XCTAssertEqual(c.state, .closed)
  }
  func testTimeWaitExactResetClosesAndOtherProbesAreSilent() {
    func timeWaited() -> TcpConnection {
      let path = TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 33092, remotePort: 80,
        mtu: 1500)!
      var connection = TcpConnection(path: path, initialSequence: 4, receiveBytes: 4)!
      XCTAssertTrue(connection.connect(at: 0) { _ in true })
      XCTAssertTrue(
        connection.input(
          tcpSegment(wire(88, [], flags: 18, ack: 5, window: 0))!, at: 2) { _ in true })
      XCTAssertTrue(
        connection.input(
          tcpSegment(wire(89, [], flags: 16, ack: 5, window: 64))!, at: 2) { _ in true })
      XCTAssertTrue(connection.finish(at: 2) { _ in true })
      XCTAssertTrue(
        connection.input(
          tcpSegment(wire(89, [], flags: 17, ack: 5, window: 64))!, at: 2) { _ in true })
      XCTAssertTrue(
        connection.input(
          tcpSegment(wire(90, [], flags: 16, ack: 6, window: 64))!, at: 2) { _ in true })
      XCTAssertEqual(connection.state, .timeWait)
      XCTAssertTrue(connection.pump(at: 2) { _ in true })
      return connection
    }
    func reset(_ connection: inout TcpConnection, sequence: UInt32, at now: UInt64) -> Int {
      XCTAssertTrue(
        connection.input(
          tcpSegment(wire(sequence, [], flags: 20, ack: 6, window: 64))!, at: now) { _ in true })
      var count = 0
      _ = connection.pump(at: now) { bytes in
        if tcpSegment(bytes)?.flags == 16 { count += 1 }
        return true
      }
      return count
    }

    var exact = timeWaited()
    XCTAssertEqual(reset(&exact, sequence: 90, at: 3), 0)
    XCTAssertEqual(exact.state, .reset)

    // TIME-WAIT follows the closed receive window after the peer's FIN,
    // so a non-edge reset is outside that window rather than a challenge
    // case. Both it and a farther probe must leave the incarnation intact.
    var probe = timeWaited()
    XCTAssertEqual(reset(&probe, sequence: 91, at: 3), 0)
    XCTAssertEqual(probe.state, .timeWait)

    var outside = timeWaited()
    XCTAssertEqual(reset(&outside, sequence: 95, at: 3), 0)
    XCTAssertEqual(outside.state, .timeWait)
  }

  func testExactEdgeResetAbortsButInWindowResetOnlyChallenges() {
    func opened() -> TcpConnection {
      let syn = tcpSegment(wire(70, [], flags: 18, ack: 1_001, window: 60_000))!
      let path = TcpPath(
        local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
        remotePort: syn.sourcePort, mtu: 1500)!
      var connection = TcpConnection(
        path: path, initialSequence: 1_000, receiveBytes: 4_096, retries: 3, control: .cubic)!
      XCTAssertTrue(connection.connect(at: 0) { _ in true })
      XCTAssertTrue(connection.input(syn, at: 1) { _ in true })
      XCTAssertTrue(connection.pump(at: 1) { _ in true })
      return connection
    }
    func input(_ connection: inout TcpConnection, _ sequence: UInt32, _ flags: UInt8, at now: UInt64) {
      XCTAssertTrue(
        connection.input(
          tcpSegment(wire(sequence, [], flags: flags, ack: 1_001, window: 60_000))!,
          at: now) { _ in true })
    }

    var exact = opened()
    input(&exact, 71, 20, at: 2)
    XCTAssertEqual(exact.state, .reset)
    XCTAssertFalse(
      exact.pump(at: 3) { _ in
        XCTFail("an exact-edge reset was answered")
        return false
      })

    var challenged = opened()
    input(&challenged, 72, 20, at: 2)
    XCTAssertEqual(challenged.state, .established)
    var acknowledgments: [TcpSegment] = []
    XCTAssertTrue(
      challenged.pump(at: 2) { bytes in
        if let segment = tcpSegment(bytes) { acknowledgments.append(segment) }
        return true
      })
    XCTAssertEqual(acknowledgments.count, 1)
    XCTAssertEqual(acknowledgments[0].sequence, 1_001)
    XCTAssertEqual(acknowledgments[0].ack, 71)
    XCTAssertEqual(acknowledgments[0].flags, 16)
  }

  func testChallengeAckRateLimitSuppressesFloodsUntilNextWindow() {
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1_001, window: 60_000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var connection = TcpConnection(
      path: path, initialSequence: 1_000, receiveBytes: 4_096, retries: 3, control: .cubic)!
    connection.challengeAckLimit = 2
    connection.challengeAckInterval = 100
    XCTAssertTrue(connection.connect(at: 0) { _ in true })
    XCTAssertTrue(connection.input(syn, at: 1) { _ in true })
    XCTAssertTrue(connection.pump(at: 1) { _ in true })

    func challenge(at now: UInt64) -> Int {
      XCTAssertTrue(
        connection.input(
          tcpSegment(wire(72, [], flags: 20, ack: 1_001, window: 60_000))!, at: now) { _ in true })
      var count = 0
      _ = connection.pump(at: now) { _ in
        count += 1
        return true
      }
      return count
    }

    XCTAssertEqual(challenge(at: 2), 1)
    XCTAssertEqual(challenge(at: 3), 1)
    XCTAssertEqual(challenge(at: 4), 0)
    XCTAssertEqual(connection.state, .established)
    XCTAssertEqual(challenge(at: 102), 1)
  }

  func testSynchronizedSynChallengesWithoutResetting() {
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1_001, window: 60_000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var connection = TcpConnection(
      path: path, initialSequence: 1_000, receiveBytes: 4_096, retries: 3, control: .cubic)!
    XCTAssertTrue(connection.connect(at: 0) { _ in true })
    XCTAssertTrue(connection.input(syn, at: 1) { _ in true })
    XCTAssertTrue(connection.pump(at: 1) { _ in true })

    XCTAssertTrue(
      connection.input(
        tcpSegment(wire(71, [], flags: 2, ack: 0, window: 60_000))!, at: 2) { _ in true })
    XCTAssertEqual(connection.state, .established)
    var acknowledgments: [TcpSegment] = []
    XCTAssertTrue(
      connection.pump(at: 2) { bytes in
        if let segment = tcpSegment(bytes) { acknowledgments.append(segment) }
        return true
      })
    XCTAssertEqual(acknowledgments.count, 1)
    XCTAssertEqual(acknowledgments[0].sequence, 1_001)
    XCTAssertEqual(acknowledgments[0].ack, 71)
    XCTAssertEqual(acknowledgments[0].flags, 16)
  }

  func testTcpSegmentationPublishesOneSuperframeWithMssGranularAcknowledgement() {
    let syn = tcpSegment(
      wire(
        .max, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 5, window: 60_000))!
    var path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort, remotePort: 80,
      mtu: 1500)!
    path.tcpSegmentationFrameBytes = 8192
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 4096, control: .cubic)!
    var emitted: [[UInt8]] = []
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    let payload = [UInt8](repeating: 7, count: 2920)
    XCTAssertEqual(
      c.write(payload[...], at: 2) { bytes in
        emitted.append(bytes)
        return true
      }, payload.count)
    XCTAssertEqual(emitted.count, 1)
    guard let frame = emitted.first else { return XCTFail("missing TSO frame") }
    XCTAssertEqual(frame.count, 20 + 20 + payload.count)
    XCTAssertEqual(Int(frame[2]) << 8 | Int(frame[3]), frame.count)
    XCTAssertEqual(Array(frame.suffix(payload.count)), payload)
    XCTAssertEqual(c.unacknowledged, UInt32(payload.count))
    XCTAssertTrue(
      c.input(tcpSegment(wire(0, [], ack: 5 + 1460, window: 60_000))!, at: 3) { _ in true })
    XCTAssertEqual(c.unacknowledged, UInt32(payload.count - 1460))
  }

  func testTcpSegmentationPublicationRefusalCommitsNoFlight() {
    let syn = tcpSegment(
      wire(
        .max, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 5, window: 60_000))!
    var path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort, remotePort: 80,
      mtu: 1500)!
    path.tcpSegmentationFrameBytes = 8192
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 4096, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    let payload = [UInt8](repeating: 3, count: 2920)
    XCTAssertEqual(c.write(payload[...], at: 2) { _ in false }, 0)
    XCTAssertEqual(c.unacknowledged, 0)
    var emitted = 0
    XCTAssertEqual(
      c.write(payload[...], at: 2) { _ in
        emitted += 1
        return true
      }, payload.count)
    XCTAssertEqual(emitted, 1)
    XCTAssertEqual(c.unacknowledged, UInt32(payload.count))
  }

  func testLargeWriteWithoutTcpSegmentationKeepsOrdinarySegmentPrefixSemantics() {
    let syn = tcpSegment(
      wire(
        .max, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 5, window: 60_000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort, remotePort: 80,
      mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 4096, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    XCTAssertTrue(c.pump(at: 1) { _ in true })
    var emitted: [[UInt8]] = []
    let offered = [UInt8](repeating: 9, count: 4380)
    XCTAssertEqual(
      c.write(offered[...], at: 2) { bytes in
        emitted.append(bytes)
        return true
      }, 1460)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted.first?.count, 20 + 20 + 1460)
  }

  func testFlightRecordCapacityIsBackpressureUntilAcknowledgment() {
    let syn = tcpSegment(
      wire(.max, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 5, window: 60_000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 128, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    c.corkSmallWrites = false
    var emissions = 0
    func emit(_ bytes: [UInt8]) -> Bool {
      XCTAssertNotNil(tcpSegment(bytes))
      emissions += 1
      return true
    }
    for index in 0..<TcpConnectionLayout.flightRecords {
      XCTAssertEqual(c.write([UInt8(index)][...], at: UInt64(2 + index), emit: emit), 1)
    }
    XCTAssertEqual(emissions, TcpConnectionLayout.flightRecords)
    XCTAssertEqual(c.writableBytes, 0)
    XCTAssertEqual(c.write([250][...], at: 1_000, emit: emit), 0)
    XCTAssertEqual(emissions, TcpConnectionLayout.flightRecords)

    // The first data flight starts after the SYN at sequence 5. Acknowledging
    // its one byte frees exactly one fixed record, and the deferred write is
    // then atomic: emitted and recorded together.
    let acknowledgment = tcpSegment(wire(0, [], flags: 16, ack: 6, window: 60_000))!
    XCTAssertTrue(c.input(acknowledgment, at: 1_001) { _ in true })
    XCTAssertGreaterThan(c.writableBytes, 0)
    XCTAssertEqual(c.write([250][...], at: 1_002, emit: emit), 1)
    XCTAssertEqual(emissions, TcpConnectionLayout.flightRecords + 1)
  }

  func testLastFlightRecordStillAdmitsAnMssPrefixOfATsoWrite() {
    let syn = tcpSegment(
      wire(.max, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 5, window: 60_000))!
    var path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    path.tcpSegmentationFrameBytes = 8192
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 4096, control: .cubic)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    c.corkSmallWrites = false
    var emissions = 0
    func emit(_ bytes: [UInt8]) -> Bool {
      XCTAssertNotNil(tcpSegment(bytes))
      emissions += 1
      return true
    }
    for index in 0..<(TcpConnectionLayout.flightRecords - 1) {
      XCTAssertEqual(c.write([UInt8(index)][...], at: UInt64(2 + index), emit: emit), 1)
    }
    let offered = [UInt8](repeating: 9, count: 4380)
    XCTAssertEqual(c.writableBytes, 1460)
    XCTAssertEqual(c.write(offered[...], at: 1_000, emit: emit), 1460)
    XCTAssertEqual(emissions, TcpConnectionLayout.flightRecords)
    XCTAssertEqual(c.unacknowledged, UInt32(TcpConnectionLayout.flightRecords - 1 + 1460))
    XCTAssertEqual(c.write(offered[...], at: 1_001, emit: emit), 0)
    XCTAssertEqual(emissions, TcpConnectionLayout.flightRecords)
  }

  private func smallSegmentConnection(control: TcpControlLaw = .cubic, synWindow: UInt16 = 60_000)
    -> TcpConnection
  {
    let syn = tcpSegment(
      wire(.max, [], flags: 18, options: [2, 4, 0, 8, 4, 2, 0, 0], ack: 5, window: synWindow))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 4, receiveBytes: 128, control: control)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    return c
  }

  func testNagleBuffersSmallWritesBehindUnacknowledgedPayloadUntilAck() {
    var c = smallSegmentConnection()
    var payloads: [[UInt8]] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      payloads.append(Array(segment.payload))
      return true
    }
    XCTAssertEqual(c.writeBuffered([1, 2, 3][...], at: 2, emit: emit), 3)
    XCTAssertEqual(payloads, [[1, 2, 3]])
    // The second write is accepted into kernel memory but must not become
    // another small wire segment while the first payload is unacknowledged.
    XCTAssertEqual(c.writeBuffered([4, 5, 6][...], at: 3, emit: emit), 3)
    XCTAssertEqual(payloads, [[1, 2, 3]])
    XCTAssertTrue(
      c.input(tcpSegment(wire(0, [], ack: 8, window: 60_000))!, at: 4) { _ in true })
    XCTAssertTrue(c.pump(at: 4, emit: emit))
    XCTAssertEqual(payloads, [[1, 2, 3], [4, 5, 6]])
  }

  func testBufferedBatchDrainsOnceAcrossVectorBoundaries() {
    var c = smallSegmentConnection()
    var payloads: [[UInt8]] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      if !segment.payload.isEmpty { payloads.append(Array(segment.payload)) }
      return true
    }
    XCTAssertEqual(c.writeBuffered([1, 2, 3][...], at: 2, drain: false, emit: emit), 3)
    XCTAssertEqual(c.writeBuffered([4, 5, 6][...], at: 2, drain: false, emit: emit), 3)
    XCTAssertTrue(payloads.isEmpty)
    XCTAssertTrue(c.pump(at: 2, emit: emit))
    XCTAssertEqual(payloads, [[1, 2, 3, 4, 5, 6]])
  }

  func testSenderSwsWithholdsSmallPartialWindowUntilOverrideTimeout() {
    var c = smallSegmentConnection(synWindow: 8)
    var payloads: [[UInt8]] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      if !segment.payload.isEmpty { payloads.append(Array(segment.payload)) }
      return true
    }
    XCTAssertEqual(
      c.writeBuffered([1, 2, 3, 4, 5, 6, 7, 8][...], at: 2, emit: emit), 8)
    XCTAssertEqual(payloads, [[1, 2, 3, 4, 5, 6, 7, 8]])
    // Acknowledge the whole first flight while reopening only three octets.
    // Max(SND.WND) remains eight, so three is below both Eff.snd.MSS and the
    // RFC 9293 half-window threshold for a six-octet queued write.
    XCTAssertTrue(
      c.input(tcpSegment(wire(0, [], ack: 13, window: 3))!, at: 3) { _ in true })
    payloads.removeAll()
    XCTAssertEqual(c.writeBuffered([9, 10, 11, 12, 13, 14][...], at: 4, emit: emit), 6)
    XCTAssertTrue(payloads.isEmpty)
    XCTAssertFalse(c.pump(at: 1_000_004, emit: emit))
    XCTAssertTrue(payloads.isEmpty)
    // One second is inside RFC 9293's permitted override-timeout range for
    // every conforming choice, so the withheld usable window must force a
    // transmission by then even though it is smaller than a full segment.
    XCTAssertTrue(c.pump(at: 1_000_000_004, emit: emit))
    XCTAssertEqual(payloads, [[9, 10, 11]])
  }

  func testSenderSwsEmitsAtHalfMaximumWindowWithoutWaiting() {
    var c = smallSegmentConnection(synWindow: 8)
    var payloads: [[UInt8]] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      if !segment.payload.isEmpty { payloads.append(Array(segment.payload)) }
      return true
    }
    XCTAssertEqual(
      c.writeBuffered([1, 2, 3, 4, 5, 6, 7, 8][...], at: 2, emit: emit), 8)
    XCTAssertTrue(
      c.input(tcpSegment(wire(0, [], ack: 13, window: 4))!, at: 3) { _ in true })
    payloads.removeAll()
    XCTAssertEqual(c.writeBuffered([9, 10, 11, 12, 13, 14][...], at: 4, emit: emit), 6)
    XCTAssertEqual(payloads, [[9, 10, 11, 12]])
  }

  func testSenderSwsExactWriteIsRetryableRatherThanQueuedBeforeWindowPermits() {
    var c = smallSegmentConnection(synWindow: 8)
    var payloads: [[UInt8]] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      if !segment.payload.isEmpty { payloads.append(Array(segment.payload)) }
      return true
    }
    XCTAssertEqual(c.write([1, 2, 3, 4, 5, 6, 7, 8][...], at: 2, emit: emit), 8)
    XCTAssertTrue(
      c.input(tcpSegment(wire(0, [], ack: 13, window: 3))!, at: 3) { _ in true })
    payloads.removeAll()
    XCTAssertEqual(c.write([9, 10, 11, 12, 13, 14][...], at: 4, emit: emit), 0)
    XCTAssertTrue(payloads.isEmpty)
    // Exact writes have no timer-driven emission because the refused bytes
    // never entered TCP, but the RFC's override still applies to a later
    // retry of the same offered data once a conforming timeout has elapsed.
    XCTAssertEqual(c.write([9, 10, 11, 12, 13, 14][...], at: 1_000_000_004, emit: emit), 3)
    XCTAssertEqual(payloads, [[9, 10, 11]])
  }

  func testNagleStillEmitsWholeEffectiveMssSegments() {
    var c = smallSegmentConnection()
    var emitted = 0
    func emit(_ bytes: [UInt8]) -> Bool {
      emitted += 1
      return true
    }
    XCTAssertEqual(c.writeBuffered([UInt8](repeating: 1, count: 8)[...], at: 2, emit: emit), 8)
    XCTAssertEqual(c.writeBuffered([UInt8](repeating: 2, count: 8)[...], at: 3, emit: emit), 8)
    XCTAssertEqual(emitted, 2)
    XCTAssertEqual(c.writeBuffered([9][...], at: 4, emit: emit), 1)
    XCTAssertEqual(emitted, 2)
  }

  func testNagleExactWriteRefusalIsRetryableAfterAck() {
    var c = smallSegmentConnection()
    var payloads: [[UInt8]] = []
    func emit(_ bytes: [UInt8]) -> Bool {
      guard let segment = tcpSegment(bytes) else { return false }
      if !segment.payload.isEmpty { payloads.append(Array(segment.payload)) }
      return true
    }
    XCTAssertEqual(c.write([1, 2, 3][...], at: 2, emit: emit), 3)
    // Exact one-shot writes cannot accept the suffix into a resegmentable
    // output queue: MPTCP mappings depend on that exact span. Nagle therefore
    // refuses the write as retryable transport backpressure.
    XCTAssertEqual(c.write([4, 5, 6][...], at: 3, emit: emit), 0)
    XCTAssertEqual(payloads, [[1, 2, 3]])
    XCTAssertTrue(
      c.input(tcpSegment(wire(0, [], ack: 8, window: 60_000))!, at: 4) { _ in true })
    XCTAssertEqual(c.write([4, 5, 6][...], at: 5, emit: emit), 3)
    XCTAssertEqual(payloads, [[1, 2, 3], [4, 5, 6]])
  }

  func testNoDelayDisablesNagleSmallWriteInhibition() {
    var c = smallSegmentConnection()
    c.corkSmallWrites = false
    var emitted = 0
    func emit(_ bytes: [UInt8]) -> Bool {
      emitted += 1
      return true
    }
    XCTAssertEqual(c.writeBuffered([1, 2, 3][...], at: 2, emit: emit), 3)
    XCTAssertEqual(c.writeBuffered([4, 5, 6][...], at: 3, emit: emit), 3)
    XCTAssertEqual(emitted, 2)
  }

}
