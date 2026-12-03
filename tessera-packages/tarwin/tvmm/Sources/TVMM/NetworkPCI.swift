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
/// supplied capacity, which is the largest frame of the device's MTU; the
/// device owns the frame from then on. `schedule` runs on the serialized VM
/// device loop: not waiting, the queue is to be resumed on a later turn;
/// waiting on a transmit queue arms level-triggered link readiness for
/// `resume`, and waiting on a receive queue means the link had no frame, so
/// the link calls `linkReady` when it has one.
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

/// What the driver asked to be given (virtio 1.3 §5.1.6.5.1 and .2): the
/// receive modes and the two address tables of the control queue. A device
/// whose driver did not negotiate the receive-mode commands passes every
/// frame, as there is then nothing to select by.
struct NetReceiveFilter: Equatable {
  var promiscuous = false
  var allMulticast = false
  var allUnicast = false
  var noMulticast = false
  var noUnicast = false
  var noBroadcast = false
  var unicast: Set<UInt64> = []
  var multicast: Set<UInt64> = []
  /// A table the driver sent was longer than the device keeps: every
  /// address of that kind is accepted, which errs toward delivery.
  var unicastOverflow = false
  var multicastOverflow = false

  static let tableLimit = 256

  static func key(_ bytes: ArraySlice<UInt8>) -> UInt64 {
    var value: UInt64 = 0
    for byte in bytes.prefix(6) { value = value << 8 | UInt64(byte) }
    return value
  }

  func accepts(_ frame: [UInt8], station: [UInt8]) -> Bool {
    guard frame.count >= 6 else { return false }
    if promiscuous { return true }
    let destination = Self.key(frame[0..<6])
    if destination == 0xffff_ffff_ffff { return !noBroadcast }
    if frame[0] & 1 != 0 {
      if noMulticast { return false }
      return allMulticast || multicastOverflow || multicast.contains(destination)
    }
    if noUnicast { return false }
    return allUnicast || unicastOverflow || destination == Self.key(station[...])
      || unicast.contains(destination)
  }
}

/// Which receive queue a flow's frames go to (virtio 1.3 §5.1.6.5.6,
/// automatic receive steering): the pair the guest last sent that flow
/// on. A fixed table indexed by a hash that is the same for both
/// directions of a flow; two flows that share an entry share a queue,
/// which costs spread and never order.
struct NetSteering {
  static let slots = 1024
  private var pairs = [UInt8](repeating: 0, count: NetSteering.slots)

  /// Nil for a frame that belongs to no flow (ARP, ICMP, fragments).
  static func slot(of frame: [UInt8]) -> Int? {
    guard frame.count >= 14 else { return nil }
    var at = 12
    var type = UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
    if type == 0x8100 {
      guard frame.count >= 18 else { return nil }
      at = 16
      type = UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
    }
    at += 2
    var mixed: UInt32 = 0
    var proto: UInt8
    var ports: Int
    switch type {
    case 0x0800:
      guard frame.count >= at + 20, frame[at] >> 4 == 4 else { return nil }
      let header = Int(frame[at] & 15) * 4
      // Only the first fragment has ports; the rest would land elsewhere.
      guard header >= 20, (UInt16(frame[at + 6]) << 8 | UInt16(frame[at + 7])) & 0x3fff == 0
      else { return nil }
      proto = frame[at + 9]
      for index in 0..<4 {
        mixed ^= UInt32(frame[at + 12 + index] ^ frame[at + 16 + index]) << (UInt32(index) * 8)
      }
      ports = at + header
    case 0x86dd:
      guard frame.count >= at + 40 else { return nil }
      proto = frame[at + 6]
      for index in 0..<16 {
        mixed ^= UInt32(frame[at + 8 + index] ^ frame[at + 24 + index]) << (UInt32(index % 4) * 8)
      }
      ports = at + 40
    default:
      return nil
    }
    guard proto == 6 || proto == 17, frame.count >= ports + 4 else { return nil }
    let port =
      UInt32(frame[ports] ^ frame[ports + 2]) << 8 | UInt32(frame[ports + 1] ^ frame[ports + 3])
    var hash = (mixed ^ port ^ UInt32(proto) << 16) &* 0x9e37_79b1
    hash ^= hash >> 15
    return Int(hash % UInt32(slots))
  }

  mutating func sent(_ frame: [UInt8], pair: Int) {
    guard let slot = Self.slot(of: frame) else { return }
    pairs[slot] = UInt8(truncatingIfNeeded: pair + 1)
  }

  /// The pair to receive on, among the first `active`; the first pair for
  /// a flow the guest has not sent on.
  func pair(for frame: [UInt8], active: Int) -> Int {
    guard let slot = Self.slot(of: frame), pairs[slot] != 0 else { return 0 }
    let pair = Int(pairs[slot]) - 1
    return pair < active ? pair : 0
  }

  mutating func clear() { pairs = [UInt8](repeating: 0, count: NetSteering.slots) }
}

/// Modern virtio-net with queue pairs the driver chooses among through the
/// control virtqueue (VM-049), checksum completion and host TCP-segmentation
/// offload. The control queue, which follows the last pair, carries the
/// receive modes and address tables, the station address and the number of
/// pairs in use; frames from the link are steered to the pair their flow was
/// last sent on. Mergeable RX buffers, offloads toward the guest, UDP
/// fragmentation offload, ECN marking, RSS/hash reporting and VLAN
/// filtering are outside tvmm's profile.
public struct VirtioNet {
  public let function: VirtioPCIFunction
  public let pairCount: Int
  private let backend: NetBackend

  public static let pairLimit = 64
  public static let segmentLimit = 128

  static let controlQueueFeature = 17
  static let receiveModeFeature = 18
  static let multiqueueFeature = 22
  static let stationAddressFeature = 23

  public init?(
    queueSize: UInt16, vectors: UInt16, profile: VirtioNetProfile, host: any NetHost
  ) {
    guard profile.mac.count == 6, (1...Self.pairLimit).contains(profile.pairs),
      profile.mtu >= 68, profile.mtu <= 65_535,
      (!profile.tso4 || profile.checksum), (!profile.tso6 || profile.checksum)
    else { return nil }
    let queueCount = profile.pairs * 2 + 1
    let backend = NetBackend(host, profile: profile)
    var features: UInt64 = (1 << 32) | (1 << 3) | (1 << 5) | (1 << 16)
    features |= 1 << Self.controlQueueFeature | 1 << Self.receiveModeFeature
    features |= 1 << Self.stationAddressFeature
    if profile.checksum { features |= 1 << 0 }
    if profile.tso4 { features |= 1 << 11 }
    if profile.tso6 { features |= 1 << 12 }
    if profile.pairs > 1 { features |= 1 << Self.multiqueueFeature }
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

  /// The pairs the driver said it uses; one until it says otherwise.
  public var activePairs: Int { backend.activePairs }
  /// The station address, which the driver may have replaced.
  public var mac: [UInt8] { backend.mac }
  /// Frames handed to the guest on each pair's receive queue since the
  /// device was made.
  public var receivedFrames: [UInt64] { backend.delivered }

  /// The link has a frame and had none: hand it, and what follows it, to
  /// the guest. Called on the serialized VM device loop.
  public func linkReady() {
    guard function.common.transport.ready() else { return }
    backend.feed()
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
    acceptedFeatures: UInt64, sent: ([UInt8]) -> Void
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
      case .completed:
        sent(frame)
        return .complete(0)
      }
    }
  }

  /// Whether a receive chain can take `frame` behind its header. Nil for
  /// a chain no frame may be written to.
  fileprivate static func room(_ segments: [Segment], for frame: [UInt8]) -> Bool? {
    guard let capacity = checked(segments, writable: true), capacity >= 12 + 14 else {
      return nil
    }
    return UInt64(frame.count) <= capacity - 12
  }

  /// Write one frame behind the device's header into a receive chain.
  fileprivate static func place(
    _ frame: [UInt8], segments: [Segment], host: any NetHost
  ) -> QueueTransfer {
    host.withPinnedPayload(segments) {
      var bytes: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0]
      bytes.append(contentsOf: frame)
      guard scatter(segments, bytes, host) else { return .invalid }
      return .complete(UInt64(bytes.count))
    }
  }

  fileprivate static func frameLimit(_ profile: VirtioNetProfile) -> Int { Int(profile.mtu) + 18 }
  fileprivate static func deliverable(_ frame: [UInt8], _ profile: VirtioNetProfile) -> Bool {
    validFrameSize(frame.count, profile)
  }

  /// One command of the control queue: class, command and its data, all
  /// driver-readable, then the byte the device answers in. A command the
  /// driver had no right to send, or that is not whole, is answered as an
  /// error and changes nothing; only a chain with no place for the answer
  /// is the driver's fault at the queue.
  fileprivate static func control(
    segments: [Segment], host: any NetHost, apply: ([UInt8]) -> Bool
  ) -> QueueTransfer {
    guard segments.count <= segmentLimit, let answer = segments.last, answer.writable,
      answer.length >= 1
    else { return .invalid }
    var total: UInt64 = 0
    for span in segments.dropLast() {
      guard !span.writable, span.length <= DeviceIoLimit.bytes - total else { return .invalid }
      total += span.length
    }
    guard total >= 2 else { return .invalid }
    return host.withPinnedPayload(segments) {
      guard let command = gather(Array(segments.dropLast()), host), command.count == Int(total)
      else { return .invalid }
      host.writeByte(answer.address, apply(command) ? 0 : 1)
      return .complete(1)
    }
  }

  /// Validate and execute one TX descriptor chain: entirely
  /// driver-readable, never fragmented across atomic host ownership.
  static func transfer(
    segments: [Segment], host: any NetHost, profile: VirtioNetProfile,
    acceptedFeatures: UInt64, sent: ([UInt8]) -> Void = { _ in }
  ) -> QueueTransfer {
    transmit(
      segments: segments, host: host, profile: profile, acceptedFeatures: acceptedFeatures,
      sent: sent)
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

  var activePairs = 1
  var mac: [UInt8]
  var filter = NetReceiveFilter()
  var steering = NetSteering()
  /// A frame taken from the link whose receive queue had no buffer for it
  /// yet. Frames behind it wait in the link, so order holds across queues
  /// and nothing is lost to a slow queue.
  var held: (pair: Int, frame: [UInt8])?
  var delivered: [UInt64]
  var feeding = false

  /// Frames handed over in one turn of the device loop before the rest is
  /// left to a later turn.
  static let framesPerTurn = 256

  init(_ host: any NetHost, profile: VirtioNetProfile) {
    self.host = host
    self.profile = profile
    mac = profile.mac
    delivered = [UInt64](repeating: 0, count: profile.pairs)
  }

  private var controlQueue: Int { profile.pairs * 2 }
  private func accepted(_ bit: Int) -> Bool { VirtioNet.feature(acceptedFeatures, bit) }

  private static func put(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64, _ width: Int) {
    for index in 0..<width { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }

  var configuration: [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 12)
    for index in 0..<6 { bytes[index] = mac[index] }
    bytes[6] = profile.linkUp ? 1 : 0
    Self.put(&bytes, 8, UInt64(profile.pairs), 2)
    Self.put(&bytes, 10, profile.mtu, 2)
    return bytes
  }

  /// A driver has the control queue only by negotiating it, and pairs
  /// past the first only with the means to say how many it uses.
  private func supported(_ queue: Int) -> Bool {
    if queue == controlQueue { return accepted(VirtioNet.controlQueueFeature) }
    return queue / 2 == 0
      || (accepted(VirtioNet.multiqueueFeature) && accepted(VirtioNet.controlQueueFeature))
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue >= 0, queue <= controlQueue, supported(queue), pumps[queue] == nil,
      host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  private func forget() {
    pumps.removeAll()
    acceptedFeatures = 0
    activePairs = 1
    mac = profile.mac
    filter = NetReceiveFilter()
    steering.clear()
    held = nil
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    forget()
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

  // MARK: Control queue

  private func word(_ bytes: [UInt8], _ at: Int, _ width: Int) -> Int {
    var value = 0
    for index in 0..<width { value |= Int(bytes[at + index]) << (index * 8) }
    return value
  }

  /// False for a command that is refused; nothing has changed then.
  private func command(_ bytes: [UInt8]) -> Bool {
    let data = Array(bytes[2...])
    switch (bytes[0], bytes[1]) {
    case (0, 0...5):
      guard accepted(VirtioNet.receiveModeFeature), data.count == 1, data[0] <= 1 else {
        return false
      }
      let on = data[0] == 1
      switch bytes[1] {
      case 0: filter.promiscuous = on
      case 1: filter.allMulticast = on
      case 2: filter.allUnicast = on
      case 3: filter.noMulticast = on
      case 4: filter.noUnicast = on
      default: filter.noBroadcast = on
      }
      return true
    case (1, 0):
      // Two tables, each a count and that many addresses: unicast, then
      // multicast.
      guard accepted(VirtioNet.receiveModeFeature) else { return false }
      var tables: [[UInt64]] = []
      var at = 0
      for _ in 0..<2 {
        guard data.count - at >= 4 else { return false }
        let count = word(data, at, 4)
        at += 4
        guard count <= (data.count - at) / 6 else { return false }
        var table: [UInt64] = []
        // Past what the device keeps the addresses are not read: the
        // table is then held as "all of this kind".
        for index in 0..<min(count, NetReceiveFilter.tableLimit + 1) {
          table.append(NetReceiveFilter.key(data[(at + index * 6)..<(at + index * 6 + 6)]))
        }
        at += count * 6
        tables.append(table)
      }
      guard at == data.count else { return false }
      filter.unicastOverflow = tables[0].count > NetReceiveFilter.tableLimit
      filter.unicast = filter.unicastOverflow ? [] : Set(tables[0])
      filter.multicastOverflow = tables[1].count > NetReceiveFilter.tableLimit
      filter.multicast = filter.multicastOverflow ? [] : Set(tables[1])
      return true
    case (1, 1):
      // A station address is one station's: not a group address.
      guard accepted(VirtioNet.stationAddressFeature), data.count == 6, data[0] & 1 == 0 else {
        return false
      }
      mac = data
      return true
    case (4, 0):
      guard accepted(VirtioNet.multiqueueFeature), data.count == 2 else { return false }
      let pairs = word(data, 0, 2)
      guard (1...profile.pairs).contains(pairs) else { return false }
      activePairs = pairs
      return true
    default:
      return false
    }
  }

  // MARK: Queues

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard supported(queue), master, let function, var pump = pumps[queue] else { return false }
    if queue != controlQueue && queue % 2 == 0 {
      feed()
      return pumps[queue]?.broken == false
    }
    var delivered = true
    let result = pump.notify(
      layout, in: ram, eventIndex: false, memory: host,
      attempt: { segments in
        if queue == controlQueue {
          return VirtioNet.control(segments: segments, host: host, apply: command)
        }
        return VirtioNet.transfer(
          segments: segments, host: host, profile: profile, acceptedFeatures: acceptedFeatures,
          sent: { self.steering.sent($0, pair: queue / 2) })
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .waiting || result == .reschedule {
      host.schedule(queue: queue, waiting: result == .waiting)
    }
    // The driver may have just changed what is received and where.
    if queue == controlQueue { feed() }
    return result != .broken && delivered
  }

  /// The pair a frame goes to: the one its flow was sent on, or the first
  /// when that one has no usable queue. Nil when no queue can take it.
  private func target(_ frame: [UInt8]) -> Int? {
    let pair = steering.pair(for: frame, active: activePairs)
    if let pump = pumps[pair * 2], !pump.broken { return pair }
    if let pump = pumps[0], !pump.broken { return 0 }
    return nil
  }

  /// The next frame the guest is to have from the link, already filtered.
  private func pull() -> [UInt8]? {
    while true {
      switch host.receiveFrame(maximumBytes: VirtioNet.frameLimit(profile)) {
      case .wait: return nil
      case .frame(let frame):
        guard VirtioNet.deliverable(frame, profile) else { continue }
        if accepted(VirtioNet.receiveModeFeature), !filter.accepts(frame, station: mac) {
          continue
        }
        return frame
      }
    }
  }

  /// Move frames from the link into the receive queues until the link has
  /// none, the queue the next frame belongs to has no buffer, or this
  /// turn's share is used. A guest kick on a receive queue, the link
  /// becoming ready and a later turn all come here, so no queue has to be
  /// kicked for another's frames to move.
  func feed() {
    guard master, let function, !feeding else { return }
    feeding = true
    defer { feeding = false }
    var budget = Self.framesPerTurn
    while true {
      if let waiting = held {
        // Its queue may have gone since it was taken.
        guard let pair = target(waiting.frame) else {
          held = nil
          continue
        }
        held!.pair = pair
      } else {
        guard budget > 0 else {
          host.schedule(queue: 0, waiting: false)
          return
        }
        guard let frame = pull() else {
          host.schedule(queue: 0, waiting: true)
          return
        }
        // With no queue to take it the frame is lost.
        guard let pair = target(frame) else { continue }
        held = (pair, frame)
      }
      let pair = held!.pair
      let queue = pair * 2
      var pump = pumps[queue]!
      var dry = false
      let result = pump.notify(
        function.common.queues[queue], in: ram, eventIndex: false, memory: host,
        attempt: { segments in
          while true {
            if held == nil {
              guard budget > 0 else { return .waitForHost }
              guard let frame = pull() else {
                dry = true
                return .waitForHost
              }
              guard let next = target(frame) else { continue }
              held = (next, frame)
            }
            guard let frame = held?.frame, held?.pair == pair else { return .waitForHost }
            guard let room = VirtioNet.room(segments, for: frame) else { return .invalid }
            // A buffer smaller than a frame of the device's MTU loses
            // the frame, as a short buffer does on any link.
            guard room else {
              held = nil
              continue
            }
            let answer = VirtioNet.place(frame, segments: segments, host: host)
            if case .complete = answer {
              held = nil
              budget -= 1
              delivered[pair] &+= 1
            }
            return answer
          }
        },
        interrupt: { _ = function.queueInterrupt(queue) })
      if result == .broken { pump.broken = true }
      pumps[queue] = pump
      if dry {
        host.schedule(queue: 0, waiting: true)
        return
      }
      // Out of buffers with a frame of its own held: the guest's next
      // kick on this queue comes back here.
      if result == .drained || result == .progress, held?.pair == pair { return }
    }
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

  // The station address is set through the control queue; status and the
  // pair limit are the device's.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // The link's own state (a NAT's connections, a bridge's peers) is the
  // host's and is not carried: after a restore the guest's connections
  // find no peer and are reset, as when a router restarts. Nor is a held
  // frame or the steering table: the frame is lost as on any link, and a
  // flow is steered again by the next frame the guest sends on it.
  func stoppedState() -> [UInt8]? {
    var out = StateWriter()
    out.put(counted: encodeQueues((0...controlQueue).map { pumps[$0] }, master: master))
    out.put(UInt64(activePairs), 2)
    for byte in mac { out.put(UInt64(byte), 1) }
    for flag in [
      filter.promiscuous, filter.allMulticast, filter.allUnicast, filter.noMulticast,
      filter.noUnicast, filter.noBroadcast, filter.unicastOverflow, filter.multicastOverflow,
    ] { out.put(flag) }
    for table in [filter.unicast, filter.multicast] {
      out.put(UInt64(table.count), 2)
      for address in table.sorted() { out.put(address, 6) }
    }
    return out.bytes
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    var input = StateReader(bytes)
    guard
      let state = decodeQueues(input.counted(), count: controlQueue + 1, layouts: queues)
    else { return false }
    let pairs = Int(input.take(2))
    var station: [UInt8] = []
    for _ in 0..<6 { station.append(UInt8(input.take(1))) }
    var restored = NetReceiveFilter()
    restored.promiscuous = input.flag()
    restored.allMulticast = input.flag()
    restored.allUnicast = input.flag()
    restored.noMulticast = input.flag()
    restored.noUnicast = input.flag()
    restored.noBroadcast = input.flag()
    restored.unicastOverflow = input.flag()
    restored.multicastOverflow = input.flag()
    var tables: [Set<UInt64>] = []
    for _ in 0..<2 {
      let count = Int(input.take(2))
      guard count <= NetReceiveFilter.tableLimit else { return false }
      var table: Set<UInt64> = []
      for _ in 0..<count { table.insert(input.take(6)) }
      guard table.count == count else { return false }
      tables.append(table)
    }
    guard input.finished, (1...profile.pairs).contains(pairs), station[0] & 1 == 0 else {
      return false
    }
    restored.unicast = tables[0]
    restored.multicast = tables[1]
    // Which queues exist depends on what the driver negotiated.
    transportStateDidChange()
    guard pairs == 1 || accepted(VirtioNet.multiqueueFeature) else { return false }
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
    activePairs = pairs
    mac = station
    filter = restored
    return setBusMaster(state.master)
  }
}
