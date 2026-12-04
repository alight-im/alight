#if os(Linux) && arch(x86_64)
import Glibc
import TVMM

// The host side of a guest's virtio-vsock device on a Linux host (§24.3,
// VM-054): the host streams its socket switch joins guest connections to
// are Unix stream sockets in one directory, which is what the guest is
// granted of the host.
//
//   A guest that connects to host port P reaches the socket `<directory>/P`
//   (P in decimal). Where nothing listens there, the guest is refused.
//
//   The host reaches a guest port through `<directory>/guest`, which tvmm
//   listens on: a client connects, writes `CONNECT <port>\n`, and reads
//   `OK <host port>\n` once the guest has accepted; from then on the socket
//   is the connection. A guest that refuses closes it with nothing written.
//
//   Connections of messages (seqpacket, VM-056) are Unix seqpacket sockets
//   at the same places: a guest's seqpacket socket reaches `<directory>/P`
//   only where a seqpacket socket listens, and the host reaches a guest's
//   seqpacket port through `<directory>/guest-messages`, where the request
//   and the answer are each one message.

// accept4(2), which Glibc's module does not declare.
@_silgen_name("accept4")
private func accept4(
  _ descriptor: Int32, _ address: UnsafeMutableRawPointer?, _ length: UnsafeMutableRawPointer?,
  _ flags: Int32
) -> Int32

/// A machine's sockets with its host.
public struct HostMachineSockets: Sendable {
  /// The guest's address on the socket bus: 3 or above.
  public var guestCid: UInt64 = 3
  /// The directory of the Unix sockets the guest's connections end in.
  public var directory: String

  public init(directory: String) { self.directory = directory }
}

/// The switch's streams on Linux. Every method is called on the machine
/// lane, except the waiting thread's own loop.
final class SocketPorts: TvmmVsockStreams, @unchecked Sendable {
  private let lane: Lane
  private let directory: String
  private let poller: Int32
  private let wake: Int32
  private let listener: Int32
  private let listenerPath: String
  private let messageListener: Int32
  private let messageListenerPath: String
  private var descriptors: [UInt64: Int32] = [:]
  /// Clients of the listener that have not said which port they want.
  private var clients: [UInt64: (descriptor: Int32, line: [UInt8], messages: Bool)] = [:]
  private var nextNumber: UInt64 = 4
  private var waiter: HostThread?
  private var stopping = false
  weak var engine: TvmmVsockSwitch?

  private static let wakeNumber: UInt64 = 1
  private static let listenerNumber: UInt64 = 2
  private static let messageListenerNumber: UInt64 = 3
  /// `CONNECT ` and a port of at most ten digits, with its newline.
  private static let lineLimit = 19
  /// Clients that may be between connecting and naming their port.
  private static let clientLimit = 64

  init?(directory: String, lane: Lane) {
    self.lane = lane
    self.directory = directory
    listenerPath = directory + "/guest"
    poller = pollerCreate(closeOnExec)
    wake = eventDescriptor(0, closeOnExec | nonblocking)
    messageListenerPath = directory + "/guest-messages"
    listener = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | closeOnExec | nonblocking, 0)
    messageListener = socket(
      AF_UNIX, Int32(SOCK_SEQPACKET.rawValue) | closeOnExec | nonblocking, 0)
    var bound: [String] = []
    if poller >= 0, wake >= 0, listener >= 0, messageListener >= 0 {
      for (descriptor, path) in [(listener, listenerPath), (messageListener, messageListenerPath)] {
        guard var name = Self.address(path) else { break }
        // A socket left by a machine that ended without cleaning up.
        unlink(path)
        let done = withUnsafePointer(to: &name) {
          $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
          }
        }
        guard done else { break }
        bound.append(path)
      }
    }
    guard bound.count == 2, listen(listener, 16) == 0, listen(messageListener, 16) == 0,
      control(poller, controlAdd, wake, bits: readyIn, name: Self.wakeNumber),
      control(poller, controlAdd, listener, bits: readyIn, name: Self.listenerNumber),
      control(
        poller, controlAdd, messageListener, bits: readyIn, name: Self.messageListenerNumber)
    else {
      for path in bound { unlink(path) }
      for descriptor in [poller, wake, listener, messageListener] where descriptor >= 0 {
        Glibc.close(descriptor)
      }
      return nil
    }
  }

  deinit {
    for descriptor in descriptors.values { Glibc.close(descriptor) }
    for client in clients.values { Glibc.close(client.descriptor) }
    unlink(listenerPath)
    unlink(messageListenerPath)
    Glibc.close(listener)
    Glibc.close(messageListener)
    Glibc.close(poller)
    Glibc.close(wake)
  }

  /// The address of a Unix socket at `path`; nil when the path is too long
  /// to be one.
  private static func address(_ path: String) -> sockaddr_un? {
    var name = sockaddr_un()
    name.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    let capacity = MemoryLayout.size(ofValue: name.sun_path)
    guard !bytes.isEmpty, bytes.count < capacity else { return nil }
    withUnsafeMutableBytes(of: &name.sun_path) { $0.copyBytes(from: bytes) }
    return name
  }

  /// Start the thread that tells the switch which streams are ready.
  func start() -> Bool {
    waiter = HostThread { [self] in
      let capacity = 64
      let events = UnsafeMutableRawPointer.allocate(
        byteCount: capacity * eventBytes, alignment: 8)
      defer { events.deallocate() }
      while true {
        let count = pollerWait(poller, events, Int32(capacity), -1)
        if count < 0, errno != EINTR { return }
        let stop: Bool = lane.serialized {
          guard !stopping, let engine else { return true }
          for index in 0..<Int(max(count, 0)) {
            let bits = events.loadUnaligned(fromByteOffset: index * eventBytes, as: UInt32.self)
            let number = events.loadUnaligned(
              fromByteOffset: index * eventBytes + 4, as: UInt64.self)
            switch number {
            case Self.wakeNumber:
              var value: UInt64 = 0
              _ = read(wake, &value, 8)
            case Self.listenerNumber:
              accept(listener, messages: false)
            case Self.messageListenerNumber:
              accept(messageListener, messages: true)
            default:
              if clients[number] != nil {
                hear(number, engine: engine)
              } else if let descriptor = descriptors[number] {
                // A hung-up socket is ready for as long as it lives. The
                // switch hears of it once for each time it asks.
                if bits & (readyHangup | readyError) != 0 {
                  _ = pollerControl(poller, controlDelete, descriptor, nil)
                }
                engine.streamReady(
                  number, readable: bits & (readyIn | readyPeerClosed) != 0,
                  writable: bits & readyOut != 0, failed: bits & (readyError | readyHangup) != 0)
              }
            }
          }
          return false
        }
        if stop { return }
      }
    }
    return waiter != nil
  }

  /// End the thread. Outside the lane.
  func stop() {
    lane.serialized { stopping = true }
    var one: UInt64 = 1
    _ = write(wake, &one, 8)
    waiter?.join()
    waiter = nil
  }

  private func number(for descriptor: Int32) -> UInt64 {
    nextNumber += 1
    return nextNumber - 1
  }

  /// Take the clients waiting at the listener.
  private func accept(_ listener: Int32, messages: Bool) {
    while true {
      let descriptor = accept4(listener, nil, nil, closeOnExec | nonblocking)
      guard descriptor >= 0 else { return }
      guard clients.count < Self.clientLimit else {
        Glibc.close(descriptor)
        continue
      }
      let number = number(for: descriptor)
      guard control(poller, controlAdd, descriptor, bits: readyIn, name: number) else {
        Glibc.close(descriptor)
        continue
      }
      clients[number] = (descriptor, [], messages)
    }
  }

  /// A client has written: once its line is whole, the guest is asked for
  /// the port it names. Only the line is read; what follows it is the
  /// connection's.
  private func hear(_ number: UInt64, engine: TvmmVsockSwitch) {
    guard var client = clients[number] else { return }
    var port: UInt32?
    var refused = false
    if client.messages {
      // The request is one message, with or without the line's end.
      var line = [UInt8](repeating: 0, count: Self.lineLimit + 1)
      let count = recv(client.descriptor, &line, line.count, Int32(MSG_DONTWAIT | MSG_TRUNC))
      if count < 0, errno == EINTR || errno == EAGAIN { return }
      if count > 0, count <= line.count {
        line.removeLast(line.count - count)
        if line.last == UInt8(ascii: "\n") { line.removeLast() }
        port = Self.port(inRequest: line)
      }
      refused = port == nil
    }
    while port == nil, !refused {
      var byte: UInt8 = 0
      let count = recv(client.descriptor, &byte, 1, Int32(MSG_DONTWAIT))
      if count < 0, errno == EINTR { continue }
      if count < 0, errno == EAGAIN { break }
      guard count == 1 else {
        refused = true
        break
      }
      if byte == UInt8(ascii: "\n") {
        port = Self.port(inRequest: client.line)
        refused = port == nil
      } else if client.line.count >= Self.lineLimit - 1 {
        refused = true
      } else {
        client.line.append(byte)
      }
    }
    guard let port, !refused else {
      if refused {
        clients[number] = nil
        Glibc.close(client.descriptor)
      } else {
        clients[number] = client
      }
      return
    }
    clients[number] = nil
    // The switch says what the stream is watched for from here on.
    _ = control(poller, controlModify, client.descriptor, bits: 0, name: number)
    descriptors[number] = client.descriptor
    if !engine.open(guestPort: port, stream: number, messages: client.messages) { close(number) }
  }

  /// The port a client's line asks for: `CONNECT ` and a decimal number
  /// that is a port.
  static func port(inRequest line: [UInt8]) -> UInt32? {
    let word = Array("CONNECT ".utf8)
    guard line.count > word.count, Array(line[..<word.count]) == word else { return nil }
    var value: UInt64 = 0
    for byte in line[word.count...] {
      guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return nil }
      value = value * 10 + UInt64(byte - UInt8(ascii: "0"))
      guard value < 0xffff_ffff else { return nil }
    }
    return UInt32(value)
  }

  // MARK: TvmmVsockStreams

  func connect(port: UInt32, messages: Bool) -> UInt64? {
    guard var name = Self.address("\(directory)/\(port)") else { return nil }
    // A listener of the other kind refuses the socket.
    let kind = messages ? SOCK_SEQPACKET : SOCK_STREAM
    let descriptor = socket(AF_UNIX, Int32(kind.rawValue) | closeOnExec | nonblocking, 0)
    guard descriptor >= 0 else { return nil }
    // A Unix socket connects at once or not at all: a listener whose
    // queue is full refuses the guest as one that is not there does.
    let connected = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Glibc.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
    guard connected else {
      Glibc.close(descriptor)
      return nil
    }
    let number = number(for: descriptor)
    descriptors[number] = descriptor
    return number
  }

  func connection(_ stream: UInt64) -> TvmmVsockConnection {
    descriptors[stream] == nil ? .refused : .connected
  }

  func send(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Int? {
    guard let descriptor = descriptors[stream] else { return nil }
    guard !bytes.isEmpty else { return 0 }
    while true {
      let count = bytes.withUnsafeBytes {
        Glibc.send(descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL | MSG_DONTWAIT))
      }
      if count >= 0 { return count }
      if errno == EAGAIN { return 0 }
      if errno != EINTR { return nil }
    }
  }

  func receive(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive {
    guard let descriptor = descriptors[stream], maximum > 0 else { return .failed }
    while true {
      var count = 0
      let bytes = [UInt8](unsafeUninitializedCapacity: maximum) { buffer, initialized in
        count = recv(descriptor, buffer.baseAddress, maximum, Int32(MSG_DONTWAIT))
        initialized = max(count, 0)
      }
      if count > 0 { return .data(bytes) }
      if count == 0 { return .end }
      if errno == EAGAIN { return .none }
      if errno != EINTR { return .failed }
    }
  }

  func sendMessage(_ stream: UInt64, _ bytes: ArraySlice<UInt8>) -> Bool? {
    guard let descriptor = descriptors[stream] else { return nil }
    while true {
      // A message is taken whole or not at all.
      let count = bytes.withUnsafeBytes {
        Glibc.send(
          descriptor, $0.baseAddress, $0.count, Int32(MSG_NOSIGNAL | MSG_DONTWAIT | MSG_EOR))
      }
      if count >= 0 { return count == bytes.count ? true : nil }
      if errno == EAGAIN { return false }
      if errno != EINTR { return nil }
    }
  }

  func receiveMessage(_ stream: UInt64, maximum: Int) -> TvmmVsockReceive {
    guard let descriptor = descriptors[stream], maximum > 0 else { return .failed }
    while true {
      // With the flag the count is the message's whole length, so one
      // that did not fit is seen.
      var count = 0
      let bytes = [UInt8](unsafeUninitializedCapacity: maximum) { buffer, initialized in
        count = recv(descriptor, buffer.baseAddress, maximum, Int32(MSG_DONTWAIT | MSG_TRUNC))
        initialized = min(max(count, 0), maximum)
      }
      if count > maximum { return .failed }
      if count > 0 { return .data(bytes) }
      if count == 0 { return .end }
      if errno == EAGAIN { return .none }
      if errno != EINTR { return .failed }
    }
  }

  func finish(_ stream: UInt64) {
    if let descriptor = descriptors[stream] { shutdown(descriptor, Int32(SHUT_WR)) }
  }

  func close(_ stream: UInt64) {
    guard let descriptor = descriptors.removeValue(forKey: stream) else { return }
    // Closing takes the descriptor out of the poller.
    Glibc.close(descriptor)
  }

  func watch(_ stream: UInt64, readable: Bool, writable: Bool) {
    guard let descriptor = descriptors[stream] else { return }
    var bits: UInt32 = 0
    if readable { bits |= readyIn | readyPeerClosed }
    if writable { bits |= readyOut }
    if !control(poller, controlModify, descriptor, bits: bits, name: stream), errno == ENOENT {
      // Its first watch, or its first since it hung up: one that hung up
      // is watched again only for something it can still give.
      if bits != 0 || !hungUp(descriptor) {
        _ = control(poller, controlAdd, descriptor, bits: bits, name: stream)
      }
    }
  }

  private func hungUp(_ descriptor: Int32) -> Bool {
    var now = pollfd(fd: descriptor, events: 0, revents: 0)
    return poll(&now, 1, 0) > 0 && now.revents & Int16(POLLHUP | POLLERR) != 0
  }

  func established(_ stream: UInt64, hostPort: UInt32) {
    guard let descriptor = descriptors[stream] else { return }
    // Nothing was written to the client before, so this is taken whole.
    let line = Array("OK \(hostPort)\n".utf8)
    _ = Glibc.send(descriptor, line, line.count, Int32(MSG_NOSIGNAL | MSG_DONTWAIT))
  }
}

/// A virtio-vsock device's link to its socket switch.
final class SocketLink: DeviceHost, VsockHost {
  let engine: TvmmVsockSwitch
  private let ports: SocketPorts
  var device: VirtioVsock?
  /// Queues due a service that is already on its way.
  private var due: [Bool] = [false, false, false]

  init?(
    sockets: HostMachineSockets, memory: GuestRam, lane: Lane,
    deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    guard let ports = SocketPorts(directory: sockets.directory, lane: lane),
      let engine = TvmmVsockSwitch(
        configuration: TvmmVsockConfiguration(guestCid: sockets.guestCid), streams: ports)
    else { return nil }
    self.ports = ports
    self.engine = engine
    super.init(memory: memory, lane: lane, deliver: deliver)
    ports.engine = engine
    engine.onDeliverable = { [unowned self] in self.service(0) }
    engine.onTransmittable = { [unowned self] in self.service(1) }
    engine.onEvent = { [unowned self] in self.service(2) }
    guard ports.start() else { return nil }
  }

  /// Have the device look at a queue again, after the call that found the
  /// reason has returned.
  private func service(_ queue: Int) {
    guard !due[queue] else { return }
    due[queue] = true
    lane.later { [weak self] in
      guard let self else { return }
      self.due[queue] = false
      _ = self.device?.resume(queue: queue)
    }
  }

  /// End the waiting thread. Outside the lane.
  func stop() {
    ports.stop()
    lane.serialized {
      engine.reset()
      device = nil
    }
  }

  func reset() -> Bool {
    engine.reset()
    return true
  }
  func guestAccepted(seqpacket: Bool) { engine.guestTakesMessages = seqpacket }
  func receivePacket(maximumBytes: Int) -> VsockPacketAnswer {
    engine.receivePacket(maximumBytes: maximumBytes)
  }
  func transmitPacket(_ packet: [UInt8]) -> VsockIoAnswer { engine.transmitPacket(packet) }
  func receiveEvent() -> VsockEventAnswer { engine.receiveEvent() }
  func schedule(queue: Int, waiting: Bool) {
    // Waiting is for the switch, which says when it has something.
    guard !waiting, queue >= 0, queue < due.count else { return }
    service(queue)
  }
}
#endif
