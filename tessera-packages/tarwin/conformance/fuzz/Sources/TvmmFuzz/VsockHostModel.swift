import FuzzCore
import TVMM

struct VsockKey: Hashable {
  var guestPort: UInt32
  var hostPort: UInt32
}

/// A reset the guest is to be given. A nil host port or type stands for any.
struct VsockOwed {
  var source: UInt64
  var hostPort: UInt32?
  var guestPort: UInt32
  var type: UInt64?
}

/// The fields of a virtio-vsock packet (Virtio 1.3 section 5.10.6).
struct VsockFields {
  var source: UInt64
  var destination: UInt64
  var sourcePort: UInt32
  var destinationPort: UInt32
  var length: UInt64
  var type: UInt64
  var operation: UInt64
  var flags: UInt64
  var buffer: UInt64
  var forwarded: UInt64
  var payload: [UInt8]

  static let header = 44

  init?(_ bytes: [UInt8]) {
    guard bytes.count >= Self.header else { return nil }
    func word(_ at: Int, _ width: Int) -> UInt64 {
      var value: UInt64 = 0
      for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(8 * index) }
      return value
    }
    source = word(0, 8)
    destination = word(8, 8)
    sourcePort = UInt32(word(16, 4))
    destinationPort = UInt32(word(20, 4))
    length = word(24, 4)
    type = word(28, 2)
    operation = word(30, 2)
    flags = word(32, 4)
    buffer = word(36, 4)
    forwarded = word(40, 4)
    payload = Array(bytes[Self.header...])
  }

  static func encode(
    source: UInt64, destination: UInt64, sourcePort: UInt32, destinationPort: UInt32,
    type: UInt64, operation: UInt64, flags: UInt64, buffer: UInt64, forwarded: UInt64,
    payload: [UInt8]
  ) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u64(source)
    writer.u64(destination)
    writer.u32(sourcePort)
    writer.u32(destinationPort)
    writer.u32(UInt32(payload.count))
    writer.u16(UInt16(truncatingIfNeeded: type))
    writer.u16(UInt16(truncatingIfNeeded: operation))
    writer.u32(UInt32(truncatingIfNeeded: flags))
    writer.u32(UInt32(truncatingIfNeeded: buffer))
    writer.u32(UInt32(truncatingIfNeeded: forwarded))
    writer.append(payload)
    return writer.bytes
  }

  /// What the device model lets through in either direction (Virtio 1.3
  /// sections 5.10.6 and 5.10.6.3 to 5.10.6.6, decision VM-016): a whole
  /// packet between the guest's address and another, of a negotiated type,
  /// whose operation carries only what that operation may carry.
  static func sound(
    _ bytes: [UInt8], guest: UInt64, fromGuest: Bool, seqpacket: Bool, limit: Int
  ) -> Bool {
    guard bytes.count <= limit, let packet = VsockFields(bytes) else { return false }
    func endpoint(_ cid: UInt64) -> Bool { cid == 2 || (cid >= 3 && cid < 0xffff_ffff) }
    guard packet.length == UInt64(packet.payload.count), endpoint(packet.source),
      endpoint(packet.destination)
    else { return false }
    if fromGuest {
      guard packet.source == guest, packet.destination != guest else { return false }
    } else {
      guard packet.destination == guest, packet.source != guest else { return false }
    }
    guard packet.type == 1 || (packet.type == 2 && seqpacket) else { return false }
    switch packet.operation {
    case 1, 2, 3, 6, 7: return packet.length == 0 && packet.flags == 0
    case 4: return packet.length == 0 && packet.flags != 0 && packet.flags <= 3
    case 5: return packet.type == 1 ? packet.flags == 0 : packet.flags <= 3
    default: return false
    }
  }
}

/// One host stream, and what the harness holds the connection joined to it
/// to be.
final class VsockStream {
  enum Phase { case connecting, requested, open }

  let id: UInt64
  /// The host held it and offered it to a guest port.
  let hostHeld: Bool
  var state: TvmmVsockConnection
  /// The switch's to use: false for one `open` refused.
  var ours = true
  var closed = false
  var finished = false
  var establishedTold = false
  var capacity: Int
  var sendFails = false
  var readFails = false
  var brokenRead = false
  /// Bytes the host made available, how many were read, and whether more follow.
  var supplied = 0
  var read = 0
  var ended = false
  var endReported = false
  /// Bytes the stream took, and every byte the guest sent for it.
  var taken = 0
  var expected: [UInt8] = []
  /// A stream of messages (seqpacket): the guest's whole messages it has
  /// not taken, the bytes of one whose end has not come, and of the host's
  /// messages the lengths of those unread and the one being given.
  var messages = false
  var whole: [[UInt8]] = []
  var partial: [UInt8] = []
  var hostMessages: [Int] = []
  var inflight: [UInt8] = []
  var inflightAt = 0
  var tooLong = false
  var watching: (Bool, Bool)?

  var guestPort: UInt32 = 0
  var hostPort: UInt32 = 0
  var phase: Phase
  var responseSeen = false
  var guestReset = false
  /// The harness cannot say what a sound switch does with it.
  var ambiguous = false
  var guestBuffer: UInt64 = 0
  var guestForwarded: UInt64 = 0
  var sentToGuest: UInt64 = 0
  var shut: UInt64 = 0
  var shutdownTold = false
  var creditOwed = false

  init(id: UInt64, hostHeld: Bool, state: TvmmVsockConnection, capacity: Int) {
    self.id = id
    self.hostHeld = hostHeld
    self.state = state
    self.capacity = capacity
    phase = hostHeld ? .requested : .connecting
  }

  /// A message the guest will never end, having said it sends no more, is
  /// let go once the whole ones before it are taken.
  var dropped: Int { messages && shut & 2 != 0 && whole.isEmpty ? partial.count : 0 }
  var held: Int {
    messages
      ? whole.reduce(0) { $0 + $1.count } + partial.count - dropped : expected.count - taken
  }
  /// Bytes the guest is told were passed on.
  var passed: Int { taken + dropped }
  var type: UInt64 { messages ? 2 : 1 }
  /// The host stream cannot take what waits for it now.
  var stuck: Bool { messages ? !whole.isEmpty : held > 0 }
  var room: Bool { messages ? capacity >= (whole.first?.count ?? 0) : capacity > 0 }

  func guestSent(_ payload: [UInt8], flags: UInt64) {
    guard messages else {
      expected += payload
      return
    }
    partial += payload
    if flags & 1 != 0, !partial.isEmpty {
      whole.append(partial)
      partial = []
    }
  }
  var outstanding: UInt64 { (sentToGuest &- guestForwarded) & 0xffff_ffff }
  var credit: UInt64 { outstanding > guestBuffer ? 0 : guestBuffer - outstanding }
  func byte(_ position: Int) -> UInt8 { UInt8(truncatingIfNeeded: position &* 7 &+ Int(id)) }
}

/// The host of a vsock switch: the streams behind its ports, which stand,
/// are refused, take what they have room for, fail and end as the script
/// says, and the judge of every call the switch makes on them.
final class VsockWorld: TvmmVsockStreams {
  static let listening: Set<UInt32> = [22, 80, 443]

  var evaluation = FuzzEvaluation(outcome: "ran")
  let configuration: TvmmVsockConfiguration
  var streams: [UInt64: VsockStream] = [:]
  var order: [VsockStream] = []
  var nextStream: UInt64 = 100
  var hostLimit = Int.max
  var standAtOnce = false
  var capacityAtFirst = Int.max
  var made = 0
  /// Calls that changed something: what quiescing counts as progress.
  var activity = 0
  var live: () -> Int = { 0 }

  // What the step in progress allows.
  var expectingConnect: (port: UInt32, messages: Bool)?
  var connectAsked = 0
  var connectedNow: VsockStream?
  var receiving: Int?
  var lastRead: (stream: VsockStream, bytes: [UInt8])?
  var messageRead: VsockStream?
  var accepting: VsockStream?

  var notified = false
  var transmittable = false
  var eventNoticed = false

  init(configuration: TvmmVsockConfiguration) { self.configuration = configuration }

  func make(hostHeld: Bool) -> VsockStream {
    let stream = VsockStream(
      id: nextStream, hostHeld: hostHeld,
      state: hostHeld || standAtOnce ? .connected : .pending, capacity: capacityAtFirst)
    nextStream += 1
    streams[stream.id] = stream
    order.append(stream)
    return stream
  }

  private func fetch(_ id: UInt64) -> VsockStream? {
    guard let stream = streams[id] else {
      evaluation.fail("used-unknown-stream")
      return nil
    }
    guard stream.ours else {
      evaluation.fail("used-foreign-stream")
      return nil
    }
    guard !stream.closed else {
      evaluation.fail("used-closed-stream")
      return nil
    }
    return stream
  }

  func connect(port: UInt32, messages: Bool) -> UInt64? {
    connectAsked += 1
    evaluation.require(expectingConnect?.port == port, "connected-without-request")
    if let expected = expectingConnect {
      evaluation.require(expected.messages == messages, "connected-as-other-kind")
    }
    evaluation.require(connectAsked == 1, "connected-twice-for-one-packet")
    evaluation.require(live() < configuration.connectionLimit, "connection-limit-exceeded")
    guard Self.listening.contains(port), made < hostLimit else {
      evaluation.edge("connect:nobody")
      return nil
    }
    made += 1
    activity += 1
    let stream = make(hostHeld: false)
    stream.messages = messages
    connectedNow = stream
    evaluation.edge("connect:\(stream.state)")
    return stream.id
  }

  func connection(_ stream: UInt64) -> TvmmVsockConnection {
    fetch(stream)?.state ?? .refused
  }

  func send(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Int? {
    guard let stream = fetch(stream) else { return nil }
    let offered = Array(bytes)
    evaluation.require(!stream.messages, "stream-used-as-other-kind")
    evaluation.require(stream.state == .connected, "sent-before-connect-stood")
    evaluation.require(!stream.finished, "sent-after-finish")
    evaluation.require(
      UInt64(offered.count) <= configuration.receiveLimit, "held-beyond-receive-limit")
    if stream.taken + offered.count > stream.expected.count {
      evaluation.fail("stream-bytes-never-sent")
    } else if !offered.elementsEqual(
      stream.expected[stream.taken..<stream.taken + offered.count])
    {
      evaluation.fail("stream-bytes-differ")
    }
    if stream.sendFails {
      evaluation.edge("send:failed")
      return nil
    }
    let count = min(stream.capacity, offered.count)
    if stream.capacity != Int.max { stream.capacity -= count }
    stream.taken += count
    if count > 0 { activity += 1 }
    evaluation.edge(count == 0 ? "send:none" : count < offered.count ? "send:part" : "send:all")
    return count
  }

  func sendMessage(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool? {
    guard let stream = fetch(stream) else { return nil }
    evaluation.require(stream.messages, "stream-used-as-other-kind")
    evaluation.require(stream.state == .connected, "sent-before-connect-stood")
    evaluation.require(!stream.finished, "sent-after-finish")
    evaluation.require(
      UInt64(bytes.count) <= configuration.receiveLimit, "held-beyond-receive-limit")
    // One message, whole: the oldest the guest ended and nothing else.
    guard let next = stream.whole.first, next.elementsEqual(bytes) else {
      evaluation.fail("stream-message-differs")
      return nil
    }
    if stream.sendFails {
      evaluation.edge("message:failed")
      return nil
    }
    guard stream.capacity >= next.count else {
      evaluation.edge("message:refused")
      return false
    }
    if stream.capacity != Int.max { stream.capacity -= next.count }
    stream.whole.removeFirst()
    stream.taken += next.count
    activity += 1
    evaluation.edge("message:taken")
    return true
  }

  func receiveMessage(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive {
    guard let stream = fetch(stream) else { return .failed }
    evaluation.require(stream.messages, "stream-used-as-other-kind")
    evaluation.require(stream.state == .connected, "read-before-connect-stood")
    evaluation.require(!stream.endReported, "read-after-end")
    evaluation.require(messageRead == nil, "read-twice-for-one-packet")
    evaluation.require(receiving != nil, "read-outside-receive")
    evaluation.require(
      stream.inflightAt == stream.inflight.count, "message-read-before-last-ended")
    if !stream.ambiguous {
      evaluation.require(stream.credit > 0, "read-beyond-credit")
      // A guest holds a message until it has all of it.
      evaluation.require(
        UInt64(max(maximum, 0)) <= stream.guestBuffer, "message-beyond-guest-buffer")
      evaluation.require(stream.shut & 1 == 0, "read-after-guest-stopped-receiving")
    }
    if stream.readFails {
      evaluation.edge("read:failed")
      return .failed
    }
    if stream.brokenRead {
      evaluation.edge("read:broken")
      let count = stream.id & 1 == 0 ? max(maximum, 0) + 1 : 0
      return .data([UInt8](repeating: 0xee, count: count))
    }
    if let count = stream.hostMessages.first {
      guard count <= maximum else {
        // A message the guest could never hold: the connection ends.
        stream.tooLong = true
        evaluation.edge("read:long")
        return .failed
      }
      stream.hostMessages.removeFirst()
      var bytes: [UInt8] = []
      bytes.reserveCapacity(count)
      for position in stream.read..<stream.read + count { bytes.append(stream.byte(position)) }
      stream.read += count
      stream.inflight = bytes
      stream.inflightAt = 0
      messageRead = stream
      activity += 1
      evaluation.edge("read:message")
      return .data(bytes)
    }
    if stream.ended {
      stream.endReported = true
      activity += 1
      evaluation.edge("read:end")
      return .end
    }
    evaluation.edge("read:none")
    return .none
  }

  func receive(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive {
    guard let stream = fetch(stream) else { return .failed }
    evaluation.require(!stream.messages, "stream-used-as-other-kind")
    evaluation.require(stream.state == .connected, "read-before-connect-stood")
    evaluation.require(!stream.endReported, "read-after-end")
    evaluation.require(lastRead == nil, "read-twice-for-one-packet")
    if let room = receiving {
      evaluation.require(
        maximum >= 1 && maximum <= room - VsockFields.header, "read-past-buffer")
    } else {
      evaluation.fail("read-outside-receive")
    }
    if !stream.ambiguous {
      evaluation.require(UInt64(max(maximum, 0)) <= stream.credit, "read-beyond-credit")
      evaluation.require(stream.shut & 1 == 0, "read-after-guest-stopped-receiving")
    }
    if stream.readFails {
      evaluation.edge("read:failed")
      return .failed
    }
    if stream.brokenRead {
      // More than was asked for, or nothing called data.
      evaluation.edge("read:broken")
      let count = stream.id & 1 == 0 ? max(maximum, 0) + 1 : 0
      return .data([UInt8](repeating: 0xee, count: count))
    }
    if stream.read < stream.supplied {
      let count = min(max(maximum, 0), stream.supplied - stream.read)
      var bytes: [UInt8] = []
      bytes.reserveCapacity(count)
      for position in stream.read..<stream.read + count { bytes.append(stream.byte(position)) }
      stream.read += count
      activity += 1
      lastRead = (stream, bytes)
      evaluation.edge("read:data")
      return .data(bytes)
    }
    if stream.ended {
      stream.endReported = true
      activity += 1
      evaluation.edge("read:end")
      return .end
    }
    evaluation.edge("read:none")
    return .none
  }

  func finish(_ stream: UInt64) {
    guard let stream = fetch(stream) else { return }
    evaluation.require(!stream.finished, "finished-twice")
    if !stream.ambiguous {
      evaluation.require(stream.shut & 2 != 0, "finished-before-guest")
      evaluation.require(stream.held == 0, "finish-before-last-byte")
    }
    stream.finished = true
    activity += 1
    evaluation.edge("finish")
  }

  func close(_ stream: UInt64) {
    guard let found = streams[stream] else {
      evaluation.fail("used-unknown-stream")
      return
    }
    guard found.ours else {
      evaluation.fail("used-foreign-stream")
      return
    }
    evaluation.require(!found.closed, "closed-twice")
    found.closed = true
    found.watching = nil
    activity += 1
  }

  func watch(_ stream: UInt64, readable: Bool, writable: Bool) {
    guard let stream = fetch(stream) else { return }
    stream.watching = (readable, writable)
  }

  func established(_ stream: UInt64, hostPort: UInt32) {
    guard let stream = fetch(stream) else { return }
    evaluation.require(
      stream.hostHeld && !stream.establishedTold && (accepting === stream || stream.ambiguous),
      "established-without-answer")
    if !stream.ambiguous || stream.hostPort != 0 {
      evaluation.require(hostPort == stream.hostPort, "established-port-differs")
    }
    stream.establishedTold = true
    activity += 1
    evaluation.edge("established")
  }
}
