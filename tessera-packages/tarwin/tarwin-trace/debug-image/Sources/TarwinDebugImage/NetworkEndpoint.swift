// §28.5 polled network endpoint for the kernel debugger. While the machine is
// stopped this endpoint speaks enough Ethernet/IPv4/TCP to carry the GDB byte
// stream: one fixed listening port, one connection, no allocation, one data
// segment in flight, bounded retransmission and canonical refusal of wire
// forms the endpoint did not negotiate. The network stack of the stopped
// kernel is never touched.

public struct DebugNetworkConfiguration: Sendable, Equatable {
  /// The endpoint's only station identity. It must be a nonzero unicast MAC
  /// and unicast IPv4 address and `port` must be nonzero; a composition that
  /// cannot prove those facts has no usable debug socket. The endpoint then
  /// fails closed by ignoring wire input rather than answering with a forged
  /// or ambiguous identity.
  public let localMAC: DebugMacAddress
  public let localIPv4: UInt32
  public let port: UInt16
  /// The connection's initial sequence number. The composition supplies it;
  /// the endpoint does not pretend a fixed value is random.
  public let initialSequence: UInt32
  public let retransmitNanoseconds: UInt64

  public init(
    localMAC: DebugMacAddress, localIPv4: UInt32, port: UInt16,
    initialSequence: UInt32, retransmitNanoseconds: UInt64 = 200_000_000
  ) {
    self.localMAC = localMAC
    self.localIPv4 = localIPv4
    self.port = port
    self.initialSequence = initialSequence
    self.retransmitNanoseconds = retransmitNanoseconds
  }
}

public enum DebugNetworkPhase: UInt8, Sendable, Equatable {
  case listen
  case synReceived
  case established
  /// The peer's FIN was acknowledged; the last debugger bytes still drain
  /// before this endpoint's FIN.
  case closeWait
  /// This endpoint's FIN is in flight.
  case lastAck
}

private enum DebugTCPAcknowledgementState: UInt8 {
  case duplicate
  case complete
  case invalid
}

/// TCP sequence ordering modulo 2^32. `left` is after `right` when their
/// wrapping distance is positive and inside the half-range TCP can order.
private func debugTCPSequenceAfter(_ left: UInt32, _ right: UInt32) -> Bool {
  let distance = left &- right
  return distance != 0 && distance < 0x8000_0000
}

/// A source Ethernet address is station evidence only when it is nonzero and
/// not a group address. The integer spelling's first wire byte is bits 40–47.
private func debugNetworkUnicastMAC(_ address: DebugMacAddress) -> Bool {
  address != 0 && address & (UInt64(1) << 40) == 0
}

/// The endpoint has no DHCP, loopback or multicast semantics. Without a
/// netmask it cannot know a subnet broadcast address, but the zero,
/// loopback, multicast, broadcast and reserved ranges are never unicast peer
/// evidence on this wire.
private func debugNetworkUnicastIPv4(_ address: UInt32) -> Bool {
  let first = address >> 24
  return first != 0 && first != 127 && first < 224
}

/// The one-connection TCP endpoint. It is deliberately stop-and-wait: a
/// debugger exchange is synchronous, and keeping exactly one sequence-consuming
/// segment in fixed storage makes loss recovery exact without a reassembly or
/// retransmission heap. Input larger than the bounded frame is dropped before
/// parsing; output larger than the stream buffer resets the connection rather
/// than truncating a debugger reply.
public struct DebugNetworkEndpoint: ~Copyable {
  public let configuration: DebugNetworkConfiguration
  public private(set) var phase: DebugNetworkPhase = .listen

  private var peerMAC: DebugMacAddress = 0
  private var peerIPv4: UInt32 = 0
  private var peerPort: UInt16 = 0
  private var peerNext: UInt32 = 0
  private var localNext: UInt32 = 0
  private var maximumSegmentBytes: UInt64 = 536
  private var acknowledgementPending = false
  private var finPending = false
  private var disconnectReported = false

  private var inFlightFrame = InlineArray<1514, UInt8>(repeating: 0)
  private var inFlightFrameBytes: UInt64 = 0
  private var inFlightStart: UInt32 = 0
  private var inFlightEnd: UInt32 = 0
  private var inFlightAt: UInt64 = 0
  private var inFlightRetries: UInt64 = 0
  private var hasInFlight = false

  private static let maximumFrameBytes: UInt64 = 1514
  private static let tcpHeaderAndIPv4AndEthernetBytes: UInt64 = 14 + 20 + 20
  private static let maximumRetries: UInt64 = 8
  private static let receiveWindow: UInt16 = 4096

  public init(configuration: DebugNetworkConfiguration) {
    self.configuration = configuration
  }

  public var connected: Bool {
    phase == .established || phase == .closeWait || phase == .lastAck
  }

  /// Forget any connection or half-finished handshake without emitting another
  /// frame. The device composition uses this when the polled NIC itself has
  /// failed: no TCP reset can be trusted to reach the peer, and keeping local
  /// sequence state would make a later connection inherit a broken byte stream.
  /// Retransmission storage is erased with the connection state.
  public mutating func discardConnection() {
    resetState()
  }

  /// True while a sequence-consuming TCP segment waits for its ACK.
  public var outputInFlight: Bool { hasInFlight }

  /// Receive one Ethernet frame. `connect` runs exactly when the TCP handshake
  /// establishes, before any byte of that connection is delivered; its false
  /// answer resets the TCP connection. `disconnect` runs when an established
  /// connection is reset or the peer closes it. `receiveByte` is invoked in
  /// TCP order and writes debugger replies into `stream` through its own
  /// closure. `emitFrame(length, byte)` synchronously publishes one frame.
  public mutating func receiveFrame(
    length: UInt64,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    connect: () -> Bool,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard configurationUsable, length <= Self.maximumFrameBytes,
      let ethernet = parseDebugEthernetFrame(length: length, byte: byte)
    else { return }
    guard ethernet.destination == configuration.localMAC
      || (ethernet.etherType == DebugEtherType.arp && isBroadcast(ethernet.destination))
    else { return }

    if ethernet.etherType == DebugEtherType.arp {
      receiveArp(ethernet: ethernet, byte: byte, emitFrame: emitFrame)
      return
    }
    receiveIPv4(
      ethernet: ethernet, byte: byte, now: now, stream: &stream,
      connect: connect, disconnect: disconnect, receiveByte: receiveByte,
      emitFrame: emitFrame)
  }

  /// Retransmit the one unacknowledged segment when its deadline passes and
  /// drain output that became available outside a receive call (for example
  /// an asynchronous stop reply). Exceeding the bounded retry count resets the
  /// connection; silence must never leave a half-usable debugger stream.
  public mutating func poll(
    now: UInt64,
    stream: inout DebugOutputBuffer,
    disconnect: () -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    // Output can also be produced between receives (notably by an
    // asynchronous stop reply). The same no-truncation rule applies there.
    if stream.overflowed {
      if connected { reportDisconnect(disconnect) }
      stream.removeAll()
      sendReset(emitFrame: emitFrame)
      return
    }
    if hasInFlight, now &- inFlightAt >= configuration.retransmitNanoseconds {
      guard inFlightRetries < Self.maximumRetries else {
        if connected { reportDisconnect(disconnect) }
        stream.removeAll()
        sendReset(emitFrame: emitFrame)
        return
      }
      inFlightRetries += 1
      inFlightAt = now
      emitStoredFrame(emitFrame: emitFrame)
    }
    drainOutput(now: now, stream: &stream, emitFrame: emitFrame)
  }

  /// Close the debugger's side after the byte pump detached. Already queued
  /// output is still delivered first; the FIN consumes sequence only after
  /// those bytes are in flight and acknowledged as TCP requires.
  public mutating func close(
    now: UInt64,
    stream: inout DebugOutputBuffer,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    switch phase {
    case .established, .closeWait:
      // Detach does not make an overlarge partially written reply valid.
      if stream.overflowed {
        stream.removeAll()
        sendReset(emitFrame: emitFrame)
      } else {
        finPending = true
        drainOutput(now: now, stream: &stream, emitFrame: emitFrame)
      }
    case .synReceived:
      resetState()
    case .listen, .lastAck:
      break
    }
  }

  private var configurationUsable: Bool {
    debugNetworkUnicastMAC(configuration.localMAC)
      && debugNetworkUnicastIPv4(configuration.localIPv4)
      && configuration.port != 0
  }

  private func isBroadcast(_ address: DebugMacAddress) -> Bool {
    address & 0xffff_ffff_ffff == 0xffff_ffff_ffff
  }

  private mutating func resetState() {
    eraseInFlightFrame()
    phase = .listen
    peerMAC = 0
    peerIPv4 = 0
    peerPort = 0
    peerNext = 0
    localNext = 0
    maximumSegmentBytes = 536
    acknowledgementPending = false
    finPending = false
    disconnectReported = false
    hasInFlight = false
    inFlightFrameBytes = 0
    inFlightStart = 0
    inFlightEnd = 0
    inFlightAt = 0
    inFlightRetries = 0
  }

  private mutating func receiveArp(
    ethernet: DebugEthernetFrame,
    byte: (UInt64) -> UInt8,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard let arp = parseDebugArpPacket(length: ethernet.payloadBytes, byte: {
      byte(ethernet.payloadOffset + $0)
    }), arp.operation == .request, arp.targetIPv4 == configuration.localIPv4,
      arp.senderMAC == ethernet.source,
      arp.senderMAC != configuration.localMAC, arp.senderIPv4 != configuration.localIPv4,
      debugNetworkUnicastMAC(arp.senderMAC), debugNetworkUnicastIPv4(arp.senderIPv4)
    else { return }

    var frame = InlineArray<60, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: arp.senderMAC, source: configuration.localMAC,
      etherType: DebugEtherType.arp
    ) { frame[Int($0)] = $1 }
    writeDebugArpPacket(
      operation: .reply, senderMAC: configuration.localMAC,
      senderIPv4: configuration.localIPv4, targetMAC: arp.senderMAC,
      targetIPv4: arp.senderIPv4
    ) { frame[Int($0) + 14] = $1 }
    // Ethernet pads a short ARP frame to the medium's 60-byte minimum before
    // the FCS. Emitting the padding here keeps the polled NIC writer free of
    // implicit frame-size policy.
    emitFrame(60) { frame[Int($0)] }
  }

  private mutating func receiveIPv4(
    ethernet: DebugEthernetFrame,
    byte: (UInt64) -> UInt8,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    connect: () -> Bool,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard ethernet.destination == configuration.localMAC,
      ethernet.source != configuration.localMAC,
      debugNetworkUnicastMAC(ethernet.source),
      let ipv4 = parseDebugIPv4Packet(length: ethernet.payloadBytes, byte: {
        byte(ethernet.payloadOffset + $0)
      }), ipv4.proto == 6, ipv4.destination == configuration.localIPv4,
      ipv4.source != configuration.localIPv4,
      debugNetworkUnicastIPv4(ipv4.source),
      let tcp = parseDebugTCPSegment(
        length: ipv4.payloadBytes, source: ipv4.source, destination: ipv4.destination,
        byte: { byte(ethernet.payloadOffset + ipv4.payloadOffset + $0) }),
      tcp.destinationPort == configuration.port, tcp.sourcePort != 0
    else { return }

    let tcpBase = ethernet.payloadOffset + ipv4.payloadOffset
    guard let options = inspectTCPOptions(
      tcp, byte: byte, base: tcpBase, syn: tcp.flags & DebugTCPFlag.syn != 0)
    else { return }

    switch phase {
    case .listen:
      receiveListen(
        tcp, optionsMSS: options, ethernet: ethernet, ipv4: ipv4, now: now,
        emitFrame: emitFrame)
    case .synReceived:
      receiveSynReceived(
        tcp, frameByte: byte, tcpBase: tcpBase, ethernet: ethernet, ipv4: ipv4, now: now, stream: &stream,
        connect: connect, disconnect: disconnect, receiveByte: receiveByte,
        emitFrame: emitFrame)
    case .established, .closeWait, .lastAck:
      guard ethernet.source == peerMAC, ipv4.source == peerIPv4 else { return }
      receiveEstablished(
        tcp, frameByte: byte, tcpBase: tcpBase, now: now, stream: &stream, disconnect: disconnect,
        receiveByte: receiveByte, emitFrame: emitFrame)
    }
  }

  /// Parse TCP options far enough to know what was negotiated. Offered
  /// options in a SYN are not interpreted unless this endpoint uses them
  /// (MSS); because the SYN+ACK carries no options, timestamp, window-scale,
  /// SACK and every other extension is absent for the connection's life.
  /// Their later use is therefore refused here instead of being half-read.
  private func inspectTCPOptions(
    _ tcp: DebugTCPSegment, byte: (UInt64) -> UInt8, base: UInt64, syn: Bool
  ) -> UInt64? {
    var mss: UInt64 = 536
    var offset: UInt64 = DebugNetworkLayout.tcpHeaderBytes
    while offset < tcp.headerBytes {
      let kind = byte(base + offset)
      if kind == 0 {
        // End-of-options padding is zero. Nonzero bytes are not canonical
        // padding and may hide an option the endpoint did not parse.
        var rest = offset + 1
        while rest < tcp.headerBytes {
          guard byte(base + rest) == 0 else { return nil }
          rest += 1
        }
        return mss
      }
      if kind == 1 {
        offset += 1
        continue
      }
      guard offset + 1 < tcp.headerBytes else { return nil }
      let length = UInt64(byte(base + offset + 1))
      guard length >= 2, offset + length <= tcp.headerBytes else { return nil }
      if kind == 2 {
        // MSS is meaningful only as a well-formed nonzero SYN offer.
        guard syn, length == 4 else { return nil }
        let offered = UInt64(byte(base + offset + 2)) << 8 | UInt64(byte(base + offset + 3))
        guard offered != 0 else { return nil }
        mss = min(offered, Self.maximumFrameBytes - Self.tcpHeaderAndIPv4AndEthernetBytes)
      } else if !syn {
        return nil
      }
      offset += length
    }
    return mss
  }

  private mutating func receiveListen(
    _ tcp: DebugTCPSegment,
    optionsMSS: UInt64,
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    // A listener answers exactly a plain SYN. ACK-bearing or data-bearing
    // synchronizers are not the narrow debug server socket.
    guard tcp.flags == DebugTCPFlag.syn, tcp.payloadBytes == 0 else { return }
    peerMAC = ethernet.source
    peerIPv4 = ipv4.source
    peerPort = tcp.sourcePort
    peerNext = tcp.sequence &+ 1
    localNext = configuration.initialSequence
    maximumSegmentBytes = max(1, optionsMSS)
    acknowledgementPending = false
    finPending = false
    disconnectReported = false
    phase = .synReceived
    sendTrackedControl(
      flags: DebugTCPFlag.syn | DebugTCPFlag.ack, sequenceBytes: 1,
      now: now, emitFrame: emitFrame)
  }

  private mutating func receiveSynReceived(
    _ tcp: DebugTCPSegment,
    frameByte: (UInt64) -> UInt8,
    tcpBase: UInt64,
    ethernet: DebugEthernetFrame,
    ipv4: DebugIPv4Packet,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    connect: () -> Bool,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard ethernet.source == peerMAC, ipv4.source == peerIPv4,
      tcp.sourcePort == peerPort
    else { return }

    // A repeated plain SYN is answered by retransmitting the same SYN+ACK.
    // Every other SYN-bearing segment is handshake damage: this narrow server
    // does not implement simultaneous open or late SYN reuse.
    if tcp.flags & DebugTCPFlag.syn != 0 {
      if tcp.flags == DebugTCPFlag.syn, tcp.payloadBytes == 0,
        tcp.sequence &+ 1 == peerNext, hasInFlight
      {
        emitStoredFrame(emitFrame: emitFrame)
      }
      return
    }
    if tcp.flags & DebugTCPFlag.rst != 0 {
      if tcp.sequence == peerNext {
        resetState()
      }
      return
    }
    guard tcp.flags & DebugTCPFlag.ack != 0,
      tcp.sequence == peerNext, tcp.acknowledgement == inFlightEnd
    else { return }

    clearInFlight()
    phase = .established
    guard connect() else {
      phase = .established
      sendReset(emitFrame: emitFrame)
      return
    }
    receiveEstablished(
      tcp, frameByte: frameByte, tcpBase: tcpBase, now: now, stream: &stream, disconnect: disconnect,
      receiveByte: receiveByte, emitFrame: emitFrame)
  }

  private mutating func receiveEstablished(
    _ tcp: DebugTCPSegment,
    frameByte: (UInt64) -> UInt8,
    tcpBase: UInt64,
    now: UInt64,
    stream: inout DebugOutputBuffer,
    disconnect: () -> Void,
    receiveByte: (UInt8, inout DebugOutputBuffer) -> Void,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard tcp.sourcePort == peerPort else { return }
    if tcp.flags & DebugTCPFlag.rst != 0 {
      // A reset is connection evidence only at the exact next input
      // sequence. An in-window but out-of-order reset is wire damage or loss
      // evidence, never proof that the peer has torn down this connection.
      guard tcp.sequence == peerNext else { return }
      if connected { reportDisconnect(disconnect) }
      // TCP never answers a reset with another reset. Whatever output still
      // waited on this connection is undeliverable as a byte stream because
      // earlier bytes may have been lost; a later connection starts clean.
      stream.removeAll()
      resetState()
      return
    }
    // The debug stream never uses urgent data. Ignoring it is a canonical
    // refusal: the peer retransmits without changing what the byte pump sees.
    guard tcp.flags & DebugTCPFlag.urg == 0, tcp.urgent == 0,
      tcp.flags & DebugTCPFlag.syn == 0, tcp.flags & DebugTCPFlag.ack != 0
    else { return }

    let acknowledgementState = tcpAcknowledgementState(tcp.acknowledgement)
    guard acknowledgementState != .invalid else { return }
    if acknowledgementState == .complete {
      clearInFlight()
      if phase == .lastAck {
        // The close completed. The transport was already disconnected when
        // the close began; returning to listen must not report it again.
        resetState()
        return
      }
    }

    var acceptedBytes = false
    if tcp.sequence == peerNext {
      var index: UInt64 = 0
      while index < tcp.payloadBytes {
        receiveByte(frameByte(tcpBase + tcp.payloadOffset + index), &stream)
        index += 1
      }
      if tcp.payloadBytes != 0 {
        peerNext = peerNext &+ UInt32(truncatingIfNeeded: tcp.payloadBytes)
        acceptedBytes = true
      }
      if tcp.flags & DebugTCPFlag.fin != 0 {
        peerNext = peerNext &+ 1
        acceptedBytes = true
        if phase == .established {
          phase = .closeWait
          reportDisconnect(disconnect)
          finPending = true
        }
      }
    }
    if acceptedBytes || tcp.sequence != peerNext || tcp.payloadBytes != 0 {
      acknowledgementPending = true
    }

    if stream.overflowed {
      reportDisconnect(disconnect)
      stream.removeAll()
      sendReset(emitFrame: emitFrame)
      return
    }
    drainOutput(now: now, stream: &stream, emitFrame: emitFrame)
  }


  private mutating func reportDisconnect(_ disconnect: () -> Void) {
    guard !disconnectReported else { return }
    disconnectReported = true
    disconnect()
  }

  /// Classify the peer's cumulative acknowledgement against the one
  /// sequence-consuming segment this endpoint can have outstanding. An ACK
  /// at or before the segment's first sequence number is ordinary duplicate
  /// loss evidence. One inside the segment is impossible for the indivisible
  /// frame that was sent, and one beyond its end acknowledges bytes the peer
  /// was never sent; both are wire damage rather than stream input.
  private func tcpAcknowledgementState(
    _ acknowledgement: UInt32
  ) -> DebugTCPAcknowledgementState {
    if hasInFlight {
      if acknowledgement == inFlightEnd { return .complete }
      if debugTCPSequenceAfter(acknowledgement, inFlightEnd) { return .invalid }
      if debugTCPSequenceAfter(acknowledgement, inFlightStart),
        debugTCPSequenceAfter(inFlightEnd, acknowledgement)
      {
        return .invalid
      }
      return .duplicate
    }
    return debugTCPSequenceAfter(acknowledgement, localNext) ? .invalid : .duplicate
  }

  private mutating func clearInFlight() {
    eraseInFlightFrame()
    hasInFlight = false
    inFlightStart = 0
    inFlightEnd = 0
    inFlightRetries = 0
  }

  private mutating func eraseInFlightFrame() {
    var index: UInt64 = 0
    while index < inFlightFrameBytes {
      inFlightFrame[Int(index)] = 0
      index += 1
    }
    inFlightFrameBytes = 0
  }

  private mutating func sendReset(
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    if peerMAC != 0 {
      sendUntrackedControl(flags: DebugTCPFlag.rst | DebugTCPFlag.ack, emitFrame: emitFrame)
    }
    resetState()
  }

  private mutating func drainOutput(
    now: UInt64,
    stream: inout DebugOutputBuffer,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard !hasInFlight else {
      if acknowledgementPending {
        sendUntrackedControl(flags: DebugTCPFlag.ack, emitFrame: emitFrame)
        acknowledgementPending = false
      }
      return
    }

    if phase == .established || phase == .closeWait, stream.count != 0 {
      let amount = min(stream.count, maximumSegmentBytes)
      sendData(bytes: amount, stream: stream, now: now, emitFrame: emitFrame)
      stream.dropFirst(amount)
      acknowledgementPending = false
      return
    }

    if finPending, stream.count == 0, phase == .closeWait || phase == .established {
      finPending = false
      phase = .lastAck
      sendTrackedControl(
        flags: DebugTCPFlag.fin | DebugTCPFlag.ack, sequenceBytes: 1,
        now: now, emitFrame: emitFrame)
      acknowledgementPending = false
      return
    }

    if acknowledgementPending {
      sendUntrackedControl(flags: DebugTCPFlag.ack, emitFrame: emitFrame)
      acknowledgementPending = false
    }
  }

  private mutating func sendData(
    bytes amount: UInt64,
    stream: borrowing DebugOutputBuffer,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard amount != 0,
      amount <= Self.maximumFrameBytes - Self.tcpHeaderAndIPv4AndEthernetBytes
    else { return }
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeDebugEthernetHeader(
      destination: peerMAC, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    _ = writeDebugTCPHeader(
      sourcePort: configuration.port, destinationPort: peerPort,
      sequence: localNext, acknowledgement: peerNext,
      flags: DebugTCPFlag.psh | DebugTCPFlag.ack, window: Self.receiveWindow,
      source: configuration.localIPv4, destination: peerIPv4,
      payloadBytes: amount, payload: { stream.byte($0) }
    ) { frame[Int($0) + 34] = $1 }
    var index: UInt64 = 0
    while index < amount {
      frame[Int(Self.tcpHeaderAndIPv4AndEthernetBytes + index)] = stream.byte(index)
      index += 1
    }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: peerIPv4, proto: 6,
      identification: 0, timeToLive: 64,
      payloadBytes: DebugNetworkLayout.tcpHeaderBytes + amount
    ) { frame[Int($0) + 14] = $1 }
    let total = max(Self.tcpHeaderAndIPv4AndEthernetBytes + amount, 60)
    inFlightFrame = frame
    inFlightFrameBytes = total
    inFlightStart = localNext
    inFlightEnd = localNext &+ UInt32(truncatingIfNeeded: amount)
    localNext = inFlightEnd
    hasInFlight = true
    inFlightAt = now
    inFlightRetries = 0
    // Emit Ethernet's 60-byte minimum before the FCS; bytes past the IPv4
    // total length are zero padding because the frame storage started zeroed.
    emitFrame(max(total, 60)) { frame[Int($0)] }
  }

  private mutating func sendTrackedControl(
    flags: UInt8,
    sequenceBytes: UInt32,
    now: UInt64,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeControlFrame(flags: flags, frame: &frame)
    let total = max(Self.tcpHeaderAndIPv4AndEthernetBytes, 60)
    inFlightFrame = frame
    inFlightFrameBytes = total
    inFlightStart = localNext
    inFlightEnd = localNext &+ sequenceBytes
    localNext = inFlightEnd
    hasInFlight = true
    inFlightAt = now
    inFlightRetries = 0
    emitFrame(max(total, 60)) { frame[Int($0)] }
  }

  private mutating func sendUntrackedControl(
    flags: UInt8,
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    var frame = InlineArray<1514, UInt8>(repeating: 0)
    writeControlFrame(flags: flags, frame: &frame)
    emitFrame(max(Self.tcpHeaderAndIPv4AndEthernetBytes, 60)) { frame[Int($0)] }
  }

  private func writeControlFrame(flags: UInt8, frame: inout InlineArray<1514, UInt8>) {
    writeDebugEthernetHeader(
      destination: peerMAC, source: configuration.localMAC,
      etherType: DebugEtherType.ipv4
    ) { frame[Int($0)] = $1 }
    _ = writeDebugTCPHeader(
      sourcePort: configuration.port, destinationPort: peerPort,
      sequence: localNext, acknowledgement: peerNext,
      flags: flags, window: Self.receiveWindow,
      source: configuration.localIPv4, destination: peerIPv4,
      payloadBytes: 0, payload: { _ in 0 }
    ) { frame[Int($0) + 34] = $1 }
    _ = writeDebugIPv4Header(
      source: configuration.localIPv4, destination: peerIPv4, proto: 6,
      identification: 0, timeToLive: 64,
      payloadBytes: DebugNetworkLayout.tcpHeaderBytes
    ) { frame[Int($0) + 14] = $1 }
  }

  private mutating func emitStoredFrame(
    emitFrame: (UInt64, (UInt64) -> UInt8) -> Void
  ) {
    guard hasInFlight, inFlightFrameBytes != 0 else { return }
    let frame = inFlightFrame
    emitFrame(inFlightFrameBytes) { frame[Int($0)] }
  }
}
