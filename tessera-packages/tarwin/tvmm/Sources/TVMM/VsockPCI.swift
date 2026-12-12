// Virtio 1.3 §5.10 socket device over the modern PCI transport. The device
// is a packet-boundary-preserving transport between one guest CID and its
// grant-scoped host socket switch. Stream support is architectural; the
// seqpacket feature is offered when the machine profile enables it, and packet
// types are carried unchanged. The host switch owns connection state and credit
// policy; the device validates the wire envelope, prevents source-CID spoofing
// and never consumes or publishes a descriptor across atomic host backpressure.
// A refused transmit is pre-transfer ownership, so its exact packet bytes are
// retained rather than reinterpreted from memory the driver still owns.
public enum VsockIoAnswer: Equatable {
  case completed, wait
}
public enum VsockPacketAnswer: Equatable {
  case packet([UInt8]), wait
}
public enum VsockEventAnswer: Equatable {
  case event(UInt32), wait
}

public struct VirtioVsock {
  public let function: VirtioPCIFunction
  public let guestCid: UInt64
  private let backend: VsockBackend

  public static let headerLength: UInt64 = 44
  public static let queueCount = 3
  public static let transportResetEvent: UInt32 = 0

  public init?(
    queueSize: UInt16, vectors: UInt16, guestCid: UInt64, seqpacket: Bool,
    host: any VsockHost
  ) {
    // Virtio reserves CIDs zero and one, two for the host, 0xffffffff and
    // all values with nonzero upper 32 bits. The guest therefore receives a
    // nonzero-upper-free 31-bit identity in the read-only configuration.
    guard guestCid >= 3, guestCid < 0xffff_ffff else { return nil }
    let backend = VsockBackend(host, guestCid: guestCid)
    guard
      let function = VirtioPCIFunction(
        device: 19, classCode: 0xff0000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
          | (seqpacket ? (1 << 1) : 0),
        queues: Array(repeating: queueSize, count: Self.queueCount),
        vectors: vectors, configLength: 8, backend: backend)
    else { return nil }
    self.guestCid = guestCid
    self.backend = backend
    self.function = function
    backend.function = function
  }

  /// Retry one queue after host readiness. Called on the serialized VM device
  /// loop; `.wait` never consumes the guest's descriptor head.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue),
      function.common.queues[queue].enabled
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  private static func checked(_ segments: [Segment], writable: Bool) -> UInt64? {
    guard !segments.isEmpty, segments.count <= 128 else { return nil }
    var total: UInt64 = 0
    for span in segments {
      guard span.writable == writable,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address,
        span.length <= DeviceIoLimit.bytes - total
      else { return nil }
      total += span.length
    }
    return total
  }

  private static func littleEndian(_ bytes: [UInt8], _ offset: Int, _ width: Int) -> UInt64 {
    vword(bytes, offset, width)
  }

  private static func validEndpointCid(_ cid: UInt64) -> Bool {
    cid == 2 || (cid >= 3 && cid < 0xffff_ffff)
  }

  /// Validate the fixed virtio-vsock envelope and the parts of its operation
  /// encoding that are independent of connection state. Payload length and
  /// type are exact so a host switch never receives a truncated or overlong
  /// packet; connection credit and shutdown ordering remain in the endpoint
  /// state machine (`GuestSocket`) where sequence numbers can be judged.
  static func validPacket(
    _ packet: [UInt8], guestCid: UInt64, transmittedByGuest: Bool, seqpacketAccepted: Bool
  ) -> Bool {
    guard packet.count >= Int(headerLength), UInt64(packet.count) <= DeviceIoLimit.bytes else {
      return false
    }
    let source = littleEndian(packet, 0, 8)
    let destination = littleEndian(packet, 8, 8)
    let length = littleEndian(packet, 24, 4)
    let type = littleEndian(packet, 28, 2)
    let operation = littleEndian(packet, 30, 2)
    let flags = littleEndian(packet, 32, 4)
    guard length == UInt64(packet.count - Int(headerLength)),
      validEndpointCid(destination), validEndpointCid(source),
      (1...7).contains(operation)
    else { return false }
    if transmittedByGuest {
      guard source == guestCid, destination != guestCid else { return false }
    } else {
      guard destination == guestCid, source != guestCid else { return false }
    }

    switch type {
    case 1:
      // Stream support is baseline. Stream RW packets have no packet flags.
      guard operation != 5 || flags == 0 else { return false }
    case 2:
      guard seqpacketAccepted else { return false }
      // SEQ_EOM and SEQ_EOR are the only defined RW flags.
      guard operation != 5 || flags <= 3 else { return false }
    default:
      return false
    }

    switch operation {
    case 1, 2, 3, 6, 7:
      return length == 0 && flags == 0
    case 4:
      return length == 0 && flags != 0 && flags <= 3
    case 5:
      return type != 1 || flags == 0
    default:
      return false
    }
  }

  private static func receive(
    segments: [Segment], host: any VsockHost, guestCid: UInt64, seqpacketAccepted: Bool
  ) -> QueueTransfer {
    guard let capacity = checked(segments, writable: true), capacity >= headerLength else {
      return .invalid
    }
    return host.withPinnedPayload(segments) {
      switch host.receivePacket(maximumBytes: Int(capacity)) {
      case .wait: return .waitForHost
      case .packet(let packet):
        guard UInt64(packet.count) <= capacity,
          validPacket(
            packet, guestCid: guestCid, transmittedByGuest: false,
            seqpacketAccepted: seqpacketAccepted),
          scatterDeviceReply(segments, packet, host.writeByte)
        else { return .invalid }
        return .complete(UInt64(packet.count))
      }
    }
  }

  private static func transmit(
    segments: [Segment], host: any VsockHost, guestCid: UInt64, seqpacketAccepted: Bool,
    packetOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    guard let total = checked(segments, writable: false), total >= headerLength else {
      return .invalid
    }
    return host.withPinnedPayload(segments) {
      let packet: [UInt8]
      if let packetOverride {
        guard UInt64(packetOverride.count) == total else { return .invalid }
        packet = packetOverride
      } else {
        guard let gathered = gatherDeviceRequest(segments, host.readByte),
          UInt64(gathered.count) == total
        else { return .invalid }
        packet = gathered
        snapshot?(gathered)
      }
      guard
        validPacket(
          packet, guestCid: guestCid, transmittedByGuest: true,
          seqpacketAccepted: seqpacketAccepted)
      else { return .invalid }
      switch host.transmitPacket(packet) {
      case .wait: return .waitForHost
      case .completed: return .complete(0)
      }
    }
  }

  private static func event(segments: [Segment], host: any VsockHost) -> QueueTransfer {
    guard let capacity = checked(segments, writable: true), capacity >= 4 else { return .invalid }
    return host.withPinnedPayload(segments) {
      switch host.receiveEvent() {
      case .wait: return .waitForHost
      case .event(let identifier):
        // The transport-reset event is the only event in the virtio 1.3
        // socket contract. Unknown host evidence is a device error, never a
        // guest-visible extension invented by the VMM.
        guard identifier == transportResetEvent else { return .invalid }
        let bytes = [
          UInt8(identifier & 0xff), UInt8((identifier >> 8) & 0xff),
          UInt8((identifier >> 16) & 0xff), UInt8((identifier >> 24) & 0xff),
        ]
        guard scatterDeviceReply(segments, bytes, host.writeByte) else { return .invalid }
        return .complete(4)
      }
    }
  }

  /// Validate and execute one RX (0), TX (1) or event (2) descriptor chain.
  /// RX/event chains are entirely device-writable and TX entirely
  /// driver-readable; each queue retains its head independently when the host
  /// cannot atomically accept or supply a complete unit.
  static func transfer(
    segments: [Segment], queue: Int, host: any VsockHost, guestCid: UInt64,
    seqpacketAccepted: Bool, packetOverride: [UInt8]? = nil,
    snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    switch queue {
    case 0:
      return receive(
        segments: segments, host: host, guestCid: guestCid,
        seqpacketAccepted: seqpacketAccepted)
    case 1:
      return transmit(
        segments: segments, host: host, guestCid: guestCid,
        seqpacketAccepted: seqpacketAccepted, packetOverride: packetOverride,
        snapshot: snapshot)
    case 2:
      return event(segments: segments, host: host)
    default:
      return .invalid
    }
  }
}

/// One VM's pinned RAM and grant-scoped virtual socket switch. All host calls
/// are nonblocking. `receivePacket` returns at most one complete wire packet
/// no larger than the supplied capacity; `transmitPacket` accepts the entire
/// packet or none of it. `schedule` runs on the serialized VM device loop and
/// arms level-triggered readiness while a queue waits.
public protocol VsockHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  /// What the guest accepted of the offered features changed (a reset
  /// accepts nothing): `seqpacket` is whether it takes connections of
  /// messages. The host offers the guest no packet of a kind it did not
  /// accept.
  func guestAccepted(seqpacket: Bool)
  func receivePacket(maximumBytes: Int) -> VsockPacketAnswer
  func transmitPacket(_ packet: [UInt8]) -> VsockIoAnswer
  func receiveEvent() -> VsockEventAnswer
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

private final class VsockBackend: VirtioPCIBackend {
  let host: any VsockHost
  let guestCid: UInt64
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  /// The exact packet bytes of a transmit head retained behind switch
  /// backpressure. The uncompleted chain is still driver-owned and may be
  /// overwritten, so the retry must never reread those bytes.
  var retainedPackets: [Int: [UInt8]] = [:]
  var master = false
  var seqpacketAccepted = false
  var ram: GuestAperture { host.ram }

  init(_ host: any VsockHost, guestCid: UInt64) {
    self.host = host
    self.guestCid = guestCid
  }

  private static func put(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64, _ width: Int) {
    for index in 0..<width { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }

  var configuration: [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 8)
    Self.put(&bytes, 0, guestCid, 8)
    return bytes
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue >= 0, queue < VirtioVsock.queueCount, pumps[queue] == nil,
      host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    guard queue >= 0, queue < VirtioVsock.queueCount else { return false }
    pumps[queue] = nil
    // A retained transmit packet had not moved to the socket switch. Queue
    // reset cancels exactly that retry; connection state and packets already
    // accepted by the switch are not ring state.
    retainedPackets[queue] = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps.removeAll()
    // Reset is the cancellation point of pre-transfer backpressure: no packet
    // moved to the switch, so these snapshots are dropped with the queue pumps.
    retainedPackets.removeAll()
    if seqpacketAccepted { host.guestAccepted(seqpacket: false) }
    seqpacketAccepted = false
    return true
  }

  func transportStateDidChange() {
    let accepted = ((function?.common.transport.accepted ?? 0) & (1 << 1)) != 0
    if accepted != seqpacketAccepted { host.guestAccepted(seqpacket: accepted) }
    seqpacketAccepted = accepted
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for queue in pumps.keys { host.schedule(queue: queue, waiting: false) }
    }
    return true
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard master, let function, var pump = pumps[queue] else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        var gathered: [UInt8]?
        let transfer = VirtioVsock.transfer(
          segments: segments, queue: queue, host: host, guestCid: guestCid,
          seqpacketAccepted: seqpacketAccepted, packetOverride: retainedPackets[queue],
          snapshot: { gathered = $0 })
        if queue == 1 {
          if transfer == .waitForHost {
            if retainedPackets[queue] == nil { retainedPackets[queue] = gathered }
          } else {
            retainedPackets[queue] = nil
          }
        }
        return transfer
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .waiting || result == .reschedule {
      host.schedule(queue: queue, waiting: result == .waiting)
    }
    return result != .broken && delivered
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= 8 else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width { result |= UInt64(configuration[offset + byte]) << (byte * 8) }
    return result
  }

  // The guest CID is selected when the machine is created and is immutable
  // for this device reset lifetime.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // The device's state is where its three queues stand. The connections
  // are the host switch's and are not carried: their host ends do not
  // outlive the machine that held them, so the switch of a restored
  // machine tells the guest of a transport reset (virtio 1.3 §5.10.6.6)
  // and the guest closes them.
  func stoppedState() -> [UInt8]? {
    guard retainedPackets.isEmpty, stoppedMasterMatches(master, function: function) else { return nil }
    return encodeQueues((0..<VirtioVsock.queueCount).map { pumps[$0] }, master: master)
  }
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard pumps.isEmpty,
      let state = decodeQueues(bytes, count: VirtioVsock.queueCount, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else { return false }
    for (queue, position) in state.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else { return false }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    transportStateDidChange()
    return setBusMaster(state.master)
  }
}
