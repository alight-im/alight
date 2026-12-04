// The on-target case `net.packetdrill` (Tarwin.md §21, the §34.1 Network
// suite: the reference packetdrill TCP suites). The harness is deliberately
// on target rather than a host replay: the same Embedded Swift build of
// TarwinTCP that a kernel composition links parses wire segments, owns their
// sequence/loss/flow-control state and emits synchronous transmit requests
// here. Abstract packetdrill sequence zero maps to the fixture's local ISS
// 1000 and peer ISS 70; outbound packets are consumed in exact emission
// order, so an implementation that emits too early, too late or a silently
// different segment fails rather than passing by omission.

import GuestSuite
import TarwinTCP

private let drillLocalBase: UInt32 = 1000
private let drillPeerBase: UInt32 = 70
private let drillMSS = 1460
private let drillBufferBytes = 4096

private struct DrillCapture {
  var sequence: UInt32 = 0
  var acknowledgment: UInt32 = 0
  var flags = TcpFlags(rawValue: 0)
  var payloadBytes = 0
  var copiedPayloadBytes = 0
  var window: UInt16 = 0
  var cause = TcpTransmitCause.acknowledgment
  var maximumSegmentSize: UInt16?
  var windowScale: UInt8?
  var sackPermitted = false
  var timestampValue: UInt32?
  var timestampEcho: UInt32?
  var sackCount = 0
  var sackLeft = InlineArray<4, UInt32>(repeating: 0)
  var sackRight = InlineArray<4, UInt32>(repeating: 0)
}

private struct DrillEmissions {
  var packets = InlineArray<96, DrillCapture>(repeating: DrillCapture())
  var count = 0
  var consumed = 0
  var overflowed = false
  var copyMismatches = 0

  mutating func append(_ transmit: TcpTransmit, copiedPayloadBytes: Int) {
    guard count < packets.count else {
      overflowed = true
      return
    }
    var capture = DrillCapture()
    capture.sequence = transmit.sequence.rawValue
    capture.acknowledgment = transmit.acknowledgment.rawValue
    capture.flags = transmit.flags
    capture.payloadBytes = transmit.payloadBytes
    capture.copiedPayloadBytes = copiedPayloadBytes
    capture.window = transmit.window
    capture.cause = transmit.cause
    capture.maximumSegmentSize = transmit.options.maximumSegmentSize
    capture.windowScale = transmit.options.windowScale
    capture.sackPermitted = transmit.options.sackPermitted
    capture.timestampValue = transmit.options.timestamp?.value
    capture.timestampEcho = transmit.options.timestamp?.echo
    capture.sackCount = transmit.options.sacks.count
    var index = 0
    while index < transmit.options.sacks.count, index < 4 {
      if let block = transmit.options.sacks[index] {
        capture.sackLeft[index] = block.start.rawValue
        capture.sackRight[index] = block.end.rawValue
      }
      index += 1
    }
    if copiedPayloadBytes != transmit.payloadBytes { copyMismatches += 1 }
    packets[count] = capture
    count += 1
  }
}

private func drillEmitter(_ outbox: UnsafeMutablePointer<DrillEmissions>) -> TcpEmitHandler {
  { transmit, first, second in
    outbox.pointee.append(transmit, copiedPayloadBytes: first.count + second.count)
  }
}

private struct DrillHarness {
  var core: TcpConnectionCore
  let outbox: UnsafeMutablePointer<DrillEmissions>
  let wire: UnsafeMutableBufferPointer<UInt8>
  let payload: UnsafeMutableBufferPointer<UInt8>
  var passive = false

  mutating func listen() -> Bool {
    guard core.state == .closed else { return false }
    passive = true
    return true
  }

  mutating func connect(now: UInt64) -> Bool {
    core.openActive(now: now, emit: drillEmitter(outbox))
  }

  /// Fire every transport timer due at `now`, then pump output. Timer kind
  /// and deadline both come from the transport's own serialized state; the
  /// harness does not guess which recovery mechanism ought to answer.
  mutating func service(now: UInt64) {
    var rounds = 0
    while rounds < 8 {
      var fired = false
      let loss = core.lossTimer(now: now)
      if let deadline = loss.deadline, deadline <= now {
        _ = core.timer(loss, now: now, emit: drillEmitter(outbox))
        fired = true
      }
      if let delayed = core.delayedAcknowledgmentTimer(), delayed <= now {
        if core.delayedAcknowledgmentExpired(now: now, emit: drillEmitter(outbox)) {
          fired = true
        }
      }
      if !fired { break }
      rounds += 1
    }
    core.pump(now: now, maximumSegments: 8, emit: drillEmitter(outbox))
  }

  /// Inject one packetdrill inbound packet. `sequence` and payload content
  /// are peer-relative; `acknowledgment` and inbound SACK edges are
  /// local-relative, exactly as in the packetdrill notation.
  mutating func input(
    sequence: UInt32, acknowledgment: UInt32?, flags: TcpFlags, payloadBytes: Int = 0,
    window: UInt16 = 4096, maximumSegmentSize: UInt16? = nil, sackPermitted: Bool = false,
    windowScale: UInt8? = nil, timestampValue: UInt32? = nil, timestampEcho: UInt32? = nil,
    sackLeft: UInt32 = 0, sackRight: UInt32 = 0, now: UInt64
  ) -> Bool {
    guard payloadBytes <= payload.count else { return false }
    var index = 0
    while index < payloadBytes {
      payload[index] = UInt8(truncatingIfNeeded: sequence + UInt32(index))
      index += 1
    }
    var options = TcpHeaderOptions()
    options.maximumSegmentSize = maximumSegmentSize
    options.windowScale = windowScale
    options.sackPermitted = sackPermitted
    if let timestampValue, let timestampEcho {
      options.timestamp = (value: timestampValue, echo: timestampEcho)
    }
    if sackRight != 0 {
      options.sacks.insert(TcpSequenceRange(
        start: TcpSequenceNumber(drillLocalBase + sackLeft),
        end: TcpSequenceNumber(drillLocalBase + sackRight)))
    }
    guard let length = tcpWriteSegment(
      into: wire, sourcePort: 80, destinationPort: 0x8144,
      sequence: TcpSequenceNumber(drillPeerBase + sequence),
      acknowledgment: TcpSequenceNumber(acknowledgment.map { drillLocalBase + $0 } ?? 0),
      flags: flags, window: window, options: options,
      payload: UnsafeBufferPointer(start: payload.baseAddress, count: payloadBytes))
    else { return false }
    guard let segment = TcpSegmentView(
      bytes: UnsafeBufferPointer(start: wire.baseAddress, count: length))
    else { return false }
    if passive, core.state == .closed, flags.contains(.syn) {
      passive = false
      return core.openPassive(
        syn: segment, ipMark: .notEct, now: now, emit: drillEmitter(outbox))
    }
    _ = core.input(segment, ipMark: .notEct, now: now, emit: drillEmitter(outbox))
    service(now: now)
    return true
  }

  /// Consume the next outbound packet and hold it to one packetdrill
  /// expectation. Nil optional assertions are the notation's omitted fields;
  /// omitting one is not a wildcard for the fields the harness can know
  /// exactly (flags, sequence edges, payload length and emission order).
  mutating func expect(
    _ context: inout CaseContext, _ what: StaticString, now: UInt64,
    sequence: UInt32, payloadBytes: Int, flags: TcpFlags, acknowledgment: UInt32? = nil,
    window: UInt16? = nil, cause: TcpTransmitCause? = nil,
    maximumSegmentSize: UInt16? = nil, sackPermitted: Bool? = nil,
    timestampValue: UInt32? = nil, timestampEcho: UInt32? = nil,
    sackLeft: UInt32 = 0, sackRight: UInt32 = 0
  ) -> Bool {
    service(now: now)
    guard outbox.pointee.consumed < outbox.pointee.count else {
      context.fail("missing outbound packet")
      _ = context.expect(false, what)
      return false
    }
    let packet = outbox.pointee.packets[outbox.pointee.consumed]
    outbox.pointee.consumed += 1
    var holds = packet.sequence == drillLocalBase + sequence
      && packet.payloadBytes == payloadBytes && packet.flags == flags
    if let acknowledgment {
      holds = holds && packet.acknowledgment == drillPeerBase + acknowledgment
    }
    if let window { holds = holds && packet.window == window }
    if let cause { holds = holds && packet.cause == cause }
    if let maximumSegmentSize {
      holds = holds && packet.maximumSegmentSize == maximumSegmentSize
    }
    if let sackPermitted { holds = holds && packet.sackPermitted == sackPermitted }
    if let timestampValue { holds = holds && packet.timestampValue == timestampValue }
    if let timestampEcho { holds = holds && packet.timestampEcho == timestampEcho }
    if sackRight != 0 {
      holds = holds && packet.sackCount == 1
      if packet.sackCount == 1 {
        holds = holds && packet.sackLeft[0] == drillPeerBase + sackLeft
          && packet.sackRight[0] == drillPeerBase + sackRight
      }
    }
    if !holds {
      context.capture.note("outbound-sequence", UInt64(packet.sequence))
      context.capture.note("outbound-acknowledgment", UInt64(packet.acknowledgment))
      context.capture.note("outbound-flags", UInt64(packet.flags.rawValue))
      context.capture.note("outbound-payload", UInt64(packet.payloadBytes))
      context.capture.note("outbound-window", UInt64(packet.window))
    }
    return context.expect(holds, what)
  }

  mutating func write(
    _ context: inout CaseContext, bytes: Int, expected: Int, now: UInt64, what: StaticString
  ) -> Bool {
    guard bytes <= payload.count else {
      return context.expect(false, what)
    }
    let accepted = core.send(
      UnsafeBufferPointer(start: payload.baseAddress, count: bytes),
      now: now, emit: drillEmitter(outbox))
    return context.expect(accepted == expected, what)
  }

  mutating func read(
    _ context: inout CaseContext, bytes: Int, expected: Int, firstSequence: UInt32,
    what: StaticString
  ) -> Bool {
    let output = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: max(bytes, 1))
    defer { output.deallocate() }
    let count = core.receive(into: output)
    var content = count == expected
    var index = 0
    while content, index < count {
      content = output[index] == UInt8(truncatingIfNeeded: firstSequence + UInt32(index))
      index += 1
    }
    return context.expect(content, what)
  }

  mutating func close(now: UInt64) -> Bool {
    core.close(now: now, emit: drillEmitter(outbox))
  }

  func finish(
    _ context: inout CaseContext, _ what: StaticString,
    state: TcpConnectionState = .established
  ) -> Bool {
    context.expect(
      core.state == state && outbox.pointee.consumed == outbox.pointee.count
        && !outbox.pointee.overflowed && outbox.pointee.copyMismatches == 0,
      what)
  }
}

private func withDrillHarness(
  timestamps: Bool, _ body: (inout DrillHarness) -> Void
) {
  let send = UnsafeMutableRawPointer.allocate(byteCount: drillBufferBytes, alignment: 16)
  let receive = UnsafeMutableRawPointer.allocate(byteCount: drillBufferBytes, alignment: 16)
  let bits = UnsafeMutablePointer<UInt64>.allocate(capacity: drillBufferBytes / 64)
  let records = UnsafeMutablePointer<TcpFlightRecord>.allocate(capacity: 32)
  let outbox = UnsafeMutablePointer<DrillEmissions>.allocate(capacity: 1)
  let wire = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 2048)
  let payload = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: 1600)
  bits.initialize(repeating: 0, count: drillBufferBytes / 64)
  let empty = TcpFlightRecord(
    sequence: TcpSequenceNumber(0), payloadBytes: 1, firstSent: 0, lastSent: 0)
  records.initialize(repeating: empty, count: 32)
  outbox.initialize(to: DrillEmissions())
  wire.initialize(repeating: 0)
  payload.initialize(repeating: 0)
  defer {
    send.deallocate()
    receive.deallocate()
    bits.deinitialize(count: drillBufferBytes / 64)
    bits.deallocate()
    records.deinitialize(count: 32)
    records.deallocate()
    outbox.deinitialize(count: 1)
    outbox.deallocate()
    wire.deallocate()
    payload.deallocate()
  }
  var configuration = TcpConnectionConfiguration()
  configuration.localWindowScale = 0
  configuration.timestamps = timestamps
  configuration.selectiveAcknowledgments = true
  configuration.accurateEcn = false
  configuration.noDelay = true
  guard let core = TcpConnectionCore(
    sendBytes: UnsafeMutableRawBufferPointer(start: send, count: drillBufferBytes),
    receiveBytes: UnsafeMutableRawBufferPointer(start: receive, count: drillBufferBytes),
    receiveBits: UnsafeMutableBufferPointer(start: bits, count: drillBufferBytes / 64),
    flightRecords: UnsafeMutableBufferPointer(start: records, count: 32),
    initialSendSequence: TcpSequenceNumber(drillLocalBase),
    maximumSegmentSize: drillMSS,
    configuration: configuration)
  else { return }
  var harness = DrillHarness(core: core, outbox: outbox, wire: wire, payload: payload)
  body(&harness)
}

private func drillActiveOpen(
  _ harness: inout DrillHarness, _ context: inout CaseContext, timestamps: Bool = false
) -> Bool {
  guard context.expect(harness.connect(now: 1_000_000), "connect emits the active-open SYN"),
    harness.expect(
      &context, "packetdrill active SYN", now: 1_000_000,
      sequence: 0, payloadBytes: 0, flags: [.syn], window: 4096, cause: .syn,
      maximumSegmentSize: UInt16(drillMSS), sackPermitted: true,
      timestampValue: timestamps ? 1 : nil)
  else { return false }
  var timestampValue: UInt32?
  var timestampEcho: UInt32?
  if timestamps {
    timestampValue = 5_000
    timestampEcho = 1
  }
  guard context.expect(
    harness.input(
      sequence: 0, acknowledgment: 1, flags: [.syn, .ack], window: 60_000,
      maximumSegmentSize: UInt16(drillMSS), sackPermitted: true,
      timestampValue: timestampValue, timestampEcho: timestampEcho, now: 2_000_000),
    "the peer SYN/ACK is accepted"),
    harness.expect(
      &context, "packetdrill handshake ACK", now: 2_000_000,
      sequence: 1, payloadBytes: 0, flags: [.ack], acknowledgment: 1,
      window: 4096, cause: .acknowledgment,
      timestampValue: timestamps ? 2 : nil, timestampEcho: timestamps ? 5_000 : nil)
  else { return false }
  return true
}

private func packetdrillActiveClose(_ context: inout CaseContext) -> Bool {
  var passed = false
  withDrillHarness(timestamps: false) { harness in
    guard drillActiveOpen(&harness, &context),
      harness.write(&context, bytes: 100, expected: 100, now: 3_000_000, what: "write accepts one hundred bytes"),
      harness.expect(
        &context, "packetdrill data segment", now: 3_000_000,
        sequence: 1, payloadBytes: 100, flags: [.ack], acknowledgment: 1,
        window: 4096, cause: .data),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 101, flags: [.ack], window: 60_000, now: 4_000_000),
        "the data acknowledgment is accepted"),
      context.expect(harness.close(now: 5_000_000), "close emits a FIN"),
      harness.expect(
        &context, "packetdrill close FIN", now: 5_000_000,
        sequence: 101, payloadBytes: 0, flags: [.ack, .fin], acknowledgment: 1,
        cause: .finish),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 102, flags: [.ack], window: 60_000, now: 6_000_000),
        "the FIN acknowledgment is accepted"),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 102, flags: [.ack, .fin], window: 60_000,
          now: 7_000_000),
        "the peer FIN is accepted"),
      harness.expect(
        &context, "packetdrill final ACK", now: 7_000_000,
        sequence: 102, payloadBytes: 0, flags: [.ack], acknowledgment: 2,
        cause: .acknowledgment),
      harness.finish(
        &context, "no unexpected active-close packets", state: .timeWait)
    else { return }
    passed = true
  }
  return passed
}

private func packetdrillPassiveClose(_ context: inout CaseContext) -> Bool {
  var passed = false
  withDrillHarness(timestamps: false) { harness in
    guard context.expect(harness.listen(), "listen enters the passive fixture"),
      context.expect(
        harness.input(
          sequence: 0, acknowledgment: nil, flags: [.syn], window: 60_000,
          maximumSegmentSize: 1000, sackPermitted: true, now: 1_000_000),
        "the passive SYN is accepted"),
      harness.expect(
        &context, "packetdrill passive SYN/ACK", now: 1_000_000,
        sequence: 0, payloadBytes: 0, flags: [.syn, .ack], acknowledgment: 1,
        window: 4096, cause: .synAck,
        maximumSegmentSize: UInt16(drillMSS), sackPermitted: true),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 1, flags: [.ack], window: 60_000, now: 2_000_000),
        "the passive handshake ACK is accepted"),
      harness.write(&context, bytes: 100, expected: 100, now: 3_000_000, what: "accepted stream writes one hundred bytes"),
      harness.expect(
        &context, "packetdrill passive data", now: 3_000_000,
        sequence: 1, payloadBytes: 100, flags: [.ack], acknowledgment: 1,
        cause: .data),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 101, flags: [.ack], window: 60_000, now: 4_000_000),
        "the passive data acknowledgment is accepted"),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 101, flags: [.ack, .fin], window: 60_000,
          now: 5_000_000),
        "the peer FIN is accepted"),
      harness.expect(
        &context, "packetdrill passive FIN ACK", now: 5_000_000,
        sequence: 101, payloadBytes: 0, flags: [.ack], acknowledgment: 2,
        cause: .acknowledgment),
      context.expect(harness.close(now: 6_000_000), "passive close emits a FIN"),
      harness.expect(
        &context, "packetdrill passive FIN", now: 6_000_000,
        sequence: 101, payloadBytes: 0, flags: [.ack, .fin], acknowledgment: 2,
        cause: .finish),
      context.expect(
        harness.input(
          sequence: 2, acknowledgment: 102, flags: [.ack], window: 60_000, now: 7_000_000),
        "the passive FIN acknowledgment is accepted"),
      harness.finish(
        &context, "no unexpected passive-close packets", state: .closed)
    else { return }
    passed = true
  }
  return passed
}

private func packetdrillOutOfOrderSack(_ context: inout CaseContext) -> Bool {
  var passed = false
  withDrillHarness(timestamps: false) { harness in
    guard drillActiveOpen(&harness, &context),
      context.expect(
        harness.input(
          sequence: 5, acknowledgment: 1, flags: [.ack], payloadBytes: 3,
          window: 60_000, now: 3_000_000),
        "out-of-order payload is accepted"),
      harness.expect(
        &context, "packetdrill out-of-order SACK", now: 3_000_000,
        sequence: 1, payloadBytes: 0, flags: [.ack], acknowledgment: 1,
        cause: .acknowledgment, sackLeft: 5, sackRight: 8),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 1, flags: [.ack], payloadBytes: 4,
          window: 60_000, now: 4_000_000),
        "the missing in-order payload is accepted"),
      harness.expect(
        &context, "packetdrill reassembly ACK", now: 4_000_000,
        sequence: 1, payloadBytes: 0, flags: [.ack], acknowledgment: 8,
        cause: .acknowledgment),
      harness.read(
        &context, bytes: 7, expected: 7, firstSequence: 1,
        what: "read returns the reassembled byte stream exactly"),
      harness.finish(&context, "no unexpected SACK packets")
    else { return }
    passed = true
  }
  return passed
}

private func packetdrillNoAckValidation(_ context: inout CaseContext) -> Bool {
  var passed = false
  withDrillHarness(timestamps: false) { harness in
    guard drillActiveOpen(&harness, &context),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: nil, flags: [], payloadBytes: 8,
          window: 60_000, now: 3_000_000),
        "a synchronized segment without ACK can be injected"),
      harness.read(
        &context, bytes: 1, expected: 0, firstSequence: 1,
        what: "a synchronized segment without ACK is dropped"),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 1, flags: [.ack], payloadBytes: 8,
          window: 60_000, now: 4_000_000),
        "the same payload with ACK is accepted"),
      harness.read(
        &context, bytes: 8, expected: 8, firstSequence: 1,
        what: "read returns the validated byte stream exactly"),
      harness.finish(&context, "no unexpected validation packets")
    else { return }
    passed = true
  }
  return passed
}

private func packetdrillRetransmission(_ context: inout CaseContext) -> Bool {
  var passed = false
  withDrillHarness(timestamps: false) { harness in
    guard drillActiveOpen(&harness, &context),
      harness.write(&context, bytes: 100, expected: 100, now: 3_000_000, what: "retransmission write is accepted"),
      harness.expect(
        &context, "packetdrill original data flight", now: 3_000_000,
        sequence: 1, payloadBytes: 100, flags: [.ack], acknowledgment: 1,
        cause: .data),
      harness.expect(
        &context, "packetdrill retransmission after ACK loss", now: 6_000_000,
        sequence: 1, payloadBytes: 100, flags: [.ack], acknowledgment: 1,
        cause: .tailLossProbe),
      context.expect(
        harness.input(
          sequence: 1, acknowledgment: 101, flags: [.ack], window: 60_000, now: 7_000_000),
        "the late cumulative acknowledgment is accepted"),
      harness.finish(&context, "no unexpected retransmission packets")
    else { return }
    passed = true
  }
  return passed
}

private func packetdrillTimestamps(_ context: inout CaseContext) -> Bool {
  var passed = false
  withDrillHarness(timestamps: true) { harness in
    guard drillActiveOpen(&harness, &context, timestamps: true),
      context.expect(
        harness.input(
          sequence: 5, acknowledgment: 1, flags: [.ack], payloadBytes: 4,
          window: 60_000, timestampValue: 5_001, timestampEcho: 2, now: 3_000_000),
        "timestamped payload is accepted"),
      harness.expect(
        &context, "packetdrill timestamp echo", now: 3_000_000,
        sequence: 1, payloadBytes: 0, flags: [.ack], acknowledgment: 1,
        cause: .acknowledgment, timestampValue: 3, timestampEcho: 5_001,
        sackLeft: 5, sackRight: 9),
      harness.finish(&context, "no unexpected timestamp packets")
    else { return }
    passed = true
  }
  return passed
}

private func packetdrill(_ context: inout CaseContext) {
  measuredCaseBehavior(
    &context, rowKind: "network-behavior", health: "tarwin-network-health",
    behavior: "packetdrill-tcp-suites"
  ) { context in
    var passed: UInt64 = 0
    if packetdrillActiveClose(&context) { passed += 1 }
    if packetdrillPassiveClose(&context) { passed += 1 }
    if packetdrillOutOfOrderSack(&context) { passed += 1 }
    if packetdrillNoAckValidation(&context) { passed += 1 }
    if packetdrillRetransmission(&context) { passed += 1 }
    if packetdrillTimestamps(&context) { passed += 1 }
    context.capture.note("packetdrill-scenarios-passed", passed)
    context.capture.note("packetdrill-scenarios-planned", 6)
    if passed == 6 { context.completeBehavior() }
  }
}

func networkCases() -> [GuestCase] {
  [GuestCase("net.packetdrill", packetdrill)]
}
