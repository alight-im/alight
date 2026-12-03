import FuzzCore
import TVMM

/// One host socket the engine opened, with what the harness knows of the
/// flow it carries.
final class NatSocket {
  let id: UInt64
  let kind: TvmmNatDatagramKind?
  var open = true

  // A stream socket: the connection it continues.
  var key = NatKey(guestPort: 0, remote: 0, remotePort: 0)
  var guestInitial: UInt32 = 0
  var offeredScale = false
  var state = TvmmNatConnection.pending
  /// The engine was told the connection stands.
  var stood = false
  var capacity = Int.max
  var gone = false
  var taken = 0
  var finished = false
  /// The furthest the guest's bytes reach in order, from its first.
  var extent = 0
  var finSent = false
  /// The guest sent bytes that are not the harness's for their position.
  var tainted = false
  var available = 0
  var ended = false
  var failing = false
  var read = 0
  var endReturned = false
  var engineInitial: UInt32?
  /// The end of the furthest segment the guest was sent.
  var engineNext: UInt32 = 0
  var shift = 0
  var delivered = 0
  /// The guest's bytes the engine last acknowledged, counted from the first.
  var acknowledged: Int?
  var established = false
  var watching = (readable: false, writable: false)

  // A datagram socket: the guest's port, or its echo identifier.
  var guestPort: UInt16 = 0
  var inbound: [(address: UInt32, port: UInt16, bytes: [UInt8])] = []

  init(id: UInt64, kind: TvmmNatDatagramKind?) {
    self.id = id
    self.kind = kind
  }
}

/// The host of the NAT engine and the judge of what the engine asks of it.
/// Every call is checked against the frame the guest sent, as the harness
/// read it: the engine may refuse a frame, but what it does for one must be
/// what that frame asks, of a destination a guest may reach (decision
/// VM-048).
final class NatWorld: TvmmNatSockets {
  static let buffer = 256 << 10

  var evaluation = FuzzEvaluation(outcome: "ran")
  let configuration: TvmmNatConfiguration
  weak var engine: TvmmNat?
  var clock: UInt64 = 1_000_000_000
  var sockets: [NatSocket] = []
  var streamOfKey: [NatKey: NatSocket] = [:]
  var openStreams = 0
  var openDatagrams = 0
  /// How many sockets the host has; nil for no limit.
  var hostLimit: Int?
  var standAtOnce = false
  var capacityAtFirst = Int.max
  var datagramsFail = false
  var armed = false
  var notified = false

  // The frame being transmitted.
  var transmitting = false
  var packet: NatPacket?
  var connects = 0
  var datagramSent = false

  init(configuration: TvmmNatConfiguration) { self.configuration = configuration }

  func require(_ condition: Bool, _ name: String) { evaluation.require(condition, name) }
  func edge(_ name: String) { evaluation.edge(name) }

  /// Where a guest's destination leads on the host's side (VM-048): the
  /// name server to the resolver's name service, the router to the host's
  /// loopback when the embedder said so, and no address of the link, of
  /// loopback, of "this network" (RFC 1122 3.2.1.3) or of a group or
  /// broadcast anywhere.
  func route(_ destination: UInt32, port: UInt16) -> UInt32? {
    if destination == configuration.nameServer { return port == 53 ? configuration.resolver : nil }
    if destination == configuration.gateway {
      return configuration.hostLoopback ? 0x7f00_0001 : nil
    }
    let mask = ~UInt32(0) << UInt32(32 - configuration.prefix)
    if destination & mask == configuration.network { return nil }
    switch destination >> 24 {
    case 0, 127, 224...255: return nil
    default: return destination
    }
  }

  func socket(_ id: UInt64) -> NatSocket? {
    guard id >= 1, id <= UInt64(sockets.count), sockets[Int(id) - 1].open else {
      evaluation.fail("used-closed-socket")
      return nil
    }
    return sockets[Int(id) - 1]
  }

  private var hostFull: Bool {
    if let hostLimit, openStreams + openDatagrams >= hostLimit { return true }
    return false
  }
  var hostHasRoom: Bool { !hostFull }

  // MARK: TvmmNatSockets

  func now() -> UInt64 { clock }

  func connect(address: UInt32, port: UInt16) -> UInt64? {
    connects += 1
    require(connects == 1, "connected-twice-for-one-segment")
    require(openStreams < configuration.streamLimit, "stream-limit-exceeded")
    var key = NatKey(guestPort: 0, remote: address, remotePort: port)
    var initial: UInt32 = 0
    var scale = false
    if transmitting, let packet, packet.whole, let segment = packet.segment {
      require(packet.source == configuration.guest, "served-foreign-source")
      require(segment.syn && !segment.ack && !segment.rst, "connected-without-syn")
      require(
        route(packet.destination, port: segment.destinationPort) == address
          && port == segment.destinationPort, "connected-forbidden-destination")
      key = NatKey(
        guestPort: segment.sourcePort, remote: packet.destination,
        remotePort: segment.destinationPort)
      initial = segment.sequence
      scale = segment.negotiation.scale != nil
    } else {
      evaluation.fail("connected-without-segment")
    }
    if hostFull {
      edge("host:full")
      return nil
    }
    let socket = NatSocket(id: UInt64(sockets.count + 1), kind: nil)
    socket.key = key
    socket.guestInitial = initial
    socket.offeredScale = scale
    socket.state = standAtOnce ? .connected : .pending
    socket.capacity = capacityAtFirst
    sockets.append(socket)
    streamOfKey[key] = socket
    openStreams += 1
    edge("connect:\(address == packet?.destination ? "direct" : "routed")")
    return socket.id
  }

  func connection(_ id: UInt64) -> TvmmNatConnection {
    guard let socket = socket(id) else { return .refused }
    if socket.state == .connected { socket.stood = true }
    return socket.state
  }

  func send(_ id: UInt64, _ bytes: ArraySlice<UInt8>) -> Int? {
    guard let socket = socket(id), socket.kind == nil else { return nil }
    require(socket.stood, "sent-before-connect-stood")
    require(!socket.finished, "sent-after-finish")
    if transmitting {
      // A segment feeds its own connection and no other.
      if let packet, packet.whole, let segment = packet.segment {
        require(
          packet.source == configuration.guest
            && socket.key
              == NatKey(
                guestPort: segment.sourcePort, remote: packet.destination,
                remotePort: segment.destinationPort), "segment-fed-another-connection")
      } else {
        evaluation.fail("served-foreign-frame")
      }
    }
    if !socket.tainted {
      require(socket.taken + bytes.count <= socket.extent, "delivered-bytes-never-sent")
      var offset = socket.taken
      let salt = socket.key.salt
      var same = true
      for byte in bytes {
        if byte != natGuestByte(salt, offset) { same = false }
        offset += 1
      }
      require(same, "stream-bytes-differ")
    }
    if socket.gone {
      edge("send:gone")
      return nil
    }
    let count = min(bytes.count, socket.capacity)
    if socket.capacity != Int.max { socket.capacity -= count }
    socket.taken += count
    edge(count == bytes.count ? "send:all" : count == 0 ? "send:none" : "send:part")
    return count
  }

  func receive(_ id: UInt64, maximum: Int) -> TvmmNatReceive {
    guard let socket = socket(id), socket.kind == nil else { return .failed }
    require(socket.stood, "read-before-connect-stood")
    // What was read and is not yet sent on to the guest is held; what is
    // held is bounded.
    require(
      maximum > 0 && maximum <= Self.buffer - (socket.read - socket.delivered), "read-past-buffer")
    if socket.failing {
      edge("receive:failed")
      return .failed
    }
    if socket.available > 0 {
      let count = min(socket.available, max(1, min(maximum, Self.buffer)))
      var bytes = [UInt8](repeating: 0, count: count)
      for index in 0..<count { bytes[index] = natHostByte(socket.id, socket.read + index) }
      socket.available -= count
      socket.read += count
      edge("receive:data")
      return .data(bytes)
    }
    if socket.ended {
      socket.endReturned = true
      edge("receive:end")
      return .end
    }
    return .none
  }

  func finish(_ id: UInt64) {
    guard let socket = socket(id), socket.kind == nil else { return }
    require(!socket.finished, "finished-twice")
    require(socket.finSent || socket.tainted, "finished-before-guest")
    socket.finished = true
    edge("finish")
  }

  /// The sockets closed during the engine's present call: a call may close
  /// a connection and still return its last segment.
  var closing: Set<UInt64> = []

  func close(_ id: UInt64) {
    guard let socket = socket(id) else { return }
    socket.open = false
    closing.insert(id)
    if socket.kind == nil { openStreams -= 1 } else { openDatagrams -= 1 }
    edge(socket.kind == nil ? "close:stream" : "close:datagram")
  }

  func watch(_ id: UInt64, readable: Bool, writable: Bool) {
    guard let socket = socket(id) else { return }
    socket.watching = (readable, writable)
  }

  func open(_ kind: TvmmNatDatagramKind) -> UInt64? {
    require(openDatagrams < configuration.datagramLimit, "datagram-limit-exceeded")
    var port: UInt16 = 0
    if transmitting, let packet, packet.whole, packet.source == configuration.guest {
      switch kind {
      case .udp:
        if let datagram = packet.datagram {
          port = datagram.sourcePort
        } else {
          evaluation.fail("served-foreign-frame")
        }
      case .echo:
        if let identifier = packet.echoRequest {
          port = identifier
        } else {
          evaluation.fail("served-foreign-frame")
        }
      }
    } else {
      evaluation.fail("served-foreign-frame")
    }
    if hostFull {
      edge("host:full")
      return nil
    }
    let socket = NatSocket(id: UInt64(sockets.count + 1), kind: kind)
    socket.guestPort = port
    sockets.append(socket)
    openDatagrams += 1
    edge("open:\(kind)")
    return socket.id
  }

  func send(_ id: UInt64, to address: UInt32, port: UInt16, _ bytes: [UInt8]) -> Bool {
    guard let socket = socket(id), let kind = socket.kind else { return false }
    datagramSent = true
    guard transmitting, let packet, packet.whole, packet.source == configuration.guest else {
      evaluation.fail("served-foreign-frame")
      return false
    }
    switch kind {
    case .udp:
      if let datagram = packet.datagram {
        require(
          route(packet.destination, port: datagram.destinationPort) == address
            && port == datagram.destinationPort, "datagram-forbidden-destination")
        require(
          socket.guestPort == datagram.sourcePort && bytes[...] == datagram.payload,
          "datagram-differs-from-guest")
      } else {
        evaluation.fail("served-foreign-frame")
      }
    case .echo:
      if let identifier = packet.echoRequest {
        require(route(packet.destination, port: 0) == address, "datagram-forbidden-destination")
        require(
          socket.guestPort == identifier && bytes[...] == packet.message,
          "datagram-differs-from-guest")
      } else {
        evaluation.fail("served-foreign-frame")
      }
    }
    edge("datagram:\(kind):\(address == packet.destination ? "direct" : "routed")")
    return !datagramsFail
  }

  func receiveDatagram(_ id: UInt64) -> (address: UInt32, port: UInt16, bytes: [UInt8])? {
    guard let socket = socket(id), socket.kind != nil, !socket.inbound.isEmpty else { return nil }
    return socket.inbound.removeFirst()
  }

  func deadlineArmed() {
    require(engine?.hasDeadline == true, "armed-without-deadline")
    armed = true
  }
}
