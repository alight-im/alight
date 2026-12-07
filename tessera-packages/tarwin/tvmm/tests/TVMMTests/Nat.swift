import Testing

@testable import TVMM

// The NAT engine (VM-048) between a guest written here, frame by frame,
// and host sockets that are only memory.

private final class Sockets: TvmmNatSockets {
  final class Stream {
    var address: UInt32 = 0
    var port: UInt16 = 0
    var state = TvmmNatConnection.connected
    /// What the peer has for the guest, and what it got from it.
    var toGuest: [UInt8] = []
    var fromGuest: [UInt8] = []
    /// How many more bytes the peer takes; nil: all.
    var room: Int?
    var ended = false
    var finished = false
    var closed = false
    var watch: (readable: Bool, writable: Bool) = (false, false)
  }
  final class Datagrams {
    var kind = TvmmNatDatagramKind.udp
    var sent: [(address: UInt32, port: UInt16, bytes: [UInt8])] = []
    var arrived: [(address: UInt32, port: UInt16, bytes: [UInt8])] = []
    var closed = false
  }
  var time: UInt64 = 1
  var next: UInt64 = 1
  var streams: [UInt64: Stream] = [:]
  var datagrams: [UInt64: Datagrams] = [:]
  var order: [UInt64] = []
  /// What the next connection attempt meets.
  var answer = TvmmNatConnection.connected
  var armed = 0

  func now() -> UInt64 { time }
  func connect(address: UInt32, port: UInt16) -> UInt64? {
    let stream = Stream()
    stream.address = address
    stream.port = port
    stream.state = answer
    streams[next] = stream
    order.append(next)
    next += 1
    return next - 1
  }
  func connection(_ socket: UInt64) -> TvmmNatConnection { streams[socket]?.state ?? .refused }
  func send(_ socket: UInt64, _ bytes: ArraySlice<UInt8>) -> Int? {
    guard let stream = streams[socket], !stream.closed else { return nil }
    let count = min(bytes.count, stream.room ?? bytes.count)
    stream.fromGuest += bytes.prefix(count)
    if let room = stream.room { stream.room = room - count }
    return count
  }
  func receive(_ socket: UInt64, maximum: Int) -> TvmmNatReceive {
    guard let stream = streams[socket], !stream.closed else { return .failed }
    if stream.toGuest.isEmpty { return stream.ended ? .end : .none }
    let count = min(maximum, stream.toGuest.count)
    defer { stream.toGuest.removeFirst(count) }
    return .data(Array(stream.toGuest.prefix(count)))
  }
  func finish(_ socket: UInt64) { streams[socket]?.finished = true }
  func close(_ socket: UInt64) {
    streams[socket]?.closed = true
    datagrams[socket]?.closed = true
  }
  func watch(_ socket: UInt64, readable: Bool, writable: Bool) {
    streams[socket]?.watch = (readable, writable)
  }
  func open(_ kind: TvmmNatDatagramKind) -> UInt64? {
    let flow = Datagrams()
    flow.kind = kind
    datagrams[next] = flow
    order.append(next)
    next += 1
    return next - 1
  }
  func send(_ socket: UInt64, to address: UInt32, port: UInt16, _ bytes: [UInt8]) -> Bool {
    datagrams[socket]?.sent.append((address, port, bytes))
    return true
  }
  func receiveDatagram(_ socket: UInt64) -> (address: UInt32, port: UInt16, bytes: [UInt8])? {
    guard let flow = datagrams[socket], !flow.arrived.isEmpty else { return nil }
    return flow.arrived.removeFirst()
  }
  func deadlineArmed() { armed += 1 }
}

private func sum(_ bytes: ArraySlice<UInt8>, _ initial: UInt32 = 0) -> UInt16 {
  var total = initial
  var index = bytes.startIndex
  while index + 1 < bytes.endIndex {
    total += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
    index += 2
  }
  if index < bytes.endIndex { total += UInt32(bytes[index]) << 8 }
  while total >> 16 != 0 { total = total & 0xffff + total >> 16 }
  return ~UInt16(total)
}
private func word(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt32 {
  (0..<4).reduce(0) { $0 << 8 | UInt32(bytes[bytes.startIndex + at + $1]) }
}
private func half(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt16 {
  UInt16(bytes[bytes.startIndex + at]) << 8 | UInt16(bytes[bytes.startIndex + at + 1])
}
private func put(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }
private func put(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)] }

/// An IPv4 packet the engine sent, its checksums verified on the way in.
private struct Packet {
  var proto: UInt8
  var source: UInt32
  var destination: UInt32
  var payload: ArraySlice<UInt8>
  var station: [UInt8]
}

private struct Segment {
  var sequence: UInt32
  var acknowledgment: UInt32
  var flags: UInt8
  var window: Int
  var options: ArraySlice<UInt8>
  var data: [UInt8]
  var syn: Bool { flags & 2 != 0 }
  var fin: Bool { flags & 1 != 0 }
  var rst: Bool { flags & 4 != 0 }
}

/// The guest's side of the link.
private final class Guest {
  let sockets = Sockets()
  let nat: TvmmNat
  let configuration: TvmmNatConfiguration
  let mac: [UInt8] = [0x52, 0x54, 0, 1, 2, 3]
  var wakes = 0
  var port: UInt16 = 40_000
  var sequence: UInt32 = 1000
  var expected: UInt32 = 0
  var remote: UInt32 = 0x5db8_d822
  var remotePort: UInt16 = 80

  init(_ change: (inout TvmmNatConfiguration) -> Void = { _ in }) {
    var configuration = TvmmNatConfiguration()
    configuration.resolver = 0x0808_0808
    change(&configuration)
    self.configuration = configuration
    nat = TvmmNat(configuration: configuration, sockets: sockets)!
    nat.onDeliverable = { [unowned self] in wakes += 1 }
  }

  func frame(type: UInt16, _ body: [UInt8], to: [UInt8]? = nil) {
    nat.transmit(NetTxPacket(frame: (to ?? configuration.gatewayMac) + mac + put(type) + body))
  }
  func internet(proto: UInt8, to destination: UInt32, from source: UInt32? = nil, _ payload: [UInt8]) {
    var header: [UInt8] = [0x45, 0] + put(UInt16(20 + payload.count)) + [0, 0, 0x40, 0, 64, proto, 0, 0]
    header += put(source ?? configuration.guest) + put(destination)
    let check = sum(header[...])
    header[10] = UInt8(check >> 8)
    header[11] = UInt8(truncatingIfNeeded: check)
    frame(type: 0x0800, header + payload)
  }
  func datagram(to destination: UInt32, port: UInt16, from: UInt16, source: UInt32? = nil, _ bytes: [UInt8]) {
    internet(proto: 17, to: destination, from: source, put(from) + put(port) + put(UInt16(8 + bytes.count)) + [0, 0] + bytes)
  }
  /// One TCP segment of the connection under test. The engine does not
  /// look at a guest's transport checksum: an offloading guest leaves it
  /// unfinished.
  func segment(
    flags: UInt8, sequence: UInt32? = nil, acknowledgment: UInt32? = nil, window: UInt16 = 0xffff,
    options: [UInt8] = [], _ data: [UInt8] = []
  ) {
    var message = put(port) + put(remotePort) + put(sequence ?? self.sequence)
    message += put(acknowledgment ?? expected)
    message += [UInt8((20 + options.count) / 4) << 4, flags] + put(window) + [0, 0, 0, 0] + options + data
    internet(proto: 6, to: remote, message)
  }

  /// The next IPv4 packet the engine has, whole; nil when it has none.
  func packet() throws -> Packet? {
    guard let frame = nat.receiveFrame(maximumBytes: 1514) else { return nil }
    try #require(frame.count >= 34 && half(frame[...], 12) == 0x0800)
    let body = frame[14...]
    #expect(sum(body.prefix(20)) == 0)
    let length = Int(half(body, 2))
    try #require(length == body.count && half(body, 6) & 0x3fff == 0)
    let payload = body.dropFirst(20)
    let proto = body[body.startIndex + 9]
    if proto == 6 || proto == 17 {
      let pseudo = body[(body.startIndex + 12)..<(body.startIndex + 20)].reduce(into: [UInt8]()) { $0.append($1) }
      var total: UInt32 = UInt32(proto) + UInt32(payload.count)
      for index in stride(from: 0, to: 8, by: 2) { total += UInt32(pseudo[index]) << 8 | UInt32(pseudo[index + 1]) }
      #expect(sum(payload, total) == 0)
    } else if proto == 1 {
      #expect(sum(payload) == 0)
    }
    return Packet(
      proto: proto, source: word(body, 12), destination: word(body, 16), payload: payload,
      station: Array(frame[0..<6]))
  }
  func heard() throws -> Segment? {
    guard let packet = try packet() else { return nil }
    try #require(packet.proto == 6)
    let message = packet.payload
    #expect(half(message, 0) == remotePort && half(message, 2) == port)
    #expect(packet.source == remote && packet.destination == configuration.guest)
    let header = Int(message[message.startIndex + 12] >> 4) * 4
    return Segment(
      sequence: word(message, 4), acknowledgment: word(message, 8),
      flags: message[message.startIndex + 13], window: Int(half(message, 14)),
      options: message[(message.startIndex + 20)..<(message.startIndex + header)],
      data: Array(message.dropFirst(header)))
  }

  func quiet() throws -> Bool { try heard() == nil }
  func answer() throws -> Segment { try #require(try heard()) }
  func reset() throws -> Bool { try answer().rst }

  /// Open the connection under test; the peer's socket.
  func open(scale: UInt8? = nil) throws -> Sockets.Stream {
    var options: [UInt8] = [2, 4] + put(UInt16(1460))
    if let scale { options += [1, 3, 3, scale] }
    segment(flags: 2, acknowledgment: 0, options: options)
    sequence += 1
    let answer = try #require(try heard())
    #expect(answer.syn && answer.flags & 16 != 0 && answer.acknowledgment == sequence)
    expected = answer.sequence &+ 1
    segment(flags: 16)
    return try #require(sockets.streams[sockets.order.last!])
  }
  /// Tell the engine the peer's socket is ready, as the host's poller would.
  func ready(readable: Bool = true, writable: Bool = false) {
    nat.socketReady(sockets.order.last!, readable: readable, writable: writable, failed: false)
  }
  /// Everything the engine has for the guest now, acknowledged as it comes.
  func drain(acknowledging: Bool = true) throws -> [UInt8] {
    var bytes: [UInt8] = []
    while let segment = try heard() {
      guard segment.sequence == expected else { continue }
      bytes += segment.data
      expected &+= UInt32(segment.data.count) + (segment.fin ? 1 : 0)
      if acknowledging, !segment.data.isEmpty || segment.fin { self.segment(flags: 16) }
    }
    return bytes
  }
}

private func pattern(_ count: Int, _ seed: UInt8 = 0) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }
}

@Test func natAnswersAddressResolutionForItsStations() throws {
  let guest = Guest()
  func ask(_ target: UInt32) -> [UInt8]? {
    guest.frame(
      type: 0x0806,
      [0, 1, 8, 0, 6, 4, 0, 1] + guest.mac + put(guest.configuration.guest) + [0, 0, 0, 0, 0, 0]
        + put(target), to: [UInt8](repeating: 0xff, count: 6))
    return guest.nat.receiveFrame(maximumBytes: 1514)
  }
  let reply = try #require(ask(guest.configuration.gateway))
  #expect(Array(reply[0..<6]) == guest.mac)
  #expect(half(reply[...], 12) == 0x0806 && half(reply[...], 20) == 2)
  #expect(Array(reply[22..<28]) == guest.configuration.gatewayMac)
  #expect(word(reply[...], 28) == guest.configuration.gateway)
  #expect(word(reply[...], 38) == guest.configuration.guest)
  #expect(ask(guest.configuration.nameServer) != nil)
  // The guest's own address and the rest of the link have no station: an
  // answer would tell the guest its address is taken.
  #expect(ask(guest.configuration.guest) == nil)
  #expect(ask(guest.configuration.network | 99) == nil)
}

private func discovery(_ guest: Guest, kind: UInt8, requested: UInt32? = nil) -> [UInt8] {
  var message: [UInt8] = [1, 1, 6, 0, 0xde, 0xad, 0xbe, 0xef, 0, 0, 0x80, 0]
  message += [UInt8](repeating: 0, count: 16) + guest.mac + [UInt8](repeating: 0, count: 10 + 192)
  message += [0x63, 0x82, 0x53, 0x63, 53, 1, kind]
  if let requested { message += [50, 4] + put(requested) }
  return message + [255]
}
private func options(_ message: ArraySlice<UInt8>) -> [UInt8: [UInt8]] {
  var found: [UInt8: [UInt8]] = [:]
  var at = message.startIndex + 240
  while at < message.endIndex, message[at] != 255 {
    let length = Int(message[at + 1])
    found[message[at]] = Array(message[(at + 2)..<(at + 2 + length)])
    at += 2 + length
  }
  return found
}

@Test func natLeasesTheGuestItsAddressRouterAndNameServer() throws {
  let guest = Guest()
  func exchange(_ kind: UInt8, requested: UInt32? = nil) throws -> (address: UInt32, options: [UInt8: [UInt8]]) {
    guest.datagram(to: 0xffff_ffff, port: 67, from: 68, source: 0, discovery(guest, kind: kind, requested: requested))
    let packet = try #require(try guest.packet())
    #expect(packet.proto == 17 && half(packet.payload, 0) == 67 && half(packet.payload, 2) == 68)
    let message = packet.payload.dropFirst(8)
    #expect(message[message.startIndex] == 2 && word(message, 4) == 0xdead_beef)
    #expect(Array(message[(message.startIndex + 28)..<(message.startIndex + 34)]) == guest.mac)
    return (word(message, 16), options(message))
  }
  let offer = try exchange(1)
  #expect(offer.options[53] == [2])
  #expect(offer.address == guest.configuration.guest)
  let granted = try exchange(3, requested: offer.address)
  #expect(granted.options[53] == [5] && granted.address == offer.address)
  #expect(granted.options[3] == put(guest.configuration.gateway))
  #expect(granted.options[6] == put(guest.configuration.nameServer))
  #expect(granted.options[1] == put(UInt32(0xffff_ff00)))
  #expect(granted.options[54] == put(guest.configuration.gateway))
  // Any other address is refused: the guest must ask again from the start.
  let refused = try exchange(3, requested: guest.configuration.network | 77)
  #expect(refused.options[53] == [6])
}

@Test func natWithoutAResolverNamesNoServer() throws {
  let guest = Guest { $0.resolver = nil }
  guest.datagram(to: 0xffff_ffff, port: 67, from: 68, source: 0, discovery(guest, kind: 1))
  let packet = try #require(try guest.packet())
  #expect(options(packet.payload.dropFirst(8))[6] == nil)
  // And a query to the name server's address goes nowhere.
  guest.datagram(to: guest.configuration.nameServer, port: 53, from: 5000, [1])
  #expect(guest.sockets.datagrams.isEmpty)
}

@Test func natCarriesDatagramsBothWaysUnderTheGuestsPort() throws {
  let guest = Guest()
  guest.datagram(to: 0x0102_0304, port: 9000, from: 5555, [1, 2, 3])
  guest.datagram(to: 0x0102_0305, port: 9001, from: 5555, [4])
  // One guest port is one host socket, whoever it talks to.
  #expect(guest.sockets.datagrams.count == 1)
  let socket = guest.sockets.order[0]
  let flow = try #require(guest.sockets.datagrams[socket])
  #expect(flow.sent.map(\.address) == [0x0102_0304, 0x0102_0305])
  #expect(flow.sent.map(\.port) == [9000, 9001] && flow.sent[0].bytes == [1, 2, 3])
  flow.arrived.append((0x0102_0304, 9000, [9, 8, 7, 6, 5]))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  let packet = try #require(try guest.packet())
  #expect(packet.proto == 17 && packet.source == 0x0102_0304)
  #expect(packet.destination == guest.configuration.guest && packet.station == guest.mac)
  #expect(half(packet.payload, 0) == 9000 && half(packet.payload, 2) == 5555)
  #expect(Array(packet.payload.dropFirst(8)) == [9, 8, 7, 6, 5])
}

@Test func natSendsNameQueriesToTheHostsResolver() throws {
  let guest = Guest()
  guest.datagram(to: guest.configuration.nameServer, port: 53, from: 6000, [0xaa])
  let socket = guest.sockets.order[0]
  let flow = try #require(guest.sockets.datagrams[socket])
  #expect(flow.sent.first?.address == 0x0808_0808 && flow.sent.first?.port == 53)
  flow.arrived.append((0x0808_0808, 53, [0xbb]))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  // The answer comes from the address that was asked.
  #expect(try guest.packet()?.source == guest.configuration.nameServer)
}

@Test func natGivesTheNameServerOnlyTheResolversNameService() throws {
  let guest = Guest()
  let resolver = try #require(guest.configuration.resolver)
  // Another port of the name server is not another port of the resolver.
  guest.datagram(to: guest.configuration.nameServer, port: 9000, from: 6000, [1])
  #expect(guest.sockets.datagrams.values.filter { !$0.sent.isEmpty }.isEmpty)
  guest.remote = guest.configuration.nameServer
  guest.segment(flags: 2, acknowledgment: 0)
  #expect(guest.sockets.streams.isEmpty)
  #expect(try guest.reset())

  // A guest that asks the resolver by its own address hears from it.
  guest.datagram(to: resolver, port: 53, from: 6001, [0xaa])
  let socket = try #require(guest.sockets.order.last)
  let flow = try #require(guest.sockets.datagrams[socket])
  #expect(flow.sent.first?.address == resolver)
  flow.arrived.append((resolver, 53, [0xbb]))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  #expect(try guest.packet()?.source == resolver)
}

@Test func natKeepsTheGuestFromTheHostAndTheLinkUnlessAsked() throws {
  let guest = Guest()
  guest.datagram(to: guest.configuration.gateway, port: 9000, from: 5555, [1])
  guest.datagram(to: 0x7f00_0001, port: 9000, from: 5555, [1])
  guest.datagram(to: guest.configuration.network | 40, port: 9000, from: 5555, [1])
  guest.datagram(to: 0xe000_00fb, port: 5353, from: 5353, [1])
  // A source that is not the guest's leased address is not carried.
  guest.datagram(to: 0x0102_0304, port: 9000, from: 5555, source: 0x0a00_0263, [1])
  #expect(guest.sockets.datagrams.values.filter { !$0.sent.isEmpty }.isEmpty)
  guest.remote = guest.configuration.gateway
  guest.segment(flags: 2, acknowledgment: 0)
  #expect(guest.sockets.streams.isEmpty)
  #expect(try guest.reset())

  let open = Guest { $0.hostLoopback = true }
  open.remote = open.configuration.gateway
  let peer = try open.open()
  #expect(peer.address == 0x7f00_0001 && peer.port == 80)
}

@Test func natGivesUpTheQuietestDatagramFlowWhenFull() throws {
  let guest = Guest { $0.datagramLimit = 3 }
  for port in UInt16(1)...3 { guest.datagram(to: 0x0102_0304, port: 9, from: port, [0]) }
  guest.datagram(to: 0x0102_0304, port: 9, from: 1, [0])  // port 1 is the freshest again
  guest.datagram(to: 0x0102_0304, port: 9, from: 4, [0])
  let closed = guest.sockets.order.filter { guest.sockets.datagrams[$0]!.closed }
  #expect(closed == [guest.sockets.order[1]])
}

@Test func natAnswersEchoItselfAndCarriesTheRest() throws {
  let guest = Guest()
  func request(_ identifier: UInt16) -> [UInt8] {
    var message: [UInt8] = [8, 0, 0, 0] + put(identifier) + [0, 1, 0x61, 0x62, 0x63]
    let check = sum(message[...])
    message[2] = UInt8(check >> 8)
    message[3] = UInt8(truncatingIfNeeded: check)
    return message
  }
  guest.internet(proto: 1, to: guest.configuration.gateway, request(7))
  let own = try #require(try guest.packet())
  #expect(own.proto == 1 && own.source == guest.configuration.gateway)
  #expect(Array(own.payload.dropFirst(4)) == Array(request(7).dropFirst(4)) && own.payload.first == 0)

  guest.internet(proto: 1, to: 0x0101_0101, request(7))
  let socket = guest.sockets.order[0]
  let flow = try #require(guest.sockets.datagrams[socket])
  #expect(flow.kind == .echo && flow.sent.first?.address == 0x0101_0101)
  // The host's echo socket rewrites the identifier; the guest gets its own.
  var reply = request(0x4242)
  reply[0] = 0
  flow.arrived.append((0x0101_0101, 0, reply))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  let carried = try #require(try guest.packet())
  #expect(carried.source == 0x0101_0101 && half(carried.payload, 4) == 7)
  #expect(Array(carried.payload.dropFirst(8)) == [0x61, 0x62, 0x63])
}

@Test func natOpensAStreamWhenTheHostConnects() throws {
  let guest = Guest()
  guest.sockets.answer = .pending
  guest.segment(flags: 2, acknowledgment: 0, options: [2, 4] + put(UInt16(1460)))
  guest.sequence += 1
  let socket = guest.sockets.order[0]
  let peer = try #require(guest.sockets.streams[socket])
  #expect(peer.address == guest.remote && peer.port == 80)
  // Nothing is said to the guest before the host's connection stands.
  let quiet = try guest.quiet()
  #expect(quiet)
  #expect(peer.watch.writable)
  peer.state = .connected
  guest.nat.socketReady(socket, readable: false, writable: true, failed: false)
  let answer = try guest.answer()
  #expect(answer.syn && answer.acknowledgment == guest.sequence)
  #expect(answer.options.count >= 4 && answer.options[answer.options.startIndex] == 2)
}

@Test func natRefusesWhatTheHostRefuses() throws {
  let guest = Guest()
  guest.sockets.answer = .pending
  guest.segment(flags: 2, acknowledgment: 0)
  let socket = guest.sockets.order[0]
  guest.sockets.streams[socket]!.state = .refused
  guest.nat.socketReady(socket, readable: false, writable: true, failed: true)
  let answer = try guest.answer()
  #expect(answer.rst && answer.acknowledgment == guest.sequence &+ 1)
  #expect(guest.sockets.streams[socket]!.closed)
  // A segment of a connection the engine does not know is refused too.
  guest.port = 41_000
  guest.segment(flags: 16, [1, 2, 3])
  #expect(try guest.reset())
}

@Test func natCarriesStreamBytesBothWays() throws {
  let guest = Guest()
  let peer = try guest.open()
  let sent = pattern(5000)
  for chunk in stride(from: 0, to: sent.count, by: 1000) {
    guest.segment(flags: 24, Array(sent[chunk..<(chunk + 1000)]))
    guest.sequence += 1000
  }
  #expect(peer.fromGuest == sent)
  // Each segment is acknowledged up to its end.
  var acknowledged: UInt32 = 0
  while let segment = try guest.heard() { acknowledged = segment.acknowledgment }
  #expect(acknowledged == guest.sequence)

  let reply = pattern(100_000, 7)
  peer.toGuest = reply
  guest.ready()
  var received: [UInt8] = []
  // The guest's window is what flows at once; acknowledgments bring more.
  while received.count < reply.count {
    let more = try guest.drain()
    try #require(!more.isEmpty)
    received += more
    guest.ready()
  }
  #expect(received == reply)
  #expect(!guest.nat.hasDeadline)
}

@Test func natKeepsSegmentsWithinWhatTheGuestTakes() throws {
  let guest = Guest()
  let peer = try guest.open()
  peer.toGuest = pattern(20_000)
  guest.ready()
  guest.segment(flags: 16, window: 3000)
  var bytes = 0
  while let segment = try guest.heard() {
    #expect(segment.data.count <= 1460)
    bytes += segment.data.count
  }
  #expect(bytes == 3000)
}

@Test func natHoldsTheGuestToWhatTheHostTakes() throws {
  let guest = Guest()
  let peer = try guest.open(scale: 7)
  peer.room = 3000
  let sent = pattern(600_000, 3)
  var offset = 0
  var window = 0xffff
  var limit: UInt32 = guest.sequence &+ 0xffff
  // A sender that obeys the window: it stops when the window shuts.
  func pump() throws {
    while offset < sent.count {
      let count = min(1460, sent.count - offset, Int(Int32(bitPattern: limit &- guest.sequence)))
      guard count > 0 else { break }
      guest.segment(flags: 16, Array(sent[offset..<(offset + count)]))
      offset += count
      guest.sequence &+= UInt32(count)
      while let segment = try guest.heard() {
        window = segment.window << 3
        limit = segment.acknowledgment &+ UInt32(window)
      }
    }
  }
  try pump()
  // The engine holds a bounded amount for a peer that does not read.
  #expect(offset < sent.count)
  #expect(offset - peer.fromGuest.count <= 512 << 10)
  #expect(peer.watch.writable)
  var rounds = 0
  while peer.fromGuest.count < sent.count {
    peer.room = 200_000
    guest.ready(readable: false, writable: true)
    while let segment = try guest.heard() {
      limit = segment.acknowledgment &+ UInt32(segment.window << 3)
    }
    try pump()
    rounds += 1
    try #require(rounds < 100)
  }
  #expect(peer.fromGuest == sent)
}

@Test func natSendsAgainWhatTheGuestDidNotGet() throws {
  let guest = Guest()
  let peer = try guest.open()
  let reply = pattern(6000, 9)
  peer.toGuest = reply
  guest.ready()
  // The guest loses the first segment: every later one is out of order,
  // and each draws the same acknowledgment from it.
  let start = guest.expected
  var lost = 0
  while let segment = try guest.heard() {
    if segment.sequence == start, lost == 0 {
      lost = segment.data.count
    } else if segment.sequence == start {
      // Here it is again.
      guest.expected &+= UInt32(segment.data.count)
      guest.segment(flags: 16)
      break
    } else {
      guest.segment(flags: 16)
    }
  }
  #expect(lost > 0 && guest.expected == start &+ UInt32(lost))
  var received = Array(reply.prefix(lost)) + (try guest.drain())
  #expect(received == reply)

  // With no word from the guest at all, time brings it again.
  peer.toGuest = pattern(500, 1)
  guest.ready()
  while try guest.heard() != nil {}
  #expect(guest.nat.hasDeadline && guest.sockets.armed > 0)
  guest.nat.tick()
  let quiet = try guest.quiet()
  #expect(quiet)
  guest.sockets.time += 3_000_000_000
  guest.nat.tick()
  received = try guest.drain()
  #expect(received == pattern(500, 1))
  #expect(!guest.nat.hasDeadline)
}

@Test func natResetsAGuestThatNeverAnswers() throws {
  let guest = Guest()
  let peer = try guest.open()
  peer.toGuest = [1, 2, 3]
  guest.ready()
  var reset = false
  for _ in 0..<64 where !reset {
    guest.sockets.time += 60_000_000_000
    guest.nat.tick()
    while let segment = try guest.heard() { reset = reset || segment.rst }
  }
  #expect(reset && peer.closed && !guest.nat.hasDeadline)
}

@Test func natTakesRepeatedAndOverlappingSegmentsOnce() throws {
  let guest = Guest()
  let peer = try guest.open()
  let start = guest.sequence
  guest.segment(flags: 16, [1, 2, 3, 4])
  guest.segment(flags: 16, [1, 2, 3, 4])  // heard twice
  guest.segment(flags: 16, sequence: start &+ 2, [3, 4, 5, 6])  // half old
  guest.segment(flags: 16, sequence: start &+ 10, [11, 12])  // after a gap
  #expect(peer.fromGuest == [1, 2, 3, 4, 5, 6])
  var last: UInt32 = 0
  while let segment = try guest.heard() { last = segment.acknowledgment }
  #expect(last == start &+ 6)
}

@Test func natClosesEachDirectionWhenItsSenderEnds() throws {
  let guest = Guest()
  let peer = try guest.open()
  // The guest ends first: the host's socket is finished, not closed, and
  // the peer can still answer.
  guest.segment(flags: 17, [5, 6])
  guest.sequence += 3
  #expect(peer.fromGuest == [5, 6] && peer.finished && !peer.closed)
  #expect(try guest.answer().acknowledgment == guest.sequence)
  peer.toGuest = [7, 8, 9]
  peer.ended = true
  guest.ready()
  guest.ready()
  var ended = false
  var bytes: [UInt8] = []
  while let segment = try guest.heard() {
    bytes += segment.data
    ended = ended || segment.fin
    guest.expected = segment.sequence &+ UInt32(segment.data.count) &+ (segment.fin ? 1 : 0)
  }
  #expect(bytes == [7, 8, 9] && ended)
  #expect(!peer.closed)
  guest.segment(flags: 16)
  // Both ends acknowledged: the connection is gone.
  #expect(peer.closed && !guest.nat.hasDeadline)
}

@Test func natEndsTheGuestsStreamAfterTheHostsLastByte() throws {
  let guest = Guest()
  let peer = try guest.open()
  peer.toGuest = pattern(4000)
  peer.ended = true
  guest.ready()
  guest.ready()
  #expect(try guest.drain() == pattern(4000))
  #expect(!peer.closed && !peer.finished)
  guest.segment(flags: 17)
  guest.sequence += 1
  #expect(try guest.answer().acknowledgment == guest.sequence)
  #expect(peer.closed)
}

@Test func natResetsBothWays() throws {
  let guest = Guest()
  var peer = try guest.open()
  guest.segment(flags: 4)
  #expect(peer.closed)
  let quiet = try guest.quiet()
  #expect(quiet)

  guest.port = 40_001
  guest.sequence = 5000
  peer = try guest.open()
  peer.closed = true  // the host's connection broke
  guest.nat.socketReady(guest.sockets.order.last!, readable: true, writable: false, failed: true)
  #expect(try guest.reset())
  // The connection is forgotten: more of it is refused.
  guest.segment(flags: 16, [1])
  #expect(try guest.reset())
}

@Test func natRefusesStreamsBeyondItsLimitAndForgetsOnReset() throws {
  let guest = Guest { $0.streamLimit = 2 }
  for port in UInt16(1)...2 {
    guest.port = port
    guest.segment(flags: 2, acknowledgment: 0)
    #expect(try guest.answer().syn)
  }
  guest.port = 3
  guest.segment(flags: 2, acknowledgment: 0)
  #expect(try guest.reset())
  #expect(guest.sockets.streams.count == 2)
  guest.nat.reset()
  #expect(guest.sockets.streams.values.filter { !$0.closed }.isEmpty)
  guest.segment(flags: 2, acknowledgment: 0)
  #expect(try guest.answer().syn)
}

@Test func natWakesAnIdleLinkOnce() throws {
  let guest = Guest()
  let peer = try guest.open()
  while try guest.heard() != nil {}
  guest.wakes = 0
  peer.toGuest = pattern(3000)
  guest.ready()
  guest.ready()
  // One wake for a link that had nothing; none while it still has some,
  // and none for what a reader in the middle of reading will come to.
  #expect(guest.wakes == 1)
  var segments = 0
  while let segment = guest.nat.receiveFrame(maximumBytes: 1514) {
    segments += 1
    _ = segment
  }
  #expect(segments > 1 && guest.wakes == 1)
  guest.sockets.time += 3_000_000_000
  guest.nat.tick()
  _ = try guest.drain()
  guest.wakes = 0
  peer.toGuest = [1]
  guest.ready()
  #expect(guest.wakes == 1)
}

@Test func natDropsWhatItDoesNotCarry() throws {
  let guest = Guest()
  guest.frame(type: 0x86dd, [UInt8](repeating: 0, count: 60))
  guest.frame(type: 0x0800, [0x45, 0, 0])
  // A fragment: the engine does not put datagrams together.
  var header: [UInt8] = [0x45, 0, 0, 36, 0, 1, 0x20, 0, 64, 17, 0, 0]
  header += put(guest.configuration.guest) + put(UInt32(0x0102_0304))
  guest.frame(type: 0x0800, header + put(UInt16(5)) + put(UInt16(6)) + put(UInt16(16)) + [0, 0] + pattern(8))
  #expect(guest.sockets.order.isEmpty)
  #expect(guest.nat.receiveFrame(maximumBytes: 1514) == nil)
}

@Test func natFragmentsWhatIsLargerThanTheLink() throws {
  let guest = Guest()
  guest.datagram(to: 0x0102_0304, port: 9000, from: 5555, [1])
  let socket = guest.sockets.order[0]
  let body = pattern(4000, 5)
  guest.sockets.datagrams[socket]!.arrived.append((0x0102_0304, 9000, body))
  guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
  var whole = [UInt8](repeating: 0, count: 8 + body.count)
  var last = false
  var total = 0
  while let frame = guest.nat.receiveFrame(maximumBytes: 1514) {
    #expect(frame.count <= 1514)
    let packet = frame[14...]
    #expect(sum(packet.prefix(20)) == 0)
    let place = Int(half(packet, 6) & 0x1fff) * 8
    let piece = packet.dropFirst(20)
    whole.replaceSubrange(place..<(place + piece.count), with: piece)
    total += piece.count
    if half(packet, 6) & 0x2000 == 0 { last = true }
  }
  #expect(last && total == whole.count)
  #expect(Array(whole.dropFirst(8)) == body)
}

@Test func natStreamsAtScaleBenchmark() throws {
  // A thousand open connections, each with data waiting, and one of them
  // moving a megabyte: the cost of a segment does not grow with the rest.
  let guest = Guest()
  var peers: [Sockets.Stream] = []
  for index in 0..<1000 {
    guest.port = UInt16(10_000 + index)
    guest.sequence = 1000
    peers.append(try guest.open())
  }
  let socket = guest.sockets.order.last!
  let body = pattern(1 << 20, 11)
  var received = 0
  var offset = 0
  let start = ContinuousClock.now
  while received < body.count {
    if offset < body.count, peers[999].toGuest.isEmpty {
      let count = min(64 << 10, body.count - offset)
      peers[999].toGuest = Array(body[offset..<(offset + count)])
      offset += count
    }
    guest.nat.socketReady(socket, readable: true, writable: false, failed: false)
    received += try guest.drain().count
  }
  let elapsed = ContinuousClock.now - start
  print("nat: 1 MiB through one of 1000 streams in \(elapsed)")
  #expect(elapsed < .seconds(2))

  // Time passing looks only at streams that wait for an acknowledgment.
  let ticks = ContinuousClock.now
  for _ in 0..<100_000 { guest.nat.tick() }
  let ticking = ContinuousClock.now - ticks
  print("nat: 100000 idle ticks over 1000 streams in \(ticking)")
  #expect(ticking < .seconds(1))
}

// MARK: Toward a guest that takes offloads (VM-057)

/// What a reader that takes plain frames gets, a reader that finishes
/// checksums itself and a reader that takes large packets and divides
/// them: the same frames, so the guest's stack sees one stream whichever
/// its driver negotiated.
@Test func natGivesTheSameSegmentsHoweverTheReaderTakesThem() throws {
  func run(_ offer: NetRxOffer) throws -> (frames: [[UInt8]], packets: Int) {
    let guest = Guest()
    let peer = try guest.open(scale: 7)
    peer.toGuest = pattern(40_000, 3)
    peer.ended = true
    guest.ready()
    var frames: [[UInt8]] = []
    var packets = 0
    while let packet = guest.nat.receivePacket(offer) {
      packets += 1
      #expect(packet.partial == offer.checksum && (offer.largeBytes > 0 || !packet.large))
      #expect(packet.frame.count <= (packet.large ? offer.largeBytes : offer.frameBytes))
      if packet.large {
        frames += try #require(NetSegmenter.frames(of: packet))
      } else {
        frames.append(try #require(NetSegmenter.completed(packet)))
      }
    }
    return (frames, packets)
  }
  let plain = try run(NetRxOffer(frameBytes: 1514))
  let finished = try run(NetRxOffer(frameBytes: 1514, checksum: true))
  let large = try run(NetRxOffer(frameBytes: 1514, checksum: true, largeBytes: 14 + 65_535))
  #expect(plain.frames.count == plain.packets && plain.frames.count > 20)
  #expect(finished.frames == plain.frames)
  #expect(large.frames == plain.frames)
  // The large reader was handed far fewer packets for it.
  #expect(large.packets * 8 < plain.packets)
}

@Test func natNeverGivesAFrameLongerThanTheReaderAsked() throws {
  let guest = Guest()
  // A connection's answer, which a reader with no room for it does not get.
  guest.segment(flags: 2, acknowledgment: 0, options: [2, 4] + put(UInt16(1460)))
  guest.sequence += 1
  for room in [0, 20, 53, 57] { #expect(guest.nat.receiveFrame(maximumBytes: room) == nil) }
  let answer = try guest.answer()
  #expect(answer.syn && answer.acknowledgment == guest.sequence)
  guest.expected = answer.sequence &+ 1
  guest.segment(flags: 16)
  // Nor its data, in whole or in a part with no room for the headers.
  let peer = try #require(guest.sockets.streams[guest.sockets.order.last!])
  peer.toGuest = pattern(3000)
  guest.ready()
  for room in [0, 40, 53] { #expect(guest.nat.receiveFrame(maximumBytes: room) == nil) }
  let part = try #require(guest.nat.receiveFrame(maximumBytes: 154))
  #expect(part.count == 154)
  // The reader with room gets all of it, from where the short one stopped.
  guest.expected &+= 100
  #expect(try guest.drain() == Array(pattern(3000)[100...]))
}

@Test func natAnswersNothingInTheGuestsOwnName() throws {
  let guest = Guest()
  guest.remote = guest.configuration.guest
  // A segment of no connection and a connection attempt, both to the
  // guest's own address: a reset would come from that address.
  guest.segment(flags: 16, acknowledgment: 77)
  guest.segment(flags: 2, acknowledgment: 0)
  #expect(try guest.packet() == nil)
  // Refusals to anywhere else are still said.
  guest.remote = guest.configuration.network | 99
  guest.segment(flags: 16, acknowledgment: 77)
  #expect(try guest.reset())
}

@Test func natTurnsUdpSegmentationIntoIndependentHostDatagrams() throws {
  let guest = Guest()
  let payload = pattern(2_600)
  var frame = guest.configuration.gatewayMac + guest.mac + put(UInt16(0x0800))
  // A UDP_GRO-style superframe's own IP and UDP lengths need not name all
  // of the train; the virtio segmentation metadata does. The NAT must not
  // treat only the first UDP-length portion and drop the rest.
  frame += [0x45, 0, 0, 28, 0, 1, 0x40, 0, 64, 17, 0, 0]
  frame += put(guest.configuration.guest) + put(guest.remote)
  frame += put(guest.port) + put(UInt16(53)) + put(UInt16(1_008)) + [0, 0]
  frame += payload
  guest.nat.transmit(
    NetTxPacket(
      frame: frame, checksumStart: 34, checksumOffset: 6, gsoType: 5,
      headerLength: 42, segmentSize: 1_000))

  let socket = try #require(guest.sockets.order.last)
  let sent = try #require(guest.sockets.datagrams[socket]?.sent)
  #expect(sent.count == 3)
  #expect(sent.allSatisfy { $0.address == guest.remote && $0.port == 53 })
  #expect(sent.flatMap { $0.bytes } == payload)
  #expect(sent.map { $0.bytes.count } == [1_000, 1_000, 600])
}
