import FuzzCore
import TVMM

/// What the guest is given, judged frame by frame: a frame is one the link
/// can carry, from the engine's station, and holds either an answer to
/// something the guest sent or bytes a host socket of one of the guest's
/// own flows supplied (VM-048: "nothing reaches the guest that the guest
/// did not ask for").
extension NatSession {
  func judge(_ frame: [UInt8]) {
    require(frame.count <= linkBytes, "frame-longer-than-link")
    guard frame.count >= 14 else {
      require(false, "frame-malformed")
      return
    }
    require(Array(frame[6..<12]) == configuration.gatewayMac, "frame-from-unknown-station")
    let station = Array(frame[0..<6])
    require(station == Self.everyone || heard.contains(station), "frame-to-unknown-station")
    switch natBig16(frame, 12) {
    case 0x0806: judgeResolution(frame)
    case 0x0800: judgeInternet(frame)
    default: require(false, "frame-malformed")
    }
  }

  /// RFC 826: a reply from the station asked about, to the asker.
  private func judgeResolution(_ frame: [UInt8]) {
    guard frame.count >= 42, Array(frame[14..<22]) == [0, 1, 8, 0, 6, 4, 0, 2],
      Array(frame[22..<28]) == configuration.gatewayMac
    else {
      require(false, "frame-malformed")
      return
    }
    let station = natBig32(frame, 28)
    let asker = Array(frame[32..<42])
    if let index = owedResolutions.firstIndex(where: { $0.target == station && $0.asker == asker }) {
      owedResolutions.remove(at: index)
      resolutions += 1
      edge("frame:resolution")
    } else {
      require(false, "resolution-nobody-asked")
    }
  }

  private func judgeInternet(_ frame: [UInt8]) {
    guard let packet = NatPacket(frame: frame), frame[14] == 0x45,
      Int(natBig16(frame, 16)) + 14 == frame.count, frame[22] != 0
    else {
      require(false, "frame-malformed")
      return
    }
    require(natChecksum(frame[14..<34]) == 0, "frame-checksum-wrong")
    require(packet.source != Self.guest, "frame-from-guest-address")
    require(
      packet.destination == Self.guest || packet.destination == 0xffff_ffff,
      "frame-to-foreign-address")
    guard !packet.whole else {
      judgeMessage(packet.proto, packet.source, packet.destination, Array(packet.message))
      return
    }
    // RFC 791: fragments of one datagram share its identification and
    // tile it in units of eight bytes.
    let offset = Int(packet.fragment & 0x1fff) * 8
    let more = packet.fragment & 0x2000 != 0
    if more { require(packet.message.count % 8 == 0, "fragments-do-not-tile") }
    if offset == 0 {
      require(partial == nil || lossy, "fragments-do-not-tile")
      partial = (
        packet.identification, packet.proto, packet.source, packet.destination,
        Array(packet.message)
      )
    } else if let held = partial, held.identification == packet.identification,
      held.proto == packet.proto, held.source == packet.source,
      held.destination == packet.destination, held.bytes.count == offset
    {
      partial!.bytes += packet.message
    } else {
      require(lossy, "fragments-do-not-tile")
      partial = nil
      return
    }
    edge("frame:fragment")
    if !more, let whole = partial {
      partial = nil
      judgeMessage(whole.proto, whole.source, whole.destination, whole.bytes)
    }
  }

  private func judgeMessage(
    _ proto: UInt8, _ source: UInt32, _ destination: UInt32, _ message: [UInt8]
  ) {
    switch proto {
    case 6: judgeSegment(source, destination, message)
    case 17: judgeDatagram(source, destination, message)
    case 1: judgeEcho(source, destination, message)
    default: require(false, "frame-malformed")
    }
  }

  private func judgeSegment(_ source: UInt32, _ destination: UInt32, _ message: [UInt8]) {
    guard let segment = NatSegment(message[...]) else {
      require(false, "frame-malformed")
      return
    }
    require(
      natChecksum(message[...], natPseudo(6, source, destination, message.count)) == 0,
      "frame-checksum-wrong")
    require(destination == Self.guest, "frame-to-foreign-address")
    let key = NatKey(
      guestPort: segment.destinationPort, remote: source, remotePort: segment.sourcePort)
    require(attempted.contains(key), "segment-nobody-asked-for")
    if segment.rst {
      resets.insert(key)
      edge("frame:reset")
      return
    }
    guard let socket = world.streamOfKey[key] else {
      require(false, "segment-without-connection")
      return
    }
    require(socket.open || world.closing.contains(socket.id), "segment-after-close")
    let end = segment.sequence &+ UInt32(segment.length)
    if segment.syn {
      // The answer: only to a connect that stands, acknowledging the
      // guest's own sequence number, the same answer each time.
      require(segment.ack && segment.payload.isEmpty && !segment.fin, "answer-malformed")
      require(socket.stood, "answered-before-connect-stood")
      require(
        segment.acknowledgment == socket.guestInitial &+ 1, "answer-acknowledges-another-sequence")
      if let initial = socket.engineInitial {
        require(initial == segment.sequence, "answer-sequence-changed")
        edge("frame:answer-again")
      } else {
        socket.engineInitial = segment.sequence
        socket.engineNext = end
      }
      let negotiation = segment.negotiation
      require(negotiation.scale == nil || socket.offeredScale, "scale-nobody-offered")
      require((negotiation.scale ?? 0) <= 14, "answer-malformed")
      socket.shift = Int(min(negotiation.scale ?? 0, 14))
      if socket.acknowledged == nil { socket.acknowledged = 0 }
      answered.insert(socket.id)
      edge("frame:answer:\(negotiation.scale != nil)")
      return
    }
    guard let initial = socket.engineInitial else {
      require(lossy, "data-before-answer")
      return
    }
    require(segment.ack, "frame-malformed")

    // The host's bytes: each at its own place in the stream, none before
    // the socket gave it, the end after the last of them.
    let first = natDistance(segment.sequence, from: initial &+ 1)
    let last = first + segment.payload.count
    if segment.payload.isEmpty {
      require(
        first >= 0 && first <= socket.read + (socket.endReturned ? 1 : 0),
        "delivered-bytes-host-never-sent")
    } else {
      require(first >= 0 && last <= socket.read, "delivered-bytes-host-never-sent")
      var offset = first
      var same = true
      for byte in segment.payload {
        if byte != natHostByte(socket.id, offset) { same = false }
        offset += 1
      }
      require(same, "host-bytes-differ")
      edge(last <= socket.delivered ? "frame:data-again" : "frame:data")
      if last <= socket.read { socket.delivered = max(socket.delivered, last) }
    }
    if segment.fin {
      require(socket.endReturned, "finished-before-host")
      require(last == socket.read, "finish-before-last-byte")
      edge("frame:finish")
    }
    if natDistance(end, from: socket.engineNext) > 0 { socket.engineNext = end }

    // The guest's bytes: none acknowledged that it did not send, none
    // handed to the host that were not acknowledged, and a window that the
    // engine has room for.
    let acknowledged = natDistance(segment.acknowledgment, from: socket.guestInitial &+ 1)
    let finish = socket.finSent ? 1 : 0
    if !socket.tainted {
      require(
        acknowledged >= 0 && acknowledged <= socket.extent + finish,
        "acknowledged-bytes-guest-never-sent")
    }
    require(acknowledged >= socket.taken, "delivered-bytes-never-acknowledged")
    let held = max(0, acknowledged - finish - socket.taken)
    let window = Int(segment.window) << socket.shift
    require(window <= NatWorld.buffer - held, "window-beyond-buffer")
    if window == 0 { edge("frame:window-shut") }
    socket.acknowledged = acknowledged
    if segment.payload.isEmpty && !segment.fin { edge("frame:acknowledgment") }
  }

  /// The addresses the guest may know a host peer by.
  private func views(_ address: UInt32, port: UInt16) -> [UInt32] {
    var views = [address]
    if address == configuration.resolver, port == 53 { views.append(Self.nameServer) }
    if address == 0x7f00_0001, configuration.hostLoopback { views.append(Self.gateway) }
    return views
  }

  private func judgeDatagram(_ source: UInt32, _ destination: UInt32, _ message: [UInt8]) {
    guard message.count >= 8, Int(natBig16(message, 4)) == message.count else {
      require(false, "frame-malformed")
      return
    }
    require(
      natChecksum(message[...], natPseudo(17, source, destination, message.count)) == 0,
      "frame-checksum-wrong")
    let sourcePort = natBig16(message, 0)
    let port = natBig16(message, 2)
    let payload = message[8...]
    if let index = owedDatagrams.firstIndex(where: {
      $0.kind == .udp && $0.guestPort == port && $0.port == sourcePort && $0.bytes[...] == payload
        && views($0.address, port: $0.port).contains(source)
    }) {
      require(destination == Self.guest, "frame-to-foreign-address")
      edge("frame:datagram:\(source == owedDatagrams[index].address ? "direct" : "viewed")")
      owedDatagrams.remove(at: index)
      return
    }
    guard source == Self.gateway, sourcePort == 67, port == 68 else {
      require(false, "datagram-nobody-sent")
      return
    }
    judgeLease(Array(payload))
  }

  /// RFC 2131: the one address is offered to a discover and acknowledged
  /// to a request for it; a request for another is refused; a request to
  /// another server is not this server's to answer.
  private func judgeLease(_ reply: [UInt8]) {
    guard reply.count >= 240, reply[0] == 2, natBig32(reply, 236) == 0x6382_5363 else {
      require(false, "frame-malformed")
      return
    }
    var type: UInt8 = 0
    var at = 240
    while at + 1 < reply.count, reply[at] != 255 {
      if reply[at] == 0 {
        at += 1
        continue
      }
      if reply[at] == 53, reply[at + 1] == 1, at + 2 < reply.count { type = reply[at + 2] }
      at += 2 + Int(reply[at + 1])
    }
    let transaction = natBig32(reply, 4)
    let given = natBig32(reply, 16)
    let hardware = Array(reply[28..<44])
    let asked = leases.filter { $0.transaction == transaction && $0.hardware == hardware }
    guard !asked.isEmpty else {
      require(false, "lease-nobody-asked")
      return
    }
    let fits = asked.contains { request in
      guard let kind = request.kind else { return true }
      let ours = request.server == nil || request.server == Self.gateway
      switch (kind, type) {
      case (1, 2): return given == Self.guest
      case (3, 5): return ours && request.wanted == Self.guest && given == Self.guest
      case (3, 6): return ours && request.wanted != Self.guest && given == 0
      case (8, 5): return given == 0
      default: return false
      }
    }
    require(fits, "lease-differs-from-request")
    if type == 2 { offers += 1 }
    if type == 5 { acknowledgments += 1 }
    edge("frame:lease:\(type)")
  }

  /// RFC 792: an echo reply carries the request's identifier and data.
  private func judgeEcho(_ source: UInt32, _ destination: UInt32, _ message: [UInt8]) {
    guard message.count >= 8, message[0] == 0 else {
      require(false, "frame-malformed")
      return
    }
    require(natChecksum(message[...]) == 0, "frame-checksum-wrong")
    require(destination == Self.guest, "frame-to-foreign-address")
    if let index = owedEchoes.firstIndex(where: {
      $0.asked == source && $0.message[4...] == message[4...]
    }) {
      require(message[1] == 0, "frame-malformed")
      owedEchoes.remove(at: index)
      echoes += 1
      edge("frame:echo:local")
      return
    }
    let identifier = natBig16(message, 4)
    if let index = owedDatagrams.firstIndex(where: {
      $0.kind == .echo && $0.guestPort == identifier && $0.bytes.count == message.count
        && $0.bytes[6...] == message[6...] && $0.bytes[1] == message[1]
        && views($0.address, port: $0.port).contains(source)
    }) {
      owedDatagrams.remove(at: index)
      edge("frame:echo:host")
      return
    }
    require(false, "echo-nobody-asked")
  }
}
