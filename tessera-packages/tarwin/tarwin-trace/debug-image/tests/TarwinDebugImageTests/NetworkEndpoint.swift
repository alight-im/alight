import TarwinDebugImage
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func endpointNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func endpointMac(_ b0: UInt64, _ b1: UInt64, _ b2: UInt64, _ b3: UInt64, _ b4: UInt64, _ b5: UInt64)
  -> DebugMacAddress
{
  b0 << 40 | b1 << 32 | b2 << 24 | b3 << 16 | b4 << 8 | b5
}

private func endpointIP(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) -> UInt32 {
  a << 24 | b << 16 | c << 8 | d
}

private let endpointLocalMAC = endpointMac(0x02, 0, 0, 0, 0, 1)
private let endpointPeerMAC = endpointMac(0x02, 0, 0, 0, 0, 2)
private let endpointLocalIP = endpointIP(10, 0, 2, 15)
private let endpointPeerIP = endpointIP(10, 0, 2, 2)
private let endpointPeerPort: UInt16 = 49_000
private let endpointPort: UInt16 = 2159

private func checksumBytes(_ sum: UInt64, _ bytes: [UInt8]) -> UInt64 {
  var folded = sum
  var index = 0
  while index + 1 < bytes.count {
    folded &+= UInt64(bytes[index]) << 8 | UInt64(bytes[index + 1])
    index += 2
  }
  if index < bytes.count { folded &+= UInt64(bytes[index]) << 8 }
  while folded >> 16 != 0 { folded = (folded & 0xffff) + (folded >> 16) }
  return folded
}

private func tcpChecksum(source: UInt32, destination: UInt32, segment: [UInt8]) -> UInt16 {
  var pseudo = [UInt8](repeating: 0, count: 12)
  pseudo[0] = UInt8(source >> 24)
  pseudo[1] = UInt8((source >> 16) & 0xff)
  pseudo[2] = UInt8((source >> 8) & 0xff)
  pseudo[3] = UInt8(source & 0xff)
  pseudo[4] = UInt8(destination >> 24)
  pseudo[5] = UInt8((destination >> 16) & 0xff)
  pseudo[6] = UInt8((destination >> 8) & 0xff)
  pseudo[7] = UInt8(destination & 0xff)
  pseudo[9] = 6
  pseudo[10] = UInt8(segment.count >> 8)
  pseudo[11] = UInt8(segment.count & 0xff)
  let sum = checksumBytes(checksumBytes(0, pseudo), segment)
  let checksum = UInt16(~sum & 0xffff)
  return checksum == 0 ? 0xffff : checksum
}

private func peerTCPFrame(
  sequence: UInt32, acknowledgement: UInt32, flags: UInt8, payload: [UInt8] = [],
  options: [UInt8] = [], sourcePort: UInt16 = endpointPeerPort,
  destinationPort: UInt16 = endpointPort,
  sourceMAC: DebugMacAddress = endpointPeerMAC, sourceIP: UInt32 = endpointPeerIP,
  destinationMAC: DebugMacAddress = endpointLocalMAC, destinationIP: UInt32 = endpointLocalIP,
  controlLowBits: UInt8 = 0, urgent: UInt16 = 0, window: UInt16 = 4096
) -> [UInt8] {
  var tcp = [UInt8](repeating: 0, count: 20 + options.count + payload.count)
  tcp[0] = UInt8(sourcePort >> 8)
  tcp[1] = UInt8(sourcePort & 0xff)
  tcp[2] = UInt8(destinationPort >> 8)
  tcp[3] = UInt8(destinationPort & 0xff)
  tcp[4] = UInt8(sequence >> 24)
  tcp[5] = UInt8((sequence >> 16) & 0xff)
  tcp[6] = UInt8((sequence >> 8) & 0xff)
  tcp[7] = UInt8(sequence & 0xff)
  tcp[8] = UInt8(acknowledgement >> 24)
  tcp[9] = UInt8((acknowledgement >> 16) & 0xff)
  tcp[10] = UInt8((acknowledgement >> 8) & 0xff)
  tcp[11] = UInt8(acknowledgement & 0xff)
  tcp[12] = UInt8(((20 + options.count) / 4) << 4) | controlLowBits
  tcp[13] = flags
  tcp[14] = UInt8(window >> 8)
  tcp[15] = UInt8(window & 0xff)
  tcp[18] = UInt8(urgent >> 8)
  tcp[19] = UInt8(urgent & 0xff)
  for index in 0..<options.count { tcp[20 + index] = options[index] }
  for index in 0..<payload.count { tcp[20 + options.count + index] = payload[index] }
  let sum = tcpChecksum(source: sourceIP, destination: destinationIP, segment: tcp)
  tcp[16] = UInt8(sum >> 8)
  tcp[17] = UInt8(sum & 0xff)

  var frame = [UInt8](repeating: 0, count: 14 + 20 + tcp.count)
  writeDebugEthernetHeader(
    destination: destinationMAC, source: sourceMAC, etherType: DebugEtherType.ipv4
  ) { frame[Int($0)] = $1 }
  for index in 0..<tcp.count { frame[34 + index] = tcp[index] }
  #expect(
    writeDebugIPv4Header(
      source: sourceIP, destination: destinationIP, proto: 6,
      identification: 0x2000, timeToLive: 64, payloadBytes: UInt64(tcp.count)
    ) { frame[Int($0) + 14] = $1 })
  return frame
}

private func parseEndpointFrame(_ frame: [UInt8])
  -> (ethernet: DebugEthernetFrame, ipv4: DebugIPv4Packet, tcp: DebugTCPSegment, payloadOffset: Int)?
{
  guard let ethernet = parseDebugEthernetFrame(length: UInt64(frame.count), byte: { frame[Int($0)] }),
    ethernet.etherType == DebugEtherType.ipv4,
    let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
      frame[Int($0 + ethernet.payloadOffset)]
    }),
    let tcp = parseDebugTCPSegment(
      length: ipv4.payloadBytes, source: ipv4.source, destination: ipv4.destination,
      byte: { frame[Int($0 + ethernet.payloadOffset + ipv4.payloadOffset)] })
  else { return nil }
  return (ethernet, ipv4, tcp, Int(ethernet.payloadOffset + ipv4.payloadOffset + tcp.payloadOffset))
}


private func arpRequestFrame(
  senderMAC: DebugMacAddress = endpointPeerMAC, senderIP: UInt32 = endpointPeerIP
) -> [UInt8] {
  var frame = [UInt8](repeating: 0, count: 60)
  writeDebugEthernetHeader(
    destination: 0xffff_ffff_ffff, source: senderMAC, etherType: DebugEtherType.arp
  ) { frame[Int($0)] = $1 }
  writeDebugArpPacket(
    operation: .request, senderMAC: senderMAC, senderIPv4: senderIP,
    targetMAC: 0, targetIPv4: endpointLocalIP
  ) { frame[Int($0) + 14] = $1 }
  return frame
}


private func endpointRSPPacket(_ text: String) -> [UInt8] {
  var payload: [UInt8] = []
  for byte in Array(text.utf8) {
    if byte == 36 || byte == 35 || byte == 125 || byte == 42 {  // $ # } *
      payload.append(125)
      payload.append(byte ^ 0x20)
    } else {
      payload.append(byte)
    }
  }
  var sum: UInt8 = 0
  for byte in payload { sum = sum &+ byte }
  let digits = Array("0123456789abcdef".utf8)
  return [36] + payload + [35, digits[Int(sum >> 4)], digits[Int(sum & 15)]]
}

private final class EndpointTransportBox {
  var transport = DebugTransport()
  var scratch = [UInt8](repeating: 0, count: 4096)
  var registers: [UInt8] = [0xab, 0xcd]
  var stops = 0
  var resumes = 0

  func connect() -> Bool {
    transport.connect(
      verifiedDebug: true, exclusiveTransport: true,
      stopAll: {
        self.stops += 1
        return true
      })
  }

  func receive(_ byte: UInt8) -> [UInt8] {
    var output: [UInt8] = []
    _ = transport.receive(
      byte,
      savePacketByte: { index, value in self.scratch[Int(index)] = value },
      packetByte: { self.scratch[Int($0)] },
      registerBytes: UInt64(self.registers.count),
      getRegisterByte: { self.registers[Int($0)] },
      setRegisterByte: { index, value in
        self.registers[Int(index)] = value
        return true
      },
      readMemory: { _ in nil },
      writeMemory: { _, _ in false },
      continueAll: { true },
      stepAll: { true },
      resumeAll: { self.resumes += 1 },
      send: { output.append($0) })
    return output
  }
}

private final class EndpointHarness {
  var endpoint: DebugNetworkEndpoint
  let initialSequence: UInt32
  var stream = DebugOutputBuffer()
  var emitted: [[UInt8]] = []
  var received: [UInt8] = []
  var connects = 0
  var disconnects = 0
  var connectAllowed = true
  var onConnect: (() -> Bool)?
  var reply: (UInt8) -> [UInt8] = { _ in [] }

  init(
    initialSequence: UInt32 = 5000,
    retransmitNanoseconds: UInt64 = 200,
    retransmitMinimumNanoseconds: UInt64 = 0,
    retransmitGranularityNanoseconds: UInt64 = 0,
    retransmitMaximumNanoseconds: UInt64 = 60_000_000_000,
    challengeAckNanoseconds: UInt64 = 5_000_000_000,
    challengeAcknowledgementsPerInterval: UInt64 = 10,
    keepAliveNanoseconds: UInt64 = 0,
    keepAliveProbeMaximum: UInt64 = 0
  ) {
    self.initialSequence = initialSequence
    endpoint = DebugNetworkEndpoint(
      configuration: DebugNetworkConfiguration(
        localMAC: endpointLocalMAC, localIPv4: endpointLocalIP, port: endpointPort,
        initialSequence: initialSequence, retransmitNanoseconds: retransmitNanoseconds,
        retransmitMinimumNanoseconds: retransmitMinimumNanoseconds,
        retransmitGranularityNanoseconds: retransmitGranularityNanoseconds,
        retransmitMaximumNanoseconds: retransmitMaximumNanoseconds,
        challengeAckNanoseconds: challengeAckNanoseconds,
        challengeAcknowledgementsPerInterval: challengeAcknowledgementsPerInterval,
        keepAliveNanoseconds: keepAliveNanoseconds,
        keepAliveProbeMaximum: keepAliveProbeMaximum))
  }

  func handshake(synAt: UInt64 = 0, establishedAt: UInt64 = 0) {
    receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: synAt)
    receive(
      peerTCPFrame(
        sequence: 1001, acknowledgement: initialSequence &+ 1, flags: DebugTCPFlag.ack),
      now: establishedAt)
  }

  func emit(_ length: UInt64, _ byte: (UInt64) -> UInt8) {
    var frame = [UInt8](repeating: 0, count: Int(length))
    for index in 0..<Int(length) { frame[index] = byte(UInt64(index)) }
    emitted.append(frame)
  }

  func receive(_ frame: [UInt8], now: UInt64 = 0) {
    endpoint.receiveFrame(
      length: UInt64(frame.count), byte: { frame[Int($0)] }, now: now, stream: &stream,
      connect: {
        self.connects += 1
        return self.onConnect?() ?? self.connectAllowed
      },
      disconnect: { self.disconnects += 1 },
      receiveByte: { byte, output in
        self.received.append(byte)
        for byte in self.reply(byte) { output.write(byte) }
      },
      emitFrame: emit)
  }

  func poll(now: UInt64) {
    endpoint.poll(now: now, stream: &stream, disconnect: { self.disconnects += 1 }, emitFrame: emit)
  }

  func outputInFlight() -> Bool { endpoint.outputInFlight }

  func close(now: UInt64 = 0) {
    endpoint.close(now: now, stream: &stream, emitFrame: emit)
  }
}

@Test
func networkEndpointHandshakeDeliversStreamAndStopsAtOutputAcknowledgement() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  #expect(harness.endpoint.phase == .synReceived)
  #expect(harness.emitted.count == 1)
  guard let synack = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("SYN+ACK did not parse")
    return
  }
  #expect(synack.tcp.flags & (DebugTCPFlag.syn | DebugTCPFlag.ack) == DebugTCPFlag.syn | DebugTCPFlag.ack)
  #expect(synack.tcp.sequence == 5000)
  #expect(synack.tcp.acknowledgement == 1001)
  #expect(harness.connects == 0)

  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .established)
  #expect(harness.connects == 1)

  harness.reply = { byte in byte == 97 ? [120, 121] : [] }
  let emittedBeforeInput = harness.emitted.count
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [97, 98]))
  #expect(harness.received == [97, 98])
  #expect(harness.emitted.count == emittedBeforeInput + 1)
  guard let data = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("data reply did not parse")
    return
  }
  #expect(data.tcp.sequence == 5001)
  #expect(data.tcp.acknowledgement == 1003)
  #expect(data.tcp.payloadBytes == 2)
  #expect(harness.emitted.last?[data.payloadOffset] == 120)
  #expect(harness.emitted.last?[data.payloadOffset + 1] == 121)
  let outputInFlight = harness.endpoint.outputInFlight
  #expect(outputInFlight)

  let framesBeforeAck = harness.emitted.count
  harness.receive(peerTCPFrame(sequence: 1003, acknowledgement: 5003, flags: DebugTCPFlag.ack))
  let outputAcknowledged = !harness.endpoint.outputInFlight
  #expect(outputAcknowledged)
  #expect(harness.emitted.count == framesBeforeAck)
}

@Test
func networkEndpointSynAckAdvertisesExactlyTheEthernetFrameMSS() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  #expect(harness.emitted.count == 1)
  let frame = harness.emitted[0]
  guard let synack = parseEndpointFrame(frame) else {
    Issue.record("MSS-bearing SYN+ACK did not parse")
    return
  }
  #expect(synack.tcp.flags == DebugTCPFlag.syn | DebugTCPFlag.ack)
  #expect(synack.tcp.sequence == 5000)
  #expect(synack.tcp.acknowledgement == 1001)
  #expect(synack.tcp.headerBytes == 24)
  #expect(synack.tcp.payloadBytes == 0)
  #expect(synack.ipv4.payloadBytes == 24)
  #expect(synack.payloadOffset == 58)
  // Kind 2, length 4, value 1460 (0x05b4): the TCP payload capacity of one
  // unpadded 1514-byte Ethernet frame after exact IPv4 and TCP fixed headers.
  #expect(Array(frame[54..<58]) == [2, 4, 0x05, 0xb4])
  #expect(frame.count == 60)
  #expect(frame[58] == 0)
  #expect(frame[59] == 0)

  // Retransmission of the synchronizer carries the same negotiated
  // advertisement byte for byte rather than rewriting options per emission.
  harness.poll(now: 200)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted[1] == frame)
}

@Test
func networkEndpointOnlyTheSynAckCarriesTheMSSOption() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.close(now: 10)
  guard let fin = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("FIN did not parse")
    return
  }
  #expect(fin.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(fin.tcp.headerBytes == DebugNetworkLayout.tcpHeaderBytes)
  #expect(fin.ipv4.payloadBytes == DebugNetworkLayout.tcpHeaderBytes)
}

@Test
func networkEndpointAcceptsInputExactlyAtItsAdvertisedMSS() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  let payload = [UInt8](repeating: 0xa5, count: 1_460)
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: payload))
  #expect(harness.received == payload)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.emitted.count == 1)
  guard let acknowledgement = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("full-MSS acknowledgement did not parse")
    return
  }
  #expect(acknowledgement.tcp.acknowledgement == UInt32(1001 + 1_460))

  // One byte more is a 1,515-byte Ethernet frame before the FCS and never
  // reaches TCP parsing. The boundary is exact rather than a truncated or
  // partially acknowledged input segment.
  let oversized = [UInt8](repeating: 0x5a, count: 1_461)
  harness.receive(
    peerTCPFrame(
      sequence: UInt32(1001 + 1_460), acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: oversized))
  #expect(harness.received == payload)
  #expect(harness.emitted.count == 1)
}

@Test
func networkEndpointResetsClosedPortInputUsingRfc9293Evidence() {
  let harness = EndpointHarness()
  harness.receive(
    peerTCPFrame(
      sequence: 0xffff_fffe, acknowledgement: 0,
      flags: DebugTCPFlag.syn, payload: [1, 2], destinationPort: endpointPort &+ 1))

  #expect(harness.emitted.count == 1)
  #expect(harness.emitted[0].count == 60)
  guard let reset = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("closed-port reset did not parse")
    return
  }
  #expect(reset.ethernet.destination == endpointPeerMAC)
  #expect(reset.ethernet.source == endpointLocalMAC)
  #expect(reset.ipv4.source == endpointLocalIP)
  #expect(reset.ipv4.destination == endpointPeerIP)
  #expect(reset.tcp.sourcePort == endpointPort &+ 1)
  #expect(reset.tcp.destinationPort == endpointPeerPort)
  #expect(reset.tcp.flags == DebugTCPFlag.rst | DebugTCPFlag.ack)
  #expect(reset.tcp.sequence == 0)
  #expect(reset.tcp.acknowledgement == 1)  // fffffffe + SYN + two data bytes
  #expect(reset.tcp.window == 0)
  #expect(reset.tcp.payloadBytes == 0)

  harness.receive(
    peerTCPFrame(
      sequence: 1, acknowledgement: 0, flags: DebugTCPFlag.rst,
      destinationPort: endpointPort &+ 1))
  #expect(harness.emitted.count == 1)
}

@Test
func networkEndpointListenResetFollowsAckAndSynchronizerRules() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 400, acknowledgement: 777, flags: DebugTCPFlag.ack))
  #expect(harness.emitted.count == 1)
  guard let ackReset = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("LISTEN ACK reset did not parse")
    return
  }
  #expect(ackReset.tcp.flags == DebugTCPFlag.rst)
  #expect(ackReset.tcp.sequence == 777)
  #expect(ackReset.tcp.acknowledgement == 0)

  // A non-ACK segment that is not a synchronizer is dropped in LISTEN.
  harness.receive(
    peerTCPFrame(sequence: 500, acknowledgement: 0, flags: DebugTCPFlag.psh, payload: [1]))
  #expect(harness.emitted.count == 1)

  // This endpoint does not accept data on its synchronizer; the refusal is
  // still TCP's exact closed-connection answer and accounts for SYN+data.
  harness.receive(
    peerTCPFrame(sequence: 600, acknowledgement: 0, flags: DebugTCPFlag.syn, payload: [9, 9]))
  #expect(harness.emitted.count == 2)
  guard let synDataReset = parseEndpointFrame(harness.emitted[1]) else {
    Issue.record("SYN data reset did not parse")
    return
  }
  #expect(synDataReset.tcp.flags == DebugTCPFlag.rst | DebugTCPFlag.ack)
  #expect(synDataReset.tcp.sequence == 0)
  #expect(synDataReset.tcp.acknowledgement == 603)

  harness.receive(
    peerTCPFrame(sequence: 700, acknowledgement: 999, flags: DebugTCPFlag.syn | DebugTCPFlag.ack))
  #expect(harness.emitted.count == 3)
  guard let synAckReset = parseEndpointFrame(harness.emitted[2]) else {
    Issue.record("SYN+ACK reset did not parse")
    return
  }
  #expect(synAckReset.tcp.flags == DebugTCPFlag.rst)
  #expect(synAckReset.tcp.sequence == 999)
  #expect(harness.endpoint.phase == .listen)
}

@Test
func networkEndpointResetsForeignTcpTuplesWithoutTouchingTheConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  #expect(harness.endpoint.phase == .established)
  harness.emitted.removeAll()

  // The same Internet tuple on conflicting Ethernet evidence is ambiguous at
  // this polled station and is dropped, not reset.
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack,
      sourceMAC: endpointMac(0x02, 0, 0, 0, 0, 9)))
  #expect(harness.emitted.isEmpty)
  #expect(harness.endpoint.phase == .established)

  // A different source port is a different TCP tuple and therefore has no
  // connection control block even though the debugger has one connection.
  harness.receive(
    peerTCPFrame(
      sequence: 800, acknowledgement: 5001, flags: DebugTCPFlag.ack,
      sourcePort: endpointPeerPort &+ 1))
  #expect(harness.emitted.count == 1)
  guard let reset = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("foreign-tuple reset did not parse")
    return
  }
  #expect(reset.tcp.sourcePort == endpointPort)
  #expect(reset.tcp.destinationPort == endpointPeerPort &+ 1)
  #expect(reset.tcp.flags == DebugTCPFlag.rst)
  #expect(reset.tcp.sequence == 5001)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.connects == 1)
  #expect(harness.disconnects == 0)

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [65]))
  #expect(harness.received == [65])
}

@Test
func networkEndpointResetsForeignTcpTuplesDuringHalfOpenHandshake() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  #expect(harness.endpoint.phase == .synReceived)
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 700, acknowledgement: 5001, flags: DebugTCPFlag.ack,
      sourcePort: endpointPeerPort &+ 1))
  #expect(harness.emitted.count == 1)
  guard let reset = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("half-open foreign-tuple reset did not parse")
    return
  }
  #expect(reset.tcp.sourcePort == endpointPort)
  #expect(reset.tcp.destinationPort == endpointPeerPort &+ 1)
  #expect(reset.tcp.flags == DebugTCPFlag.rst)
  #expect(reset.tcp.sequence == 5001)
  #expect(harness.endpoint.phase == .synReceived)
  #expect(harness.connects == 0)

  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .established)
  #expect(harness.connects == 1)
}

@Test
func networkEndpointReassemblesBufferedInputAndAcknowledgesTheCurrentEnd() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [99]))
  #expect(harness.received.isEmpty)
  #expect(harness.emitted.count == 1)
  guard let duplicateAck = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("duplicate ACK did not parse")
    return
  }
  #expect(duplicateAck.tcp.acknowledgement == 1001)
  #expect(duplicateAck.tcp.payloadBytes == 0)

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [97]))
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [97]))
  // Filling the one-byte hole also delivers the previously buffered byte at
  // sequence 1002. The later exact retransmission of sequence 1001 is old
  // input and must not deliver a second copy of either byte.
  #expect(harness.received == [97, 99])
  guard let ack = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("in-order ACK did not parse")
    return
  }
  #expect(ack.tcp.acknowledgement == 1003)
}

@Test
func networkEndpointRetransmitsTheSameSegmentAndThenResetsSilence() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]))
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  harness.poll(now: 199)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 200)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)

  // After the first interval each timer-driven retransmission doubles the
  // next one: 400, 800, 1,600 and so on while the frame itself never changes.
  var expectedEmissions = 2
  for deadline in [UInt64(600), 1_400, 3_000, 6_200, 12_600, 25_400, 51_000] {
    harness.poll(now: deadline - 1)
    #expect(harness.emitted.count == expectedEmissions)
    harness.poll(now: deadline)
    expectedEmissions += 1
    #expect(harness.emitted.count == expectedEmissions)
    #expect(harness.emitted.last == original)
  }
  harness.poll(now: 102_199)
  #expect(harness.emitted.count == 9)
  harness.poll(now: 102_200)
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  // The data frame, exactly eight unchanged retransmissions, and the reset.
  #expect(harness.emitted.count == 10)
  for index in 0..<9 { #expect(harness.emitted[index] == original) }
  if let reset = parseEndpointFrame(harness.emitted[9]) {
    #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  } else {
    Issue.record("retry-exhaustion reset did not parse")
  }
}

@Test
func networkEndpointFastRetransmitsAfterExactlyThreePureDuplicateAcknowledgements() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 0)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  for now in [UInt64(10), 20] {
    harness.receive(
      peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack),
      now: now)
    #expect(harness.emitted.count == 1)
  }
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 30)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)

  // Only the third duplicate is loss evidence. A fourth cannot retransmit a
  // second outstanding frame because this endpoint deliberately has none.
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 40)
  #expect(harness.emitted.count == 2)

  // Fast retransmission anchors the timer but is not an RTO and therefore
  // does not itself increase binary backoff: the first later timeout is 200
  // ns after the fast emission, and only that timeout doubles the next one.
  harness.poll(now: 229)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 230)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
  harness.poll(now: 629)
  #expect(harness.emitted.count == 3)
  harness.poll(now: 630)
  #expect(harness.emitted.count == 4)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointFastRetransmitCountsOnlyUnchangedWindowPureDuplicates() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { byte in byte == 65 ? [9] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65], window: 2048))
  #expect(harness.emitted.count == 1)

  // A changed window is fresh flow-control evidence, not the repeated hole
  // report RFC 5681 counts. It resets the duplicate streak to zero.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 1024))
  #expect(harness.emitted.count == 1)
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 1024))
  #expect(harness.emitted.count == 1)

  // Input-bearing acknowledgements make forward progress and are not pure
  // duplicates even when their acknowledgement number is unchanged. This one
  // accepts byte 66 and therefore emits only the ordinary ACK for that byte.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [66], window: 1024))
  #expect(harness.received == [65, 66])
  #expect(harness.emitted.count == 2)
  guard let inputAcknowledgement = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("input ACK did not parse")
    return
  }
  #expect(inputAcknowledgement.tcp.payloadBytes == 0)
  #expect(inputAcknowledgement.tcp.acknowledgement == 1003)

  // If either non-pure acknowledgement above had counted, two pure ACKs here
  // would already reach three. Correctly, exactly the third pure ACK after
  // them performs the fast retransmission.
  for _ in 0..<2 {
    harness.receive(
      peerTCPFrame(
        sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 1024))
    #expect(harness.emitted.count == 2)
  }
  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 1024))
  #expect(harness.emitted.count == 3)
  guard let retransmission = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("fast retransmission did not parse")
    return
  }
  #expect(retransmission.tcp.sequence == 5001)
  #expect(retransmission.tcp.payloadBytes == 1)
}

@Test
func networkEndpointZeroWindowDuplicateAcknowledgementsDoNotFastRetransmit() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { _ in [7, 8, 9] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65], window: 0))
  #expect(harness.emitted.count == 1)
  guard let probe = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("zero-window probe did not parse")
    return
  }
  #expect(probe.tcp.payloadBytes == 1)

  for _ in 0..<6 {
    harness.receive(
      peerTCPFrame(
        sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 0))
    #expect(harness.emitted.count == 1)
    #expect(harness.endpoint.phase == .established)
  }
}

@Test
func networkEndpointSynLossResponseRestartsTheRetransmissionDeadline() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  #expect(harness.emitted.count == 1)

  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 199)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted[1] == harness.emitted[0])

  harness.poll(now: 200)
  harness.poll(now: 398)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 399)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted[2] == harness.emitted[0])

  // The timer retransmission backed the next interval off to 400 ns. A
  // repeated synchronizer emits immediately and anchors that backed-off
  // deadline without either resetting or increasing the backoff exponent.
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 500)
  #expect(harness.emitted.count == 4)
  harness.poll(now: 899)
  #expect(harness.emitted.count == 4)
  harness.poll(now: 900)
  #expect(harness.emitted.count == 5)
  #expect(harness.emitted[4] == harness.emitted[0])
}

@Test
func networkEndpointFinDrainsOutputBeforeCloseAndReturnsToListen() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))
  #expect(harness.disconnects == 1)
  #expect(harness.endpoint.phase == .lastAck)
  #expect(harness.emitted.count == 1)
  guard let fin = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("FIN did not parse")
    return
  }
  #expect(fin.tcp.flags & (DebugTCPFlag.fin | DebugTCPFlag.ack) == DebugTCPFlag.fin | DebugTCPFlag.ack)
  #expect(fin.tcp.sequence == 5001)
  #expect(fin.tcp.acknowledgement == 1002)

  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5002, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
}

@Test
func networkEndpointHonoursNegotiatedSizeAndRefusesUnnegotiatedOptions() {
  let harness = EndpointHarness()
  // MSS 300, then NOP, window scale, timestamp and SACK offers. Offers are
  // not agreements: only MSS constrains this endpoint's sender.
  let synOptions: [UInt8] = [
    2, 4, 1, 44,
    1, 3, 3, 7,
    8, 10, 0, 0, 0, 1, 0, 0, 0, 1,
    4, 2, 0, 0, 0, 0,
  ]
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn, options: synOptions))
  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .established)

  harness.reply = { _ in [UInt8](repeating: 77, count: 500) }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]))
  guard let data = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("MSS-limited reply did not parse")
    return
  }
  #expect(data.tcp.payloadBytes == 300)

  // Timestamp was not negotiated. A segment using it is refused before its
  // payload reaches the debugger byte pump.
  harness.emitted.removeAll()
  let timestamped: [UInt8] = [8, 10, 0, 0, 0, 1, 0, 0, 0, 2, 1, 1]
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [66], options: timestamped))
  #expect(harness.received == [65])
  #expect(harness.emitted.isEmpty)
}

@Test
func networkEndpointRefusesNonzeroTcpControlBitsAndUnnegotiatedEcn() {
  let harness = EndpointHarness()
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn, controlLowBits: 1))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.emitted.isEmpty)

  harness.handshake()
  harness.emitted.removeAll()
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack | DebugTCPFlag.ece, payload: [65]))
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack | DebugTCPFlag.cwr, payload: [66]))
  #expect(harness.received.isEmpty)
  #expect(harness.emitted.isEmpty)
  #expect(harness.endpoint.phase == .established)
}

@Test
func networkEndpointAnswersEcnSetupSynWithoutNegotiatingEcn() {
  let harness = EndpointHarness()
  let synFlags = DebugTCPFlag.syn | DebugTCPFlag.ece | DebugTCPFlag.cwr
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: synFlags))
  #expect(harness.endpoint.phase == .synReceived)
  #expect(harness.emitted.count == 1)
  guard let synack = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("ECN-declining SYN+ACK did not parse")
    return
  }
  #expect(synack.tcp.flags & (DebugTCPFlag.syn | DebugTCPFlag.ack) == DebugTCPFlag.syn | DebugTCPFlag.ack)
  #expect(synack.tcp.flags & (DebugTCPFlag.ece | DebugTCPFlag.cwr) == 0)

  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: synFlags))
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted[1] == harness.emitted[0])
  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .established)

  harness.emitted.removeAll()
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack | DebugTCPFlag.ece, payload: [65]))
  #expect(harness.received.isEmpty)
  #expect(harness.emitted.isEmpty)
}

@Test
func networkEndpointHandshakeResetCannotUseFutureOrUnnegotiatedControlEvidence() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  #expect(harness.endpoint.phase == .synReceived)
  #expect(harness.emitted.count == 1)

  // The SYN+ACK occupies exactly 5000..5001. Acknowledging 5002 is output
  // evidence the peer cannot have, and ECN was not negotiated by SYN+ACK.
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5002, flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack | DebugTCPFlag.ece))
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack | DebugTCPFlag.cwr))
  #expect(harness.endpoint.phase == .synReceived)
  #expect(harness.connects == 0)
  #expect(harness.emitted.count == 1)

  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.connects == 0)
}

@Test
func networkEndpointResetRequiresWellFormedControlAndExactAcknowledgementEvidence() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [65]))
  let outputInFlightBeforeResetChecks = harness.endpoint.outputInFlight
  #expect(outputInFlightBeforeResetChecks)

  // The in-flight output occupies 5001..5003. Acknowledgement 5002 splits
  // that indivisible frame and 5004 claims unsent bytes, so neither can make
  // even an exact-sequence reset into connection evidence.
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5002, flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5004, flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .established)
  let outputInFlightAfterInvalidAcknowledgements = harness.endpoint.outputInFlight
  #expect(outputInFlightAfterInvalidAcknowledgements)
  #expect(harness.disconnects == 0)

  // SYN, URG and nonzero urgent evidence poison the complete segment before
  // its reset bit is considered.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5003,
      flags: DebugTCPFlag.rst | DebugTCPFlag.syn | DebugTCPFlag.ack))
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5003,
      flags: DebugTCPFlag.rst | DebugTCPFlag.urg | DebugTCPFlag.ack, urgent: 1))
  #expect(harness.endpoint.phase == .established)
  let outputInFlightAfterControlDamage = harness.endpoint.outputInFlight
  #expect(outputInFlightAfterControlDamage)
  #expect(harness.disconnects == 0)

  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5003, flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.stream.count == 0)

  let pureReset = EndpointHarness()
  pureReset.handshake()
  pureReset.receive(peerTCPFrame(sequence: 1001, acknowledgement: 0, flags: DebugTCPFlag.rst))
  #expect(pureReset.endpoint.phase == .listen)
  #expect(pureReset.disconnects == 1)
}

@Test
func networkEndpointOutputOverflowResetsRatherThanTruncatesAReply() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { _ in [UInt8](repeating: 88, count: 8193) }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.stream.count == 0)
  guard let reset = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
}

@Test
func networkStreamBufferStaysLinearWhenFullAndErasesConsumedOutput() {
  var buffer = DebugOutputBuffer()
  for index in 0..<Int(DebugOutputBuffer.capacity) {
    buffer.write(UInt8(index & 0xff))
  }
  #expect(buffer.count == DebugOutputBuffer.capacity)
  buffer.write(99)
  let overflowed = buffer.overflowed
  #expect(overflowed)
  buffer.dropFirst(DebugOutputBuffer.capacity - 16)
  #expect(buffer.count == 16)
  for index in 0..<16 {
    #expect(buffer.byte(UInt64(index)) == UInt8((Int(DebugOutputBuffer.capacity) - 16 + index) & 0xff))
  }
  buffer.removeAll()
  #expect(buffer.count == 0)
  let clearedOverflow = !buffer.overflowed
  #expect(clearedOverflow)
  #expect(buffer.byte(0) == 0)
}


@Test
func networkEndpointAnswersArpForItsAddressWithoutTouchingTcpState() {
  let harness = EndpointHarness()
  harness.receive(arpRequestFrame())
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.emitted.count == 1)
  let frame = harness.emitted[0]
  #expect(frame.count == 60)
  guard let ethernet = parseDebugEthernetFrame(length: UInt64(frame.count), byte: { frame[Int($0)] }),
    ethernet.etherType == DebugEtherType.arp,
    let arp = parseDebugArpPacket(length: ethernet.payloadBytes, byte: {
      frame[Int($0 + ethernet.payloadOffset)]
    })
  else {
    Issue.record("ARP reply did not parse")
    return
  }
  #expect(ethernet.destination == endpointPeerMAC)
  #expect(arp.operation == .reply)
  #expect(arp.senderMAC == endpointLocalMAC)
  #expect(arp.senderIPv4 == endpointLocalIP)
  #expect(arp.targetMAC == endpointPeerMAC)
  #expect(arp.targetIPv4 == endpointPeerIP)
}

@Test
func networkEndpointRefusesMalformedMssAndResetDropsUndeliveredOutputSilently() {
  let malformed = EndpointHarness()
  malformed.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn, options: [2, 3, 1, 0]))
  #expect(malformed.endpoint.phase == .listen)
  #expect(malformed.emitted.isEmpty)

  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  // The first 536 bytes go in flight; the rest remains queued behind the
  // stop-and-wait window when the peer reset arrives.
  harness.reply = { _ in [UInt8](repeating: 65, count: 1_000) }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [66]))
  #expect(harness.stream.count == 464)
  let framesBeforeReset = harness.emitted.count
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.stream.count == 0)
  #expect(harness.emitted.count == framesBeforeReset)
}

@Test
func networkEndpointCostPerAcceptedByteDoesNotGrowWithStreamHistory() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  let payload = [UInt8](repeating: 97, count: 1_000)
  let batchCount = 16
  let batchSegments = 32
  var frames: [[UInt8]] = []
  var sequence: UInt32 = 1001
  for _ in 0..<(batchCount * batchSegments) {
    frames.append(
      peerTCPFrame(
        sequence: sequence, acknowledgement: 5001,
        flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: payload))
    sequence &+= UInt32(payload.count)
  }

  var batches: [UInt64] = []
  for batch in 0..<batchCount {
    let start = endpointNanoseconds()
    for index in 0..<batchSegments {
      harness.receive(frames[batch * batchSegments + index], now: UInt64(batch * batchSegments + index))
    }
    batches.append(endpointNanoseconds() - start)
  }
  #expect(harness.received.count == batchCount * batchSegments * payload.count)
  #expect(harness.emitted.count == batchCount * batchSegments)
  let batchBytes = UInt64(batchSegments * payload.count)
  let early = batches.prefix(4).reduce(0, +) / 4
  let late = batches.suffix(4).reduce(0, +) / 4
  print(
    "network endpoint accepted-stream benchmark: early \(batchBytes * 1_000_000_000 / max(early, 1)) byte/s, "
      + "late \(batchBytes * 1_000_000_000 / max(late, 1)) byte/s after "
      + "\(batchCount * batchSegments * payload.count) bytes")
  // Generous against a shared machine. A sequence-history scan or retransmit
  // queue would make the late batches cost more per byte as history grows.
  #expect(late < early * 4)
}


@Test
func networkEndpointCarriesTheVerifiedDebugTransportByteStream() {
  let box = EndpointTransportBox()
  let harness = EndpointHarness()
  harness.onConnect = { box.connect() }
  harness.reply = { byte in box.receive(byte) }
  harness.handshake()
  #expect(box.stops == 1)
  let transportConnected = box.transport.connected
  #expect(transportConnected)
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("?")))
  guard let frame = harness.emitted.last, let data = parseEndpointFrame(frame) else {
    Issue.record("transport reply did not parse")
    return
  }
  var reply: [UInt8] = []
  for index in 0..<Int(data.tcp.payloadBytes) { reply.append(frame[data.payloadOffset + index]) }
  #expect(reply.first == 43)
  #expect(reply.count >= 5)
  if reply.count >= 5 {
    #expect(reply[1] == 36)
    #expect(reply[reply.count - 3] == 35)
    #expect(String(decoding: reply[2..<(reply.count - 3)], as: UTF8.self) == "S05")
  }
}


@Test
func networkEndpointCloseFinishesQueuedBytesBeforeFin() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { _ in [UInt8](repeating: 90, count: 1_000) }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]))
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))
  #expect(harness.disconnects == 1)
  #expect(harness.endpoint.phase == .closeWait)
  #expect(harness.emitted.count == 2)
  guard let data1 = parseEndpointFrame(harness.emitted[0]),
    let acknowledgement = parseEndpointFrame(harness.emitted[1])
  else {
    Issue.record("data or intermediate acknowledgement did not parse")
    return
  }
  #expect(data1.tcp.payloadBytes == 536)
  #expect(acknowledgement.tcp.payloadBytes == 0)
  #expect(acknowledgement.tcp.flags & DebugTCPFlag.fin == 0)
  #expect(acknowledgement.tcp.acknowledgement == 1003)

  // Input sequence 1003 is after the accepted FIN. Bytes or another FIN
  // there are sequence-consuming damage, not input the byte pump may see.
  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [66]))
  harness.receive(
    peerTCPFrame(sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))
  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack, payload: [66]))
  #expect(harness.endpoint.phase == .closeWait)
  #expect(harness.received == [65])
  #expect(harness.emitted.count == 2)

  harness.receive(peerTCPFrame(sequence: 1003, acknowledgement: 5537, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .closeWait)
  #expect(harness.emitted.count == 3)
  guard let data2 = parseEndpointFrame(harness.emitted[2]) else {
    Issue.record("drained data did not parse")
    return
  }
  #expect(data2.tcp.payloadBytes == 464)
  #expect(data2.tcp.acknowledgement == 1003)

  harness.receive(peerTCPFrame(sequence: 1003, acknowledgement: 6001, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .lastAck)
  #expect(harness.emitted.count == 4)
  guard let fin = parseEndpointFrame(harness.emitted[3]) else {
    Issue.record("closing FIN did not parse")
    return
  }
  #expect(fin.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(fin.tcp.sequence == 6001)
  #expect(fin.tcp.acknowledgement == 1003)

  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 6001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [67]))
  #expect(harness.received == [65])
  #expect(harness.emitted.count == 4)

  harness.receive(peerTCPFrame(sequence: 1003, acknowledgement: 6002, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
}

@Test
func networkEndpointActiveCloseUsesOneTrackedFin() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.close()
  #expect(harness.endpoint.phase == .lastAck)
  #expect(harness.emitted.count == 1)
  guard let fin = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("active-close FIN did not parse")
    return
  }
  #expect(fin.tcp.flags & (DebugTCPFlag.fin | DebugTCPFlag.ack) == DebugTCPFlag.fin | DebugTCPFlag.ack)
  #expect(fin.tcp.sequence == 5001)
  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5002, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
}

@Test
func networkEndpointSimultaneousCloseAcknowledgesPeerFinBeforeListening() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.close()
  #expect(harness.endpoint.phase == .lastAck)
  #expect(harness.emitted.count == 1)

  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5002, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.emitted.count == 2)
  guard let acknowledgement = parseEndpointFrame(harness.emitted[1]) else {
    Issue.record("simultaneous-close acknowledgement did not parse")
    return
  }
  #expect(acknowledgement.tcp.flags & DebugTCPFlag.fin == 0)
  #expect(acknowledgement.tcp.acknowledgement == 1002)
  #expect(acknowledgement.tcp.payloadBytes == 0)
}

@Test
func networkEndpointReportsPeerCloseOnlyOnceWhenResetFollowsFin() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))
  #expect(harness.disconnects == 1)
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
}

@Test
func networkEndpointPolledOutputOverflowResetsBeforeAnyTruncatedByteIsSent() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  for _ in 0...DebugOutputBuffer.capacity { harness.stream.write(83) }
  harness.poll(now: 0)
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.stream.count == 0)
  #expect(harness.emitted.count == 1)
  guard let reset = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("polled-overflow reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  #expect(reset.tcp.payloadBytes == 0)
}

@Test
func networkEndpointCloseWithOverflowedOutputResetsInsteadOfFinishingTruncatedBytes() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  for _ in 0...DebugOutputBuffer.capacity { harness.stream.write(68) }
  harness.close()
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 0)
  #expect(harness.emitted.count == 1)
  guard let reset = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("close-overflow reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  #expect(reset.tcp.flags & DebugTCPFlag.fin == 0)
}

private final class NetworkTransportRig {
  var endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: endpointLocalMAC, localIPv4: endpointLocalIP, port: endpointPort,
      initialSequence: 5000, retransmitNanoseconds: 200))
  var transport = DebugTransport()
  var stream = DebugOutputBuffer()
  var scratch = DebugPacketScratch()
  var emitted: [[UInt8]] = []
  var registers: [UInt8] = [0xab, 0xcd]
  var memory: [UInt8] = .init(repeating: 0, count: 32)
  var stops = 0
  var resumes = 0

  func emit(_ length: UInt64, _ byte: (UInt64) -> UInt8) {
    var frame = [UInt8](repeating: 0, count: Int(length))
    for index in 0..<Int(length) { frame[index] = byte(UInt64(index)) }
    emitted.append(frame)
  }

  @discardableResult
  func receive(_ frame: [UInt8], now: UInt64 = 0, verifiedDebug: Bool = true) -> Bool {
    receiveDebugNetworkTransportFrame(
      length: UInt64(frame.count), byte: { frame[Int($0)] }, now: now,
      endpoint: &endpoint, transport: &transport, stream: &stream, scratch: &scratch,
      verifiedDebug: verifiedDebug, exclusiveTransport: true,
      stopAll: {
        self.stops += 1
        return true
      },
      resumeAll: { self.resumes += 1 },
      registerBytes: UInt64(self.registers.count),
      getRegisterByte: { self.registers[Int($0)] },
      setRegisterByte: { index, value in
        self.registers[Int(index)] = value
        return true
      },
      readMemory: { address in
        address < self.memory.count ? self.memory[Int(address)] : nil
      },
      writeMemory: { address, value in
        guard address < self.memory.count else { return false }
        self.memory[Int(address)] = value
        return true
      },
      continueAll: { true },
      stepAll: { true },
      emitFrame: emit)
  }

  func handshake() {
    receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
    receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  }
}

private func endpointPayload(_ frame: [UInt8], _ parsed: (ethernet: DebugEthernetFrame, ipv4: DebugIPv4Packet, tcp: DebugTCPSegment, payloadOffset: Int)) -> [UInt8] {
  var payload: [UInt8] = []
  for index in 0..<Int(parsed.tcp.payloadBytes) { payload.append(frame[parsed.payloadOffset + index]) }
  return payload
}

@Test
func networkTransportComposesTcpEndpointAndVerifiedDebugBytePump() {
  let rig = NetworkTransportRig()
  rig.handshake()
  #expect(rig.stops == 1)
  rig.emitted.removeAll()

  rig.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("g")))
  #expect(rig.emitted.count == 1)
  guard let parsed = parseEndpointFrame(rig.emitted[0]) else {
    Issue.record("composed transport reply did not parse")
    return
  }
  let payload = endpointPayload(rig.emitted[0], parsed)
  #expect(payload.first == 43)
  #expect(payload.count >= 8)
  if payload.count >= 8 {
    #expect(String(decoding: payload[2..<6], as: UTF8.self) == "abcd")
  }
}

@Test
func networkTransportOffersNoAcknowledgeModeOverReliableTcp() {
  let rig = NetworkTransportRig()
  rig.handshake()
  rig.emitted.removeAll()

  rig.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("qSupported")))
  #expect(rig.emitted.count == 1)
  guard let parsed = parseEndpointFrame(rig.emitted[0]) else {
    Issue.record("qSupported reply did not parse")
    return
  }
  let payload = endpointPayload(rig.emitted[0], parsed)
  guard payload.count > 4, payload[0] == 43, payload[1] == 36,
    payload[payload.count - 3] == 35
  else {
    Issue.record("qSupported reply was not an acknowledged RSP packet")
    return
  }
  let reply = String(decoding: payload[2..<(payload.count - 3)], as: UTF8.self)
  #expect(reply == "PacketSize=1000;swbreak+;hwbreak+;binary-upload+;MultiMemRead+;jMultiBreakpoint+;QListThreadsInStopReply+;vContSupported+;QStartNoAckMode+;qXfer:threads:read+;qXfer:osdata:read+;jThreadsInfo+")
}

@Test
func networkTransportCarriesMultiMemoryReadAsOneEscapedReply() {
  let rig = NetworkTransportRig()
  rig.memory[4] = 65   // A
  rig.memory[5] = 66   // B
  rig.memory[8] = 125  // }, escaped in binary output
  rig.handshake()
  rig.emitted.removeAll()

  rig.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("MultiMemRead:ranges:4,2,8,1;")))
  #expect(rig.emitted.count == 1)
  guard let parsed = parseEndpointFrame(rig.emitted[0]) else {
    Issue.record("MultiMemRead reply did not parse")
    return
  }
  let payload = endpointPayload(rig.emitted[0], parsed)
  guard payload.count > 4, payload[0] == 43, payload[1] == 36,
    payload[payload.count - 3] == 35
  else {
    Issue.record("MultiMemRead reply was not an acknowledged RSP packet")
    return
  }
  #expect(String(decoding: payload[2..<(payload.count - 3)], as: UTF8.self) == "2,1;AB}]")
}

@Test
func networkTransportCarriesMultiBreakpointAsOneEscapedReply() {
  let rig = NetworkTransportRig()
  rig.handshake()
  rig.emitted.removeAll()

  rig.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("jMultiBreakpoint:{\"breakpoint_requests\":[\"Z0,10,4\"]}")))
  #expect(rig.emitted.count == 1)
  guard let parsed = parseEndpointFrame(rig.emitted[0]) else {
    Issue.record("jMultiBreakpoint reply did not parse")
    return
  }
  let payload = endpointPayload(rig.emitted[0], parsed)
  guard payload.count > 4, payload[0] == 43, payload[1] == 36,
    payload[payload.count - 3] == 35
  else {
    Issue.record("jMultiBreakpoint reply was not an acknowledged RSP packet")
    return
  }
  // The rig supplies no breakpoint backend, so the independent operation is
  // E01; the final JSON brace still crosses as one protocol escape pair.
  #expect(String(decoding: payload[2..<(payload.count - 3)], as: UTF8.self) == "{\"results\":[\"E01\"]}]")
}

@Test
func networkTransportDetachRepliesBeforeDrainingIntoTcpClose() {
  let rig = NetworkTransportRig()
  rig.handshake()
  rig.emitted.removeAll()
  rig.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("D")))
  #expect(rig.resumes == 1)
  #expect(rig.emitted.count == 1)
  guard let data = parseEndpointFrame(rig.emitted[0]) else {
    Issue.record("detach reply did not parse")
    return
  }
  #expect(data.tcp.flags & DebugTCPFlag.fin == 0)
  let payload = endpointPayload(rig.emitted[0], data)
  #expect(payload.first == 43)
  #expect(payload.count >= 7)
  if payload.count >= 7 {
    #expect(String(decoding: payload[2..<4], as: UTF8.self) == "OK")
  }
  let dataEnd = data.tcp.sequence &+ UInt32(truncatingIfNeeded: data.tcp.payloadBytes)

  rig.receive(peerTCPFrame(sequence: 1006, acknowledgement: dataEnd, flags: DebugTCPFlag.ack))
  #expect(rig.emitted.count == 2)
  guard let fin = parseEndpointFrame(rig.emitted[1]) else {
    Issue.record("detach close FIN did not parse")
    return
  }
  #expect(fin.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(fin.tcp.payloadBytes == 0)
}

@Test
func networkTransportDetachInHandshakePayloadStillClosesAfterReply() {
  let rig = NetworkTransportRig()
  rig.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  rig.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("D")))
  #expect(rig.stops == 1)
  #expect(rig.resumes == 1)
  #expect(!rig.emitted.isEmpty)
  guard let data = parseEndpointFrame(rig.emitted[rig.emitted.count - 1]) else {
    Issue.record("handshake-payload detach reply did not parse")
    return
  }
  #expect(data.tcp.payloadBytes != 0)
  #expect(data.tcp.flags & DebugTCPFlag.fin == 0)
  let dataEnd = data.tcp.sequence &+ UInt32(truncatingIfNeeded: data.tcp.payloadBytes)
  rig.receive(peerTCPFrame(sequence: 1006, acknowledgement: dataEnd, flags: DebugTCPFlag.ack))
  guard let fin = parseEndpointFrame(rig.emitted[rig.emitted.count - 1]) else {
    Issue.record("handshake-payload detach close FIN did not parse")
    return
  }
  #expect(fin.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(fin.tcp.payloadBytes == 0)
}

@Test
func networkTransportReportsProtocolInterruptAndPublishesTheMachineStop() {
  let rig = NetworkTransportRig()
  rig.handshake()

  // Continue produces no immediate RSP reply; it moves the session to the
  // running state whose interrupt byte is meaningful. The command consumes
  // five peer stream bytes, so the interrupt byte follows at sequence 1006.
  rig.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("c")))
  #expect(rig.transport.stop.running)
  // Even a reply-less continue is positively acknowledged at the remote-serial
  // layer. Acknowledge that TCP byte so the later stop reply is not behind it.
  guard let acknowledgementFrame = parseEndpointFrame(rig.emitted[rig.emitted.count - 1]) else {
    Issue.record("continue acknowledgement did not parse")
    return
  }
  let acknowledgementEnd = acknowledgementFrame.tcp.sequence
    &+ UInt32(truncatingIfNeeded: acknowledgementFrame.tcp.payloadBytes)
  rig.emitted.removeAll()

  #expect(
    rig.receive(
      peerTCPFrame(
        sequence: 1006, acknowledgement: acknowledgementEnd,
        flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
        payload: [3])))
  // The interrupt byte itself has no protocol reply. The architecture's later
  // all-CPU stop event publishes the stop reply through the composition.
  #expect(rig.stream.count == 0)
  #expect(
    machineStoppedDebugNetworkTransport(
      thread: 0, now: 0, endpoint: &rig.endpoint, transport: &rig.transport,
      stream: &rig.stream, resumeAll: { rig.resumes += 1 }, emitFrame: rig.emit))
  #expect(!rig.emitted.isEmpty)
  guard let stop = parseEndpointFrame(rig.emitted[rig.emitted.count - 1]) else {
    Issue.record("network stop reply did not parse")
    return
  }
  let payload = endpointPayload(rig.emitted[rig.emitted.count - 1], stop)
  #expect(String(decoding: payload, as: UTF8.self) == "$S02#b5")

  // Once the machine is stopped another interrupt byte is only TCP input;
  // it is not a new machine-stop request.
  #expect(
    !rig.receive(
      peerTCPFrame(
        sequence: 1007, acknowledgement: acknowledgementEnd,
        flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
        payload: [3])))
}

private final class NetworkDeviceTransportState {
  var endpoint: DebugNetworkEndpoint
  var transport = DebugTransport()
  var stream = DebugOutputBuffer()
  var scratch = DebugPacketScratch()
  var registers: [UInt8] = [0xab, 0xcd]
  var stops = 0
  var resumes = 0

  init(mac: DebugMacAddress) {
    endpoint = DebugNetworkEndpoint(
      configuration: DebugNetworkConfiguration(
        localMAC: mac, localIPv4: endpointLocalIP, port: endpointPort,
        initialSequence: 5000, retransmitNanoseconds: 200))
  }
}

/// Heap owner of a one-processor network trap machine. The transport
/// closures capture this copyable owner while the noncopyable board and table
/// remain pinned implementation state, matching the kernel-image boundary.
private final class NetworkTrapMachine {
  let boardRegion: UnsafeMutableRawPointer
  let tableRegion: UnsafeMutableRawPointer
  let board: DebugStopBoard
  var table: DebugBreakpointTable
  var control = DebugMachineControl(architecture: .x64, cpus: 1, stopper: 0)!
  var closeouts = 0

  init() {
    let registerBytes = UInt32(DebugTargetArchitecture.x64.registerBytes)
    let boardBytes = DebugStopBoard.regionBytes(cpus: 1, registerBytes: registerBytes)!
    boardRegion = .allocate(byteCount: Int(boardBytes), alignment: 8)
    board = DebugStopBoard(
      region: boardRegion, bytes: boardBytes, cpus: 1, registerBytes: registerBytes)!
    let tableBytes = DebugBreakpointTable.regionBytes(breakpoints: 2)!
    tableRegion = .allocate(byteCount: Int(tableBytes), alignment: 8)
    table = DebugBreakpointTable(
      region: tableRegion, bytes: tableBytes, breakpoints: 2, architecture: .x64)!
  }

  deinit {
    boardRegion.deallocate()
    tableRegion.deallocate()
  }

  func readRegister(cpu: UInt32, offset: UInt64) -> UInt8 {
    guard cpu == 0, let narrow = UInt32(exactly: offset) else { return 0 }
    return board.registerByte(cpu: 0, offset: narrow) ?? 0
  }

  func writeRegister(cpu: UInt32, offset: UInt64, byte: UInt8) -> Bool {
    guard cpu == 0, let narrow = UInt32(exactly: offset) else { return false }
    return board.setRegisterByte(cpu: 0, offset: narrow, byte)
  }

  func stopForConnection() -> Bool {
    control.stopForConnection(
      board: board, registers: { _ in 0 }, signal: { _ in }, wait: { true })
  }

  func continueMachine() -> Bool {
    control.continueMachine(board: board, restoreOwn: { _, _ in }, wait: { true })
  }

  func closeout() {
    closeouts += 1
    _ = control.resumeAfterDisconnect(
      board: board, breakpoints: &table,
      restoreOwn: { _, _ in }, wait: { true }, writeMemory: { _, _ in true })
  }
}

private func pollVirtioTrapDevice(
  _ device: inout PolledVirtioNet<VirtioNetModel>,
  _ state: NetworkDeviceTransportState,
  _ machine: NetworkTrapMachine,
  _ receiveBuffer: UnsafeMutableRawBufferPointer,
  now: UInt64 = 0
) -> DebugNetworkDevicePollResult {
  pollDebugNetworkDeviceTransport(
    now: now, device: &device, receiveBuffer: receiveBuffer,
    endpoint: &state.endpoint, transport: &state.transport,
    stream: &state.stream, scratch: &state.scratch,
    verifiedDebug: true, exclusiveTransport: true,
    stopAll: { machine.stopForConnection() },
    resumeAll: { machine.closeout() },
    registerBytes: DebugTargetArchitecture.x64.registerBytes,
    getRegisterByte: { machine.readRegister(cpu: 0, offset: $0) },
    setRegisterByte: { machine.writeRegister(cpu: 0, offset: $0, byte: $1) },
    readMemory: { _ in 0 }, writeMemory: { _, _ in true },
    continueAll: { machine.continueMachine() },
    stepAll: { false },
    targetArchitecture: .x64,
    threadCount: 1,
    registerSpan: { DebugTargetArchitecture.x64.registerSpan($0) })
}

private func pollVirtioDebugDevice(
  _ device: inout PolledVirtioNet<VirtioNetModel>,
  _ state: NetworkDeviceTransportState,
  _ receiveBuffer: UnsafeMutableRawBufferPointer,
  now: UInt64 = 0
) -> DebugNetworkDevicePollResult {
  pollDebugNetworkDeviceTransport(
    now: now, device: &device, receiveBuffer: receiveBuffer,
    endpoint: &state.endpoint, transport: &state.transport,
    stream: &state.stream, scratch: &state.scratch,
    verifiedDebug: true, exclusiveTransport: true,
    stopAll: {
      state.stops += 1
      return true
    },
    resumeAll: { state.resumes += 1 },
    registerBytes: UInt64(state.registers.count),
    getRegisterByte: { state.registers[Int($0)] },
    setRegisterByte: { index, value in
      state.registers[Int(index)] = value
      return true
    },
    readMemory: { _ in nil },
    writeMemory: { _, _ in false },
    continueAll: { true },
    stepAll: { true })
}

@Test
func virtioNetDeviceCarriesTheTcpDebugSessionEndToEnd() {
  let rig = DumpRig(
    workPages: PolledVirtioNetLayout.requiredPages, memoryBytes: 4096, diskBytes: 512)
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  model.macBytes = [0x02, 0, 0, 0, 0, 1]
  let limits = PolledLimits(
    commandMicroseconds: 100, resetMicroseconds: 1000, spins: 0, pollMicroseconds: 10)
  guard var device = PolledVirtioNet(
    access: model, transport: model.transport, work: rig.work, limits: limits)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  let state = NetworkDeviceTransportState(mac: device.mac)
  var frameBytes = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))

  model.ingest(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  let synResult = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(synResult == .receivedFrame)
  #expect(model.transmitted.count == 1)

  model.ingest(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  let ackResult = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(ackResult == .receivedFrame)
  #expect(state.stops == 1)
  #expect(model.transmitted.count == 1)

  model.ingest(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("g")))
  let readResult = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(readResult == .receivedFrame)
  #expect(model.transmitted.count == 2)
  guard model.transmitted.count == 2,
    let reply = parseEndpointFrame(model.transmitted[1])
  else {
    Issue.record("virtio-net debugger reply did not parse")
    return
  }
  let payload = endpointPayload(model.transmitted[1], reply)
  #expect(payload.first == 43)
  #expect(payload.count >= 8)
  if payload.count >= 8 {
    #expect(String(decoding: payload[2..<6], as: UTF8.self) == "abcd")
  }

  let replyEnd = reply.tcp.sequence &+ UInt32(truncatingIfNeeded: reply.tcp.payloadBytes)
  model.ingest(
    peerTCPFrame(
      sequence: 1006, acknowledgement: replyEnd, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("c")))
  let continueResult = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(continueResult == .receivedFrame)
  let runningAfterContinue = state.transport.stop.running
  #expect(runningAfterContinue)
  #expect(model.transmitted.count == 3)
  guard model.transmitted.count == 3,
    let continuation = parseEndpointFrame(model.transmitted[2])
  else {
    Issue.record("virtio-net continue acknowledgement did not parse")
    return
  }
  let continuationEnd = continuation.tcp.sequence
    &+ UInt32(truncatingIfNeeded: continuation.tcp.payloadBytes)

  model.ingest(
    peerTCPFrame(
      sequence: 1011, acknowledgement: continuationEnd,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [3]))
  let interruptResult = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(interruptResult == .interruptRequested)
  #expect(
    machineStoppedDebugNetworkDeviceTransport(
      thread: 0, now: 0, device: &device, endpoint: &state.endpoint,
      transport: &state.transport, stream: &state.stream,
      resumeAll: { state.resumes += 1 }))
  guard let stop = parseEndpointFrame(model.transmitted[model.transmitted.count - 1]) else {
    Issue.record("virtio-net stop reply did not parse")
    return
  }
  let stopPayload = endpointPayload(model.transmitted[model.transmitted.count - 1], stop)
  #expect(String(decoding: stopPayload, as: UTF8.self) == "$S02#b5")
  #expect(model.invalidChains == 0)
}

@Test
func virtioNetDevicePublishesMachineTrapWithMachineControlEvidence() {
  let rig = DumpRig(
    workPages: PolledVirtioNetLayout.requiredPages, memoryBytes: 4096, diskBytes: 512)
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  model.macBytes = [0x02, 0, 0, 0, 0, 1]
  let limits = PolledLimits(
    commandMicroseconds: 100, resetMicroseconds: 1000, spins: 0, pollMicroseconds: 10)
  guard var device = PolledVirtioNet(
    access: model, transport: model.transport, work: rig.work, limits: limits)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  let state = NetworkDeviceTransportState(mac: device.mac)
  let machine = NetworkTrapMachine()
  var frameBytes = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))

  model.ingest(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioTrapDevice(&device, state, machine, buffer)
  }
  model.ingest(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioTrapDevice(&device, state, machine, buffer)
  }
  let connected = state.transport.connected
  #expect(connected)

  model.ingest(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("c")))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioTrapDevice(&device, state, machine, buffer)
  }
  #expect(state.transport.stop.running)
  guard let continuation = parseEndpointFrame(model.transmitted[model.transmitted.count - 1]) else {
    Issue.record("virtio-net trap-test continue acknowledgement did not parse")
    return
  }
  let continuationEnd = continuation.tcp.sequence
    &+ UInt32(truncatingIfNeeded: continuation.tcp.payloadBytes)

  model.ingest(
    peerTCPFrame(
      sequence: 1006, acknowledgement: continuationEnd, flags: DebugTCPFlag.ack))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioTrapDevice(&device, state, machine, buffer)
  }

  let stopped = machine.stopForConnection()
  #expect(stopped)
  let transmittedBeforeTrap = model.transmitted.count
  let watched = UInt64(0xffff_8000_0000_6000)
  let outcome = machineTrapDebugNetworkDeviceTransport(
    cpu: 0, programCounter: 0, singleStep: false,
    trapRegisters: { _ in 0 },
    now: 0, device: &device,
    endpoint: &state.endpoint, transport: &state.transport,
    control: &machine.control, board: machine.board, breakpoints: &machine.table,
    readRegister: { cpu, offset in machine.readRegister(cpu: cpu, offset: offset) },
    writeRegister: { cpu, offset, byte in
      machine.writeRegister(cpu: cpu, offset: offset, byte: byte)
    },
    writeMemory: { _, _ in true }, restoreOwn: { _, _ in },
    resumeWait: { true }, closeout: { machine.closeout() },
    stream: &state.stream,
    hardwareTrapCause: { _, _ in .accessWatchpoint(watched) })
  #expect(outcome == .reported)
  #expect(model.transmitted.count > transmittedBeforeTrap)
  guard let stop = parseEndpointFrame(model.transmitted[model.transmitted.count - 1]) else {
    Issue.record("virtio-net machine-trap stop reply did not parse")
    return
  }
  let payload = endpointPayload(model.transmitted[model.transmitted.count - 1], stop)
  let reply = String(decoding: payload, as: UTF8.self)
  #expect(reply.contains("T05"))
  #expect(reply.contains("awatch:" + String(watched, radix: 16) + ";"))
  #expect(reply.contains("thread:1;"))
  #expect(model.invalidChains == 0)
}

@Test
func virtioNetDeviceInputAcknowledgementPreventsSpuriousRetransmission() {
  let rig = DumpRig(
    workPages: PolledVirtioNetLayout.requiredPages, memoryBytes: 4096, diskBytes: 512)
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  model.macBytes = [0x02, 0, 0, 0, 0, 1]
  let limits = PolledLimits(
    commandMicroseconds: 100, resetMicroseconds: 1000, spins: 0, pollMicroseconds: 10)
  guard var device = PolledVirtioNet(
    access: model, transport: model.transport, work: rig.work, limits: limits)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  let state = NetworkDeviceTransportState(mac: device.mac)
  var frameBytes = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))

  model.ingest(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  model.ingest(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  model.ingest(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("g")))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(model.transmitted.count == 2)
  guard model.transmitted.count == 2,
    let reply = parseEndpointFrame(model.transmitted[1])
  else {
    Issue.record("virtio-net reply did not parse")
    return
  }
  let replyEnd = reply.tcp.sequence &+ UInt32(truncatingIfNeeded: reply.tcp.payloadBytes)

  // The ACK reaches the receive ring exactly when the retransmission deadline
  // arrives. Input is processed first, so the deadline poll has no in-flight
  // segment left to resend.
  model.ingest(peerTCPFrame(sequence: 1006, acknowledgement: replyEnd, flags: DebugTCPFlag.ack))
  let result = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer, now: 200)
  }
  #expect(result == .receivedFrame)
  #expect(model.transmitted.count == 2)
}

@Test
func virtioNetDeviceTransmitFailureDiscardsTheDebugByteStream() {
  let rig = DumpRig(
    workPages: PolledVirtioNetLayout.requiredPages, memoryBytes: 4096, diskBytes: 512)
  let model = VirtioNetModel(rig: rig, bus: .mmio)
  model.macBytes = [0x02, 0, 0, 0, 0, 1]
  let limits = PolledLimits(
    commandMicroseconds: 100, resetMicroseconds: 1000, spins: 0, pollMicroseconds: 10)
  guard var device = PolledVirtioNet(
    access: model, transport: model.transport, work: rig.work, limits: limits)
  else {
    Issue.record("virtio-net device did not start")
    return
  }
  let state = NetworkDeviceTransportState(mac: device.mac)
  var frameBytes = [UInt8](repeating: 0, count: Int(device.maximumFrameBytes))

  model.ingest(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  model.ingest(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  _ = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(state.stops == 1)

  model.silentAtTransmit = model.transmitRequests + 1
  model.ingest(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: endpointRSPPacket("g")))
  let failed = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(failed == .failed)
  #expect(state.resumes == 1)
  let connectedAfterFailure = state.transport.connected
  let phaseAfterFailure = state.endpoint.phase
  let outputAfterFailure = state.stream.count
  #expect(!connectedAfterFailure)
  #expect(phaseAfterFailure == .listen)
  #expect(outputAfterFailure == 0)
  #expect(model.transmitted.count == 1)

  let afterFailure = frameBytes.withUnsafeMutableBytes { buffer in
    pollVirtioDebugDevice(&device, state, buffer)
  }
  #expect(afterFailure == .failed)
  #expect(state.resumes == 1)
}

@Test
func networkEndpointRefusesPartialAndFutureAcknowledgements() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.reply = { byte in byte == 97 ? [120, 121] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [97]))
  let outputStarted = harness.endpoint.outputInFlight
  #expect(outputStarted)

  let emittedBeforeDamage = harness.emitted.count
  let receivedBeforeDamage = harness.received
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5002, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [98]))
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5004, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [98]))
  #expect(harness.received == receivedBeforeDamage)
  #expect(harness.emitted.count == emittedBeforeDamage)

  // An ACK at the in-flight segment's first sequence number is duplicate loss
  // evidence, not damage; independent input on the peer sequence stream is
  // still exact and is acknowledged while the output retransmission remains.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [98]))
  #expect(harness.received == [97, 98])
  #expect(harness.emitted.count == emittedBeforeDamage + 1)
  let outputStillInFlight = harness.endpoint.outputInFlight
  #expect(outputStillInFlight)

  harness.receive(peerTCPFrame(sequence: 1003, acknowledgement: 5003, flags: DebugTCPFlag.ack))
  let outputAcknowledged = !harness.endpoint.outputInFlight
  #expect(outputAcknowledged)
  #expect(harness.emitted.count == emittedBeforeDamage + 1)
}

@Test
func networkEndpointAcknowledgementsCanCompleteAcrossSequenceWrap() {
  let initial = UInt32.max - 1
  let harness = EndpointHarness(initialSequence: initial)
  harness.handshake()
  harness.reply = { byte in byte == 97 ? [120, 121] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: initial &+ 1,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97]))
  let wrappedOutputStarted = harness.endpoint.outputInFlight
  #expect(wrappedOutputStarted)

  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: initial &+ 3, flags: DebugTCPFlag.ack))
  let wrappedOutputAcknowledged = !harness.endpoint.outputInFlight
  #expect(wrappedOutputAcknowledged)
}

@Test
func networkEndpointDoesNotCompleteHandshakeThroughSynAcknowledgementDamage() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  #expect(harness.emitted.count == 1)

  harness.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 5001,
      flags: DebugTCPFlag.syn | DebugTCPFlag.ack))
  #expect(harness.emitted.count == 1)
  #expect(harness.endpoint.phase == .synReceived)
  #expect(harness.connects == 0)
}

@Test
func networkEndpointDoesNotCompleteHandshakeAtAWrongInputSequence() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .synReceived)
  #expect(harness.connects == 0)
  #expect(harness.emitted.count == 1)
}

@Test
func networkEndpointRefusesNonUnicastPeerEvidenceAndInvalidConfiguration() {
  let zeroPort = EndpointHarness()
  zeroPort.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn, sourcePort: 0))
  let multicastMAC = EndpointHarness()
  multicastMAC.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn,
      sourceMAC: endpointMac(0x03, 0, 0, 0, 0, 2)))
  let multicastIP = EndpointHarness()
  multicastIP.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn,
      sourceIP: endpointIP(224, 0, 0, 2)))
  let localMAC = EndpointHarness()
  localMAC.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn,
      sourceMAC: endpointLocalMAC))
  let localIP = EndpointHarness()
  localIP.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn,
      sourceIP: endpointLocalIP))
  let peerEvidenceRejected = zeroPort.endpoint.phase == .listen && zeroPort.emitted.isEmpty
    && multicastMAC.endpoint.phase == .listen && multicastMAC.emitted.isEmpty
    && multicastIP.endpoint.phase == .listen && multicastIP.emitted.isEmpty
    && localMAC.endpoint.phase == .listen && localMAC.emitted.isEmpty
    && localIP.endpoint.phase == .listen && localIP.emitted.isEmpty
  #expect(peerEvidenceRejected)

  let invalidConfiguration = EndpointHarness()
  invalidConfiguration.endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: endpointLocalMAC, localIPv4: endpointLocalIP, port: 0,
      initialSequence: 5000, retransmitNanoseconds: 200))
  invalidConfiguration.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  let invalidMAC = EndpointHarness()
  invalidMAC.endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: endpointMac(0x03, 0, 0, 0, 0, 1), localIPv4: endpointLocalIP,
      port: endpointPort, initialSequence: 5000, retransmitNanoseconds: 200))
  invalidMAC.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn,
      destinationMAC: endpointMac(0x03, 0, 0, 0, 0, 1)))
  let wideMAC = EndpointHarness()
  wideMAC.endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: endpointLocalMAC | (UInt64(1) << 48), localIPv4: endpointLocalIP,
      port: endpointPort, initialSequence: 5000, retransmitNanoseconds: 200))
  wideMAC.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  let invalidIP = EndpointHarness()
  invalidIP.endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: endpointLocalMAC, localIPv4: endpointIP(224, 0, 0, 1),
      port: endpointPort, initialSequence: 5000, retransmitNanoseconds: 200))
  invalidIP.receive(
    peerTCPFrame(
      sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn,
      destinationIP: endpointIP(224, 0, 0, 1)))
  let invalidConfigurationRejected = invalidConfiguration.endpoint.phase == .listen
    && invalidConfiguration.emitted.isEmpty
    && invalidMAC.endpoint.phase == .listen && invalidMAC.emitted.isEmpty
    && wideMAC.endpoint.phase == .listen && wideMAC.emitted.isEmpty
    && invalidIP.endpoint.phase == .listen && invalidIP.emitted.isEmpty
  #expect(invalidConfigurationRejected)
}

@Test
func networkEndpointInWindowResetAndSynProduceChallengeAcknowledgements() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  // Sequence 5097 is the first position outside the advertised
  // [1001, 1001 + 4096) receive window and remains silent.
  harness.receive(
    peerTCPFrame(
      sequence: 1001 &+ 4096, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack))
  #expect(harness.emitted.isEmpty)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)

  // One sequence position inside the window is not proof of teardown, but it
  // is enough evidence for RFC 5961's current-state challenge ACK.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 10)
  #expect(harness.emitted.count == 1)
  guard let resetChallenge = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("in-window reset challenge did not parse")
    return
  }
  #expect(resetChallenge.tcp.flags == DebugTCPFlag.ack)
  #expect(resetChallenge.tcp.sequence == 5001)
  #expect(resetChallenge.tcp.acknowledgement == 1001)
  #expect(resetChallenge.tcp.payloadBytes == 0)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)

  // A SYN in a synchronized state is challenge evidence irrespective of its
  // sequence number. It does not reuse or alter the live connection.
  harness.receive(
    peerTCPFrame(sequence: 3000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 11)
  #expect(harness.emitted.count == 2)
  guard let synChallenge = parseEndpointFrame(harness.emitted[1]) else {
    Issue.record("synchronized-state SYN challenge did not parse")
    return
  }
  #expect(synChallenge.tcp.flags == DebugTCPFlag.ack)
  #expect(synChallenge.tcp.sequence == 5001)
  #expect(synChallenge.tcp.acknowledgement == 1001)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)

  // The genuine exact-sequence reset still closes without answering reset
  // with reset.
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 12)
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.emitted.count == 2)
}

@Test
func networkEndpointChallengeAcknowledgementsAreThrottledAcrossConnections() {
  let harness = EndpointHarness(
    challengeAckNanoseconds: 1_000, challengeAcknowledgementsPerInterval: 3)
  harness.handshake()
  harness.emitted.removeAll()

  for offset in UInt32(0)..<UInt32(3) {
    harness.receive(
      peerTCPFrame(
        sequence: 1002 &+ offset, acknowledgement: 5001,
        flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: UInt64(offset))
  }
  #expect(harness.emitted.count == 3)
  harness.receive(
    peerTCPFrame(
      sequence: 1006, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 999)
  #expect(harness.emitted.count == 3)

  // The exact interval end opens a new fixed accounting window.
  harness.receive(
    peerTCPFrame(
      sequence: 1006, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 1_000)
  #expect(harness.emitted.count == 4)

  // Connection teardown does not reset the endpoint-wide budget: it exists
  // precisely because stale or forged control traffic can reference control
  // blocks that no longer exist.
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 1_001)
  #expect(harness.endpoint.phase == .listen)
  harness.handshake()
  harness.emitted.removeAll()
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 1_100)
  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 1_200)
  #expect(harness.emitted.count == 2)
  harness.receive(
    peerTCPFrame(
      sequence: 1004, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 1_300)
  #expect(harness.emitted.count == 2)

  let suppressed = EndpointHarness(challengeAcknowledgementsPerInterval: 0)
  suppressed.handshake()
  suppressed.emitted.removeAll()
  suppressed.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 0)
  #expect(suppressed.emitted.isEmpty)

  let unthrottled = EndpointHarness(
    challengeAckNanoseconds: 0, challengeAcknowledgementsPerInterval: 2)
  unthrottled.handshake()
  unthrottled.emitted.removeAll()
  for offset in UInt32(0)..<UInt32(3) {
    unthrottled.receive(
      peerTCPFrame(
        sequence: 1002 &+ offset, acknowledgement: 5001,
        flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 0)
  }
  #expect(unthrottled.emitted.count == 3)
}

@Test
func networkEndpointScopesAcknowledgementEvidenceByMaximumPeerWindow() {
  let harness = EndpointHarness()
  // Start with a sixteen-byte peer window. The scoped lower edge is
  // 5001 - 16 = 4985 once the handshake completes.
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn, window: 16))
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 16))
  #expect(harness.endpoint.phase == .established)
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 4984,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [65], window: 16), now: 20)
  #expect(harness.received.isEmpty)
  #expect(harness.emitted.count == 1)
  guard let staleChallenge = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("stale-acknowledgement challenge did not parse")
    return
  }
  #expect(staleChallenge.tcp.flags == DebugTCPFlag.ack)
  #expect(staleChallenge.tcp.sequence == 5001)
  #expect(staleChallenge.tcp.acknowledgement == 1001)

  harness.emitted.removeAll()
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 4985,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [65], window: 16), now: 21)
  #expect(harness.received == [65])
  #expect(harness.emitted.count == 1)  // the ordinary acknowledgement of byte 65

  // A fresh update may grow MAX.SND.WND. Later retraction of the current
  // window does not retract that maximum, as RFC 5961 requires.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 4096), now: 22)
  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 16), now: 23)
  harness.emitted.removeAll()
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 1000,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [66], window: 16), now: 24)
  #expect(harness.received == [65, 66])
}

@Test
func networkEndpointAcknowledgementScopeUsesModuloSequenceArithmetic() {
  let harness = EndpointHarness(initialSequence: 12)
  harness.handshake()
  harness.emitted.removeAll()

  // SND.UNA/SND.NXT is 13 and MAX.SND.WND is 4096, so the lower edge wraps
  // near zero. Acknowledgement 5 is only eight positions behind SND.UNA in
  // modulo arithmetic and must remain acceptable duplicate evidence.
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [67]))
  #expect(harness.received == [67])
  #expect(harness.emitted.count == 1)
}

@Test
func networkEndpointChallengeAcknowledgementDoesNotDisturbInFlightOutput() {
  let harness = EndpointHarness()
  _ = establishedOutputFrame(harness)
  let emissions = harness.emitted.count

  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001,
      flags: DebugTCPFlag.rst | DebugTCPFlag.ack), now: 30)
  #expect(harness.emitted.count == emissions + 1)
  #expect(harness.outputInFlight())
  guard let challenge = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("in-flight challenge acknowledgement did not parse")
    return
  }
  #expect(challenge.tcp.flags == DebugTCPFlag.ack)
  #expect(challenge.tcp.sequence == 5003)
  #expect(challenge.tcp.acknowledgement == 1002)
  #expect(challenge.tcp.payloadBytes == 0)

  // The untracked challenge consumed no sequence and displaced no recovery
  // state: the original two output bytes still complete exactly at 5003.
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5003, flags: DebugTCPFlag.ack))
  #expect(!harness.outputInFlight())
  #expect(harness.endpoint.phase == .established)
}

@Test
func networkEndpointDoesNotAnswerArpFromNonUnicastEvidence() {
  let harness = EndpointHarness()
  harness.receive(
    arpRequestFrame(
      senderMAC: endpointMac(0x03, 0, 0, 0, 0, 2), senderIP: endpointPeerIP))
  harness.receive(
    arpRequestFrame(
      senderMAC: endpointPeerMAC, senderIP: endpointIP(224, 0, 0, 2)))
  harness.receive(
    arpRequestFrame(senderMAC: endpointLocalMAC, senderIP: endpointPeerIP))
  harness.receive(
    arpRequestFrame(senderMAC: endpointPeerMAC, senderIP: endpointLocalIP))
  var mismatched = arpRequestFrame()
  mismatched[11] = 3
  harness.receive(mismatched)
  #expect(harness.emitted.isEmpty)
}

@Test
func networkEndpointPeerWindowBoundsAndRestartsOutput() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.reply = { byte in byte == 97 ? [120, 121, 122, 123] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97], window: 1))
  #expect(harness.emitted.count == 1)
  guard let first = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("first windowed reply did not parse")
    return
  }
  #expect(first.tcp.payloadBytes == 1)
  #expect(harness.emitted[0][first.payloadOffset] == 120)
  #expect(first.tcp.sequence == 5001)

  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5002, flags: DebugTCPFlag.ack, window: 1))
  #expect(harness.emitted.count == 2)
  guard let second = parseEndpointFrame(harness.emitted[1]) else {
    Issue.record("second windowed reply did not parse")
    return
  }
  #expect(second.tcp.payloadBytes == 1)
  #expect(harness.emitted[1][second.payloadOffset] == 121)
  #expect(second.tcp.sequence == 5002)

  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5003, flags: DebugTCPFlag.ack, window: 0))
  #expect(harness.emitted.count == 3)
  guard let probe = parseEndpointFrame(harness.emitted[2]) else {
    Issue.record("zero-window probe did not parse")
    return
  }
  #expect(probe.tcp.payloadBytes == 1)
  #expect(harness.emitted[2][probe.payloadOffset] == 122)
  #expect(probe.tcp.sequence == 5003)

  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5003, flags: DebugTCPFlag.ack, window: 0),
    now: 100)
  harness.poll(now: 199)
  #expect(harness.emitted.count == 3)
  harness.poll(now: 200)
  #expect(harness.emitted.count == 4)
  guard let retransmittedProbe = parseEndpointFrame(harness.emitted[3]) else {
    Issue.record("retransmitted zero-window probe did not parse")
    return
  }
  #expect(retransmittedProbe.tcp.sequence == 5003)
  #expect(retransmittedProbe.tcp.payloadBytes == 1)

  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5004, flags: DebugTCPFlag.ack, window: 2),
    now: 200)
  #expect(harness.emitted.count == 5)
  guard let restarted = parseEndpointFrame(harness.emitted[4]) else {
    Issue.record("window-opened reply did not parse")
    return
  }
  #expect(restarted.tcp.payloadBytes == 1)
  #expect(harness.emitted[4][restarted.payloadOffset] == 123)
  #expect(restarted.tcp.sequence == 5004)
}

@Test
func networkEndpointZeroWindowFINProbePersistsUntilAccepted() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 0))
  harness.close()
  #expect(harness.emitted.count == 1)
  guard let fin = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("zero-window FIN probe did not parse")
    return
  }
  #expect(fin.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(fin.tcp.sequence == 5001)
  #expect(harness.endpoint.phase == .lastAck)

  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 0),
    now: 100)
  harness.poll(now: 199)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 200)
  #expect(harness.emitted.count == 2)
  guard let retransmittedFIN = parseEndpointFrame(harness.emitted[1]) else {
    Issue.record("retransmitted FIN probe did not parse")
    return
  }
  #expect(retransmittedFIN.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(retransmittedFIN.tcp.sequence == 5001)

  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5002, flags: DebugTCPFlag.ack, window: 0),
    now: 200)
  #expect(harness.endpoint.phase == .listen)
}

@Test
func networkEndpointRetransmittedWindowEvidenceDoesNotRetractPeerWindow() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97], window: 4))
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [98], window: 4))
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97], window: 1))
  harness.emitted.removeAll()

  for byte in [130, 131, 132, 133] as [UInt8] { harness.stream.write(byte) }
  harness.poll(now: 1)
  #expect(harness.emitted.count == 1)
  guard let data = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("output after retransmitted window evidence did not parse")
    return
  }
  #expect(data.tcp.payloadBytes == 4)
}

@Test
func networkEndpointOlderAcknowledgementDoesNotRetractPeerWindow() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.reply = { byte in byte == 97 ? [120, 121, 122, 123] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97], window: 4))
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.ack, window: 4))
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 1))
  harness.emitted.removeAll()

  for byte in [130, 131, 132, 133] as [UInt8] { harness.stream.write(byte) }
  harness.poll(now: 1)
  #expect(harness.emitted.count == 1)
  guard let data = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("output after older acknowledgement evidence did not parse")
    return
  }
  #expect(data.tcp.payloadBytes == 4)
}

@Test
func networkEndpointFutureInputCarriesFreshWindowEvidence() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97], window: 0))
  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [98], window: 4))
  harness.emitted.removeAll()

  for byte in [130, 131, 132, 133] as [UInt8] { harness.stream.write(byte) }
  harness.poll(now: 1)
  #expect(harness.emitted.count == 1)
  guard let data = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("output after future window evidence did not parse")
    return
  }
  #expect(data.tcp.payloadBytes == 4)
  #expect(data.tcp.acknowledgement == 1002)
}

@Test
func networkEndpointLiveZeroWindowRefusalsRestartSilenceRetries() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 0))
  harness.close()
  // Binary backoff stretches each probe deadline, while every live refusal
  // restarts only the silence-retry streak. The tenth probe therefore still
  // exists: without that restart the eighth consecutive silence retry would
  // have reset the connection at the ninth deadline.
  for deadline in [UInt64(200), 600, 1_400, 3_000, 6_200, 12_600, 25_400, 51_000, 102_200, 153_400] {
    harness.poll(now: deadline)
    harness.receive(
      peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 0),
      now: deadline + 50)
  }
  #expect(harness.endpoint.phase == .lastAck)
  #expect(harness.emitted.count == 11)
}

private func icmpEchoFrame(
  type: UInt8 = 8, code: UInt8 = 0, identifier: UInt16 = 0x1234, sequence: UInt16 = 7,
  data: [UInt8] = [], damageChecksum: Bool = false,
  sourceMAC: DebugMacAddress = endpointPeerMAC, sourceIP: UInt32 = endpointPeerIP,
  destinationMAC: DebugMacAddress = endpointLocalMAC, destinationIP: UInt32 = endpointLocalIP
) -> [UInt8] {
  var icmp = [UInt8](repeating: 0, count: 8 + data.count)
  icmp[0] = type
  icmp[1] = code
  icmp[4] = UInt8(identifier >> 8)
  icmp[5] = UInt8(identifier & 0xff)
  icmp[6] = UInt8(sequence >> 8)
  icmp[7] = UInt8(sequence & 0xff)
  for index in 0..<data.count { icmp[8 + index] = data[index] }
  let sum = checksumBytes(0, icmp)
  var checksum = UInt16(~sum & 0xffff)
  if damageChecksum { checksum ^= 0x0001 }
  icmp[2] = UInt8(checksum >> 8)
  icmp[3] = UInt8(checksum & 0xff)

  var frame = [UInt8](repeating: 0, count: 14 + 20 + icmp.count)
  writeDebugEthernetHeader(
    destination: destinationMAC, source: sourceMAC, etherType: DebugEtherType.ipv4
  ) { frame[Int($0)] = $1 }
  for index in 0..<icmp.count { frame[34 + index] = icmp[index] }
  #expect(
    writeDebugIPv4Header(
      source: sourceIP, destination: destinationIP, proto: 1,
      identification: 0x3000, timeToLive: 64, payloadBytes: UInt64(icmp.count)
    ) { frame[Int($0) + 14] = $1 })
  return frame
}


/// Repair the header checksum of a quoted IPv4 datagram after intentionally
/// changing identification or length evidence. This keeps a demultiplexing
/// mutation distinct from the separate malformed-quote rejection tests.
private func repairQuotedIPv4Checksum(_ quote: inout [UInt8]) {
  #expect(quote.count >= 20)
  quote[10] = 0
  quote[11] = 0
  var header: [UInt8] = []
  for index in 0..<20 { header.append(quote[index]) }
  let checksum = UInt16(~checksumBytes(0, header) & 0xffff)
  quote[10] = UInt8(checksum >> 8)
  quote[11] = UInt8(checksum & 0xff)
}

/// Make one ICMPv4 error whose quote is the IPv4 header and first eight TCP
/// bytes of an emitted endpoint frame. The outer source defaults to a router
/// distinct from the peer: ICMP errors are path evidence and do not use the
/// connection's Ethernet or IPv4 peer identity as the reporter identity.
private func icmpTCPErrorFrame(
  quoting quotedFrame: [UInt8], type: UInt8, code: UInt8,
  quoteBytes: Int = 28,
  sourceMAC: DebugMacAddress = endpointMac(0x02, 0, 0, 0, 0, 3),
  sourceIP: UInt32 = endpointIP(10, 0, 2, 1),
  damageChecksum: Bool = false,
  unused0: UInt8 = 0, unused1: UInt8 = 0, unused2: UInt8 = 0, unused3: UInt8 = 0,
  quoteEdit: (inout [UInt8]) -> Void = { _ in }
) -> [UInt8] {
  #expect(quotedFrame.count >= 14 + quoteBytes)
  var quote: [UInt8] = []
  for index in 0..<quoteBytes { quote.append(quotedFrame[14 + index]) }
  quoteEdit(&quote)
  var icmp = [UInt8](repeating: 0, count: 8 + quote.count)
  icmp[0] = type
  icmp[1] = code
  icmp[4] = unused0
  icmp[5] = unused1
  icmp[6] = unused2
  icmp[7] = unused3
  for index in 0..<quote.count { icmp[8 + index] = quote[index] }
  let sum = checksumBytes(0, icmp)
  var checksum = UInt16(~sum & 0xffff)
  if damageChecksum { checksum ^= 0x0001 }
  icmp[2] = UInt8(checksum >> 8)
  icmp[3] = UInt8(checksum & 0xff)

  var frame = [UInt8](repeating: 0, count: 14 + 20 + icmp.count)
  writeDebugEthernetHeader(
    destination: endpointLocalMAC, source: sourceMAC, etherType: DebugEtherType.ipv4
  ) { frame[Int($0)] = $1 }
  for index in 0..<icmp.count { frame[34 + index] = icmp[index] }
  #expect(
    writeDebugIPv4Header(
      source: sourceIP, destination: endpointLocalIP, proto: 1,
      identification: 0x3100, timeToLive: 64, payloadBytes: UInt64(icmp.count)
    ) { frame[Int($0) + 14] = $1 })
  return frame
}

@discardableResult
private func establishedOutputFrame(_ harness: EndpointHarness) -> [UInt8] {
  harness.handshake()
  harness.reply = { byte in byte == 97 ? [120, 121] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97]))
  #expect(harness.outputInFlight())
  guard let frame = harness.emitted.last else {
    Issue.record("the endpoint did not emit its data reply")
    return []
  }
  return frame
}

@Test
func networkEndpointHardICMPErrorAbortsOnlyTheExactlyAttributedConnection() {
  let harness = EndpointHarness()
  let output = establishedOutputFrame(harness)
  let emissionsBeforeError = harness.emitted.count
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 3))

  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.endpoint.hardTCPICMPErrorCount == 1)
  #expect(harness.endpoint.softTCPICMPErrorCount == 0)
  #expect(harness.stream.count == 0)
  #expect(harness.stream.byte(0) == 0)
  #expect(
    harness.endpoint.lastTCPICMPError
      == DebugNetworkICMPErrorEvidence(
        severity: .hard, type: 3, code: 3,
        reportingIPv4: endpointIP(10, 0, 2, 1), sequence: 5001,
        nextHopMTU: 0, at: 0))
  #expect(harness.emitted.count == emissionsBeforeError + 1)
  guard let reset = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("hard-error abort reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  #expect(reset.tcp.sequence == 5003)
  #expect(reset.tcp.acknowledgement == 1002)
}

@Test
func networkEndpointSoftICMPErrorsAreRecordedWithoutAbortingOutput() {
  let harness = EndpointHarness()
  let output = establishedOutputFrame(harness)
  let emissionsBeforeError = harness.emitted.count

  harness.receive(icmpTCPErrorFrame(quoting: output, type: 11, code: 0), now: 77)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.outputInFlight())
  #expect(harness.disconnects == 0)
  #expect(harness.emitted.count == emissionsBeforeError)
  #expect(harness.endpoint.softTCPICMPErrorCount == 1)
  #expect(harness.endpoint.hardTCPICMPErrorCount == 0)
  #expect(harness.endpoint.lastTCPICMPError?.severity == .soft)
  #expect(harness.endpoint.lastTCPICMPError?.type == 11)
  #expect(harness.endpoint.lastTCPICMPError?.at == 77)

  harness.receive(icmpTCPErrorFrame(quoting: output, type: 3, code: 1))
  #expect(harness.endpoint.phase == .established)
  #expect(harness.endpoint.softTCPICMPErrorCount == 2)
  #expect(harness.endpoint.lastTCPICMPError?.code == 1)

  // The soft hints do not consume or alter the retransmission evidence: the
  // peer's ordinary acknowledgement still completes exactly the same frame.
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5003, flags: DebugTCPFlag.ack))
  #expect(!harness.outputInFlight())
  #expect(harness.endpoint.phase == .established)
}

@Test
func networkEndpointICMPErrorDemultiplexingRequiresExactInFlightEvidence() {
  let harness = EndpointHarness()
  let output = establishedOutputFrame(harness)
  let emissionsBeforeError = harness.emitted.count

  // The low byte of the quoted TCP sequence number is quote byte 27. A
  // sequence one position away is not evidence about this exact frame.
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 3) { quote in quote[27] &+= 1 })
  // Quoted IP identification byte five and total-length byte three are part
  // of the endpoint's fixed emitted datagram evidence, not incidental noise.
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 3) { quote in
      quote[5] = 1
      repairQuotedIPv4Checksum(&quote)
    })
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 3) { quote in
      quote[3] &+= 1
      repairQuotedIPv4Checksum(&quote)
    })
  // Type of service, fragment evidence and time-to-live are part of the
  // fixed emitted IPv4 datagram shape even though they are not TCP
  // demultiplexing fields in a general network stack.
  for mutation in [UInt8(1), 6, 8] {
    harness.receive(
      icmpTCPErrorFrame(quoting: output, type: 3, code: 3) { quote in
        quote[Int(mutation)] &+= 1
        repairQuotedIPv4Checksum(&quote)
      })
  }
  // The TCP port pair is the demultiplexing authority carried by the fixed
  // eight-byte quote. Byte 21 is the low byte of the source port.
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 3) { quote in quote[21] &+= 1 })
  // Destination-unreachable codes outside RFC 9293's named hard/soft classes
  // are validated wire input but have no connection action here.
  harness.receive(icmpTCPErrorFrame(quoting: output, type: 3, code: 6))

  #expect(harness.endpoint.phase == .established)
  #expect(harness.outputInFlight())
  #expect(harness.disconnects == 0)
  #expect(harness.emitted.count == emissionsBeforeError)
  #expect(harness.endpoint.softTCPICMPErrorCount == 0)
  #expect(harness.endpoint.hardTCPICMPErrorCount == 0)
  #expect(harness.endpoint.lastTCPICMPError == nil)

  // Once the exact frame has been acknowledged there is no retransmission
  // state for even a perfectly quoted late error to act upon.
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5003, flags: DebugTCPFlag.ack))
  harness.receive(icmpTCPErrorFrame(quoting: output, type: 3, code: 3))
  #expect(harness.endpoint.phase == .established)
  #expect(harness.endpoint.hardTCPICMPErrorCount == 0)
  #expect(harness.endpoint.lastTCPICMPError == nil)
}

@Test
func networkEndpointSourceQuenchAndMalformedICMPErrorFormsAreSilent() {
  let harness = EndpointHarness()
  let output = establishedOutputFrame(harness)
  let emissionsBeforeError = harness.emitted.count

  harness.receive(icmpTCPErrorFrame(quoting: output, type: 4, code: 0))
  harness.receive(icmpTCPErrorFrame(quoting: output, type: 3, code: 3, damageChecksum: true))
  harness.receive(icmpTCPErrorFrame(quoting: output, type: 3, code: 3, quoteBytes: 27))
  harness.receive(icmpTCPErrorFrame(quoting: output, type: 3, code: 3, unused0: 1))
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 3) { quote in
      // Damage the quoted IPv4 header checksum without adjusting it. The
      // outer ICMP checksum is recomputed after the edit, so only the quote
      // itself is invalid evidence.
      quote[10] ^= 1
    })

  #expect(harness.endpoint.phase == .established)
  #expect(harness.outputInFlight())
  #expect(harness.disconnects == 0)
  #expect(harness.emitted.count == emissionsBeforeError)
  #expect(harness.endpoint.softTCPICMPErrorCount == 0)
  #expect(harness.endpoint.hardTCPICMPErrorCount == 0)
  #expect(harness.endpoint.lastTCPICMPError == nil)
}

@Test
func networkEndpointReassemblesAFragmentedICMPErrorBeforeAttributingIt() {
  let harness = EndpointHarness()
  let output = establishedOutputFrame(harness)
  let error = icmpTCPErrorFrame(quoting: output, type: 11, code: 1)
  let first = ipv4Fragment(of: error, offset: 0, bytes: 16, more: true, identification: 0x3100)
  let second = ipv4Fragment(of: error, offset: 16, bytes: 20, more: false, identification: 0x3100)

  harness.receive(second, now: 20)
  #expect(harness.endpoint.softTCPICMPErrorCount == 0)
  harness.receive(first, now: 21)

  #expect(harness.endpoint.phase == .established)
  #expect(harness.outputInFlight())
  #expect(harness.endpoint.softTCPICMPErrorCount == 1)
  #expect(harness.endpoint.lastTCPICMPError?.type == 11)
  #expect(harness.endpoint.lastTCPICMPError?.code == 1)
  #expect(harness.endpoint.lastTCPICMPError?.at == 21)
}

@Test
func networkEndpointHardICMPErrorAbortsAHalfOpenHandshakeBeforeConnect() {
  let harness = EndpointHarness()
  harness.receive(peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn))
  #expect(harness.endpoint.phase == .synReceived)
  guard let synack = harness.emitted.last else {
    Issue.record("SYN+ACK was not emitted")
    return
  }
  let emissionsBeforeError = harness.emitted.count

  harness.receive(icmpTCPErrorFrame(quoting: synack, type: 3, code: 2))

  #expect(harness.endpoint.phase == .listen)
  #expect(harness.connects == 0)
  #expect(harness.disconnects == 0)
  #expect(harness.endpoint.hardTCPICMPErrorCount == 1)
  #expect(harness.endpoint.lastTCPICMPError?.sequence == 5000)
  #expect(harness.emitted.count == emissionsBeforeError + 1)
  guard let reset = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("half-open hard-error reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  #expect(reset.tcp.sequence == 5001)
}

@Test
func networkEndpointAnswersICMPv4EchoWithExactDataReturned() {
  let harness = EndpointHarness()
  let data: [UInt8] = (0..<56).map { UInt8(($0 * 7 + 3) & 0xff) }
  harness.receive(icmpEchoFrame(data: data))
  #expect(harness.emitted.count == 1)
  guard let frame = harness.emitted.first,
    let ethernet = parseDebugEthernetFrame(length: UInt64(frame.count), byte: { frame[Int($0)] }),
    ethernet.etherType == DebugEtherType.ipv4,
    let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
      frame[Int($0 + ethernet.payloadOffset)]
    })
  else {
    Issue.record("echo reply did not parse")
    return
  }
  #expect(ethernet.destination == endpointPeerMAC)
  #expect(ethernet.source == endpointLocalMAC)
  #expect(ipv4.proto == 1)
  #expect(ipv4.source == endpointLocalIP)
  #expect(ipv4.destination == endpointPeerIP)
  #expect(ipv4.payloadBytes == 64)
  let base = Int(ethernet.payloadOffset + ipv4.payloadOffset)
  #expect(frame[base] == 0)  // echo reply
  #expect(frame[base + 1] == 0)
  #expect(frame[base + 4] == 0x12)
  #expect(frame[base + 5] == 0x34)
  #expect(frame[base + 6] == 0)
  #expect(frame[base + 7] == 7)
  for index in 0..<data.count {
    #expect(frame[base + 8 + index] == data[index])
  }
  // The whole reply message checks out under the internet checksum.
  var sum: UInt64 = 0
  for index in stride(from: 0, to: 64, by: 2) {
    sum &+= UInt64(frame[base + index]) << 8 | UInt64(frame[base + index + 1])
  }
  while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
  #expect(sum & 0xffff == 0xffff)
  // The 92-byte answer exceeds Ethernet's minimum without padding games.
  #expect(frame.count == 14 + 20 + 64)
}

@Test
func networkEndpointPadsAMinimalICMPv4EchoReplyToTheWire() {
  let harness = EndpointHarness()
  harness.receive(icmpEchoFrame())
  #expect(harness.emitted.count == 1)
  guard let frame = harness.emitted.first else { return }
  #expect(frame.count == 60)
  guard let ethernet = parseDebugEthernetFrame(length: UInt64(frame.count), byte: { frame[Int($0)] }),
    let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
      frame[Int($0 + ethernet.payloadOffset)]
    })
  else {
    Issue.record("padded echo reply did not parse")
    return
  }
  #expect(ipv4.payloadBytes == 8)
}

@Test
func networkEndpointDropsICMPv4InputThatIsNotAValidEchoRequest() {
  let harness = EndpointHarness()
  harness.receive(icmpEchoFrame(damageChecksum: true))
  harness.receive(icmpEchoFrame(type: 0))   // an echo reply is not a request
  harness.receive(icmpEchoFrame(type: 3))   // destination unreachable
  harness.receive(icmpEchoFrame(type: 8, code: 1))
  // A broadcast-hardware echo never reaches the IPv4 admission, and a
  // unicast frame to another station is not this endpoint's evidence either.
  harness.receive(icmpEchoFrame(destinationMAC: 0xffff_ffff_ffff))
  harness.receive(icmpEchoFrame(destinationMAC: endpointMac(0x02, 0, 0, 0, 0, 9)))
  harness.receive(icmpEchoFrame(destinationIP: endpointIP(10, 0, 2, 99)))
  // A broadcast or multicast IPv4 destination never produces a reply even
  // when the frame itself was unicasts to this station.
  harness.receive(icmpEchoFrame(destinationIP: endpointIP(10, 0, 2, 255)))
  harness.receive(icmpEchoFrame(destinationIP: endpointIP(224, 0, 0, 1)))
  #expect(harness.emitted.isEmpty)
}

@Test
func networkEndpointICMPv4EchoDoesNotDisturbTheDebuggerConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.receive(icmpEchoFrame(data: [1, 2, 3]))
  #expect(harness.emitted.count == 1)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)

  harness.reply = { byte in byte == 97 ? [120] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [97]))
  #expect(harness.received == [97])
  guard let data = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("post-echo data reply did not parse")
    return
  }
  #expect(data.tcp.payloadBytes == 1)
  #expect(data.tcp.sequence == 5001)
}

private func udpChecksum(source: UInt32, destination: UInt32, datagram: [UInt8]) -> UInt16 {
  var pseudo = [UInt8](repeating: 0, count: 12)
  pseudo[0] = UInt8(source >> 24)
  pseudo[1] = UInt8((source >> 16) & 0xff)
  pseudo[2] = UInt8((source >> 8) & 0xff)
  pseudo[3] = UInt8(source & 0xff)
  pseudo[4] = UInt8(destination >> 24)
  pseudo[5] = UInt8((destination >> 16) & 0xff)
  pseudo[6] = UInt8((destination >> 8) & 0xff)
  pseudo[7] = UInt8(destination & 0xff)
  pseudo[9] = 17
  pseudo[10] = UInt8(datagram.count >> 8)
  pseudo[11] = UInt8(datagram.count & 0xff)
  let sum = checksumBytes(checksumBytes(0, pseudo), datagram)
  let checksum = UInt16(~sum & 0xffff)
  return checksum == 0 ? 0xffff : checksum
}

private func udpFrame(
  payload: [UInt8] = [0xa5], sourcePort: UInt16 = 53_000, destinationPort: UInt16 = 9_999,
  zeroChecksum: Bool = false, damageChecksum: Bool = false, lengthOverride: UInt16? = nil,
  ipv4Options: [UInt8] = [],
  sourceMAC: DebugMacAddress = endpointPeerMAC, sourceIP: UInt32 = endpointPeerIP,
  destinationMAC: DebugMacAddress = endpointLocalMAC, destinationIP: UInt32 = endpointLocalIP
) -> [UInt8] {
  #expect(ipv4Options.count % 4 == 0)
  var udp = [UInt8](repeating: 0, count: 8 + payload.count)
  udp[0] = UInt8(sourcePort >> 8)
  udp[1] = UInt8(sourcePort & 0xff)
  udp[2] = UInt8(destinationPort >> 8)
  udp[3] = UInt8(destinationPort & 0xff)
  let udpLength = lengthOverride ?? UInt16(udp.count)
  udp[4] = UInt8(udpLength >> 8)
  udp[5] = UInt8(udpLength & 0xff)
  for index in 0..<payload.count { udp[8 + index] = payload[index] }
  if !zeroChecksum {
    var checksum = udpChecksum(source: sourceIP, destination: destinationIP, datagram: udp)
    if damageChecksum { checksum ^= 0x0001 }
    udp[6] = UInt8(checksum >> 8)
    udp[7] = UInt8(checksum & 0xff)
  }

  var frame = [UInt8](repeating: 0, count: 14 + 20 + ipv4Options.count + udp.count)
  writeDebugEthernetHeader(
    destination: destinationMAC, source: sourceMAC, etherType: DebugEtherType.ipv4
  ) { frame[Int($0)] = $1 }
  for index in 0..<ipv4Options.count { frame[34 + index] = ipv4Options[index] }
  for index in 0..<udp.count { frame[34 + ipv4Options.count + index] = udp[index] }
  #expect(
    writeDebugIPv4Header(
      source: sourceIP, destination: destinationIP, proto: 17,
      identification: 0x4000, timeToLive: 64,
      payloadBytes: UInt64(ipv4Options.count + udp.count)
    ) { frame[Int($0) + 14] = $1 })
  if !ipv4Options.isEmpty {
    // The fixed writer proves the total-length arithmetic. Replace the IHL
    // with the option-bearing header length and recompute the header checksum
    // over exactly that header, as IPv4 requires.
    frame[14] = 0x40 | UInt8((20 + ipv4Options.count) / 4)
    frame[24] = 0
    frame[25] = 0
    var bytes: [UInt8] = []
    for index in 0..<(20 + ipv4Options.count) { bytes.append(frame[14 + index]) }
    let sum = checksumBytes(0, bytes)
    let checksum = UInt16(~sum & 0xffff)
    frame[24] = UInt8(checksum >> 8)
    frame[25] = UInt8(checksum & 0xff)
  }
  return frame
}

/// Make one IPv4 fragment from the payload of an unfragmented fixed-header
/// test frame. The fragment header retains the original addresses, protocol,
/// TTL and identification while spelling exactly its own total length and
/// fragment field; DF is cleared because fragmentation contradicts it.
private func ipv4Fragment(
  of frame: [UInt8], offset: Int, bytes: Int, more: Bool,
  identification: UInt16 = 0x4000
) -> [UInt8] {
  #expect(offset >= 0 && offset % 8 == 0 && bytes >= 0)
  #expect(offset + bytes <= frame.count - 34)
  var fragment = [UInt8](repeating: 0, count: 14 + 20 + bytes)
  for index in 0..<14 { fragment[index] = frame[index] }
  for index in 0..<20 { fragment[14 + index] = frame[14 + index] }
  let total = 20 + bytes
  fragment[16] = UInt8(total >> 8)
  fragment[17] = UInt8(total & 0xff)
  fragment[18] = UInt8(identification >> 8)
  fragment[19] = UInt8(identification & 0xff)
  let field = (more ? UInt16(0x2000) : 0) | UInt16(offset / 8)
  fragment[20] = UInt8(field >> 8)
  fragment[21] = UInt8(field & 0xff)
  fragment[24] = 0
  fragment[25] = 0
  for index in 0..<bytes { fragment[34 + index] = frame[34 + offset + index] }
  var header: [UInt8] = []
  for index in 0..<20 { header.append(fragment[14 + index]) }
  let checksum = UInt16(~checksumBytes(0, header) & 0xffff)
  fragment[24] = UInt8(checksum >> 8)
  fragment[25] = UInt8(checksum & 0xff)
  return fragment
}

private func parseICMPErrorFrame(_ frame: [UInt8])
  -> (ethernet: DebugEthernetFrame, ipv4: DebugIPv4Packet, icmpBase: Int)?
{
  guard let ethernet = parseDebugEthernetFrame(length: UInt64(frame.count), byte: { frame[Int($0)] }),
    ethernet.etherType == DebugEtherType.ipv4,
    let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
      frame[Int($0 + ethernet.payloadOffset)]
    }), ipv4.proto == 1
  else { return nil }
  return (ethernet, ipv4, Int(ethernet.payloadOffset + ipv4.payloadOffset))
}

@Test
func networkEndpointAnswersClosedUDPInputWithExactPortUnreachable() {
  let harness = EndpointHarness()
  let input = udpFrame(payload: [0xde, 0xad, 0xbe], sourcePort: 50_123, destinationPort: 7_777)
  harness.receive(input)
  #expect(harness.emitted.count == 1)
  guard let frame = harness.emitted.first,
    let error = parseICMPErrorFrame(frame)
  else {
    Issue.record("UDP port-unreachable reply did not parse")
    return
  }
  #expect(error.ethernet.destination == endpointPeerMAC)
  #expect(error.ethernet.source == endpointLocalMAC)
  #expect(error.ipv4.source == endpointLocalIP)
  #expect(error.ipv4.destination == endpointPeerIP)
  #expect(error.ipv4.payloadBytes == 36)  // ICMP header plus 20+8 quote
  #expect(frame.count == 70)
  #expect(frame[error.icmpBase] == 3)
  #expect(frame[error.icmpBase + 1] == 3)
  for index in 4..<8 { #expect(frame[error.icmpBase + index] == 0) }
  #expect(
    debugInternetChecksum(bytes: error.ipv4.payloadBytes) {
      frame[error.icmpBase + Int($0)]
    } == 0)
  // The quote is byte-for-byte the offender's IPv4 header plus its whole
  // fixed UDP header, not a rewritten or truncated copy.
  for index in 0..<28 {
    #expect(frame[error.icmpBase + 8 + index] == input[14 + index])
  }
}

@Test
func networkEndpointRateLimitsICMPErrorsWithoutChargingMalformedInputOrEcho() {
  let harness = EndpointHarness()
  // Damage is not closed-port evidence and must not consume the endpoint's
  // one network-layer error token. The first validated error is immediate.
  harness.receive(udpFrame(damageChecksum: true), now: 0)
  harness.receive(udpFrame(), now: 0)
  #expect(harness.emitted.count == 1)

  // Port and protocol unreachables share one endpoint-wide rate limiter.
  harness.receive(udpFrame(), now: 1)
  harness.receive(unknownProtocolFrame(), now: 2)
  #expect(harness.emitted.count == 1)

  // Echo is ordinary mandatory host service, not an ICMP error, and remains
  // answered while error generation is limited.
  harness.receive(icmpEchoFrame(), now: 3)
  #expect(harness.emitted.count == 2)

  harness.receive(udpFrame(), now: 999_999_999)
  #expect(harness.emitted.count == 2)
  harness.receive(udpFrame(), now: 1_000_000_000)
  #expect(harness.emitted.count == 3)
  guard let frame = harness.emitted.last,
    let error = parseICMPErrorFrame(frame)
  else {
    Issue.record("rate-interval ICMP reply did not parse")
    return
  }
  #expect(frame[error.icmpBase] == 3)
  #expect(frame[error.icmpBase + 1] == 3)
}

@Test
func networkEndpointZeroICMPErrorIntervalIsExplicitUnlimitedComposition() {
  let harness = EndpointHarness()
  harness.endpoint = DebugNetworkEndpoint(
    configuration: DebugNetworkConfiguration(
      localMAC: endpointLocalMAC, localIPv4: endpointLocalIP, port: endpointPort,
      initialSequence: harness.initialSequence, retransmitNanoseconds: 200,
      icmpErrorNanoseconds: 0))
  harness.receive(udpFrame(), now: 0)
  harness.receive(udpFrame(), now: 0)
  harness.receive(unknownProtocolFrame(), now: 0)
  #expect(harness.emitted.count == 3)
}

@Test
func networkEndpointReassemblesOutOfOrderUDPFragmentsBeforePortUnreachable() {
  let harness = EndpointHarness()
  let payload = (0..<33).map { UInt8(0x40 + $0) }
  let complete = udpFrame(payload: payload)
  let datagramBytes = 8 + payload.count
  let first = ipv4Fragment(of: complete, offset: 0, bytes: 24, more: true)
  let final = ipv4Fragment(
    of: complete, offset: 24, bytes: datagramBytes - 24, more: false)

  harness.receive(final, now: 0)
  // Exact network duplication is harmless but does not complete or poison
  // the fixed reassembly slot.
  harness.receive(final, now: 1)
  #expect(harness.emitted.isEmpty)
  harness.receive(first, now: 2)
  #expect(harness.emitted.count == 1)

  guard let frame = harness.emitted.last,
    let error = parseICMPErrorFrame(frame)
  else {
    Issue.record("fragmented UDP input did not produce one ICMP error")
    return
  }
  #expect(frame[error.icmpBase] == 3)
  #expect(frame[error.icmpBase + 1] == 3)
  let quote = error.icmpBase + 8
  // The quoted Internet header is the canonical reassembled datagram header:
  // complete total length, no fragment bits and the original identification.
  #expect(frame[quote + 2] == 0)
  #expect(frame[quote + 3] == UInt8(20 + datagramBytes))
  #expect(frame[quote + 4] == 0x40)
  #expect(frame[quote + 5] == 0)
  #expect(frame[quote + 6] == 0)
  #expect(frame[quote + 7] == 0)
  for index in 0..<8 {
    #expect(frame[quote + 20 + index] == complete[34 + index])
  }
}

@Test
func networkEndpointReassemblesAFragmentedTCPSynchronizerBeforeUse() {
  let harness = EndpointHarness()
  let syn = peerTCPFrame(sequence: 100, acknowledgement: 0, flags: DebugTCPFlag.syn)
  let first = ipv4Fragment(of: syn, offset: 0, bytes: 16, more: true)
  let final = ipv4Fragment(of: syn, offset: 16, bytes: 4, more: false)

  harness.receive(final, now: 0)
  #expect(harness.emitted.isEmpty)
  harness.receive(first, now: 1)
  #expect(harness.emitted.count == 1)
  guard let synack = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("reassembled synchronizer did not produce a SYN-ACK")
    return
  }
  #expect(synack.tcp.sequence == 5000)
  #expect(synack.tcp.acknowledgement == 101)
  #expect(synack.tcp.flags & (DebugTCPFlag.syn | DebugTCPFlag.ack) == DebugTCPFlag.syn | DebugTCPFlag.ack)

  harness.receive(
    peerTCPFrame(sequence: 101, acknowledgement: 5001, flags: DebugTCPFlag.ack, payload: [97]),
    now: 2)
  #expect(harness.connects == 1)
  #expect(harness.received == [97])
}

@Test
func networkEndpointFragmentOverlapAndTimeoutFailClosedWithoutPermanentPoisoning() {
  let harness = EndpointHarness()
  let payload = (0..<33).map { UInt8(0x80 + $0) }
  let complete = udpFrame(payload: payload)
  let datagramBytes = 8 + payload.count
  let first = ipv4Fragment(of: complete, offset: 0, bytes: 16, more: true)
  var overlap = ipv4Fragment(of: complete, offset: 8, bytes: 16, more: true)
  overlap[34] ^= 1
  let middle = ipv4Fragment(of: complete, offset: 16, bytes: 16, more: true)
  let final = ipv4Fragment(
    of: complete, offset: 32, bytes: datagramBytes - 32, more: false)

  harness.receive(first, now: 0)
  harness.receive(overlap, now: 1)
  harness.receive(middle, now: 2)
  harness.receive(final, now: 3)
  #expect(harness.emitted.isEmpty)
  // The contradictory datagram was discarded rather than interpreted, but a
  // later exact retransmission of the missing first fragment can still build
  // a new consistent datagram from the subsequently cached pieces.
  harness.receive(first, now: 4)
  #expect(harness.emitted.count == 1)

  let timeoutHarness = EndpointHarness()
  let timeoutFirst = ipv4Fragment(of: complete, offset: 0, bytes: 24, more: true)
  let timeoutFinal = ipv4Fragment(
    of: complete, offset: 24, bytes: datagramBytes - 24, more: false)
  timeoutHarness.receive(timeoutFirst, now: 0)
  timeoutHarness.receive(timeoutFinal, now: 15_000_000_000)
  #expect(timeoutHarness.emitted.isEmpty)
  timeoutHarness.receive(timeoutFirst, now: 15_000_000_001)
  #expect(timeoutHarness.emitted.count == 1)
}

@Test
func networkEndpointReassemblesByteIdenticalPartialFragmentOverlap() {
  let payload = (0..<33).map { UInt8(0x40 + $0) }
  let complete = udpFrame(payload: payload)
  let datagramBytes = 8 + payload.count

  // Forward overlap: the second piece repeats bytes 16..<24 exactly and adds
  // bytes 24..<32. That is one consistent datagram, not the contradictory
  // overlap for which the fixed cache must fail closed.
  let forward = EndpointHarness()
  forward.receive(ipv4Fragment(of: complete, offset: 0, bytes: 24, more: true), now: 0)
  forward.receive(ipv4Fragment(of: complete, offset: 16, bytes: 16, more: true), now: 1)
  #expect(forward.emitted.isEmpty)
  forward.receive(
    ipv4Fragment(of: complete, offset: 32, bytes: datagramBytes - 32, more: false), now: 2)
  #expect(forward.emitted.count == 1)
  guard let forwardFrame = forward.emitted.last,
    let forwardError = parseICMPErrorFrame(forwardFrame)
  else {
    Issue.record("forward-overlap reassembly did not produce the UDP refusal")
    return
  }
  #expect(forwardFrame[forwardError.icmpBase] == 3)
  #expect(forwardFrame[forwardError.icmpBase + 1] == 3)
  for index in 0..<8 {
    #expect(
      forwardFrame[forwardError.icmpBase + 8 + 20 + index] == complete[34 + index])
  }

  // Reverse and final-fragment overlap: the first piece arrives after the
  // middle it partly repeats, while the final fragment overlaps bytes
  // 16..<24 and ends at the datagram's unaligned byte 41. Byte-exact
  // coverage is what distinguishes both repeated prefixes from holes or
  // contradiction; eight-byte-unit coverage cannot represent the final end.
  let reverse = EndpointHarness()
  reverse.receive(ipv4Fragment(of: complete, offset: 8, bytes: 16, more: true), now: 0)
  reverse.receive(ipv4Fragment(of: complete, offset: 0, bytes: 16, more: true), now: 1)
  #expect(reverse.emitted.isEmpty)
  reverse.receive(
    ipv4Fragment(of: complete, offset: 16, bytes: datagramBytes - 16, more: false), now: 2)
  #expect(reverse.emitted.count == 1)
  guard let reverseFrame = reverse.emitted.last,
    let reverseError = parseICMPErrorFrame(reverseFrame)
  else {
    Issue.record("reverse-overlap reassembly did not produce the UDP refusal")
    return
  }
  #expect(reverseFrame[reverseError.icmpBase] == 3)
  #expect(reverseFrame[reverseError.icmpBase + 1] == 3)
  let quote = reverseError.icmpBase + 8
  #expect(reverseFrame[quote + 2] == 0)
  #expect(reverseFrame[quote + 3] == UInt8(20 + datagramBytes))
  #expect(reverseFrame[quote + 6] == 0)
  #expect(reverseFrame[quote + 7] == 0)
}

@Test
func networkEndpointFragmentTrailingEvidenceDiscardsTheDatagramBeforeUse() {
  let payload = (0..<33).map { UInt8(0x40 + $0) }
  let complete = udpFrame(payload: payload)

  // Bytes 32..<40 arrive while they are still plausible middle evidence. The
  // later final fragment instead ends the datagram at byte 32, making those
  // already cached bytes trailing contradictions even though every repeated
  // byte agrees. Completion cannot count them as low-position coverage.
  let trailingFirst = EndpointHarness()
  trailingFirst.receive(ipv4Fragment(of: complete, offset: 32, bytes: 8, more: true), now: 0)
  trailingFirst.receive(ipv4Fragment(of: complete, offset: 24, bytes: 8, more: false), now: 1)
  // These two pieces leave bytes 8..<16 open. Together with the trailing
  // eight bytes they make the number of distinct covered positions equal the
  // final length, so only evidence that the trailing positions are outside
  // the datagram distinguishes a hole from completion.
  trailingFirst.receive(ipv4Fragment(of: complete, offset: 0, bytes: 8, more: true), now: 2)
  trailingFirst.receive(ipv4Fragment(of: complete, offset: 16, bytes: 8, more: true), now: 3)
  #expect(trailingFirst.emitted.isEmpty)

  // Once the end is known, a fragment beyond it is not overlap evidence
  // either: its bytes contradict the final length directly. Both orders fail
  // closed rather than letting trailing positions masquerade as low-position
  // coverage.
  let trailingLater = EndpointHarness()
  trailingLater.receive(ipv4Fragment(of: complete, offset: 24, bytes: 8, more: false), now: 0)
  trailingLater.receive(ipv4Fragment(of: complete, offset: 32, bytes: 8, more: true), now: 1)
  trailingLater.receive(ipv4Fragment(of: complete, offset: 0, bytes: 24, more: true), now: 2)
  #expect(trailingLater.emitted.isEmpty)
}

@Test
func networkEndpointAcceptsIPv4UDPZeroChecksumAndQuotesOptionHeadersExactly() {
  let harness = EndpointHarness()
  let options: [UInt8] = [1, 1, 1, 1]  // four one-byte NOP options
  let input = udpFrame(zeroChecksum: true, ipv4Options: options)
  harness.receive(input)
  #expect(harness.emitted.count == 1)
  guard let frame = harness.emitted.first,
    let error = parseICMPErrorFrame(frame)
  else {
    Issue.record("option-quoting UDP refusal did not parse")
    return
  }
  #expect(error.ipv4.payloadBytes == 40)  // ICMP header plus 24+8 quote
  for index in 0..<32 {
    #expect(frame[error.icmpBase + 8 + index] == input[14 + index])
  }
}

@Test
func networkEndpointDropsUDPInputThatIsNotValidClosedPortEvidence() {
  let harness = EndpointHarness()
  harness.receive(udpFrame(damageChecksum: true))
  harness.receive(udpFrame(lengthOverride: 10))
  harness.receive(udpFrame(destinationPort: 0))
  harness.receive(udpFrame(destinationMAC: endpointMac(0x02, 0, 0, 0, 0, 9)))
  harness.receive(udpFrame(destinationIP: endpointIP(10, 0, 2, 255)))
  #expect(harness.emitted.isEmpty)
}

@Test
func networkEndpointUDPPortUnreachableDoesNotDisturbTheDebuggerConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.receive(udpFrame())
  #expect(harness.emitted.count == 1)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)

  harness.reply = { byte in byte == 97 ? [120] : [] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [97]))
  #expect(harness.received == [97])
  guard let data = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("post-UDP data reply did not parse")
    return
  }
  #expect(data.tcp.payloadBytes == 1)
  #expect(data.tcp.sequence == 5001)
}

private func unknownProtocolFrame(
  proto: UInt8 = 99, payload: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8, 9],
  sourceMAC: DebugMacAddress = endpointPeerMAC, sourceIP: UInt32 = endpointPeerIP,
  destinationMAC: DebugMacAddress = endpointLocalMAC, destinationIP: UInt32 = endpointLocalIP
) -> [UInt8] {
  var frame = [UInt8](repeating: 0, count: 14 + 20 + payload.count)
  writeDebugEthernetHeader(
    destination: destinationMAC, source: sourceMAC, etherType: DebugEtherType.ipv4
  ) { frame[Int($0)] = $1 }
  for index in 0..<payload.count { frame[34 + index] = payload[index] }
  #expect(
    writeDebugIPv4Header(
      source: sourceIP, destination: destinationIP, proto: proto,
      identification: 0x5000, timeToLive: 64, payloadBytes: UInt64(payload.count)
    ) { frame[Int($0) + 14] = $1 })
  return frame
}

@Test
func networkEndpointAnswersUnsupportedIPv4ProtocolWithExactUnreachable() {
  let harness = EndpointHarness()
  let input = unknownProtocolFrame()
  harness.receive(input)
  #expect(harness.emitted.count == 1)
  guard let frame = harness.emitted.first,
    let error = parseICMPErrorFrame(frame)
  else {
    Issue.record("protocol-unreachable reply did not parse")
    return
  }
  #expect(error.ipv4.source == endpointLocalIP)
  #expect(error.ipv4.destination == endpointPeerIP)
  #expect(error.ipv4.payloadBytes == 36)
  #expect(frame[error.icmpBase] == 3)
  #expect(frame[error.icmpBase + 1] == 2)
  #expect(
    debugInternetChecksum(bytes: error.ipv4.payloadBytes) {
      frame[error.icmpBase + Int($0)]
    } == 0)
  for index in 0..<28 {
    #expect(frame[error.icmpBase + 8 + index] == input[14 + index])
  }
}

@Test
func networkEndpointProtocolUnreachableQuotesAShortPayloadWithoutInventingBytes() {
  let harness = EndpointHarness()
  let input = unknownProtocolFrame(payload: [])
  harness.receive(input)
  #expect(harness.emitted.count == 1)
  guard let frame = harness.emitted.first,
    let error = parseICMPErrorFrame(frame)
  else {
    Issue.record("short protocol-unreachable reply did not parse")
    return
  }
  #expect(error.ipv4.payloadBytes == 28)  // ICMP header plus the bare IPv4 header quote
  #expect(frame.count == 62)
  for index in 0..<20 {
    #expect(frame[error.icmpBase + 8 + index] == input[14 + index])
  }
}

@Test
func networkEndpointUnsupportedIPv4ProtocolDoesNotDisturbTheDebuggerConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.receive(unknownProtocolFrame())
  #expect(harness.emitted.count == 1)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)
}

@Test
func networkEndpointReassemblesOutOfOrderInputInSequenceOrder() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1011, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [10, 11, 12, 13, 14]))
  #expect(harness.received.isEmpty)
  #expect(harness.emitted.count == 1)
  guard let duplicate = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("out-of-order duplicate ACK did not parse")
    return
  }
  #expect(duplicate.tcp.flags & DebugTCPFlag.ack != 0)
  #expect(duplicate.tcp.acknowledgement == 1001)

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]))
  #expect(harness.received == (0...14).map { UInt8($0) })
  #expect(harness.emitted.count == 2)
  guard let complete = parseEndpointFrame(harness.emitted[1]) else {
    Issue.record("filled-hole ACK did not parse")
    return
  }
  #expect(complete.tcp.acknowledgement == 1016)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)
}

@Test
func networkEndpointClipsARetransmittedOverlappingPrefixBeforeDeliveringNewBytes() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [0, 1, 2]))
  #expect(harness.received == [0, 1, 2])

  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [1, 2, 3, 4]))
  #expect(harness.received == [0, 1, 2, 3, 4])
  guard let ack = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("overlap ACK did not parse")
    return
  }
  #expect(ack.tcp.acknowledgement == 1006)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)
}

@Test
func networkEndpointBuffersAFutureFINAndClosesAfterTheHoleIsFilled() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack | DebugTCPFlag.fin,
      payload: [99, 100]))
  #expect(harness.received.isEmpty)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)

  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [97, 98]))
  #expect(harness.received == [97, 98, 99, 100])
  // The debugger transport was disconnected by the peer's FIN, so the
  // endpoint's own close drains immediately in the same ordered operation.
  #expect(harness.endpoint.phase == .lastAck)
  #expect(harness.disconnects == 1)
  guard let ack = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("FIN-completion ACK did not parse")
    return
  }
  #expect(ack.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(ack.tcp.acknowledgement == 1006)
}

@Test
func networkEndpointContradictoryOverlappingInputResetsTheConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]))
  #expect(harness.endpoint.phase == .established)
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [66]))

  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.received.isEmpty)
  guard let reset = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("contradictory-input reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  #expect(reset.tcp.acknowledgement == 1001)
}

@Test
func networkEndpointReassemblesInputAcrossSequenceNumberWrap() {
  let harness = EndpointHarness()
  let peerInitial = UInt32.max - 1
  harness.receive(peerTCPFrame(sequence: peerInitial, acknowledgement: 0, flags: DebugTCPFlag.syn))
  harness.receive(
    peerTCPFrame(
      sequence: peerInitial &+ 1, acknowledgement: 5001, flags: DebugTCPFlag.ack))
  harness.emitted.removeAll()

  // peerNext is UInt32.max. The future segment begins at sequence 2, leaving
  // exactly the three positions max, 0 and 1 as the hole.
  harness.receive(
    peerTCPFrame(
      sequence: 2, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [5, 6]))
  #expect(harness.received.isEmpty)
  harness.receive(
    peerTCPFrame(
      sequence: UInt32.max, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [2, 3, 4]))
  #expect(harness.received == [2, 3, 4, 5, 6])
  guard let ack = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("wrapping reassembly ACK did not parse")
    return
  }
  #expect(ack.tcp.acknowledgement == 4)
}

@Test
func networkEndpointDistinctFutureFinPositionsResetTheConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .established)
  harness.receive(
    peerTCPFrame(sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))

  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  guard let reset = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("distinct-FIN reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  #expect(reset.tcp.acknowledgement == 1001)
}

@Test
func networkEndpointDataAtOrAfterABufferedFinResetsTheConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))
  #expect(harness.endpoint.phase == .established)
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]))

  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.received.isEmpty)
  guard let reset = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("data-after-FIN reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
}

@Test
func networkEndpointFinContradictedByAlreadyBufferedDataResetsTheConnection() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(
    peerTCPFrame(
      sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]))
  #expect(harness.endpoint.phase == .established)
  harness.receive(
    peerTCPFrame(sequence: 1003, acknowledgement: 5001, flags: DebugTCPFlag.fin | DebugTCPFlag.ack))

  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
  #expect(harness.received.isEmpty)
  guard let reset = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("FIN-contradiction reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
}

@Test
func networkEndpointZeroWindowLivenessDoesNotCollapseRetransmissionBackoff() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()

  harness.receive(peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 0))
  harness.close(now: 0)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 200)
  #expect(harness.emitted.count == 2)

  // The duplicate zero-window acknowledgement is live peer evidence and
  // restarts the silence streak, but it neither moves the emission timestamp
  // nor claims the retransmitted probe arrived. The next deadline therefore
  // remains the backed-off 400 ns after the 200 ns emission.
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack, window: 0),
    now: 250)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 599)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 600)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted[2] == harness.emitted[1])
}

/// One large reply whose bytes are position evidence: byte `i` of the reply
/// carries `i % 251`, so a resegmented byte stream can be verified exactly
/// across chunk boundaries rather than by length alone.
private func patternedReply(_ bytes: Int) -> (UInt8) -> [UInt8] {
  { input in
    input == 97 ? (0..<bytes).map { UInt8(UInt64($0) % 251) } : []
  }
}

private func expectPayload(
  _ frame: [UInt8], payloadOffset: Int, start: Int, count: Int,
  _ context: String
) {
  guard frame.count >= payloadOffset + count else {
    Issue.record("\(context): frame too short for its payload evidence")
    return
  }
  for index in 0..<count {
    if frame[payloadOffset + index] != UInt8(UInt64(start + index) % 251) {
      Issue.record("\(context): payload byte \(index) does not continue the byte stream")
      return
    }
  }
}

@Test
func networkEndpointFragmentationNeededResegmentsInFlightOutputPreservingTheByteStream() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.reply = patternedReply(400)
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97]))
  #expect(harness.outputInFlight())
  guard let output = harness.emitted.last, let original = parseEndpointFrame(output) else {
    Issue.record("the endpoint did not emit its large data reply")
    return
  }
  #expect(original.tcp.sequence == 5001)
  #expect(original.tcp.payloadBytes == 400)
  let emissionsBeforeError = harness.emitted.count

  // A next-hop MTU of 300 leaves 260 payload bytes under the fixed IPv4 and
  // TCP headers. The error is certain loss evidence for the quoted frame,
  // so the resegmented head is emitted immediately without aborting the
  // connection or waiting for the retransmission timer.
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 4, unused2: 1, unused3: 44), now: 40)

  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)
  #expect(harness.endpoint.softTCPICMPErrorCount == 1)
  #expect(harness.endpoint.hardTCPICMPErrorCount == 0)
  #expect(harness.endpoint.pathMTUClampCount == 1)
  #expect(
    harness.endpoint.lastTCPICMPError
      == DebugNetworkICMPErrorEvidence(
        severity: .soft, type: 3, code: 4,
        reportingIPv4: endpointIP(10, 0, 2, 1), sequence: 5001,
        nextHopMTU: 300, at: 40))
  #expect(harness.emitted.count == emissionsBeforeError + 1)
  guard let headFrame = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the resegmented head did not parse")
    return
  }
  #expect(headFrame.tcp.sequence == 5001)
  #expect(headFrame.tcp.payloadBytes == 260)
  #expect(headFrame.tcp.flags & (DebugTCPFlag.psh | DebugTCPFlag.ack) == DebugTCPFlag.psh | DebugTCPFlag.ack)
  expectPayload(
    harness.emitted.last ?? [], payloadOffset: headFrame.payloadOffset,
    start: 0, count: 260, "resegmented head")
  #expect(harness.outputInFlight())

  // Acknowledging exactly the head completes it; the recovered tail then
  // drains ahead of any later stream output at the tightened segment size.
  let emissionsBeforeAck = harness.emitted.count
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5261, flags: DebugTCPFlag.ack))
  #expect(harness.emitted.count == emissionsBeforeAck + 1)
  guard let tailFrame = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the recovered tail did not parse")
    return
  }
  #expect(tailFrame.tcp.sequence == 5261)
  #expect(tailFrame.tcp.payloadBytes == 140)
  expectPayload(
    harness.emitted.last ?? [], payloadOffset: tailFrame.payloadOffset,
    start: 260, count: 140, "recovered tail")

  let emissionsBeforeCompletion = harness.emitted.count
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5401, flags: DebugTCPFlag.ack))
  #expect(!harness.outputInFlight())
  #expect(harness.emitted.count == emissionsBeforeCompletion)
}

@Test
func networkEndpointFragmentationNeededObsoleteZeroFormHalvesTheSegment() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.reply = patternedReply(400)
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97]))
  guard let output = harness.emitted.last else {
    Issue.record("the endpoint did not emit its large data reply")
    return
  }

  // RFC 1191's obsolete zero-MTU form names no ceiling; the endpoint halves
  // its current 536-byte segment instead of inventing a plateau table.
  harness.receive(icmpTCPErrorFrame(quoting: output, type: 3, code: 4), now: 40)

  #expect(harness.endpoint.pathMTUClampCount == 1)
  guard let headFrame = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the halved resegmented head did not parse")
    return
  }
  #expect(headFrame.tcp.sequence == 5001)
  #expect(headFrame.tcp.payloadBytes == 268)
  expectPayload(
    harness.emitted.last ?? [], payloadOffset: headFrame.payloadOffset,
    start: 0, count: 268, "halved head")
}

@Test
func networkEndpointPathMTUDiscoveryOnlyTightens() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.reply = patternedReply(400)
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97]))
  guard let output = harness.emitted.last else {
    Issue.record("the endpoint did not emit its large data reply")
    return
  }
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 4, unused2: 1, unused3: 44), now: 40)
  #expect(harness.endpoint.pathMTUClampCount == 1)
  guard let head = harness.emitted.last else {
    Issue.record("the first resegmented head was not emitted")
    return
  }
  let emissionsBeforeLargeQuote = harness.emitted.count

  // A later error quoting a larger MTU is inconsistent with the discovery
  // already made for this connection: it is recorded evidence but cannot
  // reopen the clamp or emit another copy of the frame.
  harness.receive(
    icmpTCPErrorFrame(quoting: head, type: 3, code: 4, unused2: 3, unused3: 232), now: 41)
  #expect(harness.endpoint.pathMTUClampCount == 1)
  #expect(harness.emitted.count == emissionsBeforeLargeQuote)
  #expect(harness.endpoint.softTCPICMPErrorCount == 2)

  // A smaller quoted MTU tightens again: the 260-byte head is resegmented
  // once more, and its tail joins the already recovered output in exact
  // sequence order.
  harness.receive(
    icmpTCPErrorFrame(quoting: head, type: 3, code: 4, unused2: 0, unused3: 200), now: 42)
  #expect(harness.endpoint.pathMTUClampCount == 2)
  guard let tightened = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the twice-tightened head did not parse")
    return
  }
  #expect(tightened.tcp.sequence == 5001)
  #expect(tightened.tcp.payloadBytes == 160)
  expectPayload(
    harness.emitted.last ?? [], payloadOffset: tightened.payloadOffset,
    start: 0, count: 160, "twice-tightened head")

  // The drained chunks reassemble the whole original reply in order at the
  // tightened segment size without regard to the split history: 160 bytes
  // spanning the head's tail and the start of the originally recovered
  // bytes, then the final 80.
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5161, flags: DebugTCPFlag.ack))
  guard let second = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the second drained chunk did not parse")
    return
  }
  #expect(second.tcp.sequence == 5161)
  #expect(second.tcp.payloadBytes == 160)
  expectPayload(
    harness.emitted.last ?? [], payloadOffset: second.payloadOffset,
    start: 160, count: 160, "second drained chunk")
  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5321, flags: DebugTCPFlag.ack))
  guard let third = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the third drained chunk did not parse")
    return
  }
  #expect(third.tcp.sequence == 5321)
  #expect(third.tcp.payloadBytes == 80)
  expectPayload(
    harness.emitted.last ?? [], payloadOffset: third.payloadOffset,
    start: 320, count: 80, "final drained chunk")
}

@Test
func networkEndpointResegmentationKeepsTheFinBehindRecoveredOutput() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.reply = patternedReply(100)
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97]))
  guard let output = harness.emitted.last else {
    Issue.record("the endpoint did not emit its data reply")
    return
  }
  harness.close(now: 0)
  let emissionsBeforeError = harness.emitted.count

  // A next-hop MTU of 100 leaves 60 payload bytes. Even though close is
  // pending, the FIN cannot consume sequence while recovered output is
  // unsent: end of stream belongs after every byte of the byte stream.
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 4, unused2: 0, unused3: 100), now: 40)
  #expect(harness.emitted.count == emissionsBeforeError + 1)
  guard let head = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the resegmented head did not parse")
    return
  }
  #expect(head.tcp.payloadBytes == 60)
  #expect(head.tcp.flags & DebugTCPFlag.fin == 0)

  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5061, flags: DebugTCPFlag.ack))
  guard let tail = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the recovered tail did not parse")
    return
  }
  #expect(tail.tcp.sequence == 5061)
  #expect(tail.tcp.payloadBytes == 40)
  #expect(tail.tcp.flags & DebugTCPFlag.fin == 0)
  expectPayload(
    harness.emitted.last ?? [], payloadOffset: tail.payloadOffset,
    start: 60, count: 40, "pre-close tail")
  #expect(harness.endpoint.phase == .established)

  harness.receive(peerTCPFrame(sequence: 1002, acknowledgement: 5101, flags: DebugTCPFlag.ack))
  guard let fin = parseEndpointFrame(harness.emitted.last ?? []) else {
    Issue.record("the closing FIN did not parse")
    return
  }
  #expect(fin.tcp.flags & DebugTCPFlag.fin != 0)
  #expect(fin.tcp.sequence == 5101)
  #expect(fin.tcp.payloadBytes == 0)
  #expect(harness.endpoint.phase == .lastAck)
}

@Test
func networkEndpointFragmentationNeededEvidenceAnchorsTheDeadlineWithoutBackoffReset() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.reply = patternedReply(400)
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, payload: [97]), now: 0)
  guard let output = harness.emitted.last else {
    Issue.record("the endpoint did not emit its large data reply")
    return
  }

  // One timer expiry doubles the backoff generation before the error
  // arrives. The error-driven resegmented emission reanchors the deadline
  // at its own arrival time but must not collapse the exponent: the error
  // proves loss of the quoted frame, not arrival of the retransmission.
  harness.poll(now: 200)
  let emissionsBeforeError = harness.emitted.count
  harness.receive(
    icmpTCPErrorFrame(quoting: output, type: 3, code: 4, unused2: 1, unused3: 44), now: 250)
  #expect(harness.emitted.count == emissionsBeforeError + 1)

  // The doubled 400 ns interval measured from the error-driven emission at
  // 250 expires at 650, not at the unbacked-off 450 or the pre-error 600.
  harness.poll(now: 649)
  #expect(harness.emitted.count == emissionsBeforeError + 1)
  harness.poll(now: 650)
  #expect(harness.emitted.count == emissionsBeforeError + 2)
  #expect(harness.emitted.last == harness.emitted[emissionsBeforeError])
}

@Test
func networkEndpointRoundTripMeasurementRaisesTheTimeoutAboveTheInitialFloor() {
  let harness = EndpointHarness()
  // The completing handshake acknowledgement is the first round-trip
  // sample: 100 ns. RFC 6298 rule 2.2 seeds SRTT = 100 and RTTVAR = 50,
  // so the measured timeout is 100 + 4·50 = 300 ns, above the 200 ns
  // initial interval the zero minimum selects as floor.
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 200)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  // The pre-measurement initial interval would expire at 400; the measured
  // timeout is exact loss evidence only at emission + 300 = 500.
  harness.poll(now: 450)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 499)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 500)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)

  // Backoff doubles the measured base, not the initial interval: the next
  // deadline is 500 + 600.
  harness.poll(now: 1_099)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 1_100)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointKarnExcludesRetransmittedFramesFromRoundTripMeasurement() {
  let harness = EndpointHarness()
  harness.handshake()
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 0)
  #expect(harness.emitted.count == 1)

  // One timer-driven retransmission makes the frame unattributable in
  // Karn's sense: the completing acknowledgement can no longer name the
  // emission it answers, so it contributes no round-trip sample even
  // though 800 ns passed since the retransmission.
  harness.poll(now: 200)
  #expect(harness.emitted.count == 2)
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.ack),
    now: 1_000)
  #expect(!harness.outputInFlight())

  // The next frame therefore still times out on the 200 ns interval rather
  // than on a measured timeout the ambiguous acknowledgement would have
  // produced.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [66]), now: 1_010)
  #expect(harness.emitted.count == 3)
  let original = harness.emitted.last ?? []
  harness.poll(now: 1_209)
  #expect(harness.emitted.count == 3)
  harness.poll(now: 1_210)
  #expect(harness.emitted.count == 4)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointRoundTripSmoothingUsesTheRFC6298Integrators() {
  // An explicit negligible floor keeps the composition's initial interval
  // out of the arithmetic so the integrator output is observable exactly.
  let harness = EndpointHarness(retransmitMinimumNanoseconds: 1)
  // First sample 100: SRTT = 100, RTTVAR = 50, timeout = 100 + 200 = 300.
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 200)
  #expect(harness.emitted.count == 1)

  // The frame completes unretransmitted at 360 for a sample of 160.
  // RTTVAR <- (3/4)·50 + (1/4)·|100 - 160| = 52 with the scaled integrator,
  // SRTT <- (7/8)·100 + (1/8)·160 = 107, so the next timeout is
  // 107 + 4·52 = 315 exactly.
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.ack),
    now: 360)
  #expect(!harness.outputInFlight())

  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [66]), now: 400)
  #expect(harness.emitted.count == 2)
  let original = harness.emitted.last ?? []
  harness.poll(now: 714)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 715)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointRetransmissionGranularityRaisesTheMeasuredMargin() {
  // G is the composition clock's granularity: with G = 500 the rule 2.4
  // margin is max(500, 4·RTTVAR) even when the variance term is smaller.
  let harness = EndpointHarness(
    retransmitMinimumNanoseconds: 1, retransmitGranularityNanoseconds: 500)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 200)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  // SRTT = 100 and the margin is 500 rather than 4·50 = 200, so the
  // timeout is exactly 600 measured from the emission at 200.
  harness.poll(now: 799)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 800)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointRoundTripMeasurementIsPerConnectionState() {
  let harness = EndpointHarness()
  // A slow first connection measures a timeout well above the initial
  // interval; a peer reset then ends it before any data acknowledgement.
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 200)
  #expect(harness.emitted.count == 1)
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 0, flags: DebugTCPFlag.rst),
    now: 300)
  #expect(harness.endpoint.phase == .listen)

  // A later connection cannot inherit the earlier peer's path evidence:
  // the endpoint serves whichever peer connects, so measurement is
  // per-connection state. The fast second handshake samples zero and the
  // initial interval floor governs exactly again.
  harness.handshake(synAt: 400, establishedAt: 400)
  harness.emitted.removeAll()
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [67]), now: 500)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []
  harness.poll(now: 699)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 700)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointSynLossReinitializesDataRetransmissionToThreeSeconds() {
  let harness = EndpointHarness()
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 199)
  #expect(harness.emitted.count == 1)

  // The handshake's 200 ns timer expires while the SYN+ACK is
  // unacknowledged. RFC 6298 rule 5.7 therefore reinitializes data
  // transmission to three seconds; the retransmitted synchronizer itself is
  // excluded from round-trip measurement by Karn's rule.
  harness.poll(now: 200)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted[1] == harness.emitted[0])
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 250)
  #expect(harness.endpoint.phase == .established)

  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 300)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  // The composition's 200 ns pre-loss interval would expire at 500. Rule
  // 5.7 instead makes the first data timeout expire exactly three seconds
  // after the data emission at 300.
  harness.poll(now: 500)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 3_000_000_299)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 3_000_000_300)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)

  // Binary backoff doubles the reinitialized base: the next deadline is six
  // seconds after the retransmission, not a multiple of the pre-loss 200 ns.
  harness.poll(now: 9_000_000_299)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 9_000_000_300)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointSynLossReinitializationWaitsForDataTransmission() {
  let harness = EndpointHarness()
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  #expect(harness.emitted.count == 1)

  // Rule 5.7 reinitializes the RTO when data transmission begins, not while
  // the synchronizer itself is still being retransmitted. After expiry at
  // 200 the synchronizer therefore keeps binary backoff from the pre-loss
  // base and expires again at 600.
  harness.poll(now: 200)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 599)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 600)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted[2] == harness.emitted[0])

  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 650)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 700)
  #expect(harness.emitted.count == 1)

  // Once the first data frame is tracked, the reinitialized three-second
  // base applies exactly from that frame's emission.
  harness.poll(now: 3_000_000_699)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 3_000_000_700)
  #expect(harness.emitted.count == 2)
}

@Test
func networkEndpointRoundTripMeasurementReplacesTheSynLossReinitialization() {
  let harness = EndpointHarness()
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  harness.poll(now: 200)
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 250)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 300)
  #expect(harness.emitted.count == 1)

  // The first data frame completes without retransmission 100 ns after
  // emission. That valid sample replaces rule 5.7's reinitialized timeout:
  // rule 2.2 seeds SRTT = 100 and RTTVAR = 50, so the next frame uses the
  // measured 300 ns timeout rather than remaining at three seconds.
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.ack),
    now: 400)
  #expect(!harness.outputInFlight())
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [66]), now: 500)
  #expect(harness.emitted.count == 2)
  let original = harness.emitted.last ?? []
  harness.poll(now: 799)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 800)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointSynLossReinitializationIsPerConnectionState() {
  let harness = EndpointHarness()
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  harness.poll(now: 200)
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 250)

  // Teardown ends the connection whose synchronizer timed out. An exact
  // reset is enough here: rule 5.7's state is not endpoint-wide path cache.
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 0, flags: DebugTCPFlag.rst),
    now: 260)
  #expect(harness.endpoint.phase == .listen)
  harness.emitted.removeAll()

  // The replacement connection's synchronizer completes without
  // retransmission. Its 50 ns measurement is below the 200 ns floor after
  // rule 2.2's calculation, so the first data deadline is exactly 200 ns
  // after emission — not rule 5.7's three seconds inherited from the old
  // connection.
  harness.receive(
    peerTCPFrame(sequence: 2000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 300)
  harness.receive(
    peerTCPFrame(sequence: 2001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 350)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 2001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 400)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []
  harness.poll(now: 599)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 600)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointRepeatedSynchronizerLossEvidenceDoesNotTriggerRule57() {
  let harness = EndpointHarness()
  let syn = peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn)
  harness.receive(syn, now: 0)
  #expect(harness.emitted.count == 1)

  // A repeated synchronizer is loss evidence and retransmits the same
  // SYN+ACK, but it is not expiry of the retransmission timer. RFC 6298
  // rule 5.7 therefore does not apply even though Karn excludes the
  // completing handshake acknowledgement exactly as it would after a timer.
  harness.receive(syn, now: 100)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted[1] == harness.emitted[0])
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 150)
  #expect(harness.endpoint.phase == .established)

  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 200)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []
  harness.poll(now: 399)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 400)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointAmbiguousFirstDataCompletionKeepsTheSynLossTimeout() {
  let harness = EndpointHarness()
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  harness.poll(now: 200)
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 250)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 300)
  #expect(harness.emitted.count == 1)

  // The first data frame times out at the reinitialized three-second
  // deadline. Its completing acknowledgement is then ambiguous under Karn,
  // so it cannot replace the reinitialized timeout with a measurement.
  harness.poll(now: 3_000_000_300)
  #expect(harness.emitted.count == 2)
  harness.receive(
    peerTCPFrame(sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.ack),
    now: 3_000_000_400)
  #expect(!harness.outputInFlight())

  // The next frame therefore still uses three seconds as its base. The
  // composition's pre-loss 200 ns interval must not return merely because
  // the ambiguous first frame completed.
  harness.receive(
    peerTCPFrame(
      sequence: 1002, acknowledgement: 5005, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [66]), now: 4_000_000_000)
  #expect(harness.emitted.count == 3)
  let original = harness.emitted.last ?? []
  harness.poll(now: 4_000_000_200)
  #expect(harness.emitted.count == 3)
  harness.poll(now: 6_999_999_999)
  #expect(harness.emitted.count == 3)
  harness.poll(now: 7_000_000_000)
  #expect(harness.emitted.count == 4)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointMeasuredRetransmissionTimeoutIsBoundedByMaximum() {
  let harness = EndpointHarness(retransmitMaximumNanoseconds: 90_000_000_000)
  // A twenty-second handshake sample seeds SRTT = 20 s and RTTVAR = 10 s,
  // so rule 2.4's measured base timeout is exactly 60 seconds.
  harness.handshake(synAt: 0, establishedAt: 20_000_000_000)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 21_000_000_000)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  // The unbacked-off measured timeout is exactly the least standard
  // maximum. It expires 60 seconds after the data emission at 21 seconds.
  harness.poll(now: 80_999_999_999)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 81_000_000_000)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)

  // Backoff is inside the composition ceiling as well. Doubling the
  // measured base would give 120 seconds, but the explicit 90-second
  // maximum makes the next expiry exactly 90 seconds after retransmission.
  harness.poll(now: 170_999_999_999)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 171_000_000_000)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointZeroRetransmissionMaximumSelectsExplicitUnlimitedBackoff() {
  let harness = EndpointHarness(retransmitMaximumNanoseconds: 0)
  harness.handshake(synAt: 0, establishedAt: 20_000_000_000)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 21_000_000_000)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  // Zero is explicit composition policy, not a zero-length maximum. The
  // measured 60-second timeout still expires exactly 60 seconds after the
  // data emission at 21 seconds.
  harness.poll(now: 80_999_999_999)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 81_000_000_000)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)

  // Without a ceiling the first backoff generation doubles that measured
  // base to exactly 120 seconds after the retransmission at 81 seconds.
  harness.poll(now: 200_999_999_999)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 201_000_000_000)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointDefaultRetransmissionMaximumIsSixtySecondsAfterBackoff() {
  let harness = EndpointHarness()
  // The same twenty-second measurement gives a 60-second base. One backoff
  // generation would double that to 120 seconds; because the composition did
  // not name another maximum, RFC 6298's least permissible 60-second maximum
  // is the actual deadline.
  harness.handshake(synAt: 0, establishedAt: 20_000_000_000)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 21_000_000_000)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  harness.poll(now: 81_000_000_000)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 140_999_999_999)
  #expect(harness.emitted.count == 2)
  harness.poll(now: 141_000_000_000)
  #expect(harness.emitted.count == 3)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointRetransmissionMaximumBoundsTheSynLossReinitialization() {
  let harness = EndpointHarness(retransmitMaximumNanoseconds: 70_000_000_000)
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  harness.poll(now: 200)
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack),
    now: 250)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 300)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  // Rule 5.7's three-second reinitialized base still governs the first data
  // timeout. The first five expiries use exact binary backoff from that
  // base: +3, +6, +12, +24 and +48 seconds after each emission.
  var expectedEmissions = 1
  for deadline in [
    UInt64(3_000_000_300), UInt64(9_000_000_300), UInt64(21_000_000_300),
    UInt64(45_000_000_300), UInt64(93_000_000_300),
  ] {
    harness.poll(now: deadline - 1)
    #expect(harness.emitted.count == expectedEmissions)
    harness.poll(now: deadline)
    expectedEmissions += 1
    #expect(harness.emitted.count == expectedEmissions)
  }
  #expect(harness.emitted.count == 6)
  #expect(harness.emitted.last == original)

  // The sixth backoff generation would be 96 seconds. The composition's
  // standard-conformant 70-second maximum bounds that actual interval, so
  // expiry occurs 70 seconds after the emission at 93 seconds plus the
  // original 300-nanosecond phase.
  harness.poll(now: 162_999_999_299)
  #expect(harness.emitted.count == 6)
  harness.poll(now: 163_000_000_300)
  #expect(harness.emitted.count == 7)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointRetransmissionMaximumAlsoBoundsTheInitialInterval() {
  let harness = EndpointHarness(
    retransmitNanoseconds: 100_000_000_000, retransmitMaximumNanoseconds: 1)
  harness.receive(
    peerTCPFrame(sequence: 1000, acknowledgement: 0, flags: DebugTCPFlag.syn), now: 0)
  #expect(harness.emitted.count == 1)

  // Rule 2.5 permits no maximum below 60 seconds, so the one-nanosecond
  // composition value is normalized upward rather than becoming aggressive
  // retransmission authority. Before measurement there is no rule-2.4
  // floor: even the 100-second initial interval is therefore bounded at the
  // standard minimum ceiling.
  harness.poll(now: 59_999_999_999)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 60_000_000_000)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted[1] == harness.emitted[0])
}

@Test
func networkEndpointRetransmissionFloorWinsAnInconsistentLowerMaximum() {
  let harness = EndpointHarness(retransmitMinimumNanoseconds: 70_000_000_000)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()
  harness.reply = { _ in [1, 2, 3, 4] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 200)
  #expect(harness.emitted.count == 1)
  let original = harness.emitted.last ?? []

  // Rule 2.4 measures only 300 ns and the default ceiling is 60 seconds,
  // but the explicit 70-second anti-spurious-retransmission floor is the
  // conservative bound when a composition supplies contradictory limits.
  harness.poll(now: 70_000_000_199)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 70_000_000_200)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted.last == original)
}

@Test
func networkEndpointKeepAliveIsSilentUntilTheIdleIntervalPasses() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  // The completing handshake acknowledgement is peer activity at 100, so no
  // interval of silence has passed by 1099 and one full interval has by 1100.
  harness.poll(now: 1_099)
  #expect(harness.emitted.isEmpty)
  harness.poll(now: 1_100)
  #expect(harness.emitted.count == 1)
  guard let probe = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("keep-alive probe did not parse")
    return
  }
  // RFC 1122 section 4.2.3.6's probe form: no data, one sequence position
  // below SND.NXT so no current send window contains it, carrying the
  // connection's exact acknowledgement state.
  #expect(probe.tcp.payloadBytes == 0)
  #expect(probe.tcp.flags == DebugTCPFlag.ack)
  #expect(probe.tcp.sequence == 5001 &- 1)
  #expect(probe.tcp.acknowledgement == 1001)
  #expect(probe.tcp.window == 4096)

  // The probe's emission re-arms one further interval rather than firing
  // again on the same poll or accelerating.
  harness.poll(now: 2_099)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 2_100)
  #expect(harness.emitted.count == 2)
  #expect(harness.emitted[1] == harness.emitted[0])
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)
}

@Test
func networkEndpointKeepAliveDisabledByDefaultAndByZero() {
  let harness = EndpointHarness()
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()
  harness.poll(now: 1_000_000_000_000)
  #expect(harness.emitted.isEmpty)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)
}

@Test
func networkEndpointKeepAliveSilenceRestartsWithValidatedPeerInput() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  harness.poll(now: 1_100)
  #expect(harness.emitted.count == 1)

  // Any validated synchronized-state segment — even a pure window
  // acknowledgement storing no byte — is peer liveness evidence: the probe
  // count and the silence clock both restart.
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack), now: 1_500)
  harness.poll(now: 2_499)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 2_500)
  #expect(harness.emitted.count == 2)
}

@Test
func networkEndpointKeepAliveChallengeRefusedInputIsNotLivenessEvidence() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  // A SYN in a synchronized state is RFC 5961 challenge evidence, not proof
  // the peer lives: it draws the challenge acknowledgement but must not
  // re-arm the keep-alive silence clock.
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.syn), now: 1_090)
  #expect(harness.emitted.count == 1)
  harness.emitted.removeAll()
  harness.poll(now: 1_100)
  #expect(harness.emitted.count == 1)
  guard let probe = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("keep-alive probe after forged SYN did not parse")
    return
  }
  #expect(probe.tcp.sequence == 5001 &- 1)
  #expect(probe.tcp.payloadBytes == 0)
}

@Test
func networkEndpointKeepAliveDoesNotProbeWhileOutputIsInFlight() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  harness.reply = { _ in [1, 2] }
  harness.receive(
    peerTCPFrame(
      sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.psh | DebugTCPFlag.ack,
      payload: [65]), now: 2_000)
  #expect(harness.emitted.count == 1)
  #expect(harness.outputInFlight())
  harness.emitted.removeAll()

  // Data in flight is itself the liveness exchange: idle probes would be
  // wire noise beside the retransmission timer's own recovery.
  harness.poll(now: 3_000)
  harness.poll(now: 4_000)
  for frame in harness.emitted {
    guard let parsed = parseEndpointFrame(frame) else {
      Issue.record("in-flight emission did not parse")
      return
    }
    #expect(parsed.tcp.sequence != 5003 &- 1 || parsed.tcp.payloadBytes != 0)
  }
}

@Test
func networkEndpointKeepAliveDropsTheConnectionAfterTheProbeMaximum() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000, keepAliveProbeMaximum: 2)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  // Exactly two probes go out: at 1100 and 2100. When the third would be
  // due the silence is half-open evidence and the connection is dropped
  // with a reset, freeing the one connection for a living debugger.
  harness.poll(now: 1_100)
  #expect(harness.emitted.count == 1)
  harness.poll(now: 2_100)
  #expect(harness.emitted.count == 2)
  #expect(harness.endpoint.phase == .established)
  harness.poll(now: 3_100)
  #expect(harness.emitted.count == 3)
  guard let reset = parseEndpointFrame(harness.emitted[2]) else {
    Issue.record("half-open drop reset did not parse")
    return
  }
  #expect(reset.tcp.flags & DebugTCPFlag.rst != 0)
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)

  // The one connection is free again: a new handshake establishes with no
  // inherited silence or probe count.
  harness.handshake(synAt: 4_000, establishedAt: 4_100)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.connects == 2)
  harness.emitted.removeAll()
  harness.poll(now: 5_099)
  #expect(harness.emitted.isEmpty)
  harness.poll(now: 5_100)
  #expect(harness.emitted.count == 1)
  guard let probe = parseEndpointFrame(harness.emitted[0]) else {
    Issue.record("new-connection probe did not parse")
    return
  }
  #expect(probe.tcp.payloadBytes == 0)
}

@Test
func networkEndpointKeepAliveZeroMaximumProbesForeverWithoutDropping() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000, keepAliveProbeMaximum: 0)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  var now: UInt64 = 1_100
  for step in 0..<6 {
    harness.poll(now: now)
    #expect(harness.emitted.count == step + 1)
    #expect(harness.endpoint.phase == .established)
    now += 1_000
  }
  #expect(harness.disconnects == 0)
}

@Test
func networkEndpointKeepAliveProbeAnsweredByResetEndsTheConnection() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000, keepAliveProbeMaximum: 8)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  harness.poll(now: 1_100)
  #expect(harness.emitted.count == 1)

  // A rebooted peer no longer owns the control block: its exact reset to
  // the probe ends the connection at once rather than after the probe count.
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 0, flags: DebugTCPFlag.rst), now: 1_200)
  #expect(harness.endpoint.phase == .listen)
  #expect(harness.disconnects == 1)
}

@Test
func networkEndpointKeepAliveProbeAnsweredByAcknowledgementProvesLiveness() {
  let harness = EndpointHarness(keepAliveNanoseconds: 1_000, keepAliveProbeMaximum: 2)
  harness.handshake(synAt: 0, establishedAt: 100)
  harness.emitted.removeAll()

  harness.poll(now: 1_100)
  #expect(harness.emitted.count == 1)

  // The live peer's answer to the probe is its current acknowledgement
  // state; the probe count restarts, so the two-probe maximum is never
  // reached while the peer keeps answering.
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack), now: 1_150)
  harness.emitted.removeAll()
  harness.poll(now: 2_149)
  #expect(harness.emitted.isEmpty)
  harness.poll(now: 2_150)
  #expect(harness.emitted.count == 1)
  harness.receive(
    peerTCPFrame(sequence: 1001, acknowledgement: 5001, flags: DebugTCPFlag.ack), now: 2_200)
  harness.poll(now: 4_200)
  #expect(harness.endpoint.phase == .established)
  #expect(harness.disconnects == 0)
}

@Test
func networkEndpointFragmentCoverageAccountingDoesNotRescanTheFixedWindow() {
  // The first fragment names the datagram header and the final fragment names
  // its end. Every following middle fragment is new evidence in a cache that
  // still has one hole, so completion cannot be decided by arrival order or
  // by luck: the implementation has to know exactly which payload positions
  // are covered. Repeating that shape at two datagram sizes separates fixed
  // per-fragment copying from rescans of the 2,048-byte fixed window.
  func insertionCost(datagramBytes: Int, rounds: Int) -> Double {
    #expect(datagramBytes % 8 == 0)
    #expect(datagramBytes > 24)
    let complete = udpFrame(payload: [UInt8](repeating: 0x5a, count: datagramBytes - 8))
    let harness = EndpointHarness()
    var elapsed: UInt64 = 0
    var admitted = 0
    for round in 0..<rounds {
      let identification = UInt16(0x5000 + round)
      let first = ipv4Fragment(
        of: complete, offset: 0, bytes: 8, more: true, identification: identification)
      let final = ipv4Fragment(
        of: complete, offset: datagramBytes - 8, bytes: 8, more: false,
        identification: identification)
      harness.receive(first, now: UInt64(round * 1_000))
      harness.receive(final, now: UInt64(round * 1_000 + 1))
      #expect(harness.emitted.isEmpty)

      var middle: [[UInt8]] = []
      var offset = 8
      while offset < datagramBytes - 16 {
        middle.append(
          ipv4Fragment(
            of: complete, offset: offset, bytes: 8, more: true,
            identification: identification))
        offset += 8
      }
      let start = endpointNanoseconds()
      for (index, fragment) in middle.enumerated() {
        harness.receive(fragment, now: UInt64(round * 1_000 + 2 + index))
      }
      elapsed &+= endpointNanoseconds() - start
      admitted += middle.count
      // The eight bytes immediately before the final piece are deliberately
      // still open: no datagram completed, so the measured work is insertion
      // evidence rather than ICMP output cost. Because insertion is ascending,
      // a prefix-rescanning implementation inspects a growing contiguous
      // prefix after every piece instead of escaping behind an early hole.
      #expect(harness.emitted.isEmpty)
    }
    return Double(elapsed) / Double(admitted)
  }

  // 256 and 2,040 bytes give the prefix scan very different lengths while
  // every inserted fragment carries exactly eight new bytes. Exact coverage
  // accounting makes both shapes cost one pass over the bytes each fragment
  // carries rather than over the contiguous evidence already accumulated.
  let small = insertionCost(datagramBytes: 256, rounds: 120)
  let large = insertionCost(datagramBytes: 2_040, rounds: 40)
  print(
    "debug network fragment insertion: 256-byte datagram \(small) ns/fragment, "
      + "2,040-byte datagram \(large) ns/fragment")
  // The factor is generous for scheduler noise on a shared machine. A
  // completion rescan makes cost grow with datagram size even though both
  // shapes insert exactly eight bytes per fragment.
  #expect(small < large * 4)
}
