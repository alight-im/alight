import FuzzCore
import TVMM

/// Malformed-input harness for the network tvmm gives a guest by default
/// (Tarwin sections 24.3 and 25.2, decision VM-048). `TvmmNat` stands
/// between two parties it cannot trust to be sound: a guest whose every
/// frame is input, and host sockets that refuse, stall, fail and end. The
/// harness plays both. As the host (`NatWorld`) it judges every socket the
/// engine opens and every byte it sends against the frame the guest sent;
/// as the guest it judges every frame it is given against what the host's
/// sockets supplied and what the guest asked for.
///
/// Input layout: byte 0 shapes the link and the host, then a script of
/// operations, one opcode byte each followed by its fields: raw frames,
/// TCP segments placed relative to the connection or anywhere, datagrams,
/// echoes, address resolution, DHCP, the host's sockets changing state,
/// frames taken into buffers of several sizes, time passing and the
/// device's reset. An operation marked careful is one a sound guest or
/// host makes with nothing else pending, and is owed its answer.
public enum TvmmNatFuzz: FuzzTarget {
  public static let name = "tvmm-nat"
  public static let surface = "tvmm-hostile-guest-network"
  public static let maximumInputBytes = 384
  public static let failureVocabulary = [
    "sound-configuration-refused", "used-closed-socket", "connected-twice-for-one-segment",
    "stream-limit-exceeded", "datagram-limit-exceeded", "served-foreign-source",
    "connected-without-syn", "connected-forbidden-destination", "connected-without-segment",
    "sent-before-connect-stood", "sent-after-finish", "segment-fed-another-connection",
    "served-foreign-frame", "delivered-bytes-never-sent", "stream-bytes-differ",
    "read-before-connect-stood", "read-past-buffer", "finished-twice", "finished-before-guest",
    "datagram-forbidden-destination", "datagram-differs-from-guest", "armed-without-deadline",
    "deadline-never-armed", "frame-without-notice", "unbounded-frames", "frame-longer-than-asked",
    "frame-longer-than-link", "frame-malformed", "frame-from-unknown-station",
    "frame-to-unknown-station", "frame-checksum-wrong", "frame-from-guest-address",
    "frame-to-foreign-address", "fragments-do-not-tile", "resolution-nobody-asked",
    "segment-nobody-asked-for", "segment-without-connection", "segment-after-close",
    "answered-before-connect-stood", "answer-acknowledges-another-sequence",
    "answer-sequence-changed", "answer-malformed", "scale-nobody-offered", "data-before-answer",
    "delivered-bytes-host-never-sent", "host-bytes-differ", "finished-before-host",
    "finish-before-last-byte", "acknowledged-bytes-guest-never-sent", "window-beyond-buffer",
    "delivered-bytes-never-acknowledged", "datagram-nobody-sent", "lease-nobody-asked",
    "lease-differs-from-request", "echo-nobody-asked", "reset-kept-socket", "reset-kept-frame",
    "reset-kept-deadline", "sound-connection-refused", "connect-stood-without-answer",
    "pending-connect-not-watched", "refusal-without-reset", "refused-socket-kept",
    "in-order-data-not-acknowledged", "in-order-data-not-delivered", "sound-datagram-not-sent",
    "datagram-socket-not-watched", "host-datagram-not-delivered", "sound-echo-not-answered",
    "sound-resolution-not-answered", "sound-discover-not-offered",
    "sound-request-not-acknowledged", "acknowledged-bytes-never-delivered",
    "held-bytes-not-watched",
  ]

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let shape = bytes.u8()
    guard let session = NatSession(shape: shape) else {
      var refused = FuzzEvaluation(outcome: "refused")
      refused.fail("sound-configuration-refused")
      return refused
    }
    var operations = 0
    while bytes.remaining > 0, operations < 64 {
      operations += 1
      session.step(&bytes)
    }
    session.quiesce()
    return session.world.evaluation
  }
}

final class NatSession {
  static let guest: UInt32 = 0x0a00_020f
  static let gateway: UInt32 = 0x0a00_0202
  static let nameServer: UInt32 = 0x0a00_0203
  static let mac: [UInt8] = [0x52, 0x54, 0x00, 0x12, 0x34, 0x56]
  static let everyone = [UInt8](repeating: 0xff, count: 6)
  static let guestPorts: [UInt16] = [40_000, 40_001, 68, 0]
  static let remotePorts: [UInt16] = [80, 53, 443, 0, 67, 7, 22, 65_535]
  static let sources: [UInt32] = [guest, guest, 0x0a00_024d, 0x0808_0404]
  static let destinations: [UInt32] = [
    0x5db8_d822, 0x0101_0101, gateway, nameServer, 0x0a00_024d, 0x0a00_02ff, 0x7f00_0001,
    0xe000_00fb, 0xffff_ffff, 0x0000_0005, guest, 0x0808_0808, 0x0a00_0200, 0xefff_fffa,
    0x7f00_0035, 0xc0a8_0101,
  ]
  /// Where a host's datagram can come from.
  static let peers: [UInt32] = [
    0x5db8_d822, 0x0101_0101, 0x0808_0808, 0x7f00_0001, 0x7f00_0035, 0xc0a8_0101, 0x0808_0404,
    0x5db8_d823,
  ]
  static let segmentLengths = [0, 0, 0, 1, 10, 100, 536, 1460, 1461, 4000, 20_000, 60_000, 0, 0, 10, 64]

  let world: NatWorld
  let engine: TvmmNat
  let configuration: TvmmNatConfiguration
  var linkBytes: Int { configuration.mtu + 14 }

  /// Stations the engine has heard a frame from.
  var heard: Set<[UInt8]> = []
  var attempted: Set<NatKey> = []
  var owedResolutions: [(asker: [UInt8], target: UInt32)] = []
  var owedEchoes: [(asked: UInt32, message: [UInt8])] = []
  var leases: [NatLeaseRequest] = []
  var owedDatagrams:
    [(kind: TvmmNatDatagramKind, guestPort: UInt16, address: UInt32, port: UInt16, bytes: [UInt8])] =
      []
  var partial:
    (identification: UInt16, proto: UInt8, source: UInt32, destination: UInt32, bytes: [UInt8])?
  /// The engine said it had nothing more.
  var idle = true
  /// A frame may have been dropped for a buffer shorter than the link's.
  var lossy = false
  var connections: UInt32 = 0
  var transactions: UInt32 = 0

  // What the frames of the current operation held.
  var answered: Set<UInt64> = []
  var resets: Set<NatKey> = []
  var resolutions = 0
  var echoes = 0
  var offers = 0
  var acknowledgments = 0

  init?(shape: UInt8) {
    var configuration = TvmmNatConfiguration()
    configuration.hostLoopback = shape & 1 != 0
    if shape & 2 != 0 { configuration.resolver = shape & 4 != 0 ? 0x7f00_0035 : 0x0808_0808 }
    if shape & 8 != 0 {
      configuration.streamLimit = 2
      configuration.datagramLimit = 2
    }
    if shape & 16 != 0 { configuration.mtu = 576 }
    self.configuration = configuration
    world = NatWorld(configuration: configuration)
    if shape & 32 != 0 { world.hostLimit = 3 }
    world.standAtOnce = shape & 64 != 0
    world.capacityAtFirst = shape & 128 != 0 ? 0 : Int.max
    guard let engine = TvmmNat(configuration: configuration, sockets: world) else { return nil }
    self.engine = engine
    world.engine = engine
    engine.onDeliverable = { [unowned world] in world.notified = true }
  }

  func require(_ condition: Bool, _ name: String) { world.evaluation.require(condition, name) }
  func edge(_ name: String) { world.evaluation.edge(name) }

  func live(_ key: NatKey) -> NatSocket? {
    guard let socket = world.streamOfKey[key], socket.open else { return nil }
    return socket
  }

  // MARK: The script

  func step(_ bytes: inout FuzzBytes) {
    answered = []
    resets = []
    resolutions = 0
    echoes = 0
    offers = 0
    acknowledgments = 0
    switch bytes.u8() & 15 {
    case 0: raw(&bytes)
    case 1, 11, 12: segment(&bytes)
    case 2, 13: datagram(&bytes)
    case 3: echo(&bytes)
    case 4: resolution(&bytes)
    case 5: lease(&bytes)
    case 6, 14: hostStream(&bytes)
    case 7, 15: take(&bytes)
    case 8: time(&bytes)
    case 9: reset()
    default: hostDatagram(&bytes)
    }
    // A deadline the host was never told of is a retransmission that never
    // happens.
    if engine.hasDeadline {
      require(world.armed, "deadline-never-armed")
    } else {
      world.armed = false
    }
  }

  private func raw(_ bytes: inout FuzzBytes) {
    let count = Int(bytes.u8())
    let mode = bytes.u8()
    var frame = bytes.take(count)
    if mode & 2 != 0 {
      frame = NatFrame.ethernet(0x0800, from: Self.mac, to: configuration.gatewayMac) + frame
    }
    edge("raw:\(mode & 3)")
    transmit(frame, segmented: mode & 1 != 0)
  }

  private func segment(_ bytes: inout FuzzBytes) {
    let a = bytes.u8()
    let c = bytes.u8()
    let f = bytes.u8()
    let l = bytes.u8()
    let window = bytes.u16()
    let source = Self.sources[Int(a >> 6)]
    let destination = Self.destinations[Int(a >> 2 & 15)]
    let key = NatKey(
      guestPort: Self.guestPorts[Int(a & 3)], remote: destination,
      remotePort: Self.remotePorts[Int(c & 7)])
    let careful = c & 0x80 != 0
    let sequenceMode = c >> 3 & 3
    let acknowledgeMode = c >> 5 & 3
    let flags = f & 0x3f
    let lengthIndex = Int(l & 15)
    let nibble = Int(l >> 4)
    let length = Self.segmentLengths[lengthIndex]
    let fragment: UInt16 = lengthIndex == 13 ? 0x2000 : lengthIndex == 14 ? 1 : 0
    if careful { drain() }
    let socket = source == Self.guest ? live(key) : nil
    let syn = flags & 2 != 0

    var sequence: UInt32
    if let socket {
      if flags & 0x12 == 2 {
        sequence = socket.guestInitial
      } else if careful, let acknowledged = socket.acknowledged {
        sequence = socket.guestInitial &+ 1 &+ UInt32(truncatingIfNeeded: acknowledged)
      } else {
        sequence =
          socket.guestInitial &+ 1 &+ UInt32(truncatingIfNeeded: socket.extent)
          &+ (socket.finSent && length == 0 ? 1 : 0)
      }
    } else {
      connections &+= 1
      sequence = 0xffff_fe00 &+ connections &* 77_777
    }
    switch sequenceMode {
    case 1: sequence = sequence &+ UInt32(truncatingIfNeeded: (nibble - 8) * 16)
    case 2: sequence = sequence &- UInt32(length)
    case 3: sequence = bytes.u32()
    default: break
    }
    var acknowledgment: UInt32 = 0
    if let socket, let initial = socket.engineInitial {
      switch acknowledgeMode {
      case 0: acknowledgment = socket.engineNext
      case 1: acknowledgment = socket.engineNext &- UInt32(1 + nibble * 100)
      case 2: acknowledgment = socket.engineNext &+ UInt32(1 + nibble)
      default: acknowledgment = initial &+ 1
      }
    }
    var options: [UInt8] = []
    if syn {
      let largest: UInt16 = [1460, 536, 10, 0xffff][nibble & 3]
      options = [2, 4, UInt8(largest >> 8), UInt8(truncatingIfNeeded: largest)]
      if f & 0x40 != 0 { options += [1, 3, 3, [0, 7, 14, 200][nibble >> 2]] }
    }
    let first =
      socket.map { natDistance(sequence &+ (syn ? 1 : 0), from: $0.guestInitial &+ 1) } ?? 0
    var payload = [UInt8](repeating: 0, count: length)
    for index in 0..<length { payload[index] = natGuestByte(key.salt, first + index) }

    let reachable =
      world.route(destination, port: key.remotePort) != nil && key.guestPort != 0
      && key.remotePort != 0
    let soundOpen =
      careful && socket == nil && source == Self.guest && flags == 2 && length == 0
      && fragment == 0 && sequenceMode != 3 && reachable
      && world.openStreams < configuration.streamLimit && world.hostHasRoom
    var soundData = false
    var before = (taken: 0, acknowledged: 0, capacity: 0)
    if careful, let socket, socket.established, !socket.finSent, !socket.tainted, !socket.gone,
      flags & 0x17 == 0x10, sequenceMode == 0, acknowledgeMode == 0, length > 0, fragment == 0,
      let acknowledged = socket.acknowledged
    {
      soundData = true
      before = (socket.taken, acknowledged, socket.capacity)
    }
    edge("segment:\(flags & 0x17):\(socket != nil):\(sequenceMode):\(acknowledgeMode)")

    let message = NatFrame.segment(
      source: source, destination: destination, sourcePort: key.guestPort,
      destinationPort: key.remotePort, sequence: sequence, acknowledgment: acknowledgment,
      flags: flags, window: window, options: options, payload: payload)
    transmit(
      NatFrame.internet(
        from: Self.mac, to: configuration.gatewayMac, proto: 6, source: source,
        destination: destination, message: message, fragment: fragment),
      segmented: length > configuration.mtu - 40)

    if soundOpen {
      // A connection a guest may make, with room for it on both sides.
      guard let made = live(key) else {
        require(false, "sound-connection-refused")
        return
      }
      if world.standAtOnce {
        drain()
        require(answered.contains(made.id), "connect-stood-without-answer")
      }
      edge("open:sound")
    }
    if soundData, let socket, socket.open {
      // Bytes in order on an open connection are taken while the engine
      // has room for them, and handed on while the socket takes them.
      drain()
      let held = before.acknowledged - before.taken
      let accepted = min(length, NatWorld.buffer - held)
      require(
        socket.acknowledged == before.acknowledged + accepted, "in-order-data-not-acknowledged")
      if held == 0 {
        require(
          socket.taken == before.taken + min(accepted, before.capacity),
          "in-order-data-not-delivered")
      }
      edge("data:sound:\(accepted == length)")
    }
  }

  private func datagram(_ bytes: inout FuzzBytes) {
    let a = bytes.u8()
    let c = bytes.u8()
    let source = Self.sources[Int(a >> 6)]
    let destination = Self.destinations[Int(a >> 2 & 15)]
    let sourcePort = Self.guestPorts[Int(a & 3)]
    let port = Self.remotePorts[Int(c & 7)]
    let lengthIndex = Int(c >> 3 & 7)
    let length = [0, 1, 32, 512, 1472, 3000, 16, 16][lengthIndex]
    let fragment: UInt16 = c & 0x40 != 0 ? 0x2000 : 0
    let careful = c & 0x80 != 0
    var payload = [UInt8](repeating: 0, count: length)
    for index in 0..<length { payload[index] = UInt8(truncatingIfNeeded: index &* 29 &+ length) }
    let stated: Int? = lengthIndex == 6 ? 7 : lengthIndex == 7 ? 8 + length + 1 : nil
    if careful { drain() }
    edge("datagram:\(lengthIndex):\(fragment != 0)")
    transmit(
      NatFrame.internet(
        from: Self.mac, to: configuration.gatewayMac, proto: 17, source: source,
        destination: destination,
        message: NatFrame.datagram(
          source: source, destination: destination, sourcePort: sourcePort, destinationPort: port,
          payload: payload, stated: stated), fragment: fragment))
    if careful, source == Self.guest, stated == nil, fragment == 0, port != 0,
      !(port == 67 && sourcePort == 68), world.route(destination, port: port) != nil,
      world.hostLimit == nil
    {
      require(world.datagramSent, "sound-datagram-not-sent")
      edge("datagram:sound")
    }
  }

  private func echo(_ bytes: inout FuzzBytes) {
    let a = bytes.u8()
    let c = bytes.u8()
    let identifier = UInt16(bytes.u8()) | 0x100
    let source = Self.sources[Int(a >> 6)]
    let destination = Self.destinations[Int(a >> 2 & 15)]
    let type: UInt8 = [8, 8, 0, 13][Int(c & 3)]
    let code = c >> 2 & 1
    let length = [0, 56, 1472, 3000][Int(c >> 3 & 3)]
    let fragment: UInt16 = c & 0x40 != 0 ? 1 : 0
    let careful = c & 0x80 != 0
    var payload = [UInt8](repeating: 0, count: length)
    for index in 0..<length { payload[index] = UInt8(truncatingIfNeeded: index &* 37 &+ 5) }
    if careful { drain() }
    edge("echo:\(type):\(code):\(fragment != 0)")
    transmit(
      NatFrame.internet(
        from: Self.mac, to: configuration.gatewayMac, proto: 1, source: source,
        destination: destination,
        message: NatFrame.echo(type: type, code: code, identifier: identifier, payload: payload),
        fragment: fragment))
    guard careful, source == Self.guest, type == 8, code == 0, fragment == 0 else { return }
    if destination == Self.gateway || destination == Self.nameServer {
      // The router and the name server answer for themselves.
      drain()
      require(echoes > 0, "sound-echo-not-answered")
      edge("echo:sound:local")
    } else if world.route(destination, port: 0) != nil, world.hostLimit == nil {
      require(world.datagramSent, "sound-datagram-not-sent")
      edge("echo:sound:host")
    }
  }

  private func resolution(_ bytes: inout FuzzBytes) {
    let a = bytes.u8()
    let target = Self.destinations[Int(a & 15)]
    let sender: UInt32 = [Self.guest, 0, target, 0x0a00_024d][Int(a >> 4 & 3)]
    let operation: UInt16 = a & 0x40 != 0 ? 2 : 1
    let careful = a & 0x80 != 0
    if careful { drain() }
    edge("resolution:\(operation)")
    transmit(
      NatFrame.resolution(from: Self.mac, operation: operation, sender: sender, target: target))
    if careful, operation == 1, sender != target,
      target == Self.gateway || target == Self.nameServer
    {
      drain()
      require(resolutions > 0, "sound-resolution-not-answered")
      edge("resolution:sound")
    }
  }

  private func lease(_ bytes: inout FuzzBytes) {
    let a = bytes.u8()
    let m = bytes.u8()
    let kind: UInt8? = [1, 3, 8, 2, 7, nil, 3, 1][Int(a & 7)]
    let requested: UInt32? = [nil, Self.guest, 0x0a00_0263, 0][Int(a >> 3 & 3)]
    let server: UInt32? = [nil, Self.gateway, 0x0a00_0209, Self.nameServer][Int(a >> 5 & 3)]
    let careful = a & 0x80 != 0
    let client: UInt32 = m & 4 != 0 ? Self.guest : 0
    var options: [UInt8] = []
    if let requested {
      options += [50, 4]
      options.big32(requested)
    }
    if let server {
      options += [54, 4]
      options.big32(server)
    }
    if m & 2 != 0 { options += [61, 9, 1] }
    transactions &+= 1
    let message = NatFrame.lease(
      mac: Self.mac, transaction: 0x1000 &+ transactions, client: client, kind: kind,
      options: options, terminated: m & 1 == 0)
    let source: UInt32 = m & 8 != 0 ? Self.guest : 0
    let destination: UInt32 = m & 16 != 0 ? Self.gateway : 0xffff_ffff
    if careful { drain() }
    edge("lease:\(kind ?? 0):\(m & 3)")
    transmit(
      NatFrame.internet(
        from: Self.mac, to: Self.everyone, proto: 17, source: source, destination: destination,
        message: NatFrame.datagram(
          source: source, destination: destination, sourcePort: 68, destinationPort: 67,
          payload: message)))
    guard careful, m & 3 == 0 else { return }
    if kind == 1 {
      drain()
      require(offers > 0, "sound-discover-not-offered")
      edge("lease:sound:offer")
    } else if kind == 3, (requested ?? client) == Self.guest,
      server == nil || server == Self.gateway
    {
      drain()
      require(acknowledgments > 0, "sound-request-not-acknowledged")
      edge("lease:sound:acknowledged")
    }
  }

  /// A host socket of a connection changes, and the engine is told what it
  /// asked to be told.
  private func hostStream(_ bytes: inout FuzzBytes) {
    let which = Int(bytes.u8())
    let what = bytes.u8()
    let streams = world.sockets.filter { $0.open && $0.kind == nil }
    guard !streams.isEmpty else { return }
    let socket = streams[which % streams.count]
    let amount = Int(what >> 3 & 3)
    var readable = what & 0x20 != 0
    var writable = what & 0x40 != 0
    let failed = what & 0x80 != 0
    edge("host:\(what & 7):\(socket.state)")
    switch what & 7 {
    case 0 where socket.state == .pending:
      // The connect stands: the guest is answered.
      drain()
      require(socket.watching.writable, "pending-connect-not-watched")
      socket.state = .connected
      engine.socketReady(socket.id, readable: false, writable: true, failed: false)
      drain()
      if socket.open { require(answered.contains(socket.id), "connect-stood-without-answer") }
      return
    case 1 where socket.state == .pending:
      // The connect was refused: the guest hears a reset.
      drain()
      resets = []
      socket.state = .refused
      engine.socketReady(socket.id, readable: false, writable: true, failed: true)
      drain()
      require(resets.contains(socket.key), "refusal-without-reset")
      require(!socket.open, "refused-socket-kept")
      return
    case 1:
      socket.gone = true
      socket.failing = true
    case 2: socket.capacity = [0, 1, 100, Int.max][amount]
    case 3: socket.available += [1, 1460, 70_000, 300_000][amount]
    case 4: socket.ended = true
    case 5: socket.failing = true
    case 6: socket.gone = true
    default: break
    }
    readable = readable && socket.watching.readable
    writable = writable && socket.watching.writable
    if readable || writable || failed {
      engine.socketReady(socket.id, readable: readable, writable: writable, failed: failed)
    }
  }

  private func hostDatagram(_ bytes: inout FuzzBytes) {
    let which = Int(bytes.u8())
    let what = bytes.u8()
    let flows = world.sockets.filter { $0.open && $0.kind != nil }
    guard !flows.isEmpty else { return }
    let socket = flows[which % flows.count]
    let address = Self.peers[Int(what & 7)]
    let lengthIndex = Int(what >> 3 & 7)
    let length =
      [0, 1, 100, configuration.mtu - 28, configuration.mtu - 27, 3000, 65_507, 65_508][lengthIndex]
    let careful = what & 0x80 != 0
    var port: UInt16 = [53, 80, 67, 12_345][Int(which >> 6)]
    var message = [UInt8](repeating: 0, count: length)
    for index in 0..<length { message[index] = UInt8(truncatingIfNeeded: index &* 41 &+ which) }
    if socket.kind == .echo {
      port = 0
      message = NatFrame.echo(
        type: what & 0x40 != 0 ? 3 : 0, code: 0, identifier: 0x7777,
        payload: Array(message.prefix(min(length, 3000))))
    }
    // With nothing queued, one datagram's fragments fit the engine's queue.
    drain()
    edge("host-datagram:\(socket.kind == .echo):\(lengthIndex)")
    socket.inbound.append((address, port, message))
    if owedDatagrams.count < 64 {
      owedDatagrams.append((socket.kind ?? .udp, socket.guestPort, address, port, message))
    }
    require(socket.watching.readable, "datagram-socket-not-watched")
    engine.socketReady(socket.id, readable: true, writable: false, failed: false)
    if careful, message.count <= 65_507, socket.kind == .udp || message[0] == 0 {
      // What a peer answers a flow with reaches the guest.
      let owed = owedDatagrams.count
      drain()
      require(owedDatagrams.count < owed, "host-datagram-not-delivered")
      edge("host-datagram:sound")
    }
  }

  private func take(_ bytes: inout FuzzBytes) {
    let n = bytes.u8()
    let maximum = [linkBytes, 54, 65_550, 590, 120, 74, 60, 55][Int(n >> 3 & 7)]
    if maximum < linkBytes { lossy = true }
    edge("take:\(n >> 3 & 7)")
    for _ in 0...(n & 7) where !receive(maximum: maximum) { break }
  }

  private func time(_ bytes: inout FuzzBytes) {
    let n = bytes.u8()
    world.clock += [100_000_000, 1_100_000_000, 9_000_000_000, 100_000_000_000][Int(n & 3)]
    edge("time:\(n & 3):\(engine.hasDeadline)")
    if engine.hasDeadline || n & 4 != 0 { engine.tick() }
  }

  private func reset() {
    engine.reset()
    require(world.openStreams == 0 && world.openDatagrams == 0, "reset-kept-socket")
    require(engine.receiveFrame(maximumBytes: 65_550) == nil, "reset-kept-frame")
    require(!engine.hasDeadline, "reset-kept-deadline")
    owedResolutions = []
    owedEchoes = []
    owedDatagrams = []
    leases = []
    partial = nil
    idle = true
    world.notified = false
    edge("reset")
  }

  /// With every socket taking bytes again and the engine told so where it
  /// asked, nothing it acknowledged to the guest stays with it.
  func quiesce() {
    let streams = world.sockets.filter { $0.open && $0.kind == nil }
    for socket in streams { socket.capacity = Int.max }
    for _ in 0..<4 {
      for socket in streams where socket.open && socket.watching.writable {
        engine.socketReady(socket.id, readable: false, writable: true, failed: false)
      }
      drain()
    }
    for socket in streams where socket.open && !socket.gone {
      guard let acknowledged = socket.acknowledged, socket.stood else { continue }
      let owed = acknowledged - (socket.finSent ? 1 : 0)
      if socket.taken < owed {
        require(socket.watching.writable, "held-bytes-not-watched")
        require(false, "acknowledged-bytes-never-delivered")
      }
    }
  }

  // MARK: Frames

  /// Give the engine a frame of the guest's, after reading it as the
  /// harness reads it.
  func transmit(_ frame: [UInt8], segmented: Bool = false) {
    world.packet = nil
    world.connects = 0
    world.datagramSent = false
    if frame.count >= 14, frame[6] & 1 == 0 { heard.insert(Array(frame[6..<12])) }
    if frame.count >= 42, natBig16(frame, 12) == 0x0806,
      Array(frame[14..<22]) == [0, 1, 8, 0, 6, 4, 0, 1]
    {
      let sender = natBig32(frame, 28)
      let target = natBig32(frame, 38)
      if sender != target, target == Self.gateway || target == Self.nameServer,
        owedResolutions.count < 64
      {
        owedResolutions.append((Array(frame[22..<32]), target))
      }
    }
    if let packet = NatPacket(frame: frame, segmented: segmented) {
      world.packet = packet
      if packet.whole { note(packet) }
    }
    world.transmitting = true
    engine.transmit(NetTxPacket(frame: frame, gsoType: segmented ? 1 : 0))
    world.transmitting = false
  }

  private func note(_ packet: NatPacket) {
    if let segment = packet.segment, packet.source == Self.guest {
      let key = NatKey(
        guestPort: segment.sourcePort, remote: packet.destination,
        remotePort: segment.destinationPort)
      attempted.insert(key)
      guard let socket = live(key) else { return }
      if !segment.payload.isEmpty {
        let first = natDistance(
          segment.sequence &+ (segment.syn ? 1 : 0), from: socket.guestInitial &+ 1)
        var offset = first
        var same = true
        for byte in segment.payload {
          if byte != natGuestByte(key.salt, offset) { same = false }
          offset += 1
        }
        if !same {
          socket.tainted = true
        } else if first <= socket.extent, offset > socket.extent {
          socket.extent = offset
        }
      }
      if segment.fin { socket.finSent = true }
      if !socket.established, segment.ack, !segment.syn, !segment.rst, socket.stood,
        let initial = socket.engineInitial, segment.acknowledgment == initial &+ 1
      {
        socket.established = true
        edge("stream:established")
      }
    } else if let datagram = packet.datagram, datagram.sourcePort == 68,
      datagram.destinationPort == 67
    {
      if leases.count < 32, let request = NatLeaseRequest(datagram.payload) {
        leases.append(request)
      }
    } else if packet.echoRequest != nil, packet.source == Self.guest,
      packet.destination == Self.gateway || packet.destination == Self.nameServer,
      owedEchoes.count < 32
    {
      owedEchoes.append((packet.destination, Array(packet.message)))
    }
  }

  /// Take every frame the engine has.
  func drain() {
    var frames = 0
    while receive(maximum: 65_550) {
      frames += 1
      if frames > 4096 {
        require(false, "unbounded-frames")
        return
      }
    }
  }

  func receive(maximum: Int) -> Bool {
    world.closing = []
    guard let frame = engine.receiveFrame(maximumBytes: maximum) else {
      // Nothing for a buffer that holds any frame of the link is nothing
      // at all; a smaller one may have left a connection's segment due
      // (VM-057), which a later reader is given without being told again.
      if maximum >= linkBytes {
        idle = true
        world.notified = false
      }
      return false
    }
    // After it said it had nothing, the engine says when it has something.
    if idle { require(world.notified, "frame-without-notice") }
    idle = false
    require(frame.count <= maximum, "frame-longer-than-asked")
    judge(frame)
    return true
  }
}
