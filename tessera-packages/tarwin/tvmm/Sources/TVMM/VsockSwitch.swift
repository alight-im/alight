// The host end of a guest's virtio-vsock device (Tarwin §24.3, decision
// VM-054): the socket switch `VirtioVsock` leaves to its host. The device
// carries packets; the switch is the peer at the host's address (CID 2). It
// keeps the guest's connections, each joined to one host stream the
// embedder supplies, and moves bytes between the two under the credit each
// side grants the other.
//
// A connection is a stream of bytes or a sequence of messages (seqpacket,
// VM-056), as the side that began it asked. A message reaches the other
// side whole or not at all: one the guest sends is given to the host stream
// when its last packet has come, and one the host sends is read whole and
// cut into packets the guest's credit and buffers allow, the last marked
// as the message's end. A message is at most `receiveLimit` bytes from the
// guest, and at most the smaller of that and the guest's buffer from the
// host: a guest holds a message until it has all of it, so a larger one
// could never arrive, and the connection is reset. A message of no bytes
// from the guest is dropped: the host could not tell it from the end.
//
// A connection starts from either side. The guest connects to a host port:
// the embedder is asked for the stream behind that port, and the guest is
// answered when the stream is connected, or reset when there is none. The
// host connects to a guest port by handing the switch a stream it already
// holds: the guest is sent a request and its answer joins the two.
//
// Everything runs on the machine lane and nothing waits. What a call costs
// does not depend on how many connections there are: a connection is found
// by its two ports, and one that has work for the guest stands in a queue
// until the work is done or cannot proceed.
//
// Memory is bounded by the configuration: `connectionLimit` connections,
// each holding at most `receiveLimit` bytes the host stream has not taken
// (the credit the guest is given), and a fixed number of resets owed to
// packets that belong to no connection. When that last queue is full the
// guest's transmit queue waits for its receive queue to drain it.

/// Where a host stream's connection stands.
public enum TvmmVsockConnection: Sendable { case pending, connected, refused }

/// What reading a host stream gave: bytes, nothing now, the end of what
/// the host sends, or a failed stream.
public enum TvmmVsockReceive: Sendable, Equatable { case data([UInt8]), none, end, failed }

/// The host streams a switch joins guest connections to. A stream is named
/// by a number the embedder chooses, unique while the stream is open. No
/// method waits.
public protocol TvmmVsockStreams: AnyObject {
  /// Begin a stream to what the host has behind `port`; nil when there is
  /// nothing there (the guest's connection is refused).
  /// `messages`: a sequence of messages, not a stream of bytes.
  func connect(port: UInt32, messages: Bool) -> UInt64?
  func connection(_ stream: UInt64) -> TvmmVsockConnection
  /// How many of `bytes` the stream took (0: none now); nil: it failed.
  func send(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Int?
  func receive(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive
  /// Give a stream of messages one message, whole: true when it took it,
  /// false when it takes none now, nil when it failed.
  func sendMessage(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool?
  /// The next whole message of a stream of messages; failed when it is
  /// longer than `maximum`.
  func receiveMessage(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive
  /// The guest sends nothing more on this stream.
  func finish(_ stream: UInt64)
  func close(_ stream: UInt64)
  /// Ask for `TvmmVsockSwitch.streamReady` when the stream can be read or
  /// written, once per readiness asked for. A failed or hung-up stream is
  /// reported whatever was asked.
  func watch(_ stream: UInt64, readable: Bool, writable: Bool)
  /// The guest accepted a connection the host asked for with `open`.
  func established(_ stream: UInt64, hostPort: UInt32)
}

public struct TvmmVsockConfiguration: Sendable {
  /// The guest's address: 3 or above, below 0xffff_ffff.
  public var guestCid: UInt64
  /// Connections at once, both directions together.
  public var connectionLimit = 1024
  /// Bytes of one connection the guest may send ahead of the host stream:
  /// the buffer size the guest is told.
  public var receiveLimit: UInt64 = 256 << 10
  /// Resets queued for packets that belong to no connection.
  public var strayLimit = 64

  public init(guestCid: UInt64) { self.guestCid = guestCid }
}

public final class TvmmVsockSwitch {
  public let configuration: TvmmVsockConfiguration
  private let streams: any TvmmVsockStreams

  /// Called when the switch has a packet for a guest that may not be
  /// looking (the device's receive queue is serviced again), when a full
  /// reset queue has room again (its transmit queue), and when an event is
  /// owed (its event queue).
  public var onDeliverable: () -> Void = {}
  public var onTransmittable: () -> Void = {}
  public var onEvent: () -> Void = {}

  /// The guest accepted connections of messages (the seqpacket feature).
  /// The device model's host says so (`VsockHost.guestAccepted`); until it
  /// does, the guest is one that takes streams of bytes only, and `open`
  /// refuses it a connection of messages.
  public var guestTakesMessages = false

  private struct Key: Hashable {
    var guestPort: UInt32
    var hostPort: UInt32
  }

  private enum HostState { case connecting, requested, open }

  private struct Owed: OptionSet {
    let rawValue: UInt8
    static let request = Owed(rawValue: 1)
    static let response = Owed(rawValue: 2)
    static let shutdown = Owed(rawValue: 4)
    static let credit = Owed(rawValue: 8)
  }

  private final class Connection {
    let key: Key
    let stream: UInt64
    var socket: GuestSocket
    var state: HostState
    /// Bytes the guest sent that the host stream has not taken, from `at`.
    var toHost: [UInt8] = []
    var at = 0
    /// Of a connection of messages: the lengths of the whole messages in
    /// `toHost`, from `lengthsAt`, and how many bytes after them belong to
    /// a message whose end has not come.
    var lengths: [Int] = []
    var lengthsAt = 0
    var partial = 0
    /// Of a connection of messages: the host's message being given to the
    /// guest, from `fromAt`.
    var fromHost: [UInt8] = []
    var fromAt = 0
    var owed: Owed = []
    /// In the queue of connections with work for the guest.
    var queued = false
    /// The host stream may have bytes to read.
    var readable = false
    /// The host stream has sent its last byte.
    var hostEnded = false
    /// The host stream was told the guest sends nothing more.
    var finished = false
    /// The count of forwarded bytes the guest was last told.
    var advertised: UInt64 = 0
    /// What the stream is watched for now.
    var watching: (Bool, Bool)?

    init(key: Key, stream: UInt64, socket: GuestSocket, state: HostState) {
      self.key = key
      self.stream = stream
      self.socket = socket
      self.state = state
    }
  }

  private var connections: [Key: Connection] = [:]
  private var byStream: [UInt64: Connection] = [:]
  private var ready: [Connection] = []
  private var readyHead = 0
  /// Connections in the queue that have ended.
  private var stale = 0
  /// Resets owed to the guest: for connections that ended here, and for
  /// packets that belonged to none.
  private var resets: [[UInt8]] = []
  private var resetsHead = 0
  private var transmitWaiting = false
  private var transportResetOwed = false
  private var nextHostPort: UInt32 = TvmmVsockSwitch.firstOwnPort

  /// Host ports the switch takes for connections the host asks for: the
  /// upper three quarters of the port space, away from the ports host
  /// programs listen on. One is taken only where no connection of the
  /// same guest port has it.
  static let firstOwnPort: UInt32 = 0x4000_0000
  static let hostCid: UInt64 = 2
  static let header = 44

  public init?(configuration: TvmmVsockConfiguration, streams: any TvmmVsockStreams) {
    guard configuration.guestCid >= 3, configuration.guestCid < 0xffff_ffff,
      configuration.connectionLimit >= 1, configuration.strayLimit >= 1,
      configuration.receiveLimit >= 4096, configuration.receiveLimit <= 0xffff_ffff
    else { return nil }
    self.configuration = configuration
    self.streams = streams
  }

  public var connectionCount: Int { connections.count }

  // MARK: The device's side

  /// One packet for the guest's receive queue, of at most `maximumBytes`
  /// (at least a header).
  public func receivePacket(maximumBytes: Int) -> VsockPacketAnswer {
    guard maximumBytes >= Self.header else { return .wait }
    if resetsHead < resets.count {
      let packet = resets[resetsHead]
      resetsHead += 1
      if resetsHead == resets.count {
        resets.removeAll(keepingCapacity: true)
        resetsHead = 0
      }
      if transmitWaiting {
        transmitWaiting = false
        onTransmittable()
      }
      return .packet(packet)
    }
    while readyHead < ready.count {
      let connection = ready[readyHead]
      // One that ended since it was queued.
      guard connections[connection.key] === connection else {
        stale = max(stale - 1, 0)
        dequeue(connection)
        continue
      }
      if let packet = control(connection) {
        rotate(connection)
        return .packet(packet)
      }
      guard connection.state == .open, connection.readable, !connection.hostEnded,
        connection.socket.peerShut & 1 == 0
      else {
        dequeue(connection)
        continue
      }
      let credit =
        connection.socket.outstanding > connection.socket.peerCapacity
        ? 0 : connection.socket.peerCapacity - connection.socket.outstanding
      guard credit > 0 else {
        // The guest's next packet brings credit, and the connection back.
        dequeue(connection)
        continue
      }
      let room = min(Int(credit), maximumBytes - Self.header, 1 << 16)
      // A buffer that holds a header only: the guest's next may hold more.
      guard room > 0 else { return .wait }
      if connection.socket.messages {
        if connection.fromAt == connection.fromHost.count {
          // The next message, which the guest must be able to hold whole.
          let limit = Int(min(connection.socket.peerCapacity, configuration.receiveLimit))
          switch streams.receiveMessage(connection.stream, maximum: limit) {
          case .data(let bytes):
            guard !bytes.isEmpty, bytes.count <= limit else {
              end(connection, reset: true)
              continue
            }
            connection.fromHost = bytes
            connection.fromAt = 0
          case .none:
            connection.readable = false
            dequeue(connection)
            watch(connection)
            continue
          case .end:
            connection.hostEnded = true
            connection.owed.insert(.shutdown)
            continue
          case .failed:
            end(connection, reset: true)
            continue
          }
        }
        let count = min(room, connection.fromHost.count - connection.fromAt)
        guard connection.socket.reserveSend(UInt64(count)) else {
          end(connection, reset: true)
          continue
        }
        let part = Array(connection.fromHost[connection.fromAt..<connection.fromAt + count])
        connection.fromAt += count
        let last = connection.fromAt == connection.fromHost.count
        if last {
          connection.fromHost = []
          connection.fromAt = 0
        }
        rotate(connection)
        // The message's end, which is also a record's.
        return .packet(packet(connection, operation: 5, flags: last ? 3 : 0, payload: part))
      }
      switch streams.receive(connection.stream, maximum: room) {
      case .data(let bytes):
        guard !bytes.isEmpty, bytes.count <= room,
          connection.socket.reserveSend(UInt64(bytes.count))
        else {
          end(connection, reset: true)
          continue
        }
        rotate(connection)
        return .packet(packet(connection, operation: 5, flags: 0, payload: bytes))
      case .none:
        connection.readable = false
        dequeue(connection)
        watch(connection)
      case .end:
        connection.hostEnded = true
        connection.owed.insert(.shutdown)
      case .failed:
        end(connection, reset: true)
      }
    }
    ready.removeAll(keepingCapacity: true)
    readyHead = 0
    stale = 0
    // A connection that ended while it was looked at left its reset.
    if resetsHead < resets.count { return receivePacket(maximumBytes: maximumBytes) }
    return .wait
  }

  /// One packet from the guest's transmit queue, already checked by the
  /// device to be a whole packet from the guest's address.
  public func transmitPacket(_ packet: [UInt8]) -> VsockIoAnswer {
    guard packet.count >= Self.header else { return .completed }
    let destination = vword(packet, 8, 8)
    let key = Key(
      guestPort: UInt32(vword(packet, 16, 4)), hostPort: UInt32(vword(packet, 20, 4)))
    let type = vword(packet, 28, 2)
    let operation = vword(packet, 30, 2)

    if destination == Self.hostCid, (1...2).contains(type), let connection = connections[key] {
      // One of the other type is not the connection's: it ends there.
      take(packet, on: connection)
      return .completed
    }
    // A packet that belongs to no connection. A reset is answered by
    // nothing; anything else by a reset, which needs room.
    guard operation != 3 else { return .completed }
    guard resets.count - resetsHead < configuration.strayLimit else {
      transmitWaiting = true
      return .wait
    }
    guard destination == Self.hostCid, (1...2).contains(type), operation == 1,
      connections.count < configuration.connectionLimit,
      let stream = streams.connect(port: key.hostPort, messages: type == 2)
    else {
      refuse(packet)
      return .completed
    }
    let connection = Connection(
      key: key, stream: stream,
      socket: GuestSocket(
        guestCid: configuration.guestCid, guestPort: UInt64(key.guestPort),
        hostPort: UInt64(key.hostPort), receiveLimit: configuration.receiveLimit,
        messages: type == 2),
      state: .connecting)
    guard byStream[stream] == nil, connection.socket.receive(packet, { _ in false }) == .accept
    else {
      streams.close(stream)
      refuse(packet)
      return .completed
    }
    connections[key] = connection
    byStream[stream] = connection
    settle(connection)
    return .completed
  }

  /// The transport-reset event, once after `transportReset`.
  public func receiveEvent() -> VsockEventAnswer {
    guard transportResetOwed else { return .wait }
    transportResetOwed = false
    return .event(VirtioVsock.transportResetEvent)
  }

  /// The guest reset its device: every connection is gone, with nothing
  /// said to a guest that no longer knows them.
  public func reset() {
    for connection in connections.values { streams.close(connection.stream) }
    connections.removeAll()
    byStream.removeAll()
    ready.removeAll()
    readyHead = 0
    stale = 0
    resets.removeAll()
    resetsHead = 0
    transmitWaiting = false
    transportResetOwed = false
  }

  /// The guest's connections lost their host ends without the guest having
  /// reset anything (the machine was restored from a snapshot, or moved):
  /// the guest is told through the device's event queue and closes them.
  public func transportReset() {
    reset()
    transportResetOwed = true
    onEvent()
  }

  // MARK: The host's side

  /// Connect `stream`, which the caller holds, to the guest's `guestPort`.
  /// The guest answers: `established` when something listens there,
  /// otherwise the stream is closed. False, with the stream left to the
  /// caller, when the switch has no room for it or the guest does not
  /// take connections of this kind. `messages`: the stream is one of
  /// messages, and so is the guest's socket.
  public func open(guestPort: UInt32, stream: UInt64, messages: Bool = false) -> Bool {
    // A request of a kind the guest did not accept is one its device must
    // not be handed.
    guard !messages || guestTakesMessages else { return false }
    guard connections.count < configuration.connectionLimit, byStream[stream] == nil,
      resets.count - resetsHead < configuration.strayLimit
    else { return false }
    // A free port of the switch's own: no more than `connectionLimit`
    // keys exist, so the search ends within that many steps.
    var key = Key(guestPort: guestPort, hostPort: nextHostPort)
    while connections[key] != nil {
      key.hostPort = key.hostPort == .max - 1 ? Self.firstOwnPort : key.hostPort + 1
    }
    nextHostPort = key.hostPort == .max - 1 ? Self.firstOwnPort : key.hostPort + 1
    let connection = Connection(
      key: key, stream: stream,
      socket: GuestSocket(
        guestCid: configuration.guestCid, guestPort: UInt64(guestPort),
        hostPort: UInt64(key.hostPort), receiveLimit: configuration.receiveLimit,
        requested: true, messages: messages),
      state: .requested)
    connections[key] = connection
    byStream[stream] = connection
    connection.owed.insert(.request)
    enqueue(connection)
    // Nothing is read or written yet; a stream that fails is heard of.
    watch(connection)
    return true
  }

  /// A stream the switch watches is ready, or failed.
  public func streamReady(_ stream: UInt64, readable: Bool, writable: Bool, failed: Bool) {
    guard let connection = byStream[stream] else { return }
    // The watch was answered: it is asked for again as needed.
    connection.watching = nil
    switch connection.state {
    case .connecting:
      settle(connection)
    case .requested:
      if failed { end(connection, reset: true) } else { watch(connection) }
    case .open:
      if readable {
        connection.readable = true
        enqueue(connection)
      } else if failed {
        // A stream that hung up while bytes of it wait for the guest's
        // credit has not failed: the bytes are the guest's, and reading
        // on finds how the stream ended after them.
        guard connection.readable, !connection.hostEnded, connection.socket.peerShut & 1 == 0
        else {
          end(connection, reset: true)
          return
        }
        enqueue(connection)
      }
      if writable { flush(connection) } else { watch(connection) }
    }
  }

  // MARK: Connections

  /// A connecting stream: connected (the guest is answered), refused, or
  /// still on its way.
  private func settle(_ connection: Connection) {
    switch streams.connection(connection.stream) {
    case .connected:
      connection.state = .open
      connection.owed.insert(.response)
      connection.readable = true
      enqueue(connection)
      // A guest that gave up meanwhile is heard now.
      flush(connection)
    case .refused:
      end(connection, reset: true)
    case .pending:
      watch(connection)
    }
  }

  private func take(_ packet: [UInt8], on connection: Connection) {
    var payload: [UInt8] = []
    let action = connection.socket.receive(packet) {
      payload = $0
      return true
    }
    switch action {
    case .reject, .accept:
      // Not a packet this connection can take now: it ends.
      end(connection, reset: true)
      return
    case .reset:
      end(connection, reset: false)
      return
    case .established:
      connection.state = .open
      connection.readable = true
      streams.established(connection.stream, hostPort: connection.key.hostPort)
    case .delivered:
      guard connection.state == .open else {
        end(connection, reset: true)
        return
      }
      if connection.at == connection.toHost.count {
        connection.toHost = payload
        connection.at = 0
      } else {
        connection.toHost += payload
      }
      if connection.socket.messages {
        connection.partial += payload.count
        // The message's last packet. One of no bytes is dropped.
        if vword(packet, 32, 4) & 1 != 0, connection.partial != 0 {
          connection.lengths.append(connection.partial)
          connection.partial = 0
        }
      }
    case .sendCredit:
      connection.owed.insert(.credit)
    case .credit, .peerShutdown:
      break
    }
    // Every packet brings the guest's credit: a connection that stood
    // without any may go on.
    if connection.readable || !connection.owed.isEmpty { enqueue(connection) }
    flush(connection)
  }

  /// Give the host stream what the guest sent, and what follows from the
  /// stream having taken it.
  private func flush(_ connection: Connection) {
    guard connection.state == .open else { return }
    if connection.socket.messages {
      while connection.lengthsAt < connection.lengths.count {
        let length = connection.lengths[connection.lengthsAt]
        guard
          let taken = streams.sendMessage(
            connection.stream, connection.toHost[connection.at..<connection.at + length])
        else {
          end(connection, reset: true)
          return
        }
        guard taken, connection.socket.consumed(UInt64(length)) else { break }
        connection.at += length
        connection.lengthsAt += 1
      }
      if connection.lengthsAt == connection.lengths.count {
        connection.lengths.removeAll(keepingCapacity: connection.lengths.count <= 1024)
        connection.lengthsAt = 0
        // A message the guest will never end, having said it sends no
        // more, is no message.
        if connection.socket.peerShut & 2 != 0, connection.partial != 0,
          connection.socket.consumed(UInt64(connection.partial))
        {
          connection.toHost.removeLast(connection.partial)
          connection.partial = 0
        }
      } else if connection.lengthsAt >= 1024, connection.lengthsAt * 2 >= connection.lengths.count {
        connection.lengths.removeFirst(connection.lengthsAt)
        connection.lengthsAt = 0
      }
    } else {
      while connection.at < connection.toHost.count {
        guard let taken = streams.send(connection.stream, connection.toHost[connection.at...])
        else {
          end(connection, reset: true)
          return
        }
        guard taken > 0, taken <= connection.toHost.count - connection.at,
          connection.socket.consumed(UInt64(taken))
        else { break }
        connection.at += taken
      }
    }
    // What the stream took does not stay: a guest that keeps ahead of a
    // slow stream would otherwise have every byte it ever sent held here.
    if connection.at >= 1 << 16, connection.at * 2 >= connection.toHost.count,
      connection.at < connection.toHost.count
    {
      connection.toHost.removeFirst(connection.at)
      connection.at = 0
    }
    if connection.at == connection.toHost.count {
      connection.toHost.removeAll(keepingCapacity: connection.toHost.count <= 1 << 16)
      connection.at = 0
      if connection.socket.peerShut == 3 {
        // The guest closed, and the stream has all it sent.
        end(connection, reset: true)
        return
      }
      if connection.socket.peerShut & 2 != 0, !connection.finished {
        connection.finished = true
        streams.finish(connection.stream)
      }
    }
    // The guest hears of room it was not told of before it can run out.
    let unsaid = (connection.socket.forwarded &- connection.advertised) & 0xffff_ffff
    if unsaid >= configuration.receiveLimit / 4 {
      connection.owed.insert(.credit)
      enqueue(connection)
    }
    watch(connection)
  }

  /// The next control packet the connection owes the guest.
  private func control(_ connection: Connection) -> [UInt8]? {
    if connection.owed.contains(.request) {
      connection.owed.remove(.request)
      return packet(connection, operation: 1, flags: 0, payload: [])
    }
    if connection.owed.contains(.response) {
      connection.owed.remove(.response)
      return packet(connection, operation: 2, flags: 0, payload: [])
    }
    if connection.owed.contains(.credit) {
      connection.owed.remove(.credit)
      return packet(connection, operation: 6, flags: 0, payload: [])
    }
    if connection.owed.contains(.shutdown) {
      connection.owed.remove(.shutdown)
      // The host sends nothing more.
      return packet(connection, operation: 4, flags: 2, payload: [])
    }
    return nil
  }

  private func watch(_ connection: Connection) {
    guard connections[connection.key] === connection else { return }
    let wanted: (Bool, Bool)
    switch connection.state {
    case .connecting: wanted = (false, true)
    case .requested: wanted = (false, false)
    case .open:
      wanted = (
        !connection.readable && !connection.hostEnded,
        connection.socket.messages
          ? connection.lengthsAt < connection.lengths.count
          : connection.at < connection.toHost.count
      )
    }
    if let now = connection.watching, now == wanted { return }
    connection.watching = wanted
    streams.watch(connection.stream, readable: wanted.0, writable: wanted.1)
  }

  private func end(_ connection: Connection, reset: Bool) {
    guard connections[connection.key] === connection else { return }
    connections[connection.key] = nil
    byStream[connection.stream] = nil
    streams.close(connection.stream)
    if connection.queued {
      // It leaves the queue when the queue reaches it, or with the others
      // that ended once they are most of what the queue holds.
      stale += 1
      if stale >= 64, stale * 2 >= ready.count - readyHead {
        ready = ready[readyHead...].filter { connections[$0.key] === $0 }
        readyHead = 0
        stale = 0
      }
    }
    if reset {
      resets.append(packet(connection, operation: 3, flags: 0, payload: []))
      onDeliverable()
    }
  }

  // MARK: The queue of connections with work

  private func enqueue(_ connection: Connection) {
    guard !connection.queued else { return }
    connection.queued = true
    ready.append(connection)
    onDeliverable()
  }

  /// Take the connection at the head out of the queue.
  private func dequeue(_ connection: Connection) {
    connection.queued = false
    readyHead += 1
    if readyHead >= 64, readyHead * 2 >= ready.count {
      ready.removeFirst(readyHead)
      readyHead = 0
    }
  }

  /// The connection at the head goes to the back: each one with work gets
  /// one packet in turn.
  private func rotate(_ connection: Connection) {
    dequeue(connection)
    connection.queued = true
    ready.append(connection)
  }

  // MARK: Packets

  private func packet(
    _ connection: Connection, operation: UInt64, flags: UInt64, payload: [UInt8]
  ) -> [UInt8] {
    connection.advertised = connection.socket.forwarded
    return Self.encode(
      source: Self.hostCid, destination: configuration.guestCid,
      sourcePort: connection.key.hostPort, destinationPort: connection.key.guestPort,
      operation: operation, flags: flags, bufferSize: configuration.receiveLimit,
      forwarded: connection.socket.forwarded, payload: payload,
      type: connection.socket.messages ? 2 : 1)
  }

  /// The reset that answers a packet belonging to no connection, from the
  /// address the guest wrote to.
  private func refuse(_ packet: [UInt8]) {
    resets.append(
      Self.encode(
        source: vword(packet, 8, 8), destination: configuration.guestCid,
        sourcePort: UInt32(vword(packet, 20, 4)), destinationPort: UInt32(vword(packet, 16, 4)),
        operation: 3, flags: 0, bufferSize: 0, forwarded: 0, payload: [],
        type: vword(packet, 28, 2)))
    onDeliverable()
  }

  private static func encode(
    source: UInt64, destination: UInt64, sourcePort: UInt32, destinationPort: UInt32,
    operation: UInt64, flags: UInt64, bufferSize: UInt64, forwarded: UInt64, payload: [UInt8],
    type: UInt64 = 1
  ) -> [UInt8] {
    var bytes = [UInt8]()
    bytes.reserveCapacity(header + payload.count)
    func put(_ value: UInt64, _ width: Int) {
      for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(8 * index))) }
    }
    put(source, 8)
    put(destination, 8)
    put(UInt64(sourcePort), 4)
    put(UInt64(destinationPort), 4)
    put(UInt64(payload.count), 4)
    put(type, 2)
    put(operation, 2)
    put(flags, 4)
    put(bufferSize, 4)
    put(forwarded, 4)
    bytes += payload
    return bytes
  }
}
