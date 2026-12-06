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
  /// Toward the guest (VM-057): frames whose transport checksum the guest
  /// trusts or finishes, TCP packets larger than a segment, and a packet
  /// spread over several receive buffers. ECN is its own bit: a marked
  /// packet is delivered whole only when the driver took it, and otherwise
  /// becomes ordinary segments whose headers keep the marks.
  public let receiveChecksum: Bool
  public let receiveTso4: Bool
  public let receiveTso6: Bool
  public let receiveEcn: Bool
  public let mergeable: Bool
  public let linkUp: Bool
  /// From the guest: TCP segmentation descriptions whose ECN bit the link
  /// can honor rather than rejecting as an unknown offload type.
  public let hostEcn: Bool

  public init(
    mac: [UInt8], mtu: UInt64, pairs: Int, checksum: Bool, tso4: Bool, tso6: Bool,
    receiveChecksum: Bool = false, receiveTso4: Bool = false, receiveTso6: Bool = false,
    receiveEcn: Bool = false, mergeable: Bool = false, linkUp: Bool = true,
    hostEcn: Bool = false
  ) {
    self.receiveChecksum = receiveChecksum
    self.receiveTso4 = receiveTso4
    self.receiveTso6 = receiveTso6
    self.receiveEcn = receiveEcn
    self.mergeable = mergeable
    self.hostEcn = hostEcn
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
/// device owns the frame from then on. The device asks through
/// `receivePacket` (NetworkReceive.swift), which a link that leaves
/// checksums or segmentation to the guest answers itself and every other
/// link answers with `receiveFrame`. `schedule` runs on the serialized VM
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
  func receivePacket(_ offer: NetRxOffer) -> NetPacketAnswer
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
  /// The VLAN identifiers the driver admitted while VLAN filtering is
  /// negotiated. Empty admits no tagged frame, as virtio specifies.
  var vlans: Set<UInt16> = []

  static let tableLimit = 256

  /// The outer 802.1Q/802.1ad VLAN identifier of `frame`, nil for an
  /// untagged frame. The twelve low TCI bits are the identifier; priority
  /// and drop-eligibility bits are not part of the filter key.
  static func vlanIdentifier(_ frame: [UInt8]) -> UInt16? {
    guard frame.count >= 18 else { return nil }
    let type = UInt16(frame[12]) << 8 | UInt16(frame[13])
    guard type == 0x8100 || type == 0x88a8 else { return nil }
    return (UInt16(frame[14]) << 8 | UInt16(frame[15])) & 0x0fff
  }

  /// Whether the VLAN table admits `frame`. Untagged frames are outside
  /// the table; when filtering was not negotiated every tagged frame passes.
  func vlanAccepts(_ frame: [UInt8], filtering: Bool) -> Bool {
    guard filtering, let identifier = Self.vlanIdentifier(frame) else { return true }
    return vlans.contains(identifier)
  }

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
/// last sent on. Toward the guest (VM-057) a profile may leave the
/// transport checksum to the guest, give TCP packets larger than a segment
/// whole, preserve ECN marks exactly and spread a packet over several
/// receive buffers. The control queue also carries exact best-effort VLAN
/// filtering and the post-migration gratuitous-packet announcement handshake.
/// UDP fragmentation offload and RSS/hash reporting remain outside tvmm's
/// profile.
public struct VirtioNet {
  public let function: VirtioPCIFunction
  public let pairCount: Int
  private let backend: NetBackend

  public static let pairLimit = 64
  public static let segmentLimit = 128

  static let controlQueueFeature = 17
  static let receiveModeFeature = 18
  static let vlanFeature = 19
  static let guestAnnounceFeature = 21
  static let multiqueueFeature = 22
  static let stationAddressFeature = 23
  static let receiveChecksumFeature = 1
  static let receiveTso4Feature = 7
  static let mergeableFeature = 15

  public init?(
    queueSize: UInt16, vectors: UInt16, profile: VirtioNetProfile, host: any NetHost
  ) {
    guard profile.mac.count == 6, (1...Self.pairLimit).contains(profile.pairs),
      profile.mtu >= 68, profile.mtu <= 65_535,
      (!profile.tso4 || profile.checksum), (!profile.tso6 || profile.checksum),
      (!profile.receiveTso4 || profile.receiveChecksum),
      (!profile.receiveTso6 || profile.receiveChecksum),
      (!profile.receiveEcn || profile.receiveTso4 || profile.receiveTso6),
      (!profile.hostEcn || profile.tso4 || profile.tso6)
    else { return nil }
    let queueCount = profile.pairs * 2 + 1
    let backend = NetBackend(host, profile: profile)
    var features: UInt64 = (1 << 32) | (1 << 3) | (1 << 5) | (1 << 16)
    features |= 1 << Self.controlQueueFeature | 1 << Self.receiveModeFeature
    features |= 1 << Self.vlanFeature | 1 << Self.guestAnnounceFeature
    features |= 1 << Self.stationAddressFeature
    if profile.checksum { features |= 1 << 0 }
    if profile.tso4 { features |= 1 << 11 }
    if profile.tso6 { features |= 1 << 12 }
    if profile.hostEcn { features |= 1 << Self.hostEcnFeature }
    if profile.pairs > 1 { features |= 1 << Self.multiqueueFeature }
    if profile.receiveChecksum { features |= 1 << Self.receiveChecksumFeature }
    if profile.receiveTso4 { features |= 1 << Self.receiveTso4Feature }
    if profile.receiveTso6 { features |= 1 << Self.receiveTso6Feature }
    if profile.receiveEcn { features |= 1 << Self.receiveEcnFeature }
    if profile.mergeable { features |= 1 << Self.mergeableFeature }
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
  /// Packets handed to the guest on each pair's receive queue since the
  /// device was made; a packet larger than a segment given whole is one.
  public var receivedFrames: [UInt64] { backend.delivered }

  /// Whether the device configuration presently asks the guest to announce
  /// itself on the network. This bit is exact machine state across snapshots.
  public var guestAnnouncementPending: Bool { backend.announcePending }

  /// Ask the guest to emit gratuitous network announcements, normally after
  /// its link or host migration moved the machine. The request is committed
  /// when this returns; the boolean is the configuration-change interrupt's
  /// delivery result, not whether the status bit exists. False without the
  /// negotiated feature or a ready transport, or when interrupt injection
  /// failed after the bit was committed. Called on the machine lane.
  @discardableResult public func requestGuestAnnouncement() -> Bool {
    guard function.common.transport.ready(),
      Self.feature(function.common.transport.accepted, Self.guestAnnounceFeature)
    else { return false }
    backend.announcePending = true
    return function.configChanged()
  }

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

  static let receiveTso6Feature = 8
  static let receiveEcnFeature = 9
  static let hostEcnFeature = 13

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
    _ segments: [Segment], _ bytes: ArraySlice<UInt8>, _ host: any NetHost
  ) -> Bool {
    var capacity = 0
    for span in segments where span.writable { capacity += Int(span.length) }
    guard bytes.count <= capacity else { return false }
    var done = bytes.startIndex
    for span in segments where span.writable && done < bytes.endIndex {
      let take = min(Int(span.length), bytes.endIndex - done)
      host.writeBytes(span.address, bytes[done..<(done + take)])
      done += take
    }
    return done == bytes.endIndex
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
    acceptedFeatures: UInt64, packetOverride: NetTxPacket? = nil,
    snapshot: ((NetTxPacket) -> Void)? = nil, sent: ([UInt8]) -> Void
  ) -> QueueTransfer {
    guard let total = checked(segments, writable: false), total >= 12 + 14 else {
      return .invalid
    }
    return host.withPinnedPayload(segments) {
      let packet: NetTxPacket
      let frame: [UInt8]
      if let retained = packetOverride {
        packet = retained
        frame = retained.frame
      } else {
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
        var decodedFrame = Array(command[12...])
        guard gso != 0 || validFrameSize(decodedFrame.count, profile) else { return .invalid }

        let needsChecksumFields = wantsChecksum || gso != 0
        if needsChecksumFields
          && !checksumFields(decodedFrame, checksumStart, checksumOffset)
        { return .invalid }

        if gso != 0 {
          let ecn = gso & 0x80 != 0
          switch gso & 0x7f {
          case 1:
            guard feature(acceptedFeatures, 0), feature(acceptedFeatures, 11) else { return .invalid }
          case 4:
            guard feature(acceptedFeatures, 0), feature(acceptedFeatures, 12) else { return .invalid }
          default:
            return .invalid
          }
          if ecn, !feature(acceptedFeatures, Self.hostEcnFeature) { return .invalid }
        }
        if gso != 0 {
          guard headerLength != 0, segmentSize != 0,
            headerLength <= UInt64(decodedFrame.count), UInt64(decodedFrame.count) > headerLength,
            headerLength > checksumStart,
            checksumStart + checksumOffset + 2 <= headerLength
          else { return .invalid }
        }

        var packetChecksumStart: UInt16 = .max
        var packetChecksumOffset: UInt16 = 0
        if gso == 0 && wantsChecksum {
          completeChecksum(
            &decodedFrame, start: Int(checksumStart), offset: Int(checksumOffset))
        } else if needsChecksumFields {
          packetChecksumStart = UInt16(checksumStart)
          packetChecksumOffset = UInt16(checksumOffset)
        }

        let decoded = NetTxPacket(
          frame: decodedFrame, checksumStart: packetChecksumStart,
          checksumOffset: packetChecksumOffset, gsoType: UInt8(gso),
          headerLength: UInt16(headerLength), segmentSize: UInt16(segmentSize))
        snapshot?(decoded)
        packet = decoded
        frame = decodedFrame
      }
      switch host.transmit(packet) {
      case .wait: return .waitForHost
      case .completed:
        sent(frame)
        return .complete(0)
      }
    }
  }

  /// What a receive chain can hold, nil for one nothing may be written
  /// to: with mergeable buffers a chain holds at least the header, without
  /// them at least the header and the smallest frame.
  fileprivate static func capacity(_ segments: [Segment], merged: Bool) -> Int? {
    guard let capacity = checked(segments, writable: true), capacity >= (merged ? 12 : 12 + 14)
    else { return nil }
    return Int(capacity)
  }

  /// Write a chain's part of a packet into it.
  fileprivate static func place(
    _ bytes: ArraySlice<UInt8>, segments: [Segment], host: any NetHost
  ) -> Bool {
    host.withPinnedPayload(segments) {
      scatter(segments, bytes, host) ? .complete(UInt64(bytes.count)) : .invalid
    } == .complete(UInt64(bytes.count))
  }

  fileprivate static func frameLimit(_ profile: VirtioNetProfile) -> Int { Int(profile.mtu) + 18 }
  fileprivate static func deliverable(_ frame: [UInt8], _ profile: VirtioNetProfile) -> Bool {
    validFrameSize(frame.count, profile)
  }
  /// The most chains one packet is spread over.
  fileprivate static let mergeLimit = 256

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
    acceptedFeatures: UInt64, packetOverride: NetTxPacket? = nil,
    snapshot: ((NetTxPacket) -> Void)? = nil, sent: ([UInt8]) -> Void = { _ in }
  ) -> QueueTransfer {
    transmit(
      segments: segments, host: host, profile: profile, acceptedFeatures: acceptedFeatures,
      packetOverride: packetOverride, snapshot: snapshot, sent: sent)
  }
}

private final class NetBackend: VirtioPCIBackend {
  let host: any NetHost
  let profile: VirtioNetProfile
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  /// The validated packet of each transmit queue's retained head. Link
  /// `.wait` is pre-transfer backpressure, so the retry must offer the same
  /// packet rather than reinterpret memory the uncompleted driver owns.
  var retainedPackets: [Int: NetTxPacket] = [:]
  var master = false
  var acceptedFeatures: UInt64 = 0
  var ram: GuestAperture { host.ram }

  var activePairs = 1
  var mac: [UInt8]
  var filter = NetReceiveFilter()
  var steering = NetSteering()
  /// VIRTIO_NET_S_ANNOUNCE in the status byte: the device asks the guest
  /// for gratuitous network announcements until the driver's control ACK.
  var announcePending = false
  /// A frame taken from the link whose receive queue had no buffer for it
  /// yet. Frames behind it wait in the link, so order holds across queues
  /// and nothing is lost to a slow queue.
  var held: (pair: Int, packet: NetRxPacket)?
  /// The rest of a large packet the device made plain frames of, last
  /// first. They go before anything else the link has.
  var spill: [NetRxPacket] = []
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
    bytes[6] = (profile.linkUp ? 1 : 0) | (announcePending ? 2 : 0)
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
    // Reset is the cancellation point of pre-transfer backpressure. No link
    // accepted these packets, so they are dropped with the queue pumps.
    retainedPackets.removeAll()
    acceptedFeatures = 0
    activePairs = 1
    mac = profile.mac
    filter = NetReceiveFilter()
    steering.clear()
    held = nil
    spill = []
    announcePending = false
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    forget()
    return true
  }

  func validateFeatures(_ requested: UInt64) -> Bool {
    func has(_ bit: Int) -> Bool { requested & (UInt64(1) << bit) != 0 }
    if has(VirtioNet.receiveTso4Feature) || has(VirtioNet.receiveTso6Feature) {
      guard has(VirtioNet.receiveChecksumFeature) else { return false }
    }
    if has(11) || has(12) {
      guard has(0) else { return false }
    }
    if has(VirtioNet.receiveEcnFeature),
      !has(VirtioNet.receiveTso4Feature), !has(VirtioNet.receiveTso6Feature)
    { return false }
    if has(VirtioNet.hostEcnFeature), !has(11), !has(12) { return false }
    if has(VirtioNet.receiveModeFeature) || has(VirtioNet.vlanFeature)
      || has(VirtioNet.guestAnnounceFeature) || has(VirtioNet.multiqueueFeature)
      || has(VirtioNet.stationAddressFeature)
    {
      guard has(VirtioNet.controlQueueFeature) else { return false }
    }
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
    case (2, 0), (2, 1):
      // VLAN_ADD/DEL carry exactly one little-endian twelve-bit VLAN id.
      guard accepted(VirtioNet.vlanFeature), data.count == 2 else { return false }
      let identifier = word(data, 0, 2)
      guard identifier <= 0xfff else { return false }
      if bytes[1] == 0 {
        filter.vlans.insert(UInt16(identifier))
      } else {
        filter.vlans.remove(UInt16(identifier))
      }
      return true
    case (3, 0):
      // ANNOUNCE_ACK has no command-specific data; the acknowledgement
      // clears the status bit before the control chain is marked used.
      guard accepted(VirtioNet.guestAnnounceFeature), data.isEmpty else { return false }
      announcePending = false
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
        var produced: NetTxPacket?
        let transfer = VirtioNet.transfer(
          segments: segments, host: host, profile: profile, acceptedFeatures: acceptedFeatures,
          packetOverride: retainedPackets[queue], snapshot: { produced = $0 },
          sent: { self.steering.sent($0, pair: queue / 2) })
        if transfer == .waitForHost {
          if retainedPackets[queue] == nil, let produced { retainedPackets[queue] = produced }
        } else {
          retainedPackets[queue] = nil
        }
        return transfer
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

  private var guestChecksum: Bool { accepted(VirtioNet.receiveChecksumFeature) }
  /// A driver may take large packets only with the checksum left to it.
  /// The offer covers either TCP family the driver negotiated; the packet
  /// itself is checked below before it is given whole.
  private var guestLarge: Bool {
    guestChecksum
      && (accepted(VirtioNet.receiveTso4Feature) || accepted(VirtioNet.receiveTso6Feature))
  }

  private func guestTakesWhole(_ packet: NetRxPacket) -> Bool {
    guard guestChecksum, packet.large, let version = NetSegmenter.version(packet) else {
      return false
    }
    let family = version == 6
      ? accepted(VirtioNet.receiveTso6Feature) : accepted(VirtioNet.receiveTso4Feature)
    return family
      && (!NetSegmenter.ecnCapable(packet) || accepted(VirtioNet.receiveEcnFeature))
  }

  /// Make plain frames of a large packet: the first is returned, the rest
  /// go before whatever the link has next. Nil for a packet no frame of
  /// this device's MTU can be made of.
  private func split(_ packet: NetRxPacket) -> NetRxPacket? {
    guard let frames = NetSegmenter.frames(of: packet),
      frames.allSatisfy({ VirtioNet.deliverable($0, profile) })
    else { return nil }
    spill = frames.dropFirst().reversed().map { NetRxPacket(frame: $0) }
    return NetRxPacket(frame: frames[0])
  }

  /// The next packet the guest is to have from the link, already filtered
  /// and in a form its driver took.
  private func pull() -> NetRxPacket? {
    if let next = spill.popLast() { return next }
    let offer = NetRxOffer(
      frameBytes: VirtioNet.frameLimit(profile), checksum: guestChecksum,
      largeBytes: guestLarge ? NetSegmenter.largeLimit : 0)
    while true {
      switch host.receivePacket(offer) {
      case .wait: return nil
      case .packet(var packet):
        if packet.large {
          guard NetSegmenter.valid(packet) else { continue }
        } else {
          guard VirtioNet.deliverable(packet.frame, profile) else { continue }
        }
        if !filter.vlanAccepts(
          packet.frame, filtering: accepted(VirtioNet.vlanFeature))
          || (accepted(VirtioNet.receiveModeFeature)
            && !filter.accepts(packet.frame, station: mac))
        { continue }
        // What the link left to a guest that did not take it is done here.
        // TCP/IPv4 or TCP/IPv6 is whole only with that family's own offload;
        // ECN marks are whole only with the ECN bit, otherwise the marks are
        // carried by every segment the packet becomes.
        if packet.large, !guestTakesWhole(packet) {
          guard let first = split(packet) else { continue }
          packet = first
        } else if packet.partial, !guestChecksum {
          guard let frame = NetSegmenter.completed(packet) else { continue }
          packet = NetRxPacket(frame: frame)
        } else if packet.partial {
          guard NetSegmenter.checksumInside(packet) else { continue }
        }
        return packet
      }
    }
  }

  private enum Delivery {
    /// The guest has the packet.
    case placed
    /// The queue has no buffers for it yet.
    case full
    /// No buffer of this queue will ever hold it.
    case lost
    /// A large packet the buffers there are cannot hold: as plain frames.
    case divide
    case broken
  }

  /// Give one packet to a receive queue: into the next chain, or with
  /// mergeable buffers across as many as it needs, all taken together.
  private func deliver(_ packet: NetRxPacket, queue: Int, layout: SplitQueueLayout) -> Delivery {
    guard var pump = pumps[queue] else { return .broken }
    defer { pumps[queue] = pump }
    let merged = accepted(VirtioNet.mergeableFeature)
    let need = 12 + packet.frame.count
    var chains: [(head: UInt64, segments: [Segment], capacity: Int)] = []
    var capacity = 0
    while capacity < need {
      if chains.count == (merged ? VirtioNet.mergeLimit : 1) {
        // A buffer smaller than a frame of the device's MTU loses the
        // frame, as a short buffer does on any link.
        return packet.large ? .divide : .lost
      }
      switch pump.peek(layout, in: ram, memory: host, ahead: chains.count) {
      case .broken:
        return .broken
      case .none:
        // Rather than wait for buffers a guest may only give after it
        // received something, a large packet goes as frames.
        return chains.isEmpty || !packet.large ? .full : .divide
      case .chain(let head, let segments):
        guard let room = VirtioNet.capacity(segments, merged: merged) else {
          pump.broken = true
          return .broken
        }
        chains.append((head, segments, room))
        capacity += room
      }
    }
    var bytes = NetSegmenter.header(packet, buffers: chains.count)
    bytes.append(contentsOf: packet.frame)
    var done = 0
    var used: [(head: UInt64, used: UInt64)] = []
    used.reserveCapacity(chains.count)
    for chain in chains {
      let take = min(chain.capacity, bytes.count - done)
      guard VirtioNet.place(bytes[done..<(done + take)], segments: chain.segments, host: host)
      else {
        pump.broken = true
        return .broken
      }
      used.append((chain.head, UInt64(take)))
      done += take
    }
    pump.complete(layout, memory: host, chains: used)
    return .placed
  }

  /// Move packets from the link into the receive queues until the link has
  /// none, the queue the next packet belongs to has no buffer, or this
  /// turn's share is used. A guest kick on a receive queue, the link
  /// becoming ready and a later turn all come here, so no queue has to be
  /// kicked for another's packets to move. The driver of each queue that
  /// was given something is told once, at the end.
  func feed() {
    guard master, let function, !feeding else { return }
    feeding = true
    var before: [Int: UInt64] = [:]
    defer {
      for (queue, previous) in before {
        guard let pump = pumps[queue] else { continue }
        if pump.wantsInterrupt(function.common.queues[queue], memory: host, since: previous) {
          _ = function.queueInterrupt(queue)
        }
      }
      feeding = false
    }
    var budget = Self.framesPerTurn
    while true {
      if let waiting = held {
        // Its queue may have gone since it was taken.
        guard let pair = target(waiting.packet.frame) else {
          held = nil
          continue
        }
        held!.pair = pair
      } else {
        guard budget > 0 else {
          host.schedule(queue: 0, waiting: false)
          return
        }
        guard let packet = pull() else {
          host.schedule(queue: 0, waiting: true)
          return
        }
        // With no queue to take it the packet is lost.
        guard let pair = target(packet.frame) else { continue }
        held = (pair, packet)
      }
      let (pair, packet) = held!
      let queue = pair * 2
      if before[queue] == nil { before[queue] = pumps[queue]!.nextUsed }
      switch deliver(packet, queue: queue, layout: function.common.queues[queue]) {
      case .placed:
        held = nil
        budget -= 1
        delivered[pair] &+= 1
      case .lost:
        held = nil
      case .divide:
        held = split(packet).map { (pair, $0) }
      case .full:
        // The guest's next kick on this queue comes back here.
        return
      case .broken:
        // The packet goes to another queue, or nowhere.
        pumps[queue]?.broken = true
      }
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
  // find no peer and are reset, as when a router restarts. Nor are held
  // frames or the steering table: the frames are lost as on any link, and a
  // flow is steered again by the next frame the guest sends on it.
  func stoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function) else { return nil }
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
    out.put(UInt64(filter.vlans.count), 2)
    for identifier in filter.vlans.sorted() { out.put(UInt64(identifier), 2) }
    out.put(announcePending)
    return out.bytes
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    var input = StateReader(bytes)
    guard
      let state = decodeQueues(input.counted(), count: controlQueue + 1, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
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
    let vlanCount = Int(input.take(2))
    guard vlanCount <= 4096 else { return false }
    var vlans: Set<UInt16> = []
    for _ in 0..<vlanCount {
      let identifier = input.take(2)
      guard identifier <= 0xfff else { return false }
      vlans.insert(UInt16(identifier))
    }
    guard vlans.count == vlanCount else { return false }
    let pending = input.flag()
    guard input.finished, (1...profile.pairs).contains(pairs), station[0] & 1 == 0 else {
      return false
    }
    restored.unicast = tables[0]
    restored.multicast = tables[1]
    restored.vlans = vlans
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
    announcePending = pending
    return setBusMaster(state.master)
  }
}
