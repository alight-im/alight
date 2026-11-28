@testable import TarwinTCP
import XCTest

private func withTcpSegment<T>(
  sequence: UInt32,
  acknowledgment: UInt32 = 0,
  flags: TcpFlags,
  options: TcpHeaderOptions = TcpHeaderOptions(),
  payload: [UInt8] = [],
  _ body: (TcpSegmentView) -> T
) -> T {
  var wire = [UInt8](repeating: 0, count: 256)
  let written = wire.withUnsafeMutableBufferPointer { output in
    payload.withUnsafeBufferPointer { bytes in
      tcpWriteSegment(
        into: output, sourcePort: 49_152, destinationPort: 443,
        sequence: TcpSequenceNumber(sequence), acknowledgment: TcpSequenceNumber(acknowledgment),
        flags: flags, window: 16_384, options: options, payload: bytes)
    }
  }
  precondition(written != nil, "test segment did not fit")
  return wire.withUnsafeBufferPointer { raw in
    let view = TcpSegmentView(
      bytes: UnsafeBufferPointer(start: raw.baseAddress, count: written!))
    precondition(view != nil, "test segment did not parse")
    return body(view!)
  }
}

private func synOptions(mss: UInt16 = 1460, scale: UInt8? = nil) -> TcpHeaderOptions {
  var options = TcpHeaderOptions()
  options.maximumSegmentSize = mss
  options.windowScale = scale
  options.sackPermitted = true
  options.timestamp = (value: 1, echo: 0)
  return options
}

final class TcpListenerTests: XCTestCase {
  func testSha256AndHmacMatchStandardWorkedExamples() {
    XCTAssertEqual(
      TcpSha256.hash([]).map { String(format: "%02x", $0) }.joined(),
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    XCTAssertEqual(
      TcpSha256.hash(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined(),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    let whole = Array("The quick brown fox jumps over the lazy dog".utf8)
    var incremental = TcpSha256()
    whole[0..<9].withUnsafeBufferPointer { incremental.append($0) }
    whole[9...].withUnsafeBufferPointer { incremental.append($0) }
    XCTAssertEqual(
      incremental.digest().map { String(format: "%02x", $0) }.joined(),
      "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592")

    let key = [UInt8](repeating: 0x0b, count: 20)
    let message = Array("Hi There".utf8)
    XCTAssertEqual(
      TcpHmacSha256.authenticate(key: key, message: message).map { String(format: "%02x", $0) }.joined(),
      "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
  }

  func testStatefulPassiveHandshakeNegotiatesAndQueuesAccept() {
    var configuration = TcpListenerConfiguration()
    configuration.synAckInitialInterval = 100
    var listener = TcpListenerCore(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 11, high: 22)

    let syn = withTcpSegment(sequence: 1_000, flags: [.syn], options: synOptions(mss: 1_440, scale: 15)) { segment in
      listener.input(segment, key: key, now: 0)
    }
    XCTAssertEqual(syn.directives, [.sendSynAck(key: key)])
    XCTAssertTrue(syn.events.halfOpenCreated)
    guard let entry = listener.halfOpenEntry(key) else { return XCTFail("half-open entry missing") }
    XCTAssertEqual(entry.peerMaximumSegmentSize, 1_440)
    XCTAssertEqual(entry.peerWindowScale, 14)
    XCTAssertTrue(entry.timestamps)
    XCTAssertTrue(entry.selectiveAcknowledgments)

    let ack = withTcpSegment(
      sequence: 1_001,
      acknowledgment: (entry.initialSendSequence + 1).rawValue,
      flags: [.ack]
    ) { segment in
      listener.input(segment, key: key, now: 10)
    }
    XCTAssertEqual(ack.directives, [.feedConnection(key: key)])
    XCTAssertTrue(ack.events.handshakeCompleted)
    XCTAssertTrue(ack.events.acceptAvailable)
    XCTAssertEqual(listener.halfOpenCount, 0)
    XCTAssertEqual(listener.accept(), key)
    XCTAssertNil(listener.accept())
  }

  func testSynAckRetransmissionBudgetMeansExactlyThatManyRetries() {
    var configuration = TcpListenerConfiguration()
    configuration.synAckInitialInterval = 100
    configuration.synAckRetries = 2
    configuration.halfOpenLifetime = 10_000
    var listener = TcpListenerCore(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 33, high: 44)
    _ = withTcpSegment(sequence: 2_000, flags: [.syn], options: synOptions()) { segment in
      listener.input(segment, key: key, now: 0)
    }
    XCTAssertEqual(listener.nextDeadline(), 100)
    XCTAssertEqual(listener.poll(now: 99).retransmit, [])
    XCTAssertEqual(listener.poll(now: 100).retransmit, [key])
    XCTAssertEqual(listener.nextDeadline(), 300)
    XCTAssertEqual(listener.poll(now: 300).retransmit, [key])
    XCTAssertEqual(listener.nextDeadline(), 700)
    let expired = listener.poll(now: 700)
    XCTAssertEqual(expired.retransmit, [])
    XCTAssertEqual(expired.abandoned, [key])
    XCTAssertEqual(listener.halfOpenCount, 0)
  }

  func testAcceptBackpressureKeepsCompletingHandshakeStateful() {
    var configuration = TcpListenerConfiguration()
    configuration.synAckInitialInterval = 100
    configuration.acceptCapacity = 1
    var listener = TcpListenerCore(configuration: configuration, secret: Array(0..<32))
    let firstKey = TcpListenerKey(low: 1, high: 1)
    let secondKey = TcpListenerKey(low: 2, high: 2)
    _ = withTcpSegment(sequence: 100, flags: [.syn], options: synOptions()) {
      listener.input($0, key: firstKey, now: 0)
    }
    _ = withTcpSegment(sequence: 200, flags: [.syn], options: synOptions()) {
      listener.input($0, key: secondKey, now: 0)
    }
    let firstEntry = listener.halfOpenEntry(firstKey)!
    let secondEntry = listener.halfOpenEntry(secondKey)!

    let firstAck = withTcpSegment(
      sequence: 101, acknowledgment: (firstEntry.initialSendSequence + 1).rawValue, flags: [.ack]
    ) { listener.input($0, key: firstKey, now: 1) }
    XCTAssertTrue(firstAck.events.handshakeCompleted)

    let blocked = withTcpSegment(
      sequence: 201, acknowledgment: (secondEntry.initialSendSequence + 1).rawValue, flags: [.ack]
    ) { listener.input($0, key: secondKey, now: 2) }
    XCTAssertEqual(blocked.directives, [.discard])
    XCTAssertFalse(blocked.events.handshakeCompleted)
    XCTAssertNotNil(listener.halfOpenEntry(secondKey))
    XCTAssertEqual(listener.pendingAcceptCount, 1)

    XCTAssertEqual(listener.accept(), firstKey)
    let admitted = withTcpSegment(
      sequence: 201, acknowledgment: (secondEntry.initialSendSequence + 1).rawValue, flags: [.ack]
    ) { listener.input($0, key: secondKey, now: 3) }
    XCTAssertTrue(admitted.events.handshakeCompleted)
    XCTAssertEqual(listener.accept(), secondKey)
  }

  func testSynCookiesCompleteOnlyInsideTheirTimeAndSecretValidity() {
    var configuration = TcpListenerConfiguration()
    configuration.backlogCapacity = 0
    configuration.cookieQuantum = 1_000
    var listener = TcpListenerCore(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 77, high: 88)

    let answer = withTcpSegment(sequence: 5_000, flags: [.syn], options: synOptions(mss: 1_400)) { segment in
      listener.input(segment, key: key, now: 0)
    }
    guard case .statelessSynAck(_, let iss, let irs, let mssIndex) = answer.directives.first else {
      return XCTFail("pressured listener did not emit a cookie SYN/ACK")
    }
    XCTAssertEqual(irs, TcpSequenceNumber(5_000))
    XCTAssertEqual(mssIndex, 2)
    XCTAssertEqual(listener.validateCookie(iss, key: key, now: 0), mssIndex)
    XCTAssertEqual(listener.validateCookie(iss, key: key, now: 1_000), mssIndex)
    XCTAssertNil(listener.validateCookie(iss, key: key, now: 2_000))
    XCTAssertNil(listener.validateCookie(iss, key: key, now: 32_000))

    let completed = withTcpSegment(
      sequence: 5_001, acknowledgment: (iss + 1).rawValue, flags: [.ack]
    ) { listener.input($0, key: key, now: 500) }
    XCTAssertEqual(completed.directives, [.cookieHandshakeCompleted(key: key, maximumSegmentSizeIndex: mssIndex)])
    XCTAssertTrue(completed.events.handshakeCompleted)
    XCTAssertEqual(listener.accept(), key)

    listener.rotateSecret([UInt8](repeating: 0xa5, count: 32))
    XCTAssertNil(listener.validateCookie(iss, key: key, now: 0))
  }

  func testHalfOpenResetRequiresExactReceiveNext() {
    let configuration = TcpListenerConfiguration()
    var listener = TcpListenerCore(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 8, high: 9)
    _ = withTcpSegment(sequence: 900, flags: [.syn], options: synOptions()) {
      listener.input($0, key: key, now: 0)
    }
    let stray = withTcpSegment(sequence: 902, acknowledgment: 1, flags: [.rst, .ack]) {
      listener.input($0, key: key, now: 1)
    }
    XCTAssertFalse(stray.events.halfOpenAbandoned)
    XCTAssertNotNil(listener.halfOpenEntry(key))

    let exact = withTcpSegment(sequence: 901, flags: [.rst]) {
      listener.input($0, key: key, now: 2)
    }
    XCTAssertTrue(exact.events.halfOpenAbandoned)
    XCTAssertNil(listener.halfOpenEntry(key))
  }
}
