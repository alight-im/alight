import Testing

@testable import TVMM

// The socket switch (VM-054) between a guest played by the test, which
// writes and reads virtio-vsock packets, and host streams the test holds.

private final class Streams: TvmmVsockStreams {
  final class Stream {
    var state = TvmmVsockConnection.connected
    var toGuest: [UInt8] = []
    var ended = false
    var failed = false
    var fromGuest: [UInt8] = []
    /// Of a stream of messages; `capacity` then counts messages.
    var messagesToGuest: [[UInt8]] = []
    var messagesFromGuest: [[UInt8]] = []
    /// How many bytes the stream takes before it stops taking any.
    var capacity = Int.max
    var finished = false
    var closed = false
    var established: UInt32?
    var watch: (Bool, Bool) = (false, false)
  }
  var listeners: Set<UInt32> = []
  /// The listeners that take messages.
  var messageListeners: Set<UInt32> = []
  var streams: [UInt64: Stream] = [:]
  var order: [UInt64] = []
  var next: UInt64 = 1
  var pending = false

  func make() -> UInt64 {
    let stream = Stream()
    if pending { stream.state = .pending }
    streams[next] = stream
    order.append(next)
    next += 1
    return next - 1
  }
  func connect(port: UInt32, messages: Bool) -> UInt64? {
    guard listeners.contains(port), messageListeners.contains(port) == messages else { return nil }
    return make()
  }
  func sendMessage(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool? {
    guard let stream = streams[stream], !stream.failed else { return nil }
    guard stream.messagesFromGuest.count < stream.capacity else { return false }
    stream.messagesFromGuest.append(Array(bytes))
    return true
  }
  func receiveMessage(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive {
    guard let stream = streams[stream], !stream.failed else { return .failed }
    guard !stream.messagesToGuest.isEmpty else { return stream.ended ? .end : .none }
    let message = stream.messagesToGuest.removeFirst()
    return message.count <= maximum ? .data(message) : .failed
  }
  func connection(_ stream: UInt64) -> TvmmVsockConnection { streams[stream]?.state ?? .refused }
  func send(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Int? {
    guard let stream = streams[stream], !stream.failed else { return nil }
    let count = min(bytes.count, stream.capacity - stream.fromGuest.count)
    stream.fromGuest += bytes.prefix(count)
    return count
  }
  func receive(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive {
    guard let stream = streams[stream], !stream.failed else { return .failed }
    guard !stream.toGuest.isEmpty else { return stream.ended ? .end : .none }
    let count = min(maximum, stream.toGuest.count)
    defer { stream.toGuest.removeFirst(count) }
    return .data(Array(stream.toGuest.prefix(count)))
  }
  func finish(_ stream: UInt64) { streams[stream]?.finished = true }
  func close(_ stream: UInt64) { streams[stream]?.closed = true }
  func watch(_ stream: UInt64, readable: Bool, writable: Bool) {
    streams[stream]?.watch = (readable, writable)
  }
  func established(_ stream: UInt64, hostPort: UInt32) { streams[stream]?.established = hostPort }
}

private struct Packet: Equatable {
  var sourcePort: UInt32
  var destinationPort: UInt32
  var operation: Int
  var flags: Int
  var bufferSize: UInt32
  var forwarded: UInt32
  var payload: [UInt8]
  var type = 1
}

private final class Guest {
  let streams = Streams()
  let net: TvmmVsockSwitch
  let cid: UInt64 = 5
  /// What the guest says of its own receive buffer.
  var bufferSize: UInt32 = 1 << 16
  var forwarded: UInt32 = 0
  var deliverable = 0
  var transmittable = 0
  var events = 0

  init(_ change: (inout TvmmVsockConfiguration) -> Void = { _ in }) {
    var configuration = TvmmVsockConfiguration(guestCid: cid)
    change(&configuration)
    net = TvmmVsockSwitch(configuration: configuration, streams: streams)!
    net.onDeliverable = { [unowned self] in self.deliverable += 1 }
    net.onTransmittable = { [unowned self] in self.transmittable += 1 }
    net.onEvent = { [unowned self] in self.events += 1 }
  }

  func bytes(
    _ operation: Int, from port: UInt32, to hostPort: UInt32, flags: Int = 0,
    payload: [UInt8] = [], type: Int = 1, destination: UInt64 = 2
  ) -> [UInt8] {
    var out: [UInt8] = []
    func put(_ value: UInt64, _ width: Int) {
      for index in 0..<width { out.append(UInt8(truncatingIfNeeded: value >> UInt64(8 * index))) }
    }
    put(cid, 8)
    put(destination, 8)
    put(UInt64(port), 4)
    put(UInt64(hostPort), 4)
    put(UInt64(payload.count), 4)
    put(UInt64(type), 2)
    put(UInt64(operation), 2)
    put(UInt64(flags), 4)
    put(UInt64(bufferSize), 4)
    put(UInt64(forwarded), 4)
    return out + payload
  }

  @discardableResult func send(
    _ operation: Int, from port: UInt32, to hostPort: UInt32, flags: Int = 0,
    payload: [UInt8] = [], type: Int = 1, destination: UInt64 = 2
  ) -> VsockIoAnswer {
    net.transmitPacket(
      bytes(
        operation, from: port, to: hostPort, flags: flags, payload: payload, type: type,
        destination: destination))
  }

  /// The next packet for the guest, checked to be one the device passes.
  func next(maximum: Int = 4096) throws -> Packet? {
    guard case .packet(let raw) = net.receivePacket(maximumBytes: maximum) else { return nil }
    try #require(raw.count <= maximum)
    try #require(
      VirtioVsock.validPacket(
        raw, guestCid: cid, transmittedByGuest: false, seqpacketAccepted: true))
    return Packet(
      sourcePort: UInt32(vword(raw, 16, 4)), destinationPort: UInt32(vword(raw, 20, 4)),
      operation: Int(vword(raw, 30, 2)), flags: Int(vword(raw, 32, 4)),
      bufferSize: UInt32(vword(raw, 36, 4)), forwarded: UInt32(vword(raw, 40, 4)),
      payload: Array(raw[44...]), type: Int(vword(raw, 28, 2)))
  }

  /// A connection the guest made to a listening host port.
  func connect(
    from port: UInt32, to hostPort: UInt32, messages: Bool = false
  ) throws -> (UInt64, Streams.Stream) {
    streams.listeners.insert(hostPort)
    if messages { streams.messageListeners.insert(hostPort) }
    #expect(send(1, from: port, to: hostPort, type: messages ? 2 : 1) == .completed)
    let number = try #require(streams.order.last)
    let response = try #require(try next())
    #expect(response.operation == 2 && response.sourcePort == hostPort)
    #expect(response.destinationPort == port)
    return (number, try #require(streams.streams[number]))
  }
}

private func pattern(_ count: Int, _ seed: UInt8) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) }
}

@Test func guestConnectionReachesTheHostStreamBehindItsPort() throws {
  let guest = Guest()
  let (number, stream) = try guest.connect(from: 1030, to: 80)
  // Guest to host.
  guest.send(5, from: 1030, to: 80, payload: Array("hello".utf8))
  #expect(stream.fromGuest == Array("hello".utf8))
  // Host to guest, when the stream is said to be readable.
  stream.toGuest = Array("world".utf8)
  #expect(try guest.next()?.payload == Array("world".utf8))
  #expect(try guest.next() == nil)
  #expect(stream.watch.0)
  stream.toGuest = Array("again".utf8)
  guest.net.streamReady(number, readable: true, writable: false, failed: false)
  let data = try #require(try guest.next())
  #expect(data.operation == 5 && data.payload == Array("again".utf8))
  // What the guest was told of its own bytes: all five forwarded.
  #expect(data.forwarded == 5)
  #expect(guest.net.connectionCount == 1)
}

@Test func guestIsRefusedWhereNothingListens() throws {
  let guest = Guest()
  #expect(guest.send(1, from: 1030, to: 81) == .completed)
  let reset = try #require(try guest.next())
  #expect(reset.operation == 3 && reset.sourcePort == 81 && reset.destinationPort == 1030)
  #expect(guest.net.connectionCount == 0)
  // Data for no connection is reset too; a reset for none is not answered.
  guest.send(5, from: 1030, to: 81, payload: [1])
  #expect(try guest.next()?.operation == 3)
  guest.send(3, from: 1030, to: 81)
  #expect(try guest.next() == nil)
  // Another host address has nothing behind it.
  guest.streams.listeners.insert(81)
  guest.send(1, from: 1030, to: 81, destination: 9)
  #expect(try guest.next()?.operation == 3)
  #expect(guest.streams.order.isEmpty)
}

@Test func guestIsAnsweredWhenAPendingStreamConnectsOrIsRefused() throws {
  let guest = Guest()
  guest.streams.listeners.insert(80)
  guest.streams.pending = true
  guest.send(1, from: 1030, to: 80)
  guest.send(1, from: 1031, to: 80)
  #expect(try guest.next() == nil)
  let first = guest.streams.order[0]
  let second = guest.streams.order[1]
  #expect(guest.streams.streams[first]!.watch.1)
  guest.streams.streams[first]!.state = .connected
  guest.net.streamReady(first, readable: false, writable: true, failed: false)
  let response = try #require(try guest.next())
  #expect(response.operation == 2 && response.destinationPort == 1030)
  guest.streams.streams[second]!.state = .refused
  guest.net.streamReady(second, readable: false, writable: false, failed: true)
  let reset = try #require(try guest.next())
  #expect(reset.operation == 3 && reset.destinationPort == 1031)
  #expect(guest.streams.streams[second]!.closed)
  #expect(guest.net.connectionCount == 1)
}

@Test func hostConnectionIsJoinedWhenTheGuestAccepts() throws {
  let guest = Guest()
  let accepted = guest.streams.make()
  #expect(guest.net.open(guestPort: 7000, stream: accepted))
  let request = try #require(try guest.next())
  #expect(request.operation == 1 && request.destinationPort == 7000)
  let stream = guest.streams.streams[accepted]!
  #expect(stream.established == nil)
  // Bytes the host wrote early wait for the guest's answer.
  stream.toGuest = Array("early".utf8)
  #expect(try guest.next() == nil)
  guest.send(2, from: 7000, to: request.sourcePort)
  #expect(stream.established == request.sourcePort)
  #expect(try guest.next()?.payload == Array("early".utf8))
  guest.send(5, from: 7000, to: request.sourcePort, payload: [9, 8, 7])
  #expect(stream.fromGuest == [9, 8, 7])

  // A guest with no listener there resets, and the stream is closed.
  let refused = guest.streams.make()
  #expect(guest.net.open(guestPort: 7001, stream: refused))
  let second = try #require(try guest.next())
  #expect(second.sourcePort != request.sourcePort)
  guest.send(3, from: 7001, to: second.sourcePort)
  #expect(guest.streams.streams[refused]!.closed)
  #expect(guest.streams.streams[refused]!.established == nil)
  #expect(try guest.next() == nil)

  // A client that gives up before the guest answers: the guest is reset.
  let gone = guest.streams.make()
  #expect(guest.net.open(guestPort: 7002, stream: gone))
  let third = try #require(try guest.next())
  guest.net.streamReady(gone, readable: false, writable: false, failed: true)
  let reset = try #require(try guest.next())
  #expect(reset.operation == 3 && reset.sourcePort == third.sourcePort)
  #expect(guest.net.connectionCount == 1)
}

@Test func hostSendsNoMoreThanTheCreditTheGuestGave() throws {
  let guest = Guest()
  guest.bufferSize = 1000
  let (_, stream) = try guest.connect(from: 1030, to: 80)
  let body = pattern(5000, 3)
  stream.toGuest = body
  var received: [UInt8] = []
  while let packet = try guest.next(maximum: 44 + 300) {
    #expect(packet.operation == 5 && packet.payload.count <= 300)
    received += packet.payload
  }
  #expect(received.count == 1000)
  // The guest read 600 of them and says so: 600 more may come.
  guest.forwarded = 600
  guest.send(6, from: 1030, to: 80)
  while let packet = try guest.next() { received += packet.payload }
  #expect(received.count == 1600)
  // A guest that claims to have read what was never sent is reset.
  guest.forwarded = 5000
  guest.send(6, from: 1030, to: 80)
  #expect(try guest.next()?.operation == 3)
  #expect(stream.closed)
  #expect(received == Array(body.prefix(1600)))
}

@Test func guestBytesWaitForAHostStreamThatIsFull() throws {
  let guest = Guest { $0.receiveLimit = 8192 }
  let (number, stream) = try guest.connect(from: 1030, to: 80)
  stream.capacity = 1000
  let body = pattern(8192, 5)
  for chunk in stride(from: 0, to: 8192, by: 1024) {
    #expect(guest.send(5, from: 1030, to: 80, payload: Array(body[chunk..<chunk + 1024])) == .completed)
  }
  #expect(stream.fromGuest.count == 1000 && stream.watch.1)
  // More than the guest was granted ends the connection, with nothing
  // more held for it.
  let other = Guest { $0.receiveLimit = 8192 }
  let (_, held) = try other.connect(from: 1030, to: 80)
  held.capacity = 0
  for _ in 0..<8 { other.send(5, from: 1030, to: 80, payload: [UInt8](repeating: 1, count: 1024)) }
  other.send(5, from: 1030, to: 80, payload: [1])
  #expect(try other.next()?.operation == 3)
  #expect(held.closed)

  // The stream takes the rest: the guest is told its bytes went on.
  stream.capacity = .max
  guest.net.streamReady(number, readable: false, writable: true, failed: false)
  #expect(stream.fromGuest == body)
  let update = try #require(try guest.next())
  #expect(update.operation == 6 && update.forwarded == 8192 && update.bufferSize == 8192)
  #expect(!stream.watch.1)
  // Asked, the switch says where it stands.
  guest.send(7, from: 1030, to: 80)
  #expect(try guest.next()?.operation == 6)
}

@Test func eachSideCanStopSendingAndTheGuestsCloseEndsTheConnection() throws {
  let guest = Guest()
  let (number, stream) = try guest.connect(from: 1030, to: 80)
  // The guest sends its last bytes into a stream that is full, then says
  // it sends no more: the stream hears that after the bytes.
  stream.capacity = 0
  guest.send(5, from: 1030, to: 80, payload: [1, 2, 3])
  guest.send(4, from: 1030, to: 80, flags: 2)
  #expect(!stream.finished)
  stream.capacity = .max
  guest.net.streamReady(number, readable: false, writable: true, failed: false)
  #expect(stream.fromGuest == [1, 2, 3] && stream.finished && !stream.closed)
  // The host answers and ends: the guest reads the answer, then the end.
  stream.toGuest = [4, 5]
  stream.ended = true
  guest.net.streamReady(number, readable: true, writable: false, failed: false)
  #expect(try guest.next()?.payload == [4, 5])
  let shutdown = try #require(try guest.next())
  #expect(shutdown.operation == 4 && shutdown.flags == 2)
  #expect(try guest.next() == nil)
  #expect(guest.net.connectionCount == 1)
  // The guest closes: it is reset, and the stream is closed.
  guest.send(4, from: 1030, to: 80, flags: 3)
  #expect(try guest.next()?.operation == 3)
  #expect(stream.closed && guest.net.connectionCount == 0)
}

/// A host that wrote and closed while the guest had no credit left: the
/// guest still gets every byte and then an orderly end, not a reset.
@Test func hostThatClosesWithBytesUnreadLosesNoneOfThem() throws {
  let guest = Guest()
  guest.bufferSize = 1000
  let (number, stream) = try guest.connect(from: 1030, to: 80)
  let body = pattern(3500, 9)
  stream.toGuest = body
  var received: [UInt8] = []
  while let packet = try guest.next() { received += packet.payload }
  #expect(received.count == 1000)
  // The host closes: the stream hangs up with the rest unread.
  stream.ended = true
  guest.net.streamReady(number, readable: false, writable: false, failed: true)
  #expect(try guest.next() == nil)
  #expect(!stream.closed)
  var operations: [Int] = []
  while received.count < body.count || operations.isEmpty {
    guest.forwarded = UInt32(received.count)
    guest.send(6, from: 1030, to: 80)
    var progressed = false
    while let packet = try guest.next() {
      progressed = true
      if packet.operation == 5 { received += packet.payload } else {
        operations.append(packet.operation)
      }
    }
    try #require(progressed)
  }
  #expect(received == body)
  // Shutdown of the host's sending, and no reset.
  #expect(operations == [4])
  // A stream that hangs up with nothing more to give is gone.
  guest.net.streamReady(number, readable: false, writable: false, failed: true)
  #expect(try guest.next()?.operation == 3)
  #expect(stream.closed)
}

@Test func failedStreamAndGuestResetEndTheConnection() throws {
  let guest = Guest()
  let (first, stream) = try guest.connect(from: 1030, to: 80)
  stream.failed = true
  guest.net.streamReady(first, readable: false, writable: false, failed: true)
  #expect(try guest.next()?.operation == 3)
  #expect(stream.closed)
  // The same ports may be used again.
  let (_, again) = try guest.connect(from: 1030, to: 80)
  guest.send(3, from: 1030, to: 80)
  #expect(again.closed)
  #expect(try guest.next() == nil)
  #expect(guest.net.connectionCount == 0)
  // A second request on a live connection is not a connection's packet.
  let (_, live) = try guest.connect(from: 1030, to: 80)
  guest.send(1, from: 1030, to: 80)
  #expect(try guest.next()?.operation == 3)
  #expect(live.closed)
}

@Test func switchHoldsABoundedNumberOfConnectionsAndResets() throws {
  let guest = Guest {
    $0.connectionLimit = 4
    $0.strayLimit = 3
  }
  guest.streams.listeners.insert(80)
  for port in 0..<4 { guest.send(1, from: UInt32(2000 + port), to: 80) }
  #expect(guest.net.connectionCount == 4)
  // The host has no room either.
  let extra = guest.streams.make()
  #expect(!guest.net.open(guestPort: 1, stream: extra))
  #expect(!guest.streams.streams[extra]!.closed)
  // A fifth is refused; so are packets to nowhere, until the guest has
  // three resets to read, and then its transmit queue waits.
  #expect(guest.send(1, from: 2004, to: 80) == .completed)
  #expect(guest.send(5, from: 9, to: 9, payload: [0]) == .completed)
  #expect(guest.send(5, from: 9, to: 9, payload: [0]) == .completed)
  #expect(guest.send(5, from: 9, to: 9, payload: [0]) == .wait)
  #expect(guest.send(1, from: 2005, to: 80) == .wait)
  #expect(guest.transmittable == 0)
  // Packets of its connections still pass.
  #expect(guest.send(6, from: 2000, to: 80) == .completed)
  // Reading one makes room, and the device is told to look again.
  #expect(try guest.next()?.operation == 3)
  #expect(guest.transmittable == 1)
  #expect(guest.send(5, from: 9, to: 9, payload: [0]) == .completed)
  var operations: [Int] = []
  while let packet = try guest.next() { operations.append(packet.operation) }
  #expect(operations == [3, 3, 3, 2, 2, 2, 2])
}

@Test func deviceResetForgetsEverythingAndATransportResetIsSaidOnce() throws {
  let guest = Guest()
  let (_, stream) = try guest.connect(from: 1030, to: 80)
  stream.toGuest = [1]
  guest.send(5, from: 1, to: 1, payload: [0])
  guest.net.reset()
  #expect(stream.closed && guest.net.connectionCount == 0)
  #expect(try guest.next() == nil)
  #expect(guest.net.receiveEvent() == .wait)

  let (_, second) = try guest.connect(from: 1030, to: 80)
  guest.net.transportReset()
  #expect(second.closed && guest.events == 1)
  #expect(guest.net.receiveEvent() == .event(VirtioVsock.transportResetEvent))
  #expect(guest.net.receiveEvent() == .wait)
  // The guest connects anew.
  _ = try guest.connect(from: 1030, to: 80)
}

@Test func connectionsWithDataTakeTurns() throws {
  let guest = Guest()
  let (one, first) = try guest.connect(from: 1030, to: 80)
  let (two, second) = try guest.connect(from: 1031, to: 80)
  #expect(try guest.next() == nil)
  first.toGuest = pattern(3000, 1)
  second.toGuest = pattern(3000, 2)
  guest.net.streamReady(one, readable: true, writable: false, failed: false)
  guest.net.streamReady(two, readable: true, writable: false, failed: false)
  var ports: [UInt32] = []
  while let packet = try guest.next(maximum: 44 + 1000) { ports.append(packet.destinationPort) }
  #expect(ports == [1030, 1031, 1030, 1031, 1030, 1031])
}

@Test func socketDeviceCarriesTheSwitchAndKeepsItsQueuesAcrossAStoppedState() throws {
  // The record of a device is where its queues stand; a record of another
  // shape is refused.
  final class Host: QueueTestRAM, VsockHost {
    let ram = GuestAperture(base: 0, length: 4096)
    func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
    func reset() -> Bool { true }
    func setBusMaster(_ enabled: Bool) -> Bool { true }
    func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
      body()
    }
    func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
    func writeByte(_ address: UInt64, _ value: UInt8) { bytes[Int(address)] = value }
    func guestAccepted(seqpacket: Bool) {}
    func receivePacket(maximumBytes: Int) -> VsockPacketAnswer { .wait }
    func transmitPacket(_ packet: [UInt8]) -> VsockIoAnswer { .completed }
    func receiveEvent() -> VsockEventAnswer { .wait }
    func schedule(queue: Int, waiting: Bool) {}
    func inject(message: UInt64, data: UInt32) -> Bool { true }
    func setINTx(asserted: Bool) {}
  }
  let device = try #require(
    VirtioVsock(queueSize: 8, vectors: 4, guestCid: 5, seqpacket: false, host: Host()))
  let record = try #require(device.function.stoppedState())
  let other = try #require(
    VirtioVsock(queueSize: 8, vectors: 4, guestCid: 5, seqpacket: false, host: Host()))
  #expect(other.function.restoreStoppedState(record))
  #expect(other.function.stoppedState() == record)
  let third = try #require(
    VirtioVsock(queueSize: 8, vectors: 4, guestCid: 5, seqpacket: false, host: Host()))
  #expect(!third.function.restoreStoppedState(Array(record.dropLast())))
}

@Test func socketSwitchAtScaleBenchmark() throws {
  // A thousand open connections, each with bytes waiting that the guest
  // gave no credit for, and one moving a megabyte each way: the cost of a
  // packet does not grow with the rest.
  let guest = Guest { $0.connectionLimit = 2000 }
  guest.bufferSize = 0
  var idle: [Streams.Stream] = []
  for index in 0..<1000 {
    let (_, stream) = try guest.connect(from: UInt32(10_000 + index), to: 80)
    stream.toGuest = [1, 2, 3]
    idle.append(stream)
  }
  #expect(try guest.next() == nil)
  guest.bufferSize = 1 << 20
  let (number, stream) = try guest.connect(from: 9000, to: 80)
  let body = pattern(1 << 20, 11)
  var received = 0
  var sent = 0
  let start = ContinuousClock.now
  while received < body.count || sent < body.count {
    if sent < body.count {
      let count = min(4096, body.count - sent)
      #expect(guest.send(5, from: 9000, to: 80, payload: Array(body[sent..<sent + count])) == .completed)
      sent += count
    }
    if stream.toGuest.isEmpty, received < body.count {
      stream.toGuest = Array(body[received..<min(received + 65536, body.count)])
      guest.net.streamReady(number, readable: true, writable: false, failed: false)
    }
    while let packet = try guest.next() {
      if packet.operation == 5 {
        received += packet.payload.count
        guest.forwarded = UInt32(truncatingIfNeeded: received)
      }
    }
  }
  let elapsed = ContinuousClock.now - start
  print("vsock: 1 MiB each way through one of 1001 connections in \(elapsed)")
  #expect(stream.fromGuest == body)
  #expect(elapsed < .seconds(2))

  // Connections made and ended while the guest reads nothing leave
  // nothing behind but the bounded resets.
  let churn = ContinuousClock.now
  for round in 0..<20_000 {
    let port = UInt32(100_000 + round)
    guest.send(1, from: port, to: 80)
    guest.send(3, from: port, to: 80)
  }
  let churning = ContinuousClock.now - churn
  print("vsock: 20000 connections made and reset among 1001 in \(churning)")
  #expect(guest.net.connectionCount == 1001)
  #expect(churning < .seconds(2))
}

// Connections of messages (seqpacket, VM-056).

@Test func guestMessagesReachTheHostWholeAndInOrder() throws {
  let guest = Guest()
  let (number, stream) = try guest.connect(from: 1030, to: 80, messages: true)
  let first = pattern(9000, 1)
  // A message in three packets is nothing to the host until its last.
  guest.send(5, from: 1030, to: 80, payload: Array(first[..<4000]), type: 2)
  guest.send(5, from: 1030, to: 80, payload: Array(first[4000..<8000]), type: 2)
  #expect(stream.messagesFromGuest.isEmpty)
  guest.send(5, from: 1030, to: 80, flags: 1, payload: Array(first[8000...]), type: 2)
  #expect(stream.messagesFromGuest == [first])
  // A host that takes none now gets them later, each whole, in order.
  stream.capacity = 1
  let more = (2...4).map { pattern(100 * $0, UInt8($0)) }
  for message in more {
    guest.send(5, from: 1030, to: 80, flags: 3, payload: message, type: 2)
  }
  #expect(stream.messagesFromGuest == [first])
  #expect(stream.watch.1)
  stream.capacity = .max
  guest.net.streamReady(number, readable: false, writable: true, failed: false)
  #expect(stream.messagesFromGuest == [first] + more)
  // A message of no bytes is not given to the host.
  guest.send(5, from: 1030, to: 80, flags: 1, type: 2)
  #expect(stream.messagesFromGuest.count == 4)
  // One the guest never ends is no message; the host is told there are
  // no more.
  guest.send(5, from: 1030, to: 80, payload: pattern(500, 7), type: 2)
  guest.send(4, from: 1030, to: 80, flags: 2, type: 2)
  #expect(stream.messagesFromGuest.count == 4)
  #expect(stream.finished && !stream.closed)
  while let packet = try guest.next() { #expect(packet.type == 2 && packet.operation != 3) }
}

@Test func hostMessagesReachTheGuestWholeUnderItsCredit() throws {
  let guest = Guest()
  guest.bufferSize = 200_000
  let (_, stream) = try guest.connect(from: 1030, to: 80, messages: true)
  let messages = [pattern(150_000, 1), pattern(1, 2), pattern(70_000, 3)]
  stream.messagesToGuest = messages
  stream.ended = true
  var whole: [[UInt8]] = []
  var current: [UInt8] = []
  var received = 0
  var ended = false
  while !ended {
    var progressed = false
    while let packet = try guest.next(maximum: 44 + 3000) {
      progressed = true
      #expect(packet.type == 2)
      if packet.operation == 4 {
        ended = true
        continue
      }
      try #require(packet.operation == 5)
      current += packet.payload
      received += packet.payload.count
      // No more is sent than the guest has room for.
      try #require(received - Int(guest.forwarded) <= 200_000)
      if packet.flags & 1 != 0 {
        whole.append(current)
        current = []
        // The guest reads a message when it has all of it.
        guest.forwarded = UInt32(received)
      }
    }
    try #require(progressed)
    guest.send(6, from: 1030, to: 80, type: 2)
  }
  #expect(whole == messages && current.isEmpty)
}

@Test func messagesTheGuestCouldNeverHoldAndSocketsOfTheOtherKindAreRefused() throws {
  let guest = Guest()
  guest.bufferSize = 5000
  let (_, stream) = try guest.connect(from: 1030, to: 80, messages: true)
  stream.messagesToGuest = [pattern(5001, 1)]
  let reset = try #require(try guest.next())
  #expect(reset.operation == 3 && reset.type == 2)
  #expect(stream.closed)

  // A port that takes a stream does not take messages, nor the reverse.
  guest.streams.listeners.insert(81)
  guest.send(1, from: 1031, to: 81, type: 2)
  let refused = try #require(try guest.next())
  #expect(refused.operation == 3 && refused.type == 2)
  guest.send(1, from: 1032, to: 80, type: 1)
  #expect(try guest.next()?.operation == 3)

  // A packet of the other kind on a connection ends it.
  let (_, live) = try guest.connect(from: 1033, to: 80, messages: true)
  guest.send(5, from: 1033, to: 80, payload: [1, 2, 3], type: 1)
  #expect(try guest.next()?.operation == 3)
  #expect(live.closed && live.messagesFromGuest.isEmpty)
}

@Test func hostOpensAConnectionOfMessagesToTheGuest() throws {
  let guest = Guest()
  let number = guest.streams.make()
  let stream = try #require(guest.streams.streams[number])
  // A guest that did not accept connections of messages is offered none:
  // the stream stays the caller's and nothing is queued for the guest.
  #expect(!guest.net.open(guestPort: 700, stream: number, messages: true))
  #expect(try guest.next() == nil && !stream.closed)
  guest.net.guestTakesMessages = true
  #expect(guest.net.open(guestPort: 700, stream: number, messages: true))
  let request = try #require(try guest.next())
  #expect(request.operation == 1 && request.type == 2 && request.destinationPort == 700)
  guest.send(2, from: 700, to: request.sourcePort, type: 2)
  #expect(stream.established == request.sourcePort)
  stream.messagesToGuest = [pattern(300, 5)]
  guest.net.streamReady(number, readable: true, writable: false, failed: false)
  let data = try #require(try guest.next())
  #expect(data.operation == 5 && data.flags & 1 != 0 && data.payload == pattern(300, 5))
  guest.send(5, from: 700, to: request.sourcePort, flags: 1, payload: pattern(40, 6), type: 2)
  #expect(stream.messagesFromGuest == [pattern(40, 6)])
}

/// A guest that keeps ahead of a host stream that is always a little
/// behind: what the stream took is not kept, however much has passed.
@Test func bytesTheHostTookAreNotHeldForALongConnection() throws {
  let guest = Guest()
  let (number, stream) = try guest.connect(from: 1030, to: 80)
  let piece = pattern(4096, 4)
  var sent = 0
  var first: Duration = .zero
  var last: Duration = .zero
  let rounds = 4000
  for round in 0..<rounds {
    // The stream takes all but the last byte it is offered.
    let start = ContinuousClock.now
    stream.capacity = stream.fromGuest.count + 4096 - (round == 0 ? 1 : 0)
    #expect(guest.send(5, from: 1030, to: 80, payload: piece) == .completed)
    sent += piece.count
    guest.net.streamReady(number, readable: false, writable: true, failed: false)
    while try guest.next() != nil {}
    let took = ContinuousClock.now - start
    if round < rounds / 10 { first += took }
    if round >= rounds - rounds / 10 { last += took }
  }
  #expect(stream.fromGuest.count == sent - 1)
  // The cost of a packet does not grow with what went before it.
  #expect(last < first * 4 + .milliseconds(20), "\(last) against \(first)")
}
