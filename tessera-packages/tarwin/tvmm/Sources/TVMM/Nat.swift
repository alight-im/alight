// The network a NAT attachment gives a guest (Tarwin §24.3, "NAT by
// default"; decision VM-048): a private IPv4 link whose only other station
// is this engine. It answers address resolution, leases the guest its
// address, and carries the guest's TCP connections, UDP datagrams and echo
// requests on host sockets, so that the world sees the host's address and
// nothing reaches the guest that the guest did not ask for.
//
// The engine is the guest's peer for TCP: it ends each connection here and
// opens one of the host's to the same destination. Bytes are held, never
// frames. Toward the guest a segment is cut when the device has a buffer
// for it; toward the host what the socket refuses is held within the
// window the guest was told. Nothing is dropped between the two, and
// memory per connection is bounded.
//
// Everything runs on the machine lane. The engine owns no thread and no
// descriptor: `TvmmNatSockets` is the host.

/// The addresses of the link. All are host-order IPv4 words.
public struct TvmmNatConfiguration: Sendable {
  /// The link's network and prefix length.
  public var network: UInt32 = 0x0a00_0200
  public var prefix = 24
  /// The engine's own station: the guest's router.
  public var gateway: UInt32 = 0x0a00_0202
  /// The name server the guest is told; queries to it go to `resolver`.
  public var nameServer: UInt32 = 0x0a00_0203
  /// The address leased to the guest.
  public var guest: UInt32 = 0x0a00_020f
  public var gatewayMac: [UInt8] = [0x52, 0x55, 0x0a, 0x00, 0x02, 0x02]
  public var mtu = 1500
  /// The host's resolver; nil when the host has none.
  public var resolver: UInt32?
  /// Whether the guest reaches the host's own loopback services at the
  /// gateway address. Off unless the embedder asks: a guest has no claim
  /// on what the host serves to itself.
  public var hostLoopback = false
  public var streamLimit = 1024
  public var datagramLimit = 256
  /// The link's IPv6 half: stateless autoconfiguration,
  /// neighbour discovery and the family's forwarding. `streamLimit` and
  /// `datagramLimit` bound the two families together, so a guest cannot
  /// double its allowance by dual-stacking.
  public var ipv6 = TvmmNat6Configuration()

  public init() {}

  var mask: UInt32 { prefix == 0 ? 0 : ~UInt32(0) << UInt32(32 - prefix) }
  var broadcast: UInt32 { network | ~mask }
  var valid: Bool {
    (8...30).contains(prefix) && network & ~mask == 0 && gatewayMac.count == 6
      && gatewayMac[0] & 1 == 0 && (576...65_535).contains(mtu)
      && Set([gateway, nameServer, guest]).count == 3
      && [gateway, nameServer, guest].allSatisfy {
        $0 & mask == network && $0 != network && $0 != broadcast
      } && streamLimit > 0 && datagramLimit > 0
      && (!ipv6.enabled || ipv6.valid)
  }
}

public enum TvmmNatConnection: Equatable { case pending, connected, refused }
public enum TvmmNatReceive: Equatable { case data([UInt8]), none, end, failed }
public enum TvmmNatDatagramKind: Equatable, Sendable { case udp, echo }

/// The host's sockets, none of which ever blocks. A socket is named by the
/// number the host gave when it was opened, which the host never reuses.
public protocol TvmmNatSockets: AnyObject {
  /// Monotonic nanoseconds.
  func now() -> UInt64
  /// Start a TCP connection; nil when the host can open no more.
  func connect(address: UInt32, port: UInt16) -> UInt64?
  func connection(_ socket: UInt64) -> TvmmNatConnection
  /// How many of `bytes`, from the first, the socket took; nil when the
  /// connection is gone.
  func send(_ socket: UInt64, _ bytes: ArraySlice<UInt8>) -> Int?
  func receive(_ socket: UInt64, maximum: Int) -> TvmmNatReceive
  /// No more bytes will be sent; the peer may still send.
  func finish(_ socket: UInt64)
  func close(_ socket: UInt64)
  /// Which readiness of the socket `socketReady` is called for from now on.
  func watch(_ socket: UInt64, readable: Bool, writable: Bool)
  /// A socket for datagrams to any destination. An echo socket sends and
  /// receives ICMP echo messages, whose identifier is the host's.
  func open(_ kind: TvmmNatDatagramKind) -> UInt64?
  func send(_ socket: UInt64, to address: UInt32, port: UInt16, _ bytes: [UInt8]) -> Bool
  func receiveDatagram(_ socket: UInt64) -> (address: UInt32, port: UInt16, bytes: [UInt8])?
  /// Start a TCP connection to an IPv6 destination; nil when the host can
  /// open no more, or has no IPv6. These are protocol requirements, not
  /// only extension conveniences: anything less dispatches statically to
  /// the no-IPv6 default whatever the host implements.
  func connect6(address: Nat6Address, port: UInt16) -> UInt64?
  /// A socket for IPv6 datagrams to any destination.
  func open6(_ kind: TvmmNatDatagramKind) -> UInt64?
  func send6(_ socket: UInt64, to address: Nat6Address, port: UInt16, _ bytes: [UInt8]) -> Bool
  func receiveDatagram6(_ socket: UInt64) -> (address: Nat6Address, port: UInt16, bytes: [UInt8])?
  /// The engine has a deadline now and had none: `tick` is to be called
  /// several times a second while `hasDeadline`.
  func deadlineArmed()
}

/// Bytes in order, taken from the front.
struct NatBytes {
  private var bytes: [UInt8] = []
  private var head = 0
  var count: Int { bytes.count - head }
  var isEmpty: Bool { count == 0 }
  mutating func append(_ more: ArraySlice<UInt8>) { bytes.append(contentsOf: more) }
  mutating func drop(_ n: Int) {
    head += n
    if head == bytes.count {
      bytes.removeAll(keepingCapacity: true)
      head = 0
    } else if head >= 1 << 16, head >= count {
      // The front is at least as long as what is kept: each byte is moved
      // at most once for each byte dropped.
      bytes.removeSubrange(0..<head)
      head = 0
    }
  }
  subscript(range: Range<Int>) -> ArraySlice<UInt8> {
    bytes[(head + range.lowerBound)..<(head + range.upperBound)]
  }
  var all: ArraySlice<UInt8> { bytes[head...] }
}

/// Keys in order of use, each operation constant: which datagram flow goes
/// when the table is full.
struct NatUseOrder<Key: Hashable> {
  private struct Link { var before: Key?, after: Key? }
  private var links: [Key: Link] = [:]
  private var oldest: Key?
  private var newest: Key?
  var count: Int { links.count }
  var first: Key? { oldest }

  mutating func touch(_ key: Key) {
    if newest == key { return }
    remove(key)
    links[key] = Link(before: newest, after: nil)
    if let newest { links[newest]!.after = key } else { oldest = key }
    newest = key
  }
  mutating func remove(_ key: Key) {
    guard let link = links.removeValue(forKey: key) else { return }
    if let before = link.before { links[before]!.after = link.after } else { oldest = link.after }
    if let after = link.after { links[after]!.before = link.before } else { newest = link.before }
  }
  mutating func removeAll() {
    links.removeAll()
    oldest = nil
    newest = nil
  }
}

/// The internet checksum's sum of `bytes` as big-endian words, unfolded.
func natSum(_ bytes: ArraySlice<UInt8>, _ initial: UInt32 = 0) -> UInt32 {
  var sum = UInt64(initial)
  bytes.withUnsafeBufferPointer { buffer in
    var index = 0
    while index + 1 < buffer.count {
      sum += UInt64(buffer[index]) << 8 | UInt64(buffer[index + 1])
      index += 2
    }
    if index < buffer.count { sum += UInt64(buffer[index]) << 8 }
  }
  while sum > 0xffff_ffff { sum = (sum & 0xffff_ffff) + (sum >> 32) }
  return UInt32(sum)
}
func natFold(_ sum: UInt32) -> UInt16 {
  var value = sum
  while value > 0xffff { value = (value & 0xffff) + (value >> 16) }
  return ~UInt16(value)
}

func natWord16(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt16 {
  let base = bytes.startIndex + at
  return UInt16(bytes[base]) << 8 | UInt16(bytes[base + 1])
}
func natWord32(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt32 {
  UInt32(natWord16(bytes, at)) << 16 | UInt32(natWord16(bytes, at + 2))
}
extension Array where Element == UInt8 {
  mutating func natPut16(_ value: UInt16) {
    append(UInt8(value >> 8))
    append(UInt8(truncatingIfNeeded: value))
  }
  mutating func natPut32(_ value: UInt32) {
    natPut16(UInt16(value >> 16))
    natPut16(UInt16(truncatingIfNeeded: value))
  }
  mutating func natSet16(_ at: Int, _ value: UInt16) {
    self[at] = UInt8(value >> 8)
    self[at + 1] = UInt8(truncatingIfNeeded: value)
  }
}

public final class TvmmNat {
  let configuration: TvmmNatConfiguration
  let sockets: any TvmmNatSockets
  /// Called when the engine has a frame for the guest and had none.
  public var onDeliverable: (() -> Void)?

  /// Whom frames are sent to: the station last heard, every station until
  /// one was.
  var guestMac: [UInt8] = [UInt8](repeating: 0xff, count: 6)
  var identification: UInt16 = 0

  /// Frames that are whole already: answers and datagrams. Bounded; what
  /// does not fit is lost, as on any link.
  private var frames: [[UInt8]] = []
  private var framesHead = 0
  static let frameLimit = 256

  // TCP (NatStream.swift).
  var streams: [NatStreamKey: NatStream] = [:]
  var streamOfSocket: [UInt64: NatStreamKey] = [:]
  /// Streams with a segment to send, each once.
  var ready: [NatStreamKey] = []
  var readyHead = 0
  /// Streams waiting to hear that what they sent arrived.
  var unacknowledged: Set<NatStreamKey> = []
  var sequenceSeed: UInt32 = 0x7456_4d4d

  // UDP and echo.
  struct DatagramKey: Hashable {
    var kind: TvmmNatDatagramKind
    var address: UInt32
    /// The guest's port, or its echo identifier.
    var port: UInt16
  }
  private var datagrams: [DatagramKey: UInt64] = [:]
  private var datagramOfSocket: [UInt64: DatagramKey] = [:]
  /// Sockets whose guest last asked the resolver as the name server.
  private var named: Set<UInt64> = []
  var datagramOrder = NatUseOrder<DatagramKey>()
  static let datagramsPerWake = 32

  // IPv6 (Nat6.swift).
  var datagrams6: [DatagramKey6: UInt64] = [:]
  var datagramOfSocket6: [UInt64: DatagramKey6] = [:]
  var datagramOrder6 = NatUseOrder<DatagramKey6>()
  /// Fragment identifications of the datagrams the engine itself
  /// fragments toward the guest.
  var identification6: UInt16 = 0
  /// When the next refreshed router advertisement is due; zero before
  /// the first tick of an active IPv6 link.
  var nextAdvertisement: UInt64 = 0
  /// Whether the guest has ever sent an IPv6 frame: the advertisement
  /// clock is lazy, so a machine whose guest never uses the family never
  /// pays a tick for it.
  var ipv6Active = false

  public init?(configuration: TvmmNatConfiguration, sockets: any TvmmNatSockets) {
    guard configuration.valid else { return nil }
    self.configuration = configuration
    self.sockets = sockets
  }

  public var hasDeadline: Bool { !unacknowledged.isEmpty || ipv6Active }
  var deliverable: Bool { framesHead < frames.count || readyHead < ready.count }

  /// Forget every flow: the guest's network device was reset.
  public func reset() {
    for socket in streamOfSocket.keys { sockets.close(socket) }
    for socket in datagramOfSocket.keys { sockets.close(socket) }
    streams.removeAll()
    streamOfSocket.removeAll()
    ready.removeAll()
    readyHead = 0
    unacknowledged.removeAll()
    datagrams.removeAll()
    datagramOfSocket.removeAll()
    named.removeAll()
    datagramOrder.removeAll()
    for socket in datagramOfSocket6.keys { sockets.close(socket) }
    datagrams6.removeAll()
    datagramOfSocket6.removeAll()
    datagramOrder6.removeAll()
    frames.removeAll()
    framesHead = 0
    ipv6Active = false
    nextAdvertisement = 0
  }

  // MARK: To the guest

  /// The next frame for the guest, of at most `maximumBytes`; nil when
  /// there is none now.
  public func receiveFrame(maximumBytes: Int) -> [UInt8]? {
    receivePacket(NetRxOffer(frameBytes: maximumBytes))?.frame
  }

  /// The next packet for a guest that takes what `offer` says (VM-057):
  /// with the checksum offered a connection's segments leave theirs to the
  /// guest, and with large packets offered a connection sends as much as
  /// the guest's window takes in one. Nil when there is none now, which
  /// includes a connection whose next segment `offer` has no room for: it
  /// stays due for a reader that has.
  public func receivePacket(_ offer: NetRxOffer) -> NetRxPacket? {
    // The reader is here: it needs no telling of what this call leaves.
    reading = true
    defer { reading = false }
    while framesHead < frames.count {
      let frame = frames[framesHead]
      frames[framesHead] = []
      framesHead += 1
      if framesHead == frames.count {
        frames.removeAll(keepingCapacity: true)
        framesHead = 0
      }
      if frame.count <= offer.frameBytes { return NetRxPacket(frame: frame) }
    }
    // Each connection that was due is asked once: one with no room for
    // its segment is due again, and is not asked again by this call.
    var due = ready.count - readyHead
    while due > 0, readyHead < ready.count {
      due -= 1
      let key = ready[readyHead]
      readyHead += 1
      if readyHead == ready.count {
        ready.removeAll(keepingCapacity: true)
        readyHead = 0
      }
      guard let stream = streams[key] else { continue }
      stream.queued = false
      let packet = segment(of: stream, offer: offer)
      settle(stream)
      if let packet { return packet }
    }
    return nil
  }

  private var reading = false

  func queue(_ frame: [UInt8]) {
    guard frames.count - framesHead < Self.frameLimit else { return }
    let idle = !deliverable
    frames.append(frame)
    if idle { onDeliverable?() }
  }

  func markReady(_ stream: NatStream) {
    guard !stream.queued else { return }
    let idle = !deliverable
    stream.queued = true
    ready.append(stream.key)
    if idle, !reading { onDeliverable?() }
  }

  func ethernet(_ type: UInt16, to destination: [UInt8]? = nil) -> [UInt8] {
    var frame = destination ?? guestMac
    frame += configuration.gatewayMac
    frame.natPut16(type)
    return frame
  }

  /// One IPv4 packet as a frame, with its header checksum.
  func packet(
    proto: UInt8, source: UInt32, destination: UInt32, payload: ArraySlice<UInt8>,
    identification: UInt16? = nil, fragment: UInt16 = 0, to mac: [UInt8]? = nil
  ) -> [UInt8] {
    var frame = ethernet(0x0800, to: mac)
    frame.reserveCapacity(34 + payload.count)
    let start = frame.count
    frame += [0x45, 0]
    frame.natPut16(UInt16(20 + payload.count))
    if let identification {
      frame.natPut16(identification)
    } else {
      self.identification &+= 1
      frame.natPut16(self.identification)
    }
    frame.natPut16(fragment)
    frame += [64, proto, 0, 0]
    frame.natPut32(source)
    frame.natPut32(destination)
    frame.natSet16(start + 10, natFold(natSum(frame[start...])))
    frame += payload
    return frame
  }

  /// Queue a datagram's packets: one, or fragments of it when it is longer
  /// than the link carries.
  private func deliver(
    proto: UInt8, source: UInt32, destination: UInt32, payload: [UInt8], to mac: [UInt8]? = nil
  ) {
    let room = (configuration.mtu - 20) & ~7
    guard payload.count <= 65_515 else { return }
    if payload.count <= configuration.mtu - 20 {
      queue(packet(proto: proto, source: source, destination: destination, payload: payload[...], to: mac))
      return
    }
    identification &+= 1
    var offset = 0
    while offset < payload.count {
      let end = min(offset + room, payload.count)
      let more: UInt16 = end < payload.count ? 0x2000 : 0
      queue(
        packet(
          proto: proto, source: source, destination: destination, payload: payload[offset..<end],
          identification: identification, fragment: more | UInt16(offset / 8), to: mac))
      offset = end
    }
  }

  private func pseudoSum(_ proto: UInt8, _ source: UInt32, _ destination: UInt32, _ length: Int)
    -> UInt32
  {
    var sum = UInt64(source >> 16) + UInt64(source & 0xffff)
    sum += UInt64(destination >> 16) + UInt64(destination & 0xffff)
    sum += UInt64(proto) + UInt64(length)
    return UInt32(sum)
  }

  /// A transport message with its checksum over the pseudo-header set at
  /// `checksumAt`.
  func sealed(
    _ message: [UInt8], proto: UInt8, source: UInt32, destination: UInt32, checksumAt: Int
  ) -> [UInt8] {
    var message = message
    let sum = natFold(natSum(message[...], pseudoSum(proto, source, destination, message.count)))
    // UDP sends an all-ones checksum for a computed zero.
    message.natSet16(checksumAt, proto == 17 && sum == 0 ? 0xffff : sum)
    return message
  }

  /// A transport message whose checksum field holds the sum of the
  /// pseudo-header alone, for a reader that adds the rest (virtio 1.3
  /// §5.1.6.4.1).
  func unsealed(
    _ message: [UInt8], proto: UInt8, source: UInt32, destination: UInt32, checksumAt: Int
  ) -> [UInt8] {
    var message = message
    message.natSet16(checksumAt, ~natFold(pseudoSum(proto, source, destination, message.count)))
    return message
  }

  // MARK: From the guest

  /// A frame the guest sent.
  public func transmit(_ sent: NetTxPacket) {
    // The NAT terminates UDP in host sockets, so it cannot forward one
    // UDP_L4 superframe as one socket datagram. Expand it into the exact
    // independent wire datagrams first; each then takes the ordinary IPv4
    // path with its own length and checksum. A malformed superframe is
    // link noise after the device accepted ownership, as a bad frame is.
    if sent.gsoType & 0x7f == 5 {
      guard let frames = sent.plainFrames() else { return }
      for frame in frames { transmit(NetTxPacket(frame: frame)) }
      return
    }
    let frame = sent.frame
    guard frame.count >= 14, frame[6] & 1 == 0 else { return }
    let type = UInt16(frame[12]) << 8 | UInt16(frame[13])
    switch type {
    case 0x0806:
      guestMac = Array(frame[6..<12])
      addressResolution(frame[14...])
    case 0x0800:
      guestMac = Array(frame[6..<12])
      internet(frame[14...], segmented: sent.gsoType != 0)
    case 0x86dd:
      guestMac = Array(frame[6..<12])
      internet6(frame[14...], segmented: sent.gsoType != 0)
    default: break  // Other families: the link carries IPv4 and IPv6.
    }
  }

  private func addressResolution(_ body: ArraySlice<UInt8>) {
    // An Ethernet/IPv4 request for a station that is not the asker's own.
    guard body.count >= 28, natWord16(body, 0) == 1, natWord16(body, 2) == 0x0800,
      body[body.startIndex + 4] == 6, body[body.startIndex + 5] == 4, natWord16(body, 6) == 1
    else { return }
    let sender = natWord32(body, 14)
    let target = natWord32(body, 24)
    guard target != sender, target == configuration.gateway || target == configuration.nameServer
    else { return }
    var frame = ethernet(0x0806)
    frame += [0, 1, 8, 0, 6, 4, 0, 2]
    frame += configuration.gatewayMac
    frame.natPut32(target)
    frame += body[(body.startIndex + 8)..<(body.startIndex + 18)]
    queue(frame)
  }

  private func internet(_ body: ArraySlice<UInt8>, segmented: Bool) {
    guard body.count >= 20, body[body.startIndex] >> 4 == 4 else { return }
    let headerLength = Int(body[body.startIndex] & 15) * 4
    let stated = Int(natWord16(body, 2))
    // A segmented packet is as long as its frame, whatever its header says.
    let total = segmented ? body.count : stated
    guard headerLength >= 20, total >= headerLength, total <= body.count else { return }
    // Fragments are not put together: no datagram of a fragment is known.
    guard natWord16(body, 6) & 0x3fff == 0 else { return }
    let source = natWord32(body, 12)
    let destination = natWord32(body, 16)
    let payload = body[(body.startIndex + headerLength)..<(body.startIndex + total)]
    switch body[body.startIndex + 9] {
    case 6: stream(source: source, destination: destination, payload)
    case 17: datagram(source: source, destination: destination, payload)
    case 1: echo(source: source, destination: destination, payload)
    default: break
    }
  }

  /// Where a guest's destination is on the host's side; nil for one that
  /// is nowhere.
  func route(_ destination: UInt32, port: UInt16) -> UInt32? {
    // The name server is the resolver's name service and nothing else of
    // the resolver's host, which is often this one.
    if destination == configuration.nameServer {
      return port == Self.namePort ? configuration.resolver : nil
    }
    if destination == configuration.gateway {
      return configuration.hostLoopback ? 0x7f00_0001 : nil
    }
    let top = destination >> 24
    guard destination & configuration.mask != configuration.network, top != 0, top != 127,
      top < 224
    else { return nil }
    return destination
  }

  static let namePort: UInt16 = 53

  /// The address the guest knows a datagram's sender by: the one it sent
  /// to. A guest that asks the resolver by its own address is answered
  /// from that address.
  private func guestView(_ address: UInt32, port: UInt16, on socket: UInt64) -> UInt32 {
    if address == configuration.resolver, port == Self.namePort, named.contains(socket) {
      return configuration.nameServer
    }
    if address == 0x7f00_0001, configuration.hostLoopback { return configuration.gateway }
    return address
  }

  // MARK: Datagrams

  private func datagram(source: UInt32, destination: UInt32, _ message: ArraySlice<UInt8>) {
    guard message.count >= 8, Int(natWord16(message, 4)) >= 8,
      Int(natWord16(message, 4)) <= message.count
    else { return }
    let sourcePort = natWord16(message, 0)
    let port = natWord16(message, 2)
    let payload = message[(message.startIndex + 8)..<(message.startIndex + Int(natWord16(message, 4)))]
    if port == 67, sourcePort == 68 {
      lease(payload)
      return
    }
    guard source == configuration.guest, port != 0, let address = route(destination, port: port),
      let socket = datagramSocket(DatagramKey(kind: .udp, address: source, port: sourcePort))
    else { return }
    if destination == configuration.nameServer {
      named.insert(socket)
    } else if address == configuration.resolver, port == Self.namePort {
      named.remove(socket)
    }
    _ = sockets.send(socket, to: address, port: port, Array(payload))
  }

  private func echo(source: UInt32, destination: UInt32, _ message: ArraySlice<UInt8>) {
    // An echo request, whose checksum the reply's follows from.
    guard message.count >= 8, message[message.startIndex] == 8, message[message.startIndex + 1] == 0,
      source == configuration.guest
    else { return }
    if destination == configuration.gateway || destination == configuration.nameServer {
      var reply = Array(message)
      reply[0] = 0
      reply.natSet16(2, 0)
      reply.natSet16(2, natFold(natSum(reply[...])))
      deliver(proto: 1, source: destination, destination: source, payload: reply)
      return
    }
    guard let address = route(destination, port: 0),
      let socket = datagramSocket(
        DatagramKey(kind: .echo, address: source, port: natWord16(message, 4)))
    else { return }
    _ = sockets.send(socket, to: address, port: 0, Array(message))
  }

  /// The socket of a guest port, opened at its first datagram. A full
  /// table gives up the flow that has been quiet longest.
  private func datagramSocket(_ key: DatagramKey) -> UInt64? {
    if let socket = datagrams[key] {
      datagramOrder.touch(key)
      return socket
    }
    if datagramOrder.count + datagramOrder6.count >= configuration.datagramLimit {
      if let oldest = datagramOrder.first {
        closeDatagram(oldest)
      } else if let oldest = datagramOrder6.first {
        closeDatagram6(oldest)
      }
    }
    guard let socket = sockets.open(key.kind) else { return nil }
    datagrams[key] = socket
    datagramOfSocket[socket] = key
    datagramOrder.touch(key)
    sockets.watch(socket, readable: true, writable: false)
    return socket
  }

  /// The number of IPv4 flows in the shared datagram table, for the
  /// IPv6 half's shared-limit accounting.
  var datagramOrderCount4: Int { datagramOrder.count }
  /// The longest-quiet IPv4 flow, for the IPv6 half's shared-limit
  /// eviction when its own table has nothing to give up.
  var oldestDatagram4: DatagramKey? { datagramOrder.first }

  func closeDatagram(_ key: DatagramKey) {
    guard let socket = datagrams.removeValue(forKey: key) else { return }
    datagramOfSocket.removeValue(forKey: socket)
    named.remove(socket)
    datagramOrder.remove(key)
    sockets.close(socket)
  }

  private func datagramsReady(_ socket: UInt64, _ key: DatagramKey) {
    for _ in 0..<Self.datagramsPerWake {
      guard let (address, port, bytes) = sockets.receiveDatagram(socket) else { return }
      datagramOrder.touch(key)
      let source = guestView(address, port: port, on: socket)
      switch key.kind {
      case .udp:
        guard bytes.count <= 65_507 else { continue }
        var message: [UInt8] = []
        message.reserveCapacity(8 + bytes.count)
        message.natPut16(port)
        message.natPut16(key.port)
        message.natPut16(UInt16(8 + bytes.count))
        message.natPut16(0)
        message += bytes
        deliver(
          proto: 17, source: source, destination: key.address,
          payload: sealed(message, proto: 17, source: source, destination: key.address, checksumAt: 6))
      case .echo:
        // An echo reply, under the identifier the guest sent.
        guard bytes.count >= 8, bytes[0] == 0 else { continue }
        var reply = bytes
        reply.natSet16(4, key.port)
        reply.natSet16(2, 0)
        reply.natSet16(2, natFold(natSum(reply[...])))
        deliver(proto: 1, source: source, destination: key.address, payload: reply)
      }
    }
  }

  // MARK: The lease

  /// DHCP: the guest is offered, and then holds, the one address.
  private func lease(_ request: ArraySlice<UInt8>) {
    let base = request.startIndex
    guard request.count >= 240, request[base] == 1, request[base + 1] == 1, request[base + 2] == 6,
      natWord32(request, 236) == 0x6382_5363
    else { return }
    var kind: UInt8 = 0
    var requested: UInt32?
    var server: UInt32?
    var at = base + 240
    while at < request.endIndex, request[at] != 255 {
      if request[at] == 0 {
        at += 1
        continue
      }
      guard at + 1 < request.endIndex, at + 2 + Int(request[at + 1]) <= request.endIndex else {
        return
      }
      let length = Int(request[at + 1])
      let value = request[(at + 2)..<(at + 2 + length)]
      switch (request[at], length) {
      case (53, 1): kind = value[value.startIndex]
      case (50, 4): requested = natWord32(value, 0)
      case (54, 4): server = natWord32(value, 0)
      default: break
      }
      at += 2 + length
    }
    let client = natWord32(request, 12)
    var answer: UInt8
    switch kind {
    case 1: answer = 2  // discover: offer
    case 3:  // request: acknowledge the one address, refuse any other
      if let server, server != configuration.gateway { return }
      let wanted = requested ?? client
      answer = wanted == configuration.guest ? 5 : 6
    case 8: answer = 5  // inform
    default: return
    }
    var reply: [UInt8] = [2, 1, 6, 0]
    reply += request[(base + 4)..<(base + 8)]  // transaction
    reply += [0, 0]
    reply += request[(base + 10)..<(base + 12)]  // flags
    reply.natPut32(kind == 8 ? client : 0)
    reply.natPut32(answer == 5 && kind != 8 || answer == 2 ? configuration.guest : 0)
    reply.natPut32(configuration.gateway)
    reply.natPut32(0)
    reply += request[(base + 28)..<(base + 44)]  // client hardware address
    reply += [UInt8](repeating: 0, count: 192)
    reply.natPut32(0x6382_5363)
    reply += [53, 1, answer, 54, 4]
    reply.natPut32(configuration.gateway)
    if answer != 6 {
      if kind != 8 { reply += [51, 4, 0xff, 0xff, 0xff, 0xff] }  // the lease does not end
      reply += [1, 4]
      reply.natPut32(configuration.mask)
      reply += [3, 4]
      reply.natPut32(configuration.gateway)
      if configuration.resolver != nil {
        reply += [6, 4]
        reply.natPut32(configuration.nameServer)
      }
      reply += [26, 2]
      reply.natPut16(UInt16(configuration.mtu))
    }
    reply.append(255)
    var message: [UInt8] = []
    message.natPut16(67)
    message.natPut16(68)
    message.natPut16(UInt16(8 + reply.count))
    message.natPut16(0)
    message += reply
    // To every station: the client has no address to be reached at yet.
    let everyone: UInt32 = 0xffff_ffff
    deliver(
      proto: 17, source: configuration.gateway, destination: everyone,
      payload: sealed(
        message, proto: 17, source: configuration.gateway, destination: everyone, checksumAt: 6),
      to: [UInt8](repeating: 0xff, count: 6))
  }

  // MARK: The host's side

  /// A socket became ready in a way it is watched for, or failed.
  public func socketReady(_ socket: UInt64, readable: Bool, writable: Bool, failed: Bool) {
    if let key = streamOfSocket[socket], let stream = streams[key] {
      streamReady(stream, readable: readable, writable: writable, failed: failed)
    } else if let key = datagramOfSocket[socket] {
      // A failure is read like a datagram: reading is what clears it.
      if readable || failed { datagramsReady(socket, key) }
    } else if let key = datagramOfSocket6[socket] {
      if readable || failed { datagramsReady6(socket, key) }
    }
  }

  /// Time passed. Looks at streams with something unacknowledged and at
  /// the IPv6 link's advertisement clock.
  public func tick() {
    let now = sockets.now()
    tick6(now: now)
    guard !unacknowledged.isEmpty else { return }
    for key in Array(unacknowledged) {
      if let stream = streams[key] { timeout(stream, now: now) }
    }
  }
}
