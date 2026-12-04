#if os(Linux) && arch(x86_64)
import Glibc
import TVMM

/// A virtio-net device's link to a host TAP interface. The interface is the
/// network administrator's boundary: tvmm attaches the already configured
/// interface (or creates it where its credentials permit) and moves whole
/// Ethernet frames only. It does not invent addresses, routes, firewall
/// rules or a bridge attachment. Transmit checksums the guest left to the
/// device have already been completed by the device model; TCP/IPv4 and
/// TCP/IPv6 large sends are divided into plain frames before they reach the
/// interface.
final class TapLink: DeviceHost, NetHost, @unchecked Sendable {
  var device: VirtioNet?
  private let descriptor: Int32
  private let poller: Int32
  private let wake: Int32
  private var waiter: HostThread?
  /// Lane state.
  private var stopping = false
  private var transmitWaiting: Set<Int> = []
  /// Frames moved out of the kernel ahead of the device. Bounded: the
  /// interface is not watched for more while this is full, so a guest with
  /// no receive buffers never makes the readiness thread spin and host
  /// memory never grows with the wire.
  private var incoming: [[UInt8]] = []
  private var incomingHead = 0
  private var incomingBytes = 0
  private var watchAdded = false
  private var watchBits: UInt32 = 0
  private var closed = false

  private static let tunSetIff = UInt(0x4004_54ca)
  private static let tapNoPi: Int16 = 0x1002  // IFF_TAP | IFF_NO_PI
  private static let getMtu = UInt(0x8913)
  private static let edgeTriggered = UInt32(0x8000_0000)
  private static let inputByteLimit = 1 << 20
  private static let inputFrameLimit = 256

  /// The interface's current MTU, or Ethernet's ordinary one when the host
  /// does not answer. The virtio device never claims a larger frame than
  /// the link can carry.
  static func mtu(interface: String, fallback: UInt64 = 1500) -> UInt64 {
    guard let descriptor = socketDescriptor(), interface.utf8.count < 16 else { return fallback }
    defer { Glibc.close(descriptor) }
    var request = interfaceRequest(interface)
    let answered = request.withUnsafeMutableBytes { raw in
      raw.baseAddress.map { ioctl(descriptor, getMtu, $0) == 0 } ?? false
    }
    guard answered else { return fallback }
    let value = request.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: Int32.self) }
    return value > 0 && value <= 65_535 ? UInt64(value) : fallback
  }

  private static func socketDescriptor() -> Int32? {
    let descriptor = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
    return descriptor >= 0 ? descriptor : nil
  }

  private static func interfaceRequest(_ interface: String) -> [UInt8] {
    var request = [UInt8](repeating: 0, count: 40)
    for (index, byte) in interface.utf8.enumerated() where index < 15 {
      request[index] = byte
    }
    return request
  }

  private static func open(interface: String) -> Int32? {
    guard !interface.isEmpty, interface.utf8.count < 16, !interface.utf8.contains(0) else {
      return nil
    }
    let descriptor = Glibc.open("/dev/net/tun", O_RDWR | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    var request = interfaceRequest(interface)
    _ = request.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: tapNoPi, toByteOffset: 16, as: Int16.self)
    }
    let attached = request.withUnsafeMutableBytes { raw in
      raw.baseAddress.map { ioctl(descriptor, tunSetIff, $0) == 0 } ?? false
    }
    guard attached else {
      Glibc.close(descriptor)
      return nil
    }
    return descriptor
  }

  init?(interface: String, memory: GuestRam, lane: Lane, deliver: @escaping (UInt64, UInt32) -> Bool) {
    guard let tap = Self.open(interface: interface) else { return nil }
    descriptor = tap
    poller = pollerCreate(closeOnExec)
    wake = eventDescriptor(0, closeOnExec | nonblocking)
    guard poller >= 0, wake >= 0 else {
      if poller >= 0 { Glibc.close(poller) }
      if wake >= 0 { Glibc.close(wake) }
      Glibc.close(tap)
      return nil
    }
    super.init(memory: memory, lane: lane, deliver: deliver)
    guard control(poller, controlAdd, wake, bits: readyIn, name: Self.wakeName),
      control(poller, controlAdd, tap, bits: readyIn | edgeTriggered, name: Self.tapName)
    else {
      Glibc.close(poller)
      Glibc.close(wake)
      Glibc.close(tap)
      return nil
    }
    watchAdded = true
    watchBits = readyIn | edgeTriggered
  }

  private static let wakeName: UInt64 = 1
  private static let tapName: UInt64 = 2

  /// Start the readiness thread once the device exists. Outside the lane.
  func start() -> Bool {
    waiter = HostThread { [self] in
      let capacity = 8
      let events = UnsafeMutableRawPointer.allocate(byteCount: capacity * eventBytes, alignment: 8)
      defer { events.deallocate() }
      while true {
        let count = pollerWait(poller, events, Int32(capacity), -1)
        if count < 0, errno != EINTR { return }
        let stop: Bool = lane.serialized {
          guard !stopping else { return true }
          for index in 0..<Int(max(count, 0)) {
            let bits = events.loadUnaligned(fromByteOffset: index * eventBytes, as: UInt32.self)
            let name = events.loadUnaligned(fromByteOffset: index * eventBytes + 4, as: UInt64.self)
            if name == Self.wakeName {
              var value: UInt64 = 0
              _ = Glibc.read(wake, &value, 8)
              continue
            }
            guard name == Self.tapName else { continue }
            if bits & (readyIn | readyHangup | readyPeerClosed) != 0 {
              captureIncoming()
              device?.linkReady()
            }
            if bits & readyOut != 0 {
              let queues = transmitWaiting
              transmitWaiting.removeAll()
              updateWatch()
              for queue in queues { _ = device?.resume(queue: queue) }
            }
          }
          return false
        }
        if stop { return }
      }
    }
    return waiter != nil
  }

  deinit {
    guard !closed else { return }
    Glibc.close(descriptor)
    Glibc.close(poller)
    Glibc.close(wake)
  }

  /// End the readiness thread and the host attachment. Outside the lane.
  func stop() {
    guard !closed else { return }
    lane.serialized { stopping = true }
    nudge()
    waiter?.join()
    waiter = nil
    device = nil
    closed = true
    Glibc.close(descriptor)
    Glibc.close(poller)
    Glibc.close(wake)
  }

  private func nudge() {
    var one: UInt64 = 1
    _ = Glibc.write(wake, &one, 8)
  }

  /// Called on the lane. Output readiness is interesting only while a
  /// transmit queue is retained behind definite backpressure; watching it
  /// always would make the readiness thread spin on a normally writable TAP.
  private func updateWatch() {
    var bits = edgeTriggered
    if incomingBytes < Self.inputByteLimit && incoming.count - incomingHead < Self.inputFrameLimit {
      bits |= readyIn
    }
    if !transmitWaiting.isEmpty { bits |= readyOut }
    guard watchAdded, bits != watchBits else { return }
    if control(poller, controlModify, descriptor, bits: bits, name: Self.tapName)
      || control(poller, controlAdd, descriptor, bits: bits, name: Self.tapName)
    {
      watchAdded = true
      watchBits = bits
    } else {
      watchAdded = false
    }
  }

  func reset() -> Bool {
    // Reset cancels the device's retained transfers; frames already moved
    // out of the kernel for them are not delivered to the reset device.
    incoming.removeAll(keepingCapacity: false)
    incomingHead = 0
    incomingBytes = 0
    transmitWaiting.removeAll()
    updateWatch()
    return true
  }

  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    _ = memory.write(address, contents)
  }

  /// One raw frame, nil when none is ready. Read with room for the largest
  /// Ethernet frame the interface can hand up so an oversized frame is
  /// discarded whole rather than truncated into something the device might
  /// mistake for a valid frame.
  private func readRaw() -> [UInt8]? {
    withUnsafeTemporaryAllocation(of: UInt8.self, byteCount: 65_535, alignment: 1) { buffer in
      while true {
        let count = Glibc.read(descriptor, buffer.baseAddress, buffer.count)
        if count > 0 { return Array(buffer[..<count]) }
        if errno == EAGAIN { return nil }
        if errno != EINTR { return nil }
      }
    }
  }

  /// Move what the kernel already has into the bounded lane queue. Reading
  /// here, before the device asks, is what lets the TAP descriptor use
  /// edge-triggered readiness without depending on the guest kicking an
  /// empty receive ring again.
  private func captureIncoming() {
    while incomingBytes < Self.inputByteLimit,
      incoming.count - incomingHead < Self.inputFrameLimit,
      let frame = readRaw()
    {
      incoming.append(frame)
      incomingBytes += frame.count
    }
    updateWatch()
  }

  private func popIncoming() -> [UInt8]? {
    guard incomingHead < incoming.count else { return nil }
    let frame = incoming[incomingHead]
    incomingHead += 1
    incomingBytes -= frame.count
    if incomingHead == incoming.count {
      incoming.removeAll(keepingCapacity: true)
      incomingHead = 0
    } else if incomingHead >= 64 {
      incoming.removeFirst(incomingHead)
      incomingHead = 0
    }
    updateWatch()
    return frame
  }

  /// Give the link the packet's whole frames. A full TAP queue is definite
  /// pre-transfer backpressure only before the first frame of the packet is
  /// accepted; after that the rest may be dropped because virtio TX has no
  /// completion status and the transport above TCP retransmits as on any
  /// congested Ethernet link.
  func transmit(_ packet: NetTxPacket) -> NetIoAnswer {
    guard let frames = packet.plainFrames() else { return .completed }
    var accepted = false
    for frame in frames {
      let written = frame.withUnsafeBytes {
        Glibc.write(descriptor, $0.baseAddress, $0.count)
      }
      if written == frame.count {
        accepted = true
        continue
      }
      if written < 0, errno == EAGAIN, !accepted { return .wait }
      // TAP writes are atomic frame writes; a partial or failed frame is a
      // dropped frame after ownership has moved, never a partial retry.
      return .completed
    }
    return .completed
  }

  func receiveFrame(maximumBytes: Int) -> NetFrameAnswer {
    while true {
      let frame: [UInt8]?
      if let buffered = popIncoming() {
        frame = buffered
      } else {
        frame = readRaw()
      }
      guard let frame else { return .wait }
      // A frame larger than the device's MTU is discarded whole, as the
      // wire's noise would be; the frame behind it is still in order.
      guard frame.count <= maximumBytes else { continue }
      return .frame(frame)
    }
  }

  func schedule(queue: Int, waiting: Bool) {
    if waiting {
      // Odd queues are transmit queues. Queue zero here is the device's
      // receive-turn marker, which readiness already covers.
      if queue % 2 == 1 {
        transmitWaiting.insert(queue)
        updateWatch()
      }
      return
    }
    lane.later { [weak self] in _ = self?.device?.resume(queue: queue) }
  }
}

/// The machine's network links, whatever host attachment they use.
protocol NetworkDeviceLink: NetHost {
  var device: VirtioNet? { get set }
  func stop()
}

extension NatLink: NetworkDeviceLink {}
extension TapLink: NetworkDeviceLink {}
#endif
