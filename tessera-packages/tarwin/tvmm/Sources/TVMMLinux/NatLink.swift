#if os(Linux) && arch(x86_64)
import Glibc
import TVMM

// The host side of a guest's NAT attachment (§24.3, VM-048): the sockets
// the NAT engine asks for, one thread that waits for all of them, and the
// link the virtio-net device sends to and receives from.

// epoll(7) and eventfd(2), which Glibc's module does not declare; the
// socket switch's streams (SocketPorts.swift) wait with them too. An event
// is twelve packed bytes on x86-64: the ready bits, then the name given
// when the descriptor was added.
@_silgen_name("epoll_create1") func pollerCreate(_ flags: Int32) -> Int32
@_silgen_name("epoll_ctl")
func pollerControl(
  _ poller: Int32, _ operation: Int32, _ descriptor: Int32, _ event: UnsafeRawPointer?
) -> Int32
@_silgen_name("epoll_wait")
func pollerWait(
  _ poller: Int32, _ events: UnsafeMutableRawPointer, _ count: Int32, _ timeout: Int32
) -> Int32
@_silgen_name("eventfd") func eventDescriptor(_ initial: UInt32, _ flags: Int32) -> Int32

let eventBytes = 12
let closeOnExec: Int32 = 0o2000000
let nonblocking: Int32 = 0o4000
let readyIn: UInt32 = 0x001, readyOut: UInt32 = 0x004, readyError: UInt32 = 0x008,
  readyHangup: UInt32 = 0x010, readyPeerClosed: UInt32 = 0x2000
let controlAdd: Int32 = 1, controlDelete: Int32 = 2, controlModify: Int32 = 3

func control(
  _ poller: Int32, _ operation: Int32, _ descriptor: Int32, bits: UInt32, name: UInt64
) -> Bool {
  withUnsafeTemporaryAllocation(byteCount: eventBytes, alignment: 4) { event in
    event.storeBytes(of: bits, toByteOffset: 0, as: UInt32.self)
    event.storeBytes(of: name, toByteOffset: 4, as: UInt64.self)
    return pollerControl(poller, operation, descriptor, event.baseAddress) == 0
  }
}

/// The NAT engine's sockets on Linux. Every method is called on the
/// machine lane, except the waiting thread's own loop.
final class NatSockets: TvmmNatSockets, @unchecked Sendable {
  private let lane: Lane
  private let poller: Int32
  private let wake: Int32
  private var descriptors: [UInt64: Int32] = [:]
  private var nextNumber: UInt64 = 2
  private var waiter: HostThread?
  private var stopping = false
  private var timed = false
  weak var engine: TvmmNat?

  /// The waker's name among the sockets.
  private static let wakeNumber: UInt64 = 1
  private static let tickMilliseconds: Int32 = 200

  init?(lane: Lane) {
    self.lane = lane
    poller = pollerCreate(closeOnExec)
    wake = eventDescriptor(0, closeOnExec | nonblocking)
    guard poller >= 0, wake >= 0 else {
      if poller >= 0 { Glibc.close(poller) }
      if wake >= 0 { Glibc.close(wake) }
      return nil
    }
    guard control(poller, controlAdd, wake, bits: readyIn, name: Self.wakeNumber) else {
      Glibc.close(poller)
      Glibc.close(wake)
      return nil
    }
  }

  deinit {
    for descriptor in descriptors.values { Glibc.close(descriptor) }
    Glibc.close(poller)
    Glibc.close(wake)
  }

  /// Start the thread that tells the engine which sockets are ready.
  func start() -> Bool {
    waiter = HostThread { [self] in
      let capacity = 64
      let events = UnsafeMutableRawPointer.allocate(
        byteCount: capacity * eventBytes, alignment: 8)
      defer { events.deallocate() }
      while true {
        let timeout: Int32 = lane.serialized { timed ? Self.tickMilliseconds : -1 }
        let count = pollerWait(poller, events, Int32(capacity), timeout)
        if count < 0, errno != EINTR { return }
        let stop: Bool = lane.serialized {
          guard !stopping else { return true }
          guard let engine else { return true }
          for index in 0..<Int(max(count, 0)) {
            let bits = events.loadUnaligned(fromByteOffset: index * eventBytes, as: UInt32.self)
            let number = events.loadUnaligned(
              fromByteOffset: index * eventBytes + 4, as: UInt64.self)
            if number == Self.wakeNumber {
              var value: UInt64 = 0
              _ = read(wake, &value, 8)
              continue
            }
            // A socket closed since the wait returned is no longer known.
            guard descriptors[number] != nil else { continue }
            engine.socketReady(
              number, readable: bits & (readyIn | readyPeerClosed) != 0,
              writable: bits & readyOut != 0, failed: bits & (readyError | readyHangup) != 0)
            // A hung-up socket is ready for as long as it lives. The engine
            // has heard; it asks again through `watch` when it wants more.
            // Only one that is hung up now: what the wait saw may be older
            // than what the lane has done to the socket since.
            if bits & readyHangup != 0, let descriptor = descriptors[number] {
              var now = pollfd(fd: descriptor, events: 0, revents: 0)
              if poll(&now, 1, 0) > 0, now.revents & Int16(POLLHUP) != 0 {
                _ = pollerControl(poller, controlDelete, descriptor, nil)
              }
            }
          }
          engine.tick()
          timed = engine.hasDeadline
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
    nudge()
    waiter?.join()
    waiter = nil
  }

  private func nudge() {
    var one: UInt64 = 1
    _ = write(wake, &one, 8)
  }

  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func deadlineArmed() {
    timed = true
    nudge()
  }

  /// A socket by its number. It joins the poller at its first `watch`: a
  /// stream socket that has not begun to connect reads as hung up.
  private func adopt(_ descriptor: Int32) -> UInt64? {
    let flags = fcntl(descriptor, F_GETFL)
    guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0,
      fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0
    else {
      Glibc.close(descriptor)
      return nil
    }
    descriptors[nextNumber] = descriptor
    nextNumber += 1
    return nextNumber - 1
  }

  private func address(_ address: UInt32, _ port: UInt16) -> sockaddr_in {
    var name = sockaddr_in()
    name.sin_family = sa_family_t(AF_INET)
    name.sin_port = port.bigEndian
    name.sin_addr.s_addr = address.bigEndian
    return name
  }

  func connect(address: UInt32, port: UInt16) -> UInt64? {
    let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    guard descriptor >= 0, let number = adopt(descriptor) else { return nil }
    // The guest's own TCP decides what a segment is; nothing waits here.
    var on: Int32 = 1
    setsockopt(descriptor, Int32(IPPROTO_TCP), TCP_NODELAY, &on, 4)
    var name = self.address(address, port)
    let result = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Glibc.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    if result != 0, errno != EINPROGRESS, errno != EINTR {
      // Refused at once: the engine hears it from `connection`.
      refused.insert(number)
    }
    return number
  }
  private var refused: Set<UInt64> = []

  func connection(_ socket: UInt64) -> TvmmNatConnection {
    guard let descriptor = descriptors[socket], !refused.contains(socket) else { return .refused }
    var wait = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
    guard poll(&wait, 1, 0) > 0 else { return .pending }
    var error: Int32 = 0
    var length = socklen_t(4)
    guard getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &error, &length) == 0, error == 0 else {
      return .refused
    }
    return wait.revents & Int16(POLLOUT) != 0 ? .connected : .pending
  }

  func send(_ socket: UInt64, _ bytes: ArraySlice<UInt8>) -> Int? {
    guard let descriptor = descriptors[socket] else { return nil }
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

  func receive(_ socket: UInt64, maximum: Int) -> TvmmNatReceive {
    guard let descriptor = descriptors[socket] else { return .failed }
    let capacity = min(maximum, 1 << 16)
    while true {
      var count = 0
      let bytes = [UInt8](unsafeUninitializedCapacity: capacity) { buffer, initialized in
        count = recv(descriptor, buffer.baseAddress, capacity, Int32(MSG_DONTWAIT))
        initialized = max(count, 0)
      }
      if count > 0 { return .data(bytes) }
      if count == 0 { return .end }
      if errno == EAGAIN { return .none }
      if errno != EINTR { return .failed }
    }
  }

  func finish(_ socket: UInt64) {
    if let descriptor = descriptors[socket] { shutdown(descriptor, Int32(SHUT_WR)) }
  }

  func close(_ socket: UInt64) {
    refused.remove(socket)
    guard let descriptor = descriptors.removeValue(forKey: socket) else { return }
    // Closing takes the descriptor out of the poller.
    Glibc.close(descriptor)
  }

  func watch(_ socket: UInt64, readable: Bool, writable: Bool) {
    guard let descriptor = descriptors[socket] else { return }
    var bits: UInt32 = 0
    if readable { bits |= readyIn | readyPeerClosed }
    if writable { bits |= readyOut }
    if !control(poller, controlModify, descriptor, bits: bits, name: socket), errno == ENOENT,
      bits != 0
    {
      // Its first watch, or its first since it hung up.
      _ = control(poller, controlAdd, descriptor, bits: bits, name: socket)
    }
  }

  func open(_ kind: TvmmNatDatagramKind) -> UInt64? {
    let descriptor = socket(
      AF_INET, Int32(SOCK_DGRAM.rawValue), kind == .udp ? 0 : Int32(IPPROTO_ICMP))
    guard descriptor >= 0 else { return nil }
    return adopt(descriptor)
  }

  func send(_ socket: UInt64, to address: UInt32, port: UInt16, _ bytes: [UInt8]) -> Bool {
    guard let descriptor = descriptors[socket] else { return false }
    var name = self.address(address, port)
    let sent = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        sendto(
          descriptor, bytes, bytes.count, Int32(MSG_NOSIGNAL | MSG_DONTWAIT), $0,
          socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    return sent == bytes.count
  }

  func receiveDatagram(_ socket: UInt64) -> (address: UInt32, port: UInt16, bytes: [UInt8])? {
    guard let descriptor = descriptors[socket] else { return nil }
    var name = sockaddr_in()
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    var count = 0
    let bytes = [UInt8](unsafeUninitializedCapacity: 1 << 16) { buffer, initialized in
      count = withUnsafeMutablePointer(to: &name) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          recvfrom(descriptor, buffer.baseAddress, buffer.count, Int32(MSG_DONTWAIT), $0, &length)
        }
      }
      initialized = max(count, 0)
    }
    guard count >= 0 else { return nil }
    return (UInt32(bigEndian: name.sin_addr.s_addr), UInt16(bigEndian: name.sin_port), bytes)
  }

  // MARK: IPv6 (Nat6.swift)

  /// An IPv6 socket address. The sixteen address bytes go in whole
  /// because Glibc's `in6_addr` union is not reachably typed in Swift.
  private func address6(_ address: Nat6Address, _ port: UInt16) -> sockaddr_in6 {
    var name = sockaddr_in6()
    name.sin6_family = sa_family_t(AF_INET6)
    name.sin6_port = port.bigEndian
    withUnsafeMutableBytes(of: &name.sin6_addr) { target in
      target.copyBytes(from: address.bytes)
    }
    return name
  }

  func connect6(address: Nat6Address, port: UInt16) -> UInt64? {
    let descriptor = socket(AF_INET6, Int32(SOCK_STREAM.rawValue), 0)
    guard descriptor >= 0, let number = adopt(descriptor) else { return nil }
    var on: Int32 = 1
    setsockopt(descriptor, Int32(IPPROTO_TCP), TCP_NODELAY, &on, 4)
    var name = self.address6(address, port)
    let result = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Glibc.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    if result != 0, errno != EINPROGRESS, errno != EINTR {
      refused.insert(number)
    }
    return number
  }

  func open6(_ kind: TvmmNatDatagramKind) -> UInt64? {
    let descriptor = socket(
      AF_INET6, Int32(SOCK_DGRAM.rawValue), kind == .udp ? 0 : Int32(IPPROTO_ICMPV6))
    guard descriptor >= 0 else { return nil }
    return adopt(descriptor)
  }

  func send6(_ socket: UInt64, to address: Nat6Address, port: UInt16, _ bytes: [UInt8]) -> Bool {
    guard let descriptor = descriptors[socket] else { return false }
    var name = self.address6(address, port)
    let sent = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        sendto(
          descriptor, bytes, bytes.count, Int32(MSG_NOSIGNAL | MSG_DONTWAIT), $0,
          socklen_t(MemoryLayout<sockaddr_in6>.size))
      }
    }
    return sent == bytes.count
  }

  func receiveDatagram6(_ socket: UInt64) -> (address: Nat6Address, port: UInt16, bytes: [UInt8])? {
    guard let descriptor = descriptors[socket] else { return nil }
    var name = sockaddr_in6()
    var length = socklen_t(MemoryLayout<sockaddr_in6>.size)
    var count = 0
    let bytes = [UInt8](unsafeUninitializedCapacity: 1 << 16) { buffer, initialized in
      count = withUnsafeMutablePointer(to: &name) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          recvfrom(descriptor, buffer.baseAddress, buffer.count, Int32(MSG_DONTWAIT), $0, &length)
        }
      }
      initialized = max(count, 0)
    }
    guard count >= 0 else { return nil }
    let addressBytes = withUnsafeBytes(of: name.sin6_addr) { Array($0) }
    guard let address = Nat6Address(addressBytes[...]) else { return nil }
    return (address, UInt16(bigEndian: name.sin6_port), bytes)
  }
}

/// A virtio-net device's link into the NAT engine.
final class NatLink: DeviceHost, NetHost {
  let engine: TvmmNat
  private let sockets: NatSockets
  var device: VirtioNet?

  init?(
    configuration: TvmmNatConfiguration, memory: GuestRam, lane: Lane,
    deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    guard let sockets = NatSockets(lane: lane),
      let engine = TvmmNat(configuration: configuration, sockets: sockets)
    else { return nil }
    self.sockets = sockets
    self.engine = engine
    super.init(memory: memory, lane: lane, deliver: deliver)
    sockets.engine = engine
    // A frame for a guest that has posted buffers and is not looking.
    engine.onDeliverable = { [unowned self] in
      self.lane.later { [weak self] in self?.device?.linkReady() }
    }
    guard sockets.start() else { return nil }
  }

  /// End the waiting thread. Outside the lane.
  func stop() {
    sockets.stop()
    device = nil
  }

  func reset() -> Bool {
    engine.reset()
    return true
  }
  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    _ = memory.write(address, contents)
  }
  func transmit(_ packet: NetTxPacket) -> NetIoAnswer {
    engine.transmit(packet)
    return .completed
  }
  func receiveFrame(maximumBytes: Int) -> NetFrameAnswer {
    engine.receiveFrame(maximumBytes: maximumBytes).map { .frame($0) } ?? .wait
  }
  func receivePacket(_ offer: NetRxOffer) -> NetPacketAnswer {
    engine.receivePacket(offer).map { .packet($0) } ?? .wait
  }
  func schedule(queue: Int, waiting: Bool) {
    // Waiting is for a frame: the engine says when it has one.
    guard !waiting else { return }
    lane.later { [self] in _ = device?.resume(queue: queue) }
  }
}

/// The host's first IPv4 name server, from the resolver's configuration.
func hostResolver() -> UInt32? {
  guard let file = fopen("/etc/resolv.conf", "r") else { return nil }
  defer { fclose(file) }
  var line = [CChar](repeating: 0, count: 512)
  while fgets(&line, Int32(line.count), file) != nil {
    let text = String(decoding: line.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
    guard words.count >= 2, words[0] == "nameserver" else { continue }
    var address = in_addr()
    if inet_pton(AF_INET, String(words[1]), &address) == 1 {
      return UInt32(bigEndian: address.s_addr)
    }
  }
  return nil
}
#endif
