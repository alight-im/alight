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
  window: UInt16 = 4_000, urgentPointer: UInt16 = 0, payload: [UInt8] = [],
  options: TcpHeaderOptions = TcpHeaderOptions()
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 256 + payload.count)
  return payload.withUnsafeBufferPointer { payloadBytes in
    bytes.withUnsafeMutableBufferPointer { output in
      guard let length = tcpWriteSegment(
        into: output, sourcePort: 2_000, destinationPort: 1_000,
        sequence: TcpSequenceNumber(sequence), acknowledgment: TcpSequenceNumber(acknowledgment),
        flags: flags, window: window, urgentPointer: urgentPointer,
        options: options, payload: payloadBytes)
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

private func establishActiveOpen(_ harness: ConnectionHarness, window: UInt16 = 4_000) {
  _ = harness.capture { emit in
    XCTAssertTrue(harness.core.openActive(now: 0, emit: emit))
  }
  let synAckBytes = wireSegment(
    sequence: 5_000, acknowledgment: 1_001, flags: [.syn, .ack], window: window)
  _ = withView(synAckBytes) { view in
    harness.capture { emit in
      let events = harness.core.input(view, ipMark: nil, now: 1, emit: emit)
      XCTAssertTrue(events.becameEstablished)
    }
  }
  XCTAssertEqual(harness.core.state, .established)
}

/// Established with one byte at sequence 1001 still unacknowledged, the
/// minimum evidence an authenticated ICMP error can quote.
private func establishActiveOpenWithOutstandingData(_ harness: ConnectionHarness) {
  establishActiveOpen(harness)
  let byte: [UInt8] = [7]
  _ = byte.withUnsafeBufferPointer { bytes in
    harness.capture { emit in
      XCTAssertEqual(harness.core.send(bytes, now: 2, emit: emit), 1)
    }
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

  func testReceiverSwsWindowUpdatesAreWireVisibleOnlyAtTheRfcIncrement() {
    let harness = ConnectionHarness(iss: 1_000, mss: 100) { configuration in
      configuration.localWindowScale = 0
    }
    _ = harness.capture { emit in
      XCTAssertTrue(harness.core.openActive(now: 1_000, emit: emit))
    }
    var options = TcpHeaderOptions()
    options.maximumSegmentSize = 100
    let synAckBytes = wireSegment(
      sequence: 5_000, acknowledgment: 1_001, flags: [.syn, .ack], options: options)
    _ = withView(synAckBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: 2_000, emit: emit)
      }
    }
    XCTAssertEqual(harness.core.state, .established)

    let fill = [UInt8](repeating: 3, count: 1_024)
    let fillBytes = wireSegment(sequence: 5_001, acknowledgment: 1_001, flags: [.ack], payload: fill)
    let fillAcks = withView(fillBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: 3_000, emit: emit)
      }
    }
    XCTAssertEqual(fillAcks.last?.transmit.window, 0)
    XCTAssertEqual(fillAcks.last?.transmit.acknowledgment, TcpSequenceNumber(6_025))

    var firstRead = [UInt8](repeating: 0, count: 50)
    let smallReadEmissions = firstRead.withUnsafeMutableBufferPointer { output in
      harness.capture { emit in
        XCTAssertEqual(harness.core.receive(into: output, now: 4_000, emit: emit), 50)
      }
    }
    XCTAssertTrue(smallReadEmissions.isEmpty,
      "the first fifty freed bytes remain below the connection's MSS-sized SWS increment")

    var secondRead = [UInt8](repeating: 0, count: 50)
    let windowUpdate = secondRead.withUnsafeMutableBufferPointer { output in
      harness.capture { emit in
        XCTAssertEqual(harness.core.receive(into: output, now: 5_000, emit: emit), 50)
      }
    }
    XCTAssertEqual(windowUpdate.count, 1)
    XCTAssertEqual(windowUpdate[0].transmit.window, 100)
    XCTAssertEqual(windowUpdate[0].transmit.acknowledgment, TcpSequenceNumber(6_025))
    XCTAssertEqual(windowUpdate[0].transmit.cause, .acknowledgment)

    var thirdRead = [UInt8](repeating: 0, count: 50)
    let withheldAgain = thirdRead.withUnsafeMutableBufferPointer { output in
      harness.capture { emit in
        XCTAssertEqual(harness.core.receive(into: output, now: 6_000, emit: emit), 50)
      }
    }
    XCTAssertTrue(withheldAgain.isEmpty,
      "after reopening one increment, another small read starts withholding again")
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

  func testUrgentMarkedPayloadRemainsOrdinaryInStreamSequenceSpace() {
    let harness = ConnectionHarness(iss: 1_000)
    _ = harness.capture { emit in _ = harness.core.openActive(now: 0, emit: emit) }
    let synAckBytes = wireSegment(sequence: 5_000, acknowledgment: 1_001, flags: [.syn, .ack])
    _ = withView(synAckBytes) { view in
      harness.capture { emit in _ = harness.core.input(view, ipMark: nil, now: 1, emit: emit) }
    }

    // RFC 9293 urgent processing is in-stream in Tarwin because LibTessera
    // exposes no out-of-band surface. The URG flag and pointer therefore
    // neither drop nor reorder the bytes they mark.
    let payload: [UInt8] = [9, 8, 7, 6]
    let urgentBytes = wireSegment(
      sequence: 5_001, acknowledgment: 1_001, flags: [.ack, .urg], urgentPointer: 4,
      payload: payload)
    _ = withView(urgentBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2, emit: emit)
        XCTAssertTrue(events.dataAvailable)
      }
    }
    guard let acknowledgmentDeadline = harness.core.delayedAcknowledgmentTimer()
    else { return XCTFail("urgent-marked in-stream payload did not become cumulative acknowledgment state") }
    var output = [UInt8](repeating: 0, count: 4)
    XCTAssertEqual(output.withUnsafeMutableBufferPointer { harness.core.receive(into: $0) }, 4)
    XCTAssertEqual(output, payload)

    let acknowledgments = harness.capture { emit in
      XCTAssertTrue(harness.core.delayedAcknowledgmentExpired(now: acknowledgmentDeadline, emit: emit))
    }
    XCTAssertEqual(acknowledgments.last?.transmit.acknowledgment, TcpSequenceNumber(5_005))
    XCTAssertEqual(acknowledgments.last?.transmit.cause, .delayedAcknowledgment)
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

  func testLaterSendsAndDuplicateAcksDoNotRestartRetransmissionTimer() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)
    let first: [UInt8] = Array(repeating: 1, count: 40)
    _ = first.withUnsafeBufferPointer { bytes in
      harness.capture { emit in
        XCTAssertEqual(harness.core.send(bytes, now: 10_000_000, emit: emit), 40)
      }
    }
    guard case let .retransmissionTimeout(firstDeadline) = harness.core.lossTimer(now: 10_000_000)
    else { return XCTFail("first data flight did not arm its retransmission timer") }

    let midpoint = 10_000_000 + (firstDeadline - 10_000_000) / 2
    let second: [UInt8] = Array(repeating: 2, count: 40)
    _ = second.withUnsafeBufferPointer { bytes in
      harness.capture { emit in
        XCTAssertEqual(harness.core.send(bytes, now: midpoint, emit: emit), 40)
      }
    }
    guard case let .retransmissionTimeout(afterSend) = harness.core.lossTimer(now: midpoint)
    else { return XCTFail("outstanding data lost its retransmission timer") }
    XCTAssertEqual(afterSend, firstDeadline)

    let duplicateAckBytes = wireSegment(sequence: 5_001, acknowledgment: 1_001, flags: [.ack])
    _ = withView(duplicateAckBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: firstDeadline - 1, emit: emit)
      }
    }
    guard case let .retransmissionTimeout(afterDuplicate) = harness.core.lossTimer(now: firstDeadline - 1)
    else { return XCTFail("outstanding data lost its retransmission timer") }
    XCTAssertEqual(afterDuplicate, firstDeadline)

    let repaired = harness.capture { emit in
      _ = harness.core.timer(
        .retransmissionTimeout(deadline: firstDeadline), now: firstDeadline, emit: emit)
    }
    XCTAssertTrue(repaired.contains {
      $0.transmit.cause == .retransmission
        && $0.transmit.sequence == TcpSequenceNumber(1_001)
        && $0.payload == first
    })
  }

  func testHandshakeAcknowledgmentDoesNotCountTowardFastRetransmitDuplicates() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)
    let payload: [UInt8] = Array(repeating: 7, count: 40)
    _ = payload.withUnsafeBufferPointer { bytes in
      harness.capture { emit in
        XCTAssertEqual(harness.core.send(bytes, now: 10_000, emit: emit), 40)
      }
    }

    let duplicateAckBytes = wireSegment(sequence: 5_001, acknowledgment: 1_001, flags: [.ack])
    for index in 0..<2 {
      let output = withView(duplicateAckBytes) { view in
        harness.capture { emit in
          _ = harness.core.input(view, ipMark: nil, now: 11_000 + UInt64(index), emit: emit)
        }
      }
      XCTAssertFalse(output.contains { $0.transmit.cause == .retransmission })
    }
    let third = withView(duplicateAckBytes) { view in
      harness.capture { emit in
        _ = harness.core.input(view, ipMark: nil, now: 11_002, emit: emit)
      }
    }
    XCTAssertTrue(third.contains {
      $0.transmit.cause == .retransmission
        && $0.transmit.sequence == TcpSequenceNumber(1_001)
        && $0.payload == payload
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

  func testExactReceiveEdgeResetClosesWithoutAnswer() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)

    let resetBytes = wireSegment(sequence: 5_001, acknowledgment: 1_001, flags: [.rst, .ack])
    let emissions = withView(resetBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2, emit: emit)
        XCTAssertTrue(events.resetReceived)
      }
    }
    XCTAssertEqual(harness.core.state, .closed)
    XCTAssertTrue(emissions.isEmpty)
  }

  func testInWindowNonEdgeResetReceivesChallengeAckAndConnectionSurvives() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)

    // One sequence number ahead is inside the receive window but is not
    // RCV.NXT. RFC 5961 makes it a resynchronization challenge, never
    // teardown evidence.
    let resetBytes = wireSegment(sequence: 5_002, acknowledgment: 1_001, flags: [.rst, .ack])
    let emissions = withView(resetBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2, emit: emit)
        XCTAssertFalse(events.resetReceived)
      }
    }
    XCTAssertEqual(harness.core.state, .established)
    XCTAssertEqual(emissions.count, 1)
    XCTAssertEqual(emissions[0].transmit.cause, .acknowledgment)
    XCTAssertEqual(emissions[0].transmit.sequence, TcpSequenceNumber(1_001))
    XCTAssertEqual(emissions[0].transmit.acknowledgment, TcpSequenceNumber(5_001))
    XCTAssertEqual(emissions[0].transmit.flags, [.ack])
    XCTAssertEqual(emissions[0].payload.count, 0)

    // The challenge does not consume or accept sequence space: the exact
    // in-order data segment following it is still the next input.
    let payload: [UInt8] = [1, 2, 3, 4]
    let dataBytes = wireSegment(
      sequence: 5_001, acknowledgment: 1_001, flags: [.ack], payload: payload)
    _ = withView(dataBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 3, emit: emit)
        XCTAssertTrue(events.dataAvailable)
      }
    }
    var output = [UInt8](repeating: 0, count: 4)
    XCTAssertEqual(output.withUnsafeMutableBufferPointer { harness.core.receive(into: $0) }, 4)
    XCTAssertEqual(output, payload)
  }

  func testSynchronizedSynReceivesChallengeAckAndConnectionSurvives() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)

    let synBytes = wireSegment(sequence: 5_001, acknowledgment: 0, flags: [.syn])
    let emissions = withView(synBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2, emit: emit)
        XCTAssertFalse(events.resetReceived)
        XCTAssertFalse(events.becameClosed)
      }
    }
    XCTAssertEqual(harness.core.state, .established)
    XCTAssertEqual(emissions.count, 1)
    XCTAssertEqual(emissions[0].transmit.cause, .acknowledgment)
    XCTAssertEqual(emissions[0].transmit.sequence, TcpSequenceNumber(1_001))
    XCTAssertEqual(emissions[0].transmit.acknowledgment, TcpSequenceNumber(5_001))
    XCTAssertEqual(emissions[0].transmit.flags, [.ack])
  }

  func testOutOfWindowResetIsSilent() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)

    let resetBytes = wireSegment(sequence: 7_000, acknowledgment: 1_001, flags: [.rst, .ack])
    let emissions = withView(resetBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2, emit: emit)
        XCTAssertFalse(events.resetReceived)
      }
    }
    XCTAssertEqual(harness.core.state, .established)
    XCTAssertTrue(emissions.isEmpty)
  }

  func testChallengeAcksAreRateLimitedAndWindowOpensAgain() {
    let harness = ConnectionHarness(iss: 1_000) { configuration in
      configuration.challengeAckLimit = 2
      configuration.challengeAckInterval = 100
    }
    establishActiveOpen(harness)

    func challenge(at now: UInt64) -> [CapturedTransmit] {
      let resetBytes = wireSegment(sequence: 5_002, acknowledgment: 1_001, flags: [.rst, .ack])
      return withView(resetBytes) { view in
        harness.capture { emit in
          _ = harness.core.input(view, ipMark: nil, now: now, emit: emit)
        }
      }
    }

    XCTAssertEqual(challenge(at: 2).count, 1)
    XCTAssertEqual(challenge(at: 3).count, 1)
    XCTAssertTrue(challenge(at: 4).isEmpty)
    XCTAssertEqual(harness.core.state, .established)
    // The first challenge opened the window at time 2. Exactly one
    // configured interval later the budget is fresh rather than merely
    // shifting with each attack packet.
    XCTAssertEqual(challenge(at: 102).count, 1)
  }

  func testTimeWaitResetValidationMatchesSynchronizedStates() {
    func timeWaitHarness() -> ConnectionHarness {
      let harness = ConnectionHarness(iss: 1_000)
      establishActiveOpen(harness)
      _ = harness.capture { emit in
        XCTAssertTrue(harness.core.close(now: 2, emit: emit))
      }
      let finAckBytes = wireSegment(sequence: 5_001, acknowledgment: 1_002, flags: [.ack])
      _ = withView(finAckBytes) { view in
        harness.capture { emit in _ = harness.core.input(view, ipMark: nil, now: 3, emit: emit) }
      }
      XCTAssertEqual(harness.core.state, .finWait2)
      let peerFinBytes = wireSegment(sequence: 5_001, acknowledgment: 1_002, flags: [.fin, .ack])
      _ = withView(peerFinBytes) { view in
        harness.capture { emit in
          let events = harness.core.input(view, ipMark: nil, now: 4, emit: emit)
          XCTAssertTrue(events.peerFinished)
        }
      }
      XCTAssertEqual(harness.core.state, .timeWait)
      return harness
    }

    let exact = timeWaitHarness()
    let exactBytes = wireSegment(sequence: 5_002, acknowledgment: 1_002, flags: [.rst, .ack])
    let exactAnswer = withView(exactBytes) { view in
      exact.capture { emit in
        let events = exact.core.input(view, ipMark: nil, now: 5, emit: emit)
        XCTAssertTrue(events.resetReceived)
      }
    }
    XCTAssertEqual(exact.core.state, .closed)
    XCTAssertTrue(exactAnswer.isEmpty)

    let probe = timeWaitHarness()
    let probeBytes = wireSegment(sequence: 5_003, acknowledgment: 1_002, flags: [.rst, .ack])
    let challenge = withView(probeBytes) { view in
      probe.capture { emit in
        let events = probe.core.input(view, ipMark: nil, now: 5, emit: emit)
        XCTAssertFalse(events.resetReceived)
      }
    }
    XCTAssertEqual(probe.core.state, .timeWait)
    XCTAssertEqual(challenge.count, 1)
    XCTAssertEqual(challenge[0].transmit.sequence, TcpSequenceNumber(1_002))
    XCTAssertEqual(challenge[0].transmit.acknowledgment, TcpSequenceNumber(5_002))
  }

  func testAcknowledgmentScopeRejectsTooOldBlindData() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness, window: 4)

    // SND.UNA and SND.NXT are 1001 immediately after the handshake, while
    // MAX.SND.WND is the peer's four-byte window. ACK 996 is older than
    // 1001 - 4, so even an exactly in-window payload is discarded wholesale.
    let blindBytes = wireSegment(
      sequence: 5_001, acknowledgment: 996, flags: [.ack], payload: [9])
    let rejected = withView(blindBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 2, emit: emit)
        XCTAssertFalse(events.dataAvailable)
      }
    }
    XCTAssertEqual(rejected.count, 1)
    XCTAssertEqual(rejected[0].transmit.cause, .acknowledgment)
    XCTAssertEqual(rejected[0].transmit.sequence, TcpSequenceNumber(1_001))
    XCTAssertEqual(rejected[0].transmit.acknowledgment, TcpSequenceNumber(5_001))

    // The lower edge itself remains acceptable because the scoped duplicate
    // ACK may still be genuine reordered feedback.
    let boundaryBytes = wireSegment(
      sequence: 5_001, acknowledgment: 997, flags: [.ack], payload: [9])
    _ = withView(boundaryBytes) { view in
      harness.capture { emit in
        let events = harness.core.input(view, ipMark: nil, now: 3, emit: emit)
        XCTAssertTrue(events.dataAvailable)
      }
    }
    var output = [UInt8](repeating: 0, count: 1)
    XCTAssertEqual(output.withUnsafeMutableBufferPointer { harness.core.receive(into: $0) }, 1)
    XCTAssertEqual(output, [9])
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

  func testPathMtuReductionLimitsSubsequentSegmentsAndNeverWidens() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)

    XCTAssertNil(harness.core.reduceMtu(140, ipHeaderBytes: 20))
    XCTAssertEqual(harness.core.reduceMtu(120, ipHeaderBytes: 20), 80)
    XCTAssertNil(harness.core.reduceMtu(130, ipHeaderBytes: 20))
    XCTAssertNil(harness.core.reduceMtu(30, ipHeaderBytes: 20))
    XCTAssertEqual(harness.core.effectiveMaximumSegmentSize, 80)

    let emitted = harness.capture { emit in
      let accepted = [UInt8](repeating: 7, count: 180).withUnsafeBufferPointer {
        harness.core.send($0, now: 2, emit: emit)
      }
      XCTAssertEqual(accepted, 180)
    }
    XCTAssertEqual(emitted.first?.payload.count, 80)
    XCTAssertTrue(emitted.allSatisfy { $0.payload.count <= 80 })
  }

  func testPathMtuReductionAccountsForTheQuotedIpHeaderLength() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpen(harness)

    XCTAssertEqual(harness.core.reduceMtu(140, ipHeaderBytes: 40), 80)
    let emitted = harness.capture { emit in
      let accepted = [UInt8](repeating: 7, count: 90).withUnsafeBufferPointer {
        harness.core.send($0, now: 2, emit: emit)
      }
      XCTAssertEqual(accepted, 90)
    }
    XCTAssertEqual(emitted.first?.payload.count, 80)
  }

  func testIcmpFragmentationNeededUsesTransportErrorEntry() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpenWithOutstandingData(harness)

    XCTAssertEqual(
      harness.core.inputIcmpError(
        .fragmentationNeeded(mtu: 120), ipHeaderBytes: 20, sequence: TcpSequenceNumber(1_001)),
      .mtuReduced(80))
    XCTAssertEqual(harness.core.effectiveMaximumSegmentSize, 80)
    XCTAssertEqual(
      harness.core.inputIcmpError(
        .fragmentationNeeded(mtu: 130), ipHeaderBytes: 20, sequence: TcpSequenceNumber(1_001)),
      .soft)
    XCTAssertEqual(harness.core.effectiveMaximumSegmentSize, 80)
  }

  func testIcmpErrorRejectsSequenceSpaceNoLongerOutstanding() {
    let harness = ConnectionHarness(iss: 1_000)
    establishActiveOpenWithOutstandingData(harness)

    // The SYN at 1000 is already acknowledged, and 1002 is the first byte
    // not yet sent behind the one-byte outstanding range [1001, 1002).
    XCTAssertEqual(
      harness.core.inputIcmpError(
        .fragmentationNeeded(mtu: 120), ipHeaderBytes: 20, sequence: TcpSequenceNumber(1_000)),
      .unauthenticated)
    XCTAssertEqual(
      harness.core.inputIcmpError(
        .fragmentationNeeded(mtu: 120), ipHeaderBytes: 20, sequence: TcpSequenceNumber(1_002)),
      .unauthenticated)
    XCTAssertEqual(harness.core.effectiveMaximumSegmentSize, 100)
  }

  func testIcmpUnreachableAbortsSynSentButIsSoftWhenSynchronized() {
    let opening = ConnectionHarness(iss: 1_000)
    _ = opening.capture { emit in
      XCTAssertTrue(opening.core.openActive(now: 0, emit: emit))
    }
    XCTAssertEqual(
      opening.core.inputIcmpError(
        .hostUnreachable, ipHeaderBytes: 20, sequence: TcpSequenceNumber(1_000)), .aborted)
    XCTAssertEqual(opening.core.state, .closed)

    let established = ConnectionHarness(iss: 1_000)
    establishActiveOpenWithOutstandingData(established)
    XCTAssertEqual(
      established.core.inputIcmpError(
        .hostUnreachable, ipHeaderBytes: 20, sequence: TcpSequenceNumber(1_001)), .soft)
    XCTAssertEqual(established.core.state, .established)
    XCTAssertEqual(
      established.core.inputIcmpError(
        .timeExceeded, ipHeaderBytes: 20, sequence: TcpSequenceNumber(1_001)), .soft)
    XCTAssertEqual(established.core.state, .established)
  }
}
