// Virtio 1.3 §5.1 network device over the modern PCI transport. Network
// ownership is atomic at the host link boundary: `.wait` is definite
// pre-transition backpressure and retains the descriptor head; `.completed`
// transfers the whole frame or segmented packet description exactly once.
// A host link may drop after accepting ownership — virtio-net TX has no
// completion status — but it may never report `.wait` after consuming bytes.
public enum NetIoAnswer: Equatable {
  case completed, wait
}
public enum NetFrameAnswer: Equatable {
  case frame([UInt8]), wait
}

public struct NetTxPacket: Equatable {
  public var frame: [UInt8]
  public var checksumStart: UInt16
  public var checksumOffset: UInt16
  public var gsoType: UInt8
  public var headerLength: UInt16
  public var segmentSize: UInt16

  public init(
    frame: [UInt8], checksumStart: UInt16 = .max, checksumOffset: UInt16 = 0,
    gsoType: UInt8 = 0, headerLength: UInt16 = 0, segmentSize: UInt16 = 0
  ) {
    self.frame = frame
    self.checksumStart = checksumStart
    self.checksumOffset = checksumOffset
    self.gsoType = gsoType
    self.headerLength = headerLength
    self.segmentSize = segmentSize
  }
}

public struct VirtioNetProfile {
  public let mac: [UInt8]
  public let mtu: UInt64
  public let pairs: Int
  public let checksum: Bool
  public let tso4: Bool
  public let tso6: Bool
  public let linkUp: Bool

  public init(
    mac: [UInt8], mtu: UInt64, pairs: Int, checksum: Bool, tso4: Bool, tso6: Bool,
    linkUp: Bool = true
  ) {
    self.mac = mac
    self.mtu = mtu
    self.pairs = pairs
    self.checksum = checksum
    self.tso4 = tso4
    self.tso6 = tso6
    self.linkUp = linkUp
  }
}

/// One VM's pinned RAM and grant-scoped host link. `receiveFrame` is
/// nonblocking and returns at most one complete frame no larger than the
/// supplied capacity. `schedule` runs on the serialized VM device loop; when
/// waiting it arms level-triggered link readiness so a posted RX buffer or TX
/// packet is retried without a second guest kick.
public protocol NetHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>)
  func transmit(_ packet: NetTxPacket) -> NetIoAnswer
  func receiveFrame(maximumBytes: Int) -> NetFrameAnswer
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

extension NetHost {
  public func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    for (index, byte) in contents.enumerated() { writeByte(address + UInt64(index), byte) }
  }
}

/// Modern virtio-net with fixed queue pairs, checksum completion and host
/// TCP-segmentation offload. Mergeable RX buffers, UDP fragmentation offload,
/// ECN marking, RSS/hash reporting and the control virtqueue are optional
/// surfaces outside tvmm's profile. Because there is no control queue, the
/// pair count and MAC filter are fixed for the lifetime of one device reset.
public struct VirtioNet {
  public let function: VirtioPCIFunction
  public let pairCount: Int
  private let backend: NetBackend

  public static let pairLimit = 64
  public static let segmentLimit = 128

  public init?(
    queueSize: UInt16, vectors: UInt16, profile: VirtioNetProfile, host: any NetHost
  ) {
    guard profile.mac.count == 6, (1...Self.pairLimit).contains(profile.pairs),
      profile.mtu >= 68, profile.mtu <= 65_535,
      (!profile.tso4 || profile.checksum), (!profile.tso6 || profile.checksum)
    else { return nil }
    let queueCount = profile.pairs * 2
    let backend = NetBackend(host, profile: profile)
    var features: UInt64 = (1 << 32) | (1 << 3) | (1 << 5) | (1 << 16)
    if profile.checksum { features |= 1 << 0 }
    if profile.tso4 { features |= 1 << 11 }
    if profile.tso6 { features |= 1 << 12 }
    if profile.pairs > 1 { features |= 1 << 22 }
    guard
      let function = VirtioPCIFunction(
        device: 1, classCode: 0x020000, features: features,
        queues: Array(repeating: queueSize, count: queueCount), vectors: vectors,
        configLength: 12, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    pairCount = profile.pairs
    backend.function = function
  }

  /// Retry one queue after link readiness. Called on the serialized VM device
  /// loop; a host wait never consumes the guest's descriptor head.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue),
      function.common.queues[queue].enabled
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  static func feature(_ accepted: UInt64, _ bit: Int) -> Bool {
    accepted & (UInt64(1) << bit) != 0
  }

  private static func gather(_ segments: [Segment], _ host: any NetHost) -> [UInt8]? {
    var total = 0
    for span in segments where !span.writable { total += Int(span.length) }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(total)
    for span in segments where !span.writable {
      let part = host.read(span.address, count: Int(span.length))
      guard part.count == Int(span.length) else { return nil }
      bytes.append(contentsOf: part)
    }
    return bytes
  }

  private static func scatter(
    _ segments: [Segment], _ bytes: [UInt8], _ host: any NetHost
  ) -> Bool {
    var capacity = 0
    for span in segments where span.writable { capacity += Int(span.length) }
    guard bytes.count <= capacity else { return false }
    var done = 0
    for span in segments where span.writable && done < bytes.count {
      let take = min(Int(span.length), bytes.count - done)
      host.writeBytes(span.address, bytes[done..<(done + take)])
      done += take
    }
    return done == bytes.count
  }

  private static func checked(_ segments: [Segment], writable: Bool) -> UInt64? {
    guard !segments.isEmpty, segments.count <= VirtioNet.segmentLimit else { return nil }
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

  private static func validFrameSize(_ count: Int, _ profile: VirtioNetProfile) -> Bool {
    count >= 14 && UInt64(count) <= profile.mtu + 18
  }

  private static func checksumFields(
    _ frame: [UInt8], _ start: UInt64, _ offset: UInt64
  ) -> Bool {
    start < UInt64(frame.count) && offset <= 65_535 && start + offset + 2 <= UInt64(frame.count)
  }

  /// Complete a network-order one's-complement checksum in an unsegmented
  /// frame. The guest-supplied field is part of the sum, as virtio requires
  /// for the partial pseudo-header checksum.
  private static func completeChecksum(_ frame: inout [UInt8], start: Int, offset: Int) {
    let at = start + offset
    var sum: UInt64 = 0
    for index in start..<frame.count {
      sum += ((index - start) % 2 == 0) ? UInt64(frame[index]) << 8 : UInt64(frame[index])
    }
    while sum > 65_535 { sum = (sum & 65_535) + (sum >> 16) }
    let value = sum ^ 65_535
    frame[at] = UInt8(value >> 8)
    frame[at + 1] = UInt8(value & 255)
  }

  private static func transmit(
    segments: [Segment], host: any NetHost, profile: VirtioNetProfile,
    acceptedFeatures: UInt64
  ) -> QueueTransfer {
    guard let total = checked(segments, writable: false), total >= 12 + 14 else {
      return .invalid
    }
    return host.withPinnedPayload(segments) {
      guard let command = gather(segments, host), command.count == Int(total) else {
        return .invalid
      }
      let flags = command[0]
      let gso = command[1]
      guard flags & ~UInt8(1) == 0 else { return .invalid }
      let wantsChecksum = flags & 1 != 0
      guard !wantsChecksum || feature(acceptedFeatures, 0) else { return .invalid }
      let headerLength = vword(command, 2, 2)
      let segmentSize = vword(command, 4, 2)
      let checksumStart = vword(command, 6, 2)
      let checksumOffset = vword(command, 8, 2)
      var frame = Array(command[12...])
      guard gso != 0 || validFrameSize(frame.count, profile) else { return .invalid }

      let needsChecksumFields = wantsChecksum || gso != 0
      if needsChecksumFields
        && !checksumFields(frame, checksumStart, checksumOffset)
      { return .invalid }

      switch gso {
      case 0:
        break
      case 1:
        guard feature(acceptedFeatures, 0), feature(acceptedFeatures, 11) else { return .invalid }
      case 4:
        guard feature(acceptedFeatures, 0), feature(acceptedFeatures, 12) else { return .invalid }
      default:
        return .invalid
      }
      if gso != 0 {
        guard headerLength != 0, segmentSize != 0,
          headerLength <= UInt64(frame.count), UInt64(frame.count) > headerLength,
          headerLength > checksumStart,
          checksumStart + checksumOffset + 2 <= headerLength
        else { return .invalid }
      }

      var packetChecksumStart: UInt16 = .max
      var packetChecksumOffset: UInt16 = 0
      if gso == 0 && wantsChecksum {
        completeChecksum(
          &frame, start: Int(checksumStart), offset: Int(checksumOffset))
      } else if needsChecksumFields {
        packetChecksumStart = UInt16(checksumStart)
        packetChecksumOffset = UInt16(checksumOffset)
      }

      let packet = NetTxPacket(
        frame: frame, checksumStart: packetChecksumStart,
        checksumOffset: packetChecksumOffset, gsoType: UInt8(gso),
        headerLength: UInt16(headerLength), segmentSize: UInt16(segmentSize))
      switch host.transmit(packet) {
      case .wait: return .waitForHost
      case .completed: return .complete(0)
      }
    }
  }

  private static func receive(
    segments: [Segment], host: any NetHost, profile: VirtioNetProfile
  ) -> QueueTransfer {
    guard let capacity = checked(segments, writable: true), capacity >= 12 + 14 else {
      return .invalid
    }
    return host.withPinnedPayload(segments) {
      switch host.receiveFrame(maximumBytes: Int(capacity - 12)) {
      case .wait: return .waitForHost
      case .frame(let frame):
        guard validFrameSize(frame.count, profile),
          UInt64(frame.count) <= capacity - 12
        else { return .invalid }
        var bytes: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0]
        bytes.append(contentsOf: frame)
        guard scatter(segments, bytes, host) else { return .invalid }
        return .complete(UInt64(bytes.count))
      }
    }
  }

  /// Validate and execute one RX (even) or TX (odd) descriptor chain. RX is
  /// entirely device-writable, TX entirely driver-readable, and neither side
  /// fragments a frame across atomic host ownership.
  static func transfer(
    segments: [Segment], queue: Int, host: any NetHost, profile: VirtioNetProfile,
    acceptedFeatures: UInt64
  ) -> QueueTransfer {
    if queue % 2 == 0 {
      receive(segments: segments, host: host, profile: profile)
    } else {
      transmit(
        segments: segments, host: host, profile: profile, acceptedFeatures: acceptedFeatures)
    }
  }
}

private final class NetBackend: VirtioPCIBackend {
  let host: any NetHost
  let profile: VirtioNetProfile
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  var master = false
  var acceptedFeatures: UInt64 = 0
  var ram: GuestAperture { host.ram }

  init(_ host: any NetHost, profile: VirtioNetProfile) {
    self.host = host
    self.profile = profile
  }

  private static func put(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64, _ width: Int) {
    for index in 0..<width { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }

  var configuration: [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 12)
    for index in 0..<6 { bytes[index] = profile.mac[index] }
    bytes[6] = profile.linkUp ? 1 : 0
    Self.put(&bytes, 8, UInt64(profile.pairs), 2)
    Self.put(&bytes, 10, profile.mtu, 2)
    return bytes
  }

  private func supported(_ queue: Int) -> Bool {
    queue / 2 == 0 || acceptedFeatures & (1 << 22) != 0
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue >= 0, queue < profile.pairs * 2, supported(queue), pumps[queue] == nil,
      host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps.removeAll()
    acceptedFeatures = 0
    return true
  }

  func transportStateDidChange() {
    acceptedFeatures = function?.common.transport.accepted ?? 0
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
    guard supported(queue), master, let function, var pump = pumps[queue] else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram, eventIndex: false, memory: host,
      attempt: {
        VirtioNet.transfer(
          segments: $0, queue: queue, host: host, profile: profile,
          acceptedFeatures: acceptedFeatures)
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
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= configuration.count
    else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      result |= UInt64(configuration[offset + byte]) << (byte * 8)
    }
    return result
  }

  // MAC, status and pair count are immutable without a control virtqueue.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // The link's own state (a NAT's connections, a bridge's peers) is the
  // host's and is not carried: after a restore the guest's connections
  // find no peer and are reset, as when a router restarts.
  func stoppedState() -> [UInt8]? {
    encodeQueues((0..<profile.pairs * 2).map { pumps[$0] }, master: master)
  }
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard let state = decodeQueues(bytes, count: profile.pairs * 2, layouts: queues) else {
      return false
    }
    // Which queues exist depends on what the driver negotiated.
    transportStateDidChange()
    for (queue, position) in state.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    return setBusMaster(state.master)
  }
}
