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
      TcpSha256.hash([]).bytes.map { String(format: "%02x", $0) }.joined(),
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    XCTAssertEqual(
      TcpSha256.hash(Array("abc".utf8)).bytes.map { String(format: "%02x", $0) }.joined(),
      "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

    let whole = Array("The quick brown fox jumps over the lazy dog".utf8)
    var incremental = TcpSha256()
    whole[0..<9].withUnsafeBufferPointer { incremental.append($0) }
    whole[9...].withUnsafeBufferPointer { incremental.append($0) }
    XCTAssertEqual(
      incremental.digest().bytes.map { String(format: "%02x", $0) }.joined(),
      "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592")

    let key = [UInt8](repeating: 0x0b, count: 20)
    let message = Array("Hi There".utf8)
    XCTAssertEqual(
      TcpHmacSha256.authenticate(key: key, message: message).bytes.map { String(format: "%02x", $0) }.joined(),
      "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
    XCTAssertEqual(
      TcpHmacSha256.authenticate(
        key: Array("Jefe".utf8), message: Array("what do ya want for nothing?".utf8)
      ).bytes.map { String(format: "%02x", $0) }.joined(),
      "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")

    // RFC 4231 case 6 reduces a key longer than one block before padding.
    // Feed the message in irregular pieces so the same normalization and
    // streaming path used by cookies is exercised across block boundaries.
    let longKey = [UInt8](repeating: 0xaa, count: 131)
    let longMessage = Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)
    let streamed = longKey.withUnsafeBufferPointer { keyBytes in
      longMessage.withUnsafeBufferPointer { messageBytes in
        var mac = TcpHmacSha256(key: keyBytes)
        for index in 0..<17 { mac.append(messageBytes[index]) }
        mac.append(UnsafeBufferPointer(
          start: messageBytes.baseAddress?.advanced(by: 17), count: messageBytes.count - 17))
        return mac.digest()
      }
    }
    XCTAssertEqual(
      streamed.bytes.map { String(format: "%02x", $0) }.joined(),
      "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
  }

  func testStatefulPassiveHandshakeNegotiatesAndQueuesAccept() {
    var configuration = TcpListenerConfiguration()
    configuration.synAckInitialInterval = 100
    let fixture = TcpListenerFixture(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 11, high: 22)

    let syn = withTcpSegment(sequence: 1_000, flags: [.syn], options: synOptions(mss: 1_440, scale: 15)) { segment in
      fixture.core.input(segment, key: key, now: 0)
    }
    XCTAssertEqual(syn.directives, [.sendSynAck(key: key)])
    XCTAssertTrue(syn.events.halfOpenCreated)
    guard let entry = fixture.core.halfOpenEntry(key) else { return XCTFail("half-open entry missing") }
    XCTAssertEqual(entry.peerMaximumSegmentSize, 1_440)
    XCTAssertEqual(entry.peerWindowScale, 14)
    XCTAssertTrue(entry.timestamps)
    XCTAssertTrue(entry.selectiveAcknowledgments)

    let ack = withTcpSegment(
      sequence: 1_001,
      acknowledgment: (entry.initialSendSequence + 1).rawValue,
      flags: [.ack]
    ) { segment in
      fixture.core.input(segment, key: key, now: 10)
    }
    XCTAssertEqual(ack.directives, [.feedConnection(key: key)])
    XCTAssertTrue(ack.events.handshakeCompleted)
    XCTAssertTrue(ack.events.acceptAvailable)
    XCTAssertEqual(fixture.core.halfOpenCount, 0)
    XCTAssertEqual(fixture.core.accept(), key)
    XCTAssertNil(fixture.core.accept())
  }

  func testSynAckRetransmissionBudgetMeansExactlyThatManyRetries() {
    var configuration = TcpListenerConfiguration()
    configuration.synAckInitialInterval = 100
    configuration.synAckRetries = 2
    configuration.halfOpenLifetime = 10_000
    let fixture = TcpListenerFixture(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 33, high: 44)
    _ = withTcpSegment(sequence: 2_000, flags: [.syn], options: synOptions()) { segment in
      fixture.core.input(segment, key: key, now: 0)
    }
    XCTAssertEqual(fixture.core.nextDeadline(), 100)
    XCTAssertEqual(fixture.core.poll(now: 99).retransmit, [])
    XCTAssertEqual(fixture.core.poll(now: 100).retransmit, [key])
    XCTAssertEqual(fixture.core.nextDeadline(), 300)
    XCTAssertEqual(fixture.core.poll(now: 300).retransmit, [key])
    XCTAssertEqual(fixture.core.nextDeadline(), 700)
    let expired = fixture.core.poll(now: 700)
    XCTAssertEqual(expired.retransmit, [])
    XCTAssertEqual(expired.abandoned, [key])
    XCTAssertEqual(fixture.core.halfOpenCount, 0)
  }

  func testAcceptBackpressureKeepsCompletingHandshakeStateful() {
    var configuration = TcpListenerConfiguration()
    configuration.synAckInitialInterval = 100
    configuration.acceptCapacity = 1
    let fixture = TcpListenerFixture(configuration: configuration, secret: Array(0..<32))
    let firstKey = TcpListenerKey(low: 1, high: 1)
    let secondKey = TcpListenerKey(low: 2, high: 2)
    _ = withTcpSegment(sequence: 100, flags: [.syn], options: synOptions()) {
      fixture.core.input($0, key: firstKey, now: 0)
    }
    _ = withTcpSegment(sequence: 200, flags: [.syn], options: synOptions()) {
      fixture.core.input($0, key: secondKey, now: 0)
    }
    let firstEntry = fixture.core.halfOpenEntry(firstKey)!
    let secondEntry = fixture.core.halfOpenEntry(secondKey)!

    let firstAck = withTcpSegment(
      sequence: 101, acknowledgment: (firstEntry.initialSendSequence + 1).rawValue, flags: [.ack]
    ) { fixture.core.input($0, key: firstKey, now: 1) }
    XCTAssertTrue(firstAck.events.handshakeCompleted)

    let blocked = withTcpSegment(
      sequence: 201, acknowledgment: (secondEntry.initialSendSequence + 1).rawValue, flags: [.ack]
    ) { fixture.core.input($0, key: secondKey, now: 2) }
    XCTAssertEqual(blocked.directives, [.discard])
    XCTAssertFalse(blocked.events.handshakeCompleted)
    XCTAssertNotNil(fixture.core.halfOpenEntry(secondKey))
    XCTAssertEqual(fixture.core.pendingAcceptCount, 1)

    XCTAssertEqual(fixture.core.accept(), firstKey)
    let admitted = withTcpSegment(
      sequence: 201, acknowledgment: (secondEntry.initialSendSequence + 1).rawValue, flags: [.ack]
    ) { fixture.core.input($0, key: secondKey, now: 3) }
    XCTAssertTrue(admitted.events.handshakeCompleted)
    XCTAssertEqual(fixture.core.accept(), secondKey)
  }

  func testSynCookiesCompleteOnlyInsideTheirTimeAndSecretValidity() {
    var configuration = TcpListenerConfiguration()
    configuration.backlogCapacity = 0
    configuration.cookieQuantum = 1_000
    let fixture = TcpListenerFixture(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 77, high: 88)

    let answer = withTcpSegment(sequence: 5_000, flags: [.syn], options: synOptions(mss: 1_400)) { segment in
      fixture.core.input(segment, key: key, now: 0)
    }
    guard case .statelessSynAck(_, let iss, let irs, let mssIndex) = answer.directives.first else {
      return XCTFail("pressured listener did not emit a cookie SYN/ACK")
    }
    XCTAssertEqual(irs, TcpSequenceNumber(5_000))
    XCTAssertEqual(mssIndex, 2)
    XCTAssertEqual(fixture.core.validateCookie(iss, key: key, now: 0), mssIndex)
    XCTAssertEqual(fixture.core.validateCookie(iss, key: key, now: 1_000), mssIndex)
    XCTAssertNil(fixture.core.validateCookie(iss, key: key, now: 2_000))
    XCTAssertNil(fixture.core.validateCookie(iss, key: key, now: 32_000))

    let completed = withTcpSegment(
      sequence: 5_001, acknowledgment: (iss + 1).rawValue, flags: [.ack]
    ) { fixture.core.input($0, key: key, now: 500) }
    XCTAssertEqual(completed.directives, [.cookieHandshakeCompleted(key: key, maximumSegmentSizeIndex: mssIndex)])
    XCTAssertTrue(completed.events.handshakeCompleted)
    XCTAssertEqual(fixture.core.accept(), key)

    fixture.core.rotateSecret([UInt8](repeating: 0xa5, count: 32))
    XCTAssertNil(fixture.core.validateCookie(iss, key: key, now: 0))
  }

  func testHalfOpenResetRequiresExactReceiveNext() {
    let configuration = TcpListenerConfiguration()
    let fixture = TcpListenerFixture(configuration: configuration, secret: Array(0..<32))
    let key = TcpListenerKey(low: 8, high: 9)
    _ = withTcpSegment(sequence: 900, flags: [.syn], options: synOptions()) {
      fixture.core.input($0, key: key, now: 0)
    }
    let stray = withTcpSegment(sequence: 902, acknowledgment: 1, flags: [.rst, .ack]) {
      fixture.core.input($0, key: key, now: 1)
    }
    XCTAssertFalse(stray.events.halfOpenAbandoned)
    XCTAssertNotNil(fixture.core.halfOpenEntry(key))

    let exact = withTcpSegment(sequence: 901, flags: [.rst]) {
      fixture.core.input($0, key: key, now: 2)
    }
    XCTAssertTrue(exact.events.halfOpenAbandoned)
    XCTAssertNil(fixture.core.halfOpenEntry(key))
  }

  func testCookieMssTableCopiesAtMostEightEntries() {
    var source: [UInt16] = [1_500, 1_400, 1_280]
    let table = TcpListenerMssTable(source)
    XCTAssertEqual(table?.count, 3)
    source[0] = 500
    XCTAssertEqual(table?[0], 1_500)
    XCTAssertEqual(table?[1], 1_400)
    XCTAssertEqual(table?[2], 1_280)
    XCTAssertNil(TcpListenerMssTable([]))
    XCTAssertNil(TcpListenerMssTable([UInt16](repeating: 1_460, count: 9)))
  }

  func testFixedStorageRejectsConfiguredCapacitiesItCannotHold() {
    let storage = TcpListenerHostedStorage(backlogCapacity: 1, acceptCapacity: 1)!
    var configuration = TcpListenerConfiguration()
    configuration.backlogCapacity = 2
    configuration.acceptCapacity = 1
    XCTAssertNil(TcpListenerCore(
      configuration: configuration, secret: Array(0..<32),
      halfOpenStorage: storage.halfOpen, acceptStorage: storage.accept))
    configuration.backlogCapacity = 1
    configuration.acceptCapacity = 2
    XCTAssertNil(TcpListenerCore(
      configuration: configuration, secret: Array(0..<32),
      halfOpenStorage: storage.halfOpen, acceptStorage: storage.accept))
    configuration.acceptCapacity = 1
    XCTAssertNotNil(TcpListenerCore(
      configuration: configuration, secret: Array(0..<32),
      halfOpenStorage: storage.halfOpen, acceptStorage: storage.accept))
  }

  func testDirectEmissionAndTimerClosuresPreserveDenseFixedTables() {
    var configuration = TcpListenerConfiguration()
    configuration.backlogCapacity = 2
    configuration.acceptCapacity = 2
    configuration.synAckRetries = 0
    configuration.synAckInitialInterval = 100
    configuration.halfOpenLifetime = 10_000
    let storage = TcpListenerHostedStorage(backlogCapacity: 2, acceptCapacity: 2)!
    var listener = [UInt8](repeating: 7, count: 32).withUnsafeBufferPointer { secret in
      TcpListenerCore(
        configuration: configuration, secret: secret,
        halfOpenStorage: storage.halfOpen, acceptStorage: storage.accept)
    }!
    defer { XCTAssertEqual(storage.halfOpen.count, 2) }

    let first = TcpListenerKey(low: 1, high: 10)
    let second = TcpListenerKey(low: 2, high: 20)
    var emitted: [TcpListenerDirective] = []
    let firstEvents = withTcpSegment(sequence: 10, flags: [.syn], options: synOptions()) { segment in
      listener.input(segment, key: first, now: 0, emit: { emitted.append($0) })
    }
    XCTAssertTrue(firstEvents.halfOpenCreated)
    XCTAssertEqual(emitted, [.sendSynAck(key: first)])
    emitted.removeAll()
    _ = withTcpSegment(sequence: 20, flags: [.syn], options: synOptions()) { segment in
      listener.input(segment, key: second, now: 10, emit: { emitted.append($0) })
    }
    XCTAssertEqual(emitted, [.sendSynAck(key: second)])
    XCTAssertEqual(listener.halfOpenCount, 2)

    var retransmitted: [TcpListenerKey] = []
    var abandoned: [TcpListenerKey] = []
    listener.poll(
      now: 100,
      retransmit: { retransmitted.append($0) },
      abandoned: { abandoned.append($0) })
    XCTAssertEqual(retransmitted, [])
    XCTAssertEqual(abandoned, [first])
    XCTAssertEqual(listener.halfOpenCount, 1)
    XCTAssertNil(listener.halfOpenEntry(first))
    XCTAssertNotNil(listener.halfOpenEntry(second))
    XCTAssertEqual(listener.nextDeadline(), 110)

    abandoned.removeAll()
    listener.poll(
      now: 110,
      retransmit: { retransmitted.append($0) },
      abandoned: { abandoned.append($0) })
    XCTAssertEqual(abandoned, [second])
    XCTAssertEqual(listener.halfOpenCount, 0)
    XCTAssertNil(listener.nextDeadline())
  }
}
