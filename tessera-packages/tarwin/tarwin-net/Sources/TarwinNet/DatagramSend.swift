import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSyscall

/// Nonblocking worker lookup. The caller authorizes destination, source and
/// route for this endpoint/interface generation; a peer cannot supply a route.
public enum DatagramRouteResult {
  case route(UdpRoute)
  case denied, unreachable
}
private struct DatagramSource {
  let spans: [UnsafeRawBufferPointer], bytes: Int, peer: DatagramPeer?
  /// The sender's transmit time (NET-047); zero asks for none.
  let departure: UInt64
  /// `timed`: the first span is the message's transmit time, eight
  /// little-endian bytes, read here while the snapshot is pinned.
  init?(_ spans: [UnsafeRawBufferPointer], limit: Int, peer: DatagramPeer?, timed: Bool = false) {
    guard !spans.isEmpty, spans.count <= limit else { return nil }
    var spans = spans
    var departure: UInt64 = 0
    if timed {
      let first = spans.removeFirst()
      guard first.count == 8, first.baseAddress != nil else { return nil }
      for i in 0..<8 { departure |= UInt64(first[i]) << UInt64(i * 8) }
    }
    self.departure = departure
    var n = 0
    for span in spans {
      guard span.count <= 65527 - n, span.isEmpty || span.baseAddress != nil else { return nil }
      n += span.count
    }
    self.spans = spans
    bytes = n
    self.peer = peer
  }
  func payloadBytes() -> [UInt8] {
    var payload: [UInt8] = []
    payload.reserveCapacity(bytes)
    for span in spans { payload.append(contentsOf: span) }
    return payload
  }
  func packet(_ route: UdpRoute) -> [UInt8] {
    guard case .packet(let ip) = udpOutput(route, payloadBytes()) else { preconditionFailure() }
    return ip
  }
}
/// Completion hands complete packets to the bounded egress queue. It
/// does not imply on-wire delivery. A batch may return a nonempty prefix.
public struct DatagramSend: ~Copyable {
  private var grant: EndpointGrant<UdpMailbox>
  private let messages: [DatagramSource], records: UnsafeMutableRawBufferPointer?
  private let more: Bool
  private init(
    _ grant: consuming EndpointGrant<UdpMailbox>, _ messages: [DatagramSource],
    _ records: UnsafeMutableRawBufferPointer?, more: Bool
  ) {
    self.grant = consume grant
    self.messages = messages
    self.records = records
    self.more = more
  }
  /// `transmitTimes`: the composition publishes with the form of
  /// `UdpMailbox.publish` that is given each packet's transmit time. Without
  /// it a send carrying one (`SendFlags` bit 2, NET-047) is unsupported
  /// rather than sent at some other time.
  public static func begin<P: IoPorts & ~Copyable>(
    call: UInt64, caller: borrowing ProcessExecution, name: UInt64, port: UInt64, key: UInt64,
    flags: UInt32, sources: [UnsafeRawBufferPointer], peer: DatagramPeer?, maxVectors: Int,
    transmitTimes: Bool = false,
    ports: inout P, permitted: Bool,
    resolve: (UnsafePointer<ObjectHeader>) -> UdpMailbox?,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> EndpointIoStart<DatagramSend> {
    guard call == TarwinCall.endpointSend || call == TarwinCall.endpointSendTo,
      flags & ~(transmitTimes ? 7 : 3) == 0
    else { return .unsupported }
    guard permitted, caller.exit == nil else { return .denied }
    guard (call == TarwinCall.endpointSendTo) == (peer != nil), flags & 6 != 6,
      let m = DatagramSource(sources, limit: maxVectors, peer: peer, timed: flags & 4 != 0)
    else { return .invalid }
    return EndpointGrant.acquire(
      caller: caller, name: name, port: port, key: key, rights: 8, ports: &ports, resolve: resolve,
      supports: { peer != nil || (!$0.binding.peer.isEmpty && $0.binding.peerPort != 0) },
      retire: retire
    ) { (g: consuming EndpointGrant<UdpMailbox>) in
      DatagramSend(consume g, [m], nil, more: flags & 2 != 0)
    }
  }
  public static func beginMany<P: IoPorts & ~Copyable>(
    call: UInt64, caller: borrowing ProcessExecution, name: UInt64, port: UInt64, key: UInt64,
    flags: UInt32, sources: [[UnsafeRawBufferPointer]], records: UnsafeMutableRawBufferPointer,
    maxMessages: Int, maxVectors: Int, transmitTimes: Bool = false,
    ports: inout P, permitted: Bool, resolve: (UnsafePointer<ObjectHeader>) -> UdpMailbox?,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> EndpointIoStart<DatagramSend> {
    guard call == TarwinCall.endpointSendMany, flags & ~(transmitTimes ? 7 : 3) == 0
    else { return .unsupported }
    guard permitted, caller.exit == nil else { return .denied }
    guard flags & 6 != 6, !sources.isEmpty, sources.count <= maxMessages, sources.count <= Int.max / 56,
      records.count == sources.count * 56, records.baseAddress != nil
    else { return .invalid }
    var messages: [DatagramSource] = []
    var left = maxVectors
    for (i, v) in sources.enumerated() {
      guard
        let peer = DatagramPeer(
          record: .init(rebasing: UnsafeRawBufferPointer(records)[i * 56 + 16..<i * 56 + 48])),
        let m = DatagramSource(v, limit: left, peer: peer, timed: flags & 4 != 0)
      else { return .invalid }
      left -= v.count
      messages.append(m)
    }
    return EndpointGrant.acquire(
      caller: caller, name: name, port: port, key: key, rights: 8, ports: &ports, resolve: resolve,
      supports: { _ in true }, retire: retire
    ) { (g: consuming EndpointGrant<UdpMailbox>) in
      DatagramSend(consume g, messages, records, more: flags & 2 != 0)
    }
  }
  public func matches(port: UInt64, operation: PortOperation) -> Bool {
    grant.matches(port: port, operation: operation)
  }
  public mutating func poll<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, permitted: Bool,
    route: (UInt64, UInt32, UInt64, DatagramPeer) -> DatagramRouteResult, releasePins: () -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> SendProgress {
    guard grant.active else { return .inactive }
    let box = grant.payload
    let binding = box.binding
    let width = binding.family == .v4 ? 4 : 16

    if more {
      // Corked fragments complete when accepted into endpoint state, not
      // when emitted. Batch semantics remain a prefix: a later malformed or
      // mismatched record does not invalidate fragments already accepted.
      var err: UInt32 = 0
      var accepted = 0
      if !permitted {
        err = 4
      } else if box.closed {
        err = 23
      } else {
        for m in messages {
          guard let peer = m.peer ?? DatagramPeer(address: binding.peer, port: binding.peerPort)
          else {
            if accepted == 0 { err = 23 }
            break
          }
          guard peer.address.count == width, peer.scope == 0 || peer.scope == box.interface else {
            if accepted == 0 { err = 64 }
            break
          }
          let chunk = m.payloadBytes()
          let pending = box.corked?.payload.count ?? 0
          let headerBytes = width == 4 ? 28 : 48
          guard pending + chunk.count + headerBytes <= box.egress.byteLimit - box.egress.bytes
          else {
            if accepted == 0 { err = 6 }
            break
          }
          let applied = box.applyCork(
            destination: peer.address, port: peer.port, chunk: chunk, more: true)
          guard applied.error == 0 else {
            if accepted == 0 { err = 1 }
            break
          }
          accepted += 1
        }
      }
      let records = self.records
      let firstBytes = messages[0].bytes
      grant.finish(at: now, ports: &ports, releasePins: releasePins, retire: retire) {
        var p = PortPacket()
        guard accepted != 0 else {
          p.error = err == 0 ? 1 : err
          p.subsystem = 6
          return p
        }
        if let records {
          for (i, m) in messages.prefix(accepted).enumerated() {
            storeNetScalar(UInt64(m.bytes), bytes: 8, at: i * 56 + 48, in: records)
            storeNetScalar(0, bytes: 4, at: i * 56 + 12, in: records)
          }
        }
        p.result0 = UInt64(records == nil ? firstBytes : accepted)
        return p
      }
      return .finished
    }

    var routes: [UdpRoute] = []
    var err: UInt32 = 0
    var room = box.egress.byteLimit - box.egress.bytes
    if !permitted {
      err = 4
    } else if box.closed {
      err = 23
    } else {
      var flushBytes = box.corked?.payload.count ?? 0
      var flushPeer = box.corked.map { (address: $0.destination, port: $0.port) }
      planning: for m in messages {
        guard let peer = m.peer ?? DatagramPeer(address: binding.peer, port: binding.peerPort)
        else {
          err = 23
          break
        }
        guard peer.address.count == width, peer.scope == 0 || peer.scope == box.interface else {
          err = 64
          break
        }
        if let pending = flushPeer,
          pending.address != peer.address || pending.port != peer.port
        {
          err = 1
          break
        }
        if flushBytes + m.bytes > 65527 || !NetWorker.transmitTimeAllowed(m.departure, at: now) {
          err = 1
          break
        }
        var r: UdpRoute
        switch route(binding.process, box.interface, box.epoch, peer) {
        case .route(let value): r = value
        case .denied:
          err = 4
          break planning
        case .unreachable:
          err = 62
          break planning
        }
        // Multicast egress uses the endpoint's hop option, not the route's
        // unicast-oriented default: IP_MULTICAST_TTL applies per socket.
        let hops = binding.effectiveHops(destination: peer.address, routeHops: r.hops)
        if hops != r.hops {
          r = UdpRoute(
            family: r.family, source: r.source, destination: r.destination,
            sourcePort: r.sourcePort, destinationPort: r.destinationPort,
            hops: hops, mtu: r.mtu)
        }
        guard r.family == binding.family, r.source.count == width, r.sourcePort == binding.port,
          binding.local.isEmpty || r.source == binding.local, r.destination == peer.address,
          r.destinationPort == peer.port, r.hops != 0
        else {
          err = 64
          break
        }
        let total = m.bytes + flushBytes + (width == 4 ? 28 : 48)
        guard width != 4 || total <= 65535, UInt32(total) <= r.mtu, total <= box.egress.byteLimit
        else {
          err = 6
          break
        }
        guard room >= total, routes.count < box.egress.room else { break }
        room -= total
        flushBytes = 0
        flushPeer = nil
        routes.append(r)
      }
    }
    guard !routes.isEmpty || err != 0 else { return .waiting }
    let messages = self.messages
    let records = self.records
    grant.finish(at: now, ports: &ports, releasePins: releasePins, retire: retire) {
      var p = PortPacket()
      guard !routes.isEmpty else {
        p.error = err
        p.subsystem = 6
        return p
      }
      // Emission consumes the cork even though UDP may lose the packet: the
      // syscall completed, so the accumulated bytes have been handed off.
      let flushed = box.corked
      box.corked = nil
      for i in routes.indices {
        let m = messages[i]
        let r = routes[i]
        var payload = m.payloadBytes()
        if i == 0, let flushed { payload = flushed.payload + payload }
        guard case .packet(let ip) = udpOutput(r, payload) else { preconditionFailure() }
        box.egress.append(.init(route: r, ip: ip, departure: m.departure))
        if let records {
          storeNetScalar(UInt64(m.bytes), bytes: 8, at: i * 56 + 48, in: records)
          storeNetScalar(0, bytes: 4, at: i * 56 + 12, in: records)
        }
      }
      p.result0 = UInt64(records == nil ? messages[0].bytes : routes.count)
      return p
    }
    return .finished
  }
  @discardableResult public mutating func withdraw<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, releasePins: () -> Void,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> Bool {
    grant.withdraw(at: now, ports: &ports, releasePins: releasePins, retire: retire)
  }
}
