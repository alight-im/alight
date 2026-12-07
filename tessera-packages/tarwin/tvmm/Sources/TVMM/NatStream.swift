// The NAT engine's TCP (Nat.swift, decision VM-048): each connection the
// guest opens ends here and continues on a host socket.

struct NatStreamKey: Hashable {
  /// Both stations in the engine's key space: a whole IPv6 address, or
  /// `Nat6Address(v4:)` of an IPv4 one. `v6` says which; the two never
  /// compare equal across families because the flag is part of the key.
  var guest: Nat6Address
  var guestPort: UInt16
  var remote: Nat6Address
  var remotePort: UInt16
  var v6 = false

  /// The bytes of one frame of this connection down to the end of the
  /// transport header: Ethernet, the network header, twenty of TCP.
  var frameOverhead: Int { v6 ? 14 + 40 + 20 : 14 + 20 + 20 }
  /// Where the transport header starts in such a frame.
  var transportStart: Int { v6 ? 14 + 40 : 14 + 20 }
}

/// Sequence numbers compare around the circle.
@inline(__always) private func distance(_ a: UInt32, from b: UInt32) -> Int {
  Int(Int32(truncatingIfNeeded: a &- b))
}

final class NatStream {
  enum State { case connecting, answering, open }
  let key: NatStreamKey
  let socket: UInt64
  var state = State.connecting
  var queued = false

  // What the guest sends. `next` is the sequence number expected of it.
  let guestInitial: UInt32
  var next: UInt32
  /// Bytes acknowledged to the guest that the socket has not taken yet.
  var held = NatBytes()
  var guestFinished = false
  var finishedSocket = false
  var acknowledge = false
  /// The window the guest was last told, in bytes.
  var told = 0
  let shift: UInt32
  let scaled: Bool

  // What the host sends. `outgoing` begins at `unacknowledged`.
  var outgoing = NatBytes()
  let initial: UInt32
  var unacknowledged: UInt32
  var sendNext: UInt32
  var sendHighest: UInt32
  var guestWindow: Int
  let guestShift: UInt32
  let segmentBytes: Int
  var hostFinished = false
  var finishSent = false
  var finishAcknowledged = false
  var answered = false
  var repeats = 0
  var deadline: UInt64?
  var patience: UInt64 = NatStream.firstPatience
  var retries = 0
  var watching: (readable: Bool, writable: Bool) = (false, false)

  /// How much of either direction is held for a slow reader.
  static let buffer = 256 << 10
  static let firstPatience: UInt64 = 1_000_000_000
  static let longestPatience: UInt64 = 8_000_000_000
  static let retryLimit = 8

  init(
    key: NatStreamKey, socket: UInt64, guestInitial: UInt32, initial: UInt32, window: Int,
    guestShift: UInt32?, segmentBytes: Int
  ) {
    self.key = key
    self.socket = socket
    self.guestInitial = guestInitial
    next = guestInitial &+ 1
    self.initial = initial
    unacknowledged = initial
    sendNext = initial
    sendHighest = initial
    guestWindow = window
    self.guestShift = guestShift ?? 0
    scaled = guestShift != nil
    // 256 KiB in a 16-bit field.
    shift = guestShift != nil ? 3 : 0
    self.segmentBytes = segmentBytes
  }

  /// The window the guest may be told now.
  var window: Int {
    let room = max(0, Self.buffer - held.count)
    return (min(room, 0xffff << Int(shift)) >> Int(shift)) << Int(shift)
  }
  /// Bytes of `outgoing` already sent.
  var sent: Int { min(max(0, distance(sendNext, from: unacknowledged)), outgoing.count) }
  var hasSegment: Bool {
    switch state {
    case .connecting: return false
    case .answering: return !answered
    case .open:
      if acknowledge { return true }
      let offset = sent
      if offset < outgoing.count, offset < guestWindow { return true }
      return hostFinished && !finishSent && offset == outgoing.count
    }
  }
  var done: Bool {
    finishAcknowledged && guestFinished && !acknowledge && held.isEmpty
  }
}

extension TvmmNat {
  private static let fin: UInt8 = 1, syn: UInt8 = 2, rst: UInt8 = 4, psh: UInt8 = 8,
    ack: UInt8 = 16

  private func segmentFrame(
    key: NatStreamKey, sequence: UInt32, acknowledgment: UInt32, flags: UInt8, window: UInt16,
    options: [UInt8] = [], payload: ArraySlice<UInt8> = [], partial: Bool = false
  ) -> [UInt8] {
    var message: [UInt8] = []
    message.reserveCapacity(20 + options.count + payload.count)
    message.natPut16(key.remotePort)
    message.natPut16(key.guestPort)
    message.natPut32(sequence)
    message.natPut32(acknowledgment)
    message.append(UInt8((20 + options.count) / 4) << 4)
    message.append(flags)
    message.natPut16(window)
    message.natPut32(0)
    message += options
    message += payload
    if key.v6 {
      let whole =
        partial
        ? unsealed6(message, proto: 6, source: key.remote, destination: key.guest, checksumAt: 16)
        : sealed6(message, proto: 6, source: key.remote, destination: key.guest, checksumAt: 16)
      return packet6(proto: 6, source: key.remote, destination: key.guest, payload: whole[...])
    }
    let whole =
      partial
      ? unsealed(message, proto: 6, source: key.remote.low32, destination: key.guest.low32, checksumAt: 16)
      : sealed(message, proto: 6, source: key.remote.low32, destination: key.guest.low32, checksumAt: 16)
    return packet(
      proto: 6, source: key.remote.low32, destination: key.guest.low32, payload: whole[...])
  }

  /// Refuse a segment that belongs to no connection.
  private func refuse(
    _ key: NatStreamKey, sequence: UInt32, acknowledgment: UInt32, flags: UInt8, length: Int
  ) {
    // Nothing is answered in the guest's own name: a reset is sent from
    // the far end of the refused connection, and the guest is no far end
    // of its own link. For IPv6 the guest has no single address, so the
    // whole on-link prefix is no far end either.
    if key.v6 {
      guard key.remote.high != configuration.ipv6.prefixHigh else { return }
    } else {
      guard key.remote != Nat6Address(v4: configuration.guest) else { return }
    }
    guard flags & Self.rst == 0 else { return }
    if flags & Self.ack != 0 {
      queue(segmentFrame(key: key, sequence: acknowledgment, acknowledgment: 0, flags: Self.rst, window: 0))
    } else {
      queue(
        segmentFrame(
          key: key, sequence: 0, acknowledgment: sequence &+ UInt32(length), flags: Self.rst | Self.ack,
          window: 0))
    }
  }

  /// End a connection from this side: the guest hears a reset.
  private func abort(_ stream: NatStream) {
    queue(
      segmentFrame(
        key: stream.key, sequence: stream.sendNext, acknowledgment: stream.next,
        flags: Self.rst | Self.ack, window: 0))
    remove(stream)
  }

  func remove(_ stream: NatStream) {
    sockets.close(stream.socket)
    streamOfSocket.removeValue(forKey: stream.socket)
    streams.removeValue(forKey: stream.key)
    unacknowledged.remove(stream.key)
  }

  private func watch(_ stream: NatStream) {
    let readable =
      stream.state == .open && !stream.hostFinished && stream.outgoing.count < NatStream.buffer
    let writable = stream.state == .connecting || !stream.held.isEmpty
    guard stream.watching != (readable, writable) else { return }
    stream.watching = (readable, writable)
    sockets.watch(stream.socket, readable: readable, writable: writable)
  }

  /// After anything changed a stream: its place in the ready ring, its
  /// socket's watch, and its end.
  func settle(_ stream: NatStream) {
    guard streams[stream.key] === stream else { return }
    if stream.done {
      remove(stream)
      return
    }
    if stream.hasSegment { markReady(stream) }
    watch(stream)
  }

  private func expect(_ stream: NatStream) {
    guard stream.deadline == nil else { return }
    stream.deadline = sockets.now() + stream.patience
    let first = unacknowledged.isEmpty
    unacknowledged.insert(stream.key)
    if first { sockets.deadlineArmed() }
  }

  // MARK: Segments from the guest

  /// A TCP segment of the IPv4 link, with the guest's one address as its
  /// only valid source.
  func stream(source: UInt32, destination: UInt32, _ message: ArraySlice<UInt8>) {
    guard source == configuration.guest else { return }
    stream(
      source: Nat6Address(v4: source), destination: Nat6Address(v4: destination), v6: false,
      message)
  }

  /// A TCP segment of either family, its source already validated as a
  /// station of the link by the family-specific entry. The connection
  /// state machine is one; the family decides how the connection reaches
  /// its far end and what its frames look like.
  func stream(source: Nat6Address, destination: Nat6Address, v6: Bool, _ message: ArraySlice<UInt8>) {
    let base = message.startIndex
    guard message.count >= 20 else { return }
    let headerLength = Int(message[base + 12] >> 4) * 4
    guard headerLength >= 20, headerLength <= message.count else { return }
    let key = NatStreamKey(
      guest: source, guestPort: natWord16(message, 0), remote: destination,
      remotePort: natWord16(message, 2), v6: v6)
    let sequence = natWord32(message, 4)
    let acknowledgment = natWord32(message, 8)
    let flags = message[base + 13]
    let payload = message[(base + headerLength)...]
    let length = payload.count + (flags & Self.syn != 0 ? 1 : 0) + (flags & Self.fin != 0 ? 1 : 0)

    if let stream = streams[key] {
      // A new connection on the ports of an old one replaces it.
      if flags & Self.syn != 0, flags & Self.ack == 0, sequence != stream.guestInitial {
        remove(stream)
      } else {
        heard(stream, sequence: sequence, acknowledgment: acknowledgment, flags: flags,
          window: Int(natWord16(message, 14)), payload: payload)
        settle(stream)
        return
      }
    }
    guard flags & (Self.syn | Self.ack | Self.rst | Self.fin) == Self.syn, payload.isEmpty,
      key.guestPort != 0, key.remotePort != 0
    else {
      refuse(key, sequence: sequence, acknowledgment: acknowledgment, flags: flags, length: length)
      return
    }
    // The connection's options: the largest segment and the window scale.
    var segmentBytes = 536
    var guestShift: UInt32?
    var at = base + 20
    let end = base + headerLength
    while at < end, message[at] != 0 {
      if message[at] == 1 {
        at += 1
        continue
      }
      guard at + 1 < end, message[at + 1] >= 2, at + Int(message[at + 1]) <= end else { break }
      if message[at] == 2, message[at + 1] == 4 {
        segmentBytes = Int(natWord16(message, at - base + 2))
      } else if message[at] == 3, message[at + 1] == 3 {
        guestShift = min(UInt32(message[at + 2]), 14)
      }
      at += Int(message[at + 1])
    }
    // IPv6 heads the transport with forty bytes where IPv4 uses twenty.
    segmentBytes = min(max(segmentBytes, 64), configuration.mtu - (v6 ? 60 : 40))
    guard streams.count < configuration.streamLimit else {
      refuse(key, sequence: sequence, acknowledgment: 0, flags: flags, length: 1)
      return
    }
    let opened: UInt64?
    if v6 {
      guard let address = route6(destination, port: key.remotePort) else {
        refuse(key, sequence: sequence, acknowledgment: 0, flags: flags, length: 1)
        return
      }
      opened = sockets.connect6(address: address, port: key.remotePort)
    } else {
      guard let address = route(destination.low32, port: key.remotePort) else {
        refuse(key, sequence: sequence, acknowledgment: 0, flags: flags, length: 1)
        return
      }
      opened = sockets.connect(address: address, port: key.remotePort)
    }
    guard let socket = opened else {
      refuse(key, sequence: sequence, acknowledgment: 0, flags: flags, length: 1)
      return
    }
    // Initial sequence numbers differ between connections and are not the
    // guest's to guess from the last.
    sequenceSeed = sequenceSeed &* 1_664_525 &+ 1_013_904_223 &+ UInt32(truncatingIfNeeded: sockets.now())
    let stream = NatStream(
      key: key, socket: socket, guestInitial: sequence, initial: sequenceSeed,
      window: Int(natWord16(message, 14)), guestShift: guestShift, segmentBytes: segmentBytes)
    streams[key] = stream
    streamOfSocket[socket] = key
    connected(stream)
    settle(stream)
  }

  /// Ask the socket whether the connection stands.
  private func connected(_ stream: NatStream) {
    switch sockets.connection(stream.socket) {
    case .pending: break
    case .connected: stream.state = .answering
    case .refused:
      queue(
        segmentFrame(
          key: stream.key, sequence: 0, acknowledgment: stream.next, flags: Self.rst | Self.ack,
          window: 0))
      remove(stream)
    }
  }

  private func heard(
    _ stream: NatStream, sequence: UInt32, acknowledgment: UInt32, flags: UInt8, window: Int,
    payload: ArraySlice<UInt8>
  ) {
    if flags & Self.rst != 0 {
      // Only a reset inside the window ends the connection.
      let offset = distance(sequence, from: stream.next)
      if offset >= 0, offset <= max(stream.told, 1) { remove(stream) }
      return
    }
    if flags & Self.syn != 0 {
      // The guest did not hear the answer: say it again.
      if stream.state == .answering { stream.answered = false }
      return
    }
    guard flags & Self.ack != 0, stream.state != .connecting else { return }

    // What the guest acknowledges.
    let fresh = distance(acknowledgment, from: stream.unacknowledged)
    guard fresh >= 0, distance(acknowledgment, from: stream.sendHighest) <= 0 else {
      stream.acknowledge = stream.state == .open
      return
    }
    if stream.state == .answering {
      guard fresh == 1 else { return }
      stream.state = .open
      stream.unacknowledged = acknowledgment
    } else if fresh > 0 {
      let bytes = min(fresh, stream.outgoing.count)
      stream.outgoing.drop(bytes)
      stream.unacknowledged = acknowledgment
      if fresh > bytes { stream.finishAcknowledged = true }
    }
    let scaledWindow = window << Int(stream.guestShift)
    if fresh > 0 {
      if distance(stream.sendNext, from: acknowledgment) < 0 { stream.sendNext = acknowledgment }
      stream.repeats = 0
      stream.retries = 0
      stream.patience = NatStream.firstPatience
      stream.deadline = nil
      if stream.unacknowledged == stream.sendHighest {
        unacknowledged.remove(stream.key)
      } else {
        stream.deadline = sockets.now() + stream.patience
      }
    } else if payload.isEmpty, flags & Self.fin == 0, scaledWindow == stream.guestWindow,
      stream.unacknowledged != stream.sendHighest
    {
      // The same acknowledgment three times: a segment went missing.
      stream.repeats += 1
      if stream.repeats == 3 { again(stream) }
    }
    stream.guestWindow = scaledWindow

    // What the guest sends.
    var data = payload
    let offset = distance(sequence, from: stream.next)
    if offset > 0 {
      stream.acknowledge = true  // a gap: say what is expected
      return
    }
    if offset < 0 {
      // Heard before, in whole or in part. What is new of it is taken;
      // for the rest the guest is told again where the stream stands.
      let old = -offset
      guard old < data.count || (old == data.count && flags & Self.fin != 0) else {
        stream.acknowledge = true
        return
      }
      data = data.dropFirst(old)
    }
    if !data.isEmpty {
      stream.acknowledge = true
      guard !stream.guestFinished else { return }
      let taken = min(data.count, NatStream.buffer - stream.held.count)
      var rest = data.prefix(taken)
      if stream.held.isEmpty {
        guard let count = sockets.send(stream.socket, rest) else {
          abort(stream)
          return
        }
        rest = rest.dropFirst(count)
      }
      stream.held.append(rest)
      stream.next &+= UInt32(taken)
      guard taken == data.count else { return }
    }
    if flags & Self.fin != 0 { finish(stream) }
  }

  /// The guest's end of its data arrived in order.
  private func finish(_ stream: NatStream) {
    guard !stream.guestFinished else {
      stream.acknowledge = true
      return
    }
    stream.guestFinished = true
    stream.next &+= 1
    stream.acknowledge = true
    finishSocket(stream)
  }

  private func finishSocket(_ stream: NatStream) {
    guard stream.guestFinished, stream.held.isEmpty, !stream.finishedSocket else { return }
    stream.finishedSocket = true
    sockets.finish(stream.socket)
  }

  /// Send again from the first unacknowledged byte.
  private func again(_ stream: NatStream) {
    stream.sendNext = stream.unacknowledged
    stream.finishSent = false
    if stream.state == .answering { stream.answered = false }
  }

  func timeout(_ stream: NatStream, now: UInt64) {
    guard let deadline = stream.deadline, now >= deadline else { return }
    stream.retries += 1
    guard stream.retries <= NatStream.retryLimit else {
      abort(stream)
      return
    }
    stream.patience = min(stream.patience * 2, NatStream.longestPatience)
    stream.deadline = now + stream.patience
    stream.repeats = 0
    again(stream)
    settle(stream)
  }

  // MARK: Segments to the guest

  /// The stream's next segment, in a frame of at most `maximumBytes`.
  func segment(of stream: NatStream, offer: NetRxOffer) -> NetRxPacket? {
    let windowField = UInt16(stream.window >> Int(stream.shift))
    switch stream.state {
    case .connecting: return nil
    case .answering:
      guard !stream.answered else { return nil }
      let overhead = stream.key.frameOverhead
      var options: [UInt8] = [2, 4]
      options.natPut16(UInt16(configuration.mtu - (stream.key.v6 ? 60 : 40)))
      if stream.scaled { options += [1, 3, 3, UInt8(stream.shift)] }
      guard overhead + options.count <= offer.frameBytes else { return nil }
      stream.answered = true
      stream.sendNext = stream.initial &+ 1
      stream.sendHighest = stream.sendNext
      stream.told = min(NatStream.buffer, 0xffff)
      expect(stream)
      // The window of a SYN is never scaled.
      return NetRxPacket(
        frame: segmentFrame(
          key: stream.key, sequence: stream.initial, acknowledgment: stream.next,
          flags: Self.syn | Self.ack, window: UInt16(stream.told), options: options))
    case .open:
      // Without room for the headers nothing of this connection fits.
      let overhead = stream.key.frameOverhead
      guard offer.frameBytes >= overhead else { return nil }
      let offset = stream.sent
      var most = min(stream.segmentBytes, offer.frameBytes - overhead)
      // A reader that takes large packets and whole segments takes many
      // segments as one packet, which it divides itself if it must.
      if offer.checksum, most == stream.segmentBytes {
        // The largest packet the family carries: IPv4's total length and
        // IPv6's payload length are both sixteen-bit fields.
        let largeLimit = stream.key.v6 ? 14 + 40 + 65_535 : NetSegmenter.untaggedLargeLimit4
        most = max(most, min(offer.largeBytes, largeLimit) - overhead)
      }
      let count = min(
        stream.outgoing.count - offset, max(0, stream.guestWindow - offset), most)
      var flags = Self.ack
      let sequence = stream.sendNext
      var payload: ArraySlice<UInt8> = []
      if count > 0 {
        payload = stream.outgoing[offset..<(offset + count)]
        if offset + count == stream.outgoing.count { flags |= Self.psh }
        stream.sendNext &+= UInt32(count)
      }
      if stream.hostFinished, !stream.finishSent, offset + count == stream.outgoing.count {
        flags |= Self.fin
        stream.finishSent = true
        stream.sendNext &+= 1
      }
      guard count > 0 || flags & Self.fin != 0 || stream.acknowledge else { return nil }
      if distance(stream.sendNext, from: stream.sendHighest) > 0 {
        stream.sendHighest = stream.sendNext
      }
      if stream.sendNext != sequence { expect(stream) }
      stream.acknowledge = false
      stream.told = stream.window
      let frame = segmentFrame(
        key: stream.key, sequence: sequence, acknowledgment: stream.next, flags: flags,
        window: windowField, payload: payload, partial: offer.checksum)
      guard offer.checksum else { return NetRxPacket(frame: frame) }
      let transportStart = stream.key.transportStart
      guard count > stream.segmentBytes else {
        return NetRxPacket(frame: frame, checksumStart: UInt16(transportStart), checksumOffset: 16)
      }
      // Each segment the packet stands for has an identification of its
      // own: IPv4's identification field, which IPv6 does not have.
      if !stream.key.v6 { identification &+= UInt16((count - 1) / stream.segmentBytes) }
      return NetRxPacket(
        frame: frame, checksumStart: UInt16(transportStart), checksumOffset: 16,
        headerLength: UInt16(overhead), segmentSize: UInt16(stream.segmentBytes))
    }
  }

  // MARK: The socket

  func streamReady(_ stream: NatStream, readable: Bool, writable: Bool, failed: Bool) {
    defer { settle(stream) }
    if stream.state == .connecting {
      connected(stream)
      return
    }
    if writable || failed, !stream.held.isEmpty {
      guard let count = sockets.send(stream.socket, stream.held.all) else {
        abort(stream)
        return
      }
      stream.held.drop(count)
      finishSocket(stream)
      // A window that was shut, or nearly, is open again: say so.
      if stream.window - stream.told >= min(NatStream.buffer / 2, 2 * stream.segmentBytes),
        stream.told < 2 * stream.segmentBytes
      {
        stream.acknowledge = true
      }
    }
    if readable || failed, stream.state == .open, !stream.hostFinished {
      let room = NatStream.buffer - stream.outgoing.count
      guard room > 0 else { return }
      switch sockets.receive(stream.socket, maximum: room) {
      case .data(let bytes): stream.outgoing.append(bytes.prefix(room))
      case .none: break
      case .end: stream.hostFinished = true
      case .failed: abort(stream)
      }
    }
  }
}
