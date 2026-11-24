enum UdpIcmpErrorClass { case fatal, extended, pathMtu }

/// Linux UDP's family-specific fatal/transient classification. Fatal errors
/// reach the endpoint without ReceiveErrorQueue; extended errors require it.
/// Fragmentation-needed is separate because it is an EMSGSIZE/PMTU diagnostic
/// the endpoint completion surface cannot represent.
func udpIcmpErrorClass(family: IpFamily, kind: IcmpErrorKind) -> UdpIcmpErrorClass {
  switch kind {
  case .protocolUnreachable, .portUnreachable, .administrativelyProhibited:
    return .fatal
  case .networkUnreachable, .hostUnreachable, .timeExceeded:
    return .extended
  case .fragmentationNeeded:
    return .pathMtu
  case .other(let code):
    if family == .v4 {
      // RFC 1122/Linux: source-route and TOS unreachables are transient;
      // network/host unknown, isolated and precedence failures are fatal.
      switch code {
      case 6, 7, 8, 14, 15: return .fatal
      default: return .extended
      }
    }
    // ICMPv6 destination-unreachable defaults fatal outside the table;
    // only reserved code 2 shares the nonfatal host-unreachable treatment.
    return code == 2 ? .extended : .fatal
  }
}

struct UdpMessage {
  let bytes: [UInt8], source: [UInt8], sourcePort: UInt16, receivedAt: UInt64
}

/// A direct fill waiting for its operation's serialized completion pass.
/// Payload bytes are already in user memory; only metadata remains here.
struct DirectDatagramCompletion {
  let token: UInt64
  let bytes: Int
  let truncated: Bool
  let fault: Bool
  let source: [UInt8]
  let sourcePort: UInt16
  let receivedAt: UInt64
}

/// The network worker serializes admission, reads and revocation. The object
/// is bound to one authorized interface generation, not just an address.
public final class UdpMailbox: EndpointPayload {
  /// Interface checksum-offload consumption for transmit: when the
  /// interface completes UDP checksums in hardware, datagrams are encoded
  /// partial and the TX ring entry carries the offload request bit.
  public var checksumOffload = false
  public let koid: UInt64, epoch: UInt64, interface: UInt32
  var binding: UdpEndpoint
  private var byteLimit: Int
  var egress: DatagramEgress
  public var receiveTimestamps = false
  /// ReceiveErrorQueue: transient ICMP errors are extended diagnostics and
  /// are recorded only while this socket option is enabled.
  public var receiveErrorQueue = false
  public private(set) var closed = false
  /// EndpointInfo payload counters. bytesSent is application payload the
  /// endpoint accepted for transmission; bytesReceived is payload actually
  /// delivered by a non-peek receive operation. Queue admission alone and
  /// close-time drops count neither.
  public private(set) var bytesSent: UInt64 = 0, bytesReceived: UInt64 = 0
  /// MSG_MORE accumulation (`DatagramCork`): fragments share one fixed
  /// destination and are emitted as one datagram by the first fragment
  /// without More. The bytes grow with the fragments held.
  private(set) var cork = DatagramCork()
  private var corkBytes: [UInt8] = []
  /// The most recent ICMP hard error quoting this endpoint's traffic.
  /// Socket semantics: the next operation consumes it — take semantics,
  /// never a queue (RFC 1122 §4.1.3.3 asynchronous errors are merged).
  public private(set) var icmpError: (kind: IcmpErrorKind, at: UInt64, extended: Bool)?
  public func recordIcmpError(_ kind: IcmpErrorKind, at now: UInt64, extended: Bool) {
    icmpError = (kind, now, extended)
  }
  public func takeIcmpError() -> IcmpErrorKind? {
    defer { icmpError = nil }
    return icmpError?.kind
  }
  private let packets: Int
  private var queue: MessageQueue
  public var count: Int { queue.count }
  public var bytesQueued: Int { queue.bytesQueued }
  /// One-shot registered destinations (`DirectReceiveList`) and the write
  /// of each, by token. The packet-slot count also bounds registrations and
  /// untaken completions together; payload bytes never occupy mailbox
  /// storage. The words are empty until the first registration.
  private var directWords: [UInt64] = []
  private var directWrites: [UInt64: (ArraySlice<UInt8>) -> Bool] = [:]
  public init?(
    koid: UInt64, binding: UdpEndpoint, interface: UInt32, epoch: UInt64, packets: Int, bytes: Int
  ) {
    let width = binding.family == .v4 ? 4 : 16
    guard koid != 0, binding.process != 0, binding.port != 0, !binding.closed,
      binding.receives.isEmpty,
      binding.local.isEmpty || binding.local.count == width,
      binding.peer.isEmpty || binding.peer.count == width,
      interface != 0, binding.interfaceId == 0 || binding.interfaceId == UInt64(interface),
      epoch != 0, (1...4096).contains(packets), (0...16 * 1024 * 1024).contains(bytes)
    else { return nil }
    self.koid = koid
    self.binding = binding
    self.interface = interface
    self.epoch = epoch
    byteLimit = bytes
    egress = DatagramEgress(packets: packets, bytes: bytes)
    self.packets = packets
    queue = MessageQueue(packets: packets)
  }
  func acceptsIo(object: UInt64) -> Bool { object == koid && !closed }

  private func withDirect<R>(_ body: (DirectReceiveList?) -> R) -> R {
    directWords.withUnsafeMutableBufferPointer { body(DirectReceiveList(attaching: $0)) }
  }

  var directReceiveCount: Int { withDirect { $0?.registered ?? 0 } }

  /// Register one direct destination. false means closed, duplicate token,
  /// or the bounded ring metadata is full. Registration is one-shot: input
  /// removes the entry before writing, so a fault can never write twice.
  @discardableResult
  func postDirectReceive(
    token: UInt64, capacity: Int, write: @escaping (ArraySlice<UInt8>) -> Bool
  ) -> Bool {
    guard !closed else { return false }
    if directWords.isEmpty {
      directWords = [UInt64](
        repeating: 0, count: DirectReceiveList.storageWords(capacity: packets)!)
      directWords.withUnsafeMutableBufferPointer {
        _ = DirectReceiveList(formatting: $0, capacity: packets)
      }
    }
    guard withDirect({ $0?.post(token: token, capacity: capacity) ?? false }) else { return false }
    directWrites[token] = write
    return true
  }

  /// Withdraw a still-unfilled registration. A filled entry is already
  /// committed and must report through takeDirectCompletion instead.
  @discardableResult
  func withdrawDirectReceive(token: UInt64) -> Bool {
    guard withDirect({ $0?.withdraw(token: token) ?? false }) else { return false }
    directWrites[token] = nil
    return true
  }

  /// Consume one direct completion for its operation. Payload delivery is
  /// counted here, exactly once, because the bytes became user-visible when
  /// input filled the registered memory rather than when the kernel queued them.
  func takeDirectCompletion(token: UInt64) -> DirectDatagramCompletion? {
    guard let completion = withDirect({ $0?.takeCompletion(token: token) }) else { return nil }
    if !completion.fault { bytesReceived += UInt64(completion.bytes) }
    return DirectDatagramCompletion(
      token: token, bytes: completion.bytes, truncated: completion.truncated,
      fault: completion.fault, source: completion.origin.source.bytes,
      sourcePort: completion.origin.sourcePort, receivedAt: completion.origin.receivedAt)
  }

  var receiveBufferBytes: Int { byteLimit }
  func setReceiveBufferBytes(_ bytes: Int) { byteLimit = bytes }

  /// Append one cork fragment. A nil successful result means More is set
  /// and emission is deferred; a non-nil result is the complete payload to
  /// emit now. Destination changes or overflow reject without mutating the
  /// accumulation, matching socket cork's single-packet meaning.
  func applyCork(
    destination: [UInt8], port: UInt16, chunk: [UInt8], more: Bool
  ) -> (emit: [UInt8]?, error: UInt32) {
    guard let address = NetAddress(destination),
      cork.admits(chunk.count, destination: address, port: port, capacity: .max) == .held
    else { return (nil, 1) }
    let needed = cork.length + chunk.count
    if corkBytes.count < needed {
      corkBytes.append(
        contentsOf: repeatElement(0, count: max(needed, 2 * corkBytes.count, 256) - corkBytes.count))
    }
    let held = corkBytes.withUnsafeMutableBytes { storage in
      chunk.withPacketBytes { cork.append($0, destination: address, port: port, in: storage) }
    }
    precondition(held == .held, "an admitted fragment fits the grown bytes")
    return more ? (nil, 0) : (takeCork(), 0)
  }
  /// The fragments held, which are then forgotten; nil when none is held.
  func takeCork() -> [UInt8]? {
    guard cork.isHeld else { return nil }
    let payload = Array(corkBytes[..<cork.length])
    cork.clear()
    return payload
  }
  func message(at offset: Int) -> UdpMessage {
    precondition(offset >= 0 && offset < count)
    let held = queue.message(at: offset)
    return UdpMessage(
      bytes: held.bytes, source: held.origin.source.bytes, sourcePort: held.origin.sourcePort,
      receivedAt: held.origin.receivedAt)
  }
  func dequeue(deliveredBytes: Int? = nil) {
    precondition(count > 0)
    if let deliveredBytes { bytesReceived += UInt64(deliveredBytes) }
    queue.removeFirst()
  }
  func noteSent(bytes: Int) { bytesSent += UInt64(bytes) }
  func noteReceived(bytes: Int) { bytesReceived += UInt64(bytes) }
  public func close() {
    closed = true
    queue.removeAll()
    withDirect { $0?.removeAll() }
    directWrites.removeAll()
    egress.clear()
    cork.clear()
  }
  /// Endpoint multicast membership mutation. The pump owns the wire-side
  /// IGMP/MLD reporting these imply; this is only the endpoint state.
  @discardableResult
  public func joinGroup(_ group: [UInt8]) -> Bool { binding.join(group) }
  @discardableResult
  public func leaveGroup(_ group: [UInt8]) -> Bool { binding.leave(group) }
  /// Admit only whole, validated messages; a zero-length payload still costs
  /// one queue slot. Never retain padding or the input driver's frame storage.
  public func input(
    _ ip: [UInt8], interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, [UInt8]) -> Bool, looped: Bool = false,
    checksumValidated: Bool = false
  ) -> DatagramAdmission {
    guard case .accepted(let d) = decodeUdp(ip, checksumValidated: checksumValidated)
    else { return .ignored }
    return inputAccepted(
      ip, datagram: d, interface: interface, epoch: epoch, at: now,
      permit: permit, looped: looped)
  }

  /// Admission with wire decode already performed by the demux owner. The
  /// network pump uses this fast path so a replicated multicast packet is
  /// checksummed once rather than once per candidate endpoint.
  func inputAccepted(
    _ ip: [UInt8], datagram d: Datagram, interface: UInt32, epoch: UInt64, at now: UInt64,
    permit: (UInt64, UInt32, [UInt8]) -> Bool, looped: Bool = false
  ) -> DatagramAdmission {
    guard !closed, self.interface == interface, self.epoch == epoch,
      binding.matches(d, ip, UInt64(interface))
    else { return .ignored }
    // IP_MULTICAST_LOOP enforcement: a looped multicast copy whose source
    // port is this endpoint's own suppresses delivery here when the
    // endpoint disabled loop. The looped signal is what makes this exact —
    // wire frames can carry the same source port from a genuine peer and
    // must never be suppressed; only the interface's own reflection can.
    if looped, !binding.multicastLoop, d.sourcePort == binding.port {
      let v4 = ip[0] >> 4 == 4
      let multicast =
        v4 ? ip[16] & 0xf0 == 224 : ip[24] == 0xff
      if multicast { return .ignored }
    }
    guard permit(binding.process, interface, ip) else { return .denied }
    // ReceiveBuffer remains the endpoint admission budget even when a
    // registered destination removes the kernel payload copy. A fault
    // consumes the datagram with the one-shot registration: requeueing
    // bytes after a partial user write would duplicate payload in memory
    // the caller may already have observed.
    let family = d.family
    return ip.withPacketBytes { view in
      guard let payload = view.slice(d.payload, d.length),
        let source = NetAddress(view, at: family == .v4 ? 12 : 8, family: family)
      else { return .ignored }
      let origin = MessageOrigin(source: source, sourcePort: d.sourcePort, receivedAt: now)
      return directWords.withUnsafeMutableBufferPointer { words in
        queue.admit(
          payload, origin: origin, budget: byteLimit,
          direct: DirectReceiveList(attaching: words)
        ) { token, bytes in
          guard let write = directWrites.removeValue(forKey: token) else { return false }
          return write(ip[d.payload..<d.payload + bytes.count])
        }
      }
    }
  }
}
extension UdpMailbox {
  /// Under the endpoint's worker lock. Pacing / neighbor resolution belongs
  /// to publish. It takes ownership only on success. Never reroute stale TX.
  public func publish(
    interface: UInt32, epoch: UInt64, permit: (UInt64, UdpRoute) -> Bool,
    send: (UdpRoute, [UInt8]) -> Bool
  ) -> DatagramPublish {
    publish(interface: interface, epoch: epoch, permit: permit) { route, ip, _ in send(route, ip) }
  }
  /// The same, for a composition that paces: `send` is also given the
  /// packet's transmit time (zero for none), which it queues the packet by.
  /// Sends reach here with a time only when their operation began with
  /// `transmitTimes`.
  public func publish(
    interface: UInt32, epoch: UInt64, permit: (UInt64, UdpRoute) -> Bool,
    send: (UdpRoute, [UInt8], UInt64) -> Bool
  ) -> DatagramPublish {
    guard !closed, egress.count > 0 else { return .empty }
    guard interface == self.interface, epoch == self.epoch else { return .denied }
    let process = binding.process
    return egress.publish(permit: { permit(process, $0) }, send: send)
  }
}
