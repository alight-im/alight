#if os(Linux) && arch(x86_64)
import Glibc
import TVMM

// The host side of a machine's virtio-input devices on a Linux host
// (§24.3, VM-062). The machine's input comes from one place, its input
// router: on Tessera that is MosaicDisplay, routing what happens on the
// VM's surfaces; here it is whichever program connects to the machine's
// input socket.
//
//   The socket is a Unix seqpacket socket tvmm listens on at the
//   configuration's path, for one router at a time (a second connection
//   is closed at once). Each message the router sends is one update for
//   one device (`TvmmInputMessage`): events the device said it has, ended
//   by the report event. A message that is not one ends the connection.
//
//   An update reaches the guest whole and in order. A device whose driver
//   has not started takes none, as a device nobody listens to; one whose
//   driver is behind holds what it was sent, and when it holds all it can
//   the router's next message waits in the socket.
//
//   What the guest's driver sets on a device (a keyboard's lights) is
//   sent to the router as a message of that device, and a router that
//   connects is told which lights are on.

/// A machine's input devices and where their input comes from.
public struct HostMachineInput: Sendable {
  /// The path of the socket the machine's input router connects to.
  public var path: String
  /// The devices the guest has, each kind at most once.
  public var devices: [TvmmInputKind] = TvmmInputKind.allCases

  public init(path: String) { self.path = path }
}

/// One input device's host. Everything is called on the machine lane.
final class InputPort: DeviceHost, InputHost, @unchecked Sendable {
  let kind: TvmmInputKind
  private(set) var queue: TvmmInputQueue
  var device: VirtioInput?
  /// Whether the guest's driver takes events.
  private(set) var live = false
  /// The lights the driver has set, by code.
  private(set) var lights: UInt16 = 0
  weak var router: InputRouter?

  init?(
    kind: TvmmInputKind, memory: GuestRam, lane: Lane,
    deliver: @escaping (UInt64, UInt32) -> Bool
  ) {
    guard let queue = TvmmInputQueue(description: kind.description) else { return nil }
    self.kind = kind
    self.queue = queue
    super.init(memory: memory, lane: lane, deliver: deliver)
  }

  override func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    if queue == 0 { live = true }
    return true
  }

  func reset() -> Bool {
    live = false
    queue.removeAll()
    if lights != 0 {
      // The device is as it was made: its lights are off.
      lights = 0
      router?.tell(self)
    }
    lane.wakeAll()
    return true
  }

  /// Queue one update of the router's. False when the device holds all it
  /// can; an update for a device without a driver is taken and dropped.
  func take(_ update: [VirtioInputEvent]) -> Bool {
    guard live else { return true }
    guard queue.admit(update) == .queued else { return false }
    _ = device?.resume(queue: 0)
    return true
  }

  func drainInputEvents(limit: Int) -> [VirtioInputEvent] {
    let waited = !queue.hasRoom
    let events = queue.drain(limit: limit)
    if waited, queue.hasRoom { lane.wakeAll() }
    return events
  }

  func acceptStatus(_ events: [VirtioInputEvent]) -> Bool {
    for event in events where event.type == TvmmInputCode.led && event.code < 16 {
      if event.value != 0 {
        lights |= 1 << event.code
      } else {
        lights &= ~(1 << event.code)
      }
    }
    router?.send(kind, events)
    return true
  }

  /// The lights as events: every light the device has, on or off.
  var lightEvents: [VirtioInputEvent] {
    guard let bits = kind.description.eventBits[UInt8(TvmmInputCode.led)] else { return [] }
    return (0..<16).compactMap { code in
      bits[code >> 3] & (1 << UInt8(code & 7)) == 0
        ? nil
        : VirtioInputEvent(
          type: TvmmInputCode.led, code: UInt16(code), value: UInt32((lights >> code) & 1))
    }
  }

  func schedule(queue: Int, waiting: Bool) {
    // Waiting for input: the router's next update resumes the queue.
    guard !waiting else { return }
    lane.later { [weak self] in _ = self?.device?.resume(queue: queue) }
  }

  func stoppedInput() -> [UInt8] {
    [UInt8(lights & 255), UInt8(lights >> 8)] + queue.encodeState()
  }

  func restoreInput(_ bytes: [UInt8]) -> Bool {
    guard bytes.count >= 2, queue.restoreState(Array(bytes[2...])) else { return false }
    lights = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    return true
  }
}

/// The machine's input socket and the thread that reads its router.
final class InputRouter: @unchecked Sendable {
  private let lane: Lane
  private let path: String
  private let ports: [InputPort]
  private let listener: Int32
  private var stopPipe: (read: Int32, write: Int32) = (-1, -1)
  private var reader: HostThread?
  // On the lane.
  private var connection: Int32 = -1
  private var stopping = false
  /// A message about lights did not fit the socket: the router is told
  /// again, of every device, when it is next heard from.
  private var behind = false

  init?(path: String, lane: Lane, ports: [InputPort]) {
    self.lane = lane
    self.path = path
    self.ports = ports
    var name = sockaddr_un()
    name.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard !bytes.isEmpty, bytes.count < MemoryLayout.size(ofValue: name.sun_path) else {
      return nil
    }
    withUnsafeMutableBytes(of: &name.sun_path) { $0.copyBytes(from: bytes) }
    listener = socket(AF_UNIX, Int32(SOCK_SEQPACKET.rawValue) | closeOnExec | nonblocking, 0)
    guard listener >= 0 else { return nil }
    // A socket left by a machine that ended without cleaning up.
    unlink(path)
    let bound = withUnsafePointer(to: &name) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
      }
    }
    var ends: [Int32] = [-1, -1]
    guard bound, listen(listener, 4) == 0, pipe(&ends) == 0 else {
      if bound { unlink(path) }
      close(listener)
      return nil
    }
    stopPipe = (ends[0], ends[1])
    for port in ports { port.router = self }
  }

  /// Send the router what the guest set on a device. On the lane.
  func send(_ kind: TvmmInputKind, _ events: [VirtioInputEvent]) {
    guard connection >= 0, !events.isEmpty else { return }
    let message = TvmmInputMessage.encode(kind, events)
    let sent = Glibc.send(
      connection, message, message.count, Int32(MSG_NOSIGNAL | MSG_DONTWAIT))
    if sent < 0, errno == EAGAIN || errno == EWOULDBLOCK { behind = true }
  }

  /// Tell the router which of a device's lights are on. On the lane.
  func tell(_ port: InputPort) { send(port.kind, port.lightEvents) }

  private func catchUp() {
    guard behind else { return }
    behind = false
    for port in ports { tell(port) }
  }

  private func drop() {
    let descriptor: Int32 = lane.serialized {
      defer { connection = -1 }
      behind = false
      return connection
    }
    if descriptor >= 0 { close(descriptor) }
  }

  /// Start the thread that hears the router.
  func start() -> Bool {
    let stop = stopPipe.read
    reader = HostThread { [self] in
      var buffer = [UInt8](repeating: 0, count: TvmmInputMessage.limit + 8)
      var heard: Int32 = -1
      while true {
        var waits = [
          pollfd(fd: stop, events: Int16(POLLIN), revents: 0),
          pollfd(fd: listener, events: Int16(POLLIN), revents: 0),
          pollfd(fd: heard, events: Int16(POLLIN), revents: 0),
        ]
        let ready = poll(&waits, nfds_t(heard >= 0 ? 3 : 2), -1)
        if ready < 0, errno == EINTR { continue }
        guard ready > 0, waits[0].revents == 0 else { break }
        if waits[1].revents != 0 {
          let made = accept(listener, nil, nil)
          if made >= 0, heard >= 0 {
            close(made)  // the machine has its router
          } else if made >= 0 {
            _ = fcntl(made, F_SETFD, FD_CLOEXEC)
            heard = made
            lane.serialized {
              connection = made
              for port in ports where port.lights != 0 { tell(port) }
            }
          }
        }
        guard heard >= 0, waits[2].revents != 0 else { continue }
        let count = recv(heard, &buffer, buffer.count, Int32(MSG_DONTWAIT))
        if count < 0, errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK { continue }
        var kept = false
        if count > 0, let message = TvmmInputMessage.decode(Array(buffer[..<count])),
          let port = ports.first(where: { $0.kind == message.kind }),
          port.queue.admits(message.events)
        {
          kept = lane.serialized {
            catchUp()
            while !stopping, !port.take(message.events) { lane.sleep() }
            return !stopping
          }
        }
        if !kept {
          drop()
          heard = -1
        }
      }
      drop()
    }
    return reader != nil
  }

  /// End the reader thread and the socket. Outside the lane.
  func stop() {
    lane.serialized {
      stopping = true
      lane.wakeAll()
    }
    if let reader {
      var byte: UInt8 = 0
      _ = write(stopPipe.write, &byte, 1)
      reader.join()
      self.reader = nil
    }
    drop()
    for port in ports {
      port.router = nil
      port.device = nil
    }
    unlink(path)
    close(listener)
    close(stopPipe.read)
    close(stopPipe.write)
  }
}
#endif
