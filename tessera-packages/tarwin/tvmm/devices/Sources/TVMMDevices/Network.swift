/// virtio-net feature bits used by the reference model (virtio 1.3 §5.1.3).
public enum VirtioNetworkFeature {
  public static let checksum: UInt64 = 1 << 0
  public static let guestChecksum: UInt64 = 1 << 1
  public static let controlGuestOffloads: UInt64 = 1 << 2
  public static let guestTso4: UInt64 = 1 << 7
  public static let guestTso6: UInt64 = 1 << 8
  public static let guestEcn: UInt64 = 1 << 9
  public static let hostTso4: UInt64 = 1 << 11
  public static let hostTso6: UInt64 = 1 << 12
  public static let hostEcn: UInt64 = 1 << 13
  public static let guestHeaderLength: UInt64 = 1 << 59
  public static let mtu: UInt64 = 1 << 3
  public static let mac: UInt64 = 1 << 5
  public static let mergeableReceiveBuffers: UInt64 = 1 << 15
  public static let status: UInt64 = 1 << 16
  public static let controlQueue: UInt64 = 1 << 17
  public static let controlReceive: UInt64 = 1 << 18
  public static let controlVLAN: UInt64 = 1 << 19
  public static let controlReceiveExtra: UInt64 = 1 << 20
  public static let guestAnnounce: UInt64 = 1 << 21
  public static let multiQueue: UInt64 = 1 << 22
  public static let controlMACAddress: UInt64 = 1 << 23
  public static let virtqueueNotificationCoalescing: UInt64 = 1 << 52
  public static let notificationCoalescing: UInt64 = 1 << 53
  public static let guestUso4: UInt64 = 1 << 54
  public static let guestUso6: UInt64 = 1 << 55
  public static let hostUso: UInt64 = 1 << 56
  public static let hashReport: UInt64 = 1 << 57
  public static let rss: UInt64 = 1 << 60
  public static let speedDuplex: UInt64 = 1 << 63
}

public enum VirtioNetworkError: Error, Equatable, Sendable {
  case invalidQueuePair
  case transmitContainsWritableBuffer
  case transmitFrameMalformed
  case transmitGsoUnsupported
  case transmitChecksumOffsetInvalid
  case receiveContainsReadableBuffer
  case receiveBufferTooSmall
  case controlContainsWritableData
  case controlMissingAck
  case controlMalformed
  case lengthDoesNotFitHost
  /// The transport serviced a queue format feature negotiation did not
  /// select. This is composition misuse rather than guest input.
  case ringModeNotNegotiated
  /// The transport reset a queue although VIRTIO_F_RING_RESET was not
  /// negotiated. This is composition misuse rather than guest input: the
  /// transport must not expose its queue-reset register without the feature.
  case ringResetNotNegotiated
}

/// One packet at the device/link boundary. A segmented packet is still the
/// whole TCP or UDP superframe the guest supplied; the link owns whether to
/// segment it, tunnel it or drop it after acceptance. The checksum fields
/// carry the pseudo-header seed for such a packet. `.max` means no checksum
/// completion remains at this boundary.
public struct VirtioNetworkTxPacket: Equatable, Sendable {
  public var frame: [UInt8]
  public var checksumStart: UInt16
  public var checksumOffset: UInt16
  public var gsoType: UInt8
  /// Exact bytes through the transport header, derived from the packet itself.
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

/// The transmit ownership answer of the host link. `.completed` moves the
/// whole packet exactly once; `.wait` is definite pre-transfer backpressure,
/// meaning the link consumed no byte and the device keeps the descriptor head.
/// A link may drop a packet after accepting it — virtio-net transmit has no
/// completion status — but it may never answer `.wait` after consuming one.
public enum VirtioNetworkTransmitAnswer: Equatable, Sendable {
  case completed
  case wait
}

/// What one queue service call did. `.waiting` means a chain head is retained
/// inside the device behind definite host backpressure and nothing was
/// published; the next call retries it before consuming younger work on that
/// queue.
public enum VirtioNetworkQueueResult: Equatable, Sendable {
  case idle
  case waiting
  case completed(interrupt: Bool)
}

/// One data virtqueue of the network device, in the control command's pair
/// numbering rather than the wire's even/odd virtqueue numbering.
public struct VirtioNetworkQueueSelector: Equatable, Sendable {
  public var receive: Bool
  public var pair: Int

  public init(receive: Bool, pair: Int) {
    self.receive = receive
    self.pair = pair
  }
}

/// The complete effect of processing one controlq command. A transport uses
/// `completionInterrupt` for the control virtqueue and immediately services
/// each queue in `dueCoalescingNotifications`: virtio requires a parameter
/// change that already satisfies its new condition to produce the data
/// queue's notification without waiting for another packet or timer tick.
public struct VirtioNetworkControlResult: Equatable, Sendable {
  public var completionInterrupt: Bool
  public var dueCoalescingNotifications: [VirtioNetworkQueueSelector]

  public init(
    completionInterrupt: Bool,
    dueCoalescingNotifications: [VirtioNetworkQueueSelector] = []
  ) {
    self.completionInterrupt = completionInterrupt
    self.dueCoalescingNotifications = dueCoalescingNotifications
  }
}

/// The host end of the virtual Ethernet link. Transmit completion means the
/// packet was consumed by the link, never that an unreliable network delivered it.
public protocol VirtioNetworkBackend: Sendable {
  func transmitNetworkPacket(_ packet: VirtioNetworkTxPacket, queuePair: Int)
    -> VirtioNetworkTransmitAnswer
  func networkLinkStatusDidChange(up: Bool)
}

extension VirtioNetworkBackend {
  public func networkLinkStatusDidChange(up: Bool) {}
}

/// One host packet offered to the guest. A large packet is a TCP or UDP
/// superframe whose transport checksum is always partial; UDP uses the
/// UDP_L4 form, meaning independent output datagrams rather than IP
/// fragments when the driver did not negotiate its family-specific USO bit.
public struct VirtioNetworkRxPacket: Equatable, Sendable {
  public var frame: [UInt8]
  /// The host has already validated the complete transport checksum.
  public var checksumValid: Bool
  /// `.max` means the checksum is complete. Otherwise this is the offset of
  /// the transport header and the checksum field holds its pseudo-header sum.
  public var checksumStart: UInt16
  public var checksumOffset: UInt16
  /// TCP or UDP large-packet description: header bytes before the first
  /// payload byte, and the payload bytes in each non-final segment.
  public var headerLength: UInt16
  public var segmentSize: UInt16

  public init(
    frame: [UInt8], checksumValid: Bool = false,
    checksumStart: UInt16 = .max, checksumOffset: UInt16 = 0,
    headerLength: UInt16 = 0, segmentSize: UInt16 = 0
  ) {
    self.frame = frame
    self.checksumValid = checksumValid
    self.checksumStart = checksumStart
    self.checksumOffset = checksumOffset
    self.headerLength = headerLength
    self.segmentSize = segmentSize
  }

  public var partialChecksum: Bool { checksumStart != .max }
  public var large: Bool { segmentSize != 0 }

  public static func plain(_ frame: [UInt8], checksumValid: Bool = false) -> VirtioNetworkRxPacket {
    VirtioNetworkRxPacket(frame: frame, checksumValid: checksumValid)
  }
}

/// One transmit, receive or control buffer list in the ring format feature
/// negotiation selected. The format stays part of the value so split and
/// packed completion evidence can never be mixed.
private enum VirtioNetworkChain: Equatable, Sendable {
  case split(VirtioDescriptorChain)
  case packed(PackedVirtqueueChain)

  var readableBytes: UInt64 {
    switch self {
    case .split(let chain): return chain.readableBytes
    case .packed(let chain): return chain.readableBytes
    }
  }

  var writableBytes: UInt64 {
    switch self {
    case .split(let chain): return chain.writableBytes
    case .packed(let chain): return chain.writableBytes
    }
  }

  func gather(memory: any VirtioMemory) throws -> [UInt8] {
    switch self {
    case .split(let chain): return try gatherReadableBytes(chain, memory: memory)
    case .packed(let chain): return try gatherReadableBytes(chain, memory: memory)
    }
  }

  func write(_ bytes: [UInt8], at streamOffset: UInt64, memory: any VirtioMemory) throws {
    switch self {
    case .split(let chain):
      try writeWritableBytes(bytes, at: streamOffset, into: chain, memory: memory)
    case .packed(let chain):
      try writeWritableBytes(bytes, at: streamOffset, into: chain, memory: memory)
    }
  }
}

/// The layout of the network queue being serviced. Control validation and
/// packet construction are shared; only the ring operation selected by
/// feature negotiation differs.
private enum VirtioNetworkQueueLayout: Equatable, Sendable {
  case split(SplitVirtqueueLayout)
  case packed(PackedVirtqueueLayout)
}

/// A transmit chain whose validated packet is waiting for link capacity. The
/// packet bytes are device-owned state from the first transfer attempt, so a
/// retry cannot turn later mutation of the uncompleted guest memory into a
/// different packet.
private struct RetainedNetworkTransmit: Equatable, Sendable {
  var chain: VirtioNetworkChain
  var packet: VirtioNetworkTxPacket
}

/// virtio-net device ID 1. This reference configuration implements the modern
/// twelve-byte virtio-net header and its twenty-byte HASH_REPORT extension,
/// transmit checksum completion, TCP/IPv4 and TCP/IPv6
/// transmit segmentation offload with negotiated ECN marking, UDP_L4 transmit
/// segmentation, receive checksum validation and completion signalling,
/// TCP/IPv4 and TCP/IPv6 receive segmentation offload with negotiated ECN
/// marking, UDP_L4 receive segmentation split by IP family exactly as
/// GUEST_USO4/GUEST_USO6 are, exact transmit header-length publication,
/// mergeable receive buffers, multi-queue automatic steering, configurable
/// receive-side scaling with exact last-command-wins mode selection,
/// hash reporting with exact RSS-precedence calculation parameters, dynamic
/// guest offload state through VIRTIO_NET_CTRL_GUEST_OFFLOADS, exact
/// packet-count and externally clocked microsecond notification coalescing
/// for every transmit and receive virtqueue, status/announce, MAC/RX/VLAN
/// filtering and speed/duplex reporting. It deliberately does not offer
/// fragmentation.
public struct VirtioNetworkDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 1

  public private(set) var state: VirtioDeviceState
  public private(set) var receiveQueues: [SplitVirtqueue]
  public private(set) var transmitQueues: [SplitVirtqueue]
  public private(set) var controlQueue: SplitVirtqueue
  public private(set) var packedReceiveQueues: [PackedVirtqueue]
  public private(set) var packedTransmitQueues: [PackedVirtqueue]
  public private(set) var packedControlQueue: PackedVirtqueue
  public private(set) var mac: [UInt8]
  public private(set) var linkUp: Bool
  public private(set) var announceRequested: Bool
  public private(set) var activeQueuePairs: Int
  /// The number of transmit queue pairs the driver said it may use. The
  /// multiqueue command sets receive and transmit use together; the RSS
  /// command's `max_tx_vq` field sets this side alone.
  public private(set) var activeTransmitPairs: Int
  public let maximumQueuePairs: Int
  public let mtu: UInt16
  public let speed: UInt32
  public let duplex: UInt8

  public private(set) var promiscuous = false
  public private(set) var allMulticast = false
  public private(set) var allUnicast = false
  public private(set) var noMulticast = false
  public private(set) var noUnicast = false
  public private(set) var noBroadcast = false
  public private(set) var unicastFilter: [[UInt8]] = []
  public private(set) var multicastFilter: [[UInt8]] = []
  /// A table longer than the device keeps admits every address of that
  /// kind. This is the device's explicit overflow choice; virtio permits a
  /// filter that becomes less selective rather than dropping the tail of the
  /// driver-supplied table.
  public private(set) var unicastOverflow = false
  public private(set) var multicastOverflow = false
  public private(set) var vlanFilter: Set<UInt16> = []
  private var pendingReceive: [[VirtioNetworkRxPacket]]
  /// Transmit requests held behind link backpressure, one at most a queue.
  private var retainedTransmit: [RetainedNetworkTransmit?]
  /// Receive buffers already taken from the driver for the packet at the
  /// head of `pendingReceive`, held unpublished until enough buffers exist
  /// to complete the whole packet together. Each chain is one virtio receive
  /// buffer; the descriptor elements inside it are that buffer's scatterlist.
  private var pendingReceiveBuffers: [[VirtioNetworkChain]]
  private var automaticSteering = VirtioNetworkAutomaticSteering()
  /// The last accepted steering command chooses the mode. `rss` retains the
  /// accepted key and table even if a later multiqueue command returns
  /// receive steering to automatic mode; only device reset discards it.
  private var steeringUsesRss = false
  private(set) var rss: VirtioNetworkRssState?
  /// Guest receive offloads currently enabled by the dynamic offload
  /// control. Feature negotiation starts each negotiated offload enabled for
  /// backward compatibility; CTRL_GUEST_OFFLOADS_SET replaces exactly the
  /// configurable bits and never widens them beyond the negotiated features.
  private(set) var enabledGuestOffloads: UInt64 = 0
  /// The HASH_CONFIG parameters of a hash-reporting device without RSS.
  /// Absence is virtio's initial state: every hash type disabled, the wire
  /// report NONE.
  private(set) var hashParameters: VirtioNetworkHashParameters?
  /// Class-wide transmit and receive coalescing parameters, retained
  /// separately because virtio makes them the power-on state of a queue that
  /// is disabled and later enabled again. The per-queue arrays are the live
  /// state commands and completions actually use.
  private var transmitCoalescingClass = VirtioNetworkCoalescingParameters()
  private var receiveCoalescingClass = VirtioNetworkCoalescingParameters()
  private var transmitCoalescing: [VirtioNetworkCoalescingState]
  private var receiveCoalescing: [VirtioNetworkCoalescingState]

  public init(
    mac: [UInt8], maximumQueuePairs: Int = 1, mtu: UInt16 = 1500,
    speed: UInt32 = UInt32.max, duplex: UInt8 = 0xff,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    precondition(mac.count == 6)
    precondition(maximumQueuePairs >= 1 && maximumQueuePairs <= 0x8000)
    var features = commonFeatures | VirtioNetworkFeature.checksum
      | VirtioNetworkFeature.guestChecksum | VirtioNetworkFeature.guestTso4
      | VirtioNetworkFeature.guestTso6 | VirtioNetworkFeature.guestEcn
      | VirtioNetworkFeature.hostTso4 | VirtioNetworkFeature.hostTso6
      | VirtioNetworkFeature.hostEcn | VirtioNetworkFeature.guestUso4
      | VirtioNetworkFeature.guestUso6 | VirtioNetworkFeature.hostUso
      | VirtioNetworkFeature.guestHeaderLength
      | VirtioNetworkFeature.mtu
      | VirtioNetworkFeature.mac | VirtioNetworkFeature.mergeableReceiveBuffers
      | VirtioNetworkFeature.status
      | VirtioNetworkFeature.controlQueue | VirtioNetworkFeature.controlGuestOffloads
      | VirtioNetworkFeature.controlReceive
      | VirtioNetworkFeature.controlVLAN | VirtioNetworkFeature.controlReceiveExtra
      | VirtioNetworkFeature.guestAnnounce | VirtioNetworkFeature.controlMACAddress
      | VirtioNetworkFeature.virtqueueNotificationCoalescing
      | VirtioNetworkFeature.notificationCoalescing
      | VirtioNetworkFeature.rss | VirtioNetworkFeature.hashReport
      | VirtioNetworkFeature.speedDuplex
    if maximumQueuePairs > 1 { features |= VirtioNetworkFeature.multiQueue }
    state = VirtioDeviceState(offeredFeatures: features)
    receiveQueues = [SplitVirtqueue](repeating: SplitVirtqueue(), count: maximumQueuePairs)
    transmitQueues = [SplitVirtqueue](repeating: SplitVirtqueue(), count: maximumQueuePairs)
    controlQueue = SplitVirtqueue()
    packedReceiveQueues = [PackedVirtqueue](repeating: PackedVirtqueue(), count: maximumQueuePairs)
    packedTransmitQueues = [PackedVirtqueue](repeating: PackedVirtqueue(), count: maximumQueuePairs)
    packedControlQueue = PackedVirtqueue()
    self.mac = mac
    linkUp = true
    announceRequested = false
    activeQueuePairs = 1
    activeTransmitPairs = 1
    self.maximumQueuePairs = maximumQueuePairs
    self.mtu = mtu
    self.speed = speed
    self.duplex = duplex
    pendingReceive = [[VirtioNetworkRxPacket]](repeating: [], count: maximumQueuePairs)
    retainedTransmit = [RetainedNetworkTransmit?](repeating: nil, count: maximumQueuePairs)
    pendingReceiveBuffers = [[VirtioNetworkChain]](repeating: [], count: maximumQueuePairs)
    transmitCoalescing = [VirtioNetworkCoalescingState](
      repeating: VirtioNetworkCoalescingState(), count: maximumQueuePairs)
    receiveCoalescing = [VirtioNetworkCoalescingState](
      repeating: VirtioNetworkCoalescingState(), count: maximumQueuePairs)
  }

  public mutating func reset() {
    state.reset()
    for i in receiveQueues.indices { receiveQueues[i].reset() }
    for i in transmitQueues.indices { transmitQueues[i].reset() }
    controlQueue.reset()
    for i in packedReceiveQueues.indices { packedReceiveQueues[i].reset() }
    for i in packedTransmitQueues.indices { packedTransmitQueues[i].reset() }
    packedControlQueue.reset()
    activeQueuePairs = 1
    activeTransmitPairs = 1
    automaticSteering.clear()
    steeringUsesRss = false
    rss = nil
    hashParameters = nil
    enabledGuestOffloads = 0
    transmitCoalescingClass = VirtioNetworkCoalescingParameters()
    receiveCoalescingClass = VirtioNetworkCoalescingParameters()
    for i in transmitCoalescing.indices { transmitCoalescing[i].reset() }
    for i in receiveCoalescing.indices { receiveCoalescing[i].reset() }
    promiscuous = false; allMulticast = false; allUnicast = false
    noMulticast = false; noUnicast = false; noBroadcast = false
    unicastFilter = []; multicastFilter = []
    unicastOverflow = false; multicastOverflow = false
    vlanFilter = []
    announceRequested = false
    for i in pendingReceive.indices { pendingReceive[i] = [] }
    for i in retainedTransmit.indices { retainedTransmit[i] = nil }
    for i in pendingReceiveBuffers.indices { pendingReceiveBuffers[i] = [] }
  }

  /// Reset one receive or transmit data virtqueue without touching the rest
  /// of the device, the virtio 1.3 section 2.6.1 operation a transport
  /// exposes through its queue-reset register when VIRTIO_F_RING_RESET is
  /// negotiated. The queue's available and used state returns to its
  /// default, including the broken state a protocol violation latched: no
  /// further requests are executed from it and nothing more is published or
  /// notified for it.
  ///
  /// What the reset drops is exactly ring state. A transmit retained behind
  /// link backpressure is dropped without completion exactly as device reset
  /// cancels it — `.wait` means the link never consumed the packet — and
  /// mergeable receive buffers popped but never published are dropped the
  /// same way, while the packet they were gathered for stays in the
  /// device: host packets are receive state of the device, not of the ring,
  /// exactly as they are while the queue simply has no posted buffers, so
  /// the packet is filled into the buffers posted after re-enabling. The
  /// queue's coalescing state returns to the class parameters of its
  /// direction, the state virtio gives a queue when it is enabled; whether
  /// the reset momentarily holds that or the zero state is unobservable
  /// because a per-queue coalescing query is defined only for an enabled
  /// virtqueue. Every other queue, the pair-enable state, the filters, the
  /// steering and RSS state and the class parameters are untouched. The
  /// pair may be any pair the device was built with: resetting a pair the
  /// multiqueue state does not currently enable is legal transport use and
  /// resets only that pair's dormant ring state.
  public mutating func resetQueue(receive: Bool, queuePair: Int) throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioNetworkError.ringResetNotNegotiated
    }
    guard queuePair >= 0, queuePair < maximumQueuePairs else {
      throw VirtioNetworkError.invalidQueuePair
    }
    if receive {
      receiveQueues[queuePair].reset()
      packedReceiveQueues[queuePair].reset()
      pendingReceiveBuffers[queuePair] = []
      receiveCoalescing[queuePair].reset()
      receiveCoalescing[queuePair].setParameters(receiveCoalescingClass, nowMicroseconds: 0)
    } else {
      transmitQueues[queuePair].reset()
      packedTransmitQueues[queuePair].reset()
      retainedTransmit[queuePair] = nil
      transmitCoalescing[queuePair].reset()
      transmitCoalescing[queuePair].setParameters(transmitCoalescingClass, nowMicroseconds: 0)
    }
  }

  /// Reset the control virtqueue under the same section 2.6.1 rules. The
  /// controlq carries no backpressure state — every command completes inside
  /// the service call that consumed it — so only its ring positions and a
  /// broken latch return to the default. The configuration the command
  /// stream committed, including class and per-queue coalescing parameters,
  /// is device state and survives exactly as virtio's command semantics
  /// define it.
  public mutating func resetControlQueue() throws {
    guard state.acceptedFeatures & VirtioFeature.ringReset != 0 else {
      throw VirtioNetworkError.ringResetNotNegotiated
    }
    controlQueue.reset()
    packedControlQueue.reset()
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    // Feature dependencies of the implemented control surface are explicit in
    // virtio. Rejecting them here is more exact than operating a controlq
    // whose dependent bits cannot be honored.
    let pairs: [(UInt64, UInt64)] = [
      (VirtioNetworkFeature.guestTso4, VirtioNetworkFeature.guestChecksum),
      (VirtioNetworkFeature.guestTso6, VirtioNetworkFeature.guestChecksum),
      (VirtioNetworkFeature.guestUso4, VirtioNetworkFeature.guestChecksum),
      (VirtioNetworkFeature.guestUso6, VirtioNetworkFeature.guestChecksum),
      (VirtioNetworkFeature.hostTso4, VirtioNetworkFeature.checksum),
      (VirtioNetworkFeature.hostTso6, VirtioNetworkFeature.checksum),
      (VirtioNetworkFeature.hostUso, VirtioNetworkFeature.checksum),
      (VirtioNetworkFeature.controlGuestOffloads, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.controlReceive, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.controlVLAN, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.controlReceiveExtra, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.guestAnnounce, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.multiQueue, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.controlMACAddress, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.virtqueueNotificationCoalescing, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.notificationCoalescing, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.rss, VirtioNetworkFeature.controlQueue),
      (VirtioNetworkFeature.hashReport, VirtioNetworkFeature.controlQueue),
    ]
    for (dependent, required) in pairs where selection & dependent != 0 && selection & required == 0 {
      throw VirtioDeviceStateError.unofferedFeature
    }
    if selection & VirtioNetworkFeature.hostEcn != 0,
      selection & (VirtioNetworkFeature.hostTso4 | VirtioNetworkFeature.hostTso6) == 0
    { throw VirtioDeviceStateError.unofferedFeature }
    if selection & VirtioNetworkFeature.guestEcn != 0,
      selection & (VirtioNetworkFeature.guestTso4 | VirtioNetworkFeature.guestTso6) == 0
    { throw VirtioDeviceStateError.unofferedFeature }
    try state.selectFeatures(selection)
    enabledGuestOffloads = selection & Self.configurableGuestOffloads
  }

  /// The receive offload bits VIRTIO_NET_CTRL_GUEST_OFFLOADS_SET may name.
  /// UFO is absent because this model does not offer or implement UDP
  /// fragmentation offload; every other bit is one this reference device
  /// can actually honor.
  private static let configurableGuestOffloads = VirtioNetworkFeature.guestChecksum
    | VirtioNetworkFeature.guestTso4 | VirtioNetworkFeature.guestTso6
    | VirtioNetworkFeature.guestEcn | VirtioNetworkFeature.guestUso4
    | VirtioNetworkFeature.guestUso6

  private var statusBits: UInt16 {
    (linkUp ? 1 : 0) | (announceRequested ? 2 : 0)
  }

  public func configurationBytes() -> [UInt8] {
    var bytes = mac
    bytes += bytesLE16(statusBits)
    bytes += bytesLE16(UInt16(maximumQueuePairs))
    bytes += bytesLE16(mtu)
    bytes += bytesLE32(speed)
    bytes.append(duplex)
    bytes.append(UInt8(VirtioNetworkRssState.keyByteLimit))
    bytes += bytesLE16(UInt16(VirtioNetworkRssState.indirectionLimit))
    bytes += bytesLE32(VirtioNetworkRssState.supportedHashTypes)
    bytes += bytesLE32(0) // supported_tunnel_types: tunnelling is not offered
    return bytes
  }

  public mutating func setLinkUp(_ up: Bool, backend: (any VirtioNetworkBackend)? = nil) {
    if linkUp != up {
      linkUp = up
      state.configurationChanged()
      backend?.networkLinkStatusDidChange(up: up)
    }
  }

  public mutating func requestAnnounce() {
    if state.acceptedFeatures & VirtioNetworkFeature.guestAnnounce != 0 {
      announceRequested = true
      state.configurationChanged()
    }
  }

  /// The negotiated modern header length in bytes. HASH_REPORT extends
  /// the one virtio-net header layout used in both directions; the extra
  /// fields are written only for receive packets and ignored on transmit.
  private var headerBytes: Int {
    state.acceptedFeatures & VirtioNetworkFeature.hashReport != 0 ? 20 : 12
  }

  private func frameLengthValid(_ count: Int) -> Bool {
    count >= 14 && count <= Int(mtu) + 18
  }

  private static func checksumCompleted(_ frame: inout [UInt8], start: Int, offset: Int) -> Bool {
    guard start >= 0, start <= frame.count, offset >= 0,
      start + offset >= 0, start + offset + 2 <= frame.count
    else { return false }
    var sum: UInt32 = 0
    var index = start
    while index + 1 < frame.count {
      sum += UInt32(frame[index]) << 8 | UInt32(frame[index + 1])
      index += 2
    }
    if index < frame.count { sum += UInt32(frame[index]) << 8 }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let value = (~sum) & 0xffff
    frame[start + offset] = UInt8(value >> 8)
    frame[start + offset + 1] = UInt8(value & 0xff)
    return true
  }

  /// Validate and snapshot one transmit chain's packet. Validation happens
  /// once, when the chain is first consumed; a packet retained behind host
  /// backpressure is retried from this snapshot rather than reinterpreting
  /// guest memory as a new transfer.
  private func transmitPacket(
    chain: VirtioNetworkChain, memory: any VirtioMemory
  ) throws -> VirtioNetworkTxPacket {
    guard chain.writableBytes == 0 else {
      throw VirtioNetworkError.transmitContainsWritableBuffer
    }
    let bytes = try chain.gather(memory: memory)
    guard bytes.count >= headerBytes + 14 else { throw VirtioNetworkError.transmitFrameMalformed }
    let flags = bytes[0]
    let gsoType = bytes[1]
    let headerLength = le16(bytes[2..<4])
    let gsoSize = le16(bytes[4..<6])
    let checksumStart = le16(bytes[6..<8])
    let checksumOffset = le16(bytes[8..<10])
    let numBuffers = le16(bytes[10..<12])
    // DATA_VALID and RSC_INFO are receive-only flags the driver must never
    // transmit. Higher unrecognized bits are ignored exactly as virtio's
    // transmit rule requires, so future flag extensions do not break the queue.
    guard flags & 0x06 == 0, numBuffers == 0
    else { throw VirtioNetworkError.transmitFrameMalformed }
    var frame = Array(bytes.dropFirst(headerBytes))
    var packet = VirtioNetworkTxPacket(frame: frame)
    if gsoType == 0 {
      guard frameLengthValid(frame.count) else { throw VirtioNetworkError.transmitFrameMalformed }
      if flags & 1 != 0 {
        guard state.acceptedFeatures & VirtioNetworkFeature.checksum != 0 else {
          throw VirtioNetworkError.transmitFrameMalformed
        }
        guard Self.checksumCompleted(
          &frame, start: Int(checksumStart), offset: Int(checksumOffset))
        else { throw VirtioNetworkError.transmitChecksumOffsetInvalid }
        packet.frame = frame
      }
    } else {
      // A segmentation request has no meaning without its partial checksum or
      // MSS. hdr_len is not trusted: the model parses the frame and publishes
      // the real replicated-header length to the link. When GUEST_HDRLEN was
      // negotiated the supplied field is contractual and must agree with it.
      guard flags & 1 != 0, gsoSize != 0,
        let exactHeaderLength = VirtioNetworkOffload.transmitSegmentationHeaderLength(
          frame: frame, gsoType: gsoType,
          checksumStart: checksumStart, checksumOffset: checksumOffset,
          acceptedFeatures: state.acceptedFeatures)
      else { throw VirtioNetworkError.transmitGsoUnsupported }
      if state.acceptedFeatures & VirtioNetworkFeature.guestHeaderLength != 0,
        headerLength != exactHeaderLength
      { throw VirtioNetworkError.transmitFrameMalformed }
      packet.checksumStart = checksumStart
      packet.checksumOffset = checksumOffset
      packet.gsoType = gsoType
      packet.headerLength = exactHeaderLength
      packet.segmentSize = gsoSize
    }
    return packet
  }

  private static func brokenQueue(_ queue: SplitVirtqueue) -> SplitVirtqueue {
    SplitVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      nextUsedIndex: queue.nextUsedIndex, broken: true)
  }

  private static func brokenQueue(_ queue: PackedVirtqueue) -> PackedVirtqueue {
    PackedVirtqueue(
      nextAvailableIndex: queue.nextAvailableIndex,
      availableWrapCounter: queue.availableWrapCounter, broken: true)
  }

  /// Service one split-ring transmit buffer. The header is the negotiated
  /// modern virtio_net_hdr layout; `num_buffers` is transmit-side reserved
  /// and must be zero.
  /// Host `.wait` retains the validated chain and packet inside the device:
  /// no byte changes ownership, no used element is published and no younger
  /// transmit buffer on this queue may pass it. Device reset is the
  /// cancellation point. `nowMicroseconds` is the same monotonic clock handed
  /// to receive processing, control processing and coalescing timer service.
  @discardableResult
  public mutating func processTransmit(
    queuePair: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioNetworkBackend, nowMicroseconds: UInt64 = 0
  ) throws -> VirtioNetworkQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    guard queuePair >= 0 && queuePair < activeTransmitPairs else {
      throw VirtioNetworkError.invalidQueuePair
    }
    do {
      let chain: VirtioDescriptorChain
      let packet: VirtioNetworkTxPacket
      if let retained = retainedTransmit[queuePair] {
        guard case .split(let retainedChain) = retained.chain else {
          throw VirtioNetworkError.ringModeNotNegotiated
        }
        chain = retainedChain
        packet = retained.packet
      } else {
        guard let popped = try transmitQueues[queuePair].pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        chain = popped
        packet = try transmitPacket(chain: .split(chain), memory: memory)
      }
      let request = RetainedNetworkTransmit(chain: .split(chain), packet: packet)

      switch backend.transmitNetworkPacket(request.packet, queuePair: queuePair) {
      case .wait:
        retainedTransmit[queuePair] = request
        return .waiting
      case .completed:
        // Completion failure after ownership moved cannot be retried as a
        // transmit: the link already has the packet exactly once.
        retainedTransmit[queuePair] = nil
        automaticSteering.sent(request.packet.frame, pair: queuePair)
        let completionStart = transmitQueues[queuePair].nextUsedIndex
        let notificationStart = transmitCoalescing[queuePair].notificationStartUsedIndex
          ?? completionStart
        _ = try transmitQueues[queuePair].complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        let notification = transmitCoalescing[queuePair].completePacket(
          nowMicroseconds: nowMicroseconds, usedIndex: completionStart)
        let interrupt: Bool
        if notification {
          interrupt = try transmitQueues[queuePair].interruptNeeded(
            newIndex: transmitQueues[queuePair].nextUsedIndex, oldIndex: notificationStart,
            layout: layout, memory: memory, features: state.acceptedFeatures)
        } else {
          interrupt = false
        }
        return .completed(interrupt: interrupt)
      }
    } catch {
      retainedTransmit[queuePair] = nil
      let queue = transmitQueues[queuePair]
      if !queue.broken { transmitQueues[queuePair] = Self.brokenQueue(queue) }
      throw error
    }
  }

  /// Service one packed-ring transmit buffer list. Packet validation,
  /// immutable backpressure retention and ownership completion are exactly
  /// those of the split ring. The packed completion is the single used
  /// descriptor at the list's first ring entry. Notification coalescing
  /// retains the packed position and pass wrap of every completion in its
  /// group, so a deferred interrupt decision is the exact union of the
  /// publications that group represents.
  @discardableResult
  public mutating func processTransmitPacked(
    queuePair: Int, layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioNetworkBackend, nowMicroseconds: UInt64 = 0
  ) throws -> VirtioNetworkQueueResult {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    guard queuePair >= 0 && queuePair < activeTransmitPairs else {
      throw VirtioNetworkError.invalidQueuePair
    }
    do {
      let chain: PackedVirtqueueChain
      let packet: VirtioNetworkTxPacket
      if let retained = retainedTransmit[queuePair] {
        guard case .packed(let retainedChain) = retained.chain else {
          throw VirtioNetworkError.ringModeNotNegotiated
        }
        chain = retainedChain
        packet = retained.packet
      } else {
        guard let popped = try packedTransmitQueues[queuePair].pop(
          layout: layout, memory: memory, features: state.acceptedFeatures)
        else { return .idle }
        chain = popped
        packet = try transmitPacket(chain: .packed(chain), memory: memory)
      }
      let request = RetainedNetworkTransmit(chain: .packed(chain), packet: packet)

      switch backend.transmitNetworkPacket(request.packet, queuePair: queuePair) {
      case .wait:
        retainedTransmit[queuePair] = request
        return .waiting
      case .completed:
        retainedTransmit[queuePair] = nil
        automaticSteering.sent(request.packet.frame, pair: queuePair)
        let completionInterrupt = try packedTransmitQueues[queuePair].complete(
          chain, bytesWritten: 0, layout: layout, memory: memory,
          features: state.acceptedFeatures)
        let notification = transmitCoalescing[queuePair].completePacket(
          nowMicroseconds: nowMicroseconds, usedIndex: UInt16(chain.ringIndex),
          completionKeys: [Self.packedCompletionKey(chain)])
        guard notification else { return .completed(interrupt: false) }
        let keys = transmitCoalescing[queuePair].notificationCompletionKeys
        guard !keys.isEmpty else { return .completed(interrupt: completionInterrupt) }
        let interrupt = try packedTransmitQueues[queuePair].interruptNeeded(
          forAny: Self.packedCompletionPositions(keys), layout: layout,
          memory: memory, features: state.acceptedFeatures)
        return .completed(interrupt: interrupt)
      }
    } catch {
      retainedTransmit[queuePair] = nil
      let queue = packedTransmitQueues[queuePair]
      if !queue.broken { packedTransmitQueues[queuePair] = Self.brokenQueue(queue) }
      throw error
    }
  }

  private static func isBroadcast(_ mac: [UInt8]) -> Bool { mac.allSatisfy { $0 == 0xff } }
  private static func isMulticast(_ mac: [UInt8]) -> Bool { !isBroadcast(mac) && mac[0] & 1 != 0 }

  /// The control filtering rules are best-effort in virtio. This reference
  /// device implements them exactly rather than flooding the guest.
  public func acceptsForReceive(_ frame: [UInt8], vlan explicitVLAN: UInt16? = nil) -> Bool {
    guard frame.count >= 14 else { return false }
    var vlan = explicitVLAN
    if vlan == nil, frame.count >= 18,
      (frame[12] == 0x81 && frame[13] == 0x00)
        || (frame[12] == 0x88 && frame[13] == 0xa8)
    {
      vlan = UInt16(frame[14]) << 8 | UInt16(frame[15])
    }
    if let vlan {
      if state.acceptedFeatures & VirtioNetworkFeature.controlVLAN != 0,
        !vlanFilter.contains(vlan & 0x0fff)
      { return false }
    }
    if promiscuous { return true }
    let destination = Array(frame[0..<6])
    let broadcast = Self.isBroadcast(destination)
    let multicast = Self.isMulticast(destination)
    if broadcast && noBroadcast { return false }
    if multicast && noMulticast { return false }
    if !multicast && !broadcast && noUnicast { return false }
    if broadcast { return true }
    if multicast {
      return allMulticast || multicastOverflow || multicastFilter.contains(destination)
    }
    return allUnicast || unicastOverflow || destination == mac
      || unicastFilter.contains(destination)
  }

  /// Put a host packet in the form the negotiated driver can consume. A
  /// large TCP packet stays whole only with its family's GUEST_TSO bit, and
  /// a UDP_L4 packet only with its family's GUEST_USO bit; UDP_L4 is
  /// family-neutral in the virtio header but the receive features are not.
  /// Otherwise the device performs the same segmentation here. A partial
  /// checksum left to a driver that did not take the checksum offload is
  /// completed here. Malformed offload descriptions are consumed by the
  /// virtual link, never reinterpreted as plain packets.
  private func normalizedForReceive(_ packet: VirtioNetworkRxPacket) -> [VirtioNetworkRxPacket] {
    let accepted = enabledGuestOffloads
    let guestChecksum = accepted & VirtioNetworkFeature.guestChecksum != 0
    if packet.large {
      guard VirtioNetworkOffload.validLargePacket(packet),
        let version = VirtioNetworkOffload.largePacketVersion(packet),
        let transport = VirtioNetworkOffload.largePacketTransportProtocol(packet)
      else { return [] }
      let versionAccepted: Bool
      let ecnAdmitted: Bool
      if transport == 17 {
        versionAccepted = version == 6
          ? accepted & VirtioNetworkFeature.guestUso6 != 0
          : accepted & VirtioNetworkFeature.guestUso4 != 0
        // UDP_L4 has no ECN modifier. ECN bits in the IP header survive
        // whether the packet is taken whole or divided into datagrams.
        ecnAdmitted = true
      } else {
        versionAccepted = version == 6
          ? accepted & VirtioNetworkFeature.guestTso6 != 0
          : accepted & VirtioNetworkFeature.guestTso4 != 0
        // A driver that did not negotiate the ECN offload is never handed a
        // large packet whose IP header carries ECN marks: it would segment it
        // clearing them. The device segments such a packet itself instead,
        // which reproduces the marks in every segment's header exactly.
        ecnAdmitted = !VirtioNetworkOffload.largePacketECNCapable(packet)
          || accepted & VirtioNetworkFeature.guestEcn != 0
      }
      if guestChecksum, versionAccepted, ecnAdmitted { return [packet] }
      guard let frames = VirtioNetworkOffload.segmentFrames(of: packet),
        frames.allSatisfy({ frameLengthValid($0.count) })
      else { return [] }
      return frames.map { .plain($0) }
    }
    guard frameLengthValid(packet.frame.count) else { return [] }
    if packet.partialChecksum {
      guard VirtioNetworkOffload.checksumInside(packet) else { return [] }
      if guestChecksum { return [packet] }
      guard let completed = VirtioNetworkOffload.completedChecksum(packet) else { return [] }
      return [.plain(completed)]
    }
    return [packet]
  }

  /// Enqueue a host packet for one explicitly selected queue pair. This is
  /// the link-level injection primitive used by tests and transports that
  /// already resolved queue placement themselves; the normal device path is
  /// the steering overload below. Packets the active filters reject are
  /// consumed by the virtual link and never become device-visible receive
  /// work.
  public mutating func enqueueReceive(_ packet: VirtioNetworkRxPacket, queuePair: Int, vlan: UInt16? = nil) {
    let queueLimit = steeringUsesRss ? maximumQueuePairs : activeQueuePairs
    guard queuePair >= 0 && queuePair < queueLimit,
      acceptsForReceive(packet.frame, vlan: vlan)
    else { return }
    pendingReceive[queuePair].append(contentsOf: normalizedForReceive(packet))
  }

  /// The queue virtio's active steering mode selects for one frame. In RSS
  /// mode a selected queue is authoritative: when it is broken the packet is
  /// dropped rather than reclassified onto queue zero. In automatic mode a
  /// broken remembered or fallback queue falls back exactly as the reference
  /// steering contract permits.
  private func receiveQueueBroken(_ pair: Int) -> Bool {
    state.acceptedFeatures & VirtioFeature.ringPacked != 0
      ? packedReceiveQueues[pair].broken : receiveQueues[pair].broken
  }

  private func steeredQueuePair(for frame: [UInt8]) -> Int? {
    if steeringUsesRss, let rss {
      let pair = rss.pair(for: frame)
      guard pair >= 0 && pair < maximumQueuePairs, !receiveQueueBroken(pair)
      else { return nil }
      return pair
    }
    let pair = automaticSteering.pair(for: frame, active: activeQueuePairs)
    if pair >= 0 && pair < maximumQueuePairs, !receiveQueueBroken(pair) { return pair }
    return maximumQueuePairs > 0 && !receiveQueueBroken(0) ? 0 : nil
  }

  /// Enqueue a host packet through the device's negotiated receive steering.
  /// This is the device-visible path: automatic steering follows the flow's
  /// last transmit queue, while an accepted RSS configuration classifies the
  /// frame with its exact key, hash types and indirection table.
  public mutating func enqueueReceive(_ packet: VirtioNetworkRxPacket, vlan: UInt16? = nil) {
    guard acceptsForReceive(packet.frame, vlan: vlan),
      let pair = steeredQueuePair(for: packet.frame)
    else { return }
    pendingReceive[pair].append(contentsOf: normalizedForReceive(packet))
  }

  /// The hash evidence the negotiated receive header carries for one
  /// frame. virtio gives the RSS configuration precedence whenever RSS
  /// itself was negotiated; otherwise HASH_CONFIG supplies the parameters.
  /// In both cases nil is the wire's REPORT_NONE state.
  private func calculatedHash(for frame: [UInt8]) -> VirtioNetworkRssHash? {
    guard state.acceptedFeatures & VirtioNetworkFeature.hashReport != 0 else { return nil }
    if state.acceptedFeatures & VirtioNetworkFeature.rss != 0 {
      guard let rss else { return nil }
      return VirtioNetworkToeplitz.classify(
        frame, enabled: rss.hashTypes, keyBits: rss.keyBits, hashTable: rss.hashTable)
    }
    return hashParameters?.hash(for: frame)
  }

  private func receivePairEnabled(_ pair: Int) -> Bool {
    pair >= 0 && pair < activeQueuePairs
  }

  private func transmitPairEnabled(_ pair: Int) -> Bool {
    pair >= 0 && pair < activeTransmitPairs
  }

  /// Packed event suppression encodes a descriptor position in the low
  /// fifteen bits and its pass wrap in bit fifteen. Coalescing keeps that
  /// key for every publication in a group so a deferred notification is the
  /// exact union of the publications it represents.
  private static func packedCompletionKey(_ chain: PackedVirtqueueChain) -> UInt16 {
    UInt16(chain.ringIndex) | (chain.wrapCounter ? 0x8000 : 0)
  }

  private static func packedCompletionPositions(
    _ keys: [UInt16]
  ) -> [(position: Int, wrap: Bool)] {
    keys.map { (position: Int($0 & 0x7fff), wrap: $0 & 0x8000 != 0) }
  }

  /// Decode virtio-net's queue numbering for the coalescing control: receive
  /// pair p is virtqueue 2p and transmit pair p is virtqueue 2p + 1. Only a
  /// pair the driver currently uses is enabled; the control queue is never a
  /// transmit or receive virtqueue for this command.
  private func enabledCoalescingQueue(_ virtqueueIndex: Int) -> (receive: Bool, pair: Int)? {
    guard virtqueueIndex >= 0, virtqueueIndex < maximumQueuePairs * 2 else { return nil }
    if virtqueueIndex & 1 == 0 {
      let pair = virtqueueIndex / 2
      return receivePairEnabled(pair) ? (receive: true, pair: pair) : nil
    }
    let pair = (virtqueueIndex - 1) / 2
    return transmitPairEnabled(pair) ? (receive: false, pair: pair) : nil
  }

  /// The live parameters of one queue pair, including a per-queue override.
  /// This is transport evidence for arming timers and diagnostics; control
  /// commands remain the only mutation path.
  public func notificationCoalescingParameters(
    receive: Bool, queuePair: Int
  ) -> VirtioNetworkCoalescingParameters? {
    guard queuePair >= 0, queuePair < maximumQueuePairs else { return nil }
    return receive
      ? receiveCoalescing[queuePair].parameters
      : transmitCoalescing[queuePair].parameters
  }

  /// Whether the queue has an incomplete moderated group whose timer half is
  /// still running. A false answer means there is no time-based notification
  /// to arm; the packet half may still complete future work immediately.
  public func notificationCoalescingTimerArmed(receive: Bool, queuePair: Int) -> Bool {
    guard queuePair >= 0, queuePair < maximumQueuePairs else { return false }
    return receive
      ? receiveCoalescing[queuePair].timerArmed
      : transmitCoalescing[queuePair].timerArmed
  }

  /// The monotonic microsecond count at which the queue's armed moderation
  /// timer expires, or nil when no timer is armed. A transport uses this
  /// deadline to schedule the call to `serviceNotificationCoalescingTimer`;
  /// the device model itself remains clock-free.
  public func notificationCoalescingTimerDeadline(
    receive: Bool, queuePair: Int
  ) -> UInt64? {
    guard queuePair >= 0, queuePair < maximumQueuePairs else { return nil }
    return receive
      ? receiveCoalescing[queuePair].timerDeadlineMicroseconds
      : transmitCoalescing[queuePair].timerDeadlineMicroseconds
  }

  /// Service the timer half of notification coalescing for one enabled
  /// transmit or receive queue. The transport-independent model has no clock
  /// or interrupt controller: the embedder supplies a monotonic microsecond
  /// count when its moderation timer (or ordinary device loop) runs, and the
  /// answer is whether virtio's ring event rules permit an interrupt now.
  /// A met condition is consumed even when driver suppression makes the
  /// answer false; the next packet starts a new group exactly as virtio
  /// specifies. Timer service never publishes or consumes a ring entry.
  @discardableResult
  public mutating func serviceNotificationCoalescingTimer(
    receive: Bool, queuePair: Int, layout: SplitVirtqueueLayout,
    memory: any VirtioMemory, nowMicroseconds: UInt64
  ) throws -> Bool {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    let enabled = receive ? receivePairEnabled(queuePair) : transmitPairEnabled(queuePair)
    guard enabled, queuePair < maximumQueuePairs else {
      throw VirtioNetworkError.invalidQueuePair
    }
    var coalescing = receive ? receiveCoalescing[queuePair] : transmitCoalescing[queuePair]
    let notificationStart = coalescing.notificationStartUsedIndex
    guard coalescing.serviceTimer(nowMicroseconds: nowMicroseconds) else { return false }
    let queue = receive ? receiveQueues[queuePair] : transmitQueues[queuePair]
    // A timer has no fresh publication of its own. Judge the deferred
    // notification over the whole interval published by its group: event-index
    // suppression is therefore exactly the union of the answers the individual
    // completions would have produced had coalescing not held them.
    let interrupt: Bool
    if let notificationStart {
      interrupt = try queue.interruptNeeded(
        newIndex: queue.nextUsedIndex, oldIndex: notificationStart,
        layout: layout, memory: memory, features: state.acceptedFeatures)
    } else {
      // A met group always has a first publication. If future composition
      // ever loses that evidence, a spurious interrupt is the safe virtio
      // answer; suppressing it could lose completion evidence permanently.
      interrupt = true
    }
    if receive { receiveCoalescing[queuePair] = coalescing }
    else { transmitCoalescing[queuePair] = coalescing }
    return interrupt
  }

  /// Service the timer half of notification coalescing for a packed-ring
  /// transmit or receive queue. Although a timer has no fresh publication
  /// of its own, the moderation state retained the position and pass wrap
  /// of every packed publication in the group. The answer is therefore the
  /// exact union of the interrupt decisions those publications would have
  /// produced without coalescing. The met condition is consumed on service.
  @discardableResult
  public mutating func serviceNotificationCoalescingTimerPacked(
    receive: Bool, queuePair: Int, layout: PackedVirtqueueLayout,
    memory: any VirtioMemory, nowMicroseconds: UInt64
  ) throws -> Bool {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    let enabled = receive ? receivePairEnabled(queuePair) : transmitPairEnabled(queuePair)
    guard enabled, queuePair < maximumQueuePairs else {
      throw VirtioNetworkError.invalidQueuePair
    }
    let due = receive
      ? receiveCoalescing[queuePair].serviceTimer(nowMicroseconds: nowMicroseconds)
      : transmitCoalescing[queuePair].serviceTimer(nowMicroseconds: nowMicroseconds)
    guard due else { return false }
    let keys = receive
      ? receiveCoalescing[queuePair].notificationCompletionKeys
      : transmitCoalescing[queuePair].notificationCompletionKeys
    guard !keys.isEmpty else { return true }
    let queue = receive ? packedReceiveQueues[queuePair] : packedTransmitQueues[queuePair]
    return try queue.interruptNeeded(
      forAny: Self.packedCompletionPositions(keys), layout: layout,
      memory: memory, features: state.acceptedFeatures)
  }

  /// A queue that becomes enabled starts with the class-wide parameters of
  /// its direction, or zero when no class command exists. virtio's queue
  /// re-enable rule is not a per-queue override preserving mechanism.
  private mutating func replaceActiveCoalescingPairs(receive: Bool, count: Int) {
    if receive {
      let old = activeQueuePairs
      activeQueuePairs = count
      guard count > old else { return }
      for pair in old..<count {
        receiveCoalescing[pair].reset()
        receiveCoalescing[pair].setParameters(receiveCoalescingClass, nowMicroseconds: 0)
      }
    } else {
      let old = activeTransmitPairs
      activeTransmitPairs = count
      guard count > old else { return }
      for pair in old..<count {
        transmitCoalescing[pair].reset()
        transmitCoalescing[pair].setParameters(transmitCoalescingClass, nowMicroseconds: 0)
      }
    }
  }

  /// Fill receive buffers with the packet at the head of the host link.
  /// One available chain is one virtio receive buffer, however many
  /// descriptor elements that buffer is scattered over. Without
  /// MERGE_RXBUF the packet must fit that one buffer. With MERGE_RXBUF the
  /// device may hold consumed buffers privately until enough exist, but it
  /// publishes every buffer of one packet together: the driver never sees a
  /// partial packet as completed receive work. `nowMicroseconds` is the same
  /// monotonic clock handed to transmit processing, control processing and
  /// coalescing timer service.
  @discardableResult
  public mutating func processReceive(
    queuePair: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    nowMicroseconds: UInt64 = 0
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    let queueLimit = steeringUsesRss ? maximumQueuePairs : activeQueuePairs
    guard queuePair >= 0 && queuePair < queueLimit else {
      throw VirtioNetworkError.invalidQueuePair
    }
    guard let packet = pendingReceive[queuePair].first else { return nil }
    let needed = headerBytes + packet.frame.count
    let mergeable = state.acceptedFeatures & VirtioNetworkFeature.mergeableReceiveBuffers != 0

    func validatedBuffer(_ chain: VirtioNetworkChain) throws {
      guard chain.readableBytes == 0 else {
        throw VirtioNetworkError.receiveContainsReadableBuffer
      }
      // With mergeable buffers the driver architectural minimum is one
      // virtio_net_hdr per buffer, even though only the first carries it.
      if mergeable, chain.writableBytes < UInt64(headerBytes) {
        throw VirtioNetworkError.receiveBufferTooSmall
      }
    }

    if !mergeable {
      guard let chain = try receiveQueues[queuePair].pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      let bufferChain = VirtioNetworkChain.split(chain)
      try validatedBuffer(bufferChain)
      guard UInt64(needed) <= chain.writableBytes else {
        throw VirtioNetworkError.receiveBufferTooSmall
      }
      var header = VirtioNetworkOffload.receiveHeader(
        packet, buffers: 1, extended: headerBytes == 20,
        hash: calculatedHash(for: packet.frame))
      if packet.checksumValid, !packet.partialChecksum,
        enabledGuestOffloads & VirtioNetworkFeature.guestChecksum != 0
      { header[0] |= 0x02 } // VIRTIO_NET_HDR_F_DATA_VALID
      try bufferChain.write(header + packet.frame, at: 0, memory: memory)
      _ = pendingReceive[queuePair].removeFirst()
      let completionStart = receiveQueues[queuePair].nextUsedIndex
      let notificationStart = receiveCoalescing[queuePair].notificationStartUsedIndex
        ?? completionStart
      _ = try receiveQueues[queuePair].complete(
        chain, bytesWritten: UInt64(needed), layout: layout, memory: memory,
        features: state.acceptedFeatures)
      let notification = receiveCoalescing[queuePair].completePacket(
        nowMicroseconds: nowMicroseconds, usedIndex: completionStart)
      guard notification else { return false }
      return try receiveQueues[queuePair].interruptNeeded(
        newIndex: receiveQueues[queuePair].nextUsedIndex, oldIndex: notificationStart,
        layout: layout, memory: memory, features: state.acceptedFeatures)
    }

    var buffers = pendingReceiveBuffers[queuePair]
    var capacity = buffers.reduce(UInt64(0)) { $0 + $1.writableBytes }
    while capacity < UInt64(needed) {
      guard let chain = try receiveQueues[queuePair].pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else {
        pendingReceiveBuffers[queuePair] = buffers
        return nil
      }
      let bufferChain = VirtioNetworkChain.split(chain)
      try validatedBuffer(bufferChain)
      buffers.append(bufferChain)
      capacity += chain.writableBytes
    }
    guard let first = buffers.first else { throw VirtioNetworkError.receiveBufferTooSmall }

    var header = VirtioNetworkOffload.receiveHeader(
      packet, buffers: buffers.count, extended: headerBytes == 20,
      hash: calculatedHash(for: packet.frame))
    if packet.checksumValid, !packet.partialChecksum,
      enabledGuestOffloads & VirtioNetworkFeature.guestChecksum != 0
    { header[0] |= 0x02 } // VIRTIO_NET_HDR_F_DATA_VALID

    func concreteSplit(_ chain: VirtioNetworkChain) throws -> VirtioDescriptorChain {
      guard case .split(let splitChain) = chain else {
        throw VirtioNetworkError.ringModeNotNegotiated
      }
      return splitChain
    }

    var completions: [(chain: VirtioDescriptorChain, bytesWritten: UInt64)] = []
    completions.reserveCapacity(buffers.count)
    let firstPayloadCount = Int(
      min(UInt64(packet.frame.count), first.writableBytes - UInt64(headerBytes)))
    try first.write(
      header + Array(packet.frame.prefix(firstPayloadCount)), at: 0, memory: memory)
    completions.append(
      (chain: try concreteSplit(first), bytesWritten: UInt64(headerBytes + firstPayloadCount)))

    var frameOffset = firstPayloadCount
    for chain in buffers.dropFirst() {
      let count = Int(
        min(UInt64(packet.frame.count - frameOffset), chain.writableBytes))
      try chain.write(
        Array(packet.frame[frameOffset..<(frameOffset + count)]), at: 0, memory: memory)
      completions.append((chain: try concreteSplit(chain), bytesWritten: UInt64(count)))
      frameOffset += count
    }
    guard frameOffset == packet.frame.count else {
      throw VirtioNetworkError.receiveBufferTooSmall
    }

    let completionStart = receiveQueues[queuePair].nextUsedIndex
    let notificationStart = receiveCoalescing[queuePair].notificationStartUsedIndex
      ?? completionStart
    _ = try receiveQueues[queuePair].completeAll(
      completions, layout: layout, memory: memory, features: state.acceptedFeatures)
    _ = pendingReceive[queuePair].removeFirst()
    pendingReceiveBuffers[queuePair] = []
    let notification = receiveCoalescing[queuePair].completePacket(
      nowMicroseconds: nowMicroseconds, usedIndex: completionStart)
    guard notification else { return false }
    return try receiveQueues[queuePair].interruptNeeded(
      newIndex: receiveQueues[queuePair].nextUsedIndex, oldIndex: notificationStart,
      layout: layout, memory: memory, features: state.acceptedFeatures)
  }

  /// Fill packed-ring receive buffers with the packet at the head of the
  /// host link. Buffer validation, packet normalization, header bytes and
  /// mergeable-buffer ownership are exactly those of split-ring receive.
  /// A mergeable packet publishes its buffer list through the packed queue's
  /// multi-completion operation, whose reverse-order descriptor writes make
  /// the first buffer's used polarity evidence that the whole packet group
  /// is present.
  ///
  /// Packed event suppression names one descriptor position and wrap rather
  /// than a monotonic used interval. The moderation state retains those
  /// identities for every publication, including every buffer of one
  /// mergeable packet, so both immediate and deferred coalesced notification
  /// decisions are exact positional unions rather than first-or-last
  /// approximations.
  @discardableResult
  public mutating func processReceivePacked(
    queuePair: Int, layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    nowMicroseconds: UInt64 = 0
  ) throws -> Bool? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    let queueLimit = steeringUsesRss ? maximumQueuePairs : activeQueuePairs
    guard queuePair >= 0 && queuePair < queueLimit else {
      throw VirtioNetworkError.invalidQueuePair
    }
    guard let packet = pendingReceive[queuePair].first else { return nil }
    let needed = headerBytes + packet.frame.count
    let mergeable = state.acceptedFeatures & VirtioNetworkFeature.mergeableReceiveBuffers != 0

    func validatedBuffer(_ chain: VirtioNetworkChain) throws {
      guard chain.readableBytes == 0 else {
        throw VirtioNetworkError.receiveContainsReadableBuffer
      }
      if mergeable, chain.writableBytes < UInt64(headerBytes) {
        throw VirtioNetworkError.receiveBufferTooSmall
      }
    }

    func receiveHeader(buffers: Int) -> [UInt8] {
      var header = VirtioNetworkOffload.receiveHeader(
        packet, buffers: buffers, extended: headerBytes == 20,
        hash: calculatedHash(for: packet.frame))
      if packet.checksumValid, !packet.partialChecksum,
        enabledGuestOffloads & VirtioNetworkFeature.guestChecksum != 0
      { header[0] |= 0x02 } // VIRTIO_NET_HDR_F_DATA_VALID
      return header
    }

    func coalescedInterrupt(fallback: Bool) throws -> Bool {
      let keys = receiveCoalescing[queuePair].notificationCompletionKeys
      guard !keys.isEmpty else { return fallback }
      return try packedReceiveQueues[queuePair].interruptNeeded(
        forAny: Self.packedCompletionPositions(keys), layout: layout,
        memory: memory, features: state.acceptedFeatures)
    }

    if !mergeable {
      guard let chain = try packedReceiveQueues[queuePair].pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else { return nil }
      let bufferChain = VirtioNetworkChain.packed(chain)
      try validatedBuffer(bufferChain)
      guard UInt64(needed) <= chain.writableBytes else {
        throw VirtioNetworkError.receiveBufferTooSmall
      }
      try bufferChain.write(receiveHeader(buffers: 1) + packet.frame, at: 0, memory: memory)
      _ = pendingReceive[queuePair].removeFirst()
      let completionInterrupt = try packedReceiveQueues[queuePair].complete(
        chain, bytesWritten: UInt64(needed), layout: layout, memory: memory,
        features: state.acceptedFeatures)
      let notification = receiveCoalescing[queuePair].completePacket(
        nowMicroseconds: nowMicroseconds, usedIndex: UInt16(chain.ringIndex),
        completionKeys: [Self.packedCompletionKey(chain)])
      guard notification else { return false }
      return try coalescedInterrupt(fallback: completionInterrupt)
    }

    var buffers = pendingReceiveBuffers[queuePair]
    var capacity = buffers.reduce(UInt64(0)) { $0 + $1.writableBytes }
    while capacity < UInt64(needed) {
      guard let chain = try packedReceiveQueues[queuePair].pop(
        layout: layout, memory: memory, features: state.acceptedFeatures)
      else {
        pendingReceiveBuffers[queuePair] = buffers
        return nil
      }
      let bufferChain = VirtioNetworkChain.packed(chain)
      try validatedBuffer(bufferChain)
      buffers.append(bufferChain)
      capacity += chain.writableBytes
    }
    guard let first = buffers.first else { throw VirtioNetworkError.receiveBufferTooSmall }

    func concretePacked(_ chain: VirtioNetworkChain) throws -> PackedVirtqueueChain {
      guard case .packed(let packedChain) = chain else {
        throw VirtioNetworkError.ringModeNotNegotiated
      }
      return packedChain
    }

    var completions: [(chain: PackedVirtqueueChain, bytesWritten: UInt64)] = []
    completions.reserveCapacity(buffers.count)
    let firstPayloadCount = Int(
      min(UInt64(packet.frame.count), first.writableBytes - UInt64(headerBytes)))
    try first.write(
      receiveHeader(buffers: buffers.count) + Array(packet.frame.prefix(firstPayloadCount)),
      at: 0, memory: memory)
    completions.append(
      (chain: try concretePacked(first), bytesWritten: UInt64(headerBytes + firstPayloadCount)))

    var frameOffset = firstPayloadCount
    for chain in buffers.dropFirst() {
      let count = Int(
        min(UInt64(packet.frame.count - frameOffset), chain.writableBytes))
      try chain.write(
        Array(packet.frame[frameOffset..<(frameOffset + count)]), at: 0, memory: memory)
      completions.append((chain: try concretePacked(chain), bytesWritten: UInt64(count)))
      frameOffset += count
    }
    guard frameOffset == packet.frame.count else {
      throw VirtioNetworkError.receiveBufferTooSmall
    }

    let completionInterrupt = try packedReceiveQueues[queuePair].completeAll(
      completions, layout: layout, memory: memory, features: state.acceptedFeatures)
    _ = pendingReceive[queuePair].removeFirst()
    pendingReceiveBuffers[queuePair] = []
    let notificationIndex = UInt16(completions[0].chain.ringIndex)
    let notification = receiveCoalescing[queuePair].completePacket(
      nowMicroseconds: nowMicroseconds, usedIndex: notificationIndex,
      completionKeys: completions.map { Self.packedCompletionKey($0.chain) })
    guard notification else { return false }
    return try coalescedInterrupt(fallback: completionInterrupt)
  }

  private func controlBoolean(_ data: [UInt8]) -> Bool? {
    data.count == 1 && data[0] <= 1 ? data[0] == 1 : nil
  }

  /// Consume one controlq command and report only whether completing that
  /// command interrupts the control virtqueue. Transports implementing
  /// notification coalescing should use `processControlDetailed`, whose result
  /// also names data queues made due by a parameter change.
  @discardableResult
  public mutating func processControl(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    nowMicroseconds: UInt64 = 0
  ) throws -> Bool? {
    let result = try processControlDetailed(
      layout: layout, memory: memory, nowMicroseconds: nowMicroseconds)
    return result?.completionInterrupt
  }

  /// Consume one controlq command. The command-specific data is the readable
  /// stream after class/command; the final writable byte is the ack.
  /// `nowMicroseconds` is the same monotonic clock handed to queue processing
  /// and coalescing timer service, because a replacement parameter block is
  /// checked against completions already counted in that time domain.
  @discardableResult
  public mutating func processControlDetailed(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    nowMicroseconds: UInt64 = 0
  ) throws -> VirtioNetworkControlResult? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked == 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioNetworkFeature.controlQueue != 0 else { return nil }
    guard let chain = try controlQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    return try processControlDetailed(
      chain: .split(chain), layout: .split(layout), memory: memory,
      nowMicroseconds: nowMicroseconds)
  }

  /// Consume one packed-ring controlq command and report only whether
  /// completing that command interrupts the control virtqueue. Transports
  /// implementing notification coalescing should use
  /// `processControlDetailedPacked`, whose result also names data queues
  /// made due by a parameter change.
  @discardableResult
  public mutating func processControlPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    nowMicroseconds: UInt64 = 0
  ) throws -> Bool? {
    let result = try processControlDetailedPacked(
      layout: layout, memory: memory, nowMicroseconds: nowMicroseconds)
    return result?.completionInterrupt
  }

  /// Consume one packed-ring controlq command. The command stream, device
  /// response placement, ack byte, state transition and coalescing side
  /// effects are exactly those of the split controlq; only the used
  /// descriptor publication format differs.
  @discardableResult
  public mutating func processControlDetailedPacked(
    layout: PackedVirtqueueLayout, memory: any VirtioMemory,
    nowMicroseconds: UInt64 = 0
  ) throws -> VirtioNetworkControlResult? {
    guard state.acceptedFeatures & VirtioFeature.ringPacked != 0 else {
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    guard state.acceptedFeatures & VirtioNetworkFeature.controlQueue != 0 else { return nil }
    guard let chain = try packedControlQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }
    return try processControlDetailed(
      chain: .packed(chain), layout: .packed(layout), memory: memory,
      nowMicroseconds: nowMicroseconds)
  }

  private mutating func processControlDetailed(
    chain: VirtioNetworkChain, layout: VirtioNetworkQueueLayout,
    memory: any VirtioMemory, nowMicroseconds: UInt64
  ) throws -> VirtioNetworkControlResult {
    guard chain.writableBytes >= 1 else { throw VirtioNetworkError.controlMissingAck }
    let bytes = try chain.gather(memory: memory)
    guard bytes.count >= 2 else { throw VirtioNetworkError.controlMalformed }
    let cls = bytes[0], command = bytes[1]
    let data = Array(bytes.dropFirst(2))
    var ack: UInt8 = 1
    var deviceResponse: [UInt8] = []
    var dueCoalescingNotifications: [VirtioNetworkQueueSelector] = []

    switch (cls, command) {
    case (0, 0), (0, 1):
      guard state.acceptedFeatures & VirtioNetworkFeature.controlReceive != 0,
        let value = controlBoolean(data) else { break }
      if command == 0 { promiscuous = value } else { allMulticast = value }
      ack = 0
    case (0, 2), (0, 3), (0, 4), (0, 5):
      guard state.acceptedFeatures & VirtioNetworkFeature.controlReceiveExtra != 0,
        let value = controlBoolean(data) else { break }
      if command == 2 { allUnicast = value }
      else if command == 3 { noMulticast = value }
      else if command == 4 { noUnicast = value }
      else { noBroadcast = value }
      ack = 0
    case (1, 0):
      // Two tables, each a count and that many addresses: unicast, then
      // multicast. The device keeps at most 256 entries of each kind. A
      // longer table is well formed but becomes the virtio overflow state,
      // which admits every address of that kind rather than acting as a
      // truncated filter.
      guard state.acceptedFeatures & VirtioNetworkFeature.controlReceive != 0 else { break }
      var tables: [[[UInt8]]] = []
      var at = 0
      var malformed = false
      for _ in 0..<2 {
        guard data.count - at >= 4 else { malformed = true; break }
        let count = Int(le32(data[at..<(at + 4)]))
        at += 4
        guard count <= (data.count - at) / 6 else { malformed = true; break }
        var table: [[UInt8]] = []
        for index in 0..<min(count, 257) {
          let base = at + index * 6
          table.append(Array(data[base..<(base + 6)]))
        }
        at += count * 6
        tables.append(table)
      }
      guard !malformed, at == data.count, tables.count == 2 else { break }
      unicastOverflow = tables[0].count > 256
      unicastFilter = unicastOverflow ? [] : tables[0]
      multicastOverflow = tables[1].count > 256
      multicastFilter = multicastOverflow ? [] : tables[1]
      ack = 0
    case (1, 1):
      // A station address belongs to one station: the group bit is not a
      // unicast address the device may adopt.
      guard state.acceptedFeatures & VirtioNetworkFeature.controlMACAddress != 0,
        data.count == 6, data[0] & 1 == 0
      else { break }
      mac = data
      state.configurationChanged()
      ack = 0
    case (2, 0), (2, 1):
      // VLAN_ADD/DEL carry exactly one little-endian twelve-bit VLAN id;
      // the high TCI bits are reserved rather than part of the identifier.
      guard state.acceptedFeatures & VirtioNetworkFeature.controlVLAN != 0,
        data.count == 2
      else { break }
      let encoded = le16(data[0..<2])
      guard encoded <= 0x0fff else { break }
      if command == 0 { vlanFilter.insert(encoded) } else { vlanFilter.remove(encoded) }
      ack = 0
    case (3, 0):
      guard state.acceptedFeatures & VirtioNetworkFeature.guestAnnounce != 0,
        data.isEmpty else { break }
      announceRequested = false
      state.configurationChanged()
      ack = 0
    case (5, 0):
      // CTRL_GUEST_OFFLOADS_SET carries exactly the little-endian feature
      // bitmask of guest receive offloads. Negotiated offloads begin enabled;
      // this command replaces that dynamic state but cannot enable an
      // offload whose feature negotiation did not admit it.
      guard state.acceptedFeatures & VirtioNetworkFeature.controlGuestOffloads != 0,
        data.count == 8
      else { break }
      let offloads = le64(data[0..<8])
      guard offloads & ~Self.configurableGuestOffloads == 0,
        offloads & ~state.acceptedFeatures == 0
      else { break }
      enabledGuestOffloads = offloads
      ack = 0
    case (4, 0):
      guard state.acceptedFeatures & VirtioNetworkFeature.multiQueue != 0,
        data.count == 2 else { break }
      let pairs = Int(le16(data[0..<2]))
      guard pairs >= 1 && pairs <= maximumQueuePairs else { break }
      replaceActiveCoalescingPairs(receive: true, count: pairs)
      replaceActiveCoalescingPairs(receive: false, count: pairs)
      // Virtio's steering mode is last-command-wins whenever both automatic
      // steering and configurable RSS are negotiated.
      steeringUsesRss = false
      ack = 0
    case (4, 1):
      guard state.acceptedFeatures & VirtioNetworkFeature.rss != 0,
        data.count >= 12 else { break }
      let hashTypes = le32(data[0..<4])
      guard hashTypes & ~VirtioNetworkRssState.supportedHashTypes == 0 else { break }
      let tableEntries = Int(le16(data[4..<6])) + 1
      guard tableEntries <= VirtioNetworkRssState.indirectionLimit,
        tableEntries & (tableEntries - 1) == 0,
        data.count >= 8 + tableEntries * 2 + 3
      else { break }
      // `rss_rq_id` carries bits 1...16 of the receive virtqueue index as
      // the low fifteen bits of the wire word; bit 15 is reserved. Because
      // receive pair p is virtqueue index 2p, the wire value is p itself.
      let encodedUnclassified = Int(le16(data[6..<8]))
      guard encodedUnclassified & 0x8000 == 0 else { break }
      var table: [UInt16] = []
      table.reserveCapacity(tableEntries)
      var queueIdentifiersValid = true
      for index in 0..<tableEntries {
        let at = 8 + index * 2
        let encoded = Int(le16(data[at..<(at + 2)]))
        if encoded & 0x8000 != 0 { queueIdentifiersValid = false }
        table.append(UInt16(encoded & 0x7fff))
      }
      let transmitAt = 8 + tableEntries * 2
      let maximumTransmit = Int(le16(data[transmitAt..<(transmitAt + 2)]))
      let keyLength = Int(data[transmitAt + 2])
      guard queueIdentifiersValid,
        keyLength <= VirtioNetworkRssState.keyByteLimit,
        data.count == transmitAt + 3 + keyLength
      else { break }
      let key = keyLength == 0 ? [] : Array(data[(transmitAt + 3)..<(transmitAt + 3 + keyLength)])
      func queueUsable(_ pair: Int) -> Bool {
        pair >= 0 && pair < maximumQueuePairs && !receiveQueueBroken(pair)
      }
      guard queueUsable(encodedUnclassified), table.allSatisfy({ queueUsable(Int($0)) }),
        let acceptedRss = VirtioNetworkRssState(
          hashTypes: hashTypes, key: key, unclassifiedPair: encodedUnclassified,
          indirection: table, maximumTransmitPairs: maximumTransmit,
          pairLimit: maximumQueuePairs)
      else { break }
      rss = acceptedRss
      replaceActiveCoalescingPairs(receive: false, count: maximumTransmit)
      steeringUsesRss = true
      ack = 0
    case (4, 2):
      // HASH_CONFIG is the hash-report parameter command of a device that
      // does not use RSS. virtio gives the RSS command this role when RSS
      // is negotiated, so accepting both parameter spaces would make the
      // last-command-wins rule ambiguous here.
      guard state.acceptedFeatures & VirtioNetworkFeature.hashReport != 0,
        state.acceptedFeatures & VirtioNetworkFeature.rss == 0,
        data.count >= 13
      else { break }
      let hashTypes = le32(data[0..<4])
      guard hashTypes & ~VirtioNetworkRssState.supportedHashTypes == 0,
        data[4..<12].allSatisfy({ $0 == 0 })
      else { break }
      let keyLength = Int(data[12])
      guard keyLength <= VirtioNetworkRssState.keyByteLimit,
        data.count == 13 + keyLength
      else { break }
      let key = keyLength == 0 ? [] : Array(data[13..<(13 + keyLength)])
      if hashTypes == 0, key.isEmpty {
        hashParameters = nil
      } else {
        guard let parameters = VirtioNetworkHashParameters(hashTypes: hashTypes, key: key)
        else { break }
        hashParameters = parameters
      }
      steeringUsesRss = false
      ack = 0
    case (6, 0), (6, 1):
      // TX_SET/RX_SET apply to every queue of their direction, including a
      // pair a later multiqueue command enables. This is what makes a later
      // class command override an earlier per-queue command, as virtio's
      // last-command-wins example requires.
      guard state.acceptedFeatures & VirtioNetworkFeature.notificationCoalescing != 0,
        data.count == 8, let parameters = VirtioNetworkCoalescingParameters(wireBytes: data)
      else { break }
      if command == 0 {
        transmitCoalescingClass = parameters
        for pair in 0..<activeTransmitPairs {
          transmitCoalescing[pair].setParameters(parameters, nowMicroseconds: nowMicroseconds)
          if transmitCoalescing[pair].notificationPending {
            dueCoalescingNotifications.append(
              VirtioNetworkQueueSelector(receive: false, pair: pair))
          }
        }
      } else {
        receiveCoalescingClass = parameters
        for pair in 0..<activeQueuePairs {
          receiveCoalescing[pair].setParameters(parameters, nowMicroseconds: nowMicroseconds)
          if receiveCoalescing[pair].notificationPending {
            dueCoalescingNotifications.append(
              VirtioNetworkQueueSelector(receive: true, pair: pair))
          }
        }
      }
      ack = 0
    case (6, 2):
      // VQ_SET is vq_index, reserved, then the parameter structure. The
      // reserved field is ignored exactly as the device requirement states.
      guard state.acceptedFeatures & VirtioNetworkFeature.virtqueueNotificationCoalescing != 0,
        data.count == 12,
        let queue = enabledCoalescingQueue(Int(le16(data[0..<2]))),
        let parameters = VirtioNetworkCoalescingParameters(wireBytes: Array(data[4..<12]))
      else { break }
      if queue.receive {
        receiveCoalescing[queue.pair].setParameters(parameters, nowMicroseconds: nowMicroseconds)
        if receiveCoalescing[queue.pair].notificationPending {
          dueCoalescingNotifications.append(
            VirtioNetworkQueueSelector(receive: true, pair: queue.pair))
        }
      } else {
        transmitCoalescing[queue.pair].setParameters(parameters, nowMicroseconds: nowMicroseconds)
        if transmitCoalescing[queue.pair].notificationPending {
          dueCoalescingNotifications.append(
            VirtioNetworkQueueSelector(receive: false, pair: queue.pair))
        }
      }
      ack = 0
    case (6, 3):
      // VQ_GET reads only vq_index and reserved from the driver and writes
      // the parameter structure before the final ack. Too little writable
      // space is a malformed driver request, not a queue-breaking device
      // fault: the answer is simply VIRTIO_NET_ERR.
      guard state.acceptedFeatures & VirtioNetworkFeature.virtqueueNotificationCoalescing != 0,
        data.count == 4, chain.writableBytes >= 9,
        let queue = enabledCoalescingQueue(Int(le16(data[0..<2])))
      else { break }
      deviceResponse = queue.receive
        ? receiveCoalescing[queue.pair].parameters.wireBytes
        : transmitCoalescing[queue.pair].parameters.wireBytes
      ack = 0
    default:
      ack = 1
    }

    try chain.write(deviceResponse + [ack], at: 0, memory: memory)
    let bytesWritten = UInt64(deviceResponse.count + 1)
    let completionInterrupt: Bool
    switch (chain, layout) {
    case (.split(let splitChain), .split(let splitLayout)):
      completionInterrupt = try controlQueue.complete(
        splitChain, bytesWritten: bytesWritten, layout: splitLayout,
        memory: memory, features: state.acceptedFeatures)
    case (.packed(let packedChain), .packed(let packedLayout)):
      completionInterrupt = try packedControlQueue.complete(
        packedChain, bytesWritten: bytesWritten, layout: packedLayout,
        memory: memory, features: state.acceptedFeatures)
    default:
      throw VirtioNetworkError.ringModeNotNegotiated
    }
    return VirtioNetworkControlResult(
      completionInterrupt: completionInterrupt,
      dueCoalescingNotifications: dueCoalescingNotifications)
  }
}
