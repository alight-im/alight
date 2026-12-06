#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Synchronization


private func systemClose(_ fd: Int32) -> Int32 {
  #if canImport(Darwin)
  Darwin.close(fd)
  #else
  Glibc.close(fd)
  #endif
}
private func systemSend(_ fd: Int32, _ bytes: UnsafeRawPointer?, _ count: Int, _ flags: Int32) -> Int {
  #if canImport(Darwin)
  Darwin.send(fd, bytes, count, flags)
  #else
  Glibc.send(fd, bytes, count, flags)
  #endif
}
private func systemShutdown(_ fd: Int32, _ how: Int32) -> Int32 {
  #if canImport(Darwin)
  Darwin.shutdown(fd, how)
  #else
  Glibc.shutdown(fd, how)
  #endif
}
private func systemAccept(
  _ fd: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ length: UnsafeMutablePointer<socklen_t>?
) -> Int32 {
  #if canImport(Darwin)
  Darwin.accept(fd, address, length)
  #else
  Glibc.accept(fd, address, length)
  #endif
}
private func systemSocket(_ family: Int32, _ type: Int32, _ proto: Int32) -> Int32 {
  #if canImport(Darwin)
  Darwin.socket(family, type, proto)
  #else
  Glibc.socket(family, type, proto)
  #endif
}
private func systemConnect(_ fd: Int32, _ address: UnsafePointer<sockaddr>?, _ length: socklen_t) -> Int32 {
  #if canImport(Darwin)
  Darwin.connect(fd, address, length)
  #else
  Glibc.connect(fd, address, length)
  #endif
}
private func systemListen(_ fd: Int32, _ backlog: Int32) -> Int32 {
  #if canImport(Darwin)
  Darwin.listen(fd, backlog)
  #else
  Glibc.listen(fd, backlog)
  #endif
}
private var streamSocketType: Int32 {
  #if os(Linux)
  Int32(SOCK_STREAM.rawValue)
  #else
  SOCK_STREAM
  #endif
}
private var datagramSocketType: Int32 {
  #if os(Linux)
  Int32(SOCK_DGRAM.rawValue)
  #else
  SOCK_DGRAM
  #endif
}
private var noSignalSendFlags: Int32 {
  #if os(macOS)
  0
  #else
  Int32(MSG_NOSIGNAL)
  #endif
}
private var tcpKeepAliveIdleOption: Int32 {
  #if os(macOS)
  TCP_KEEPALIVE
  #else
  TCP_KEEPIDLE
  #endif
}
#if os(macOS)
private typealias ControlLength = socklen_t
private typealias VectorLength = Int32
// Darwin keeps the RFC 3542 IPv6 constants behind a C compilation opt-in,
// while the kernel ABI values are stable. Use those values on Darwin; other
// system libraries expose their spellings directly.
private var ipv6ReceivePacketInfoOption: Int32 { 61 }
private var ipv6PacketInfoType: Int32 { 46 }
#else
private typealias ControlLength = Int
private typealias VectorLength = Int
private var ipv6ReceivePacketInfoOption: Int32 { Int32(IPV6_RECVPKTINFO) }
private var ipv6PacketInfoType: Int32 { Int32(IPV6_PKTINFO) }
#endif

/// Ancillary evidence accompanying one received packet. Destination packet
/// information is policy evidence for datagrams; timestamps are endpoint
/// metadata when the host timestamp option generated them. Absence of either
/// fact is absence of evidence, never a guessed value.
private struct ControlMetadata {
  var destination: NetAddress?
  var timestampNanoseconds: UInt64?
}

private func alignControlLength(_ length: Int) -> Int {
  #if os(macOS)
  // Darwin's CMSG_ALIGN is its 32-bit alignment even in the 64-bit ABI.
  let alignment = 4
  #else
  let alignment = MemoryLayout<Int>.stride
  #endif
  return (length + alignment - 1) & ~(alignment - 1)
}

/// Walk every well-formed control message rather than assuming one enabled
/// message kind. Datagram receives can carry destination packet information
/// and a timestamp in either order, and malformed trailing bytes must not
/// manufacture either fact.
private func controlMetadata(
  control: UnsafeRawPointer?, count: Int, family: NetAddress.Family
) -> ControlMetadata {
  var metadata = ControlMetadata()
  let headerLength = MemoryLayout<cmsghdr>.size
  guard let control, count >= headerLength else { return metadata }
  var offset = 0
  while offset + headerLength <= count {
    var header = cmsghdr()
    memcpy(&header, control.advanced(by: offset), headerLength)
    let messageLength = Int(header.cmsg_len)
    guard messageLength >= headerLength, offset + messageLength <= count else { break }
    let data = control.advanced(by: offset + headerLength)
    let dataLength = messageLength - headerLength

    let packetInfoLevel = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
    let packetInfoType = family == .v4 ? IP_PKTINFO : ipv6PacketInfoType
    if header.cmsg_level == packetInfoLevel, header.cmsg_type == packetInfoType {
      if family == .v4, dataLength >= MemoryLayout<in_pktinfo>.size {
        var info = in_pktinfo()
        memcpy(&info, data, MemoryLayout<in_pktinfo>.size)
        if let bytes = Swift.withUnsafeBytes(of: info.ipi_addr, { NetAddressBytes($0) }) {
          metadata.destination = NetAddress(bytes, port: 0)
        }
      } else if family == .v6, dataLength >= MemoryLayout<in6_pktinfo>.size {
        var info = in6_pktinfo()
        memcpy(&info, data, MemoryLayout<in6_pktinfo>.size)
        if let bytes = Swift.withUnsafeBytes(of: info.ipi6_addr, { NetAddressBytes($0) }) {
          metadata.destination = NetAddress(bytes, port: 0)
        }
      }
    }

    if header.cmsg_level == SOL_SOCKET, header.cmsg_type == Int32(SCM_TIMESTAMP),
      dataLength >= MemoryLayout<timeval>.size
    {
      var stamp = timeval()
      memcpy(&stamp, data, MemoryLayout<timeval>.size)
      let seconds = Int64(stamp.tv_sec)
      let microseconds = Int64(stamp.tv_usec)
      if seconds >= 0, microseconds >= 0, microseconds < 1_000_000 {
        metadata.timestampNanoseconds = UInt64(seconds) * 1_000_000_000 + UInt64(microseconds) * 1_000
      }
    }

    let advance = alignControlLength(messageLength)
    guard advance > 0 else { break }
    offset += advance
  }
  return metadata
}

/// One endpoint-local multicast membership. The port of the address type is
/// not part of a group; memberships are keyed by the group address and the
/// numeric interface choice alone.
private struct MulticastMembership: Hashable, Sendable {
  let group: NetAddress
  let interfaceIndex: UInt32
}

/// Fixed ancillary-data room for one datagram receive. Keeping it inline
/// avoids a heap allocation on every datagram while giving the control
/// header natural eight-byte alignment.
private struct ControlStorage {
  var words: (
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
    UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
  ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

/// Read or write one int-sized socket option. Hosted endpoint options are
/// mechanism settings of the backing socket, never authority: policy has
/// already decided whether the endpoint itself may exist or communicate.
private func socketIntOption(
  _ fd: Int32, level: Int32, option: Int32, set value: Int32?
) throws -> Int32 {
  var word = value ?? 0
  var length = socklen_t(MemoryLayout<Int32>.size)
  let rc = value == nil
    ? getsockopt(fd, level, option, &word, &length)
    : setsockopt(fd, level, option, &word, length)
  guard rc == 0 else { throw NetError.host(errno) }
  return word
}

public enum NetError: Error, Equatable {
  case denied(String), limit, closed, wouldBlock, host(Int32)
}

public enum NetIO: Sendable, Equatable {
  case bytes(Int)
  case wouldBlock
  /// The operation was refused before emission or reception by endpoint
  /// state or an endpoint option. This is not transport EOF and does not
  /// close the endpoint.
  case denied
  case closed
}

/// The hosted rendering of Tarwin's endpoint information topic. Unlike the
/// fixed kernel wire record this is a Swift value; the facts and state names
/// mirror it so tarwind can publish the native topic without reinterpreting
/// transport state.
public struct HostedEndpointInfo: Sendable, Equatable {
  public enum State: Sendable, Equatable {
    case unbound, bound, listening, connecting, connected, closed
  }
  public let family: NetAddress.Family
  public let proto: NetProtocol
  public let state: State
  public let local: NetAddress?
  public let peer: NetAddress?
  public let bytesSent: UInt64
  public let bytesReceived: UInt64
}

/// One stream receive plus the host's receive-time evidence when it exists.
/// Darwin does not generate timestamp ancillary data for stream sockets;
/// Linux can. The optional is therefore exact host evidence rather than a
/// simulated broker clock reading.
public struct HostedStreamReception: Sendable, Equatable {
  public let outcome: NetIO
  public let timestampNanoseconds: UInt64?

  public init(outcome: NetIO, timestampNanoseconds: UInt64?) {
    self.outcome = outcome
    self.timestampNanoseconds = timestampNanoseconds
  }
}

/// One datagram receive with its endpoint-visible metadata. `transferred`
/// is the scattered byte count, `truncated` is the host's message-boundary
/// evidence that payload did not fit, `destination` is the local destination
/// address exported through packet information, and the timestamp is the host
/// receive time in nanoseconds when ReceiveTimestamps is enabled and the host
/// supplied it. Timestamps are never synthesized at application-read time.
public struct HostedDatagramReception: Sendable, Equatable {
  public let transferred: Int
  public let source: NetAddress
  /// The local destination address selected by the host for this packet when
  /// the platform exported packet information. Tarwin's receive fast path uses
  /// this exact tuple evidence for multicast, any-address and v4-mapped packet
  /// classification rather than inferring it from the bound endpoint address.
  public let destination: NetAddress?
  public let timestampNanoseconds: UInt64?
  public let truncated: Bool

  public init(
    transferred: Int, source: NetAddress, destination: NetAddress?,
    timestampNanoseconds: UInt64?, truncated: Bool
  ) {
    self.transferred = transferred
    self.source = source
    self.destination = destination
    self.timestampNanoseconds = timestampNanoseconds
    self.truncated = truncated
  }
}

/// One outbound message in a hosted datagram batch. The buffers are the
/// message's scatter list, `peer` is the explicit destination for an
/// unconnected socket, and `transferred` is written by the batch operation
/// just as the native endpoint writes the per-message done field. Buffers
/// must remain valid for the synchronous hosted call.
public struct HostedDatagramSendMessage {
  public var buffers: [UnsafeRawBufferPointer]
  public var peer: NetAddress?
  public var transferred: Int

  public init(buffers: [UnsafeRawBufferPointer], peer: NetAddress? = nil) {
    self.buffers = buffers
    self.peer = peer
    self.transferred = 0
  }
}

/// One inbound message in a hosted datagram batch. Each entry keeps message
/// boundaries: at most one datagram is scattered into its buffer list, the
/// source is written beside it, and no following datagram is coalesced into
/// spare capacity.
public struct HostedDatagramReceiveMessage {
  public var buffers: [UnsafeMutableRawBufferPointer]
  public var source: NetAddress?
  public var transferred: Int
  /// The host-selected local destination address when packet information was
  /// generated for this datagram.
  public var destination: NetAddress?
  /// Host receive-time evidence for this message when ReceiveTimestamps is
  /// enabled and the host generated it; never a broker-read-time substitute.
  public var timestampNanoseconds: UInt64?
  /// Whether this datagram did not fit the entry's scatter list. Unlike
  /// stream reads, spare capacity never receives part of a later datagram.
  public var truncated: Bool

  public init(buffers: [UnsafeMutableRawBufferPointer]) {
    self.buffers = buffers
    self.source = nil
    self.transferred = 0
    self.destination = nil
    self.timestampNanoseconds = nil
    self.truncated = false
  }
}

/// One Tarwin network endpoint backed by one BSD socket owned by tarwind.
/// Sockets are non-blocking, close-on-exec and never raise SIGPIPE; `fd`
/// is for readiness registration in tarwind's event queue only.
public final class HostedSocketEndpoint: @unchecked Sendable {
  public enum Kind: Sendable, Equatable { case stream, listener, datagram }
  public let kind: Kind, app: String
  /// QoS attribution of the creating thread at endpoint creation. Hosted
  /// sockets cannot make the host network stack honor Tarwin's Background
  /// service class by themselves, but tarwind's mediation and published
  /// endpoint facts must preserve the same immutable attribution as the
  /// native worker; accepted streams inherit their listener's attribution.
  public let creatorBackground: Bool
  public let fd: Int32
  /// The endpoint surface family. On a dual-stack IPv6 endpoint this stays
  /// IPv6 even for an IPv4 flow, whose peer is spelled in IPv4-mapped form.
  public let family: NetAddress.Family
  /// Whether this IPv6 endpoint admits IPv4 flows through IPv4-mapped
  /// surface addresses. The bit is creation lifecycle state: the backing
  /// host socket is made dual-mode before bind/connect, never retrofitted.
  public let dualStack: Bool
  private let network: HostedNetwork
  /// For streams: the peer. For datagrams: the connected peer, if any.
  public let remote: NetAddress?
  /// Broker tuple-ownership reservation made before binding, when this
  /// endpoint is a listener or datagram binding with a concrete port.
  /// Accepted streams and unbound connect sources do not own the listener's
  /// tuple reservation.
  private let tupleOwner: UInt64?
  private let closed = Atomic(false)
  private let memberships = Mutex(Set<MulticastMembership>())
  private let byteCounts = Mutex((sent: UInt64(0), received: UInt64(0)))
  /// §15 Broadcast endpoint gate. The broker keeps the host SO_BROADCAST
  /// mechanism available internally; this bit is the Tarwin-visible decision
  /// and defaults off exactly as the native endpoint option does.
  private let broadcastEgressAllowed = Atomic(false)

  init(
    kind: Kind, app: String, creatorBackground: Bool = false, fd: Int32,
    family: NetAddress.Family, dualStack: Bool = false, remote: NetAddress?,
    network: HostedNetwork, tupleOwner: UInt64? = nil
  ) {
    self.kind = kind
    self.app = app
    self.creatorBackground = creatorBackground
    self.fd = fd
    self.family = family
    self.dualStack = dualStack && family == .v6
    self.remote = remote
    self.network = network
    self.tupleOwner = tupleOwner
  }
  deinit { close() }

  /// Endpoint-surface spelling of a tuple arriving from the host socket.
  /// IPv4 traffic owned by a dual-stack IPv6 endpoint is spelled in
  /// IPv4-mapped form even though its wire transport is IPv4. Native-family
  /// tuples and tuples of a non-dual endpoint are already exact.
  private func surfaceAddress(wire: NetAddress) -> NetAddress {
    if dualStack, wire.family == .v4, let mapped = wire.ipv4Mapped { return mapped }
    return wire
  }

  public func close() {
    guard !closed.exchange(true, ordering: .acquiringAndReleasing) else { return }
    _ = systemClose(fd)
    if let tupleOwner { network.releaseTupleClaims(owner: tupleOwner) }
    network.release(app)
  }
  public var isClosed: Bool { closed.load(ordering: .acquiring) }

  public var local: NetAddress? {
    var ss = sockaddr_storage()
    var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let rc = withUnsafeMutablePointer(to: &ss) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    guard rc == 0, let wire = withUnsafePointer(to: &ss, { NetAddress(storage: $0) }) else {
      return nil
    }
    return surfaceAddress(wire: wire)
  }

  /// For a stream that is still connecting: nil while in progress, then the
  /// connect result.
  public func connectResult() -> NetError?? {
    var e: Int32 = 0
    var len = socklen_t(4)
    guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &len) == 0 else { return .some(.host(errno)) }
    if e != 0 { return .some(.host(e)) }
    var ss = sockaddr_storage()
    var sl = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let rc = withUnsafeMutablePointer(to: &ss) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &sl) }
    }
    return rc == 0 ? .some(nil) : (errno == ENOTCONN ? nil : .some(.host(errno)))
  }

  private static func io(_ n: Int) -> NetIO {
    if n > 0 { return .bytes(n) }
    if n == 0 { return .closed }
    return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINPROGRESS ? .wouldBlock : .closed
  }

  private func countSent(_ outcome: NetIO) -> NetIO {
    if case .bytes(let count) = outcome {
      byteCounts.withLock { $0.sent += UInt64(count) }
    }
    return outcome
  }

  private func countReceived(_ outcome: NetIO) -> NetIO {
    if case .bytes(let count) = outcome {
      byteCounts.withLock { $0.received += UInt64(count) }
    }
    return outcome
  }

  /// Construct exactly one message vector table. A logically empty datagram
  /// still needs one zero-length vector because a zero vector count is not a
  /// packet on the host socket API.
  private func withInputVectors<R>(
    _ buffers: [UnsafeRawBufferPointer],
    _ body: (UnsafeMutablePointer<iovec>, Int) -> R
  ) -> R {
    let capacity = max(buffers.count, 1)
    return withUnsafeTemporaryAllocation(of: iovec.self, capacity: capacity) { vectors in
      if buffers.isEmpty {
        vectors[0] = iovec(iov_base: nil, iov_len: 0)
      } else {
        for index in buffers.indices {
          vectors[index] = iovec(
            iov_base: UnsafeMutableRawPointer(mutating: buffers[index].baseAddress),
            iov_len: buffers[index].count)
        }
      }
      guard let base = vectors.baseAddress else { preconditionFailure() }
      return body(base, vectors.count)
    }
  }

  private func withOutputVectors<R>(
    _ buffers: [UnsafeMutableRawBufferPointer],
    _ body: (UnsafeMutablePointer<iovec>, Int) -> R
  ) -> R {
    let capacity = max(buffers.count, 1)
    return withUnsafeTemporaryAllocation(of: iovec.self, capacity: capacity) { vectors in
      if buffers.isEmpty {
        vectors[0] = iovec(iov_base: nil, iov_len: 0)
      } else {
        for index in buffers.indices {
          vectors[index] = iovec(iov_base: buffers[index].baseAddress, iov_len: buffers[index].count)
        }
      }
      guard let base = vectors.baseAddress else { preconditionFailure() }
      return body(base, vectors.count)
    }
  }

  /// Emit one gather list as one stream write or one datagram. When `peer`
  /// is present it is the datagram destination; otherwise the socket's
  /// established peer is used. The broker never concatenates or splits the
  /// caller's vectors itself: scatter/gather is the endpoint ABI, not a copy
  /// optimization layered above it.
  private func sendVector(_ buffers: [UnsafeRawBufferPointer], to peer: NetAddress?) -> Int {
    withInputVectors(buffers) { vectors, count in
      var message = msghdr(
        msg_name: nil, msg_namelen: 0, msg_iov: vectors, msg_iovlen: VectorLength(count),
        msg_control: nil, msg_controllen: 0, msg_flags: 0)
      guard let peer else { return sendmsg(fd, &message, noSignalSendFlags) }
      return peer.withSockaddr { address, length in
        message.msg_name = UnsafeMutableRawPointer(mutating: UnsafeRawPointer(address))
        message.msg_namelen = length
        return sendmsg(fd, &message, noSignalSendFlags)
      }
    }
  }

  /// Tarwin stream send and connected-datagram send over a scatter list.
  /// Streams treat the list as one write; connected datagram sockets treat it
  /// as exactly one datagram. An unconnected datagram has no default peer and
  /// therefore cannot use this operation.
  public func send(vector buffers: [UnsafeRawBufferPointer]) -> NetIO {
    guard kind == .stream || (kind == .datagram && remote != nil), !isClosed else { return .closed }
    if kind == .datagram, remote?.isLimitedBroadcast == true,
      !broadcastEgressAllowed.load(ordering: .acquiring)
    {
      return .denied
    }
    if kind == .datagram || buffers.contains(where: { !$0.isEmpty }) {
      let n = sendVector(buffers, to: nil)
      // Zero is end-of-stream on a stream but a valid empty datagram on UDP.
      return countSent(kind == .datagram && n >= 0 ? .bytes(n) : Self.io(n))
    }
    return .bytes(0)
  }

  public func send(_ bytes: UnsafeRawBufferPointer) -> NetIO {
    guard kind == .stream, !isClosed else { return .closed }
    if bytes.isEmpty { return .bytes(0) }
    return countSent(Self.io(systemSend(fd, bytes.baseAddress, bytes.count, noSignalSendFlags)))
  }

  /// Receive a stream into its scatter list and expose whatever timestamp
  /// ancillary evidence the host supplied with those bytes. The receive uses
  /// `recvmsg` rather than copying through broker state; a short stream read
  /// is ordinary stream behavior rather than truncation of a message. On
  /// hosts whose stream sockets do not generate timestamp control data the
  /// timestamp remains nil rather than being replaced by broker-read time.
  public func receiveDetailed(vector buffers: [UnsafeMutableRawBufferPointer]) -> HostedStreamReception {
    guard kind == .stream, !isClosed, buffers.contains(where: { !$0.isEmpty }) else {
      return HostedStreamReception(outcome: .closed, timestampNanoseconds: nil)
    }
    var control = ControlStorage()
    let received: (bytes: Int, metadata: ControlMetadata) = withUnsafeMutableBytes(of: &control) {
      controlBytes in
      withOutputVectors(buffers) { vectors, count in
        var message = msghdr(
          msg_name: nil,
          msg_namelen: 0,
          msg_iov: vectors,
          msg_iovlen: VectorLength(count),
          msg_control: controlBytes.baseAddress,
          msg_controllen: ControlLength(controlBytes.count),
          msg_flags: 0)
        let n = recvmsg(fd, &message, 0)
        guard n >= 0 else { return (n, ControlMetadata()) }
        return (
          n,
          controlMetadata(control: controlBytes.baseAddress, count: Int(message.msg_controllen), family: family)
        )
      }
    }
    return HostedStreamReception(
      outcome: countReceived(Self.io(received.bytes)),
      timestampNanoseconds: received.metadata.timestampNanoseconds)
  }

  /// Receive a stream into its scatter list. This compatibility form drops
  /// no bytes; it merely omits the metadata returned by `receiveDetailed`.
  public func receive(vector buffers: [UnsafeMutableRawBufferPointer]) -> NetIO {
    receiveDetailed(vector: buffers).outcome
  }

  public func receive(into buf: UnsafeMutableRawBufferPointer) -> NetIO {
    receive(vector: [buf])
  }
  public func shutdown(read: Bool, write: Bool) {
    guard read || write else { return }
    _ = systemShutdown(fd, Int32(read && write ? SHUT_RDWR : (read ? SHUT_RD : SHUT_WR)))
  }

  /// Current endpoint facts in the shape tarwind publishes as EndpointInfo.
  /// Byte counts are application payload accepted for emission or delivered
  /// to the application, matching the native endpoint counters; listener
  /// sockets do not inherit the counters of the streams they accept.
  public func info() -> HostedEndpointInfo {
    let counts = byteCounts.withLock { $0 }
    let state: HostedEndpointInfo.State
    if isClosed {
      state = .closed
    } else {
      switch kind {
      case .listener:
        state = .listening
      case .datagram:
        state = remote == nil ? .bound : .connected
      case .stream:
        if let completed = connectResult() {
          state = completed == nil ? .connected : .closed
        } else {
          state = .connecting
        }
      }
    }
    return HostedEndpointInfo(
      family: family, proto: kind == .datagram ? .udp : .tcp, state: state,
      local: local, peer: remote, bytesSent: counts.sent, bytesReceived: counts.received)
  }

  /// Refuse listener sockets for transport endpoint options. A hosted
  /// listener is only an accept queue; Tarwin's NoDelay, hop-limit and
  /// TypeOfService options are state of the stream or datagram endpoint
  /// whose packets they describe.
  private func requirePacketEndpoint() throws {
    guard !isClosed else { throw NetError.closed }
    guard kind != .listener else { throw NetError.host(EINVAL) }
  }

  /// Tarwin's NoDelay option. False is the socket-standard default and
  /// matches the native stack's small-write avoidance; true disables that
  /// inhibition with TCP_NODELAY. The broker sets the default explicitly at
  /// connect time so hosted behavior does not depend on host defaults.
  public func setNoDelay(_ enabled: Bool) throws {
    try requirePacketEndpoint()
    guard kind == .stream else { throw NetError.host(EINVAL) }
    _ = try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: TCP_NODELAY, set: enabled ? 1 : 0)
  }

  /// Whether this stream sends small writes without waiting for
  /// acknowledgment of earlier payload.
  public func noDelay() throws -> Bool {
    try requirePacketEndpoint()
    guard kind == .stream else { throw NetError.host(EINVAL) }
    return try socketIntOption(fd, level: Int32(IPPROTO_TCP), option: TCP_NODELAY, set: nil) != 0
  }

  private func requireStream() throws {
    try requirePacketEndpoint()
    guard kind == .stream else { throw NetError.host(EINVAL) }
  }

  private func positiveSocketValue(_ value: UInt32) throws -> Int32 {
    guard value >= 1, value <= UInt32(Int32.max) else { throw NetError.host(EINVAL) }
    return Int32(value)
  }

  /// Tarwin's KeepAlive enable. The probe timing knobs remain independent
  /// host socket state, so disabling probes does not erase them.
  public func setKeepAlive(_ enabled: Bool) throws {
    try requireStream()
    _ = try socketIntOption(fd, level: SOL_SOCKET, option: SO_KEEPALIVE, set: enabled ? 1 : 0)
  }

  /// Whether TCP keep-alive probes are enabled on this stream.
  public func keepAlive() throws -> Bool {
    try requireStream()
    return try socketIntOption(fd, level: SOL_SOCKET, option: SO_KEEPALIVE, set: nil) != 0
  }

  /// The idle time, in seconds, before the first keep-alive probe.
  public func setKeepAliveIdle(seconds: UInt32) throws {
    try requireStream()
    _ = try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: tcpKeepAliveIdleOption, set: positiveSocketValue(seconds))
  }

  public func keepAliveIdle() throws -> UInt32 {
    try requireStream()
    return UInt32(bitPattern: try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: tcpKeepAliveIdleOption, set: nil))
  }

  /// The interval, in seconds, between keep-alive probes.
  public func setKeepAliveInterval(seconds: UInt32) throws {
    try requireStream()
    _ = try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: TCP_KEEPINTVL, set: positiveSocketValue(seconds))
  }

  public func keepAliveInterval() throws -> UInt32 {
    try requireStream()
    return UInt32(bitPattern: try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: TCP_KEEPINTVL, set: nil))
  }

  /// The number of unanswered keep-alive probes before the host drops the
  /// connection.
  public func setKeepAliveCount(_ count: UInt32) throws {
    try requireStream()
    _ = try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: TCP_KEEPCNT, set: positiveSocketValue(count))
  }

  public func keepAliveCount() throws -> UInt32 {
    try requireStream()
    return UInt32(bitPattern: try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: TCP_KEEPCNT, set: nil))
  }

  /// Tarwin's TcpUserTimeout option in milliseconds, mapped to Linux's
  /// TCP_USER_TIMEOUT transport mechanism. Darwin has no socket option with
  /// that semantics (its retransmission knobs are different policies), so the
  /// hosted endpoint fails closed with ENOPROTOOPT rather than silently
  /// accepting a timeout it will not enforce.
  public func setTcpUserTimeout(milliseconds: UInt32) throws {
    try requireStream()
    #if os(Linux)
    _ = try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: Int32(TCP_USER_TIMEOUT),
      set: positiveSocketValue(milliseconds))
    #else
    throw NetError.host(ENOPROTOOPT)
    #endif
  }

  /// The stream's user timeout in milliseconds when the host implements the
  /// exact mechanism. Darwin reports ENOPROTOOPT as absence of mechanism.
  public func tcpUserTimeout() throws -> UInt32 {
    try requireStream()
    #if os(Linux)
    return UInt32(bitPattern: try socketIntOption(
      fd, level: Int32(IPPROTO_TCP), option: Int32(TCP_USER_TIMEOUT), set: nil))
    #else
    throw NetError.host(ENOPROTOOPT)
    #endif
  }

  private func bindToInterfaceSocketOption() -> (level: Int32, option: Int32) {
    #if os(macOS)
    return family == .v4
      ? (Int32(IPPROTO_IP), IP_BOUND_IF) : (Int32(IPPROTO_IPV6), IPV6_BOUND_IF)
    #else
    // Linux's numeric-interface bind is stable kernel ABI 62. Unlike
    // SO_BINDTODEVICE it never requires an interface-name lookup.
    return (SOL_SOCKET, 62)
    #endif
  }

  /// Bind emitted packets to one numeric host interface index. Zero clears
  /// the constraint. This is the hosted composition's transport mechanism
  /// for Tarwin's interface constraint; interface existence and naming are
  /// composition facts, and no name lookup is performed here.
  public func setBindToInterface(interfaceIndex: UInt32) throws {
    try requirePacketEndpoint()
    guard interfaceIndex <= UInt32(Int32.max) else { throw NetError.host(EINVAL) }
    let option = bindToInterfaceSocketOption()
    _ = try socketIntOption(
      fd, level: option.level, option: option.option, set: Int32(interfaceIndex))
  }

  /// The numeric interface constraint, or zero when the endpoint is not
  /// interface-bound.
  public func bindToInterface() throws -> UInt32 {
    try requirePacketEndpoint()
    let option = bindToInterfaceSocketOption()
    return UInt32(bitPattern: try socketIntOption(
      fd, level: option.level, option: option.option, set: nil))
  }

  private func trafficClass() throws -> UInt8 {
    try requirePacketEndpoint()
    let level = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
    let option = family == .v4 ? IP_TOS : IPV6_TCLASS
    let raw = try socketIntOption(fd, level: level, option: option, set: nil)
    // Linux reports -1 for an unset IPv6 traffic class. That is the host's
    // default zero bits, not DSCP 63 with both ECN bits set.
    return raw < 0 ? 0 : UInt8(truncatingIfNeeded: raw)
  }

  /// Tarwin's TypeOfService option: the six DSCP bits of emitted packets.
  /// The two ECN bits belong to congestion machinery rather than this
  /// option, so setting DSCP preserves the host socket's current ECN bits.
  public func setTypeOfService(_ dscp: UInt8) throws {
    guard dscp <= 63 else { throw NetError.host(EINVAL) }
    let current = try trafficClass()
    let byte = (dscp << 2) | (current & 0x3)
    let level = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
    let option = family == .v4 ? IP_TOS : IPV6_TCLASS
    _ = try socketIntOption(fd, level: level, option: option, set: Int32(byte))
  }

  /// The six-bit DSCP emitted by this endpoint.
  public func typeOfService() throws -> UInt8 {
    try trafficClass() >> 2
  }

  /// Tarwin's Ttl/HopLimit option. IPv4 writes IP_TTL and IPv6 writes
  /// IPV6_UNICAST_HOPS; the option is one transport-independent hop count
  /// in the endpoint surface. Zero is invalid because it would make the
  /// packet unusable before leaving the host.
  public func setHopLimit(_ hops: UInt8) throws {
    guard hops != 0 else { throw NetError.host(EINVAL) }
    try requirePacketEndpoint()
    let level = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
    let option = family == .v4 ? IP_TTL : IPV6_UNICAST_HOPS
    _ = try socketIntOption(fd, level: level, option: option, set: Int32(hops))
  }

  /// The unicast hop limit emitted by this endpoint.
  public func hopLimit() throws -> UInt8 {
    try requirePacketEndpoint()
    let level = family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
    let option = family == .v4 ? IP_TTL : IPV6_UNICAST_HOPS
    return UInt8(truncatingIfNeeded: try socketIntOption(fd, level: level, option: option, set: nil))
  }

  /// Tarwin's ReceiveTimestamps option. Enabling it asks the host to attach
  /// its packet-reception timestamp as ancillary data. Datagram timestamps
  /// are exact host packet evidence. Stream timestamps depend on host
  /// support: Linux can attach them to stream receives, while Darwin accepts
  /// the socket option but currently returns no stream control message, so
  /// the detailed receive surface reports nil rather than inventing a time.
  public func setReceiveTimestamps(_ enabled: Bool) throws {
    try requirePacketEndpoint()
    _ = try socketIntOption(
      fd, level: SOL_SOCKET, option: Int32(SO_TIMESTAMP), set: enabled ? 1 : 0)
  }

  /// Whether host receive-timestamp ancillary generation is enabled.
  public func receiveTimestamps() throws -> Bool {
    try requirePacketEndpoint()
    return try socketIntOption(fd, level: SOL_SOCKET, option: Int32(SO_TIMESTAMP), set: nil) != 0
  }

  /// Tarwin's Broadcast option. It is a datagram-only endpoint gate on the
  /// limited-broadcast address, independent of network policy: policy can
  /// allow a flow, but emission is still refused until this endpoint option
  /// is enabled. Multicast is not broadcast and is never gated here. The
  /// host SO_BROADCAST mechanism remains enabled internally so an allowed
  /// emission is not rejected for the wrong reason.
  public func setBroadcastAllowed(_ enabled: Bool) throws {
    try requirePacketEndpoint()
    guard kind == .datagram else { throw NetError.host(EINVAL) }
    broadcastEgressAllowed.store(enabled, ordering: .releasing)
  }

  /// Whether limited-broadcast egress is enabled on this datagram endpoint.
  public func broadcastAllowed() throws -> Bool {
    try requirePacketEndpoint()
    guard kind == .datagram else { throw NetError.host(EINVAL) }
    return broadcastEgressAllowed.load(ordering: .acquiring)
  }

  /// Accepts one peer. Peers the filter denies are closed before the app
  /// sees them, and accepting continues.
  public func accept() throws -> HostedSocketEndpoint {
    guard kind == .listener, !isClosed else { throw NetError.closed }
    while true {
      var ss = sockaddr_storage()
      var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
      let c = withUnsafeMutablePointer(to: &ss) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { systemAccept(fd, $0, &len) }
      }
      if c < 0 {
        if errno == EINTR || errno == ECONNABORTED { continue }
        throw errno == EAGAIN ? NetError.wouldBlock : .host(errno)
      }
      guard let wirePeer = withUnsafePointer(to: &ss, { NetAddress(storage: $0) }),
        network.policy.check(NetFlow(
          app: app, proto: .tcp, direction: .inbound, address: wirePeer.unmapped))
          == .allow
      else {
        _ = systemClose(c)
        network.count(denied: true)
        continue
      }
      guard network.reserve(app) else {
        _ = systemClose(c)
        throw NetError.limit
      }
      HostedNetwork.configure(c)
      return HostedSocketEndpoint(
        kind: .stream, app: app, creatorBackground: creatorBackground, fd: c,
        family: family, dualStack: dualStack, remote: surfaceAddress(wire: wirePeer),
        network: network)
    }
  }

  /// Datagram send of a gather list; every destination is filtered before
  /// the host message call. The whole list is one datagram, including across
  /// odd vector boundaries. On a connected datagram endpoint an explicit
  /// destination must be the fixed peer: sending to another peer would
  /// silently weaken the association endpointConnect created.
  public func sendDatagram(vector buffers: [UnsafeRawBufferPointer], to peer: NetAddress) throws -> NetIO {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    // Tarwin's endpoint surface keeps an IPv4 peer of a dual-stack IPv6
    // endpoint in mapped IPv6 spelling. The host dual-mode socket expects
    // that same spelling, while policy judges the IPv4 flow it names. A
    // non-dual endpoint keeps the existing normalization of an unscoped
    // mapped spelling to the IPv4 transport it names.
    let socketPeer: NetAddress
    if dualStack {
      guard peer.family == .v6 else { throw NetError.host(EAFNOSUPPORT) }
      if peer.isIPv4Mapped && peer.zone != 0 { throw NetError.host(EINVAL) }
      socketPeer = peer
    } else {
      socketPeer = peer.unmapped
    }
    let policyPeer = peer.unmapped
    if let remote, socketPeer != remote { throw NetError.host(EISCONN) }
    if policyPeer.isLimitedBroadcast, !broadcastEgressAllowed.load(ordering: .acquiring) {
      throw NetError.denied("broadcast")
    }
    let verdict = network.policy.check(
      NetFlow(app: app, proto: .udp, direction: .outbound, address: policyPeer))
    guard verdict == .allow else {
      network.count(denied: true)
      if case .deny(let why) = verdict { throw NetError.denied(why) }
      throw NetError.denied("")
    }
    guard socketPeer.family == family else { throw NetError.host(EAFNOSUPPORT) }
    // On a connected socket use the association itself even when the caller
    // spelled the same peer explicitly: some hosts reject any destination on
    // sendmsg() once UDP connect fixed it, while Tarwin's sendTo of the fixed
    // peer is the same operation as the connected send.
    let n = sendVector(buffers, to: remote == nil ? socketPeer : nil)
    // Only a datagram the host accepted creates reply authority; a blocked
    // or failed emission must not admit a later stranger as a reply.
    if n >= 0 { network.remember(app, policyPeer) }
    return countSent(n >= 0 ? .bytes(n) : Self.io(n))
  }

  /// Datagram send; every destination is filtered before sendto().
  public func sendDatagram(_ bytes: UnsafeRawBufferPointer, to peer: NetAddress) throws -> NetIO {
    try sendDatagram(vector: [bytes], to: peer)
  }

  /// Sends a datagram batch while preserving one-message-per-entry
  /// boundaries. An empty batch is invalid, matching the native ABI. On
  /// hosts without a vectored batch syscall the broker still
  /// must not concatenate payloads; it performs ordered per-message I/O and
  /// reports the prefix completely accepted. Would-block or an error after a
  /// partial prefix ends the batch at that prefix, while the same condition
  /// on the first message is reported directly. Every explicit destination
  /// still passes the same policy and connected-peer checks as a singleton
  /// sendTo.
  @discardableResult
  public func sendDatagrams(_ messages: inout [HostedDatagramSendMessage]) throws -> Int {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    guard !messages.isEmpty else { throw NetError.host(EINVAL) }
    var complete = 0
    for index in messages.indices {
      messages[index].transferred = 0
      let outcome: NetIO
      if let peer = messages[index].peer {
        do {
          outcome = try sendDatagram(vector: messages[index].buffers, to: peer)
        } catch {
          if complete == 0 { throw error }
          return complete
        }
      } else {
        guard remote != nil else {
          if complete == 0 { throw NetError.host(EINVAL) }
          return complete
        }
        outcome = send(vector: messages[index].buffers)
      }
      guard case .bytes(let count) = outcome else {
        if complete == 0, outcome == .closed { throw NetError.closed }
        if complete == 0, outcome == .denied { throw NetError.denied("broadcast") }
        return complete
      }
      messages[index].transferred = count
      complete += 1
    }
    return complete
  }

  /// Joins one any-source multicast group on this datagram endpoint.
  /// Joining is listen authority: it is filtered before the host socket
  /// option. Joins are idempotent because a membership already held is not
  /// a new grant decision. Interface indexes are numeric; zero lets the host
  /// choose the default interface, while an IPv6 group zone supplies the
  /// index already carried by the address. A conflicting explicit index is
  /// invalid.
  public func joinMulticast(_ group: NetAddress, interfaceIndex: UInt32 = 0) throws {
    let wireGroup = try multicastGroup(group, interfaceIndex: interfaceIndex)
    let membership = MulticastMembership(
      group: wireGroup.group, interfaceIndex: wireGroup.interfaceIndex)
    if memberships.withLock({ $0.contains(membership) }) { return }
    let verdict = network.policy.check(
      NetFlow(app: app, proto: .udp, direction: .listen, address: wireGroup.group))
    guard verdict == .allow else {
      network.count(denied: true)
      if case .deny(let why) = verdict { throw NetError.denied(why) }
      throw NetError.denied("")
    }
    try memberships.withLock { held in
      guard !held.contains(membership) else { return }
      try multicastMembership(wireGroup, command: MCAST_JOIN_GROUP)
      held.insert(membership)
    }
  }

  /// Leaves one multicast group. Leaving only reduces what the endpoint can
  /// receive, so it is not a new grant decision; leaving a membership the
  /// endpoint does not hold is idempotently complete.
  public func leaveMulticast(_ group: NetAddress, interfaceIndex: UInt32 = 0) throws {
    let wireGroup = try multicastGroup(group, interfaceIndex: interfaceIndex)
    let membership = MulticastMembership(
      group: wireGroup.group, interfaceIndex: wireGroup.interfaceIndex)
    try memberships.withLock { held in
      guard held.contains(membership) else { return }
      try multicastMembership(wireGroup, command: MCAST_LEAVE_GROUP)
      held.remove(membership)
    }
  }

  /// IPv4 multicast controls are byte-sized on Darwin and int-sized on
  /// Linux; IPv6 hop and loop controls are int-sized in both system
  /// libraries. The endpoint option accepts every u8 value, including zero,
  /// exactly as Tarwin's MulticastTtl does.
  private func ipv4MulticastControl(_ option: Int32, set value: UInt8?) throws -> UInt8 {
    #if os(macOS)
    var byte = value ?? 0
    var length = socklen_t(MemoryLayout<UInt8>.size)
    let rc = value == nil
      ? getsockopt(fd, Int32(IPPROTO_IP), option, &byte, &length)
      : setsockopt(fd, Int32(IPPROTO_IP), option, &byte, length)
    guard rc == 0 else { throw NetError.host(errno) }
    return byte
    #else
    var word = Int32(value ?? 0)
    var length = socklen_t(MemoryLayout<Int32>.size)
    let rc = value == nil
      ? getsockopt(fd, Int32(IPPROTO_IP), option, &word, &length)
      : setsockopt(fd, Int32(IPPROTO_IP), option, &word, length)
    guard rc == 0 else { throw NetError.host(errno) }
    return UInt8(truncatingIfNeeded: word)
    #endif
  }

  private func ipv6MulticastControl(_ option: Int32, set value: UInt8?) throws -> UInt8 {
    var word = Int32(value ?? 0)
    var length = socklen_t(MemoryLayout<Int32>.size)
    let rc = value == nil
      ? getsockopt(fd, Int32(IPPROTO_IPV6), option, &word, &length)
      : setsockopt(fd, Int32(IPPROTO_IPV6), option, &word, length)
    guard rc == 0 else { throw NetError.host(errno) }
    return UInt8(truncatingIfNeeded: word)
  }

  private func multicastControl(_ ttlOption: Int32, _ loopOption: Int32, ttl: Bool, set value: UInt8?) throws
    -> UInt8
  {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    let option = ttl ? ttlOption : loopOption
    return family == .v4
      ? try ipv4MulticastControl(option, set: value)
      : try ipv6MulticastControl(option, set: value)
  }

  /// Tarwin's MulticastTtl option: the hop limit multicast egress from this
  /// endpoint carries, independent of the unicast TTL/hop limit. Zero is a
  /// valid multicast hop limit.
  public func setMulticastTTL(_ ttl: UInt8) throws {
    _ = try multicastControl(IP_MULTICAST_TTL, IPV6_MULTICAST_HOPS, ttl: true, set: ttl)
  }
  public func multicastTTL() throws -> UInt8 {
    try multicastControl(IP_MULTICAST_TTL, IPV6_MULTICAST_HOPS, ttl: true, set: nil)
  }

  /// Tarwin's MulticastLoop option. True, the socket-standard default,
  /// loops this endpoint's multicast emission back to joined local sockets;
  /// false suppresses that copy at the sender.
  public func setMulticastLoop(_ loop: Bool) throws {
    _ = try multicastControl(IP_MULTICAST_LOOP, IPV6_MULTICAST_LOOP, ttl: false, set: loop ? 1 : 0)
  }
  public func multicastLoop() throws -> Bool {
    try multicastControl(IP_MULTICAST_LOOP, IPV6_MULTICAST_LOOP, ttl: false, set: nil) != 0
  }

  /// Selects the interface multicast egress uses, by the host's numeric
  /// interface index. Zero restores the host's default choice. Interface
  /// names are never looked up, matching membership and scoped-address
  /// handling.
  public func setMulticastInterface(interfaceIndex: UInt32) throws {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    guard interfaceIndex <= UInt32(Int32.max) else { throw NetError.host(EINVAL) }
    if family == .v6 {
      var index = interfaceIndex
      guard setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_MULTICAST_IF, &index, socklen_t(MemoryLayout<UInt32>.size))
        == 0
      else { throw NetError.host(errno) }
      return
    }
    #if os(macOS)
    var index = Int32(interfaceIndex)
    guard setsockopt(fd, Int32(IPPROTO_IP), IP_MULTICAST_IFINDEX, &index, socklen_t(MemoryLayout<Int32>.size))
      == 0
    else { throw NetError.host(errno) }
    #else
    var request = ip_mreqn()
    request.imr_ifindex = Int32(interfaceIndex)
    guard setsockopt(fd, Int32(IPPROTO_IP), IP_MULTICAST_IF, &request, socklen_t(MemoryLayout<ip_mreqn>.size))
      == 0
    else { throw NetError.host(errno) }
    #endif
  }

  /// The multicast egress interface index, or zero when the host's default
  /// choice is in force.
  public func multicastInterface() throws -> UInt32 {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    if family == .v6 {
      var index: UInt32 = 0
      var length = socklen_t(MemoryLayout<UInt32>.size)
      guard getsockopt(fd, Int32(IPPROTO_IPV6), IPV6_MULTICAST_IF, &index, &length) == 0
      else { throw NetError.host(errno) }
      return index
    }
    #if os(macOS)
    var index: Int32 = 0
    var length = socklen_t(MemoryLayout<Int32>.size)
    guard getsockopt(fd, Int32(IPPROTO_IP), IP_MULTICAST_IFINDEX, &index, &length) == 0
    else { throw NetError.host(errno) }
    return index < 0 ? 0 : UInt32(index)
    #else
    var request = ip_mreqn()
    var length = socklen_t(MemoryLayout<ip_mreqn>.size)
    guard getsockopt(fd, Int32(IPPROTO_IP), IP_MULTICAST_IF, &request, &length) == 0
    else { throw NetError.host(errno) }
    return request.imr_ifindex < 0 ? 0 : UInt32(request.imr_ifindex)
    #endif
  }

  private func multicastGroup(
    _ group: NetAddress, interfaceIndex: UInt32
  ) throws -> (group: NetAddress, interfaceIndex: UInt32) {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    if dualStack, group.family != .v6 { throw NetError.host(EAFNOSUPPORT) }
    let unmappedGroup = group.unmapped
    guard dualStack || unmappedGroup.family == family else { throw NetError.host(EAFNOSUPPORT) }
    guard unmappedGroup.isMulticast else { throw NetError.host(EINVAL) }
    // A multicast group is an address, not a transport endpoint: the port
    // callers may carry in NetAddress is normalized away before keying or
    // reaching the host membership API. On a dual-stack IPv6 endpoint the
    // mapped spelling is surface syntax; membership itself belongs to the
    // IPv4 group it names. Some hosted kernels cannot join an IPv4 group
    // through an AF_INET6 socket; the setsockopt failure then remains an
    // explicit fail-closed error rather than pretending membership exists.
    guard let wireGroup = NetAddress(unmappedGroup.bytes, port: 0, zone: unmappedGroup.zone)
    else { throw NetError.host(EINVAL) }
    var index = interfaceIndex
    if wireGroup.family == .v6, wireGroup.zone != 0 {
      guard index == 0 || index == wireGroup.zone else { throw NetError.host(EINVAL) }
      index = wireGroup.zone
    }
    return (wireGroup, index)
  }

  private func multicastMembership(
    _ membership: (group: NetAddress, interfaceIndex: UInt32), command: Int32
  ) throws {
    var request = group_req()
    request.gr_interface = membership.interfaceIndex
    membership.group.withSockaddr { address, length in
      withUnsafeMutableBytes(of: &request.gr_group) { destination in
        destination.copyBytes(from: UnsafeRawBufferPointer(start: address, count: Int(length)))
      }
    }
    let level = membership.group.family == .v4 ? Int32(IPPROTO_IP) : Int32(IPPROTO_IPV6)
    guard setsockopt(fd, level, command, &request, socklen_t(MemoryLayout<group_req>.size)) == 0 else {
      throw NetError.host(errno)
    }
  }

  /// Receives one datagram into its scatter list with endpoint metadata.
  /// Datagrams from sources the filter denies are dropped; replies from
  /// peers this app sent to are allowed. The receive is `recvmsg` rather
  /// than `recvfrom` because destination packet information is policy
  /// evidence and because timestamp and truncation evidence travel in the
  /// same control channel. A denied packet is consumed before a later
  /// permitted packet can appear, preserving wire order exactly.
  public func receiveDatagramDetailed(
    vector buffers: [UnsafeMutableRawBufferPointer]
  ) throws -> HostedDatagramReception? {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    while true {
      var ss = sockaddr_storage()
      var control = ControlStorage()
      let received: (bytes: Int, metadata: ControlMetadata, truncated: Bool) =
        withUnsafeMutableBytes(of: &control) { controlBytes in
          withUnsafeMutablePointer(to: &ss) { storage in
            storage.withMemoryRebound(to: sockaddr.self, capacity: 1) { source in
              withOutputVectors(buffers) { vectors, count in
                var message = msghdr(
                  msg_name: source,
                  msg_namelen: socklen_t(MemoryLayout<sockaddr_storage>.size),
                  msg_iov: vectors,
                  msg_iovlen: VectorLength(count),
                  msg_control: controlBytes.baseAddress,
                  msg_controllen: ControlLength(controlBytes.count),
                  msg_flags: 0)
                let n = recvmsg(fd, &message, 0)
                guard n >= 0 else { return (n, ControlMetadata(), false) }
                return (
                  n,
                  controlMetadata(
                    control: controlBytes.baseAddress, count: Int(message.msg_controllen), family: family),
                  message.msg_flags & Int32(MSG_TRUNC) != 0
                )
              }
            }
          }
        }
      let n = received.bytes
      if n < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN { return nil }
        throw NetError.host(errno)
      }
      guard let wirePeer = withUnsafePointer(to: &ss, { NetAddress(storage: $0) }) else { continue }
      let policyPeer = wirePeer.unmapped
      if network.replied(app, policyPeer)
        || network.policy.check(NetFlow(
          app: app, proto: .udp, direction: .inbound, address: policyPeer,
          local: received.metadata.destination?.unmapped)) == .allow
      {
        byteCounts.withLock { $0.received += UInt64(n) }
        return HostedDatagramReception(
          transferred: n, source: surfaceAddress(wire: wirePeer),
          destination: received.metadata.destination.map { surfaceAddress(wire: $0) },
          timestampNanoseconds: received.metadata.timestampNanoseconds,
          truncated: received.truncated)
      }
      network.count(denied: true)
    }
  }

  /// Compatibility datagram receive form returning only byte count and
  /// source. It is exactly `receiveDatagramDetailed`; no truncation or
  /// timestamp fact is consumed or altered by omitting it here.
  public func receiveDatagram(vector buffers: [UnsafeMutableRawBufferPointer]) throws -> (Int, NetAddress)? {
    guard let received = try receiveDatagramDetailed(vector: buffers) else { return nil }
    return (received.transferred, received.source)
  }

  /// Receives a datagram batch as an ordered prefix. An empty batch is an
  /// invalid endpoint operation, matching the native ABI; once at least one
  /// packet was transferred, ordinary non-blocking exhaustion simply ends
  /// the batch.
  /// Denied packets are consumed and dropped inside each singleton receive,
  /// so they neither become visible entries nor make a later permitted packet
  /// appear before them.
  @discardableResult
  public func receiveDatagrams(_ messages: inout [HostedDatagramReceiveMessage]) throws -> Int {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    guard !messages.isEmpty else { throw NetError.host(EINVAL) }
    var complete = 0
    for index in messages.indices {
      messages[index].transferred = 0
      messages[index].source = nil
      messages[index].destination = nil
      messages[index].timestampNanoseconds = nil
      messages[index].truncated = false
      let received: HostedDatagramReception?
      do {
        received = try receiveDatagramDetailed(vector: messages[index].buffers)
      } catch {
        if complete == 0 { throw error }
        return complete
      }
      guard let one = received else { return complete }
      messages[index].transferred = one.transferred
      messages[index].source = one.source
      messages[index].destination = one.destination
      messages[index].timestampNanoseconds = one.timestampNanoseconds
      messages[index].truncated = one.truncated
      complete += 1
    }
    return complete
  }

  /// Detailed single-buffer convenience form of `receiveDatagramDetailed`.
  public func receiveDatagramDetailed(
    into buf: UnsafeMutableRawBufferPointer
  ) throws -> HostedDatagramReception? {
    try receiveDatagramDetailed(vector: [buf])
  }

  /// Receives one datagram. Datagrams from sources the filter denies are
  /// dropped; replies from peers this app sent to are allowed.
  public func receiveDatagram(into buf: UnsafeMutableRawBufferPointer) throws -> (Int, NetAddress)? {
    try receiveDatagram(vector: [buf])
  }
}

/// tarwind's socket broker: the only place hosted Tarwin opens host sockets.
/// Each call is filtered first, so a denied flow never reaches the socket API.
public final class HostedNetwork: @unchecked Sendable {
  public let policy: NetPolicy
  public let perAppLimit: Int

  /// Exact local tuple ownership key. The port and zone remain inside the
  /// address because they are part of endpoint tuple identity.
  private struct TupleKey: Hashable {
    let address: NetAddress
  }

  /// Family/port aggregation key used for wildcard overlap. Tarwin's worker
  /// owns `(local, port)` tuples rather than splitting TCP and UDP into two
  /// independent ownership namespaces. Exact distinct addresses in the same
  /// port namespace do not overlap one another, but every one overlaps a
  /// wildcard holder.
  private struct TuplePortFamily: Hashable {
    let family: NetAddress.Family
    let port: UInt16
  }

  private struct TupleClaimSpec {
    let address: NetAddress
    let reuse: Bool
  }

  private struct TupleClaim {
    let address: NetAddress
    let reuse: Bool
    let owner: UInt64

    var wildcard: Bool { address.isUnspecified && address.zone == 0 }
  }

  private struct State {
    var open: [String: Int] = [:]
    var peers: [String: Set<NetAddress>] = [:]
    var denied = 0
    var claimsByOwner: [UInt64: [TupleClaim]] = [:]
    var exactOwners: [TupleKey: Set<UInt64>] = [:]
    var wildcardOwners: [TuplePortFamily: Set<UInt64>] = [:]
    var portOwnerCounts: [TuplePortFamily: Int] = [:]
    var exactNonReuseCounts: [TupleKey: Int] = [:]
    var wildcardNonReuseCounts: [TuplePortFamily: Int] = [:]
    var portNonReuseCounts: [TuplePortFamily: Int] = [:]
    var nextTupleOwner: UInt64 = 1
  }
  private let state = Mutex(State())
  /// Serializes endpoint creation while a host-selected ephemeral tuple is
  /// bound, read back and atomically entered into ownership state. Without
  /// this narrow serialization two creates could interleave in the gap
  /// between a port-zero host bind and its concrete tuple becoming known.
  private let tupleCreation = Mutex(())

  public init(policy: NetPolicy, perAppLimit: Int = 1024) {
    self.policy = policy
    self.perAppLimit = perAppLimit
  }

  public var deniedCount: Int { state.withLock { $0.denied } }
  public func openCount(_ app: String) -> Int { state.withLock { $0.open[app] ?? 0 } }

  func count(denied: Bool) { if denied { state.withLock { $0.denied += 1 } } }
  func reserve(_ app: String) -> Bool {
    state.withLock { s in
      let n = s.open[app] ?? 0
      guard n < perAppLimit else { return false }
      s.open[app] = n + 1
      return true
    }
  }
  func release(_ app: String) {
    state.withLock { s in
      let n = (s.open[app] ?? 1) - 1
      s.open[app] = n > 0 ? n : nil
      if n <= 0 { s.peers[app] = nil }
    }
  }
  func remember(_ app: String, _ peer: NetAddress) {
    state.withLock { s in
      if s.peers[app, default: []].count < 4096 { s.peers[app, default: []].insert(peer) }
    }
  }
  func replied(_ app: String, _ peer: NetAddress) -> Bool {
    state.withLock { $0.peers[app]?.contains(peer.unmapped) == true || $0.peers[app]?.contains(peer) == true }
  }

  /// The exact wire-family local claims of one endpoint binding. A
  /// dual-stack IPv6 wildcard or explicitly mapped binding also claims its
  /// IPv4 shadow. Native IPv6 addresses never alias into IPv4 ownership.
  /// Port zero has no pre-bind tuple to compare; creation reads back the
  /// concrete ephemeral tuple and passes it through the same claim path.
  private func tupleClaimSpecs(
    proto: NetProtocol, local: NetAddress, dualStack: Bool, reuse: Bool
  ) -> [TupleClaimSpec] {
    guard local.port != 0 else { return [] }
    var specs = [TupleClaimSpec(address: local, reuse: reuse)]
    guard dualStack, local.family == .v6 else { return specs }
    if local.isUnspecified, local.zone == 0 {
      specs.append(TupleClaimSpec(address: .any(.v4, port: local.port), reuse: reuse))
    } else if local.zone == 0, local.isIPv4Mapped {
      specs.append(TupleClaimSpec(address: local.unmapped, reuse: reuse))
    }
    return specs
  }

  /// Reserve tuple ownership before the host bind. Checking and insertion
  /// are one locked operation so the direction of two simultaneous binds
  /// cannot decide whether a dual-stack shadow conflicts. UDP tuple sharing
  /// requires every overlapping participant to have ReuseAddress, matching
  /// the native worker's wildcard-overlap rule; TCP listeners never share
  /// ownership.
  private func acquireTupleClaims(proto: NetProtocol, specs: [TupleClaimSpec]) -> UInt64? {
    guard !specs.isEmpty else { return nil }
    return state.withLock { s in
      for spec in specs {
        let portFamily = TuplePortFamily(
          family: spec.address.family, port: spec.address.port)
        let key = TupleKey(address: spec.address)
        let wildcard = spec.address.isUnspecified && spec.address.zone == 0
        let overlappingOwners: Int
        let nonReuseOverlaps: Int
        if wildcard {
          // A wildcard overlaps the whole family/port namespace. Aggregate
          // holder and non-reuse counts keep that admission decision constant
          // time even when many exact local addresses share the port.
          overlappingOwners = s.portOwnerCounts[portFamily] ?? 0
          nonReuseOverlaps = s.portNonReuseCounts[portFamily] ?? 0
        } else {
          // An exact tuple overlaps holders of the same exact tuple plus all
          // wildcard holders of its family/port, never distinct exact tuples.
          overlappingOwners = (s.exactOwners[key]?.count ?? 0)
            + (s.wildcardOwners[portFamily]?.count ?? 0)
          nonReuseOverlaps = (s.exactNonReuseCounts[key] ?? 0)
            + (s.wildcardNonReuseCounts[portFamily] ?? 0)
        }
        if overlappingOwners != 0 {
          let sharedDatagram = proto == .udp && spec.reuse && nonReuseOverlaps == 0
          guard sharedDatagram else { return nil }
        }
      }
      let owner = s.nextTupleOwner
      s.nextTupleOwner = s.nextTupleOwner &+ 1
      if s.nextTupleOwner == 0 { s.nextTupleOwner = 1 }
      var claims: [TupleClaim] = []
      for spec in specs {
        let claim = TupleClaim(address: spec.address, reuse: spec.reuse, owner: owner)
        let portFamily = TuplePortFamily(
          family: spec.address.family, port: spec.address.port)
        let key = TupleKey(address: spec.address)
        let wildcard = spec.address.isUnspecified && spec.address.zone == 0
        s.portOwnerCounts[portFamily, default: 0] += 1
        if !spec.reuse { s.portNonReuseCounts[portFamily, default: 0] += 1 }
        if wildcard {
          s.wildcardOwners[portFamily, default: []].insert(owner)
          if !spec.reuse { s.wildcardNonReuseCounts[portFamily, default: 0] += 1 }
        } else {
          s.exactOwners[key, default: []].insert(owner)
          if !spec.reuse { s.exactNonReuseCounts[key, default: 0] += 1 }
        }
        claims.append(claim)
      }
      s.claimsByOwner[owner] = claims
      return owner
    }
  }

  private func socketLocalAddress(_ fd: Int32) -> NetAddress? {
    var ss = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let rc = withUnsafeMutablePointer(to: &ss) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    guard rc == 0 else { return nil }
    return withUnsafePointer(to: &ss) { NetAddress(storage: $0) }
  }

  /// Claim the concrete tuple selected by a port-zero host bind. The caller
  /// holds `tupleCreation`, so this read-back and insertion are atomic with
  /// respect to every other broker-mediated bind. If another live endpoint
  /// already owns the tuple or its wildcard shadow, the just-bound host
  /// socket is closed and creation fails instead of leaking split ownership.
  private func acquireBoundTupleClaim(
    fd: Int32, proto: NetProtocol, dualStack: Bool, reuse: Bool, app: String
  ) throws -> UInt64? {
    var ss = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let rc = withUnsafeMutablePointer(to: &ss) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
    }
    guard rc == 0, let bound = withUnsafePointer(to: &ss, { NetAddress(storage: $0) }) else {
      let e = errno
      _ = systemClose(fd)
      release(app)
      throw NetError.host(rc == 0 ? EINVAL : e)
    }
    let specs = tupleClaimSpecs(proto: proto, local: bound, dualStack: dualStack, reuse: reuse)
    guard !specs.isEmpty else { return nil }
    guard let owner = acquireTupleClaims(proto: proto, specs: specs) else {
      _ = systemClose(fd)
      release(app)
      throw NetError.host(EADDRINUSE)
    }
    return owner
  }

  func releaseTupleClaims(owner: UInt64) {
    state.withLock { s in
      guard let claims = s.claimsByOwner.removeValue(forKey: owner) else { return }
      for claim in claims {
        let portFamily = TuplePortFamily(
          family: claim.address.family, port: claim.address.port)
        let key = TupleKey(address: claim.address)
        if let count = s.portOwnerCounts[portFamily] {
          if count <= 1 { s.portOwnerCounts[portFamily] = nil }
          else { s.portOwnerCounts[portFamily] = count - 1 }
        }
        if !claim.reuse, let count = s.portNonReuseCounts[portFamily] {
          if count <= 1 { s.portNonReuseCounts[portFamily] = nil }
          else { s.portNonReuseCounts[portFamily] = count - 1 }
        }
        if claim.wildcard {
          if var owners = s.wildcardOwners[portFamily] {
            owners.remove(owner)
            if owners.isEmpty { s.wildcardOwners[portFamily] = nil }
            else { s.wildcardOwners[portFamily] = owners }
          }
          if !claim.reuse, let count = s.wildcardNonReuseCounts[portFamily] {
            if count <= 1 { s.wildcardNonReuseCounts[portFamily] = nil }
            else { s.wildcardNonReuseCounts[portFamily] = count - 1 }
          }
        } else {
          if var owners = s.exactOwners[key] {
            owners.remove(owner)
            if owners.isEmpty { s.exactOwners[key] = nil }
            else { s.exactOwners[key] = owners }
          }
          if !claim.reuse, let count = s.exactNonReuseCounts[key] {
            if count <= 1 { s.exactNonReuseCounts[key] = nil }
            else { s.exactNonReuseCounts[key] = count - 1 }
          }
        }
      }
    }
  }

  private func releaseCreationFailure(app: String, tupleOwner: UInt64?) {
    if let tupleOwner { releaseTupleClaims(owner: tupleOwner) }
    release(app)
  }

  static func configure(_ fd: Int32) {
    #if os(macOS)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
    #endif
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
  }

  private func gate(_ f: NetFlow) throws {
    let v = policy.check(f)
    guard v == .allow else {
      count(denied: true)
      if case .deny(let why) = v { throw NetError.denied(why) }
      return
    }
    guard reserve(f.app) else { throw NetError.limit }
  }
  private func socket(
    _ family: NetAddress.Family, _ type: Int32, _ app: String, dualStack: Bool = false,
    tupleOwner: UInt64? = nil
  ) throws -> Int32 {
    let fd = systemSocket(family == .v4 ? AF_INET : AF_INET6, type, 0)
    guard fd >= 0 else {
      releaseCreationFailure(app: app, tupleOwner: tupleOwner)
      throw NetError.host(errno)
    }
    Self.configure(fd)
    if family == .v6 {
      // Family is explicit endpoint lifecycle state, never a host-dependent
      // socket default. A non-dual IPv6 endpoint is hard v6-only; a
      // dual-stack endpoint clears the bit before bind/connect so the host
      // performs the same IPv4-mapped surface normalization Tarwin specifies.
      var only: Int32 = dualStack ? 0 : 1
      guard setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &only, 4) == 0 else {
        let e = errno
        _ = systemClose(fd)
        releaseCreationFailure(app: app, tupleOwner: tupleOwner)
        throw NetError.host(e)
      }
    }
    return fd
  }

  /// Starts a non-blocking TCP connect; poll `connectResult()` on writability.
  /// `local` is the endpoint's pre-connect bind when supplied. It chooses
  /// source tuple only: unlike `listen`, a bound but unconnected stream
  /// admits no peer, so this remains client authority rather than server
  /// authority. `background` is the immutable QoS attribution of the
  /// creating thread, recorded once rather than inferred per operation.
  /// When `dualStack` is true the endpoint is an IPv6 endpoint: a peer in
  /// unscoped IPv4-mapped spelling keeps that spelling on the endpoint while
  /// policy sees the IPv4 flow it names, matching the native DualStack rule.
  /// A scoped mapped tuple is invalid because an IPv4 wire flow has no IPv6 zone.
  public func connect(
    app: String, on local: NetAddress? = nil, to peer: NetAddress,
    background: Bool = false, dualStack: Bool = false
  ) throws -> HostedSocketEndpoint {
    let socketPeer: NetAddress
    let surfacePeer: NetAddress
    let endpointFamily: NetAddress.Family
    let socketLocal: NetAddress?
    if dualStack {
      // The endpoint surface is IPv6, so both native and IPv4-mapped peers
      // must arrive in that family. The host AF_INET6 socket also expects
      // the mapped spelling; only policy and flow accounting unmap it to
      // the IPv4 wire tuple it names.
      guard peer.family == .v6 else { throw NetError.host(EAFNOSUPPORT) }
      if let local, local.family != .v6 { throw NetError.host(EAFNOSUPPORT) }
      if peer.isIPv4Mapped && peer.zone != 0 { throw NetError.host(EINVAL) }
      if let local, local.isIPv4Mapped && local.zone != 0 { throw NetError.host(EINVAL) }
      socketPeer = peer
      surfacePeer = peer
      endpointFamily = .v6
      socketLocal = local
    } else {
      socketPeer = peer.unmapped
      surfacePeer = socketPeer
      endpointFamily = socketPeer.family
      socketLocal = local?.unmapped
      if let socketLocal, socketLocal.family != endpointFamily {
        throw NetError.host(EAFNOSUPPORT)
      }
    }
    let policyPeer = peer.unmapped
    try gate(NetFlow(app: app, proto: .tcp, direction: .outbound, address: policyPeer))
    let fd = try socket(endpointFamily, streamSocketType, app, dualStack: dualStack)
    // Tarwin stream endpoints begin with NoDelay false, exercising the
    // transport's small-write avoidance exactly as the native stack does.
    // Make that explicit rather than inheriting a host-wide default.
    var noDelay: Int32 = 0
    var keepAlive: Int32 = 0
    guard setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &noDelay, 4) == 0,
      setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &keepAlive, 4) == 0
    else {
      let e = errno
      _ = systemClose(fd)
      release(app)
      throw NetError.host(e)
    }
    if let socketLocal {
      guard socketLocal.family == endpointFamily else {
        _ = systemClose(fd)
        release(app)
        throw NetError.host(EAFNOSUPPORT)
      }
      guard socketLocal.withSockaddr({ bind(fd, $0, $1) }) == 0 else {
        let e = errno
        _ = systemClose(fd)
        release(app)
        throw NetError.host(e)
      }
    }
    let rc = socketPeer.withSockaddr { systemConnect(fd, $0, $1) }
    guard rc == 0 || errno == EINPROGRESS else {
      let e = errno
      _ = systemClose(fd)
      release(app)
      throw NetError.host(e)
    }
    return HostedSocketEndpoint(
      kind: .stream, app: app, creatorBackground: background, fd: fd,
      family: endpointFamily, dualStack: dualStack, remote: surfacePeer, network: self)
  }

  /// Start a TCP listener. `background` is the service endpoint's immutable
  /// QoS attribution; streams accepted from it inherit that attribution,
  /// exactly as native worker listener promotion inherits its listener's.
  /// When `dualStack` is true the listener is an IPv6 endpoint whose
  /// wildcard or explicitly mapped binding also owns its IPv4 wire shadow;
  /// accepted IPv4 streams keep IPv4-mapped endpoint-surface tuples while
  /// policy judges the IPv4 flow. The host socket is put in dual mode before
  /// bind, so the mode is creation lifecycle state rather than a retrofit.
  public func listen(
    app: String, on local: NetAddress, backlog: Int32 = 128, background: Bool = false,
    dualStack: Bool = false
  ) throws -> HostedSocketEndpoint {
    try tupleCreation.withLock { _ in
    if dualStack, local.family != .v6 { throw NetError.host(EAFNOSUPPORT) }
    if dualStack, local.isIPv4Mapped, local.zone != 0 { throw NetError.host(EINVAL) }
    let policyLocal = dualStack ? local.unmapped : local
    try gate(NetFlow(app: app, proto: .tcp, direction: .listen, address: policyLocal))
    let specs = tupleClaimSpecs(proto: .tcp, local: local, dualStack: dualStack, reuse: false)
    var tupleOwner: UInt64?
    if specs.isEmpty {
      tupleOwner = nil
    } else if let owner = acquireTupleClaims(proto: .tcp, specs: specs) {
      tupleOwner = owner
    } else {
      release(app)
      throw NetError.host(EADDRINUSE)
    }
    let fd = try socket(
      local.family, streamSocketType, app, dualStack: dualStack, tupleOwner: tupleOwner)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, 4)
    guard local.withSockaddr({ bind(fd, $0, $1) }) == 0, systemListen(fd, backlog) == 0 else {
      let e = errno
      _ = systemClose(fd)
      releaseCreationFailure(app: app, tupleOwner: tupleOwner)
      throw NetError.host(e)
    }
    if local.port == 0 {
      tupleOwner = try acquireBoundTupleClaim(
        fd: fd, proto: .tcp, dualStack: dualStack, reuse: false, app: app)
    }
    return HostedSocketEndpoint(
      kind: .listener, app: app, creatorBackground: background, fd: fd,
      family: local.family, dualStack: dualStack, remote: nil, network: self,
      tupleOwner: tupleOwner)
    }
  }

  /// Configure and bind one datagram socket. The host requires SO_BROADCAST
  /// before a limited-broadcast send. That option is mechanism, not
  /// authority: policy still filters every destination before sendmsg(), and
  /// no entitlement implies broadcast. Packet information is enabled before
  /// binding so every received datagram can carry destination evidence.
  /// `reuseAddress` is the hosted rendering of the endpoint creation bit:
  /// it is chosen before the bind, never inferred from a later operation,
  /// and overlapping-tuple sharing requires every participant to carry it.
  private func bindDatagramSocket(
    _ fd: Int32, local: NetAddress, app: String, reuseAddress: Bool,
    tupleOwner: UInt64? = nil
  ) throws {
    var broadcast: Int32 = 1
    var packetInfo: Int32 = 1
    var reuse: Int32 = reuseAddress ? 1 : 0
    var reusePort: Int32 = reuseAddress ? 1 : 0
    let packetInfoEnabled = local.family == .v4
      ? setsockopt(fd, Int32(IPPROTO_IP), IP_PKTINFO, &packetInfo, 4) == 0
      : setsockopt(fd, Int32(IPPROTO_IPV6), ipv6ReceivePacketInfoOption, &packetInfo, 4) == 0
    // BSD and Linux split the host mechanisms: SO_REUSEADDR relaxes the
    // address-use check while simultaneous UDP tuple sharing needs
    // SO_REUSEPORT on every participant. Tarwin has one endpoint creation
    // bit with the both-participants rule, so the broker uses the pair as
    // one mechanism rather than exposing host-specific halves.
    guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, 4) == 0,
      setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, 4) == 0,
      setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reusePort, 4) == 0, packetInfoEnabled,
      local.withSockaddr({ bind(fd, $0, $1) }) == 0
    else {
      let e = errno
      _ = systemClose(fd)
      releaseCreationFailure(app: app, tupleOwner: tupleOwner)
      throw NetError.host(e)
    }
  }

  /// A UDP endpoint bound to `local` (port 0 picks one). Binding beyond
  /// loopback with a fixed port is a listen and needs `server`.
  /// `background` is immutable creation-time QoS attribution, not a
  /// per-datagram precedence mutable by the application. `reuseAddress`
  /// mirrors Tarwin's endpoint creation bit: overlapping datagram tuples may
  /// share a port only when both endpoints were created with it. The broker
  /// does not retrofit the option after a bind, where host socket semantics
  /// can no longer express that lifecycle honestly. When `dualStack` is
  /// true the endpoint is IPv6 and its wildcard or explicitly mapped binding
  /// also owns the corresponding IPv4 wire shadow; IPv4 traffic appears in
  /// IPv4-mapped endpoint-surface spelling while policy judges the IPv4
  /// flow it names. A scoped mapped tuple is invalid because an IPv4 wire
  /// flow has no IPv6 zone.
  public func datagram(
    app: String, on local: NetAddress, background: Bool = false, reuseAddress: Bool = false,
    dualStack: Bool = false
  ) throws -> HostedSocketEndpoint {
    try tupleCreation.withLock { _ in
    if dualStack, local.family != .v6 { throw NetError.host(EAFNOSUPPORT) }
    if dualStack, local.isIPv4Mapped, local.zone != 0 { throw NetError.host(EINVAL) }
    let policyLocal = dualStack ? local.unmapped : local
    let listening = policyLocal.port != 0 && !policyLocal.isLoopback
    if listening {
      try gate(NetFlow(app: app, proto: .udp, direction: .listen, address: policyLocal))
    } else {
      guard reserve(app) else { throw NetError.limit }
    }
    let specs = tupleClaimSpecs(proto: .udp, local: local, dualStack: dualStack, reuse: reuseAddress)
    var tupleOwner: UInt64?
    if specs.isEmpty {
      tupleOwner = nil
    } else if let owner = acquireTupleClaims(proto: .udp, specs: specs) {
      tupleOwner = owner
    } else {
      release(app)
      throw NetError.host(EADDRINUSE)
    }
    let fd = try socket(
      local.family, datagramSocketType, app, dualStack: dualStack, tupleOwner: tupleOwner)
    try bindDatagramSocket(
      fd, local: local, app: app, reuseAddress: reuseAddress, tupleOwner: tupleOwner)
    if local.port == 0 {
      tupleOwner = try acquireBoundTupleClaim(
        fd: fd, proto: .udp, dualStack: dualStack, reuse: reuseAddress, app: app)
    }
    return HostedSocketEndpoint(
      kind: .datagram, app: app, creatorBackground: background, fd: fd,
      family: local.family, dualStack: dualStack, remote: nil, network: self,
      tupleOwner: tupleOwner)
    }
  }

  /// A UDP endpoint whose peer is fixed by endpointConnect semantics. The
  /// association is client authority: the host socket itself filters input
  /// to the peer, so binding a non-loopback local tuple does not become an
  /// unsolicited listen grant. Once connected the association admits the
  /// peer's replies even before the first payload emission, exactly as a
  /// connected UDP endpoint's fixed peer does. `background` is immutable
  /// creation-time QoS attribution carried by every datagram operation.
  /// `reuseAddress` has the same creation-time tuple-sharing contract as
  /// an unconnected datagram endpoint, including wildcard/specific overlap.
  /// When `dualStack` is true the fixed
  /// peer is an IPv6 endpoint-surface tuple: IPv4 destinations are spelled
  /// in mapped form, the host AF_INET6 socket uses that spelling, and policy
  /// sees the IPv4 wire flow it names. Scoped mapped tuples are invalid because
  /// IPv4 wire flows have no IPv6 zone.
  public func connectDatagram(
    app: String, on local: NetAddress? = nil, to peer: NetAddress,
    background: Bool = false, reuseAddress: Bool = false, dualStack: Bool = false
  ) throws -> HostedSocketEndpoint {
    try tupleCreation.withLock { _ in
    let socketPeer: NetAddress
    let surfacePeer: NetAddress
    let socketLocal: NetAddress
    let endpointFamily: NetAddress.Family
    if dualStack {
      guard peer.family == .v6 else { throw NetError.host(EAFNOSUPPORT) }
      if let local, local.family != .v6 { throw NetError.host(EAFNOSUPPORT) }
      if peer.isIPv4Mapped && peer.zone != 0 { throw NetError.host(EINVAL) }
      if let local, local.isIPv4Mapped && local.zone != 0 { throw NetError.host(EINVAL) }
      socketPeer = peer
      surfacePeer = peer
      endpointFamily = .v6
      socketLocal = local ?? .any(.v6)
    } else {
      socketPeer = peer.unmapped
      surfacePeer = socketPeer
      endpointFamily = socketPeer.family
      socketLocal = (local ?? .any(endpointFamily)).unmapped
      guard socketLocal.family == endpointFamily else { throw NetError.host(EAFNOSUPPORT) }
    }
    if dualStack, socketLocal.isIPv4Mapped, socketLocal.zone != 0 { throw NetError.host(EINVAL) }
    let flowPeer = peer.unmapped
    try gate(NetFlow(app: app, proto: .udp, direction: .outbound, address: flowPeer))
    let specs = tupleClaimSpecs(
      proto: .udp, local: socketLocal, dualStack: dualStack, reuse: reuseAddress)
    var tupleOwner: UInt64?
    if specs.isEmpty {
      tupleOwner = nil
    } else if let owner = acquireTupleClaims(proto: .udp, specs: specs) {
      tupleOwner = owner
    } else {
      release(app)
      throw NetError.host(EADDRINUSE)
    }
    let fd = try socket(
      endpointFamily, datagramSocketType, app, dualStack: dualStack, tupleOwner: tupleOwner)
    try bindDatagramSocket(
      fd, local: socketLocal, app: app, reuseAddress: reuseAddress, tupleOwner: tupleOwner)
    if socketLocal.port == 0 {
      tupleOwner = try acquireBoundTupleClaim(
        fd: fd, proto: .udp, dualStack: dualStack, reuse: reuseAddress, app: app)
    }
    let rc = socketPeer.withSockaddr { systemConnect(fd, $0, $1) }
    guard rc == 0 else {
      let e = errno
      _ = systemClose(fd)
      releaseCreationFailure(app: app, tupleOwner: tupleOwner)
      throw NetError.host(e)
    }
    remember(app, flowPeer)
    return HostedSocketEndpoint(
      kind: .datagram, app: app, creatorBackground: background, fd: fd,
      family: endpointFamily, dualStack: dualStack, remote: surfacePeer, network: self,
      tupleOwner: tupleOwner)
    }
  }
}
