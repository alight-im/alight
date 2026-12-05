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

public enum NetError: Error, Equatable {
  case denied(String), limit, closed, wouldBlock, host(Int32)
}

public enum NetIO: Equatable {
  case bytes(Int)
  case wouldBlock
  case closed
}

/// One Tarwin network endpoint backed by one BSD socket owned by tarwind.
/// Sockets are non-blocking, close-on-exec and never raise SIGPIPE; `fd`
/// is for readiness registration in tarwind's event queue only.
public final class HostedSocketEndpoint: @unchecked Sendable {
  public enum Kind: Sendable, Equatable { case stream, listener, datagram }
  public let kind: Kind, app: String
  public let fd: Int32
  public let family: NetAddress.Family
  private let network: HostedNetwork
  /// For streams: the peer. For datagrams: the connected peer, if any.
  public let remote: NetAddress?
  private let closed = Atomic(false)

  init(
    kind: Kind, app: String, fd: Int32, family: NetAddress.Family, remote: NetAddress?,
    network: HostedNetwork
  ) {
    self.kind = kind
    self.app = app
    self.fd = fd
    self.family = family
    self.remote = remote
    self.network = network
  }
  deinit { close() }

  public func close() {
    guard !closed.exchange(true, ordering: .acquiringAndReleasing) else { return }
    _ = systemClose(fd)
    network.release(app)
  }
  public var isClosed: Bool { closed.load(ordering: .acquiring) }

  public var local: NetAddress? {
    var ss = sockaddr_storage()
    var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
    let rc = withUnsafeMutablePointer(to: &ss) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
    }
    return rc == 0 ? withUnsafePointer(to: &ss) { NetAddress(storage: $0) } : nil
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

  public func send(_ bytes: UnsafeRawBufferPointer) -> NetIO {
    guard kind == .stream, !isClosed else { return .closed }
    if bytes.isEmpty { return .bytes(0) }
    return Self.io(systemSend(fd, bytes.baseAddress, bytes.count, noSignalSendFlags))
  }
  public func receive(into buf: UnsafeMutableRawBufferPointer) -> NetIO {
    guard kind == .stream, !isClosed, !buf.isEmpty else { return .closed }
    return Self.io(recv(fd, buf.baseAddress, buf.count, 0))
  }
  public func shutdown(read: Bool, write: Bool) {
    guard read || write else { return }
    _ = systemShutdown(fd, Int32(read && write ? SHUT_RDWR : read ? SHUT_RD : SHUT_WR))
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
      guard let peer = withUnsafePointer(to: &ss, { NetAddress(storage: $0) }),
        network.policy.check(NetFlow(app: app, proto: .tcp, direction: .inbound, address: peer))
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
        kind: .stream, app: app, fd: c, family: peer.family, remote: peer, network: network)
    }
  }

  /// Datagram send; every destination is filtered before sendto().
  public func sendDatagram(_ bytes: UnsafeRawBufferPointer, to peer: NetAddress) throws -> NetIO {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    let wirePeer = peer.unmapped
    let verdict = network.policy.check(
      NetFlow(app: app, proto: .udp, direction: .outbound, address: wirePeer))
    guard verdict == .allow else {
      network.count(denied: true)
      if case .deny(let why) = verdict { throw NetError.denied(why) }
      throw NetError.denied("")
    }
    guard wirePeer.family == family else { throw NetError.host(EAFNOSUPPORT) }
    let n = wirePeer.withSockaddr { sa, len in
      sendto(fd, bytes.baseAddress, bytes.count, noSignalSendFlags, sa, len)
    }
    // Only a datagram the host accepted creates reply authority; a blocked
    // or failed emission must not admit a later stranger as a reply.
    if n >= 0 { network.remember(app, wirePeer) }
    return n >= 0 ? .bytes(n) : Self.io(n)
  }

  /// Joins one any-source multicast group on this datagram endpoint.
  /// Joining is listen authority: it is filtered before the host socket
  /// option. Interface indexes are numeric; zero lets the host choose the
  /// default interface, while an IPv6 group zone supplies the index already
  /// carried by the address. A conflicting explicit index is invalid.
  public func joinMulticast(_ group: NetAddress, interfaceIndex: UInt32 = 0) throws {
    let wireGroup = try multicastGroup(group, interfaceIndex: interfaceIndex)
    let verdict = network.policy.check(
      NetFlow(app: app, proto: .udp, direction: .listen, address: wireGroup.group))
    guard verdict == .allow else {
      network.count(denied: true)
      if case .deny(let why) = verdict { throw NetError.denied(why) }
      throw NetError.denied("")
    }
    try multicastMembership(wireGroup, command: MCAST_JOIN_GROUP)
  }

  /// Leaves one multicast group. Leaving only reduces what the endpoint can
  /// receive, so it is not a new grant decision.
  public func leaveMulticast(_ group: NetAddress, interfaceIndex: UInt32 = 0) throws {
    let wireGroup = try multicastGroup(group, interfaceIndex: interfaceIndex)
    try multicastMembership(wireGroup, command: MCAST_LEAVE_GROUP)
  }

  private func multicastGroup(
    _ group: NetAddress, interfaceIndex: UInt32
  ) throws -> (group: NetAddress, interfaceIndex: UInt32) {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    let wireGroup = group.unmapped
    guard wireGroup.family == family else { throw NetError.host(EAFNOSUPPORT) }
    guard wireGroup.isMulticast else { throw NetError.host(EINVAL) }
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

  /// Receives one datagram. Datagrams from sources the filter denies are
  /// dropped; replies from peers this app sent to are allowed.
  public func receiveDatagram(into buf: UnsafeMutableRawBufferPointer) throws -> (Int, NetAddress)? {
    guard kind == .datagram, !isClosed else { throw NetError.closed }
    while true {
      var ss = sockaddr_storage()
      var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
      let n = withUnsafeMutablePointer(to: &ss) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          recvfrom(fd, buf.baseAddress, buf.count, 0, $0, &len)
        }
      }
      if n < 0 {
        if errno == EINTR { continue }
        if errno == EAGAIN { return nil }
        throw NetError.host(errno)
      }
      guard let peer = withUnsafePointer(to: &ss, { NetAddress(storage: $0) }) else { continue }
      if network.replied(app, peer)
        || network.policy.check(NetFlow(app: app, proto: .udp, direction: .inbound, address: peer))
          == .allow
      {
        return (n, peer)
      }
      network.count(denied: true)
    }
  }
}

/// tarwind's socket broker: the only place hosted Tarwin opens host sockets.
/// Each call is filtered first, so a denied flow never reaches the socket API.
public final class HostedNetwork: @unchecked Sendable {
  public let policy: NetPolicy
  public let perAppLimit: Int
  private struct State {
    var open: [String: Int] = [:]
    var peers: [String: Set<NetAddress>] = [:]
    var denied = 0
  }
  private let state = Mutex(State())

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
  private func socket(_ family: NetAddress.Family, _ type: Int32, _ app: String) throws -> Int32 {
    let fd = systemSocket(family == .v4 ? AF_INET : AF_INET6, type, 0)
    guard fd >= 0 else {
      release(app)
      throw NetError.host(errno)
    }
    Self.configure(fd)
    if family == .v6 {
      // Hosted endpoints have no dual-stack mode: family is a creation-time
      // fact, not host-dependent socket defaults. An IPv4 peer reached
      // through a mapped address uses the IPv4 socket the address names.
      var one: Int32 = 1
      guard setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &one, 4) == 0 else {
        let e = errno
        _ = systemClose(fd)
        release(app)
        throw NetError.host(e)
      }
    }
    return fd
  }

  /// Starts a non-blocking TCP connect; poll `connectResult()` on writability.
  public func connect(app: String, to peer: NetAddress) throws -> HostedSocketEndpoint {
    let wirePeer = peer.unmapped
    try gate(NetFlow(app: app, proto: .tcp, direction: .outbound, address: wirePeer))
    let fd = try socket(wirePeer.family, streamSocketType, app)
    var one: Int32 = 1
    setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, 4)
    let rc = wirePeer.withSockaddr { systemConnect(fd, $0, $1) }
    guard rc == 0 || errno == EINPROGRESS else {
      let e = errno
      _ = systemClose(fd)
      release(app)
      throw NetError.host(e)
    }
    return HostedSocketEndpoint(
      kind: .stream, app: app, fd: fd, family: wirePeer.family, remote: wirePeer, network: self)
  }

  public func listen(app: String, on local: NetAddress, backlog: Int32 = 128) throws
    -> HostedSocketEndpoint
  {
    try gate(NetFlow(app: app, proto: .tcp, direction: .listen, address: local))
    let fd = try socket(local.family, streamSocketType, app)
    var one: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, 4)
    guard local.withSockaddr({ bind(fd, $0, $1) }) == 0, systemListen(fd, backlog) == 0 else {
      let e = errno
      _ = systemClose(fd)
      release(app)
      throw NetError.host(e)
    }
    return HostedSocketEndpoint(
      kind: .listener, app: app, fd: fd, family: local.family, remote: nil, network: self)
  }

  /// A UDP endpoint bound to `local` (port 0 picks one). Binding beyond
  /// loopback with a fixed port is a listen and needs `server`.
  public func datagram(app: String, on local: NetAddress) throws -> HostedSocketEndpoint {
    let listening = local.port != 0 && !local.isLoopback
    if listening {
      try gate(NetFlow(app: app, proto: .udp, direction: .listen, address: local))
    } else {
      guard reserve(app) else { throw NetError.limit }
    }
    let fd = try socket(local.family, datagramSocketType, app)
    // The host requires SO_BROADCAST before a limited-broadcast send. The
    // option is mechanism, not authority: policy still filters every
    // destination before sendto(), and no entitlement implies broadcast.
    var broadcast: Int32 = 1
    guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &broadcast, 4) == 0,
      local.withSockaddr({ bind(fd, $0, $1) }) == 0
    else {
      let e = errno
      _ = systemClose(fd)
      release(app)
      throw NetError.host(e)
    }
    return HostedSocketEndpoint(
      kind: .datagram, app: app, fd: fd, family: local.family, remote: nil, network: self)
  }
}
