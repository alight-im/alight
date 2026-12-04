@testable import TarwinTCP
import XCTest

private struct CapturedTransmit {
  var transmit: TcpTransmit
  var payload: [UInt8]
}

private final class ConnectionHarness {
  let sendPointer: UnsafeMutableRawPointer
  let receivePointer: UnsafeMutableRawPointer
  let bitsPointer: UnsafeMutablePointer<UInt64>
  let recordsPointer: UnsafeMutablePointer<TcpFlightRecord>
  var core: TcpConnectionCore

  init(iss: UInt32, mss: Int = 100, configure: (inout TcpConnectionConfiguration) -> Void = { _ in }) {
    sendPointer = UnsafeMutableRawPointer.allocate(byteCount: 1_024, alignment: 16)
    receivePointer = UnsafeMutableRawPointer.allocate(byteCount: 1_024, alignment: 16)
    bitsPointer = UnsafeMutablePointer<UInt64>.allocate(capacity: 16)
    bitsPointer.initialize(repeating: 0, count: 16)
    recordsPointer = UnsafeMutablePointer<TcpFlightRecord>.allocate(capacity: 32)
    let empty = TcpFlightRecord(
      sequence: TcpSequenceNumber(0), payloadBytes: 1, firstSent: 0, lastSent: 0)
    recordsPointer.initialize(repeating: empty, count: 32)
    var configuration = TcpConnectionConfiguration()
    configuration.timestamps = false
    configuration.selectiveAcknowledgments = true
    configuration.accurateEcn = false
    configuration.noDelay = true
    configure(&configuration)
    guard let core = TcpConnectionCore(
      sendBytes: UnsafeMutableRawBufferPointer(start: sendPointer, count: 1_024),
      receiveBytes: UnsafeMutableRawBufferPointer(start: receivePointer, count: 1_024),
      receiveBits: UnsafeMutableBufferPointer(start: bitsPointer, count: 16),
      flightRecords: UnsafeMutableBufferPointer(start: recordsPointer, count: 32),
      initialSendSequence: TcpSequenceNumber(iss),
      maximumSegmentSize: mss,
      configuration: configuration)
    else {
      fatalError("valid connection storage rejected")
    }
    self.core = core
  }

  deinit {
    sendPointer.deallocate()
    receivePointer.deallocate()
    bitsPointer.deinitialize(count: 16)
    bitsPointer.deallocate()
    recordsPointer.deinitialize(count: 32)
    recordsPointer.deallocate()
  }

  func capture(_ operation: (TcpEmitHandler) -> Void) -> [CapturedTransmit] {
    var result: [CapturedTransmit] = []
    operation { transmit, first, second in
      result.append(CapturedTransmit(
        transmit: transmit, payload: Array(first) + Array(second)))
    }
    return result
  }
}

private func wireSegment(
  sequence: UInt32, acknowledgment: UInt32, flags: TcpFlags,
  window: UInt16 = 4_000, payload: [UInt8] = [], options: TcpHeaderOptions = TcpHeaderOptions()
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 256)
  return payload.withUnsafeBufferPointer { payloadBytes in
    bytes.withUnsafeMutableBufferPointer { output in
      guard let length = tcpWriteSegment(
        into: output, sourcePort: 2_000, destinationPort: 1_000,
        sequence: TcpSequenceNumber(sequence), acknowledgment: TcpSequenceNumber(acknowledgment),
        flags: flags, window: window, options: options, payload: payloadBytes)
      else { fatalError("test segment does not fit") }
      return Array(output[..<length])
    }
  }
}

private func withView<T>(_ bytes: [UInt8], _ body: (TcpSegmentView) -> T) -> T {
  bytes.withUnsafeBufferPointer { raw in
    guard let view = TcpSegmentView(bytes: raw) else { fatalError("test segment malformed") }
    return body(view)
  }
}

final class TcpConnectionLifecycleTests: XCTestCase {
  func testActiveOpenDataAndOrderlyCloseLifecycle() {
    let harness = ConnectionHarness(iss: 1_000)
    var syn = harness.capture { emit in
      XCTAssertTrue(harness.core.openActive(now: 1_000, emit: emit))
    }
    XCTAssertEqual(harness.core.state, .synSent)
    XCTAssertEqual(syn.count, 1)
    XCTAssertTrue(syn[0].transmit.flags.contains(.syn))
    XCTAssertEqual(syn[0].transmit.sequence, TcpSequenceNumber(1_000))

    var options = TcpHeaderOptions()
    options.maximumSegmentSize = 100
    options.sackPermitted = true
    let synAckBytes = wireSegment(
      sequence: 5_000, acknowledgment: 1_001, flags: [.syn, .ack], options: options)
    let ackOut = withView(synAckBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2_000, emit: emit)
        XCTAssertTrue(events.becameEstablished)
      }
    }
    XCTAssertEqual(harness.core.state, .established)
    XCTAssertEqual(ackOut.last?.transmit.acknowledgment, TcpSequenceNumber(5_001))

    let payload = Array(UInt8(1)...UInt8(50))
    let dataOut = payload.withUnsafeBufferPointer { bytes in
      harness.capture { emit in
        XCTAssertEqual(harness.core.send(bytes, now: 3_000, emit: emit), 50)
      }
    }
    XCTAssertEqual(dataOut.count, 1)
    XCTAssertEqual(dataOut[0].transmit.sequence, TcpSequenceNumber(1_001))
    XCTAssertEqual(dataOut[0].payload, payload)
    XCTAssertEqual(harness.core.bytesInFlight, 50)

    let ackBytes = wireSegment(sequence: 5_001, acknowledgment: 1_051, flags: [.ack])
    _ = withView(ackBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: 4_000, emit: emit)
      }
    }
    XCTAssertEqual(harness.core.bytesInFlight, 0)
    XCTAssertEqual(harness.core.bufferedSendBytes, 0)

    let finOut = harness.capture { emit in
      XCTAssertTrue(harness.core.close(now: 5_000, emit: emit))
    }
    XCTAssertEqual(harness.core.state, .finWait1)
    XCTAssertTrue(finOut.last?.transmit.flags.contains(.fin) == true)

    let finAckBytes = wireSegment(sequence: 5_001, acknowledgment: 1_052, flags: [.ack])
    _ = withView(finAckBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: 6_000, emit: emit)
      }
    }
    XCTAssertEqual(harness.core.state, .finWait2)

    let peerFinBytes = wireSegment(sequence: 5_001, acknowledgment: 1_052, flags: [.fin, .ack])
    let finalAck = withView(peerFinBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 7_000, emit: emit)
        XCTAssertTrue(events.peerFinished)
      }
    }
    XCTAssertEqual(harness.core.state, .timeWait)
    XCTAssertNotNil(harness.core.timeWaitTimer())
    XCTAssertEqual(finalAck.last?.transmit.acknowledgment, TcpSequenceNumber(5_002))
    XCTAssertTrue(harness.core.timeWaitExpired(now: 7_000 + 61_000_000_000))
    XCTAssertEqual(harness.core.state, .closed)

    syn.removeAll()
  }

  func testSimultaneousOpenWaitsInSynReceivedUntilAck() {
    let harness = ConnectionHarness(iss: 10_000)
    _ = harness.capture { emit in
      XCTAssertTrue(harness.core.openActive(now: 0, emit: emit))
    }
    let synBytes = wireSegment(sequence: 20_000, acknowledgment: 0, flags: [.syn])
    let synAck = withView(synBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: 1_000, emit: emit)
      }
    }
    XCTAssertEqual(harness.core.state, .synReceived)
    XCTAssertTrue(synAck.last?.transmit.flags.contains(.syn) == true)
    XCTAssertTrue(synAck.last?.transmit.flags.contains(.ack) == true)

    let ackBytes = wireSegment(sequence: 20_001, acknowledgment: 10_001, flags: [.ack])
    _ = withView(ackBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2_000, emit: emit)
        XCTAssertTrue(events.becameEstablished)
      }
    }
    XCTAssertEqual(harness.core.state, .established)
  }

  func testOutOfOrderPayloadIsSackedAndReadOnlyInSequence() {
    let harness = ConnectionHarness(iss: 1_000)
    // Complete the active handshake.
    _ = harness.capture { emit in _ = harness.core.openActive(now: 0, emit: emit) }
    var options = TcpHeaderOptions()
    options.maximumSegmentSize = 100
    options.sackPermitted = true
    let synAckBytes = wireSegment(sequence: 5_000, acknowledgment: 1_001, flags: [.syn, .ack], options: options)
    _ = withView(synAckBytes) { view in
      harness.capture { emit in _ = harness.core.input(view, ipMark: nil, now: 1, emit: emit) }
    }

    let second: [UInt8] = [5, 6, 7, 8]
    let secondBytes = wireSegment(sequence: 5_005, acknowledgment: 1_001, flags: [.ack], payload: second)
    let sackAck = withView(secondBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: 2, emit: emit)
      }
    }
    XCTAssertEqual(harness.core.receiveBytesAvailable, 0)
    XCTAssertTrue(sackAck.last?.transmit.options.sacks.count ?? 0 > 0)

    let first: [UInt8] = [1, 2, 3, 4]
    let firstBytes = wireSegment(sequence: 5_001, acknowledgment: 1_001, flags: [.ack], payload: first)
    _ = withView(firstBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 3, emit: emit)
        XCTAssertTrue(events.dataAvailable)
      }
    }
    var output = [UInt8](repeating: 0, count: 8)
    let read = output.withUnsafeMutableBufferPointer { harness.core.receive(into: $0) }
    XCTAssertEqual(read, 8)
    XCTAssertEqual(output, first + second)
  }

  func testRetransmissionTimeoutRepairsHandshakeSyn() {
    let harness = ConnectionHarness(iss: 1_000)
    _ = harness.capture { emit in
      XCTAssertTrue(harness.core.openActive(now: 1_000, emit: emit))
    }
    guard case let .retransmissionTimeout(deadline) = harness.core.lossTimer(now: 1_000)
    else { return XCTFail("SYN did not arm a retransmission timer") }
    let retransmitted = harness.capture { emit in
      _ = harness.core.timer(.retransmissionTimeout(deadline: deadline), now: deadline, emit: emit)
    }
    XCTAssertEqual(harness.core.state, .synSent)
    XCTAssertTrue(retransmitted.contains {
      $0.transmit.flags.contains(.syn) && $0.transmit.sequence == TcpSequenceNumber(1_000)
    })
  }

  func testUserTimeoutClosesConnectionWithUnacknowledgedData() {
    let harness = ConnectionHarness(iss: 1_000) { configuration in
      configuration.userTimeout = 500
    }
    _ = harness.capture { emit in _ = harness.core.openActive(now: 0, emit: emit) }
    let synAckBytes = wireSegment(sequence: 5_000, acknowledgment: 1_001, flags: [.syn, .ack])
    _ = withView(synAckBytes) { view in
      harness.capture { emit in _ = harness.core.input(view, ipMark: nil, now: 1, emit: emit) }
    }
    let payload: [UInt8] = [1, 2, 3]
    _ = payload.withUnsafeBufferPointer { bytes in
      harness.capture { emit in _ = harness.core.send(bytes, now: 2, emit: emit) }
    }
    guard let deadline = harness.core.userTimeoutTimer()
    else { return XCTFail("unacknowledged data did not arm the user timeout") }
    let events = harness.core.userTimeoutExpired(now: deadline)
    XCTAssertTrue(events.timedOut)
    XCTAssertEqual(harness.core.state, .closed)
  }

  func testKeepaliveProbesConsumeNoSequenceSpaceAndEventuallyTimeOut() {
    let harness = ConnectionHarness(iss: 1_000) { configuration in
      configuration.keepalive = TcpKeepaliveConfiguration(idle: 10, interval: 5, count: 1)
    }
    _ = harness.capture { emit in _ = harness.core.openActive(now: 0, emit: emit) }
    let synAckBytes = wireSegment(sequence: 5_000, acknowledgment: 1_001, flags: [.syn, .ack])
    _ = withView(synAckBytes) { view in
      harness.capture { emit in _ = harness.core.input(view, ipMark: nil, now: 1, emit: emit) }
    }
    guard let firstDeadline = harness.core.keepaliveTimer()
    else { return XCTFail("keep-alive did not arm") }
    let probe = harness.capture { emit in
      _ = harness.core.keepaliveExpired(now: firstDeadline, emit: emit)
    }
    XCTAssertEqual(probe.count, 1)
    XCTAssertEqual(probe[0].payload.count, 0)
    XCTAssertEqual(probe[0].transmit.sequence, TcpSequenceNumber(1_000))
    XCTAssertEqual(probe[0].transmit.acknowledgment, TcpSequenceNumber(5_001))

    guard let secondDeadline = harness.core.keepaliveTimer()
    else { return XCTFail("keep-alive did not arm its interval") }
    let events = harness.capture { emit in
      harness.core.keepaliveExpired(now: secondDeadline, emit: emit)
    }
    XCTAssertTrue(events.isEmpty)
    XCTAssertEqual(harness.core.state, .closed)
  }
}
