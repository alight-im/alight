import TarwinNetIPv6
/// The SYN a peer sent and the SYN/ACK that answers it (decision NET-071).
/// Nothing in this file allocates: what is kept of a SYN is one inline
/// value, and its answer is written through a `PacketWriter`.

/// A short run of bytes held inline: the body of one TCP option or a Fast
/// Open cookie. No option body is longer than the forty bytes a TCP header
/// has for all of its options (RFC 9293 section 3.1).
public struct TcpOptionBytes: Equatable, Sendable {
  private var room: (UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0)
  public private(set) var count = 0

  /// A copy of `bytes`; nil when they are more than forty.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count <= tcpOptionLimit else { return nil }
    count = bytes.count
    withUnsafeMutableBytes(of: &room) { raw in
      var writer = PacketWriter(raw)
      // Invariant: the room is forty bytes and `bytes` at most that.
      _ = writer.append(bytes)
    }
  }

  /// Run `body` over the held bytes, which are valid only during the call.
  public func with<R>(_ body: (PacketBytes) -> R) -> R {
    withUnsafeBytes(of: room) { raw in
      body(PacketBytes(UnsafeRawBufferPointer(rebasing: raw[0..<count])))
    }
  }

  /// Bytes past `count` are always zero, so the words compare whole.
  public static func == (a: TcpOptionBytes, b: TcpOptionBytes) -> Bool {
    a.count == b.count && a.room.0 == b.room.0 && a.room.1 == b.room.1 && a.room.2 == b.room.2
      && a.room.3 == b.room.3 && a.room.4 == b.room.4
  }
}

/// What a listener, or a connection whose SYN crossed its peer's, keeps of
/// the peer's SYN until the handshake ends. The SYN's payload is not part
/// of it: a payload accepted with a Fast Open cookie is held by whoever
/// holds this value, and any other is the peer's to send again.
struct TcpPeerSyn {
  let sequence: UInt32, window: UInt16, mss: UInt16?, scale: UInt8?, timestamp: UInt32?, sack: Bool
  /// How many bytes of payload the SYN carried.
  let payloadBytes: Int
  let fastOpenCookieRequest: Bool
  let fastOpenCookie: TcpOptionBytes?
  /// Byte prefix of payload the server accepted with a validated Fast Open
  /// cookie. Zero is also the ordinary-handshake fallback state.
  var fastOpenAcceptedBytes = 0
  /// The SYN's three ECN flag bits as one ACE-shaped value and its IP-ECN
  /// field — RFC 9768 Table 2 server inputs.
  let ace: UInt8
  let mark: IpEcn
  /// The SYN's MP_CAPABLE body exactly as offered, for responder validation.
  let mpSynBody: TcpOptionBytes?
  /// The SYN's MP_JOIN body when present — a new subflow for an existing
  /// session rather than a new connection.
  let mpJoinSynBody: TcpOptionBytes?

  init(_ p: TcpArrival) {
    sequence = p.sequence
    window = p.window
    mss = p.options.mss
    scale = p.options.scale
    timestamp = p.options.timestamp
    sack = p.options.sackPermitted
    ace = aceValue(ae: p.ae, cwr: p.flags & 0x80 != 0, ece: p.flags & 0x40 != 0)
    mark = p.ecn
    // An option body lies inside a TCP header's options, so it is held
    // whole.
    mpSynBody = p.multipath(0).flatMap { TcpOptionBytes($0) }
    mpJoinSynBody = p.multipath(1).flatMap { TcpOptionBytes($0) }
    payloadBytes = p.payload.count
    fastOpenCookieRequest = p.options.fastOpenCookieRequest
    fastOpenCookie = p.fastOpenCookie.flatMap { TcpOptionBytes($0) }
  }

  /// Write the SYN/ACK that answers this SYN at the writer's cursor. When
  /// the server is AccECN-capable and the SYN requested it, the SYN/ACK
  /// answers with the Table 2 reflection of the SYN's IP-ECN field.
  ///
  /// The options are those every SYN/ACK of `path` starts with, then the
  /// AccECN option, the MPTCP option of whichever responder is still
  /// negotiating and the Fast Open option with `fastOpenCookie`. When all
  /// of them pass forty bytes, the AccECN option is left out first (RFC
  /// 9768 section 3.2.3.2.1 sends it only when option space permits) and
  /// then the cookie (RFC 7413 section 4.1.2: a server may always decline
  /// to give one); the MPTCP option always fits beside the first.
  ///
  /// False, writing nothing, when the writer has too little room.
  func writeReply(
    path: TcpPath, sequence local: UInt32, capacity: Int, stamp: UInt32?, accurate: Bool = false,
    mpResponder: MpResponder? = nil, mpJoinResponder: MpJoinResponder? = nil,
    fastOpenCookie: TcpOptionBytes? = nil, omitFastOpen: Bool = false, omitAccEcn: Bool = false,
    to writer: inout PacketWriter
  ) -> Bool {
    let answer = accurate ? AccEcnNegotiation.serverAnswer(synAce: ace, synMark: mark, accurate: true) : 0
    let offer = accurate && ace == 0b111
    let ecnFlags: UInt8 =
      offer ? (answer & 2 != 0 ? TcpEcnBit.cwr : 0) | (answer & 1 != 0 ? TcpEcnBit.ece : 0) : 0
    let cookie = omitFastOpen ? nil : fastOpenCookie
    var space = TcpOptionSpace()
    return space.compose { options in
      guard
        writeTcpSynOptions(
          path, sack: sack, shift: scale == nil ? nil : tcpWindowShift(capacity),
          timestamp: timestamp == nil ? nil : stamp, echo: timestamp ?? 0, to: &options)
      else { return 0 }
      let base = options
      // Each attempt gives up one more of the options a SYN/ACK may go
      // without.
      var given = 0
      while given < 3 {
        var attempt = base
        // RFC 9768 §3.2.3.2.1: the confirming SYN/ACK carries the initial
        // byte counters as a path-traversal probe when option space permits.
        var whole =
          !(offer && !omitAccEcn && given == 0)
          || writeAccEcnOption(order: 0, e0b: 1, ceb: 0, e1b: 1, to: &attempt)
        if whole {
          var wrote = TcpOptionWrite.absent
          if let mpResponder {
            wrote = writeMultipathOption(to: &attempt) { mpResponder.writeSynAckOption(to: &$0) }
          }
          if wrote == .absent, let mpJoinResponder {
            wrote = writeMultipathOption(to: &attempt) { mpJoinResponder.writeSynAckOption(to: &$0) }
          }
          whole = wrote != .noRoom
        }
        if whole, given < 2, let cookie {
          // A cookie of a length no option carries is not sent at all.
          whole = cookie.with { held in
            !(held.count >= 4 && held.count <= 16 && held.count % 2 == 0)
              || writeTcpFastOpenOption(cookie: held, to: &attempt)
          }
        }
        if whole {
          options = attempt
          break
        }
        given += 1
      }
      return options.count
    } then: { options in
      path.writeSegment(
        sequence: local, acknowledgment: sequence &+ 1 &+ UInt32(fastOpenAcceptedBytes),
        flags: 18 | ecnFlags, window: UInt32(min(capacity, 65535)), options: options,
        payload: TcpPayload(), ae: offer && answer & 4 != 0, to: &writer)
    }
  }
}
