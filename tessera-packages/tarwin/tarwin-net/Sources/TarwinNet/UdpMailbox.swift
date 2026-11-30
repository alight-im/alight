public enum DatagramAdmission { case ignored, denied, full, queued, reassembling }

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
  public private(set) var closed = false, count = 0, bytesQueued = 0
  /// EndpointInfo payload counters. bytesSent is application payload the
  /// endpoint accepted for transmission; bytesReceived is payload actually
  /// delivered by a non-peek receive operation. Queue admission alone and
  /// close-time drops count neither.
  public private(set) var bytesSent: UInt64 = 0, bytesReceived: UInt64 = 0
  /// MSG_MORE accumulation: fragments share one fixed destination and are
  /// emitted as one datagram by the first fragment without More.
  var corked: (destination: [UInt8], port: UInt16, payload: [UInt8])?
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
  private var slots: [UdpMessage?], head = 0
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
    slots = .init(repeating: nil, count: packets)
  }
  func acceptsIo(object: UInt64) -> Bool { object == koid && !closed }

  var receiveBufferBytes: Int { byteLimit }
  func setReceiveBufferBytes(_ bytes: Int) { byteLimit = bytes }

  /// Append one cork fragment. A nil successful result means More is set
  /// and emission is deferred; a non-nil result is the complete payload to
  /// emit now. Destination changes or overflow reject without mutating the
  /// accumulation, matching socket cork's single-packet meaning.
  func applyCork(
    destination: [UInt8], port: UInt16, chunk: [UInt8], more: Bool
  ) -> (emit: [UInt8]?, error: UInt32) {
    var combined = chunk
    if let pending = corked {
      guard pending.destination == destination, pending.port == port else { return (nil, 1) }
      guard pending.payload.count + chunk.count <= 65527 else { return (nil, 1) }
      combined = pending.payload + chunk
    }
    if more {
      corked = (destination, port, combined)
      return (nil, 0)
    }
    corked = nil
    return (combined, 0)
  }
  func message(at offset: Int) -> UdpMessage {
    precondition(offset >= 0 && offset < count)
    return slots[(head + offset) % slots.count]!
  }
  func dequeue(deliveredBytes: Int? = nil) {
    precondition(count > 0)
    if let deliveredBytes { bytesReceived += UInt64(deliveredBytes) }
    bytesQueued -= slots[head]!.bytes.count
    slots[head] = nil
    head = (head + 1) % slots.count
    count -= 1
  }
  func noteSent(bytes: Int) { bytesSent += UInt64(bytes) }
  func noteReceived(bytes: Int) { bytesReceived += UInt64(bytes) }
  public func close() {
    closed = true
    while count != 0 { dequeue() }
    egress.clear()
    corked = nil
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
    guard !closed, self.interface == interface, self.epoch == epoch,
      case .accepted(let d) = decodeUdp(ip, checksumValidated: checksumValidated),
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
    guard count < slots.count, d.length <= byteLimit - bytesQueued else { return .full }
    let source = d.family == .v4 ? 12..<16 : 8..<24
    slots[(head + count) % slots.count] = UdpMessage(
      bytes: Array(ip[d.payload..<d.payload + d.length]),
      source: Array(ip[source]), sourcePort: d.sourcePort, receivedAt: now)
    bytesQueued += d.length
    count += 1
    return .queued
  }
}
